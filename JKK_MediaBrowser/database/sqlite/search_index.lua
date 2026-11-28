-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/search_index.lua

Purpose
  Builds and maintains search_text (+ its FTS5 trigram index) in the catalog.
  search_text.blob equals the Lua engine's item.search_blob exactly:
    normalized filename, then normalized searchable DATA values, then
    normalized searchable USER values (record order), empty values skipped,
    joined by single spaces.
  Normalization runs in SQL through jkk_norm(), a C port of
  Indexer.normalize_text provided by the reaper_jkk_sqlite extension.

  The blob depends on which columns are searchable (Column Manager). The
  catalog's meta 'search_config' stores the signature it was built for; a
  different signature means the whole index must be rebuilt.

Public API
  local SearchIndex = require('database.sqlite.search_index')
  SearchIndex.signature(search_columns)        -> string ('*' = every DATA/USER value)
  SearchIndex.status(db, search_columns)       -> { state = 'current'|'stale'|'missing_rows', missing = n }
  local job = SearchIndex.begin(db, search_columns, { mode = 'rebuild'|'missing' })
  SearchIndex.step(job, budget_seconds)        -> 'running' | 'done' | 'failed' | 'cancelled'
  SearchIndex.cancel(job)
  SearchIndex.run(db, search_columns, opts)    -> true | nil, err   (synchronous)
  SearchIndex.prepare_searchable(db, search_columns)   -- fills temp.jkk_searchable_ids
]]

local M = {}

local CHUNK = 2000

local function clock()
  if reaper and reaper.time_precise then return reaper.time_precise() end
  return os.clock()
end

