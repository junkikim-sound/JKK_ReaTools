-- @noindex
-- Named result/inspector layouts, independent of MediaDB, WAV and REAPER.ini.
-- Results profiles persist column widths and order by column ID.
local M = {}
local function clean(s)
  return tostring(s or ""):gsub("[%c]", " "):sub(1, 60)
end
local function id_for(kind, num)
  return (kind == "results" and "media_results_profile_" or "jkk_inspector_profile_") .. tostring(num)
end
local function initial()
  return {
    version = 2,
    inspector_visible = true,
    left_visible = true,
    left_extend_top = false,
    left_extend_bottom = false,
    right_extend_top = false,
    right_extend_bottom = false,
    show_path_bar = true,
    show_unreal_project_folder = true,
    split_search_on_spaces = true,
    language = 'en', -- reserved for future long-tooltip translations
    close_after_send = false,
    auto_skip_leading_silence = true,
    restore_jkk_focus_on_return = false,
    auto_build_visualizer_peaks = true, -- preserve historical waveform behavior
    filename_typeahead = false,
    ucs_fill_from_filename = false, -- display empty UCS category from a filename CatID
    database_engine = 'auto', -- 'auto' (SQLite when the extension is installed) | 'sqlite' | 'filelist'; applies after restart
    sqlite_filelist_copy = false, -- SQLite engine: keep .ReaperFileList copies updated (false = Export on demand)
    bottom_collapsed = false, -- waveform / preview panel folded
    -- Navigation Layout (Side / Top / Auto). Side keeps the original layout.
    navigation_layout = 'side', -- 'auto' | 'side' | 'top' (Auto's shown layout is never stored)
    top_navigation_collapsed = false,
    top_navigation_expanded_height = 200,
    top_navigation_active_tab = 'folders',
    top_folder_column_default_width = 180,
    top_folder_column_widths = {},
    dock_id = 0, -- Floating (0), REAPER docker (-1..-16), or ImGui dockspace (>0).
    filter_defaults = { lock_new = false },
    preview_seek_seconds = 5,
    search_result_limit = 20000, -- nil means no limit (opt-in)
    midi_preview = {source='piano',custom_wav='',note_end_mode='release'},
    theme_mode = 'shared', -- follow JKK_Theme unless explicitly overridden
    settings_table_widths = {},
    reaper_multi_layout = 'selected_track',
    variation_visible = true,
    variation_silence_seconds = 0.5,
    variation_threshold_db = -60, -- default peak threshold; -91 represents -inf dBFS
    results = { active = 1, next_id = 2, slots = {
      { id = 1, name = "Default", table_id = "media_results_persistent", visible = {}, widths = {}, order = {} }
    } },
    inspector = { active = 1, next_id = 2, slots = {
      { id = 1, name = "Default", table_id = "jkk_inspector_profile_1", fields = {}, hidden = {}, widths = {}, order = {} }
    } },
    artwork = { inspector = true, waveform = false, size = "medium" },
    spectrogram_cache = {policy = {enabled=false,max_mib=1024}},
    -- Bottom preview color adjustment (hue shift / brightness) per view.
    viz_colors = require('ui.theme.viz_colors').defaults(),
    folder_aliases = {},
    folder_search_aliases = {}, -- @ Folder Finder shortcuts (path -> alias)
    favorites = {slots={},next_id=1,visible=true},
    left_section_order = {'favorites','collections','folders'},
    left_folder_height = 245,
    heard_files = {},
    session = {},
    typography = {results=0,folders=0,inspector=0,row_height=27,inspector_row_height=27},
  }
end
M.initial = initial
function M.valid_dock_id(value)
  local id = math.tointeger(tonumber(value) or math.huge)
  if id and id >= -16 and id <= 0x7fffffff then return id end
end

function M.active(config, kind)
  if not config or not config[kind] then return nil end
  local group = config[kind]
  for _, slot in ipairs(group.slots or {}) do
    if slot.id == group.active then return slot end
  end
  group.active = group.slots[1].id
  return group.slots[1]
end
function M.select(config, kind, id)
  local group = config and config[kind]
  for _, slot in ipairs(group and group.slots or {}) do
    if slot.id == id then group.active = id return slot end
  end
end
function M.add(config, kind, name)
  local group = config[kind]
  name = clean(name)
  if name == "" then return nil, "Enter a preset name" end
  for _, slot in ipairs(group.slots) do
    if slot.name:lower() == name:lower() then return nil, "Preset already exists" end
  end
  if #group.slots >= 20 then return nil, "Limit of 20 presets" end
  local id = group.next_id
  group.next_id = id + 1
  local slot = { id = id, name = name, table_id = id_for(kind, id), visible = {}, fields = {}, hidden = {}, widths = {}, order = {} }
  group.slots[#group.slots + 1] = slot
  group.active = id
  return slot
end
local function copy_table(value)
  if type(value) ~= "table" then return {} end
  local out = {}
  for k, v in pairs(value) do
    if type(v) == "table" then out[k] = copy_table(v) else out[k] = v end
  end
  return out
end
function M.add_clone(config, kind)
  local source = M.active(config, kind)
  local group = config[kind]
  local used = {}
  for _, slot in ipairs(group.slots) do used[slot.name:lower()] = true end
  local count = 2
  local name
  repeat
    name = string.format("Preset %02d", count)
    count = count + 1
  until not used[name:lower()]
  local slot, err = M.add(config, kind, name)
  if not slot then return nil, err end
  -- Give the new preset independent copies of its layout settings.
  for _, field in ipairs({ "visible", "fields", "hidden", "widths", "order" }) do
    slot[field] = copy_table(source and source[field] or {})
  end
  return slot
end
function M.rename(config, kind, name)
  name = clean(name)
  if name == "" then return nil, "Enter a preset name" end
  local slot = M.active(config, kind)
  if not slot then return nil, "Missing profile" end
  for _, other in ipairs(config[kind].slots) do
    if other ~= slot and other.name:lower() == name:lower() then return nil, "Preset name already exists" end
  end
  slot.name = name
  return slot
end
function M.delete(config, kind)
  local group = config[kind]
  if #group.slots <= 1 then return nil, "At least one preset must remain" end
  for i, slot in ipairs(group.slots) do
    if slot.id == group.active then
      table.remove(group.slots, i)
      group.active = group.slots[1].id
      return true
    end
  end
end
local function serialize(v, depth)
  depth = depth or 0
  if depth > 8 then return "nil" end
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) == "number" then return tostring(v) end
  if type(v) == "boolean" then return tostring(v) end
  if type(v) ~= "table" then return "nil" end
  local parts = { "{" }
  local keys = {}
  for key in pairs(v) do
    if type(key) == "string" or type(key) == "number" then keys[#keys + 1] = key end
  end
  table.sort(keys, function(a,b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do
    parts[#parts + 1] = "[" .. serialize(k, depth + 1) .. "]=" .. serialize(v[k], depth + 1) .. ","
  end
  parts[#parts + 1] = "}"
  return table.concat(parts)
end
function M.save(path, config)
  if not path then return true end
  local content="-- JKK Media Browser layout presets. Do not edit while REAPER is running.\nreturn "
    ..serialize(config).."\n"
  return require('storage.backup_store').write_atomic(path,content,2)
end
function M.load(path)
  if not path then return initial() end
  local f = io.open(path, "rb")
  if not f then return initial() end
  f:close()
  local chunk = loadfile(path)
  if not chunk then return initial() end
  local ok, data = pcall(chunk)
  if not ok or type(data) ~= "table" or type(data.results) ~= "table" or type(data.inspector) ~= "table" then
    return initial()
  end
  local defaults = initial()
  for _, kind in ipairs({ "results", "inspector" }) do
    local group = data[kind]
    if type(group.slots) ~= "table" or #group.slots == 0 then data[kind] = defaults[kind] end
    data[kind].next_id = math.max(2, tonumber(data[kind].next_id) or 2)
    local slot = M.active(data, kind)
    if slot and not slot.table_id then slot.table_id = id_for(kind, slot.id) end
  end
  if type(data.artwork) ~= "table" then data.artwork = defaults.artwork end
  if type(data.spectrogram_cache) ~= 'table' then data.spectrogram_cache = defaults.spectrogram_cache end
  data.viz_colors=require('ui.theme.viz_colors').normalize(data.viz_colors)
  -- Storage path is now fixed in storage.paths. Drop obsolete user choices
  -- without touching on-disk cache files or the remaining cache policy.
  data.spectrogram_cache.mode=nil
  data.spectrogram_cache.custom_dir=nil
  -- Phase 4: OFF by default for all existing users. Clamp untrusted settings.
  data.spectrogram_cache.policy=require('settings.cache_preferences').normalize(
    data.spectrogram_cache.policy)
  if type(data.session) ~= "table" then data.session = {} end
  data.preview_seek_seconds=math.max(0.5,math.min(120,tonumber(data.preview_seek_seconds) or 5))
  local allowed_limits={[5000]=true,[10000]=true,[15000]=true,[20000]=true,[25000]=true,[30000]=true}
  if data.search_result_limit~=false and not allowed_limits[tonumber(data.search_result_limit)] then
    data.search_result_limit=20000
  end
  if type(data.midi_preview)~='table' then data.midi_preview={source='piano',custom_wav='',note_end_mode='release'} end
  if not ({piano=true,sine_key=true,pluck_01=true,pluck_02=true,koto=true,custom=true})[data.midi_preview.source] then data.midi_preview.source='piano' end
  data.midi_preview.custom_wav=tostring(data.midi_preview.custom_wav or ''):sub(1,2048)
  data.midi_preview.note_end_mode=data.midi_preview.note_end_mode=='one_shot' and 'one_shot' or 'release'
  data.theme_mode=data.theme_mode=='local' and 'local' or 'shared'
  if type(data.settings_table_widths)~='table' then data.settings_table_widths={} end
  if type(data.typography) ~= 'table' then data.typography = defaults.typography end
  if type(data.folder_aliases) ~= "table" then data.folder_aliases = {} end
  if type(data.folder_search_aliases) ~= "table" then data.folder_search_aliases = {} end
  if type(data.favorites) ~= 'table' then data.favorites = defaults.favorites end
  if type(data.favorites.slots) ~= 'table' then data.favorites.slots={} end
  data.favorites.next_id=math.max(1,tonumber(data.favorites.next_id) or 1)
  if data.favorites.visible==nil then data.favorites.visible=true end
  if type(data.heard_files)~='table' then data.heard_files={} end
  -- Repair missing, outdated, or duplicate left-panel section order entries.
  require('settings.left_sections').ensure(data)
  data.left_folder_height=math.max(66,math.min(600,tonumber(data.left_folder_height) or 245))
  -- Migration from the older mutually exclusive artwork position selector.
  if type(data.artwork.inspector) ~= 'boolean' then
    data.artwork.inspector = data.artwork.position ~= 'waveform'
  end
  if type(data.artwork.waveform) ~= 'boolean' then
    data.artwork.waveform = data.artwork.position == 'waveform'
  end
  data.artwork.position = nil
  if type(data.filter_defaults) ~= "table" then data.filter_defaults = defaults.filter_defaults end
  if not ({selected_track=true,new_track=true,stack_new=true,stack_existing=true,
      regions_selected=true,regions_new=true})[data.reaper_multi_layout] then
    data.reaper_multi_layout='selected_track'
  end
  if type(data.variation_visible)~='boolean' then data.variation_visible=true end
  data.variation_silence_seconds=math.max(0.1,math.min(2.0,tonumber(data.variation_silence_seconds) or 0.5))
  data.variation_threshold_db=math.max(-91,math.min(-30,tonumber(data.variation_threshold_db) or -60))
  if type(data.inspector_visible) ~= 'boolean' then data.inspector_visible = true end
  if type(data.left_visible) ~= 'boolean' then data.left_visible = true end
  for _,key in ipairs({'left_extend_top','left_extend_bottom','right_extend_top','right_extend_bottom'}) do
    if type(data[key])~='boolean' then data[key]=false end
  end
  if type(data.show_path_bar) ~= 'boolean' then data.show_path_bar = true end
  if type(data.show_unreal_project_folder) ~= 'boolean' then data.show_unreal_project_folder = true end
  if type(data.split_search_on_spaces) ~= 'boolean' then data.split_search_on_spaces = true end
  if data.language ~= 'ko' then data.language = 'en' end
  if type(data.close_after_send) ~= 'boolean' then data.close_after_send = false end
  if type(data.auto_skip_leading_silence) ~= 'boolean' then data.auto_skip_leading_silence = true end
  if type(data.restore_jkk_focus_on_return) ~= 'boolean' then data.restore_jkk_focus_on_return = false end
  if type(data.auto_build_visualizer_peaks) ~= 'boolean' then data.auto_build_visualizer_peaks = true end
  if type(data.filename_typeahead) ~= 'boolean' then data.filename_typeahead = false end
  if type(data.ucs_fill_from_filename) ~= 'boolean' then data.ucs_fill_from_filename = false end
  if data.database_engine ~= 'sqlite' and data.database_engine ~= 'filelist' then data.database_engine = 'auto' end
  if type(data.sqlite_filelist_copy) ~= 'boolean' then data.sqlite_filelist_copy = false end
  if type(data.bottom_collapsed) ~= 'boolean' then data.bottom_collapsed = false end
  -- Navigation Layout keys: safe defaults for older files, invalid values reset.
  require('ui.navigation.nav_layout').normalize(data)
  data.dock_id = M.valid_dock_id(data.dock_id) or 0
  local last_dock = M.valid_dock_id(data.last_dock_id) or data.dock_id
  data.last_dock_id = last_dock ~= 0 and last_dock or nil
  for _, kind in ipairs({"results", "inspector"}) do
    for _, slot in ipairs(data[kind].slots) do
      slot.widths = type(slot.widths) == "table" and slot.widths or {}
      slot.order = type(slot.order) == "table" and slot.order or {}
    end
  end
  return data
end
function M.reorder_field(slot, key, delta)
  if not slot then return false end
  for i, field in ipairs(slot.fields or {}) do
    if field == key then
      local to = math.max(1, math.min(#slot.fields, i + delta))
      if to == i then return false end
      table.remove(slot.fields, i); table.insert(slot.fields, to, key)
      return true
    end
  end
  return false
end
function M.ensure_fields(slot, keys)
  if not slot then return false end
  slot.fields = slot.fields or {}
  slot.hidden = slot.hidden or {}
  local found, changed = {}, false
  for _, key in ipairs(slot.fields) do found[key] = true end
  for _, key in ipairs(keys or {}) do
    if not found[key] then slot.fields[#slot.fields+1] = key; found[key]=true; changed=true end
  end
  return changed
end

function M.move_field(slot, source_id, target_id)
  if not slot or source_id == target_id then return false end
  local source, target
  for i, key in ipairs(slot.fields or {}) do
    if key == source_id then source = i end
    if key == target_id then target = i end
  end
  if not source or not target then return false end
  local field = table.remove(slot.fields, source)
  if source < target then target = target - 1 end
  table.insert(slot.fields, target, field)
  return true
end
return M
