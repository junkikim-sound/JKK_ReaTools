-- @noindex
-- JKK-owned .ReaperFileList store. Ordinary editing/scanning MUST validate paths
-- through is_owned(): native REAPER/MediaDB must never be modified by the editor.
local Native=require('database.catalog.db_discovery')
local M={}
local sep=package.config:sub(1,1)
local root
local recently_imported={} -- runtime-only file discoverability hints, never persisted
local function join(a,b) return tostring(a):gsub('[/\\]+$','')..sep..b end
local function norm(path)
  local s=tostring(path or ''):gsub('\\','/'):gsub('/+','/')
  if sep=='\\' then s=s:lower() end
  return s:gsub('/+$','')
end
local function exists(path) local f=io.open(path,'rb');if f then f:close();return true end;return false end
local function dir_exists(path)
  local r=rawget(_G,'reaper')
  if r and type(r.EnumerateFiles)=='function' then
    local ok,result=pcall(r.EnumerateFiles,path,0)
    if ok and result~=nil then return true end
  end
  return exists(join(path,'.jkk_directory_probe'))
end
local function ensure(dir)
  if exists(join(dir,'.jkk_keep')) then return true end
  local r=rawget(_G,'reaper')
  if r and type(r.RecursiveCreateDirectory)=='function' then pcall(r.RecursiveCreateDirectory,dir,0) end
  local probe=join(dir,'.jkk_write_probe.tmp')
  local f=io.open(probe,'wb')
  if not f then return nil,'Cannot create JKK database folder: '..dir end
  f:close();os.remove(probe)
  return true
end
function M.configure(private_dir)
  if type(private_dir)~='string' or private_dir=='' then return nil,'Missing private user_data directory' end
  root=join(private_dir,'databases')
  return ensure(root)
end
function M.root() return root end
function M.is_owned(db)
  local path=type(db)=='table' and db.path or db
  if not root or type(path)~='string' or not path:lower():match('%.reaperfilelist$') then return false end
  if path:find('%.%.[/\\]') or path:find('[/\\]%.%.$') then return false end
  local parent=path:match('^(.*)[/\\][^/\\]+$')
  return parent~=nil and norm(parent)==norm(root)
end
function M.require_owned(db)
  if M.is_owned(db) then return true end
  return nil,'Blocked: only JKK private databases can be edited or rescanned.'
