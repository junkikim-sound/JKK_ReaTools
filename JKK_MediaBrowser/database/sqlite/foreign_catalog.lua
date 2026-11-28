-- @noindex
local Bridge = require('database.sqlite.bridge')
local MediaTypes = require('database.metadata.media_types')
local Parser = require('database.catalog.filelist_parser')

local M = {}

local sources = {
  soundminer = {
    table_name = 'justinmetadata',
    path = 'FilePath', duration = 'Duration', rate = 'SampleRate', channels = 'Channels',
    depth = 'BitDepth', frames = 'TotalFrames',
    fields = {
      Description = 'DESCRIPTION', Category = 'CATEGORY', SubCategory = 'SUBCATEGORY',
      CatID = 'CATID', CategoryFull = 'CATEGORYFULL', Keywords = 'KEYWORDS', Library = 'LIBRARY',
      FXName = 'FXNAME', Notes = 'NOTES', Manufacturer = 'MANUFACTURER', Publisher = 'PUBLISHER',
      Source = 'SOURCE', VendorCategory = 'VENDORCATEGORY', Rating = 'RATING',
      Artist = 'ARTIST', TrackTitle = 'TRACKTITLE', UserComments = 'USERCOMMENTS',
    },
  },
  basehead = {
    table_name = 'sound',
    path = 'path', duration = 'length', rate = 'sample_rate', channels = 'channels', depth = 'bit_depth',
    fields = {
      description = 'DESCRIPTION', category = 'CATEGORY', subcategory = 'SUBCATEGORY',
      catid = 'CATID', categoryfull = 'CATEGORYFULL', keywords = 'KEYWORDS', library = 'LIBRARY',
      notes = 'NOTES', manufacturer = 'MANUFACTURER', publisher = 'PUBLISHER', rating = 'RATING',
      artist = 'ARTIST', track_title = 'TRACKTITLE', comments = 'USERCOMMENTS', genre = 'GENRE',
    },
  },
}

local function quote(name)
  return '"' .. name:gsub('"', '""') .. '"'
end

local function open_source(kind, path)
  local format = sources[kind]
  if not format then return nil, 'Unknown database format' end
  local db, err = Bridge.open(path, { readonly = true })
  if not db then return nil, err end
  local ok
  ok, err = db:exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;')
  if not ok then db:close(); return nil, err end
  local table_name = quote(format.table_name)
  local table_type, type_error = db:value(
    "SELECT type FROM pragma_table_list WHERE schema = 'main' AND name = ? COLLATE NOCASE",
    { format.table_name })
  if table_type ~= 'table' then
    db:close()
    return nil, type_error or 'This file does not contain the expected media table'
  end
  local columns
  columns, err = db:rows('PRAGMA main.table_info(' .. table_name .. ')')
  if not columns then db:close(); return nil, err end
  local available = {}
  for _, column in ipairs(columns) do available[column[2]:lower()] = true end
  if not available[format.path:lower()] then
    db:close()
    return nil, 'The media table does not contain file paths'
  end
  return db, { format = format, table_name = 'main.' .. table_name, available = available }
end

