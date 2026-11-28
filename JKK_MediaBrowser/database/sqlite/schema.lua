-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/schema.lua

Purpose
  Owns the JKK catalog schema and its forward-only migrations.

  One catalog file holds every JKK library. A library is the SQLite
  equivalent of one former JKK .ReaperFileList:

    libraries      one row per library (stable id, unique name, export hints).
                   Imports build a library in state 'importing' and deletes
                   mark it 'deleting'; both are invisible and are cleaned up
                   in small background steps (see catalog.lua purge_step).
    library_roots  PATH records (registered folders) in their original order
    files          one row per distinct media path (shared between libraries)
    library_files  membership: a file inside a library, with that library's
                   FILE fields and technical values. Its id is the stable
                   result-row id used by the UI (AUTOINCREMENT: never reused).
    metadata       DATA/USER values per membership, in record order. DATA and
                   USER are per library: the same path may carry different
                   values in different libraries.
    compat_lines   lines outside FILE blocks that are neither PATH nor FILE
                   (kept only so Export can reproduce them)

  Byte-faithful export: every stored line is re-serialized from its parsed
  tokens. When that would not reproduce the original line exactly (unusual
  spacing, quoting), the original line is kept in raw_line and exported
  verbatim instead.

Public API
  local Schema = require('database.sqlite.schema')
  Schema.LATEST                  -> number
  Schema.ensure(db)              -> version | nil, err   (creates or upgrades)
  Schema.version(db)             -> number (0 = empty database)
]]

local M = {}

M.CATALOG_KIND = 'jkk_media_browser_catalog'

