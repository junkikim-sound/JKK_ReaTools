-- @noindex
--[[
JKK Media Browser
Module: database/metadata/column_config.lua
version: 1.0.0

Owns the browser's persistent column schema. This file is deliberately kept
separate from REAPER's own reaper.ini: browser visibility, order, width and
search inclusion are local preferences, while USER tags registered with
REAPER are synchronized through database.reaper_ini_writer.
]]

local BackupStore = require("storage.backup_store")
local MetadataGroups = require("database.metadata.metadata_groups")
local M = {}
M.VERSION = "1.0.0"
M.CONFIG_VERSION = 6

local BUILTIN_COLUMNS = {
  { id = "filename", source = "builtin", key = "filename", label = "Filename", width = 300, visible = true, searchable = true, locked = true },
  { id = "waveform", source = "builtin", key = "waveform", label = "Waveform", width = 160, visible = true, searchable = false },
  { id = "category", source = "builtin", key = "category", label = "Category", width = 120, visible = true, searchable = true,
    aliases = MetadataGroups.sources("category") },
  { id = "subcategory", source = "builtin", key = "subcategory", label = "SubCategory", width = 125, visible = true, searchable = true,
    aliases = MetadataGroups.sources("subcategory") },
  { id = "description", source = "builtin", key = "description", label = "Description", width = 260, visible = true, searchable = true,
    aliases = MetadataGroups.sources("description") },
  { id = "duration", source = "builtin", key = "duration", label = "Length", width = 85, visible = true, searchable = false,
    aliases = { { source = "data", key = "r" }, { source = "data", key = "l" } } },
  { id = "sample_rate", source = "builtin", key = "sample_rate", label = "Sample Rate", width = 90, visible = true, searchable = false,
    aliases = { { source = "data", key = "s" } } },
  { id = "channels", source = "builtin", key = "channels", label = "Ch", width = 45, visible = true, searchable = false,
    aliases = { { source = "data", key = "n" } } },
  { id = "bit_depth", source = "builtin", key = "bit_depth", label = "Bit", width = 50, visible = true, searchable = false,
    aliases = { { source = "data", key = "i" } } },
}

local USER_TAG_PRESETS = {
  { key = "IXML:USER:CATID", label = "CatID", description = "UCS category abbreviation" },
  { key = "IXML:USER:CATEGORY", label = "Category", description = "Main category" },
  { key = "IXML:USER:SUBCATEGORY", label = "SubCategory", description = "Subcategory" },
  { key = "IXML:USER:CATEGORYFULL", label = "Category Full", description = "Combined category path" },
  { key = "IXML:USER:FXNAME", label = "FX Name", description = "Sound effect name" },
  { key = "IXML:USER:DESCRIPTION", label = "Description", description = "Detailed sound description" },
  { key = "IXML:USER:LIBRARY", label = "Library", description = "Library or collection name" },
  { key = "IXML:USER:VENDORCATEGORY", label = "Vendor Category", description = "Vendor-defined category" },
  { key = "IXML:USER:MANUFACTURER", label = "Manufacturer", description = "Manufacturer or creator" },
  { key = "IXML:USER:ARTIST", label = "Artist", description = "Artist or performer" },
  { key = "IXML:USER:NOTES", label = "Notes", description = "Copyright and other notes" },
  { key = "IXML:USER:TRACKTITLE", label = "Track Title", description = "Track title" },
  { key = "IXML:USER:KEYWORDS", label = "Keywords", description = "Search keywords" },
  { key = "IXML:USER:RELEASEDATE", label = "Release Date", description = "Release date" },
  { key = "IXML:USER:TRACKYEAR", label = "Track Year", description = "Recording or production year" },
  { key = "IXML:USER:EMBEDDER", label = "Embedder", description = "Metadata embedding tool" },
  { key = "IXML:USER:PUBLISHER", label = "Publisher", description = "Publisher or website" },
  { key = "IXML:USER:SOURCE", label = "Source", description = "Source or origin" },
  { key = "IXML:USER:URL", label = "URL", description = "Related URL" },
  { key = "IXML:USER:VOLUME", label = "Volume", description = "Volume information" },
  { key = "IXML:USER:TRACK", label = "Track", description = "Track number" },
  { key = "IXML:USER:RATING", label = "Rating", description = "Rating or score" },
}