-- Both formats store complete paths. BaseHead Windows volume tokens and
-- Soundminer macOS volume paths can be resolved without opening any media.
function M.inspect(kind, path)
  local db, source = open_source(kind, path)
  if not db then return nil, source end
  local rows, err = db:rows([[
    WITH normalized(path) AS (
      SELECT replace(]] .. quote(source.format.path) .. [[, char(92), '/') FROM ]] .. source.table_name .. [[
    ), volumes(root) AS (
      SELECT CASE
        WHEN substr(path, 1, 1) = '<' AND instr(path, '>') > 0 THEN substr(path, 1, instr(path, '>'))
        WHEN substr(path, 1, 9) = '/Volumes/' THEN substr(path, 1, 8 + instr(substr(path, 10) || '/', '/'))
        WHEN substr(path, 2, 2) = ':/' THEN upper(substr(path, 1, 2))
        ELSE ''
      END FROM normalized
    )
    SELECT root, count(*) FROM volumes GROUP BY root ORDER BY count(*) DESC, root]])
  db:close()
  if not rows then return nil, err end
  local preview = { total = 0, volumes = {} }
  for _, row in ipairs(rows) do
    local root, count = row[1], row[2]
    preview.total = preview.total + count
    if root ~= '' then
      local target = package.config:sub(1, 1) == '\\' and root:match('^<PC ([A-Za-z]:)>$')
      preview.volumes[#preview.volumes + 1] = { path = root, count = count, target = target and target .. '/' or '' }
    end
  end
  if preview.total == 0 then return nil, 'The database has no media records' end
  return preview
end

function M.path_mappings(volumes)
  local mappings = {}
  for _, volume in ipairs(volumes) do
    local target = volume.target:match('^%s*(.-)%s*$'):gsub('\\', '/')
    if target ~= '' then
      if target:find('%c') or (not target:match('^%a:/') and target:sub(1, 1) ~= '/') then
        return nil, 'Use an absolute folder path for ' .. volume.path
      end
      mappings[#mappings + 1] = { volume.path, target:gsub('/+$', '') }
    end
  end
  table.sort(mappings, function(a, b) return #a[1] > #b[1] end)
  return mappings
end

local function absolute_path(value, mappings)
  if type(value) ~= 'string' or value == '' or value:find('%c') then return nil end
  local path = value:gsub('\\', '/')
  for _, mapping in ipairs(mappings) do
    local root = mapping[1]
    local prefix = path:sub(1, #root)
    if root:match('^%a:$') then prefix = prefix:upper() end
    if prefix == root and path:sub(#root + 1, #root + 1) == '/' then
      return mapping[2] .. path:sub(#root + 1)
    end
  end
  if path:match('^%a:/') or path:sub(1, 1) == '/' then return path end
  -- Unmapped volume tokens remain searchable and can be resolved by
  -- reimporting with a folder mapping. Preserve the original path spelling.
  if path:match('^<[^<>]+>/') then return path end
end

local function positive(value)
  local number = tonumber(value)
  if number and number > 0 and number < math.huge then return number end
end

local function single_line(value)
  local kind = type(value)
  if kind == 'string' or kind == 'number' then
    local text = tostring(value):gsub('[%z\r\n]+', ' ')
    if text:find('%S') then return text end
  end
end

function M.begin(kind, path, preview)
  local mappings, mapping_error = M.path_mappings(preview.volumes)
  if not mappings then return nil, mapping_error end
  local db, source = open_source(kind, path)
  if not db then return nil, source end
  local format = source.format
  local function column(name)
    return name and source.available[name:lower()] and quote(name) or 'NULL'
  end
  local columns = { column(format.path), column(format.rate), column(format.channels),
    column(format.depth), column(format.duration), column(format.frames) }
  local tags, fields = {}, {}
  for field in pairs(format.fields) do
    if source.available[field:lower()] then fields[#fields + 1] = field end
  end
  table.sort(fields)
  for _, field in ipairs(fields) do
    columns[#columns + 1] = column(field)
    tags[#tags + 1] = format.fields[field]
  end
  local cursor, err = db:cursor('SELECT ' .. table.concat(columns, ', ') .. ' FROM ' .. source.table_name)
  if not cursor then db:close(); return nil, err end

  local records = { total = preview.total }
  function records:fetch(count) return cursor:fetch(count) end
  function records:close() db:close() end
  function records:convert(row, seq)
    local media_path = absolute_path(row[1], mappings)
    if not media_path then return nil end
    local rate, channels, depth = positive(row[2]), positive(row[3]), positive(row[4])
    local frames = positive(row[6])
    local duration = rate and frames and frames / rate
      or positive(row[5]) or positive(Parser.parse_time_string(row[5]))
    local media = MediaTypes.is_media(media_path) and 1 or 0
    local file = { seq, media_path, media, 1, nil, '0', '0', nil, '0',
      nil, nil, rate, channels, depth, duration, n = 15 }
    local metadata, line = {}, 1
    local function add(kind_id, key, value)
      metadata[#metadata + 1] = { seq, #metadata + 1, kind_id, line, key, tostring(value),
        kind_id == 2 and '1' or nil, nil, kind_id == 2 and 3 or 1, nil, n = 10 }
    end
    if rate then add(1, 's', rate) end
    if channels then add(1, 'n', channels) end
    if depth then add(1, 'i', depth) end
    if duration and duration < math.maxinteger / 4096 then
      local milliseconds = math.floor(duration * 1000 + 0.5)
      add(1, 'l', ('%d:%02d.%03d'):format(milliseconds // 60000, milliseconds // 1000 % 60, milliseconds % 1000))
    end
    for i, tag in ipairs(tags) do
      local value = single_line(row[i + 6])
      if value then
        line = line + 1
        add(2, 'IXML:USER:' .. tag, value)
      end
    end
    return file, metadata
  end
  return records
end

return M
