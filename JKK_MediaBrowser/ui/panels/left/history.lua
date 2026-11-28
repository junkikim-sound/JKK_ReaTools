-- @noindex
-- Left-pane history section drawing (UI only).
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
  -- opts.tab (Top layout Navigation Tab): the header keeps the count controls,
  -- without the drag handle and visibility toggle. Data/actions unchanged.
  return function(ctx,model,state,remaining,opts)
    local r=reaper
    local tab=opts and opts.tab
    local cfg=state.layout_profiles
    if type(cfg.listening_history)~='table' then
      cfg.listening_history={visible=true,height=155,limit=10}
    end
    local g=cfg.listening_history
    g.limit=math.max(1,math.min(30,math.floor(tonumber(g.limit) or 10)))
    section(ctx,'HISTORY',state.theme,function()
      local header_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 25
      local function apply_limit(value)
        value=math.max(1,math.min(30,math.floor(tonumber(value) or g.limit)))
        if value~=g.limit then
          g.limit=value
          require('ui.panels.left.hearing_session').trim(state,reaper)
          state.save_layout_profiles()
        end
      end
      if r.ImGui_Button(ctx,'-##history_decrease',26,header_h) then apply_limit(g.limit-1) end
      r.ImGui_SameLine(ctx,0,2)
      -- Dear ImGui InputInt has no horizontal text-alignment flag. Display
      -- a centered number button; clicking opens a real numeric input popup.
      -- This retains keyboard entry without visually left-aligning the label.
      if r.ImGui_Button(ctx,tostring(g.limit)..'##history_count_centered',52,header_h) then
        state.history_edit_value=tostring(g.limit)
        if r.ImGui_OpenPopup then r.ImGui_OpenPopup(ctx,'##history_count_edit') end
      end
      if r.ImGui_BeginPopup and r.ImGui_BeginPopup(ctx,'##history_count_edit') then
        if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,70) end
        local changed,value=r.ImGui_InputInt(ctx,'##history_edit_input',g.limit,0,0)
        if changed then apply_limit(value) end
        if r.ImGui_Button(ctx,'Done##history_edit_done') then
          if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
        end
        r.ImGui_EndPopup(ctx)
      end
      if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
        r.ImGui_SetTooltip(ctx,'Recent listens to show (1–30). Resets after REAPER exits.')
      end
      r.ImGui_SameLine(ctx,0,2)
      if r.ImGui_Button(ctx,'+##history_increase',26,header_h) then apply_limit(g.limit+1) end
      if tab then return end
      r.ImGui_SameLine(ctx,0,4)
      -- Last control matches the far-right Collections expand/collapse button.
      if r.ImGui_Button(ctx,(g.visible~=false and '▼' or '▶')..'##history_toggle',25,header_h) then
        g.visible=g.visible==false
        state.save_layout_profiles()
      end
    end,tab and 108 or 137,not tab and 'history' or nil,state,tab or g.visible~=false)
    if not tab and g.visible==false then return 0 end
    local height=content_height(ctx,g.height or 155,remaining)
    local opened,child_scope=begin_section_child(ctx,'##history_scroll',height)
    if opened then
      if begin_left_table(ctx,'##history_table','Recent Sounds','',16) then
        local entries=state.hearing_recent or {}
        if #entries==0 then
          begin_left_row(ctx,left_row_height(ctx))
          r.ImGui_TextDisabled(ctx,'No sounds listened to yet.')
        end
        for i=1,math.min(#entries,g.limit) do
          local path=entries[i]
          local row_h=left_row_height(ctx)
          begin_left_row(ctx,row_h)
          local filename=path:match('[^/\\]+$') or path
          if r.ImGui_Selectable(ctx,fit_label(ctx,filename,11)..'##recent_sound_'..i,false,0,0,row_h-6) then
            local _,err=Favorites.activate(state,model,{kind='sound',path=path})
            state.notice=err
          end
          -- No path tooltip on recent sounds; unguarded SetTooltip previously
          -- followed the mouse continuously while the history row existed.
          highlight_left_row(ctx,false,nil,state)
        end
        end_left_table(ctx)
      end
    end
    end_section_child(ctx,child_scope)
    return height
  end
end
return M
