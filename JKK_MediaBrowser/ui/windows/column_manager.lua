-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
--[[
JKK Media Browser
Module: ui/windows/column_manager.lua
version: 1.0.0

Interactive browser column settings. A persistent, inline checkbox beneath
 the columns table opts into REAPER Media Explorer removal for eligible USER
metadata columns. REAPER.ini is never changed while REAPER is running.
]]

local ColumnConfig = require("database.metadata.column_config")
local MetadataGroups=require('database.metadata.metadata_groups')
local Palette=require('ui.theme.theme_palette')
local Grid=require('ui.windows.settings_table')
local Splitter=require('ui.components.splitter')
local IniRemoval=require('database.integration.reaper_ini_removal')
local M = {}
-- ================================================================
-- EDIT HERE: COLUMNS TAB TABLE WIDTHS (pixels, left to right)
-- These are ABSOLUTE column widths. Changes take effect on script reload.
-- If the sum exceeds tab width, the UPPER TABLE scrolls horizontally.
-- ================================================================
local COLUMN_TABLE_WIDTHS = {
  VISIBLE=45, SEARCH=45, DISPLAY_LABEL=120, METADATA_TAG=190,
  TEXT_COLOR=80, REAPER_INI=90, ACTIONS=90,
}
local CREATE_COLUMN_TABLE_WIDTHS = {
  SETTING=200, VALUE=200, DESCRIPTION=395,
}
-- ================================================================
-- EDIT HERE: CREATE USER CUSTOM COLUMN INITIAL HEIGHT (pixels)
-- ================================================================
local CREATE_COLUMN_INITIAL_HEIGHT = 290
local SPLITTER_HEIGHT = 7

-- ================================================================
-- EDIT HERE: UNIFIED METADATA COMBO / SOURCE ROW APPEARANCE
-- Popup grows with the number of groups (including user groups).
-- A popup taller than the physical monitor can still be clipped by ImGui.
-- ================================================================
local UNIFIED_COMBO_ITEM_HEIGHT_FALLBACK = 22  -- px per dropdown item
local UNIFIED_COMBO_POPUP_PADDING = 22         -- px, separator + top/bottom padding
local UNIFIED_SOURCE_CELL_PADDING_X = 4       -- px, horizontal table cell padding
local UNIFIED_SOURCE_CELL_PADDING_Y = 1       -- px, vertical table cell padding
local UNIFIED_SOURCE_ROW_EXTRA_HEIGHT = 0     -- px added to Remove-button frame height
local UNIFIED_SOURCE_TEXT_ALIGN_Y = 0.5       -- 0=top, 0.5=center, 1=bottom
local METADATA_TAG_PLUS_WIDTH = 23            -- px, '+' in Metadata Tag column
local METADATA_TAG_PLUS_RIGHT_GAP = 0         -- px, 0 = flush to inner cell right edge

M.VERSION = "1.0.0"


local function fill_cell_width(ctx)
  local r = reaper
  local w = type(r.ImGui_GetContentRegionAvail) == 'function'
    and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or nil
  if r.ImGui_SetNextItemWidth then
    r.ImGui_SetNextItemWidth(ctx, w and math.max(30, w) or -1)
  end
  return w
end

local function set_notice(state, message)
  state.notice = message
  state.column_manager_notice = message
end

