-- @noindex
-- JKK Media Browser: isolated Monitoring FX container controller.
-- Monitoring FX belongs to REAPER's global hardware-output path, NOT to a project.
-- JKK only writes to the container that it created and identifies by FX GUID.
-- Fail closed: the group's top-level bypass is off whenever JKK loses focus.
local M={}
local WindowChrome=require('ui.window.chrome')
local FocusReturn=require('ui.window.focus_return')
local Paths=require('storage.paths')
local FX_BASE=0x1000000
local guid_preference=Paths.text_preference('monitor_fx_guid.txt',
  'JKK_MediaBrowser','jkk_monitor_fx_container_guid')
local GROUP_NAME='JKK FX GROUP'
local owner_cache={} -- master pointer + stable GUID, validates current FX index

local function master(r)
  if type(r.GetMasterTrack)~='function' then return nil end
  return r.GetMasterTrack(0)
end
local function pcall_api(r,name,...)
  local fn=r[name]
  if type(fn)~='function' then return nil end
  local ok,a,b=pcall(fn,...)
  if ok then return a,b end
  return nil
end
local function guid_for(r,tr,idx)
  local id=pcall_api(r,'TrackFX_GetFXGUID',tr,idx)
  return type(id)=='string' and id or nil
end
local function guid_saved(r)
  local id=guid_preference.get(r)
  return id~='' and id or nil
end
local function find_owned(r)
  local tr=master(r)
  local guid=guid_saved(r)
  if not tr or not guid then return nil end
  if owner_cache.track==tr and owner_cache.guid==guid and owner_cache.index then
    local idx=owner_cache.index
    if guid_for(r,tr,idx)==guid then return tr,idx end
    owner_cache={}
  end
  local count=pcall_api(r,'TrackFX_GetRecCount',tr)
  if type(count)~='number' then return nil end
  for i=0,count-1 do
    local idx=FX_BASE+i
    if guid_for(r,tr,idx)==guid then
      -- A saved GUID only authorizes the exact original FX *container*.
      local ok,val=pcall_api(r,'TrackFX_GetNamedConfigParm',tr,idx,'container_count')
      if ok and tonumber(val) then
        owner_cache={track=tr,index=idx,guid=guid}
        return tr,idx
      end
      return nil
    end
  end
end
M.find_owned=find_owned

local function supported(r)
  if type(r.GetAppVersion)=='function' then
    local major,minor=tostring(r.GetAppVersion()):match('^(%d+)%.(%d+)')
    if tonumber(major) and (tonumber(major)<7 or (tonumber(major)==7 and tonumber(minor or 0)<6)) then
      return false,'REAPER 7.06 or newer is required for FX Container access.'
    end
  end
  for _,name in ipairs({'TrackFX_GetRecCount','TrackFX_AddByName','TrackFX_GetNamedConfigParm',
    'TrackFX_GetFXGUID','TrackFX_SetEnabled','TrackFX_GetEnabled','TrackFX_Show',
    'TrackFX_CopyToTrack','JS_Window_GetForeground','JS_Window_GetTitle'}) do
    if type(r[name])~='function' then return false,name..' is unavailable.' end
  end
  return true
end
M.supported=supported

