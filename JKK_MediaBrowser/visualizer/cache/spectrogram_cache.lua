-- @noindex
-- Per-source, multi-variant spectrogram cache with a fixed-length filename.
-- Reads older source-named JKKSP02 files and hashed JKKSP01 files.
local M = {}
local Registry = require('visualizer.cache.cache_registry')
local Paths = require('storage.paths')
M.VERSION = '1.0.0'
M.MAX_BYTES = 16 * 1024 * 1024
local MAGIC = 'JKKSP02\n'
local LEGACY_MAGIC = 'JKKSP01'

local function hash_text(text, seed)
  local h = seed or 2166136261
  for i=1,#text do h=((h ~ text:byte(i))*16777619)&0xffffffff end
  return h
end
local function normalized(path)
  return tostring(path or ''):gsub('\\','/'):lower()
end
local function identity(path)
  local file = io.open(path, 'rb')
  if not file then return nil end
  local size = file:seek('end')
  if not size then file:close();return nil end
  file:seek('set',0)
  local head=file:read(math.min(size,4096)) or ''
  local tail=''
  if size>4096 then
    file:seek('set',math.max(0,size-4096))
    tail=file:read(4096) or ''
  end
  file:close()
  return string.format('%d-%08x-%08x',size,hash_text(head),hash_text(tail))
end
-- Fixed storage under the running script's user_data. The old 'peaks',
-- 'resource' and 'custom' preferences are deliberately ignored. No .jkksp
-- cache writes next to source media, .reapeaks, or the REAPER resource root.
local cache_dir
function M.resolve_dir(path,config,peak_path)
  if not cache_dir then cache_dir=Paths.directory('media_cache',true) end
  return cache_dir
end
local function key_of(path,opts)
  local fp=identity(path)
  if not fp then return nil end
  return table.concat({
    'v2',normalized(path),fp,
    string.format('%.6f',opts.start_time),string.format('%.6f',opts.end_time),
    tostring(opts.columns),tostring(opts.rows),tostring(opts.fft_size),
    tostring(opts.sample_rate),tostring(opts.channel_count),
    tostring(opts.analysed_channel_count),tostring(opts.min_frequency),
    tostring(opts.max_frequency),tostring(opts.floor_db),tostring(opts.ceiling_db),
  },'|')
end
local function old_filename(dir,key)
  return dir..'/'..string.format('%08x-%08x.jkksp',hash_text(key),hash_text(key,304991))
end
local function basename(path)
  return tostring(path or ''):match('[^/\\]+$') or 'Unknown'
end
local function header(path)
  return MAGIC..normalized(path)..'\n'
