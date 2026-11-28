-- @noindex
-- Keep portable window geometry valid across monitor changes and corrupted sessions.
local M = {MIN_WIDTH=1120, MIN_HEIGHT=850, DEFAULT_WIDTH=1200, DEFAULT_HEIGHT=900}
local function finite(v)
  v=tonumber(v)
  return v and v==v and v~=math.huge and v~=-math.huge and v or nil
end
local function bound(v, minimum, maximum, fallback)
  v=finite(v) or fallback
  return math.max(minimum,math.min(maximum,v))
end
function M.size(w,h)
  return bound(w,M.MIN_WIDTH,4000,M.DEFAULT_WIDTH),bound(h,M.MIN_HEIGHT,3000,M.DEFAULT_HEIGHT)
end
function M.restore(state,saved)
  -- A previous computer may have saved maximized=true or a 4K-sized
  -- geometry. Start windowed; retain the last normal-sized rectangle.
  saved=type(saved)=='table' and saved or {}
  local source=(saved.maximized==true and type(saved.window_restore)=='table')
    and saved.window_restore or saved
  state.maximized=false
  -- The first safe Begin uses the saved normal rectangle. Once the browser
  -- viewport is stable, the app reapplies maximization on THIS computer's
  -- monitor rather than replaying foreign monitor dimensions.
  state._reopen_maximized=saved.maximized==true
  state.restore_window_next=false
  state.window_width,state.window_height=M.size(source.w or source.window_width,source.h or source.window_height)
  local x,y=finite(source.x or source.window_x),finite(source.y or source.window_y)
  state.window_x=(x and math.abs(x)<20000) and x or nil
  state.window_y=(y and math.abs(y)<20000) and y or nil
  state.window_restore=nil
end
function M.fit(x,y,w,h,left,top,right,bottom)
  w,h=M.size(w,h)
  if not (finite(left) and finite(top) and finite(right) and finite(bottom))
      or right<=left or bottom<=top then return x,y,w,h end
  local area_width,area_height=right-left,bottom-top
  -- A 4K saved rectangle must not hide on a 1080p/720p computer.
  -- Extremely small screens may not fit the minimum; use the reduced
  -- three-panel layout when possible and a safe placeholder otherwise.
  -- On small monitors do not invent a minimum larger than their work area.
  w=math.min(w,math.max(400,area_width-20))
  h=math.min(h,math.max(300,area_height-20))
  x=bound(x,left,right-80,left+25)
  x=math.min(x,math.max(left,right-w))
  y=bound(y,top,bottom-60,top+25)
  y=math.min(y,math.max(top,bottom-h))
  return x,y,w,h
end
-- A saved window can be from a much larger screen (or an off-screen monitor).
-- If the rectangle is invalid on the CURRENT display, launch centered at a
-- portable default rather than using the old size or waiting for an error.
-- The original layout/session settings are intentionally left untouched.
-- On a multi-monitor setup GetMainViewport often describes the primary
-- screen, even when the last browser window was on another monitor. Resolve
-- the monitor containing the saved rectangle before deciding it is off-screen.
-- my_getViewport is a native REAPER API (JS fallback is optional).
function M.saved_monitor(state,primary,r)
  local x,y=finite(state.window_x),finite(state.window_y)
  local w,h=finite(state.window_width),finite(state.window_height)
  if not(x and y and w and h) or w<100 or h<100 then return primary end
  local function coverage(work)
    if type(work)~='table' then return 0 end
    local l,t,ww,hh=finite(work.x),finite(work.y),finite(work.w),finite(work.h)
    if not(l and t and ww and hh) or ww<=0 or hh<=0 then return 0 end
    local ix=math.max(0,math.min(x+w,l+ww)-math.max(x,l))
    local iy=math.max(0,math.min(y+h,t+hh)-math.max(y,t))
    return (ix*iy)/(w*h)
  end
  if coverage(primary)>=0.7 then return primary end
  r=r or reaper or {}
  local monitor
  local function try(fn)
    if type(fn)~='function' then return nil end
    local ok,l,t,rr,b=pcall(fn,x,y,x+w,y+h,x,y,x+w,y+h,true)
    if ok and finite(l) and finite(t) and finite(rr) and finite(b)
        and rr>l and b>t then return {x=l,y=t,w=rr-l,h=b-t} end
    return nil
  end
  monitor=try(r.my_getViewport)
  if not monitor then
    -- JS_Window_GetViewportFromRect has a different signature.
    local fn=r.JS_Window_GetViewportFromRect
    if type(fn)=='function' then
      local ok,l,t,rr,b=pcall(fn,x,y,x+w,y+h,true)
      if ok and finite(l) and finite(t) and finite(rr) and finite(b)
        and rr>l and b>t then monitor={x=l,y=t,w=rr-l,h=b-t} end
    end
  end
  -- Reject a nearest-monitor answer when the saved rectangle is genuinely
  -- unreachable. It then safely falls back to the primary viewport.
  if coverage(monitor)>=0.3 then return monitor end
  return primary
