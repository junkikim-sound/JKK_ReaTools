-- @noindex
-- Rectangle selection in the virtualized Search Results table.
-- A down gesture on an UNSELECTED row arms this. A down gesture on an
-- ALREADY SELECTED row remains owned by ArrangeDrag / Collections.
local M={}
local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
function M.begin(state,model,item,index,mx,my,mods,api)
  if state.result_marquee or not item then return false end
  local r=api or reaper
  if not (r.ImGui_IsMouseClicked and r.ImGui_IsMouseClicked(state._jkk_theme_ctx,0)) then return false end
  local current=state.multi_selected or {}
  if current[item.id] or (not next(current) and model.selected_item_id==item.id) then return false end
  local ctrl=r.ImGui_Mod_Ctrl and (mods & r.ImGui_Mod_Ctrl())~=0
  local shift=r.ImGui_Mod_Shift and (mods & r.ImGui_Mod_Shift())~=0
  local initial={}
  if ctrl or shift then for id,v in pairs(current) do if v then initial[id]=true end end end
  state.result_marquee={start_x=mx,start_y=my,start_index=index,initial=initial,
    items=model.results,dragging=false}
  return true
end
function M.blank_gesture(ctx,state,model,viewport,header_bottom,last_bottom,last_visible)
  local r=reaper
  if not (r.ImGui_GetMousePos and r.ImGui_IsMouseClicked and
      r.ImGui_IsMouseDown) then return end
  local x,y=r.ImGui_GetMousePos(ctx)
  local items=model.results or {}
  local clicked=r.ImGui_IsMouseClicked(ctx,0)
  local down=r.ImGui_IsMouseDown(ctx,0)
  local bottom=viewport.y+viewport.h-18 -- keep the scrollbar out of the hitbox
  local inside=last_visible and #items>0 and not state._result_row_press
    and x>=viewport.x and x<viewport.x+viewport.w-12
    and y>math.max(header_bottom,last_bottom or header_bottom)
    and y<bottom
  if clicked then
    state._result_blank_drag_press=nil
    if inside and not state.result_marquee and not state.arrange_drag then
      state._result_blank_drag_press={x=x,y=y,items=items,
        mods=r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0}
      state.results_typeahead_scope=true
    end
  end
  local press=state._result_blank_drag_press
  if not press then return end
  if not down or press.items~=items then
    state._result_blank_drag_press=nil
    return
  end
  if not state.result_marquee and (x-press.x)^2+(y-press.y)^2>36 then
    local ctrl=r.ImGui_Mod_Ctrl and (press.mods & r.ImGui_Mod_Ctrl())~=0
    local shift=r.ImGui_Mod_Shift and (press.mods & r.ImGui_Mod_Shift())~=0
    local initial={}
    if ctrl or shift then
      for id,on in pairs(state.multi_selected or {}) do if on then initial[id]=true end end
    end
    state.result_marquee={start_x=press.x,start_y=press.y,
      start_index=#items,initial=initial,items=items,dragging=true,blank_origin=true}
    state._result_blank_drag_press=nil
  end
end
-- id_at(i) (optional) reads a row id without materializing the row
-- (BrowserModel:result_id_at; SQLite results are lazy).
function M.drag_selection(items,a,b,original,id_at)
  local chosen={}
  for id,v in pairs(original or {}) do if v then chosen[id]=true end end
  if #items==0 then return chosen,0,nil end
  for i=clamp(math.min(a,b),1,#items),clamp(math.max(a,b),1,#items) do
    local id=id_at and id_at(i) or items[i].id
    if id~=nil then chosen[id]=true end
  end
  local count,last=0,nil
  for id in pairs(chosen) do count=count+1;last=id end
  return chosen,count,last
end
function M.update(ctx,state,model,first_visible,row_height,viewport)
  local r=reaper
  local drag=state.result_marquee
  if not drag then return end
  if drag.items~=model.results then state.result_marquee=nil;return end
  local mx,my=r.ImGui_GetMousePos(ctx)
  local mouse_down=r.ImGui_IsMouseDown(ctx,0)
  local moved=(mx-drag.start_x)^2+(my-drag.start_y)^2>36
  if mouse_down and moved then drag.dragging=true end
  if drag.dragging then
    local row=drag.start_index
    if first_visible and row_height>0 then
      row=clamp(first_visible.index+math.floor((my-first_visible.y)/row_height),1,#drag.items)
    end
    if row~=drag.last_index or not drag.selection_initialized then
      local chosen,count,single=M.drag_selection(drag.items,drag.start_index,row,drag.initial,
        model.result_id_at and function(i) return model:result_id_at(i) end or nil)
      state.multi_selected=chosen;state.multi_count=count
      state._validated_results_ref=model.results
      state._validated_selection_ref=chosen
      state.multi_anchor_id=drag.items[drag.start_index] and drag.items[drag.start_index].id
      state.selected_item_id=count==1 and single or nil
      model:select_item(state.selected_item_id)
      require('ui.notifications.job_result_notice').dismiss(state)
      state.suppress_initial_autoplay=true
      drag.last_index=row;drag.selection_initialized=true
    end
    if mouse_down and first_visible and r.ImGui_SetScrollY and r.ImGui_GetScrollY then
      local top,bottom=viewport.y+24,viewport.y+viewport.h-5
      if my<top then r.ImGui_SetScrollY(ctx,math.max(0,r.ImGui_GetScrollY(ctx)-row_height))
      elseif my>bottom then r.ImGui_SetScrollY(ctx,r.ImGui_GetScrollY(ctx)+row_height) end
    end
    if r.ImGui_GetWindowDrawList and r.ImGui_DrawList_AddRectFilled and r.ImGui_DrawList_AddRect then
      local x1=clamp(math.min(mx,drag.start_x),viewport.x,viewport.x+viewport.w)
      local x2=clamp(math.max(mx,drag.start_x),viewport.x,viewport.x+viewport.w)
      local y1=clamp(math.min(my,drag.start_y),viewport.y+23,viewport.y+viewport.h)
      local y2=clamp(math.max(my,drag.start_y),viewport.y+23,viewport.y+viewport.h)
      local dl=r.ImGui_GetWindowDrawList(ctx)
      r.ImGui_DrawList_AddRectFilled(dl,x1,y1,x2,y2,0x71B6DB30)
      r.ImGui_DrawList_AddRect(dl,x1,y1,x2,y2,0x71B6DBDD)
    end
  end
  -- Retain state through rendering of release-frame Selectable events.
  if not mouse_down then
    if drag.dragging then
      require('ui.project.current_project').select_items(state,model,state.multi_selected or {})
    end
    state.result_marquee=nil
  end
end
return M
