-- @noindex
--[[
JKK Media Browser
Module: database/integration/reaper_ini_writer.lua
version: 1.0.0

Prepares safe USER metadata column registration for [reaper_explorer].
The browser UI uses queue_user_column() only: it never writes the active
REAPER.ini while REAPER is running. The generated PowerShell script checks
that REAPER is closed, creates a timestamped backup and applies queued keys.
ensure_user_column() is a low-level transactional helper for disposable INI
copies and offline maintenance; do not call it against a live REAPER session.
]]

local Discovery = require("database.catalog.db_discovery")
local JkkPaths = require("storage.paths")
local M = {}
M.VERSION = "0.1.0"

local function trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function split_preserve_eol(text)
  local lines = {}
  local pos = 1
  local length = #text
  while pos <= length do
    local newline = text:find("\n", pos, true)
    if newline then
      local raw = text:sub(pos, newline - 1)
      local eol = "\n"
      if raw:sub(-1) == "\r" then
        raw = raw:sub(1, -2)
        eol = "\r\n"
      end
      lines[#lines + 1] = { text = raw, eol = eol }
      pos = newline + 1
    else
      lines[#lines + 1] = { text = text:sub(pos), eol = "" }
      pos = length + 1
    end
  end
  if length == 0 then return {} end
  return lines
end

local function join_preserve_eol(lines)
  local out = {}
  for _, line in ipairs(lines) do out[#out + 1] = line.text .. (line.eol or "") end
  return table.concat(out)
end

local function newline_for(lines)
  for _, line in ipairs(lines) do
    if line.eol and line.eol ~= "" then return line.eol end
  end
  return "\r\n"
end

local function find_explorer_section(lines)
  local start_index, next_index
  for i, line in ipairs(lines) do
    local name = trim(line.text):match("^%[([^%]]+)%]$")
    if name then
      if name:lower() == "reaper_explorer" then
        start_index = i
      elseif start_index then
        next_index = i
        break
      end
    end
  end
  return start_index, next_index
end

local function get_user_column_indices(section)
  local indices, existing_by_key, max_index = {}, {}, -1
  for key, value in pairs(section or {}) do
    if type(key) == "string" then
      local index_text, field = key:match("^user(%d+)_(%a+)$")
      if index_text then
        local index = tonumber(index_text)
        if index then
          indices[index] = indices[index] or {}
          indices[index][field] = value
          if index > max_index then max_index = index end
        end
      end
    end
  end
  for index, fields in pairs(indices) do
    if fields.key and fields.key ~= "" then
      existing_by_key[fields.key:lower()] = {
        index = index, key = fields.key,
        description = fields.desc, flags = tonumber(fields.flags),
      }
    end
  end
  return existing_by_key, max_index
end

function M.build_updated_text(text, key, description, flags)
  if type(text) ~= "string" then return nil, "INI text must be a string" end
  key = trim(key)
  description = trim(description)
  flags = tonumber(flags) or 1

  if key == "" then return nil, "Metadata tag/key is empty" end
  if key:find("[\r\n=]") then return nil, "Metadata tag/key cannot contain a newline or '='" end
  if description == "" then description = key end
  if description:find("[\r\n]") then return nil, "Column description cannot contain a newline" end

  local sections, parse_error = Discovery.parse_ini(text)
  if not sections then return nil, parse_error end
  local explorer = sections.reaper_explorer or sections.REAPER_EXPLORER
  if not explorer then return nil, "The [reaper_explorer] section was not found" end

  local existing, max_index = get_user_column_indices(explorer)
  local already = existing[key:lower()]
  if already then
    return text, {
      added = false,
      index = already.index,
      key = already.key,
      description = already.description,
      flags = already.flags,
    }
  end

  local new_index = max_index + 1
  local lines = split_preserve_eol(text)
  local section_start, next_section = find_explorer_section(lines)
  if not section_start then return nil, "Could not locate [reaper_explorer] in raw INI text" end

  local insert_at = next_section or (#lines + 1)
  -- Keep blank separator lines after the newly inserted key triplet.
  while insert_at > section_start + 1 and trim(lines[insert_at - 1].text) == "" do
    insert_at = insert_at - 1
  end

  local eol = newline_for(lines)
  local inserted = {
    { text = string.format("user%d_key=%s", new_index, key), eol = eol },
    { text = string.format("user%d_desc=%s", new_index, description), eol = eol },
    { text = string.format("user%d_flags=%d", new_index, math.floor(flags)), eol = eol },
  }

  if insert_at > 1 and lines[insert_at - 1] and lines[insert_at - 1].eol == "" then
    lines[insert_at - 1].eol = eol
  end
  for i = #inserted, 1, -1 do table.insert(lines, insert_at, inserted[i]) end

  return join_preserve_eol(lines), {
    added = true,
    index = new_index,
    key = key,
    description = description,
    flags = math.floor(flags),
  }
end

-- Remove one specifically selected USER column registration from INI text.
-- Do not renumber other REAPER columns or touch any unrelated INI settings.
function M.build_removed_text(text,key)
  if type(text)~='string' then return nil,'INI text must be a string' end
  key=trim(key)
  if key=='' then return nil,'Metadata key is empty' end
  local sections,err=Discovery.parse_ini(text)
  if not sections then return nil,err end
  local section=sections.reaper_explorer or sections.REAPER_EXPLORER
  if not section then return text,{removed=false} end
  local existing=get_user_column_indices(section)
  local entry=existing[key:lower()]
  if not entry then return text,{removed=false} end
  local lines=split_preserve_eol(text)
  local first,last=find_explorer_section(lines)
  if not first then return nil,'Cannot locate REAPER Explorer section' end
  local count=0
  for i=(last or (#lines+1))-1,first+1,-1 do
    local index,field=lines[i].text:match('^%s*user(%d+)_(%a+)%s*=')
    if tonumber(index)==entry.index and (field=='key' or field=='desc' or field=='flags') then
      table.remove(lines,i);count=count+1
    end
  end
  if count==0 then return nil,'REAPER column registration could not be located in INI' end
  return join_preserve_eol(lines),{removed=true,index=entry.index}
end

local function read_file(path)
  local file, err = io.open(path, "rb")
  if not file then return nil, err end
  local content = file:read("*a")
  file:close()
  return content
end

local function write_file(path, content)
  local file, err = io.open(path, "wb")
  if not file then return nil, err end
  local ok, write_error = file:write(content)
  if not ok then file:close(); return nil, write_error end
  file:flush()
  file:close()
  return true
end

local function file_exists(path)
  local file = io.open(path, "rb")
  if file then file:close(); return true end
  return false
end

local function write_utf8_bom_file(path, content)
  -- Windows PowerShell 5.1 reliably reads non-ASCII script literals when the
  -- UTF-8 source file carries a BOM.
  return write_file(path, "\239\187\191" .. content)
end

local function replace_with_backup(path, content)
  local temp = path .. ".jkk_tmp"
  local backup,backup_err = JkkPaths.unique("reaper_ini", "REAPER.ini.jkk_media_browser_" .. os.date("%Y%m%d_%H%M%S") .. ".bak")
  if not backup then return nil,"Could not prepare JKK backup: "..tostring(backup_err) end
  local ok, err = write_file(temp, content)
  if not ok then return nil, "Could not write temporary INI: " .. tostring(err) end

  local moved_original, move_error = os.rename(path, backup)
  if not moved_original then
    os.remove(temp)
    return nil, "Could not create REAPER.ini backup: " .. tostring(move_error)
  end

  local moved_new, new_error = os.rename(temp, path)
  if not moved_new then
    local restored, restore_error = os.rename(backup, path)
    os.remove(temp)
    return nil, "Could not install updated REAPER.ini: " .. tostring(new_error)
      .. (restored and " (original restored)" or "; restore failed: " .. tostring(restore_error))
  end
  return backup
end


local function ps_quote(value)
  return "'" .. tostring(value or ""):gsub("'", "''") .. "'"
end

local function read_queue(path)
  if not path or path == "" then return { items = {} } end
  local chunk = loadfile(path)
  if not chunk then return { items = {} } end
  local ok, result = pcall(chunk)
  if not ok or type(result) ~= "table" or type(result.items) ~= "table" then
    return { items = {} }
  end
  return result
end

local function save_queue(path, queue)
  local lines = {
    "-- Pending REAPER USER tag registrations.",
    "-- Apply with Apply_REAPER_INI_Column_Changes.ps1 after closing REAPER.",
    "return { items = {",
  }
  for _, item in ipairs(queue.items or {}) do
    lines[#lines + 1] = string.format("  { key = %q, description = %q, flags = %d },",
      tostring(item.key or ""), tostring(item.description or ""), math.floor(tonumber(item.flags) or 1))
  end
  lines[#lines + 1] = "} }"
  lines[#lines + 1] = ""

  local temp = path .. ".tmp"
  local ok, err = write_file(temp, table.concat(lines, "\n"))
  if not ok then return nil, "Could not write pending INI queue: " .. tostring(err) end
  if file_exists(path) then
    local backup = path .. ".bak"
    if file_exists(backup) then os.remove(backup) end
    local moved, move_error = os.rename(path, backup)
    if not moved then os.remove(temp); return nil, "Could not back up pending queue: " .. tostring(move_error) end
  end
  local moved_new, new_error = os.rename(temp, path)
  if not moved_new then
    local backup = path .. ".bak"
    if file_exists(backup) then os.rename(backup, path) end
    os.remove(temp)
    return nil, "Could not replace pending queue: " .. tostring(new_error)
  end
  return true
end

local function build_apply_script(ini_path, queue_path, items)
  local ini_backup_dir = JkkPaths.directory("reaper_ini") or ""
  local out = {
    "$ErrorActionPreference = 'Stop'",
    "$iniPath = " .. ps_quote(ini_path),
    "$queuePath = " .. ps_quote(queue_path),
    "$backupDir = " .. ps_quote(ini_backup_dir),
    "$changes = @(",
  }
  for _, item in ipairs(items or {}) do
    out[#out + 1] = "  [pscustomobject]@{ key = " .. ps_quote(item.key)
      .. "; description = " .. ps_quote(item.description)
      .. "; flags = " .. tostring(math.floor(tonumber(item.flags) or 1)) .. " }"
  end
  out[#out + 1] = ")"
  out[#out + 1] = ""
  out[#out + 1] = "$running = Get-Process -Name 'reaper' -ErrorAction SilentlyContinue"
  out[#out + 1] = "if ($running) { Write-Host 'Close every REAPER instance before applying these settings.' -ForegroundColor Yellow; exit 2 }"
  out[#out + 1] = "if (-not (Test-Path -LiteralPath $iniPath)) { throw ('REAPER.ini not found: ' + $iniPath) }"
  out[#out + 1] = "$bytes = [System.IO.File]::ReadAllBytes($iniPath)"
  out[#out + 1] = "$hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)"
  out[#out + 1] = "$encoding = [System.Text.UTF8Encoding]::new($hasBom)"
  out[#out + 1] = "$offset = if ($hasBom) { 3 } else { 0 }"
  out[#out + 1] = "$text = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)"
  out[#out + 1] = "$newline = if ($text.Contains(\"`r`n\")) { \"`r`n\" } elseif ($text.Contains(\"`n\")) { \"`n\" } else { \"`r`n\" }"
  out[#out + 1] = "$parts = [regex]::Split($text, \"`r`n|`n|`r\")"
  out[#out + 1] = "$lines = [System.Collections.Generic.List[string]]::new()"
  out[#out + 1] = "foreach ($line in $parts) { $lines.Add($line) }"
  out[#out + 1] = "$sectionStart = -1; $nextSection = $lines.Count"
  out[#out + 1] = "for ($i = 0; $i -lt $lines.Count; $i++) {"
  out[#out + 1] = "  $name = $lines[$i].Trim()"
  out[#out + 1] = "  if ($name -match '^\\[([^\\]]+)\\]$') {"
  out[#out + 1] = "    if ($name -ieq '[reaper_explorer]') { $sectionStart = $i }"
  out[#out + 1] = "    elseif ($sectionStart -ge 0) { $nextSection = $i; break }"
  out[#out + 1] = "  }"
  out[#out + 1] = "}"
  out[#out + 1] = "if ($sectionStart -lt 0) { throw 'The [reaper_explorer] section was not found.' }"
  out[#out + 1] = "$existingKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)"
  out[#out + 1] = "$maxIndex = -1"
  out[#out + 1] = "for ($i = $sectionStart + 1; $i -lt $nextSection; $i++) {"
  out[#out + 1] = "  if ($lines[$i] -match '^\\s*user(\\d+)_key\\s*=\\s*(.*?)\\s*$') {"
  out[#out + 1] = "    $n = [int]$Matches[1]; if ($n -gt $maxIndex) { $maxIndex = $n }"
  out[#out + 1] = "    [void]$existingKeys.Add($Matches[2].Trim())"
  out[#out + 1] = "  } elseif ($lines[$i] -match '^\\s*user(\\d+)_(?:desc|flags)\\s*=') {"
  out[#out + 1] = "    $n = [int]$Matches[1]; if ($n -gt $maxIndex) { $maxIndex = $n }"
  out[#out + 1] = "  }"
  out[#out + 1] = "}"
  out[#out + 1] = "$added = [System.Collections.Generic.List[string]]::new()"
  out[#out + 1] = "$addedKeys = [System.Collections.Generic.List[string]]::new()"
  out[#out + 1] = "foreach ($entry in $changes) {"
  out[#out + 1] = "  if ([string]::IsNullOrWhiteSpace($entry.key)) { continue }"
  out[#out + 1] = "  if ($entry.key -match '[\\r\\n=]') { throw ('Invalid metadata key: ' + $entry.key) }"
  out[#out + 1] = "  if ($entry.description -match '[\\r\\n]') { throw ('Invalid description: ' + $entry.description) }"
  out[#out + 1] = "  if ($existingKeys.Contains($entry.key)) { Write-Host ('Already registered, skipping: ' + $entry.key); continue }"
  out[#out + 1] = "  $maxIndex++"
  out[#out + 1] = "  $added.Add(('user{0}_key={1}' -f $maxIndex, $entry.key))"
  out[#out + 1] = "  $added.Add(('user{0}_desc={1}' -f $maxIndex, $entry.description))"
  out[#out + 1] = "  $added.Add(('user{0}_flags={1}' -f $maxIndex, $entry.flags))"
  out[#out + 1] = "  $addedKeys.Add(('user{0}: {1}' -f $maxIndex, $entry.key))"
  out[#out + 1] = "  [void]$existingKeys.Add($entry.key)"
  out[#out + 1] = "}"
  out[#out + 1] = "if ($added.Count -eq 0) { if (Test-Path -LiteralPath $queuePath) { Remove-Item -LiteralPath $queuePath -Force }; Write-Host 'No changes needed; all requested tags are already registered.' -ForegroundColor Green; exit 0 }"
  out[#out + 1] = "$insertAt = $nextSection"
  out[#out + 1] = "while ($insertAt -gt ($sectionStart + 1) -and $lines[$insertAt - 1].Trim() -eq '') { $insertAt-- }"
  out[#out + 1] = "$lines.InsertRange($insertAt, $added)"
  out[#out + 1] = "$newText = [string]::Join($newline, $lines)"
  out[#out + 1] = "$tempPath = $iniPath + '.jkk_media_browser.tmp'"
  out[#out + 1] = "$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'"
  out[#out + 1] = "if (-not $backupDir) { throw 'JKK private backup directory is not configured' }"
  out[#out + 1] = "New-Item -ItemType Directory -Path $backupDir -Force | Out-Null"
  out[#out + 1] = "$backupPath = Join-Path $backupDir ('REAPER.ini.jkk_media_browser_' + $stamp + '.bak')"
  out[#out + 1] = "$suffix = 1; while (Test-Path -LiteralPath $backupPath) { $backupPath = Join-Path $backupDir ('REAPER.ini.jkk_media_browser_' + $stamp + '_' + $suffix + '.bak'); $suffix++ }"
  out[#out + 1] = "[System.IO.File]::WriteAllText($tempPath, $newText, $encoding)"
  out[#out + 1] = "Copy-Item -LiteralPath $iniPath -Destination $backupPath -ErrorAction Stop"
  out[#out + 1] = "$swapPath = $iniPath + '.jkk_media_browser.swap'"
  out[#out + 1] = "if (Test-Path -LiteralPath $swapPath) { throw ('Unfinished JKK swap exists: ' + $swapPath) }"
  out[#out + 1] = "Move-Item -LiteralPath $iniPath -Destination $swapPath"
  out[#out + 1] = "try { Move-Item -LiteralPath $tempPath -Destination $iniPath; Remove-Item -LiteralPath $swapPath -Force } catch { if (-not (Test-Path -LiteralPath $iniPath)) { Move-Item -LiteralPath $swapPath -Destination $iniPath }; throw }"
  out[#out + 1] = "$jkkBackups = Get-ChildItem -LiteralPath $backupDir -File | Where-Object { $_.Name -match '^REAPER\\.ini\\.jkk_(?:integration|media_browser)_\\d{8}_\\d{6}(?:_\\d+)?\\.bak$' } | Sort-Object Name -Descending"
  out[#out + 1] = "$jkkBackups | Select-Object -Skip 5 | Remove-Item -Force"
  out[#out + 1] = "Write-Host 'REAPER.ini updated successfully.' -ForegroundColor Green"
  out[#out + 1] = "Write-Host ('Backup: ' + $backupPath)"
  out[#out + 1] = "if (Test-Path -LiteralPath $queuePath) { Remove-Item -LiteralPath $queuePath -Force; Write-Host 'Pending registration queue cleared.' }"
  out[#out + 1] = "Write-Host 'New registrations:'"
  out[#out + 1] = "$addedKeys | ForEach-Object { Write-Host ('  ' + $_) }"
  out[#out + 1] = "Write-Host 'Restart REAPER, then refresh metadata in the REAPER file browser.' -ForegroundColor Yellow"
  out[#out + 1] = ""
  return table.concat(out, "\r\n")
end

-- Queue a registration for an external PowerShell helper. The active
-- REAPER.ini is deliberately not modified while REAPER is running.
function M.queue_user_column(ini_path, queue_path, script_path, key, description, flags)
  if type(ini_path) ~= "string" or ini_path == "" then return nil, "REAPER.ini path is unavailable" end
  if type(queue_path) ~= "string" or queue_path == "" then return nil, "Pending queue path is unavailable" end
  if type(script_path) ~= "string" or script_path == "" then return nil, "Apply script path is unavailable" end

  key = trim(key)
  description = trim(description)
  flags = math.floor(tonumber(flags) or 1)
  if key == "" then return nil, "Metadata tag/key is empty" end
  if key:find("[\r\n=]") then return nil, "Metadata tag/key cannot contain a newline or '='" end
  if description:find("[\r\n]") then return nil, "Column description cannot contain a newline" end
  if description == "" then description = key end

  local ini_text, read_error = read_file(ini_path)
  if not ini_text then return nil, "Could not read REAPER.ini: " .. tostring(read_error) end
  local sections, parse_error = Discovery.parse_ini(ini_text)
  if not sections then return nil, parse_error end
  local explorer = sections.reaper_explorer or sections.REAPER_EXPLORER
  if not explorer then return nil, "The [reaper_explorer] section was not found" end
  local existing, max_index = get_user_column_indices(explorer)
  local registered = existing[key:lower()]
  if registered then
    return { added = false, registered = true, index = registered.index, key = key }
  end

  local queue = read_queue(queue_path)
  local pending_index
  for index, item in ipairs(queue.items) do
    if tostring(item.key or ""):lower() == key:lower() then
      pending_index = index
      break
    end
  end
  if pending_index then
    local script_content = build_apply_script(ini_path, queue_path, queue.items)
    local wrote, write_error = write_utf8_bom_file(script_path, script_content)
    if not wrote then return nil, "Could not refresh PowerShell apply script: " .. tostring(write_error) end
    return { added = false, queued = true, queue_index = pending_index, key = key, script_path = script_path }
  end

  queue.items[#queue.items + 1] = { key = key, description = description, flags = flags }
  local queued, queue_error = save_queue(queue_path, queue)
  if not queued then return nil, queue_error end
  local script_content = build_apply_script(ini_path, queue_path, queue.items)
  local wrote, write_error = write_utf8_bom_file(script_path, script_content)
  if not wrote then return nil, "Queued the tag but could not create the PowerShell script: " .. tostring(write_error) end
  return { added = true, queued = true, queue_index = #queue.items, key = key, script_path = script_path,
    queue_path = queue_path, registered_count = #queue.items }
end

function M.ensure_user_column(path, key, description, flags)
  if type(path) ~= "string" or path == "" then return nil, "REAPER.ini path is unavailable" end
  local original, read_error = read_file(path)
  if not original then return nil, "Could not read REAPER.ini: " .. tostring(read_error) end

  local updated, info_or_error = M.build_updated_text(original, key, description, flags)
  if not updated then return nil, info_or_error end
  local info = info_or_error
  if not info.added then return info end

  local backup, write_error = replace_with_backup(path, updated)
  if not backup then return nil, write_error end
  info.backup_path = backup
  return info
end

-- No low-level direct writes to REAPER's active INI from a running script.
-- queue_user_column remains available for explicit OFFLINE application.
M.ensure_user_column=function() return nil,'Live reaper.ini updates are disabled in safety mode.' end
return M
