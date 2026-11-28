-- @noindex
--[[
JKK Media Browser
Module: setup/extension_installer.lua

Copies the JKK native extensions that ship next to this browser
(Scripts/JKK_ReaTools/Extensions/<Name>/bin) into REAPER's UserPlugins
folder. Only ever called after the user confirmed a plan (setup wizard or
Settings > System). Paths are computed from the script location and
GetResourcePath(); nothing is hard-coded.

  local Installer = require('setup.extension_installer')
  local plan = Installer.plan(reaper, Installer.EXTENSIONS.sqlite, script_dir)
  plan.action: install | update | replace | same | pending_restart | keep_newer
               | reapack_owned | no_bundle | unsupported
  local ok, result = Installer.apply(reaper, plan)   -- only for install/update/replace

Windows keeps a loaded DLL open: it cannot be deleted or overwritten, but it
CAN be renamed (verified on Windows 11, see docs/INSTALL_SETUP_SPEC.md §5.3).
An update therefore renames the loaded file to JKK_old_<n>_<dll>.bak (REAPER
keeps using it until it quits; the name no longer starts with reaper_ and
does not end in .dll, so REAPER never loads it) and moves the new file into
place. The next cold start of the browser deletes the .bak files.
]]

local Sha = require('setup.sha256')

local M = {}

M.EXTENSIONS = {
  sqlite = {
    id = 'sqlite', name = 'JKK SQLite', folder = 'JKK_SQLite', ext_file = 'JKK_SQLite.ext',
    dll = 'reaper_jkk_sqlite-x64.dll', mac_dylib = 'reaper_jkk_sqlite.dylib',
    version_api = 'JKK_SQLite_Version', min_version = '1.2.0',
    reapack_filter = 'JKK SQLite',
    without = 'The browser uses the standard database (FileList). Install it to use the high-speed database.',
  },
  filedrag = {
    id = 'filedrag', name = 'JKK FileDrag', folder = 'JKK_FileDrag', ext_file = 'JKK_FileDrag.ext',
    dll = 'reaper_jkk_filedrag-x64.dll', version_api = 'JKK_FileDrag_Version', min_version = '1.0.0',
    reapack_filter = 'JKK FileDrag',
    without = 'Dragging files out of the browser uses the built-in Arrange drop only.',
  },
}
M.ORDER = { 'sqlite', 'filedrag' }
M.MAX_OLD = 9

local function norm(p) return (tostring(p or ''):gsub('\\', '/'):gsub('/+$', '')) end

function M.exists(path)
  local f = path and io.open(path, 'rb')
  if f then f:close(); return true end
  return false
end

local function read_all(path)
  local f, err = io.open(path, 'rb')
  if not f then return nil, err end
  local data = f:read('a')
  f:close()
  return data
end

function M.platform_supported(r)
  r = r or reaper
  local os_name = r and type(r.GetOS) == 'function' and tostring(r.GetOS()) or ''
  if os_name ~= 'Win64' then return false end
  local app = r and type(r.GetAppVersion) == 'function' and tostring(r.GetAppVersion()):lower() or ''
  return not app:find('arm64', 1, true)
end

function M.sqlite_on_mac(r, spec)
  r = r or reaper
  local os_name = r and type(r.GetOS) == 'function' and r.GetOS()
  return spec.id == 'sqlite' and (os_name == 'OSX64' or os_name == 'macOS-arm64' or os_name == 'OSXarm64')
end

function M.filename(r, spec)
  return M.sqlite_on_mac(r, spec) and spec.mac_dylib or spec.dll
end

function M.userplugins_dir(r)
  r = r or reaper
  if not (r and type(r.GetResourcePath) == 'function') then return nil end
  local ok, base = pcall(r.GetResourcePath)
  if not ok or type(base) ~= 'string' or base == '' then return nil end
  return norm(base) .. '/UserPlugins'
end

function M.installed_path(r, spec)
  local dir = M.userplugins_dir(r)
  return dir and (dir .. '/' .. M.filename(r, spec)) or nil
end

