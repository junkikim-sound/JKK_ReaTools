-- @noindex
-- V7 Find in Project: explicit, bounded instance search. No background scan.
-- Exact normalized media path identity only; never infer copied originals.
local Indexer=require('database.search.indexer')
local ListClipper=require('ui.components.list_clipper')
local WindowChrome=require('ui.window.chrome')
local M={}
local BUDGET=180
local POPUP='Find in Project##jkk_usage_instances'
local function norm(s)
  local path=tostring(s or '')
  local windows=path:match('^%a:[/\\]') or path:match('^\\\\')
  return Indexer.normalize_path(path,package.config:sub(1,1)=='\\' or windows~=nil)
end
local function parent(path) return tostring(path or ''):match('^(.*)[/\\][^/\\]+$') end
local function source_path(r,take,dir)
  local src=r.GetMediaItemTake_Source and r.GetMediaItemTake_Source(take)
  if not src then return nil end
  if type(r.GetMediaSourceParent)=='function' then
    for _=1,12 do
      local next_src=r.GetMediaSourceParent(src)
      if not next_src or next_src==src then break end
      src=next_src
    end
  end
  local path=r.GetMediaSourceFileName and r.GetMediaSourceFileName(src)
  if type(path)~='string' or path=='' then return nil end
  if not path:match('^%a:[/\\]') and not path:match('^[/\\]') and dir then
    path=dir..package.config:sub(1,1)..path
  end
  return path
end
local function current_project(r)
  local project,filename=0,''
  if type(r.EnumProjects)=='function' then project,filename=r.EnumProjects(-1,'') end
  return project or 0,parent(filename),filename
end
function M.start(state,path)
  local r=reaper
  if type(path)~='string' or path=='' then return nil,'No source file selected' end
  if not (r and r.CountMediaItems and r.GetMediaItem and r.GetActiveTake) then
    return nil,'REAPER project item API is unavailable'
  end
  local project,dir,filename=current_project(r)
  state._find_usage={path=path,filename=path:match('[^/\\]+$') or path,
    match=norm(path),project=project,project_filename=filename,dir=dir,
    version=r.GetProjectStateChangeCount and r.GetProjectStateChangeCount(project) or nil,
    count=r.CountMediaItems(project),item=0,take_index=0,results={},complete=false,open=true,open_pending=true}
  return true
end
function M.tick(state)
  -- Snapshot modal ownership before drawing. ESC can close the modal later in
  -- this same frame; the browser must still treat that key as popup-owned.
  state._find_usage_modal_block_frame =
    state._find_usage ~= nil and state._find_usage.open ~= false or false
  local job=state._find_usage
  if not job or job.complete or not job.open or state._resident_hidden or state.open==false then return end
  local r=reaper
  local project,_,filename=current_project(r)
  if project~=job.project or filename~=job.project_filename or
      (job.version and r.GetProjectStateChangeCount and r.GetProjectStateChangeCount(project)~=job.version) then
    job.complete=true;job.error='Project changed during scan. Open Find in Project again.'
    return
  end
  local processed=0
  while processed<BUDGET and job.item<job.count do
    local item=r.GetMediaItem(job.project,job.item)
    local takes=(item and r.CountTakes and r.CountTakes(item)) or (item and 1 or 0)
    if takes==0 then job.item=job.item+1;job.take_index=0;processed=processed+1
    else
      while processed<BUDGET and job.take_index<takes do
        local take=(r.GetTake and r.GetTake(item,job.take_index)) or
          (job.take_index==0 and r.GetActiveTake(item))
        if take then
          local path=source_path(r,take,job.dir)
          if path and norm(path)==job.match then
            local track=r.GetMediaItemTrack and r.GetMediaItemTrack(item)
            local track_name='Track'
            if track and r.GetTrackName then
              local _,name=r.GetTrackName(track,'')
              if name and name~='' then track_name=name end
            end
            local take_name=r.GetTakeName and r.GetTakeName(take) or ''
            job.results[#job.results+1]={item=item,take=take,track=track,
              position=r.GetMediaItemInfo_Value and r.GetMediaItemInfo_Value(item,'D_POSITION') or 0,
              track_name=track_name or 'Track',take_name=take_name or ''}
          end
        end
        job.take_index=job.take_index+1;processed=processed+1
      end
      if job.take_index>=takes then job.item=job.item+1;job.take_index=0 end
    end
  end
  if job.item>=job.count then
    job.complete=true
    table.sort(job.results,function(a,b)return a.position<b.position end)
  end
