-- @noindex
--[[ JKK Media Browser: small drag splitter helper. ]]
local M = {}

-- Draws an invisible splitter button and returns the incremental drag delta.
-- orientation: "x" adjusts horizontal width; "y" adjusts vertical height.
function M.draw(ctx, id, width, height, state, orientation)
  local r = reaper
  local screen_x, screen_y
  if r.ImGui_GetCursorScreenPos then screen_x, screen_y = r.ImGui_GetCursorScreenPos(ctx) end
  r.ImGui_InvisibleButton(ctx, id, width, height)
  local active = r.ImGui_IsItemActive(ctx)
  local hovered = r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) or false
  local line_color = 0x46515FFF
  if state.theme and type(state.theme.GetSplitterColor) == "function" then
    line_color = state.theme.GetSplitterColor(active, hovered)
  end
  if active then line_color=0xE4C984FF
  elseif hovered then line_color=0x9C8D6BFF end
  if screen_x and r.ImGui_GetWindowDrawList and r.ImGui_DrawList_AddLine then
    local draw_list = r.ImGui_GetWindowDrawList(ctx)
    if orientation == "y" then
      r.ImGui_DrawList_AddLine(draw_list, screen_x, screen_y + height / 2, screen_x + width, screen_y + height / 2, line_color, 1.0)
    else
      r.ImGui_DrawList_AddLine(draw_list, screen_x + width / 2, screen_y, screen_x + width / 2, screen_y + height, line_color, 1.0)
    end
  end
  -- Multiple splitters are rendered in every frame. An INACTIVE splitter
  -- must never reset another splitter currently being dragged, otherwise the
  -- first boundary cannot accumulate delta while a later boundary is drawn.
  state._splitter_drag_previous = state._splitter_drag_previous or {}
  local previous = state._splitter_drag_previous
  if active then
    local dx, dy = r.ImGui_GetMouseDragDelta(ctx, nil, nil, 0, 0.0)
    local current = orientation == "y" and dy or dx
    if previous[id] == nil then
      previous[id] = current
      return 0
    end
    local delta = current - previous[id]
    previous[id] = current
    return delta
  end
  previous[id] = nil
  return 0
end

return M
