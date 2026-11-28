-- @noindex
-- Left-pane favorites section drawing (UI only).
-- Persistence and actions live in the paired *_store.lua or hearing_session.lua.
local Favorites=require('ui.panels.left.favorites_store')
local M={}
function M.bind(H)
  local section,header_control,fit_label,begin_section_child,end_section_child,content_height,draw_left_item_selectable,begin_left_table,end_left_table,begin_left_row,left_row_height,highlight_left_row=
    H.section,
    H.header_control,
    H.fit_label,
    H.begin_section_child,
    H.end_section_child,
    H.content_height,
    H.draw_left_item_selectable,
    H.begin_left_table,
    H.end_left_table,
    H.begin_left_row,
    H.left_row_height,
    H.highlight_left_row
  -- opts.tab (Top layout Navigation Tab): no section header or visibility
  -- toggle; the list fills the tab. Data and actions are unchanged.
  return function(ctx,model,state,remaining,opts)
    local r=reaper
    local tab=opts and opts.tab
    local g=Favorites.ensure(state.layout_profiles)
    if not tab then header_control(ctx,state,'FAVORITE FILTERS',g,'favorite_visible') end
    if not tab and not g.visible then return 0 end
    local height=content_height(ctx,g.height or 145,remaining)
    local opened,child_scope=begin_section_child(ctx,'##favorite_filters_scroll',height)
    if opened then
      if begin_left_table(ctx,'##favorite_filters_table','Favorite Filter','',27) then
        if #g.slots==0 then
          begin_left_row(ctx,left_row_height(ctx))
          r.ImGui_TextDisabled(ctx,'Use ★ on a filter block to save it.')
        end
        for _,entry in ipairs(g.slots) do
          local row_h=left_row_height(ctx)
          r.ImGui_TableNextRow(ctx,0,row_h)
          r.ImGui_TableSetColumnIndex(ctx,0)
          local label=fit_label(ctx,entry.name or 'Filters',11)..'##favorite_'..entry.id
          local activated,hovered=draw_left_item_selectable(ctx,label,row_h)
          if activated then
            local _,err=Favorites.activate(state,model,entry);state.notice=err
          end
          highlight_left_row(ctx,false,hovered,state)
          local ctrl=r.ImGui_GetKeyMods and r.ImGui_Mod_Ctrl and
            (r.ImGui_GetKeyMods(ctx)&r.ImGui_Mod_Ctrl())~=0
          if ctrl and r.ImGui_IsItemClicked and r.ImGui_IsItemClicked(ctx,0) then
            state.rename_kind='favorite';state.rename_target_id=entry.id;state.rename_text=entry.name
          end
          if r.ImGui_BeginPopupContextItem and r.ImGui_BeginPopupContextItem(ctx,'##rename_favorite_'..entry.id) then
            if r.ImGui_Selectable(ctx,':: Rename...') then
              state.rename_kind='favorite';state.rename_target_id=entry.id;state.rename_text=entry.name
            end
            r.ImGui_EndPopup(ctx)
          end
          r.ImGui_TableSetColumnIndex(ctx,1)
          local remove,over_delete=H.delete_row_button(ctx,state,'remove_favorite_'..entry.id,'Delete favorite',row_h,'favorite_delete')
          if remove then state.favorite_delete_id=entry.id end
          if over_delete then highlight_left_row(ctx,false,true,state) end
        end
        end_left_table(ctx)
      end
    end
    end_section_child(ctx,child_scope)
    return height
  end
end
return M
