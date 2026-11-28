-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/catalog.lua

Purpose
  Opens (or creates) the JKK SQLite catalog and owns library-level operations.
  The catalog lives in the JKK private user_data folder and is separate from
  the old experimental catalog.sqlite3, which is never opened or modified.

  Deleting a library only removes catalog rows. Audio files are never touched.
  A delete is instant (the library is hidden: state 'deleting'); the rows are
  reclaimed by purge_step() in small transactions. Libraries left 'importing'
  by a crash are hidden the same way when the catalog is opened.

Public API
  local Catalog = require('database.sqlite.catalog')
  Catalog.FILENAME                               -> 'jkk_catalog_v1.sqlite3'
  Catalog.available()                            -> true | false, reason
  local cat, err = Catalog.open(private_dir, { create = true, path = optional_full_path })
  cat.db                                          -> bridge database
  cat:list_libraries()                            -> { {id, name, sort_order, files, media_files, roots, origin_kind}, ... }
  cat:library_by_name(name)                       -> library | nil
  cat:create_library(name)                        -> id | nil, err ('invalid_name' | 'name_exists')
  cat:rename_library(id, new_name)                -> true | nil, err
  cat:delete_library(id)                          -> true | nil, err   (instant; purge reclaims rows)
  cat:purge_step(budget_seconds)                  -> more_work_remaining (bool) | nil, err
  cat:purge_all()                                 -> true | nil, err
  cat:integrity_check()                           -> 'ok' | message
  cat:backup(dest_path)                           -> true | nil, err
  cat:close()
]]

local Bridge = require('database.sqlite.bridge')
local Schema = require('database.sqlite.schema')

local M = {}
M.FILENAME = 'jkk_catalog_v1.sqlite3'

local Catalog = {}
Catalog.__index = Catalog

function M.available()
  local info, reason = Bridge.runtime()
  if info then return true end
  return false, reason
end

local function join(dir, name)
  local sep = package.config:sub(1, 1)
  if dir:sub(-1) == '/' or dir:sub(-1) == '\\' then return dir .. name end
  return dir .. sep .. name
end

function M.open(private_dir, opts)
  opts = opts or {}
  local path = opts.path or join(private_dir, M.FILENAME)
  local db, err = Bridge.open(path, { create = opts.create ~= false, readonly = opts.readonly })
  if not db then return nil, err end
  local version, serr = Schema.ensure(db, { readonly = opts.readonly,
    checkpoint = opts.migrate_checkpoint, on_migrate = opts.on_migrate })
  if not version then db:close(); return nil, serr end
  if not opts.readonly then
    -- An import that never finished (crash, REAPER closed) stays hidden and is purged.
    db:run("UPDATE libraries SET state = 'deleting' WHERE state = 'importing'", nil)
  end
  return setmetatable({ db = db, path = path, schema_version = version }, Catalog)
end

local function clean_name(name)
  name = tostring(name or ''):match('^%s*(.-)%s*$')
  if name == '' or name:find('[%c]') then return nil end
  return name
end

function Catalog:list_libraries()
  local rows, err = self.db:rows([[
SELECT l.id, l.name, l.sort_order, l.origin_kind,
       (SELECT count(*) FROM library_files lf WHERE lf.library_id = l.id),
       (SELECT count(*) FROM library_files lf JOIN files f ON f.id = lf.file_id
         WHERE lf.library_id = l.id AND f.is_media = 1),
       (SELECT count(*) FROM library_roots r WHERE r.library_id = l.id)
FROM libraries l WHERE l.state = 'ready' ORDER BY l.sort_order, l.id]])
  if not rows then return nil, err end
  local out = {}
  for i, r in ipairs(rows) do
    out[i] = { id = r[1], name = r[2], sort_order = r[3], origin_kind = r[4],
               files = r[5], media_files = r[6], roots = r[7] }
  end
  return out
end

function Catalog:library_by_name(name)
  local r = self.db:first("SELECT id, name, sort_order, origin_kind FROM libraries WHERE name = ? AND state = 'ready'", { name })
  if not r then return nil end
  return { id = r[1], name = r[2], sort_order = r[3], origin_kind = r[4] }
end