local function draw_add_form_fields(ctx, model, state)
  local r=reaper
  local heading_pushed=state.theme and type(state.theme.PushText)=='function'
  if heading_pushed then state.theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,'CREATE USER CUSTOM COLUMN')
  if heading_pushed then state.theme.PopText(ctx) end
  if Grid.begin(ctx,'##column_add_form',{'Setting','Value','Description'},{CREATE_COLUMN_TABLE_WIDTHS.SETTING,CREATE_COLUMN_TABLE_WIDTHS.VALUE,CREATE_COLUMN_TABLE_WIDTHS.DESCRIPTION},nil,{compact=true}) then
    Grid.next(ctx,3)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,'Metadata source')
    Grid.cell(ctx,2);fill_cell_width(ctx)
    local combo_pushed=Palette.push_combo_text(ctx,state)
    if r.ImGui_BeginCombo(ctx,'##column_add_source',state.column_add_source=='data' and 'DATA metadata' or 'USER metadata') then
      if r.ImGui_Selectable(ctx,'USER metadata',state.column_add_source~='data') then state.column_add_source='user' end
      if r.ImGui_Selectable(ctx,'DATA metadata',state.column_add_source=='data') then state.column_add_source='data' end
      r.ImGui_EndCombo(ctx)
    end
    Palette.pop_combo_text(ctx,combo_pushed)
    Grid.cell(ctx,3);r.ImGui_TextWrapped(ctx,T('User-created metadata key or a REAPER DATA field. No .md sidecars are read.'))
    if state.column_add_source~='data' then
      Grid.next(ctx,3)
      Grid.cell(ctx,1);r.ImGui_Text(ctx,'USER tag preset')
      Grid.cell(ctx,2);fill_cell_width(ctx)
      local preset_pushed=Palette.push_combo_text(ctx,state)
      if r.ImGui_BeginCombo(ctx,'##column_add_preset',state.column_add_preset_label or T('Choose a USER tag preset...')) then
        for _,preset in ipairs(ColumnConfig.get_user_tag_presets()) do
          local existing=ColumnConfig.find_metadata(model.column_config,'user',preset.key)
          if existing then r.ImGui_TextDisabled(ctx,preset.label..' (already available)')
          elseif r.ImGui_Selectable(ctx,preset.label..'##preset_'..preset.key,false) then
            state.column_add_key=preset.key;state.column_add_label=preset.label
            state.column_add_preset_label=preset.label;state.column_add_width=130
            state.column_add_search=true;state.column_add_register=true
          end
        end
        r.ImGui_EndCombo(ctx)
      end
      Palette.pop_combo_text(ctx,preset_pushed)
      Grid.cell(ctx,3);r.ImGui_TextWrapped(ctx,T('Select a preset or manually enter a custom tag.'))
    end
    Grid.next(ctx,3)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,'Tag / DATA Key')
    Grid.cell(ctx,2);fill_cell_width(ctx)
    local changed;changed,state.column_add_key=r.ImGui_InputText(ctx,'##column_add_key',state.column_add_key or '')
    Grid.cell(ctx,3);r.ImGui_TextWrapped(ctx,T('For example: IXML:USER:MYTAG'))
    Grid.next(ctx,3)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,'Display Label')
    Grid.cell(ctx,2);fill_cell_width(ctx)
    changed,state.column_add_label=r.ImGui_InputText(ctx,'##column_add_label',state.column_add_label or '')
    Grid.cell(ctx,3);r.ImGui_TextWrapped(ctx,T('Text shown in the Search Results header.'))
    Grid.next(ctx,3)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,'Include in search')
    Grid.cell(ctx,2)
    changed,state.column_add_search=r.ImGui_Checkbox(ctx,'Search##column_add_search',state.column_add_search~=false)
    Grid.cell(ctx,3);r.ImGui_TextWrapped(ctx,T('Index this column for global text search.'))
    if state.column_add_source~='data' then
      Grid.next(ctx,3)
      Grid.cell(ctx,1);r.ImGui_Text(ctx,'REAPER.ini registration')
      Grid.cell(ctx,2)
      changed,state.column_add_register=r.ImGui_Checkbox(ctx,'Register with REAPER##column_add_ini',state.column_add_register~=false)
      Grid.cell(ctx,3);r.ImGui_TextWrapped(ctx,T('Generate a safe registration script to run after closing REAPER.'))
    end
    local closed,finish_error=Grid.finish(ctx)
    if not closed then error(finish_error) end
  end
end

-- The table's metadata-tag + reuses the existing lower editor area.
-- Raw keys stay unchanged; this only changes how Unified values are resolved.
local function draw_unified_group_combo(ctx,model,state,combo_id,group,origin)
  local r=reaper
  local preview=MetadataGroups.label(group)
  local pressed_new=false
  local chosen=nil
  local groups=MetadataGroups.groups(model.column_config)
  -- Default groups + one section heading + the add command (+ separator).
  -- The standard BeginCombo popup otherwise shows only ~8 items and scrolls.
  local popup_rows=#groups+2
  local text_h=type(r.ImGui_GetTextLineHeightWithSpacing)=='function' and
    tonumber(r.ImGui_GetTextLineHeightWithSpacing(ctx)) or UNIFIED_COMBO_ITEM_HEIGHT_FALLBACK
  local popup_max_h=math.ceil(popup_rows*text_h+UNIFIED_COMBO_POPUP_PADDING)
  if type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
    r.ImGui_SetNextWindowSizeConstraints(ctx,0,0,10000,popup_max_h)
  end
  local combo_flags=type(r.ImGui_ComboFlags_HeightLargest)=='function' and
    r.ImGui_ComboFlags_HeightLargest() or 0
  local pushed=Palette.push_combo_text(ctx,state)
  if r.ImGui_BeginCombo(ctx,combo_id,preview,combo_flags) then
    for _,candidate in ipairs(groups) do
      if MetadataGroups.is_default(candidate) then
        if r.ImGui_Selectable(ctx,MetadataGroups.label(candidate),candidate==group) then
          chosen=candidate
        end
      end
    end
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx,'USER COLUMNS')
    for _,candidate in ipairs(groups) do
      if not MetadataGroups.is_default(candidate) then
        if r.ImGui_Selectable(ctx,MetadataGroups.label(candidate),candidate==group) then
          chosen=candidate
        end
      end
    end
    -- Always the final action, below the user-defined groups.
    if r.ImGui_Selectable(ctx,'+ Add Unified Group##new_'..origin,false) then
      pressed_new=true
    end
    r.ImGui_EndCombo(ctx)
  end
  Palette.pop_combo_text(ctx,pushed)
  if pressed_new then
    state.column_unified_create_from=origin
    state.column_unified_new_name=''
  elseif chosen then
    state.column_unified_create_from=nil
  end
  return chosen
end

