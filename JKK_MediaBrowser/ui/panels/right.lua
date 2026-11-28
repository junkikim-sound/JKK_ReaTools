-- @noindex
-- Named, persistent inspector layouts with readable 3-column metadata rows.
local Layouts = require("settings.layout_profiles")
local Profiles = require("ui.layout.profile_controls")
local Artwork = require("ui.media.artwork")
local ColumnConfig = require("database.metadata.column_config")
local MetadataGroups = require("database.metadata.metadata_groups")
local MediaFormat = require("ui.media.media_format")
local OpenParentFolder = require('ui.actions.open_parent_folder')
local MetadataEdit = require('ui.metadata.edit_actions')
local M = {}
local Chips = require('ui.search.chips')
local DisplaySettings = require('ui.layout.display_settings')
local Favorites = require('ui.panels.left.favorites_store')
local Collections = require('ui.panels.left.collections_store')
local Splitter = require('ui.components.splitter')
local ChildGuard = require('ui.components.child_window_guard')
-- Guard editor/metadata scroll children using current-window geometry, not
-- the opaque ImGui_DrawList handle (which cannot identify a native window).
local function scoped_child(ctx,id,height,drawer)
  local r=reaper
  local parent=ChildGuard.current(r,ctx)
  local visible=r.ImGui_BeginChild(ctx,id,0,height)
  local scope=ChildGuard.scope(id,parent,ChildGuard.current(r,ctx))
  if not ChildGuard.entered(scope) then return false end
  if visible then drawer() end
  local safe,reason=ChildGuard.can_end(r,ctx,scope)
  if not safe then
    if reason=='foreign' then error('Nested Inspector child scope mismatch ('..id..')',0) end
    return false
  end
  r.ImGui_EndChild(ctx)
  return true
end

local function mods_ctrl(ctx)
  local r=reaper
  if not (r.ImGui_GetKeyMods and r.ImGui_Mod_Ctrl) then return false end
  return (r.ImGui_GetKeyMods(ctx) & r.ImGui_Mod_Ctrl()) ~= 0
end
function M.ctrl_clicked(ctx)
  local r=reaper
  return mods_ctrl(ctx) and type(r.ImGui_IsItemClicked)=='function' and r.ImGui_IsItemClicked(ctx,0)
end
function M.find_metadata(state,model,source,key,value,item)
  -- Unified rows are presentation aliases, not searchable DB sources.
  -- Build a real filter on the raw USER/DATA key that supplied this value.
  if source=='unified' and item then
    local resolved,entry=MetadataGroups.resolve_source(item,key)
    if entry and tostring(resolved)==tostring(value) then
      source,key=entry.source,entry.key
    end
  end
  if source=='technical' then
    local aliases={duration={'r','l'},sample_rate={'s'},channels={'n'},bit_depth={'i'}}
    local data=item and item.data or {}
    local found
    for _,candidate in ipairs(aliases[key] or {}) do
      if data[candidate]~=nil and tostring(data[candidate])~='' then
        found=candidate;break
      end
    end
    if found then source='data';key=found;value=data[found] end
  end
  if source~='user' and source~='data' and source~='technical' then
    return nil,'No indexed metadata source for this field'
  end
  return Chips.add_metadata(state,model,source,key,value)
end
-- Rich tooltip: colored gestures are distinct from grey technical-field text.
local function path_tooltip(ctx,can_filter)
  local r=reaper
  if type(r.ImGui_BeginTooltip)=='function' and type(r.ImGui_EndTooltip)=='function' then
    r.ImGui_BeginTooltip(ctx)
    if can_filter then
      r.ImGui_TextColored(ctx,0xE4CB8AFF,'Ctrl + Click')
      r.ImGui_SameLine(ctx,0,5)
      r.ImGui_Text(ctx,': Create Folder Filter Block')
    end
    r.ImGui_TextDisabled(ctx,'Read Only Technical Field')
    r.ImGui_EndTooltip(ctx)
  elseif r.ImGui_SetTooltip then
    r.ImGui_SetTooltip(ctx,(can_filter and 'Ctrl + Click: Create Folder Filter Block\n' or '')
      ..'Read Only Technical Field')
  end
