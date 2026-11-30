-- @noindex
-- Read-only Unreal source catalog and private extraction boundary.
-- A backend receives PRIVATE copies only; Unreal Editor is never launched.
local Paths=require('storage.paths')
local AssetClass=require('audio.unreal_asset_class')
local M={}
local preview_records={}
local extractor
function M.set_backend(backend)
  assert(backend==nil or type(backend)=='function','Expected Unreal extraction function')
  extractor=backend
end
local preference=Paths.text_preference('unreal_folders.txt','JKK_MediaBrowser','unreal_folders')
local sep=package.config:sub(1,1)
local function join(a,b) return a:gsub('[/\\]+$','')..sep..b end
local function norm(p)
  p=tostring(p or ''):gsub('\\','/'):gsub('/+$','')
  return sep=='\\' and p:lower() or p
end
local function inside(p,dir)
  p,dir=norm(p),norm(dir)
  return p==dir or p:sub(1,#dir+1)==dir..'/'
end
local function hash(text,seed)
  local h=seed or 0xcbf29ce484222325
  for i=1,#text do h=(h ~ text:byte(i))*0x100000001b3 end
  return h
end
local function key(text) return string.format('%016x',hash(text)) end
function M.is_preview_path(path)
  local dir=Paths.directory('unreal_cache',false)
  return dir~=nil and inside(path,dir) and norm(path)~=norm(dir)
end
local function remember(path,id,asset)
  preview_records[norm(path)]={id=id,name=asset.name or 'Unreal'}
  return path,id
end
local function exists(p)
  local f=io.open(p,'rb');if not f then return false end
  f:close();return true
end
local function mkdir(dir)
  reaper.RecursiveCreateDirectory(dir,0)
end
function M.roots()
  local out={}
  for path in preference.get(reaper):gmatch('[^\r\n]+') do out[#out+1]=path end
  return out
end
function M.add_root(path)
  path=tostring(path or ''):gsub('^%s+',''):gsub('%s+$',''):gsub('[/\\]+$','')
  if path=='' or path:find('[%c]') or path:find('%.%.[/\\]') or
      not (path:match('^%a:[/\\]') or path:match('^[/\\]')) then
    return nil,'Choose an absolute Unreal project or Content folder.'
  end
  -- Reject a source root containing our own private output (and vice versa).
  local home=Paths.root()
  if not home or inside(home,path) or inside(path,home) then
    return nil,'The Unreal source and JKK Media Browser folders must be separate.'
  end
  if reaper.EnumerateFiles then reaper.EnumerateFiles(path,-1) end
  if reaper.EnumerateSubdirectories then reaper.EnumerateSubdirectories(path,-1) end
  local roots=M.roots()
  for _,p in ipairs(roots) do if norm(p)==norm(path) then return true end end
  roots[#roots+1]=path
  return preference.set(reaper,table.concat(roots,'\n'))
end
function M.remove_root(path)
  local roots={}
  for _,p in ipairs(M.roots()) do if norm(p)~=norm(path) then roots[#roots+1]=p end end
  return preference.set(reaper,table.concat(roots,'\n'))
end
-- Enumeration only: never metadata/PCM/peaks, and never crawl unrelated Saved,
-- Intermediate or DDC folders when the registered folder is a project root.
function M.scan(root)
  return coroutine.create(function()
    local start=root
    if reaper.EnumerateSubdirectories then
      reaper.EnumerateSubdirectories(root,-1)
      local i=0
      while true do
        local name=reaper.EnumerateSubdirectories(root,i);if not name then break end
        if name:lower()=='content' then start=join(root,name);break end
        i=i+1
      end
    end
    local queue,seen={{path=start,depth=0}},{}
    local head=1
    while queue[head] do
      local dir=queue[head];head=head+1
      if not seen[norm(dir.path)] then
        seen[norm(dir.path)]=true
        reaper.EnumerateFiles(dir.path,-1)
        local i=0
        while true do
          local name=reaper.EnumerateFiles(dir.path,i);if not name then break end
          i=i+1
          if name:lower():match('%.uasset$') then
            local path=join(dir.path,name)
            if AssetClass.is_soundwave(path) then
              coroutine.yield({path=path,root=root,name=name,
                relative=path:sub(#root+2),class='/Script/Engine.SoundWave'})
            else coroutine.yield(false) end
          else coroutine.yield(false) end
        end
        reaper.EnumerateSubdirectories(dir.path,-1)
        i=0
        while true do
          local name=reaper.EnumerateSubdirectories(dir.path,i);if not name then break end
          i=i+1
          if name~='.' and name~='..' and dir.depth<32 and #queue<20000 then
            queue[#queue+1]={path=join(dir.path,name),depth=dir.depth+1}
          end
          coroutine.yield(false)
        end
      end
      coroutine.yield(false)
    end
  end)
end
local function valid_asset(asset)
  if type(asset)~='table' or type(asset.path)~='string' or
      not asset.path:lower():match('%.uasset$') or not asset.root or
      not inside(asset.path,asset.root) or asset.path:find('[/\\]%.%.[/\\]') then
    return nil,'Invalid Unreal source asset.'
  end
  for _,root in ipairs(M.roots()) do if norm(root)==norm(asset.root) then return true end end
  return nil,'Register the Unreal source folder first.'
end
-- Includes sidecars and full source bytes, so an updated asset cannot silently
-- reuse an older export. This read runs on explicit Prepare/Preview, not hover.
local function fingerprint(asset)
  local ok,err=valid_asset(asset);if not ok then return nil,err end
  local stem=asset.path:sub(1,-8)
  local files={asset.path}
  for _,ext in ipairs({'.uexp','.ubulk','.uptnl'}) do
    if exists(stem..ext) then files[#files+1]=stem..ext end
  end
  local h=hash(norm(asset.path)..'|jkk-unreal-wav-v1')
  for _,path in ipairs(files) do
    local f=io.open(path,'rb');if not f then return nil,'Cannot read source: '..path end
    h=hash(path:match('[^/\\]+$'),h)
    while true do local bytes=f:read(65536);if not bytes then break end;h=hash(bytes,h) end
    f:close()
  end
  return key(norm(asset.path))..'_'..string.format('%016x',h),files
end
local function copy(source,target)
  local src,err=io.open(source,'rb');if not src then return nil,err end
  local dst;dst,err=io.open(target..'.part','wb')
  if not dst then src:close();return nil,err end
  local success=true
  while true do
    local chunk=src:read(65536);if not chunk then break end
    local wrote;wrote,err=dst:write(chunk);if not wrote then success=false;break end
  end
  src:close()
  local closed,close_err=dst:close()
  if not closed then success=false;err=close_err end
  if not success then os.remove(target..'.part');return nil,err end
  local renamed;renamed,err=os.rename(target..'.part',target)
  if not renamed then os.remove(target..'.part');return nil,err end
  return true
end
local function wave(path)
  local f=io.open(path,'rb');if not f then return false end
  local size=f:seek('end');f:seek('set',0)
  local head=f:read(12)
  if not head or #head~=12 or head:sub(1,4)~='RIFF' or head:sub(9,12)~='WAVE' then
    f:close();return false
  end
  local limit=string.unpack('<I4',head,5)+8
  local fmt,data=false,false
  local offset=12
  if limit>size then f:close();return false end
  while offset+8<=limit do
    f:seek('set',offset)
    local chunk=f:read(8)
    if not chunk or #chunk~=8 then break end
    local length=string.unpack('<I4',chunk,5)
    if offset+8+length>limit then break end
    local kind=chunk:sub(1,4)
    if kind=='fmt ' and length>=16 then
      local format=f:read(16)
      local tag=format and #format==16 and string.unpack('<I2',format)
      fmt=tag==1 or tag==3 or tag==0xfffe
    end
    if kind=='data' and length>0 then data=true end
    if fmt and data then f:close();return true end
    offset=offset+8+length+(length%2)
  end
  f:close();return false
end
function M.prepare(asset,backend)
  backend=backend or extractor or require('native.unreal_extract').extract
  local id,files=fingerprint(asset);if not id then return nil,files end
  local cache,err=Paths.directory('unreal_cache',true);if not cache then return nil,err end
  local dir=join(cache,id);mkdir(dir)
  local output=join(dir,'audio.wav')
  if wave(output) then return remember(output,id,asset) end
  if type(backend)~='function' then
    return nil,'Unreal extraction backend is not connected yet. No source files were opened by REAPER.'
  end
  local stage=join(dir,'source');mkdir(stage)
  local staged={}
  for _,path in ipairs(files) do
    local dest=join(stage,path:match('[^/\\]+$'))
    if not exists(dest) then local ok;ok,err=copy(path,dest);if not ok then return nil,err end end
    staged[#staged+1]=dest
  end
  -- Contract: backend must use only these staged inputs, with cwd/log/temp/DDC
  -- under work_dir; never open a .uproject in the original game directory.
  local ok,result,why=pcall(backend,{input=staged[1],sidecars=staged,
    work_dir=dir,output=output..'.part.wav'})
  if not ok or not result then
    os.remove(output..'.part.wav')
    return nil,tostring(why or result or 'Extraction failed')
  end
  if not wave(output..'.part.wav') then return nil,'Extractor did not produce a WAV file.' end
  local moved;moved,err=os.rename(output..'.part.wav',output)
  if not moved then return nil,err end
  -- Staging is disposable. REAPER only retains the decoded WAV, never these
  -- copied packages/sidecars; cache reuse needs no staged source files.
  for _,path in ipairs(staged) do os.remove(path) end
  os.remove(stage)
  return remember(output,id,asset)
end
local function same_file(a,b)
  local x,y=io.open(a,'rb'),io.open(b,'rb')
  if not x or not y then if x then x:close() end;if y then y:close() end;return false end
  local same=x:seek('end')==y:seek('end');x:seek('set',0);y:seek('set',0)
  while same do
    local left,right=x:read(65536),y:read(65536)
    if left~=right then same=false end
    if not left or not right then break end
  end
  x:close();y:close();return same
end
function M.project_entries(entries,api)
  local needs_copy=false
  for _,entry in ipairs(entries or {}) do if M.is_preview_path(entry.path) then needs_copy=true;break end end
  if not needs_copy then return entries end
  local r=api or reaper
  if not r or type(r.EnumProjects)~='function' then return nil,'Cannot locate the destination REAPER project.' end
  local project,filename=r.EnumProjects(-1,'')
  local project_dir=type(filename)=='string' and filename:match('^(.*)[/\\][^/\\]+$')
  if not project_dir or project_dir=='' then
    return nil,'Save the destination REAPER project before inserting Unreal audio.'
  end
  local media=join(project_dir,'Media')
  for _,root in ipairs(M.roots()) do
    if inside(media,root) then return nil,'The REAPER project Media folder is inside an Unreal source folder. Save the REAPER project elsewhere.' end
  end
  if type(r.RecursiveCreateDirectory)~='function' then return nil,'REAPER directory API is unavailable.' end
  r.RecursiveCreateDirectory(media,0)
  local result={}
  for _,entry in ipairs(entries) do
    local next_entry={};for k,v in pairs(entry) do next_entry[k]=v end
    if M.is_preview_path(entry.path) then
      local record=preview_records[norm(entry.path)] or {}
      local id=record.id or key(norm(entry.path))
      local name=(record.name or 'Unreal'):gsub('%.%w+$',''):gsub('[<>:"/\\|?*%c]','_'):gsub('[ .]+$','')
      while #name>120 do name=name:sub(1,(utf8.offset(name,-1) or #name)-1) end
      if name=='' then name='Unreal' end
      local target
      for i=1,10000 do
        local candidate=join(media,name..'_'..id..(i==1 and '' or ('_'..i))..'.wav')
        if exists(candidate) then
          if same_file(entry.path,candidate) then target=candidate;break end
        elseif not exists(candidate..'.part') then target=candidate;break end
      end
      if not target then return nil,'Cannot allocate a unique Unreal WAV filename in project Media.' end
      if not exists(target) then
        local ok,err=copy(entry.path,target);if not ok then return nil,'Cannot copy Unreal WAV to project Media: '..tostring(err) end
      end
      next_entry.path=target
    end
    result[#result+1]=next_entry
  end
  return result,nil,project
end
function M.clear_cache()
  -- Release preview/visualizer/peak-builder sources BEFORE calling this.
  for path in pairs(preview_records) do
    local ok,cache=pcall(require,'visualizer.cache.spectrogram_cache')
    if ok then pcall(cache.invalidate_one,path) end
    local r=reaper
    for _,method in ipairs({'GetPeakFileName','GetPeakFileNameEx','GetPeakFileNameEx2'}) do
      if r and type(r[method])=='function' then
        for _,write in ipairs({false,true}) do
          local good,peak
          if method=='GetPeakFileName' then good,peak=pcall(r[method],path)
          elseif method=='GetPeakFileNameEx' then good,peak=pcall(r[method],path,'',write)
          else good,peak=pcall(r[method],path,'',write,'.reapeaks') end
          if good and type(peak)=='string' and peak:lower():match('%.reapeaks$') then os.remove(peak) end
        end
      end
    end
  end
  local ok,err=require('native.unreal_extract').clear_cache()
  if ok then preview_records={} end
  return ok,err
end
return M
