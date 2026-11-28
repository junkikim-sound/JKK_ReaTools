-- @noindex
-- v2.8.39 hotfix2: identify active native window by its geometry, NOT by the
-- Lua resource wrapper returned from ImGui_GetWindowDrawList.
-- A DrawList handle is an opaque ReaImGui resource. tostring(handle) is NOT a
-- supported window identity and can even appear equal for different windows.
-- ImGui_GetWindowPos/GetWindowSize report the CURRENT native window and are
-- safe to query inside active Begin/BeginChild scopes. If a host lacks them,
-- return nil and preserve the standard BeginChild/EndChild pairing.
local M={}
local function number(v)
  return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge
end
function M.current(r,ctx)
  if type(r.ImGui_GetWindowPos)~='function' or
     type(r.ImGui_GetWindowSize)~='function' then return nil end
  local x,y=r.ImGui_GetWindowPos(ctx)
  local w,h=r.ImGui_GetWindowSize(ctx)
  if not (number(x) and number(y) and number(w) and number(h) and w>0 and h>0) then return nil end
  return string.format('%.3f:%.3f:%.3f:%.3f',x,y,w,h)
end
function M.scope(name,parent,child)
  return {name=name,parent=parent,child=child}
end
function M.entered(scope)
  -- BeginChild(false) STILL opens a child in Dear ImGui and needs EndChild.
  -- Use native window geometry, never the boolean return or drawlist pointer.
  if not scope or not scope.parent or not scope.child then return true end
  return scope.parent~=scope.child
end
function M.is_current(r,ctx,window)
  if not window then return true end
  local now=M.current(r,ctx)
  return now==nil or now==window
end
function M.can_end(r,ctx,scope)
  if not scope or not scope.parent or not scope.child then return true end
  local now=M.current(r,ctx)
  if not now then return true end
  if now==scope.child and now~=scope.parent then return true end
  if now==scope.parent then return false,'parent' end
  return false,'foreign'
end
return M
