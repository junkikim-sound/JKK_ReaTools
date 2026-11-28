-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/filelist_import.lua

Purpose
  Cooperative (frame-sliced) import of one .ReaperFileList into the JKK
  SQLite catalog as a new library. The source file is only read.
  Foreign SQLite imports can supply a typed record reader via opts.records
  and share the same catalog verification and publish steps.

  The library is built invisibly (libraries.state = 'importing', temporary
  name) in many small transactions, so no single step or commit blocks the UI
  for long. It becomes visible in one short final transaction. A failure,
  cancel, crash or full disk leaves an invisible half-built library that
  Catalog:purge_step() removes in the background; visible data is never
  touched until the final switch. With `replace`, the old library with the
  same name is swapped out in that same final transaction and then purged.

Public API
  local Import = require('database.sqlite.filelist_import')
  local job, err = Import.begin(db, {
    source_path  = 'C:/.../X.ReaperFileList',
    library_name = 'X',
    origin_kind  = 'jkk_filelist' | 'reaper_import' | 'filelist_import',
    replace      = false,       -- true: replace an existing library with the same name
  })
  local status = Import.step(job, budget_seconds)  -- 'running' | 'done' | 'failed' | 'cancelled'
  Import.cancel(job)
  Import.progress(job) -> { stage, bytes, total_bytes, files, ratio }
  job.profile -> { [stage] = { total, longest, calls } } (seconds)
  job.result  -> { library_id, replaced_library_id, files, media_files, roots, metadata,
                   compat_lines, raw_lines, warnings, mixed_line_endings }
  job.error   -> string (when failed)

  After 'done' (with replace), 'failed' or 'cancelled', call
  Catalog:purge_step() until it returns false to reclaim space.
]]

local Codec = require('database.sqlite.filelist_codec')
local Schema = require('database.sqlite.schema')
local MediaTypes = require('database.metadata.media_types')
local Parser = require('database.catalog.filelist_parser')

local M = {}

local sub, find = string.sub, string.find

local FILE_BATCH = 400
local META_BATCH = 4000
local MERGE_CHUNK = 1000 -- measured: 300 doubles merge time (more WAL checkpoints), 4000 makes 70 ms slices

local function clock()
  if reaper and reaper.time_precise then return reaper.time_precise() end
  return os.clock()
end

local function as_int(text)
  local n = tonumber(text)
  if n == nil then return nil end
  return math.tointeger(n) or n
end

-- @STAGE@ becomes a per-library temp table prefix; @KEY_*@ the path identity expression.
local SQL = {
  stage = [[
CREATE TEMP TABLE @STAGE@file(
  seq INTEGER PRIMARY KEY, path TEXT, is_media INTEGER, path_quote INTEGER,
  size INTEGER, size_raw TEXT, unknown_raw TEXT, mtime INTEGER, mtime_raw TEXT,
  extra_raw TEXT, raw_line TEXT, sample_rate INTEGER, channels INTEGER, bit_depth INTEGER, duration REAL);
CREATE TEMP TABLE @STAGE@meta(
  seq INTEGER, ordinal INTEGER, kind INTEGER, line INTEGER, key TEXT, value TEXT,
  flags TEXT, extra TEXT, quote INTEGER, raw_line TEXT, PRIMARY KEY(seq, ordinal)) WITHOUT ROWID;
]],
  drop_stage = 'DROP TABLE IF EXISTS temp.@STAGE@file; DROP TABLE IF EXISTS temp.@STAGE@meta;',
  clear_stage = 'DELETE FROM temp.@STAGE@meta; DELETE FROM temp.@STAGE@file;',
  insert_stage_file = 'INSERT INTO temp.@STAGE@file VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
  insert_stage_meta = 'INSERT INTO temp.@STAGE@meta VALUES(?,?,?,?,?,?,?,?,?,?)',
  insert_root = 'INSERT INTO library_roots(library_id, seq, path, quote, raw_line) VALUES(?,?,?,?,?)',
  insert_compat = 'INSERT INTO compat_lines(library_id, seq, raw_line) VALUES(?,?,?)',
  merge_files = [[
INSERT INTO files(path, is_media)
SELECT path, is_media FROM temp.@STAGE@file
WHERE seq BETWEEN ?1 AND ?2 ORDER BY seq
ON CONFLICT(@KEY_F@) DO NOTHING]],
  merge_members = [[
INSERT INTO library_files(library_id, file_id, seq, path_override, path_quote, size, size_raw,
  unknown_raw, mtime, mtime_raw, extra_raw, raw_line, sample_rate, channels, bit_depth, duration)
SELECT ?3, f.id, s.seq, CASE WHEN s.path <> f.path THEN s.path END, s.path_quote, s.size, s.size_raw,
  s.unknown_raw, s.mtime, s.mtime_raw, s.extra_raw, s.raw_line, s.sample_rate, s.channels, s.bit_depth, s.duration
FROM temp.@STAGE@file s JOIN files f ON @KEY_FP@ = @KEY_S@
WHERE s.seq BETWEEN ?1 AND ?2 ORDER BY s.seq]],
  merge_meta = [[
INSERT INTO metadata(member_id, ordinal, kind, line, key_id, value, flags, extra, quote, raw_line)
SELECT lf.id, m.ordinal, m.kind, m.line, k.id, m.value, m.flags, m.extra, m.quote, m.raw_line
FROM temp.@STAGE@meta m JOIN library_files lf ON lf.library_id = ?3 AND lf.seq = m.seq
JOIN meta_keys k ON k.key = m.key
WHERE m.seq BETWEEN ?1 AND ?2]],
  merge_keys = [[INSERT OR IGNORE INTO meta_keys(key) SELECT DISTINCT key FROM temp.@STAGE@meta WHERE seq BETWEEN ?1 AND ?2]],
}