end
local function owner_of(path)
  local f=io.open(path,'rb')
  if not f then return nil,false end
  local first=f:read(#MAGIC)
  local owner=first==MAGIC and f:read('*l') or nil
  f:close()
  return owner,true
end
local function named_filename(dir,path)
  local preferred=dir..'/'..basename(path)..'.jkksp'
  local owner,exists=owner_of(preferred)
  if not exists or owner==normalized(path) then return preferred end
  -- Identical filenames across source directories must NEVER overwrite each
  -- other's caches in the JKK private cache directory.
  return dir..'/'..basename(path)..'__'..string.format('%08x',hash_text(normalized(path)))..'.jkksp'
end
local function packed_filename(dir,path)
  local key=normalized(path)
  return dir..'/'..string.format('sp-%08x-%08x.jkksp',hash_text(key),hash_text(key,304991))
end
function M.cache_path(path,config,peak_path)
  local dir=M.resolve_dir(path,config,peak_path)
  return dir and packed_filename(dir,path) or nil
end
local function make_job(path,opts,bytes,allow_silent)
  if #bytes~=opts.columns*opts.rows then return nil end
  -- Never let a corrupt all-black cache replace a playable spectrogram.
  -- A genuine silent file will still produce an empty visual when FFT runs.
  if not allow_silent and not bytes:find('[\1-\255]') then return nil end
  local job={reader=nil,path=path,start_time=opts.start_time,end_time=opts.end_time,
    columns=opts.columns,rows=opts.rows,fft_size=opts.fft_size,
    sample_rate=opts.sample_rate,channel_count=opts.channel_count,
    analysed_channel_count=opts.analysed_channel_count,
    min_frequency=opts.min_frequency,max_frequency=opts.max_frequency,
    floor_db=opts.floor_db,ceiling_db=opts.ceiling_db,
    next_column=opts.columns+1,complete=true,cached=true,matrix={},closed=false}
  local index=1
  for col=1,opts.columns do
    local values={}
    for row=1,opts.rows do
      values[row]=(bytes:byte(index) or 0)/255
      index=index+1
    end
    job.matrix[col]=values
  end
  return job
end
function M.from_payload(path,opts,bytes)
  local job=make_job(path,opts,bytes,true)
  if job then job.cached=false end
  return job
end
-- REAPER's GetMediaSourceLength and our WAV reader can disagree slightly
-- about the same audio end frame. All other cache-key fields must match.
-- Tolerance is deliberately tiny, to avoid accepting a genuinely different
-- zoom region. This also reuses v2.8.10 records without rewriting them.
local function compatible_key(stored,requested)
  if stored==requested then return true end
  if type(stored)~='string' or type(requested)~='string' then return false end
  local function parts(key)
    local out={}
    for part in (key..'|'):gmatch('(.-)|') do out[#out+1]=part end
    return out
  end
  local a,b=parts(stored),parts(requested)
  if #a~=#b or #a<14 then return false end
  for i=1,#a do
    if i==4 or i==5 then
      local x,y=tonumber(a[i]),tonumber(b[i])
      if not x or not y or math.abs(x-y) > (i==5 and 0.5 or 0.02) then return false end
    elseif a[i]~=b[i] then return false end
  end
  return true
end

local function find_record(file,path,key,expected)
  local hdr=file:read(#MAGIC)
  if hdr~=MAGIC then return nil end
  local owner=file:read('*l')
  if owner~=normalized(path) then return nil end
  while true do
    local sizes=file:read(8)
    if not sizes or #sizes~=8 then return nil end
    local key_length,data_length=string.unpack('<I4I4',sizes)
    if key_length<1 or key_length>4096 or data_length<1 or data_length>3000000 then return nil end
    local record_key=file:read(key_length)
    if not record_key or #record_key~=key_length then return nil end
    if compatible_key(record_key,key) and data_length==expected then
      local bytes=file:read(data_length)
      return bytes and #bytes==data_length and bytes or nil
    end
    if not file:seek('cur',data_length) then return nil end
  end
end
local function load_legacy(dir,path,key,opts)
  local file=io.open(old_filename(dir,key),'rb')
  if not file then return nil end
  local magic=file:read(7)
  local stored=file:read('*l')
  local data=magic==LEGACY_MAGIC and stored==key and file:read(opts.columns*opts.rows+1) or nil
  file:close()
  if not data or #data~=opts.columns*opts.rows then return nil end
  return make_job(path,opts,data)
end
local function read_cached(dir,path,key,expected)
  local target=packed_filename(dir,path)
  local function read(filename)
    local file=io.open(filename,'rb')
    if not file then return nil end
    local data=find_record(file,path,key,expected)
    local size=data and file:seek('end')
    file:close()
    if data and data:find('[\1-\255]') then
      pcall(Registry.hit,path,filename,size or 0)
      return data
    end
  end
  local data=read(target)
  if not data then
    local _,exists=owner_of(target)
    if not exists then data=read(target..'.prev') end
  end
  return data or read(named_filename(dir,path))
end
function M.load(path,opts,config,peak_path)
  local dir=M.resolve_dir(path,config,peak_path)
  local key=dir and key_of(path,opts)
  if not key then return nil end
  local data=read_cached(dir,path,key,opts.columns*opts.rows)
  if data then return make_job(path,opts,data,true) end
  local legacy=load_legacy(dir,path,key,opts)
  if legacy then
    -- Best-effort migration; one-time old cache read, no re-FFT.
    pcall(M.save,path,legacy,config,peak_path)
    return legacy
  end
  return nil
end
function M.has(path,opts,config)
  local dir=M.resolve_dir(path,config)
  local key=dir and key_of(path,opts)
  if not key then return false end
  if read_cached(dir,path,key,opts.columns*opts.rows) then return true end
  return load_legacy(dir,path,key,opts)~=nil
end
local function cache_payload(job)
  local chunks={}
  for col=1,job.columns do
    local vals=job.matrix[col]
    if not vals then return nil end
    local bytes={}
    for row=1,job.rows do
      local v=math.max(0,math.min(1,tonumber(vals[row]) or 0))
      bytes[row]=string.char(math.floor(v*255+0.5))
    end
    chunks[col]=table.concat(bytes)
  end
  return table.concat(chunks)
end
function M.save_payload(path,opts,blob,config,peak_path,overwrite)
  local byte_count=opts.columns*opts.rows
  if type(blob)~='string' or #blob~=byte_count then return false end
  local dir=M.resolve_dir(path,config,peak_path)
  local key=dir and key_of(path,opts)
  if not key then return false end
  local target=packed_filename(dir,path)
  local previous=target..'.prev'
  local owner,exists=owner_of(target)
  if exists and owner~=normalized(path) then return false end
  local previous_owner,previous_exists=owner_of(previous)
  if previous_exists then
    if previous_owner~=normalized(path) then return false end
    if exists then
      if not os.remove(previous) then return false end
    else
      if not os.rename(previous,target) then return false end
      exists=true
    end
  end
  if not overwrite and read_cached(dir,path,key,byte_count) then return true end
  local content=header(path)
  if exists and not overwrite then
    local existing=io.open(target,'rb')
    if not existing then return false end
    content=existing:read(M.MAX_BYTES+1)
    existing:close()
    if not content then return false end
  end
  local record=string.pack('<I4I4',#key,#blob)..key..blob
  if #content+#record>M.MAX_BYTES then return false end
  local tmp=target..'.tmp'
  local f=io.open(tmp,'wb')
  if not f then return false end
  local ok=f:write(content,record)
  local closed=f:close()
  if not ok or not closed then os.remove(tmp);return false end
  local renamed=os.rename(tmp,target)
  if not renamed and exists and os.rename(target,previous) then
    renamed=os.rename(tmp,target)
    if renamed then os.remove(previous) else os.rename(previous,target) end
  end
  if not renamed then os.remove(tmp);return false end
  pcall(Registry.saved,path,target,#content+#record)
  return true
end
function M.save(path,job,config,peak_path,overwrite)
  if not job or not job.complete or not job.matrix then return false end
  return M.save_payload(path,job,cache_payload(job),config,peak_path,overwrite)
end
-- Remove the per-source containers without enumerating the cache directory.
function M.invalidate_one(path,config)
  local dir=M.resolve_dir(path,config)
  if not dir then return 0 end
  local target=packed_filename(dir,path)
  local removed=0
  for _,filename in ipairs({target,target..'.prev',named_filename(dir,path)}) do
    if owner_of(filename)==normalized(path) and os.remove(filename) then
      pcall(Registry.removed,path,filename)
      removed=removed+1
    end
  end
  return removed
end
-- Invalidate named and old hashed caches for specific file paths only.
function M.invalidate_paths(paths,config)
  local lookup,dirs={},{}
  for _,path in ipairs(paths or {}) do
    lookup[normalized(path)]=true
    local dir=M.resolve_dir(path,config)
    if dir then dirs[dir]=true end
  end
  if not reaper or type(reaper.EnumerateFiles)~='function' then return 0 end
  local removed=0
  for dir in pairs(dirs) do
    local matches={}
    local i=0
    while true do
      local name=reaper.EnumerateFiles(dir,i)
      if not name then break end
      i=i+1
      if name:lower():match('%.jkksp$') or name:lower():match('%.jkksp%.prev$') then
        local filename=dir..'/'..name
        local f=io.open(filename,'rb')
        if f then
          local magic=f:read(8)
          local owner
          if magic==MAGIC then owner=f:read('*l')
          elseif magic:sub(1,7)==LEGACY_MAGIC then
            local line=(magic:sub(8)..(f:read('*l') or ''))
            owner=line:match('^v2|([^|]+)|')
          end
          f:close()
          if owner and lookup[owner] then matches[#matches+1]={path=filename,owner=owner} end
        end
      end
    end
    for _,entry in ipairs(matches) do
      if os.remove(entry.path) then
        removed=removed+1
        pcall(Registry.removed,entry.owner,entry.path)
      end
    end
  end
  return removed
end
return M