function M.create(state,r)
  r=r or reaper
  local ok,err=supported(r)
  if not ok then return false,err end
  local tr,idx=find_owned(r)
  if tr then return true end
  if guid_saved(r) then
    -- Missing-owned GUID could mean deleted/moved group. Never adopt an FX
    -- with the same name, which might belong to the user.
    return false,'Previously owned JKK container was not found. Reset its saved ID before creating another.'
  end
  tr=master(r)
  if not tr then return false,'Master track unavailable' end
  local before=pcall_api(r,'TrackFX_GetRecCount',tr)
  if type(before)~='number' then return false,'Cannot inspect Monitoring FX' end
  local dir,reason=Paths.directory('preferences',true)
  if not dir then return false,reason end
  -- A NEW built-in container is appended to the MASTER monitoring chain.
  -- Never insert into, reorder, or bypass pre-existing monitoring FX.
  local added=pcall_api(r,'TrackFX_AddByName',tr,'Container',true,-1)
  local after=pcall_api(r,'TrackFX_GetRecCount',tr)
  if type(added)~='number' or added<0 or after~=before+1 then
    return false,'REAPER could not append a Monitoring FX Container safely.'
  end
  idx=FX_BASE+before
  local is_container,child_count=pcall_api(r,'TrackFX_GetNamedConfigParm',tr,idx,'container_count')
  if not is_container or tonumber(child_count)==nil then
    -- Do not touch any unrelated FX after a failed attempt.
    return false,'Added FX was not recognized as a Container. Inspect Monitoring FX manually.'
  end
  pcall_api(r,'TrackFX_SetEnabled',tr,idx,false)
  pcall_api(r,'TrackFX_SetNamedConfigParm',tr,idx,'renamed_name',GROUP_NAME)
  local id=guid_for(r,tr,idx)
  if not id then return false,'Could not identify new Monitoring FX Container' end
  local saved,why=guid_preference.set(r,id)
  if not saved then return false,'Could not save the Monitoring FX Container ID: '..tostring(why) end
  owner_cache={track=tr,index=idx,guid=id}
  state.monitor_fx_user_enabled=false -- explicit opt-in, never auto-enable on create
  return true
end

function M.children(r,tr,idx)
  local ok,count=pcall_api(r,'TrackFX_GetNamedConfigParm',tr,idx,'container_count')
  count=ok and tonumber(count) or nil
  if not count then return nil,'REAPER did not return container_count' end
  local children={}
  for i=0,math.min(count,128)-1 do
    local good,address=pcall_api(r,'TrackFX_GetNamedConfigParm',tr,idx,'container_item.'..i)
    local fx=good and tonumber(address) or nil
    if not fx then return nil,'Could not resolve container item '..i end
    local _,name=pcall_api(r,'TrackFX_GetFXName',tr,fx)
    children[#children+1]={idx=fx,guid=guid_for(r,tr,fx),name=name or ('FX '..(i+1)),
      enabled=pcall_api(r,'TrackFX_GetEnabled',tr,fx)==true}
  end
  return children
end

-- Active only while JKK main or this JKK FX editor is in native foreground.
-- Never interpret generic REAPER/Arrange focus as JKK focus. FX floating
-- editor windows are not whitelisted; they temporarily bypass the group.
local function jkk_foreground(r)
  local hwnd=pcall_api(r,'JS_Window_GetForeground')
  local title=hwnd and pcall_api(r,'JS_Window_GetTitle',hwnd) or ''
  if type(title)=='string' and (
    title=='JKK MEDIA BROWSER' or title:match('^JKK MEDIA BROWSER##') or
    title=='JKK MONITOR FX' or title:match('^JKK MONITOR FX##')) then return true end
  -- REAPER owns floating plug-in editors even though the user is still
  -- adjusting JKK's FX. Allow ONLY exact floating windows that correspond to
  -- children of JKK's GUID-verified container; not arbitrary REAPER dialogs.
  if hwnd and type(r.TrackFX_GetFloatingWindow)=='function' then
    local tr,idx=find_owned(r)
    if tr then
      local children=M.children(r,tr,idx)
      if children then
        for _,child in ipairs(children) do
          if pcall_api(r,'TrackFX_GetFloatingWindow',tr,child.idx)==hwnd then
            return true
          end
        end
      end
    end
  end
  return false
end
M.jkk_foreground=jkk_foreground