local function build_sql(rule, stage_prefix)
  local out = {}
  for k, v in pairs(SQL) do
    out[k] = v:gsub('@STAGE@', stage_prefix)
      :gsub('@KEY_FP@', Schema.path_key_sql(rule, 'f.path'))
      :gsub('@KEY_F@', Schema.path_key_sql(rule, 'path'))
      :gsub('@KEY_S@', Schema.path_key_sql(rule, 's.path'))
  end
  return out
end

local function hidden_name(kind, id)
  return '\1' .. kind .. ' ' .. tostring(id or os.time()) .. ' ' .. tostring(math.random(1, 999999999))
end
M.hidden_name = hidden_name

-- Ends the job without making anything visible. The hidden library (if any)
-- is marked for background purge.
local function abandon(job, status, err)
  if job.status ~= 'running' then return job.status end
  if job.file then job.file:close(); job.file = nil end
  if job.records then job.records:close(); job.records = nil end
  local db = job.db
  if db.tx_depth > 0 then db:rollback() end
  if job.sql then db:exec(job.sql.drop_stage) end
  if job.library_id then
    db:run("UPDATE libraries SET state = 'deleting' WHERE id = ? AND state = 'importing'", { { job.library_id } })
  end
  db:exec('PRAGMA synchronous=FULL;')
  job.status = status
  job.error = err and tostring(err) or nil
  return status
end

local function fail(job, err) return abandon(job, 'failed', err) end

function M.begin(db, opts)
  opts = opts or {}
  local name = tostring(opts.library_name or ''):match('^%s*(.-)%s*$')
  if name == '' or name:find('%c') then return nil, 'invalid_name' end
  if type(opts.source_path) ~= 'string' or opts.source_path == '' then return nil, 'missing_source' end
  local total = 0
  if not opts.records then
    local probe = io.open(opts.source_path, 'rb')
    if not probe then return nil, 'source_unreadable' end
    total = probe:seek('end') or 0
    probe:close()
  end
  if db.tx_depth > 0 then return nil, 'catalog_busy' end
  local existing = db:value("SELECT id FROM libraries WHERE name = ? AND state = 'ready'", { name })
  if existing and not opts.replace then return nil, 'name_exists' end
  return {
    db = db, opts = opts, name = name, path_rule = Schema.path_rule(db), status = 'running', stage = 'open',
    total_bytes = total, bytes = 0, seq = 0, line_number = 0,
    files = {}, meta = {}, roots = {}, compat = {}, profile = {},
    current = nil, records = opts.records, total_records = opts.records and opts.records.total,
    result = { files = 0, media_files = 0, roots = 0, metadata = 0, compat_lines = 0, raw_lines = 0,
               lf_lines = 0, crlf_lines = 0, warnings = 0 },
  }