local function draw_unified_create_form(ctx,model,state,origin,input_x)
  if state.column_unified_create_from~=origin then return false end
  local r=reaper
  r.ImGui_Spacing(ctx)
  if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  r.ImGui_Text(ctx,'New group name')
  r.ImGui_SameLine(ctx,0,10)
  -- In the lower editor, line up this input with the combo immediately above.
  -- The combo's X already includes the extra room for the longer label.
  if origin=='bottom' and type(input_x)=='number' and
      type(r.ImGui_SetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,input_x)
  end
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,196) end
  local changed,name=r.ImGui_InputText(ctx,'##new_unified_group_name_'..origin,
    state.column_unified_new_name or '')
  if changed then state.column_unified_new_name=name end
  if origin=='top' then
    -- Keep the label, input, Create Group and Cancel on ONE baseline.
    r.ImGui_SameLine(ctx,0,8)
    local pushed=state.theme and type(state.theme.PushButton)=='function'
    if pushed then state.theme.PushButton(ctx,'confirm') end
    local create_pressed=r.ImGui_Button(ctx,'Create Group##create_unified_top',126,0)
    if pushed then state.theme.PopButton(ctx) end
    if create_pressed then
      local group,err=model:create_unified_group(state.column_unified_new_name)
      if group then
        state.column_unified_selected=group
        state.column_unified_add_group=group
        state.column_unified_create_from=nil
        state.metadata_editor=nil
        set_notice(state,'Created Unified group: '..MetadataGroups.label(group))
      else set_notice(state,'Create Unified group: '..tostring(err)) end
    end
    r.ImGui_SameLine(ctx,0,8)
    if r.ImGui_Button(ctx,'Cancel##create_unified_top_cancel',90,0) then
      state.column_unified_create_from=nil
    end
  end
  return true
end

local function draw_unified_add_fields(ctx,model,state)
  local r=reaper
  local pending=state.column_unified_add_pending
  if not pending then return end
  if state.theme and state.theme.PushText then state.theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,T('ADD SOURCE TO UNIFIED METADATA'))
  if state.theme and state.theme.PopText then state.theme.PopText(ctx) end
  r.ImGui_TextDisabled(ctx,pending.source:upper()..':'..pending.key)
  r.ImGui_Spacing(ctx)
  if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  local row_start_x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or nil
  r.ImGui_Text(ctx,'Unified group')
  r.ImGui_SameLine(ctx,0,12)
  local combo_x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or nil
  -- Reserve enough room for 'New group name' on the following line, so
  -- both the combo and the name input begin at EXACTLY the same X.
  if row_start_x and combo_x and type(r.ImGui_CalcTextSize)=='function' and
      type(r.ImGui_SetCursorPosX)=='function' then
    local new_label_w=tonumber((r.ImGui_CalcTextSize(ctx,'New group name'))) or 0
    local aligned_x=math.max(combo_x,row_start_x+new_label_w+12)
    if aligned_x>combo_x then r.ImGui_SetCursorPosX(ctx,aligned_x) end
    combo_x=aligned_x
  end
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,195) end
  local group=state.column_unified_add_group or 'category'
  local selected=draw_unified_group_combo(ctx,model,state,'##unified_add_target',group,'bottom')
  if selected then state.column_unified_add_group=selected;group=selected end
  if state.column_unified_create_from=='bottom' then
    draw_unified_create_form(ctx,model,state,'bottom',combo_x)
  else
    local entry=model.column_config.unified[group] or {}
    for _,s in ipairs(entry.sources or {}) do
      if s.source==pending.source and s.key:lower()==pending.key:lower() then
        r.ImGui_TextDisabled(ctx,T('Already in this group. Select another group.'))
        break
      end
    end
  end
end

local function draw_unified_add_submit(ctx,model,state,btn_h)
  local r=reaper
  local pending=state.column_unified_add_pending
  if not pending then return end
  local width=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 300
  local cancel_w=94
  local save_w=math.max(90,width-cancel_w-8)
  local pushed=state.theme and type(state.theme.PushButton)=='function'
  if pushed then state.theme.PushButton(ctx,'confirm') end
  local creating=state.column_unified_create_from=='bottom'
  local pressed=r.ImGui_Button(ctx,
    (creating and 'Create Group & Add Source' or 'Add to Unified Group')..'##assign_submit',
    save_w,btn_h or 34)
  if pushed then state.theme.PopButton(ctx) end
  r.ImGui_SameLine(ctx,0,8)
  if r.ImGui_Button(ctx,'Cancel##assign_cancel',cancel_w,btn_h or 34) then
    state.column_unified_add_pending=nil
    state.column_unified_create_from=nil
    return
  end
  if pressed then
    local group=state.column_unified_add_group or 'category'
    local ok,err
    if creating then
      group,err=model:create_unified_group(state.column_unified_new_name,pending.source,pending.key)
      ok=group~=nil
    else
      ok,err=model:add_unified_source(group,pending.source,pending.key)
    end
    if not ok then set_notice(state,'Unified assignment: '..tostring(err))
    else
      set_notice(state,'Added '..pending.source:upper()..':'..pending.key..' to '..MetadataGroups.label(group)..'.')
      state.column_unified_selected=group
      state.column_unified_create_from=nil
      state.column_unified_add_pending=nil
      state.metadata_editor=nil
      state.metadata_write_feedback=nil
    end
  end
end

