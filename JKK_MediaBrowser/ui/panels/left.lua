-- @noindex
--[[
JKK Media Browser
Module: ui/panels/left.lua
Version: 0.3.0

Database source selector, linked facets and a collapsible disk-directory tree.
The visible folder rows are flattened from the hierarchy before clipping so
large trees remain virtualized without creating a ListClipper per frame.
]]

local M = {}
local ListClipper = require("ui.components.list_clipper")
local Chips = require("ui.search.chips")
local Aliases = require("ui.panels.left.folder_aliases")
local FolderFinder = require("ui.panels.left.folder_search_aliases")
local DisplaySettings=require('ui.layout.display_settings')
local Favorites=require('ui.panels.left.favorites_store')
local FavoriteSection=require('ui.panels.left.favorites')
local CollectionSection=require('ui.panels.left.collections')
local HistorySection=require('ui.panels.left.history')
local Collections=require('ui.panels.left.collections_store')
local Splitter=require('ui.components.splitter')
local LeftSections=require('settings.left_sections')
local Palette=require('ui.theme.theme_palette')
local ChildGuard=require('ui.components.child_window_guard')
local WindowChrome=require('ui.window.chrome')
local NewDbName=require('ui.panels.left.create_database_name')
local Project=require('ui.project.current_project')
local UnrealProject=require('ui.project.unreal_project')
local Icons=require('ui.media.icons') -- assets/icons with text fallbacks

-- Create Database matches the fixed-size Favorite deletion confirmation.
-- Adjust only these values if the dialog layout needs explicit tuning.
local CREATE_DB_DIALOG_W, CREATE_DB_DIALOG_H = 360, 120
local CREATE_DB_LABEL = 'DB Name'
local CREATE_DB_INPUT_W = 190
local CREATE_DB_ROW_GAP = 8
local CREATE_DB_BUTTON_W, CREATE_DB_BUTTON_H = 102, 32
local CREATE_DB_BUTTON_GAP = 8

local function center_create_db_row(ctx, width)
  local r=reaper
  if type(r.ImGui_GetContentRegionAvail)~='function' or
     type(r.ImGui_GetCursorPosX)~='function' or
     type(r.ImGui_SetCursorPosX)~='function' then return end
  local available=r.ImGui_GetContentRegionAvail(ctx)
  if available>width then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(available-width)/2)
  end
end

