-- @noindex
--[[
JKK Media Browser
Module: database/search/indexer.lua
version: 1.0.0

Builds in-memory lookup structures from one or more filelist_parser results.
The source parser records remain the authoritative metadata records; this
module adds derived search/index structures without changing their metadata.

Public API:
  local Indexer = require("database.search.indexer")
  local index, err = Indexer.build(parsed_db, options)
  local index, err = Indexer.build({ parsed_db_a, parsed_db_b }, options)
  local columns = Indexer.columns_from_discovery(discovery.custom_columns)

Options:
  search_columns = nil | { { source="user", key="IXML:USER:CATID" }, ... }
      nil: filename + every DATA/USER value (useful for initial setup/testing)
      {}: filename only
  index_data_keys = nil | { "a", "b", ... }  -- nil means all DATA keys
  index_user_keys = nil | { "IXML:USER:CATID", ... } -- nil means all USER keys
  build_value_maps = true|false (default true)
  compact_startup = true|false (default false): reuse parsed file records as index items
  omit_filename_buckets = true|false (default false): omit unused filename map
  lazy_path_buckets = true|false (default false): create path row arrays on first lookup
  case_insensitive_paths = true|false (default: true on Windows)

No original media files are opened.
]]

local M = {}
M.VERSION = "0.1.0"

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.normalize_text(value)
  local text = tostring(value or "")
  text = text:gsub("\r", " "):gsub("\n", " "):gsub("\t", " ")
  text = text:gsub("%s+", " ")
  text = trim(text)
  -- Lua's string.lower is ASCII case conversion. UTF-8 bytes outside ASCII
  -- are preserved unchanged, which is preferable to corrupting source text.
  return string.lower(text)
end

local function get_separator()
  if package and package.config then
    return package.config:sub(1, 1)
  end
  return "\\"
end

local function is_windows()
  return get_separator() == "\\"
end

function M.normalize_path(path, case_insensitive)
  local value = tostring(path or "")
  local is_unc = value:sub(1, 2) == "\\\\"
  value = value:gsub("/", "\\")
  value = value:gsub("\\+", "\\")
  if is_unc then value = "\\" .. value end
  if case_insensitive == nil then
    case_insensitive = is_windows()
  end
  if case_insensitive then
    value = string.lower(value)
  end
  return value
end

local function basename(path)
  return tostring(path or ""):match("([^/\\]+)$") or tostring(path or "")
end

local function dirname(path)
  if type(path) ~= "string" then return nil end
  local normalized = path:gsub("[/\\]+$", "")
  local parent = normalized:match("^(.*)[/\\][^/\\]+$")
  if parent == "" and path:match("^[/\\]") then
    return path:sub(1, 1)
  end
  return parent
end