local function draw_add_submit(ctx,model,state,btn_h)
  local r=reaper
  local pushed=state.theme and type(state.theme.PushButton)=='function'
  if pushed then state.theme.PushButton(ctx,'confirm') end
  local avail_w=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 180
  local pressed=r.ImGui_Button(ctx,'Add Column##column_add_submit',math.max(180,avail_w),btn_h or 34)
  if pushed then state.theme.PopButton(ctx) end
  if pressed then
    local source=state.column_add_source or 'user'
    local column,err,info=model:add_column(source,state.column_add_key,state.column_add_label,
      state.column_add_width,state.column_add_search,source=='user' and state.column_add_register~=false)
    if not column then set_notice(state,err)
    elseif err then set_notice(state,err)
    else
      local message='Added column: '..column.label
      if info and info.queued then
        message=message..T('. REAPER.ini registration prepared. Close REAPER, then run: ')..tostring(info.script_path)
      elseif info and info.registered then
        message=message..T('. Already registered in REAPER.ini as user')..tostring(info.index or -1)
      end
      set_notice(state,message)
      state.column_add_key='';state.column_add_label='';state.column_add_width=130
      state.column_add_preset_label=nil
    end
  end
end

local function centered_column_cell(ctx,text,checkbox,id,checked)
  local r=reaper
  local available=r.ImGui_GetContentRegionAvail and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
  local width=checkbox and (r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 20)
    or (r.ImGui_CalcTextSize and tonumber((r.ImGui_CalcTextSize(ctx,text))) or 0)
  if available>width and r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(available-width)*0.5)
  end
  if checkbox then return r.ImGui_Checkbox(ctx,id,checked) end
  r.ImGui_TextDisabled(ctx,text)
  return false
