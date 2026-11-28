-- @noindex
--[[
JKK Media Browser
Module: database/sqlite/filelist_codec.lua

Purpose
  Line-level .ReaperFileList codec shared by the SQLite importer and exporter.
  Tokenizing follows database/catalog/filelist_parser.lua exactly (either quote
  character; the opening quote is the only closer; a doubled quote escapes
  itself; backslashes are literal) and additionally reports how each token was
  quoted, so lines can be written back byte for byte.

Quote styles: 0 = bare, 1 = "double", 2 = 'single'.

Public API
  Codec.tokenize(line)            -> tokens, styles, starts | nil, err
  Codec.token(value, style)       -> serialized token
  Codec.file_line(f)              -> 'FILE ...'
  Codec.data_line(entries)        -> 'DATA ...'   entries = { {key, value, quote}, ... }
  Codec.user_line(u)              -> 'USER ...'
  Codec.path_line(path, quote)    -> 'PATH ...'
]]

local M = {}

local sub, find, gsub, concat = string.sub, string.find, string.gsub, table.concat

function M.tokenize(line)
  local tokens, styles, starts, n = {}, {}, {}, 0
  local i, length = 1, #line
  while i <= length do
    i = find(line, '%S', i)
    if not i then break end
    local first = sub(line, i, i)
    if first == '"' or first == "'" then
      local quote, cursor = first, i + 1
      local chunks, parts = nil, 0
      while true do
        local at = find(line, quote, cursor, true)
        if not at then return nil, 'Unterminated quoted token' end
        if sub(line, at + 1, at + 1) == quote then
          chunks = chunks or {}
          parts = parts + 1; chunks[parts] = sub(line, cursor, at)
          cursor = at + 2
        else
          local value = sub(line, cursor, at - 1)
          if chunks then
            parts = parts + 1; chunks[parts] = value
            value = concat(chunks)
          end
          n = n + 1
          tokens[n], styles[n], starts[n] = value, quote == '"' and 1 or 2, i
          i = at + 1
          if i <= length and not find(sub(line, i, i), '%s') then
            return nil, 'Unexpected character immediately after quoted token'
          end
          break
        end
      end
    else
      local at = find(line, '%s', i) or length + 1
      n = n + 1
      tokens[n], styles[n], starts[n] = sub(line, i, at - 1), 0, i
      i = at
    end
  end
  return tokens, styles, starts
end

function M.token(value, style)
  value = tostring(value or '')
  if style == 0 then return value end
  if style == 2 then return "'" .. gsub(value, "'", "''") .. "'" end
  return '"' .. gsub(value, '"', '""') .. '"'
end
local token = M.token

-- Fields: path, path_quote, size_raw, unknown_raw, mtime_raw, extra_raw (verbatim tail)
function M.file_line(f)
  local parts = { 'FILE', token(f.path, f.path_quote or 1) }
  if f.size_raw ~= nil then parts[#parts + 1] = f.size_raw end
  if f.unknown_raw ~= nil then parts[#parts + 1] = f.unknown_raw end
  if f.mtime_raw ~= nil then parts[#parts + 1] = f.mtime_raw end
  if f.extra_raw ~= nil and f.extra_raw ~= '' then parts[#parts + 1] = f.extra_raw end
  return concat(parts, ' ')
end

function M.data_line(entries)
  local parts = { 'DATA' }
  for i = 1, #entries do
    local e = entries[i]
    parts[i + 1] = token(e[1] .. ':' .. e[2], e[3] or 1)
  end
  return concat(parts, ' ')
end

-- Fields: tag, value, flags, extra (verbatim tail), quote (= tag style + 3 * value style)
function M.user_line(u)
  local q = u.quote or 4
  local tag_style, value_style = q % 3, q // 3
  local parts = { 'USER', token(u.tag, tag_style), token(u.value, value_style), u.flags or '0' }
  if u.extra ~= nil and u.extra ~= '' then parts[#parts + 1] = u.extra end
  return concat(parts, ' ')
end

function M.path_line(path, quote)
  return 'PATH ' .. token(path, quote or 1)
end

return M
