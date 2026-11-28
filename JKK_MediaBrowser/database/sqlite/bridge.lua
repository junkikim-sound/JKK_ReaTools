-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/bridge.lua

Purpose
  Thin Lua wrapper over the reaper_jkk_sqlite extension (reaper.JKK_SQLite_*).
  Owns the value codec, statement caching, paging cursors and transactions.
  No SQL schema knowledge lives here.

Public API
  local Bridge = require('database.sqlite.bridge')
  local info, reason = Bridge.runtime()      -- nil + 'extension_missing' | 'fts5_missing' | 'trigram_missing'
  local db, err = Bridge.open(path, { readonly = false, create = true })
  db:exec(sql)                         -> true | nil, err
  db:rows(sql, params)                 -> { row, ... } | nil, err   (row = array, NULL = nil, row.n = column count)
  db:first(sql, params)                -> row | false (no row) | nil, err
  db:value(sql, params)                -> value | nil (no row / NULL) , err
  db:run(sql, param_rows)              -> executed count | nil, err  (batch; param_rows = { {..}, {..} };
                                          nil = run once without parameters, {} = no-op;
                                          rows with trailing nils need an explicit n field)
  db:cursor(sql, params)               -> cursor; cursor:fetch(n) -> rows, done | nil, err; cursor:close()
  db:transaction(fn, mode)             -> fn results | nil, err   (BEGIN IMMEDIATE by default;
                                          fn rolls back by raising or returning nil, err)
  db:backup(dest_path)                 -> true | nil, err
  db:close()

Values
  Lua nil -> NULL, integer -> INTEGER, float -> REAL, boolean -> 0/1,
  string -> TEXT, Bridge.blob(s) -> BLOB. Results come back the same way
  (BLOB as Bridge.blob objects).
]]

local M = {}

local Blob = {}
Blob.__index = Blob
function M.blob(bytes) return setmetatable({ bytes = bytes or '' }, Blob) end
function M.is_blob(v) return getmetatable(v) == Blob end

local function api() return reaper end

-- Parses "ext=1.0.0;sqlite=3.54.1;fts5=1;trigram=1;source=embedded".
local function parse_version(text)
  local info = {}
  for key, value in tostring(text or ''):gmatch('([%w_]+)=([^;]*)') do info[key] = value end
  info.fts5 = info.fts5 == '1'
  info.trigram = info.trigram == '1'
  return info
end

local runtime_cache = nil
function M.runtime(force)
  if runtime_cache and not force then return runtime_cache.info, runtime_cache.reason end
  local r = api()
  local info, reason = nil, nil
  if not (r and type(r.JKK_SQLite_Version) == 'function') then
    reason = 'extension_missing'
  else
    local ok, text = pcall(r.JKK_SQLite_Version)
    if not ok then
      reason = 'extension_missing'
    else
      info = parse_version(text)
      if not info.fts5 then reason = 'fts5_missing'
      elseif not info.trigram then reason = 'trigram_missing' end
      if reason then info = nil end
    end
  end
  runtime_cache = { info = info, reason = reason }
  return info, reason
end

function M.reset_runtime_cache() runtime_cache = nil end

-- ---- codec -------------------------------------------------------------------
local byte, sub, find, format, concat = string.byte, string.sub, string.find, string.format, table.concat
local math_type = math.type

local function to_hex(s)
  return (s:gsub('.', function(c) return format('%02x', byte(c)) end))
end
local function from_hex(h)
  return (h:gsub('%x%x', function(x) return string.char(tonumber(x, 16)) end))
end