end
local function draw_column_row(ctx, model, state, column, index, count)
  local r = reaper
  r.ImGui_PushID(ctx, column.id)
  local function set_cell(idx)
    r.ImGui_TableSetColumnIndex(ctx,idx)
    Grid.observe_cell(ctx,idx+1)
    if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  end

  local frame_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24
  r.ImGui_TableNextRow(ctx,0,frame_h+6)
  set_cell(0)
  if column.locked then
    centered_column_cell(ctx,'Always',false)
  else
    local changed, value = centered_column_cell(ctx,nil,true,'##visible',column.visible ~= false)
    if changed then
      local _, err = model:update_column(column.id, { visible = value })
      if err then set_notice(state, err) end
    end
  end

  set_cell(1)
  if column.id == "filename" then
    centered_column_cell(ctx,'Always',false)
  else
    local changed, value = centered_column_cell(ctx,nil,true,'##searchable',column.searchable == true)
    if changed then
      local _, err = model:update_column(column.id, { searchable = value })
      if err then set_notice(state, err)
      else set_notice(state, T("Search columns updated; the in-memory search index was rebuilt.")) end
    end
  end

  set_cell(2)
  local label_buffer = state.column_label_buffers[column.id]
  if label_buffer == nil then label_buffer = column.label end
  fill_cell_width(ctx)
  local changed, new_label = r.ImGui_InputText(ctx, "##label", label_buffer)
  state.column_label_buffers[column.id] = new_label
  if changed and new_label and new_label:gsub("%s+", "") ~= "" then
    local _, err = model:update_column(column.id, { label = new_label })
    if err then set_notice(state, err) end
  end

  set_cell(3)
  local group=(column.source=='builtin' or column.source=='unified') and
    (model.column_config.unified or {})[column.source=='unified' and column.key or column.id]
  local tag_text=group and ('Unified Combination ('..#group.sources..' sources)')
    or (column.source=='builtin' and ('Built-in: '..column.key)
    or (column.source:upper()..': '..column.key))
  local can_add=column.source=='user' or column.source=='data'
  local start_x=r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx) or nil
  local total_w=r.ImGui_GetContentRegionAvail and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or nil
  local display=tag_text
  if can_add and total_w and r.ImGui_CalcTextSize then
    local limit=math.max(35,total_w-METADATA_TAG_PLUS_WIDTH-8)
    while #display>4 and r.ImGui_CalcTextSize(ctx,display)>limit do
      display=display:sub(1,-2)
    end
    if display~=tag_text then display=display:sub(1,-2)..'...' end
  end
  r.ImGui_Text(ctx,display)
  if can_add and type(r.ImGui_SameLine)=='function' then
    if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and
       r.ImGui_SetTooltip and display~=tag_text then r.ImGui_SetTooltip(ctx,tag_text) end
    r.ImGui_SameLine(ctx,0,0)
    if start_x and total_w and r.ImGui_SetCursorPosX then
      -- Align the BUTTON'S RIGHT EDGE with the Metadata Tag cell's content edge.
      -- Do not add an unexplained 2px gap to the right of this button.
      r.ImGui_SetCursorPosX(ctx,start_x+math.max(0,
        total_w-METADATA_TAG_PLUS_WIDTH-METADATA_TAG_PLUS_RIGHT_GAP))
    end
    if r.ImGui_Button(ctx,'+##unified_assign',METADATA_TAG_PLUS_WIDTH,frame_h) then
      state.column_unified_add_pending={source=column.source,key=column.key,label=column.label}
      state.column_unified_add_group=state.column_unified_selected or 'category'
    end
    if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
      r.ImGui_SetTooltip(ctx,T('Add this metadata tag to a Unified Metadata group.'))
    end
  end

  set_cell(4)
  local style=column.text_style or (column.id=='filename' and 'accent' or 'default')
  fill_cell_width(ctx)
  local style_combo_pushed=Palette.push_combo_text(ctx,state)
  if r.ImGui_BeginCombo(ctx,'##color_style',style=='accent' and 'Accent' or (style=='custom' and 'Custom' or 'Default')) then
    for _,choice in ipairs({'default','accent','custom'}) do
      if r.ImGui_Selectable(ctx,choice,style==choice) then
        local _,err=model:update_column(column.id,{text_style=choice})
        if err then set_notice(state,err) end
      end
    end
    r.ImGui_EndCombo(ctx)
  end
  Palette.pop_combo_text(ctx,style_combo_pushed)
  if style=='custom' and type(r.ImGui_ColorEdit4)=='function' then
    fill_cell_width(ctx)
    local changed,color=r.ImGui_ColorEdit4(ctx,'##text_color',tonumber(column.text_color) or 0xE4C886FF)
    if changed then model:update_column(column.id,{text_color=color}) end
  end

  set_cell(5)
  if column.source == "user" then
    if column.ini_index ~= nil then
      r.ImGui_TextDisabled(ctx, "Registered #" .. tostring(column.ini_index))
    elseif column.pending_ini then
      r.ImGui_TextDisabled(ctx, T("Pending, apply after REAPER closes"))
    else
      r.ImGui_TextDisabled(ctx, "Not registered")
    end
  elseif column.source == "builtin" then
    local mapped = {}
    for _, entry in ipairs(column.ini_columns or {}) do
      mapped[#mapped + 1] = "#" .. tostring(entry.index)
    end
    if #mapped > 0 then
      r.ImGui_TextDisabled(ctx, "Mapped " .. table.concat(mapped, ", "))
    else
      r.ImGui_TextDisabled(ctx, "Browser built-in")
    end
  else
    r.ImGui_TextDisabled(ctx, "Local only")
  end

  set_cell(6)
  if column.locked then
    r.ImGui_TextDisabled(ctx, "Required")
  elseif column.source ~= "builtin" then
    local cell_w = type(r.ImGui_GetContentRegionAvail) == 'function'
      and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or nil
    local btn_w = cell_w and math.max(60, cell_w) or 80
    if r.ImGui_Button(ctx, "Remove##remove_column", btn_w, 0) then
      -- The single checkbox below the table controls all subsequent Remove
      -- clicks. No per-row popup or second confirmation is shown.
      local os_name=type(r.GetOS)=='function' and tostring(r.GetOS()) or ''
      local also_reaper=state.column_remove_from_reaper==true and
        column.source=='user' and os_name:find('Win',1,true)~=nil
      local script_info
      if also_reaper then
        local script_dir=model.options and model.options.script_dir
        local ini_path=model.discovery and model.discovery.ini_path
        local info,err=IniRemoval.prepare(ini_path,script_dir,column.key,
          {pending_ini=column.pending_ini==true})
        if not info then
          -- An opted-in two-app deletion must not silently become JKK-only.
          set_notice(state,'Column not removed: '..tostring(err))
          r.ImGui_PopID(ctx)
          return
        end
        script_info=info
      end
      local removed,err=model:remove_column(column.id)
      if not removed then
        set_notice(state,'Removal failed: '..tostring(err))
      else
        state.column_label_buffers[column.id]=nil
        local message="Removed '"..tostring(column.label).."' from JKK."
        if script_info and script_info.script_path then
          message=message..T(' To also remove it from REAPER, close ALL REAPER instances and run: ')..script_info.script_path
        elseif script_info and script_info.not_registered then
          message=message..T(' REAPER has no registration for this USER tag.')
        elseif state.column_remove_from_reaper and column.source~='user' then
          message=message..T(' REAPER removal applies only to USER metadata columns.')
        end
        set_notice(state,message)
      end
    end
  end

  r.ImGui_PopID(ctx)
end

-- Group preference controls retain source identity across priority reorder.
local PRIORITY_DROP_TYPE='JKK_UNIFIED_PRIORITY_SOURCE'
local PRIORITY_INDENT=25
local ACTION_WIDTH=94
-- The source row height is now derived from the real button frame height.
-- Extra table padding is kept deliberately small by UNIFIED_SOURCE_CELL_PADDING_Y.

-- A payload identifies its source by stable key rather than by visible row,
-- so a group change while dragging cannot reorder an unrelated field.
local function priority_identity(group,source)
  return tostring(group)..'|'..tostring(source.source)..'|'..tostring(source.key)
end

local function draw_remove_group_source(ctx,model,state,group,index,source)
  local r=reaper
  local frame_height=type(r.ImGui_GetFrameHeight)=='function' and
    (tonumber(r.ImGui_GetFrameHeight(ctx)) or 24) or 24
  -- All group sources, including the only member of a user-defined group,
  -- can be removed. Only the grouping changes: source metadata stays intact.
  if r.ImGui_Button(ctx,'Remove##unified_remove',ACTION_WIDTH-10,frame_height) then
    state.column_unified_remove_pending={group=group,index=index}
  end
  if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
    r.ImGui_SetTooltip(ctx,T('Remove this source from the group without deleting its metadata.'))
  end
end

local function draw_priority_source(ctx,model,state,group,source,index,entry,pending,row_height)
  local r=reaper
  r.ImGui_PushID(ctx,priority_identity(group,source))
  local label=tostring(index)..'.  '..source.source:upper()..':'..source.key
  if type(r.ImGui_Selectable)=='function' then
    local width=type(r.ImGui_GetContentRegionAvail)=='function' and
      tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 220
    local frame_h=type(r.ImGui_GetFrameHeight)=='function' and
      tonumber(r.ImGui_GetFrameHeight(ctx)) or 24
    -- Selectable normally top-aligns its text, even when the hitbox is taller.
    -- Align inside the full, button-height drag target without changing DnD.
    local align=type(r.ImGui_StyleVar_SelectableTextAlign)=='function' and
      type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_PopStyleVar)=='function'
    if align then
      r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0,UNIFIED_SOURCE_TEXT_ALIGN_Y)
    end
    r.ImGui_Selectable(ctx,label..'##source_drag',false,0,math.max(70,width),
      frame_h+UNIFIED_SOURCE_ROW_EXTRA_HEIGHT)
    if align then r.ImGui_PopStyleVar(ctx,1) end
  else
    r.ImGui_Text(ctx,label)
  end
  if type(r.ImGui_BeginDragDropSource)=='function' and
      type(r.ImGui_SetDragDropPayload)=='function' and
      r.ImGui_BeginDragDropSource(ctx,0) then
    r.ImGui_SetDragDropPayload(ctx,PRIORITY_DROP_TYPE,priority_identity(group,source))
    r.ImGui_Text(ctx,'Move '..label)
    r.ImGui_EndDragDropSource(ctx)
  end
  if type(r.ImGui_BeginDragDropTarget)=='function' and
      type(r.ImGui_AcceptDragDropPayload)=='function' and
      r.ImGui_BeginDragDropTarget(ctx) then
    local accepted,payload=r.ImGui_AcceptDragDropPayload(ctx,PRIORITY_DROP_TYPE)
    if accepted and payload and payload~=priority_identity(group,source) then
      for from,other in ipairs(entry.sources) do
        if payload==priority_identity(group,other) then
          -- Apply after EndTable: never reorder a list during ipairs.
          pending.from=from
          pending.to=index
          break
        end
      end
    end
    r.ImGui_EndDragDropTarget(ctx)
  end
  if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) and
      type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,T('Drag and drop to change the Unified priority.'))
  end
  r.ImGui_PopID(ctx)
