-- @noindex
-- JKK Media Browser v2.8.14: reorderable left workspace sections.
-- Only a list of section names is stored; no changes to the real folders.
local M = {}
local DEFAULT = { 'favorites', 'collections', 'history', 'folders' }
local KNOWN = { favorites=true, collections=true, history=true, folders=true }
function M.ensure(config)
  if type(config) ~= 'table' then return { 'favorites', 'collections', 'history', 'folders' } end
  local input = type(config.left_section_order)=='table' and config.left_section_order or {}
  local ordered, used = {}, {}
  for _, key in ipairs(input) do
    if KNOWN[key] and not used[key] then ordered[#ordered+1]=key;used[key]=true end
  end
  for _, key in ipairs(DEFAULT) do
    if not used[key] then
      if key=='history' then
        local after=#ordered
        for i,name in ipairs(ordered) do if name=='collections' then after=i;break end end
        table.insert(ordered,after+1,'history')
      else ordered[#ordered+1]=key end
      used[key]=true
    end
  end
  config.left_section_order = ordered
  return ordered
end
function M.move(config, source, target)
  if not KNOWN[source] or not KNOWN[target] or source==target then return false end
  local ordered=M.ensure(config)
  local from,to
  for i,key in ipairs(ordered) do
    if key==source then from=i end
    if key==target then to=i end
  end
  if not from or not to then return false end
  table.remove(ordered,from)
  -- Drop *on* another heading: insert at that heading's position in the
  -- original list (moving down inserts after it, moving up inserts before).
  local insertion=(from<to) and to or to
  table.insert(ordered,insertion,source)
  config.left_section_order=ordered
  return true
end
return M
