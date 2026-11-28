-- @noindex
-- Selection clearing belongs only to a complete click on unused space
-- INSIDE the Search Results TABLE, never on other blank browser panels.
local M={}

local function in_rect(x,y,rect)
  return rect and x>=rect.x1 and x<rect.x2 and y>=rect.y1 and y<rect.y2
end

local function inert_point(ctx,state,r,x,y)
  if type(x)~='number' or type(y)~='number' then return false end
  if not in_rect(x,y,state._jkk_results_blank_selection_rect) then return false end
  -- The empty table background may be reported as a hovered ImGui table item;
  -- geometry above excludes the data rows, header and native scrollbars.
  if type(r.ImGui_IsWindowHovered)~='function' then return false end
  local flags=type(r.ImGui_HoveredFlags_RootAndChildWindows)=='function'
    and r.ImGui_HoveredFlags_RootAndChildWindows() or 0
  return r.ImGui_IsWindowHovered(ctx,flags)==true
end

-- Return true only on the release frame of a left-button click that both
-- started and finished in inert space. state is intentionally transient.
function M.update(ctx,state,r,blocked)
  r=r or reaper
  if type(r.ImGui_IsMouseClicked)~='function'
      or type(r.ImGui_IsMouseReleased)~='function'
      or type(r.ImGui_GetMousePos)~='function' then
    state._jkk_blank_selection_press=nil
    return false
  end
  local clicked=r.ImGui_IsMouseClicked(ctx,0)==true
  local released=r.ImGui_IsMouseReleased(ctx,0)==true
  local x,y=r.ImGui_GetMousePos(ctx)
  local busy=blocked or state.result_marquee or state._result_row_press
    or state.metadata_csv_import
  if clicked then
    state._jkk_blank_selection_press=nil
    if not busy and inert_point(ctx,state,r,x,y) then
      state._jkk_blank_selection_press={x=x,y=y}
    end
  end
  if released then
    local press=state._jkk_blank_selection_press
    state._jkk_blank_selection_press=nil
    if not press or busy or not inert_point(ctx,state,r,x,y) then return false end
    -- A drag which ends on blank space is not a background click.
    if (x-press.x)^2+(y-press.y)^2>36 then return false end
    return true
  end
  if busy or (not clicked and type(r.ImGui_IsMouseDown)=='function'
      and not r.ImGui_IsMouseDown(ctx,0)) then
    state._jkk_blank_selection_press=nil
  end
  return false
end

return M
