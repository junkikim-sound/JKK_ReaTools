-- @noindex
-- Auto-close auxiliary windows after real focus loss, never on their first frame.
-- Ignore short focus transitions (such as opening a combo popup) to avoid
-- destroying a window while its own popup is being edited.
local M={}
function M.update(ctx,state,flag,token)
  if not state[flag] then state[token]=nil;return end
  local r=reaper
  if type(r.ImGui_IsWindowFocused)~='function' then return end
  local flags=type(r.ImGui_FocusedFlags_RootAndChildWindows)=='function'
    and r.ImGui_FocusedFlags_RootAndChildWindows() or 0
  local focused=r.ImGui_IsWindowFocused(ctx,flags)
  local record=state[token] or {seen=false,misses=0}
  state[token]=record
  if focused then record.seen=true;record.misses=0;return end
  if not record.seen then return end
  -- An active item may temporarily hand focus to an ImGui popup.
  local popup=false
  if type(r.ImGui_IsPopupOpen)=='function' and type(r.ImGui_PopupFlags_AnyPopup)=='function' then
    local ok,result=pcall(r.ImGui_IsPopupOpen,ctx,'',r.ImGui_PopupFlags_AnyPopup())
    popup=ok and result==true
  end
  if popup then record.misses=0;return end
  record.misses=record.misses+1
  if record.misses>=2 then
    state[flag]=false;state[token]=nil
  end
end
return M