end
local function time_label(sec)
  sec=math.max(0,tonumber(sec) or 0)
  return string.format('%02d:%02d.%02d',math.floor(sec/60),math.floor(sec%60),math.floor(sec%1*100))
end
function M.reveal(entry,project)
  local r=reaper
  if not entry or not entry.item then return nil,'Missing REAPER item' end
  if r.ValidatePtr2 and not r.ValidatePtr2(project,entry.item,'MediaItem*') then
    return nil,'The project item has changed. Search again.'
  end
  if r.SelectAllMediaItems then r.SelectAllMediaItems(project,false) end
  if r.SetMediaItemSelected then r.SetMediaItemSelected(entry.item,true) end
  if entry.track and r.SetOnlyTrackSelected then r.SetOnlyTrackSelected(entry.track) end
  -- A selected item may be inside one or more collapsed parent folders.
  -- Open ONLY its ancestors, then recalculate track geometry before scrolling.
  if entry.track and r.GetParentTrack and r.SetMediaTrackInfo_Value then
    local ancestor=r.GetParentTrack(entry.track)
    local guard=0
    while ancestor and guard<128 do
      r.SetMediaTrackInfo_Value(ancestor,'I_FOLDERCOMPACT',0)
      ancestor=r.GetParentTrack(ancestor)
      guard=guard+1
    end
    if r.TrackList_AdjustWindows then r.TrackList_AdjustWindows(false) end
  end
  local pos=math.max(0,tonumber(entry.position) or 0)
  if r.GetSet_ArrangeView2 then
    local start_pos,end_pos=r.GetSet_ArrangeView2(project,false,0,0,0,0)
    if type(start_pos)=='number' and type(end_pos)=='number' and end_pos>start_pos then
      local width=end_pos-start_pos
      local item_length=r.GetMediaItemInfo_Value and
        math.max(0,r.GetMediaItemInfo_Value(entry.item,'D_LENGTH') or 0) or 0
      local midpoint=pos+item_length*0.5
      local left=math.max(0,midpoint-width*0.5)
      r.GetSet_ArrangeView2(project,true,0,0,left,left+width)
    end
  end
  -- Preserve the centered Arrange viewport instead of auto-scrolling again.
  if r.SetEditCurPos2 then r.SetEditCurPos2(project,pos,false,false)
  elseif r.SetEditCurPos then r.SetEditCurPos(pos,false,false) end
  if r.Main_OnCommand and entry.track then r.Main_OnCommand(40913,0) end -- selected track into view
  -- Optional js_ReaScriptAPI: center the selected track in Arrange vertically.
  -- Fall back to REAPER's native "scroll selected track into view" action.
  if entry.track and r.GetMainHwnd and r.JS_Window_FindChildByID and
      r.JS_Window_GetClientRect and r.JS_Window_GetScrollInfo and
      r.JS_Window_SetScrollPos and r.GetMediaTrackInfo_Value then
    local ok=pcall(function()
      local arrange=r.JS_Window_FindChildByID(r.GetMainHwnd(),1000)
      if not arrange then return end
      local _,_,top,_,bottom=r.JS_Window_GetClientRect(arrange)
      local height=(bottom or 0)-(top or 0)
      local track_y=r.GetMediaTrackInfo_Value(entry.track,'I_TCPY')
      local track_h=r.GetMediaTrackInfo_Value(entry.track,'I_TCPH') or 0
      if height<=0 or not track_y or track_h<=0 then return end
      local _,scroll_pos=r.JS_Window_GetScrollInfo(arrange,'v')
      if type(scroll_pos)~='number' then return end
      local delta=math.floor(track_y+track_h*0.5-height*0.5)
      if math.abs(delta)>2 then
        r.JS_Window_SetScrollPos(arrange,'v',math.max(0,scroll_pos+delta))
      end
    end)
  end
  if r.UpdateArrange then r.UpdateArrange() end
  -- Unlike Source Reveal, this command explicitly asks to reveal a REAPER
  -- timeline item. Foreground REAPER so the actual selection is visible.
  local hwnd=r.GetMainHwnd and r.GetMainHwnd()
  if hwnd and type(r.JS_Window_SetForeground)=='function' then
    pcall(r.JS_Window_SetForeground,hwnd)
  end
  return true
