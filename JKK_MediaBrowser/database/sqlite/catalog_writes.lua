-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/catalog_writes.lua

Record-level changes to one catalog library, expressed in .ReaperFileList
lines so every change is parsed by the same code as a full import
(filelist_import.parse_block). Used for metadata edits and to apply a
finished Rescan / PATH edit without re-importing the whole FileList.

All functions expect the caller to hold a transaction (db:transaction).

Public API
  local W = require('database.sqlite.catalog_writes')
  W.member_by_path(db, library_id, path)            -> member_id | nil (exact FileList spelling)
  W.replace_member(db, member_id, lines)            -> true | nil, err   (same path; new FILE/DATA/USER lines)
  W.append_member(db, library_id, lines, rule)      -> member_id | nil, err   (new FILE block at the end)
  W.delete_members(db, member_ids)                  -> true | nil, err   (also removes unreferenced files rows)
  W.add_root(db, library_id, path)                  -> true | nil, err   (PATH line at the end)
  W.remove_roots(db, library_id, paths)             -> removed count | nil, err
  W.bump_export(db, library_id)                     -> generation   (FileList must be re-exported)
  W.export_state(db, library_id)                    -> generation, exported_generation
  W.mark_exported(db, library_id, generation)
]]

local Import = require('database.sqlite.filelist_import')
local Schema = require('database.sqlite.schema')

local M = {}

