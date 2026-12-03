-- @noindex
--[[
JKK Media Browser
Module: ui/panels/center.lua
Version: 0.3.0

Virtual result table with fixed widths and column order owned by each View Style.
]]

local M = {}
local ListClipper = require("ui.components.list_clipper")
local FallbackPaging=require('ui.panels.center.results_fallback_paging')
local ResultSort = require("ui.panels.center.result_sort")
local FindUsage=require('ui.project.find_usage')
local MissingCandidates=require('ui.project.missing_candidates')
local Project=require('ui.project.current_project')
local LayoutProfiles = require("settings.layout_profiles")
local ProfileControls = require("ui.layout.profile_controls")
local SearchTabs = require('ui.search.tabs')
local DisplaySettings = require('ui.layout.display_settings')
local SelectionProfiler = require('ui.selection_profiler')
local Favorites = require('ui.panels.left.favorites_store')
local Collections = require('ui.panels.left.collections_store')
local Chips=require('ui.search.chips')
local PathBreadcrumb=require('ui.search.path_breadcrumb')
local PATH_STRIP_GAP=2 -- EDIT HERE: px between the table and the path strip (none below it)
local DatabaseUpdate=require('ui.database.database_update')
local DawTransfer=require('ui.actions.daw_transfer')
local ArrangeDrag=require('ui.actions.arrange_dragdrop')
local Marquee=require('ui.panels.center.result_marquee')
local Palette=require("ui.theme.theme_palette")
local SuggestionRowStyle=require('ui.search.suggestion_row_style')
local Proportional=require('ui.panels.center.proportional_columns')
local MetadataGroups=require('database.metadata.metadata_groups')
local MetadataCSV=require('ui.metadata.csv_ui')
local ResultWaveform=require('ui.panels.center.result_waveform')
local CharacterControls=require('ui.panels.center.character_controls')
local CharacterService=require('sound_character.service')
local SoundMap=require('ui.panels.center.sound_map')
local CharacterFeatures=require('sound_character.features')

local function trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function first_value(item, user_keys, data_keys)
  for _, key in ipairs(user_keys or {}) do
    local value = item.user and item.user[key]
    if value ~= nil and trim(value) ~= "" then return value end
  end
  for _, key in ipairs(data_keys or {}) do
    local value = item.data and item.data[key]
    if value ~= nil and trim(value) ~= "" then return value end
  end
  return ""
end

local function format_duration(seconds)
  seconds = tonumber(seconds)
  if not seconds then return "" end
  local minutes = math.floor(seconds / 60)
  local remain = seconds - minutes * 60
  return string.format("%d:%05.2f", minutes, remain)
end

