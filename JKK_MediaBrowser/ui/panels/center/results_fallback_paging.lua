-- @noindex
-- Compatibility pager only when persistent ImGui ListClipper is unavailable.
-- All original result items stay in the model: only rendered rows are bounded.
local M={}
M.PAGE_SIZE=200
function M.range(state,items,focused)
  local count=#(items or {})
  if state._fallback_results_ref~=items then
    state._fallback_results_ref=items
    state._fallback_results_page=1
  end
  local pages=math.max(1,math.ceil(count/M.PAGE_SIZE))
  local page=math.max(1,math.min(pages,math.floor(tonumber(state._fallback_results_page) or 1)))
  if focused and focused>=1 and focused<=count then
    page=math.floor((focused-1)/M.PAGE_SIZE)+1
  end
  state._fallback_results_page=page
  local first=(page-1)*M.PAGE_SIZE+1
  return first,math.min(count,first+M.PAGE_SIZE-1),page,pages
end
function M.turn(state,delta,pages)
  state._fallback_results_page=math.max(1,math.min(pages,(state._fallback_results_page or 1)+delta))
end
return M