end

local function draw_source_table(ctx,model,state,group,entry)
  local r=reaper
  local pending={}
  local can_table=type(r.ImGui_BeginTable)=='function' and
    type(r.ImGui_TableNextRow)=='function' and
    type(r.ImGui_TableSetColumnIndex)=='function'
  local flags=0
  for _,name in ipairs({'ImGui_TableFlags_SizingStretchProp','ImGui_TableFlags_PadOuterX'}) do
    if type(r[name])=='function' then flags=flags | r[name]() end
  end
  -- Source order and membership only; there are no raw-column switches.
  local use_padding=can_table and type(r.ImGui_StyleVar_CellPadding)=='function' and
    type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_PopStyleVar)=='function'
  if use_padding then
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),
      UNIFIED_SOURCE_CELL_PADDING_X,UNIFIED_SOURCE_CELL_PADDING_Y)
  end
  local opened=not can_table or r.ImGui_BeginTable(ctx,'##unified_source_priority',2,flags)
  if opened then
    if can_table and type(r.ImGui_TableSetupColumn)=='function' then
      r.ImGui_TableSetupColumn(ctx,'Source',type(r.ImGui_TableColumnFlags_WidthStretch)=='function' and
        r.ImGui_TableColumnFlags_WidthStretch() or 0,1)
      r.ImGui_TableSetupColumn(ctx,'Remove',type(r.ImGui_TableColumnFlags_WidthFixed)=='function' and
        r.ImGui_TableColumnFlags_WidthFixed() or 0,ACTION_WIDTH)
    end
    local frame_h=type(r.ImGui_GetFrameHeight)=='function' and
      (tonumber(r.ImGui_GetFrameHeight(ctx)) or 0) or 0
    local row_height=frame_h+UNIFIED_SOURCE_ROW_EXTRA_HEIGHT
    for i,source in ipairs(entry.sources) do
      if can_table then
        r.ImGui_TableNextRow(ctx,0,row_height)
        r.ImGui_TableSetColumnIndex(ctx,0)
      end
      draw_priority_source(ctx,model,state,group,source,i,entry,pending,row_height)
      if can_table then
        r.ImGui_TableSetColumnIndex(ctx,1)
      else
        r.ImGui_SameLine(ctx,0,8)
        if type(r.ImGui_GetContentRegionAvail)=='function' and type(r.ImGui_GetCursorPosX)=='function'
          and type(r.ImGui_SetCursorPosX)=='function' then
          local remain=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or ACTION_WIDTH
          if remain>ACTION_WIDTH then
            r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+remain-ACTION_WIDTH)
          end
        end
      end
      r.ImGui_PushID(ctx,'raw_'..priority_identity(group,source))
      -- Both widgets use the same frame-height baseline inside their cells.
      draw_remove_group_source(ctx,model,state,group,i,source)
      r.ImGui_PopID(ctx)
    end
    if can_table then r.ImGui_EndTable(ctx) end
  end
  if use_padding then r.ImGui_PopStyleVar(ctx,1) end
  local remove=state.column_unified_remove_pending
  state.column_unified_remove_pending=nil
  if remove and remove.group==group then
    local ok,err=model:remove_unified_source(group,remove.index)
    if not ok then set_notice(state,'Remove source: '..tostring(err))
    else state.metadata_editor=nil;state.metadata_write_feedback=nil end
    return
  end
  if pending.from and pending.to then
    local ok,err=model:reorder_unified_source(group,pending.from,pending.to)
    if not ok then set_notice(state,'Priority reorder failed: '..tostring(err))
    else state.metadata_editor=nil;state.metadata_write_feedback=nil end
  end
