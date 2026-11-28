-- @noindex
-- Unified metadata aliases. These are *logical read priorities*, not changes
-- to the source WAV or the original .ReaperFileList USER/DATA records.
-- Extend only after checking real files and REAPER's returned identifier names.
local M={}
-- Display order for unified fields; source priority is defined separately.
local GROUP_ORDER={"category","subcategory","description","library","track_title","artist","date","genre"}
local GROUP_LABELS={category="Category",subcategory="SubCategory",description="Description",library="Library",track_title="Track Title",artist="Artist",date="Date",genre="Genre"}
local defs={
  category={
    {source='user',key='IXML:USER:CATEGORY'},
    {source='user',key='ASWG:category'},
    -- Genre (DATA:g) is NOT automatically a UCS Category.
    -- Do not show a Category unless a real Category tag exists.
  },
  subcategory={
    {source='user',key='IXML:USER:SUBCATEGORY'},
    {source='user',key='ASWG:subCategory'},
  },
  description={
    {source='user',key='IXML:USER:DESCRIPTION'},
    {source='user',key='BWF:Description'},
    {source='user',key='INFO:ICMT'},
    {source='user',key='ID3:COMM'},
    {source='data',key='c'},
    {source='data',key='d'},
  },
  library={
    {source='user',key='IXML:USER:LIBRARY'},
    {source='user',key='ASWG:library'},
    {source='data',key='b'},
  },
  -- DATA fields generated from actual media tags share one Inspector row with
  -- the semantically identical USER tag. Do NOT conflate FX Name with title,
  -- Manufacturer with artist, or arbitrary Genre with Category.
  track_title={
    {source='user',key='IXML:USER:TRACKTITLE'},
    {source='user',key='INFO:INAM'},
    {source='user',key='ID3:TIT2'},
    {source='data',key='t'},
  },
  artist={
    {source='user',key='IXML:USER:ARTIST'},
    {source='user',key='INFO:IART'},
    {source='user',key='ID3:TPE1'},
    {source='data',key='a'},
  },
  date={
    {source='user',key='IXML:USER:RELEASEDATE'},
    {source='user',key='INFO:ICRD'},
    {source='user',key='ID3:TYER'},
    {source='data',key='y'},
  },
  genre={
    {source='user',key='INFO:IGNR'},
    {source='user',key='ID3:TCON'},
    {source='data',key='g'},
  },
}
-- Defaults remain immutable; column preferences only change resolution order.
local active=nil
function M.is_default(group)
  return defs[group] ~= nil
