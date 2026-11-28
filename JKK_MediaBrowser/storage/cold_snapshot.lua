-- @noindex
-- JKK Cold Start snapshot V3 (in-place migration of cold_index_v2.bin).
-- A disposable, data-only, versioned graph cache. No load()/bytecode or
-- external serializer. Dense arrays and recurring table shapes are encoded
-- without redundant per-element keys. All shared table identities survive.
-- VERSION 4 (2026-11-26): the graph no longer holds a facet_index. The
-- version is part of the signature, so a VERSION 3 file is a plain MISS
-- (same header); it is replaced by the normal background writer, never
-- deleted on its own.
local M={VERSION=4}
local MAGIC='JKKCOLD6\0\3\n'
local FILENAME='cold_index_v2.bin'
local MAX_BYTES=1024*1024*1024
local MAX_TABLES=15000000
local MAX_ENTRIES=12000000
local MAX_STRING=128*1024*1024
local BLOCK=262144
-- Eager decode is faster than per-value streamed bounds checks at ~100k files.
-- Above this threshold keep the older bounded-memory stream decoder.
local EAGER_MAX_BYTES=192*1024*1024
local MASK=0xffffffff
local function sep() return package and package.config and package.config:sub(1,1) or '/' end
local function join(dir,name) return tostring(dir or ''):gsub('[/\\]+$','')..sep()..name end
function M.path(dir) return join(dir,FILENAME) end
local function hash(h1,h2,w)
  return ((h1 ~ w)*16777619)&MASK,((h2+w)*2246822519)&MASK
end
local function digest_string(s,h1,h2)
  for p=1,#s-3,4 do h1,h2=hash(h1,h2,string.unpack('<I4',s,p)) end
  if #s%4~=0 then
    local w=0;local start=#s-#s%4+1
    for p=start,#s do w=w | (s:byte(p)<<((p-start)*8)) end
    h1,h2=hash(h1,h2,w)
  end
  return h1,h2
end
local function digest_file(path,checkpoint)
  local f=io.open(path,'rb');if not f then return nil,'Cannot read '..tostring(path) end
  local h1,h2=2166136261,279470273;local size=0
  while true do
    local chunk=f:read(BLOCK);if not chunk then break end
    size=size+#chunk
    h1,h2=digest_string(chunk,h1,h2)
    if checkpoint then checkpoint() end
  end
  f:close()
  return string.format('%d:%08x:%08x',size,h1,h2)
end
M.digest_file=digest_file
-- Hold the V4 code-module fingerprint for this decoder-only optimization.
-- Snapshot payload, index semantics and version have NOT changed. If the
-- serialized schema changes, bump VERSION/MAGIC and update this constant.
local SNAPSHOT_CODEC_V4_FINGERPRINT='16383:5a844ea0:3e0b9d68'
local module_files={
  'database/catalog/filelist_parser.lua','database/search/indexer.lua',
  'database/metadata/metadata_groups.lua',
  'database/metadata/column_config.lua','database/metadata/media_types.lua',
  'ui/model/browser_model.lua','storage/cold_snapshot.lua',
}
-- File-attribute fast path is optional. The JS extension is not required.
-- Retain a full content hash fallback when JS_File_Stat is missing/fails.
local function quick_file_signature(path)
  if not (reaper and type(reaper.JS_File_Stat)=='function') then
    return nil
  end
  -- Do not guard pcall with `and` here: Lua logical operators collapse
  -- multi-return expressions to one value, dropping the stat outputs.
  -- Function existence has already been verified above.
  local ok,ret,size,accessed,modified,created,dev,special,inode =
    pcall(reaper.JS_File_Stat,path)
  if not ok or ret~=0 or type(size)~='number' or size<0 or type(modified)~='string' then
    return nil
  end
  local f=io.open(path,'rb');if not f then return nil end
  -- Sample a few distinct portions. This guards against same-second edits
  -- affecting a sample; no bounded sample can prove all bytes unchanged.
  local h1,h2=2166136261,279470273
  local offsets={0,math.max(0,math.floor(size/4)-2048),math.max(0,math.floor(size/2)-2048),
    math.max(0,math.floor(size*3/4)-2048),math.max(0,size-4096)}
  for _,offset in ipairs(offsets) do
    local sought=f:seek('set',offset)
    if not sought then f:close();return nil end
    local bytes=f:read(math.min(4096,size-offset)) or ''
    h1,h2=digest_string(bytes,h1,h2)
  end
  f:close()
  return string.format('stat:%s:%s:%s:%s:%08x:%08x',tostring(size),modified,
    tostring(created),tostring(inode),h1,h2)
