-- @noindex
-- A true cold-start splash (fresh Resident Core, including Full Exit + Launcher).
-- Warm resident Show never invokes launch(), so no splash on ordinary toggles.
-- The host is a separate fixed-size, non-movable ImGui window, not the browser.
local M={}
local LoadingView=require('ui.shell.startup_loading_view')
local ViewportSafe=require('ui.window.viewport_safe')
local active=false

function M.launch(start_app)
  active=true
  return start_app()
end
function M.finish() active=false end
function M.active() return active end
function M.progress_for(stage)
  stage=tostring(stage or ''):lower()
  if stage:find('facet',1,true) then return 0.90 end
  if stage:find('index',1,true) then return 0.75 end
  if stage:find('snapshot',1,true) or stage:find('restore',1,true) then return 0.55 end
  if stage:find('pars',1,true) or stage:find('file',1,true) then return 0.45 end
  if stage:find('discover',1,true) then return 0.20 end
  return 0.12
end
local function valid_work(work)
  return type(work)=='table' and type(work.x)=='number' and
    type(work.y)=='number' and type(work.w)=='number' and
    type(work.h)=='number' and work.w>=240 and work.h>=200
end
-- On a first frame the ImGui viewport handle may not yet validate. Use
-- REAPER's monitor work area with native-to-ImGui coordinate conversion,
-- never blindly mix native pixels with ReaImGui coordinates (multi-DPI).
local function mouse_monitor_work(ctx,r)
  if type(r.GetMousePosition)~='function' or
     type(r.my_getViewport)~='function' or
     type(r.ImGui_PointConvertNative)~='function' then return nil end
  local ok_m,mx,my=pcall(r.GetMousePosition)
  if not ok_m or type(mx)~='number' or type(my)~='number' then return nil end
  local ok,x,y,right,bottom=pcall(r.my_getViewport,mx,my,mx+1,my+1,mx,my,mx+1,my+1,true)
  if not ok or type(x)~='number' or type(y)~='number' or
     type(right)~='number' or type(bottom)~='number' or
     right<=x or bottom<=y then return nil end
  local a,ax,ay=pcall(r.ImGui_PointConvertNative,ctx,x,y,false)
  local b,bx,by=pcall(r.ImGui_PointConvertNative,ctx,right,bottom,false)
  if a and b and type(ax)=='number' and type(ay)=='number' and
    type(bx)=='number' and type(by)=='number' then
    return {x=math.min(ax,bx),y=math.min(ay,by),
      w=math.abs(bx-ax),h=math.abs(by-ay)}
  end
end
-- The MONITOR that contains REAPER's main window. ReaImGui's "main viewport"
-- is REAPER's main window itself, not the monitor: centering on it put the
-- splash off the screen center whenever REAPER was not maximized.
local function main_window_center_native(ctx,r)
  -- Preferred: REAPER's main HWND rectangle in native pixels (js_ReaScriptAPI).
  if type(r.GetMainHwnd)=='function' and type(r.JS_Window_GetRect)=='function' then
    local ok,okr,left,top,right,bottom=pcall(r.JS_Window_GetRect,r.GetMainHwnd())
    if ok and okr and type(left)=='number' and type(right)=='number' and right>left and bottom~=top then
      return (left+right)/2,(top+bottom)/2
    end
  end
  -- Fallback: ReaImGui's main viewport (= REAPER main window) converted to native.
  local main=ViewportSafe.rect(r,ctx,'main','full','ui/shell/startup_splash.lua:main_window')
  if not main then return nil end
  local ok_n,nx,ny=pcall(r.ImGui_PointConvertNative,ctx,main.x+main.w/2,main.y+main.h/2,true)
  if ok_n and type(nx)=='number' and type(ny)=='number' then return nx,ny end
  return nil
