-- @noindex
--[[
JKK Media Browser
Module: database/catalog/db_discovery.lua
version: 1.0.0

Purpose
  Discover REAPER Media Explorer databases and registered shortcuts by reading
  the active reaper.ini and enumerating the REAPER resource folder's MediaDB.

Public API
  local Discovery = require('database.catalog.db_discovery')
  local result, err = Discovery.discover(options)

Options
  ini_path       -- optional explicit reaper.ini path
  resource_path  -- optional explicit REAPER resource folder
  media_db_dir   -- optional explicit MediaDB directory
  ini_text       -- optional INI text (for tests; skips reading ini_path)
  reaper_api     -- optional API table; defaults to global `reaper`
  list_files     -- optional function(directory) -> { filenames }

The module is read-only. It never writes reaper.ini or database files.
]]

local M = {}

M.VERSION = "1.0.0"

local function trim(value)
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function unquote(value)
  if type(value) ~= "string" then
    return value
  end

  if #value >= 2 then
    local first = value:sub(1, 1)
    local last = value:sub(-1)
    if (first == '"' and last == '"') or (first == "'" and last == "'") then
      return value:sub(2, -2)
    end
  end

  return value
end

local function get_path_separator()
  if package and package.config then
    return package.config:sub(1, 1)
  end
  return "\\"
end

local function join_path(left, right)
  if not left or left == "" then
    return right or ""
  end
  if not right or right == "" then
    return left
  end

  local last = left:sub(-1)
  if last == "/" or last == "\\" then
    return left .. right
  end

  return left .. get_path_separator() .. right
end

local function dirname(path)
  if type(path) ~= "string" then
    return nil
  end
  local normalized = path:gsub("[\\/]+$", "")
  local parent = normalized:match("^(.*)[/\\][^/\\]+$")
  return parent
end

local function basename(path)
  if type(path) ~= "string" then
    return ""
  end
  return path:match("([^/\\]+)$") or path
end

local function is_absolute_path(path)
  if type(path) ~= "string" or path == "" then
    return false
  end
  return path:match("^%a:[/\\]") ~= nil
    or path:sub(1, 1) == "/"
    or path:sub(1, 2) == "\\\\"
end

local function is_reaper_filelist(filename)
  return type(filename) == "string"
    and filename:lower():match("%.reaperfilelist$") ~= nil
end

local function normalized_path_key(path)
  local normalized = tostring(path or ""):gsub("/", "\\")
  if get_path_separator() == "\\" then
    normalized = normalized:lower()
  end
  return normalized
end

local function read_all(path)
  if not path or path == "" then
    return nil, "No INI path was supplied"
  end

  local file, open_error = io.open(path, "rb")
  if not file then
    return nil, tostring(open_error)
  end

  local content = file:read("*a")
  file:close()
  return content
end

