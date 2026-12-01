-- @noindex
-- Phase 1 checks for sausage/grouping.lua and sausage/naming.lua.
-- Plain Lua, no REAPER: run it from this folder's parent with
--   lua sausage/tests/grouping_spec.lua
-- Prints one line per failure and a summary; exit code 1 on failure.

package.path = './?.lua;./sausage/?.lua;' .. package.path

local Grouping = dofile('sausage/grouping.lua')
local Naming = dofile('sausage/naming.lua')

local failures, checks = 0, 0
local function check(label, actual, expected)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print(string.format('FAIL  %s\n        got      %s\n        expected %s',
      label, tostring(actual), tostring(expected)))
  end
end

local function item(filename, overrides)
  local entry = {
    path = (overrides and overrides.folder or 'D:/SFX/Lib') .. '/' .. filename,
    filename = filename,
    technical = {
      sample_rate = overrides and overrides.rate or 48000,
      bit_depth = overrides and overrides.bits or 24,
      channels = overrides and overrides.channels or 2,
      duration_seconds = overrides and overrides.duration or 2.0,
    },
    meta = overrides and overrides.meta or {},
  }
  return entry
end

-- Test adapter: metadata comes from item.meta instead of MetadataGroups.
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

local function group_of(filenames, options)
  local items = {}
  for _, name in ipairs(filenames) do
    if type(name) == 'table' then items[#items + 1] = item(name[1], name[2])
    else items[#items + 1] = item(name) end
  end
  local opts = options or {}
  opts.adapter = ADAPTER
  return Grouping.group(items, opts)
end

----------------------------------------------------------------------
print('-- stem extraction')
----------------------------------------------------------------------

local function stem_key(name, options)
  local _, key = Grouping.stem(name, Grouping.options(options))
  return key
end

check('numeric tail', stem_key('Robot Impact 01.wav'), 'robot_impact')
check('numeric tail, underscore', stem_key('Robot_Impact_12.wav'), 'robot_impact')
check('numeric tail, hyphen', stem_key('Robot-Impact-3.wav'), 'robot_impact')
check('no tail', stem_key('Robot Impact.wav'), 'robot_impact')
check('five digits are content, not a tail', stem_key('Robot Impact 20240101.wav'), 'robot_impact_20240101')

-- The decisive case: _A / _B separate DIFFERENT sounds unless asked.
check('alpha kept by default (A)', stem_key('Robot Large Impact A 01.wav'), 'robot_large_impact_a')
check('alpha kept by default (B)', stem_key('Robot Large Impact B 01.wav'), 'robot_large_impact_b')
check('alpha stripped on request', stem_key('Robot Large Impact A 01.wav', { strip_alpha = true }),
  'robot_large_impact')

-- The toggles are additive: numbers go first, the take word only on request.
check('take word kept by default', stem_key('Robot Impact_take03.wav'), 'robot_impact_take')
check('take tail stripped on request', stem_key('Robot Impact_take03.wav', { strip_take = true }),
  'robot_impact')
check('take numbers still group by default',
  #group_of({ 'Robot Impact_take03.wav', 'Robot Impact_take04.wav' }), 1)
check('v tail stripped on request', stem_key('Robot Impact_v2.wav', { strip_take = true }), 'robot_impact')
check('version word is not content when enabled',
  stem_key('Robot Impact Variation 4.wav', { strip_take = true }), 'robot_impact')
check('too short after stripping', stem_key('A 01.wav'), nil)

-- UCS: the variation number usually ends the Description field, not the file.
local function stem_raw(name, options)
  return (Grouping.stem(name, Grouping.options(options)))
end
check('UCS tail inside the description field',
  stem_raw('MAGSpel_Decloak Drainer 01_BRIN_SB.wav'), 'MAGSpel_Decloak Drainer_BRIN_SB')
check('UCS tail at the end of the file still works',
  stem_raw('MAGSpel_Decloak Drainer_BRIN_SB 01.wav'), 'MAGSpel_Decloak Drainer_BRIN_SB')
check('UCS description that is only a number is left alone',
  stem_raw('MAG_01_BRIN_SB.wav'), 'MAG_01_BRIN_SB')
check('UCS files group by the description field',
  #group_of({ 'MAGSpel_Decloak Drainer 01_BRIN_SB.wav', 'MAGSpel_Decloak Drainer 02_BRIN_SB.wav' }), 1)

----------------------------------------------------------------------
print('-- natural sort')
----------------------------------------------------------------------

check('02 before 10', Grouping.natural_less('Foo 02.wav', 'Foo 10.wav'), true)
check('10 after 2', Grouping.natural_less('Foo 10.wav', 'Foo 2.wav'), false)
check('digits compare numerically, not as text',
  Grouping.natural_less('Foo 9 Bar.wav', 'Foo 10 Bar.wav'), true)

----------------------------------------------------------------------
print('-- grouping')
----------------------------------------------------------------------

local groups, excluded, stats = group_of({
  'Robot Large Impact A 01.wav', 'Robot Large Impact A 02.wav', 'Robot Large Impact A 03.wav',
  'Robot Large Impact B 01.wav', 'Robot Large Impact B 02.wav', 'Robot Large Impact B 03.wav',
})
check('A and B stay apart', #groups, 2)
check('A group size', #groups[1].members, 3)
check('B group size', #groups[2].members, 3)
check('nothing excluded', #excluded, 0)
check('six files merged', stats.merged, 6)
check('two output files', stats.output, 2)

local merged_groups = group_of({
  'Robot Large Impact A 01.wav', 'Robot Large Impact A 02.wav', 'Robot Large Impact A 03.wav',
  'Robot Large Impact B 01.wav', 'Robot Large Impact B 02.wav', 'Robot Large Impact B 03.wav',
}, { strip_alpha = true })
check('A and B merge when asked', #merged_groups, 1)
check('merged group size', #merged_groups[1].members, 6)

local ordered = group_of({ 'Hit 10.wav', 'Hit 02.wav', 'Hit 01.wav' })
check('members sorted naturally', ordered[1].members[1].filename, 'Hit 01.wav')
check('members sorted naturally (last)', ordered[1].members[3].filename, 'Hit 10.wav')

local untailed = group_of({ 'Hit 02.wav', 'Hit.wav', 'Hit 01.wav' })
check('a file without a number comes first', untailed[1].members[1].filename, 'Hit.wav')

local mixed_rate = group_of({
  'Hit 01.wav', { 'Hit 02.wav', { rate = 96000 } },
})
check('different sample rate does not group', #mixed_rate, 0)

local mixed_folder = group_of({
  'Hit 01.wav', { 'Hit 02.wav', { folder = 'D:/SFX/Other' } },
})
check('different folder does not group', #mixed_folder, 0)
check('different folder groups when allowed', #group_of({
  'Hit 01.wav', { 'Hit 02.wav', { folder = 'D:/SFX/Other' } },
}, { same_folder = false }), 1)

local mixed_category = group_of({
  { 'Hit 01.wav', { meta = { category = 'IMPACT' } } },
  { 'Hit 02.wav', { meta = { category = 'WEAPON' } } },
})
check('different category does not group', #mixed_category, 0)
check('different category groups when allowed', #group_of({
  { 'Hit 01.wav', { meta = { category = 'IMPACT' } } },
  { 'Hit 02.wav', { meta = { category = 'WEAPON' } } },
}, { match_groups = false }), 1)

local _, filtered = group_of({ 'Hit 01.wav', 'Hit 02.wav', { 'Loop Bed 01.wav', {} } },
  { exclude_keywords = 'loop, music' })
check('keyword exclusion', filtered[1].reason, Grouping.EXCLUDED.KEYWORD)

local _, long = group_of({ { 'Hit 01.wav', { duration = 120 } }, 'Hit 02.wav' },
  { max_duration = 30 })
check('length filter', long[1].reason, Grouping.EXCLUDED.TOO_LONG)

-- A long member is a loop or an already merged sausage: drop that file only,
-- and keep merging the rest of the group.
local straddle, straddle_out = group_of({
  { 'Thunder 01.wav', { duration = 3 } },
  { 'Thunder 02.wav', { duration = 45 } },
  { 'Thunder 03.wav', { duration = 4 } },
}, { max_duration = 30 })
check('only the long member is dropped', #straddle[1].members, 2)
check('dropped for length', straddle_out[1].reason, Grouping.EXCLUDED.TOO_LONG)
check('survivors keep merging', straddle[1].members[2].filename, 'Thunder 03.wav')

-- Nothing left to merge once the long files are gone.
local _, collapsed = group_of({
  { 'Siren 01.wav', { duration = 60 } },
  { 'Siren 02.wav', { duration = 4 } },
}, { max_duration = 30 })
check('group collapses to a singleton', #collapsed, 2)

check('slider at 0 disables the filter', #group_of({
  { 'Siren 01.wav', { duration = 600 } }, { 'Siren 02.wav', { duration = 600 } },
}, { max_duration = 0 }), 1)
check('slider default matches the option', Grouping.DURATION_LIMITS.default,
  Grouping.DEFAULTS.max_duration)

local _, lonely = group_of({ 'Hit 01.wav', 'Crash 01.wav' })
check('singletons reported', #lonely, 2)
check('singleton reason', lonely[1].reason, Grouping.EXCLUDED.SINGLETON)

local _, skipped = group_of({ 'Hit 01.flac', 'Hit 02.flac' })
check('non-wav excluded', skipped[1].reason, Grouping.EXCLUDED.EXTENSION)

local spread = group_of({ { 'Hit 01.wav', { duration = 0.2 } }, { 'Hit 02.wav', { duration = 20 } } })
check('duration spread warns', spread[1].warnings[1], Grouping.WARNING.DURATION_SPREAD)
check('duration total', spread[1].duration_total, 20.2)

----------------------------------------------------------------------
print('-- splitting')
----------------------------------------------------------------------

local function sizes(members, max_group)
  local parts = Grouping.split_members(members, max_group)
  local out = {}
  for index, part in ipairs(parts) do out[index] = #part end
  return table.concat(out, '+')
end

local seventy = {}
for index = 1, 70 do seventy[index] = { filename = 'f' .. index } end
check('70 with limit 64 splits evenly', sizes(seventy, 64), '35+35')
check('64 with limit 64 stays whole', sizes({ table.unpack(seventy, 1, 64) }, 64), '64')
local sixty_five = { table.unpack(seventy, 1, 65) }
check('65 never leaves a part of one', sizes(sixty_five, 64), '33+32')
check('order preserved across parts',
  Grouping.split_members(seventy, 64)[2][1].filename, 'f36')

----------------------------------------------------------------------
print('-- naming')
----------------------------------------------------------------------

check('UCS count token sits in the description field',
  Naming.compose('MAGSpel_DESIGNED SCENE-Decloak Drainer_BRIN_SB', 4),
  'MAGSpel_DESIGNED SCENE-Decloak Drainer x4_BRIN_SB.wav')
check('UCS, nine variations',
  Naming.compose('MAGElem_SCENE-Long Low End Rumbling Drag Rocky Flames_BRIN_SB', 9),
  'MAGElem_SCENE-Long Low End Rumbling Drag Rocky Flames x9_BRIN_SB.wav')
check('part number sits in front of the count token',
  Naming.compose('MAGSpel_DESIGNED SCENE-Decloak Drainer_BRIN_SB', 35, 1, 2),
  'MAGSpel_DESIGNED SCENE-Decloak Drainer 01 x35_BRIN_SB.wav')
check('part number, second part',
  Naming.compose('MAGSpel_DESIGNED SCENE-Decloak Drainer_BRIN_SB', 35, 2, 2),
  'MAGSpel_DESIGNED SCENE-Decloak Drainer 02 x35_BRIN_SB.wav')
check('three digits past 99 parts',
  Naming.compose('A_Desc_B_C', 2, 7, 120), 'A_Desc 007 x2_B_C.wav')
check('non-UCS name appends the token',
  Naming.compose('Robot Large Impact A', 3), 'Robot Large Impact A x3.wav')
check('underscore name keeps its separator',
  Naming.compose('Robot_Impact', 3), 'Robot_Impact x3.wav')
check('rerun does not stack tokens',
  Naming.compose('MAGSpel_DESIGNED SCENE-Decloak Drainer x4_BRIN_SB', 6),
  'MAGSpel_DESIGNED SCENE-Decloak Drainer x6_BRIN_SB.wav')
check('rerun drops the old part number too',
  Naming.compose('MAGSpel_Decloak Drainer 02 x35_BRIN_SB', 6),
  'MAGSpel_Decloak Drainer x6_BRIN_SB.wav')
check('a plain trailing number is description, not a part number',
  Naming.compose('MAGSpel_Impact Mk 2_BRIN_SB', 4), 'MAGSpel_Impact Mk 2 x4_BRIN_SB.wav')

check('the count token can be switched off',
  Naming.compose('MAGSpel_Decloak Drainer_BRIN_SB', 4, nil, nil, { count_token = false }),
  'MAGSpel_Decloak Drainer_BRIN_SB.wav')
check('part numbers stay even without the count token',
  Naming.compose('A_Desc_B_C', 2, 1, 2, { count_token = false }), 'A_Desc 01_B_C.wav')

local named = group_of({ 'Robot Large Impact A 01.wav', 'Robot Large Impact A 02.wav' })
check('group name from the first member',
  Naming.for_group(named[1])[1], 'Robot Large Impact A x2.wav')

----------------------------------------------------------------------
print(string.format('\n%d checks, %d failed', checks, failures))
if failures > 0 then os.exit(1) end