end

local function draw_unified_preferences(ctx,model,state)
  local r=reaper
  if type(r.ImGui_CollapsingHeader)=='function' then
    if not r.ImGui_CollapsingHeader(ctx,T('UNIFIED METADATA / FALLBACK SOURCES')) then return end
  else
    r.ImGui_Text(ctx,T('UNIFIED METADATA / FALLBACK SOURCES'))
  end
  state.column_unified_selected=state.column_unified_selected or 'category'
  local group=state.column_unified_selected
  if not MetadataGroups.field_id(group) then group='category';state.column_unified_selected=group end
  local config=model.column_config or {}
  local entry=config.unified and config.unified[group]
  if not entry then return end

  -- The outlined panel begins beyond the collapse triangle, clearly
  -- separating nested controls from the title and the other settings.
  if type(r.ImGui_Indent)=='function' then r.ImGui_Indent(ctx,PRIORITY_INDENT) end
  local row_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 24
  -- Old formula reserved ~8px per source plus a large fixed 100px minimum.
  -- AutoResizeY makes the outlined panel hug its actual combo and source rows.
  local use_child=type(r.ImGui_BeginChild)=='function' and type(r.ImGui_EndChild)=='function'
  local border_flags=type(r.ImGui_ChildFlags_Borders)=='function' and r.ImGui_ChildFlags_Borders() or 1
  local auto_y=type(r.ImGui_ChildFlags_AutoResizeY)=='function' and r.ImGui_ChildFlags_AutoResizeY() or 0
  local content_h=0
  if auto_y==0 then
    -- Compatibility fallback for older ReaImGui installations.
    content_h=row_h+18+#entry.sources*(row_h+2*UNIFIED_SOURCE_CELL_PADDING_Y)
    if state.column_unified_create_from=='top' then content_h=content_h+row_h*2+10 end
    content_h=math.max(50,content_h)
  end
  local child_open=not use_child or r.ImGui_BeginChild(ctx,'##unified_preference_outline',0,
    content_h,border_flags|auto_y,0)
  if child_open then
    -- Keep the field combo and checkbox side-by-side, with a compact combo.
    if type(r.ImGui_SetNextItemWidth)=='function' then r.ImGui_SetNextItemWidth(ctx,196) end
    local selected=draw_unified_group_combo(ctx,model,state,'##unified_field',group,'top')
    if selected then group=selected;state.column_unified_selected=selected end
    local current=config.unified and config.unified[group]
    if current then entry=current end
    r.ImGui_SameLine(ctx,0,16)
    local changed,enabled=r.ImGui_Checkbox(ctx,'Enable Fallback##unified_enable_'..group,entry.enabled~=false)
    if changed then
      local ok,err=model:set_unified_fallback(group,enabled)
      if not ok then set_notice(state,'Fallback update failed: '..tostring(err))
      else state.metadata_editor=nil;state.metadata_write_feedback=nil end
    end
    draw_unified_create_form(ctx,model,state,'top')
    if #entry.sources==0 then
      r.ImGui_TextDisabled(ctx,T('No sources yet. Use the Metadata Tag + button to add one.'))
    else
      draw_source_table(ctx,model,state,group,entry)
    end
  end
  if use_child and child_open then r.ImGui_EndChild(ctx) end
  if type(r.ImGui_Unindent)=='function' then r.ImGui_Unindent(ctx,PRIORITY_INDENT) end
  r.ImGui_Separator(ctx)
end

