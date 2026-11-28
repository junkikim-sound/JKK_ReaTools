-- @noindex
-- JKK Media Browser v2.8.23: cross-window mouse drop into REAPER Arrange.
-- This is NOT an OLE/OS file drop: JS_ReaScriptAPI detects global mouse
-- v2.8.45: optional JS_LICE/JS_Composite projection over REAPER Arrange.
-- It is a custom translucent placement indicator, NOT Explorer's OLE ghost.
-- release, SWS identifies the arrange lane/time, and daw_transfer.lua creates
-- native editable REAPER media items at that exact project position.
local M={}
local Transfer=require('ui.actions.daw_transfer')
local NativeDrag=require('ui.actions.native_file_drag')
local MIN_DRAG_PX=8
local PREVIEW_MAX_WIDTH=4096
local PREVIEW_MAX_HEIGHT=300
local function clear_preview(state,r)
  local visual=state and state.arrange_drop_preview
  if not visual then return end
  state.arrange_drop_preview=nil
  r=r or reaper
  -- Unlink BEFORE releasing the bitmap: REAPER may repaint asynchronously.
  if visual.window and visual.bitmap and type(r.JS_Composite_Unlink)=='function' then
    pcall(r.JS_Composite_Unlink,visual.window,visual.bitmap,true)
  end
  if visual.bitmap and type(r.JS_LICE_DestroyBitmap)=='function' then
    pcall(r.JS_LICE_DestroyBitmap,visual.bitmap)
  end
end
M.clear_preview=clear_preview

local function preview_api(r)
  for _,name in ipairs({
    'GetMainHwnd','JS_Window_FindChildByID','JS_Window_GetClientRect',
    'JS_LICE_CreateBitmap','JS_LICE_DestroyBitmap','JS_LICE_Clear',
    'JS_LICE_FillRect','JS_Composite','JS_Composite_Unlink','GetHZoomLevel'
  }) do
    if type(r[name])~='function' then return false end
  end
  return true
end

local function preview_duration(entries,mode)
  local sum,max_duration=0,0
  for _,entry in ipairs(entries or {}) do
    local seconds=tonumber(entry.end_time) and tonumber(entry.start_time)
      and (entry.end_time-entry.start_time) or tonumber(entry.duration) or 1
    local rate=tonumber(entry.playrate) or 1
    seconds=math.max(0.01,seconds)/math.max(0.01,rate)
    sum=sum+seconds
    max_duration=math.max(max_duration,seconds)
  end
  if mode=='stack_existing' or mode=='stack_new' then return max_duration end
  return sum
end
M.preview_duration=preview_duration

-- Values are in Arrange child-window CLIENT pixels. Pure function so we can
-- regression-test snapping, negative-monitor coordinates and clipping.
function M.preview_rect(target,entry_seconds,pixels_per_second,client,mouse_x,mouse_y,track_y,track_h)
  if not (target and client and target.raw_position and target.position and
      type(pixels_per_second)=='number' and pixels_per_second>0 and
      pixels_per_second<1000000) then return nil end
  local left,top,right,bottom=client.left,client.top,client.right,client.bottom
  if not (left and top and right and bottom and right>left and bottom>top) then return nil end
  local x=(mouse_x-left)+(target.position-target.raw_position)*pixels_per_second
  local w=math.max(8,(tonumber(entry_seconds) or 1)*pixels_per_second)
  local x1=math.max(0,math.floor(x+0.5))
  local x2=math.min(right-left,math.floor(x+w+0.5))
  if x2<=x1 then return nil end
  local y=track_y and track_y-top or (mouse_y-top-15)
  local h=track_h or 46
  local y1=math.max(0,math.floor(y+0.5))
  local y2=math.min(bottom-top,math.floor(y+h+0.5))
  if y2<=y1 then return nil end
  return {x=x1,y=y1,w=x2-x1,h=y2-y1}
end

