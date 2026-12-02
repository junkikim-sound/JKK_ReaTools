-- @noindex
--[[
JKK Media Browser
Module: ui/model/sqlite_engine.lua

SQLite engine for BrowserModel (Settings > Database engine = SQLite).
Phase 3b: the JKK .ReaperFileList files stay authoritative. Each loaded
FileList is mirrored into the catalog (user_data/jkk_catalog_v1.sqlite3) and
re-imported when the file changes (size/time/content-sample signature), so
edits and rescans made by the existing FileList code keep working.

The model keeps its public shape:
  model.index.items[id]          lazy (hydrates one member by id)
  #model.index.items             member count of the loaded libraries
  model.index.path_to_items[key] lazy path lookup (Indexer.normalize_path keys)
  model.results                  lazy array: #, [i], ipairs work; rows hydrate on access
Heavy whole-array work goes through BrowserModel helpers (result_index_of,
result_id_at, sort_results, ...) which this module implements with SQL.

Never modifies FileLists, media files or REAPER databases.
]]

local Bridge = require('database.sqlite.bridge')
local Catalog = require('database.sqlite.catalog')
local Import = require('database.sqlite.filelist_import')
local SearchIndex = require('database.sqlite.search_index')
local Query = require('database.sqlite.query')
local ResultSet = require('database.sqlite.result_set')
local Indexer = require('database.search.indexer')
local ColumnConfig = require('database.metadata.column_config')

local M = {}
M.MIN_EXTENSION = { 1, 0, 0 }
M.RESULT_TABLE = 'jkk_results'

local function clock()
  return reaper and reaper.time_precise and reaper.time_precise() or os.clock()
end

local function version_at_least(text, want)
  local a, b, c = tostring(text or ''):match('^(%d+)%.(%d+)%.(%d+)')
  a, b, c = tonumber(a), tonumber(b), tonumber(c)
  if not a then return false end
  if a ~= want[1] then return a > want[1] end
  if b ~= want[2] then return b > want[2] end
  return c >= want[3]
end

-- ReaScript functions database/sqlite/bridge.lua calls. setup/dependencies.lua
-- reports this same check, so the startup preflight and the engine agree.
M.REQUIRED_API = {
  'JKK_SQLite_Version', 'JKK_SQLite_Open', 'JKK_SQLite_Close', 'JKK_SQLite_Error',
  'JKK_SQLite_Exec', 'JKK_SQLite_Prepare', 'JKK_SQLite_Bind', 'JKK_SQLite_Step',
  'JKK_SQLite_Run', 'JKK_SQLite_Backup', 'JKK_SQLite_Finalize',
}

