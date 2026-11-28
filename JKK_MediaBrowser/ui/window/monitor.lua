-- @noindex
-- Find the actual OS monitor hosting JKK without dereferencing an invalid
-- ImGui_Viewport*. Convert its work rectangle using paired measurements of
-- the SAME browser window. Native screen pixels are not ImGui coordinates on
-- multi-DPI Windows desktops; mixing them previously spanned two monitors.
local M={}
local ViewportSafe=require('ui.window.viewport_safe')
local function finite(n)
  return type(n)=='number' and n==n and n~=math.huge and n~=-math.huge
end
local function rect(x,y,r,b)
  if not(finite(x) and finite(y) and finite(r) and finite(b)) or r<=x or b<=y then return nil end
  return {x=x,y=y,w=r-x,h=b-y}
end
local function window_imgui(r,ctx)
  if type(r.ImGui_GetWindowPos)~='function' or type(r.ImGui_GetWindowSize)~='function' then return nil end
  local a,x,y=pcall(r.ImGui_GetWindowPos,ctx)
  local b,w,h=pcall(r.ImGui_GetWindowSize,ctx)
  if a and b and finite(x) and finite(y) and finite(w) and finite(h)
    and w>0 and h>0 then return {x=x,y=y,w=w,h=h} end
end
local function js_native(r)
  if type(r.JS_Window_Find)~='function' or type(r.JS_Window_GetClientRect)~='function' then return nil end
  local found,hwnd=pcall(r.JS_Window_Find,'JKK MEDIA BROWSER',true)
  if not found or not hwnd then return nil end
  local ok,success,l,t,rr,b=pcall(r.JS_Window_GetClientRect,hwnd)
  if ok and success then return rect(l,t,rr,b) end
end
local function paired_native(r,ctx,img)
  local native=js_native(r)
  if native then
    -- JS and ReaImGui describe the same floating browser. Prefer this pair:
    -- it compensates for per-monitor scale WITHOUT assuming DPI conversion
    -- rules are identical across the user's monitors.
    return native,img.w/native.w,img.h/native.h
  end
  if type(r.ImGui_PointConvertNative)~='function' then return nil end
  local a,x1,y1=pcall(r.ImGui_PointConvertNative,ctx,img.x,img.y,true)
  local b,x2,y2=pcall(r.ImGui_PointConvertNative,ctx,img.x+img.w,img.y+img.h,true)
  if not (a and b and finite(x1) and finite(y1) and finite(x2) and finite(y2)) then return nil end
  if math.abs(x2-x1)<1 or math.abs(y2-y1)<1 then return nil end
  -- Keep SIGN of Y: macOS native coordinates can be inverted.
  return rect(math.min(x1,x2),math.min(y1,y2),math.max(x1,x2),math.max(y1,y2)),
    img.w/(x2-x1),img.h/(y2-y1),x1,y1
end
local function native_monitor(r,native)
  local x,y,rr,b=native.x,native.y,native.x+native.w,native.y+native.h
  if type(r.my_getViewport)=='function' then
    local ok,l,t,rgt,bot=pcall(r.my_getViewport,x,y,rr,b,x,y,rr,b,true)
    if ok then
      local work=rect(l,t,rgt,bot)
      if work then return work end
    end
  end
  if type(r.JS_Window_GetViewportFromRect)=='function' then
    local ok,l,t,rgt,bot=pcall(r.JS_Window_GetViewportFromRect,x,y,rr,b,true)
    if ok then return rect(l,t,rgt,bot) end
  end
end
local function plausible_scale(v)
  return finite(v) and math.abs(v)>=0.33 and math.abs(v)<=3.5
end
function M.work_area(ctx)
  local r=reaper
  local img=window_imgui(r,ctx)
  if not img then
    -- Compatibility with platforms where the active ImGui window geometry
    -- is transiently unavailable: use the same native client rectangle and
    -- convert both corners back, never raw native pixels.
    local native=js_native(r)
    if native and type(r.ImGui_PointConvertNative)=='function' then
      local a,x1,y1=pcall(r.ImGui_PointConvertNative,ctx,native.x,native.y,false)
      local b,x2,y2=pcall(r.ImGui_PointConvertNative,ctx,
        native.x+native.w,native.y+native.h,false)
      if a and b then img=rect(math.min(x1,x2),math.min(y1,y2),
        math.max(x1,x2),math.max(y1,y2)) end
    end
  end
  if not img then
    -- Validated pointer only; never call Viewport_Get* on a stale handle.
    img=ViewportSafe.rect(r,ctx,'window','full','ui/window/monitor.lua:validated_window_geometry')
  end
  if not img then return nil,'Browser window coordinate conversion not ready' end
  local native,sx,sy,origin_x,origin_y=paired_native(r,ctx,img)
  if not native or not plausible_scale(sx) or not plausible_scale(sy) then
    return nil,'Cannot establish safe browser-to-monitor coordinate conversion'
  end
  local work=native_monitor(r,native)
  if not work then return nil,'Cannot determine current monitor work area' end
  local result
  if origin_x then
    -- PointConvertNative supplied an oriented native origin; preserve it so
    -- Y-inverted platforms do not project onto the opposite monitor.
    local x1=img.x+(work.x-origin_x)*sx
    local y1=img.y+(work.y-origin_y)*sy
    local x2=img.x+(work.x+work.w-origin_x)*sx
    local y2=img.y+(work.y+work.h-origin_y)*sy
    result=rect(math.min(x1,x2),math.min(y1,y2),math.max(x1,x2),math.max(y1,y2))
  else
    result=rect(img.x+(work.x-native.x)*sx,img.y+(work.y-native.y)*sy,
      img.x+(work.x+work.w-native.x)*sx,img.y+(work.y+work.h-native.y)*sy)
  end
  if not result or result.w<400 or result.h<300 then return nil,'Unsafe monitor rectangle' end
  -- Guard against an inconsistent native/ImGui DPI conversion. Better to
  -- leave the window unchanged than maximize across monitor boundaries.
  if result.w>work.w*3.5 or result.h>work.h*3.5 then
    return nil,'Implausible monitor scaling; maximize skipped'
  end
  if origin_x and type(r.ImGui_PointConvertNative)=='function' then
    -- Crossing a monitor's DPI boundary can make the conversion non-affine.
    -- Check the resulting rectangle against the ACTUAL native monitor before
    -- applying it. Never make a window bigger than its own work area.
    local tolerance=32
    for _,point in ipairs({{result.x,result.y},
        {result.x+result.w,result.y+result.h}}) do
      local ok,nx,ny=pcall(r.ImGui_PointConvertNative,ctx,point[1],point[2],true)
      if not ok or not finite(nx) or not finite(ny)
        or nx<work.x-tolerance or nx>work.x+work.w+tolerance
        or ny<work.y-tolerance or ny>work.y+work.h+tolerance then
        return nil,'Monitor DPI conversion crosses the work area; maximize skipped'
      end
    end
  end
  return result
end
return M