local BUILTIN_ALIAS = {}
for _, column in ipairs(BUILTIN_COLUMNS) do
  for _, alias in ipairs(column.aliases or {}) do
    BUILTIN_ALIAS[alias.source .. "\0" .. alias.key:lower()] = column.id
  end
end

local function trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function copy_column(column)
  local out = {}
  for key, value in pairs(column or {}) do
    if (key == "aliases" or key == "ini_columns") and type(value) == "table" then
      out[key] = {}
      for i, entry in ipairs(value) do
        local copied = {}
        for field, field_value in pairs(entry) do
          if type(field_value) ~= "table" then copied[field] = field_value end
        end
        out[key][i] = copied
      end
    elseif type(value) ~= "table" then
      out[key] = value
    end
  end
  return out
end

local function find_column(config, id)
  for _, column in ipairs(config.columns or {}) do
    if column.id == id then return column end
  end
end

local function find_metadata_column(config, source, key)
  source = tostring(source or ""):lower()
  key = tostring(key or "")
  for _, column in ipairs(config.columns or {}) do
    if tostring(column.source or ""):lower() == source
      and tostring(column.key or ""):lower() == key:lower() then
      return column, false
    end
  end
  local alias_owner = BUILTIN_ALIAS[source .. "\0" .. key:lower()]
  if alias_owner then return find_column(config, alias_owner), true end
  return nil, false
end

local function sort_columns(config)
  table.sort(config.columns, function(a, b)
    local ao = tonumber(a.order) or 999999
    local bo = tonumber(b.order) or 999999
    if ao == bo then return tostring(a.id) < tostring(b.id) end
    return ao < bo
  end)
  for i, column in ipairs(config.columns) do column.order = i end
end