end
local function metadata_tooltip(ctx,editable,can_filter,details)
  local r=reaper
  if type(r.ImGui_BeginTooltip)~='function' or type(r.ImGui_EndTooltip)~='function' then
    if r.ImGui_SetTooltip then
      local text=can_filter and 'Ctrl + Click: Create Metadata Field Filter Block' or ''
      if editable then text=text..(text~='' and '\n' or '')..'Double Click: Edit Metadata Field'
      else text=text..(text~='' and '\n' or '')..'Read Only Technical Field' end
      if details and details~='' then text=text..'\n'..details end
      r.ImGui_SetTooltip(ctx,text)
    end
    return
  end
  r.ImGui_BeginTooltip(ctx)
  if can_filter then
    r.ImGui_TextColored(ctx,0xE4CB8AFF,'Ctrl + Click')
    r.ImGui_SameLine(ctx,0,5)
    r.ImGui_Text(ctx,': Create Metadata Field Filter Block')
  end
  if editable then
    r.ImGui_TextColored(ctx,0xE4CB8AFF,'Double Click')
    r.ImGui_SameLine(ctx,0,5)
    r.ImGui_Text(ctx,': Edit Metadata Field')
  else
    r.ImGui_TextDisabled(ctx,'Read Only Technical Field')
  end
  if details and details~='' then
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx,details)
  end
  r.ImGui_EndTooltip(ctx)
end
function M.center_text(ctx,text,disabled)
  local r=reaper
  if r.ImGui_CalcTextSize and r.ImGui_GetContentRegionAvail and r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    local width=r.ImGui_CalcTextSize(ctx,text)
    local avail=r.ImGui_GetContentRegionAvail(ctx)
    if width and avail>width then
      r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(avail-width)*.5)
    end
  end
  if disabled then r.ImGui_TextDisabled(ctx,text) else r.ImGui_Text(ctx,text) end
end

local DATA_NAMES = {
  t="Title", a="Artist", b="Library", y="Year", g="Category", c="Description",
  d="Detail", s="Sample Rate", n="Channels", r="Length", l="Duration",
  i="Bit Depth", m="Media",
}
local function duration(seconds)
  local n = tonumber(seconds)
  if not n then return "—" end
  local m = math.floor(n / 60)
  return string.format("%d:%05.2f", m, n - m * 60)
end
local function label_for(model, id)
  local unified_group=MetadataGroups.group_from_field_id(id)
  if unified_group then return MetadataGroups.label(unified_group) end
  local source, key = tostring(id):match("^([^:]+):(.*)$")
  if not source then return tostring(id) end
  local technical=({duration='Length',sample_rate='Sample Rate',channels='Channels',bit_depth='Bit Depth'})
  if source=='technical' then return technical[key] or key end
  local config = model.column_config
  local column=config and ColumnConfig.find(config,id)
  if column and column.label and column.label ~= "" then
    local group=MetadataGroups.group_for(source,key)
    if group and column.label==MetadataGroups.label(group) then
      return MetadataGroups.raw_label(source,key)
    end
    return tostring(column.label)
  end
  if MetadataGroups.group_for(source,key) then return MetadataGroups.raw_label(source,key) end
  if source == "data" then return DATA_NAMES[key] or key end
  if source == "user" then
    for _, preset in ipairs(ColumnConfig.get_user_tag_presets()) do
      if tostring(preset.key):lower() == key:lower() then return preset.label end
    end
  end
  local label = key:gsub("^IXML:USER:", ""):gsub("^ASWG:", "")
  return label -- string.gsub returns (string, count); ReaImGui accepts ONE text argument.
