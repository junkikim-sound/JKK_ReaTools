-- @noindex
-- File metadata extraction for JKK-owned Media Explorer databases.
-- One REAPER PCM_source per file. Never modifies the source audio.
-- Normal scans preserve DB-only tags; full rescans synchronize source metadata.
local BitDepth=require('database.metadata.bit_depth_reader')
local NativeData=require('database.metadata.native_data_fields')
local M={}
local function trim(s) return tostring(s or ''):match('^%s*(.-)%s*$') end
local function quoted(s)
  s=tostring(s or ''):gsub('[\r\n%z]',' ')
  return '"'..s:gsub('"','""')..'"'
end
local function tag_of(line)
  return line:match('^%s*USER%s+"(.-)"') or line:match("^%s*USER%s+'(.-)'")
    or line:match('^%s*USER%s+(%S+)')
end
-- Parse the value and source/edited flag without guessing from whitespace.
-- REAPER permits both quoted and unquoted USER tokens. Unknown trailing data
-- is treated as protected, never discarded or blindly changed.
local function user_value_and_flag(line)
  local prefix=line:match('^(%s*USER%s+".-"%s+)')
    or line:match("^(%s*USER%s+'.-'%s+)")
    or line:match('^(%s*USER%s+%S+%s+)')
  if not prefix then return nil,nil end
  local raw=line:sub(#prefix+1)
  local delim=raw:sub(1,1)
  local value,suffix
  if delim=='"' or delim=="'" then
    local i=2
    local parts={}
    while i<=#raw do
      local c=raw:sub(i,i)
      if c==delim then
        if raw:sub(i+1,i+1)==delim then
          parts[#parts+1]=delim;i=i+2
        else suffix=raw:sub(i+1);break end
      else parts[#parts+1]=c;i=i+1 end
    end
    value=table.concat(parts)
  else
    value,suffix=raw:match('^(%S+)(.*)$')
  end
  if not value or not suffix then return nil,nil end
  local flag=suffix:match('^%s+([01])%s*$')
  return value,flag
end
local function mark_file_origin(line)
  -- Change ONLY a well-understood, final provenance token.
  return (line:gsub('(%s+)1(%s*)$',function(white,trail)
    return white..'0'..trail
  end,1))
end
-- Replace only the USER value token. Preserve REAPER's original tag,
-- flags and any future/unrecognized trailing fields byte-for-byte.
local function rewrite_user_value(line,value)
  local prefix=line:match('^(%s*USER%s+".-"%s+)')
    or line:match("^(%s*USER%s+'.-'%s+)")
    or line:match('^(%s*USER%s+%S+%s+)')
  if not prefix then return nil end
  local raw=line:sub(#prefix+1)
  local delim=raw:sub(1,1)
  local suffix
  if delim=='"' or delim=="'" then
    local i=2
    while i<=#raw do
      if raw:sub(i,i)==delim then
        if raw:sub(i+1,i+1)==delim then i=i+2
        else suffix=raw:sub(i+1);break end
      else i=i+1 end
    end
  else
    suffix=raw:match('^%S+(.*)$')
  end
  if suffix==nil then return nil end
  return prefix..quoted(value)..suffix
end
local function data_keys(lines)
  local keys={}
  for _,line in ipairs(lines) do
    if line:match('^%s*DATA%s+') then
      -- Preserving every existing DATA token is safer than rewriting custom DATA.
      for key in line:gmatch('[%s"\']([%a]):') do keys[key]=true end
    end
  end
  return keys
end
function M.plan(config)
  local keys,seen={},{}
  local function add(key)
    key=trim(key)
    if key=='' or seen[key:lower()] then return end
    seen[key:lower()]=true
    keys[#keys+1]=key
  end
  for _,column in ipairs(config and config.columns or {}) do
    -- Column hidden in the UI still belongs to Column Manager and is scanned.
    if column.source=='user' then add(column.key) end
    for _,alias in ipairs(column.aliases or {}) do
      if alias.source=='user' then add(alias.key) end
    end
  end
  -- A fallback candidate is source metadata even when its raw UI column is
  -- hidden. Fetch it once during the normal rescan, not on every UI priority
  -- change. Historical DBs without that key may still need a source rescan.
  local Groups=require('database.metadata.metadata_groups')
  for _,group in ipairs(Groups.groups(config)) do
    local entry=config and config.unified and config.unified[group]
    for _,alias in ipairs(entry and entry.sources or Groups.default_sources(group)) do
      if alias.source=='user' then add(alias.key) end
    end
  end
  return {keys=keys,lookup=seen}
end
function M.available(api)
  return type(api)=='table' and type(api.PCM_Source_CreateFromFile)=='function'
    and type(api.PCM_Source_Destroy)=='function'
    and type(api.GetMediaFileMetadata)=='function'
end
function M.extract(path,api,plan,options)
  options=options or {}
  if not M.available(api) then return nil,'REAPER media metadata APIs are unavailable' end
  local ok,source=pcall(api.PCM_Source_CreateFromFile,path)
  if not ok or not source then return nil,'Cannot open media source: '..tostring(path) end
  local info={user={},order={},technical={},native_data={},data_sources={},listed_keys=0,matched_keys=0,enumeration_sample={}}
  local success,err=xpcall(function()
    -- REAPER returns newline-delimited identifiers with an empty identifier.
    -- If a decoder lacks enumeration support, direct queries still work.
    local enumerated={}
    local listed,list_result,list=pcall(api.GetMediaFileMetadata,source,'')
    -- pcall success is NOT metadata success: REAPER returns a separate retval.
    -- A failed lookup must never be mistaken for a valid stale string buffer.
    local enumeration_valid=listed and (tonumber(list_result) or 0)>0
    if enumeration_valid and type(list)=='string' and list~='' then
      for line in list:gmatch('[^\r\n]+') do
        line=trim(line)
        enumerated[line:lower()]=line
        info.listed_keys=info.listed_keys+1
        if #info.enumeration_sample<4 then info.enumeration_sample[#info.enumeration_sample+1]=line end
      end
    end
    -- Enumerate only once. REAPER documents identifier='' as a newline list.
    -- An empty identifier list is not usable: some formats/API versions
    -- return '' even when individual direct-key lookups succeed. In that
    -- case query selected keys directly rather than silently storing nothing.
    -- Otherwise avoid costly direct lookups of absent keys.
    local enumerated_ok=enumeration_valid and type(list)=='string' and info.listed_keys>0
    local looked_up={}
    local function lookup(tag)
      local normalized=tag:lower()
      local cached=looked_up[normalized]
      if cached~=nil then return cached or nil end
      local discovered=enumerated[normalized]
      if enumerated_ok and not discovered then
        looked_up[normalized]=false
        return nil
      end
      local got,retval,value=pcall(api.GetMediaFileMetadata,source,discovered or tag)
      if not got then
        -- An API exception is not proof that a tag was deleted. Abort rather
        -- than dropping source metadata from an existing MediaDB entry.
        error('Media metadata query failed for '..tostring(tag)..': '..tostring(retval))
      end
      if (tonumber(retval) or 0)>0 and type(value)=='string' then
        value=trim(value)
        if value~='' and value~='[Binary data]' then
          looked_up[normalized]=value
          return value
        end
      end
      looked_up[normalized]=false
      return nil
    end
    -- Column Manager is the ONLY source of USER keys to scan.  Previously we
    -- imported every enumerated iXML/ASWG field and even old DB USER keys;
    -- that made tags reappear after removing their column configuration.
    -- A full rescan is authoritative: omitted/removed configured tags are
    -- cleared by apply_authoritative, with no old DB values resurrected.
    local requested={}
    for _,tag in ipairs(plan and plan.keys or {}) do
      tag=trim(tag)
      if tag~='' then requested[#requested+1]=tag end
    end
    for _,tag in ipairs(requested) do
      local value=lookup(tag)
      if value then
        info.user[tag]=value
        info.order[#info.order+1]=tag
        info.matched_keys=info.matched_keys+1
      end
    end
    -- A native REAPER DATA token is added ONLY when its actual embedded tag
    -- was returned by REAPER. Never synthesize metadata from the filename.
    -- The same PCM_source and per-file lookup cache are reused for all keys.
    for _,field in ipairs(NativeData.fields) do
      for _,tag in ipairs(field.tags) do
        local value=lookup(tag)
        if value then
          info.native_data[field.key]=value
          info.data_sources[field.key]=tag
          break
        end
      end
    end
    local bits,method=BitDepth.from_source(api,source,path)
    if bits then
      info.technical.i=tostring(bits)
      info.bit_depth_method=method
    end
    local getters={
      l='GetMediaSourceLength',s='GetMediaSourceSampleRate',n='GetMediaSourceNumChannels'
    }
    for key,method in pairs(getters) do
      if type(api[method])=='function' then
        local called,value=pcall(api[method],source)
        if called and type(value)=='number' and value>0 then
          if key=='l' then
            local minutes=math.floor(value/60)
            info.technical[key]=string.format('%d:%06.3f',minutes,value-minutes*60)
          else info.technical[key]=tostring(math.floor(value+0.5)) end
        end
      end
    end
  end,debug.traceback)
  local destroyed,destruction_err=pcall(api.PCM_Source_Destroy,source)
  if not success then return nil,'Metadata extraction failed: '..tostring(err) end
  if not destroyed then return nil,'Cannot release media source: '..tostring(destruction_err) end
  return info
end
-- The native REAPER DATA line contains quoted key:value tokens. Retain
-- unrecognized tokens (especially artwork j:) while synchronizing documented
-- technical and metadata keys against the actual audio source.
local function data_tokens(line)
  local rest=line:match('^%s*DATA%s+(.+)$')
  if not rest then return nil end
  local tokens={}
  local i=1
  while i<=#rest do
    while i<=#rest and rest:sub(i,i):match('%s') do i=i+1 end
    if i>#rest then break end
    local first=rest:sub(i,i)
    local value
    if first=='"' or first=="'" then
      local chunks={};i=i+1;local closed=false
      while i<=#rest do
        local ch=rest:sub(i,i)
        if ch==first then
          if rest:sub(i+1,i+1)==first then
            chunks[#chunks+1]=first;i=i+2
          else i=i+1;closed=true;break end
        else chunks[#chunks+1]=ch;i=i+1 end
      end
      if not closed then return nil end
      value=table.concat(chunks)
    else
      local start=i
      while i<=#rest and not rest:sub(i,i):match('%s') do i=i+1 end
      value=rest:sub(start,i-1)
    end
    tokens[#tokens+1]=value
  end
  return tokens
end
local MANAGED_DATA={l=true,s=true,n=true,i=true,t=true,a=true,b=true,
  y=true,g=true,c=true,d=true}
local DATA_ORDER={'l','s','n','i','t','a','b','y','g','c','d'}

local function apply_authoritative(entry,info)
  -- Rescan All means FILE metadata reflects *the current WAV*, including
  -- deleted tags. REAPER-only, unknown DATA fields remain untouched.
  info.flags_from_media=0
  info.edits_preserved=0
  info.unknown_flags_preserved=0
  local rows=entry.lines or {}
  local user_by_lower={}
  for _,key in ipairs(info.order or {}) do
    user_by_lower[key:lower()]={key=key,value=info.user[key]}
  end
  local out,used={},{}
  local data_first=nil
  local passthrough={}
  for _,line in ipairs(rows) do
    if line:match('^%s*DATA%s+') then
      if not data_first then data_first=#out+1 end
      local tokens=data_tokens(line)
      if not tokens then
        -- An unrecognized DATA serialization cannot be safely rewritten.
        -- Keep it rather than corrupt an unknown REAPER field.
        passthrough[#passthrough+1]=line
      else
        for _,token in ipairs(tokens) do
          local key=token:match('^([^:]+):')
          if not (key and MANAGED_DATA[key]) then
            passthrough[#passthrough+1]=token
          end
        end
      end
    elseif line:match('^%s*USER%s+') then
      local key=tag_of(line)
      local k=key and key:lower()
      local current=k and user_by_lower[k]
      if current and not used[k] then
        out[#out+1]='USER '..quoted(current.key)..' '..quoted(current.value)..' 0'
        used[k]=true
      end
      -- A former USER field absent from the source is intentionally removed.
      -- Duplicate/edited variants are removed as well.
    else
      out[#out+1]=line
    end
  end
  for _,key in ipairs(info.order or {}) do
    if not used[key:lower()] then
      out[#out+1]='USER '..quoted(key)..' '..quoted(info.user[key])..' 0'
      used[key:lower()]=true
      info.flags_from_media=info.flags_from_media+1
    end
  end
  local desired={}
  for k,v in pairs(info.technical or {}) do desired[k]=v end
  for k,v in pairs(info.native_data or {}) do desired[k]=v end
  local tokens={}
  for _,key in ipairs(DATA_ORDER) do
    if desired[key] and desired[key]~='' then
      tokens[#tokens+1]=quoted(key..':'..desired[key])
    end
  end
  for _,unknown in ipairs(passthrough) do
    -- Malformed DATA lines are retained verbatim below, never embedded in a token.
    if not unknown:match('^%s*DATA%s+') then tokens[#tokens+1]=quoted(unknown) end
  end
  if #tokens>0 then table.insert(out,data_first or math.min(2,#out+1),
    'DATA '..table.concat(tokens,' ')) end
  for _,unknown in ipairs(passthrough) do
    if unknown:match('^%s*DATA%s+') then
      table.insert(out,data_first or math.min(2,#out+1),unknown)
    end
  end
  if #rows==#out then
    local same=true
    for i=1,#rows do if rows[i]~=out[i] then same=false;break end end
    if same then return false end
  end
  entry.lines=out
  return true
end

-- A metadata tag read from the actual audio is file-sourced (flag 0), not
-- an edited pending DB tag (flag 1).  This distinction matters visually in
-- REAPER Media Explorer (blue vs normal text).  NEVER globally replace flags:
-- preserve manually edited DB values when they disagree with the source file.
function M.apply(entry,info,options)
  if not info then return false end
  if options and options.authoritative then return apply_authoritative(entry,info) end
  info.flags_from_media=0
  info.edits_preserved=0
  info.unknown_flags_preserved=0
  local rows=entry.lines or {}
  local result={};local updated={};local changed=false
  local found={}
  for key,value in pairs(info.user or {}) do
    found[key:lower()]={key=key,value=value}
  end
  for _,line in ipairs(rows) do
    local tag=tag_of(line)
    local normalized=tag and tag:lower()
    local target=normalized and found[normalized]
    if target and not updated[normalized] then
      local old,flag=user_value_and_flag(line)
      local replacement=line
      if flag=='0' then
        -- A previously extracted value can be refreshed by the file.
        replacement=rewrite_user_value(line,target.value) or line
      elseif flag=='1' then
        if old and trim(old)==trim(target.value) then
          -- Existing blue-tag value is identical to the actual audio tag:
          -- safely correct its provenance, no audio write required.
          replacement=mark_file_origin(line)
          if replacement~=line then
            info.flags_from_media=info.flags_from_media+1
          end
        else
          -- DB-only/edited value differs from media. Its flag and value
          -- must survive Rescan All, even if the source has another value.
          info.edits_preserved=info.edits_preserved+1
        end
      else
        info.unknown_flags_preserved=info.unknown_flags_preserved+1
      end
      result[#result+1]=replacement
      if replacement~=line then changed=true end
      updated[normalized]=true
    else
      result[#result+1]=line
    end
  end
  for _,tag in ipairs(info.order or {}) do
    if not updated[tag:lower()] then
      -- Brand-new tag came directly from an embedded file, not a user edit.
      result[#result+1]='USER '..quoted(tag)..' '..quoted(info.user[tag])..' 0'
      updated[tag:lower()]=true
      info.flags_from_media=info.flags_from_media+1
      changed=true
    end
  end
  -- Never normalize or drop unknown DATA fields: preserve REAPER formatting.
  local prior=data_keys(rows);local tokens={}
  for _,key in ipairs({'l','s','n','i'}) do
    if not prior[key] and info.technical and info.technical[key] then
      tokens[#tokens+1]=quoted(key..':'..info.technical[key])
      prior[key]=true
    end
  end
  -- Preserve all pre-existing DATA values byte-for-byte, including REAPER
  -- edits, custom fields and artwork (j). Only fill missing native fields
  -- when the audio file actually contains the corresponding metadata.
  for _,field in ipairs(NativeData.fields) do
    local key=field.key
    local value=info.native_data and info.native_data[key]
    if not prior[key] and value and value~='' then
      tokens[#tokens+1]=quoted(key..':'..value)
      prior[key]=true
      info.native_data_added=(info.native_data_added or 0)+1
    end
  end
  if #tokens>0 then
    table.insert(result,math.min(2,#result+1),'DATA '..table.concat(tokens,' '))
    changed=true
  end
  if changed then entry.lines=result end
  return changed
end
return M
