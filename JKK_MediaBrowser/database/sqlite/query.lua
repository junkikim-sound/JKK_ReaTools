-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/query.lua

Purpose
  Evaluates the browser's search (filter blocks, or a query_parser AST) in
  SQLite with the SAME semantics as BrowserModel:refresh + Search.search on
  the Lua index. Every predicate mirrors one Lua rule:

    search block      any normalized alternative is a substring of search_blob
    folder block      path_is_inside (normalized, case-insensitive prefix)
    metadata block    item_has_metadata_value (data/user entries incl. duplicates,
                      technical values, unified effective value)
    collection block  normalized path in the collection
    project blocks    library rows: path in the Project overlay
    group fold        left-to-right, no precedence; folder default OR, else AND
    UCS groups        separate Boolean groups ANDed with the rest
    current_project   ignored here, exactly like the Lua filter_fn
    AST TERM          substring of search_blob; PHRASE inside one search value

  The FTS5 trigram index is used only as an extra, implied AND condition for
  search terms every result must contain; final matching is always instr().

  Project overlay items (virtual, negative ids) are not in SQLite. The caller
  evaluates them in Lua and merges them; see Query.run options.

Public API
  local Query = require('database.sqlite.query')
  local plan, err = Query.compile(spec, ctx)
    spec = { library_ids = {id, ...} (display order),
             blocks = filter_blocks | nil, query = string | nil (when blocks is nil),
             folder_filter = path | nil, metadata_filter = {source,key,value} | nil,
             facet_filters = table | nil }
    ctx  = { windows = bool, search_all_values = bool,
             project_paths = { normalized path keys } | nil, project_dir = path | nil,
             collections = { [id] = { paths... } } }
  Query.execute(db, plan, result_table) -> count | nil, err   (fills temp.<result_table>(pos, member_id))
  Query.ids(db, result_table)           -> { member_id, ... } in result order
  plan.project_only    -> true when only Project overlay items can match
  plan.dedupe_paths    -> true when results must be unique by path (Project searches)
]]

local Indexer = require('database.search.indexer')
local QueryParser = require('database.search.query_parser')
local MetadataGroups = require('database.metadata.metadata_groups')

local M = {}

local PATH = 'coalesce(lf.path_override, f.path)'

local UTF8_CHAR = '[\0-\127\194-\244][\128-\191]*'

-- Number of UTF-8 characters, or nil when s is not clean UTF-8 (the trigram
-- split below would then not reproduce the text, so FTS is not used).
local function codepoints(s)
  local n, rebuilt = 0, {}
  for ch in s:gmatch(UTF8_CHAR) do n = n + 1; rebuilt[n] = ch end
  if table.concat(rebuilt) ~= s then return nil end
  return n
end

local MAX_TRIGRAMS = 16

