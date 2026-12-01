-- @noindex
-- Phase 1 validation tool: run the grouping engine over a REAL library folder
-- and write the proposal to CSV for eyeball review. Reads nothing but WAV
-- headers and metadata chunks; never writes to the library.
--
--   lua sausage/tests/dump_folder.lua "D:/SFX/SomeLibrary" out.csv [flags]
--
-- Flags: --alpha  also treat a single letter tail as a variation
--        --take   also treat _v2 / _take03 word tails as variations
--        --any-folder   group across folders
--        --no-meta      skip Library/Category/SubCategory (much faster)
--        --max-duration=N   seconds, 0 disables
--        --exclude=a,b      comma separated keywords

local folder = arg[1]
local output = arg[2]
if not folder or folder:sub(1, 2) == '--' then
  print('usage: lua sausage/tests/dump_folder.lua <folder> [out.csv] [flags]')
  os.exit(2)
end
if output and output:sub(1, 2) == '--' then output = nil end

local flags = {}
for index = 2, #arg do
  local name, value = arg[index]:match('^%-%-([%w%-]+)=?(.*)$')
  if name then flags[name] = (value ~= '' and value or true) end
end

local Grouping = dofile('sausage/grouping.lua')
local Naming = dofile('sausage/naming.lua')
local WavWriter = dofile('database/metadata/wav_writer.lua')

----------------------------------------------------------------------
-- file listing
----------------------------------------------------------------------

local function list_wavs(dir)
  local paths = {}
  local command
  if package.config:sub(1, 1) == '\\' then
    command = 'dir /b /s /a-d "' .. dir:gsub('/', '\\') .. '\\*.wav" 2>nul'
  else
    command = 'find "' .. dir .. '" -type f -iname "*.wav"'
  end
  local pipe = io.popen(command, 'r')
  if not pipe then return paths end
  for line in pipe:lines() do
    local path = line:gsub('%s+$', ''):gsub('\\', '/')
    if path ~= '' then paths[#paths + 1] = path end
  end
  pipe:close()
  return paths
end

----------------------------------------------------------------------
-- header read (no decoding)
----------------------------------------------------------------------

local META_KEYS = { 'IXML:USER:LIBRARY', 'IXML:USER:CATEGORY', 'IXML:USER:SUBCATEGORY' }

local function describe(path)
  local doc, err = WavWriter.inspect(path)
  if not doc then return nil, err end

  local fmt, data
  for _, chunk in ipairs(doc.chunks) do
    if chunk.id == 'fmt ' then fmt = chunk elseif chunk.id == 'data' then data = chunk end
  end
  if not fmt or not data then return nil, 'no fmt/data' end

  local file = io.open(path, 'rb')
  if not file then return nil, 'cannot open' end
  file:seek('set', fmt.at)
  local bytes = file:read(math.min(fmt.size, 40)) or ''
  file:close()
  if #bytes < 16 then return nil, 'short fmt' end

  local channels = string.unpack('<I2', bytes, 3)
  local rate = string.unpack('<I4', bytes, 5)
  local bits = string.unpack('<I2', bytes, 15)
  local block = math.max(1, channels * math.max(1, bits // 8))
  local entry = {
    path = path,
    filename = path:match('[^/]+$'),
    technical = {
      sample_rate = rate, bit_depth = bits, channels = channels,
      duration_seconds = (rate > 0) and (data.size / block / rate) or nil,
    },
    meta = {},
  }

  if not flags['no-meta'] then
    local values = WavWriter.read(path, META_KEYS)
    if values then
      entry.meta.library = values['IXML:USER:LIBRARY'] or ''
      entry.meta.category = values['IXML:USER:CATEGORY'] or ''
      entry.meta.subcategory = values['IXML:USER:SUBCATEGORY'] or ''
    end
  end
  return entry
end

local ADAPTER = {
  path = function(entry) return entry.path end,
  filename = function(entry) return entry.filename end,
  technical = function(entry)
    local tech = entry.technical
    return tech.sample_rate, tech.bit_depth, tech.channels, tech.duration_seconds
  end,
  meta = function(entry, group) return entry.meta[group] or '' end,
  skip = function() return nil end,
}

----------------------------------------------------------------------

local paths = list_wavs(folder)
print(string.format('%d wav file(s) under %s', #paths, folder))

local items, unreadable = {}, {}
for index, path in ipairs(paths) do
  local entry, err = describe(path)
  if entry then items[#items + 1] = entry else unreadable[#unreadable + 1] = { path, err } end
  if index % 500 == 0 then io.write('  read ', index, '\r'); io.flush() end
end
print(string.format('%d readable, %d unreadable', #items, #unreadable))

local options = {
  adapter = ADAPTER,
  strip_alpha = flags.alpha and true or false,
  strip_take = flags.take and true or false,
  same_folder = not flags['any-folder'],
  match_groups = not flags['no-meta'],
  exclude_keywords = type(flags.exclude) == 'string' and flags.exclude or '',
}
if flags['max-duration'] then options.max_duration = tonumber(flags['max-duration']) or 30 end

local groups, excluded, stats = Grouping.group(items, options)

print(string.format('\n%d group(s): %d files merge into %d file(s)',
  stats.groups, stats.merged, stats.output))
print(string.format('%d file(s) left out', stats.excluded))

local reasons = {}
for _, entry in ipairs(excluded) do
  reasons[entry.reason] = (reasons[entry.reason] or 0) + 1
end
for reason, count in pairs(reasons) do print(string.format('  %-14s %d', reason, count)) end

----------------------------------------------------------------------

if output then
  local file = assert(io.open(output, 'wb'))
  local function cell(value)
    local text = tostring(value == nil and '' or value)
    if text:find('[,"\n]') then text = '"' .. text:gsub('"', '""') .. '"' end
    return text
  end
  -- select('#') and not ipairs: a nil argument must become an empty cell,
  -- not truncate the row.
  local function row(...)
    local count = select('#', ...)
    local fields = {}
    for index = 1, count do fields[index] = cell((select(index, ...))) end
    file:write(table.concat(fields, ','), '\r\n')
  end

  row('group', 'part', 'output', 'members', 'warnings', 'rate', 'bits', 'ch',
    'seconds', 'library', 'category', 'subcategory', 'source')
  for index, group in ipairs(groups) do
    local names = Naming.for_group(group)
    for part, members in ipairs(group.parts) do
      row(index, part, names[part], #members, table.concat(group.warnings, ' '),
        group.sample_rate, group.bit_depth, group.channels,
        group.duration_total and string.format('%.2f', group.duration_total) or '',
        group.library, group.category, group.subcategory, '')
      for _, member in ipairs(members) do
        row(index, part, '', '', '', '', '', '',
          member.duration and string.format('%.2f', member.duration) or '',
          '', '', '', member.path)
      end
    end
  end
  row('', '', '', '', '', '', '', '', '', '', '', '', '')
  for _, entry in ipairs(excluded) do
    row('excluded', entry.reason, entry.detail, '', '', '', '', '', '', '', '', '',
      ADAPTER.path(entry.item))
  end
  for _, entry in ipairs(unreadable) do
    row('unreadable', entry[2], '', '', '', '', '', '', '', '', '', '', entry[1])
  end
  file:close()
  print('\nwrote ' .. output)
end
