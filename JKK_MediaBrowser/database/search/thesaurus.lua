-- @noindex
-- User-editable synonym sets. Whole terms are ORed, separate search words ANDed.
local M={}
M.defaults={
  {terms={'whoosh','whosh','swsh','swish','swoosh'}},
}
local function normalize(t) return tostring(t or ''):lower():match('^%s*(.-)%s*$') end
function M.ensure(config)
  if type(config.thesaurus)~='table' then
    config.thesaurus={{terms={'whoosh','whosh','swsh','swish','swoosh'}}}
  end
  return config.thesaurus
end
function M.parse(line)
  local terms,seen={},{}
  for term in tostring(line or ''):gmatch('[^,;]+') do
    term=normalize(term)
    if term~='' and not seen[term] then terms[#terms+1]=term;seen[term]=true end
  end
  return terms
end
function M.expand(word,groups)
  word=normalize(word)
  local out,seen={},{}
  local function add(w)
    w=normalize(w);if w~='' and not seen[w] then out[#out+1]=w;seen[w]=true end
  end
  add(word)
  for _,group in ipairs(groups or M.defaults) do
    local terms=type(group)=='table' and (group.terms or group) or {}
    local hit=false
    for _,term in ipairs(terms) do if normalize(term)==word then hit=true;break end end
    if hit then for _,term in ipairs(terms) do add(term) end end
  end
  return out
end
function M.rebuild_blocks(state)
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='search' then
      b.alternatives=state.layout_profiles.thesaurus_enabled==false and {b.text} or M.expand(b.text,M.ensure(state.layout_profiles))
    end
  end
end
return M
