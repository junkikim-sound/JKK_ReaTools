-- @noindex
-- Left-pane collections section drawing (UI only).
-- Persistence and actions live in the paired *_store.lua or hearing_session.lua.
local Collections=require('ui.panels.left.collections_store')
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
  -- opts.tab (Top layout Navigation Tab): the header keeps only "+", without
  -- the drag handle and visibility toggle. Data and actions are unchanged.
  return function(ctx,model,state,remaining,opts)
    local r=reaper
    local tab=opts and opts.tab
    local g=Collections.ensure(state.layout_profiles)
    section(ctx,'COLLECTIONS',state.theme,function()
      local header_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 25
      if r.ImGui_Button(ctx,'+##new_collection',30,header_h) then
        local _,err=Collections.add(state)
        if err then state.notice=err end
      end
      if tab then return end
      r.ImGui_SameLine(ctx,0,2)
      if r.ImGui_Button(ctx,(g.visible and '▼' or '▶')..'##collections_visible',25,header_h) then
        g.visible=not g.visible;state.save_layout_profiles()
      end
    end,tab and 30 or 57,not tab and 'collections' or nil,state,tab or g.visible)
    if not tab and not g.visible then return 0 end
    local height=content_height(ctx,g.height or 155,remaining)
    local opened,child_scope=begin_section_child(ctx,'##collections_scroll',height)
    if opened then
      if begin_left_table(ctx,'##collections_table','Collection','',27) then
        if #g.slots==0 then
          begin_left_row(ctx,left_row_height(ctx))
          r.ImGui_TextDisabled(ctx,'Use + to create a collection.')
        end
        for _,entry in ipairs(g.slots) do
          local row_h=left_row_height(ctx)
          r.ImGui_TableNextRow(ctx,0,row_h)
          r.ImGui_TableSetColumnIndex(ctx,0)
          local label=fit_label(ctx,tostring(entry.name)..' ('..#(entry.paths or {})..')',12)..'##collection_'..entry.id
          local activated,hovered=draw_left_item_selectable(ctx,label,row_h)
          if activated then
            local _,err=Collections.activate(state,model,entry.id);state.notice=err
          end
          highlight_left_row(ctx,false,hovered,state)
          if r.ImGui_BeginDragDropTarget and r.ImGui_AcceptDragDropPayload and
             r.ImGui_BeginDragDropTarget(ctx) then
            local ok,path=r.ImGui_AcceptDragDropPayload(ctx,'JKK_SOUND_PATH')
            if ok then local _,err=Collections.add_path(state,entry.id,path);state.notice=err end
            local many,batch=r.ImGui_AcceptDragDropPayload(ctx,'JKK_SOUND_PATHS')
            if many and type(batch)=='string' then
              for source in batch:gmatch('[^\r\n]+') do
                local _,err=Collections.add_path(state,entry.id,source)
                if err then state.notice=err end
              end
            end
            r.ImGui_EndDragDropTarget(ctx)
          end
          local ctrl=r.ImGui_GetKeyMods and r.ImGui_Mod_Ctrl and
            (r.ImGui_GetKeyMods(ctx)&r.ImGui_Mod_Ctrl())~=0
          if ctrl and r.ImGui_IsItemClicked and r.ImGui_IsItemClicked(ctx,0) then
            state.rename_kind='collection';state.rename_target_id=entry.id;state.rename_text=entry.name
          end
          if r.ImGui_BeginPopupContextItem and r.ImGui_BeginPopupContextItem(ctx,'##collection_menu_'..entry.id) then
            if r.ImGui_Selectable(ctx,':: Rename...') then
              state.rename_kind='collection';state.rename_target_id=entry.id;state.rename_text=entry.name
            end
            r.ImGui_EndPopup(ctx)
          end
          r.ImGui_TableSetColumnIndex(ctx,1)
          local remove,over_delete=H.delete_row_button(ctx,state,'delete_collection_'..entry.id,'Delete collection',row_h)
          if remove then state.collection_delete_id=entry.id end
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
