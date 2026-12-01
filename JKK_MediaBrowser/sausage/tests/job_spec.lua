-- @noindex
-- Phase 3 checks for sausage/job.lua:
--   lua sausage/tests/job_spec.lua
-- Builds a throwaway library in the system temp folder, runs the batch over
-- it in collect mode, and checks the outputs, the refusals and the report.

package.path = './?.lua;' .. package.path

local Job = require('sausage.job')
local Grouping = require('sausage.grouping')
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
local function check_true(label, value, detail)
  check(label, value and true or ('false: ' .. tostring(detail)), true)
end

local WINDOWS = package.config:sub(1, 1) == '\\'
local root = (os.getenv('TEMP') or os.getenv('TMPDIR') or '/tmp'):gsub('\\', '/') .. '/jkk_sausage_job'
local function reset(path)
  os.execute(WINDOWS
    and ('rmdir /s /q "' .. path:gsub('/', '\\') .. '" 2>nul & mkdir "' .. path:gsub('/', '\\') .. '"')
    or ('rm -rf "' .. path .. '" && mkdir -p "' .. path .. '"'))
end
reset(root)
local library = root .. '/lib'
reset(library)

local function riff_chunk(id, payload)
  return id .. string.pack('<I4', #payload) .. payload .. (#payload % 2 == 1 and '\0' or '')
end

local function make_wav(folder, name, opts)
  opts = opts or {}
  local rate, bits, channels = opts.rate or 48000, 16, 1
  local block = channels * (bits // 8)
  local fmt = string.pack('<I2I2I4I4I2I2', 1, channels, rate, rate * block, block, bits)
  local ixml = '<?xml version="1.0" encoding="UTF-8"?><BWFXML><USER>' ..
    '<DESCRIPTION>' .. (opts.description or 'A hit') .. '</DESCRIPTION></USER></BWFXML>'
  local payload = 'WAVE' .. riff_chunk('fmt ', fmt) .. riff_chunk('iXML', ixml)
    .. riff_chunk('data', string.rep(opts.fill or '\1', (opts.frames or 20) * block))
  local path = folder .. '/' .. name
  local file = assert(io.open(path, 'wb'))
  file:write('RIFF' .. string.pack('<I4', #payload) .. payload)
  file:close()
  return path
end

for index = 1, 5 do
  make_wav(library, string.format('Hit %02d.wav', index), { fill = string.char(index) })
end
for index = 1, 2 do
  make_wav(library, string.format('Crash %02d.wav', index),
    { fill = string.char(100 + index), description = 'A crash ' .. index })
end
make_wav(library, 'Lonely.wav', { fill = '\200' })

local ADAPTER = {
  path = function(entry) return entry.path end,
  filename = function(entry) return entry.filename end,
  technical = function(entry) return 48000, 16, 1, entry.seconds end,
  meta = function() return '' end,
  skip = function() return nil end,
}

local function scan()
  local items = {}
  local command = WINDOWS
    and ('dir /b "' .. library:gsub('/', '\\') .. '"')
    or ('ls "' .. library .. '"')
  local pipe = assert(io.popen(command))
  for line in pipe:lines() do
    local name = line:gsub('%s+$', '')
    if name:lower():match('%.wav$') then
      items[#items + 1] = { path = library .. '/' .. name, filename = name, seconds = 0.02 }
    end
  end
  pipe:close()
  table.sort(items, function(a, b) return a.path < b.path end)
  return items
end

----------------------------------------------------------------------
print('-- collect mode')
----------------------------------------------------------------------

local groups, excluded = Grouping.group(scan(), { adapter = ADAPTER })
check('two groups found', #groups, 2)

local out = root .. '/_out'
local job, err = Job.run(groups, {
  output_dir = out, excluded = excluded,
  writer = { gap_seconds = 0, markers = true },
})
check_true('batch runs', job, err)

local made, total, failed = Job.counts(job)
check('every output written', made, 2)
check('nothing failed', failed, 0)
check('two tasks', total, 2)
check('progress complete', Job.progress(job), 1)

check_true('crash output exists', io.open(out .. '/Crash x2.wav', 'rb') ~= nil)
check_true('hit output exists', io.open(out .. '/Hit x5.wav', 'rb') ~= nil)
check_true('originals untouched', io.open(library .. '/Hit 01.wav', 'rb') ~= nil)

local doc = assert(WavWriter.inspect(out .. '/Hit x5.wav'))
local data
for _, chunk in ipairs(doc.chunks) do if chunk.id == 'data' then data = chunk end end
check('joined five variations', data.size, 5 * 20 * 2)
check('description carries the count',
  WavWriter.read(out .. '/Hit x5.wav', { 'IXML:USER:DESCRIPTION' })['IXML:USER:DESCRIPTION'],
  'A hit x5')

----------------------------------------------------------------------
print('-- names never collide')
----------------------------------------------------------------------

local second = Job.run(groups, { output_dir = out, writer = { gap_seconds = 0 } })
check_true('a second run still succeeds', second)
check_true('the existing file is kept and a new name used',
  io.open(out .. '/Hit x5_s.wav', 'rb') ~= nil)

----------------------------------------------------------------------
print('-- refusals')
----------------------------------------------------------------------

local _, no_folder = Job.begin(groups, {})
check_true('collect needs an output folder', tostring(no_folder):find('output folder') ~= nil)

local _, replace = Job.begin(groups, { mode = 'replace' })
check_true('replace mode needs an explicit yes', tostring(replace):find('allow_replace') ~= nil)

local _, no_bin = Job.begin(groups, { mode = 'replace', allow_replace = true,
  trash = { available = function() return false end, send = function() return 0, {} end } })
check_true('without a recycle bin replace is refused',
  tostring(no_bin):find('recycle bin') ~= nil)

local _, unknown = Job.begin(groups, { mode = 'banana', output_dir = out })
check_true('unknown mode refused', tostring(unknown):find('Unknown mode') ~= nil)

local _, space = Job.begin(groups, { output_dir = out, free_bytes = 10 })
check_true('not enough free space refused', tostring(space):find('free space') ~= nil)

local _, nothing = Job.begin({}, { output_dir = out })
check_true('an empty plan is refused', tostring(nothing):find('Nothing to merge') ~= nil)

----------------------------------------------------------------------
print('-- one bad group does not stop the batch')
----------------------------------------------------------------------

local odd = make_wav(library, 'Odd 01.wav', { rate = 96000, fill = '\77' })
local broken = {
  stem_raw = 'Broken', warnings = {},
  members = { { path = library .. '/Hit 01.wav' }, { path = odd } },
}
broken.parts = { broken.members }

local mixed = root .. '/_mixed'
local batch = assert(Job.run({ broken, groups[1] }, { output_dir = mixed, writer = { gap_seconds = 0 } }))
local ok_count, _, bad_count = Job.counts(batch)
check('the good group still ran', ok_count, 1)
check('the bad group was recorded', bad_count, 1)
check_true('the failure says why', tostring(batch.results[1].error):find('format differs') ~= nil)
check('no half written file left behind', io.open(mixed .. '/Broken x2.wav', 'rb'), nil)

----------------------------------------------------------------------
print('-- cancel')
----------------------------------------------------------------------

local cancelled = root .. '/_cancel'
local slow = assert(Job.begin(groups, { output_dir = cancelled, writer = { gap_seconds = 0 } }))
Job.step(slow, 16)
Job.step(slow, 16)
Job.cancel(slow)
check_true('job marked cancelled', slow.cancelled)
local leftovers = 0
local pipe = io.popen(WINDOWS and ('dir /b "' .. cancelled:gsub('/', '\\') .. '" 2>nul')
  or ('ls "' .. cancelled .. '" 2>/dev/null'))
if pipe then
  for line in pipe:lines() do if line:match('%S') then leftovers = leftovers + 1 end end
  pipe:close()
end
check('cancel leaves no files behind', leftovers, 0)

----------------------------------------------------------------------
print('-- replace mode')
----------------------------------------------------------------------

-- A recycle bin that really removes the files, so the checks below see the
-- same world the real one leaves behind.
local function working_bin()
  local bin = { sent = {} }
  bin.available = function() return true end
  bin.send = function(paths)
    local removed = 0
    for _, path in ipairs(paths) do
      bin.sent[#bin.sent + 1] = path
      if os.remove(path) then removed = removed + 1 end
    end
    return removed, {}
  end
  return bin
end

local replace_dir = root .. '/replace'
reset(replace_dir)
for index = 1, 3 do
  make_wav(replace_dir, string.format('Thud %02d.wav', index), { fill = string.char(index) })
end
local function scan_dir(folder)
  local items = {}
  local pipe = assert(io.popen(WINDOWS and ('dir /b "' .. folder:gsub('/', '\\') .. '"')
    or ('ls "' .. folder .. '"')))
  for line in pipe:lines() do
    local name = line:gsub('%s+$', '')
    if name:lower():match('%.wav$') then
      items[#items + 1] = { path = folder .. '/' .. name, filename = name, seconds = 0.02 }
    end
  end
  pipe:close()
  table.sort(items, function(a, b) return a.path < b.path end)
  return items
end

local thud_groups = Grouping.group(scan_dir(replace_dir), { adapter = ADAPTER })
local bin = working_bin()
local committed = {}
local replaced = assert(Job.run(thud_groups, {
  mode = 'replace', allow_replace = true, trash = bin,
  writer = { gap_seconds = 0 },
  commit = function(result) committed[#committed + 1] = result; return true end,
}))
local result = replaced.results[1]
check('the merged file sits with its sources', result.target, replace_dir .. '/Thud x3.wav')
check_true('the merged file exists', io.open(result.target, 'rb') ~= nil)
check('all three originals went to the bin', result.removed, 3)
check('the originals are gone', io.open(replace_dir .. '/Thud 01.wav', 'rb'), nil)
check('commit saw the output', committed[1] and committed[1].target, result.target)
check('commit was told what really went away', #committed[1].removed_paths, 3)
check('and that it succeeded', result.committed, true)

-- The name the output should have had was taken by one of its own sources.
local collide_dir = root .. '/collide'
reset(collide_dir)
make_wav(collide_dir, 'Clap.wav', { fill = '\1' })
make_wav(collide_dir, 'Clap 01.wav', { fill = '\2' })
make_wav(collide_dir, 'Clap 02.wav', { fill = '\3' })
local clap_groups = Grouping.group(scan_dir(collide_dir), { adapter = ADAPTER })
local clapped = assert(Job.run(clap_groups, {
  mode = 'replace', allow_replace = true, trash = working_bin(),
  naming = { count_token = false }, writer = { gap_seconds = 0 },
}))
check('the output takes the freed name', clapped.results[1].name, 'Clap.wav')
check_true('and only that file is left',
  io.open(collide_dir .. '/Clap.wav', 'rb') ~= nil and io.open(collide_dir .. '/Clap_s.wav', 'rb') == nil)

-- When the bin refuses, the sources stay and must stay indexed.
local kept_dir = root .. '/kept'
reset(kept_dir)
for index = 1, 2 do
  make_wav(kept_dir, string.format('Snap %02d.wav', index), { fill = string.char(index) })
end
local snap_groups = Grouping.group(scan_dir(kept_dir), { adapter = ADAPTER })
local refused = { available = function() return true end }
refused.send = function(paths)
  local failures = {}
  for _, path in ipairs(paths) do failures[#failures + 1] = { path = path, reason = 'in use' } end
  return 0, failures
end
local stubborn = {}
local kept = assert(Job.run(snap_groups, {
  mode = 'replace', allow_replace = true, trash = refused,
  writer = { gap_seconds = 0 },
  commit = function(r) stubborn[#stubborn + 1] = r; return true end,
}))
check('nothing was removed', kept.results[1].removed, 0)
check('the failure is recorded', #kept.results[1].trash_failures, 2)
check_true('the sources are still there', io.open(kept_dir .. '/Snap 01.wav', 'rb') ~= nil)
check('commit removes nothing in that case', #stubborn[1].removed_paths, 0)
check_true('the report says the files were kept',
  Job.report(kept):find('KEPT Snap 01.wav', 1, true) ~= nil)

----------------------------------------------------------------------
print('-- recycle bin helper')
----------------------------------------------------------------------

-- The shell command itself is not run here; what is checked is the part
-- that decides the outcome: whether the files are actually gone afterwards.
local Trash = require('sausage.trash')
local bin_dir = root .. '/bin'
reset(bin_dir)
local one = make_wav(bin_dir, 'Gone 01.wav', {})
local two = make_wav(bin_dir, 'Gone 02.wav', {})
local original_run = Trash.run

Trash.run = function() os.remove(one); os.remove(two); return true end
local removed_count, removal_failures = Trash.send({ one, two })
check('both files reported removed', removed_count, 2)
check('no failures', #removal_failures, 0)

local three = make_wav(bin_dir, 'Stays 01.wav', {})
Trash.run = function() return true end  -- claims success, removes nothing
local kept_count, kept_failures = Trash.send({ three })
check('a file still on disk is not counted as removed', kept_count, 0)
check('and is reported', #kept_failures, 1)
check_true('with a reason', tostring(kept_failures[1].reason):find('still on disk') ~= nil)

check('missing files are simply skipped', (Trash.send({ bin_dir .. '/nope.wav' })), 0)
Trash.run = original_run

----------------------------------------------------------------------
print('-- report')
----------------------------------------------------------------------

local text = Job.report(job)
check_true('report names the outputs', text:find('Hit x5.wav', 1, true) ~= nil)
check_true('report lists the members', text:find('1. Hit 01.wav', 1, true) ~= nil)
check_true('report counts the outputs', text:find('2 of 2 output file', 1, true) ~= nil)
check_true('report shows what was left out', text:find('singleton', 1, true) ~= nil)
check_true('report notes differing metadata',
  text:find('metadata dropped', 1, true) ~= nil)

local report_path = Job.write_report(job, root .. '/report.txt')
check_true('report written to disk', io.open(report_path, 'rb') ~= nil)

----------------------------------------------------------------------
print(string.format('\n%d checks, %d failed', checks, failures))
print('test files in ' .. root)
if failures > 0 then os.exit(1) end