local function build_columns(model)
  if type(model.get_columns) == "function" then
    -- Include hidden columns: ReaImGui's header context menu must be able to
    -- bring them back without requiring the Column Manager window.
    local columns={}
    for _,column in ipairs(model:get_columns(false)) do columns[#columns+1]=column end
    local character=model._sound_character
    if character and character.config.show_columns then
      for i,f in ipairs(CharacterFeatures.list) do
        local visible=character.config.visible_columns and character.config.visible_columns[f.id]
        if visible==nil then visible=i<=3 end
        columns[#columns+1]={id='character:'..f.id,key=f.id,source='character',label=f.label,width=125,visible=visible}
      end
    end
    return columns
  end

  local columns = {
    { id = "filename", key = "filename", source = "builtin", label = "Filename", width = 300, visible = true, locked = true },
    { id = "waveform", key = "waveform", source = "builtin", label = "Waveform", width = 160, visible = true },
    { id = "category", key = "category", source = "builtin", label = "Category", width = 120, visible = true },
    { id = "subcategory", key = "subcategory", source = "builtin", label = "SubCategory", width = 125, visible = true },
    { id = "description", key = "description", source = "builtin", label = "Description", width = 260, visible = true },
    { id = "duration", key = "duration", source = "builtin", label = "Length", width = 85, visible = true },
    { id = "sample_rate", key = "sample_rate", source = "builtin", label = "Sample Rate", width = 90, visible = true },
    { id = "channels", key = "channels", source = "builtin", label = "Ch", width = 45, visible = true },
    { id = "bit_depth", key = "bit_depth", source = "builtin", label = "Bit", width = 50, visible = true },
  }
  for _, column in ipairs(model.custom_columns or {}) do
    columns[#columns + 1] = {
      id = "user:" .. tostring(column.key), key = column.key, source = "user",
      label = tostring(column.description or column.key), width = 130, visible = true,
    }
  end
  return columns
end

-- Only the rendered name is decorated. Sorting, clipboard, paths and
-- metadata always use the real filename, not an invented on-disk name.
local function display_name(item)
  return tostring(item.filename or '')
end
local function file_marker(item)
  -- Never fabricate a metadata value. File status is a visual annotation
  -- of the Filename cell only, regardless of the user's column order.
  if item.project_missing then return '(missing) ',0xE77A7AFF end
  if item.project_unused then return '(unused) ',0x92959BFF end
  return '',nil
end
local function cell_value(item, column)
  if column.source=='character' then
    local model=M._character_model
    local service=model and model._sound_character
    return CharacterFeatures.format(service and service:record(item),column.key)
  end
  local tech = item.technical or {}
  if column.source=='builtin' and column.key == "filename" then return item.filename or '' end
  if column.key == "waveform" then return "" end
  if column.source == 'builtin' and column.key == "category" then
    return MetadataGroups.resolve(item,"category")
  end
  if column.source == 'builtin' and column.key == "subcategory" then
    return MetadataGroups.resolve(item,"subcategory")
  end
  if column.source == 'builtin' and column.key == "description" then
    return MetadataGroups.resolve(item,"description")
  end
  if column.source=='unified' then return MetadataGroups.resolve(item,column.key) end
  if column.key == "duration" then return format_duration(tech.duration_seconds) end
  if column.key == "sample_rate" then return tech.sample_rate and tostring(tech.sample_rate) or "" end
  if column.key == "channels" then return tech.channels and tostring(tech.channels) or "" end
  if column.key == "bit_depth" then return tech.bit_depth and tostring(tech.bit_depth) or "" end
  if column.source == "user" then
    return item.user and item.user[column.key] or ""
  elseif column.source == "data" then
    return item.data and item.data[column.key] or ""
  end
  return ""
end

-- General > "Fill empty UCS category from filename": when BOTH Category and
-- SubCategory metadata are empty and the filename starts with a UCS CatID,
-- show the CatID's Category / SubCategory. DISPLAY ONLY (Search Results
-- columns): metadata, search, sorting and clipboard keep the real values.
-- Evaluated only for visible cells (no cache), so editing the real metadata
-- immediately replaces the filename-based value.
local UCSInfo=require('ui.search.ucs_popup')
local ucs_fill_enabled=false
local function ucs_guess(item)
  if trim(MetadataGroups.resolve(item,"category"))~='' or
      trim(MetadataGroups.resolve(item,"subcategory"))~='' then return nil end
  local entry=UCSInfo.from_filename and UCSInfo.from_filename(item.filename)
  if not entry then return nil end
  return {category=tostring(entry.cat or ''),subcategory=tostring(entry.sub or '')}
end

local function visible_cell_value(item,column)
  local key=column and column.key
  if key=='filename' then
    return file_marker(item)..display_name(item)
  end
  if ucs_fill_enabled and column.source=='builtin' and (key=='category' or key=='subcategory') then
    local guess=ucs_guess(item)
    if guess then return guess[key] end
  end
  return cell_value(item,column)
end

local function add_flag(flags, name)
  local fn = reaper[name]
  if type(fn) == "function" then
    local ok, value = pcall(fn)
    if ok and type(value) == "number" then return flags | value end
  end
  return flags
end

-- Keep Reorderable set across frames so ImGui can apply queued header moves.
local function table_flags(stretch_mode,managed,needs_horizontal_scroll)
  local flags = 0
  local names = {
    "ImGui_TableFlags_BordersOuter",
    "ImGui_TableFlags_BordersInnerV",
    "ImGui_TableFlags_BordersInnerH",
    "ImGui_TableFlags_Sortable",
    "ImGui_TableFlags_PadOuterX",
    -- The table owns horizontal scrolling; header grips independently
    -- update a single stored pixel width.
    "ImGui_TableFlags_Reorderable",
    "ImGui_TableFlags_Hideable",
    "ImGui_TableFlags_ContextMenuInBody",
    "ImGui_TableFlags_ScrollY",
  }
  if stretch_mode then
    names[#names+1]='ImGui_TableFlags_SizingStretchProp'
  else
    if needs_horizontal_scroll then names[#names+1]='ImGui_TableFlags_ScrollX' end
    names[#names+1]='ImGui_TableFlags_SizingFixedFit'
  end
  -- Native Resizable uses a whole-column (including body) hit region.
  -- The browser draws its own header-only grips and persists widths in
  -- the named results profile, leaving row drags free for Marquee Select.
  if managed then names[#names+1]='ImGui_TableFlags_NoSavedSettings' end
  for _, name in ipairs(names) do flags = add_flag(flags, name) end
  return flags
end

local function column_flags(column,stretch_mode)
  local r = reaper
  local key=stretch_mode and 'ImGui_TableColumnFlags_WidthStretch' or 'ImGui_TableColumnFlags_WidthFixed'
  local flags = type(r[key])=='function' and r[key]() or 0
  if column.visible == false and r.ImGui_TableColumnFlags_DefaultHide then
    flags = flags | r.ImGui_TableColumnFlags_DefaultHide()
  end
  if column.id == "filename" then
    if r.ImGui_TableColumnFlags_NoHide then flags = flags | r.ImGui_TableColumnFlags_NoHide() end
  elseif column.id == "waveform" then
    -- This is a visualization, not sortable file metadata.
    if r.ImGui_TableColumnFlags_NoSort then flags = flags | r.ImGui_TableColumnFlags_NoSort() end
  end
  return flags
end

-- One row-wide selectable is placed in the first cell and allowed to overlap
-- the text widgets in later cells. This makes every cell in a row select the
-- same file and update the Right Inspector.
-- Browser-owned multi-selection: Ctrl toggles individual files; Shift extends
-- from a stable anchor in the current filtered/sorted result order.
local function result_selection(state,model,item,ctrl,shift)
  SelectionProfiler.begin_selection(item)
  local select_token=SelectionProfiler.begin_scope('selection.handler')
  -- An explicit result selection supersedes a previous Rescan notification.
  require('ui.notifications.job_result_notice').dismiss(state)
  state.multi_selected=state.multi_selected or {}
  local chosen=state.multi_selected
  if shift then
    -- Positions come from the model (no full result scan; SQLite rows are
    -- not hydrated just to read their ids).
    local first=model:result_index_of(state.multi_anchor_id)
    local last=model:result_index_of(item.id)
    if not first then first=last end
    if first and last then
      if not ctrl then chosen={} end
      for i=math.min(first,last),math.max(first,last) do
        local id=model:result_id_at(i)
        if id~=nil then chosen[id]=true end
      end
    else chosen={[item.id]=true} end
  elseif ctrl then
    chosen[item.id]=not chosen[item.id] or nil
    state.multi_anchor_id=item.id
  else
    chosen={[item.id]=true}
    state.multi_anchor_id=item.id
  end
  state.multi_selected=chosen
  if chosen[item.id] then Project.select_item(state,item) end
  state._validated_results_ref=model.results
  state._validated_selection_ref=chosen
  state.results_keyboard_selected=item.id
  local count,single
  if not ctrl and not shift then
    -- Most clicks select one result: the freshly created selection map is
    -- known to contain exactly one ID. Avoid scanning *every* search result
    -- on the UI thread just to rediscover that fact.
    count,single=1,item.id
  else
    count,single=0,nil
    for id in pairs(chosen) do
      if model:result_contains(id) then count=count+1;single=id end
    end
  end
  state.multi_count=count
  -- Multi-mode has no single audio/inspector target; do not start previews.
  state.selected_item_id=count==1 and single or nil
  local model_token=SelectionProfiler.begin_scope('selection.model')
  model:select_item(state.selected_item_id)
  SelectionProfiler.end_scope(model_token)
  -- Marquee sets a one-shot preview suppression while dragging. It must
  -- NEVER leak into the next explicit click on an unselected sound.
  state.suppress_initial_autoplay=(count>1)
  SelectionProfiler.set_selection_kind(count>1 and 'multi' or 'single')
  SelectionProfiler.end_scope(select_token)
  return count
end
-- Clicking truly inert browser background clears selected WAVs without
-- changing search tabs, filters, folder navigation, or metadata in the DB.
function M.clear_selection(state,model)
  state.multi_selected={}
  state.multi_count=0
  state.multi_anchor_id=nil
  state.results_keyboard_selected=nil
  state.results_keyboard_index=nil
  state.selected_item_id=nil
  state._validated_results_ref=model.results
  state._validated_selection_ref=state.multi_selected
  state.metadata_editor=nil -- discard any pending unsaved Inspector edits
  model:select_item(nil)
end
local function selection_entries(state,model,item,chosen_override)
  local entries={}
  local chosen=chosen_override or state.multi_selected or {}
  -- Result order, selected rows only; positions from the model.
  local positions={}
  for id in pairs(chosen) do
    local pos=model:result_index_of(id)
    if pos then positions[#positions+1]=pos end
  end
  table.sort(positions)
  for _,pos in ipairs(positions) do
    local file=model.results[pos]
    if file then
      entries[#entries+1]={path=file.path,duration=file.technical and file.technical.duration_seconds}
    end
  end
  if #entries==0 and item then
    entries[1]={path=item.path,duration=item.technical and item.technical.duration_seconds}
  end
  return entries
end
local function select_row(model,state,item,ctx)
  if not item then return end
  local r=reaper
  local mods=ctx and r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0
  local ctrl=r.ImGui_Mod_Ctrl and (mods & r.ImGui_Mod_Ctrl())~=0 or false
  local shift=r.ImGui_Mod_Shift and (mods & r.ImGui_Mod_Shift())~=0 or false
  return result_selection(state,model,item,ctrl,shift)
end

local function row_selectable_flags()
  local r = reaper
  local flags = 0
  if type(r.ImGui_SelectableFlags_SpanAllColumns) == "function" then
    flags = flags | r.ImGui_SelectableFlags_SpanAllColumns()
  end
  if type(r.ImGui_SelectableFlags_AllowOverlap) == "function" then
    flags = flags | r.ImGui_SelectableFlags_AllowOverlap()
  end
  return flags
end

local function result_row_height(state)
  return SuggestionRowStyle.height(state)
end

-- Pure edge-only visibility rule for Up/Down/PageUp/PageDown/Home/End.
-- No scroll change is returned while the highlighted row fits in the view.
-- When leaving it, align to the upper or lower edge, never the center.
local function result_row_scroll_target(index,row_height,view_height,scroll_y)
  local top=math.max(0,(index-1)*row_height)
  local current=math.max(0,scroll_y or 0)
  if top<current then return top end
  if top+row_height>current+view_height then
    return math.max(0,top+row_height-view_height)
  end
  return nil
end

function M.item_menu(ctx,model,state,item)
  local r=reaper
      r.ImGui_TextDisabled(ctx,'File Browsing')
      if state.project_replace_browse and r.ImGui_Selectable(ctx,':: Replace source with this file') then
        state.pending_result_action={kind='replace_source',source_path=state.project_replace_browse.path,
          replacement_path=item.path}
      end
      if state.project_replace_browse and r.ImGui_Selectable(ctx,':: Cancel Replace browsing') then
        state.project_replace_browse=nil
      end
      if item.project_missing and r.ImGui_Selectable(ctx,':: Find exact filename in JKK...') then
        state.pending_result_action={kind='missing_candidate',item=item}
      end
      -- Only Current Project entries offer Find in Project; database-folder
      -- items are library files, not project usages.
      if item.project_virtual and r.ImGui_Selectable(ctx,':: Find in Project...') then
        state.pending_result_action={kind='find_usage',path=item.path}
      end
      if item.project_virtual and r.ImGui_Selectable(ctx,':: Replace in Project...') then
        state.project_replace_browse={path=item.path,filename=item.filename}
      end
      if item.project_external and r.ImGui_Selectable(ctx,':: Remove from Current Project list') then
        state.pending_result_action={kind='hide_project_external',path=item.path}
      end
      if item.project_unused and not item.project_missing and
          r.ImGui_Selectable(ctx,':: Delete unused project file(s)...') then
        local targets={}
        local ids={}
        if state.multi_selected and state.multi_selected[item.id] then
          for id,chosen in pairs(state.multi_selected) do if chosen then ids[#ids+1]=id end end
        else ids[1]=item.id end
        for _,id in ipairs(ids) do
          local candidate=(id==item.id) and item or (model.get_item and model:get_item(id))
          if candidate and candidate.project_virtual and candidate.project_unused and
              not candidate.project_missing then targets[#targets+1]=candidate end
        end
        state.pending_result_action={kind='delete_unused_project_files',items=targets}
      end
      if r.ImGui_Selectable(ctx,':: Show in Explorer or Finder') then
        state.pending_result_action={kind='open_folder',path=item.path}
      end
      if r.ImGui_Selectable(ctx,':: Copy Filename') then
        state.pending_result_action={kind='copy_name',name=item.filename or tostring(item.path):match('[^/\\]+$')}
      end
      if r.ImGui_Selectable(ctx,':: Search Same Folder') then
        state.pending_result_action={kind='same_folder',path=item.path}
      end
      if not item.project_virtual then
        r.ImGui_Separator(ctx)
        r.ImGui_TextDisabled(ctx,'Add to Collection')
        local group=Collections.ensure(state.layout_profiles)
        for _,collection in ipairs(group.slots) do
          if r.ImGui_Selectable(ctx,':: '..tostring(collection.name)..'##add_to_'..collection.id) then
            local _,err=Collections.add_path(state,collection.id,item.path)
            state.notice=err or 'Added to '..collection.name
          end
        end
        if r.ImGui_Selectable(ctx,':: + New Collection') then
          local created,err=Collections.add(state)
          if created then Collections.add_path(state,created.id,item.path)
          else state.notice=err end
        end
      end
      if not item.project_virtual then
        r.ImGui_Separator(ctx)
        local shown=#(model.results or {})
        for _,scope in ipairs({
          {id='selected',heading='Selected files'},
          {id='displayed',heading=string.format('Displayed results (%d)',shown)},
        }) do
          if scope.id=='displayed' then r.ImGui_Separator(ctx) end
          r.ImGui_TextDisabled(ctx,scope.heading)
          local mode,overwrite=DatabaseUpdate.context_action(ctx,scope.id)
          if mode then
            state.pending_result_action={kind=mode=='analyze' and 'analyze' or 'build',
              mode=mode,overwrite=overwrite,scope=scope.id,item=item}
          end
        end
      end

      -- Variation merge (sausage). Both scopes only open the review window;
      -- nothing is written until the user presses Merge there.
      if not item.project_virtual then
        r.ImGui_Separator(ctx)
        r.ImGui_TextDisabled(ctx,'Merge variations')
        if r.ImGui_Selectable(ctx,':: Selected files...') then
          state.pending_result_action={kind='sausage',scope='selected',item=item}
        end
        if r.ImGui_Selectable(ctx,string.format(':: Displayed results (%d)...',#(model.results or {}))) then
          state.pending_result_action={kind='sausage',scope='displayed',item=item}
        end
      end

      if not item.project_virtual then
        r.ImGui_Separator(ctx)
        if r.ImGui_SetNextWindowSizeConstraints then
          r.ImGui_SetNextWindowSizeConstraints(ctx,270,0,270,10000)
        end
        if r.ImGui_BeginMenu(ctx,':: Sound Character') then
          CharacterControls.details(ctx,model,state,item)
          r.ImGui_EndMenu(ctx)
        end
      end
end

local function render_row(ctx, model, state, item, columns, row_index)
  local r = reaper
  local selected = state.multi_selected and state.multi_selected[item.id] or model.selected_item_id == item.id
  local heard = Favorites.was_heard(state,item.path)
  local palette=state._results_palette or Palette.get(state)
  local row_h=result_row_height(state)
  local text_h=(r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16)
  local pad_y=math.max(0,(row_h-text_h)*.5)
  local function center_cell()
    if r.ImGui_GetCursorPosY and r.ImGui_SetCursorPosY then
      r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+pad_y)
    end
  end
  r.ImGui_TableNextRow(ctx,0,row_h)
  -- A very subtle, persistent darkening of already-previewed rows; selection
  -- retains its usual active highlight. Text is dimmed independently below.
  if (heard or selected) and type(r.ImGui_TableSetBgColor)=='function' and
      type(r.ImGui_TableBgTarget_RowBg0)=='function' then
    r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),selected and palette.selected or palette.heard)
  end

  if r.ImGui_TableSetColumnIndex(ctx, 0) then

    local selectable_flags = row_selectable_flags()
    r.ImGui_PushID(ctx, item.id)
    local color=selected and palette.text or (heard and palette.heard_text or M.get_column_color(state,columns[1]))
    -- Use one FULL ROW hit target, independent of font size or user row height.
    -- SpanAllColumns captures clicks in every metadata column and both gaps.
    -- The native Selectable header overlay is made transparent so selection
    -- and hover never blend over the table-owned selected-row background.
    local x,y=0,0
    if r.ImGui_GetCursorScreenPos then x,y=r.ImGui_GetCursorScreenPos(ctx) end
    local header_colors=0
    if r.ImGui_PushStyleColor then
      for _,name in ipairs({'ImGui_Col_Header','ImGui_Col_HeaderHovered','ImGui_Col_HeaderActive'}) do
        if type(r[name])=='function' then
          r.ImGui_PushStyleColor(ctx,r[name](),0x00000000)
          header_colors=header_colors+1
        end
      end
    end
    local focus_this=state.focus_result_row_id==item.id
    -- Up/Down in the focused Search InputText is allowed to select rows,
    -- but must NOT transfer keyboard ownership away from the text field.
    -- We still keep focus_result_row_id for edge-only scroll positioning.
    if focus_this and not state.search_input_active and
        type(r.ImGui_SetKeyboardFocusHere)=='function' then
      r.ImGui_SetKeyboardFocusHere(ctx)
    end
    local prior_chosen=state.multi_selected -- preserve drag group if mouse-down already updates click selection
    local prior_selected=prior_chosen and prior_chosen[item.id]
    local clicked=r.ImGui_Selectable(ctx,'##result_hit',false,selectable_flags,0,row_h)
    if focus_this then
      -- The viewport was already adjusted before the clipper. Do NOT call
      -- SetScrollHereY(0.5): it re-centers every arrow/Page selection and
      -- overrides the edge-only scroll behavior.
      state.focus_result_row_id=nil
      state.focus_result_row_index=nil
    end
    local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
    -- A SpanAllColumns Selectable can expose a hover rectangle extending
    -- into the adjacent visual row (especially at fractional DPI scaling).
    -- Only highlight the row whose actual row band contains the pointer.
    local pointer_in_row=true
    if type(r.ImGui_GetMousePos)=='function' and
        type(r.ImGui_GetCursorScreenPos)=='function' then
      local mx,my=r.ImGui_GetMousePos(ctx)
      if type(my)=='number' and type(y)=='number' then
        pointer_in_row=my>=y and my<y+row_h
      end
    end
    hovered=hovered and pointer_in_row
    if not state._marquee_first_visible then
      state._marquee_first_visible={index=row_index,y=y}
    end
    if row_index==#(model.results or {}) then
      state._marquee_last_row_bottom=y+row_h
      state._marquee_last_row_ref=model.results
    end
    -- Record the VISUALLY HOVERED row on mouse-down, not the row that
    -- ImGui_Selectable later happens to report as clicked. A selectable may
    -- extend a pixel or two into the next table row at fractional DPI, so its
    -- release event can belong to the row below the one highlighted here.
    if hovered and type(r.ImGui_IsMouseClicked)=='function' and
        r.ImGui_IsMouseClicked(ctx,0) then
      state.results_typeahead_scope=true
      state.results_typeahead_query=''
      local mx,my=r.ImGui_GetMousePos(ctx)
      state._result_row_press={id=item.id,results=model.results,x=mx,y=my}
      Marquee.begin(state,model,item,row_index,mx,my,r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0,r)
    end
    if header_colors>0 then r.ImGui_PopStyleColor(ctx,header_colors) end
    local activate=clicked
    local press=state._result_row_press
    if press and type(r.ImGui_IsMouseReleased)=='function' then
      if r.ImGui_IsMouseReleased(ctx,0) then
        -- All Selectables in this release frame must honor the SAME press
        -- owner, even if a neighbouring selectable returns clicked=true.
        -- An ordinary click still requires release inside the original row.
        local mx,my=r.ImGui_GetMousePos(ctx)
        local moved=(mx-press.x)^2+(my-press.y)^2>36
        activate=press.id==item.id and press.results==model.results and
          pointer_in_row and not moved
      elseif type(r.ImGui_IsMouseDown)=='function' and r.ImGui_IsMouseDown(ctx,0) then
        -- Do not select twice if a ReaImGui build fires Selectable on press.
        activate=false
      end
    end
    if activate and not (state.result_marquee and state.result_marquee.dragging) then
      if state.project_replace_browse then
        local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
        if mods~=0 then
          state.notice='Click one file at a time while Replace browsing is active'
        elseif item.path==state.project_replace_browse.path then
          state.notice='Choose a different file as the replacement source'
        else
          state.pending_result_action={kind='replace_source',
            source_path=state.project_replace_browse.path,replacement_path=item.path}
        end
      else
        -- Same-row clicks do not change engine.item_id, so the visualizer's
        -- normal item_changed check cannot trigger Auto-Play. Send a one-shot
        -- request instead, for a plain click on the already selected single
        -- file. Ctrl/Shift/marquee selections must not restart playback.
        local was_single=(model.selected_item_id==item.id and (state.multi_count or 0)<=1)
        local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
        local no_modifier=mods==0
        local count=select_row(model,state,item,ctx)
        if was_single and no_modifier and count==1 and model.selected_item_id==item.id then
          state.restart_preview_item_id=item.id
        end
        state.results_keyboard_index=row_index
        state._keyboard_results_ref=model.results
        if state.multi_anchor_id==item.id then state.multi_anchor_index=row_index end
        -- The Selectable is processed *after* the row's initial paint state was
        -- computed. Re-read just this ID (O(1)) so its new selection highlight
        -- and filename color appear in the same submitted ImGui frame.
        selected=(state.multi_selected and state.multi_selected[item.id]) or model.selected_item_id==item.id
        color=selected and palette.text or (heard and palette.heard_text or M.get_column_color(state,columns[1]))
      end
    end
    -- ReaImGui's own drag payload is retained for internal Collections.
    -- An independent GLOBAL mouse-state tracker handles drops on REAPER Arrange:
    -- those windows are not ReaImGui drop targets.
    if type(r.ImGui_IsItemActive)=='function' and r.ImGui_IsItemActive(ctx) then
      if not state.project_replace_browse and selected and not state.result_marquee and ArrangeDrag.can_arm(r) and not state.arrange_drag then
        local files
        if prior_selected then
          files=selection_entries(state,model,item,prior_chosen)
        else
          files={{path=item.path,duration=item.technical and item.technical.duration_seconds}}
        end
        if #files==1 and state.audio_preview and state.audio_preview.path==files[1].path then
          files[1]=DawTransfer.visual_entry(files[1].path,state.audio_preview.duration,
            state.audio_preview,state.visualizer_selection_start,state.visualizer_selection_end)
        end
        ArrangeDrag.arm(state,files,r)
      end
    end
    -- Selected background wins even under the mouse; no hover/selected mixing.
    if (selected or hovered or heard) and type(r.ImGui_TableSetBgColor)=='function' and
       type(r.ImGui_TableBgTarget_RowBg0)=='function' then
      local bg=selected and palette.selected or (hovered and palette.hovered or palette.heard)
      r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),bg)
    end
    -- Paint the label at the visual center without shrinking its hit target.
    -- Keep the table's first-column clipping so long filenames cannot bleed.
    if type(r.ImGui_DrawList_AddText)=='function' and type(r.ImGui_GetWindowDrawList)=='function' then
      local dl=r.ImGui_GetWindowDrawList(ctx)
      local name=tostring(visible_cell_value(item,columns[1]) or '')
      local width=type(r.ImGui_GetContentRegionAvail)=='function' and r.ImGui_GetContentRegionAvail(ctx) or 0
      local clip=false
      if width>0 and type(r.ImGui_DrawList_PushClipRect)=='function' then
        r.ImGui_DrawList_PushClipRect(dl,x,y,x+width,y+row_h,true)
        clip=true
      end
      local marker,marker_color=file_marker(item)
      local first_is_filename=columns[1] and columns[1].key=='filename'
      if first_is_filename and marker~='' and type(r.ImGui_CalcTextSize)=='function' then
        r.ImGui_DrawList_AddText(dl,x,y+pad_y,selected and (color or palette.text) or marker_color,marker)
        local prefix_w=r.ImGui_CalcTextSize(ctx,marker) or 0
        r.ImGui_DrawList_AddText(dl,x+prefix_w,y+pad_y,color or palette.text,display_name(item))
      else
        r.ImGui_DrawList_AddText(dl,x,y+pad_y,color or palette.text,name)
      end
      if clip then r.ImGui_DrawList_PopClipRect(dl) end
    elseif type(r.ImGui_TextColored)=='function' then
      -- Older ReaImGui without DrawList: retain a visible filename.
      if r.ImGui_SetCursorScreenPos then r.ImGui_SetCursorScreenPos(ctx,x,y+pad_y) end
      r.ImGui_TextColored(ctx,(columns[1].key=='filename' and not selected and select(2,file_marker(item))) or color or palette.text,
        tostring(visible_cell_value(item,columns[1]) or ''))
    end
    if not state.project_replace_browse and selected and not state.result_marquee and r.ImGui_BeginDragDropSource and r.ImGui_SetDragDropPayload and
       r.ImGui_BeginDragDropSource(ctx) then
      -- Use the same frozen selection for native Arrange and Collection drops.
      local selected_files=state.arrange_drag and state.arrange_drag.items or selection_entries(state,model,item)
      local path_list={}
      for _,f in ipairs(selected_files) do path_list[#path_list+1]=f.path end
      if #path_list>1 then
        r.ImGui_SetDragDropPayload(ctx,'JKK_SOUND_PATHS',table.concat(path_list,'\n'))
      else
        r.ImGui_SetDragDropPayload(ctx,'JKK_SOUND_PATH',tostring(item.path or ''))
      end
      if type(r.JKK_StartFileDrag)=='function' then
        r.ImGui_Text(ctx,#selected_files>1 and ('Drag '..#selected_files..' files: Collection here, or outside to REAPER / plugins / Explorer') or ('Drag: Collection here, or outside to REAPER / plugins / Explorer: '..tostring(item.filename or 'Sound')))
      elseif ArrangeDrag.available(r) then
        r.ImGui_Text(ctx,#selected_files>1 and ('Drag '..#selected_files..' sounds to REAPER Arrange / Collection') or ('Drag to REAPER Arrange / Collection: '..tostring(item.filename or 'Sound')))
      else
        r.ImGui_Text(ctx,'REAPER Arrange drag needs SWS + js_ReaScriptAPI (Collection works)')
      end
      r.ImGui_EndDragDropSource(ctx)
    end
    if type(r.ImGui_BeginPopupContextItem)=='function' and
        r.ImGui_BeginPopupContextItem(ctx,'##sound_collection_context') then
      M.item_menu(ctx,model,state,item)
      r.ImGui_EndPopup(ctx)
    end
    r.ImGui_PopID(ctx)
  end

  for column_index = 2, #columns do
    if r.ImGui_TableSetColumnIndex(ctx, column_index - 1) then

      center_cell()
      local color=selected and palette.text or (heard and palette.heard_text or M.get_column_color(state,columns[column_index]))
      if columns[column_index].id=='waveform' then
        -- This thumbnail is optional. A failure must not unwind an active
        -- ListClipper/Table (which can invalidate the entire ImGui frame).
        -- Disable only the thumbnail for this session, retaining search rows.
        if not state._result_waveform_disabled then
          local wave_ok,wave_err=pcall(ResultWaveform.draw,ctx,item,row_h,color)
          if not wave_ok then
            state._result_waveform_disabled=true
            state.notice='Table waveform disabled: '..tostring(wave_err):match('^[^\n]*')
          end
        end
        -- DrawList rendering does NOT submit an ImGui item. Every row needs
        -- one, even when .reapeaks is missing and no waveform was drawn:
        -- otherwise the preceding SetCursorPosY can invalidate ListClipper_End.
        if type(r.ImGui_Dummy)=='function' then
          r.ImGui_Dummy(ctx,1,math.max(1,text_h))
        else
          r.ImGui_Text(ctx,'')
        end
      elseif columns[column_index].source=='character' then
        CharacterControls.cell(ctx,model,state,item,columns[column_index])
      else
        local column=columns[column_index]
        local mark,mark_color=file_marker(item)
        local shown=tostring(visible_cell_value(item,column) or '')
        if column.key=='filename' and mark~='' and not selected then
          r.ImGui_TextColored(ctx,mark_color,shown)
        elseif color then r.ImGui_TextColored(ctx,color,shown)
        else r.ImGui_Text(ctx,shown) end
      end
    end
  end
end

local function apply_config_visibility(ctx, columns)
  local r = reaper
  if type(r.ImGui_TableSetColumnEnabled) ~= "function" then return false end
  for index, column in ipairs(columns or {}) do
    -- The configuration file is the browser-level source of truth. Native
    -- header/body context-menu changes are read back after drawing and saved.
    pcall(r.ImGui_TableSetColumnEnabled, ctx, index - 1, column.visible ~= false)
  end
  return true
end

local function sync_native_visibility(ctx, state, model, columns)
  local r = reaper
  if type(model.sync_column_visibility) ~= "function"
    or type(r.ImGui_TableGetColumnFlags) ~= "function"
    or type(r.ImGui_TableColumnFlags_IsEnabled) ~= "function" then
    return
  end

  local enabled_flag = r.ImGui_TableColumnFlags_IsEnabled()
  local visibility = {}
  for i, column in ipairs(columns) do
    local ok, flags = pcall(r.ImGui_TableGetColumnFlags, ctx, i - 1)
    if ok and type(flags) == "number" then
      visibility[column.id] = (flags & enabled_flag) ~= 0
      if column.source=='character' and model._sound_character then
        local config=model._sound_character.config
        config.visible_columns=config.visible_columns or {}
        config.visible_columns[column.key]=visibility[column.id]
      end
    end
  end
  if next(visibility) then
    local _, err = model:sync_column_visibility(visibility)
    if err then state.notice = 'Could not save column visibility: '..tostring(err) end
  end
end

local function order_for_profile(columns, profile)
  if not profile or not profile.order or #profile.order == 0 then return columns end
  local rank={}
  for index,id in ipairs(profile.order) do rank[id]=index end
  local sorted,initial_index={},{}
  for index,column in ipairs(columns) do
    sorted[#sorted+1]=column
    initial_index[column.id]=index
  end
  table.sort(sorted,function(a,b)
    local ra,rb=rank[a.id] or 100000,rank[b.id] or 100000
    if ra==rb then return initial_index[a.id]<initial_index[b.id] end
    return ra<rb
  end)
  return sorted
end
local function right_align(ctx,needed)
  local r=reaper
  if r.ImGui_GetContentRegionAvail and r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    local available = r.ImGui_GetContentRegionAvail(ctx)
    local x=r.ImGui_GetCursorPosX(ctx)
    if available>needed then r.ImGui_SetCursorPosX(ctx,x+available-needed) end
  end
end
function M.draw(ctx, model, state)
  local r = reaper
  M._character_model=model
  ucs_fill_enabled=(state.layout_profiles and state.layout_profiles.ucs_fill_from_filename)==true
  -- A NEW result list (filter block / folder / search changed): if the item
  -- that was selected is no longer in it, start at the top; if it is still
  -- there, keep it in view. (Sorting reorders the same list in place, and a
  -- tab switch restores its own scroll, so neither is affected.)
  if state._scroll_results_ref~=model.results then
    local first=state._scroll_results_ref==nil
    state._scroll_results_ref=model.results
    -- Only a real filter change counts (not a background refresh of the
    -- same filters, e.g. after an index update).
    local parts={}
    for _,b in ipairs(state.filter_blocks or {}) do
      -- Every scalar field of the block, in a stable key order.
      local keys={}
      for k,v in pairs(b) do
        local t=type(v)
        if t=='string' or t=='number' or t=='boolean' then keys[#keys+1]=tostring(k) end
      end
      table.sort(keys)
      local fields={}
      for _,k in ipairs(keys) do fields[#fields+1]=k..'='..tostring(b[k]) end
      parts[#parts+1]=table.concat(fields,'\31')
    end
    local sig=table.concat(parts,'\30')
    local filters_changed=state._scroll_filter_sig~=sig
    state._scroll_filter_sig=sig
    if not first and filters_changed and not state.search_tab_scroll_pending then
      if model.selected_item_id~=nil then
        state.focus_result_row_id=model.selected_item_id
        state.focus_result_row_index=nil
      else
        state._results_scroll_top_pending=true
      end
    end
  end
  local summary = model:get_summary()
  -- The results table may contain hundreds of thousands of rows. Only
  -- revalidate a selection when the result array or selection map changes,
  -- never every ImGui frame (mouse hovering should stay immediate).
  local galaxy=model._sound_character
  local points=galaxy and galaxy.config and galaxy.config.view=='map' and galaxy.map and galaxy.map.positions
  if state.multi_selected and (state._validated_results_ref~=model.results or state._validated_result_version~=model._results_version
      or state._validated_selection_ref~=state.multi_selected or (not points and state._validated_in_galaxy)) then
    local valid=model:filter_result_selection(state.multi_selected)
    if points then for id in pairs(state.multi_selected) do if points[id] then valid[id]=true end end end
    state.multi_selected=valid
    state._validated_results_ref=model.results
    state._validated_selection_ref=valid
    state._validated_result_version=model._results_version
    state._validated_in_galaxy=not not points
    local count,single=0,nil
    for id in pairs(valid) do count=count+1;single=id end
    state.multi_count=count
    if count>1 then model:select_item(nil)
    elseif count==1 and model.selected_item_id~=single then model:select_item(single) end
  end
  state._results_palette=Palette.get(state)
  local active_profile = state.layout_profiles and LayoutProfiles.active(state.layout_profiles, "results")
  local profile_changed=active_profile and state.results_profile_changed
  if profile_changed then
    for _, col in ipairs(model.column_config and model.column_config.columns or {}) do
      if active_profile.visible and active_profile.visible[col.id] ~= nil and not col.locked then
        col.visible = active_profile.visible[col.id]
      end
    end
    model:save_column_config()
    state.results_profile_changed = nil
    state.results_visibility_apply_token=nil
  end
  local display_count=#(model.results or {})
  local anchor_y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
  local function aligned(spacing)
    r.ImGui_SameLine(ctx,0,spacing or 4)
    if anchor_y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,anchor_y) end
  end
  local title_pushed=state.theme and type(state.theme.PushText)=='function'
  if title_pushed then state.theme.PushText(ctx,'accent') end
  r.ImGui_AlignTextToFramePadding(ctx)
  r.ImGui_Text(ctx,'SEARCH RESULTS')
  if title_pushed then state.theme.PopText(ctx) end
  aligned(7)
  r.ImGui_AlignTextToFramePadding(ctx)
  r.ImGui_TextDisabled(ctx,string.format('(%d)',display_count))
  aligned(5)
  local narrow=state._narrow_ui==true
  local filter_width=78
  local needed=filter_width+3+27+8+(narrow and 0 or ProfileControls.width('results')+3)
  if r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx)<needed then
    r.ImGui_NewLine(ctx)
    anchor_y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
  end
  right_align(ctx,needed)
  CharacterControls.filter_builder(ctx,model,state,filter_width,r.ImGui_GetFrameHeight(ctx))
  aligned(3)
  if not narrow then
  ProfileControls.draw(ctx,state,'results',function(slot)
    local configured=order_for_profile(build_columns(model),slot)
    slot.order={}
    local widths=Proportional.prepare(configured,slot)
    for i,column in ipairs(configured) do
      slot.order[i]=column.id
      slot.widths[column.id]=widths[i]
      if slot.visible[column.id]==nil then slot.visible[column.id]=column.visible~=false end
    end
  end)
  aligned(3)
  end
  DisplaySettings.draw(ctx,state,'results')
  r.ImGui_Separator(ctx)
  SearchTabs.draw(ctx,state,model)
  local character=CharacterControls.draw(ctx,model,state)
  local map_view=character.config.view=='map'
  if not map_view and state._sound_map_audition then SoundMap.stop(state) end
  MetadataCSV.modal(ctx,state,model)
  local new_count=require('ui.database.rescan_new_results').active_count(state)
  if new_count~=nil then
    r.ImGui_TextDisabled(ctx,string.format('NEW FROM RESCAN: %d file(s) (session-only)',new_count))
  end
  -- Multi-selection shortcut hint removed from the search tabs footer.

  if model.last_error then
    r.ImGui_TextColored(ctx, 0xD9534FFF, tostring(model.last_error))
  end

  local available_w, available_h = r.ImGui_GetContentRegionAvail(ctx)
  -- The selected file's path strip sits directly UNDER the table, with very
  -- thin gaps, so it reads as the table's footer. Reserve its line here.
  local path_strip_h=0
  -- Galaxy: reserve the strip even with nothing selected, so selecting a
  -- point never adds a line under the map (no scrollbar, no map jump).
  local reserve_for_map=map_view and state.layout_profiles and state.layout_profiles.show_path_bar~=false
  if not state._narrow_ui and (reserve_for_map or PathBreadcrumb.should_draw(model,state)) then
    local line_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 16
    path_strip_h=line_h+4+PATH_STRIP_GAP -- the strip ends at the panel bottom: no extra gap below
    if available_h-path_strip_h>60 then available_h=available_h-path_strip_h else path_strip_h=0 end
  end
  if available_w<=1 or available_h<=1 then return end
  if map_view then
    local map_x,map_y=r.ImGui_GetCursorScreenPos(ctx)
    SoundMap.draw(ctx,model,state,character,available_w,available_h,M)
    -- Same placement as under the table: at the reserved line, not after
    -- the map's item spacing (which overflowed the panel by a few px).
    if path_strip_h>0 and PathBreadcrumb.should_draw(model,state) then
      if type(r.ImGui_SetCursorScreenPos)=='function' then
        r.ImGui_SetCursorScreenPos(ctx,map_x,map_y+available_h+PATH_STRIP_GAP)
      end
      local spacing=type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function'
        and pcall(r.ImGui_PushStyleVar,ctx,r.ImGui_StyleVar_ItemSpacing(),4,0)
      PathBreadcrumb.draw(ctx,model,state)
      if spacing then r.ImGui_PopStyleVar(ctx,1) end
    end
    M.process_actions(ctx,model,state)
    return
  end
  -- Versioned native IDs isolate old tables whose column indices were
  -- repeatedly remapped by horizontal scrolling in v2.8.4. Back up the
  -- original layout_presets.lua before installing this migration.
  if active_profile and not active_profile.stable_v285 then
    active_profile.legacy_v284_layout = {
      table_id = active_profile.table_id,
      order = active_profile.order,
      widths = active_profile.widths,
    } -- retain a copy for manual rollback, never rewrite existing native IDs
    active_profile.table_id = "media_results_stable_v285_" .. tostring(active_profile.id)
    active_profile.stable_v285 = true
    state.save_layout_profiles()
  end
  local columns = order_for_profile(build_columns(model),active_profile)
  local begin_table = r.ImGui_BeginTable
  if type(begin_table) ~= "function" then
    r.ImGui_Text(ctx, "This ReaImGui build does not expose BeginTable. Please update ReaImGui.")
    return
  end

  state._marquee_first_visible=nil
  state._marquee_last_row_bottom=nil
  state._marquee_last_row_ref=nil
  -- A new press (including one outside the table) invalidates the previous
  -- owner. Keep a row press until AFTER all rows have handled its release.
  local mouse_clicked=type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,0)
  if mouse_clicked then
    state._result_row_press=nil
  end
  local table_x,table_y=r.ImGui_GetCursorScreenPos(ctx)
  local marquee_viewport={x=table_x,y=table_y,w=available_w,h=available_h}
  -- Keyboard Ctrl+A is restricted to this pane's last interaction.
  state._results_focus_rect={x1=table_x,y1=table_y,
    x2=table_x+available_w,y2=table_y+available_h}
  local table_id = (active_profile and active_profile.table_id) or
    (type(model.get_column_table_id) == "function" and model:get_column_table_id() or "media_results_persistent")

  local cell_padding_pushed = false
  if type(r.ImGui_PushStyleVar) == "function" and type(r.ImGui_StyleVar_CellPadding) == "function" then
    cell_padding_pushed = pcall(r.ImGui_PushStyleVar, ctx, r.ImGui_StyleVar_CellPadding(), 5, 0)
  end
  -- A wider results-only native scrollbar is easier to grab at high DPI.
  local scrollbar_pushed = false
  if type(r.ImGui_PushStyleVar)=="function" and type(r.ImGui_StyleVar_ScrollbarSize)=="function" then
    scrollbar_pushed=pcall(r.ImGui_PushStyleVar,ctx,r.ImGui_StyleVar_ScrollbarSize(),20)
  end
  local grab_min_pushed = false
  if type(r.ImGui_PushStyleVar) == "function" and type(r.ImGui_StyleVar_GrabMinSize) == "function" then
    local ok = pcall(r.ImGui_PushStyleVar, ctx, r.ImGui_StyleVar_GrabMinSize(), 60)
    grab_min_pushed = ok
  end

  -- The whole-column native resize hotspot collides with Marquee Select.
  -- For ONE frame per old profile, read the actual native column widths/order
  -- from its original table ID; subsequent frames use header-only grips and
  -- store width/order in JKK's own profile. No old native resize is enabled.
  local managed=not active_profile or active_profile.header_resize_migrated_v1==true
  local measured,indices,total=Proportional.prepare(columns,active_profile)
  local proportional_columns=false
  local draw_id=managed and (table_id..'##fixed_widths_'..tostring(state._results_proportional_revision or 0)) or table_id
  local top_y,header_bottom_y
  if type(r.ImGui_GetCursorScreenPos)=='function' then
    local x,y=r.ImGui_GetCursorScreenPos(ctx);top_y=y
  end
  local grip_positions={}
  local table_opened = false
  local popup_open
  local ok, draw_error = xpcall(function()
    -- TableSetupColumn receives the inner width. Reserve the cell padding
    -- and the vertical scrollbar when checking if those widths fit.
    local content_width=total + #indices*10
    local scrollbar_width=state._results_has_vertical_scroll~=false and 20 or 0
    local needs_horizontal_scroll=Proportional.needs_horizontal_scroll(content_width+scrollbar_width,available_w)
    local inner_width=needs_horizontal_scroll and content_width or 0
    -- Resizing/reordering columns bumps the proportional revision, which gives
    -- the table a NEW ImGui ID and therefore a fresh scroll position (it used to
    -- jump to the first row). Carry the previous scroll over to the new table.
    local last_scroll=state._results_last_scroll
    local table_changed=last_scroll and last_scroll.id~=draw_id
    local layout_recreated=table_changed and last_scroll.base==table_id
    local preset_changed=profile_changed or (table_changed and not layout_recreated)
    if layout_recreated and not state.search_tab_scroll_pending then
      state.search_tab_scroll_pending={x=last_scroll.x or 0,y=last_scroll.y or 0}
    end
    local resize_key='_absolute_drag_'..tostring(table_id):gsub('[^%w]','_')
    local mouse_held=not mouse_clicked and type(r.ImGui_IsMouseDown)=='function' and r.ImGui_IsMouseDown(ctx,0)
    -- An active header drag can cross a grip. Block new moves only for a
    -- hovered grip before the drag starts, or during a width resize.
    local resizing_column=state[resize_key]~=nil or (state._results_resize_grip_hover==true and not mouse_held)
    local resize_flags=resizing_column and type(r.ImGui_TableColumnFlags_NoReorder)=='function'
      and r.ImGui_TableColumnFlags_NoReorder() or 0
    if begin_table(ctx, draw_id, #columns, table_flags(proportional_columns,managed,needs_horizontal_scroll), available_w, available_h, inner_width) then
      table_opened = true
      if r.ImGui_GetScrollMaxY then
        state._results_has_vertical_scroll=r.ImGui_GetScrollMaxY(ctx)>0
      end
      local clock=type(r.time_precise)=="function" and r.time_precise() or os.clock()
      local scroll_y=type(r.ImGui_GetScrollY)=="function" and r.ImGui_GetScrollY(ctx) or 0
      state._results_last_scroll={id=draw_id,base=table_id,y=scroll_y,
        x=type(r.ImGui_GetScrollX)=="function" and r.ImGui_GetScrollX(ctx) or 0}
      -- Mouse-wheel steps can arrive farther than 150 ms apart. The previous
      -- short scroll hold allowed a synchronous PCM_Source_GetPeaks / file probe
      -- BETWEEN wheel ticks, causing visible hitches even though dragging the
      -- native scrollbar (which continuously moves) stayed smooth.
      -- Only defer NEW thumbnail reads. Cached peaks are always painted.
      local wheel_active=false
      if type(r.ImGui_GetMouseWheel)=='function' then
        local wheel=r.ImGui_GetMouseWheel(ctx)
        local hovered=type(r.ImGui_IsWindowHovered)~='function' or r.ImGui_IsWindowHovered(ctx)
        wheel_active=hovered and type(wheel)=='number' and wheel~=0
      end
      ResultWaveform.begin_frame(clock,
        ResultWaveform.scroll_can_read(state,clock,scroll_y,wheel_active))
      for col_index, column in ipairs(columns) do
        local label = tostring(column.label or column.key) .. "##column_" .. tostring(column.id or column.key)
        local flags=column_flags(column,proportional_columns) | resize_flags
        -- Resize commits rotate the in-memory table ID to apply fixed widths.
        -- Seed its sort specification from the model so resize never silently
        -- resets a user's chosen metadata sort to the first column.
        if managed and model.result_sort and model.result_sort.id==column.id
           and type(r.ImGui_TableColumnFlags_DefaultSort)=='function' then
          flags=flags | r.ImGui_TableColumnFlags_DefaultSort()
          if model.result_sort.descending and
              type(r.ImGui_TableColumnFlags_PreferSortDescending)=='function' then
            flags=flags | r.ImGui_TableColumnFlags_PreferSortDescending()
          end
        end
        r.ImGui_TableSetupColumn(ctx,label,flags,
          managed and measured[col_index] or (tonumber(active_profile and active_profile.widths and active_profile.widths[column.id]) or tonumber(column.width) or 130))
      end
      -- Apply the browser's saved checkbox state (including changes from
      -- Column Manager) before the first row/header layout is submitted.
      -- Apply visibility only after an explicit profile/Column Manager change,
      -- never every frame: otherwise native right-click hide is overwritten.
      local token=tostring(draw_id)..':'..tostring(model.column_layout_revision or 0)
      if state.results_visibility_apply_token~=token then
        apply_config_visibility(ctx,columns)
        state.results_visibility_apply_token=token
      end
      if r.ImGui_TableSetupScrollFreeze then r.ImGui_TableSetupScrollFreeze(ctx, 0, 1) end
      r.ImGui_TableHeadersRow(ctx)
      popup_open=r.ImGui_PopupFlags_AnyPopup and r.ImGui_IsPopupOpen
        and r.ImGui_IsPopupOpen(ctx,'',r.ImGui_PopupFlags_AnyPopup())
      -- The native resize hitbox is disabled. Bound our custom grip to the
      -- measured HEADER bottom, not the first data row or entire table.
      if type(r.ImGui_GetItemRectMax)=='function' then
        local _,bottom=r.ImGui_GetItemRectMax(ctx)
        if type(bottom)=='number' and top_y and bottom>top_y then
          header_bottom_y=bottom
        end
      end
      if active_profile then
        -- Measure all available column boundaries in a zero-height row.
        -- On the first post-update frame this also migrates the previous
        -- native width/order layout without throwing away user settings.
        r.ImGui_TableNextRow(ctx,0,0)
        for _,i in ipairs(indices) do
          -- SetColumnIndex also sets the cursor for horizontally clipped cells.
          r.ImGui_TableSetColumnIndex(ctx,i-1)
          local x=r.ImGui_GetCursorScreenPos(ctx)
          local w=r.ImGui_GetContentRegionAvail(ctx)
          if type(x)=='number' and type(w)=='number' and w>0 then
            grip_positions[i]={right=x+w+5,width=w}
          end
        end
      end

      -- Own the header context popup so its first action can target the
      -- exact right-clicked column. The full checkbox list remains below.
      -- Native hide/show from the results body is still supported.
      if not popup_open and top_y and header_bottom_y and r.ImGui_IsMouseClicked and
          r.ImGui_IsMouseClicked(ctx,1) and r.ImGui_GetMousePos then
        local mx,my=r.ImGui_GetMousePos(ctx)
        if my>=top_y and my<=header_bottom_y then
          for i,col in ipairs(columns) do
            local pos=grip_positions[i]
            if pos and mx>=pos.right-pos.width and mx<pos.right then
              state._header_context_column_id=col.id
              if r.ImGui_OpenPopup then r.ImGui_OpenPopup(ctx,'##jkk_results_column_quick_menu') end
              break
            end
          end
        end
      end
      if r.ImGui_BeginPopup and r.ImGui_BeginPopup(ctx,'##jkk_results_column_quick_menu') then
        local chosen=state._header_context_column_id
        local current
        for _,col in ipairs(columns) do if col.id==chosen then current=col;break end end
        if current and current.id~='filename' and not current.locked then
          if r.ImGui_Selectable(ctx,'Hide this column##jkk_column_quick_hide') then
            state._pending_quick_column_visibility={id=current.id,visible=false}
          end
        else
          r.ImGui_TextDisabled(ctx,'Required column cannot be hidden')
        end
        r.ImGui_Separator(ctx)
        r.ImGui_TextDisabled(ctx,'Visible columns')
        for _,col in ipairs(columns) do
          local visible=active_profile and active_profile.visible
            and active_profile.visible[col.id]
          if visible==nil then visible=col.visible~=false end
          local required=col.id=='filename' or col.locked
          if required and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
          local changed,enabled=r.ImGui_Checkbox(ctx,
            tostring(col.label or col.key)..'##jkk_context_visible_'..tostring(col.id),visible)
          if changed and not required then
            state._pending_quick_column_visibility={id=col.id,visible=enabled}
          end
          if required and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end
        end
        r.ImGui_EndPopup(ctx)
      end

      if state.search_tab_scroll_pending and type(r.ImGui_SetScrollX) == "function" then
        local pending=state.search_tab_scroll_pending
        r.ImGui_SetScrollX(ctx, pending.x or 0)
        if type(r.ImGui_SetScrollY) == "function" then
          r.ImGui_SetScrollY(ctx, pending.y or 0)
        end
        -- A table that was just (re)created does not know its content height
        -- yet, so ImGui clamps the scroll to 0 on that first frame. Keep
        -- re-applying for a few frames until the scroll range can hold it.
        pending.tries=(pending.tries or 0)+1
        local max_y=type(r.ImGui_GetScrollMaxY)=='function' and r.ImGui_GetScrollMaxY(ctx) or math.huge
        local cur_y=type(r.ImGui_GetScrollY)=='function' and r.ImGui_GetScrollY(ctx) or (pending.y or 0)
        if pending.tries>=8 or math.abs(cur_y-(pending.y or 0))<1
            or (max_y>=(pending.y or 0) and pending.tries>=2) then
          state.search_tab_scroll_pending = nil
        end
      end
      -- A click on any header switches ascending/descending through native ImGui.
      -- Sort the currently filtered results, never the database's source array.
      if type(r.ImGui_TableNeedSort) == "function" and type(r.ImGui_TableGetColumnSortSpecs) == "function" then
        local need_sort, has_specs = r.ImGui_TableNeedSort(ctx)
        -- A fresh table reports its seeded sort as dirty. A column layout
        -- change alone must not sort the same results or reset navigation.
        if layout_recreated or preset_changed then need_sort=false end
        if state.result_sort_deferred and not has_specs then
          state.result_sort_deferred = nil
          if state.result_busy_label == "Sorting..." then state.result_busy_label = nil end
        end
        local forced=state.search_navigation_sort_override
        -- A preset can hide the sorted column or restore different native
        -- specs. Keep the current result order until a real header click.
        if preset_changed and forced==nil and not state.result_sort_deferred then
          forced=model.result_sort or false
          state.search_navigation_sort_override=forced
        end
        if state.search_navigation_sort_grace then
          -- First table draw after Back/Forward/tab-switch may report its
          -- native settings as changed; that is not a user header click.
          need_sort=false
          state.search_navigation_sort_grace=nil
        elseif need_sort then
          state.search_navigation_sort_override=nil
          forced=nil
        end
        if forced~=nil then
          local col
          if forced then
            for _,candidate in ipairs(columns) do
              if candidate.id==forced.id then col=candidate;break end
            end
          end
          if col then
            model.result_sort={id=col.id,descending=forced.descending==true}
            if model.result_sort_array_ref~=model.results then
              local sorted,sort_ok,sort_error=pcall(model.sort_results,model,col,forced.descending==true,cell_value)
              if sorted and sort_ok==nil then sorted=false end
              if not sorted and sort_error==nil then sort_error=sort_ok end
              if sorted then model.result_sort_array_ref=model.results
              else state.notice='Could not sort: '..tostring(sort_error) end
            end
          elseif model.result_sort_array_ref~=model.results then
            model.result_sort=nil
            model.result_sort_array_ref=model.results
          end
        elseif has_specs then
          local found, column_index, _, direction = r.ImGui_TableGetColumnSortSpecs(ctx, 0)
          if found and columns[(column_index or -1) + 1] then
            local descending = type(r.ImGui_SortDirection_Descending) == "function"
              and direction == r.ImGui_SortDirection_Descending()
            local id = columns[column_index + 1].id
            local deferred = state.result_sort_deferred
            local slow = need_sort and not deferred and type(model.sort_is_slow) == "function" and model:sort_is_slow()
            if slow then
              -- Large result (SQLite, up to ~0.5 s): draw "Sorting..." this
              -- frame and sort on the next one instead of freezing silently.
              -- wait=1: the header (drawn above the table) shows the label in
              -- the NEXT frame; the sort runs in the frame after that, while
              -- that labelled frame is on screen.
              state.result_sort_deferred = { focus = true, wait = 1 }
              state.result_busy_label = "Sorting..."
            elseif deferred and (deferred.wait or 0) > 0 and not need_sort then
              deferred.wait = deferred.wait - 1
            elseif deferred or need_sort or not model.result_sort or model.result_sort.id ~= id or model.result_sort.descending ~= descending or model.result_sort_array_ref ~= model.results then
              if deferred then
                need_sort = need_sort or deferred.focus
                state.result_sort_deferred = nil
                if state.result_busy_label == "Sorting..." then state.result_busy_label = nil end
              end
              model.result_sort = { id = id, descending = descending }
              local sorted, sort_ok, sort_error = pcall(model.sort_results, model, columns[column_index + 1], descending, cell_value)
              if sorted and sort_ok == nil then sorted = false end
              if not sorted and sort_error == nil then sort_error = sort_ok end
              if not sorted then
                state.notice = "Could not sort: " .. tostring(sort_error)
                model.result_sort = nil
              else
                model.result_sort_array_ref = model.results
                -- A header click re-sorts the list: keep the SELECTED item in
                -- view (edge-only scroll, the same as keyboard navigation).
                if need_sort and model.selected_item_id ~= nil then
                  state.focus_result_row_id = model.selected_item_id
                  state.focus_result_row_index = nil
                end
              end
            end
          end
        elseif need_sort then
          model.result_sort = nil
          model.result_sort_array_ref = nil
          -- Do not change filters or rebuild the DB just to undo a sort.
          model:refresh()
          if model.selected_item_id ~= nil then
            state.focus_result_row_id = model.selected_item_id
            state.focus_result_row_index = nil
          end
        end
      end

      local items = model.results or {}
      -- Scroll BEFORE the ListClipper starts. Otherwise an offscreen row is
      -- clipped out and cannot receive its requested keyboard focus. The
      -- scroll target is NIL when the entire row is already on screen, so
      -- Up/Down only moves the highlight until it reaches the viewport edge.
      local row_height=result_row_height(state)
      local header_height=type(r.ImGui_GetTextLineHeightWithSpacing)=='function'
        and r.ImGui_GetTextLineHeightWithSpacing(ctx) or 22
      local view=math.max(row_height,available_h-math.max(20,header_height)-4)
      if state._results_scroll_top_pending then
        state._results_scroll_top_pending=nil
        if type(r.ImGui_SetScrollY)=='function' then r.ImGui_SetScrollY(ctx,0) end
      end
      if state.focus_result_row_id and type(r.ImGui_SetScrollY)=='function' then
        local focused_index=state.focus_result_row_index
        if not focused_index or model:result_id_at(focused_index)~=state.focus_result_row_id then
          focused_index=model:result_index_of(state.focus_result_row_id)
        end
        if focused_index then
          local current=type(r.ImGui_GetScrollY)=='function' and r.ImGui_GetScrollY(ctx) or 0
          local target=result_row_scroll_target(focused_index,row_height,view,current)
          if target then r.ImGui_SetScrollY(ctx,target) end
        else
          -- The focused item is not in this result list (filtered out): drop
          -- the request instead of jumping to it later (only once results exist).
          if #items>0 then state.focus_result_row_id=nil end
        end
      end
      -- Keep PageUp/PageDown distance aligned with the same usable viewport.
      -- Global navigation is handled once per frame in ui.shortcuts.
      state._results_page_size=math.max(1,math.floor(view/row_height)-1)
      if #items == 0 then
        if model.search_active then
          r.ImGui_TableNextRow(ctx)
          if r.ImGui_TableSetColumnIndex(ctx,0) then r.ImGui_TextDisabled(ctx,'No matching files') end
        end
      elseif ListClipper.draw(ctx, state.results_clipper, #items,
        result_row_height(state), function(i)
        local item = items[i]
        if item then render_row(ctx, model, state, item, columns, i) end
      end) then
        -- Persistent ListClipper handled the visible rows.
      else
        -- Never silently truncate the user's 200K+ results. If the native
        -- ListClipper API is unavailable, provide bounded, navigable pages.
        local first,last,page,pages=FallbackPaging.range(state,items,
          state.focus_result_row_index)
        for i=first,last do render_row(ctx,model,state,items[i],columns,i) end
        if pages>1 then
          r.ImGui_TableNextRow(ctx)
          r.ImGui_TableSetColumnIndex(ctx,0)
          if page>1 and r.ImGui_Button(ctx,'◀ Previous##fallback_results') then
            FallbackPaging.turn(state,-1,pages)
            state.focus_result_row_index=nil
            state.focus_result_row_id=nil
            if r.ImGui_SetScrollY then r.ImGui_SetScrollY(ctx,0) end
          end
          if page<pages then
            if page>1 then r.ImGui_SameLine(ctx,0,8) end
            if r.ImGui_Button(ctx,'Next ▶##fallback_results') then
              FallbackPaging.turn(state,1,pages)
              state.focus_result_row_index=nil
              if r.ImGui_SetScrollY then r.ImGui_SetScrollY(ctx,0) end
            end
          end
          r.ImGui_SameLine(ctx,0,8)
          r.ImGui_TextDisabled(ctx,string.format('%d–%d of %d (page %d/%d)',first,last,#items,page,pages))
        end
      end

      -- The table's unoccupied region (below its last WAV row) is still a
      -- legitimate marquee start surface. Start only after a 6px drag so a
      -- plain release in blank space keeps the normal deselect behaviour.
      local blank_top=math.max(header_bottom_y or (table_y+24),
        state._marquee_last_row_bottom or (header_bottom_y or (table_y+24)))
      local blank_bottom=table_y+available_h-18 -- exclude native scrollbar
      local blank_rows_finished=(#items==0) or state._marquee_last_row_ref==model.results
      if blank_rows_finished and blank_bottom>blank_top then
        state._jkk_results_blank_selection_rect={x1=table_x,y1=blank_top,
          x2=table_x+math.max(0,available_w-12),y2=blank_bottom}
      end
      if popup_open then
        state._result_blank_drag_press=nil
        state.result_marquee=nil
      else
        Marquee.blank_gesture(ctx,state,model,marquee_viewport,
          header_bottom_y or (table_y+24),state._marquee_last_row_bottom,
          state._marquee_last_row_ref==model.results)
        Marquee.update(ctx,state,model,state._marquee_first_visible,row_height,marquee_viewport)
      end
      -- Clear only after the complete row pass: an overlapping Selectable in
      -- a later row must not claim the same mouse release.
      if type(r.ImGui_IsMouseReleased)=='function' and r.ImGui_IsMouseReleased(ctx,0) then
        state._result_row_press=nil
      elseif type(r.ImGui_IsMouseDown)=='function' and not r.ImGui_IsMouseDown(ctx,0) then
        state._result_row_press=nil
      end
      -- TableHeadersRow exposes the native right-click column menu. The
      -- ContextMenuInBody flag also makes it available from data cells.
      -- Both remain available with header-only resize grips.
      -- Store native hide/show decisions in the active named profile too.
      if active_profile and type(r.ImGui_TableGetColumnFlags) == "function"
        and type(r.ImGui_TableColumnFlags_IsEnabled) == "function" then
        local flag = r.ImGui_TableColumnFlags_IsEnabled()
        local changed = false
        active_profile.visible = active_profile.visible or {}
        for i, column in ipairs(columns) do
          local valid, bits = pcall(r.ImGui_TableGetColumnFlags, ctx, i - 1)
          if valid and type(bits) == "number" then
            local enabled = (bits & flag) ~= 0
            if active_profile.visible[column.id] ~= enabled then
              active_profile.visible[column.id] = enabled
              changed = true
            end
          end
        end
        if changed then state.save_layout_profiles() end
      end
      sync_native_visibility(ctx, state, model, columns)
      if state.search_tabs and state.search_tabs.slots then
        for _, tab in ipairs(state.search_tabs.slots) do
          if tab.id == state.search_tabs.active then
            tab.scroll_x = type(r.ImGui_GetScrollX) == "function" and r.ImGui_GetScrollX(ctx) or 0
            tab.scroll_y = type(r.ImGui_GetScrollY) == "function" and r.ImGui_GetScrollY(ctx) or 0
            require('ui.search.navigation').update_view(state,model,tab)
            break
          end
        end
      end
    end
  end, debug.traceback)

  -- A native assertion can destroy the context before Lua unwinds.
  if not ok and type(r.ImGui_ValidatePtr)=='function' then
    local checked,valid=pcall(r.ImGui_ValidatePtr,ctx,'ImGui_Context*')
    if not checked or not valid then error(draw_error, 0) end
  end
  if table_opened then
      pcall(r.ImGui_EndTable, ctx)
  end
  -- A popup is a separate ImGui window: mutate the backing column config
  -- only AFTER EndTable to avoid invalidating native table state mid-frame.
  local requested=state._pending_quick_column_visibility
  state._pending_quick_column_visibility=nil
  if requested then
    local updated,err=model:update_column(requested.id,{visible=requested.visible})
    if updated then
      if active_profile then
        active_profile.visible=active_profile.visible or {}
        active_profile.visible[requested.id]=requested.visible
        state.save_layout_profiles()
      end
      state.results_visibility_apply_token=nil
    else
      state.notice='Could not change column visibility: '..tostring(err)
    end
  end
  -- These were pushed for TABLE rendering, not for the proportional grips.
  if scrollbar_pushed then pcall(r.ImGui_PopStyleVar,ctx,1) end
  -- Pop while still in the parent window, before any later UI processing.
  if grab_min_pushed then pcall(r.ImGui_PopStyleVar, ctx, 1) end
  if cell_padding_pushed then pcall(r.ImGui_PopStyleVar, ctx, 1) end
  if table_opened then
      if not managed and ok and active_profile then
        -- This is the old native table's final rendering pass. Snapshot
        -- actual column geometry into JKK's persistent layout profile before
        -- switching to a new managed table ID next frame.
        active_profile.widths=active_profile.widths or {}
        local measured_order={}
        for i,pos in pairs(grip_positions) do
          if pos and type(pos.width)=='number' and pos.width>25 then
            local id=columns[i].id
            if active_profile.widths[id]==nil then
              active_profile.widths[id]=math.max(46,math.min(1400,pos.width))
            end
            measured_order[#measured_order+1]={id=columns[i].id,x=pos.right}
          end
        end
        if #measured_order>0 and #(active_profile.order or {})==0 then
          table.sort(measured_order,function(a,b)return a.x<b.x end)
          local order,seen={},{}
          for _,item in ipairs(measured_order) do
            order[#order+1]=item.id;seen[item.id]=true
          end
          for _,id in ipairs(active_profile.order or {}) do
            if not seen[id] then order[#order+1]=id;seen[id]=true end
          end
          for _,column in ipairs(columns) do
            if not seen[column.id] then order[#order+1]=column.id end
          end
          active_profile.order=order
        end
        active_profile.header_resize_migrated_v1=true
        if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
      end
      if managed and ok and top_y then
        -- Preserve native header reorder after a completed mouse gesture.
        -- Managed tables have NoSavedSettings, so the JKK profile must store
        -- the order before the next script launch.
        local all_measured=#indices>1
        for _,i in ipairs(indices) do if not grip_positions[i] then all_measured=false;break end end
        local mouse_down=type(r.ImGui_IsMouseDown)=='function' and r.ImGui_IsMouseDown(ctx,0)
        local drag_key='_absolute_drag_'..tostring(table_id):gsub('[^%w]','_')
        if all_measured and not mouse_down and not state[drag_key] and active_profile then
          local sorted={table.unpack(indices)}
          table.sort(sorted,function(a,b)return grip_positions[a].right<grip_positions[b].right end)
          local different=false
          for k,i in ipairs(sorted) do if i~=indices[k] then different=true;break end end
          if different then
            local order={}
            for i,column in ipairs(columns) do order[i]=column.id end
            for position,i in ipairs(indices) do order[i]=columns[sorted[position]].id end
            active_profile.order=order
            state._results_proportional_revision=(state._results_proportional_revision or 0)+1
            if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
          end
        end
        if not state._proportional_handles_disabled then
          local safe,why=pcall(Proportional.draw_handles,ctx,state,columns,active_profile,
            indices,measured,grip_positions,top_y,tostring(table_id),nil,header_bottom_y,
            marquee_viewport,popup_open)
          if not safe then
            state._proportional_handles_disabled=true
            state.notice='Column resize handles disabled for this session: '..tostring(why)
          end
        end
      end
  end
  if not ok then error(draw_error, 0) end
  -- Selection can disappear during this frame's table/drag interaction.
  -- Do not move to the reserved strip if its renderer would submit no item:
  -- ReaImGui rejects a bare SetCursorScreenPos that extends the parent child.
  if path_strip_h>0 and PathBreadcrumb.should_draw(model,state) and type(r.ImGui_SetCursorScreenPos)=='function' then
    r.ImGui_SetCursorScreenPos(ctx,table_x,table_y+available_h+PATH_STRIP_GAP)
    local spacing=type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function'
      and pcall(r.ImGui_PushStyleVar,ctx,r.ImGui_StyleVar_ItemSpacing(),4,0)
    PathBreadcrumb.draw(ctx,model,state)
    if spacing then r.ImGui_PopStyleVar(ctx,1) end
  end
  M.process_actions(ctx,model,state)
end

-- A right-click on a selected row uses its selection. An unselected row
-- acts on that file alone without changing the table or Galaxy selection.
local function context_file_ids(state,item)
  local selected=state.multi_selected
  local ids={}
  if selected and selected[item.id] then
    for id in pairs(selected) do ids[#ids+1]=id end
  else
    ids[1]=item.id
  end
  return ids
end

function M.process_actions(ctx,model,state)
  local r=reaper
  -- Handle actions AFTER EndTable: filter updates must not replace the result
  -- array while ImGui is still drawing the current table/clipper.
  local action=state.pending_result_action
  state.pending_result_action=nil
  if action then
    if action.kind=='character_override' then
      local character=model._sound_character
      if character and character.store then
        local ok,err=character.store:override(action.path,action.source_kind)
        if ok then character:request() else state.notice=tostring(err) end
      end
    elseif action.kind=='same_folder' then
      local folder=tostring(action.path or ''):match('^(.*)[/\\][^/\\]+$')
      if folder then
        local _,err=Chips.same_folder(state,model,folder)
        state.pending_folder_reveal=folder
        if err then state.notice=err end
      end
    elseif action.kind=='copy_name' then
      local name=tostring(action.name or '')
      if type(r.CF_SetClipboard)=='function' then
        local success,result=pcall(r.CF_SetClipboard,name)
        if not success or result==false then state.notice='Could not copy filename / 파일명 복사 실패' end
      elseif type(r.ImGui_SetClipboardText)=='function' then
        local success=pcall(r.ImGui_SetClipboardText,ctx,name)
        if not success then state.notice='Clipboard unavailable / 클립보드 사용 불가' end
      else state.notice='Clipboard API unavailable / SWS 설치 필요' end
    elseif action.kind=='open_folder' then
      local ok,err=require('ui.actions.open_parent_folder').open(action.path,r)
      if not ok then state.notice=err end
    elseif action.kind=='missing_candidate' then
      local worked,err=MissingCandidates.start(state,model,action.item)
      if not worked then state.notice=err end
    elseif action.kind=='recover_missing_source' then
      local worked,message=require('ui.project.source_replace').replace_all(
        state,action.source_path,action.replacement_path,action.target_takes)
      if worked then
        if state._missing_candidates then state._missing_candidates.close_pending=true end
        state.notice=message
        Project.invalidate(state)
      elseif worked==nil then state.notice=message end
    elseif action.kind=='find_usage' then
      local worked,err=FindUsage.start(state,action.path)
      if not worked then state.notice=err end
    elseif action.kind=='hide_project_external' then
      local worked,err=Project.hide_external(state,action.path)
      if worked then state.notice='Removed from Current Project list'
      else state.notice=err end
    elseif action.kind=='replace_source' then
      local worked,message=require('ui.project.source_replace').replace_all(
        state,action.source_path,action.replacement_path)
      if worked then
        state.project_replace_browse=nil
        state.notice=message
        Project.invalidate(state)
      elseif worked==nil then state.notice=message end
    elseif action.kind=='delete_unused_project_files' then
      local targets,seen={},{}
      local tracker=state._project_tracker
      local project_changed=not state._project_ready or state._project_scanning or
        (tracker and tracker.project and tracker.version and r.GetProjectStateChangeCount and
          r.GetProjectStateChangeCount(tracker.project)~=tracker.version)
      if project_changed then
        state.notice='Project changed; refresh Current Project and retry'
        Project.invalidate(state)
      end
      for _,candidate in ipairs(action.items or {}) do
        local key=require('database.search.indexer').normalize_path(candidate.path,
          package.config:sub(1,1)=='\\')
        if not project_changed and candidate.project_virtual and candidate.project_unused and not candidate.project_missing and
            Project.inside(candidate.path,model.project_dir) and not seen[key] and
            (type(r.file_exists)~='function' or r.file_exists(candidate.path)) then
          seen[key]=true;targets[#targets+1]=candidate
        end
      end
      if #targets==0 then
        if not project_changed then state.notice='No unused project files are available to delete' end
      else
        local names={}
        for i=1,math.min(8,#targets) do names[#names+1]=tostring(targets[i].path) end
        if #targets>8 then names[#names+1]=string.format('... and %d more',#targets-8) end
        local answer=type(r.ShowMessageBox)=='function' and r.ShowMessageBox(
          string.format('Permanently delete %d unused media file(s) from the current project directory?\n\n%s\n\nThis cannot be undone with REAPER Undo.',#targets,table.concat(names,'\n')),
          'Delete Unused Project Files',4)
        if answer==6 then
          local active=r.EnumProjects and r.EnumProjects(-1,'') or tracker and tracker.project
          local changed=tracker and tracker.project and active~=tracker.project
          if not changed and tracker and tracker.project and tracker.version and r.GetProjectStateChangeCount then
            changed=r.GetProjectStateChangeCount(tracker.project)~=tracker.version
          end
          if changed then
            Project.invalidate(state)
            state.notice='Project changed during confirmation; nothing was deleted'
          else
            local deleted,failed=0,0
            for _,candidate in ipairs(targets) do
              local ok=os.remove(candidate.path)
              if ok then deleted=deleted+1 else failed=failed+1 end
            end
            Project.invalidate(state)
            state.notice=string.format('Deleted %d file(s)%s',deleted,
              failed>0 and string.format('; %d could not be deleted',failed) or '')
          end
        end
      end
    elseif action.kind=='build' then
      local items
      if action.scope=='selected' then
        items={}
        for _,id in ipairs(context_file_ids(state,action.item)) do
          local file=id==action.item.id and action.item or model:get_item(id)
          if file then items[#items+1]=file end
        end
      end
      local _,err=DatabaseUpdate.start_results(state,model,action.mode,action.overwrite,action.scope,{items=items})
      if err then state.notice=err end
    elseif action.kind=='analyze' then
      local ids=action.scope=='selected' and context_file_ids(state,action.item) or nil
      local _,err=CharacterService.ensure(model,state):analyze(action.scope,action.overwrite,false,{ids=ids})
      if err then state.notice=err end
    elseif action.kind=='sausage' then
      local items={}
      if action.scope=='selected' then
        for _,id in ipairs(context_file_ids(state,action.item)) do
          local file=id==action.item.id and action.item or model:get_item(id)
          if file then items[#items+1]=file end
        end
      else
        for _,file in ipairs(model.results or {}) do items[#items+1]=file end
      end
      if #items<2 then
        state.notice='Select at least two files to merge / 병합하려면 두 개 이상 선택하세요'
      else
        require('ui.windows.sausage_merge').open(state,model,action.scope,items)
      end
    elseif action.kind=='insert_reaper' then
      local success,message=DawTransfer.insert_many(action.items or {{path=action.path}},action.mode)
      state.notice=message
    end
  end
  FindUsage.draw(ctx,state)
  MissingCandidates.draw(ctx,state,model)
end

function M.get_column_color(state,column)
  if not column then return nil end
  local style=column.text_style or (column.id=='filename' and 'accent' or 'default')
  if style=='custom' then return tonumber(column.text_color) end
  if style=='accent' then
    local theme=state and state.theme
    if theme and type(theme.GetColor)=='function' then
      local ok,color=pcall(theme.GetColor,'accent')
      if ok and type(color)=='number' then return color end
    end
    return 0xE4C886FF
  end
end

M.result_row_scroll_target=result_row_scroll_target -- edge-only scroll regression
M.render_row=render_row -- exposed for pure-mock hitbox and hover regression checks
M.select_row = select_row
M.result_selection=result_selection
M.selection_entries=selection_entries
M.row_selectable_flags = row_selectable_flags
M.cell_value = cell_value
M.build_columns = build_columns
M.order_for_profile = order_for_profile
M.apply_config_visibility = apply_config_visibility
M.table_flags = table_flags
return M