-- Only use an OS-level visual overlay when the optional JS_ReaScriptAPI
-- compositing backend is present. No fake project items, time selections,
-- cursor changes or Undo entries are created for a preview.
local function draw_preview(state,r,target,drag,x,y)
  if state._arrange_preview_failed or not preview_api(r) then
    clear_preview(state,r);return
  end
  local ok,err=pcall(function()
    local main=r.GetMainHwnd()
    if not main then clear_preview(state,r);return end
    local window=r.JS_Window_FindChildByID(main,1000)
    if not window then clear_preview(state,r);return end
    local valid,left,top,right,bottom=r.JS_Window_GetClientRect(window)
    if not valid then clear_preview(state,r);return end
    local mode=Transfer.mode_for_selection(state,#drag.items)
    if not target.track then mode='stack_new' end
    local duration=preview_duration(drag.items,mode)
    local zoom=r.GetHZoomLevel()
    local track_y,track_h
    if target.track and type(r.GetMediaTrackInfo_Value)=='function' then
      track_y=r.GetMediaTrackInfo_Value(target.track,'I_TCPSCREENY')
      track_h=r.GetMediaTrackInfo_Value(target.track,'I_TCPH')
      if type(track_y)~='number' or type(track_h)~='number' or
          track_h<6 then track_y,track_h=nil,nil end
    end
    local rect=M.preview_rect(target,duration,zoom,
      {left=left,top=top,right=right,bottom=bottom},x,y,track_y,track_h)
    if not rect then clear_preview(state,r);return end
    -- Keep the bitmap bounded even for very long sounds / very tall lanes.
    local w,h=math.min(rect.w,PREVIEW_MAX_WIDTH),math.min(rect.h,PREVIEW_MAX_HEIGHT)
    local visual=state.arrange_drop_preview
    if visual and (visual.window~=window or visual.width~=w or visual.height~=h) then
      clear_preview(state,r);visual=nil
    end
    if not visual then
      local bitmap=r.JS_LICE_CreateBitmap(true,w,h)
      if not bitmap then return end
      visual={window=window,bitmap=bitmap,width=w,height=h}
      state.arrange_drop_preview=visual
      r.JS_LICE_Clear(bitmap,0x00000000)
      r.JS_LICE_FillRect(bitmap,0,0,w,h,0x60A9D4,0.20,'COPY')
      if w>=4 and h>=4 then
        local border=0x79D8FF
        r.JS_LICE_FillRect(bitmap,0,0,w,2,border,0.88,'COPY')
        r.JS_LICE_FillRect(bitmap,0,h-2,w,2,border,0.88,'COPY')
        r.JS_LICE_FillRect(bitmap,0,0,2,h,border,0.88,'COPY')
        r.JS_LICE_FillRect(bitmap,w-2,0,2,h,border,0.88,'COPY')
      end
    end
    local success=r.JS_Composite(window,rect.x,rect.y,rect.w,rect.h,
      visual.bitmap,0,0,visual.width,visual.height,true)
    if type(success)=='number' and success<=0 then
      clear_preview(state,r)
      state._arrange_preview_failed=true
    end
  end)
  if not ok then
    clear_preview(state,r)
    state._arrange_preview_failed=true -- disable broken optional backend for run
    state._arrange_preview_error=tostring(err)
  end
end
local function mouse_down(r)
  local ok,mask=pcall(r.JS_Mouse_GetState,1)
  return ok and type(mask)=='number' and (mask & 1)~=0
end
local function mouse_pos(r)
  if type(r.GetMousePosition)~='function' then return nil end
  local ok,x,y=pcall(r.GetMousePosition)
  if ok and type(x)=='number' and type(y)=='number' then return x,y end
  return nil
end
function M.available(r)
  r=r or reaper
  return type(r.JS_Mouse_GetState)=='function' and
    type(r.GetMousePosition)=='function' and
    type(r.BR_GetMouseCursorContext)=='function' and
    type(r.BR_GetMouseCursorContext_Position)=='function' and
    (type(r.BR_GetMouseCursorContext_Track)=='function' or
     type(r.GetTrackFromPoint)=='function') and
    type(r.PCM_Source_CreateFromFile)=='function' and
    type(r.AddMediaItemToTrack)=='function'
end
-- A drag can be tracked when either the emulated Arrange drop (SWS + JS) or
-- the native file-drag extension (+ JS mouse state) is available.
function M.can_arm(r)
  r=r or reaper
  return M.available(r) or (NativeDrag.available(r) and type(r.JS_Mouse_GetState)=='function'
    and type(r.GetMousePosition)=='function')
end
function M.arm(state,entries,r)
  r=r or reaper
  if state.arrange_drag or not M.can_arm(r) or not mouse_down(r) or #entries==0 then return false end
  local x,y=mouse_pos(r)
  if not x then return false end
  -- Freeze the file list now: Ctrl/Shift selection can change on release.
  local snapshot={}
  for _,entry in ipairs(entries) do
    local copy={}
    for k,v in pairs(entry) do copy[k]=v end
    snapshot[#snapshot+1]=copy
  end
  state.arrange_drag={items=snapshot,start_x=x,start_y=y,moved=false}
  return true
end
function M.cancel(state,r)
  clear_preview(state,r)
  state.arrange_drag=nil
end
-- Require the SWS context to SAY 'arrange'. Native GetTrackFromPoint alone
-- also accepts TCP, FX windows, and floating panels, which is unsafe.
function M.drop_target(r)
  if type(r.BR_GetMouseCursorContext)~='function' then return nil end
  local ok,window=pcall(r.BR_GetMouseCursorContext)
  if not ok or window~='arrange' then return nil end
  local pos_ok,pos=pcall(r.BR_GetMouseCursorContext_Position)
  local raw_pos=pos
  if not pos_ok or type(pos)~='number' or pos~=pos or pos<0 or pos==math.huge then return nil end
  local track=nil
  if type(r.BR_GetMouseCursorContext_Track)=='function' then
    local found,t=pcall(r.BR_GetMouseCursorContext_Track)
    if found then track=t end
  end
  if not track and type(r.GetTrackFromPoint)=='function' then
    local x,y=mouse_pos(r)
    if x then
      local found,t=pcall(r.GetTrackFromPoint,x,y)
      if found then track=t end
    end
  end
  -- Empty space below the last track is a valid Arrange drop zone. Do not
  -- silently redirect it to an unrelated selected track; the caller creates
  -- new tracks at the end of the project instead.
  if track and type(r.ValidatePtr2)=='function' then
    local valid,yes=pcall(r.ValidatePtr2,0,track,'MediaTrack*')
    if not valid or not yes then return nil end
  end
  -- Respect REAPER's Arrange snap toggle; don't modify the edit cursor.
  if type(r.GetToggleCommandState)=='function' and
      type(r.SnapToGrid)=='function' then
    local success,snap=pcall(r.GetToggleCommandState,1157)
    if success and snap==1 then
      local snapped,t=pcall(r.SnapToGrid,0,pos)
      if snapped and type(t)=='number' and t>=0 then pos=t end
    end
  end
  return {track=track,position=pos,raw_position=raw_pos}
end
function M.tick(state,r)
  local drag=state.arrange_drag
  if not drag then return false end
  r=r or reaper
  if not M.can_arm(r) then M.cancel(state);return false end
  local x,y=mouse_pos(r)
  if x and ((x-drag.start_x)^2+(y-drag.start_y)^2)>=MIN_DRAG_PX^2 then
    drag.moved=true
  end
  if mouse_down(r) then
    -- Windows + reaper_jkk_filedrag: once a plain-file drag LEAVES the browser
    -- window, hand it to a real OS file drag (drop on plugins, Explorer,
    -- Arrange...). Inside the window the ReaImGui drag (Collections) stays.
    if drag.moved and NativeDrag.available(r) and NativeDrag.all_plain(drag.items)
        and NativeDrag.cursor_outside_browser(state,r) then
      NativeDrag.request(state,drag.items)
      M.cancel(state,r)
      return false
    end
    if drag.moved and M.available(r) then
      local target=M.drop_target(r)
      if target and x then draw_preview(state,r,target,drag,x,y)
      else clear_preview(state,r) end
    end
    return false
  end
  M.cancel(state,r)
  if not drag.moved then return false end -- a normal click, not a drag
  if not M.available(r) then return false end -- native-only setup: nothing to emulate
  local target=M.drop_target(r)
  if not target then return false end -- internal Collections drag or canceled
  local count=#drag.items
  local mode=Transfer.mode_for_selection(state,count)
  if not Transfer.MODES[mode] then mode='selected_track' end
  if not target.track then mode='stack_new' end -- empty Arrange: create lanes
  local ok,message=Transfer.insert_many(drag.items,mode,r,target)
  state.notice=message
  return ok
end
return M