end
local function main_window_monitor_work(ctx,r)
  if type(r.my_getViewport)~='function' or
     type(r.ImGui_PointConvertNative)~='function' then return nil end
  local nx,ny=main_window_center_native(ctx,r)
  if not nx then return nil end
  local ok,x,y,right,bottom=pcall(r.my_getViewport,nx,ny,nx+1,ny+1,nx,ny,nx+1,ny+1,true)
  if not ok or type(x)~='number' or type(y)~='number' or
     type(right)~='number' or type(bottom)~='number' or
     right<=x or bottom<=y then return nil end
  local a,ax,ay=pcall(r.ImGui_PointConvertNative,ctx,x,y,false)
  local b,bx,by=pcall(r.ImGui_PointConvertNative,ctx,right,bottom,false)
  if a and b and type(ax)=='number' and type(ay)=='number' and
    type(bx)=='number' and type(by)=='number' then
    return {x=math.min(ax,bx),y=math.min(ay,by),w=math.abs(bx-ax),h=math.abs(by-ay)}
  end
end
function M.geometry(ctx,r,state)
  r=r or reaper
  local w,h=LoadingView.window_size()
  -- Monitor lock is chosen once, on the first valid cold-start frame.
  -- Moving the cursor to the other monitor never re-anchors the splash.
  -- Always the center of the MONITOR that REAPER's main window is on.
  -- (state.window_monitor_work is not used here: it may hold REAPER's window
  -- rectangle instead of a monitor, which put the splash off-center.)
  local work=state and state._jkk_initial_monitor_work
  if not valid_work(work) then work=main_window_monitor_work(ctx,r) end
  if not valid_work(work) then work=mouse_monitor_work(ctx,r) end
  if not valid_work(work) then work=state and state.window_monitor_work end
  if not valid_work(work) then
    work=ViewportSafe.rect(r,ctx,'main','work','ui/shell/startup_splash.lua:main_monitor')
  end
  if valid_work(work) and state and not valid_work(state._jkk_initial_monitor_work) then
    state._jkk_initial_monitor_work={x=work.x,y=work.y,w=work.w,h=work.h}
  end
  if valid_work(work) then
    return {cx=work.x+work.w/2,cy=work.y+work.h/2,x=work.x+math.floor((work.w-w)/2),
      y=work.y+math.floor((work.h-h)/2),w=w,h=h,centered=true}
  end
  -- In the rare first frame with no supported monitor geometry, let ImGui
  -- place one frame; next frame retries and forces the monitor center.
  return {w=w,h=h,centered=false}
end
function M.begin_window(ctx,r,state)
  local geometry=M.geometry(ctx,r,state)
  local always=type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0
  if type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,geometry.w,geometry.h,always)
  end
  if geometry.centered and type(r.ImGui_SetNextWindowPos)=='function' then
    -- Center POINT + pivot 0.5: the actual window size can never shift it.
    r.ImGui_SetNextWindowPos(ctx,geometry.cx,geometry.cy,always,0.5,0.5)
  end
  if type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
    r.ImGui_SetNextWindowSizeConstraints(ctx,geometry.w,geometry.h,geometry.w,geometry.h)
  end
  local flags=0
  for _,name in ipairs({'ImGui_WindowFlags_NoTitleBar','ImGui_WindowFlags_NoMove',
       'ImGui_WindowFlags_NoResize','ImGui_WindowFlags_NoCollapse',
       'ImGui_WindowFlags_NoScrollbar','ImGui_WindowFlags_NoSavedSettings',
       'ImGui_WindowFlags_NoDocking'}) do
    if type(r[name])=='function' then flags=flags | r[name]() end
  end
  return 'JKK COLD START##jkk_standalone_splash',flags
end
function M.draw_first_frame(ctx,r,state)
  if not active then return false end
  local task=state and state.startup_task
  local stage=task and task.stage or 'Preparing database index'
  return LoadingView.draw(ctx,r,state,stage,M.progress_for(stage))
end
return M
