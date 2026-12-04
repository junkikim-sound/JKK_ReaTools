-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- JKK Media Browser | Settings > Cache Manager
-- Embedded view over the proven Cache Manager backend (no separate ImGui context).
-- All filesystem mutations happen after the containing Settings window ends.
local Manager=require('visualizer.cache.cache_manager')
local Registry=require('visualizer.cache.cache_registry')
local Policy=require('visualizer.cache.cache_policy')
local UserReset=require('settings.reset')
local ConfirmDialog=require('ui.components.confirm_dialog')
local M={}
local RESET_BUTTON_H=34
local MIN_TABLE_H=55
local CACHE_QUOTA_MIB_INPUT_WIDTH=78

local function available(ctx)
  local r=reaper
  if type(r.ImGui_GetContentRegionAvail)=='function' then
    local w,h=r.ImGui_GetContentRegionAvail(ctx)
    return tonumber(w) or 700,tonumber(h) or 280
  end
  return 700,280
end
local function heading(ctx,state,text)
  local theme=state.theme
  local pushed=theme and type(theme.PushText)=='function' and type(theme.PopText)=='function'
  if pushed then theme.PushText(ctx,'accent') end
  reaper.ImGui_Text(ctx,text)
  if pushed then theme.PopText(ctx) end
end
local function styled_button(ctx,state,label,style,width,height)
  local theme=state.theme
  local pushed=style and theme and type(theme.PushButton)=='function'
    and type(theme.PopButton)=='function'
  if pushed then theme.PushButton(ctx,style) end
  local clicked=reaper.ImGui_Button(ctx,label,width or 0,height or 0)
  if pushed then theme.PopButton(ctx) end
  return clicked
end
local function flag(names)
  local r=reaper
  local result=0
  for _,name in ipairs(names) do
    local fn=r['ImGui_TableFlags_'..name]
    if type(fn)=='function' then result=result | fn() end
  end
  return result