-- Reused inside Settings -> Columns; no nested top-level Begin/End.
function M.draw_contents(ctx,model,state)
  local r=reaper
  state.column_label_buffers=state.column_label_buffers or {}
  local title_pushed = state.theme and type(state.theme.PushText) == "function"
  if title_pushed then state.theme.PushText(ctx, "accent") end
  r.ImGui_Text(ctx, "COLUMN MANAGER")
  if title_pushed then state.theme.PopText(ctx) end
  if model.column_config_warning then
    r.ImGui_TextColored(ctx, 0xD69B36FF, tostring(model.column_config_warning))
  end

  draw_unified_preferences(ctx,model,state)
  local columns = model:get_columns(false)
  local cw=COLUMN_TABLE_WIDTHS
  local columns_def={
    {name='Visible',fixed=true,width=cw.VISIBLE},
    {name='Search',fixed=true,width=cw.SEARCH},
    {name='Display Label',fixed=true,width=cw.DISPLAY_LABEL},
    {name='Metadata Tag',fixed=true,width=cw.METADATA_TAG},
    {name='Text Color',fixed=true,width=cw.TEXT_COLOR},
    {name='REAPER.ini',fixed=true,width=cw.REAPER_INI},
    {name='Actions',fixed=true,width=cw.ACTIONS},
  }
  local flags=0
  for _,name in ipairs({'ImGui_TableFlags_SizingFixedFit','ImGui_TableFlags_ScrollX','ImGui_TableFlags_ScrollY'}) do
    if type(r[name])=='function' then flags=flags | r[name]() end
  end

  local avail_w, avail_h = 600, 540
  if type(r.ImGui_GetContentRegionAvail)=='function' then
    local w, h = r.ImGui_GetContentRegionAvail(ctx)
    avail_w = tonumber(w) or 600
    avail_h = tonumber(h) or 540
  end

  local spacing_y=4
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local _,sy=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
    if sy then spacing_y=sy end
  end

  state.column_add_section_height = state.column_add_section_height or CREATE_COLUMN_INITIAL_HEIGHT
  local min_table_h = 95
  local min_bottom_h = 110
  -- Reserve one normal checkbox row immediately BELOW the columns table.
  local checkbox_h=(type(r.ImGui_GetFrameHeight)=='function'
    and tonumber(r.ImGui_GetFrameHeight(ctx)) or 24)+spacing_y
  local max_bottom_h = math.max(min_bottom_h,
    avail_h - min_table_h - SPLITTER_HEIGHT - spacing_y * 2 - checkbox_h)
  local bottom_h = math.max(min_bottom_h, math.min(max_bottom_h, state.column_add_section_height))
  local table_h = math.max(min_table_h,
    avail_h - bottom_h - SPLITTER_HEIGHT - spacing_y * 2 - checkbox_h)

  local table_id='column_manager_table##fixed_pixel_columns'
  local open,reason=Grid.begin_columns(ctx,table_id,columns_def,table_h,flags,1,true,true)
  if not open then
    if reason then error(reason) end
  else
    -- This fixed settings table has no native sorting: custom header row
    -- permits centering only VISIBLE and SEARCH without changing other cells.
    r.ImGui_TableNextRow(ctx,(r.ImGui_TableRowFlags_Headers and r.ImGui_TableRowFlags_Headers() or 0))
    for idx,col in ipairs(columns_def) do
      r.ImGui_TableSetColumnIndex(ctx,idx-1)
      if idx<=2 then
        local available=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
        local text_w=r.ImGui_CalcTextSize and tonumber((r.ImGui_CalcTextSize(ctx,col.name))) or 0
        if available>text_w and r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX then
          r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(available-text_w)*0.5)
        end
      end
      r.ImGui_Text(ctx,col.name)
    end
    for i,column in ipairs(columns) do
      draw_column_row(ctx,model,state,column,i,#columns)
    end
    local closed,finish_error=Grid.finish(ctx)
    if not closed then error(finish_error) end
  end

  -- Global, opt-in deletion mode. OFF by default each app launch.
  -- This checkbox stays visible rather than appearing on every Remove click.
  local can_edit_reaper=type(r.GetOS)=='function' and
    tostring(r.GetOS()):find('Win',1,true)~=nil
  if not can_edit_reaper and type(r.ImGui_BeginDisabled)=='function' then
    r.ImGui_BeginDisabled(ctx,true)
  end
  local changed,checked=r.ImGui_Checkbox(ctx,
    T('Also remove the REAPER column registration')..'##column_remove_from_reaper',
    can_edit_reaper and state.column_remove_from_reaper==true)
  if changed and can_edit_reaper then state.column_remove_from_reaper=checked==true end
  if not can_edit_reaper and type(r.ImGui_EndDisabled)=='function' then
    r.ImGui_EndDisabled(ctx)
  end

  local delta = Splitter.draw(ctx, 'column_manager_add_splitter', math.max(50, avail_w), SPLITTER_HEIGHT, state, 'y')
  if delta ~= 0 then
    state.column_add_section_height = math.max(min_bottom_h, math.min(max_bottom_h, bottom_h - delta))
    bottom_h = state.column_add_section_height
  end

  local btn_h = 34
  local form_h = math.max(50, bottom_h - btn_h - spacing_y)
  if type(r.ImGui_BeginChild)=='function' and type(r.ImGui_EndChild)=='function' then
    local child=r.ImGui_BeginChild(ctx,'##column_add_fields_scroll',0,form_h,0,0)
    if child then
      if state.column_unified_add_pending then draw_unified_add_fields(ctx,model,state)
      else draw_add_form_fields(ctx,model,state) end
    end
    if child then r.ImGui_EndChild(ctx) end
  else
    if state.column_unified_add_pending then draw_unified_add_fields(ctx,model,state)
    else draw_add_form_fields(ctx,model,state) end
  end
  if state.column_unified_add_pending then draw_unified_add_submit(ctx,model,state,btn_h)
  else draw_add_submit(ctx,model,state,btn_h) end
end

return M