end
function M.startup_fit(state,work)
  if type(work)~='table' then return false end
  local l,t=finite(work.x),finite(work.y)
  local ww,hh=finite(work.w),finite(work.h)
  if not(l and t and ww and hh) or ww<200 or hh<200 then return false end
  local width,height=M.size(state.window_width,state.window_height)
  local x,y=finite(state.window_x),finite(state.window_y)
  local oversized=width>ww-14 or height>hh-14
  -- Slightly off-screen is normal for hand-positioned windows. Keep the
  -- user's chosen dimensions and merely clamp the position into reach.
  local visible_fraction=0
  if x and y then
    local iw=math.max(0,math.min(x+width,l+ww)-math.max(x,l))
    local ih=math.max(0,math.min(y+height,t+hh)-math.max(y,t))
    visible_fraction=(iw*ih)/(width*height)
  end
  local unreachable=not x or not y or visible_fraction<0.30
  if unreachable or oversized then
    local dw,dh=M.size(nil,nil)
    width=math.min(dw,math.max(400,ww-20))
    height=math.min(dh,math.max(300,hh-20))
    x=l+math.max(0,math.floor((ww-width)/2))
    y=t+math.max(0,math.floor((hh-height)/2))
  end
  x,y,width,height=M.fit(x,y,width,height,l,t,l+ww,t+hh)
  local changed=unreachable or oversized
     or x~=state.window_x or y~=state.window_y
     or width~=state.window_width or height~=state.window_height
  state.window_x,state.window_y=x,y
  state.window_width,state.window_height=width,height
  return changed
end

function M.minimum(work)
  -- Normal displays get a strict resize floor. Smaller monitors take the
  -- largest available work-area size and fall back to the safe compact view.
  local w,h=M.MIN_WIDTH,M.MIN_HEIGHT
  if type(work)=='table' and finite(work.w) and finite(work.h) then
    w=math.min(w,math.max(400,work.w-20))
    h=math.min(h,math.max(300,work.h-20))
  end
  return math.floor(w),math.floor(h)
end
-- ReaImGui native SetNextWindow* calls reject nil and NaN coordinates.
-- A fresh splash can finish before the first viewport becomes valid, so
-- window X/Y may legitimately be absent even when W/H are already known.
-- Do not synthesize a (0,0) desktop coordinate on mixed-DPI monitors.
-- Instead apply valid position/size independently and let ImGui choose its
-- own first position when the monitor is still unknown.
function M.apply_next_rect(r,ctx,target,condition)
  if type(target)~='table' then return false,false end
  local x,y=finite(target.x),finite(target.y)
  local w,h=finite(target.w),finite(target.h)
  local placed,sized=false,false
  if x and y and type(r.ImGui_SetNextWindowPos)=='function' then
    r.ImGui_SetNextWindowPos(ctx,x,y,condition)
    placed=true
  end
  if w and h and w>0 and h>0 and
      type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,w,h,condition)
    sized=true
  end
  return placed,sized
end
return M
