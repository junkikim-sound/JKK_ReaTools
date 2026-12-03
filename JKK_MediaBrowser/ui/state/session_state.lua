-- @noindex
-- v2.8.4 persistent workspace snapshot. Stored alongside named presets inside
-- layout_presets.lua. No writes to MediaDB, audio files, reaper.ini or projects.
local Chips = require('ui.search.chips')
local Tabs = require('ui.search.tabs')
local WindowSafety = require('ui.window.safety')
local M = {}
local PREVIEW_KEYS = {'loop','auto_play','reverse','mono','pitch','playrate','gain_db'}
local function copy(value, depth)
  if type(value) ~= 'table' or (depth or 0) > 6 then return value end
  local out = {}
  for k, v in pairs(value) do
    if type(k) == 'string' or type(k) == 'number' then
      if type(v) ~= 'function' and type(v) ~= 'userdata' then
        out[k] = copy(v, (depth or 0) + 1)
      end
    end
  end
  return out
end
local function preview_options(state)
  local existing = state.audio_preview or state.saved_preview_options or {}
  local result = {}
  for _, key in ipairs(PREVIEW_KEYS) do
    local value = existing[key]
    if type(value) == 'boolean' or type(value) == 'number' then result[key] = value end
  end
  return result
end
function M.snapshot(state, model)
  -- Snapshot the active search workspace as well as the global UI layout.
  if state.search_tabs then Tabs.capture(state,model) end
  return {
    search_tabs = copy(state.search_tabs or {}),
    version = 1,
    maximized = state.maximized==true,
    window_restore = copy(state.window_restore),
    database_mode = model.selection_mode,
    database_filename = model.selected_database and model.selected_database.filename or nil,
    -- Result ids are engine-specific (FileList: array position, SQLite: member id).
    database_engine = model.engine or 'filelist',
    query_input = state.query_input or '',
    search_chips = copy(state.search_chips or {}),
    filter_blocks = copy(state.filter_blocks or {}),
    default_filter_op = state.default_filter_op or "and",
    search_session_active = state.search_session_active == true,
    lock_new_filters = state.lock_new_filters == true,
    folder_locked = state.folder_locked == true,
    metadata_locked = state.metadata_locked == true,
    facet_chip_locks = copy(state.facet_chip_locks or {}),
    folder_filter = model.folder_filter,
    metadata_filter = copy(model.metadata_filter),
    facet_filters = copy(model.filters or {}),
    selected_item_id = model.selected_item_id,
    visualizer_mode = state.visualizer_mode or 'hybrid',
    visualizer_quality = 'detail',
    visualizer_vertical_zoom = state.visualizer_vertical_zoom or 1,
    visualizer_channel_enabled = copy(state.visualizer_channel_enabled or {}),
    visualizer_view = model.selected_item_id and {
      item_id = model.selected_item_id,
      view_start = state.visualizer_view_start,
      view_end = state.visualizer_view_end,
      selection_start = not state._source_reveal_temporary and state.visualizer_selection_start or nil,
      selection_end = not state._source_reveal_temporary and state.visualizer_selection_end or nil,
      cursor_time = state.visualizer_cursor_time,
    } or nil,
    left_width = state.left_width, right_width = state.right_width,
    bottom_height = state.bottom_height,
    inspector_visible = state.show_inspector ~= false,
    inspector_editor_height = state.inspector_editor_height,
    inspector_show_description = state.inspector_show_description == true,
    preview = preview_options(state),
    window_x = state.window_x, window_y = state.window_y,
    window_width = state.window_width, window_height = state.window_height,
  }
end
-- Saved result ids from the other engine would point at different files.
function M.drop_foreign_ids(saved, engine)
  if type(saved) ~= 'table' then return end
  if (saved.database_engine or 'filelist') == (engine or 'filelist') then return end
  saved.selected_item_id = nil
  if type(saved.visualizer_view) == 'table' then saved.visualizer_view.item_id = nil end
  local tabs = saved.search_tabs
  for _, slot in ipairs(type(tabs) == 'table' and tabs.slots or {}) do slot.selected_item_id = nil end
  saved.database_engine = engine
end