end

local function stage_open(job)
  local db = job.db
  local temp_name = hidden_name('importing')
  local id, err = db:transaction(function(tx)
    local now = Schema.now_text()
    local ok, ierr = tx:run([[INSERT INTO libraries(name, sort_order, created_at, modified_at, origin_kind, origin_path, state)
      VALUES(?, (SELECT coalesce(max(sort_order), 0) + 1 FROM libraries), ?, ?, ?, ?, 'importing')]],
      { { temp_name, now, now, job.opts.origin_kind or 'filelist_import', job.opts.source_path } })
    if not ok then return nil, ierr end
    return tx:value('SELECT id FROM libraries WHERE name = ?', { temp_name })
  end)
  if not id then return fail(job, err) end
  job.library_id = id
  job.sql = build_sql(job.path_rule, 'jkk_stage' .. id .. '_')
  db:exec(job.sql.drop_stage)
  local ok, serr = db:exec(job.sql.stage)
  if not ok then return fail(job, serr) end
  -- Each batch below is its own small transaction; the library stays hidden
  -- until the final switch, so NORMAL sync only risks redoing an import.
  db:exec('PRAGMA synchronous=NORMAL;')
  if job.records then
    job.stage = 'records'
    return 'running'
  end
  job.file = io.open(job.opts.source_path, 'rb')
  if not job.file then return fail(job, 'source_unreadable') end
  job.stage = 'parse'
  return 'running'
end

local function merge_range(job, db, first, last)
  local params = { { first, last, job.library_id } }
  local n, err = db:run(job.sql.merge_files, { { first, last } }); if not n then return nil, err end
  n, err = db:run(job.sql.merge_members, params); if not n then return nil, err end
  n, err = db:run(job.sql.merge_keys, { { first, last } }); if not n then return nil, err end
  return db:run(job.sql.merge_meta, params)
end