end
-- Inspector fields are driven ONLY by Column Manager, not by arbitrary
-- USER/DATA keys found in the database or media file.  Existing saved
-- Inspector presets may still contain old fields, so we also mask them at
-- draw/edit time rather than unexpectedly deleting user preset preferences.
local function available_fields(model, item)
  local values,seen={},{}
  local function add(id)
    if id and not seen[id] then seen[id]=true;values[#values+1]=id end
  end
  local technical={duration=true,sample_rate=true,channels=true,bit_depth=true}
  for _,column in ipairs(model and model.column_config and model.column_config.columns or {}) do
    if column.source=='unified' then
      if MetadataGroups.group_from_field_id(column.id) then add(column.id) end
    elseif column.source=='builtin' then
      if technical[column.id] then add('technical:'..column.id)
      elseif MetadataGroups.group_from_field_id('unified:'..column.id) then
        add('unified:'..column.id)
      else
        for _,alias in ipairs(column.aliases or {}) do
          local group=MetadataGroups.group_for(alias.source,alias.key)
          if group then add('unified:'..group) end
        end
      end
    elseif column.source=='user' or column.source=='data' then
      -- One metadata source has one presentation: grouped in its Unified row
      -- OR standalone in Inspector. No hidden Inspector Raw preference.
      local groups={}
      for group,entry in pairs(model.column_config.unified or {}) do
        for _,source in ipairs(entry.sources or {}) do
          if source.source==column.source and
              source.key:lower()==column.key:lower() then
            groups[#groups+1]=group
            break
          end
        end
      end
      if #groups==0 then
        if column.key~='j' then add(column.source..':'..column.key) end
      else
        table.sort(groups)
        for _,group in ipairs(groups) do add('unified:'..group) end
      end
    end
  end
  return values
end
local function allowed_field_ids(model)
  local allowed={}
  for _,id in ipairs(available_fields(model)) do allowed[id]=true end
  return allowed
end
local function configured_slot_fields(model,slot)
  local permitted=allowed_field_ids(model)
  local fields={}
  for _,id in ipairs(slot and slot.fields or {}) do
    if permitted[id] then fields[#fields+1]=id end
  end
  return fields
end
local function row_value(item, id)
  local unified_group=MetadataGroups.group_from_field_id(id)
  if unified_group then return MetadataGroups.resolve(item,unified_group) end
  local source, key = tostring(id):match("^([^:]+):(.*)$")
  if not source then return nil end
  if source=='technical' then
    local technical=item.technical or {}
    if key=='duration' then
      local n=technical.duration_seconds
      return n and duration(n) or tostring((item.data or {}).r or (item.data or {}).l or '')
    elseif key=='sample_rate' then return tostring(technical.sample_rate or (item.data or {}).s or '')
    elseif key=='channels' then return tostring(technical.channels or (item.data or {}).n or '')
    elseif key=='bit_depth' then return tostring(technical.bit_depth or (item.data or {}).i or '') end
  end
  local values = source == "user" and item.user or item.data
  local value = values and values[key]
  if value == nil then return nil end
  return tostring(value)
end
local function draw_field_editor(ctx, model, state, slot)
  local r = reaper
  r.ImGui_Separator(ctx)
  local fields = configured_slot_fields(model,slot)
  for i = 1, #fields do
    local id = fields[i]
    r.ImGui_PushID(ctx, "field_" .. id)
    local changed, visible = r.ImGui_Checkbox(ctx, "##shown", not (slot.hidden and slot.hidden[id]))
    if changed then
      slot.hidden[id] = not visible
      state.save_layout_profiles()
    end
    r.ImGui_SameLine(ctx)
    -- Drag the grab handle onto a different field. Unlike the old up/down
    -- buttons, this moves an entry in a single gesture and persists its order.
    r.ImGui_Selectable(ctx, "::  " .. label_for(model, id) .. "##dragfield", false)
    if type(r.ImGui_BeginDragDropSource) == "function" and
       type(r.ImGui_SetDragDropPayload) == "function" and
       r.ImGui_BeginDragDropSource(ctx, 0) then
      r.ImGui_SetDragDropPayload(ctx, "JKK_INSPECTOR_FIELD", id)
      r.ImGui_Text(ctx, label_for(model, id))
      r.ImGui_EndDragDropSource(ctx)
    end
    if type(r.ImGui_BeginDragDropTarget) == "function" and
       type(r.ImGui_AcceptDragDropPayload) == "function" and
       r.ImGui_BeginDragDropTarget(ctx) then
      local accepted, dragged_id = r.ImGui_AcceptDragDropPayload(ctx, "JKK_INSPECTOR_FIELD")
      if accepted and dragged_id ~= id and Layouts.move_field(slot, dragged_id, id) then
        state.save_layout_profiles()
      end
      r.ImGui_EndDragDropTarget(ctx)
    end
    r.ImGui_PopID(ctx)
  end
end
-- Preserve colored parent/leaf spans in one *continuous* wrapping layout.
-- DrawList text is measured by glyph; a wrap occurs only when the whole path
-- exceeds the actual value-cell width, never merely because the color changes.
function M.draw_wrapped_path(ctx,folder)
  local r=reaper
  local parent,leaf=tostring(folder):match('^(.*[/\\])([^/\\]+)$')
  parent,leaf=parent or '',leaf or tostring(folder)
  local all=parent..leaf
  local draw_ok=type(r.ImGui_GetWindowDrawList)=='function' and
    type(r.ImGui_DrawList_AddText)=='function' and type(r.ImGui_GetCursorScreenPos)=='function' and
    type(r.ImGui_GetContentRegionAvail)=='function' and type(r.ImGui_CalcTextSize)=='function' and
    type(r.ImGui_InvisibleButton)=='function'
  if not draw_ok then
    r.ImGui_TextWrapped(ctx,all)
    return
  end
  local width=math.max(32,(r.ImGui_GetContentRegionAvail(ctx) or 120)-5)
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local line_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 16
  local runs={}
  local line=1
  local line_width=0
  local function chars(text)
    local out={}
    if utf8 and utf8.codes then
      local ok=pcall(function()
        for _,cp in utf8.codes(text) do out[#out+1]=utf8.char(cp) end
      end)
      if ok then return out end
    end
    for i=1,#text do out[#out+1]=text:sub(i,i) end
    return out
  end
  for _,segment in ipairs({{parent,0x858A95FF},{leaf,0xF0F1F3FF}}) do
    for _,char in ipairs(chars(segment[1])) do
      local char_width=r.ImGui_CalcTextSize(ctx,char) or 7
      if line_width>0 and line_width+char_width>width then
        line=line+1;line_width=0
      end
      local last=runs[#runs]
      if last and last.line==line and last.color==segment[2] then
        last.text=last.text..char
      else
        runs[#runs+1]={line=line,color=segment[2],x=line_width,text=char}
      end
      line_width=line_width+char_width
    end
  end
  local dl=r.ImGui_GetWindowDrawList(ctx)
  for _,run in ipairs(runs) do
    r.ImGui_DrawList_AddText(dl,x+run.x,y+(run.line-1)*line_h,run.color,run.text)
  end
  r.ImGui_InvisibleButton(ctx,'##path_full_click',width,math.max(line_h,line*line_h))
end
-- Every inspector field (label and value) exposes the same copy action.
-- Do not change Ctrl+left click metadata-search behaviour.
local function metadata_copy_context(ctx,id,value,open_path,state)
  local r=reaper
  if type(r.ImGui_BeginPopupContextItem)~='function' then return end
  if r.ImGui_BeginPopupContextItem(ctx,id) then
    if r.ImGui_Selectable(ctx,':: Copy Field Content') then
      local text=tostring(value or '')
      local ok=false
      if type(r.ImGui_SetClipboardText)=='function' then
        ok=pcall(r.ImGui_SetClipboardText,ctx,text)
      end
      if not ok and type(r.CF_SetClipboard)=='function' then
        pcall(r.CF_SetClipboard,text)
      end
    end
    if open_path then
      if r.ImGui_Selectable(ctx,':: Open Containing Folder in Explorer / Finder') then
        local ok,err=OpenParentFolder.open(open_path,r)
        if not ok and state then state.notice=err end
      end
    end
    r.ImGui_EndPopup(ctx)
  end
end
local function unified_source_details(item,id)
  local group=MetadataGroups.group_from_field_id(id)
  if not group or not item then return nil end
  local value,chosen,rank=MetadataGroups.resolve_source(item,group)
  local sources=MetadataGroups.sources(group)
  local text={MetadataGroups.enabled(group) and 'Fallback: ON' or 'Fallback: OFF (primary only)'}
  if chosen then
    text[#text+1]='Resolved from: '..chosen.source:upper()..':'..chosen.key
    text[#text+1]='Source priority: '..rank..' / '..#sources
  else
    text[#text+1]='Resolved from: none (empty)'
  end
  for i,source in ipairs(sources) do
    local values=source.source=='user' and item.user or item.data
    local current=values and values[source.key]
    if current~=nil and tostring(current)~='' then
      local sample=tostring(current):gsub('[\r\n]',' ')
      text[#text+1]=tostring(i)..'. '..source.key..' = '..sample:sub(1,120)
    end
  end
  return table.concat(text,'\n')
end
local function show_metadata_table(ctx, model, state, slot, item, editor)
  local r = reaper
  local flags = 0
  for _, name in ipairs({ "ImGui_TableFlags_Resizable", "ImGui_TableFlags_BordersInnerV", "ImGui_TableFlags_BordersOuter", "ImGui_TableFlags_SizingStretchProp" }) do
    if type(r[name]) == "function" then flags = flags | r[name]() end
  end
  local opened = r.ImGui_BeginTable(ctx, slot.table_id or "jkk_inspector_profile_1", 2, flags, 0, 0, 0)
  if not opened then return end
  local cflag = type(r.ImGui_TableColumnFlags_WidthFixed) == "function" and r.ImGui_TableColumnFlags_WidthFixed() or 0
  slot.widths=slot.widths or {}
  r.ImGui_TableSetupColumn(ctx, "Metadata", cflag, slot.widths.label or 108)
  local stretch = type(r.ImGui_TableColumnFlags_WidthStretch) == "function" and r.ImGui_TableColumnFlags_WidthStretch() or 0
  r.ImGui_TableSetupColumn(ctx, "Value", stretch, 1)
  -- Ctrl+click the value instead of a dedicated Find button.
  -- Path is always visible, including for presets that hide all metadata.
  local multi=#(editor.items or {})>1
  local folder=MediaFormat.folder(item.path)
  if multi then
    local key=tostring(folder):gsub('\\','/'):gsub('/+$',''):lower()
    for i=2,#editor.items do
      local other=tostring(MediaFormat.folder(editor.items[i].path)):gsub('\\','/'):gsub('/+$',''):lower()
      if other~=key then folder='Multiple folders';break end
    end
  end
  local row_h=math.max(20,math.min(90,tonumber(state.layout_profiles.typography
    and state.layout_profiles.typography.inspector_row_height) or 27))
  local function cell_center()
    if r.ImGui_GetCursorPosY and r.ImGui_SetCursorPosY then
      local line=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
      local offset=math.max(0,math.floor((row_h-line)/2)-2)
      if offset>0 then r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+offset) end
    end
  end
  local path_filterable=folder~='' and folder~='Multiple folders'
  r.ImGui_TableNextRow(ctx,0,row_h)
  if r.ImGui_TableSetColumnIndex(ctx, 0) then
    cell_center();r.ImGui_TextDisabled(ctx, 'Path')
    if path_filterable and M.ctrl_clicked(ctx) then
      local _,err=Chips.select_folder(state,model,folder)
      state.notice=err
    elseif r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) then
      path_tooltip(ctx,path_filterable)
    end
    metadata_copy_context(ctx,'##inspector_path_label_copy',folder,item.path,state)
  end
  if r.ImGui_TableSetColumnIndex(ctx, 1) then
    cell_center()
    if multi then r.ImGui_TextDisabled(ctx,folder) else M.draw_wrapped_path(ctx,folder) end
    if path_filterable and M.ctrl_clicked(ctx) then
      local _,err=Chips.select_folder(state,model,folder)
      state.notice=err
    elseif r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) then
      path_tooltip(ctx,path_filterable)
    end
    metadata_copy_context(ctx,'##inspector_path_value_copy',folder,not multi and item.path or nil,state)
  end

  -- No column-name header row. The last fixed column stays at the right edge.
  for _, id in ipairs(configured_slot_fields(model,slot)) do
    if id ~= 'data:j' and not slot.hidden[id] then
      local value,mixed,staged=MetadataEdit.display(editor,id)
      if (value ~= nil and value ~= '') or state.layout_profiles.inspector_show_empty or editor.active==id then
        local source, key = id:match("^([^:]+):(.*)$")
        r.ImGui_PushID(ctx, id)
        r.ImGui_TableNextRow(ctx,0,row_h)
        if r.ImGui_TableSetColumnIndex(ctx, 0) then
          cell_center()
          if r.ImGui_GetContentRegionAvail then
            local measured = r.ImGui_GetContentRegionAvail(ctx)
            if measured and measured > 20 then
              local width=math.floor(measured+16)
              if math.abs((slot.widths.label or width)-width)>2 then
                slot.widths.label=width
                state.inspector_width_dirty=(state.inspector_width_dirty or 0)+1
                if state.inspector_width_dirty>=20 then state.save_layout_profiles();state.inspector_width_dirty=0 end
              end
            end
          end
          r.ImGui_TextDisabled(ctx, label_for(model, id))
          if value~='' and not mixed and not staged and M.ctrl_clicked(ctx) then
            local _,err=M.find_metadata(state,model,source,key,value,item)
            state.notice=err
          elseif r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) then
            metadata_tooltip(ctx,MetadataEdit.can_edit(id),value~='' and not mixed and not staged,
              unified_source_details(item,id))
          end
          metadata_copy_context(ctx,'##inspector_label_copy_'..id,value)
        end
        if r.ImGui_TableSetColumnIndex(ctx, 1) then
          cell_center()
          if editor.active==id then
            if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,-1) end
            if editor.focus then
              if r.ImGui_SetKeyboardFocusHere then r.ImGui_SetKeyboardFocusHere(ctx) end
              editor.focus=false
            end
            local changed,text=r.ImGui_InputText(ctx,'##metadata_inline_'..id,editor.text)
            if changed then editor.text=text end
            local enter=(r.ImGui_IsKeyPressed and r.ImGui_Key_Enter and (r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Enter())
              or (r.ImGui_Key_KeypadEnter and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_KeypadEnter()))))
            local esc=(r.ImGui_IsKeyPressed and r.ImGui_Key_Escape and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape()))
            local lost=(r.ImGui_IsItemDeactivated and r.ImGui_IsItemDeactivated(ctx))
            if esc then editor.active=nil
            elseif enter or lost then
              local ok,why=MetadataEdit.stage(editor,id,editor.text)
              if not ok then state.notice=why end
            end
          else
            local shown=mixed and 'Multiple values' or (value~='' and value or '—')
            if mixed or value=='' then r.ImGui_TextDisabled(ctx,shown)
            elseif staged then
              r.ImGui_TextColored(ctx,0xE4CB8AFF,shown)
            else r.ImGui_TextWrapped(ctx,shown) end
            local hovered=r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx)
            if hovered and r.ImGui_IsMouseDoubleClicked and r.ImGui_IsMouseDoubleClicked(ctx,0) then
              if MetadataEdit.can_edit(id) then
                editor.active=id;editor.text=mixed and '' or value;editor.focus=true
              else state.notice='This field contains read-only technical metadata' end
            elseif value~='' and not mixed and not staged and M.ctrl_clicked(ctx) then
              local _,err=M.find_metadata(state,model,source,key,value,item)
              state.notice=err
            elseif hovered then
              metadata_tooltip(ctx,MetadataEdit.can_edit(id),value~='' and not mixed and not staged,
              unified_source_details(item,id))
            end
            metadata_copy_context(ctx,'##inspector_value_copy_'..id,value)
          end
        end
        r.ImGui_PopID(ctx)
      end
    end
  end
  r.ImGui_EndTable(ctx)
end
local function accent_header(ctx, state)
  local r = reaper
  if state.theme and type(state.theme.PushText) == 'function' then
    state.theme.PushText(ctx, 'accent')
    r.ImGui_Text(ctx, 'FILE INSPECTOR')
    state.theme.PopText(ctx)
  else
    r.ImGui_TextColored(ctx, 0xE4CB8AFF, 'FILE INSPECTOR')
  end
end
local function right_align(ctx, required)
  local r = reaper
  if r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX and r.ImGui_GetContentRegionAvail then
    local x = r.ImGui_GetCursorPosX(ctx)
    local available = r.ImGui_GetContentRegionAvail(ctx)
    if available > required then r.ImGui_SetCursorPosX(ctx, x + available - required) end
  end
end
function M.draw(ctx, model, state)
  local r = reaper
  local editor=MetadataEdit.editor(state,model)
  local multi=#(editor.items or {})>1
  accent_header(ctx,state)
  r.ImGui_SameLine(ctx,0,4)
  local needed=Profiles.width('inspector')+30
  if r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx)<needed then
    r.ImGui_NewLine(ctx)
  end
  right_align(ctx,needed)
  -- Match every profile control to a fixed Y origin for this header.
  local anchor_y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
  Profiles.draw(ctx,state,'inspector')
  r.ImGui_SameLine(ctx,0,3)
  if anchor_y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,anchor_y) end
  DisplaySettings.draw(ctx,state,'inspector')
  r.ImGui_Separator(ctx)
  local item = editor.items[1]
  local art_prefs=state.layout_profiles and state.layout_profiles.artwork or {}
  local artwork_hidden=art_prefs.inspector==false and art_prefs.waveform~=true
  if not artwork_hidden and item then
    if multi then
      -- Artwork equality is evaluated incrementally, outside the render path.
      local common=Artwork.common_selection(state,editor.items,editor.stamp)
      Artwork.draw(ctx,state,common,'top',nil,nil,true)
    else Artwork.draw(ctx,state,item,'top') end
  end
  if not item then return end
  M.center_text(ctx,multi and 'Selected Multiple Files' or tostring(item.filename or '(unnamed file)'))
  -- Reserve identical vertical height for both single and multi selection.
  M.center_text(ctx,multi and ' ' or MediaFormat.spec(item.technical,item.extension),true)
  -- When both artwork locations have been unchecked there was no artwork
  -- left to right-click. Keep a discoverable rescue action on this same row.
  if artwork_hidden and not multi then
    right_align(ctx,105) -- same 105px width as Edit fields below
    if r.ImGui_Button(ctx,'Show Artwork##restore_inspector_artwork',105,0) then
      art_prefs.inspector=true
      state.save_layout_profiles()
    end
  end
  local action_width,action_inset=105,6
  local action_x=r.ImGui_GetCursorPosX(ctx)+math.max(0,
    r.ImGui_GetContentRegionAvail(ctx)-action_width-action_inset)
  r.ImGui_SetCursorPosX(ctx,action_x)
  if r.ImGui_Button(ctx,'Add Collection##inspector_collection_sound',action_width,0) and r.ImGui_OpenPopup then
    r.ImGui_OpenPopup(ctx,'##inspector_collection_menu')
  end
  if r.ImGui_BeginPopup and r.ImGui_BeginPopup(ctx,'##inspector_collection_menu') then
    for _,collection in ipairs(Collections.ensure(state.layout_profiles).slots) do
      if r.ImGui_Selectable(ctx,':: '..collection.name..'##inspector_collection_'..collection.id) then
        local paths={}
        for _,selected_item in ipairs(editor.items) do paths[#paths+1]=selected_item.path end
        local added,err=Collections.add_paths(state,collection.id,paths)
        state.notice=err or ('Added '..tostring(added)..' file(s) to '..collection.name)
      end
    end
    if r.ImGui_Selectable(ctx,':: + New Collection') then
      local c,err=Collections.add(state)
      if c then
        local paths={}
        for _,selected_item in ipairs(editor.items) do paths[#paths+1]=selected_item.path end
        local added,why=Collections.add_paths(state,c.id,paths)
        state.notice=why or ('Added '..tostring(added)..' file(s) to '..c.name)
      else state.notice=err end
    end
    r.ImGui_EndPopup(ctx)
  end
  -- A very short inspector must not build nested scroll children bigger
  -- than its parent: that can break EndChild on ReaImGui during live resize.
  local _, inspector_room = r.ImGui_GetContentRegionAvail(ctx)
  if inspector_room and inspector_room < 120 then
    r.ImGui_TextDisabled(ctx,'Expand panel to show metadata')
    return
  end
  r.ImGui_Separator(ctx)
  r.ImGui_TextDisabled(ctx, 'DESCRIPTION')
  local description=MetadataGroups.resolve(item,'description')
  local common_description,mixed_description=MetadataEdit.display(editor,'unified:description')
  if mixed_description then description='Multiple values'
  elseif common_description~='' then description=common_description
  else description='' end
  r.ImGui_TextWrapped(ctx, description and description~='' and tostring(description) or 'No description available')
  r.ImGui_Separator(ctx)
  local slot = Layouts.active(state.layout_profiles, 'inspector')
  if not slot then return end
  -- Retire the old embedded-image DATA field even from saved Inspector presets.
  -- The image itself remains available in the Artwork widget.
  local artwork_removed = false
  for i = #(slot.fields or {}), 1, -1 do
    if slot.fields[i] == 'data:j' then
      table.remove(slot.fields, i)
      artwork_removed = true
    end
  end
  if slot.hidden then slot.hidden['data:j'] = nil end
  local fields_migrated=MetadataGroups.migrate_inspector_slot(slot)
  if Layouts.ensure_fields(slot, available_fields(model, item)) or artwork_removed or fields_migrated then
    state.save_layout_profiles()
  end
  r.ImGui_TextDisabled(ctx, 'METADATA')
  r.ImGui_SameLine(ctx,0,7)
  local caption_w=(r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,'Empty Fields') or 82)
  local toolbar_w=action_width+action_inset+8+caption_w+29
  if r.ImGui_GetContentRegionAvail(ctx)<toolbar_w then r.ImGui_NewLine(ctx) end
  right_align(ctx,toolbar_w)
  local empty=state.layout_profiles.inspector_show_empty==true
  local changed,show=r.ImGui_Checkbox(ctx,'Empty Fields##inspector_show_empty',empty)
  if changed then
    state.layout_profiles.inspector_show_empty=show
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
  r.ImGui_SameLine(ctx,0,8)
  r.ImGui_SetCursorPosX(ctx,action_x)
  if r.ImGui_Button(ctx, (state.inspector_edit_fields and 'Close fields' or 'Edit fields') .. '##inspector_fields',action_width,0) then
    state.inspector_edit_fields = not state.inspector_edit_fields
  end
  if state.inspector_edit_fields then
    local editor_height = math.max(75, math.min(600,tonumber(state.inspector_editor_height) or 180))
    scoped_child(ctx,'inspector_field_options',editor_height,function()
      draw_field_editor(ctx,model,state,slot)
    end)
    -- Same 7px splitter, theme colors and hover feedback as the other panels.
    local splitter_width=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 100
    local delta=Splitter.draw(ctx,'inspector_editor_splitter',
      math.max(30,splitter_width),7,state,'y')
    if delta~=0 then
      state.inspector_editor_height=math.max(75,math.min(600,editor_height+delta))
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
  end
  local _, h = r.ImGui_GetContentRegionAvail(ctx)
  if h < 85 then
    r.ImGui_TextDisabled(ctx,'Expand inspector to view metadata')
    return
  end
  local saving=state.metadata_write_task
  local dirty=next(editor.pending or {})~=nil
  local feedback=state.metadata_write_feedback
  if feedback and feedback.stamp~=editor.stamp then feedback=nil end
  -- Reserve exactly one stable action row for the button AND its status text.
  -- Never create a second line when progress starts or finishes.
  local show_actions=dirty or saving or feedback
  local reserve=show_actions and 36 or 2
  local metadata_h=math.max(1,h-reserve)
  -- Text/table cells are not all interactive ImGui items. Protect the whole
  -- visible metadata table viewport from the global blank-space selection
  -- clearer, including gaps between rows and the empty part of a cell.
  if r.ImGui_GetCursorScreenPos and r.ImGui_GetContentRegionAvail then
    local x,y=r.ImGui_GetCursorScreenPos(ctx)
    local w=r.ImGui_GetContentRegionAvail(ctx)
    if type(x)=='number' and type(y)=='number' and type(w)=='number' then
      state._jkk_metadata_selection_rect={
        x1=x,y1=y,x2=x+math.max(0,w),y2=y+metadata_h}
    end
  end
  scoped_child(ctx,'metadata_scroll',metadata_h,function()
    show_metadata_table(ctx,model,state,slot,item,editor)
  end)
  if show_actions then
    local row_y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx) or 0
    local row_x=r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx) or 0
    local available=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 280
    local button_w=132
    local gap=8
    local status_width=math.max(0,available-button_w-gap)
    local status
    if saving then
      status=string.format('%s %d/%d',saving.stage or 'Saving WAV',saving.index or 0,#saving.paths)
    elseif feedback then
      status=feedback.message
    end
    if status and status_width>=24 then
      local displayed=status
      if r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,displayed)>status_width then
        -- Binary-search a width that fits; avoid splitting UTF-8 file names
        -- from save-error messages in the middle of a codepoint.
        local lo,hi,best=0,#status,''
        while lo<=hi do
          local n=math.floor((lo+hi)*.5)
          while n>0 do
            local b=status:byte(n+1)
            if not b or b<128 or b>=192 then break end
            n=n-1
          end
          local candidate=status:sub(1,n)..'...'
          if r.ImGui_CalcTextSize(ctx,candidate)<=status_width then
            best=candidate;lo=math.floor((lo+hi)*.5)+1
          else hi=math.floor((lo+hi)*.5)-1 end
        end
        displayed=best~='' and best or '...'
      end
      local button_h=(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx)) or 24
      local text_h=(r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx)) or 16
      if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,row_y+math.max(0,(button_h-text_h)*.5)) end
      if feedback and feedback.kind=='error' and r.ImGui_TextColored then
        r.ImGui_TextColored(ctx,0xE6A36BFF,displayed)
      else
        r.ImGui_TextDisabled(ctx,displayed)
      end
      if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
        r.ImGui_SetTooltip(ctx,status) -- full failure details, never truncated
      end
      if r.ImGui_SameLine then r.ImGui_SameLine(ctx,row_x+math.max(0,available-button_w),0) end
    else
      right_align(ctx,button_w)
    end
    if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,row_y) end
    local disabled=not dirty or saving~=nil
    if disabled and type(r.ImGui_BeginDisabled)=='function' then r.ImGui_BeginDisabled(ctx,true) end
    local confirm=state.theme and type(state.theme.PushButton)=='function'
      and pcall(state.theme.PushButton,ctx,'confirm')
    local clicked=r.ImGui_Button(ctx,'Apply Changes##metadata_apply',button_w,0)
    if feedback and r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
      r.ImGui_SetTooltip(ctx,feedback.message)
    end
    if confirm and state.theme.PopButton then state.theme.PopButton(ctx) end
    if disabled and type(r.ImGui_EndDisabled)=='function' then r.ImGui_EndDisabled(ctx) end
    if clicked and not disabled then
      local function error_feedback(why)
        local message='Metadata save failed: '..tostring(why)
        state.notice=message
        state.metadata_write_feedback={stamp=editor.stamp,kind='error',message=message}
      end
      -- Finish any InputText buffer before resolving real WAV tag keys.
      local ready=true
      if editor.active then
        local ok,why=MetadataEdit.stage(editor,editor.active,editor.text)
        if not ok then error_feedback(why);ready=false end
      end
      if ready then
        local entries,why=MetadataEdit.operations(editor)
        if not entries then error_feedback(why)
        elseif not next(entries) then
          MetadataEdit.clear(state)
          state.metadata_write_feedback=nil
        else
          local job,err=MetadataEdit.begin(state,model,entries)
          if not job then error_feedback(err) end
        end
      end
    end
  end
end
M.available_fields = available_fields
M.configured_slot_fields = configured_slot_fields
M.label_for = label_for
M.row_value = row_value
return M