local function pack_value(out, n, v)
  local t = type(v)
  if v == nil then
    out[n + 1] = 'n'; return n + 1
  elseif t == 'number' then
    if math_type(v) == 'integer' then
      out[n + 1] = 'i'; out[n + 2] = tostring(v); out[n + 3] = ';'; return n + 3
    else
      out[n + 1] = format('r%.17g;', v); return n + 1
    end
  elseif t == 'boolean' then
    out[n + 1] = v and 'i1;' or 'i0;'; return n + 1
  elseif t == 'string' then
    if find(v, '\0', 1, true) then
      local h = to_hex(v)
      out[n + 1] = 'x'; out[n + 2] = tostring(#h); out[n + 3] = ':'; out[n + 4] = h; return n + 4
    end
    out[n + 1] = 't'; out[n + 2] = tostring(#v); out[n + 3] = ':'; out[n + 4] = v; return n + 4
  elseif M.is_blob(v) then
    local h = to_hex(v.bytes)
    out[n + 1] = 'b'; out[n + 2] = tostring(#h); out[n + 3] = ':'; out[n + 4] = h; return n + 4
  end
  error('cannot bind value of type ' .. t, 3)
end

-- params: array (may contain nil; params.n or #params gives the count)
function M.pack(params, out, n)
  out, n = out or {}, n or 0
  if params then
    local count = params.n or #params
    for i = 1, count do n = pack_value(out, n, params[i]) end
  end
  return out, n
end

function M.pack_string(params)
  local out, n = M.pack(params)
  return concat(out, '', 1, n)
end

-- Decodes "c<ncols>;<values>D|M|E<len>:<msg>". Returns rows, status, error.
function M.unpack(s)
  local p = 1
  local _, e, ncols = find(s, '^c(%d+);', p)
  if not e then return nil, 'E', 'malformed result: ' .. sub(s, 1, 40) end
  ncols = tonumber(ncols)
  p = e + 1
  local rows, nrows = {}, 0
  local len = #s
  while p <= len do
    local tag = byte(s, p)
    if tag == 68 then return rows, 'D' end                    -- D
    if tag == 77 then return rows, 'M' end                    -- M
    if tag == 69 then                                         -- E
      local _, ce, l = find(s, '^(%d+):', p + 1)
      local msg = ce and sub(s, ce + 1, ce + tonumber(l)) or 'unknown error'
      return rows, 'E', msg
    end
    if ncols == 0 then return nil, 'E', 'malformed result: values without columns' end
    local row = { n = ncols }
    for c = 1, ncols do
      tag = byte(s, p)
      if tag == 110 then                                     -- n
        p = p + 1
      elseif tag == 105 or tag == 114 then                   -- i / r
        local semi = find(s, ';', p + 1, true)
        if not semi then return nil, 'E', 'malformed number' end
        local num = sub(s, p + 1, semi - 1)
        row[c] = tag == 105 and math.tointeger(tonumber(num)) or tonumber(num)
        if row[c] == nil then row[c] = tonumber(num) end
        p = semi + 1
      elseif tag == 116 or tag == 120 then                   -- t / x
        local colon = find(s, ':', p + 1, true)
        if not colon then return nil, 'E', 'malformed text' end
        local l = tonumber(sub(s, p + 1, colon - 1))
        local v = sub(s, colon + 1, colon + l)
        if tag == 120 then v = from_hex(v) end
        row[c] = v
        p = colon + 1 + l
      else
        return nil, 'E', 'malformed value tag at ' .. p
      end
    end
    nrows = nrows + 1
    rows[nrows] = row
  end
  return nil, 'E', 'result has no terminator'
end

-- ---- database ------------------------------------------------------------------
local Db = {}
Db.__index = Db

local function last_error(self)
  return api().JKK_SQLite_Error(self.h)
end

function M.open(path, opts)
  opts = opts or {}
  local info, reason = M.runtime()
  if not info then return nil, reason end
  local flags = 0
  if opts.readonly then flags = flags | 1 end
  if opts.create then flags = flags | 2 end
  local h = api().JKK_SQLite_Open(path, flags)
  if not h or h == 0 then return nil, api().JKK_SQLite_Error(0) end
  local self = setmetatable({ h = h, path = path, readonly = opts.readonly == true, cache = {}, cursors = {}, tx_depth = 0 }, Db)
  local ok, err = self:exec('PRAGMA foreign_keys=ON;')
  if not ok then self:close(); return nil, err end
  if not self.readonly and opts.wal ~= false then
    local mode = self:value('PRAGMA journal_mode=WAL;')
    if mode ~= 'wal' and path ~= ':memory:' then self.journal_warning = tostring(mode) end
    self:exec('PRAGMA synchronous=FULL;')
  end
  return self
end

function Db:is_open() return self.h ~= nil end

function Db:exec(sql)
  if not self.h then return nil, 'database is closed' end
  if api().JKK_SQLite_Exec(self.h, sql) then return true end
  return nil, last_error(self)
end

function M.has_background()
  local r = api()
  return r and r.JKK_SQLite_WorkStart and r.JKK_SQLite_WorkPoll and r.JKK_SQLite_WorkCancel
end

-- Only job-owned connections opt in. The coroutine releases control while
-- SQLite owns the connection, including during a single expensive statement.
function Db:work(sql, params, following_sql)
  if not self.background then
    local ok, err
    if params then ok, err = self:run(sql, { params }) else ok, err = self:exec(sql) end
    if ok and following_sql then return self:exec(following_sql) end
    return ok, err
  end
  if following_sql then sql = sql .. ';\n' .. following_sql end
  if not api().JKK_SQLite_WorkStart(self.h, sql, params and M.pack_string(params) or '') then
    return nil, last_error(self)
  end
  self.working = true
  return coroutine.yield()
end

function Db:poll_work()
  local status = api().JKK_SQLite_WorkPoll(self.h)
  if status == 0 then return false end
  self.working = nil
  if status == 1 then return true, true end
  return true, nil, status == -2 and 'cancelled' or last_error(self)
end

function Db:cancel_work()
  if self.working then api().JKK_SQLite_WorkCancel(self.h) end
end

function Db:statement(sql)
  if not self.h then return nil, 'database is closed' end
  local st = self.cache[sql]
  if st then return st end
  st = api().JKK_SQLite_Prepare(self.h, sql)
  if not st or st == 0 then return nil, last_error(self) end
  self.cache[sql] = st
  return st
end

local function bind(self, st, params)
  local packed = params and M.pack_string(params) or ''
  if not api().JKK_SQLite_Bind(st, packed) then return nil, last_error(self) end
  return true
end

local STEP_ROWS = 512

-- Steps st to completion (st must already be bound).
local function drain(self, st, limit)
  local all, n = {}, 0
  while true do
    local _, packed = api().JKK_SQLite_Step(st, STEP_ROWS)
    local rows, status, err = M.unpack(packed or '')
    if not rows then return nil, err or last_error(self) end
    for i = 1, #rows do n = n + 1; all[n] = rows[i] end
    if status == 'E' then return nil, err end
    if status == 'D' then return all end
    if limit and n >= limit then
      api().JKK_SQLite_Bind(st, '') -- reset; abandons the rest of the result
      return all
    end
  end
end

function Db:rows(sql, params, limit)
  local st, err = self:statement(sql)
  if not st then return nil, err end
  local ok, berr = bind(self, st, params)
  if not ok then return nil, berr end
  local rows, derr = drain(self, st, limit)
  api().JKK_SQLite_Bind(st, '') -- release read locks held by an unfinished statement
  return rows, derr
end

function Db:first(sql, params)
  local rows, err = self:rows(sql, params, 1)
  if not rows then return nil, err end
  return rows[1] or false
end

function Db:value(sql, params)
  local row, err = self:first(sql, params)
  if row == nil then return nil, err end
  if row == false then return nil end
  return row[1]
end

-- Executes sql once per entry of param_rows (one native call per chunk).
function Db:run(sql, param_rows)
  local st, err = self:statement(sql)
  if not st then return nil, err end
  if param_rows ~= nil and #param_rows == 0 then return 0 end -- empty batch: nothing to run
  if param_rows == nil then
    local n = api().JKK_SQLite_Run(st, '')
    if n < 0 then return nil, last_error(self) end
    return n
  end
  local total = 0
  local out, n, rows_in_chunk = {}, 0, 0
  local function flush()
    if rows_in_chunk == 0 then return true end
    local done = api().JKK_SQLite_Run(st, concat(out, '', 1, n))
    if done < 0 then return nil, last_error(self) end
    total = total + done
    out, n, rows_in_chunk = {}, 0, 0
    return true
  end
  for i = 1, #param_rows do
    out, n = M.pack(param_rows[i], out, n)
    rows_in_chunk = rows_in_chunk + 1
    if n > 20000 then
      local ok, ferr = flush()
      if not ok then return nil, ferr end
    end
  end
  local ok, ferr = flush()
  if not ok then return nil, ferr end
  return total
end

-- Paging cursor with its own statement (safe to interleave with other queries).
local Cursor = {}
Cursor.__index = Cursor

function Db:cursor(sql, params)
  if not self.h then return nil, 'database is closed' end
  local st = api().JKK_SQLite_Prepare(self.h, sql)
  if not st or st == 0 then return nil, last_error(self) end
  local ok, err = bind(self, st, params)
  if not ok then api().JKK_SQLite_Finalize(st); return nil, err end
  local c = setmetatable({ db = self, st = st, done = false }, Cursor)
  self.cursors[c] = true
  return c
end

function Cursor:fetch(max_rows)
  if self.done or not self.st then return {}, true end
  local _, packed = api().JKK_SQLite_Step(self.st, max_rows or STEP_ROWS)
  local rows, status, err = M.unpack(packed or '')
  if not rows or status == 'E' then
    self:close()
    return nil, err or 'cursor step failed'
  end
  if status == 'D' then self:close() end
  return rows, status == 'D'
end

function Cursor:close()
  if self.st then
    api().JKK_SQLite_Finalize(self.st)
    self.st = nil
  end
  self.done = true
  if self.db then self.db.cursors[self] = nil end
end

-- Runs fn(db) inside a transaction. Nested calls use SAVEPOINTs.
function Db:transaction(fn, mode)
  local depth = self.tx_depth
  local ok, err
  if depth == 0 then
    ok, err = self:exec('BEGIN ' .. (mode or 'IMMEDIATE') .. ';')
  else
    ok, err = self:exec('SAVEPOINT jkk_sp' .. depth .. ';')
  end
  if not ok then return nil, err end
  self.tx_depth = depth + 1
  local results = table.pack(pcall(fn, self))
  self.tx_depth = depth
  -- fn fails by raising an error or by returning nil, err (nil as first value).
  local success = results[1] and (results.n == 1 or results[2] ~= nil)
  if success then
    local cok, cerr
    if depth == 0 then cok, cerr = self:exec('COMMIT;')
    else cok, cerr = self:exec('RELEASE jkk_sp' .. depth .. ';') end
    if cok then return table.unpack(results, 2, results.n) end
    err = cerr
  else
    err = results[1] and results[3] or results[2]
  end
  if depth == 0 then self:exec('ROLLBACK;')
  else self:exec('ROLLBACK TO jkk_sp' .. depth .. '; RELEASE jkk_sp' .. depth .. ';') end
  return nil, err
end

function Db:begin(mode)
  if self.tx_depth ~= 0 then return nil, 'transaction already open' end
  local ok, err = self:exec('BEGIN ' .. (mode or 'IMMEDIATE') .. ';')
  if ok then self.tx_depth = 1 end
  return ok, err
end
function Db:commit()
  local ok, err = self:exec('COMMIT;')
  if ok then self.tx_depth = 0 end
  return ok, err
end
function Db:rollback()
  local ok, err = self:exec('ROLLBACK;')
  self.tx_depth = 0
  return ok, err
end

function Db:backup(dest_path)
  if not self.h then return nil, 'database is closed' end
  if api().JKK_SQLite_Backup(self.h, dest_path) then return true end
  return nil, last_error(self)
end

function Db:close()
  if not self.h then return true end
  for c in pairs(self.cursors) do c:close() end
  for _, st in pairs(self.cache) do api().JKK_SQLite_Finalize(st) end
  self.cache = {}
  local ok = api().JKK_SQLite_Close(self.h)
  if not ok then return nil, last_error(self) end
  self.h = nil
  return true
end

return M