end
-- Fixed-height auxiliary window, with horizontal resizing above a safe width.
-- The only scroll owner is the instances table, never the popup itself.
local MIN_W,INITIAL_W,FIXED_H,MAX_W=580,740,440,1360
-- EDIT HERE: instance table layout. POSITION fixed px; TRACK/TAKE use
-- flexible relative weights, filling the remaining width during resize.
local POSITION_W=112
local TRACK_WEIGHT=1.0
local TAKE_WEIGHT=1.35
local ROW_H=30
local TABLE_BOTTOM_MARGIN=9
local function close_usage(ctx,state,by_escape)
  local r=reaper
  -- Closing clears the job immediately, but the current ESC/click still
  -- belongs to this modal. Suppress *all* application shortcuts this frame.
  state._find_usage_modal_block_frame=true
  if by_escape then state._find_usage_escape_held=true end
  if state._find_usage then state._find_usage.open=false end
  state._find_usage=nil
  if type(r.ImGui_CloseCurrentPopup)=='function' then r.ImGui_CloseCurrentPopup(ctx) end
end
local function center_text(ctx,text,muted)
  local r=reaper
  local available=r.ImGui_GetContentRegionAvail and select(1,r.ImGui_GetContentRegionAvail(ctx)) or 0
  local x=r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx) or 0
  local w=r.ImGui_CalcTextSize and select(1,r.ImGui_CalcTextSize(ctx,text)) or #text*7
  if available>w and r.ImGui_SetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,x+(available-w)*0.5)
  end
  if muted and r.ImGui_TextDisabled then r.ImGui_TextDisabled(ctx,text)
  else r.ImGui_Text(ctx,text) end
end
local function table_flag(name)
  local func=reaper[name]
  return type(func)=='function' and func() or 0