local MIGRATIONS = {
  {
    version = 1,
    note = 'libraries, roots, files, membership, metadata, compat lines',
    sql = [[
CREATE TABLE meta(
  key   TEXT PRIMARY KEY,
  value TEXT
);
CREATE TABLE libraries(
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  name          TEXT NOT NULL COLLATE NOCASE UNIQUE,
  sort_order    INTEGER NOT NULL DEFAULT 0,
  created_at    TEXT NOT NULL,
  modified_at   TEXT NOT NULL,
  origin_kind   TEXT,               -- 'new' | 'jkk_filelist' | 'reaper_import' | 'filelist_import'
  origin_path   TEXT,
  state         TEXT NOT NULL DEFAULT 'ready',  -- 'ready' | 'importing' | 'deleting' (only 'ready' is visible)
  line_ending   TEXT NOT NULL DEFAULT (char(13, 10)),
  has_bom       INTEGER NOT NULL DEFAULT 0,
  next_seq      INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE library_roots(
  id          INTEGER PRIMARY KEY,
  library_id  INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
  seq         INTEGER NOT NULL,
  path        TEXT NOT NULL,
  quote       INTEGER NOT NULL DEFAULT 1,
  raw_line    TEXT,
  UNIQUE(library_id, seq)
);
CREATE TABLE files(
  id        INTEGER PRIMARY KEY,
  path      TEXT NOT NULL,      -- spelling of the first library that added it
  is_media  INTEGER NOT NULL,
  filename  TEXT GENERATED ALWAYS AS (
              replace(path, rtrim(path, replace(replace(path, char(92), ''), '/', '')), '')) VIRTUAL
);
-- files_path_key (unique, on the path identity expression) is created per path rule; see M.path_key_sql.
CREATE TABLE library_files(
  id             INTEGER PRIMARY KEY AUTOINCREMENT,
  library_id     INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
  file_id        INTEGER NOT NULL REFERENCES files(id),
  seq            INTEGER NOT NULL,
  path_override  TEXT,              -- this library's spelling when it differs from files.path
  path_quote     INTEGER NOT NULL DEFAULT 1,
  size           INTEGER,
  size_raw       TEXT,
  unknown_raw    TEXT,
  mtime          INTEGER,
  mtime_raw      TEXT,
  extra_raw      TEXT,
  raw_line       TEXT,
  sample_rate    INTEGER,
  channels       INTEGER,
  bit_depth      INTEGER,
  duration       REAL,
  UNIQUE(library_id, seq)
);
CREATE INDEX library_files_file ON library_files(file_id);
CREATE TABLE metadata(
  member_id  INTEGER NOT NULL REFERENCES library_files(id) ON DELETE CASCADE,
  ordinal    INTEGER NOT NULL,      -- position inside the FILE block
  kind       INTEGER NOT NULL,      -- 0 = other line (raw_line), 1 = DATA, 2 = USER
  line       INTEGER NOT NULL,      -- line index inside the FILE block (groups DATA tokens)
  key        TEXT NOT NULL,         -- DATA key / USER tag
  value      TEXT NOT NULL,
  flags      TEXT,                  -- USER flags token
  extra      TEXT,                  -- USER trailing tokens, verbatim
  quote      INTEGER NOT NULL DEFAULT 1,  -- DATA: token quote; USER: tag quote + 3 * value quote
  raw_line   TEXT,                  -- set on the first entry of a line that must be exported verbatim
  PRIMARY KEY(member_id, ordinal)
) WITHOUT ROWID;
CREATE TABLE compat_lines(
  library_id  INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
  seq         INTEGER NOT NULL,
  raw_line    TEXT NOT NULL,
  PRIMARY KEY(library_id, seq)
) WITHOUT ROWID;
]],
  },
  {
    version = 2,
    note = 'search text + FTS5 trigram index (derived data, rebuildable)',
    -- search_text.blob is exactly the Lua engine's item.search_blob: the
    -- normalized filename and searchable DATA/USER values joined by spaces.
    -- It depends on the Column Manager search settings; meta 'search_config'
    -- records which settings it was built for (see database/sqlite/search_index.lua).
    -- The FTS index only narrows candidates; matches are always confirmed
    -- with instr() on the blob, so results equal the Lua substring search.
    sql = [[
CREATE TABLE search_text(
  member_id  INTEGER PRIMARY KEY REFERENCES library_files(id) ON DELETE CASCADE,
  blob       TEXT NOT NULL
);
CREATE VIRTUAL TABLE search_fts USING fts5(
  blob, content='search_text', content_rowid='member_id',
  tokenize='trigram case_sensitive 0', detail='none'
);
CREATE TRIGGER search_text_ai AFTER INSERT ON search_text BEGIN
  INSERT INTO search_fts(rowid, blob) VALUES (new.member_id, new.blob);
END;
CREATE TRIGGER search_text_ad AFTER DELETE ON search_text BEGIN
  INSERT INTO search_fts(search_fts, rowid, blob) VALUES ('delete', old.member_id, old.blob);
END;
CREATE TRIGGER search_text_au AFTER UPDATE ON search_text BEGIN
  INSERT INTO search_fts(search_fts, rowid, blob) VALUES ('delete', old.member_id, old.blob);
  INSERT INTO search_fts(rowid, blob) VALUES (new.member_id, new.blob);
END;
CREATE INDEX metadata_key ON metadata(key, kind);
]],
  },
  {
    version = 3,
    note = 'metadata key dictionary (meta_keys, metadata.key_id)',
    -- The ~50 distinct DATA keys / USER tags were stored as text on every one
    -- of ~3 million metadata rows. v3 stores them once in meta_keys and keeps
    -- an integer key_id per row. Copied in member-id chunks INSIDE the one
    -- migration transaction (the caller's checkpoint may yield between
    -- chunks): an interruption rolls everything back to v2, and the next
    -- start simply runs the migration again.
    run = function(tx, opts)
      local ok, err = tx:exec([[
CREATE TABLE meta_keys(
  id   INTEGER PRIMARY KEY,
  key  TEXT NOT NULL UNIQUE
);
INSERT INTO meta_keys(key) SELECT DISTINCT key FROM metadata ORDER BY key;
CREATE TABLE metadata_v3(
  member_id  INTEGER NOT NULL REFERENCES library_files(id) ON DELETE CASCADE,
  ordinal    INTEGER NOT NULL,
  kind       INTEGER NOT NULL,
  line       INTEGER NOT NULL,
  key_id     INTEGER NOT NULL REFERENCES meta_keys(id),
  value      TEXT NOT NULL,
  flags      TEXT,
  extra      TEXT,
  quote      INTEGER NOT NULL DEFAULT 1,
  raw_line   TEXT,
  PRIMARY KEY(member_id, ordinal)
) WITHOUT ROWID;]])
      if not ok then return nil, err end
      local lo = tx:value('SELECT min(member_id) FROM metadata') or 1
      local hi = tx:value('SELECT max(member_id) FROM metadata') or 0
      local chunk = opts and opts.chunk or 4000
      local copy = [[INSERT INTO metadata_v3(member_id, ordinal, kind, line, key_id, value, flags, extra, quote, raw_line)
SELECT m.member_id, m.ordinal, m.kind, m.line, k.id, m.value, m.flags, m.extra, m.quote, m.raw_line
FROM metadata m JOIN meta_keys k ON k.key = m.key
WHERE m.member_id BETWEEN ?1 AND ?2 ORDER BY m.member_id, m.ordinal]]
      for a = lo, hi, chunk do
        local n, cerr = tx:run(copy, { { a, a + chunk - 1 } })
        if not n then return nil, cerr end
        if opts and opts.checkpoint then opts.checkpoint((a - lo + chunk) / math.max(1, hi - lo + 1)) end
      end
      local before = tx:value('SELECT count(*) FROM metadata')
      local after = tx:value('SELECT count(*) FROM metadata_v3')
      if before ~= after then return nil, string.format('metadata copy mismatch %s/%s', tostring(before), tostring(after)) end
      ok, err = tx:exec([[
DROP TABLE metadata;
ALTER TABLE metadata_v3 RENAME TO metadata;]])
      if not ok then return nil, err end
      if opts and opts.checkpoint then opts.checkpoint(1) end
      ok, err = tx:exec('CREATE INDEX metadata_key ON metadata(key_id, kind);')
      if not ok then return nil, err end
      if opts and opts.checkpoint then opts.checkpoint(1) end
      return true
    end,
    -- The old metadata pages are free after the copy: compact once.
    vacuum_after = true,
  },
  {
    version = 4,
    note = 'indexed browser folder ranges',
    sql = [[
CREATE INDEX files_browser_path ON files(jkk_normpath(path, 1));
CREATE INDEX library_files_browser_override ON library_files(jkk_normpath(path_override, 1)) WHERE path_override IS NOT NULL;
]],
  },
}

M.LATEST = MIGRATIONS[#MIGRATIONS].version

local function now_text()
  return os.date('!%Y-%m-%dT%H:%M:%SZ')
end
M.now_text = now_text

function M.version(db)
  local exists, err = db:value("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='schema_migrations'")
  if exists == nil then return nil, err end
  if exists == 0 then return 0 end
  local v, verr = db:value('SELECT max(version) FROM schema_migrations')
  if verr then return nil, verr end
  return v or 0
end

-- Refuses databases that were not created by JKK (unless empty) or that come
-- from a newer schema. Never deletes existing data; a migration rewrites
-- tables only inside one transaction (all or nothing).
-- opts.checkpoint(ratio): called between chunks of a long migration (may yield).
-- opts.on_migrate(version, note): called before each migration runs.
function M.ensure(db, opts)
  opts = opts or {}
  local table_count, err = db:value("SELECT count(*) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
  if table_count == nil then return nil, err end
  local current, verr = M.version(db)
  if current == nil then return nil, verr end
  if current == 0 and table_count > 0 then
    return nil, 'not_a_jkk_catalog'
  end
  if current > 0 then
    local kind = db:value("SELECT value FROM meta WHERE key='catalog_kind'")
    if kind ~= M.CATALOG_KIND then return nil, 'not_a_jkk_catalog' end
  end
  if current > M.LATEST then return nil, 'catalog_is_newer' end
  if current < M.LATEST and opts.readonly then return nil, 'catalog_needs_upgrade' end
  local existing = current > 0
  local vacuum = false
  for _, migration in ipairs(MIGRATIONS) do
    -- opts.target_version: stop at an older version (tests and tools only).
    if migration.version > current and migration.version <= (opts.target_version or M.LATEST) then
      if opts.on_migrate then opts.on_migrate(migration.version, migration.note) end
      local ok, merr = db:transaction(function(tx)
        if migration.version == 1 then
          local cok, cerr = tx:exec('CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL, note TEXT);')
          if not cok then return nil, cerr end
        end
        local mok, mmerr
        if migration.run then mok, mmerr = migration.run(tx, opts)
        else mok, mmerr = tx:exec(migration.sql) end
        if not mok then return nil, mmerr end
        if migration.version == 1 then
          local path_rule = (package.config:sub(1, 1) == '\\') and 'casefold_slash' or 'exact'
          local xok, xerr = tx:exec('CREATE UNIQUE INDEX files_path_key ON files(' .. M.path_key_sql(path_rule, 'path') .. ');')
          if not xok then return nil, xerr end
          local iok, ierr = tx:run('INSERT INTO meta(key, value) VALUES(?, ?)', {
            { 'catalog_kind', M.CATALOG_KIND },
            { 'path_rule', path_rule },
            { 'created_at', now_text() },
          })
          if not iok then return nil, ierr end
        end
        return tx:run('INSERT INTO schema_migrations(version, applied_at, note) VALUES(?, ?, ?)',
          { { migration.version, now_text(), migration.note } })
      end)
      if not ok then return nil, 'migration ' .. migration.version .. ' failed: ' .. tostring(merr) end
      current = migration.version
      vacuum = vacuum or (migration.vacuum_after and existing)
    end
  end
  if vacuum then
    -- Give the freed pages back to the disk (atomic; a failure, e.g. low disk
    -- space, only leaves the file larger: the migration is already committed).
    if opts.checkpoint then opts.checkpoint(1) end
    db:exec('VACUUM;')
  end
  return current
end

-- SQL expression for the path identity used to share `files` rows. Windows
-- paths are case-insensitive (ASCII) and accept both separators; elsewhere the
-- path is used as is. Always computed by SQLite, never by Lua, so both sides
-- of a comparison use the same folding regardless of the C locale.
function M.path_key_sql(rule, column)
  if rule == 'exact' then return column end
  return 'lower(replace(' .. column .. ", char(92), '/'))"
end

function M.path_rule(db)
  return db:value("SELECT value FROM meta WHERE key='path_rule'") or 'casefold_slash'
end

return M
