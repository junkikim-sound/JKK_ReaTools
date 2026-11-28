-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/filelist_export.lua

Purpose
  Cooperative export of one catalog library to a .ReaperFileList that REAPER's
  Media Explorer can read. Lines come out in the original record order (seq);
  each line is re-serialized from its tokens or, when the import recorded that
  this would not be byte-identical, written verbatim from raw_line.

  The file is written to "<dest>.jkk_export.tmp" and renamed into place only
  after it is complete, so a failure never leaves a partial export behind.

Public API
  local Export = require('database.sqlite.filelist_export')
  local job, err = Export.begin(db, library_id, dest_path, { replace = false })
  local status = Export.step(job, budget_seconds)   -- 'running' | 'done' | 'failed' | 'cancelled'
  Export.cancel(job)
  Export.run(db, library_id, dest_path, opts) -> result | nil, err   (synchronous)
  job.result -> { files, lines, bytes }
]]

local Codec = require('database.sqlite.filelist_codec')

local M = {}

local PAGE = 2000

local function clock()
  if reaper and reaper.time_precise then return reaper.time_precise() end
  return os.clock()
end

local function file_exists(path)
  local f = io.open(path, 'rb')
  if f then f:close(); return true end
  return false
end

local MEMBER_SQL = [[
SELECT lf.seq, coalesce(lf.path_override, f.path), lf.path_quote, lf.size_raw, lf.unknown_raw,
       lf.mtime_raw, lf.extra_raw, lf.raw_line,
       m.ordinal, m.kind, m.line, k.key, m.value, m.flags, m.extra, m.quote, m.raw_line
FROM library_files lf
JOIN files f ON f.id = lf.file_id
LEFT JOIN metadata m ON m.member_id = lf.id
LEFT JOIN meta_keys k ON k.id = m.key_id
WHERE lf.library_id = ?]]
local MEMBER_ORDER = '\nORDER BY lf.seq, m.ordinal'
-- Overrides only preserve spelling within the catalog's path identity.
local NORMAL_PATH = "lower(replace(f.path, char(92), '/'))"

function M.folder_filter(library_id, prefix, include_folder)
  if not prefix then return '', {library_id} end
  -- '/' and '0' are adjacent in binary order. The range includes exactly
  -- the paths beginning with the slash-terminated folder prefix.
  local match = NORMAL_PATH .. ' >= ?2 AND ' .. NORMAL_PATH .. ' < ?3'
  local params = {library_id, prefix, prefix:sub(1,-2) .. '0'}
  if include_folder then
    match = '(' .. match .. ') OR ' .. NORMAL_PATH .. ' = ?4'
    params[4] = prefix:sub(1,-2)
  end
  return ' AND (' .. match .. ')', params
end

local function fail(job, err)
  if job.status == 'running' then
    if job.cursor then job.cursor:close(); job.cursor = nil end
    if job.out then job.out:close(); job.out = nil end
    if job.tmp_path then os.remove(job.tmp_path) end
    if job.db.tx_depth > 0 then job.db:rollback() end
    job.status = 'failed'
    job.error = tostring(err)
  end
  return job.status
end

function M.begin(db, library_id, dest_path, opts)
  opts = opts or {}
  if type(dest_path) ~= 'string' or dest_path == '' then return nil, 'missing_destination' end
  if file_exists(dest_path) and not opts.replace then return nil, 'destination_exists' end
  local lib, err = db:first('SELECT line_ending, has_bom FROM libraries WHERE id = ?', { library_id })
  if lib == nil then return nil, err end
  if lib == false then return nil, 'library_not_found' end
  -- Lines outside FILE blocks (PATH + compat) are few; load them up front.
  local others, oerr = db:rows([[
SELECT seq, 1, path, quote, raw_line FROM library_roots WHERE library_id = ?1
UNION ALL
SELECT seq, 2, NULL, NULL, raw_line FROM compat_lines WHERE library_id = ?1
ORDER BY 1]], { library_id })
  if not others then return nil, oerr end
  -- Snapshot read: a read transaction keeps the export consistent with itself.
  local ok, berr = db:begin('DEFERRED')
  if not ok then return nil, berr end
  local cursor, cerr = db:cursor(MEMBER_SQL .. MEMBER_ORDER, { library_id })
  if not cursor then db:rollback(); return nil, cerr end
  local tmp_path = dest_path .. '.jkk_export.tmp'
  local out = io.open(tmp_path, 'wb')
  if not out then cursor:close(); db:rollback(); return nil, 'cannot_write_destination' end
  local job = {
    db = db, library_id = library_id, dest_path = dest_path, tmp_path = tmp_path, opts = opts,
    eol = lib[1] or '\r\n', status = 'running', cursor = cursor, out = out,
    others = others, other_index = 1, pending = nil, buffer = {}, buffered = 0,
    result = { files = 0, lines = 0, bytes = 0 },
  }
  if lib[2] == 1 then job.buffer[1] = '\239\187\191'; job.buffered = 1 end
  return job