-- Parse the ini sections and key/value pairs without changing the source.
-- Duplicate keys are retained in `_duplicates`; the last value is exposed in
-- the section map, matching common INI-reader behavior.
function M.parse_ini(text)
  if type(text) ~= "string" then
    return nil, "parse_ini expects a string"
  end

  local sections = {}
  local current_section = nil
  local line_number = 0

  for line in (text .. "\n"):gmatch("(.-)\n") do
    line_number = line_number + 1
    line = line:gsub("\r$", "")
    if line_number == 1 then
      line = line:gsub("^\239\187\191", "") -- optional UTF-8 BOM
    end
    local stripped = trim(line)

    if stripped ~= "" and not stripped:match("^[;#]") then
      local section_name = stripped:match("^%[([^%]]+)%]$")

      if section_name then
        current_section = section_name
        if not sections[current_section] then
          sections[current_section] = {
            _duplicates = {},
            _line_numbers = {},
          }
        end
      elseif current_section then
        local key, value = line:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
        if key and key ~= "" then
          key = trim(key)
          value = unquote(trim(value or ""))
          local section = sections[current_section]

          if section[key] ~= nil then
            local duplicates = section._duplicates[key]
            if not duplicates then
              duplicates = { section[key] }
              section._duplicates[key] = duplicates
            end
            duplicates[#duplicates + 1] = value
          end

          section[key] = value
          section._line_numbers[key] = line_number
        end
      end
    end
  end

  return sections
end

local function get_reaper_api(options)
  if options and options.reaper_api then
    return options.reaper_api
  end
  return rawget(_G, "reaper")
end

local function resolve_ini_path(options, api, resource_path)
  if options and options.ini_path and options.ini_path ~= "" then
    return options.ini_path
  end

  if api and type(api.get_ini_file) == "function" then
    local ok, path = pcall(api.get_ini_file)
    if ok and type(path) == "string" and path ~= "" then
      return path
    end
  end

  if resource_path and resource_path ~= "" then
    local candidates = {
      join_path(resource_path, "reaper.ini"),
      join_path(resource_path, "REAPER.ini"),
    }

    for _, candidate in ipairs(candidates) do
      local file = io.open(candidate, "rb")
      if file then
        file:close()
        return candidate
      end
    end
  end

  return nil
end

local function resolve_resource_path(options, api, ini_path)
  if options and options.resource_path and options.resource_path ~= "" then
    return options.resource_path
  end

  if api and type(api.GetResourcePath) == "function" then
    local ok, path = pcall(api.GetResourcePath)
    if ok and type(path) == "string" and path ~= "" then
      return path
    end
  end

  return dirname(ini_path)
end

local function get_file_list(directory, api, options)
  if options and type(options.list_files) == "function" then
    local ok, files_or_error = pcall(options.list_files, directory)
    if not ok then
      return nil, tostring(files_or_error)
    end
    if type(files_or_error) ~= "table" then
      return nil, "list_files callback must return an array"
    end
    return files_or_error
  end

  if not api or type(api.EnumerateFiles) ~= "function" then
    return nil, "REAPER EnumerateFiles API is unavailable"
  end

  local files = {}

  -- -1 invalidates REAPER's directory enumeration cache; regular enumeration
  -- then starts at index 0.
  pcall(api.EnumerateFiles, directory, -1)

  local index = 0
  local hard_limit = 100000
  while index < hard_limit do
    local ok, filename = pcall(api.EnumerateFiles, directory, index)
    if not ok then
      return nil, tostring(filename)
    end
    if filename == nil or filename == "" then
      break
    end
    files[#files + 1] = filename
    index = index + 1
  end

  if index >= hard_limit then
    return nil, "Directory enumeration reached the safety limit"
  end

  return files
end

local function file_exists(path)
  local file = io.open(path, "rb")
  if file then
    file:close()
    return true
  end
  return false
end

local function get_custom_columns(explorer_section)
  local indexed = {}

  for key, value in pairs(explorer_section or {}) do
    if type(key) == "string" then
      local index_text, field = key:match("^user(%d+)_(%a+)$")
      if index_text and (field == "key" or field == "desc" or field == "flags") then
        local index = tonumber(index_text)
        if index then
          indexed[index] = indexed[index] or { index = index }
          if field == "key" then
            indexed[index].key = value
          elseif field == "desc" then
            indexed[index].description = value
          elseif field == "flags" then
            indexed[index].flags_raw = value
            indexed[index].flags = tonumber(value)
          end
        end
      end
    end
  end

  local columns = {}
  for _, column in pairs(indexed) do
    if column.key and column.key ~= "" then
      columns[#columns + 1] = column
    end
  end

  table.sort(columns, function(a, b)
    return a.index < b.index
  end)

  return columns
end

local function get_shortcuts(explorer_section)
  local shortcut_values = {}
  local shortcut_titles = {}

  for key, value in pairs(explorer_section or {}) do
    if type(key) == "string" then
      local index_text = key:match("^Shortcut(%d+)$")
      if index_text then
        shortcut_values[tonumber(index_text)] = value
      else
        local title_index = key:match("^ShortcutT(%d+)$")
        if title_index then
          shortcut_titles[tonumber(title_index)] = value
        end
      end
    end
  end

  -- Also accept the naming family documented by some third-party format
  -- references. The user's current INI uses ShortcutN / ShortcutTN.
  for key, value in pairs(explorer_section or {}) do
    if type(key) == "string" then
      local index_text = key:match("^ShortcutID(%d+)$")
      if index_text then
        local index = tonumber(index_text)
        shortcut_values[index] = shortcut_values[index] or value
      end

      local title_index = key:match("^ShortcutTID(%d+)$")
      if title_index then
        local index = tonumber(title_index)
        shortcut_titles[index] = shortcut_titles[index] or value
      end
    end
  end

  local indices = {}
  for index in pairs(shortcut_values) do
    indices[#indices + 1] = index
  end
  table.sort(indices)

  local shortcuts = {}
  for _, index in ipairs(indices) do
    local target = shortcut_values[index]
    shortcuts[#shortcuts + 1] = {
      index = index,
      target = target,
      title = shortcut_titles[index],
      is_database = is_reaper_filelist(target),
    }
  end

  return shortcuts
end

local function add_database(map, list, path, filename, source)
  local key = normalized_path_key(path)
  local database = map[key]

  if not database then
    database = {
      filename = filename or basename(path),
      path = path,
      title = nil,
      titles = {},
      shortcut_indices = {},
      is_registered = false,
      exists = false,
      sources = {},
    }
    map[key] = database
    list[#list + 1] = database
  end

  if source then
    database.sources[source] = true
  end

  return database
end

local function sorted_values(set)
  local values = {}
  for value in pairs(set or {}) do
    values[#values + 1] = value
  end
  table.sort(values)
  return values
end

function M.discover(options)
  options = options or {}
  local api = get_reaper_api(options)
  local diagnostics = {}

  local resource_path = resolve_resource_path(options, api, options.ini_path)
  local ini_path = resolve_ini_path(options, api, resource_path)

  local ini_text = options.ini_text
  if type(ini_text) ~= "string" then
    if not ini_path then
      return nil, "Could not resolve reaper.ini path. Pass options.ini_path or run inside REAPER."
    end

    local read_error
    ini_text, read_error = read_all(ini_path)
    if not ini_text then
      return nil, "Could not read reaper.ini: " .. tostring(read_error)
    end
  end

  local sections, ini_error = M.parse_ini(ini_text)
  if not sections then
    return nil, "Could not parse reaper.ini: " .. tostring(ini_error)
  end

  local explorer_section = sections.reaper_explorer or sections.REAPER_EXPLORER
  if not explorer_section then
    return nil, "The [reaper_explorer] section was not found in reaper.ini"
  end

  resource_path = resource_path or dirname(ini_path)
  local media_db_dir = options.media_db_dir
  if not media_db_dir or media_db_dir == "" then
    if resource_path and resource_path ~= "" then
      media_db_dir = join_path(resource_path, "MediaDB")
    end
  end

  local custom_columns = get_custom_columns(explorer_section)
  local shortcuts = get_shortcuts(explorer_section)
  local lastdir = explorer_section.lastdir
  local nb_shortcuts = tonumber(explorer_section.NbShortcuts)

  local databases = {}
  local database_by_path = {}

  if not media_db_dir or media_db_dir == "" then
    diagnostics[#diagnostics + 1] =
      "Could not locate the REAPER source database folder."
  else
    local filenames, list_error = get_file_list(media_db_dir, api, options)

    if not filenames then
      diagnostics[#diagnostics + 1] =
        "Could not list the REAPER source database folder. " .. tostring(list_error)
    else
      for _, filename in ipairs(filenames) do
        if is_reaper_filelist(filename) then
          local full_path = is_absolute_path(filename)
            and filename or join_path(media_db_dir, filename)
          local database = add_database(database_by_path, databases,
            full_path, basename(filename), "filesystem")
          database.exists = true
        end
      end
    end
  end

  -- Associate ShortcutN database entries with files discovered on disk.
  -- NbShortcuts is retained for information only; sparse or larger indices
  -- are read from their actual key names, not from this counter.
  for _, shortcut in ipairs(shortcuts) do
    if shortcut.is_database then
      local target = shortcut.target
      local full_path = is_absolute_path(target)
        and target or join_path(media_db_dir or "", target)
      local database = add_database(database_by_path, databases,
        full_path, basename(target), "ini_shortcut")

      database.is_registered = true
      database.shortcut_indices[#database.shortcut_indices + 1] = shortcut.index

      if shortcut.title and shortcut.title ~= "" then
        database.titles[#database.titles + 1] = shortcut.title
        if not database.title then
          database.title = shortcut.title
        end
      end

      if file_exists(full_path) then
        database.exists = true
      end
    end
  end

  -- If lastdir points at a database, mark its matching entry as the active DB.
  local lastdir_key = type(lastdir) == "string" and basename(lastdir):lower() or nil
  for _, database in ipairs(databases) do
    if lastdir_key and database.filename:lower() == lastdir_key then
      database.is_last_used = true
    end

    table.sort(database.shortcut_indices)
    table.sort(database.titles)
    database.title = database.title or database.titles[1] or database.filename
    database.sources = sorted_values(database.sources)
  end

  table.sort(databases, function(a, b)
    local a_name = (a.title or a.filename or ""):lower()
    local b_name = (b.title or b.filename or ""):lower()
    if a_name == b_name then
      return (a.filename or "") < (b.filename or "")
    end
    return a_name < b_name
  end)

  -- Report shortcut references that did not resolve to an on-disk database.
  for _, database in ipairs(databases) do
    if database.is_registered and not database.exists then
      diagnostics[#diagnostics + 1] =
        "INI shortcut references a missing database file: " .. tostring(database.path)
    end
  end

  return {
    ini_path = ini_path,
    resource_path = resource_path,
    media_db_dir = media_db_dir,
    explorer = {
      lastdir = lastdir,
      nb_shortcuts = nb_shortcuts,
    },
    shortcuts = shortcuts,
    databases = databases,
    custom_columns = custom_columns,
    diagnostics = diagnostics,
  }
end

M.basename = basename
M.dirname = dirname
M.join_path = join_path
M.is_reaper_filelist = is_reaper_filelist

return M