-- Wrap long folder paths at separators so the context menu stays compact.
local function wrapped_folder_path(path, max_chars)
  local parts, line, result = {}, '', {}
  max_chars = max_chars or 48
  for part in tostring(path or ''):gmatch('[^/\\]+[/\\]?') do parts[#parts+1] = part end
  for _, part in ipairs(parts) do
    if #line > 0 and #line + #part > max_chars then
      result[#result+1] = line
      line = ''
    end
    while #part > max_chars do
      if line ~= '' then result[#result+1] = line; line = '' end
      result[#result+1] = part:sub(1,max_chars)
      part = part:sub(max_chars+1)
    end
    line = line .. part
  end
  if line ~= '' then result[#result+1] = line end
  return table.concat(result, '\n')
end

local TREE_EXT_SECTION = "JKK_MediaBrowser_UI"
local TREE_EXT_KEY = "expanded_folders_v2"
local TREE_DELIMITER = string.char(31)

-- Section title drag & drop. The collapse/create buttons remain independent;
-- only dragging the header text requests a new section order.
local function section(ctx, label, theme, action, action_width, drag_key, state, show_separator)
  local r=reaper
  local pushed = theme and type(theme.PushText) == 'function'
  if pushed then theme.PushText(ctx,'accent') end
  local drag_supported=drag_key and state and
    type(r.ImGui_BeginDragDropSource)=='function' and
    type(r.ImGui_SetDragDropPayload)=='function' and
    type(r.ImGui_BeginDragDropTarget)=='function' and
    type(r.ImGui_AcceptDragDropPayload)=='function' and
    type(r.ImGui_Selectable)=='function'
  if drag_supported then
    local text_w=type(r.ImGui_CalcTextSize)=='function' and r.ImGui_CalcTextSize(ctx,label) or #label*8
    -- Explicit width avoids a full-row Selectable overlapping the right-side
    -- collapse / create buttons. The title itself is the drag handle.
    r.ImGui_Selectable(ctx,label..'##jkk_left_heading_'..drag_key,false,0,
      math.max(62,text_w+9),0)
    if r.ImGui_BeginDragDropSource(ctx,0) then
      r.ImGui_SetDragDropPayload(ctx,'JKK_LEFT_SECTION_ORDER',drag_key)
      r.ImGui_Text(ctx,'Move '..label)
      r.ImGui_EndDragDropSource(ctx)
    end
    if r.ImGui_BeginDragDropTarget(ctx) then
      local accepted,source=r.ImGui_AcceptDragDropPayload(ctx,'JKK_LEFT_SECTION_ORDER')
      if accepted and source~=drag_key then
        -- Apply AFTER all sections are drawn; do not reorder within ipairs.
        state.left_section_pending_move={source=source,target=drag_key}
      end
      r.ImGui_EndDragDropTarget(ctx)
    end
  else
    r.ImGui_Text(ctx,label)
  end
  if pushed then theme.PopText(ctx) end
  if action then
    r.ImGui_SameLine(ctx)
    if r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX and r.ImGui_GetContentRegionAvail then
      local remain=r.ImGui_GetContentRegionAvail(ctx)
      local x=r.ImGui_GetCursorPosX(ctx)
      if remain>(action_width or 36) then r.ImGui_SetCursorPosX(ctx,x+remain-(action_width or 33)) end
    end
    action()
  end
  if show_separator~=false then r.ImGui_Separator(ctx) end
end

local function draw_database_combo(ctx, model, state)
  local r = reaper
  local preview = model:get_database_label()
  local choices={}
  if #model.available_databases>1 then choices[#choices+1]='__ALL_DATABASES__' end
  for _,entry in ipairs(model.available_databases or {}) do choices[#choices+1]=entry end
  local at=1
  for i,entry in ipairs(choices) do
    if entry=='__ALL_DATABASES__' and model.selection_mode=='all' then at=i;break end
    if entry==model.selected_database and model.selection_mode=='single' then at=i;break end
  end
  local function choose(entry)
    if not entry or state.db_edit_rescan_task or state.db_index_reload_task then return end
    local _,err=model:load_database(entry)
    state.query_input='';state.notice=err
  end
  local arrow_w,gap=22,3
  if Icons.button(ctx,state,'previous_db','nav_left','◀',arrow_w,nil,{size=12}) and #choices>0 then choose(choices[((at-2)%#choices)+1]) end
  r.ImGui_SameLine(ctx,0,gap)
  -- Keep the combobox between the two navigation buttons.
  local total=tonumber(state._database_combo_width) or 165
  local combo_w=math.max(54,total-arrow_w*2-gap*2)
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,combo_w) end
  local combo_x,combo_y=r.ImGui_GetCursorScreenPos(ctx)
  local combo_drawlist=r.ImGui_GetWindowDrawList and r.ImGui_GetWindowDrawList(ctx)
  local color_pushed=Palette.push_combo_text(ctx,state)
  -- The preview alone is painted centered; popup entries remain left-aligned.
  if r.ImGui_BeginCombo(ctx, "##current_database_select", ' ') then
    if state.db_index_reload_task then
      r.ImGui_TextDisabled(ctx,'Indexing database; selection available when complete...')
    else
    if #model.available_databases > 1 then
      if r.ImGui_Selectable(ctx, " ALL DATABASES", model.selection_mode == "all") then
        local _, err = model:load_database("__ALL_DATABASES__")
        state.query_input = ""
        state.notice = err
      end
      r.ImGui_Separator(ctx)
    end

    for i, db in ipairs(model.discovery and model.discovery.databases or {}) do
      local label = tostring(db.title or db.filename) .. (db.exists and "" or "  [Missing]")
      if db.exists then
        if r.ImGui_Selectable(ctx, ' ' .. label .. " ##db_" .. i, model.selection_mode == "single" and model.selected_database == db) then
          local _, err = model:load_database(db)
          state.query_input = ""
          state.notice = err
        end
      else
        r.ImGui_TextDisabled(ctx, label)
      end
    end
    end -- not reloading index
    r.ImGui_Separator(ctx)
    if r.ImGui_Selectable(ctx,' + New Database...##create_database_from_combo') then
      state.db_create_popup=true
      state.db_create_name=NewDbName.from_model(model,require('database.catalog.jkk_store'))
      state.db_create_focus_next=true
    end
    r.ImGui_EndCombo(ctx)
  end
  if combo_drawlist and combo_x and combo_y and r.ImGui_DrawList_AddText and r.ImGui_CalcTextSize then
    local room=math.max(25,combo_w-25)
    local label=tostring(preview or '')
    local shown=label
    -- Preserve multi-byte database titles when ellipsizing.
    while #shown>0 and r.ImGui_CalcTextSize(ctx,shown)>room do
      local ok,at=utf8 and utf8.offset and pcall(utf8.offset,shown,-1)
      shown=(ok and at) and shown:sub(1,at-1) or shown:sub(1,-2)
    end
    if shown~=label then
      while #shown>0 and r.ImGui_CalcTextSize(ctx,shown..'...')>room do
        local ok,at=utf8 and utf8.offset and pcall(utf8.offset,shown,-1)
        shown=(ok and at) and shown:sub(1,at-1) or shown:sub(1,-2)
      end
      shown=shown..'...'
    end
    local tw=r.ImGui_CalcTextSize(ctx,shown)
    local fh=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24
    local th=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
    local color=(Palette.get(state) or {}).text or 0xFFFFFFFF
    r.ImGui_DrawList_AddText(combo_drawlist,combo_x+math.max(4,(combo_w-21-tw)/2),
      combo_y+math.max(0,(fh-th)/2),color,shown)
  end
  r.ImGui_SameLine(ctx,0,gap)
  if Icons.button(ctx,state,'next_db','nav_right','▶',arrow_w,nil,{size=12}) and #choices>0 then choose(choices[(at%#choices)+1]) end
  if state.db_create_popup and r.ImGui_OpenPopup then
    r.ImGui_OpenPopup(ctx,'Create Database##jkk_create_db')
    state.db_create_popup=false
  end
  -- Match the Favorite delete confirmation: 360x120, fixed (not resizable).
  if r.ImGui_SetNextWindowSize then
    local appearing=type(r.ImGui_Cond_Appearing)=='function' and r.ImGui_Cond_Appearing() or 0
    r.ImGui_SetNextWindowSize(ctx,CREATE_DB_DIALOG_W,CREATE_DB_DIALOG_H,appearing)
  end
  if r.ImGui_SetNextWindowSizeConstraints then
    r.ImGui_SetNextWindowSizeConstraints(ctx,CREATE_DB_DIALOG_W,CREATE_DB_DIALOG_H,
      CREATE_DB_DIALOG_W,CREATE_DB_DIALOG_H)
  end
  local no_resize=type(r.ImGui_WindowFlags_NoResize)=='function' and r.ImGui_WindowFlags_NoResize() or 0
  if r.ImGui_BeginPopupModal and r.ImGui_BeginPopupModal(ctx,'Create Database##jkk_create_db',true,WindowChrome.flags(no_resize)) then
    if WindowChrome.header(ctx,'Create Database','create_db',state) then
      if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    end
    -- Center the full label/input pair, not just the input widget.
    if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
    local label_w=type(r.ImGui_CalcTextSize)=='function'
      and r.ImGui_CalcTextSize(ctx,CREATE_DB_LABEL) or 57
    center_create_db_row(ctx,label_w+CREATE_DB_ROW_GAP+CREATE_DB_INPUT_W)
    r.ImGui_Text(ctx,CREATE_DB_LABEL)
    r.ImGui_SameLine(ctx,0,CREATE_DB_ROW_GAP)
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,CREATE_DB_INPUT_W) end
    if state.db_create_focus_next then
      -- SetKeyboardFocusHere(0) applies to the *next* item (the InputText).
      if type(r.ImGui_SetKeyboardFocusHere)=='function' then r.ImGui_SetKeyboardFocusHere(ctx,0) end
      state.db_create_focus_next=nil
    end
    local input_flags=0
    if type(r.ImGui_InputTextFlags_AutoSelectAll)=='function' then
      input_flags=input_flags | r.ImGui_InputTextFlags_AutoSelectAll()
    end
    local enter_returns_true=type(r.ImGui_InputTextFlags_EnterReturnsTrue)=='function'
    if enter_returns_true then
      input_flags=input_flags | r.ImGui_InputTextFlags_EnterReturnsTrue()
    end
    local submitted,name=r.ImGui_InputText(ctx,'##jkk_create_db_name',state.db_create_name or '',input_flags)
    -- EnterReturnsTrue reports changed=false while typing: ALWAYS keep the
    -- returned string, otherwise typed text resets each frame.
    if type(name)=='string' then state.db_create_name=name end
    -- Older ReaImGui versions without EnterReturnsTrue still support Enter.
    local enter_fallback=not enter_returns_true
      and type(r.ImGui_IsItemFocused)=='function' and r.ImGui_IsItemFocused(ctx)
      and type(r.ImGui_IsKeyPressed)=='function'
      and type(r.ImGui_Key_Enter)=='function'
      and (r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Enter(),false)
        or (type(r.ImGui_Key_KeypadEnter)=='function' and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_KeypadEnter(),false)))
    if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
    -- Both buttons form a centered group, matching Delete Favorite.
    center_create_db_row(ctx,CREATE_DB_BUTTON_W*2+CREATE_DB_BUTTON_GAP)
    local styled=state.theme and type(state.theme.PushButton)=='function'
      and pcall(state.theme.PushButton,ctx,'confirm')
    local pressed_create=r.ImGui_Button(ctx,'Create##db_create_yes',CREATE_DB_BUTTON_W,CREATE_DB_BUTTON_H)
    if styled and type(state.theme.PopButton)=='function' then pcall(state.theme.PopButton,ctx) end
    if pressed_create or (submitted and enter_returns_true) or enter_fallback then
      local Store=require('database.catalog.jkk_store')
      local path,err=Store.create(state.db_create_name)
      if path then
        local filename=path:match('[^/\\]+$')
        local refreshed=select(1,model:initialize())
        if refreshed then
          for _,entry in ipairs(model.available_databases or {}) do
            if entry.filename==filename then model:load_database(entry);break end
          end
        end
        state.notice=require('ui.i18n').T('JKK database created.')
        if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
      else state.notice=tostring(err) end
    end
    r.ImGui_SameLine(ctx,0,CREATE_DB_BUTTON_GAP)
    if r.ImGui_Button(ctx,'Cancel##db_create_cancel',CREATE_DB_BUTTON_W,CREATE_DB_BUTTON_H) then
      if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    end
    r.ImGui_EndPopup(ctx)
  end
  Palette.pop_combo_text(ctx,color_pushed)
end

local function save_expanded_folders(state)
  if not state.layout_profiles or not state.save_layout_profiles then return end
  local paths = {}
  for path, is_open in pairs(state.expanded_folders or {}) do
    if is_open then paths[#paths + 1] = path end
  end
  table.sort(paths)
  state.layout_profiles.expanded_folder_paths=paths
  return state.save_layout_profiles()
end

local function load_expanded_folders(state, roots)
  if state.folder_tree_initialized then return end
  state.expanded_folders = state.expanded_folders or {}

  local saved=state.layout_profiles and state.layout_profiles.expanded_folder_paths
  if type(saved)=='table' then
    for _,path in ipairs(saved) do
      if type(path)=='string' then state.expanded_folders[path]=true end
    end
  else
    local raw = reaper.GetExtState and reaper.GetExtState(TREE_EXT_SECTION, TREE_EXT_KEY) or ""
    local prefix = "v1" .. TREE_DELIMITER
    if raw:sub(1, #prefix) == prefix then
      for path in raw:sub(#prefix + 1):gmatch("([^" .. TREE_DELIMITER .. "]+)") do
        state.expanded_folders[path] = true
      end
      if save_expanded_folders(state) and reaper.DeleteExtState then
        reaper.DeleteExtState(TREE_EXT_SECTION,TREE_EXT_KEY,true)
      end
    end
  end

  state.folder_tree_initialized = true
  state._folder_expansion_revision=(state._folder_expansion_revision or 0)+1
end

local function subtree_file_count(node)
  if node._browser_subtree_count then return node._browser_subtree_count end
  local total = tonumber(node.file_count) or 0
  for _, child in ipairs(node.children or {}) do
    total = total + subtree_file_count(child)
  end
  node._browser_subtree_count = total
  return total
end

local function folder_path_key(path)
  return tostring(path or ''):gsub(string.char(92),'/'):gsub('/+$',''):lower()
end

local function flatten_visible_tree(roots, expanded, output)
  output = output or {}
  local function visit(nodes, depth, parent)
    for _, node in ipairs(nodes or {}) do
      local has_children = node.project_scope=='root' or #(node.children or {}) > 0
      local row = {
        node = node,
        depth = depth,
        index = #output + 1,
        parent = parent,
        siblings = nodes, -- Parent's direct children, not every folder at this depth.
        has_children = has_children,
      }
      output[row.index] = row
      if has_children and expanded[node.path] then
        visit(node.children, depth + 1, row)
      end
    end
  end
  visit(roots, 0)
  return output
end

-- Flattening the complete open directory tree and allocating one path per
-- folder every GUI frame is unnecessary while the browser is idle. The roots
-- reference is stable until database reload; the expansion revision changes
-- only on explicit expand/collapse or programmatic reveal.
local function visible_folder_rows(state,roots)
  local entry=state._visible_folder_cache
  local revision=state._folder_expansion_revision or 0
  if entry and entry.roots==roots and entry.revision==revision then
    return entry.rows
  end
  local rows=flatten_visible_tree(roots,state.expanded_folders)
  local paths,by_path={},{}
  for i,row in ipairs(rows) do
    paths[i]=row.node.path
    by_path[folder_path_key(row.node.path)]=row
  end
  state.folder_visible_paths=paths
  state._visible_folder_cache={roots=roots,revision=revision,rows=rows,by_path=by_path}
  return rows
end

local toggle_state -- the browser state while the folder tree draws (icon tint)
local ROOT_TEXT_COLOR=0xA9DFFBFF -- Current Project / Database Folder label (and icon) color
local ROOT_LABEL_NUDGE=3 -- EDIT HERE: px the root labels are pushed down (they looked top-heavy)
local function nudge_root_label(r,ctx)
  if type(r.ImGui_GetCursorPosY)=='function' and type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+ROOT_LABEL_NUDGE)
  end
end
local function draw_toggle(ctx, node, expanded)
  local r = reaper
  if not node.has_children then
    if r.ImGui_Dummy then
      r.ImGui_Dummy(ctx, 20, 20)
    else
      r.ImGui_TextDisabled(ctx, "  ")
    end
    return false
  end

  local toggled = false
  -- The two tree ROOTS (Current Project, Database Folder) get their own icon
  -- in place of the arrow: assets/icons/Icon_Folder_Project.png and
  -- Icon_Folder_Database.png. Until those files exist, the arrow stays.
  -- (The Database Folder row passes the literal {has_children=true}.)
  local root_icon=node.root_icon or (node.node and node.node.project_scope=='root') and 'folder_project'
    or (node.node==nil and node.path==nil and node.has_children==true) and 'folder_database' or nil
  if root_icon and Icons.available(ctx,root_icon) then
    local size=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 20
    local x,y=r.ImGui_GetCursorScreenPos(ctx)
    toggled=r.ImGui_InvisibleButton(ctx,"##folder_expand",size,size)
    Icons.draw(ctx,toggle_state,root_icon,x+2,y+2,size-4,nil,false,ROOT_TEXT_COLOR) -- same color as the root label
    return toggled
  end
  if r.ImGui_ArrowButton and r.ImGui_Dir_Down and r.ImGui_Dir_Right then
    local direction = expanded and r.ImGui_Dir_Down() or r.ImGui_Dir_Right()
    -- Root rows: the fallback arrow uses the root label color too.
    local root_color=root_icon and type(r.ImGui_PushStyleColor)=="function" and type(r.ImGui_Col_Text)=="function"
    if root_color then r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),ROOT_TEXT_COLOR) end
    toggled = r.ImGui_ArrowButton(ctx, "##folder_expand", direction)
    if root_color then r.ImGui_PopStyleColor(ctx,1) end
  else
    toggled = r.ImGui_SmallButton(ctx, (expanded and "-" or "+") .. "##folder_expand")
  end
  return toggled
end

-- v2.8.15: all three left-hand lists use real two-column ImGui tables.
-- Explicit sizing flags are mandatory when supplying column width/weight.
local LEFT_CELL_PADDING_X=0 -- EDIT HERE: inset for Favorites, Collections, History, Folders
local LEFT_CELL_PADDING_Y=2 -- EDIT HERE: vertical spacing around each row
local LEFT_ITEM_INDENT=6
local function begin_left_table(ctx, id, first_label, second_label, action_width)
  local r=reaper
  local flags=(r.ImGui_TableFlags_SizingStretchProp and r.ImGui_TableFlags_SizingStretchProp() or 0)
  -- Genuine ImGui CellPadding (rather than cursor offsets) is safe for tables.
  if type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_CellPadding)=='function' then
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),LEFT_CELL_PADDING_X,LEFT_CELL_PADDING_Y)
  end
  if not r.ImGui_BeginTable(ctx,id,2,flags) then
    if type(r.ImGui_PopStyleVar)=='function' and type(r.ImGui_StyleVar_CellPadding)=='function' then
      r.ImGui_PopStyleVar(ctx,1)
    end
    return false
  end
  local stretch=r.ImGui_TableColumnFlags_WidthStretch and r.ImGui_TableColumnFlags_WidthStretch() or 0
  local fixed=r.ImGui_TableColumnFlags_WidthFixed and r.ImGui_TableColumnFlags_WidthFixed() or 0
  r.ImGui_TableSetupColumn(ctx,first_label,stretch,1)
  r.ImGui_TableSetupColumn(ctx,second_label ~= "" and second_label or "##Action",fixed,action_width+LEFT_CELL_PADDING_X*2)
  -- Headerless tables: retain two sizing columns but show only data rows.
  return true
