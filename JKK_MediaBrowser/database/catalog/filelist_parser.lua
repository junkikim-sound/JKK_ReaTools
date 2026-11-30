-- @noindex
--[[
JKK Media Browser
Module: database/catalog/filelist_parser.lua
version: 1.0.0

Purpose
  Read REAPER Media Explorer *.ReaperFileList databases without opening or
  scanning the referenced WAV/media files. The parser consumes the text DB
  produced by REAPER and preserves unknown metadata fields for future columns.

Public API
  local Parser = require('database.catalog.filelist_parser')
  local db, err = Parser.parse_file(file_path, options)
  local db, err = Parser.parse_text(text, options) -- useful for tests

Returned database shape
  {
    source_path = string,
    paths = { string, ... },
    items = { item, ... },
    stats = { ... },
    warnings = { { line = number, message = string }, ... },
  }

An item contains:
  path, filename, extension,
  file_fields = { size_raw, unknown_raw, timestamp_raw, extra_raw },
  data = { [one_character_REAPER_key] = value },
  user = { [full_USER_tag] = value },
  data_entries / user_entries = ordered raw metadata entries,
  technical = { sample_rate, channels, bit_depth, duration_seconds },

Notes
  * FILE, DATA, USER and PATH are parsed as line types.
  * Both single- and double-quoted tokens are supported. This matters when a
    description contains double quotes and REAPER wraps the entire token in
    single quotes.
  * Backslashes are preserved literally for Windows paths.
  * This module is read-only: it never changes the source database.
]]

local M = {}
local MediaTypes = require("database.metadata.media_types")

M.VERSION = "1.0.0"

local DEFAULT_MAX_WARNINGS = 200
local DEFAULT_PROGRESS_INTERVAL = 500

local function trim(value)
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function to_number(value)
  if value == nil or value == "" then
    return nil
  end
  return tonumber(value)
end

local function basename(path)
  if type(path) ~= "string" then
    return ""
  end
  return path:match("([^/\\]+)$") or path
end

local function extension(path)
  local name = basename(path)
  local ext = name:match("(%.[^%.]+)$")
  return ext and string.lower(ext) or ""
end