end
function M.draw(ctx,state)
  local job=state._find_usage
  if not job then return end
  local r=reaper
  if job.open_pending and r.ImGui_OpenPopup then
    r.ImGui_OpenPopup(ctx,POPUP)
    job.open_pending=false
  end
  if type(r.ImGui_BeginPopupModal)~='function' then return end
  if r.ImGui_SetNextWindowSize then
    local cond=type(r.ImGui_Cond_Appearing)=='function' and r.ImGui_Cond_Appearing() or 0
    r.ImGui_SetNextWindowSize(ctx,INITIAL_W,FIXED_H,cond)
  end
  -- A fixed height prevents the modal from acquiring a second scrollbar.
  -- Horizontal resize remains possible, but cannot crush the table.
  if r.ImGui_SetNextWindowSizeConstraints then
    r.ImGui_SetNextWindowSizeConstraints(ctx,MIN_W,FIXED_H,MAX_W,FIXED_H)
  end
  local no_scroll=table_flag('ImGui_WindowFlags_NoScrollbar') |
    table_flag('ImGui_WindowFlags_NoScrollWithMouse')
  local visible,still_open=r.ImGui_BeginPopupModal(ctx,POPUP,true,WindowChrome.flags(no_scroll))
  if not visible then return end
  if still_open==false then
    close_usage(ctx,state)
    r.ImGui_EndPopup(ctx)
    return
  end
  local escape=type(r.ImGui_IsKeyPressed)=='function' and
    type(r.ImGui_Key_Escape)=='function' and
    r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
  if WindowChrome.header(ctx,'Find in Project','usage_instances',state) or escape then
    close_usage(ctx,state,escape)
    r.ImGui_EndPopup(ctx)
    return
  end
  -- Center only the descriptive elements; table columns remain left aligned.
  local filename=tostring(job.filename or '')
  if #filename>78 then filename=filename:sub(1,75)..'...' end
  center_text(ctx,'Source: '..filename,false)
  local count=#job.results
  local status=job.complete and string.format('%d instance(s)',count)
    or string.format('Scanning project: %d / %d items | %d matches',job.item,job.count,count)
  center_text(ctx,status,true)
  if job.error then center_text(ctx,job.error,true) end
  if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
  -- Do not fill the parent modal with a scrolling child: the TABLE itself
  -- scrolls. ScrollY confines its wheel and bar to the instance list.
  local avail=r.ImGui_GetContentRegionAvail and select(1,r.ImGui_GetContentRegionAvail(ctx)) or INITIAL_W
  local outer_width=math.max(0,avail-24)
  if r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+12)
  end
  local selected_entry
  local flags=table_flag('ImGui_TableFlags_ScrollY') |
    table_flag('ImGui_TableFlags_BordersOuter') |
    table_flag('ImGui_TableFlags_BordersInnerH') |
    table_flag('ImGui_TableFlags_RowBg') |
    table_flag('ImGui_TableFlags_SizingStretchProp')
  -- Both stripe colors are the same darker shade; no alternating row bands.
  local row_colors=0
  local row_bg=0x24272DFF
  if r.ImGui_PushStyleColor and r.ImGui_Col_TableRowBg and r.ImGui_Col_TableRowBgAlt then
    local bg=row_bg
    if r.ImGui_GetStyleColor and r.ImGui_Col_ChildBg then
      local c=r.ImGui_GetStyleColor(ctx,r.ImGui_Col_ChildBg())
      if type(c)=='number' then
        local red=(c>>24)&255;local green=(c>>16)&255;local blue=(c>>8)&255
        bg=((math.floor(red*0.80)<<24)|(math.floor(green*0.80)<<16)|
          (math.floor(blue*0.80)<<8)|255)
      end
    end
    row_bg=bg
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_TableRowBg(),bg)
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_TableRowBgAlt(),bg)
    row_colors=2
  end
  local _,remaining_h=r.ImGui_GetContentRegionAvail(ctx)
  local table_h=math.max(80,(tonumber(remaining_h) or 320)-TABLE_BOTTOM_MARGIN)
  local began=r.ImGui_BeginTable and r.ImGui_BeginTable(ctx,'##usage_instances_table',3,flags,outer_width,table_h)
  if began then
    local fixed=table_flag('ImGui_TableColumnFlags_WidthFixed')
    local stretch=table_flag('ImGui_TableColumnFlags_WidthStretch')
    r.ImGui_TableSetupColumn(ctx,'POSITION',fixed,POSITION_W)
    r.ImGui_TableSetupColumn(ctx,'TRACK',stretch,TRACK_WEIGHT)
    r.ImGui_TableSetupColumn(ctx,'TAKE',stretch,TAKE_WEIGHT)
    if r.ImGui_TableSetupScrollFreeze then r.ImGui_TableSetupScrollFreeze(ctx,0,1) end
    if r.ImGui_TableHeadersRow then r.ImGui_TableHeadersRow(ctx) end
    local span=table_flag('ImGui_SelectableFlags_SpanAllColumns')
    local function row(i)
      local entry=job.results[i]
      if not entry then return end
      r.ImGui_TableNextRow(ctx,0,ROW_H)
      if r.ImGui_TableSetBgColor and r.ImGui_TableBgTarget_RowBg0 then
        r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),row_bg)
      end
      r.ImGui_TableSetColumnIndex(ctx,0)
      if r.ImGui_GetCursorPosY and r.ImGui_SetCursorPosY then
        r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+3)
      end
      if r.ImGui_Selectable(ctx,time_label(entry.position)..'##usage_'..i,false,span,0,ROW_H-6) then
        selected_entry=entry
      end
      local function body(col,value)
        r.ImGui_TableSetColumnIndex(ctx,col)
        if r.ImGui_GetCursorPosY and r.ImGui_SetCursorPosY and r.ImGui_GetTextLineHeight then
          r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+
            math.max(0,(ROW_H-r.ImGui_GetTextLineHeight(ctx))*0.5))
        end
        r.ImGui_Text(ctx,value)
      end
      body(1,entry.track_name or 'Track')
      body(2,entry.take_name~='' and entry.take_name or '(unnamed take)')
    end
    if job.complete and count==0 then
      r.ImGui_TableNextRow(ctx,0,ROW_H)
      if r.ImGui_TableSetBgColor and r.ImGui_TableBgTarget_RowBg0 then
        r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),row_bg)
      end
      r.ImGui_TableSetColumnIndex(ctx,0)
      r.ImGui_TextDisabled(ctx,'No matching source in the active project')
    else
      if not ListClipper.is_valid(state._find_usage_clipper) and ListClipper.is_available() then
        state._find_usage_clipper=ListClipper.create(ctx)
      end
      if not ListClipper.draw(ctx,state._find_usage_clipper,count,ROW_H,row) then
        for i=1,count do row(i) end
      end
    end
    r.ImGui_EndTable(ctx)
  end
  if row_colors>0 and r.ImGui_PopStyleColor then r.ImGui_PopStyleColor(ctx,row_colors) end
  if selected_entry then
    local ok,err=M.reveal(selected_entry,job.project)
    if not ok then state.notice=err end
    close_usage(ctx,state)
  end
  r.ImGui_EndPopup(ctx)
end
return M