end
local function end_left_table(ctx)
  local r=reaper
  r.ImGui_EndTable(ctx)
  if type(r.ImGui_PopStyleVar)=='function' and type(r.ImGui_StyleVar_CellPadding)=='function' then
    r.ImGui_PopStyleVar(ctx,1)
  end
end
local function left_row_height(ctx)
  local r=reaper
  return math.max(24,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 22)+3)
end
local function center_left_cell(ctx,height)
  local r=reaper
  if r.ImGui_GetCursorPosY and r.ImGui_SetCursorPosY then
    local frame=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 22
    local offset=math.max(0,math.floor((height-math.max(20,frame))/2))
    if offset>0 then r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+offset) end
  end
end
local function begin_left_row(ctx,height)
  local r=reaper
  r.ImGui_TableNextRow(ctx,0,height)
  r.ImGui_TableSetColumnIndex(ctx,0)
  center_left_cell(ctx,height)
  if r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+LEFT_ITEM_INDENT)
  end
end
local function left_text_right(ctx,value,emphasize)
  local r=reaper
  local str=tostring(value)
  if r.ImGui_CalcTextSize and r.ImGui_GetContentRegionAvail and
     r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    local width=r.ImGui_CalcTextSize(ctx,str)
    local space=r.ImGui_GetContentRegionAvail(ctx)
    if space>width+12 then r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+space-width-12) end
  end
  if emphasize and type(r.ImGui_TextColored)=='function' then
    r.ImGui_TextColored(ctx,0xE5EAF2FF,str)
  else
    r.ImGui_TextDisabled(ctx,str)
  end
end

local function highlight_left_row(ctx,selected,hovered_override,state)
  local r=reaper
  if not (r.ImGui_TableSetBgColor and r.ImGui_TableBgTarget_RowBg0) then return end
  local hovered=hovered_override
  if hovered==nil then hovered=r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) end
  if selected or hovered then
    -- Paint the entire table row, not just the text cell: the action column
    -- remains part of the same highlight all the way to the right edge.
    r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),
      selected and Palette.get(state).selected or Palette.get(state).hovered)
  end
end

local function delete_row_button(ctx,state,id,tooltip,row_h,icon)
  local r=reaper
  local w,h=26,row_h-4
  r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+2)
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local pal=Palette.get(state)
  local danger=pal.light and 0x9C2636FF or 0xFF8995FF
  r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Button(),0x00000000)
  r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ButtonHovered(),Palette.mix(pal.surface,danger,.23))
  r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ButtonActive(),Palette.mix(pal.surface,danger,.40))
  local clicked=r.ImGui_Button(ctx,'##'..id,w,h)
  r.ImGui_PopStyleColor(ctx,3)
  local hovered=r.ImGui_IsItemHovered(ctx)
  local dl=r.ImGui_GetWindowDrawList(ctx)
  local cx,cy=x+w/2,y+h/2
  local color=hovered and danger or Palette.mix(pal.text,pal.surface,.28)
  local size=math.max(1,math.min(14,h))
  if not (icon and Icons.draw(ctx,state,icon,cx-size/2,cy-size/2,size,nil,false,color)) then
    local line=r.ImGui_DrawList_AddLine
    line(dl,cx-6,cy-4,cx+6,cy-4,color,1.25)
    line(dl,cx-2,cy-6,cx+2,cy-6,color,1.25)
    line(dl,cx-4.5,cy-2,cx-3.5,cy+6,color,1.25)
    line(dl,cx+4.5,cy-2,cx+3.5,cy+6,color,1.25)
    line(dl,cx-3.5,cy+6,cx+3.5,cy+6,color,1.25)
    line(dl,cx,cy-1,cx,cy+3,color,1.1)
  end
  if hovered then r.ImGui_SetTooltip(ctx,tooltip) end
  return clicked,hovered
end

-- Visible-order range used by Shift-click and left-button drag selection.
function M.folder_range(visible,first,last)
  local a,b
  for i,path in ipairs(visible or {}) do
    if path==first then a=i end
    if path==last then b=i end
    if a and b then break end
  end
  local paths={}
  if a and b then
    for i=math.min(a,b),math.max(a,b) do paths[#paths+1]=visible[i] end
  end
  return paths
end
local function is_folder_selected(_,state,path,project_scope)
  local key=folder_path_key(path)
  if key==folder_path_key(Project.ROOT) then
    for _,b in ipairs(state.filter_blocks or {}) do if b.kind=='project' and not b.search_only then return true end end
    return false
  end
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='folder' and not b.search_only and (not not b.project_only)==(not not project_scope)
        and folder_path_key(b.path)==key then return true end
  end
  return false
end
-- Ctrl+click targets only the clicked folder's siblings (same parent).
-- A normal click still toggles just the clicked folder. Do not recurse into
-- sibling subtrees or touch other branches with the same numerical depth.
function M.toggle_sibling_folders(expanded_folders, row, open)
  local changed = false
  for _, sibling in ipairs(row.siblings or {row.node}) do
    if #(sibling.children or {}) > 0 then
      local previous = expanded_folders[sibling.path] == true
      if previous ~= open then
        expanded_folders[sibling.path] = open or nil
        changed = true
      end
    end
  end
  return changed
end

-- Folder right-click menu, shared by the Side tree and the Top Miller Columns.
-- Opens on the LAST drawn item (BeginPopupContextItem); right-click never selects.
local DatabaseUpdate=require('ui.database.database_update')

local function show_current_project_menu(ctx,state)
  local shown=(state.layout_profiles or {}).show_project_folder~=false
  if reaper.ImGui_MenuItem(ctx,':: Show Current Project',nil,shown) then
    state.layout_profiles.show_project_folder=not shown
    if not shown then Project.resume(state) end
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
end

local function folder_context_menu(ctx, model, state, node, original)
  local r = reaper
  -- Project folders get a lightweight read-only popup, never MediaDB rescan,
  -- editable aliases or on-disk modifications. Ordinary folder UI is intact.
  if node.project_scope and type(r.ImGui_BeginPopupContextItem)=='function' and
      r.ImGui_BeginPopupContextItem(ctx,'##project_folder_popup') then
    if r.ImGui_Selectable(ctx,node.project_scope=='root'
      and ':: Create Project Filter Block' or ':: Create Folder Filter Block') then
      local _,err=Chips.add_project_filter(state,model,
        (node.project_scope=='root' or node.path==Project.ROOT) and nil or node.path)
      if err then state.notice=err end
    end
    if node.project_scope=='root' then
      show_current_project_menu(ctx,state)
      UnrealProject.visibility_menu(ctx,state)
      if r.ImGui_Selectable(ctx,':: Show Missing Sources') then
        Chips.show_project_status(state,model,'missing')
      end
      if r.ImGui_Selectable(ctx,':: Show Unused Project Files') then
        Chips.show_project_status(state,model,'unused')
      end
      if Project.has_hidden_external(state) and
          r.ImGui_Selectable(ctx,':: Restore removed External Sources') then
        local _,count=Project.restore_hidden_external(state)
        state.notice=string.format('Restored %d External Source(s)',tonumber(count) or 0)
      end
    end
    if r.ImGui_Selectable(ctx,':: Refresh Project') then Project.invalidate(state) end
    if node.project_scope~='root' and node.project_scope~='external' then
      if r.ImGui_Selectable(ctx,':: Show in Explorer or Finder') and
          type(r.CF_ShellExecute)=='function' then
        pcall(r.CF_ShellExecute,node.path)
      end
      if r.ImGui_Selectable(ctx,':: Copy Path') and type(r.ImGui_SetClipboardText)=='function' then
        pcall(r.ImGui_SetClipboardText,ctx,node.path)
      end
    end
    r.ImGui_EndPopup(ctx)
  elseif not node.project_scope and type(r.ImGui_BeginPopupContextItem) == 'function' and
     r.ImGui_BeginPopupContextItem(ctx, '##folder_alias_popup') then
    if state.folder_alias_edit_path ~= node.path then
      state.folder_alias_edit_path = node.path
      state.folder_alias_edit_text = Aliases.get(state.folder_aliases, node.path, original)
    end
    r.ImGui_TextDisabled(ctx,'File Browsing')
    if r.ImGui_Selectable(ctx, ':: Show in Explorer or Finder') then
      local success = false
      if type(r.CF_ShellExecute) == 'function' then
        local ok, result = pcall(r.CF_ShellExecute, node.path)
        success = ok and result ~= false
      end
      if not success and type(r.CF_LocateInExplorer) == 'function' then
        local ok, result = pcall(r.CF_LocateInExplorer, node.path)
        success = ok and result ~= false
      end
      if not success then state.notice = 'Explorer/Finder unavailable. Install SWS / SWS 확장 필요' end
    end
    if r.ImGui_Selectable(ctx,':: Copy Path') then
      local ok=false
      if type(r.ImGui_SetClipboardText)=='function' then
        ok=pcall(r.ImGui_SetClipboardText,ctx,node.path)
      end
      if not ok and type(r.CF_SetClipboard)=='function' then
        pcall(r.CF_SetClipboard,node.path)
      end
    end
    if r.ImGui_Selectable(ctx, ':: Create / Edit Search Alias...##folder_search_alias_open') then
      state.folder_search_alias_pending={
        path=node.path,label=original,
        text=FolderFinder.get(state.layout_profiles,node.path),
        focus=true,
      }
    end
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx,'Folder operations')
    local mode,overwrite=DatabaseUpdate.context_action(ctx,'folder')
    if mode then
      state.pending_folder_action={kind=mode=='analyze' and 'analyze' or 'cache',
        mode=mode,path=node.path,overwrite=overwrite}
    end
    if r.ImGui_Selectable(ctx,':: Rescan missing and new') then
      state.pending_folder_action={kind='rescan_changed',path=node.path}
    end
    if r.ImGui_Selectable(ctx,':: Rescan all') then
      state.pending_folder_action={kind='rescan_all',path=node.path}
    end
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx, 'Full Path')
    r.ImGui_Text(ctx, ':: '..wrapped_folder_path(node.path, 48))
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx, 'Display Name (browser only)')
    local avail_w = type(r.ImGui_GetContentRegionAvail) == 'function'
      and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 240
    local popup_width = math.max(220, avail_w)
    if type(r.ImGui_SetNextItemWidth) == 'function' then
      r.ImGui_SetNextItemWidth(ctx, popup_width)
    end
    local _, draft = r.ImGui_InputText(ctx, '##folder_alias_name', state.folder_alias_edit_text or '')
    state.folder_alias_edit_text = draft
    -- Split the full popup width equally across both name actions.
    local popup_gap = 8
    local name_button_w = math.max(70, (popup_width - popup_gap) / 2)
    if r.ImGui_Button(ctx, 'Save name##folder_alias_save',name_button_w,0) then
      local ok, err = Aliases.set(state.folder_aliases, node.path, draft)
      if ok then state.save_layout_profiles();state.folder_alias_edit_path=nil else state.notice = err end
      if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    end
    r.ImGui_SameLine(ctx,0,popup_gap)
    if r.ImGui_Button(ctx, 'Use original##folder_alias_clear',name_button_w,0) then
      Aliases.set(state.folder_aliases, node.path, '')
      state.folder_alias_edit_path=nil
      state.save_layout_profiles()
      if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    end
    r.ImGui_EndPopup(ctx)
  end
