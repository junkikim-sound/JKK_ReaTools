-- @noindex
-- Choose an item from the CURRENT visible search results only.
local M={}
function M.pick(items,previous,random)
  if type(items)~='table' or #items==0 then return nil end
  random=random or math.random
  local index=random(#items)
  if #items>1 and items[index].id==previous then
    index=index%#items+1
  end
  return items[index],index
end
function M.play(model,state,random)
  local item,index=M.pick(model and model.results,model and model.selected_item_id,random)
  if not item then
    if state then state.notice='No media in current search results.' end
    return nil
  end
  state.multi_selected={[item.id]=true}
  state.multi_count=1
  state.multi_anchor_id=item.id
  state.selected_item_id=item.id
  require('ui.project.current_project').select_item(state,item)
  model:select_item(item.id)
  require('ui.notifications.job_result_notice').dismiss(state)
  state.focus_result_row_id=item.id
  state.focus_result_row_index=index
  state.results_keyboard_selected=item.id
  -- panel_bottom recognizes this request even when Auto-Play is off, and
  -- also replays the same file without relying on a selection-change event.
  state.favorite_request_play=item.path
  state.preview_paused=false
  return item,index
end
return M