function M.tick(state,r)
  r=r or reaper
  if not state then return end
  local tr,idx=find_owned(r)
  if not tr then return end
  local desired=state.open==true and state._startup_ready==true and
    state.monitor_fx_user_enabled==true and jkk_foreground(r)
  local enabled=pcall_api(r,'TrackFX_GetEnabled',tr,idx)
  if enabled~=desired then pcall_api(r,'TrackFX_SetEnabled',tr,idx,desired) end
end
function M.shutdown(state,r)
  r=r or reaper
  if state then state.monitor_fx_user_enabled=false;state.monitor_fx_window_open=false end
  local tr,idx=find_owned(r)
  if tr and pcall_api(r,'TrackFX_GetEnabled',tr,idx) then
    pcall_api(r,'TrackFX_SetEnabled',tr,idx,false)
  end
end

function M.open_native(state,r)
  r=r or reaper
  local tr,idx=find_owned(r)
  if not tr then return false,'Create the JKK FX GROUP first.' end
  pcall_api(r,'TrackFX_Show',tr,idx,1)
  return true
end

function M.move(state,r,source_guid,target_guid)
  r=r or reaper
  if not source_guid or source_guid==target_guid then return false end
  local tr,idx=find_owned(r)
  if not tr then return false end
  local children=M.children(r,tr,idx)
  if not children then return false end
  local src,dest
  for _,child in ipairs(children) do
    if child.guid==source_guid then src=child.idx end
    if child.guid==target_guid then dest=child.idx end
  end
  if not src or not dest or type(r.TrackFX_CopyToTrack)~='function' then return false end
  local ok=pcall(r.TrackFX_CopyToTrack,tr,src,tr,dest,true)
  return ok
end