function M.missing_api()
  local missing = {}
  for _, name in ipairs(M.REQUIRED_API) do
    if not (reaper and type(reaper[name]) == 'function') then missing[#missing + 1] = name end
  end
  return missing
end

-- true | false, reason (user-facing English, like other model status text)
function M.check()
  local info, reason = Bridge.runtime(true)
  if not info then
    if reason == 'extension_missing' then return false, 'JKK SQLite extension is not installed' end
    return false, 'SQLite runtime unavailable: ' .. tostring(reason)
  end
  if not version_at_least(info.ext, M.MIN_EXTENSION) then
    return false, 'JKK SQLite extension ' .. tostring(info.ext) .. ' is too old (' ..
      table.concat(M.MIN_EXTENSION, '.') .. ' or newer required; close REAPER and update it)'
  end
  local missing = M.missing_api()
  if #missing > 0 then
    return false, 'JKK SQLite extension is incomplete (missing: ' .. table.concat(missing, ', ') .. ')'
  end
  return true, nil, info
end

local function windows() return package.config:sub(1, 1) == '\\' end

local function checkpoint(model)
  if model._reload_checkpoint then model._reload_checkpoint() end
end

local function file_signature(path)
  local ColdSnapshot = require('storage.cold_snapshot')
  local sig = ColdSnapshot.quick_file_signature and ColdSnapshot.quick_file_signature(path)
  if sig then return sig end
  local f = io.open(path, 'rb')
  if not f then return nil end
  local size = f:seek('end') or 0
  -- No JS_File_Stat: size plus head/tail samples.
  f:seek('set', 0)
  local head = f:read(65536) or ''
  f:seek('set', math.max(0, size - 65536))
  local tail = f:read(65536) or ''
  f:close()
  local h = 2166136261
  for _, s in ipairs({ head, tail }) do
    for i = 1, #s, 7 do h = ((h ~ s:byte(i)) * 16777619) % 4294967296 end
  end
  return string.format('size:%d:%08x', size, h)
end

function M.open_catalog(model)
  if model.sqlite and model.sqlite.catalog then return model.sqlite.catalog end
  local explicit = model.options and model.options.sqlite_catalog_path -- tests / tools
  local dir = nil
  if not explicit then
    local script_dir = model.options and model.options.script_dir
    if not script_dir then return nil, 'script_dir is required for the SQLite engine' end
    dir = require('storage.user_data').prepare(script_dir).dir
  end
  -- A schema upgrade (one time, e.g. v2 -> v3 on ~3M metadata rows) runs in
  -- chunks inside one transaction, with progress on the loading screen.
  local label
  local cat, err = Catalog.open(dir, { create = true, path = explicit,
    on_migrate = function(version)
      if version > 1 then
        label = 'Upgrading SQLite catalog (one time)'
        model.status = label; model._reload_stage = label
        checkpoint(model)
      end
    end,
    migrate_checkpoint = function(ratio)
      if label then
        model.status = string.format('%s %d%%', label, math.floor(math.min(1, ratio) * 100))
        model._reload_stage = model.status
      end
      checkpoint(model)
    end })
  if not cat then return nil, 'Could not open the SQLite catalog: ' .. tostring(err) end
  model.sqlite = model.sqlite or {}
  model.sqlite.catalog = cat
  return cat
end

local function search_columns(model)
  return model.column_config and ColumnConfig.search_columns(model.column_config)
    or Indexer.columns_from_discovery(model.custom_columns)
end

-- Runs a cooperative job to completion, yielding through the model checkpoint.
local function drive(model, step, job, label)
  while true do
    local status = step(job, 0.02)
    if status ~= 'running' then return status end
    if label then
      local p = job.stage and Import.progress and job.total_bytes and Import.progress(job)
      model.status = p and string.format('%s %d%%', label, math.floor((p.ratio or 0) * 100)) or label
      model._reload_stage = model.status
    end
    checkpoint(model)
  end
end

-- Makes the catalog mirror the given FileList databases. Returns library ids.
function M.sync(model, databases, options)
  local cat, err = M.open_catalog(model)
  if not cat then return nil, err end
  local db = cat.db
  local ids = {}
  for index, source in ipairs(databases) do
    local name = source.filename
    local sig = file_signature(source.path)
    if not sig then
      -- No .ReaperFileList on disk: a catalog-only library (remaining work B,
      -- copies off, or never exported). The catalog is the data; nothing to sync.
      local only = cat:library_by_name(name)
      if not only then return nil, 'Cannot read ' .. tostring(source.path) end
      ids[index] = only.id
      goto continue
    end
    local lib = cat:library_by_name(name)
    local stored = lib and db:value('SELECT value FROM meta WHERE key = ?', { 'sync:' .. lib.id })
    if not lib then
      -- A renamed FileList: reuse the library whose content signature matches.
      local renamed = db:value([[SELECT l.id FROM libraries l JOIN meta m ON m.key = 'sync:' || l.id
        WHERE l.state = 'ready' AND m.value = ?]], { sig })
      if renamed and cat:rename_library(renamed, name) then
        lib = cat:library_by_name(name); stored = sig
      end
    end
    local conflict = false
    if lib and stored ~= sig then
      -- The FileList changed outside this engine (FileList engine, crash after
      -- a Rescan commit, manual copy). Without unsaved catalog changes the
      -- file is newer: re-import it. WITH unsaved catalog changes both sides
      -- changed: keep the catalog (it saves itself back), keep a copy of the file.
      local W = require('database.sqlite.catalog_writes')
      local gen, done = W.export_state(db, lib.id)
      if gen > done then
        conflict = true
        local copy = M.keep_conflict_copy(source.path)
        W.meta_set(db, 'sync:' .. lib.id, sig)
        stored = sig
        model.engine_notice = string.format('%s changed outside the SQLite engine while it had unsaved changes. '
          .. 'Kept the SQLite version (saving it now)%s.', tostring(source.title or name),
          copy and ('; the changed file was copied to ' .. copy) or '')
      end
    end
    if not conflict and (not lib or stored ~= sig) then
      model._reload_stage = 'Importing ' .. tostring(source.title or name) .. ' into SQLite'
      local job, jerr = Import.begin(db, { source_path = source.path, library_name = name,
        origin_kind = 'jkk_filelist', replace = lib ~= nil })
      if not job then return nil, jerr end
      local status = drive(model, Import.step, job, model._reload_stage)
      if status ~= 'done' then return nil, 'SQLite import failed: ' .. tostring(job.error or status) end
      lib = cat:library_by_name(name)
      local ok, merr = db:run("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        { { 'sync:' .. lib.id, sig } })
      if not ok then return nil, merr end
    end
    ids[index] = lib.id
    checkpoint(model)
    ::continue::
  end
  -- Search index for the current Column Manager settings.
  local columns = search_columns(model)
  local st = SearchIndex.status(db, columns)
  if st.state ~= 'current' then
    model._reload_stage = 'Building SQLite search index'
    local job, jerr = SearchIndex.begin(db, columns, { mode = st.state == 'stale' and 'rebuild' or 'missing' })
    if not job then return nil, jerr end
    local status = drive(model, SearchIndex.step, job, model._reload_stage)
    if status ~= 'done' then return nil, 'Search index build failed: ' .. tostring(job.error or status) end
  end
  -- Reclaim replaced libraries a little at a time (also continued by tick()).
  cat:purge_step(0.01)
  if not (options and options.skip_catalog_backup) then M.daily_backup(model) end
  return ids
end

-- ---- catalog backups (SQLite Backup API) ------------------------------------
M.BACKUP_KEEP = 2
M.BACKUP_INTERVAL = 24 * 3600

local function make_dir(path)
  if reaper and reaper.RecursiveCreateDirectory then reaper.RecursiveCreateDirectory(path, 0); return end
  if package.config:sub(1, 1) == '\\' then os.execute('mkdir "' .. path:gsub('/', '\\') .. '" 2>nul')
  else os.execute('mkdir -p "' .. path .. '"') end
end

local function list_files(dir)
  local out = {}
  if reaper and reaper.EnumerateFiles then
    local i = 0
    while true do
      local name = reaper.EnumerateFiles(dir, i)
      if not name or name == '' then break end
      out[#out + 1] = name; i = i + 1
    end
  elseif package.config:sub(1, 1) == '\\' then
    local p = io.popen('dir /b /a-d "' .. dir:gsub('/', '\\') .. '" 2>nul')
    if p then for name in p:lines() do out[#out + 1] = name end p:close() end
  end
  return out
end

function M.backup_dir(model)
  local path = model.sqlite and model.sqlite.catalog and model.sqlite.catalog.path or ''
  local dir = path:match('^(.*)[/\\][^/\\]+$') or '.'
  return dir .. '/backups/catalog'
end

-- Consistent online copy of the catalog (Backup API), at most once per
-- BACKUP_INTERVAL, keeping the newest BACKUP_KEEP JKK catalog backups.
-- Runs during startup loading (one ~2 s call on a 400 MB catalog).
function M.daily_backup(model, force)
  local s = model.sqlite
  if not s or not s.catalog then return nil end
  local W = require('database.sqlite.catalog_writes')
  local db = s.catalog.db
  local last = tonumber(W.meta_get(db, 'last_backup_at')) or 0
  if not force and os.time() - last < M.BACKUP_INTERVAL then return nil end
  local dir = M.backup_dir(model)
  make_dir(dir)
  local name = 'jkk_catalog_' .. os.date('%Y%m%d_%H%M%S') .. '.sqlite3'
  model._reload_stage = 'Backing up SQLite catalog'
  local ok, err = s.catalog:backup(dir .. '/' .. name)
  if not ok then
    s.backup_error = 'Catalog backup failed: ' .. tostring(err)
    return nil, s.backup_error
  end
  -- A standalone single file (no -wal/-shm companions when opened later).
  local copy = Bridge.open(dir .. '/' .. name, { wal = false })
  if copy then copy:exec('PRAGMA journal_mode=DELETE;'); copy:close() end
  W.meta_set(db, 'last_backup_at', os.time())
  W.meta_set(db, 'last_backup_file', name)
  -- prune only our own dated catalog backups
  local mine = {}
  for _, f in ipairs(list_files(dir)) do
    if f:match('^jkk_catalog_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d%.sqlite3$') then mine[#mine + 1] = f end
  end
  table.sort(mine)
  for i = 1, #mine - M.BACKUP_KEEP do
    local p = dir .. '/' .. mine[i]
    os.remove(p); os.remove(p .. '-wal'); os.remove(p .. '-shm')
  end
  return dir .. '/' .. name
end

-- Copy of a FileList that changed while the catalog had unsaved changes.
function M.keep_conflict_copy(path)
  local dir, name = path:match('^(.*)[/\\]([^/\\]+)$')
  if not dir then return nil end
  local target_dir = dir .. '/backups'
  make_dir(target_dir)
  local target = target_dir .. '/' .. name .. '.changed_outside_sqlite_' .. os.date('%Y%m%d_%H%M%S') .. '.bak'
  local src = io.open(path, 'rb')
  if not src then return nil end
  local dst = io.open(target, 'wb')
  if not dst then src:close(); return nil end
  while true do
    local chunk = src:read(1048576)
    if not chunk then break end
    dst:write(chunk)
  end
  src:close(); dst:close()
  return target
end

-- Short status for Settings (engine, unsaved FileList save, last backup).
function M.status(model)
  local s = model.sqlite
  if not s or not s.catalog then return nil end
  local W = require('database.sqlite.catalog_writes')
  local db = s.catalog.db
  local unsaved = M.busy(model)
  local last = tonumber(W.meta_get(db, 'last_backup_at'))
  local saving = s.export_job and string.format('%d / %d', s.export_job.rows_done or 0, s.export_job.rows_total or 0) or nil
  return {
    unsaved = unsaved, saving = saving, export_error = s.export_error,
    last_backup = last and os.date('%Y-%m-%d %H:%M', last) or nil,
    backup_dir = M.backup_dir(model), backup_error = s.backup_error,
    catalog_path = s.catalog.path,
    copies = model.filelist_copy == true,
  }
end

-- ---- lazy index ---------------------------------------------------------------
local function library_order(ids)
  local order = {}
  for i, id in ipairs(ids) do order[id] = i end
  return order
end

local function members_in(ids)
  local t = {}
  for i = 1, #ids do t[i] = tostring(math.tointeger(ids[i]) or 0) end
  return '(' .. table.concat(t, ',') .. ')'
end

function M.get_item(model, id)
  local s = model.sqlite
  if not s or type(id) ~= 'number' or id <= 0 then return nil end
  local rs = s.rs
  if rs then
    local item = rs.by_id[id]
    if item then return item end
  end
  s.item_cache = s.item_cache or setmetatable({}, { __mode = 'v' })
  local cached = s.item_cache[id]
  if cached then return cached end
  local items = ResultSet.hydrate(s.catalog.db, { id }, s.order)
  local item = items and items[id]
  if item and not s.loaded_set[item.library_id] then return nil end
  if item then s.item_cache[id] = item end
  return item
end

-- Items whose Indexer.normalize_path(path) equals key (all loaded libraries).
function M.lookup_path(model, key)
  local s = model.sqlite
  if not s or type(key) ~= 'string' then return nil end
  local db = s.catalog.db
  local ci = windows() and 1 or 0
  -- Fast path: the files_path_key expression index, then the exact rule.
  local slash = key:gsub('\\', '/')
  local rows = db:rows([[SELECT lf.id FROM files f JOIN library_files lf ON lf.file_id = f.id
    WHERE lower(replace(f.path, char(92), '/')) = lower(?1) AND lf.library_id IN ]] .. members_in(s.library_ids) .. [[
      AND f.is_media = 1 AND jkk_normpath(coalesce(lf.path_override, f.path), ?2) = ?3
    ORDER BY lf.library_id, lf.seq]], { slash, ci, key })
  if rows and #rows == 0 then
    rows = db:rows([[SELECT lf.id FROM library_files lf JOIN files f ON f.id = lf.file_id
      WHERE lf.library_id IN ]] .. members_in(s.library_ids) .. [[ AND f.is_media = 1
        AND jkk_normpath(coalesce(lf.path_override, f.path), ?1) = ?2]], { ci, key })
  end
  if not rows or #rows == 0 then return nil end
  local out = {}
  for _, r in ipairs(rows) do
    local item = M.get_item(model, r[1])
    if item then out[#out + 1] = item end
  end
  table.sort(out, function(a, b)
    local oa, ob = s.order[a.library_id] or 0, s.order[b.library_id] or 0
    if oa ~= ob then return oa < ob end
    return (a.seq or 0) < (b.seq or 0)
  end)
  return #out > 0 and out or nil
end

local function build_folder_tree(model)
  local s = model.sqlite
  local db = s.catalog.db
  local ci = windows()
  local tree = { roots = {}, by_path = {} }
  local function ensure(path)
    local key = Indexer.normalize_path(path, ci)
    local node = tree.by_path[key]
    if node then return node end
    local trimmed = path:gsub('[/\\]+$', '')
    local parent_path = trimmed:match('^(.*)[/\\][^/\\]+$')
    if parent_path == '' and path:match('^[/\\]') then parent_path = path:sub(1, 1) end
    local parent = (parent_path and parent_path ~= path) and ensure(parent_path) or nil
    node = { name = path:match('([^/\\]+)$') or path, path = path, normalized_path = key, parent = parent,
      parent_path = parent_path, children = {}, child_by_path = {}, items = {}, file_count = 0 }
    tree.by_path[key] = node
    if parent then
      if not parent.child_by_path[key] then parent.child_by_path[key] = node; parent.children[#parent.children + 1] = node end
    else
      tree.roots[#tree.roots + 1] = node
    end
    return node
  end
  local rows = db:rows([[SELECT d, count(*) FROM (
      SELECT substr(p, 1, length(p) - length(jkk_basename(p)) - 1) AS d FROM (
        SELECT coalesce(lf.path_override, f.path) AS p FROM library_files lf JOIN files f ON f.id = lf.file_id
        WHERE lf.library_id IN ]] .. members_in(s.library_ids) .. [[ AND f.is_media = 1))
    WHERE d <> '' GROUP BY d]]) or {}
  local dirs = {}
  for _, r in ipairs(rows) do
    local node = ensure(r[1])
    node.file_count = node.file_count + r[2]
    dirs[#dirs + 1] = { path = r[1] .. '\\_' }
  end
  for _, node in pairs(tree.by_path) do
    table.sort(node.children, function(a, b) return Indexer.normalize_text(a.name) < Indexer.normalize_text(b.name) end)
  end
  local parsed = {}
  for i, id in ipairs(s.library_ids) do
    local paths = {}
    for _, r in ipairs(db:rows('SELECT path FROM library_roots WHERE library_id = ? ORDER BY seq', { id }) or {}) do
      paths[#paths + 1] = r[1]
    end
    parsed[i] = { source_database = s.databases[i], paths = paths, items = {}, stats = {} }
  end
  return tree, parsed, dirs
end

-- Register the folder branches of an import once. An empty list after
-- the user removes the last source is intentional.
local function register_imported_roots(cat, source, tree, paths)
  local W = require('database.sqlite.catalog_writes')
  local lib = cat:library_by_name(source.filename)
  if not lib or (lib.origin_kind ~= 'basehead_import' and lib.origin_kind ~= 'soundminer_import') then return true end
  local db = cat.db
  local marker = 'imported_roots_v1:' .. lib.id
  if W.meta_get(db, marker) then return true end

  local validate = require('database.catalog.db_editor').validate_folder
  local function key(path)
    return path:gsub('\\', '/'):gsub('/+$', ''):lower()
  end
  local candidates, seen = {}, {}
  local function add(path)
    if path:match('^[A-Za-z]:$') then path = path .. '/' end
    local folder = validate(path)
    if folder and not seen[key(folder)] then
      seen[key(folder)] = true
      candidates[#candidates + 1] = folder
    end
  end
  for _, root in ipairs(tree.roots) do
    local node = root
    while node.file_count == 0 and #node.children == 1 do node = node.children[1] end
    if node.file_count > 0 then add(node.path) end
    for _, child in ipairs(node.children) do add(child.path) end
  end
  table.sort(candidates)

  local roots_sql = 'SELECT path FROM library_roots WHERE library_id = ? ORDER BY seq'
  local ok, err = db:transaction(function(tx)
    if W.meta_get(tx, marker) then return true end
    local roots, why = tx:rows(roots_sql, { lib.id })
    if not roots then return nil, why end
    local registered, changed = {}, false
    for _, root in ipairs(roots) do registered[key(root[1])] = true end
    for _, folder in ipairs(candidates) do
      if not registered[key(folder)] then
        local inserted, insert_error = W.add_root(tx, lib.id, folder)
        if not inserted then return nil, insert_error end
        changed = true
      end
    end
    if changed then W.bump_export(tx, lib.id) end
    return W.meta_set(tx, marker, '1')
  end)
  if not ok then return nil, err end
  local roots, read_error = db:rows(roots_sql, { lib.id })
  if not roots then return nil, read_error end
  for i = #paths, 1, -1 do paths[i] = nil end
  for i, root in ipairs(roots) do paths[i] = root[1] end
  return true
end

-- Called by BrowserModel:load_database for the SQLite engine.
function M.load(model, databases, mode, options)
  local ok, reason = M.check()
  if not ok then return nil, reason end
  local ids, err = M.sync(model, databases, options)
  if not ids then return nil, err end
  require('database.catalog.db_editor').set_catalog_provider(M.catalog_provider(model))
  M.attach_store(model)
  local s = model.sqlite
  s.library_ids = ids
  s.databases = databases
  s.order = library_order(ids)
  s.loaded_set = {}
  for _, id in ipairs(ids) do s.loaded_set[id] = true end
  s.item_cache = setmetatable({}, { __mode = 'v' })
  local db = s.catalog.db
  local total = db:value('SELECT count(*) FROM library_files lf JOIN files f ON f.id = lf.file_id WHERE f.is_media = 1 AND lf.library_id IN ' .. members_in(ids)) or 0
  s.total = total
  model._reload_stage = 'Reading folders'
  local tree, parsed, dirs = build_folder_tree(model)
  if mode == 'single' and parsed[1] then
    local registered, rerr = register_imported_roots(s.catalog, databases[1], tree, parsed[1].paths)
    if not registered then
      model.engine_notice = 'Could not register imported source folders: ' .. tostring(rerr)
    end
  end
  checkpoint(model)

  local items = setmetatable({}, {
    __index = function(_, id) return M.get_item(model, id) end,
    __len = function() return s.total end,
  })
  local path_items = setmetatable({}, { __index = function(_, key) return M.lookup_path(model, key) end })
  local path_item = setmetatable({}, { __index = function(_, key)
    local list = M.lookup_path(model, key); return list and list[1] or nil end })
  model.index = {
    sqlite = true, items = items, path_to_items = path_items, path_to_item = path_item,
    directory_tree = tree, databases = parsed, search_columns = search_columns(model),
    stats = { item_count = total, database_count = #ids },
  }
  model.parsed_databases = parsed
  model.folder_directory_tree = tree
  model.folder_directory_parsed = parsed
  model.folder_directory_items = dirs
  model.selection_mode = mode
  model.selected_database = mode == 'single' and databases[1] or nil
  model.loaded_databases = databases
  model.folder_nodes_cache = nil
  model.folder_roots_cache = nil
  model.filters = {}
  model.folder_filter = nil
  model.metadata_filter = nil
  model.filter_blocks = nil
  model.selected_item_id = nil
  model.last_error = nil
  model.query = ''
  model.search_active = false
  model.status = string.format('Loaded %d files from %d database(s) (SQLite)', total, #ids)
  return model:refresh()
end

-- ---- results ------------------------------------------------------------------
-- The proxy reads through `holder` so a quiet refresh or a sort can update
-- rows while consumers keep the same array identity (ListClipper, selection
-- bookkeeping), exactly like the Lua engine's in-place updates.
local function make_results(holder)
  return setmetatable({}, {
    __len = function() return (holder.rs and holder.rs:count() or 0) + #holder.extra end,
    __index = function(_, i)
      if type(i) ~= 'number' then return nil end
      local n = holder.rs and holder.rs:count() or 0
      if i >= 1 and i <= n then return holder.rs:item_at(i) end
      return holder.extra[i - n]
    end,
    __newindex = function() error('SQLite results are read-only; use BrowserModel:sort_results', 2) end,
  })
end

local function has_project_blocks(blocks)
  for _, b in ipairs(blocks or {}) do
    if b.kind == 'project' or (b.kind == 'folder' and (b.project_only or b.unreal_only)) then return true end
  end
  return false
end

-- Project overlay items (virtual, not in SQLite): evaluated by the Lua engine
-- on a view of the model whose library is empty, so only overlay items count.
local function project_matches(model, query, options)
  if not has_project_blocks(model.filter_blocks) or
      (#(model.project_items or {}) == 0 and #(model.unreal_items or {}) == 0) then return {} end
  local view = setmetatable({
    index = { items = {}, stats = { item_count = 0 }, path_to_item = {}, path_to_items = {} },
    result_limit = nil, results = {}, filters = {},
    selected_item_id = nil,
  }, { __index = model })
  local results = model._refresh_filelist(view, query, options)
  return type(results) == 'table' and results or {}
end

local function compile_plan(model)
  local s = model.sqlite
  local collections = {}
  for _, c in ipairs(model.collections or {}) do collections[c.id] = c.paths or {} end
  local project_paths = nil
  if model.project_items_by_path and next(model.project_items_by_path) then
    project_paths = {}
    for k in pairs(model.project_items_by_path) do project_paths[#project_paths + 1] = k end
  end
  return Query.compile({
    library_ids = s.library_ids, blocks = type(model.filter_blocks) == 'table' and model.filter_blocks or nil,
    query = model.query, folder_filter = model.folder_filter, metadata_filter = model.metadata_filter,
  }, {
    windows = windows(), search_all_values = model.index.search_columns == nil,
    project_paths = project_paths, project_dir = model.project_dir, collections = collections,
  })
end

local function release_results(rs)
  if not rs then return end
  rs.owners = rs.owners - 1
  if rs.owners == 0 then rs.db:close() end
end

function M.cancel_results(model)
  local s = model.sqlite
  local job = s and s.result_job
  if not job then return false end
  s.result_job = nil
  if job.phase == 'galaxy' and model._sound_character then model._sound_character:cancel_staged() end
  job.db:cancel_work()
  if job.db.working then
    s.retired_results = s.retired_results or {}
    s.retired_results[#s.retired_results + 1] = job.db
  else
    job.db:close()
  end
  s.result_work_status = { state = 'cancelled', kind = job.kind }
  model.status = string.format('%d results', model.total_count or 0)
  return true
end

local function result_error(model, job, err)
  local s = model.sqlite
  s.result_job = nil
  if job and job.db then job.db:close() end
  model.last_error = tostring(err)
  model.status = 'Search failed'
  s.result_work_status = { state = 'error', kind = job and job.kind or 'search', error = model.last_error }
  return nil, model.last_error
end

local function build_result(job)
  local db, plan = job.db, job.plan
  local revision, why = db:value('PRAGMA main.data_version')
  if not revision then return nil, why end
  job.revision = revision
  local ok, err = db:begin('DEFERRED')
  if not ok then return nil, err end
  if plan.needs_searchable_ids then
    ok, err = SearchIndex.prepare_searchable(db, job.search_columns)
    if not ok then return nil, err end
  end
  local count
  count, err = Query.execute(db, plan, M.RESULT_TABLE)
  if not count then return nil, err end
  local rs = ResultSet.new(db, M.RESULT_TABLE, nil, { total = count, limit = job.limit, library_order = job.order })
  rs.owners = 1
  local extra, present = {}, {}
  if plan.dedupe_paths and count > 0 and #job.overlay > 0 then
    local keys = {}
    for _, it in ipairs(job.overlay) do keys[#keys + 1] = { Indexer.normalize_path(it.path, true) } end
    ok, err = db:exec('CREATE TEMP TABLE jkk_overlay_keys(key TEXT PRIMARY KEY) WITHOUT ROWID;')
    if ok then ok, err = db:run('INSERT OR IGNORE INTO temp.jkk_overlay_keys(key) VALUES (?)', keys) end
    if ok then
      ok, err = db:work(string.format([[CREATE TEMP TABLE jkk_overlay_present AS
        SELECT DISTINCT k.key FROM temp.%s r
        JOIN library_files lf ON lf.id = r.member_id JOIN files f ON f.id = lf.file_id
        JOIN temp.jkk_overlay_keys k ON k.key = jkk_normpath(coalesce(lf.path_override, f.path), 1)]], rs.name))
    end
    if not ok then return nil, err end
    local rows
    rows, err = db:rows('SELECT key FROM temp.jkk_overlay_present')
    if not rows then return nil, err end
    for _, row in ipairs(rows) do present[row[1]] = true end
  end
  for _, it in ipairs(job.overlay) do
    local key = Indexer.normalize_path(it.path, true)
    if not (plan.dedupe_paths and present[key]) then extra[#extra + 1] = it; present[key] = true end
  end
  for _, sort in ipairs(job.sorts) do
    ok, err = rs:sort(sort.column, sort.descending)
    if not ok then return nil, err end
    if #extra > 1 and sort.cell_value then
      require('ui.panels.center.result_sort').sort(extra, sort.column, sort.descending, sort.cell_value)
    end
  end
  if job.preferred_id and job.preferred_id > 0 then rs:prefer_visible(job.preferred_id) end
  if job.preferred_id and job.preferred_id < 0 and rs.limit and rs.limit > 0 then
    for i, it in ipairs(extra) do
      if it.id == job.preferred_id then
        job.preferred_overlay = i
        if rs:count() == rs.limit then rs.limit = rs.limit - 1 end
        break
      end
    end
  end
  job.sql_elapsed_ms = (clock() - job.started) * 1000
  if rs:count() > 0 then
    local page, perr = rs:_page(1)
    if not page then return nil, perr end
  end
  ok, err = db:commit()
  if not ok then return nil, err end
  db.background = nil
  return rs, extra
end

local function publish_results(model, job, rs, extra, galaxy)
  local s, character = model.sqlite, model._sound_character
  if character then character:before_refresh() end
  if character and job.clear_character_sort then character.config.sort = nil end
  local old = s.rs
  local room = job.limit and math.max(0, job.limit - rs:count()) or #extra
  local displayed = {}
  for i = 1, math.min(room, #extra) do displayed[i] = extra[i] end
  if job.preferred_overlay and room > 0 and job.preferred_overlay > room then displayed[room] = extra[job.preferred_overlay] end
  s.rs, s.extra, s.full_extra, s.published_job = rs, displayed, extra, job
  if job.quiet and s.holder and model.results == s.holder.proxy then
    s.holder.rs, s.holder.extra = rs, displayed
  else
    s.holder = { rs = rs, extra = displayed }
    s.holder.proxy = make_results(s.holder)
    model.results = s.holder.proxy
  end
  release_results(old)
  s.result_job = nil
  model._results_version = (model._results_version or 0) + 1
  local applied = job.sorts[#job.sorts]
  model.result_sort_array_ref = applied and model.result_sort and model.result_sort.id == applied.column.id
    and model.result_sort.descending == applied.descending and model.results or nil
  model.search_items, model.base_items = {}, {}
  model.total_count = rs.total + #extra
  model.truncated_count = model.total_count - #model.results
  model.search_elapsed_ms = (clock() - job.started) * 1000
  model.last_error = nil
  model.status = string.format('%d results', model.total_count)
  s.result_work_status = { state = 'done', kind = job.kind, matched = model.total_count,
    displayed = #model.results, first_page_ms = job.first_page_ms, sql_elapsed_ms = job.sql_elapsed_ms,
    complete_ms = model.search_elapsed_ms }
  if model.selected_item_id and not M.result_index_of(model, model.selected_item_id) then model.selected_item_id = nil end
  if galaxy then
    galaxy.staged, galaxy.complete, galaxy.generation = nil, nil, character.generation
    character.base = character:source()
    character:publish(galaxy)
    s.result_work_status.matched, s.result_work_status.displayed = model.total_count, #model.results
  elseif character then character:after_refresh() end
  local state = job.state
  if state and job.kind == 'sort' and model.selected_item_id then
    state.focus_result_row_id, state.focus_result_row_index = model.selected_item_id, nil
  end
  for _, callback in ipairs(job.on_publish or {}) do
    local ok, why = pcall(callback)
    if not ok and state then state.notice = tostring(why) end
  end
  job.on_publish, job.state, job.thread = nil, nil, nil
  return model.results
end

local start_result

local function publish_current(model, job, rs, extra, galaxy)
  local revision, err = job.db:value('PRAGMA main.data_version')
  if not revision then return result_error(model, job, err) end
  if revision ~= job.revision then
    -- A new catalog revision can invalidate both membership and sort keys.
    -- Rebuild on a fresh snapshot while leaving the published view intact.
    return start_result(model, job)
  end
  return publish_results(model, job, rs, extra, galaxy)
end

local function resume_result(model, job, ...)
  local ok, rs, extra = coroutine.resume(job.thread, ...)
  if not ok then return result_error(model, job, rs) end
  if coroutine.status(job.thread) ~= 'dead' then return model.results end
  if not rs then return result_error(model, job, extra) end
  job.first_page_ms = (clock() - job.started) * 1000
  local character = model._sound_character
  if character and not job.synchronous and character:stage_results({ rs = rs, extra = extra, n = rs.total + #extra }, function(galaxy, why)
    if model.sqlite.result_job ~= job then return end
    local result, err
    if why then result, err = result_error(model, job, why)
    else result, err = publish_current(model, job, rs, extra, galaxy) end
    if not result and job.state then job.state.notice = tostring(err) end
  end, job.clear_character_sort) then
    job.phase = 'galaxy'
    return model.results
  end
  return publish_current(model, job, rs, extra)
end

start_result = function(model, job)
  local s = model.sqlite
  M.cancel_results(model)
  local db, err = Bridge.open(s.catalog.path, { readonly = true })
  if not db then return result_error(model, nil, err) end
  job.db, job.started = db, job.started or clock()
  job.phase, job.preferred_overlay = nil, nil
  db.background = Bridge.has_background() and not job.synchronous
  job.thread = coroutine.create(function() return build_result(job) end)
  s.result_job = job
  s.result_work_status = { state = 'running', kind = job.kind }
  return resume_result(model, job)
end

function M.refresh_is_slow()
  return false
end

function M.refresh(model, query, options)
  local s = model.sqlite
  if next(model.filters or {}) ~= nil then model.filters = {} end
  if query ~= nil then
    model.query = tostring(query)
    if model.query ~= '' then model.search_active = true end
  end
  M.cancel_results(model)
  if not model.search_active then
    local character = model._sound_character
    if character then character:before_refresh() end
    release_results(s.rs)
    s.rs, s.extra, s.full_extra, s.holder, s.published_job = nil, nil, nil, nil, nil
    model.results, model.search_items, model.base_items = {}, {}, {}
    model.total_count, model.truncated_count, model.search_elapsed_ms = 0, 0, 0
    model.selected_item_id, model.last_error, model.result_sort_array_ref = nil, nil, nil
    model._results_version = (model._results_version or 0) + 1
    model.status = 'Ready for search'
    if character then character:after_refresh() end
    return model.results
  end
  local plan, err = compile_plan(model)
  if not plan then return result_error(model, nil, err) end
  local sorts = {}
  local remembered = model.result_sort and s.sort_columns and s.sort_columns[model.result_sort.id]
  if remembered then
    sorts[1] = { column = remembered.column, cell_value = remembered.cell_value,
      descending = model.result_sort.descending == true }
  end
  local limit = tonumber(model.result_limit)
  if limit then limit = math.max(0, math.floor(limit)) end
  return start_result(model, { plan = plan, order = s.order, search_columns = model.index.search_columns,
    limit = limit, quiet = options and options.quiet, synchronous = options and options.synchronous,
    overlay = project_matches(model, query, options), sorts = sorts, kind = 'search', preferred_id = model.preferred_visible_id })
end

function M.result_index_of(model, id)
  local s = model.sqlite
  if not s or id == nil then return nil end
  if type(id) == 'number' and id > 0 and s.rs then return s.rs:index_of(id) end
  for i, it in ipairs(s.extra or {}) do
    if it.id == id then return (s.rs and s.rs:count() or 0) + i end
  end
  return nil
end

function M.result_id_at(model, i)
  local s = model.sqlite
  local n = s.rs and s.rs:count() or 0
  if i >= 1 and i <= n then return s.rs:id_at(i) end
  local it = (s.extra or {})[i - n]
  return it and it.id or nil
end

function M.filter_result_selection(model, selection)
  local s, matches, ids = model.sqlite, {}, {}
  for id in pairs(selection) do
    if type(id) == 'number' and id > 0 then ids[#ids + 1] = tostring(id) end
  end
  if s.rs and #ids > 0 then
    local rs = s.rs
    local rows = rs.db:rows('SELECT r.member_id FROM json_each(?1) j JOIN temp.' .. rs.name ..
      ' r ON r.member_id = j.value WHERE r.pos <= ?2',
      { '[' .. table.concat(ids, ',') .. ']', rs:count() - (rs.visible_tail and 1 or 0) })
    if not rows then return nil end
    for _, row in ipairs(rows) do matches[row[1]] = true end
    if rs.visible_tail and selection[rs.visible_tail] then matches[rs.visible_tail] = true end
  end
  for _, item in ipairs(s.extra or {}) do if selection[item.id] then matches[item.id] = true end end
  return matches
end

-- First result position (after start, wrapping) whose filename starts with prefix.
function M.result_find_prefix(model, prefix, start)
  local s = model.sqlite
  local n = s.rs and s.rs:count() or 0
  local total = n + #(s.extra or {})
  start = math.max(0, math.min(total, start or 0))
  local best
  local function consider(pos)
    if not best or ((pos - start - 1) % total) < ((best - start - 1) % total) then best = pos end
  end
  local function matches(item)
    return item and tostring(item.filename or tostring(item.path or ''):match('[^/\\]+$') or ''):lower():sub(1, #prefix) == prefix
  end
  if n > 0 then
    local pos = s.rs.db:value(string.format([[SELECT r.pos FROM temp.%s r
      JOIN library_files lf ON lf.id = r.member_id JOIN files f ON f.id = lf.file_id
      WHERE r.pos <= ?4 AND substr(CAST(lower(jkk_basename(coalesce(lf.path_override, f.path))) AS BLOB), 1, ?2) = CAST(?1 AS BLOB)
      ORDER BY CASE WHEN r.pos > ?3 THEN 0 ELSE 1 END, r.pos LIMIT 1]], s.rs.name),
      { prefix, #prefix, start, n - (s.rs.visible_tail and 1 or 0) })
    if pos then consider(pos) end
    if s.rs.visible_tail and matches(s.rs:item_at(n)) then consider(n) end
  end
  for i, it in ipairs(s.extra or {}) do
    if matches(it) then consider(n + i) end
  end
  return best
end

-- Library rows are sorted in SQL. Project overlay rows (Project search media
-- that is not in the library) stay AFTER the library rows, as one group
-- sorted by the same comparator the FileList engine uses (documented
-- difference: the FileList engine interleaves them).
function M.sort_results(model, column, descending, cell_value)
  local s = model.sqlite
  s.sort_columns = s.sort_columns or {}
  s.sort_columns[column.id] = { column = column, cell_value = cell_value }
  local source = s.result_job or s.published_job
  if not source then return true end
  local sorts = {}
  for _, step in ipairs(source.sorts) do
    if step.column.id ~= column.id then sorts[#sorts + 1] = step end
  end
  sorts[#sorts + 1] = { column = column, descending = descending == true, cell_value = cell_value }
  local result, err = start_result(model, { plan = source.plan, order = source.order, search_columns = source.search_columns,
    limit = source.limit, overlay = source.overlay, sorts = sorts, kind = s.result_job and source.kind or 'sort',
    preferred_id = source.preferred_id, on_publish = s.result_job and source.on_publish, clear_character_sort = true })
  if not result then return nil, err end
  return true
end

-- The scope has its own read snapshot for paths and metadata. Result
-- membership lives in a reference-counted, immutable temp table, so a later
-- search can publish while a maintenance job continues reading its old set.
function M.open_scope(model, scope, options)
  local s = model.sqlite
  options = options or {}
  if scope == 'results' then scope = 'matched' end
  if scope ~= 'matched' and scope ~= 'displayed' and scope ~= 'library' and scope ~= 'folder' then
    return nil, 'Unknown catalog scope'
  end
  local is_results = scope == 'matched' or scope == 'displayed'
  local rs = is_results and s.rs or nil
  local extra = is_results and (scope == 'matched' and s.full_extra or s.extra) or nil
  local character = model._sound_character
  local view = character and character.view
  local view_ids
  if is_results and view and model.results == view.proxy then
    view_ids = scope == 'matched' and view.full_ids or view.ids
    if options.members_only then view_ids = scope == 'matched' and view.full_catalog_ids or view.catalog_ids end
  end
  if options.members_only then extra = nil end
  local virtual = setmetatable({}, {__index=function(_,id)
    return (model.unreal_items_by_id or {})[id] or (model.project_items_by_id or {})[id]
  end})
  local member_count = view_ids and #view_ids or rs and (scope == 'matched' and rs.total or rs:count()) or 0
  local total = member_count + (not view_ids and extra and #extra or 0)
  local path_fields = [[lf.id, coalesce(lf.path_override, f.path), lf.duration, lf.sample_rate, lf.channels, lf.size, lf.mtime]]
  local from = ' FROM library_files lf JOIN files f ON f.id = lf.file_id'
  local sql, params, cursor
  local db, err = Bridge.open(s.catalog.path, { readonly = true })
  if not db then return nil, err end
  local function fail(why) db:close(); return nil, why end
  local ok
  ok, err = db:begin('DEFERRED')
  if not ok then return fail(err) end
  local pinned
  pinned, err = db:value('SELECT count(*) FROM main.sqlite_schema')
  if not pinned then return fail(err) end
  if not is_results then
    local where = ' WHERE f.is_media = 1 AND lf.library_id IN ' .. members_in(options.library_id and { options.library_id } or s.library_ids or {})
    if scope == 'folder' then
      if not options.path or options.path == '' then return fail('Missing folder path') end
      local plan = Query.compile({ folder_filter = options.path })
      where, params = where .. ' AND (' .. plan.where .. ')', plan.params
    end
    total, err = db:value('SELECT count(*)' .. from .. where, params)
    if not total then return fail(err) end
    sql = 'SELECT ' .. path_fields .. from .. where
    cursor, err = db:cursor(sql, params)
    if not cursor then return fail(err) end
  end
  if rs then rs.owners = rs.owners + 1 end
  local reader = { scope = scope, total = total, at = 1 }
  local function item(row)
    return { id = row[1], path = row[2], filename = row[2]:match('[^/\\\\]+$') or row[2],
      light = true, duration = row[3], catalog_token = (row[6] or row[7]) and tostring(row[6] or '') .. ':' .. tostring(row[7] or '') or nil,
      technical = { duration_seconds = row[3], sample_rate = row[4], channels = row[5] } }
  end
  function reader:close()
    if self.closed then return end
    self.closed = true
    db:close()
    release_results(rs)
  end
  function reader:rewind()
    if self.closed then return nil, 'Scope closed' end
    if sql then
      cursor:close()
      cursor, err = db:cursor(sql, params)
      if not cursor then return nil, err end
    end
    self.at = 1
    return true
  end
  function reader:read(max_rows)
    if self.closed then return nil, 'Scope closed' end
    local out = {}
    local last = math.min(total, self.at + max_rows - 1)
    if self.at > last then return out, true end
    if cursor then
      local rows, done = cursor:fetch(max_rows)
      if not rows then return nil, done end
      for i, row in ipairs(rows) do out[i] = item(row) end
      self.at = self.at + #rows
      return out, done or self.at > total
    end
    local first = self.at
    local ids = {}
    if view_ids then
      for i = first, last do ids[#ids + 1] = view_ids[i] end
    elseif first <= member_count then
      local read_ids = scope == 'displayed' and rs.display_ids_between or rs.ids_between
      ids, err = read_ids(rs, first, math.min(last, member_count))
      if not ids then return nil, err end
    end
    local by_id, positive = {}, {}
    for _, id in ipairs(ids) do
      if type(id) == 'number' and id > 0 then positive[#positive + 1] = id
      else by_id[id] = virtual[id] end
    end
    if #positive > 0 then
      local marks = {}
      for i = 1, #positive do marks[i] = '?' end
      local rows, why = db:rows('SELECT ' .. path_fields .. from .. ' WHERE lf.id IN (' .. table.concat(marks, ',') .. ')', positive)
      if not rows then return nil, why end
      for _, row in ipairs(rows) do by_id[row[1]] = item(row) end
    end
    for _, id in ipairs(ids) do
      -- Keep the original slot even if a catalog edit removed its member.
      out[#out + 1] = by_id[id] or false
    end
    for i = math.max(first, member_count + 1), last do out[#out + 1] = extra[i - member_count] end
    self.at = last + 1
    return out, self.at > total
  end
  return reader
end

function M.light_items(model, scope)
  local reader, err = M.open_scope(model, scope == 'results' and 'displayed' or scope or 'library')
  if not reader then return nil, err end
  local out = {}
  repeat
    local rows, done = reader:read(256)
    if not rows then reader:close(); return nil, done end
    for _, row in ipairs(rows) do if row then out[#out + 1] = row end end
    if done then break end
  until false
  reader:close()
  return out
end

-- Members of the loaded libraries whose filename equals name (case-insensitive ASCII).
function M.find_by_filename(model, name)
  local s = model.sqlite
  if not s then return {} end
  local rows = s.catalog.db:rows([[SELECT lf.id FROM library_files lf JOIN files f ON f.id = lf.file_id
    WHERE lf.library_id IN ]] .. members_in(s.library_ids) .. [[ AND f.is_media = 1
      AND lower(f.filename) = lower(?1)]], { name }) or {}
  local out = {}
  for _, r in ipairs(rows) do
    local item = M.get_item(model, r[1])
    if item then out[#out + 1] = item end
  end
  return out
end

-- Column Manager search settings changed.
function M.rebuild_search_index(model)
  local s = model.sqlite
  local columns = search_columns(model)
  model.index.search_columns = columns
  local ok, err = SearchIndex.run(s.catalog.db, columns, { mode = 'rebuild' })
  if not ok then return nil, err end
  if s.rs then s.rs:invalidate_items() end
  s.item_cache = setmetatable({}, { __mode = 'v' })
  return model:refresh()
end

-- Unified fallback preferences changed: hydrated rows recompute item.unified.
function M.apply_unified_preferences(model)
  local s = model.sqlite
  if s.rs then s.rs:invalidate_items() end
  s.item_cache = setmetatable({}, { __mode = 'v' })
  return model:refresh()
end

function M.refresh_folder_directory(model)
  local tree, parsed, dirs = build_folder_tree(model)
  model.folder_directory_tree = tree
  model.folder_directory_parsed = parsed
  model.folder_directory_items = dirs
  model.index.directory_tree = tree
  model.folder_roots_cache = nil
  model.folder_nodes_cache = nil
  return true
end

-- ---- writes (phase 4/5) ------------------------------------------------------
-- Until the cutover the .ReaperFileList stays the file REAPER/older tools
-- read. Writes go to SQLite first (instant), then the FileList is rewritten
-- by a background export; its new signature is recorded so the next load
-- does not re-import. Rescan and PATH edits still write the FileList with the
-- existing tested code; their exact record changes are then applied here.

local W = require('database.sqlite.catalog_writes')
local Export = require('database.sqlite.filelist_export')

local function invalidate(model)
  local s = model.sqlite
  if s.rs then s.rs:invalidate_items() end
  s.item_cache = setmetatable({}, { __mode = 'v' })
end

local function library_for_path(model, filelist_path)
  local s = model.sqlite
  for i, d in ipairs(s.databases or {}) do
    if d.path == filelist_path then return s.library_ids[i], d end
  end
  return nil
end

local function record_signature(model, library_id, path)
  local sig = file_signature(path)
  if sig then W.meta_set(model.sqlite.catalog.db, 'sync:' .. library_id, sig) end
end

function M.prepare_result_rescan(model,id,path,plan)
  local s=model.sqlite
  local db=s.catalog.db
  local row,err=db:first([[SELECT lf.library_id, coalesce(lf.path_override, f.path)
    FROM library_files lf JOIN files f ON f.id=lf.file_id WHERE lf.id=? AND f.is_media=1]], {id})
  if row==nil then return nil,err end
  if not row or not s.loaded_set[row[1]] or row[2]~=path then
    return nil,'The selected catalog record changed'
  end
  local lines,why=Export.member_lines(db,id)
  if not lines then return nil,why end
  local refreshed,error_message=require('database.catalog.db_editor').refresh_existing_record(path,lines,reaper,plan)
  if not refreshed then return refreshed,error_message end
  return {id=id,library_id=row[1],lines=refreshed}
end

function M.commit_result_rescan(model,changes)
  if #changes==0 then return true end
  local db=model.sqlite.catalog.db
  local ok,err=db:transaction(function(tx)
    local ids,libs={},{}
    for i,change in ipairs(changes) do
      local done,why=W.replace_member(tx,change.id,change.lines)
      if not done then return nil,why end
      ids[i]=change.id
      libs[change.library_id]=true
    end
    local refreshed,why=SearchIndex.refresh_members(tx,model.index.search_columns,ids)
    if not refreshed then return nil,why end
    for id in pairs(libs) do W.bump_export(tx,id) end
    return true
  end)
  if ok then invalidate(model) end
  return ok,err
end

-- Metadata edits: the WAV is already written and verified. Rebuild each
-- record exactly like db_refresh does, store it, refresh its search text.
function M.apply_metadata(model, succeeded)
  local s = model.sqlite
  local db = s.catalog.db
  local Refresh = require('database.metadata.db_refresh')
  local updated = 0
  local ok, err = db:transaction(function(tx)
    local ids, libs = {}, {}
    for path, op in pairs(succeeded or {}) do
      local item = op.item
      local member = item and item.id
      if type(member) ~= 'number' or member <= 0 then return nil, 'Cannot identify the catalog row for ' .. path end
      local lines, lerr = Export.member_lines(tx, member)
      if not lines then return nil, lerr end
      local new_lines, perr = Refresh.patch_record(model, path, lines, op.changes)
      if not new_lines then return nil, perr end
      local done, rerr = W.replace_member(tx, member, new_lines)
      if not done then return nil, rerr end
      ids[#ids + 1] = member
      libs[item.library_id] = true
      updated = updated + 1
    end
    local sok, serr = SearchIndex.refresh_members(tx, model.index.search_columns, ids)
    if not sok then return nil, serr end
    for lib in pairs(libs) do W.bump_export(tx, lib) end
    return true
  end)
  if not ok then return nil, err end
  invalidate(model)
  return updated
end

-- ---- new media files (variation merge) --------------------------------------
-- Files written beside their sources must show up without a full rescan:
-- build the same FILE record a rescan would, append it, refresh its search
-- text and queue the FileList export.

local function normal_folder(path)
  local text = tostring(path or ''):gsub('\\', '/'):gsub('/+$', '')
  return text:lower()
end

local function folder_of(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$') or ''
end

-- The loaded library whose roots contain this media path, longest root wins.
function M.library_for_media_path(model, path)
  local s = model.sqlite
  if not s or not s.catalog then return nil, 'The SQLite catalog is not open' end
  local folder = normal_folder(folder_of(path))
  if folder == '' then return nil end
  local rows, err = s.catalog.db:rows('SELECT library_id, path FROM library_roots')
  if not rows then return nil, err end
  local best, best_length
  for _, row in ipairs(rows) do
    local root = normal_folder(row[2])
    if root ~= '' and (folder == root or folder:sub(1, #root + 1) == root .. '/')
        and (not s.loaded_set or s.loaded_set[row[1]]) then
      if not best_length or #root > best_length then best, best_length = row[1], #root end
    end
  end
  return best
end

function M.add_library_root(model, library_id, folder)
  local s = model.sqlite
  if not s or not s.catalog then return nil, 'The SQLite catalog is not open' end
  local db = s.catalog.db
  return db:transaction(function(tx)
    local ok, err = W.add_root(tx, library_id, folder)
    if not ok then return nil, err end
    W.bump_export(tx, library_id)
    return true
  end)
end

local function byte_size(path)
  local file = io.open(path, 'rb')
  if not file then return 0 end
  local size = file:seek('end') or 0
  file:close()
  return size
end

-- entries: { { path = <media file>, library_id = <target library> }, ... }
-- A path the library already knows is skipped, so running a merge twice is safe.
function M.add_media_files(model, entries)
  local s = model.sqlite
  if not s or not s.catalog then return nil, 'The SQLite catalog is not open' end
  if not entries or #entries == 0 then return 0 end
  local db = s.catalog.db
  local Editor = require('database.catalog.db_editor')
  local Metadata = require('database.metadata.metadata_reader')
  local plan = Metadata.plan(model.column_config)
  local added = 0
  local ok, err = db:transaction(function(tx)
    local ids, libs = {}, {}
    for _, entry in ipairs(entries) do
      local path, library_id = entry.path, entry.library_id
      if type(library_id) ~= 'number' then return nil, 'No library for ' .. tostring(path) end
      if not W.member_by_path(tx, library_id, path) then
        local bare = { string.format('FILE "%s" %d 0 0 0',
          tostring(path):gsub('"', '""'), byte_size(path)) }
        -- refresh_existing_record re-stats the file and fills in DATA/USER.
        local record = Editor.refresh_existing_record(path, bare, reaper, plan)
        local member, merr = W.append_member(tx, library_id, record or bare)
        if not member then return nil, merr end
        ids[#ids + 1] = member
        libs[library_id] = true
        added = added + 1
      end
    end
    local sok, serr = SearchIndex.refresh_members(tx, model.index.search_columns, ids)
    if not sok then return nil, serr end
    for lib in pairs(libs) do W.bump_export(tx, lib) end
    return true
  end)
  if not ok then return nil, err end
  invalidate(model)
  if added > 0 then
    -- A new row is not in the live result set or the folder tree: rebuild
    -- both so the file is searchable at once, without a restart.
    M.refresh_folder_directory(model)
    pcall(function() return model:refresh() end)
  end
  return added
end

-- Every catalog row that points at this media file, in any loaded library.
-- A file can belong to several libraries, and replacing it must clear all
-- of them, not just the one the output joined.
local function members_for_path(db, path)
  local Schema = require('database.sqlite.schema')
  local rule = Schema.path_rule(db)
  return db:rows('SELECT lf.id, lf.library_id FROM files f JOIN library_files lf ON lf.file_id = f.id'
    .. ' WHERE ' .. Schema.path_key_sql(rule, 'f.path') .. ' = ' .. Schema.path_key_sql(rule, '?1')
    .. ' AND coalesce(lf.path_override, f.path) = ?1', { path })
end

-- One merged file takes the place of its sources: add the new record and
-- drop the old ones in a single transaction, so the catalog is never caught
-- holding both or neither.
--   op = { library_id = <for the new file>, add = <path>, remove = { paths } }
function M.replace_media_files(model, op)
  local s = model.sqlite
  if not s or not s.catalog then return nil, 'The SQLite catalog is not open' end
  local db = s.catalog.db
  local Editor = require('database.catalog.db_editor')
  local Metadata = require('database.metadata.metadata_reader')
  local plan = Metadata.plan(model.column_config)
  local added = 0
  local ok, err = db:transaction(function(tx)
    local ids, libs, gone = {}, {}, {}
    for _, path in ipairs(op.remove or {}) do
      local rows, rerr = members_for_path(tx, path)
      if not rows then return nil, rerr end
      for _, row in ipairs(rows) do
        gone[#gone + 1] = row[1]
        libs[row[2]] = true
      end
    end
    if op.add and not W.member_by_path(tx, op.library_id, op.add) then
      local bare = { string.format('FILE "%s" %d 0 0 0',
        tostring(op.add):gsub('"', '""'), byte_size(op.add)) }
      local record = Editor.refresh_existing_record(op.add, bare, reaper, plan)
      local member, merr = W.append_member(tx, op.library_id, record or bare)
      if not member then return nil, merr end
      ids[#ids + 1] = member
      libs[op.library_id] = true
      added = added + 1
    end
    if #gone > 0 then
      local dok, derr = W.delete_members(tx, gone)
      if not dok then return nil, derr end
    end
    local sok, serr = SearchIndex.refresh_members(tx, model.index.search_columns, ids)
    if not sok then return nil, serr end
    for lib in pairs(libs) do W.bump_export(tx, lib) end
    return true
  end)
  if not ok then return nil, err end
  invalidate(model)
  M.refresh_folder_directory(model)
  pcall(function() return model:refresh() end)
  return added
end

local MAX_RECORD_CHANGES = 20000
local APPLY_CHUNK = 100

-- Applies a finished Rescan (db_editor task) to the catalog in small
-- transactions (no long UI freeze on big scans).
--   task.no_write (catalog-sourced Rescan): the FileList was NOT written ->
--     every change must be applied; the FileList is then saved in background.
--   otherwise (FileList-sourced): db_editor already rewrote the FileList;
--     huge change sets fall back to a full re-import on the next load.
function M.begin_rescan_apply(model, task)
  local s = model.sqlite
  if not s or not s.catalog then return nil, 'no catalog' end
  local library_id, desc = library_for_path(model, task.path)
  if not library_id then return nil, 'library not loaded' end
  if task.removed_other_lines then return nil, 'rescan removed non-record lines' end
  local changed = {}
  for entry in pairs(task.changed_entries or {}) do changed[#changed + 1] = entry end
  table.sort(changed, function(a, b) return tostring(a.path) < tostring(b.path) end)
  local ops = {}
  for _, path in ipairs(task.removed_entries or {}) do ops[#ops + 1] = { 'remove', path } end
  for _, entry in ipairs(changed) do ops[#ops + 1] = { 'change', entry } end
  for _, entry in ipairs(task.new_entries or {}) do ops[#ops + 1] = { 'add', entry } end
  if not task.no_write and #ops > MAX_RECORD_CHANGES then return nil, 'many changes: full refresh is faster' end
  return { model = model, task = task, library_id = library_id, desc = desc, ops = ops, i = 1,
           status = 'running', total = #ops, new_member_ids = {} }
end

local function apply_op(tx, job, op, refresh, added)
  local kind = op[1]
  if kind == 'remove' then
    local id = W.member_by_path(tx, job.library_id, op[2])
    if not id then return nil, 'removed record not in catalog: ' .. tostring(op[2]) end
    return W.delete_members(tx, { id })
  elseif kind == 'change' then
    local id = W.member_by_path(tx, job.library_id, op[2].path)
    if not id then return nil, 'changed record not in catalog: ' .. tostring(op[2].path) end
    local ok, err = W.replace_member(tx, id, op[2].lines)
    if not ok then return nil, err end
    refresh[#refresh + 1] = id
    return true
  else
    local id, err = W.append_member(tx, job.library_id, op[2].lines)
    if not id then return nil, err end
    refresh[#refresh + 1] = id
    added[#added + 1] = id
    return true
  end
end

function M.rescan_apply_step(job, budget)
  if job.status ~= 'running' then return job.status, job.error end
  local model = job.model
  local db = model.sqlite.catalog.db
  local deadline = clock() + (budget or 0.008)
  while job.i <= #job.ops do
    local refresh, added = {}, {}
    local last = math.min(#job.ops, job.i + APPLY_CHUNK - 1)
    local ok, err = db:transaction(function(tx)
      for k = job.i, last do
        local done, why = apply_op(tx, job, job.ops[k], refresh, added)
        if not done then return nil, why end
      end
      return SearchIndex.refresh_members(tx, model.index.search_columns, refresh)
    end)
    if not ok then job.status = 'failed'; job.error = err; return 'failed', err end
    for _, id in ipairs(added) do job.new_member_ids[#job.new_member_ids + 1] = id end
    job.i = last + 1
    if clock() >= deadline then return 'running' end
  end
  local task = job.task
  if task.no_write and job.total == 0 and #(task.removed_root_paths or {}) == 0 then
    job.status = 'done'
    return 'done'
  end
  local ok, err = db:transaction(function(tx)
    if task.removed_root_paths and #task.removed_root_paths > 0 then
      local n, rerr = W.remove_roots(tx, job.library_id, task.removed_root_paths)
      if not n then return nil, rerr end
    end
    if task.no_write then
      W.bump_export(tx, job.library_id) -- FileList saved in the background
    else
      -- db_editor rewrote the FileList with CRLF lines
      local u, uerr = tx:run("UPDATE libraries SET line_ending = char(13, 10), modified_at = ? WHERE id = ?",
        { { require('database.sqlite.schema').now_text(), job.library_id } })
      if not u then return nil, uerr end
    end
    return true
  end)
  if not ok then job.status = 'failed'; job.error = err; return 'failed', err end
  if not task.no_write then record_signature(model, job.library_id, job.desc.path) end
  invalidate(model)
  job.status = 'done'
  return 'done'
end

-- Synchronous form (tests, small scans).
function M.apply_rescan(model, task)
  local job, err = M.begin_rescan_apply(model, task)
  if not job then return nil, err end
  while M.rescan_apply_step(job, 1.0) == 'running' do end
  if job.status ~= 'done' then return nil, job.error end
  return true
end

-- A JKK database was deleted: hide its catalog library (purged in the
-- background). Only catalog rows; media files are never touched.
function M.forget_library(model, filename)
  local s = model.sqlite
  if model.engine ~= 'sqlite' or not s or not s.catalog or not filename then return false end
  local lib = s.catalog:library_by_name(filename)
  if not lib then return false end
  local ok, err = s.catalog:delete_library(lib.id)
  if not ok then error(err) end
  return true
end

-- A JKK database is about to be renamed (database_manager.rename_current).
-- Refuses while a background save is writing the old file name (it would
-- recreate it), or when another catalog library already has the new name.
-- Returns true when the rename may go ahead (also when SQLite is not in use).
function M.rename_check(model, old_filename, new_filename)
  local s = model.sqlite
  if model.engine ~= 'sqlite' or not s or not s.catalog then return true end
  if s.export_job then return nil, 'saving' end
  local lib = old_filename and s.catalog:library_by_name(old_filename)
  local other = new_filename and s.catalog:library_by_name(new_filename)
  if other and (not lib or other.id ~= lib.id) then return nil, 'name_exists' end
  return true
end

-- The FileList was renamed: rename its catalog library at once, so the next
-- load finds it by name and never has to match content signatures (which
-- can be ambiguous, e.g. two identical files). Returns true, false when
-- there is nothing to do, or nil + error.
function M.rename_library(model, old_filename, new_filename)
  local s = model.sqlite
  if model.engine ~= 'sqlite' or not s or not s.catalog or not old_filename or not new_filename then return false end
  if old_filename == new_filename then return false end
  local lib = s.catalog:library_by_name(old_filename)
  if not lib then return false end
  local ok, err = s.catalog:rename_library(lib.id, new_filename)
  if not ok then return nil, err end
  return true
end

-- db_editor catalog provider: PATH rows, record lines and PATH edits come
-- from / go to the catalog for loaded libraries (see db_editor.set_catalog_provider).
function M.catalog_provider(model)
  return function(db)
    local s = model.sqlite
    if model.engine ~= 'sqlite' or not s or not s.catalog then return nil end
    local path = type(db) == 'table' and db.path or db
    local library_id = library_for_path(model, path)
    if not library_id then return nil end
    local cdb = s.catalog.db
    local NORMAL = "lower(rtrim(replace(%s, char(92), '/'), '/'))"
    local provider = { library_id = library_id }
    function provider.paths()
      local rows = cdb:rows('SELECT path FROM library_roots WHERE library_id = ? ORDER BY seq', { library_id })
      if not rows then return nil, 'cannot read PATH rows' end
      local out = {}
      for i, r in ipairs(rows) do out[i] = r[1] end
      return out
    end
    function provider.open_media_paths(folder_prefix)
      local sql = [[SELECT coalesce(lf.path_override, f.path), lf.duration, lf.sample_rate, lf.channels
        FROM library_files lf JOIN files f ON f.id = lf.file_id WHERE lf.library_id = ? AND f.is_media = 1]]
      local where, params = Export.folder_filter(library_id, folder_prefix)
      local cursor, err = cdb:cursor(sql .. where .. ' ORDER BY lf.seq', params)
      if not cursor then return nil, err end
      local rows, index, done = {}, 1, false
      return function()
        if index > #rows then
          if done then return nil end
          local batch, complete = cursor:fetch(128)
          if not batch then return nil, complete end
          rows, index, done = batch, 1, complete
        end
        local row = rows[index]
        index = index + 1
        if not row then return nil end
        return row[1] or false, nil, { duration_seconds = row[2], sample_rate = row[3], channels = row[4] }
      end, function() cursor:close() end
    end
    function provider.lines(prefix, paths_only) return Export.line_iterator(cdb, library_id, prefix, paths_only) end
    function provider.rename_root(old, new)
      local count, err = cdb:transaction(function(tx) return W.rename_root(tx, library_id, old, new) end)
      if count ~= nil then invalidate(model) end
      return count, err
    end
    function provider.estimated_bytes(prefix, paths_only)
      local sql = 'SELECT count(*) FROM library_files lf'
      if prefix then sql = sql .. ' JOIN files f ON f.id = lf.file_id' end
      local where, params = Export.folder_filter(library_id, prefix, true)
      local count = cdb:value(sql .. ' WHERE lf.library_id = ?' .. where, params) or 0
      return count * (paths_only and 128 or 600)
    end
    function provider.apply_paths(added, removed)
      return cdb:transaction(function(tx)
        for _, folder in ipairs(removed or {}) do
          local n = tx:value('SELECT count(*) FROM library_roots WHERE library_id = ?1 AND '
            .. NORMAL:format('path') .. ' = ' .. NORMAL:format('?2'), { library_id, folder })
          if (n or 0) == 0 then return nil, 'Path no longer registered: ' .. tostring(folder) end
          local r, rerr = W.remove_roots(tx, library_id, { folder })
          if not r then return nil, rerr end
        end
        for _, folder in ipairs(added or {}) do
          local n = tx:value('SELECT count(*) FROM library_roots WHERE library_id = ?1 AND '
            .. NORMAL:format('path') .. ' = ' .. NORMAL:format('?2'), { library_id, folder })
          if (n or 0) > 0 then return nil, 'Path already registered: ' .. tostring(folder) end
          local a, aerr = W.add_root(tx, library_id, folder)
          if not a then return nil, aerr end
        end
        W.bump_export(tx, library_id)
        return true
      end)
    end
    return provider
  end
end

-- A committed PATH batch edit (db_editor.begin_path_batch task).
function M.apply_path_edit(model, task)
  if task.catalog then return true end -- already applied to the catalog by db_editor
  local s = model.sqlite
  if not s or not s.catalog then return nil, 'no catalog' end
  local library_id, desc = library_for_path(model, task.path)
  if not library_id then return nil, 'library not loaded' end
  local ok, err = s.catalog.db:transaction(function(tx)
    if #(task.removed or {}) > 0 then
      local n, rerr = W.remove_roots(tx, library_id, task.removed)
      if not n then return nil, rerr end
      if n ~= #task.removed then return nil, 'PATH rows did not match' end
    end
    for _, folder in ipairs(task.added or {}) do
      local a, aerr = W.add_root(tx, library_id, folder)
      if not a then return nil, aerr end
    end
    return true
  end)
  if not ok then return nil, err end
  record_signature(model, library_id, desc.path)
  return true
end

-- ---- .ReaperFileList copies (remaining work B) -----------------------------------
-- model.filelist_copy == true : every loaded library's .ReaperFileList copy is
--                               kept up to date in the background (old behaviour).
-- otherwise (default)         : the catalog is the only database; a copy is
--                               written only when the user asks (Export).
local function copies_on(model) return model.filelist_copy == true end
M.copies_on = copies_on

local function store() return require('database.catalog.jkk_store') end

-- Descriptor (path where the copy lives / would be written) of any library.
local function library_desc(model, library_id)
  local s = model.sqlite
  for i, id in ipairs(s.library_ids or {}) do
    if id == library_id and s.databases and s.databases[i] then return s.databases[i] end
  end
  local name = s.catalog.db:value("SELECT name FROM libraries WHERE id = ? AND state = 'ready'", { library_id })
  local root = store().root()
  if not name or not root then return nil end
  return { path = root:gsub('[/\\]+$', '') .. package.config:sub(1, 1) .. name, filename = name,
    title = (name:gsub('%.[Rr][Ee][Aa][Pp][Ee][Rr][Ff][Ii][Ll][Ee][Ll][Ii][Ss][Tt]$', '')), exists = true, source = 'jkk_private' }
end

-- The catalog is the database list (Store.list shows catalog-only libraries).
-- Called before discovery when the SQLite engine is selected, and on load.
function M.attach_store(model)
  if not M.check() then return nil, 'extension unavailable' end
  local cat, err = M.open_catalog(model)
  if not cat then return nil, err end
  local previous = store().catalog_source()
  store().set_catalog_source({
    hidden = previous and previous.hidden or {},
    names = function()
      local c = model.sqlite and model.sqlite.catalog
      if not c then return {} end
      local out = {}
      for _, r in ipairs(c.db:rows("SELECT name FROM libraries WHERE state = 'ready' ORDER BY sort_order, id") or {}) do
        out[#out + 1] = r[1]
      end
      return out
    end,
    create = function(filename)
      local c = model.sqlite and model.sqlite.catalog
      if not c then return nil, 'SQLite catalog is not open' end
      return c:create_library(filename)
    end,
    copies = function() return copies_on(model) end,
  })
  return true
end

-- Hides a library from the database list while it is being deleted.
function M.hide_library(filename, hidden)
  local src = store().catalog_source()
  if src and filename then src.hidden[filename:lower()] = hidden and true or nil end
end

-- Libraries whose .ReaperFileList copy is missing or older than the catalog.
function M.unexported(model)
  local s = model.sqlite
  if not s or not s.catalog then return {} end
  local db = s.catalog.db
  local out = {}
  for _, r in ipairs(db:rows("SELECT id, name FROM libraries WHERE state = 'ready' ORDER BY sort_order, id") or {}) do
    local gen, done = W.export_state(db, r[1])
    local desc = library_desc(model, r[1])
    local f = desc and io.open(desc.path, 'rb')
    if f then f:close() end
    if gen > done or not f then out[#out + 1] = { id = r[1], name = r[2], missing = not f } end
  end
  return out
end

-- Export = write the .ReaperFileList copy of the given libraries (all ready
-- libraries when ids is nil) in the background. Returns the number queued.
function M.request_export(model, ids)
  local s = model.sqlite
  if not s or not s.catalog then return 0 end
  s.export_requests = s.export_requests or {}
  local n = 0
  if not ids then
    ids = {}
    for _, r in ipairs(s.catalog.db:rows("SELECT id FROM libraries WHERE state = 'ready'") or {}) do ids[#ids + 1] = r[1] end
  end
  for _, id in ipairs(ids) do s.export_requests[id] = true; n = n + 1 end
  s.export_check_at = 0; s.export_retry_at = 0
  return n
end

-- ---- one-off transfers (Database & Integration window) ---------------------------
-- Export of one library to a NEW file (REAPER Media Explorer export): read
-- from the catalog, never from a possibly stale .ReaperFileList copy.
-- Returns a transfer table, or nil when the library is not in the catalog.
function M.begin_file_export(model, filename, dest)
  local s = model.sqlite
  if model.engine ~= 'sqlite' or not s or not s.catalog or not filename then return nil end
  local lib = s.catalog:library_by_name(filename)
  if not lib then return nil end
  local conn, err = Bridge.open(s.catalog.path, { readonly = true })
  if not conn then return nil, err end
  local job, jerr = Export.begin(conn, lib.id, dest, { replace = false })
  if not job then conn:close(); return nil, jerr end
  return { kind = 'export', job = job, conn = conn,
    total = conn:value('SELECT count(*) FROM library_files WHERE library_id = ?', { lib.id }) or 0 }
end

-- Import of a REAPER MediaDB straight into the catalog (no JKK FileList).
function M.begin_catalog_import(model, source_path, filename, foreign_kind, preview)
  local s = model.sqlite
  if model.engine ~= 'sqlite' or not s or not s.catalog then return nil, 'SQLite catalog is not open' end
  if s.catalog:library_by_name(filename) then return nil, 'Database already exists' end
  local records, err
  if foreign_kind then
    records, err = require('database.sqlite.foreign_catalog').begin(foreign_kind, source_path, preview)
    if not records then return nil, err end
  end
  local job
  job, err = Import.begin(s.catalog.db, { source_path = source_path, library_name = filename,
    origin_kind = foreign_kind and foreign_kind .. '_import' or 'reaper_import', records = records })
  if not job then
    if records then records:close() end
    return nil, err
  end
  return { kind = 'import', job = job }
end

-- One step of either transfer: status ('running'|'done'|...), error, done, total.
function M.transfer_step(t, budget)
  if t.kind == 'export' then
    local status = Export.step(t.job, budget or 0.006)
    if status ~= 'running' and t.conn then t.conn:close(); t.conn = nil end
    return status, t.job.error, t.job.result and t.job.result.files or 0, t.total
  end
  local status = Import.step(t.job, budget or 0.006)
  local p = Import.progress and Import.progress(t.job)
  return status, t.job.error, math.floor(((p and p.ratio) or (status == 'done' and 1 or 0)) * 1000), 1000
end

function M.transfer_cancel(t)
  if not t then return end
  if t.kind == 'export' then
    Export.cancel(t.job)
    if t.conn then t.conn:close(); t.conn = nil end
  elseif Import.cancel then
    Import.cancel(t.job)
  end
end

-- Turning copies on brings every missing/stale copy up to date once.
function M.set_filelist_copy(model, on)
  model.filelist_copy = on == true
  if model.filelist_copy and model.sqlite and model.sqlite.catalog then
    local ids = {}
    for _, u in ipairs(M.unexported(model)) do ids[#ids + 1] = u.id end
    if #ids > 0 then M.request_export(model, ids) end
  end
end

-- ---- background FileList export ------------------------------------------------
local function pending_library(model)
  local s = model.sqlite
  local db = s.catalog.db
  for id in pairs(s.export_requests or {}) do
    local desc = library_desc(model, id)
    if desc then
      local gen = W.export_state(db, id)
      return id, desc, gen
    end
    s.export_requests[id] = nil -- library deleted meanwhile
  end
  if not copies_on(model) then return nil end
  for i, id in ipairs(s.library_ids or {}) do
    local gen, done = W.export_state(db, id)
    if gen > done then return id, s.databases[i], gen end
  end
  return nil
end

-- true while a .ReaperFileList copy is being written or waits to be written
-- (copies on: unsaved edits; copies off: only explicit Export requests)
function M.busy(model)
  local s = model.sqlite
  if not s or not s.catalog then return false end
  if s.export_job then return true end
  return pending_library(model) ~= nil
end

function M.export_progress(model)
  local job = model.sqlite and model.sqlite.export_job
  if not job then return nil end
  return job.rows_done or 0, job.rows_total or 0
end

local function finish_export(model)
  local s = model.sqlite
  local ex = s.export_job
  s.export_job = nil
  if ex.conn then ex.conn:close() end
  if ex.job.status ~= 'done' then
    s.export_error = 'Saving the .ReaperFileList failed: ' .. tostring(ex.job.error or ex.job.status)
    s.export_retry_at = clock() + 30
    return
  end
  local db = s.catalog.db
  record_signature(model, ex.library_id, ex.desc.path)
  W.mark_exported(db, ex.library_id, ex.generation)
  if s.export_requests then s.export_requests[ex.library_id] = nil end
  s.exported_count = (s.exported_count or 0) + 1
  s.export_error = nil
end

local function exporter_busy(state)
  return state and (state.db_edit_rescan_task or state.db_edit_path_task or state.metadata_write_task
    or state.db_index_reload_task or state.startup_task)
end

local function export_tick(model, state)
  local s = model.sqlite
  if s.export_job then
    local status = Export.step(s.export_job.job, 0.006)
    s.export_job.rows_done = s.export_job.job.result and s.export_job.job.result.files or 0
    if status ~= 'running' then finish_export(model) end
    return
  end
  if exporter_busy(state) then return end
  local now = clock()
  if now < (s.export_retry_at or 0) or now - (s.export_check_at or 0) < 1 then return end
  s.export_check_at = now
  local library_id, desc, gen = pending_library(model)
  if not library_id or not desc then return end
  local Store = require('database.catalog.jkk_store')
  local owned, why = Store.require_owned(desc)
  if not owned then s.export_error = 'Not saving to a non-JKK database: ' .. tostring(why); s.export_retry_at = now + 300; return end
  -- A separate read connection: the export reads one consistent snapshot
  -- while searches and edits continue on the main connection.
  local conn, cerr = Bridge.open(s.catalog.path, { readonly = true })
  if not conn then s.export_error = cerr; s.export_retry_at = now + 30; return end
  local dir, name = desc.path:match('^(.*)[/\\]([^/\\]+)$')
  local backups = (dir or '.') .. '/backups'
  if reaper and reaper.RecursiveCreateDirectory then reaper.RecursiveCreateDirectory(backups, 0) end
  local probe = io.open(backups .. '/.jkk_write_probe', 'wb')
  if probe then probe:close(); os.remove(backups .. '/.jkk_write_probe') else backups = dir or '.' end
  -- One rolling copy of the replaced file (not one per save).
  local job, jerr = Export.begin(conn, library_id, desc.path, {
    replace = true, keep_previous = backups .. '/' .. (name or 'database') .. '.before_sqlite_save.bak' })
  if not job then conn:close(); s.export_error = jerr; s.export_retry_at = now + 30; return end
  s.export_job = { job = job, conn = conn, library_id = library_id, desc = desc, generation = gen,
    rows_total = conn:value('SELECT count(*) FROM library_files WHERE library_id = ?', { library_id }) or 0 }
end

-- Background work from the app loop: FileList export, then purge.
function M.tick(model, state)
  local s = model.sqlite
  if not s or not s.catalog then return end
  for i = #(s.retired_results or {}), 1, -1 do
    local db = s.retired_results[i]
    if db:poll_work() then
      db:close()
      table.remove(s.retired_results, i)
    end
  end
  local job = s.result_job
  if job then job.state = state end
  if job and job.phase ~= 'galaxy' then
    local done, ok, err = job.db:poll_work()
    if done then
      local result, why = resume_result(model, job, ok, err)
      if not result and state then state.notice = why end
    end
  end
  -- Result rows: hydrate one page ahead of the scroll position per frame.
  if s.rs and s.rs.prefetch then pcall(s.rs.prefetch, s.rs) end
  if s.library_ids then
    local ok, err = pcall(export_tick, model, state)
    if not ok then s.export_error = tostring(err); s.export_job = nil; s.export_retry_at = clock() + 30 end
    -- Surface a failed background save once (it retries by itself).
    if state and s.export_error and s.export_error ~= s.reported_export_error then
      s.reported_export_error = s.export_error
      state.notice = s.export_error .. ' (' .. require('ui.i18n').T('SQLite keeps the changes; saving retries automatically') .. ')'
    end
    if s.export_job then return end
  end
  local now = clock()
  if now - (s.purge_at or 0) < 2 then return end
  s.purge_at = now
  local more = s.catalog:purge_step(0.004)
  if more then s.purge_at = now - 1.9 end -- keep going next frame while work remains
end

function M.close(model)
  local s = model.sqlite
  if s then
    M.cancel_results(model)
    for _, db in ipairs(s.retired_results or {}) do db:close() end
    s.retired_results = nil
    release_results(s.rs)
    s.rs = nil
  end
  if s and s.export_job then
    Export.cancel(s.export_job.job)
    if s.export_job.conn then s.export_job.conn:close() end
    s.export_job = nil -- the generation stays pending: saved again next start
  end
  if s and s.catalog then s.catalog:close(); s.catalog = nil end
  require('database.catalog.db_editor').set_catalog_provider(nil)
  store().set_catalog_source(nil)
end

return M