end
M.quick_file_signature=quick_file_signature
function M.signature(selected,columns,script_dir,checkpoint,unified)
  local h1,h2=2166136261,279470273
  local function add(v)
    local s=tostring(v or '')
    h1,h2=digest_string(string.pack('<I4',#s)..s,h1,h2)
  end
  add('JKK_GRAPH_V4;compact-entries;no-facets;no-unused-value-maps')
  add(#(selected or {}))
  for _,db in ipairs(selected or {}) do
    add(db.path)
    local sig,err
    sig,err=quick_file_signature(db.path)
    if not sig then sig,err=digest_file(db.path,checkpoint) end
    if not sig then return nil,err end
    add(sig)
  end
  add(#(columns or {}))
  for _,field in ipairs(columns or {}) do
    if type(field)=='table' then add(field.source);add(field.key);add(field.id)
    else add(field) end
  end
  -- Fallback settings affect cached item.unified and facet values, so they
  -- must be part of the snapshot identity even if WAV/DB have not changed.
  if type(unified)=='table' then
    local groups={}
    for name in pairs(unified) do groups[#groups+1]=name end
    table.sort(groups)
    for _,group in ipairs(groups) do
      local entry=unified[group] or {}
      add(group);add(entry.enabled~=false and 'enabled' or 'primary-only')
      for _,source in ipairs(entry.sources or {}) do
        add(source.source);add(source.key)
      end
    end
  end
  if script_dir then
    for _,rel in ipairs(module_files) do
      -- Short code modules are always fully checked, avoiding fragile stat
      -- dependency and ensuring changed indexing logic rejects stale caches.
      local sig,err
      if rel=='storage/cold_snapshot.lua' then
        sig=SNAPSHOT_CODEC_V4_FINGERPRINT
      else
        sig,err=digest_file(join(script_dir,rel),checkpoint)
      end
      if not sig then return nil,err end
      add(rel);add(sig)
    end
  end
  return string.format('v%d:%08x:%08x',M.VERSION,h1,h2)
end

local function save_graph(root,f,checkpoint)
  local queue,ids={root},{[root]=1}
  local strings,string_count={},0
  local schemas,shape_count={},0
  local parts,part_len,bytes={},0,0
  local function yield_if(i)
    if checkpoint and i%1024==0 then checkpoint() end
  end
  local function flush()
    if part_len==0 then return end
    local s=table.concat(parts)
    local ok,err=f:write(s)
    if not ok then error(err or 'Snapshot write failed') end
    bytes=bytes+#s;parts,part_len={},0
  end
  local function emit(s)
    parts[#parts+1]=s;part_len=part_len+#s
    if bytes+part_len>MAX_BYTES then error('Snapshot too large') end
    if part_len>=BLOCK then flush() end
  end
  local function u32(n) return string.pack('<I4',n) end
  local function value(v)
    local t=type(v)
    if t=='nil' then error('Cannot save nil')
    elseif t=='boolean' then emit(v and 'B' or 'b')
    elseif t=='number' then
      if math.type and math.type(v)=='integer' then
        if v>=0 and v<=65535 then emit('h'..string.pack('<I2',v))
        elseif v>=0 and v<=MASK then emit('i'..u32(v))
        else emit('I'..string.pack('<i8',v)) end
      else emit('D'..string.pack('<d',v)) end
    elseif t=='string' then
      local id=strings[v]
      if id then emit('Q'..u32(id))
      else
        if #v>MAX_STRING then error('String too large') end
        string_count=string_count+1;strings[v]=string_count
        emit('S'..u32(#v));emit(v)
      end
    elseif t=='table' then
      local id=ids[v]
      if not id then
        id=#queue+1
        if id>MAX_TABLES then error('Too many snapshot tables') end
        ids[v]=id;queue[id]=v
      end
      emit('R'..u32(id))
    else error('Unsupported snapshot value type: '..t) end
  end
  local n=1
  while n<=#queue do
    local tbl=queue[n]
    local array_len=#tbl
    for i=1,array_len do
      if rawget(tbl,i)==nil then array_len=i-1;break end
    end
    local fields={}
    local other_count=0
    for k,v in pairs(tbl) do
      if not (type(k)=='number' and math.type and math.type(k)=='integer' and k>=1 and k<=array_len) then
        if type(k)=='string' and #fields<=40 then fields[#fields+1]=k
        else other_count=other_count+1 end
      end
    end
    if array_len+other_count+#fields>MAX_ENTRIES then error('Too many entries in snapshot table') end
    -- Use shape records for small string-keyed tables. The same schema is
    -- usually shared by many thousands of search records or facet entries.
    if other_count==0 and #fields<=40 then
      table.sort(fields)
      local shape=table.concat(fields,'\0')..'\0'
      local shape_id=schemas[shape]
      if not shape_id then
        shape_count=shape_count+1;shape_id=shape_count;schemas[shape]=shape_id
        emit('C'..u32(array_len)..u32(0)..u32(#fields))
        for _,key in ipairs(fields) do value(key) end
      else
        emit('C'..u32(array_len)..u32(shape_id)..u32(0))
      end
      for i=1,array_len do value(tbl[i]);yield_if(i) end
      for i,key in ipairs(fields) do value(tbl[key]);yield_if(i+array_len) end
    else
      -- Fast numeric prefix plus a generic dictionary for unusual shapes.
      local extras=0
      for k in pairs(tbl) do
        if not (type(k)=='number' and math.type and math.type(k)=='integer' and k>=1 and k<=array_len) then extras=extras+1 end
      end
      emit('T'..u32(array_len)..u32(extras))
      for i=1,array_len do value(tbl[i]);yield_if(i) end
      local i=0
      for k,v in pairs(tbl) do
        if not (type(k)=='number' and math.type and math.type(k)=='integer' and k>=1 and k<=array_len) then
          value(k);value(v);i=i+1;yield_if(i+array_len)
        end
      end
    end
    n=n+1
    if checkpoint and n%64==0 then checkpoint() end
  end
  emit('E'..u32(#queue))
  flush()
  return {bytes=bytes,nodes=#queue,shapes=shape_count}
end

function M.save(path,signature,root,checkpoint)
  if not signature or type(root)~='table' then return nil,'Invalid snapshot input' end
  local tmp=path..'.tmp'
  local f,err=io.open(tmp,'wb');if not f then return nil,err end
  local ok,result=pcall(function()
    assert(f:write(MAGIC..string.pack('<I4',#signature)..signature))
    return save_graph(root,f,checkpoint)
  end)
  local close_ok=pcall(function() f:close() end)
  if not ok or not close_ok then os.remove(tmp);return nil,tostring(result) end
  local old=path..'.old'
  os.remove(old)
  os.rename(path,old)
  local renamed,why=os.rename(tmp,path)
  if not renamed then
    os.rename(old,path);os.remove(tmp)
    return nil,'Cannot publish snapshot: '..tostring(why)
  end
  os.remove(old)
  return result
end

local function graph_reader(f,size,pos,checkpoint,stream)
  local data,buf,p
  if not stream then
    f:seek('set',pos)
    data=f:read('*a')
    if not data or #data~=(size-pos) then error('Incomplete snapshot read') end
    p=1
  else
    f:seek('set',pos);buf='';p=1
  end
  local take_byte,take_u32,take_u16,take_n,take_packed
  if data then
    -- Hot path: the entire buffer has been read and checked up front.
    -- Avoid a conditional stream check and nested ensure() for each value.
    local bytes=#data
    take_byte=function()
      local v=data:byte(p)
      if not v then error('Truncated snapshot') end
      p=p+1
      return v
    end
    take_u32=function()
      local v
      v,p=string.unpack('<I4',data,p)
      return v
    end
    take_u16=function()
      local v
      v,p=string.unpack('<I2',data,p)
      return v
    end
    take_n=function(n)
      if n>MAX_STRING or n>bytes-p+1 then error('Snapshot string too long or truncated') end
      local v=data:sub(p,p+n-1)
      p=p+n
      return v
    end
    take_packed=function(fmt,n)
      local v
      v,p=string.unpack(fmt,data,p)
      return v
    end
  else
    -- Compatibility path for huge snapshots / memory-constrained systems.
    local function ensure(n)
      if #buf-p+1<n then
        buf=buf:sub(p);p=1
        local needed=n-#buf
        local chunk=f:read(math.max(BLOCK,needed))
        if not chunk then error('Truncated snapshot stream') end
        buf=buf..chunk
        if #buf<n then error('Truncated snapshot stream') end
      end
    end
    take_byte=function()
      ensure(1)
      local v=buf:byte(p);p=p+1
      return v
    end
    take_u32=function()
      ensure(4)
      local v
      v,p=string.unpack('<I4',buf,p)
      return v
    end
    take_u16=function()
      ensure(2)
      local v
      v,p=string.unpack('<I2',buf,p)
      return v
    end
    take_n=function(n)
      if n>MAX_STRING then error('Snapshot string too long') end
      ensure(n)
      local v=buf:sub(p,p+n-1);p=p+n
      return v
    end
    take_packed=function(fmt,n)
      ensure(n)
      local v
      v,p=string.unpack(fmt,buf,p)
      return v
    end
  end
  local nodes,strings,schemas={}, {}, {}
  local value
  if data then
    -- Single-buffer fast path: decode the primitive tag and payload without
    -- routing each one through several tiny closures / stream guards.
    value=function()
      local tag=data:byte(p)
      p=p+1
      if tag==66 then return true
      elseif tag==98 then return false
      elseif tag==104 then
        local v;v,p=string.unpack('<I2',data,p);return v
      elseif tag==105 then
        local v;v,p=string.unpack('<I4',data,p);return v
      elseif tag==73 then
        local v;v,p=string.unpack('<i8',data,p);return v
      elseif tag==68 then
        local v;v,p=string.unpack('<d',data,p);return v
      elseif tag==83 then
        local len;len,p=string.unpack('<I4',data,p)
        if len>MAX_STRING or len>#data-p+1 then error('Invalid snapshot string length') end
        local v=data:sub(p,p+len-1);p=p+len
        strings[#strings+1]=v;return v
      elseif tag==81 then
        local id;id,p=string.unpack('<I4',data,p)
        local v=strings[id]
        if not v then error('Invalid string reference') end
        return v
      elseif tag==82 then
        local id;id,p=string.unpack('<I4',data,p)
        if id<1 or id>MAX_TABLES then error('Invalid table reference') end
        local v=nodes[id]
        if not v then v={};nodes[id]=v end
        return v
      end
      error('Unrecognized value tag')
    end
  else
    value=function()
      local tag=take_byte()
      if tag==66 then return true -- B
      elseif tag==98 then return false -- b
      elseif tag==104 then return take_u16() -- h
      elseif tag==105 then return take_u32() -- i
      elseif tag==73 then return take_packed('<i8',8) -- I
      elseif tag==68 then return take_packed('<d',8) -- D
      elseif tag==83 then
        local v=take_n(take_u32());strings[#strings+1]=v;return v
      elseif tag==81 then
        local id=take_u32();if not strings[id] then error('Invalid string reference') end
        return strings[id]
      elseif tag==82 then
        local id=take_u32()
        if id<1 or id>MAX_TABLES then error('Invalid table reference') end
        if not nodes[id] then nodes[id]={} end
        return nodes[id]
      end
      error('Unrecognized value tag')
    end
  end
  local count=0
  while true do
    local tag=take_byte()
    if tag==69 then -- E
      local declared=take_u32()
      if declared~=count then error('Invalid snapshot object count') end
      if data then
        if p~=#data+1 then error('Trailing snapshot data') end
      else
        if #buf-p+1>0 or f:read(1)~=nil then error('Trailing streamed snapshot data') end
      end
      return nodes[1],count
    end
    count=count+1
    if count>MAX_TABLES then error('Snapshot table limit exceeded') end
    local tbl=nodes[count]
    if not tbl then tbl={};nodes[count]=tbl end
    local arr_len,extra=take_u32(),take_u32()
    if arr_len>MAX_ENTRIES or extra>MAX_ENTRIES then error('Snapshot entry limit exceeded') end
    local keys
    if tag==67 then -- C
      local fields=take_u32()
      if extra==0 then
        if fields>40 then error('Invalid new schema width') end
        keys={}
        for i=1,fields do
          local k=value()
          if type(k)~='string' then error('Invalid schema key') end
          keys[i]=k
        end
        schemas[#schemas+1]=keys
      else
        if fields~=0 then error('Invalid existing schema descriptor') end
        keys=schemas[extra]
        if not keys then error('Unknown schema ID') end
      end
    elseif tag~=84 then error('Unknown table encoding') end -- T
    for i=1,arr_len do
      tbl[i]=value()
      if checkpoint and i%1024==0 then checkpoint() end
    end
    if keys then
      for i,key in ipairs(keys) do
        tbl[key]=value()
        if checkpoint and (arr_len+i)%1024==0 then checkpoint() end
      end
    else
      for i=1,extra do
        local k,v=value(),value()
        if k==nil then error('Invalid nil key') end
        tbl[k]=v
        if checkpoint and (arr_len+i)%1024==0 then checkpoint() end
      end
    end
    if checkpoint and count%64==0 then checkpoint() end
  end
end
-- V3 restore creates a large number of short-lived temporaries around
-- long-lived graph nodes. Lua's incremental collector can repeatedly scan
-- the growing graph, causing minute-long stalls at 100k+ records. Suspend it
-- only during this bounded restore, then restore the previous running state.
-- StartupInit.cancel also calls this guard if a suspended coroutine is closed.
M._restore_gc_suspended=false
M._restore_in_progress=false
M._restore_gc_originally_running=false
function M.suspend_gc_if_restoring()
  if M._restore_in_progress and M._restore_gc_originally_running
     and not M._restore_gc_suspended and collectgarbage('isrunning') then
    collectgarbage('stop')
    M._restore_gc_suspended=true
  end
end
function M.resume_gc_if_suspended()
  if M._restore_gc_suspended then
    collectgarbage('restart')
    M._restore_gc_suspended=false
  end
end

function M.load(path,signature,checkpoint,force_stream)
  local f=io.open(path,'rb');if not f then return nil,'miss' end
  local sz=f:seek('end')
  if not sz or sz<#MAGIC+4+4 or sz>MAX_BYTES then f:close();return nil,'Invalid snapshot size' end
  f:seek('set',0)
  local h=f:read(#MAGIC+4)
  if not h or #h~=#MAGIC+4 or h:sub(1,#MAGIC)~=MAGIC then
    f:close();return nil,'Invalid snapshot header'
  end
  local slen=string.unpack('<I4',h,#MAGIC+1)
  if slen>2048 or sz<#MAGIC+4+slen+5 then f:close();return nil,'Invalid fingerprint length' end
  local stored=f:read(slen)
  if stored~=signature then f:close();return nil,'miss' end
  local offset=#MAGIC+4+slen
  M._restore_in_progress=true
  M._restore_gc_originally_running=collectgarbage('isrunning')
  M.suspend_gc_if_restoring()
  local mode_stream=force_stream or sz>EAGER_MAX_BYTES
  local ok,root,nodes=pcall(graph_reader,f,sz,offset,checkpoint,mode_stream)
  M._restore_in_progress=false
  M.resume_gc_if_suspended()
  M._restore_gc_originally_running=false
  f:close()
  if not ok or type(root)~='table' then return nil,'V3 snapshot decode failed: '..tostring(root) end
  if type(root.parsed_databases)~='table' or type(root.index)~='table'
    or type(root.index.items)~='table' or type(root.index.stats)~='table'
    or root.index.stats.item_count~=#root.index.items then
    return nil,'V4 snapshot graph validation failed'
  end
  return root,nil,{bytes=sz,nodes=nodes,version=M.VERSION}
end
return M
