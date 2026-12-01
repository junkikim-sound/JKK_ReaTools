-- @noindex
-- JKK Media Browser - variation grouping (Sausage feature, Phase 1).
--
-- Pure Lua. No file I/O, no REAPER API, no database access: every value comes
-- from what the catalog already holds on each browser item, so the whole set
-- can be regrouped on every option change in the review window.
--
-- Nothing here touches audio or metadata on disk. The output is a proposal
-- that the user reviews before anything is written.
--
-- Spec: docs/sausage_merge_spec.md (sections 4 and 5.2).

local M = {}

-- Only the numeric tail is recognized by default. Library conventions differ
-- too much to assume more: '_A'/'_B' usually separate DIFFERENT sounds, and
-- '_v2' is not always a variation either. The user turns those on per run.
M.DEFAULTS = {
  strip_numeric       = true,   -- Foo_01, Foo-12, Foo 3
  strip_take          = false,  -- Foo_v2, Foo_take03
  strip_alpha         = false,  -- Foo_A, Foo B  (DIFFERENT sounds by default)

  same_folder         = true,   -- group only within one folder
  match_groups        = true,   -- require equal Library / Category / SubCategory

  max_duration        = 30,     -- seconds; 0 disables the length filter
  exclude_keywords    = '',     -- comma separated, matched case-insensitively
  keyword_scope       = 'filename', -- 'filename' | 'path'

  min_group           = 2,
  max_group           = 64,     -- larger groups are split into parts

  duration_ratio_warn = 8,      -- longest / shortest inside one group
}

-- A numbered filename is not proof of a variation: a long file is almost
-- always a loop or a sausage someone already made, and neither may be merged
-- again. Length is the only signal that separates them, so the review window
-- exposes it as a slider (spec 4.4).
M.DURATION_LIMITS = { min = 1, max = 60, step = 1, default = 30 }

M.TAKE_WORDS = {
  variation = true, version = true, take = true,
  alt = true, var = true, ver = true, tk = true, v = true,
}

M.SEPARATORS = ' _%-%.'

-- Why a file never reached a group. Reported to the user, never silent.
M.EXCLUDED = {
  PROJECT   = 'project_item',   -- Current Project virtual row, not a library file
  EXTENSION = 'not_wav',
  KEYWORD   = 'keyword',
  TOO_LONG  = 'too_long',
  NO_STEM   = 'no_stem',        -- nothing left after removing the variation tail
  SINGLETON = 'singleton',      -- stem matched by itself only
}

M.WARNING = {
  DUPLICATE_TAIL   = 'duplicate_tail',
  DURATION_SPREAD  = 'duration_spread',
  UNKNOWN_DURATION = 'unknown_duration',
  UNKNOWN_FORMAT   = 'unknown_format',
  SPLIT            = 'split',
}

----------------------------------------------------------------------
-- item adapter
----------------------------------------------------------------------

-- Browser items carry technical values under item.technical and metadata
-- behind MetadataGroups.resolve. Tests inject a plain adapter instead.
local resolver
local function resolve_group(item, group)
  if resolver == nil then
    local ok, groups = pcall(require, 'database.metadata.metadata_groups')
    resolver = (ok and type(groups) == 'table' and type(groups.resolve) == 'function')
      and groups.resolve or false
  end
  if not resolver then return '' end
  local ok, value = pcall(resolver, item, group)
  return (ok and type(value) == 'string') and value or ''
end

M.ADAPTER = {
  path = function(item) return tostring(item.path or '') end,
  filename = function(item)
    return tostring(item.filename or tostring(item.path or ''):match('[^/\\]+$') or '')
  end,
  technical = function(item)
    local tech = item.technical or {}
    return tech.sample_rate, tech.bit_depth, tech.channels, tech.duration_seconds
  end,
  meta = function(item, group) return resolve_group(item, group) end,
  skip = function(item) return item.project_virtual and M.EXCLUDED.PROJECT or nil end,
}

function M.options(overrides)
  local merged = {}
  for key, value in pairs(M.DEFAULTS) do merged[key] = value end
  for key, value in pairs(overrides or {}) do
    if merged[key] ~= nil or key == 'adapter' then merged[key] = value end
  end
  return merged
end

----------------------------------------------------------------------
-- stem extraction (spec 4.3)
----------------------------------------------------------------------

function M.normalize(text)
  local value = tostring(text or ''):lower()
  value = value:gsub('[' .. M.SEPARATORS .. ']+', '_')
  value = value:gsub('^_+', ''):gsub('_+$', '')
  return value
end

local function trim_separators(text)
  return (tostring(text):gsub('[' .. M.SEPARATORS .. ']+$', ''))
end