local function descriptors(search_columns)
  if search_columns == nil then return nil end
  local list, seen = {}, {}
  for _, c in ipairs(search_columns) do
    local source, key
    if type(c) == 'table' then source, key = c.source or 'user', c.key
    elseif type(c) == 'string' then
      source, key = c:match('^(data):(.*)$')
      if not source then source, key = c:match('^(user):(.*)$') end
      if not source then source, key = 'user', c end
    end
    if (source == 'data' or source == 'user') and type(key) == 'string' then
      local token = source .. '\0' .. key
      if not seen[token] then seen[token] = true; list[#list + 1] = { source = source, key = key } end
    end
  end
  table.sort(list, function(a, b)
    if a.source ~= b.source then return a.source < b.source end
    return a.key < b.key
  end)
  return list
end

function M.signature(search_columns)
  local list = descriptors(search_columns)
  if not list then return '*' end
  local parts = {}
  for i, d in ipairs(list) do parts[i] = d.source .. ':' .. d.key end
  return 'v1|' .. table.concat(parts, '\31')
end

-- temp.jkk_searchable_ids holds the searchable (kind, key id) pairs; kind 1 = DATA, 2 = USER.
-- A key that is not in meta_keys yet has no values, so it is simply absent.
-- Returns true when every value is searchable (search_columns == nil).
function M.prepare_searchable(db, search_columns)
  local ok, err = db:exec([[CREATE TEMP TABLE IF NOT EXISTS jkk_searchable_ids(kind INTEGER, key_id INTEGER, PRIMARY KEY(kind, key_id)) WITHOUT ROWID;
DELETE FROM temp.jkk_searchable_ids;]])
  if not ok then return nil, err end
  local list = descriptors(search_columns)
  if not list then return 'all' end
  local rows = {}
  for i, d in ipairs(list) do rows[i] = { d.source == 'data' and 1 or 2, d.key } end
  local n, rerr = db:run('INSERT OR IGNORE INTO temp.jkk_searchable_ids(kind, key_id) SELECT ?1, id FROM meta_keys WHERE key = ?2', rows)
  if not n then return nil, rerr end
  return 'list'
end

local function blob_select(all_values, where)
  local filter = all_values and 'm.kind IN (1, 2)'
    or 'm.kind IN (1, 2) AND EXISTS (SELECT 1 FROM temp.jkk_searchable_ids s WHERE s.kind = m.kind AND s.key_id = m.key_id)'
  return [[
SELECT lf.id, coalesce((
  SELECT group_concat(v, ' ' ORDER BY k, o) FROM (
    SELECT 0 AS k, 0 AS o, jkk_norm(jkk_basename(coalesce(lf.path_override, f.path))) AS v
    UNION ALL
    SELECT m.kind, m.ordinal, jkk_norm(m.value) FROM metadata m
    WHERE m.member_id = lf.id AND ]] .. filter .. [[
  ) WHERE v <> ''), '')
FROM library_files lf JOIN files f ON f.id = lf.file_id
WHERE ]] .. (where or 'lf.id BETWEEN ?1 AND ?2') .. [[ AND f.is_media = 1]]
end

function M.status(db, search_columns)
  local built = db:value("SELECT value FROM meta WHERE key = 'search_config'")
  if built ~= M.signature(search_columns) then return { state = 'stale', built = built } end
  local missing = db:value([[SELECT count(*) FROM library_files lf JOIN files f ON f.id = lf.file_id
    JOIN libraries l ON l.id = lf.library_id AND l.state = 'ready'
    WHERE f.is_media = 1 AND NOT EXISTS (SELECT 1 FROM search_text st WHERE st.member_id = lf.id)]]) or 0
  if missing > 0 then return { state = 'missing_rows', missing = missing } end
  return { state = 'current', missing = 0 }
end

local function fail(job, err)
  if job.status ~= 'running' then return job.status end
  if job.db.tx_depth > 0 then job.db:rollback() end
  job.status = 'failed'
  job.error = tostring(err)
  return job.status
end

function M.begin(db, search_columns, opts)
  opts = opts or {}
  if db.tx_depth > 0 then return nil, 'catalog_busy' end
  local mode = opts.mode or 'rebuild'
  local signature = M.signature(search_columns)
  local kind, err = M.prepare_searchable(db, search_columns)
  if not kind then return nil, err end
  local lo = db:value('SELECT min(id) FROM library_files') or 1
  local hi = db:value('SELECT max(id) FROM library_files') or 0
  local insert = 'INSERT INTO search_text(member_id, blob) ' .. blob_select(kind == 'all')
  if mode == 'missing' then
    insert = insert .. ' AND NOT EXISTS (SELECT 1 FROM search_text x WHERE x.member_id = lf.id)'
  end
  local job = {
    db = db, mode = mode, signature = signature, status = 'running', from = lo, hi = hi,
    insert_sql = insert, rows = 0, started = clock(),
  }
  if mode == 'rebuild' then
    -- Mark as building first: an interrupted rebuild is detected as stale.
    local ok, merr = db:run("INSERT INTO meta(key, value) VALUES('search_config', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      { { 'building|' .. signature } })
    if not ok then return nil, merr end
  end
  return job
end

function M.step(job, budget)
  if job.status ~= 'running' then return job.status end
  local db = job.db
  local deadline = clock() + (budget or 0.008)
  local ok, result = pcall(function()
    while job.from <= job.hi do
      local a, b = job.from, job.from + CHUNK - 1
      local done, err = db:transaction(function(tx)
        if job.mode == 'rebuild' then
          local d, e = tx:run('DELETE FROM search_text WHERE member_id BETWEEN ?1 AND ?2', { { a, b } })
          if not d then return nil, e end
        end
        return tx:run(job.insert_sql, { { a, b } })
      end)
      if not done then return fail(job, err) end
      job.from = b + 1
      if clock() >= deadline then return 'running' end
    end
    if job.mode == 'rebuild' then
      -- Rows of members deleted meanwhile are removed by FK cascade; stale rows
      -- beyond the last id cannot exist. Record the finished signature.
      local w, e = db:run("UPDATE meta SET value = ? WHERE key = 'search_config'", { { job.signature } })
      if not w then return fail(job, e) end
    end
    job.status = 'done'
    job.seconds = clock() - job.started
    return 'done'
  end)
  if not ok then return fail(job, result) end
  return result
end

function M.cancel(job)
  if job.status == 'running' then
    if job.db.tx_depth > 0 then job.db:rollback() end
    job.status = 'cancelled'
  end
  return job.status
end

-- Rebuilds the blobs of the given member ids only (record-level updates).
-- The caller provides the transaction.
function M.refresh_members(db, search_columns, ids)
  if #ids == 0 then return true end
  local kind, err = M.prepare_searchable(db, search_columns)
  if not kind then return nil, err end
  local parts = {}
  for i, id in ipairs(ids) do parts[i] = tostring(math.tointeger(id) or 0) end
  local list = '[' .. table.concat(parts, ',') .. ']'
  local ok, derr = db:run('DELETE FROM search_text WHERE member_id IN (SELECT value FROM json_each(?1))', { { list } })
  if not ok then return nil, derr end
  local n, ierr = db:run('INSERT INTO search_text(member_id, blob) ' ..
    blob_select(kind == 'all', 'lf.id IN (SELECT value FROM json_each(?1))'), { { list } })
  if not n then return nil, ierr end
  return true
end

function M.run(db, search_columns, opts)
  local job, err = M.begin(db, search_columns, opts)
  if not job then return nil, err end
  while M.step(job, 1.0) == 'running' do end
  if job.status ~= 'done' then return nil, job.error or job.status end
  return true, job
end

return M
