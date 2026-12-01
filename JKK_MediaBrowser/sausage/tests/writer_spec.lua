-- @noindex
-- Phase 2 checks for sausage/writer.lua. Plain Lua, no REAPER:
--   lua sausage/tests/writer_spec.lua
-- Builds throwaway WAVs in the system temp folder, merges them, and verifies
-- the result byte for byte. Nothing outside that folder is touched.

package.path = './?.lua;' .. package.path

local Writer = require('sausage.writer')
local WavWriter = require('database.metadata.wav_writer')

local failures, checks = 0, 0
local function check(label, actual, expected)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print(string.format('FAIL  %s\n        got      %s\n        expected %s',
      label, tostring(actual), tostring(expected)))
  end
end
local function check_true(label, value, err)
  check(label, value and true or tostring(err), true)
end

----------------------------------------------------------------------
-- throwaway library
----------------------------------------------------------------------

local temp = (os.getenv('TEMP') or os.getenv('TMPDIR') or '/tmp'):gsub('\\', '/')
  .. '/jkk_sausage_test'
os.execute(package.config:sub(1, 1) == '\\'
  and ('rmdir /s /q "' .. temp:gsub('/', '\\') .. '" 2>nul & mkdir "' .. temp:gsub('/', '\\') .. '"')
  or ('rm -rf "' .. temp .. '" && mkdir -p "' .. temp .. '"'))

