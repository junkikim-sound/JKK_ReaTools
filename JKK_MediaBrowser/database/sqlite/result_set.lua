-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/result_set.lua

Purpose
  One search result held by SQLite (temp table <name>(pos, member_id)).
  Rows are hydrated into the same item shape the Lua
  engine produces (parser compact record + indexer fields), only for the
  rows the UI asks for, with a small page cache.

  Sorting runs in SQL over the whole result with the rules of
  ui/panels/center/result_sort.lua:
    text      lower(cell value), stable (ties keep result order)
    numeric   Length / Sample Rate / Ch / Bit always; USER/DATA columns when
              every non-empty value is a number (Lua tonumber); empty last

Public API
  local ResultSet = require('database.sqlite.result_set')
  local rs = ResultSet.new(db, name, ids)        -- ids from Query.ids (result order)
  rs:count()                                     -> n
  rs:id_at(pos)                                  -> member id
  rs:index_of(id)                                -> pos | nil
  rs:item_at(pos)                                -> hydrated item (cached)
  rs:items(first, last)                          -> { item, ... }
  rs:get(id)                                     -> hydrated item for any member id (cached)
  rs:sort(column, descending)                    -> true | nil, err   (column = UI column table)
  rs:invalidate_items()                          -- drop hydrated rows (after metadata edits)
  ResultSet.hydrate(db, ids)                     -> { [id] = item }
]]

local Parser = require('database.catalog.filelist_parser')
local Codec = require('database.sqlite.filelist_codec')
local MetadataGroups = require('database.metadata.metadata_groups')

local M = {}
local RS = {}
RS.__index = RS

local PAGE = 64
local CACHE_PAGES = 48

local MEMBER_SQL = [[
SELECT lf.id, lf.library_id, coalesce(lf.path_override, f.path), lf.size, lf.size_raw, lf.unknown_raw,
       lf.mtime, lf.mtime_raw, lf.extra_raw, lf.sample_rate, lf.channels, lf.bit_depth, lf.duration,
       st.blob, lf.seq
FROM library_files lf JOIN files f ON f.id = lf.file_id
LEFT JOIN search_text st ON st.member_id = lf.id
WHERE lf.id IN (%s)]]
local META_SQL = [[
SELECT m.member_id, m.kind, k.key, m.value FROM metadata m JOIN meta_keys k ON k.id = m.key_id
WHERE m.member_id IN (%s) AND m.kind IN (1, 2) ORDER BY m.member_id, m.ordinal]]

local function placeholders(n)
  local t = {}
  for i = 1, n do t[i] = '?' end
  return table.concat(t, ',')
end