-- 'x.y.z' of the extension REAPER has loaded, or nil
function M.loaded_version(r, spec)
  r = r or reaper
  local f = r and r[spec.version_api]
  if type(f) ~= 'function' then return nil end
  local ok, text = pcall(f)
  if not ok then return nil end
  text = tostring(text or '')
  return text:match('ext=(%d+%.%d+%.%d+)') or text:match('(%d+%.%d+%.%d+)') or nil
end

local function bundle_roots(script_dir)
  local dir = norm(script_dir)
  local parent = dir:match('^(.*)/[^/]+$')
  local roots = {}
  if parent then roots[#roots + 1] = parent .. '/Extensions' end
  roots[#roots + 1] = dir .. '/Extensions'
  return roots
end

-- { path=plugin, version='1.2.0'|'', ext_path=.ext } | nil
function M.locate_bundle(spec, script_dir, r)
  if type(script_dir) ~= 'string' or script_dir == '' then return nil end
  local filename = M.filename(r, spec)
  for _, root in ipairs(bundle_roots(script_dir)) do
    local base = root .. '/' .. spec.folder
    local plugin = base .. '/bin/' .. filename
    if M.exists(plugin) then
      local version = ''
      local meta = read_all(base .. '/' .. spec.ext_file)
      if meta then version = meta:match('@version%s+([%d%.]+)') or '' end
      return { path = plugin, version = version, ext_path = base .. '/' .. spec.ext_file }
    end
  end
  return nil
end

local function compare(a, b)
  local A, B = {}, {}
  for n in tostring(a or ''):gmatch('%d+') do A[#A + 1] = tonumber(n) end
  for n in tostring(b or ''):gmatch('%d+') do B[#B + 1] = tonumber(n) end
  if #A == 0 or #B == 0 then return nil end
  for i = 1, math.max(#A, #B) do
    local x, y = A[i] or 0, B[i] or 0
    if x ~= y then return x < y and -1 or 1 end
  end
  return 0
end
M.compare_versions = compare

-- true when ReaPack says it installed this file (then ReaPack must update it)
function M.reapack_owned(r, path)
  r = r or reaper
  if not (r and type(r.ReaPack_GetOwner) == 'function') then return false end
  local base = r.GetResourcePath and norm(r.GetResourcePath()) or ''
  local rel = norm(path)
  if base ~= '' and rel:sub(1, #base + 1):lower() == (base .. '/'):lower() then rel = rel:sub(#base + 2) end
  for _, candidate in ipairs({ rel, path }) do
    local ok, entry = pcall(r.ReaPack_GetOwner, candidate, '')
    if ok and entry then
      if type(r.ReaPack_FreeEntry) == 'function' then pcall(r.ReaPack_FreeEntry, entry) end
      return true
    end
  end
  return false
end

function M.plan(r, spec, script_dir)
  r = r or reaper
  local plan = { spec = spec, name = spec.name }
  if not M.platform_supported(r) and not M.sqlite_on_mac(r, spec) then
    plan.action = 'unsupported'
    return plan
  end
  local bundle = M.locate_bundle(spec, script_dir, r)
  plan.dest = M.installed_path(r, spec)
  plan.loaded_version = M.loaded_version(r, spec)
  if not bundle then plan.action = 'no_bundle'; return plan end
  if not plan.dest then plan.action = 'no_bundle'; plan.reason = 'REAPER resource path unavailable'; return plan end
  plan.src = bundle.path
  plan.bundled_version = bundle.version
  local src_hash, err = Sha.file(plan.src)
  if not src_hash then plan.action = 'no_bundle'; plan.reason = tostring(err); return plan end
  plan.src_hash = src_hash
  if not M.exists(plan.dest) then plan.action = 'install'; return plan end
  plan.dest_hash = Sha.file(plan.dest)
  if plan.dest_hash == plan.src_hash then
    local loaded = plan.loaded_version
    local cmp = loaded and compare(loaded, bundle.version)
    if not loaded or (cmp and cmp < 0) then plan.action = 'pending_restart' else plan.action = 'same' end
    return plan
  end
  if M.reapack_owned(r, plan.dest) then plan.action = 'reapack_owned'; return plan end
  local cmp = plan.loaded_version and compare(plan.loaded_version, bundle.version)
  if cmp and cmp > 0 then plan.action = 'keep_newer'
  elseif cmp == 0 then plan.action = 'replace' -- same version, different build: explicit choice only
  else plan.action = 'update' end
  return plan
end

local function write_all(path, data)
  local f, err = io.open(path, 'wb')
  if not f then return nil, err end
  local ok, werr = f:write(data)
  local closed, cerr = f:close()
  if not ok then return nil, werr end
  if not closed then return nil, cerr end
  return true
end

function M.old_path(dir, spec, n, r)
  return dir .. '/JKK_old_' .. n .. '_' .. M.filename(r, spec):gsub('%.%w+$', '') .. '.bak'
end

local function temp_path(dir, spec, r)
  return dir .. '/JKK_new_' .. M.filename(r, spec):gsub('%.%w+$', '') .. '.tmp'
end

local function free_old_slot(dir, spec, r)
  for n = 1, M.MAX_OLD do
    local p = M.old_path(dir, spec, n, r)
    if not M.exists(p) or os.remove(p) then return p end
  end
  return nil
end

-- ok, { message, restart_required, backup } | nil, err
function M.apply(r, plan)
  r = r or reaper
  local action = plan and plan.action
  if action ~= 'install' and action ~= 'update' and action ~= 'replace' then
    return nil, 'nothing to copy (' .. tostring(action) .. ')'
  end
  local dir = plan.dest:match('^(.*)/[^/]+$')
  if not M.exists(plan.src) then return nil, 'bundled file not found: ' .. tostring(plan.src) end
  if type(r.RecursiveCreateDirectory) == 'function' then pcall(r.RecursiveCreateDirectory, dir, 0) end
  local data, rerr = read_all(plan.src)
  if not data then return nil, 'cannot read ' .. plan.src .. ': ' .. tostring(rerr) end
  if Sha.hex(data) ~= plan.src_hash then return nil, 'bundled file changed after the plan was made; run the check again' end
  -- the destination must still be what the plan saw
  local now_exists = M.exists(plan.dest)
  if (action == 'install') == now_exists then return nil, 'UserPlugins changed after the plan was made; run the check again' end
  if now_exists and Sha.file(plan.dest) ~= plan.dest_hash then
    return nil, 'UserPlugins changed after the plan was made; run the check again'
  end
  local tmp = temp_path(dir, plan.spec, r)
  os.remove(tmp)
  local ok, werr = write_all(tmp, data)
  if not ok then os.remove(tmp); return nil, 'cannot write to UserPlugins: ' .. tostring(werr) end
  if Sha.file(tmp) ~= plan.src_hash then os.remove(tmp); return nil, 'copy verification failed' end
  local backup
  if now_exists then
    backup = free_old_slot(dir, plan.spec, r)
    if not backup then os.remove(tmp); return nil, 'too many old copies are still in use; restart REAPER first' end
    local moved, merr = os.rename(plan.dest, backup)
    if not moved then os.remove(tmp); return nil, 'cannot move the current file aside: ' .. tostring(merr) end
  end
  local placed, perr = os.rename(tmp, plan.dest)
  if not placed then
    if backup then os.rename(backup, plan.dest) end -- put the original back
    os.remove(tmp)
    return nil, 'cannot place the new file: ' .. tostring(perr)
  end
  return true, { restart_required = true, backup = backup, dest = plan.dest }
end

-- Removes JKK_old_*.bak / JKK_new_*.tmp left by an update. Files REAPER still
-- holds fail to delete and are retried on the next start. Exact names only.
function M.cleanup_old(r)
  local dir = M.userplugins_dir(r)
  if not dir then return 0 end
  local removed = 0
  for _, id in ipairs(M.ORDER) do
    local spec = M.EXTENSIONS[id]
    for n = 1, M.MAX_OLD do
      if os.remove(M.old_path(dir, spec, n, r)) then removed = removed + 1 end
    end
    os.remove(temp_path(dir, spec, r))
  end
  return removed
end

return M