local function make_default(discovered_columns)
  local config = { version = M.CONFIG_VERSION, layout_generation = 0, table_settings_id = "media_results_persistent", columns = {}, removed_columns = {}, unified=MetadataGroups.default_config() }
  for i, definition in ipairs(BUILTIN_COLUMNS) do
    local column = copy_column(definition)
    column.order = i
    config.columns[#config.columns + 1] = column
  end
  M.merge_discovered(config, discovered_columns)
  return config
end

local function validate_loaded_column(column,unified_config)
  if type(column) ~= "table" then return nil end
  local id = trim(column.id)
  local source = trim(column.source)
  local key = trim(column.key)
  local label = trim(column.label)
  if id == '' or (source ~= 'builtin' and source ~= 'user' and source ~= 'data' and source ~= 'unified') then return nil end
  if key == "" or label == "" then return nil end
  local out = {
    id = id,
    source = source,
    key = key,
    label = label,
    width = math.max(36, math.min(1200, tonumber(column.width) or 130)),
    visible = column.visible ~= false,
    searchable = column.searchable == true,
    order = tonumber(column.order) or 999999,
    locked = column.locked == true,
    ini_index = tonumber(column.ini_index),
    ini_flags = tonumber(column.ini_flags),
    pending_ini = column.pending_ini == true,
    text_style = (column.text_style == 'default' or column.text_style == 'accent' or column.text_style == 'custom') and column.text_style or nil,
    text_color = tonumber(column.text_color),
  }
  if source == "builtin" then
    local base
    for _, candidate in ipairs(BUILTIN_COLUMNS) do
      if candidate.id == id then base = candidate break end
    end
    if not base then return nil end
    out.aliases = copy_column(base).aliases
    out.locked = base.locked == true
  elseif source == 'unified' then
    if id~='unified:'..key or type(unified_config)~='table' or
       type(unified_config[key])~='table' or unified_config[key].user_created~=true then
      return nil
    end
  elseif source == "user" or source == "data" then
    if id ~= source .. ":" .. key then return nil end
  end
  return out
end

local function merge_loaded_with_defaults(loaded, discovered_columns)
  local config = make_default(nil)
  config.layout_generation = math.max(0, math.floor(tonumber(type(loaded) == "table" and loaded.layout_generation) or 0))
  -- Preserve the v2.5 table settings namespace during migration. ReaImGui's
  -- native table state is keyed by context label + table ID; changing either
  -- would discard the user's existing widths and order.
  local saved_table_id = type(loaded) == "table" and trim(loaded.table_settings_id) or ""
  config.table_settings_id = saved_table_id ~= "" and saved_table_id
    or ("media_results_layout_" .. tostring(config.layout_generation))
  local old_unified=type(loaded)=='table' and loaded.unified or nil
  if type(old_unified)=='table' then
    for group,entry in pairs(config.unified) do
      local saved=old_unified[group]
      if type(saved)=='table' then
        entry.enabled=saved.enabled~=false
        local valid,seen={},{}
        if type(saved.sources)=='table' then
          for _,candidate in ipairs(saved.sources) do
            if type(candidate)=='table' then
              local source=type(candidate.source)=='string' and candidate.source:lower() or ''
              local key=trim(candidate.key)
              local token=source..'\0'..key:lower()
              if (source=='user' or source=='data') and key~='' and
                 not key:find('[\r\n=]') and not seen[token] then
                valid[#valid+1]={source=source,key=key}
                seen[token]=true
              end
            end
          end
        end
        -- FIX6/10 preferences listed only the built-in candidates. Migrate
        -- legacy configs by appending any newly shipped defaults once; FIX11+
        -- saved preferences are authoritative, including manual removals.
        if (tonumber(loaded.version) or 0)<5 then
          for _,source in ipairs(entry.sources) do
            local token=source.source..'\0'..source.key:lower()
            if not seen[token] then
              valid[#valid+1]={source=source.source,key=source.key}
              seen[token]=true
            end
          end
        end
        if type(saved.sources)=='table' then entry.sources=valid end
      end
    end
  end
  -- Restore user-created groups BEFORE loading their virtual columns. Names,
  -- IDs and source order are preferences, never WAV/MediaDB metadata.
  if type(old_unified)=='table' then
    local count=0
    for id,entry in pairs(old_unified) do
      if type(id)=='string' and id:match('^user_%d+$') and
          type(entry)=='table' and entry.user_created==true and
          type(entry.label)=='string' then
        count=count+1
        local label=trim(entry.label)
        if count<=100 and label~='' and #label<=80 and not label:find('[\r\n]') then
          local valid,seen={},{}
          for _,candidate in ipairs(type(entry.sources)=='table' and entry.sources or {}) do
            if type(candidate)=='table' then
              local source=type(candidate.source)=='string' and candidate.source:lower() or ''
              local key=trim(candidate.key)
              local token=source..'\0'..key:lower()
              if (source=='user' or source=='data') and key~='' and
                not key:find('[\r\n=]') and (source~='data' or key:match('^%a$')) and
                not seen[token] then
                valid[#valid+1]={source=source,key=key}
                seen[token]=true
              end
            end
          end
          config.unified[id]={user_created=true,label=label,
            enabled=entry.enabled~=false,sources=valid,order=tonumber(entry.order) or count}
        end
      end
    end
  end
  local removed = type(loaded) == "table" and loaded.removed_columns or nil
  if type(removed) == "table" then
    for key, value in pairs(removed) do
      local removed_id
      if type(key) == "number" and type(value) == "string" then
        removed_id = value
      elseif type(key) == "string" and value == true then
        removed_id = key
      end
      if removed_id then
        local source, metadata_key = removed_id:match("^([^:]+):(.*)$")
        if source and metadata_key then removed_id = source:lower() .. ":" .. metadata_key:lower() end
        config.removed_columns[removed_id] = true
      end
    end
  end
  local by_id = {}
  for _, column in ipairs(config.columns) do by_id[column.id] = column end

  local valid_loaded = {}
  for _, raw in ipairs(type(loaded) == "table" and loaded.columns or {}) do
    local column = validate_loaded_column(raw,config.unified)
    if column and not by_id[column.id] then
      valid_loaded[#valid_loaded + 1] = column
      by_id[column.id] = column
    elseif column and by_id[column.id] and column.source == "builtin" then
      local target = by_id[column.id]
      target.label = column.label
      target.width = column.width
      target.visible = column.visible
      target.searchable = column.searchable
      target.order = column.order
      target.text_style = column.text_style
      target.text_color = column.text_color
    end
  end

  -- Keep user-defined order from the persisted file, then append newly
  -- discovered tags. Built-in columns always remain present.
  for _, column in ipairs(valid_loaded) do config.columns[#config.columns + 1] = column end
  sort_columns(config)
  M.merge_discovered(config, discovered_columns)
  return config
end

local function serialize_string(value)
  return string.format("%q", tostring(value or ""))
end

local function serialize_config(config)
  local out = {
    "-- JKK Media Browser column preferences. Generated by Column Manager.",
    "-- Safe to edit while REAPER is closed; do not remove the required Filename column.",
    "return {",
    "  version = " .. tostring(M.CONFIG_VERSION) .. ",",
    "  layout_generation = " .. tostring(math.max(0, math.floor(tonumber(config.layout_generation) or 0))) .. ",",
    "  table_settings_id = " .. serialize_string(config.table_settings_id or "media_results_persistent") .. ",",
  }
  -- Unified source order lives in columns_config.lua, never in the WAV or DB.
  out[#out+1]='  unified = {'
  for _,group in ipairs(MetadataGroups.groups(config)) do
    local entry=(config.unified or {})[group] or {}
    local extras=''
    if entry.user_created then
      extras='user_created = true, label = '..serialize_string(entry.label)..
        ', order = '..tostring(math.floor(tonumber(entry.order) or 999999))..', '
    end
    out[#out+1]='    ['..serialize_string(group)..'] = { '..extras..'enabled = '..tostring(entry.enabled~=false)..', sources = {'
    for _,source in ipairs(entry.sources or MetadataGroups.default_sources(group)) do
      out[#out+1]='      { source = '..serialize_string(source.source)..', key = '..serialize_string(source.key)..' },'
    end
    out[#out+1]='    } },'
  end
  out[#out+1]='  },'
  out[#out+1]='  columns = {'
  local sorted = {}
  for _, column in ipairs(config.columns or {}) do sorted[#sorted + 1] = column end
  table.sort(sorted, function(a, b) return (a.order or 999999) < (b.order or 999999) end)

  for _, c in ipairs(sorted) do
    out[#out + 1] = "    {"
    out[#out + 1] = "      id = " .. serialize_string(c.id) .. ","
    out[#out + 1] = "      source = " .. serialize_string(c.source) .. ","
    out[#out + 1] = "      key = " .. serialize_string(c.key) .. ","
    out[#out + 1] = "      label = " .. serialize_string(c.label) .. ","
    out[#out + 1] = "      width = " .. tostring(math.floor(tonumber(c.width) or 130)) .. ","
    out[#out + 1] = "      visible = " .. tostring(c.visible ~= false) .. ","
    out[#out + 1] = "      searchable = " .. tostring(c.searchable == true) .. ","
    out[#out + 1] = "      order = " .. tostring(math.floor(tonumber(c.order) or 999999)) .. ","
    out[#out + 1] = "      locked = " .. tostring(c.locked == true) .. ","
    if c.text_style then out[#out + 1] = "      text_style = " .. serialize_string(c.text_style) .. "," end
    if c.text_color then out[#out + 1] = "      text_color = " .. tostring(math.floor(tonumber(c.text_color) or 0)) .. "," end
    if c.ini_index ~= nil then out[#out + 1] = "      ini_index = " .. tostring(math.floor(c.ini_index)) .. "," end
    if c.ini_flags ~= nil then out[#out + 1] = "      ini_flags = " .. tostring(math.floor(c.ini_flags)) .. "," end
    if c.pending_ini == true then out[#out + 1] = "      pending_ini = true," end
    out[#out + 1] = "    },"
  end
  out[#out + 1] = "  },"
  out[#out + 1] = "  removed_columns = {"
  local removed_ids = {}
  for id, removed in pairs(config.removed_columns or {}) do
    if removed == true then removed_ids[#removed_ids + 1] = tostring(id) end
  end
  table.sort(removed_ids)
  for _, id in ipairs(removed_ids) do
    out[#out + 1] = "    " .. serialize_string(id) .. ","
  end
  out[#out + 1] = "  },"
  out[#out + 1] = "}"
  out[#out + 1] = ""
  return table.concat(out, "\n")
end

local function file_exists(path)
  local file = io.open(path, "rb")
  if file then file:close(); return true end
  return false
end

local function write_atomic(path, content)
  return BackupStore.write_atomic(path,content,BackupStore.RETAIN_COLUMNS)
end

function M.merge_discovered(config, discovered_columns)
  config = config or { version = M.CONFIG_VERSION, columns = {}, removed_columns = {} }
  config.columns = config.columns or {}
  config.removed_columns = config.removed_columns or {}
  config.layout_generation = math.max(0, math.floor(tonumber(config.layout_generation) or 0))
  config.table_settings_id = trim(config.table_settings_id)
  if config.table_settings_id == "" then
    config.table_settings_id = "media_results_layout_" .. tostring(config.layout_generation)
  end
  local next_order = #config.columns + 1

  for _, discovered in ipairs(discovered_columns or {}) do
    local key = trim(discovered.key)
    if key ~= "" then
      local id = "user:" .. key:lower()
      if config.removed_columns[id] then
        -- The user explicitly removed this tag from the browser. Keep its
        -- REAPER.ini registration intact but do not auto-import it again.
      else
      local existing, is_builtin_alias = find_metadata_column(config, "user", key)
      if existing then
        if is_builtin_alias then
          existing.ini_columns = existing.ini_columns or {}
          local found = false
          for _, old in ipairs(existing.ini_columns) do
            if old.key == key then found = true break end
          end
          if not found then
            existing.ini_columns[#existing.ini_columns + 1] = {
              key = key, description = discovered.description,
              index = discovered.index, flags = discovered.flags,
            }
          end
        else
          existing.ini_index = discovered.index
          existing.ini_flags = discovered.flags
          existing.ini_registered = true
          existing.pending_ini = nil
          if (existing.label == existing.key or existing.label == "") and discovered.description then
            existing.label = discovered.description
          end
        end
      else
        local column = {
          id = "user:" .. key,
          source = "user",
          key = key,
          label = trim(discovered.description) ~= "" and discovered.description or key,
          width = 130,
          visible = true,
          searchable = true,
          order = next_order,
          ini_index = discovered.index,
          ini_flags = discovered.flags,
          ini_registered = true,
        }
        config.columns[#config.columns + 1] = column
        next_order = next_order + 1
      end
      end
    end
  end

  sort_columns(config)
  return config
end

function M.load(path, discovered_columns)
  if not path or path == "" or not file_exists(path) then
    local config = make_default(discovered_columns)
    if path and path ~= "" then
      local saved, save_error = M.save(path, config)
      if not saved then return config, "Could not create columns_config.lua: " .. tostring(save_error) end
    end
    return config, nil
  end

  local chunk, load_error = loadfile(path)
  if not chunk then
    return make_default(discovered_columns), "Could not load columns_config.lua: " .. tostring(load_error)
  end
  local ok, loaded = pcall(chunk)
  if not ok or type(loaded) ~= "table" then
    return make_default(discovered_columns), "columns_config.lua did not return a valid table: " .. tostring(loaded)
  end

  local config = merge_loaded_with_defaults(loaded, discovered_columns)
  local saved, save_error = M.save(path, config)
  if not saved then return config, "Could not update columns_config.lua: " .. tostring(save_error) end
  return config
end

function M.save(path, config)
  if not path or path == "" then return nil, "No columns_config.lua path was supplied" end
  if type(config) ~= "table" or type(config.columns) ~= "table" then
    return nil, "Invalid column configuration"
  end
  sort_columns(config)
  return write_atomic(path, serialize_config(config))
end

function M.get_columns(config, visible_only)
  local result = {}
  for _, column in ipairs(config and config.columns or {}) do
    if not visible_only or column.visible ~= false then
      result[#result + 1] = copy_column(column)
    end
  end
  table.sort(result, function(a, b) return (a.order or 999999) < (b.order or 999999) end)
  return result
end

function M.search_columns(config)
  local result, seen = {}, {}
  local function add(source, key)
    local token = source .. "\0" .. key
    if not seen[token] then
      seen[token] = true
      result[#result + 1] = { source = source, key = key }
    end
  end

  for _, column in ipairs(config and config.columns or {}) do
    if column.searchable == true then
      if column.source == "builtin" then
        local group=(config.unified or {})[column.id]
        for _,alias in ipairs(group and group.sources or column.aliases or {}) do
          add(alias.source,alias.key)
          if group and group.enabled==false then break end
        end
      elseif column.source == 'unified' then
        local group=(config.unified or {})[column.key]
        for _,alias in ipairs(group and group.sources or {}) do
          add(alias.source,alias.key)
          if group.enabled==false then break end
        end
      elseif column.source == "user" or column.source == "data" then
        add(column.source, column.key)
      end
    end
  end
  return result
end

function M.find(config, id)
  local column = find_column(config, id)
  return column and copy_column(column) or nil
end

function M.find_metadata(config, source, key)
  local column, alias = find_metadata_column(config, source, key)
  return column and copy_column(column) or nil, alias
end

function M.add(config, source, key, label, width, searchable)
  source = trim(source):lower()
  key = trim(key)
  label = trim(label)
  if source ~= "user" and source ~= "data" then return nil, "Column source must be USER or DATA" end
  if key == "" then return nil, "Metadata tag/key is required" end
  if key:find("[\r\n=]") then return nil, "Metadata tag/key cannot contain a newline or '='" end
  if label == "" then label = key end

  local existing, alias = find_metadata_column(config, source, key)
  if existing and not alias then return nil, "A column for this metadata key already exists" end

  local id = source .. ":" .. key
  config.removed_columns = config.removed_columns or {}
  config.removed_columns[source .. ":" .. key:lower()] = nil -- Explicitly adding it again restores the column.
  local column = {
    id = id, source = source, key = key, label = label,
    width = math.max(36, math.min(1200, tonumber(width) or 130)),
    visible = true,
    searchable = searchable ~= false,
    order = #config.columns + 1,
  }
  config.columns[#config.columns + 1] = column
  sort_columns(config)
  return column
end

function M.update(config, id, changes)
  local column = find_column(config, id)
  if not column then return nil, "Unknown column: " .. tostring(id) end
  changes = changes or {}
  if changes.label ~= nil then
    local label = trim(changes.label)
    if label == "" then return nil, "Column label cannot be empty" end
    if column.source=='unified' then
      for _,other in ipairs(config.columns or {}) do
        if other.id~=id and other.label:lower()==label:lower() then
          return nil,'Another column already uses this display label'
        end
      end
    end
    column.label = label
    if column.source=='unified' and config.unified and config.unified[column.key] then
      config.unified[column.key].label=label
    end
  end
  if changes.width ~= nil then
    local width = tonumber(changes.width)
    if not width then return nil, "Column width must be numeric" end
    local normalized_width = math.max(36, math.min(1200, math.floor(width + 0.5)))
    column.width = normalized_width
  end
  if changes.visible ~= nil then
    if column.locked and changes.visible == false then return nil, "The Filename column must remain visible" end
    local normalized_visible = changes.visible == true
    column.visible = normalized_visible
  end
  if changes.searchable ~= nil then
    if column.id == "filename" then column.searchable = true
    else column.searchable = changes.searchable == true end
  end
  if changes.text_style ~= nil then
    if changes.text_style~='default' and changes.text_style~='accent' and changes.text_style~='custom' then
      return nil,'Unknown column text style'
    end
    column.text_style=changes.text_style
  end
  if changes.text_color ~= nil then
    local n=tonumber(changes.text_color)
    if not n then return nil,'Invalid column color' end
    column.text_color=math.floor(n) & 0xFFFFFFFF
  end
  return column
end

-- User group becomes a real virtual column. Do not reuse a raw metadata ID.
-- Group names may be changed later via Display Label in Column Manager.
function M.add_unified_group(config,label,source,key)
  label=trim(label)
  if label=='' or #label>80 or label:find('[\r\n]') then
    return nil,'Enter a group name (up to 80 characters, one line)'
  end
  local count=0
  for _,entry in pairs(config.unified or {}) do
    if entry.user_created then
      count=count+1
      if entry.label:lower()==label:lower() then return nil,'A Unified group with this name already exists' end
    end
  end
  if count>=100 then return nil,'Maximum number of user Unified groups reached' end
  for _,name in ipairs({'Category','SubCategory','Description','Library','Track Title','Artist','Date','Genre'}) do
    if label:lower()==name:lower() then return nil,'This name is reserved for a default Unified group' end
  end
  local number=1
  while config.unified['user_'..number] or
      find_column(config,'unified:user_'..number) do number=number+1 end
  local group='user_'..number
  local entry={user_created=true,label=label,enabled=true,sources={},order=count+1}
  config.unified[group]=entry
  if config.removed_columns then config.removed_columns['unified:'..group]=nil end
  if source or key then
    local ok,err=M.add_unified_source(config,group,source,key)
    if not ok then config.unified[group]=nil;return nil,err end
  end
  config.columns[#config.columns+1]={
    id='unified:'..group,source='unified',key=group,label=label,
    width=150,visible=true,searchable=true,order=#config.columns+1,
  }
  sort_columns(config)
  return group
end

function M.set_fallback(config,group,enabled)
  local entry=config.unified and config.unified[group]
  if not entry then return nil,'Unknown unified metadata field' end
  entry.enabled=enabled==true
  return true
end
-- Extend an existing Unified group with any real USER/DATA field. A source
-- may belong to multiple groups; its raw value is never overwritten by this.
function M.add_unified_source(config,group,source,key)
  local entry=config.unified and config.unified[group]
  if not entry then return nil,'Unknown Unified group' end
  source=trim(source):lower()
  key=trim(key)
  if source~='user' and source~='data' then return nil,'Source must be USER or DATA' end
  if key=='' or key:find('[\r\n=]') then return nil,'Invalid metadata key' end
  if source=='data' and not key:match('^%a$') then return nil,'DATA keys must be one letter' end
  for _,existing in ipairs(entry.sources or {}) do
    if existing.source==source and existing.key:lower()==key:lower() then
      return nil,'This source is already in '..group
    end
  end
  entry.sources[#entry.sources+1]={source=source,key=key}
  return true
end

function M.remove_unified_source(config,group,index)
  local entry=config.unified and config.unified[group]
  if not entry then return nil,'Unknown Unified group' end
  index=tonumber(index)
  if not index or index%1~=0 or index<1 or index>#entry.sources then
    return nil,'Invalid source index'
  end
  return table.remove(entry.sources,index)
end

function M.move_source(config,group,index,delta)
  local entry=config.unified and config.unified[group]
  if not entry then return nil,'Unknown unified metadata field' end
  index=tonumber(index)
  if not index or index<1 or index>#entry.sources then return nil,'Invalid priority index' end
  local target=math.max(1,math.min(#entry.sources,index+(delta<0 and -1 or 1)))
  if target~=index then
    entry.sources[index],entry.sources[target]=entry.sources[target],entry.sources[index]
  end
  return true
end

-- Reorder the configured source in one operation. Drag/drop can move across
-- several rows without writing columns_config.lua or rebuilding facets at each
-- intermediate position. Indices are validated before the list is changed.
function M.reorder_source(config,group,from_index,to_index)
  local entry=config.unified and config.unified[group]
  if not entry then return nil,'Unknown unified metadata field' end
  from_index=tonumber(from_index)
  to_index=tonumber(to_index)
  if not from_index or from_index%1~=0 or from_index<1 or from_index>#entry.sources or
     not to_index or to_index%1~=0 or to_index<1 or to_index>#entry.sources then
    return nil,'Invalid source drag/drop index'
  end
  if from_index==to_index then return true end
  local moved=table.remove(entry.sources,from_index)
  table.insert(entry.sources,to_index,moved)
  return true
end

function M.move(config, id, delta)
  local current_index, current_column
  for i, column in ipairs(config.columns or {}) do
    if column.id == id then current_index, current_column = i, column break end
  end
  if not current_index then return nil, "Unknown column: " .. tostring(id) end
  local target_index = math.max(1, math.min(#config.columns, current_index + (delta < 0 and -1 or 1)))
  if target_index == current_index then return true end
  local column = table.remove(config.columns, current_index)
  table.insert(config.columns, target_index, column)
  -- Assign the new order before any future sort. Sorting here by the old
  -- order values would undo the array move immediately.
  for i, entry in ipairs(config.columns) do entry.order = i end
  return true
end

function M.remove(config, id)
  for i, column in ipairs(config.columns or {}) do
    if column.id == id then
      if column.source == "builtin" then return nil, "Built-in columns cannot be removed; hide them instead" end
      local removed = table.remove(config.columns, i)
      if removed.source=='unified' then config.unified[removed.key]=nil end
      config.removed_columns = config.removed_columns or {}
      local removed_source, removed_key = removed.id:match("^([^:]+):(.*)$")
      local tombstone_id = removed_source and (removed_source:lower() .. ":" .. removed_key:lower()) or removed.id
      config.removed_columns[tombstone_id] = true
      sort_columns(config)
      return removed
    end
  end
  return nil, "Unknown column: " .. tostring(id)
end

-- Persist visibility changes made through the native ReaImGui table header
-- context menu. This deliberately does not increment layout_generation: the
-- native table settings (order/width/visibility) remain bound to the same ID.
function M.sync_visibility(config, visibility_by_id)
  if type(config) ~= "table" or type(visibility_by_id) ~= "table" then
    return false
  end
  local changed = false
  for _, column in ipairs(config.columns or {}) do
    local visible = visibility_by_id[column.id]
    if visible ~= nil then
      if column.locked then
        visible = true
      end
      if column.visible ~= (visible == true) then
        column.visible = visible == true
        changed = true
      end
    end
  end
  return changed
end

function M.is_builtin_alias(source, key)
  return BUILTIN_ALIAS[tostring(source or ""):lower() .. "\0" .. tostring(key or ""):lower()] ~= nil
end

function M.get_user_tag_presets()
  local presets = {}
  for i, preset in ipairs(USER_TAG_PRESETS) do
    presets[i] = { key = preset.key, label = preset.label, description = preset.description }
  end
  return presets
end

function M.new_default(discovered_columns)
  return make_default(discovered_columns)
end

return M
