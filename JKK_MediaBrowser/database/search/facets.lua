-- @noindex
--[[
JKK Media Browser
Module: database/search/facets.lua
version: 1.0.0

Purpose
  Builds linked/cascading facet filters on top of database.search.indexer output.
  Default order: Library -> Category -> SubCategory -> Channels.

Public API
  local Facets = require("database.search.facets")
  local facet_index, err = Facets.build(index)
  local options = Facets.get_options(facet_index, filters, "category")
  local items = Facets.filter_items(facet_index, filters)
  local next_filters = Facets.set_filter(facet_index, filters, "library", "Anime Essentials")
  local clean_filters = Facets.reconcile_filters(facet_index, filters)

Default metadata resolution (first non-empty source wins per item):
  Library:     USER IXML:USER:LIBRARY -> USER ASWG:library -> DATA b
  Category:    USER IXML:USER:CATEGORY -> USER ASWG:category -> DATA g
  SubCategory: USER IXML:USER:SUBCATEGORY -> USER ASWG:subCategory
  Channels:    technical.channels -> DATA n

The fallbacks are based on the supplied 00.ReaperFileList. They are configurable.
This module only reads indexed in-memory records; it never opens or modifies WAVs,
ReaperFileList files, or reaper.ini.

Important behavior
  * Facet selections are single values (dropdown behavior), not multi-select.
  * A child facet's options are constrained by all selected parent facets.
  * Options for a facet ignore that facet's own selection and all descendants.
  * Changing a parent with set_filter clears all descendant selections by default.
  * `base_items` can be supplied to make facet options respond to current search
    results, selected DBs, or another externally filtered item collection.
]]

local MetadataGroups = require("database.metadata.metadata_groups")
local M = {}
M.VERSION = "1.0.0"

M.DEFAULT_ORDER = { "library", "category", "subcategory", "channels" }