function M.draw(ctx,state)
  if not state.monitor_fx_window_open then return end
  local r=reaper
  if type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,680,460,r.ImGui_Cond_FirstUseEver and r.ImGui_Cond_FirstUseEver() or 0)
  end
  local visible=WindowChrome.begin_modal(ctx,'JKK MONITOR FX##jkk_monitor_fx')
  local open=true
  if visible then
    FocusReturn.observe_window(state,r,ctx,'monitor_fx')
    if WindowChrome.header(ctx,'JKK Monitor FX','jkk_monitor_fx',state) then open=false end
    local focus=r.ImGui_FocusedFlags_RootAndChildWindows and r.ImGui_FocusedFlags_RootAndChildWindows() or 0
    if r.ImGui_IsWindowFocused and r.ImGui_IsWindowFocused(ctx,focus) and
      r.ImGui_IsKeyPressed and r.ImGui_Key_Escape and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
      open=false
    end
    local ok,reason=supported(r)
    if not ok then
      r.ImGui_TextWrapped(ctx,reason)
    else
      local tr,idx=find_owned(r)
      if not tr then
        r.ImGui_TextWrapped(ctx,'JKK FX GROUP is not installed. It will be created in REAPER Monitoring FX, independent of the project tracks.')
        if guid_saved(r) then
          r.ImGui_TextDisabled(ctx,'The previous JKK container is missing or was renamed externally.')
          if r.ImGui_Button(ctx,'Forget Missing JKK Group ID##jkk_monitor_forget_id') then
            local saved,why=guid_preference.set(r,'')
            if saved then owner_cache={}
            else state.notice='Could not forget the Monitoring FX Container ID: '..tostring(why) end
          end
        else
          if r.ImGui_Button(ctx,'Create JKK FX GROUP##jkk_create_monitor_group') then
            local created,msg=M.create(state,r)
            if not created then state.notice=msg end
          end
        end
      else
        local on=state.monitor_fx_user_enabled==true
        local changed,new=r.ImGui_Checkbox(ctx,'Enable JKK FX##jkk_monitor_master_enable',on)
        if changed then state.monitor_fx_user_enabled=new==true end
        r.ImGui_SameLine(ctx,0,16)
        if r.ImGui_Button(ctx,on and 'BYPASS ALL##jkk_monitor_all_bypass' or 'ENABLE ALL##jkk_monitor_all_enable') then
          state.monitor_fx_user_enabled=not on
        end
        r.ImGui_SameLine(ctx,0,12)
        if r.ImGui_Button(ctx,'Open Native FX Chain##jkk_monitor_native') then M.open_native(state,r) end
        local active=state.monitor_fx_user_enabled and jkk_foreground(r)
        if not active then r.ImGui_TextDisabled(ctx,'Group bypassed (off or JKK is not in focus).') end
        if type(r.ImGui_Separator)=='function' then r.ImGui_Separator(ctx) end
        local children,err=M.children(r,tr,idx)
        if not children then
          r.ImGui_TextWrapped(ctx,'Cannot read JKK FX Container: '..tostring(err))
        else
          local tbl_flags=0
          for _,n in ipairs({'Borders','RowBg','SizingStretchProp','NoSavedSettings'}) do
            local fn=r['ImGui_TableFlags_'..n]
            if type(fn)=='function' then tbl_flags=tbl_flags | fn() end
          end
          if type(r.ImGui_BeginTable)=='function' and r.ImGui_BeginTable(ctx,'##jkk_monitor_fx_table',3,tbl_flags,0,0) then
            r.ImGui_TableSetupColumn(ctx,'',0,52)
            r.ImGui_TableSetupColumn(ctx,'FX',0,400)
            r.ImGui_TableSetupColumn(ctx,'Enabled',0,95)
            r.ImGui_TableHeadersRow(ctx)
            for i,child in ipairs(children) do
              r.ImGui_TableNextRow(ctx)
              r.ImGui_TableSetColumnIndex(ctx,0)
              r.ImGui_Selectable(ctx,'::##jkk_monitor_drag_'..i,false)
              if child.guid and type(r.ImGui_BeginDragDropSource)=='function' and r.ImGui_BeginDragDropSource(ctx) then
                if type(r.ImGui_SetDragDropPayload)=='function' then
                  r.ImGui_SetDragDropPayload(ctx,'JKK_MONITOR_FX_GUID',child.guid or '')
                end
                r.ImGui_Text(ctx,child.name)
                r.ImGui_EndDragDropSource(ctx)
              end
              if child.guid and type(r.ImGui_BeginDragDropTarget)=='function' and
                  type(r.ImGui_AcceptDragDropPayload)=='function' and r.ImGui_BeginDragDropTarget(ctx) then
                local accepted,data=r.ImGui_AcceptDragDropPayload(ctx,'JKK_MONITOR_FX_GUID')
                if accepted then M.move(state,r,data,child.guid) end
                r.ImGui_EndDragDropTarget(ctx)
              end
              r.ImGui_TableSetColumnIndex(ctx,1)
              if r.ImGui_Selectable(ctx,child.name..'##jkk_monitor_fx_'..i,false) then
                pcall_api(r,'TrackFX_Show',tr,child.idx,3)
              end
              r.ImGui_TableSetColumnIndex(ctx,2)
              local flip,enabled=r.ImGui_Checkbox(ctx,'##jkk_monitor_fx_bypass_'..i,child.enabled)
              if flip then pcall_api(r,'TrackFX_SetEnabled',tr,child.idx,enabled) end
            end
            r.ImGui_TableNextRow(ctx)
            r.ImGui_TableSetColumnIndex(ctx,1)
            if r.ImGui_Selectable(ctx,'+ Add FX in native container...##jkk_monitor_add_slot',false) then
              M.open_native(state,r)
            end
            r.ImGui_EndTable(ctx)
          end
          r.ImGui_TextDisabled(ctx,'Drag :: to reorder. Click an FX to edit it; + opens REAPER\'s Monitoring FX chain.')
          r.ImGui_TextDisabled(ctx,'Only JKK FX GROUP is controlled. Other Monitoring FX are untouched.')
        end
      end
    end
    WindowChrome.end_modal(ctx,not open)
  end
  state.monitor_fx_window_open=open
end
return M