local function listify(input)
  if type(input) ~= "table" then return nil, "build expects a parsed database or an array of parsed databases" end
  if type(input.items) == "table" then
    return { input }
  end
  local out = {}
  for i, db in ipairs(input) do
    if type(db) ~= "table" or type(db.items) ~= "table" then
      return nil, "database array entry " .. tostring(i) .. " has no items array"
    end
    out[#out + 1] = db
  end
  return out
end

local function make_set(values)
  if values == nil then return nil end
  local set = {}
  for _, value in ipairs(values) do
    if type(value) == "string" then set[value] = true end
  end
  return set
end

local function column_descriptor(column)
  if type(column) == "string" then
    local source, key = column:match("^(data):(.*)$")
    if source then return { source = source, key = key } end
    source, key = column:match("^(user):(.*)$")
    if source then return { source = source, key = key } end
    -- Unqualified keys refer to USER tags, the user-defined columns most
    -- commonly selected in the browser.
    return { source = "user", key = column }
  end
  if type(column) == "table" and type(column.key) == "string" then
    local source = column.source or "user"
    if source == "data" or source == "user" then
      return { source = source, key = column.key }
    end
  end
  return nil
end

local function make_search_column_set(columns)
  if columns == nil then return nil end
  local set = {}
  for _, value in ipairs(columns) do
    local descriptor = column_descriptor(value)
    if descriptor then
      set[descriptor.source .. "\0" .. descriptor.key] = true
    end
  end
  return set
end

local function add_to_map(map, key, value_key, display_value, item)
  if key == nil or key == "" or value_key == nil or value_key == "" then return end
  local field_map = map[key]
  if not field_map then
    field_map = {}
    map[key] = field_map
  end
  local bucket = field_map[value_key]
  if not bucket then
    bucket = { value = display_value, items = {} }
    field_map[value_key] = bucket
  end
  -- Entries for one key can occur more than once on the same item. A facet
  -- bucket should contain each item only once.
  if bucket._seen_item_ids == nil then bucket._seen_item_ids = {} end
  if not bucket._seen_item_ids[item.id] then
    bucket._seen_item_ids[item.id] = true
    bucket.items[#bucket.items + 1] = item
  end
end

local function ensure_directory_node(tree, path, case_insensitive)
  local key = M.normalize_path(path, case_insensitive)
  local existing = tree.by_path[key]
  if existing then return existing end

  local parent_path = dirname(path)
  local parent = nil
  if parent_path and parent_path ~= path then
    parent = ensure_directory_node(tree, parent_path, case_insensitive)
  end

  local node = {
    name = basename(path),
    path = path,
    normalized_path = key,
    parent = parent,
    parent_path = parent_path,
    children = {},
    child_by_path = {},
    items = {},
    file_count = 0,
  }
  tree.by_path[key] = node

  if parent then
    if not parent.child_by_path[key] then
      parent.child_by_path[key] = node
      parent.children[#parent.children + 1] = node
    end
  else
    tree.roots[#tree.roots + 1] = node
  end

  return node
end

local function append_search_value(values, value)
  if value == nil then return end
  local normalized = M.normalize_text(value)
  if normalized ~= "" then values[#values + 1] = normalized end
end

local function collect_item_values(item, source, add_value)
  local entries_key = source .. "_entries"
  local value_map = item[source] or {}
  local entries = item[entries_key]

  if type(entries) == "table" and #entries > 0 then
    if type(entries[1]) == "string" then
      -- Packed metadata pairs (key, value, ...), from the browser's
      -- low-allocation DB reader. Full parser entries remain supported.
      for i = 1, #entries, 2 do
        add_value(entries[i], entries[i + 1])
      end
    else
      for _, entry in ipairs(entries) do
        local key = source == "data" and entry.key or entry.tag
        if key ~= nil then add_value(key, entry.value) end
      end
    end
  else
    for key, value in pairs(value_map) do add_value(key, value) end
  end
end

function M.columns_from_discovery(custom_columns)
  local columns = {}
  for _, column in ipairs(custom_columns or {}) do
    if column.key and column.key ~= "" then
      columns[#columns + 1] = {
        source = "user",
        key = column.key,
        label = column.description or column.key,
        flags = column.flags,
        ini_index = column.index,
      }
    end
  end
  return columns
end

local MetadataGroups = require('database.metadata.metadata_groups')

function M.build(input, options)
  options = options or {}
  local databases, list_error = listify(input)
  if not databases then return nil, list_error end

  local case_insensitive_paths = options.case_insensitive_paths
  if case_insensitive_paths == nil then case_insensitive_paths = is_windows() end

  local search_column_set = make_search_column_set(options.search_columns)
  local index_data_set = make_set(options.index_data_keys)
  local index_user_set = make_set(options.index_user_keys)
  local build_value_maps = options.build_value_maps ~= false
  local compact_startup = options.compact_startup == true
  local omit_filename_buckets = options.omit_filename_buckets == true
  local lazy_path_buckets = options.lazy_path_buckets == true

  local index = {
    version = M.VERSION,
    items = {},
    databases = databases,
    path_to_item = {},       -- first item for a path (compatibility/convenience)
    path_to_items = {},      -- all items for a path, preserving duplicates
    _duplicate_paths = lazy_path_buckets and {} or nil,
    filename_to_items = {},
    data_value_map = {},
    user_value_map = {},
    directory_tree = { roots = {}, by_path = {} },
    search_columns = options.search_columns,
    -- Build the rarely-used generic per-value lookup only on demand. Facet
    -- lookups are separate and already available at startup.
    _lazy_value_maps = not build_value_maps,
    stats = {
      database_count = #databases,
      item_count = 0,
      unique_path_count = 0,
      duplicate_path_count = 0,
      unique_filename_count = 0,
      data_value_entries = 0,
      user_value_entries = 0,
      directory_count = 0,
      search_blob_bytes = 0,
    },
  }

  local seen_paths, seen_filenames = {}, {}

  for db_index, db in ipairs(databases) do
    for item_number, source_item in ipairs(db.items) do
      if options.on_checkpoint and item_number%128==0 then
        options.on_checkpoint(item_number,index.stats.item_count)
      end
      -- Use a shallow wrapper: parser results remain untouched and can be
      -- indexed more than once with different search-column configurations.
      local item
      if compact_startup then
        -- Browser owns the parsed records for the life of this index. Reuse
        -- them directly instead of keeping an almost-identical wrapper for
        -- every file. Standalone Indexer.build still preserves its old copy
        -- semantics unless explicitly opted in.
        item = source_item
      else
        item = {}
        for key, value in pairs(source_item) do item[key] = value end
      end
      local id = #index.items + 1
      item.id = id
      item.database_index = db_index
      item.record = source_item
      -- Resolve logical metadata once during index construction. Search
      -- Results and Inspector share these cached values without disk I/O.
      item.unified = MetadataGroups.precompute(item)
      index.items[id] = item
      index.stats.item_count = index.stats.item_count + 1

      local path_key = M.normalize_path(item.path, case_insensitive_paths)
      if lazy_path_buckets then
        local first = index.path_to_item[path_key]
        if not first then
          index.path_to_item[path_key] = item
          index.stats.unique_path_count = index.stats.unique_path_count + 1
        else
          index.stats.duplicate_path_count = index.stats.duplicate_path_count + 1
          local duplicate = index._duplicate_paths[path_key]
          if not duplicate then
            duplicate = {first}
            index._duplicate_paths[path_key] = duplicate
          end
          duplicate[#duplicate + 1] = item
        end
      else
        local path_bucket = index.path_to_items[path_key]
        if not path_bucket then
          path_bucket = {}
          index.path_to_items[path_key] = path_bucket
          index.path_to_item[path_key] = item
          index.stats.unique_path_count = index.stats.unique_path_count + 1
        else
          index.stats.duplicate_path_count = index.stats.duplicate_path_count + 1
        end
        path_bucket[#path_bucket + 1] = item
      end
      seen_paths[path_key] = true

      local file_key = M.normalize_text(item.filename or basename(item.path))
      if not seen_filenames[file_key] then
        index.stats.unique_filename_count = index.stats.unique_filename_count + 1
        seen_filenames[file_key] = true
      end
      if not omit_filename_buckets then
        local file_bucket = index.filename_to_items[file_key]
        if not file_bucket then
          file_bucket = {}
          index.filename_to_items[file_key] = file_bucket
        end
        file_bucket[#file_bucket + 1] = item
      end

      local search_values = {}
      append_search_value(search_values, item.filename or basename(item.path))

      local function process_field(source, key, value)
        local searchable = search_column_set == nil
          or search_column_set[source .. "\0" .. tostring(key)]
        if not searchable and not build_value_maps then return end
        local value_text = tostring(value or "")
        if searchable then append_search_value(search_values, value_text) end

        if build_value_maps then
          local allow_key_set = source == "data" and index_data_set or index_user_set
          if allow_key_set == nil or allow_key_set[key] then
            local normalized_value = M.normalize_text(value_text)
            if normalized_value ~= "" then
              local target_map = source == "data" and index.data_value_map or index.user_value_map
              add_to_map(target_map, key, normalized_value, value_text, item)
              if source == "data" then
                index.stats.data_value_entries = index.stats.data_value_entries + 1
              else
                index.stats.user_value_entries = index.stats.user_value_entries + 1
              end
            end
          end
        end
      end

      collect_item_values(item, "data", function(key, value)
        process_field("data", key, value)
      end)
      collect_item_values(item, "user", function(key, value)
        process_field("user", key, value)
      end)

      item.search_values = search_values
      item.search_blob = table.concat(search_values, " ")
      index.stats.search_blob_bytes = index.stats.search_blob_bytes + #item.search_blob

      local directory = dirname(item.path)
      if directory and directory ~= "" then
        local node = ensure_directory_node(index.directory_tree, directory, case_insensitive_paths)
        node.items[#node.items + 1] = item
        node.file_count = node.file_count + 1
      end
    end
  end

  -- These sets only prevent duplicate insertion DURING construction. Retaining
  -- them doubles the item-id footprint for metadata value maps at large scale.
  for _,field_map in pairs(index.data_value_map) do
    for _,bucket in pairs(field_map) do bucket._seen_item_ids=nil end
  end
  for _,field_map in pairs(index.user_value_map) do
    for _,bucket in pairs(field_map) do bucket._seen_item_ids=nil end
  end

  for _, node in pairs(index.directory_tree.by_path) do
    table.sort(node.children, function(a, b)
      return M.normalize_text(a.name) < M.normalize_text(b.name)
    end)
  end

  for _ in pairs(index.directory_tree.by_path) do
    index.stats.directory_count = index.stats.directory_count + 1
  end

  if lazy_path_buckets then M.restore_lazy_lookups(index) end
  return index
end

-- The public index.path_to_items[key] lookup remains an array (including
-- duplicate paths), but singleton arrays are allocated only when a caller
-- actually asks for that path. This also survives graph-cache restoration:
-- metatables themselves are never serialized or executed from disk.
function M.restore_lazy_lookups(index)
  if type(index)~='table' or type(index._duplicate_paths)~='table' then return index end
  local lookup=index.path_to_items
  if type(lookup)~='table' then lookup={};index.path_to_items=lookup end
  setmetatable(lookup,{__index=function(t,key)
    local duplicate=index._duplicate_paths[key]
    local first=index.path_to_item and index.path_to_item[key]
    if not duplicate and not first then return nil end
    local rows=duplicate or {first}
    rawset(t,key,rows)
    return rows
  end})
  return index
end

function M.get_value_items(index, source, key, value)
  if type(index) ~= "table" then return {} end
  local root = source == "data" and index.data_value_map
    or source == "user" and index.user_value_map
  if not root then return {} end
  local field_map = root[key]
  if not field_map and index._lazy_value_maps then
    -- Preserve the public Indexer.get_value_items API without paying for an
    -- all-fields/all-values index on every browser launch. Repeated values
    -- within one record must not duplicate that record in the result.
    field_map = {}
    root[key] = field_map
    for _, item in ipairs(index.items or {}) do
      collect_item_values(item, source, function(entry_key, entry_value)
        if entry_key ~= key then return end
        local normalized = M.normalize_text(entry_value)
        if normalized == "" then return end
        local bucket = field_map[normalized]
        if not bucket then
          bucket = {value=tostring(entry_value),items={}}
          field_map[normalized] = bucket
        end
        local items = bucket.items
        if items[#items] ~= item then items[#items + 1] = item end
      end)
    end
  end
  local bucket = field_map and field_map[M.normalize_text(value)]
  return bucket and bucket.items or {}
end

return M
