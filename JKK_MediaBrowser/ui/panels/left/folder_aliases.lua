-- @noindex
-- Browser-only folder display names; never calls os.rename or touches MediaDB.
local M = {}
local function key(path)
  return tostring(path or ''):gsub('\\','/'):gsub('/+$',''):lower()
end
M.key = key
function M.get(aliases, path, fallback)
  local label = type(aliases) == 'table' and aliases[key(path)]
  return type(label) == 'string' and label ~= '' and label or fallback
end
function M.set(aliases, path, label)
  if type(aliases) ~= 'table' then return nil, 'Aliases must be a table' end
  local clean = tostring(label or ''):match('^%s*(.-)%s*$'):gsub('[%c]',' ')
  if #clean > 120 then return nil, 'Folder alias too long' end
  if clean == '' then aliases[key(path)] = nil else aliases[key(path)] = clean end
  return true
end
return M