local function meta_get(db, key) return db:value('SELECT value FROM meta WHERE key = ?', { key }) end
local function meta_set(db, key, value)
  return db:run('INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    { { key, tostring(value) } })
end

function M.member_by_path(db, library_id, path)
  -- through the files path-identity index, then the exact FileList spelling
  local rule = Schema.path_rule(db)
  return db:value('SELECT lf.id FROM files f JOIN library_files lf ON lf.file_id = f.id WHERE '
    .. Schema.path_key_sql(rule, 'f.path') .. ' = ' .. Schema.path_key_sql(rule, '?2')
    .. ' AND lf.library_id = ?1 AND coalesce(lf.path_override, f.path) = ?2 ORDER BY lf.seq LIMIT 1', { library_id, path })
end

local function insert_metadata(db, member_id, metas)
  if #metas == 0 then return true end
  -- key dictionary (schema v3): new DATA keys / USER tags get an id first
  local keys, seen = {}, {}
  for _, m in ipairs(metas) do
    local key = m[5]
    if key ~= nil and not seen[key] then seen[key] = true; keys[#keys + 1] = { key } end
  end
  local kok, kerr = db:run('INSERT OR IGNORE INTO meta_keys(key) VALUES(?)', keys)
  if not kok then return nil, kerr end
  local rows = {}
  for i, m in ipairs(metas) do
    -- staged meta row: seq, ordinal, kind, line, key, value, flags, extra, quote, raw_line
    rows[i] = { member_id, m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9], m[10], n = 10 }
  end
  return db:run('INSERT INTO metadata(member_id, ordinal, kind, line, key_id, value, flags, extra, quote, raw_line) VALUES(?,?,?,?,(SELECT id FROM meta_keys WHERE key = ?),?,?,?,?,?)', rows)
end

function M.replace_member(db, member_id, lines)
  local cur = db:first([[SELECT lf.library_id, lf.seq, f.path, f.id FROM library_files lf JOIN files f ON f.id = lf.file_id
    WHERE lf.id = ?]], { member_id })
  if not cur then return nil, 'member not found: ' .. tostring(member_id) end
  local row, metas = Import.parse_block(lines, cur[1], cur[2])
  if not row then return nil, metas end
  local rule = Schema.path_rule(db)
  local same = db:value('SELECT ' .. Schema.path_key_sql(rule, '?1') .. ' = ' .. Schema.path_key_sql(rule, '?2'), { row[2], cur[3] })
  if same ~= 1 then return nil, 'record path changed: ' .. tostring(row[2]) end
  -- row: seq, path, is_media, path_quote, size, size_raw, unknown_raw, mtime, mtime_raw,
  --      extra_raw, raw_line, sample_rate, channels, bit_depth, duration
  local ok, err = db:run([[UPDATE library_files SET path_override = CASE WHEN ?1 <> ?2 THEN ?1 END,
      path_quote = ?3, size = ?4, size_raw = ?5, unknown_raw = ?6, mtime = ?7, mtime_raw = ?8, extra_raw = ?9,
      raw_line = ?10, sample_rate = ?11, channels = ?12, bit_depth = ?13, duration = ?14 WHERE id = ?15]],
    { { row[2], cur[3], row[4], row[5], row[6], row[7], row[8], row[9], row[10], row[11], row[12], row[13], row[14], row[15], member_id, n = 15 } })
  if not ok then return nil, err end
  ok, err = db:run('DELETE FROM metadata WHERE member_id = ?', { { member_id } })
  if not ok then return nil, err end
  ok, err = insert_metadata(db, member_id, metas)
  if not ok then return nil, err end
  return true
end

function M.append_member(db, library_id, lines)
  local seq = db:value('SELECT next_seq FROM libraries WHERE id = ?', { library_id })
  if not seq then return nil, 'library not found' end
  local row, metas = Import.parse_block(lines, library_id, seq)
  if not row then return nil, metas end
  local rule = Schema.path_rule(db)
  local key = Schema.path_key_sql(rule, 'path')
  local ok, err = db:run('INSERT INTO files(path, is_media) VALUES(?, ?) ON CONFLICT(' .. key .. ') DO NOTHING', { { row[2], row[3] } })
  if not ok then return nil, err end
  local file = db:first('SELECT id, path FROM files WHERE ' .. key .. ' = ' .. Schema.path_key_sql(rule, '?1'), { row[2] })
  if not file then return nil, 'files row missing for ' .. tostring(row[2]) end
  ok, err = db:run([[INSERT INTO library_files(library_id, file_id, seq, path_override, path_quote, size, size_raw,
      unknown_raw, mtime, mtime_raw, extra_raw, raw_line, sample_rate, channels, bit_depth, duration)
    VALUES(?, ?, ?, CASE WHEN ?4 <> ?5 THEN ?4 END, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)]],
    { { library_id, file[1], seq, row[2], file[2], row[4], row[5], row[6], row[7], row[8], row[9], row[10], row[11],
        row[12], row[13], row[14], row[15], n = 17 } })
  if not ok then return nil, err end
  local member_id = db:value('SELECT id FROM library_files WHERE library_id = ? AND seq = ?', { library_id, seq })
  ok, err = insert_metadata(db, member_id, metas)
  if not ok then return nil, err end
  ok, err = db:run('UPDATE libraries SET next_seq = ?, modified_at = ? WHERE id = ?', { { seq + 1, Schema.now_text(), library_id } })
  if not ok then return nil, err end
  return member_id
end

function M.delete_members(db, member_ids)
  if #member_ids == 0 then return true end
  local parts = {}
  for i, id in ipairs(member_ids) do parts[i] = tostring(math.tointeger(id) or 0) end
  local list = '[' .. table.concat(parts, ',') .. ']'
  local ok, err = db:exec('CREATE TEMP TABLE IF NOT EXISTS jkk_del_files(id INTEGER PRIMARY KEY); DELETE FROM temp.jkk_del_files;')
  if not ok then return nil, err end
  ok, err = db:run('INSERT OR IGNORE INTO temp.jkk_del_files(id) SELECT file_id FROM library_files WHERE id IN (SELECT value FROM json_each(?1))', { { list } })
  if not ok then return nil, err end
  ok, err = db:run('DELETE FROM library_files WHERE id IN (SELECT value FROM json_each(?1))', { { list } })
  if not ok then return nil, err end
  ok, err = db:exec([[DELETE FROM files WHERE id IN (SELECT id FROM temp.jkk_del_files)
    AND NOT EXISTS (SELECT 1 FROM library_files lf WHERE lf.file_id = files.id); DELETE FROM temp.jkk_del_files;]])
  if not ok then return nil, err end
  return true
end

function M.add_root(db, library_id, path)
  local seq = db:value('SELECT next_seq FROM libraries WHERE id = ?', { library_id })
  if not seq then return nil, 'library not found' end
  local ok, err = db:run('INSERT INTO library_roots(library_id, seq, path, quote, raw_line) VALUES(?, ?, ?, 1, NULL)',
    { { library_id, seq, path } })
  if not ok then return nil, err end
  return db:run('UPDATE libraries SET next_seq = ?, modified_at = ? WHERE id = ?', { { seq + 1, Schema.now_text(), library_id } })
end

-- Removes PATH rows matching like db_editor.normal(): '\' -> '/', trailing
-- '/' stripped, lower-case.
local NORMAL = "lower(rtrim(replace(%s, char(92), '/'), '/'))"
function M.remove_roots(db, library_id, paths)
  local removed = 0
  for _, p in ipairs(paths) do
    local before = db:value('SELECT count(*) FROM library_roots WHERE library_id = ?', { library_id })
    local ok, err = db:run('DELETE FROM library_roots WHERE library_id = ?1 AND ' ..
      NORMAL:format('path') .. ' = ' .. NORMAL:format('?2'), { { library_id, p } })
    if not ok then return nil, err end
    removed = removed + (before - (db:value('SELECT count(*) FROM library_roots WHERE library_id = ?', { library_id }) or before))
  end
  return removed
end

-- Keep member IDs and metadata. A shared files row can still be used by
-- other libraries, so only this library's membership moves to the new path.
function M.rename_root(db, library_id, old, new)
  local rule = Schema.path_rule(db)
  local function fold(column) return rule == 'exact' and column or 'lower(' .. column .. ')' end
  local function within(column, parameter)
    return fold('substr(' .. column .. ', 1, length(' .. parameter .. '))') .. ' = ' .. fold(parameter)
  end
  local root_path = "rtrim(replace(path, char(92), '/'), '/') || '/'"
  local from, to = old:gsub('/+$', '') .. '/', new:gsub('/+$', '') .. '/'
  local registered, err = db:value('SELECT count(*) FROM library_roots WHERE library_id = ?1 AND '
    .. fold('(' .. root_path .. ')') .. ' = ' .. fold('?2'), { library_id, from })
  if registered == nil then return nil, err end
  if registered == 0 then return nil, 'Source folder is no longer registered' end
  local members = [[
    SELECT lf.id, lf.file_id, f.is_media, replace(coalesce(lf.path_override, f.path), char(92), '/') AS p
    FROM library_files lf JOIN files f ON f.id = lf.file_id WHERE lf.library_id = ?1]]
  if (rule == 'exact' and from ~= to) or (rule ~= 'exact' and from:lower() ~= to:lower()) then
    local collision
    collision, err = db:value('SELECT EXISTS(SELECT 1 FROM library_roots WHERE library_id = ?1 AND '
      .. within(root_path, '?2') .. ' AND NOT (' .. within(root_path, '?3') .. '))'
      .. ' OR EXISTS(SELECT 1 FROM (' .. members .. ') WHERE ' .. within('p', '?2')
      .. ' AND NOT (' .. within('p', '?3') .. '))', { library_id, to, from })
    if collision == nil then return nil, err end
    if collision ~= 0 then return nil, 'The destination folder already has paths in this database' end
  end

  local ok
  ok, err = db:exec([[CREATE TEMP TABLE jkk_folder_rename(
    id INTEGER PRIMARY KEY, old_file_id INTEGER, is_media INTEGER, path TEXT)]])
  if not ok then return nil, err end
  ok, err = db:run('INSERT INTO temp.jkk_folder_rename SELECT id, file_id, is_media, ?3 || substr(p, length(?2) + 1)'
    .. ' FROM (' .. members .. ') WHERE ' .. within('p', '?2'), { { library_id, from, to } })
  if not ok then return nil, err end
  local count
  count, err = db:value('SELECT count(*) FROM temp.jkk_folder_rename')
  if count == nil then return nil, err end
  local function key(column) return Schema.path_key_sql(rule, column) end
  ok, err = db:exec('INSERT INTO files(path, is_media) SELECT path, is_media FROM temp.jkk_folder_rename WHERE true'
    .. ' ON CONFLICT(' .. key('path') .. ') DO NOTHING')
  if not ok then return nil, err end
  ok, err = db:exec([[UPDATE library_files AS lf
    SET file_id = f.id, path_override = CASE WHEN f.path <> r.path THEN r.path END, raw_line = NULL
    FROM temp.jkk_folder_rename r JOIN files f ON ]] .. key('f.path') .. ' = ' .. key('r.path') .. ' WHERE lf.id = r.id')
  if not ok then return nil, err end
  ok, err = db:run('UPDATE library_roots SET path = CASE WHEN ' .. fold('(' .. root_path .. ')')
    .. ' = ' .. fold('?2') .. ' THEN ?4 ELSE rtrim(?3 || substr(' .. root_path
    .. ", length(?2) + 1), '/') END, raw_line = NULL WHERE library_id = ?1 AND "
    .. within(root_path, '?2'), { { library_id, from, to, new } })
  if not ok then return nil, err end
  ok, err = db:exec([[DELETE FROM files WHERE id IN (SELECT old_file_id FROM temp.jkk_folder_rename)
    AND NOT EXISTS (SELECT 1 FROM library_files WHERE file_id = files.id);
    DROP TABLE temp.jkk_folder_rename;]])
  if not ok then return nil, err end
  ok, err = db:run('UPDATE libraries SET modified_at = ? WHERE id = ?', { { Schema.now_text(), library_id } })
  if not ok then return nil, err end
  ok, err = meta_set(db, 'export_gen:' .. library_id, M.export_state(db, library_id) + 1)
  if not ok then return nil, err end
  return count
end

function M.export_state(db, library_id)
  local gen = tonumber(meta_get(db, 'export_gen:' .. library_id)) or 0
  local done = tonumber(meta_get(db, 'export_done:' .. library_id)) or 0
  return gen, done
end

function M.bump_export(db, library_id)
  local gen = M.export_state(db, library_id) + 1
  meta_set(db, 'export_gen:' .. library_id, gen)
  return gen
end

function M.mark_exported(db, library_id, generation)
  return meta_set(db, 'export_done:' .. library_id, generation)
end

M.meta_get, M.meta_set = meta_get, meta_set
return M