function Catalog:create_library(name)
  name = clean_name(name)
  if not name then return nil, 'invalid_name' end
  return self.db:transaction(function(db)
    if db:value('SELECT id FROM libraries WHERE name = ?', { name }) then return nil, 'name_exists' end
    local now = Schema.now_text()
    local ok, err = db:run([[INSERT INTO libraries(name, sort_order, created_at, modified_at, origin_kind)
      VALUES(?, (SELECT coalesce(max(sort_order), 0) + 1 FROM libraries), ?, ?, 'new')]], { { name, now, now } })
    if not ok then return nil, err end
    return db:value('SELECT id FROM libraries WHERE name = ?', { name })
  end)
end

function Catalog:rename_library(id, new_name)
  new_name = clean_name(new_name)
  if not new_name then return nil, 'invalid_name' end
  return self.db:transaction(function(db)
    local current = db:value("SELECT name FROM libraries WHERE id = ? AND state = 'ready'", { id })
    if not current then return nil, 'library_not_found' end
    local other = db:value('SELECT id FROM libraries WHERE name = ? AND id <> ?', { new_name, id })
    if other then return nil, 'name_exists' end
    local ok, err = db:run('UPDATE libraries SET name = ?, modified_at = ? WHERE id = ?', { { new_name, Schema.now_text(), id } })
    if not ok then return nil, err end
    return true
  end)
end

-- Hides the library at once; purge_step() later removes its membership,
-- metadata and the files no other library references. Never touches media.
function Catalog:delete_library(id)
  return self.db:transaction(function(db)
    if not db:value("SELECT id FROM libraries WHERE id = ? AND state = 'ready'", { id }) then return nil, 'library_not_found' end
    local hidden = '\1deleting ' .. tostring(id) .. ' ' .. tostring(math.random(1, 999999999))
    local ok, err = db:run("UPDATE libraries SET state = 'deleting', name = ? WHERE id = ?", { { hidden, id } })
    if not ok then return nil, err end
    return true
  end)
end

local PURGE_MEMBERS = 2000

-- Reclaims hidden ('deleting') libraries in small transactions.
-- Returns true while more work remains, false when everything is clean.
function Catalog:purge_step(budget)
  local db = self.db
  if db.tx_depth > 0 then return true end -- another job holds a transaction; try later
  local deadline = (reaper and reaper.time_precise and reaper.time_precise() or os.clock()) + (budget or 0.008)
  local now = function() return reaper and reaper.time_precise and reaper.time_precise() or os.clock() end
  while true do
    local id = db:value("SELECT id FROM libraries WHERE state = 'deleting' ORDER BY id LIMIT 1")
    if not id then return false end
    local finished, err = db:transaction(function(tx)
      local ok, e = tx:exec('CREATE TEMP TABLE IF NOT EXISTS jkk_purge(id INTEGER PRIMARY KEY, file_id INTEGER); DELETE FROM temp.jkk_purge;')
      if not ok then return nil, e end
      ok, e = tx:run('INSERT INTO temp.jkk_purge SELECT id, file_id FROM library_files WHERE library_id = ? LIMIT ' .. PURGE_MEMBERS, { { id } })
      if not ok then return nil, e end
      local n = tx:value('SELECT count(*) FROM temp.jkk_purge')
      if n == 0 then
        ok, e = tx:run('DELETE FROM libraries WHERE id = ?', { { id } }) -- roots and compat lines cascade
        if not ok then return nil, e end
        return 'library_done'
      end
      ok, e = tx:exec([[
DELETE FROM metadata WHERE member_id IN (SELECT id FROM temp.jkk_purge);
DELETE FROM library_files WHERE id IN (SELECT id FROM temp.jkk_purge);
DELETE FROM files WHERE id IN (SELECT file_id FROM temp.jkk_purge)
  AND NOT EXISTS (SELECT 1 FROM library_files lf WHERE lf.file_id = files.id);
DELETE FROM temp.jkk_purge;]])
      if not ok then return nil, e end
      return 'chunk_done'
    end)
    if not finished then return nil, err end
    if now() >= deadline then return true end
  end
end

function Catalog:purge_all()
  while true do
    local more, err = self:purge_step(1.0)
    if more == nil then return nil, err end
    if not more then return true end
  end
end

function Catalog:integrity_check()
  local rows, err = self.db:rows('PRAGMA integrity_check')
  if not rows then return err end
  local fk = self.db:rows('PRAGMA foreign_key_check')
  if fk and #fk > 0 then return 'foreign key violations: ' .. #fk end
  return rows[1] and rows[1][1] or 'no result'
end

function Catalog:backup(dest_path)
  return self.db:backup(dest_path)
end

function Catalog:close()
  return self.db:close()
end

return M
