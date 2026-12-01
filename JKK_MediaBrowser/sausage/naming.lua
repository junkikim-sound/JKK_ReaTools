-- @noindex
-- JKK Media Browser - sausage output naming (Phase 1).
--
-- Pure string work. Collision handling against the filesystem belongs to the
-- job runner (Phase 3); this module only composes the intended name.
--
-- Spec: docs/sausage_merge_spec.md sections 5.1 and 5.2.

local M = {}

M.DEFAULTS = {
  mode        = 'ucs',  -- 'ucs' (count token inside the Description field) | 'append'
  prefix      = '',
  suffix      = '',
  extension   = '.wav',
  count_token = true,   -- write ' x<N>' into the name; part numbers stay either way
}

-- UCS filenames look like CatID_Description_CreatorID_SourceID. The count
-- token belongs at the end of the Description field, not at the end of the
-- file, so CreatorID and SourceID keep their positions.
M.UCS_MIN_FIELDS = 3
M.UCS_FIELD = 2

local function options(overrides)
  local merged = {}
  for key, value in pairs(M.DEFAULTS) do merged[key] = value end
  for key, value in pairs(overrides or {}) do
    if merged[key] ~= nil then merged[key] = value end
  end
  return merged
end

-- Follow the separator the field already uses: 'DESIGNED SCENE-Decloak
-- Drainer' is space separated even though it also contains a hyphen.
-- Never '_': that is the UCS FIELD separator, and adding one would shift
-- CreatorID and SourceID into the wrong positions.
local function separator_of(text)
  if text:find(' ', 1, true) then return ' ' end
  if text:find('-', 1, true) then return '-' end
  return ' '
end

function M.pad(part, parts)
  local width = (parts and parts >= 100) and 3 or 2
  return string.format('%0' .. width .. 'd', part)
end

-- Remove a count token this tool wrote before, with the part number that may
-- sit in front of it, so repeated runs never accumulate 'x4 x4'.
function M.strip_tokens(field)
  local without_count = field:gsub('[ _%-]+[xX]%d+%s*$', '')
  -- Only a number that sat in front of OUR count token is a part number.
  -- A trailing number in an untouched name is part of the description.
  if #without_count == #field then return field end
  return (without_count:gsub('[ _%-]+%d+%s*$', ''))
end

-- Returns '<description> 02 x35' for part 2 of a split group, or
-- '<description> x4' when the group was not split.
function M.token(field, count, part, parts, with_count)
  local separator = separator_of(field)
  local pieces = { M.strip_tokens(field) }
  if parts and parts > 1 then pieces[#pieces + 1] = M.pad(part or 1, parts) end
  if with_count ~= false then pieces[#pieces + 1] = 'x' .. tostring(count) end
  return table.concat(pieces, separator)
end

-- stem_raw: the source filename with its variation tail removed, original
-- spelling preserved. count: how many variations THIS output file holds.
function M.compose(stem_raw, count, part, parts, overrides)
  local opts = options(overrides)
  local stem = tostring(stem_raw or '')
  local fields = {}
  for field in stem:gmatch('[^_]+') do fields[#fields + 1] = field end

  if opts.mode == 'ucs' and #fields >= M.UCS_MIN_FIELDS then
    fields[M.UCS_FIELD] = M.token(fields[M.UCS_FIELD], count, part, parts, opts.count_token)
    stem = table.concat(fields, '_')
  else
    stem = M.token(stem, count, part, parts, opts.count_token)
  end

  return opts.prefix .. stem .. opts.suffix .. opts.extension
end

-- Every output file of one group, in part order.
function M.for_group(group, overrides)
  local names = {}
  local parts = #(group.parts or { group.members })
  for index, members in ipairs(group.parts or { group.members }) do
    names[index] = M.compose(group.stem_raw, #members, index, parts, overrides)
  end
  return names
end

return M