M.DEFAULT_DEFINITIONS = {
  library = {
    label = "Library",
    sort = "text",
    -- Use the indexed RAM resolution when available; retain raw fallbacks
    -- for external/older index structures without precomputed values.
    sources = (function()
      local sources={{source="unified",key="library"}}
      for _,entry in ipairs(MetadataGroups.sources("library")) do sources[#sources+1]=entry end
      return sources
    end)(),
  },
  category = {
    label = "Category",
    sort = "text",
    -- Use the indexed RAM resolution when available; retain raw fallbacks
    -- for external/older index structures without precomputed values.
    sources = (function()
      local sources={{source="unified",key="category"}}
      for _,entry in ipairs(MetadataGroups.sources("category")) do sources[#sources+1]=entry end
      return sources
    end)(),
  },
  subcategory = {
    label = "SubCategory",
    sort = "text",
    -- Use the indexed RAM resolution when available; retain raw fallbacks
    -- for external/older index structures without precomputed values.
    sources = (function()
      local sources={{source="unified",key="subcategory"}}
      for _,entry in ipairs(MetadataGroups.sources("subcategory")) do sources[#sources+1]=entry end
      return sources
    end)(),
  },
  channels = {
    label = "Channels",
    sort = "number",
    suffix = " ch",
    sources = {
      { source = "technical", key = "channels" },
      { source = "data", key = "n" },
    },
  },
}

local function trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function normalize(value)
  local text = trim(value):gsub("\r", " "):gsub("\n", " "):gsub("\t", " ")
  text = text:gsub("%s+", " ")
  return string.lower(text)
end

local function shallow_copy(source)
  local target = {}
  for key, value in pairs(source or {}) do target[key] = value end
  return target
end

local function copy_definitions(overrides)
  local result = {}
  for name, definition in pairs(M.DEFAULT_DEFINITIONS) do
    result[name] = shallow_copy(definition)
    result[name].sources = {}
    for i, descriptor in ipairs(definition.sources or {}) do
      result[name].sources[i] = shallow_copy(descriptor)
    end
  end

  for name, definition in pairs(overrides or {}) do
    if type(definition) == "table" then
      result[name] = shallow_copy(definition)
      result[name].sources = {}
      for i, descriptor in ipairs(definition.sources or {}) do
        result[name].sources[i] = shallow_copy(descriptor)
      end
    end
  end
  return result
end

local function get_source_value(item, descriptor)
  if type(descriptor) ~= "table" or type(descriptor.key) ~= "string" then
    return nil
  end

  local source = descriptor.source
  local value
  if source == "unified" then
    value = item.unified and item.unified[descriptor.key]
  elseif source == "user" then
    value = item.user and item.user[descriptor.key]
  elseif source == "data" then
    value = item.data and item.data[descriptor.key]
  elseif source == "technical" then
    value = item.technical and item.technical[descriptor.key]
  elseif source == "item" then
    value = item[descriptor.key]
  end

  if value == nil then return nil end
  local text = trim(value)
  if text == "" then return nil end
  return text
end

local function resolve_value(item, definition)
  -- A precomputed Unified value is authoritative even when it is EMPTY.
  -- Falling through to a raw source here would silently defeat Fallback OFF.
  local first=(definition.sources or {})[1]
  if first and first.source=='unified' and type(item.unified)=='table' then
    return get_source_value(item,first)
  end
  for _, descriptor in ipairs(definition.sources or {}) do
    local value = get_source_value(item, descriptor)
    if value ~= nil then return value end
  end
  return nil
end

local function add_unique_id(bucket, id)
  if not bucket._seen then bucket._seen = {} end
  if not bucket._seen[id] then
    bucket._seen[id] = true
    bucket[#bucket + 1] = id
  end
end

local function validate_index(index)
  if type(index) ~= "table" or type(index.items) ~= "table" then
    return nil, "Facets.build expects an indexer result with an items array"
  end
  return true
end

local function validate_facet(facet_index, facet_name)
  if type(facet_index) ~= "table" or type(facet_index.order) ~= "table" then
    return nil, "Invalid facet index"
  end
  if not facet_index.definitions[facet_name] then
    return nil, "Unknown facet: " .. tostring(facet_name)
  end
  return true
end

local function item_matches_value(facet_index, item, facet_name, filter_value)
  if filter_value == nil or trim(filter_value) == "" then return true end
  local id = item and item.id
  local values = id and facet_index.item_values[id]
  local entry = values and values[facet_name]
  if not entry and item and item.project_virtual then
    local def=facet_index.definitions[facet_name]
    local value=def and resolve_value(item,def)
    return value~=nil and normalize(value)==normalize(filter_value)
  end
  return entry ~= nil and entry.normalized == normalize(filter_value)
end

local function build_base_set(base_items)
  if base_items == nil then return nil end
  local set = {}
  for _, item in ipairs(base_items) do
    if item and item.id ~= nil then set[item.id] = true end
  end
  return set
end

local function matches_database(item, options, database_index_set)
  if options.database_index ~= nil and item.database_index ~= options.database_index then
    return false
  end
  if database_index_set and not database_index_set[item.database_index] then
    return false
  end
  return true
end

local function get_smallest_candidate_ids(facet_index, filters, facet_names)
  local smallest = nil
  for _, name in ipairs(facet_names) do
    local value = filters and filters[name]
    if value ~= nil and trim(value) ~= "" then
      local normalized = normalize(value)
      local bucket = facet_index.value_to_ids[name]
      local ids = bucket and bucket[normalized] or nil
      if not ids then return {} end
      if not smallest or #ids < #smallest then smallest = ids end
    end
  end
  return smallest
end

local function collect_candidates(facet_index, filters, facet_names, options)
  options = options or {}
  local base_items = options.base_items
  local base_set = build_base_set(base_items)
  local database_index_set = nil
  if options.database_indices then
    database_index_set = {}
    for _, value in ipairs(options.database_indices) do
      database_index_set[value] = true
    end
  end
  local candidate_ids = get_smallest_candidate_ids(facet_index, filters, facet_names)

  local candidates = {}
  local function consider(item)
    if not item then return end
    if base_set and not base_set[item.id] then return end
    if not matches_database(item, options, database_index_set) then return end

    for _, name in ipairs(facet_names) do
      if not item_matches_value(facet_index, item, name, filters and filters[name]) then
        return
      end
    end
    candidates[#candidates + 1] = item
  end

  if base_items then
    -- Preserve the caller's order (e.g. current search-result order).
    for _, item in ipairs(base_items) do consider(item) end
  elseif candidate_ids then
    for _, id in ipairs(candidate_ids) do consider(facet_index.items_by_id[id]) end
  else
    for _, item in ipairs(facet_index.items) do consider(item) end
  end

  return candidates
end

function M.build(index, options)
  local valid, validation_error = validate_index(index)
  if not valid then return nil, validation_error end
  options = options or {}

  local definitions = copy_definitions(options.definitions)
  local order = {}
  for _, name in ipairs(options.order or M.DEFAULT_ORDER) do
    if definitions[name] then order[#order + 1] = name end
  end
  if #order == 0 then return nil, "At least one valid facet must be configured" end

  local facet_index = {
    version = M.VERSION,
    source_index = index,
    items = index.items,
    items_by_id = {},
    order = order,
    definitions = definitions,
    item_values = {},
    value_to_ids = {},
    stats = {
      item_count = #index.items,
      facet_count = #order,
      value_counts = {},
      item_value_counts = {},
    },
  }

  for _, facet_name in ipairs(order) do
    facet_index.value_to_ids[facet_name] = {}
    facet_index.stats.value_counts[facet_name] = 0
    facet_index.stats.item_value_counts[facet_name] = 0
  end

  -- Share equal facet values across records; Project virtual-item fallbacks below
  -- remain independent of this immutable, indexed per-file representation.
  local interned_values = {}
  for _, name in ipairs(order) do interned_values[name] = {} end

  for item_number, item in ipairs(index.items) do
    if options.on_checkpoint and item_number%128==0 then options.on_checkpoint(item_number,#index.items) end
    if item.id ~= nil then facet_index.items_by_id[item.id] = item end
    local per_item = {}
    facet_index.item_values[item.id] = per_item

    for _, facet_name in ipairs(order) do
      local definition = definitions[facet_name]
      local value = resolve_value(item, definition)
      if value ~= nil then
        local normalized = normalize(value)
        if normalized ~= "" then
          local by_display = interned_values[facet_name]
          local shared = by_display[value]
          if not shared then
            shared = { value = value, normalized = normalized }
            by_display[value] = shared
          end
          per_item[facet_name] = shared
          local bucket = facet_index.value_to_ids[facet_name][normalized]
          if not bucket then
            bucket = {}
            facet_index.value_to_ids[facet_name][normalized] = bucket
            facet_index.stats.value_counts[facet_name] = facet_index.stats.value_counts[facet_name] + 1
          end
          add_unique_id(bucket, item.id)
          facet_index.stats.item_value_counts[facet_name] = facet_index.stats.item_value_counts[facet_name] + 1
        end
      end
    end
  end

  for _, facet_name in ipairs(order) do
    for _, ids in pairs(facet_index.value_to_ids[facet_name]) do
      ids._seen = nil
    end
  end

  return facet_index
end

-- Returns distinct values for one dropdown, with item counts.
-- Only parent facets constrain the options list; this is what makes the
-- dropdowns linked without the current selection hiding alternative choices.
function M.get_options(facet_index, filters, facet_name, options)
  local valid, validation_error = validate_facet(facet_index, facet_name)
  if not valid then return nil, validation_error end
  options = options or {}

  local parent_names = {}
  for _, name in ipairs(facet_index.order) do
    if name == facet_name then break end
    parent_names[#parent_names + 1] = name
  end

  local candidates = collect_candidates(facet_index, filters or {}, parent_names, options)
  local definition = facet_index.definitions[facet_name]
  local by_value = {}

  for _, item in ipairs(candidates) do
    local entry = facet_index.item_values[item.id]
      and facet_index.item_values[item.id][facet_name]
    if not entry and item.project_virtual then
      local value=resolve_value(item,definition)
      if value then entry={value=value,normalized=normalize(value)} end
    end
    if entry then
      local option = by_value[entry.normalized]
      if not option then
        option = {
          facet = facet_name,
          value = entry.value,
          normalized_value = entry.normalized,
          label = entry.value .. tostring(definition.suffix or ""),
          count = 0,
          selected = filters and filters[facet_name] ~= nil
            and normalize(filters[facet_name]) == entry.normalized or false,
        }
        by_value[entry.normalized] = option
      end
      option.count = option.count + 1
    end
  end

  local result = {}
  for _, option in pairs(by_value) do result[#result + 1] = option end

  table.sort(result, function(a, b)
    if definition.sort == "number" then
      local na, nb = tonumber(a.value), tonumber(b.value)
      if na and nb and na ~= nb then return na < nb end
      if na and not nb then return true end
      if nb and not na then return false end
    end
    local an, bn = normalize(a.value), normalize(b.value)
    if an == bn then return a.value < b.value end
    return an < bn
  end)

  return result
end

-- Filters all indexed items. Every non-empty facet selection is ANDed.
-- options.base_items can preserve the order of an external search result list.
function M.filter_items(facet_index, filters, options)
  if type(facet_index) ~= "table" or type(facet_index.order) ~= "table" then
    return nil, "Invalid facet index"
  end
  options = options or {}
  local candidates = collect_candidates(facet_index, filters or {}, facet_index.order, options)
  return candidates, #candidates
end

-- Returns a new filter table. By default, changing a parent clears all
-- selections below it to prevent impossible/stale combinations.
function M.set_filter(facet_index, filters, facet_name, value, options)
  local valid, validation_error = validate_facet(facet_index, facet_name)
  if not valid then return nil, validation_error end
  options = options or {}

  local result = shallow_copy(filters)
  if value == nil or trim(value) == "" then
    result[facet_name] = nil
  else
    result[facet_name] = tostring(value)
  end

  if options.clear_descendants ~= false then
    local clear = false
    for _, name in ipairs(facet_index.order) do
      if name == facet_name then
        clear = true
      elseif clear then
        result[name] = nil
      end
    end
  end

  return result
end

-- Removes unavailable values from a filter state, cascading downward.
-- Useful after a search query or database source changes.
function M.reconcile_filters(facet_index, filters, options)
  if type(facet_index) ~= "table" or type(facet_index.order) ~= "table" then
    return nil, "Invalid facet index"
  end
  options = options or {}
  local result = shallow_copy(filters)

  for _, facet_name in ipairs(facet_index.order) do
    local current = result[facet_name]
    if current ~= nil and trim(current) ~= "" then
      local available, err = M.get_options(facet_index, result, facet_name, options)
      if not available then return nil, err end
      local found = false
      local normalized = normalize(current)
      for _, option in ipairs(available) do
        if option.normalized_value == normalized then
          found = true
          break
        end
      end
      if not found then
        result[facet_name] = nil
      end
    else
      result[facet_name] = nil
    end
  end

  return result
end

function M.get_item_value(facet_index, item, facet_name)
  local valid, validation_error = validate_facet(facet_index, facet_name)
  if not valid then return nil, validation_error end
  if type(item) ~= "table" or item.id == nil then return nil end
  local entry = facet_index.item_values[item.id]
  local value = entry and entry[facet_name]
  return value and value.value or nil
end

function M.get_summary(facet_index)
  if type(facet_index) ~= "table" then return nil end
  local summary = {}
  for _, facet_name in ipairs(facet_index.order or {}) do
    summary[#summary + 1] = {
      name = facet_name,
      label = facet_index.definitions[facet_name].label or facet_name,
      unique_values = facet_index.stats.value_counts[facet_name] or 0,
      items_with_value = facet_index.stats.item_value_counts[facet_name] or 0,
    }
  end
  return summary
end

M.normalize = normalize
return M