end
M.folder_context_menu=folder_context_menu

local function root_action_button(ctx,caption,id,row_h)
  local r=reaper
  center_left_cell(ctx,row_h)
  if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  local width=math.max(66,(r.ImGui_CalcTextSize(ctx,'Refresh'))+18,
    (r.ImGui_CalcTextSize(ctx,'Add Path'))+18)
  local avail=r.ImGui_GetContentRegionAvail(ctx)
  r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.max(0,avail-width-3))
  return r.ImGui_Button(ctx,caption..'##'..id,width,0)
end

local function folder_click_modifiers(ctx)
  local r=reaper
  local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
  local ctrl=type(r.ImGui_Mod_Ctrl)=='function' and (mods & r.ImGui_Mod_Ctrl())~=0
  local shift=type(r.ImGui_Mod_Shift)=='function' and (mods & r.ImGui_Mod_Shift())~=0
  return ctrl,shift
end

local function select_folder_node(ctx,model,state,node)
  local ctrl,shift=folder_click_modifiers(ctx)
  local paths={node.path}
  if not node.project_scope and shift and type(state.folder_visible_paths)=='table' and state.folder_anchor_path then
    local range=M.folder_range(state.folder_visible_paths,state.folder_anchor_path,node.path)
    if #range>0 then paths=range end
  end
  local options={append=ctrl,toggle=ctrl and not shift}
  local _,err
  if node.project_scope or node.path==Project.ROOT then
    local path=node.path
    if node.project_scope=='root' or path==Project.ROOT then path=nil end
    _,err=Chips.select_project(state,model,path,options)
  else
    _,err=Chips.select_folders(state,model,paths,options)
  end
  if not shift then state.folder_anchor_path=node.path end
  if err then state.notice=err end
  return not ctrl and not shift
end

local function select_database_root(model,state)
  local _,err=Chips.select_folder(state,model,nil)
  state.folder_drag_anchor=nil
  state.folder_anchor_path=nil
  if err then state.notice=err end
end

local function is_database_root_selected(model,state)
  if model.folder_filter~=nil then return false end
  for _,b in ipairs(state.filter_blocks or {}) do
    if not b.search_only and (b.kind=='project' or (b.kind=='folder' and b.project_only)) then return false end
  end
  return true
end

local function draw_folder_row(ctx, model, state, row, measure)
  local r = reaper
  local node = row.node
  local actions=row.actions -- alternate catalog behavior; rendering stays identical
  local expanded = (state.expanded_folders or {})[node.path] == true
  if actions then expanded=row.expanded==true end
  local count = actions and actions.count(state,model,node) or subtree_file_count(node)
  local original = node.name ~= "" and node.name or node.path
  local name = node.project_scope and original or Aliases.get(state.folder_aliases, node.path, original)
  if actions then name=original end
  local label = name
  local row_h=left_row_height(ctx)
  begin_left_row(ctx,row_h)
  local row_y=measure and select(2,r.ImGui_GetCursorScreenPos(ctx))
  -- begin_left_row already centers both the arrow and row label.
  -- The same folder can appear in the Current Project tree AND in the
  -- database tree. Using the bare path as the ImGui ID made both rows share
  -- one ID ("2 visible items with conflicting ID"), so prefix by tree.
  r.ImGui_PushID(ctx, (actions and ('unreal:'..row.scope..'|') or
    node.project_scope and 'project:' or 'db:')..tostring(node.path))
  local folder_indent = LEFT_ITEM_INDENT + (row.depth * 14)
  if folder_indent > 0 and r.ImGui_Indent then
    r.ImGui_Indent(ctx, folder_indent)
  end

  if row.has_children then
    if draw_toggle(ctx, row, expanded) then
      if actions then
        actions.toggle(state,node.path)
      else
        local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
        local ctrl=type(r.ImGui_Mod_Ctrl)=='function' and (mods & r.ImGui_Mod_Ctrl())~=0
        local changed
        if ctrl then
          changed=M.toggle_sibling_folders(state.expanded_folders,row,not expanded)
        else
          state.expanded_folders[node.path]=not expanded or nil
          changed=true
        end
        if changed then
          state._folder_expansion_revision=(state._folder_expansion_revision or 0)+1
          save_expanded_folders(state)
        end
        end
    end
  else
    if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
    if r.ImGui_Dummy then r.ImGui_Dummy(ctx,20,20)
    else r.ImGui_Text(ctx,'  ') end
  end
  r.ImGui_SameLine(ctx, 0, 3)

  -- Draw the full-row highlight ourselves. Native Selectable's selected
  -- overlay was painted only behind the label and washed the folder text out
  -- when combined with the table row highlight.
  local text_pushed=false
  local pushed_header=0
  if r.ImGui_PushStyleColor and r.ImGui_Col_Text then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),
      node.project_scope=='root' and 0xA9DFFBFF or Palette.get(state).text)
    text_pushed=true
    -- Native selectable's gray HeaderHovered rectangle was drawn on top
    -- of the blue table row behind text. Disable only that native overlay.
    for _,key in ipairs({'ImGui_Col_Header','ImGui_Col_HeaderHovered','ImGui_Col_HeaderActive'}) do
      if type(r[key])=='function' then
        r.ImGui_PushStyleColor(ctx,r[key](),0x00000000)
        pushed_header=pushed_header+1
      end
    end
  end
  -- Root rows (Current Project): label centered vertically in the row.
  local center_root=node.project_scope=='root' and type(r.ImGui_PushStyleVar)=='function'
    and type(r.ImGui_StyleVar_SelectableTextAlign)=='function'
  if center_root then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0,0.5) end
  if node.project_scope=='root' then nudge_root_label(r,ctx) end
  local activated=r.ImGui_Selectable(ctx, label, false, 0, 0, row_h-6)
  if center_root then r.ImGui_PopStyleVar(ctx,1) end
  if pushed_header>0 then r.ImGui_PopStyleColor(ctx,pushed_header) end
  if text_pushed then r.ImGui_PopStyleColor(ctx,1) end
  local hovered=r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) or false
  -- A normal ImGui Selectable may only activate on mouse release. Seed the
  -- drag anchor on mouse DOWN, otherwise dragging across rows can never
  -- build a range before the first Selectable reports activation.
  if not actions and hovered and type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,0) then
    local ctrl,shift=folder_click_modifiers(ctx)
    if not ctrl and not shift then
      state.folder_drag_anchor=node.path
      state.folder_drag_last_path=node.path
      state.folder_anchor_path=node.path
    end
  end
  if activated then
    if actions then
      actions.select(state,model,node.path)
    else
      local plain=select_folder_node(ctx,model,state,node)
      -- A plain click can become a click-drag range in the current frame.
      -- Ctrl/Shift navigation remains a distinct operation.
      state.folder_drag_anchor=(not node.project_scope and plain) and node.path or nil
      state.folder_drag_last_path=node.path
    end
  end
  -- On a held mouse drag, the Selectable that started the drag may own the
  -- active ID; IsItemHovered can therefore be false on subsequent rows.
  -- Detect the pointer inside the native row rectangle when available.
  if not actions and not node.project_scope and state.folder_drag_anchor and type(r.ImGui_IsMouseDown)=='function' and
     r.ImGui_IsMouseDown(ctx,0) and type(r.ImGui_IsMouseDragging)=='function' and
     r.ImGui_IsMouseDragging(ctx,0) and state.folder_drag_last_path~=node.path then
    local hit=hovered
    if type(r.ImGui_IsMouseHoveringRect)=='function' and type(r.ImGui_GetItemRectMin)=='function'
       and type(r.ImGui_GetItemRectMax)=='function' then
      local x1,y1=r.ImGui_GetItemRectMin(ctx)
      local x2,y2=r.ImGui_GetItemRectMax(ctx)
      hit=r.ImGui_IsMouseHoveringRect(ctx,x1,y1,x2,y2,true)
    end
    if hit then
      local paths=M.folder_range(state.folder_visible_paths or {},state.folder_drag_anchor,node.path)
      if #paths>0 then
        local _,err=Chips.select_folders(state,model,paths)
        state.folder_drag_last_path=node.path
        if err then state.notice=err end
      end
    end
  end
  local selected=is_folder_selected(model,state,node.path,node.project_scope)
  if actions then selected=actions.is_selected(state,node.path) end
  highlight_left_row(ctx,selected,hovered,state)
  if actions then actions.context_menu(ctx,state,node)
  else folder_context_menu(ctx, model, state, node, original) end

  if folder_indent > 0 and r.ImGui_Unindent then
    r.ImGui_Unindent(ctx, folder_indent)
  end
  r.ImGui_TableSetColumnIndex(ctx,1)
  if node.project_scope=='root' then
    if root_action_button(ctx,'Refresh','project_refresh',row_h) then Project.invalidate(state) end
  else
    center_left_cell(ctx,row_h)
    if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
    left_text_right(ctx,count,selected or hovered)
  end
  r.ImGui_PopID(ctx)
  return row_y