end
function M.groups(config)
  local out={}
  for _,name in ipairs(GROUP_ORDER) do out[#out+1]=name end
  local entries=(type(config)=='table' and config.unified) or active or {}
  local custom={}
  for group,entry in pairs(entries) do
    if not defs[group] and type(entry)=='table' and entry.user_created==true then
      custom[#custom+1]={id=group,order=tonumber(entry.order) or 999999}
    end
  end
  table.sort(custom,function(a,b)
    if a.order==b.order then return a.id<b.id end
    return a.order<b.order
  end)
  for _,entry in ipairs(custom) do out[#out+1]=entry.id end
  return out
end
function M.default_sources(group)
  local out={}
  for i,entry in ipairs(defs[group] or {}) do
    out[i]={source=entry.source,key=entry.key}
  end
  return out
end
function M.default_config()
  local out={}
  for _,group in ipairs(GROUP_ORDER) do
    out[group]={enabled=true,sources=M.default_sources(group)}
  end
  return out
end
function M.configure(config)
  active=type(config)=='table' and config.unified or nil
end
function M.enabled(group)
  return not (active and active[group] and active[group].enabled==false)
end
function M.sources(group)
  local entries=active and active[group] and active[group].sources or defs[group]
  local out={}
  for _,entry in ipairs(entries or {}) do
    if entry.source=='user' or entry.source=='data' then
      out[#out+1]={source=entry.source,key=entry.key}
    end
  end
  return out
end
function M.resolve_source(item,group)
  if type(item)~='table' then return '',nil,nil end
  for i,entry in ipairs(M.sources(group)) do
    local values=entry.source=='user' and item.user or item.data
    local value=values and values[entry.key]
    if value~=nil and tostring(value):match('%S') then
      return tostring(value),entry,i
    end
    if not M.enabled(group) then break end
  end
  return '',nil,nil
end
function M.raw_label(source,key)
  local group=M.group_for(source,key)
  local name=group and M.label(group) or tostring(key)
  local flavor=tostring(key):match('^([^:]+):') or tostring(source):upper()
  return name..' ['..flavor..']'
end
-- A unified row is a display-only virtual field. Never serialize it into
-- .ReaperFileList or write it back to source audio.
local alias_to_group={}
for _,group in ipairs(GROUP_ORDER) do
  for _,entry in ipairs(defs[group]) do
    alias_to_group[(entry.source..":"..entry.key):lower()]=group
  end
end
function M.group_for(source,key)
  return alias_to_group[(tostring(source or '')..":"..tostring(key or '')):lower()]
end
function M.field_id(group)
  if defs[group] or (active and active[group] and active[group].user_created) then
    return 'unified:'..group
  end
end
function M.group_from_field_id(id)
  local group=tostring(id or ''):match('^unified:(.+)$')
  if group and (defs[group] or (active and active[group] and active[group].user_created)) then
    return group
  end
  return nil
end
-- Used ONLY to migrate inspector layouts created before raw fields existed.
local LEGACY_TECH={r='duration',l='duration',s='sample_rate',n='channels',i='bit_depth'}
function M.canonical_field_id(id)
  local name=tostring(id or '')
  if M.group_from_field_id(name) or name:match('^technical:') then return name end
  local source,key=name:match('^([^:]+):(.+)$')
  if source=='data' and LEGACY_TECH[key] then return 'technical:'..LEGACY_TECH[key] end
  return M.field_id(M.group_for(source,key)) or name
end
function M.label(group)
  local entry=active and active[group]
  return GROUP_LABELS[group] or (entry and entry.user_created and entry.label) or tostring(group or '')
end
-- Migrate existing saved Inspector profiles in memory. The first occurrence
-- determines row order. If at least one original alias was visible, show its
-- unified replacement; honor explicitly hidden unified rows on later loads.
function M.migrate_inspector_slot(slot)
  if type(slot)~='table' or slot.field_schema_version==2 then return false end
  local original=slot.fields or {}
  local hidden=slot.hidden or {}
  local result,seen,any_visible={}, {}, {}
  local changed=false
  for _,id in ipairs(original) do
    local canonical=M.canonical_field_id(id)
    if canonical~=id then changed=true end
    if not seen[canonical] then
      seen[canonical]=true
      result[#result+1]=canonical
    else changed=true end
    if canonical~=id and (M.group_from_field_id(canonical) or canonical:match('^technical:')) then
      any_visible[canonical]=(any_visible[canonical] or false) or (hidden[id]~=true)
    end
  end
  slot.field_schema_version=2 -- never re-collapse a newly enabled raw column
  if not changed then return true end
  -- The old settings may have hidden every variant of a field. Preserve that
  -- intent instead of automatically making the unified row visible.
  for id in pairs(seen) do
    if (M.group_from_field_id(id) or id:match('^technical:')) and hidden[id]==nil and any_visible[id]~=nil then
      hidden[id]=not any_visible[id]
    end
  end
  for id in pairs(hidden) do
    local canonical=M.canonical_field_id(id)
    if canonical~=id then hidden[id]=nil end
  end
  slot.fields=result
  slot.hidden=hidden
  return true
end
function M.resolve(item,group)
  if type(item)~='table' then return '' end
  if item.unified and item.unified[group]~=nil then return item.unified[group] end
  return (M.resolve_source(item,group))
end
function M.precompute(item)
  local result={}
  for _,group in ipairs(M.groups()) do
    -- Must calculate from raw keys, not from the previous index's cache.
    local raw={user=item.user,data=item.data}
    result[group]=M.resolve_source(raw,group)
  end
  return result
end
return M