end

local function emit(job, line)
  local n = job.buffered + 1
  job.buffer[n] = line
  job.buffer[n + 1] = job.eol
  job.buffered = n + 1
  job.result.lines = job.result.lines + 1
  if job.buffered >= 4096 then
    local text = table.concat(job.buffer, '', 1, job.buffered)
    job.out:write(text)
    job.result.bytes = job.result.bytes + #text
    job.buffer, job.buffered = {}, 0
  end
end

-- Emits PATH/compat lines whose seq comes before `seq` (nil = all remaining).
local function emit_others_before(job, seq)
  local others = job.others
  while job.other_index <= #others do
    local o = others[job.other_index]
    if seq and o[1] > seq then return end
    if o[5] then emit(job, o[5])
    elseif o[2] == 1 then emit(job, Codec.path_line(o[3], o[4]))
    end
    job.other_index = job.other_index + 1
  end
end

-- Serializes one FILE block from its joined rows (all rows share one seq).
local function block_lines(rows, sink)
  local head = rows[1]
  if head[8] then
    sink(head[8])
  else
    sink(Codec.file_line({
      path = head[2], path_quote = head[3], size_raw = head[4], unknown_raw = head[5],
      mtime_raw = head[6], extra_raw = head[7],
    }))
  end
  local i = 1
  while i <= #rows do
    local r = rows[i]
    local kind = r[10]
    if kind == nil then break end -- file without metadata (LEFT JOIN null row)
    local line_index = r[11]
    if r[17] then
      sink(r[17])
      -- skip the other entries of the same line
      i = i + 1
      while i <= #rows and rows[i][11] == line_index do i = i + 1 end
    elseif kind == 1 then
      local entries = {}
      while i <= #rows and rows[i][11] == line_index and rows[i][10] == 1 do
        local d = rows[i]
        entries[#entries + 1] = { d[12], d[13], d[16] }
        i = i + 1
      end
      sink(Codec.data_line(entries))
    elseif kind == 2 then
      sink(Codec.user_line({ tag = r[12], value = r[13], flags = r[14], extra = r[15], quote = r[16] }))
      i = i + 1
    else
      i = i + 1 -- kind 0 always carries raw_line; defensive
    end
  end
end

local function emit_block(job, rows)
  emit_others_before(job, rows[1][1])
  block_lines(rows, function(line) emit(job, line) end)
  job.result.files = job.result.files + 1
end

-- The exact lines (no line endings) a full export writes for one member.
function M.member_lines(db, member_id)
  local rows, err = db:rows(MEMBER_SQL:gsub('WHERE lf.library_id = %?', 'WHERE lf.id = ?') .. MEMBER_ORDER, { member_id })
  if not rows then return nil, err end
  if #rows == 0 then return nil, 'member not found' end
  local out = {}
  block_lines(rows, function(line) out[#out + 1] = line end)
  return out
end

-- Every line of a library in file order (no line endings), pulled lazily
-- from SQL: the same lines a full export writes. Used as the Rescan source
-- so Rescan does not read the .ReaperFileList. Returns iterator, close().
function M.line_iterator(db, library_id, folder_prefix, paths_only)
  local others = db:rows([[
SELECT seq, 1, path, quote, raw_line FROM library_roots WHERE library_id = ?1
UNION ALL
SELECT seq, 2, NULL, NULL, raw_line FROM compat_lines WHERE library_id = ?1
ORDER BY 1]], { library_id })
  if not others then return nil, 'cannot read library roots' end
  local sql = MEMBER_SQL
  if paths_only then
    sql = [[SELECT lf.seq, coalesce(lf.path_override, f.path), lf.path_quote,
      lf.size_raw, lf.unknown_raw, lf.mtime_raw, lf.extra_raw, lf.raw_line
      FROM library_files lf JOIN files f ON f.id = lf.file_id WHERE lf.library_id = ?]]
  end
  local where, params = M.folder_filter(library_id, folder_prefix, true)
  local cursor, cerr = db:cursor(sql .. where .. (paths_only and ' ORDER BY lf.seq' or MEMBER_ORDER), params)
  if not cursor then return nil, cerr end
  local queue, qi, finished = {}, 1, false
  local other_i, pending = 1, nil
  local function push(line) queue[#queue + 1] = line end
  local function flush_others(seq)
    while other_i <= #others do
      local o = others[other_i]
      if seq and o[1] > seq then return end
      if o[5] then push(o[5]) elseif o[2] == 1 then push(Codec.path_line(o[3], o[4])) end
      other_i = other_i + 1
    end
  end
  local function emit(rows)
    flush_others(rows[1][1])
    block_lines(rows, push)
  end
  return function()
    while qi > #queue do
      queue, qi = {}, 1
      if finished then return nil end
      local rows, done = cursor:fetch(2000)
      if not rows then error('reading library failed: ' .. tostring(done)) end
      for _, r in ipairs(rows) do
        if pending and pending[1][1] ~= r[1] then emit(pending); pending = nil end
        pending = pending or {}
        pending[#pending + 1] = r
      end
      if done then
        if pending then emit(pending); pending = nil end
        flush_others(nil)
        finished = true
      end
    end
    local line = queue[qi]
    qi = qi + 1
    return line
  end, function() cursor:close() end
end

local function finish(job)
  emit_others_before(job, nil)
  if job.buffered > 0 then
    local text = table.concat(job.buffer, '', 1, job.buffered)
    job.out:write(text)
    job.result.bytes = job.result.bytes + #text
  end
  local ok = job.out:close()
  job.out = nil
  job.db:rollback() -- end the read snapshot
  if not ok then return fail(job, 'write failed') end
  if file_exists(job.dest_path) then
    if not job.opts.replace then return fail(job, 'destination_exists') end
    -- opts.keep_previous: keep the replaced file there (overwriting an older one)
    local backup = job.opts.keep_previous or (job.dest_path .. '.jkk_export_old')
    os.remove(backup)
    local rok, rerr = os.rename(job.dest_path, backup)
    if not rok then return fail(job, rerr) end
    local nok, nerr = os.rename(job.tmp_path, job.dest_path)
    if not nok then os.rename(backup, job.dest_path); return fail(job, nerr) end
    if not job.opts.keep_previous then os.remove(backup) end
  else
    local rok, rerr = os.rename(job.tmp_path, job.dest_path)
    if not rok then return fail(job, rerr) end
  end
  job.status = 'done'
  return 'done'
end

function M.step(job, budget)
  if job.status ~= 'running' then return job.status end
  local deadline = clock() + (budget or 0.008)
  local ok, result = pcall(function()
    while true do
      local rows, done = job.cursor:fetch(PAGE)
      if not rows then return fail(job, done or 'read failed') end
      local i = 1
      local block = job.pending
      while i <= #rows do
        local r = rows[i]
        if block and block[1][1] ~= r[1] then
          emit_block(job, block)
          block = nil
        end
        block = block or {}
        block[#block + 1] = r
        i = i + 1
      end
      job.pending = block
      if done then
        job.cursor = nil
        if job.pending then emit_block(job, job.pending); job.pending = nil end
        return finish(job)
      end
      if clock() >= deadline then return 'running' end
    end
  end)
  if not ok then
    if job.db.tx_depth > 0 then job.db:rollback() end
    return fail(job, result)
  end
  return result
end

function M.cancel(job)
  if job.status ~= 'running' then return job.status end
  if job.cursor then job.cursor:close(); job.cursor = nil end
  if job.out then job.out:close(); job.out = nil end
  os.remove(job.tmp_path)
  if job.db.tx_depth > 0 then job.db:rollback() end
  job.status = 'cancelled'
  return job.status
end

function M.run(db, library_id, dest_path, opts)
  local job, err = M.begin(db, library_id, dest_path, opts)
  if not job then return nil, err end
  while M.step(job, 1.0) == 'running' do end
  if job.status ~= 'done' then return nil, job.error or job.status end
  return job.result
end

return M