local function flush(job, force)
  local need_files = #job.files > 0 and (force or #job.files >= FILE_BATCH or #job.meta >= META_BATCH)
  if #job.roots == 0 and #job.compat == 0 and not need_files then return true end
  return job.db:transaction(function(db)
    if #job.roots > 0 then
      local ok, err = db:run(job.sql.insert_root, job.roots); if not ok then return nil, err end
      job.roots = {}
    end
    if #job.compat > 0 then
      local ok, err = db:run(job.sql.insert_compat, job.compat); if not ok then return nil, err end
      job.compat = {}
    end
    if need_files then
      local first, last = job.files[1][1], job.files[#job.files][1]
      local ok, err = db:run(job.sql.insert_stage_file, job.files); if not ok then return nil, err end
      job.files = {}
      ok, err = db:run(job.sql.insert_stage_meta, job.meta); if not ok then return nil, err end
      job.meta = {}
      if job.records then
        ok, err = merge_range(job, db, first, last); if not ok then return nil, err end
        return db:exec(job.sql.clear_stage)
      end
    end
    return true
  end)
end

local function add_compat(job, line)
  job.seq = job.seq + 1
  job.compat[#job.compat + 1] = { job.library_id, job.seq, line }
  job.result.compat_lines = job.result.compat_lines + 1
end

local function add_meta(job, cur, kind, line_index, key, value, flags, extra, quote, raw_line)
  cur.ordinal = cur.ordinal + 1
  job.meta[#job.meta + 1] = { cur.seq, cur.ordinal, kind, line_index, key, value, flags, extra, quote, raw_line, n = 10 }
  job.result.metadata = job.result.metadata + 1
end

local function add_block_raw(job, cur, line)
  cur.line_index = cur.line_index + 1
  add_meta(job, cur, 0, cur.line_index, '', '', nil, nil, 0, line)
  job.result.raw_lines = job.result.raw_lines + 1
end

local function finalize_current(job)
  local cur = job.current
  if not cur then return end
  job.current = nil
  local row = cur.row
  row[12] = as_int(cur.data.s)
  row[13] = as_int(cur.data.n)
  row[14] = as_int(cur.data.i)
  row[15] = Parser.parse_time_string(cur.data.l)
  job.files[#job.files + 1] = row
  job.result.files = job.result.files + 1
  if row[3] == 1 then job.result.media_files = job.result.media_files + 1 end
end

local function handle_line(job, line)
  local cur = job.current
  if line == '' or not find(line, '%S') then
    if cur then add_block_raw(job, cur, line) else add_compat(job, line) end
    return
  end
  local tokens, styles, starts = Codec.tokenize(line)
  if not tokens then
    job.result.warnings = job.result.warnings + 1
    if cur then add_block_raw(job, cur, line) else add_compat(job, line) end
    return
  end
  local kind = tokens[1]
  if kind == 'FILE' then
    finalize_current(job)
    if #tokens < 3 then
      job.result.warnings = job.result.warnings + 1
      add_compat(job, line)
      return
    end
    job.seq = job.seq + 1
    local path = tokens[2]
    local f = {
      path = path, path_quote = styles[2],
      size_raw = tokens[3], unknown_raw = tokens[4], mtime_raw = tokens[5],
      extra_raw = starts[6] and sub(line, starts[6]) or nil,
    }
    local exact = styles[3] == 0 and (styles[4] or 0) == 0 and (styles[5] or 0) == 0
      and Codec.file_line(f) == line
    cur = {
      seq = job.seq, ordinal = 0, line_index = 0, data = {},
      row = {
        job.seq, path, MediaTypes.is_media(path) and 1 or 0, styles[2],
        as_int(tokens[3]), tokens[3], tokens[4], as_int(tokens[5]), tokens[5],
        f.extra_raw, (not exact) and line or nil, nil, nil, nil, nil, n = 15,
      },
    }
    if not exact then job.result.raw_lines = job.result.raw_lines + 1 end
    job.current = cur
  elseif kind == 'PATH' then
    if not tokens[2] or tokens[2] == '' then
      job.result.warnings = job.result.warnings + 1
      if cur then add_block_raw(job, cur, line) else add_compat(job, line) end
      return
    end
    job.seq = job.seq + 1
    local exact = #tokens == 2 and Codec.path_line(tokens[2], styles[2]) == line
    job.roots[#job.roots + 1] = { job.library_id, job.seq, tokens[2], styles[2], (not exact) and line or nil, n = 5 }
    job.result.roots = job.result.roots + 1
    if not exact then job.result.raw_lines = job.result.raw_lines + 1 end
  elseif kind == 'DATA' and cur then
    local entries, bad = {}, false
    for i = 2, #tokens do
      local t = tokens[i]
      local colon = find(t, ':', 1, true)
      if not colon or colon == 1 then
        bad = true
      else
        entries[#entries + 1] = { sub(t, 1, colon - 1), sub(t, colon + 1), styles[i] }
      end
    end
    if #entries == 0 then
      job.result.warnings = job.result.warnings + 1
      add_block_raw(job, cur, line)
      return
    end
    if bad then job.result.warnings = job.result.warnings + 1 end
    local exact = not bad and Codec.data_line(entries) == line
    cur.line_index = cur.line_index + 1
    for i = 1, #entries do
      local e = entries[i]
      cur.data[e[1]] = e[2]
      add_meta(job, cur, 1, cur.line_index, e[1], e[2], nil, nil, e[3], (i == 1 and not exact) and line or nil)
    end
    if not exact then job.result.raw_lines = job.result.raw_lines + 1 end
  elseif kind == 'USER' and cur then
    if #tokens < 4 or tokens[2] == '' then
      job.result.warnings = job.result.warnings + 1
      add_block_raw(job, cur, line)
      return
    end
    local u = {
      tag = tokens[2], value = tokens[3], flags = tokens[4],
      extra = starts[5] and sub(line, starts[5]) or nil,
      quote = styles[2] + 3 * styles[3],
    }
    local exact = styles[4] == 0 and Codec.user_line(u) == line
    cur.line_index = cur.line_index + 1
    add_meta(job, cur, 2, cur.line_index, u.tag, u.value, u.flags, u.extra, u.quote, (not exact) and line or nil)
    if not exact then job.result.raw_lines = job.result.raw_lines + 1 end
  else
    -- Unknown record, or DATA/USER before the first FILE: keep for export only.
    job.result.warnings = job.result.warnings + 1
    if cur then add_block_raw(job, cur, line) else add_compat(job, line) end
  end
end

local function stage_parse(job, deadline)
  local file = job.file
  local count = 0
  while true do
    local raw = file:read('L')
    if raw == nil then
      file:close(); job.file = nil
      finalize_current(job)
      local ok, err = flush(job, true)
      if not ok then return fail(job, err) end
      job.stage = 'merge'
      job.merge_from = 1
      return 'running'
    end
    job.bytes = job.bytes + #raw
    job.line_number = job.line_number + 1
    local line = raw
    if sub(line, -1) == '\n' then
      line = sub(line, 1, -2)
      if sub(line, -1) == '\r' then
        line = sub(line, 1, -2)
        job.result.crlf_lines = job.result.crlf_lines + 1
      else
        job.result.lf_lines = job.result.lf_lines + 1
      end
    end
    if job.line_number == 1 and sub(line, 1, 3) == '\239\187\191' then
      line = sub(line, 4)
      job.has_bom = true
    end
    handle_line(job, line)
    count = count + 1
    if count % 64 == 0 then
      local ok, err = flush(job, false)
      if not ok then return fail(job, err) end
      if clock() >= deadline then return 'running' end
    end
  end
end

-- A foreign catalog already has typed file and metadata rows. Feed them into
-- the same staging, verification and publishing steps as a REAPER FileList.
local function stage_records(job, deadline)
  repeat
    local rows, done = job.records:fetch(64)
    if not rows then return fail(job, done) end
    for _, row in ipairs(rows) do
      job.records_read = (job.records_read or 0) + 1
      local file, metadata = job.records:convert(row, job.seq + 1)
      if file then
        job.seq = job.seq + 1
        job.files[#job.files + 1] = file
        for _, entry in ipairs(metadata) do job.meta[#job.meta + 1] = entry end
        local r = job.result
        r.files = r.files + 1
        r.media_files = r.media_files + file[3]
        r.metadata = r.metadata + #metadata
      else
        job.result.warnings = job.result.warnings + 1
      end
    end
    local ok, err = flush(job, done)
    if not ok then return fail(job, err) end
    if done then
      job.records:close()
      job.records = nil
      if job.result.media_files == 0 then return fail(job, 'No supported media paths found') end
      job.stage = 'verify'
      return 'running'
    end
  until clock() >= deadline
  return 'running'
end

local function stage_merge(job, deadline)
  local db = job.db
  while job.merge_from <= job.seq do
    local a, b = job.merge_from, job.merge_from + MERGE_CHUNK - 1
    local ok, err = db:transaction(function(tx)
      return merge_range(job, tx, a, b)
    end)
    if not ok then return fail(job, err) end
    job.merge_from = b + 1
    if clock() >= deadline then return 'running' end
  end
  job.stage = 'verify'
  return 'running'
end

local function stage_verify(job)
  local db = job.db
  local r = job.result
  local id = job.library_id
  local members = db:value('SELECT count(*) FROM library_files WHERE library_id = ?', { id })
  local meta = db:value('SELECT count(*) FROM metadata WHERE member_id IN (SELECT id FROM library_files WHERE library_id = ?)', { id })
  local roots = db:value('SELECT count(*) FROM library_roots WHERE library_id = ?', { id })
  local compat = db:value('SELECT count(*) FROM compat_lines WHERE library_id = ?', { id })
  if members ~= r.files or meta ~= r.metadata or roots ~= r.roots or compat ~= r.compat_lines then
    return fail(job, string.format('verification failed: files %s/%s, metadata %s/%s, roots %s/%s, compat %s/%s',
      tostring(members), r.files, tostring(meta), r.metadata, tostring(roots), r.roots, tostring(compat), r.compat_lines))
  end
  job.stage = 'finalize'
  return 'running'
end

-- The only step that changes what users see: one short transaction.
local function stage_finalize(job)
  local db = job.db
  local r = job.result
  local id = job.library_id
  local line_ending = (r.lf_lines > r.crlf_lines) and '\n' or '\r\n'
  local replaced, err = db:transaction(function(tx)
    local old = tx:first("SELECT id, sort_order FROM libraries WHERE name = ? AND state = 'ready'", { job.name })
    if old == nil then return nil, 'catalog read failed' end
    if old and not job.opts.replace then return nil, 'name_exists' end
    local sort_order = old and old[2] or nil
    if old then
      local ok, e = tx:run("UPDATE libraries SET state = 'deleting', name = ? WHERE id = ?",
        { { hidden_name('deleting', old[1]), old[1] } })
      if not ok then return nil, e end
    end
    local ok, e = tx:run([[UPDATE libraries SET name = ?, state = 'ready', line_ending = ?, has_bom = ?,
        next_seq = ?, modified_at = ?, sort_order = coalesce(?, sort_order) WHERE id = ?]],
      { { job.name, line_ending, job.has_bom and 1 or 0, job.seq + 1, Schema.now_text(), sort_order, id, n = 7 } })
    if not ok then return nil, e end
    return old and old[1] or 0
  end)
  if replaced == nil then return fail(job, err) end
  db:exec(job.sql.drop_stage)
  db:exec('PRAGMA synchronous=FULL;')
  r.library_id = id
  r.replaced_library_id = replaced ~= 0 and replaced or nil
  r.mixed_line_endings = r.lf_lines > 0 and r.crlf_lines > 0
  job.stage = 'done'
  job.status = 'done'
  return 'done'
end

function M.step(job, budget)
  if job.status ~= 'running' then return job.status end
  local deadline = clock() + (budget or 0.008)
  local ok, result = pcall(function()
    while job.status == 'running' do
      local status
      local stage, t0 = job.stage, clock()
      if stage == 'open' then status = stage_open(job)
      elseif stage == 'parse' then status = stage_parse(job, deadline)
      elseif stage == 'records' then status = stage_records(job, deadline)
      elseif stage == 'merge' then status = stage_merge(job, deadline)
      elseif stage == 'verify' then status = stage_verify(job)
      elseif stage == 'finalize' then status = stage_finalize(job) end
      -- per-stage profile: { total, longest, calls } (seconds)
      local dt = clock() - t0
      local p = job.profile[stage]
      if not p then p = { total = 0, longest = 0, calls = 0 }; job.profile[stage] = p end
      p.total, p.calls = p.total + dt, p.calls + 1
      if dt > p.longest then p.longest = dt end
      if status ~= 'running' or clock() >= deadline then return status end
    end
    return job.status
  end)
  if not ok then return fail(job, result) end
  return result
end

function M.cancel(job)
  return abandon(job, 'cancelled')
end

function M.progress(job)
  local ratio
  if job.stage == 'records' then
    ratio = 0.98 * math.min(1, (job.records_read or 0) / math.max(1, job.total_records or 0))
  elseif job.stage == 'parse' or job.stage == 'open' then
    ratio = job.total_bytes > 0 and (job.bytes / job.total_bytes) * 0.75 or 0
  elseif job.stage == 'merge' then
    ratio = 0.75 + 0.23 * math.min(1, (job.merge_from - 1) / math.max(1, job.seq))
  else
    ratio = job.status == 'done' and 1 or 0.99
  end
  return { stage = job.stage, bytes = job.bytes, total_bytes = job.total_bytes, files = job.result.files, ratio = ratio }
end

-- Parses the lines of ONE FILE block (FILE + its DATA/USER/other lines)
-- exactly like a full import. Returns the staged file row (15 values, see
-- SQL.stage) and its metadata rows, for record-level catalog updates.
function M.parse_block(lines, library_id, seq)
  local job = {
    library_id = library_id, seq = (seq or 1) - 1, files = {}, meta = {}, roots = {}, compat = {},
    current = nil,
    result = { files = 0, media_files = 0, roots = 0, metadata = 0, compat_lines = 0, raw_lines = 0,
               lf_lines = 0, crlf_lines = 0, warnings = 0 },
  }
  for _, line in ipairs(lines or {}) do
    line = tostring(line):gsub('\r$', '')
    handle_line(job, line)
  end
  finalize_current(job)
  if #job.files ~= 1 or #job.roots > 0 or #job.compat > 0 then
    return nil, 'lines are not exactly one FILE block'
  end
  return job.files[1], job.meta
end

-- Runs a whole import synchronously (tests, tools).
function M.run(db, opts)
  local job, err = M.begin(db, opts)
  if not job then return nil, err end
  while M.step(job, 1.0) == 'running' do end
  if job.status ~= 'done' then return nil, job.error or job.status end
  return job.result
end

return M