-- Builds items shaped like filelist_parser compact records after Indexer.build.
function M.hydrate(db, ids, library_order)
  local out = {}
  if #ids == 0 then return out end
  local rows, err = db:rows(MEMBER_SQL:format(placeholders(#ids)), ids)
  if not rows then return nil, err end
  for _, r in ipairs(rows) do
    local path = r[3]
    local extra = {}
    if r[9] and r[9] ~= '' then extra = Codec.tokenize(r[9]) or { r[9] } end
    out[r[1]] = {
      id = r[1], member_id = r[1], library_id = r[2], seq = r[15],
      database_index = library_order and library_order[r[2]] or 1,
      path = path, filename = Parser.basename(path), extension = Parser.extension(path),
      file_fields = { size_raw = r[5], size = r[4], unknown_raw = r[6], timestamp_raw = r[8], timestamp = r[7], extra_raw = extra },
      data = {}, user = {}, data_entries = {}, user_entries = {},
      technical = { sample_rate = r[10], channels = r[11], bit_depth = r[12], duration_seconds = r[13] },
      search_blob = r[14] or '',
    }
  end
  local meta, merr = db:rows(META_SQL:format(placeholders(#ids)), ids)
  if not meta then return nil, merr end
  for _, m in ipairs(meta) do
    local item = out[m[1]]
    if item then
      local map, entries, dup_field = item.data, item.data_entries, 'data_duplicates'
      if m[2] == 2 then map, entries, dup_field = item.user, item.user_entries, 'user_duplicates' end
      local key, value = m[3], m[4]
      entries[#entries + 1] = key
      entries[#entries + 1] = value
      if map[key] ~= nil then
        item[dup_field] = item[dup_field] or {}
        local d = item[dup_field][key]
        if not d then d = { map[key] }; item[dup_field][key] = d end
        d[#d + 1] = value
      end
      map[key] = value
    end
  end
  for _, item in pairs(out) do
    item.has_data = #item.data_entries > 0
    item.has_user_metadata = #item.user_entries > 0
    item.record = item
    item.unified = MetadataGroups.precompute(item)
  end
  return out
end

function M.new(db, name, ids, opts)
  opts = opts or {}
  return setmetatable({
    db = db, name = name, ids = ids, total = opts.total or #(ids or {}), limit = opts.limit,
    pos_of = nil, pages = {}, page_order = {}, id_pages = {}, id_page_order = {},
    by_id = setmetatable({}, { __mode = 'v' }), library_order = opts.library_order,
  }, RS)
end

function RS:count() return self.limit and math.min(self.limit, self.total) or self.total end

function RS:ids_between(first, last)
  if self.ids then
    local ids = {}
    for i = first, last do ids[#ids + 1] = self.ids[i] end
    return ids
  end
  local rows, err = self.db:rows('SELECT member_id FROM temp.' .. self.name .. ' WHERE pos BETWEEN ? AND ? ORDER BY pos', { first, last })
  if not rows then return nil, err end
  local ids = {}
  for i, row in ipairs(rows) do ids[i] = row[1] end
  return ids
end

function RS:prefer_visible(id)
  if not self.limit or self.limit < 1 or self.total <= self.limit or not id then return end
  local pos = self.db:value('SELECT pos FROM temp.' .. self.name .. ' WHERE member_id = ? ORDER BY pos LIMIT 1', { id })
  if pos and pos > self.limit then self.visible_tail = id end
end

function RS:display_ids_between(first, last)
  local ids, err = self:ids_between(first, last)
  if ids and self.visible_tail and last == self:count() then ids[last - first + 1] = self.visible_tail end
  return ids, err
end

function RS:_id_page(p)
  if self.id_pages[p] then return self.id_pages[p] end
  local first = (p - 1) * PAGE + 1
  local ids, err = self:display_ids_between(first, math.min(self:count(), first + PAGE - 1))
  if not ids then return nil, err end
  self.id_pages[p] = ids
  self.id_page_order[#self.id_page_order + 1] = p
  if #self.id_page_order > CACHE_PAGES then self.id_pages[table.remove(self.id_page_order, 1)] = nil end
  return ids
end

function RS:id_at(pos)
  if pos < 1 or pos > self:count() then return nil end
  if self.ids then return self.ids[pos] end
  local ids = self:_id_page((pos - 1) // PAGE + 1)
  return ids and ids[(pos - 1) % PAGE + 1]
end

function RS:index_of(id)
  if not self.ids then
    if self.visible_tail == id then return self:count() end
    return self.db:value('SELECT pos FROM temp.' .. self.name .. ' WHERE member_id = ? AND pos <= ? ORDER BY pos LIMIT 1',
      { id, self:count() - (self.visible_tail and 1 or 0) })
  end
  if not self.pos_of then
    local map = {}
    for i, v in ipairs(self.ids) do if map[v] == nil then map[v] = i end end
    self.pos_of = map
  end
  local pos = self.pos_of[id]
  return pos and pos <= self:count() and pos or nil
end

function RS:invalidate_items()
  self.pages, self.page_order = {}, {}
  self.by_id = setmetatable({}, { __mode = 'v' })
end

function RS:_page(p)
  local page = self.pages[p]
  if page then return page end
  local ids, ierr = self:_id_page(p)
  if not ids then return nil, ierr end
  local items, err = M.hydrate(self.db, ids, self.library_order)
  if not items then return nil, err end
  page = {}
  for i, id in ipairs(ids) do
    local item = items[id]
    page[i] = item
    if item then self.by_id[item.id] = item end
  end
  self.pages[p] = page
  self.page_order[#self.page_order + 1] = p
  if #self.page_order > CACHE_PAGES then
    local old = table.remove(self.page_order, 1)
    self.pages[old] = nil
  end
  return page
end

function RS:item_at(pos)
  if pos < 1 or pos > self:count() then return nil end
  local p = (pos - 1) // PAGE + 1
  if p ~= self.last_page then
    -- scroll direction for prefetch(): +1 down, -1 up
    if self.last_page then self.direction = p > self.last_page and 1 or -1 end
    self.last_page = p
  end
  local page = self:_page(p)
  return page and page[pos - (p - 1) * PAGE] or nil
end

M.PREFETCH_PAGES = 2
-- Hydrates ONE not-yet-cached page ahead of the last page the UI read, in
-- the scroll direction (about 6 ms per 64-row page). Called from the engine
-- tick after drawing, so fast scrolling finds the next rows already built.
-- Returns true when a page was loaded.
function RS:prefetch()
  local last = self.last_page
  if not last then return false end
  local pages = (self:count() + PAGE - 1) // PAGE
  local dir = self.direction or 1
  for k = 1, M.PREFETCH_PAGES do
    local p = last + dir * k
    if p >= 1 and p <= pages and not self.pages[p] then
      self:_page(p)
      return true
    end
  end
  -- At an end of the list (e.g. Home after scrolling up): the neighbour
  -- on the other side is the next page the user can reach.
  local back = last - dir
  if back >= 1 and back <= pages and not self.pages[back] then
    self:_page(back)
    return true
  end
  return false
end

function RS:items(first, last)
  local out = {}
  for i = math.max(1, first), math.min(self:count(), last) do out[#out + 1] = self:item_at(i) end
  return out
end

function RS:get(id)
  local item = self.by_id[id]
  if item then return item end
  local items = M.hydrate(self.db, { id }, self.library_order)
  item = items and items[id] or nil
  if item then self.by_id[id] = item end
  return item
end

-- ---- sorting ------------------------------------------------------------------
local NUMERIC_TECH = { duration = 'lf.duration', sample_rate = 'lf.sample_rate', channels = 'lf.channels', bit_depth = 'lf.bit_depth' }

local function unified_expr(group, params)
  local parts = {}
  for _, s in ipairs(MetadataGroups.sources(group)) do
    params[#params + 1] = s.key
    parts[#parts + 1] = string.format(
      "(SELECT CASE WHEN jkk_norm(x) <> '' THEN x END FROM (SELECT (SELECT m.value FROM metadata m WHERE m.member_id = lf.id AND m.kind = %d AND m.key_id = (SELECT id FROM meta_keys WHERE key = ?%d) ORDER BY m.ordinal DESC LIMIT 1) AS x))",
      s.source == 'user' and 2 or 1, #params)
    if not MetadataGroups.enabled(group) then break end
  end
  parts[#parts + 1] = "''"
  return 'coalesce(' .. table.concat(parts, ', ') .. ')'
end

-- Returns (value_sql, numeric_sql_or_nil, always_numeric, params) for a UI column.
local function column_sql(column)
  local params = {}
  local key, source = column.key, column.source
  if source == 'builtin' and key == 'filename' then
    return 'jkk_basename(coalesce(lf.path_override, f.path))', nil, false, params
  end
  if key == 'waveform' then return "''", nil, false, params end
  if source == 'builtin' and (key == 'category' or key == 'subcategory' or key == 'description') then
    return unified_expr(key, params), nil, false, params
  end
  if source == 'unified' then return unified_expr(key, params), nil, false, params end
  if NUMERIC_TECH[key] then
    return "''", NUMERIC_TECH[key], true, params
  end
  if source == 'user' or source == 'data' then
    params[1] = key
    local v = string.format('coalesce((SELECT m.value FROM metadata m WHERE m.member_id = lf.id AND m.kind = %d AND m.key_id = (SELECT id FROM meta_keys WHERE key = ?1) ORDER BY m.ordinal DESC LIMIT 1), \'\')',
      source == 'user' and 2 or 1)
    return v, 'jkk_tonumber(lower(' .. v .. '))', false, params
  end
  return "''", nil, false, params
end

-- Sorts the CURRENT order (like the UI's in-place sort: ties keep the
-- previous order, so successive header clicks compose).
function RS:sort(column, descending)
  if type(column) ~= 'table' then return nil, 'no column' end
  local db = self.db
  local value_sql, number_sql, always_numeric, params = column_sql(column)
  local keys = self.name .. '_keys'
  -- 1) evaluate the cell value once per row
  local ok, err = db:exec(string.format('DROP TABLE IF EXISTS temp.%s; CREATE TEMP TABLE %s(pos INTEGER PRIMARY KEY, member_id INTEGER, txt TEXT, num);', keys, keys))
  if not ok then return nil, err end
  params.n = #params
  local fill = string.format([[INSERT INTO temp.%s(pos, member_id, txt, num)
SELECT r.pos, r.member_id, lower(v), %s FROM (
  SELECT r.pos, r.member_id, %s AS v, %s AS n0
  FROM temp.%s r JOIN library_files lf ON lf.id = r.member_id JOIN files f ON f.id = lf.file_id
) r]], keys, number_sql and (always_numeric and 'n0' or 'jkk_tonumber(lower(v))') or 'NULL',
    value_sql, number_sql and (always_numeric and number_sql or 'NULL') or 'NULL', self.name)
  local n, ferr = db:work(fill, params)
  if not n then return nil, ferr end
  -- 2) numeric only when some value is present and every present value is a number
  local numeric = always_numeric
  if not numeric and number_sql then
    local got, gerr = db:work(string.format([[CREATE TEMP TABLE jkk_sort_probe AS
      SELECT sum(txt <> '') AS present, sum(txt <> '' AND num IS NULL) AS invalid FROM temp.%s]], keys))
    if not got then return nil, gerr end
    local probe, perr = db:first('SELECT present, invalid FROM temp.jkk_sort_probe')
    db:exec('DROP TABLE temp.jkk_sort_probe')
    if not probe then return nil, perr end
    numeric = probe and (probe[1] or 0) > 0 and (probe[2] or 0) == 0
  end
  local order
  if numeric then
    order = string.format('num IS NULL, num %s, pos', descending and 'DESC' or 'ASC')
  else
    order = string.format('txt %s, pos', descending and 'DESC' or 'ASC')
  end
  local tmp = self.name .. '_sorted'
  ok, err = db:exec(string.format('DROP TABLE IF EXISTS temp.%s; CREATE TEMP TABLE %s(pos INTEGER PRIMARY KEY, member_id INTEGER NOT NULL);', tmp, tmp))
  if not ok then return nil, err end
  ok, err = db:work(string.format([[INSERT INTO temp.%s(member_id) SELECT member_id FROM temp.%s ORDER BY %s;
    DROP TABLE temp.%s; DROP TABLE temp.%s; ALTER TABLE temp.%s RENAME TO %s; CREATE INDEX temp.%s_member ON %s(member_id);]],
    tmp, keys, order, keys, self.name, tmp, self.name, self.name, self.name))
  if not ok then return nil, err end
  if self.ids then
    local ids, ierr = require('database.sqlite.query').ids(db, self.name)
    if not ids then return nil, ierr end
    self.ids = ids
  end
  self.pos_of = nil
  self.id_pages, self.id_page_order = {}, {}
  self.pages, self.page_order = {}, {}
  return true
end

return M