end

local draw_left_item_selectable
local function draw_folders(ctx,model,state,geometry)
  local r=reaper
  toggle_state=state
  if type(r.ImGui_IsMouseDown)=='function' and not r.ImGui_IsMouseDown(ctx,0) then
    state.folder_drag_anchor=nil
    state.folder_drag_last_path=nil
  end
  if not begin_left_table(ctx,'##folder_directory_table','Folder','Files',84) then return end
  local row_h=left_row_height(ctx)
  if (state.layout_profiles or {}).show_project_folder~=false then
    local project_root=model.project_tree or
      {path=Project.ROOT,name='Current Project',project_scope='root',children={},file_count=0}
    load_expanded_folders(state,{project_root})
    local rows=flatten_visible_tree({project_root},state.expanded_folders)
    -- The PROJECT node and its real children share the native folder table.
    -- No extra panel and no new Search Results column are allocated.
    if state.pending_folder_reveal and model.project_tree then
      local target=folder_path_key(state.pending_folder_reveal)
      -- Match the actual directory branch first. A normal Library Same Folder
      -- action must not expand PROJECT and accidentally start a disk scan.
      -- External folders have a virtual ancestor, so propagate matching up.
      local function expand_if_matched(n)
        local key=folder_path_key(n.path)
        local matched=(key==target or target:sub(1,#key+1)==key..'/')
        for _,child in ipairs(n.children or {}) do
          if expand_if_matched(child) then matched=true end
        end
        if matched then state.expanded_folders[n.path]=true end
        return matched
      end
      if expand_if_matched(project_root) then
        rows=flatten_visible_tree({project_root},state.expanded_folders)
        for i,row in ipairs(rows) do
          if folder_path_key(row.node.path)==target then
            if type(r.ImGui_SetScrollY)=='function' then
              r.ImGui_SetScrollY(ctx,math.max(0,(i-3)*row_h))
            end
            state.pending_folder_reveal=nil
            break
          end
        end
      end
    end
    local function draw_project_row(i)
      if rows[i] then draw_folder_row(ctx,model,state,rows[i]) end
    end
    if not ListClipper.draw(ctx,state.project_folder_clipper,#rows,nil,draw_project_row) then
      for i=1,math.min(#rows,500) do draw_project_row(i) end
      if #rows>500 then
        begin_left_row(ctx,row_h)
        r.ImGui_TextDisabled(ctx,'Showing first 500 Project folders (ListClipper unavailable)')
      end
    end
  end
  UnrealProject.tree(ctx,model,state,{
    begin_left_row=begin_left_row,left_row_height=left_row_height,
    draw_toggle=draw_toggle,nudge_root_label=nudge_root_label,
    root_action_button=root_action_button,
    highlight_left_row=highlight_left_row,
    draw_left_item_selectable=draw_left_item_selectable,
    draw_folder_row=draw_folder_row,
  })
  begin_left_row(ctx,row_h)
  geometry.root_y=select(2,r.ImGui_GetCursorScreenPos(ctx))+geometry.scroll-geometry.top
  -- The library root is a separate collapsible tree branch, parallel to
  -- Current Project. Its label still selects the normal Library index.
  local root_expanded=(state.layout_profiles or {}).database_folders_expanded~=false
  -- Same Folder / Source Reveal must be able to expose a Library file even
  -- when the user previously collapsed the Database Folder branch.
  if state.pending_folder_reveal and not root_expanded then
    local key=folder_path_key(state.pending_folder_reveal)
    local project_match=false
    for _,entry in ipairs(model.project_items or {}) do
      local path=folder_path_key(entry.path)
      if path==key or path:sub(1,#key+1)==key..'/' then
        project_match=true;break
      end
    end
    if not project_match then
      root_expanded=true
      state.layout_profiles.database_folders_expanded=true
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
  end
  -- EXACTLY the same ArrowButton/SmallButton fallback and row baseline as
  -- draw_folder_row(): no smaller root-only toggle and no manual Y offset.
  r.ImGui_PushID(ctx,'database_folder_root')
  if draw_toggle(ctx,{has_children=true},root_expanded) then
    root_expanded=not root_expanded
    state.layout_profiles.database_folders_expanded=root_expanded
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
  r.ImGui_PopID(ctx)
  r.ImGui_SameLine(ctx,0,3)
  local all_color=false
  if r.ImGui_PushStyleColor and r.ImGui_Col_Text then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),0xA9DFFBFF)
    all_color=true
  end
  local native_header=0
  if r.ImGui_PushStyleColor then
    for _,key in ipairs({'ImGui_Col_Header','ImGui_Col_HeaderHovered','ImGui_Col_HeaderActive'}) do
      if r[key] then r.ImGui_PushStyleColor(ctx,r[key](),0x00000000);native_header=native_header+1 end
    end
  end
  local center_all=type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_SelectableTextAlign)=='function'
  if center_all then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0,0.5) end
  nudge_root_label(r,ctx)
  local all_activated=r.ImGui_Selectable(ctx,'Database Folder##database_folder',false,0,0,row_h-6)
  if center_all then r.ImGui_PopStyleVar(ctx,1) end
  if native_header>0 then r.ImGui_PopStyleColor(ctx,native_header) end
  if all_color then r.ImGui_PopStyleColor(ctx,1) end
  local all_hovered=r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) or false
  if all_activated then select_database_root(model,state) end
  local all_selected=is_database_root_selected(model,state)
  highlight_left_row(ctx,all_selected,all_hovered,state)
  r.ImGui_TableSetColumnIndex(ctx,1)
  center_left_cell(ctx,row_h)
  if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  -- Existing in-memory Library index count; NEVER scan the database in the UI loop.
  local db_total=model.index and model.index.stats and model.index.stats.item_count
  if type(db_total)~='number' then
    db_total=model.index and model.index.items and #model.index.items or 0
  end
  left_text_right(ctx,math.max(0,db_total),all_selected or all_hovered)
  if not root_expanded then
    end_left_table(ctx)
    return
  end

  local roots=type(model.get_folder_roots)=='function' and model:get_folder_roots() or {}
  if #roots==0 then
    begin_left_row(ctx,row_h)
    r.ImGui_TextDisabled(ctx,'No directory data')
    end_left_table(ctx)
    return
  end
  load_expanded_folders(state,roots)
  -- Newly discovered source roots also start collapsed; Same Folder uses
  -- pending_folder_reveal below to expand the required ancestors only.
  if state.pending_folder_reveal then
    local target=state.pending_folder_reveal:gsub('\\','/'):lower()
    local function expand_path(nodes)
      for _,node in ipairs(nodes or {}) do
        local candidate=tostring(node.path or ''):gsub('\\','/'):lower()
        if candidate~='' and (target==candidate or target:sub(1,#candidate+1)==candidate..'/') then
          state.expanded_folders[node.path]=true
          expand_path(node.children)
        end
      end
    end
    expand_path(roots)
    state._folder_expansion_revision=(state._folder_expansion_revision or 0)+1
    save_expanded_folders(state)
  end
  -- Hiding and reshowing the browser rebuilds these ImGui windows, so the
  -- folder tree's scroll is remembered here and put back on reopen.
  local folder_pending=state._folder_scroll_pending
  if folder_pending and type(r.ImGui_SetScrollY)=='function' then
    r.ImGui_SetScrollY(ctx,folder_pending.y or 0)
    folder_pending.tries=(folder_pending.tries or 0)+1
    local max_y=type(r.ImGui_GetScrollMaxY)=='function' and r.ImGui_GetScrollMaxY(ctx) or math.huge
    if folder_pending.tries>=8 or (max_y>=(folder_pending.y or 0) and folder_pending.tries>=2) then
      state._folder_scroll_pending=nil
    end
  elseif type(r.ImGui_GetScrollY)=='function' then
    state._folder_last_scroll=tonumber(r.ImGui_GetScrollY(ctx)) or state._folder_last_scroll
  end

  local visible_rows=visible_folder_rows(state,roots)
  geometry.tree=state._visible_folder_cache
  if state.pending_folder_reveal then
    -- The folder list is not the top of this scrolling child (Favorites and
    -- Collections sit above it), so measure where the rows actually start
    -- instead of assuming row 1 is at y = 0.
    local base=type(r.ImGui_GetCursorPosY)=='function' and r.ImGui_GetCursorPosY(ctx) or 0
    local view=type(r.ImGui_GetContentRegionAvail)=='function'
      and select(2,r.ImGui_GetContentRegionAvail(ctx)) or 0
    for i,row in ipairs(visible_rows) do
      if row.node.path:gsub('\\','/'):lower()==state.pending_folder_reveal:gsub('\\','/'):lower() then
        if type(r.ImGui_SetScrollY)=='function' then
          r.ImGui_SetScrollY(ctx,math.max(0,base+(i-1)*row_h-view*0.4))
        end
        break
      end
    end
    -- The approximation above only has to bring the row into the clipper's
    -- range; the exact centring happens when the row is really drawn.
    state.folder_reveal_pending=state.pending_folder_reveal:gsub('\\','/'):lower()
    state.folder_reveal_frames=8
    state.pending_folder_reveal=nil
  end
  if state.folder_reveal_frames then
    state.folder_reveal_frames=state.folder_reveal_frames-1
    if state.folder_reveal_frames<=0 then
      state.folder_reveal_frames=nil
      state.folder_reveal_pending=nil
    end
  end
  local first_y,first_index
  local function draw_row(i)
    local row=visible_rows[i]
    if row then
      local y=draw_folder_row(ctx,model,state,{node=row.node,depth=row.depth+1,
        has_children=row.has_children,siblings=row.siblings},not geometry.pitch)
      if y then
        if not first_y then first_y,first_index=y,i
        elseif i>first_index and y>first_y then
          geometry.pitch=(y-first_y)/(i-first_index)
          geometry.first_y=first_y+geometry.scroll-geometry.top-(first_index-1)*geometry.pitch
        end
      end
      local wanted=state.folder_reveal_pending
      if wanted and tostring(row.node.path or ''):gsub('\\','/'):lower()==wanted then
        if type(r.ImGui_SetScrollHereY)=='function' then r.ImGui_SetScrollHereY(ctx,0.4) end
        state.folder_reveal_pending=nil
        state.folder_reveal_frames=nil
      end
    end
  end
  -- Table row height also includes CellPadding. Let ImGui measure the actual
  -- first row instead of passing an underestimated fixed height to the clipper.
  local clipped=ListClipper.draw(ctx,state.folder_clipper,#visible_rows,nil,draw_row)
  if not clipped then
    local max_rows=math.min(#visible_rows,500)
    for i=1,max_rows do draw_row(i) end
    if #visible_rows>max_rows then
      begin_left_row(ctx,row_h)
      r.ImGui_TextDisabled(ctx,'Showing first 500 folders (ListClipper unavailable)')
    end
  end
  geometry.first_y=geometry.first_y or (first_y and first_y+geometry.scroll-geometry.top)
  geometry.pitch=geometry.pitch or row_h
  end_left_table(ctx)
end

local function header_control(ctx,state,title,group,group_id)
  section(ctx,title,state.theme,function()
    local h=reaper.ImGui_GetFrameHeight and reaper.ImGui_GetFrameHeight(ctx) or 24
    if reaper.ImGui_Button(ctx,(group.visible and '▼' or '▶')..'##'..group_id,25,h) then
      group.visible=not group.visible
      state.save_layout_profiles()
    end
  end,25,group_id == 'favorite_visible' and 'favorites' or nil,state,group.visible)
end
local function fit_label(ctx,value,reserved)
  local r=reaper
  local max_w=(r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 190)-(reserved or 10)
  local measure=r.ImGui_CalcTextSize
  local name=tostring(value or '')
  if not measure or measure(ctx,name)<=max_w then return name end
  local chars={}
  if utf8 and utf8.codes then
    pcall(function() for _,code in utf8.codes(name) do chars[#chars+1]=utf8.char(code) end end)
  end
  if #chars==0 then for ch in name:gmatch('.') do chars[#chars+1]=ch end end
  while #chars>1 and measure(ctx,table.concat(chars)..'...')>max_w do table.remove(chars) end
  return table.concat(chars)..'...'
end
-- Every list owns a table, including empty lists. Their common row geometry
-- keeps names, counts and delete buttons aligned when dragged between sections.
-- Some native ReaImGui environments can return to the parent window if a
-- clipped BeginChild fails to establish an active child. An unconditional
-- EndChild in that state pops the OUTER left_panel. Compare the actual
-- parent/child WINDOW GEOMETRY rather than an opaque DrawList wrapper.
-- Top layout Navigation Tabs set state._nav_section_scroll around a section
-- draw so each tab keeps its own list scroll position across tab switches,
-- panel collapse and layout changes. The Side panel never sets it.
local nav_scroll_state
local function begin_section_child(ctx,id,height)
  local r=reaper
  local parent=ChildGuard.current(r,ctx)
  local visible=r.ImGui_BeginChild(ctx,id,0,height)
  local child=ChildGuard.current(r,ctx)
  local scope=ChildGuard.scope(id,parent,child)
  local rec=nav_scroll_state
  if rec and visible and ChildGuard.entered(scope) then
    scope.nav_scroll=rec
    if rec.restore and type(r.ImGui_SetScrollY)=='function' and type(r.ImGui_GetScrollY)=='function' then
      -- Restoring the user's last position (not an automatic scroll).
      if math.abs((tonumber(r.ImGui_GetScrollY(ctx)) or 0)-(rec.y or 0))>0.5 and (rec.restore_frames or 0)<3 then
        r.ImGui_SetScrollY(ctx,rec.y or 0)
        rec.restore_frames=(rec.restore_frames or 0)+1
      else
        rec.restore=false;rec.restore_frames=0
      end
    end
  end
  return visible and ChildGuard.entered(scope),scope
end
local function end_section_child(ctx,scope)
  if not ChildGuard.entered(scope) then return end
  local r=reaper
  local rec=scope.nav_scroll
  if rec and not rec.restore and type(r.ImGui_GetScrollY)=='function' then
    rec.y=tonumber(r.ImGui_GetScrollY(ctx)) or rec.y
  end
  local safe,reason=ChildGuard.can_end(r,ctx,scope)
  if not safe then
    if reason=='foreign' then
      error('Nested ReaImGui child scope mismatch ('..scope.name..')',0)
    end
    return -- already returned to parent; do not pop the outer child
  end
  r.ImGui_EndChild(ctx)
end

local SECTION_MIN_HEIGHT=66
local SECTION_SPLITTER_HEIGHT=7
local SECTION_REMAINING_RESERVE=118 -- header + minimum content + drag boundary
local function content_height(ctx,saved,remaining)
  local r=reaper
  local _,avail=r.ImGui_GetContentRegionAvail(ctx)
  avail=tonumber(avail) or 250
  if remaining==0 then return math.max(SECTION_MIN_HEIGHT,avail-2) end
  return math.max(SECTION_MIN_HEIGHT,
    math.min(math.max(SECTION_MIN_HEIGHT,tonumber(saved) or 145),
      avail-remaining*SECTION_REMAINING_RESERVE))
end
draw_left_item_selectable=function(ctx, label, row_h)
  local r=reaper
  if r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+LEFT_ITEM_INDENT)
  end
  local pushed_header=0
  if r.ImGui_PushStyleColor then
    for _,key in ipairs({'ImGui_Col_Header','ImGui_Col_HeaderHovered','ImGui_Col_HeaderActive'}) do
      if type(r[key])=='function' then
        r.ImGui_PushStyleColor(ctx,r[key](),0x00000000)
        pushed_header=pushed_header+1
      end
    end
  end
  local has_align=type(r.ImGui_StyleVar_SelectableTextAlign)=='function'
    and type(r.ImGui_PushStyleVar)=='function'
    and type(r.ImGui_PopStyleVar)=='function'
  local sel_h=row_h
  if has_align then
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0.0,0.5)
  else
    if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
    sel_h=row_h-4
  end
  local activated=r.ImGui_Selectable(ctx,label,false,0,0,sel_h)
  if has_align then r.ImGui_PopStyleVar(ctx,1) end
  if pushed_header>0 then r.ImGui_PopStyleColor(ctx,pushed_header) end
  local hovered=r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) or false
  return activated,hovered
end

-- Stable shared row/section primitives; avoid allocating a table each frame.
local LEFT_SECTION_HELPERS={
  section=section,
  header_control=header_control,
  fit_label=fit_label,
  begin_section_child=begin_section_child,
  end_section_child=end_section_child,
  content_height=content_height,
  draw_left_item_selectable=draw_left_item_selectable,
  begin_left_table=begin_left_table,
  end_left_table=end_left_table,
  begin_left_row=begin_left_row,
  left_row_height=left_row_height,
  highlight_left_row=highlight_left_row,
  delete_row_button=delete_row_button,
 }
local draw_favorites=FavoriteSection.bind(LEFT_SECTION_HELPERS)
local draw_collections=CollectionSection.bind(LEFT_SECTION_HELPERS)
local draw_history=HistorySection.bind(LEFT_SECTION_HELPERS)

local function pinned_folder_limit(height,pitch)
  return math.max(1,math.floor(height/pitch)-1) -- Leave space to scroll the real tree.
end

local function folder_row_y(geometry,row)
  return geometry.first_y+(row.index-1)*geometry.pitch
end

local function pinned_folder_rows(state,previous,scroll,height)
  if not previous or not previous.root_y or scroll<=0 or previous.root_y>scroll then return end
  local pitch=previous.pitch
  local limit=pinned_folder_limit(height,pitch)
  local rows={false} -- Database Folder is the synthetic root.
  local tree=state.layout_profiles.database_folders_expanded~=false and previous.tree
  if not tree or not previous.first_y or limit==1 then return rows end

  local selected
  local blocks=state.filter_blocks or {}
  for i=#blocks,1,-1 do
    local b=blocks[i]
    if b.kind=='folder' and not (b.project_only or b.unreal_only or b.search_only) then
      selected=tree.by_path[folder_path_key(b.path)]
      if selected then break end
    end
  end
  local chain={}
  while selected do
    chain[#chain+1]=selected
    selected=selected.parent
  end
  for i=#chain,1,-1 do
    local row=chain[i]
    local natural_y=folder_row_y(previous,row)
    if natural_y>scroll+math.min(#rows,limit-1)*pitch then break end
    if #rows==limit then table.remove(rows,2) end
    rows[#rows+1]=row
  end
  return rows
end

local function draw_pinned_folders(ctx,model,state,rows,x,top,right,pitch)
  local r=reaper
  local dl=r.ImGui_GetWindowDrawList(ctx)
  local colors=Palette.get(state)
  local bottom=top+#rows*pitch
  local root_color=colors.light and colors.text or ROOT_TEXT_COLOR
  -- Hit-test the overlay in screen space so it adds nothing to the scroll range.
  local window_hovered=r.ImGui_IsWindowHovered(ctx)
  local clicked=window_hovered and r.ImGui_IsMouseClicked(ctx,0)
  local clicked_row
  r.ImGui_DrawList_PushClipRect(dl,x,top,right,bottom,true)
  r.ImGui_DrawList_AddRectFilled(dl,x,top,right,bottom,colors.surface)
  for i,row in ipairs(rows) do
    local y=top+(i-1)*pitch
    local hovered=window_hovered and r.ImGui_IsMouseHoveringRect(ctx,x,y,right,y+pitch,true)
    if hovered and clicked then
      if row then select_folder_node(ctx,model,state,row.node)
      else select_database_root(model,state) end
      clicked_row=row
    end
    local selected
    if row then selected=is_folder_selected(model,state,row.node.path)
    else selected=is_database_root_selected(model,state) end
    if selected or hovered then
      r.ImGui_DrawList_AddRectFilled(dl,x,y,right,y+pitch,selected and colors.selected or colors.hovered)
    end
    local label,label_x,color='Database Folder',x+LEFT_ITEM_INDENT,root_color
    if row then
      local node=row.node
      label=Aliases.get(state.folder_aliases,node.path,node.name~='' and node.name or node.path)
      label_x=label_x+23+(i-1)*14
      color=colors.text
    else
      local size=math.min(18,pitch-4)
      if Icons.draw(ctx,state,'folder_database',label_x,y+(pitch-size)*0.5,size,nil,false,color) then
        label_x=label_x+23
      end
    end
    local _,text_h=r.ImGui_CalcTextSize(ctx,label)
    r.ImGui_DrawList_AddText(dl,label_x,y+(pitch-text_h)*0.5,color,label)
  end
  r.ImGui_DrawList_AddLine(dl,x,bottom-1,right,bottom-1,colors.grid)
  r.ImGui_DrawList_PopClipRect(dl)
  return clicked_row
end

local function scroll_to_pinned_folder(ctx,state,geometry,height,clicked_row)
  local target_y=geometry.root_y
  local inset=height*0.4
  if clicked_row then
    local row=geometry.tree and geometry.tree.by_path[folder_path_key(clicked_row.node.path)]
    if not row or not geometry.first_y then return end
    target_y=folder_row_y(geometry,row)
    -- Keep the original row below any ancestors that will still be pinned.
    local pitch=geometry.pitch
    local ancestors=math.min(row.depth+1,pinned_folder_limit(height,pitch))
    inset=math.max(inset,ancestors*pitch+1)
  end
  if not target_y then return end
  state._folder_scroll_pending=nil
  state.folder_reveal_pending=nil
  state.folder_reveal_frames=nil
  reaper.ImGui_SetScrollY(ctx,math.max(0,target_y-inset))
end

local function draw_folder_section(ctx,model,state,remaining)
  local r=reaper
  section(ctx,'FOLDER DIRECTORY',state.theme,nil,nil,'folders',state)
  local height=content_height(ctx,state.layout_profiles.left_folder_height or 245,remaining)
  local visible,child_scope=begin_section_child(ctx,'folder_tree',height)
  if visible then
    local x=r.ImGui_GetCursorScreenPos(ctx)
    local _,top=r.ImGui_GetWindowPos(ctx)
    local _,viewport_height=r.ImGui_GetWindowSize(ctx)
    local width=r.ImGui_GetContentRegionAvail(ctx)
    local scroll=r.ImGui_GetScrollY(ctx)
    local previous=state._folder_row_geometry
    local pinned=width>0 and pinned_folder_rows(state,previous,scroll,viewport_height)
    local geometry={scroll=scroll,top=top}
    -- Clip the table's hit targets as well as its paint behind the pinned path.
    if pinned then r.ImGui_PushClipRect(ctx,x,top+#pinned*previous.pitch,x+width,top+viewport_height,true) end
    draw_folders(ctx,model,state,geometry)
    geometry.pitch=geometry.pitch or left_row_height(ctx)
    if pinned then
      r.ImGui_PopClipRect(ctx)
      local clicked_row=draw_pinned_folders(ctx,model,state,pinned,x,top,x+width,previous.pitch)
      if clicked_row~=nil then scroll_to_pinned_folder(ctx,state,geometry,viewport_height,clicked_row) end
    end
    state._folder_row_geometry=geometry.root_y and geometry or nil
    -- NoOpenOverItems keeps folder-specific menus independent. This popup
    -- belongs to the scrollable folder child, including its empty space.
    local flags=1
    if r.ImGui_PopupFlags_NoOpenOverItems then flags=flags | r.ImGui_PopupFlags_NoOpenOverItems() end
    if r.ImGui_BeginPopupContextWindow and
        r.ImGui_BeginPopupContextWindow(ctx,'##folder_directory_empty_context',flags) then
      show_current_project_menu(ctx,state)
      UnrealProject.visibility_menu(ctx,state)
      r.ImGui_EndPopup(ctx)
    end
    UnrealProject.dialogs(ctx,state)
  end
  end_section_child(ctx,child_scope)
  return height
end
local function save_height(state,key,height)
  local config=state.layout_profiles
  local value=math.max(SECTION_MIN_HEIGHT,math.min(600,height))
  if key=='favorites' then Favorites.ensure(config).height=value
  elseif key=='collections' then Collections.ensure(config).height=value
  elseif key=='history' then config.listening_history.height=value
  else config.left_folder_height=value end
  if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
end

-- Folder Alias editor follows the Collections delete dialog's compact
-- frameless chrome, centered content and confirmation-button styling.
local FOLDER_ALIAS_DIALOG_W,FOLDER_ALIAS_DIALOG_H=440,250
local FOLDER_ALIAS_INPUT_W=340
local FOLDER_ALIAS_SAVE_W,FOLDER_ALIAS_REMOVE_W,FOLDER_ALIAS_CANCEL_W=108,110,94
local FOLDER_ALIAS_BUTTON_GAP=8

local function alias_centered_text(ctx,value,disabled)
  local r=reaper
  local text=tostring(value or '')
  local available=type(r.ImGui_GetContentRegionAvail)=='function'
    and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or nil
  -- Keep a very long absolute folder path inside the fixed-size editor.
  if available and type(r.ImGui_CalcTextSize)=='function' then
    local limit=math.max(24,available-12)
    local width=tonumber((r.ImGui_CalcTextSize(ctx,text))) or 0
    if width>limit then
      while #text>3 and (tonumber((r.ImGui_CalcTextSize(ctx,'…'..text))) or 0)>limit do
        local ok,next_char=pcall(utf8.offset,text,2)
        if not ok or not next_char then break end
        text=text:sub(next_char)
      end
      text='…'..text
    end
  end
  center_create_db_row(ctx,tonumber((type(r.ImGui_CalcTextSize)=='function' and
    r.ImGui_CalcTextSize(ctx,text))) or #text*7)
  if disabled and type(r.ImGui_TextDisabled)=='function' then r.ImGui_TextDisabled(ctx,text)
  else r.ImGui_Text(ctx,text) end
  if text~=tostring(value or '') and type(r.ImGui_IsItemHovered)=='function' and
      r.ImGui_IsItemHovered(ctx) and type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,tostring(value))
  end
end

local function alias_editor_key(ctx,key_name)
  local r=reaper
  local fn=r['ImGui_Key_'..key_name]
  return type(fn)=='function' and type(r.ImGui_IsKeyPressed)=='function'
    and r.ImGui_IsKeyPressed(ctx,fn(),false)==true
end

local function draw_folder_alias_editor(ctx,state)
  local r=reaper
  if state.folder_search_alias_pending then
    state.folder_search_alias_edit=state.folder_search_alias_pending
    state.folder_search_alias_pending=nil
  end
  local edit=state.folder_search_alias_edit
  if not edit then return end
  local id='jkk_folder_search_alias_editor'
  if type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,FOLDER_ALIAS_DIALOG_W,FOLDER_ALIAS_DIALOG_H)
  end
  if type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
    r.ImGui_SetNextWindowSizeConstraints(ctx,
      FOLDER_ALIAS_DIALOG_W,FOLDER_ALIAS_DIALOG_H,FOLDER_ALIAS_DIALOG_W,FOLDER_ALIAS_DIALOG_H)
  end
  local extra=0
  for _,name in ipairs({'NoResize','NoSavedSettings'}) do
    local fn=r['ImGui_WindowFlags_'..name]
    if type(fn)=='function' then extra=extra|fn() end
  end
  local visible=WindowChrome.begin_modal(ctx,'Folder Search Alias##'..id,extra)
  local action=nil
  if visible then
    if WindowChrome.header(ctx,'Folder Search Alias',id,state) then action='cancel' end
    if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,1,17) end
    alias_centered_text(ctx,edit.label,false)
    alias_centered_text(ctx,edit.path,true)
    if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,1,7) end
    alias_centered_text(ctx,'Search Alias (@)',true)
    center_create_db_row(ctx,FOLDER_ALIAS_INPUT_W)
    if type(r.ImGui_SetNextItemWidth)=='function' then
      r.ImGui_SetNextItemWidth(ctx,FOLDER_ALIAS_INPUT_W)
    end
    if edit.focus and type(r.ImGui_SetKeyboardFocusHere)=='function' then
      r.ImGui_SetKeyboardFocusHere(ctx)
      edit.focus=false
    end
    local flags=type(r.ImGui_InputTextFlags_EnterReturnsTrue)=='function'
      and r.ImGui_InputTextFlags_EnterReturnsTrue() or 0
    local enter,value=r.ImGui_InputText(ctx,'##folder_search_alias_input',edit.text or '',flags)
    -- EnterReturnsTrue affects the boolean but not the returned value.
    if type(value)=='string' then edit.text=value end
    if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,1,9) end
    local buttons_w=FOLDER_ALIAS_SAVE_W+FOLDER_ALIAS_REMOVE_W+
      FOLDER_ALIAS_CANCEL_W+2*FOLDER_ALIAS_BUTTON_GAP
    center_create_db_row(ctx,buttons_w)
    local styled=state.theme and type(state.theme.PushButton)=='function' and
      pcall(state.theme.PushButton,ctx,'confirm')
    local save=r.ImGui_Button(ctx,'Save alias##folder_search_alias_save',FOLDER_ALIAS_SAVE_W,32)
    if styled then pcall(state.theme.PopButton,ctx) end
    r.ImGui_SameLine(ctx,0,FOLDER_ALIAS_BUTTON_GAP)
    local remove=r.ImGui_Button(ctx,'Remove alias##folder_search_alias_remove',FOLDER_ALIAS_REMOVE_W,32)
    r.ImGui_SameLine(ctx,0,FOLDER_ALIAS_BUTTON_GAP)
    local cancel=r.ImGui_Button(ctx,'Cancel##folder_search_alias_cancel',FOLDER_ALIAS_CANCEL_W,32)
    local focused=type(r.ImGui_IsWindowFocused)~='function' or
      r.ImGui_IsWindowFocused(ctx,type(r.ImGui_FocusedFlags_RootAndChildWindows)=='function'
        and r.ImGui_FocusedFlags_RootAndChildWindows() or 0)
    if focused then
      if alias_editor_key(ctx,'Escape') then action='cancel'
      elseif enter or alias_editor_key(ctx,'Enter') or alias_editor_key(ctx,'KeypadEnter') then
        action='save' end
    end
    if save then action='save' end
    if remove then action='remove' end
    if cancel then action='cancel' end
    if edit.error then alias_centered_text(ctx,edit.error,true) end
    if action=='save' or action=='remove' then
      local success,err=FolderFinder.set(state,edit.path,action=='remove' and '' or edit.text)
      if not success then
        state.notice=err
        edit.error=err
        action=nil
      end
    end
    if action then state.folder_search_alias_edit=nil end
    WindowChrome.end_modal(ctx,action~=nil)
  end
end

M.draw_folder_alias_editor=draw_folder_alias_editor

-- Database Source block. Side: the original header + combo row (unchanged).
-- Top (compact=true): one row [Aa][combo][Edit & Rescan], shared by every
-- Navigation Tab; it reuses the same combo, popups and buttons.
-- opts (Top only): combo_w = fixed short combo width, show_label = draw the
-- 'DATABASE SOURCE' caption, defer_save_label = return the save status text
-- instead of drawing it (the Top header shows it next to its tabs).
local function draw_database_source(ctx, model, state, compact, opts)
  local r=reaper
  opts=opts or {}
  local avail
  if compact then
    local width=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 600
    local show_label=opts.show_label
    if show_label==nil then show_label=width>=430 end
    if show_label then
      if state.theme and type(state.theme.PushText)=='function' then state.theme.PushText(ctx,'accent') end
      if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
      r.ImGui_Text(ctx,'DATABASE SOURCE')
      if state.theme and type(state.theme.PopText)=='function' then state.theme.PopText(ctx) end
      r.ImGui_SameLine(ctx,0,8)
    end
    DisplaySettings.draw(ctx,state,'folders')
    r.ImGui_SameLine(ctx,0,5)
    avail=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 255
  else
    section(ctx,'DATABASE SOURCE',state.theme,function()
      DisplaySettings.draw(ctx,state,'folders')
    end,28)
    -- Label removed: combo preview already names the current database.
    avail=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 255
  end
  local button_w=116
  state._database_combo_width=(compact and opts.combo_w) and math.max(106,math.min(opts.combo_w,avail-button_w-5))
    or math.max(106,avail-button_w-5)
  draw_database_combo(ctx,model,state)
  r.ImGui_SameLine(ctx,0,5)
  local styled=state.theme and type(state.theme.PushButton)=='function'
    and pcall(state.theme.PushButton,ctx,'important')
  if r.ImGui_Button(ctx,'Edit & Rescan##current_database_editor',button_w,0) then
    state.db_edit_window_open=not state.db_edit_window_open
  end
  if styled then pcall(state.theme.PopButton,ctx) end
  -- SQLite engine: show the background .ReaperFileList save (checked twice a second).
  if model.engine=='sqlite' then
    local now=r.time_precise and r.time_precise() or os.clock()
    if now-(state._db_save_check_at or 0)>0.5 then
      state._db_save_check_at=now
      local Engine=require('ui.model.sqlite_engine')
      local done_rows,total_rows=Engine.export_progress(model)
      state._db_save_label=nil
      if done_rows then
        local T=require('ui.i18n').T
        state._db_save_label=total_rows>0 and T('Saving database file... %d%%'):format(math.floor(done_rows*100/total_rows))
          or T('Saving database file...')
      elseif model:engine_busy() then
        state._db_save_label=require('ui.i18n').T('Database file save pending...')
      end
    end
    if state._db_save_label then
      if compact and opts.defer_save_label then return state._db_save_label end
      if compact then r.ImGui_SameLine(ctx,0,8) end
      r.ImGui_TextDisabled(ctx,state._db_save_label)
    end
  end
  return nil
end
M.draw_database_source=draw_database_source

function M.draw(ctx, model, state)
  local r=reaper
  draw_database_source(ctx,model,state,false)
  r.ImGui_Spacing(ctx)

  local order=LeftSections.ensure(state.layout_profiles)
  for i,key in ipairs(order) do
    r.ImGui_Spacing(ctx)
    local remaining=#order-i
    local rendered_height
    if key=='favorites' then
      rendered_height=draw_favorites(ctx,model,state,remaining)
    elseif key=='collections' then
      rendered_height=draw_collections(ctx,model,state,remaining)
    elseif key=='history' then
      rendered_height=draw_history(ctx,model,state,remaining)
    elseif key=='folders' then
      rendered_height=draw_folder_section(ctx,model,state,remaining)
    end
    -- A drag boundary belongs to the GAP between two sections, never to the
    -- Favorites or Collections section itself. Thus Folder Directory remains
    -- resizable even when reordered to the top or middle.
    if i<#order then
      local width=math.max(50,r.ImGui_GetContentRegionAvail(ctx))
      local delta=Splitter.draw(ctx,'left_section_gap_'..key..'_'..order[i+1],
        width,SECTION_SPLITTER_HEIGHT,state,'y')
      if delta~=0 and rendered_height and rendered_height>0 then
        save_height(state,key,rendered_height+delta)
      end
    end
  end
  local pending=state.left_section_pending_move
  state.left_section_pending_move=nil
  if pending and LeftSections.move(state.layout_profiles,pending.source,pending.target) then
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  end
end

-- Top layout: one Navigation Tab's content (Favorites, Collections, History).
-- The SAME section renderer and store actions as the Side panel; tab mode
-- only drops the drag handle / visibility toggle and fills the tab height.
-- scroll_rec: {y=..., restore=bool} kept per tab by the Top panel.
function M.draw_nav_section(ctx,model,state,key,scroll_rec)
  nav_scroll_state=scroll_rec
  local ok,err=pcall(function()
    local opts={tab=true}
    if key=='favorites' then draw_favorites(ctx,model,state,0,opts)
    elseif key=='collections' then draw_collections(ctx,model,state,0,opts)
    elseif key=='history' then draw_history(ctx,model,state,0,opts) end
  end)
  nav_scroll_state=nil
  if not ok then error(err,0) end
end

-- Top -> Side: expand the Side tree's ancestors of a folder so the folder
-- chosen in the Miller Columns is visible in the tree. No scroll change,
-- no selection or search change (the filter blocks already select it).
-- chain: ancestor nodes from the Miller model (top-level first).
function M.reveal_ancestors(state,model,chain)
  if type(chain)~='table' or #chain<2 then return false end
  local roots=type(model.get_folder_roots)=='function' and model:get_folder_roots() or {}
  load_expanded_folders(state,roots)
  state.expanded_folders=state.expanded_folders or {}
  local changed=false
  for i=1,#chain-1 do
    local node=chain[i]
    if node and node.path and state.expanded_folders[node.path]~=true then
      state.expanded_folders[node.path]=true
      changed=true
    end
  end
  local cfg=state.layout_profiles or {}
  if not chain[1].project_scope and cfg.database_folders_expanded==false then
    cfg.database_folders_expanded=true
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  end
  if changed then
    state._folder_expansion_revision=(state._folder_expansion_revision or 0)+1
    save_expanded_folders(state)
  end
  return changed
end

M.flatten_visible_tree=flatten_visible_tree
M.visible_folder_rows=visible_folder_rows
M.is_folder_selected=is_folder_selected
return M