local function parse_time_string(value)
  if type(value) ~= "string" or value == "" then
    return nil
  end

  -- REAPER's observed `l:` values use M:SS.mmm. Also accept H:MM:SS.mmm.
  local parts = {}
  for part in value:gmatch("[^:]+") do
    parts[#parts + 1] = part
  end

  if #parts == 2 then
    local minutes = tonumber(parts[1])
    local seconds = tonumber(parts[2])
    if minutes and seconds then
      return minutes * 60 + seconds
    end
  elseif #parts == 3 then
    local hours = tonumber(parts[1])
    local minutes = tonumber(parts[2])
    local seconds = tonumber(parts[3])
    if hours and minutes and seconds then
      return hours * 3600 + minutes * 60 + seconds
    end
  end

  return tonumber(value)
end

-- Tokenize one REAPER text line.
-- Quoted tokens may use either quote character. The quote that opened the token
-- is the only delimiter that closes it. Backslashes are not unescaped because
-- they are meaningful path separators in Windows file paths.
local function tokenize(line)
  -- The older tokenizer matched one character at a time. On large sound
  -- libraries that means millions of temporary strings and pattern calls.
  -- Scan directly to the next delimiter instead; doubled quotes remain valid.
  local tokens, i, length = {}, 1, #line
  while i <= length do
    i = line:find("%S", i)
    if not i then break end
    local first = line:sub(i, i)
    if first == '"' or first == "'" then
      local quote, start = first, i + 1
      local chunks, parts = nil, nil
      local cursor = start
      while true do
        local at = line:find(quote, cursor, true)
        if not at then return nil, "Unterminated quoted token" end
        if line:sub(at + 1, at + 1) == quote then
          if not chunks then chunks = {}; parts = 0 end
          parts = parts + 1; chunks[parts] = line:sub(cursor, at)
          cursor = at + 2
        else
          local value = line:sub(cursor, at - 1)
          if chunks then
            parts = parts + 1; chunks[parts] = value
            value = table.concat(chunks)
          end
          tokens[#tokens + 1] = value
          i = at + 1
          if i <= length and not line:sub(i, i):match("%s") then
            return nil, "Unexpected character immediately after quoted token"
          end
          break
        end
      end
    else
      local at = line:find("%s", i) or length + 1
      tokens[#tokens + 1] = line:sub(i, at - 1)
      i = at
    end
  end
  return tokens
end

local function split_first_colon(value)
  if type(value) ~= "string" then
    return nil, nil
  end

  local position = value:find(":", 1, true)
  if not position then
    return nil, nil
  end

  return value:sub(1, position - 1), value:sub(position + 1)
end

local function new_item(file_tokens, line_number)
  local path = file_tokens[2]
  local item = {
    path = path,
    filename = basename(path),
    extension = extension(path),
    file_fields = {
      size_raw = file_tokens[3],
      size = to_number(file_tokens[3]),
      unknown_raw = file_tokens[4],
      timestamp_raw = file_tokens[5],
      timestamp = to_number(file_tokens[5]),
      extra_raw = {},
    },
    data = {},
    user = {},
    data_entries = {},
    user_entries = {},
    data_duplicates = nil,
    user_duplicates = nil,
    technical = {},
    source_line = line_number,
  }

  for i = 6, #file_tokens do
    item.file_fields.extra_raw[#item.file_fields.extra_raw + 1] = file_tokens[i]
  end

  return item
end

local function add_warning(result, line_number, message)
  result.stats.warning_count = result.stats.warning_count + 1
  if #result.warnings < result.max_warnings then
    result.warnings[#result.warnings + 1] = {
      line = line_number,
      message = message,
    }
  end
end

local function finalize_item(result, item, options)
  if not item then
    return
  end

  if not item.path or item.path == "" then
    add_warning(result, item.source_line, "FILE record has no path; record skipped")
    result.stats.skipped_records = result.stats.skipped_records + 1
    return
  end

  -- Media Explorer can contain XML sidecars and arbitrary files. Preserve them
  -- in the .ReaperFileList on disk, but never expose them as search results.
  if not MediaTypes.is_media(item.path) then
    result.stats.skipped_records = result.stats.skipped_records + 1
    return
  end

  item.technical.sample_rate = to_number(item.data.s)
  item.technical.channels = to_number(item.data.n)
  item.technical.bit_depth = to_number(item.data.i)
  item.technical.duration_seconds = parse_time_string(item.data.l)

  item.has_data = #item.data_entries > 0
  item.has_user_metadata = #item.user_entries > 0

  result.stats.file_count = result.stats.file_count + 1
  if not item.has_data then
    result.stats.records_without_data = result.stats.records_without_data + 1
  end
  if not item.has_user_metadata then
    result.stats.records_without_user = result.stats.records_without_user + 1
  end

  if type(options.on_item) == "function" then
    local ok, callback_error = pcall(options.on_item, item, result.stats.file_count)
    if not ok then
      add_warning(result, item.source_line,
        "on_item callback failed: " .. tostring(callback_error))
    end
  end

  if options.keep_items ~= false then
    result.items[#result.items + 1] = item
  end
end

local function parse_data_line(result, item, tokens, line_number, compact_entries)
  if #tokens < 2 then
    add_warning(result, line_number, "DATA record contains no metadata tokens")
    return
  end

  for index = 2, #tokens do
    local token = tokens[index]
    local key, value = split_first_colon(token)

    if not key or key == "" then
      add_warning(result, line_number,
        "DATA token has no key/value separator: " .. tostring(token))
    else
      if compact_entries then
        -- Compact pairs preserve duplicate values and the original field
        -- order, without allocating one Lua table for every metadata field.
        local entries = item.data_entries
        entries[#entries + 1] = key
        entries[#entries + 1] = value
      else
        item.data_entries[#item.data_entries + 1] = {
          key = key, value = value, raw = token, line = line_number,
        }
      end
      result.stats.data_key_counts[key] = (result.stats.data_key_counts[key] or 0) + 1

      if item.data[key] ~= nil then
        item.data_duplicates = item.data_duplicates or {}
        local duplicates = item.data_duplicates[key]
        if not duplicates then
          duplicates = { item.data[key] }
          item.data_duplicates[key] = duplicates
        end
        duplicates[#duplicates + 1] = value
      end

      -- Preserve the latest value in the convenience map; all occurrences
      -- remain available in data_entries/data_duplicates.
      item.data[key] = value
    end
  end

  result.stats.data_line_count = result.stats.data_line_count + 1
end

local function parse_user_line(result, item, tokens, line_number, compact_entries)
  if #tokens < 4 then
    add_warning(result, line_number,
      "USER record must contain tag, value and flags")
    return
  end

  local tag = tokens[2]
  local value = tokens[3]
  local flags = tokens[4]

  if tag == "" then
    add_warning(result, line_number, "USER record has an empty metadata tag")
    return
  end

  if compact_entries then
    -- Full USER flags/extra tokens are still preserved in the authoritative
    -- .ReaperFileList. Only the browser's disposable RAM index is compact.
    local entries = item.user_entries
    entries[#entries + 1] = tag
    entries[#entries + 1] = value
  else
    local entry = {
      tag = tag, value = value, flags_raw = flags,
      flags = to_number(flags), extra = {}, line = line_number,
    }
    for index = 5, #tokens do
      entry.extra[#entry.extra + 1] = tokens[index]
    end
    item.user_entries[#item.user_entries + 1] = entry
  end
  result.stats.user_key_counts[tag] = (result.stats.user_key_counts[tag] or 0) + 1

  if item.user[tag] ~= nil then
    item.user_duplicates = item.user_duplicates or {}
    local duplicates = item.user_duplicates[tag]
    if not duplicates then
      duplicates = { item.user[tag] }
      item.user_duplicates[tag] = duplicates
    end
    duplicates[#duplicates + 1] = value
  end

  item.user[tag] = value
  result.stats.user_line_count = result.stats.user_line_count + 1
end

local function new_result(source_path, options)
  return {
    source_path = source_path,
    paths = {},
    items = {},
    stats = {
      line_count = 0,
      path_count = 0,
      file_count = 0,
      data_line_count = 0,
      user_line_count = 0,
      records_without_data = 0,
      records_without_user = 0,
      skipped_records = 0,
      malformed_line_count = 0,
      warning_count = 0,
      data_key_counts = {},
      user_key_counts = {},
    },
    warnings = {},
    max_warnings = tonumber(options.max_warnings) or DEFAULT_MAX_WARNINGS,
  }
end

local function parse_line_stream(source_path, iterator, options)
  options = options or {}
  local result = new_result(source_path, options)
  local current_item = nil
  local line_number = 0
  local progress_interval = tonumber(options.progress_interval) or DEFAULT_PROGRESS_INTERVAL

  while true do
    local line = iterator()
    if line == nil then
      break
    end

    line_number = line_number + 1
    if options.on_checkpoint and line_number%256==0 then
      options.on_checkpoint(line_number,result.stats.file_count)
    end
    result.stats.line_count = line_number
    line = line:gsub("\r$", "")
    if line_number == 1 then
      line = line:gsub("^\239\187\191", "") -- optional UTF-8 BOM
    end

    if line ~= "" and not line:match("^%s+$") then
      local tokens, token_error = tokenize(line)

      if not tokens then
        result.stats.malformed_line_count = result.stats.malformed_line_count + 1
        add_warning(result, line_number, token_error)
      else
        local record_type = tokens[1]

        if record_type == "PATH" then
          if tokens[2] and tokens[2] ~= "" then
            result.paths[#result.paths + 1] = tokens[2]
            result.stats.path_count = result.stats.path_count + 1
          else
            add_warning(result, line_number, "PATH record has no directory path")
          end

        elseif record_type == "FILE" then
          finalize_item(result, current_item, options)

          if #tokens < 3 then
            current_item = nil
            result.stats.malformed_line_count = result.stats.malformed_line_count + 1
            add_warning(result, line_number, "FILE record has too few fields")
          else
            current_item = new_item(tokens, line_number)
          end

        elseif record_type == "DATA" then
          if current_item then
            parse_data_line(result, current_item, tokens, line_number, options.compact_entries == true)
          else
            result.stats.malformed_line_count = result.stats.malformed_line_count + 1
            add_warning(result, line_number, "DATA record appears before the first FILE record")
          end

        elseif record_type == "USER" then
          if current_item then
            parse_user_line(result, current_item, tokens, line_number, options.compact_entries == true)
          else
            result.stats.malformed_line_count = result.stats.malformed_line_count + 1
            add_warning(result, line_number, "USER record appears before the first FILE record")
          end

        else
          result.stats.malformed_line_count = result.stats.malformed_line_count + 1
          add_warning(result, line_number,
            "Unknown record type: " .. tostring(record_type))
        end
      end
    end

    if type(options.on_progress) == "function"
      and progress_interval > 0
      and line_number % progress_interval == 0 then
      local ok, callback_error = pcall(options.on_progress,
        line_number, result.stats.file_count, current_item)
      if not ok then
        add_warning(result, line_number,
          "on_progress callback failed: " .. tostring(callback_error))
      end
    end
  end

  finalize_item(result, current_item, options)

  result.stats.warning_overflow = math.max(
    0, result.stats.warning_count - #result.warnings)

  if type(options.on_progress) == "function" then
    pcall(options.on_progress, line_number, result.stats.file_count, nil)
  end

  return result
end

-- Parse a text string. Primarily intended for unit tests and small fixtures.
function M.parse_text(text, options)
  if type(text) ~= "string" then
    return nil, "parse_text expects a string"
  end

  local position = 1
  local length = #text

  local function next_line()
    if position > length then
      return nil
    end

    local newline = text:find("\n", position, true)
    local line

    if newline then
      line = text:sub(position, newline - 1)
      position = newline + 1
    else
      line = text:sub(position)
      position = length + 1
    end

    return line
  end

  return parse_line_stream(nil, next_line, options or {})
end

-- Stream-parse a .ReaperFileList file. No media/WAV files are opened.
function M.parse_file(file_path, options)
  if type(file_path) ~= "string" or file_path == "" then
    return nil, "parse_file expects a non-empty file path"
  end

  local file, open_error = io.open(file_path, "rb")
  if not file then
    return nil, "Could not open ReaperFileList: " .. tostring(open_error)
  end

  local result, parse_error
  options=options or {}
  local ok, caught_error = pcall(function()
    -- A single read avoids hundreds of thousands of tiny host I/O calls for
    -- moderately sized DBs. Bound the allocation for huge DB collections;
    -- the streaming path remains the fallback for large sources.
    local size=options.bulk_read and file:seek('end') or nil
    if size and size<=96*1024*1024 and file:seek('set',0) then
      local content=assert(file:read('*a'),'Could not read DB content')
      local position,length=1,#content
      result=parse_line_stream(file_path,function()
        if position>length then return nil end
        local newline=content:find('\n',position,true)
        local line
        if newline then
          line=content:sub(position,newline-1)
          position=newline+1
        else
          line=content:sub(position)
          position=length+1
        end
        return line
      end,options)
    else
      if size then file:seek('set',0) end
      result=parse_line_stream(file_path,function()
        return file:read('*l')
      end,options)
    end
  end)

  file:close()

  if not ok then
    parse_error = tostring(caught_error)
    return nil, "Failed while parsing ReaperFileList: " .. parse_error
  end

  return result
end

-- Exposed for focused tests; callers should normally use parse_file/parse_text.
M.tokenize = tokenize
M.basename = basename
M.extension = extension
M.parse_time_string = parse_time_string

return M