function M.restore(state, model, saved, options)
  if type(saved) ~= 'table' then return end
  if type(saved.search_tabs) == 'table' and type(saved.search_tabs.slots) == 'table'
    and #saved.search_tabs.slots > 0 then
    state.layout_profiles.search_tabs = copy(saved.search_tabs)
    state.search_tabs = Tabs.ensure(state.layout_profiles)
  end
  local character_slot=Tabs.active(state.search_tabs)
  state.sound_character=require('sound_character.service').sanitize(copy(character_slot and character_slot.sound_character))
  if model._sound_character then model._sound_character.config=state.sound_character end
  if state.sound_character.view=='map' or state.sound_character.show_columns
      or require('sound_character.features').active(state.sound_character) or state.sound_character.sort then
    require('sound_character.service').ensure(model,state)
  end
  -- Startup already chose the saved DB before building the index. Avoid a
  -- second synchronous parse on the first ready frame. All ordinary restores
  -- keep the original database-switch behavior.
  if not (options and options.skip_database_reload) then
    -- Database restore is optional: deleted/moved DBs fall back to last-used.
    if saved.database_mode == 'all' and #model.available_databases > 1 then
      if model.selection_mode~='all' then model:load_database('__ALL_DATABASES__') end
    elseif type(saved.database_filename) == 'string' then
      for _, db in ipairs(model.available_databases or {}) do
        if db.filename == saved.database_filename then
          if model.selected_database ~= db or model.selection_mode ~= 'single' then model:load_database(db) end
          break
        end
      end
    end
  end
  state.query_input = type(saved.query_input) == 'string' and saved.query_input or ''
  state.search_chips = {}
  for _, chip in ipairs(saved.search_chips or {}) do
    if type(chip) == 'table' and type(chip.text) == 'string' then
      state.search_chips[#state.search_chips + 1] = {text=chip.text, locked=chip.locked == true}
    end
  end
  state.filter_blocks = type(saved.filter_blocks)=="table" and copy(saved.filter_blocks) or nil
  state.default_filter_op = ({["and"]=true,["or"]=true,["not"]=true})[saved.default_filter_op] and saved.default_filter_op or "and"
  state.search_session_active = saved.search_session_active == true
  state.lock_new_filters = saved.lock_new_filters == true
  state.folder_locked = saved.folder_locked == true
  state.metadata_locked = saved.metadata_locked == true
  state.facet_chip_locks = copy(saved.facet_chip_locks or {})
  model.folder_filter = type(saved.folder_filter) == 'string' and saved.folder_filter or nil
  if type(saved.metadata_filter) == 'table' then
    local filter = saved.metadata_filter
    if (filter.source == 'data' or filter.source == 'user') and type(filter.key) == 'string' and type(filter.value) == 'string' then
      model.metadata_filter = copy(filter)
    end
  end
  model.filters = type(saved.facet_filters) == 'table' and copy(saved.facet_filters) or {}
  state.last_folder_chip_key = tostring(model.folder_filter or '')
  local meta = model.metadata_filter
  state.last_metadata_chip_key = meta and tostring(meta.source)..'|'..tostring(meta.key)..'|'..tostring(meta.value) or ''
  state.visualizer_mode = ({hybrid=true,waveform=true,spectrogram=true})[saved.visualizer_mode] and saved.visualizer_mode or 'hybrid'
  state.visualizer_quality = 'detail'
  state.visualizer_vertical_zoom = tonumber(saved.visualizer_vertical_zoom) or 1
  state.saved_vertical_zoom = state.visualizer_vertical_zoom
  state.visualizer_channel_enabled = type(saved.visualizer_channel_enabled) == 'table' and copy(saved.visualizer_channel_enabled) or {}
  state.restored_visualizer_view = type(saved.visualizer_view) == 'table' and copy(saved.visualizer_view) or nil
  for _, key in ipairs({'left_width','right_width','bottom_height'}) do
    local value = tonumber(saved[key])
    if value and value >= 80 and value < 4000 then state[key] = value end
  end
  state.show_inspector = saved.inspector_visible ~= false
  if not (options and options.skip_geometry) then WindowSafety.restore(state,saved) end
  if tonumber(saved.inspector_editor_height) then
    state.inspector_editor_height = math.max(75, math.min(600, tonumber(saved.inspector_editor_height)))
  end
  state.layout_profiles.inspector_visible = state.show_inspector
  state.inspector_show_description = saved.inspector_show_description == true
  state.saved_preview_options = type(saved.preview) == 'table' and copy(saved.preview) or {}
  if #state.search_chips > 0 or model.folder_filter or model.metadata_filter or next(model.filters) then
    state.search_session_active = true
  end
  -- Preserve a fresh empty results list if nothing was selected/searched.
  local _, err = Chips.apply(state, model, false)
  if err then state.notice = err end
  if saved.selected_item_id then
    local function restore_selection()
      if model.result_contains and not model:result_contains(saved.selected_item_id) then return end
      local restored_item = model:select_item(saved.selected_item_id)
      state.suppress_initial_autoplay = restored_item ~= nil
    end
    if model.after_result_publish then model:after_result_publish(restore_selection) else restore_selection() end
  end
end
local function fingerprint(value)
  if type(value) == 'table' then
    local keys, out = {}, {}
    for k in pairs(value) do keys[#keys+1] = k end
    table.sort(keys, function(a,b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
      out[#out+1] = fingerprint(k) .. '=' .. fingerprint(value[k]) .. ';'
    end
    return '{'..table.concat(out)..'}'
  end
  return type(value) == 'string' and string.format('%q',value) or tostring(value)
end
function M.persist(state, model, force)
  local config = state.layout_profiles
  if type(config) ~= 'table' or type(state.save_layout_profiles) ~= 'function' then return end
  -- Previously, every GUI frame recursively copied/hashed the entire saved
  -- workspace before checking the 0.9s debounce. On slower machines this
  -- caused needless CPU pressure even when nothing changed. Throttle FIRST.
  local now
  if reaper and type(reaper.time_precise) == 'function' then now = reaper.time_precise() else now = os.clock() end
  if not force and state.session_last_write and now-state.session_last_write < 0.9 then return end
  local snapshot = M.snapshot(state, model)
  local signature = fingerprint(snapshot)
  if not force and signature == state.session_saved_signature then return end
  config.session = snapshot
  if state.save_layout_profiles() then
    state.session_saved_signature = signature
    state.session_last_write = now
  end
end
return M