end
local function enumerate(dir)
  local r=rawget(_G,'reaper')
  if type(r)~='table' or type(r.EnumerateFiles)~='function' then return {} end
  local out={}
  for i=0,99999 do
    local name=r.EnumerateFiles(dir,i)
    if not name then break end
    if name:lower():match('%.reaperfilelist$') and not name:find('[/\\]') then out[#out+1]=name end
  end
  table.sort(out,function(a,b)return a:lower()<b:lower() end)
  return out
end
-- SQLite engine (remaining work B): the catalog is the database list. The
-- engine registers a source; libraries that exist only in the catalog (no
-- .ReaperFileList copy on disk) are listed with catalog_only=true and a
-- virtual path in this folder (where an Export would write the file).
--   source.names()           -> { library name, ... } (ready libraries)
--   source.create(filename)  -> true | nil, err   (used when copies are off)
--   source.copies()          -> true when .ReaperFileList copies are kept
--   source.hidden            -> { [filename_lower] = true } (being deleted)
local catalog_source
function M.set_catalog_source(source) catalog_source=source end
function M.catalog_source() return catalog_source end
local function catalog_names()
  if not catalog_source then return {} end
  local ok,names=pcall(catalog_source.names)
  if not ok or type(names)~='table' then return {} end
  local out={}
  for _,name in ipairs(names) do
    if type(name)=='string' and name:lower():match('%.reaperfilelist$') and not name:find('[/\\]')
        and not (catalog_source.hidden and catalog_source.hidden[name:lower()]) then
      out[#out+1]=name
    end
  end
  return out
end
function M.note_imported(path)
  if not M.is_owned(path) or not exists(path) then return nil,'Not a published JKK database' end
  recently_imported[path]=true
  return true
end
function M.list()
  if not root then return nil,'JKK store not configured' end
  local out,seen={},{}
  local function add(name,catalog_only)
    if not name or seen[name:lower()] then return end
    local path=join(root,name)
    seen[name:lower()]=true
    out[#out+1]={path=path,filename=name,title=name:gsub('%.ReaperFileList$',''):gsub('%.reaperfilelist$',''),exists=true,is_registered=true,source='jkk_private',shortcut_indices={},titles={},
      catalog_only=catalog_only or nil}
  end
  local hidden=catalog_source and catalog_source.hidden or {}
  for _,name in ipairs(enumerate(root)) do
    if not hidden[name:lower()] then add(name) end
  end
  for _,name in ipairs(catalog_names()) do
    if not exists(join(root,name)) then add(name,true) end
  end
  -- Some native directory enumeration implementations do not reflect a newly
  -- published file on the very next UI frame.  Verified transfer targets
  -- must still appear in the Database Source combo without restarting.
  for path in pairs(recently_imported) do
    if M.is_owned(path) and exists(path) then add(path:match('[^/\\]+$'))
    else recently_imported[path]=nil end
  end
  table.sort(out,function(a,b)return a.filename:lower()<b.filename:lower() end)
  return out
end
function M.native()
  local d,err=Native.discover()
  if not d and tostring(err):find('reaper_explorer',1,true) then
    -- Fresh REAPER profile: Media Explorer may never have opened and its
    -- section may not exist. Discover files using an in-memory empty section.
    d,err=Native.discover({ini_text='[reaper_explorer]\n'})
  end
  if not d then return nil,err end
  local list={}
  for _,db in ipairs(d.databases or {}) do if db.exists then list[#list+1]=db end end
  return list,d
end
function M.discover()
  local databases,err=M.list()
  if not databases then return nil,err end
  local _,native=M.native()
  return {databases=databases,custom_columns=native and native.custom_columns or {},
    ini_path=native and native.ini_path or nil,media_db_dir=root,
    diagnostics=native and native.diagnostics or {},native=native}
end
function M.unique_name(name,dir)
  dir=dir or root
  local base=tostring(name or ''):gsub('%.ReaperFileList$',''):gsub('%.reaperfilelist$','')
  base=base:gsub('[/\\:*?"<>|%c]','_'):gsub('^%s+',''):gsub('%s+$','')
  if base=='' or base=='.' or base=='..' then base='Imported Database' end
  local taken={}
  for _,n in ipairs(enumerate(dir)) do taken[n:lower()]=true end
  if root and norm(dir)==norm(root) then
    for _,n in ipairs(catalog_names()) do taken[n:lower()]=true end
  end
  local i,candidate=1,base
  while taken[(candidate..'.ReaperFileList'):lower()] or exists(join(dir,candidate..'.ReaperFileList')) do
    i=i+1;candidate=base..' '..i
  end
  return candidate..'.ReaperFileList'
end
function M.setup_marker(private_dir) return join(private_dir,'jkk_db_setup_v1.txt') end
function M.setup_done(private_dir) return exists(M.setup_marker(private_dir)) end
function M.mark_setup(private_dir)
  local path=M.setup_marker(private_dir)
  local f,err=io.open(path,'wb');if not f then return nil,err end
  f:write('JKK Media Browser independent database setup complete\n');f:close()
  return true
end
function M.begin_copy(source,output,options)
  options=options or {}
  if not source or not output or norm(source)==norm(output) then return nil,'Invalid source/destination' end
  if options.direction=='import' then
    local own,why=M.require_owned(output)
    if not own then return nil,why end
    local natives=M.native()
    local native_ok=false
    for _,db in ipairs(natives or {}) do if norm(db.path)==norm(source) then native_ok=true;break end end
    if not native_ok then return nil,'Import source is not a discovered REAPER database' end
  elseif options.direction=='export' then
    local own,why=M.require_owned(source)
    if not own then return nil,why end
    if options.native_dir==nil or norm(output:match('^(.*)[/\\][^/\\]+$'))~=norm(options.native_dir)
       or exists(output) then return nil,'Choose a new file in the REAPER export folder' end
  else return nil,'Direction must be import or export' end
  if options.replace~=true and exists(output) then return nil,'Destination already exists; explicit replace is required' end
  local src,err=io.open(source,'rb')
  if not src then return nil,err end
  local bytes=src:seek('end') or 0;src:seek('set',0)
  local target=output..'.jkk_transfer.tmp'
  if exists(target) then src:close();return nil,'Stale transfer temporary file exists; inspect before retrying' end
  local tmp,why=io.open(target,'wb')
  if not tmp then src:close();return nil,why end
  return {source=source,dest=output,temp=target,src=src,dst=tmp,bytes=bytes,copied=0,
    replace=options.replace==true,direction=options.direction,stage='copy',done=false}
end
function M.abort(task)
  if not task or task.done then return end
  if task.src then task.src:close();task.src=nil end
  if task.dst then task.dst:close();task.dst=nil end
  if task.temp then os.remove(task.temp) end
  task.done=true;task.stage='cancelled'
end
local function fail(t,err) M.abort(t);t.error=tostring(err);t.stage='error';return true,t.error end
function M.tick(task)
  if not task or task.done then return true,task and task.error end
  if task.stage=='copy' then
    local chunk=task.src:read(131072)
    if chunk then
      local wrote,err=task.dst:write(chunk)
      if not wrote then return fail(task,err) end
      task.copied=task.copied+#chunk
    else
      task.src:close();task.src=nil
      local ok,err=task.dst:flush();task.dst:close();task.dst=nil
      if not ok then return fail(task,err) end
      if task.copied~=task.bytes then return fail(task,'Source changed size during transfer') end
      task.stage='verify'
    end
  elseif task.stage=='verify' then
    -- REAPER's own scanner might still be writing; caller explicitly accepts
    -- the uncertainty. At least reject truncated/incomplete copies.
    local f=io.open(task.source,'rb')
    local len=f and f:seek('end')
    if f then f:close() end
    if len~=task.bytes then return fail(task,'Source size changed during transfer') end
    local copied=io.open(task.temp,'rb');local count=copied and copied:seek('end')
    if copied then copied:close() end
    if count~=task.bytes then return fail(task,'Copy verification failed') end
    task.stage='publish'
  elseif task.stage=='publish' then
    if task.replace then
      local Backup=require('storage.backup_store')
      -- This branch is used ONLY for the private JKK import target.
      if task.direction~='import' then return fail(task,'Native overwrite forbidden') end
      local ok,err=Backup.publish_temp(task.dest,task.temp,5)
      if not ok then return fail(task,err) end
      os.remove(task.temp)
    else
      if exists(task.dest) then return fail(task,'Target appeared during transfer') end
      local ok,err=os.rename(task.temp,task.dest)
      if not ok then return fail(task,err) end
    end
    task.done=true;task.stage='complete'
  end
  return task.done,task.error
end
function M.create(name)
  local Editor=require('database.catalog.db_editor')
  -- SQLite engine without .ReaperFileList copies: the new database exists
  -- only in the catalog (no file is written).
  if catalog_source and catalog_source.create and not (catalog_source.copies and catalog_source.copies()) then
    local target,why=Editor.create_target(root,name)
    if not target then return nil,why end
    local filename=target:match('[^/\\]+$')
    for _,n in ipairs(catalog_names()) do
      if n:lower()==filename:lower() then return nil,'Database already exists' end
    end
    local ok,err=catalog_source.create(filename)
    if not ok then return nil,err end
    return target
  end
  return Editor.create(root,name)
end
return M