-- One pass, never a loop: repeatedly chopping digits off the end would eat
-- real content ('Foo 2024 01' must not become 'Foo'). A tail is at most
-- [separator][word or letter][separator][digits].
local function strip_tail(text, options)
  local head, tail = text, { number = nil, word = nil, letter = nil }
  local changed = false

  -- The toggles are additive: the numeric tail goes first, and strip_take
  -- then also removes the word in front of it. So 'Foo_take03' becomes
  -- 'foo_take' with numbers only, and 'foo' once take tails are enabled.
  if options.strip_numeric then
    local digits = head:match('(%d+)$')
    if digits and #digits <= 4 and #digits < #head then
      head = trim_separators(head:sub(1, #head - #digits))
      tail.number, changed = tonumber(digits), true
    end
  end

  if options.strip_take then
    local word = head:match('[' .. M.SEPARATORS .. '](%a+)$') or head:match('^(%a+)$')
    if word and M.TAKE_WORDS[word:lower()] then
      local cut = (#head == #word) and '' or head:sub(1, #head - #word)
      head = trim_separators(cut)
      tail.word, changed = word, true
    end
  end

  if options.strip_alpha then
    local letter = head:match('[' .. M.SEPARATORS .. '](%a)$')
    if letter then
      head = trim_separators(head:sub(1, #head - 1))
      tail.letter, changed = letter, true
    end
  end

  return head, tail, changed
end

-- UCS names are CatID_Description_CreatorID_SourceID, and the variation
-- number usually sits at the end of the DESCRIPTION field rather than at the
-- end of the file: 'MAGSpel_Decloak Drainer 01_BRIN_SB.wav'. Look there
-- first, then fall back to the end of the whole name.
function M.stem(filename, options)
  options = options or M.DEFAULTS
  local base = tostring(filename or ''):gsub('%.[^%.]*$', '')

  local fields = {}
  for field in base:gmatch('[^_]+') do fields[#fields + 1] = field end

  local head, tail
  if #fields >= 3 then
    local stripped, found, changed = strip_tail(fields[2], options)
    if changed and stripped ~= '' then
      local copy = { table.unpack(fields) }
      copy[2] = stripped
      head, tail = table.concat(copy, '_'), found
    end
  end
  if not head then head, tail = strip_tail(base, options) end

  local key = M.normalize(head)
  if #key < 2 then return nil, nil, tail end
  return head, key, tail
end

----------------------------------------------------------------------
-- natural sort
----------------------------------------------------------------------

local function chunked(text)
  local parts = {}
  for letters, digits in tostring(text):gmatch('(%D*)(%d*)') do
    if letters ~= '' or digits ~= '' then
      parts[#parts + 1] = { letters:lower(), digits }
    end
  end
  return parts
end

-- '02' sorts before '10'. Ties fall back to the raw string so the order is
-- always deterministic (spec 4.5).
function M.natural_less(a, b)
  if a == b then return false end
  local left, right = chunked(a), chunked(b)
  for index = 1, math.max(#left, #right) do
    local one, two = left[index], right[index]
    if not one then return true end
    if not two then return false end
    if one[1] ~= two[1] then return one[1] < two[1] end
    if one[2] ~= two[2] then
      local first, second = tonumber(one[2]), tonumber(two[2])
      if first and second and first ~= second then return first < second end
      if (first == nil) ~= (second == nil) then return second ~= nil end
      if one[2] ~= two[2] then return #one[2] < #two[2] end
    end
  end
  return a < b
end

----------------------------------------------------------------------
-- grouping
----------------------------------------------------------------------

local function folder_of(path)
  local folder = tostring(path or ''):match('^(.*)[/\\][^/\\]+$') or ''
  folder = folder:gsub('\\', '/'):gsub('/+$', '')
  return folder:lower()
end

local function keyword_list(text)
  local words = {}
  for raw in tostring(text or ''):gmatch('[^,]+') do
    local word = raw:match('^%s*(.-)%s*$')
    if word ~= '' then words[#words + 1] = word:lower() end
  end
  return words
end

local function has_keyword(haystack, words)
  local lowered = tostring(haystack):lower()
  for _, word in ipairs(words) do
    if lowered:find(word, 1, true) then return word end
  end
  return nil
end

local function is_wav(filename)
  local ext = tostring(filename):lower():match('%.([^%.]+)$')
  return ext == 'wav' or ext == 'wave'
end

-- Balanced parts, order preserved. 70 files with a 64 limit become 35 + 35,
-- never 64 + 6, and a part of one file is never produced (spec 5.2).
function M.split_members(members, max_group)
  local total = #members
  if max_group and max_group > 0 and total > max_group then
    local count = math.ceil(total / max_group)
    local base, extra = math.floor(total / count), total % count
    local parts, index = {}, 1
    for part = 1, count do
      local size = base + (part <= extra and 1 or 0)
      local slice = {}
      for _ = 1, size do slice[#slice + 1] = members[index]; index = index + 1 end
      parts[#parts + 1] = slice
    end
    return parts, true
  end
  return { members }, false
end

local function finish_group(group, options)
  local durations, seen, duplicate = {}, {}, false
  local unknown_duration, unknown_format = false, false
  for _, entry in ipairs(group.members) do
    if entry.duration then durations[#durations + 1] = entry.duration else unknown_duration = true end
    if not (entry.sample_rate and entry.bit_depth and entry.channels) then unknown_format = true end
    local number = entry.tail and entry.tail.number
    if number then
      if seen[number] then duplicate = true end
      seen[number] = true
    end
  end

  local warnings = {}
  if duplicate then warnings[#warnings + 1] = M.WARNING.DUPLICATE_TAIL end
  if unknown_duration then warnings[#warnings + 1] = M.WARNING.UNKNOWN_DURATION end
  if unknown_format then warnings[#warnings + 1] = M.WARNING.UNKNOWN_FORMAT end
  if #durations > 1 then
    local low, high = durations[1], durations[1]
    local total = 0
    for _, value in ipairs(durations) do
      if value < low then low = value end
      if value > high then high = value end
      total = total + value
    end
    group.duration_total = total
    if low > 0 and (high / low) > (options.duration_ratio_warn or math.huge) then
      warnings[#warnings + 1] = M.WARNING.DURATION_SPREAD
    end
  elseif #durations == 1 then
    group.duration_total = durations[1]
  end

  local parts, was_split = M.split_members(group.members, options.max_group)
  if was_split then warnings[#warnings + 1] = M.WARNING.SPLIT end
  group.parts = parts
  group.split = was_split
  group.warnings = warnings
  return group
end

-- items: browser result rows. Returns groups (sorted, each with .members and
-- .parts) and excluded (every file with the reason it was left out).
function M.group(items, options)
  options = M.options(options)
  local adapter = options.adapter or M.ADAPTER
  local keywords = keyword_list(options.exclude_keywords)

  local buckets, order, excluded = {}, {}, {}
  local function reject(item, reason, detail)
    excluded[#excluded + 1] = { item = item, reason = reason, detail = detail }
  end

  for _, item in ipairs(items or {}) do
    local skip = adapter.skip and adapter.skip(item) or nil
    local filename = adapter.filename(item)
    local path = adapter.path(item)
    local rate, bits, channels, duration = adapter.technical(item)

    local hit = (not skip) and #keywords > 0
      and has_keyword(options.keyword_scope == 'path' and path or filename, keywords) or nil

    if skip then
      reject(item, skip)
    elseif not is_wav(filename) then
      reject(item, M.EXCLUDED.EXTENSION)
    elseif hit then
      reject(item, M.EXCLUDED.KEYWORD, hit)
    elseif options.max_duration and options.max_duration > 0
        and duration and duration > options.max_duration then
      reject(item, M.EXCLUDED.TOO_LONG, duration)
    else
      local stem_raw, stem_key, tail = M.stem(filename, options)
      if not stem_key then
        reject(item, M.EXCLUDED.NO_STEM)
      else
        local library = options.match_groups and adapter.meta(item, 'library') or ''
        local category = options.match_groups and adapter.meta(item, 'category') or ''
        local subcategory = options.match_groups and adapter.meta(item, 'subcategory') or ''
        local folder = options.same_folder and folder_of(path) or ''
        local key = table.concat({
          folder, stem_key,
          tostring(rate or ''), tostring(bits or ''), tostring(channels or ''),
          library:lower(), category:lower(), subcategory:lower(),
        }, '\31')

        local bucket = buckets[key]
        if not bucket then
          bucket = {
            key = key, stem_key = stem_key, stem_raw = stem_raw, folder = folder,
            sample_rate = rate, bit_depth = bits, channels = channels,
            library = library, category = category, subcategory = subcategory,
            members = {},
          }
          buckets[key] = bucket
          order[#order + 1] = bucket
        end
        bucket.members[#bucket.members + 1] = {
          item = item, path = path, filename = filename, tail = tail,
          duration = duration, sample_rate = rate, bit_depth = bits, channels = channels,
        }
      end
    end
  end

  local groups = {}
  for _, bucket in ipairs(order) do
    if #bucket.members < math.max(2, options.min_group or 2) then
      for _, entry in ipairs(bucket.members) do reject(entry.item, M.EXCLUDED.SINGLETON) end
    else
      -- A member without a variation number comes first ('Hit.wav' before
      -- 'Hit 01.wav'), then plain natural order.
      table.sort(bucket.members, function(a, b)
        local one = a.tail and a.tail.number or -1
        local two = b.tail and b.tail.number or -1
        if one ~= two then return one < two end
        if a.filename ~= b.filename then return M.natural_less(a.filename, b.filename) end
        return a.path < b.path
      end)
      -- The first member decides the output name and the inherited metadata,
      -- so it must be the first variation after the natural sort.
      bucket.stem_raw = select(1, M.stem(bucket.members[1].filename, options)) or bucket.stem_raw
      groups[#groups + 1] = finish_group(bucket, options)
    end
  end

  table.sort(groups, function(a, b)
    if a.stem_key ~= b.stem_key then return a.stem_key < b.stem_key end
    return a.members[1].path < b.members[1].path
  end)

  local stats = { input = #(items or {}), groups = #groups, excluded = #excluded, merged = 0, output = 0 }
  for _, group in ipairs(groups) do
    stats.merged = stats.merged + #group.members
    stats.output = stats.output + #group.parts
  end
  return groups, excluded, stats
end

return M