local function riff_chunk(id, payload)
  return id .. string.pack('<I4', #payload) .. payload .. (#payload % 2 == 1 and '\0' or '')
end

-- Every file is filled with one repeated byte so the joined audio can be
-- checked position by position.
local function make_wav(name, opts)
  opts = opts or {}
  local rate = opts.rate or 48000
  local bits = opts.bits or 16
  local channels = opts.channels or 1
  local frames = opts.frames or 100
  local block = channels * (bits // 8)
  local fmt = string.pack('<I2I2I4I4I2I2', 1, channels, rate, rate * block, block, bits)
  local body = { 'WAVE', riff_chunk('fmt ', fmt) }
  if opts.ixml then body[#body + 1] = riff_chunk('iXML', opts.ixml) end
  if opts.bext then body[#body + 1] = riff_chunk('bext', opts.bext) end
  if opts.cue then
    body[#body + 1] = riff_chunk('cue ', string.pack('<I4', 0))
  end
  body[#body + 1] = riff_chunk('data', string.rep(opts.fill or '\1', frames * block))
  local payload = table.concat(body)
  local path = temp .. '/' .. name
  local file = assert(io.open(path, 'wb'))
  file:write('RIFF' .. string.pack('<I4', #payload) .. payload)
  file:close()
  return path
end

local function ixml(description)
  return '<?xml version="1.0" encoding="UTF-8"?><BWFXML><USER>' ..
    '<DESCRIPTION>' .. description .. '</DESCRIPTION>' ..
    '<CATEGORY>IMPACT</CATEGORY></USER></BWFXML>'
end

local function bext(description)
  return description .. string.rep('\0', 256 - #description)   -- Description
    .. string.rep('\0', 32 + 32 + 10 + 8)                      -- Originator..Time
    .. string.pack('<I4I4', 123456, 0)                         -- TimeReference
    .. string.rep('\0', 2 + 64 + 2 * 5 + 180)                  -- Version..Reserved
    .. 'A=PCM,F=48000\r\n'                                     -- CodingHistory
end

local function chunks_of(path)
  local doc = assert(WavWriter.inspect(path))
  local found = {}
  for _, chunk in ipairs(doc.chunks) do
    found[chunk.id] = (found[chunk.id] or 0) + 1
    found[#found + 1] = chunk.id
  end
  found.doc = doc
  return found
end

local function chunk_payload(path, id)
  local doc = assert(WavWriter.inspect(path))
  for _, chunk in ipairs(doc.chunks) do
    if chunk.id == id then
      local file = assert(io.open(path, 'rb'))
      file:seek('set', chunk.at)
      local bytes = file:read(chunk.size)
      file:close()
      return bytes
    end
  end
end

----------------------------------------------------------------------
print('-- joining audio')
----------------------------------------------------------------------

local a = make_wav('Hit 01.wav', { frames = 100, fill = '\1', ixml = ixml('Robot hit') })
local b = make_wav('Hit 02.wav', { frames = 50, fill = '\2', ixml = ixml('Robot hit') })
local c = make_wav('Hit 03.wav', { frames = 70, fill = '\3', ixml = ixml('Robot hit') })

local out = temp .. '/Hit x3.wav'
local ok, err = Writer.run({ a, b, c }, out, { gap_seconds = 0, output_name = 'Hit x3.wav' })
check_true('merge runs', ok, err)

local data = chunk_payload(out, 'data')
check('joined length is the sum of the parts', #data, (100 + 50 + 70) * 2)
check('first member lands first', data:sub(1, 200), string.rep('\1', 200))
check('second member follows', data:sub(201, 300), string.rep('\2', 100))
check('third member closes', data:sub(301, 440), string.rep('\3', 140))
check('format is inherited untouched', chunk_payload(out, 'fmt '), chunk_payload(a, 'fmt '))
check_true('result passes inspection', WavWriter.inspect(out))

----------------------------------------------------------------------
print('-- silence between variations')
----------------------------------------------------------------------

local gapped = temp .. '/Hit gap.wav'
check_true('merge with a 1 second gap',
  Writer.run({ a, b }, gapped, { gap_seconds = 1.0, markers = false }))
local gap_data = chunk_payload(gapped, 'data')
check('one gap for two files', #gap_data, (100 + 48000 + 50) * 2)
check('the gap is digital silence',
  gap_data:sub(201, 201 + 96000 - 1), string.rep('\0', 96000))
check('audio resumes after the gap', gap_data:sub(201 + 96000, 201 + 96000 + 9), string.rep('\2', 10))

----------------------------------------------------------------------
print('-- markers')
----------------------------------------------------------------------

local cue = chunk_payload(out, 'cue ')
check_true('cue chunk written', cue ~= nil)
check('one cue point per variation', string.unpack('<I4', cue), 3)
local _, second_start = string.unpack('<I4I4', cue, 5 + 24)
check('second cue sits at the end of the first file', second_start, 100)
local labels = chunk_payload(out, 'LIST')
check_true('labels name the sources', labels and labels:find('Hit 02.wav', 1, true) ~= nil)

local unmarked = temp .. '/Hit nomark.wav'
check_true('merge without markers', Writer.run({ a, b }, unmarked, { markers = false }))
check('no cue chunk when markers are off', chunk_payload(unmarked, 'cue '), nil)

----------------------------------------------------------------------
print('-- metadata')
----------------------------------------------------------------------

local meta = chunk_payload(out, 'iXML')
check_true('description carries the variation count',
  meta and meta:find('<DESCRIPTION>Robot hit x3</DESCRIPTION>', 1, true) ~= nil)
check_true('untouched metadata survives',
  meta and meta:find('<CATEGORY>IMPACT</CATEGORY>', 1, true) ~= nil)

-- Soundminer stores the file name folded to upper case with spaces. Such a
-- field still mirrors the source name, so it must follow the new one.
local titled = ixml('Robot hit'):gsub('</USER>',
  '<TRACKTITLE>TITLE 01</TRACKTITLE><FILENAME>Title 01.wav</FILENAME></USER>')
local t1 = make_wav('Title 01.wav', { frames = 10, ixml = titled, fill = '\8' })
local t2 = make_wav('Title 02.wav', { frames = 10, ixml = titled, fill = '\9' })
local titled_out = temp .. '/Title x2.wav'
check_true('merge with name fields',
  Writer.run({ t1, t2 }, titled_out, { markers = false, output_name = 'Title x2.wav' }))
local titles = WavWriter.read(titled_out, { 'IXML:USER:TRACKTITLE', 'IXML:USER:FILENAME' })
check('loosely matched title follows the new name', titles['IXML:USER:TRACKTITLE'], 'TITLE X2')
check('exact filename field follows too', titles['IXML:USER:FILENAME'], 'Title x2.wav')

local hand_written = ixml('Robot hit'):gsub('</USER>',
  '<TRACKTITLE>My own title</TRACKTITLE></USER>')
local h1 = make_wav('Hand 01.wav', { frames = 10, ixml = hand_written, fill = '\10' })
local h2 = make_wav('Hand 02.wav', { frames = 10, ixml = hand_written, fill = '\11' })
local hand_out = temp .. '/Hand x2.wav'
check_true('merge with a hand written title',
  Writer.run({ h1, h2 }, hand_out, { markers = false, output_name = 'Hand x2.wav' }))
check('a hand written title is left alone',
  WavWriter.read(hand_out, { 'IXML:USER:TRACKTITLE' })['IXML:USER:TRACKTITLE'], 'My own title')

local with_bext = make_wav('Bext 01.wav', { frames = 10, bext = bext('Robot hit'), fill = '\4' })
local with_bext2 = make_wav('Bext 02.wav', { frames = 10, bext = bext('Robot hit'), fill = '\5' })
local bext_out = temp .. '/Bext x2.wav'
check_true('merge with bext', Writer.run({ with_bext, with_bext2 }, bext_out, { markers = false }))
local payload = chunk_payload(bext_out, 'bext')
check('bext description gets the count',
  (payload:sub(1, 256):gsub('%z.*$', '')), 'Robot hit x2')
check('timecode is reset', select(1, string.unpack('<I4', payload, 339)), 0)
check_true('coding history records the join',
  payload:find('JKK MediaBrowser sausage 2 files', 1, true) ~= nil)

----------------------------------------------------------------------
print('-- refusals')
----------------------------------------------------------------------

local other_rate = make_wav('Rate 01.wav', { rate = 96000, frames = 10 })
local _, rate_error = Writer.run({ a, other_rate }, temp .. '/Rate x2.wav')
check_true('different sample rate is refused', tostring(rate_error):find('format differs') ~= nil)

local other_bits = make_wav('Bits 01.wav', { bits = 24, frames = 10 })
local _, bits_error = Writer.run({ a, other_bits }, temp .. '/Bits x2.wav')
check_true('different bit depth is refused', tostring(bits_error):find('format differs') ~= nil)

local _, single_error = Writer.run({ a }, temp .. '/Single.wav')
check_true('one file is not a sausage', tostring(single_error):find('at least two') ~= nil)

local _, exists_error = Writer.run({ a, b }, out)
check_true('an existing target is refused', tostring(exists_error):find('already exists') ~= nil)

local _, extension_error = Writer.run({ a, b }, temp .. '/Bad.flac')
check_true('non-wav target is refused', tostring(extension_error):find('%.wav path') ~= nil)

----------------------------------------------------------------------
print('-- source markers are dropped')
----------------------------------------------------------------------

local marked = make_wav('Marked 01.wav', { frames = 10, cue = true, fill = '\6' })
local marked2 = make_wav('Marked 02.wav', { frames = 10, cue = true, fill = '\7' })
local remarked = temp .. '/Marked x2.wav'
check_true('merge drops source cues', Writer.run({ marked, marked2 }, remarked, { markers = false }))
check('source cue chunk is gone', chunk_payload(remarked, 'cue '), nil)

----------------------------------------------------------------------
print('-- cooperative stepping')
----------------------------------------------------------------------

local stepped = temp .. '/Stepped.wav'
local job = assert(Writer.begin({ a, b, c }, stepped, { markers = false, gap_seconds = 0 }))
local rounds, step_error = 0, nil
while true do
  local done, why = Writer.step(job, 64)
  rounds = rounds + 1
  if done then break end
  if why then step_error = why break end
  if rounds > 10000 then step_error = 'did not finish' break end
end
check('stepping never errors', step_error, nil)
check_true('stepping takes many rounds', rounds > 5)
check('stepped output matches the one shot merge', #chunk_payload(stepped, 'data'), (100 + 50 + 70) * 2)

local cancelled = temp .. '/Cancelled.wav'
local doomed = assert(Writer.begin({ a, b }, cancelled, { markers = false }))
Writer.step(doomed, 16)
Writer.cancel(doomed)
local leftover = io.open(cancelled .. Writer.TEMP_SUFFIX, 'rb')
check('cancel removes the temp file', leftover, nil)
if leftover then leftover:close() end
check('cancel never published a file', io.open(cancelled, 'rb'), nil)

----------------------------------------------------------------------
print(string.format('\n%d checks, %d failed', checks, failures))
print('test files in ' .. temp)
if failures > 0 then os.exit(1) end
