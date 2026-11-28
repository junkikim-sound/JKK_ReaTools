-- @noindex
-- Popup positioning in ReaImGui screen coordinates (including monitors to
-- the left/above the primary display). No hardcoded '300px upward' offset.
local M={}
function M.place(x,button_top,button_bottom,button_width,popup_w,popup_h,work)
  popup_w=math.max(100,tonumber(popup_w) or 380)
  popup_h=math.max(50,tonumber(popup_h) or 205)
  local left=(tonumber(x) or 0)+(tonumber(button_width) or 0)-popup_w
  local top=(tonumber(button_bottom) or 0)+5
  if type(work)=='table' and type(work.y)=='number' and type(work.h)=='number' then
    if top+popup_h>work.y+work.h then
      top=(tonumber(button_top) or tonumber(button_bottom) or 0)-popup_h-5
    end
    top=math.max(work.y,math.min(top,work.y+work.h-popup_h))
  end
  if type(work)=='table' and type(work.x)=='number' and type(work.w)=='number' then
    left=math.max(work.x,math.min(left,work.x+work.w-popup_w))
  end
  return left,top
end
return M
