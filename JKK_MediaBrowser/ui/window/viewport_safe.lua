-- @noindex
-- ReaImGui viewport handles are opaque. Never call a Viewport_Get* accessor
-- until ValidatePtr has confirmed that the handle is an ImGui_Viewport*.
-- In particular, a successful GetWindowViewport pcall may return a non-nil
-- placeholder that isn't a valid viewport on the first native frame.
local M={}
local function finite(n)
  return type(n)=='number' and n==n and n~=math.huge and n~=-math.huge
end
function M.rect(r,ctx,kind,area,site)
  r=r or reaper
  kind=kind=='main' and 'main' or 'window'
  area=area=='full' and 'full' or 'work'
  local get=kind=='main' and r.ImGui_GetMainViewport or r.ImGui_GetWindowViewport
  local pos=area=='full' and r.ImGui_Viewport_GetPos or r.ImGui_Viewport_GetWorkPos
  local size=area=='full' and r.ImGui_Viewport_GetSize or r.ImGui_Viewport_GetWorkSize
  if type(get)~='function' or type(pos)~='function' or type(size)~='function' then
    return nil,'unavailable'
  end
  if type(r.ImGui_ValidatePtr)~='function' then
    return nil,'validation unavailable'
  end
  local ok,v=pcall(get,ctx)
  if not ok or not v then
    return nil,'viewport unavailable'
  end
  local checked,valid=pcall(r.ImGui_ValidatePtr,v,'ImGui_Viewport*')
  if not checked or valid~=true then
    return nil,'invalid viewport'
  end
  -- A viewport may also be invalidated by a context transition between
  -- reads, so each native accessor is still guarded independently.
  local p,x,y=pcall(pos,v)
  if not p or not finite(x) or not finite(y) then
    return nil,'invalid position'
  end
  local q,w,h=pcall(size,v)
  if not q or not finite(w) or not finite(h) or w<=0 or h<=0 then
    return nil,'invalid size'
  end
  return {x=x,y=y,w=w,h=h}
end
return M