-- The FTS table uses detail='none' (small index), which cannot match phrases
-- longer than one trigram. A needle becomes the AND of its distinct trigrams:
-- every row containing the needle contains all of them (a superset that
-- instr() then confirms exactly).
local function fts_needle(needle)
  local chars = {}
  for ch in needle:gmatch(UTF8_CHAR) do chars[#chars + 1] = ch end
  local seen, list = {}, {}
  for i = 1, #chars - 2 do
    local tri = chars[i] .. chars[i + 1] .. chars[i + 2]
    if not seen[tri] then seen[tri] = true; list[#list + 1] = tri end
  end
  if #list > MAX_TRIGRAMS then
    -- keep an even spread, always including the first and last trigram
    local picked = {}
    for k = 0, MAX_TRIGRAMS - 1 do
      picked[#picked + 1] = list[1 + math.floor(k * (#list - 1) / (MAX_TRIGRAMS - 1))]
    end
    list = picked
  end
  for i, tri in ipairs(list) do list[i] = '"' .. tri:gsub('"', '""') .. '"' end
  return '(' .. table.concat(list, ' AND ') .. ')'
end

-- Compiles predicates while collecting parameters in order.
local Builder = {}
Builder.__index = Builder

local function new_builder(ctx)
  return setmetatable({ params = {}, ctx = ctx, path_sets = {}, needs_search_text = false, fts_terms = {} }, Builder)
end

function Builder:p(value)
  self.params[#self.params + 1] = value
  return '?' .. #self.params
end

-- Registers a set of normalized path keys; returns its id for temp.jkk_q_paths.
function Builder:path_set(keys)
  local id = #self.path_sets + 1
  self.path_sets[id] = keys
  return id
end

function Builder:in_path_set(set_id, ci)
  return string.format('jkk_normpath(%s, %d) IN (SELECT key FROM temp.jkk_q_paths WHERE set_id = %d)', PATH, ci and 1 or 0, set_id)
end

function Builder:folder_pred(folder)
  local key = Indexer.normalize_path(folder, true)
  if key == '' then return '1' end
  local prefix = key:sub(-1) == '\\' and key or key .. '\\'
  -- Backslash and ']' are adjacent under SQLite's BINARY collation.
  local lo, hi = self:p(prefix), self:p(prefix:sub(1, -2) .. ']')
  local exact = key ~= prefix and self:p(key) or nil
  local function range(expr)
    return expr .. ' >= ' .. lo .. ' AND ' .. expr .. ' < ' .. hi
  end
  local canonical, override = 'jkk_normpath(p.path, 1)', 'jkk_normpath(m.path_override, 1)'
  local file_match = 'SELECT m.id FROM files p CROSS JOIN library_files m ON m.file_id = p.id WHERE m.path_override IS NULL AND '
  local override_match = 'SELECT m.id FROM library_files m WHERE m.path_override IS NOT NULL AND '
  local branches = { file_match .. range(canonical), override_match .. range(override) }
  if exact then
    branches[#branches + 1] = file_match .. canonical .. ' = ' .. exact
    branches[#branches + 1] = override_match .. override .. ' = ' .. exact
  end
  return '(lf.id IN (' .. table.concat(branches, ' UNION ALL ') .. '))'
end

function Builder:search_pred(block)
  local alternatives = block.alternatives or { block.text or '' }
  local parts = {}
  for _, term in ipairs(alternatives) do
    local needle = Indexer.normalize_text(term)
    if needle ~= '' then parts[#parts + 1] = 'instr(st.blob, ' .. self:p(needle) .. ') > 0' end
  end
  self.needs_search_text = true
  if #parts == 0 then return '0' end
  return '(' .. table.concat(parts, ' OR ') .. ')'
end

-- Returns the normalized FTS alternatives of a search block, or nil when
-- the trigram index cannot narrow it (an alternative shorter than 3 chars).
local function fts_alternatives(block)
  local out = {}
  for _, term in ipairs(block.alternatives or { block.text or '' }) do
    local needle = Indexer.normalize_text(term)
    if needle ~= '' then
      local n = codepoints(needle)
      if not n or n < 3 then return nil end
      out[#out + 1] = needle
    end
  end
  if #out == 0 then return nil end
  return out
end

-- Last value of one DATA/USER key (Lua item.data[key] / item.user[key]).
local function last_value_sql(kind_code, key_param)
  return string.format('(SELECT m.value FROM metadata m WHERE m.member_id = lf.id AND m.kind = %d AND m.key_id = (SELECT id FROM meta_keys WHERE key = %s) ORDER BY m.ordinal DESC LIMIT 1)',
    kind_code, key_param)
end

function Builder:unified_sql(group)
  -- MetadataGroups.resolve_source: first source whose LAST value has a
  -- non-space character; when the group is disabled only the first source.
  local sources = MetadataGroups.sources(group)
  local parts = {}
  for _, s in ipairs(sources) do
    local v = last_value_sql(s.source == 'user' and 2 or 1, self:p(s.key))
    parts[#parts + 1] = string.format("(SELECT CASE WHEN jkk_norm(x) <> '' THEN x END FROM (SELECT %s AS x))", v)
    if not MetadataGroups.enabled(group) then break end
  end
  if #parts == 0 then return "''" end
  parts[#parts + 1] = "''"
  return 'coalesce(' .. table.concat(parts, ', ') .. ')'
end

function Builder:metadata_pred(filter)
  local source, key = filter.source, filter.key
  local target = self:p(Indexer.normalize_text(filter.value))
  if source == 'unified' then
    if MetadataGroups.group_from_field_id('unified:' .. tostring(key or '')) == nil then return '0' end
    return string.format('jkk_norm(%s) = %s', self:unified_sql(key), target)
  end
  if source == 'technical' then
    local value
    if key == 'duration' then
      value = string.format([[CASE WHEN lf.duration IS NOT NULL
        THEN printf('%%d:%%05.2f', CAST(floor(lf.duration / 60) AS INTEGER), lf.duration - floor(lf.duration / 60) * 60)
        ELSE coalesce(%s, %s) END]], last_value_sql(1, "'r'"), last_value_sql(1, "'l'"))
    elseif key == 'sample_rate' then value = string.format('coalesce(CAST(lf.sample_rate AS TEXT), %s)', last_value_sql(1, "'s'"))
    elseif key == 'channels' then value = string.format('coalesce(CAST(lf.channels AS TEXT), %s)', last_value_sql(1, "'n'"))
    elseif key == 'bit_depth' then value = string.format('coalesce(CAST(lf.bit_depth AS TEXT), %s)', last_value_sql(1, "'i'"))
    else return '0' end
    return string.format('(%s IS NOT NULL AND jkk_norm(%s) = %s)', value, value, target)
  end
  local kind = source == 'user' and 2 or 1
  -- entries (all duplicates) OR the last-value map; entries cover the map.
  return string.format('EXISTS (SELECT 1 FROM metadata m WHERE m.member_id = lf.id AND m.kind = %d AND m.key_id = (SELECT id FROM meta_keys WHERE key = %s) AND jkk_norm(m.value) = %s)',
    kind, self:p(key), target)
end

function Builder:block_pred(b)
  local ctx = self.ctx
  if b.kind == 'folder' then
    if b.unreal_only then return '0' end -- Unreal rows live in the Lua overlay only
    if b.project_only then
      if not self.project_set then return '0' end
      local member = self:in_path_set(self.project_set, ctx.windows)
      if b.project_external then
        return string.format('(%s AND NOT %s)', member, self:folder_pred(ctx.project_dir))
      end
      return string.format('(%s AND %s)', member, self:folder_pred(b.path))
    end
    return self:folder_pred(b.path)
  elseif b.kind == 'project' then
    if not self.project_set then return '0' end
    -- Library rows never carry project_missing / project_unused.
    if b.project_status == 'missing' or b.project_status == 'unused' then return '0' end
    return self:in_path_set(self.project_set, ctx.windows)
  elseif b.kind == 'metadata' then
    return self:metadata_pred(b)
  elseif b.kind == 'collection' then
    local paths = (ctx.collections or {})[b.collection_id] or {}
    local keys = {}
    for _, p in ipairs(paths) do keys[#keys + 1] = Indexer.normalize_path(p, true) end
    return self:in_path_set(self:path_set(keys), true)
  elseif b.kind == 'search' then
    return self:search_pred(b)
  end
  return '1'
end

local function is_not(op) return op == 'not' or op == '-' end

-- group_matches fold; also reports which positive search blocks are required.
function Builder:group_sql(items, collect_required)
  if #items == 0 then return '1' end
  local expr
  for i, b in ipairs(items) do
    local yes = self:block_pred(b)
    local op = b.op or (b.kind == 'folder' and 'or' or 'and')
    if i == 1 then
      expr = is_not(op) and ('NOT ' .. yes) or yes
    elseif op == 'or' then expr = '(' .. expr .. ' OR ' .. yes .. ')'
    elseif is_not(op) then expr = '(' .. expr .. ' AND NOT ' .. yes .. ')'
    else expr = '(' .. expr .. ' AND ' .. yes .. ')' end
  end
  if collect_required then
    -- A block is implied by the fold when it is positive and no later OR exists.
    local last_or = 0
    for i, b in ipairs(items) do
      local op = b.op or (b.kind == 'folder' and 'or' or 'and')
      if i > 1 and op == 'or' then last_or = i end
    end
    for i, b in ipairs(items) do
      local op = b.op or (b.kind == 'folder' and 'or' or 'and')
      local positive = not is_not(op) and (i == 1 or op ~= 'or')
      if b.kind == 'search' and positive and i >= last_or then
        local alts = fts_alternatives(b)
        if alts then collect_required[#collect_required + 1] = alts end
      end
    end
  end
  return '(' .. expr .. ')'
end

local function compile_blocks(self, blocks)
  local ctx = self.ctx
  local groups = { search = {}, folder = {}, metadata = {}, collection = {}, current_project = {}, project = {} }
  local ucs_groups, ucs_order = {}, {}
  local has_project_block = false
  for _, b in ipairs(blocks) do
    if b.kind == 'project' or (b.kind == 'folder' and b.project_only) then has_project_block = true end
    if b.ucs_group ~= nil and (b.kind == 'search' or b.kind == 'metadata') then
      local id = tostring(b.ucs_group)
      if not ucs_groups[id] then ucs_groups[id] = {}; ucs_order[#ucs_order + 1] = id end
      local g = ucs_groups[id]; g[#g + 1] = b
    else
      local g = groups[b.kind]; if g then g[#g + 1] = b end
    end
  end
  if ctx.project_paths then self.project_set = self:path_set(ctx.project_paths) end

  -- project_only: identical decision to BrowserModel:refresh
  local project_blocks = groups.project
  local has_project, project_only, project_or = false, true, false
  for _, b in ipairs(project_blocks) do
    has_project = true
    if is_not(b.op) then project_only = false end
    if b.op == 'or' then project_or = true end
  end
  local has_project_folder, has_library_folder = false, false
  for _, b in ipairs(groups.folder) do
    if b.project_only then has_project = true; has_project_folder = true else has_library_folder = true end
    if is_not(b.op) then project_only = false end
  end
  if not has_project or (has_library_folder and #project_blocks == 0) then project_only = false end
  if #project_blocks == 0 and not has_project_folder then project_only = false end
  if project_or and (#groups.search > 0 or #groups.metadata > 0 or #groups.collection > 0 or #groups.folder > 0) then
    project_only = false
  end

  local required = {}
  local other_parts = {}
  for _, name in ipairs({ 'search', 'folder', 'metadata', 'collection' }) do
    other_parts[#other_parts + 1] = self:group_sql(groups[name], required)
  end
  for _, id in ipairs(ucs_order) do other_parts[#other_parts + 1] = self:group_sql(ucs_groups[id], required) end
  local other = table.concat(other_parts, ' AND ')

  local where
  if #project_blocks == 0 then
    where = other
  else
    local member = self:group_sql(project_blocks)
    local has_other = #ucs_order > 0
    for name, g in pairs(groups) do
      if name ~= 'current_project' and name ~= 'project' and #g > 0 then has_other = true end
    end
    if project_blocks[1].op == 'or' and has_other then
      where = '(' .. other .. ' OR ' .. member .. ')'
      required = {} -- "other" is no longer implied
    else
      where = '(' .. other .. ' AND ' .. member .. ')'
    end
  end
  local only_unreal=#groups.folder>0 and #project_blocks==0
  for _,b in ipairs(groups.folder) do
    if not b.unreal_only or is_not(b.op) then only_unreal=false end
  end
  return where, required, (project_only and has_project) or only_unreal, has_project_block
end

-- query_parser AST (legacy path when filter blocks are not used).
local function compile_ast(self, node, required, top)
  if node.type == 'all' then return '1' end
  if node.type == 'term' then
    local value = QueryParser.normalize(node.value)
    if value == '' then return '1' end
    self.needs_search_text = true
    local n = codepoints(value)
    if top and required and n and n >= 3 then required[#required + 1] = { value } end
    if node.phrase then
      self.needs_searchable_ids = not self.ctx.search_all_values
      local p = self:p(value)
      local searchable = self.ctx.search_all_values and 'm.kind IN (1, 2)'
        or 'm.kind IN (1, 2) AND EXISTS (SELECT 1 FROM temp.jkk_searchable_ids s WHERE s.kind = m.kind AND s.key_id = m.key_id)'
      return string.format([[(instr(st.blob, %s) > 0 AND (instr(jkk_norm(jkk_basename(%s)), %s) > 0
        OR EXISTS (SELECT 1 FROM metadata m WHERE m.member_id = lf.id AND %s AND instr(jkk_norm(m.value), %s) > 0)))]],
        p, PATH, p, searchable, p)
    end
    return 'instr(st.blob, ' .. self:p(value) .. ') > 0'
  elseif node.type == 'not' then
    return '(NOT ' .. compile_ast(self, node.child, nil, false) .. ')'
  elseif node.type == 'and' then
    return '(' .. compile_ast(self, node.left, required, top) .. ' AND ' .. compile_ast(self, node.right, required, top) .. ')'
  elseif node.type == 'or' then
    return '(' .. compile_ast(self, node.left, nil, false) .. ' OR ' .. compile_ast(self, node.right, nil, false) .. ')'
  end
  return '0'
end

function M.compile(spec, ctx)
  ctx = ctx or {}
  if ctx.windows == nil then ctx.windows = package.config:sub(1, 1) == '\\' end
  if type(spec.facet_filters) == 'table' and next(spec.facet_filters) ~= nil then
    return nil, 'facet_filters_unsupported'
  end
  local self = new_builder(ctx)
  local where, required, project_only, dedupe = '1', {}, false, false
  if type(spec.blocks) == 'table' then
    where, required, project_only, dedupe = compile_blocks(self, spec.blocks)
  else
    local ast, err = QueryParser.parse(spec.query or '')
    if not ast then return nil, err end
    local parts = { compile_ast(self, ast, required, true) }
    if spec.folder_filter then parts[#parts + 1] = self:folder_pred(spec.folder_filter) end
    if spec.metadata_filter then parts[#parts + 1] = self:metadata_pred(spec.metadata_filter) end
    where = table.concat(parts, ' AND ')
  end
  local fts = nil
  if #required > 0 then
    local groups = {}
    for i, alts in ipairs(required) do
      local ors = {}
      for j, a in ipairs(alts) do ors[j] = fts_needle(a) end
      groups[i] = '(' .. table.concat(ors, ' OR ') .. ')'
    end
    fts = table.concat(groups, ' AND ')
  end
  return {
    where = where, params = self.params, path_sets = self.path_sets, fts = fts,
    needs_search_text = self.needs_search_text, needs_searchable_ids = self.needs_searchable_ids,
    project_only = project_only, dedupe_paths = dedupe,
    library_ids = spec.library_ids or {},
  }
end

local function prepare_temp(db, plan)
  local ok, err = db:exec([[
CREATE TEMP TABLE IF NOT EXISTS jkk_q_paths(set_id INTEGER, key TEXT, PRIMARY KEY(set_id, key)) WITHOUT ROWID;
CREATE TEMP TABLE IF NOT EXISTS jkk_q_libs(library_id INTEGER PRIMARY KEY, ord INTEGER);
DELETE FROM temp.jkk_q_paths; DELETE FROM temp.jkk_q_libs;]])
  if not ok then return nil, err end
  local rows = {}
  for set_id, keys in ipairs(plan.path_sets) do
    for _, k in ipairs(keys) do rows[#rows + 1] = { set_id, k } end
  end
  if #rows > 0 then
    ok, err = db:run('INSERT OR IGNORE INTO temp.jkk_q_paths(set_id, key) VALUES(?, ?)', rows)
    if not ok then return nil, err end
  end
  local libs = {}
  for i, id in ipairs(plan.library_ids) do libs[i] = { id, i } end
  if #libs > 0 then
    ok, err = db:run('INSERT OR IGNORE INTO temp.jkk_q_libs(library_id, ord) VALUES(?, ?)', libs)
    if not ok then return nil, err end
  end
  return true
end

-- Runs the plan into temp.<result_table>(pos INTEGER PRIMARY KEY, member_id).
function M.execute(db, plan, result_table)
  result_table = result_table or 'jkk_results'
  assert(result_table:match('^[%w_]+$'), 'bad result table name')
  local ok, err = prepare_temp(db, plan)
  if not ok then return nil, err end
  ok, err = db:exec(string.format('DROP TABLE IF EXISTS temp.%s; CREATE TEMP TABLE %s(pos INTEGER PRIMARY KEY, member_id INTEGER NOT NULL);',
    result_table, result_table))
  if not ok then return nil, err end
  if plan.project_only then return 0 end
  local params = {}
  for i, v in ipairs(plan.params) do params[i] = v end
  params.n = #plan.params
  local fts_clause = ''
  if plan.fts then
    params.n = params.n + 1
    params[params.n] = plan.fts
    fts_clause = ' AND lf.id IN (SELECT rowid FROM search_fts WHERE search_fts MATCH ?' .. params.n .. ')'
  end
  local select = string.format([[
SELECT lf.id FROM library_files lf
JOIN files f ON f.id = lf.file_id
JOIN temp.jkk_q_libs ql ON ql.library_id = lf.library_id
%s
WHERE f.is_media = 1 AND (%s)%s]],
    plan.needs_search_text and 'LEFT JOIN search_text st ON st.member_id = lf.id' or '',
    plan.where, fts_clause)
  local sql
  if plan.dedupe_paths then
    sql = string.format([[INSERT INTO temp.%s(member_id)
SELECT id FROM (
  SELECT lf2.id, ql2.ord, lf2.seq,
         row_number() OVER (PARTITION BY jkk_normpath(coalesce(lf2.path_override, f2.path), 1) ORDER BY ql2.ord, lf2.seq) AS rn
  FROM (%s) hit
  JOIN library_files lf2 ON lf2.id = hit.id
  JOIN files f2 ON f2.id = lf2.file_id
  JOIN temp.jkk_q_libs ql2 ON ql2.library_id = lf2.library_id
) WHERE rn = 1 ORDER BY ord, seq]], result_table, select)
  else
    sql = string.format('INSERT INTO temp.%s(member_id) %s ORDER BY ql.ord, lf.seq', result_table, select)
  end
  local n, rerr = db:work(sql, params, string.format('CREATE INDEX temp.%s_member ON %s(member_id)', result_table, result_table))
  if not n then return nil, rerr end
  return db:value(string.format('SELECT coalesce(max(pos), 0) FROM temp.%s', result_table))
end

function M.ids(db, result_table)
  result_table = result_table or 'jkk_results'
  local cur, err = db:cursor(string.format('SELECT member_id FROM temp.%s ORDER BY pos', result_table))
  if not cur then return nil, err end
  local out, n = {}, 0
  while true do
    local rows, done = cur:fetch(20000)
    if not rows then return nil, done end
    for i = 1, #rows do n = n + 1; out[n] = rows[i][1] end
    if done then break end
  end
  return out
end

return M