end
-- Keep Settings table borders and cell padding, but never tint alternating rows.
-- The table bodies are transparent and follow the Settings background.
local function begin_table(ctx,id,columns,flags,height)
  local r=reaper
  if type(r.ImGui_BeginTable)~='function' then return false end
  local borders=type(r.ImGui_TableFlags_Borders)=='function' and r.ImGui_TableFlags_Borders() or 0
  local padded=type(r.ImGui_StyleVar_CellPadding)=='function' and type(r.ImGui_PushStyleVar)=='function'
    and type(r.ImGui_PopStyleVar)=='function'
  if padded then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),10,6) end
  local ok=r.ImGui_BeginTable(ctx,id,columns,flags | borders,0,height or 0,0)
  if not ok then
    if padded then r.ImGui_PopStyleVar(ctx,1) end
    return false
  end
  -- One balanced pop per successful BeginTable, including the stats table.
  M._table_padding=M._table_padding or {}
  M._table_padding[#M._table_padding+1]=padded
  return true
end
local function end_table(ctx)
  reaper.ImGui_EndTable(ctx)
  local stack=M._table_padding
  if stack and #stack>0 then
    local padded=table.remove(stack)
    if padded then reaper.ImGui_PopStyleVar(ctx,1) end
  end
end
-- Display-only translations.  The reset backend keeps its stable group IDs
-- and file format, so saved selections and next-launch resets are unaffected.
local RESET_DESCRIPTIONS={
  history='Reset recent searches and search history only',
  favorites='Reset saved Favorite Filters only',
  collections='Reset saved Collections only',
  workspace='Reset search tabs, search conditions, and the last workspace',
  profiles='Reset Search Results and File Inspector presets and display settings',
  aliases='Reset custom folder aliases only',
  shortcuts='Restore default JKK keyboard shortcuts',
  thesaurus='Reset synonym groups and their enabled state',
  preferences='Reset preview, Theme, Artwork, and other general preferences',
  cache_prefs='Reset .jkksp size limit and cleanup preferences (keep cache files)',
  columns='Back up columns_config.lua and restore default columns (keep DB)',
}

local function reset_error(message)
  local map={
    ['설정 폴더가 없습니다.']=T('User settings folder is unavailable.'),
    ['초기화 항목을 하나 이상 선택하세요.']=T('Select at least one reset group.'),
    ['기존 초기화 예약이 있습니다. 먼저 예약을 취소해 주세요.']=T('A reset is already scheduled. Cancel it first.'),
  }
  return map[tostring(message)] or tostring(message)
end

-- Live ImGui input: no per-keystroke disk IO. Ctrl-click affects the current page.
local function ctrl_down(ctx)
  local r=reaper
  if type(r.ImGui_GetKeyMods)=='function' and type(r.ImGui_Mod_Ctrl)=='function' then
    return (r.ImGui_GetKeyMods(ctx) & r.ImGui_Mod_Ctrl())~=0
  end
  if type(r.ImGui_IsKeyDown)=='function' then
    for _,name in ipairs({'ImGui_Key_LeftCtrl','ImGui_Key_RightCtrl'}) do
      if type(r[name])=='function' and r.ImGui_IsKeyDown(ctx,r[name]()) then return true end
    end
  end
  return false
end
local function align_text_to_controls(ctx)
  if type(reaper.ImGui_AlignTextToFramePadding)=='function' then
    reaper.ImGui_AlignTextToFramePadding(ctx)
  end
end

-- Width of a text label and the inter-item spacing in the current theme.
local function label_width(ctx,label)
  if type(reaper.ImGui_CalcTextSize)=='function' then
    return select(1,reaper.ImGui_CalcTextSize(ctx,label)) or (#label*7)
  end
  return #label*7
end
local function item_spacing(ctx)
  local r=reaper
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local ok,x=pcall(r.ImGui_GetStyleVar,ctx,r.ImGui_StyleVar_ItemSpacing())
    if ok and tonumber(x) then return tonumber(x) end
  end
  return 8
end
local function right_start(ctx,content_width)
  local x=reaper.ImGui_GetCursorPosX and reaper.ImGui_GetCursorPosX(ctx) or 0
  local w=select(1,available(ctx))
  return x+math.max(0,w-content_width)
end

local function disabled_button(ctx,state,label,style,enabled,width,height)
  local r=reaper
  if enabled then return styled_button(ctx,state,label,style,width,height) end
  if type(r.ImGui_BeginDisabled)=='function' and type(r.ImGui_EndDisabled)=='function' then
    r.ImGui_BeginDisabled(ctx,true)
    styled_button(ctx,state,label,style,width,height)
    r.ImGui_EndDisabled(ctx)
  else
    -- Older ReaImGui fallback: draw, but never execute a disabled action.
    styled_button(ctx,state,label,nil,width,height)
  end
  return false
end
local function ui_state(state)
  if not state._cache_settings_tab then
    state._cache_settings_tab={notice='',reset_selection={}}
  end
  return state._cache_settings_tab
end
local function busy(state)
  if Policy.status(state).active then return true end
  local db=state.db_int
  return state.db_edit_cache_queue or state.db_edit_rescan_task or state.db_edit_path_task
    or state.db_update_task or state.db_index_reload_task or state.db_update_queue
    or (db and (db.transfer or db.queue))
    or (state.visualizer and state.visualizer.spectrogram
      and not state.visualizer.spectrogram.complete)
end
local function set_notice(s,notice)
  s.notice=tostring(notice or '')
end
local function context_copy_path(ctx,id,path)
  local r=reaper
  if not path or path=='' or type(r.ImGui_BeginPopupContextItem)~='function' then return end
  if r.ImGui_BeginPopupContextItem(ctx,id) then
    if r.ImGui_Selectable(ctx,':: Copy Path') then
      local ok=false
      if type(r.ImGui_SetClipboardText)=='function' then
        ok=pcall(r.ImGui_SetClipboardText,ctx,path)
      end
      if not ok and type(r.CF_SetClipboard)=='function' then
        pcall(r.CF_SetClipboard,path)
      end
    end
    r.ImGui_EndPopup(ctx)
  end
end
local function item_tooltip(ctx,text)
  local r=reaper
  if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
      and type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,text)
  end
end
local function quota_controls(ctx,state,s)
  local r=reaper
  local current=Policy.settings(state)
  state.layout_profiles.spectrogram_cache=state.layout_profiles.spectrogram_cache or {}
  local store=state.layout_profiles.spectrogram_cache
  local status=Policy.status(state)
  align_text_to_controls(ctx)
  r.ImGui_Text(ctx,'Automatic Cache Limit')
  r.ImGui_SameLine(ctx)
  local changed,enabled=r.ImGui_Checkbox(ctx,'Enable##jkk_quota_enabled',current.enabled)
  if changed then
    store.policy=Policy.normalize({enabled=enabled,max_mib=current.max_mib})
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
    if not enabled and status.active and not status.manual then Policy.cancel(state) end
    state.cache_policy_error=nil
    s.preview=nil
  end
  r.ImGui_SameLine(ctx)
  align_text_to_controls(ctx)
  r.ImGui_Text(ctx,'Max (MiB):')
  r.ImGui_SameLine(ctx)
  r.ImGui_SetNextItemWidth(ctx,CACHE_QUOTA_MIB_INPUT_WIDTH)
  local did,value=r.ImGui_InputInt(ctx,'##jkk_cache_quota_mib',current.max_mib,0,0)
  if did then
    store.policy=Policy.normalize({enabled=changed and enabled or current.enabled,max_mib=value})
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
    state.cache_policy_error=nil
    s.preview=nil
  end
  local active=s.maintenance~=nil or s.preview_load~=nil or busy(state)
  r.ImGui_SameLine(ctx)
  if disabled_button(ctx,state,'Dry Run##jkk_quota_preview',nil,not active,104) then
    s.pending={kind='dry_run'}
  end
  r.ImGui_SameLine(ctx)
  local can_apply=not active and s.preview and s.preview.count>0
    and s.preview_mib==Policy.settings(state).max_mib
  if disabled_button(ctx,state,'Clean up##jkk_quota_apply','important',can_apply,104) then
    s.confirm={kind='apply_policy',count=s.preview.count}
  end
  if s.preview_load then
    r.ImGui_TextWrapped(ctx,'Checking cache usage...')
  elseif s.preview then
    local p=s.preview
    r.ImGui_TextWrapped(ctx,string.format(
      'DRY RUN | Current %.2f / Limit %.2f MiB | Delete %d (%.2f MiB) | Remaining %.2f MiB',
      p.current/1048576,p.limit/1048576,p.count,p.bytes/1048576,p.projected/1048576))
  end
  local spacing=item_spacing(ctx)
  local width=math.max(0,(select(1,available(ctx))-spacing)/2)
  if disabled_button(ctx,state,'Delete all caches'..'##cache_delete_all','important',not active,width,RESET_BUTTON_H) then
    s.confirm={kind='maintenance_all'}
  end
  r.ImGui_SameLine(ctx,0,spacing)
  if disabled_button(ctx,state,'Delete unused caches'..'##cache_delete_unused','important',not active,width,RESET_BUTTON_H) then
    s.confirm={kind='maintenance_unused'}
  end
  item_tooltip(ctx,'현재 선택하지 않은 DB까지 모두 확인하여\n어떤 DB에서도 참조하지 않는 캐시를 삭제합니다.\n\nDB에 등록된 파일은 드라이브 연결이 끊겨 있어도\n캐시를 유지합니다.')
  if s.maintenance then
    r.ImGui_TextWrapped(ctx,'Cleaning caches in the background...')
    if r.ImGui_Button(ctx,'Stop cleanup##jkk_cache_stop') then s.pending={kind='stop_maintenance'} end
  elseif status.active then
    r.ImGui_TextWrapped(ctx,'Cleaning caches in the background...')
    if r.ImGui_Button(ctx,'Stop cleanup##jkk_quota_stop') then s.pending={kind='stop_policy'} end
  elseif s.notice and s.notice~='' then
    r.ImGui_TextWrapped(ctx,s.notice)
  end
  if state.cache_policy_error then
    r.ImGui_TextWrapped(ctx,'Cache policy stopped due to an error: '..tostring(state.cache_policy_error))
  end
end
-- Truncate from the middle on UTF-8 character boundaries, preserving both
-- the drive/root and the useful right-hand end of the user_data path.
local function middle_ellipsis(ctx,text,max_width)
  if label_width(ctx,text)<=max_width then return text,false end
  local chars={}
  if utf8 and utf8.codes then
    local ok=pcall(function()
      for _,cp in utf8.codes(text) do chars[#chars+1]=utf8.char(cp) end
    end)
    if not ok then chars={} end
  end
  if #chars==0 then
    for ch in text:gmatch('.') do chars[#chars+1]=ch end
  end
  local lo,hi,best=0,#chars,'...'
  while lo<=hi do
    local keep=math.floor((lo+hi)/2)
    local left=math.ceil(keep*0.46)
    local right=keep-left
    local a=table.concat(chars,'',1,left)
    local b=right>0 and table.concat(chars,'',#chars-right+1,#chars) or ''
    local candidate=a..'...'..b
    if label_width(ctx,candidate)<=max_width then
      best=candidate;lo=keep+1
    else hi=keep-1 end
  end
  return best,true
end

-- Controlled, opt-in settings reset. Read-only overview during drawing;
-- actual request file is written only after Settings has ended.
local function draw_user_data(ctx,state,s)
  local r=reaper
  align_text_to_controls(ctx)
  heading(ctx,state,'USER DATA')
  if state.user_data_dir then
    local spacing=item_spacing(ctx)
    r.ImGui_SameLine(ctx,0,spacing)
    local max_w=math.max(0,select(1,available(ctx))-2)
    if max_w>=label_width(ctx,'...') then
      local full='user_data: '..tostring(state.user_data_dir)
      local display,truncated=middle_ellipsis(ctx,full,max_w)
      if type(r.ImGui_SetCursorPosX)=='function' then
        r.ImGui_SetCursorPosX(ctx,right_start(ctx,label_width(ctx,display)))
      end
      align_text_to_controls(ctx)
      if type(r.ImGui_TextDisabled)=='function' then r.ImGui_TextDisabled(ctx,display)
      else r.ImGui_Text(ctx,display) end
      if truncated then item_tooltip(ctx,full) end
      context_copy_path(ctx,'##jkk_user_data_copy_path',state.user_data_dir)
    end
  end
  local pending=s._user_reset_pending or {}
  if #pending>0 then
    r.ImGui_TextWrapped(ctx,T('Reset scheduled for next launch: ')..table.concat(pending,', '))
    if r.ImGui_Button(ctx,'Cancel scheduled reset##jkk_reset_cancel_staged') then
      s.pending={kind='cancel_user_reset'}
    end
  end
  local flags=flag({'ScrollY','NoHostExtendY','BordersInnerH','BordersInnerV','NoResize','NoSavedSettings','SizingStretchProp'})
  local table_height=s.user_table_height or 160
  -- 하단 여백이 생기지 않도록 남은 높이를 정확히 테이블에 할당 (테이블과 버튼 사이 간격 8px만 유지)
  if type(r.ImGui_GetCursorPosY)=='function' and type(r.ImGui_GetContentRegionAvail)=='function' then
    local _,free_h=available(ctx)
    if free_h and free_h==free_h and free_h>=MIN_TABLE_H+RESET_BUTTON_H+8 then
      table_height=math.max(MIN_TABLE_H,free_h-RESET_BUTTON_H-4)
    end
  end
  s.user_table_height=table_height
  if begin_table(ctx,'##jkk_user_data_groups',2,flags,table_height) then
    if type(r.ImGui_TableSetupColumn)=='function' then
      local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function'
        and r.ImGui_TableColumnFlags_WidthStretch() or 0
      r.ImGui_TableSetupColumn(ctx,'Settings group',stretch,1)
      r.ImGui_TableSetupColumn(ctx,'Reset scope',stretch,2)
      if type(r.ImGui_TableHeadersRow)=='function' then r.ImGui_TableHeadersRow(ctx) end
    end
    for _,group in ipairs(UserReset.GROUPS) do
      r.ImGui_TableNextRow(ctx)
      r.ImGui_TableSetColumnIndex(ctx,0)
      local value=s.reset_selection[group.id]==true
      local changed,selected=r.ImGui_Checkbox(ctx,' '..group.label..'##jkk_reset_'..group.id,value)
      if changed then
        if ctrl_down(ctx) then
          if selected then
            for _,g in ipairs(UserReset.GROUPS) do s.reset_selection[g.id]=true end
          else s.reset_selection={} end
        else s.reset_selection[group.id]=selected or nil end
      end
      r.ImGui_TableSetColumnIndex(ctx,1)
      local description=RESET_DESCRIPTIONS[group.id] or group.description
      r.ImGui_Text(ctx,group.id=='cache_prefs' and description or T(description))
    end
    end_table(ctx)
  else
    for _,group in ipairs(UserReset.GROUPS) do
      local changed,selected=r.ImGui_Checkbox(ctx,' '..group.label..'##jkk_reset_'..group.id,
        s.reset_selection[group.id]==true)
      if changed then
        if ctrl_down(ctx) then
          if selected then for _,g in ipairs(UserReset.GROUPS) do s.reset_selection[g.id]=true end
          else s.reset_selection={} end
        else s.reset_selection[group.id]=selected or nil end
      end
    end
  end
end

local function draw_reset_footer(ctx,state,s)
  local r=reaper
  local picked=0
  for _,group in ipairs(UserReset.GROUPS) do
    if s.reset_selection[group.id] then picked=picked+1 end
  end
  if type(r.ImGui_GetCursorPosY)=='function' and type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+(8-item_spacing(ctx)))
  end
  local _,rem_h=available(ctx)
  local btn_h=(rem_h and rem_h>0 and rem_h>=RESET_BUTTON_H) and rem_h or RESET_BUTTON_H

  if disabled_button(ctx,state,'Reset selected on next launch##jkk_user_reset',
      'confirm',picked>0,math.max(180,select(1,available(ctx))),34) then
    if picked==0 then set_notice(s,T('Select at least one settings group to reset.'))
    else
      local ids={}
      for _,group in ipairs(UserReset.GROUPS) do
        if s.reset_selection[group.id] then ids[#ids+1]=group.label end
      end
      local snapshot={}
      for id,v in pairs(s.reset_selection) do if v then snapshot[id]=true end end
      s.confirm={kind='reset_user_data',count=picked,groups=ids,selected=snapshot}
    end
  end
end

function M.draw(ctx,state,model)
  local r=reaper
  local s=ui_state(state)
  s.model=model
  local staged=state.user_data_dir and UserReset.read_pending(state.user_data_dir) or {}
  s._user_reset_pending=type(staged)=='table' and staged or {}
  heading(ctx,state,'SPECTROGRAM CACHE')
  quota_controls(ctx,state,s)
  r.ImGui_Separator(ctx)
  draw_user_data(ctx,state,s)
  draw_reset_footer(ctx,state,s)
end

-- Render inside Settings so the confirmation is a nested modal.
-- Callbacks queue the action for after_window.
function M.draw_confirmation(ctx,state)
  local s=state._cache_settings_tab
  local c=s and s.confirm
  if not c then return end
  local opts={
    apply_policy={'Clean up Cache?','Clean up '..tostring(c.count)..' LRU caches?',
      'Cache usage and ownership will be revalidated before deletion.','Clean up'},
    maintenance_all={'Delete All Caches?','Delete all JKK spectrogram caches?',
      'Audio files, databases and settings are kept. Caches are rebuilt when needed.','Delete'},
    maintenance_unused={'Delete Unused Caches?','Delete caches not referenced by any database?',
      'All databases are checked. Caches referenced by another database are kept.','Delete'},
    reset_user_data={'Reset User Data?','Reset '..tostring(c.count)..T(' selected User Data groups?'),
      T('JKK closes after confirmation. Backup and reset occur on next launch.'),'Reset'},
  }
  local spec=opts[c.kind]
  if not spec then s.confirm=nil;return end
  ConfirmDialog.draw(ctx,state,{
    id='jkk_settings_cache_confirmation',title=spec[1],
    question=spec[2],note=spec[3],action_label=spec[4],
    on_delete=function()
      s.pending=c
      s.confirm=nil
    end,
    on_cancel=function() s.confirm=nil end,
  })
end

-- Called after the browser's ImGui_End, because dialog APIs and filesystem
-- changes must not run while a native ImGui BeginTable/Begin window is active.
local function invalidate_deleted(state,job)
  if #job.sources==0 then return end
  local ok,Engine=pcall(require,'visualizer.core.engine')
  if ok and type(Engine.invalidate_spectrogram_memory)=='function' then
    pcall(Engine.invalidate_spectrogram_memory,job.sources)
  end
  local viz=state.visualizer
  for _,source in ipairs(job.sources) do
    if viz and Manager.normalize(viz.path)==Manager.normalize(source) then
      if viz.spectrogram then
        local good,Spec=pcall(require,'visualizer.spectrogram.spectrogram')
        if good then pcall(Spec.close,viz.spectrogram) end
      end
      viz.spectrogram=nil;viz.spectrogram_key=nil;viz.spectrogram_memory_key=nil
      state.visualizer_last_view_key=nil;state.visualizer_spec_ready_at=nil
      break
    end
  end
  job.sources={}
end
function M.after_window(state)
  local s=state._cache_settings_tab
  if not s then return end
  if s.preview_load and not busy(state) then
    Manager.inventory_tick(s.preview_load,36)
    if s.preview_load.done then
      s.preview=Policy.plan(s.preview_load.inventory,Policy.settings(state),{
        protect_source=state.visualizer and state.visualizer.path,
        protect_cache=Registry.latest_saved()})
      s.preview_mib=Policy.settings(state).max_mib
      s.preview_load=nil;s.notice=''
    end
  end
  if s.pending and s.pending.kind=='stop_policy' then
    Policy.cancel(state);s.pending=nil;s.notice='Cache cleanup stopped.';return
  end
  if s.pending and s.pending.kind=='stop_maintenance' then
    if s.maintenance then
      invalidate_deleted(state,s.maintenance)
      Manager.close_maintenance(s.maintenance);s.maintenance=nil
    end
    s.pending=nil;set_notice(s,'Cache cleanup stopped.');return
  end
  if s.maintenance and not busy(state) then
    local job=s.maintenance
    local done=Manager.maintenance_tick(job,8)
    invalidate_deleted(state,job)
    if done then
      s.maintenance=nil
      set_notice(s,job.error and ('Cache cleanup failed: '..job.error)
        or string.format('Cache cleanup finished: %d deleted, %d skipped, %d failed.',job.deleted,job.skipped,job.failed))
      if job.error then state.notice=s.notice end
    end
  end
  if not s.pending then return end
  local request=s.pending;s.pending=nil
  local r=reaper
  if s.maintenance or busy(state) then
    set_notice(s,'Finish or cancel the active scan or database operation before proceeding.')
    return
  end
  local function apply()
    if request.kind=='dry_run' then
      local ok,err=Registry.flush()
      if not ok then return 'Cache check failed: '..tostring(err) end
      local job,err=Manager.begin_inventory()
      if not job then return 'Cache check failed: '..tostring(err) end
      s.preview=nil;s.preview_load=job
      return 'Checking cache usage...'
    elseif request.kind=='apply_policy' then
      if not s.preview or s.preview_mib~=Policy.settings(state).max_mib then return 'Run Dry Run again before cleanup.' end
      local ok,err=Policy.request_manual(state)
      if not ok then return 'Cache cleanup failed: '..tostring(err) end
      s.preview=nil
      return 'Cleaning caches in the background...'
    elseif request.kind=='maintenance_all' or request.kind=='maintenance_unused' then
      local job,err=Manager.begin_maintenance(request.kind=='maintenance_all' and 'all' or 'unused',s.model,state.user_data_dir)
      if not job then return 'Cache cleanup failed: '..tostring(err) end
      s.maintenance=job
      s.preview=nil
      if type(r.atexit)=='function' then
        r.atexit(function() if s.maintenance then Manager.close_maintenance(s.maintenance) end end)
      end
      return 'Cleaning caches in the background...'
    elseif request.kind=='cancel_user_reset' then
      local ok,err=UserReset.cancel_staged(state.user_data_dir)
      if not ok then return T('Could not cancel the scheduled reset: ')..tostring(err) end
      return T('Scheduled reset cancelled. Current settings are unchanged.')
    elseif request.kind=='reset_user_data' then
      local groups,err=UserReset.stage(state.user_data_dir,request.selected or {})
      if not groups then return T('Could not schedule the settings reset: ')..reset_error(err) end
      -- Let the main app exit via its ordinary state.open shutdown path.
      -- This occurs after Settings has ended, so no ImGui frame is interrupted.
      state.open=false
      return 'Reset scheduled ('..#groups..T(' groups). Closing JKK Media Browser. A backup and reset will run on next launch.')
    end
    return 'Unknown cache operation.'
  end
  local ok,message=pcall(apply)
  set_notice(s,ok and message or ('Cache action failed: '..tostring(message)))
  if not ok or (type(message)=='string' and
      (message:lower():find('failed',1,true) or message:lower():find('error',1,true))) then
    state.notice=s.notice
  end
end
return M
