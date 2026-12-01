-- @noindex
-- JKK Media Browser - send files to the OS recycle bin / trash.
--
-- Replace mode removes the original variations, and "remove" here always
-- means the recycle bin. There is no permanent delete: if the OS refuses,
-- the files stay where they are and the caller is told, because a merge
-- that quietly destroys sources is not a merge anyone can trust.
--
-- Spec: docs/sausage_merge_spec.md sections 5 and 9.

local M = {}

M.TIMEOUT_MS = 30000

local function windows() return package.config:sub(1, 1) == '\\' end

local function exists(path)
  local file = io.open(path, 'rb')
  if file then file:close() return true end
  return false
end

-- Replaceable for tests. Returns true when the command was started.
function M.run(command)
  local r = rawget(_G, 'reaper')
  if r and type(r.ExecProcess) == 'function' then
    local ok, result = pcall(r.ExecProcess, command, M.TIMEOUT_MS)
    return ok and result ~= nil and result ~= false
  end
  local ok = os.execute(command)
  return ok and true or false
end

local function scratch(name)
  local ok, Paths = pcall(require, 'storage.paths')
  if ok and Paths and type(Paths.file) == 'function' then
    local path = Paths.file('audio_batch', name, true)
    if path then return path end
  end
  local temp = os.getenv('TEMP') or os.getenv('TMPDIR') or '/tmp'
  return tostring(temp):gsub('\\', '/') .. '/' .. name
end

local function write_all(path, text)
  local file = io.open(path, 'wb')
  if not file then return false end
  file:write(text)
  file:close()
  return true
end

function M.available()
  local r = rawget(_G, 'reaper')
  if windows() then return true end
  if r and type(r.GetOS) == 'function' then return tostring(r.GetOS()):find('OSX', 1, true) ~= nil end
  return false
end

-- paths: files to move to the recycle bin.
-- Returns removed count and a list of { path, reason } for everything that
-- is still on disk afterwards.
function M.send(paths)
  local wanted = {}
  for _, path in ipairs(paths or {}) do
    if exists(path) then wanted[#wanted + 1] = path end
  end
  if #wanted == 0 then return 0, {} end
  if not M.available() then
    local failures = {}
    for _, path in ipairs(wanted) do failures[#failures + 1] = { path = path, reason = 'no recycle bin on this system' } end
    return 0, failures
  end

  local stamp = tostring(os.time()) .. '_' .. tostring(math.random(1000, 9999))
  local list = scratch('sausage_trash_' .. stamp .. '.txt')
  local lines = {}
  for index, path in ipairs(wanted) do lines[index] = (path:gsub('/', windows() and '\\' or '/')) end
  if not write_all(list, table.concat(lines, '\n')) then
    return 0, { { path = wanted[1], reason = 'cannot write the file list' } }
  end

  local command
  if windows() then
    -- Microsoft.VisualBasic is the only documented way to reach the recycle
    -- bin from a script; one PowerShell run handles the whole batch.
    local script = scratch('sausage_trash_' .. stamp .. '.ps1')
    local body = table.concat({
      'Add-Type -AssemblyName Microsoft.VisualBasic',
      'Get-Content -LiteralPath "' .. list:gsub('/', '\\') .. '" | ForEach-Object {',
      '  if ($_ -ne "") {',
      '    try { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($_, "OnlyErrorDialogs", "SendToRecycleBin") } catch {}',
      '  }',
      '}',
    }, '\r\n')
    if not write_all(script, body) then
      os.remove(list)
      return 0, { { path = wanted[1], reason = 'cannot write the helper script' } }
    end
    command = 'powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "'
      .. script:gsub('/', '\\') .. '"'
    M.run(command)
    os.remove(script)
  else
    local items = {}
    for index, path in ipairs(wanted) do items[index] = 'POSIX file "' .. path:gsub('"', '\\"') .. '"' end
    command = "osascript -e 'tell application \"Finder\" to delete { " .. table.concat(items, ', ') .. " }'"
    M.run(command)
  end
  os.remove(list)

  -- The only answer that counts is whether the files are gone.
  local removed, failures = 0, {}
  for _, path in ipairs(wanted) do
    if exists(path) then
      failures[#failures + 1] = { path = path, reason = 'still on disk (in use, or the recycle bin refused it)' }
    else
      removed = removed + 1
    end
  end
  return removed, failures
end

return M
