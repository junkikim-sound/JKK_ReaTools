-- @noindex
-- Editable .ReaperFileList management. Preserves existing FILE/DATA/USER records.
-- Writes are atomic+backed up. Rescans are incremental (no GUI freeze).
local Discovery=require('database.catalog.db_discovery')
local BackupStore=require('storage.backup_store')
local MediaTypes=require('database.metadata.media_types')
local Metadata=require('database.metadata.metadata_reader')
local Codec=require('database.sqlite.filelist_codec')
local M={}
local Store=require('database.catalog.jkk_store')
local sep=package.config:sub(1,1)
local function normal(path)
  local s=tostring(path or ''):gsub('\\','/'):gsub('/+$',''):lower()
  if s=='' and tostring(path or ''):match('^[/\\]+$') then return '/' end
  return s
end
local function trim(s) return tostring(s or ''):match('^%s*(.-)%s*$') end
local function quote(s) return '"'..tostring(s):gsub('"','""')..'"' end
local function file_exists(path)
  local f=io.open(path,'rb');if not f then return false end;f:close();return true
end
local function read(path)
  local f,e=io.open(path,'rb');if not f then return nil,e end
  local text=f:read('*a');f:close();return text
end
local function dated(path)
  local name=path..'.jkk_backup_'..os.date('%Y%m%d_%H%M%S')
  local i=0;while file_exists(name..'.bak') do i=i+1;name=path..'.jkk_backup_'..os.date('%Y%m%d_%H%M%S')..'_'..i end
  return name..'.bak'
end
local function write(path,text)
  local safe,why=Store.require_owned(path);if not safe then return nil,why end
  -- Share the existing five-version, dedicated-backups-folder policy.
  -- Never accumulate a timestamped .bak beside every .ReaperFileList.
  return BackupStore.write_atomic(path,text,5)
end

M.write=write;M.read=read
local function lines(text)
  local result={};text=tostring(text or '')
  for line in (text..'\n'):gmatch('(.-)\n') do result[#result+1]=line:gsub('\r$','') end
  if result[#result]=='' then table.remove(result) end
  return result
end
local function serialized(xs) return table.concat(xs,'\r\n')..'\r\n' end
local function first_token(line)
  local token=line:match('^%s*FILE%s+"(.-)"') or line:match("^%s*FILE%s+'(.-)'") or line:match('^%s*FILE%s+(%S+)')
  return token and token:gsub('""','"') or nil
end
local function path_token(line)
  return line:match('^%s*PATH%s+"(.-)"') or line:match("^%s*PATH%s+'(.-)'") or line:match('^%s*PATH%s+(%S+)')
end
function M.parse(text)
  local result={roots={},records={},ordered={},prefix={}}
  local current=nil
  for _,line in ipairs(lines(text)) do
    local head=line:match('^%s*(%S+)')
    if head=='FILE' then
      local path=first_token(line)
      current={path=path,lines={line}}
      result.records[#result.records+1]=current
      result.ordered[#result.ordered+1]=current
    elseif head=='PATH' then
      current=nil
      local path=path_token(line)
      if path then result.roots[#result.roots+1]=path end
      result.ordered[#result.ordered+1]={path_line=line,root=path}
    elseif current and (head=='DATA' or head=='USER') then
      current.lines[#current.lines+1]=line
    else
      current=nil
      result.ordered[#result.ordered+1]={line=line}
    end
  end
  return result
end
local function as_text(parsed)
  local xs={}
  for _,v in ipairs(parsed.ordered) do
    if v.lines then for _,line in ipairs(v.lines) do xs[#xs+1]=line end
    elseif v.path_line then xs[#xs+1]=v.path_line
    elseif v.line then xs[#xs+1]=v.line end
  end
  return serialized(xs)
end
-- Validated path of a new database (no file written).
function M.create_target(media_dir,name)
  if not Store.root() or Store.root():gsub('\\','/')~=tostring(media_dir):gsub('\\','/') then return nil,'Blocked: database must be created in JKK private store' end
  name=trim(name)
  if name=='' or name:find('[/\\:*?"<>|%c]') or name:lower():find('%.reaperfilelist',1,true) then
    return nil,'Choose a plain database name (no path or extension)'
  end
  local path=media_dir..sep..name..'.ReaperFileList'
  if file_exists(path) then return nil,'Database already exists' end
  return path
end
function M.create(media_dir,name)
  local path,why=M.create_target(media_dir,name)
  if not path then return nil,why end
  local ok,err=write(path,'')
  return ok and path or nil,ok and nil or err
end
function M.rename(db,new_name)
  local safe,why=Store.require_owned(db);if not safe then return nil,why end
  local path=type(db)=='table' and db.path or db
  local folder=Discovery.dirname(path)
  local name=trim(new_name)
  local upper=name:upper()
  local reserved=upper=='CON' or upper=='PRN' or upper=='AUX' or upper=='NUL'
    or upper:match('^COM[1-9]$')~=nil or upper:match('^LPT[1-9]$')~=nil
  if name=='' or #name>160 or name=='.' or name=='..'
      or name:find('[/\\:*?"<>|%c]') or name:lower():find('.reaperfilelist',1,true)
      or name:match('[%.%s]$') or reserved then
    return nil,'Invalid database name (avoid reserved characters, trailing dots/spaces and device names)'
  end
  local target=folder..sep..name..'.ReaperFileList'
  if target==path then return path end
  if normal(target)==normal(path) then
    return nil,'To change only letter case, rename to a different name first.'
  end
  if file_exists(target) then return nil,'Target name already exists' end
  -- SQLite catalog-only database (no .ReaperFileList copy): only the name
  -- changes; the caller renames the catalog library.
  if type(db)=='table' and db.catalog_only and not file_exists(path) then return target end
  if not file_exists(path) then return nil,'Database file no longer exists' end
  local ok,err=os.rename(path,target);return ok and target or nil,err
end
function M.delete(db)
  local safe,why=Store.require_owned(db);if not safe then return nil,why end
  local path=type(db)=='table' and db.path or db
  if not path:lower():match('%.reaperfilelist$') then return nil,'Invalid database file' end
  if not file_exists(path) then return nil,'Database file missing' end
  -- Stage the file only until BrowserModel safely reloads; the caller
  -- permanently removes the pending file on successful commit.
  local pending=path..'.jkk_delete_pending'
  if file_exists(pending) then return nil,'An earlier pending deletion exists: '..pending end
  local ok,err=os.rename(path,pending)
  return ok and pending or nil,err
end
-- SQLite engine: when a catalog provider knows this database, the editor
-- reads PATH rows and record lines from the catalog and writes changes there
-- (the .ReaperFileList is then saved in the background). Without a provider
-- every function below works on the .ReaperFileList exactly as before.
local catalog_provider=nil
function M.set_catalog_provider(fn) catalog_provider=fn end
local function catalog_for(db)
  if not catalog_provider then return nil end
  local ok,p=pcall(catalog_provider,db)
  return ok and p or nil
end
M.catalog_for=catalog_for
function M.paths(db)
  local cat=catalog_for(db)
  if cat then return cat.paths() end
  local path=type(db)=='table' and db.path or db
  local f,err=io.open(path,'rb');if not f then return nil,err end
  -- The editor needs only PATH declarations. Never allocate/parse every FILE,
  -- DATA and USER record of a huge database merely to list its source roots.
  local roots={}
  for line in f:lines() do
    line=line:gsub('\r$',''):gsub('^\239\187\191','')
    if line:match('^%s*PATH%s+') then
      local root=path_token(line)
      if root then roots[#roots+1]=root end
    end
  end
  f:close()
  return roots
end

-- Cache-only mode: use existing FILE records. Do not touch PATH declarations,
-- add or remove files, or modify the original audio on disk.
function M.open_media_paths(db,folder_prefix)
  local cat=catalog_for(db)
  if cat then return cat.open_media_paths(folder_prefix) end
  local path=type(db)=='table' and db.path or db
  local file,err=io.open(path,'rb');if not file then return nil,err end
  return function()
    local line,why=file:read('l')
    if not line then return nil,why end
    local filepath=first_token((line:gsub('^\239\187\191','')))
    -- false is a skipped line; nil marks the end of the stream.
    return filepath and MediaTypes.is_media(filepath) and filepath or false
  end,function() file:close() end
end
function M.add_path(db,folder)
  local safe,why=Store.require_owned(db);if not safe then return nil,why end
  local path=type(db)=='table' and db.path or db
  folder=trim(folder)
  if not folder:match('^%a:[/\\]$') and folder~='/' then folder=folder:gsub('[/\\]+$','') end
  if folder=='' or not (folder:match('^%a:[/\\]') or folder:match('^/') or folder:match('^\\\\')) then
    return nil,'Enter an absolute folder path'
  end
  local data,err=read(path);if not data then return nil,err end
  local parsed=M.parse(data)
  for _,root in ipairs(parsed.roots) do if normal(root)==normal(folder) then return nil,'Path already registered' end end
  parsed.ordered[#parsed.ordered+1]={path_line='PATH '..quote(folder),root=folder}
  local ok,werr=write(path,as_text(parsed))
  return ok,werr
end
local function inside(path,root)
  local p,r=normal(path),normal(root)
  return p==r or p:sub(1,#r+1)==r..'/'
end
function M.remove_path(db,folder)
  local safe,why=Store.require_owned(db);if not safe then return nil,why end
  local path=type(db)=='table' and db.path or db
  local data,err=read(path);if not data then return nil,err end
  local parsed=M.parse(data);local removed_path=0
  for i=#parsed.ordered,1,-1 do
    local v=parsed.ordered[i]
    if v.root and normal(v.root)==normal(folder) then
      table.remove(parsed.ordered,i);removed_path=removed_path+1
    end
  end
  if removed_path==0 then return nil,'Path not found in database' end
  local ok,werr=write(path,as_text(parsed))
  if not ok then return nil,werr end
  return {removed_paths=removed_path,removed_files=0}
end
-- PATH changes have their own cooperative transaction: no directory scan,
-- metadata read, browser index reload, or audio modification is allowed here.
-- A separate temporary file and bounded backup are used even for one PATH.
function M.validate_folder(folder)
  folder=trim(folder)
  if not folder:match('^%a:[/\\]$') and folder~='/' then folder=folder:gsub('[/\\]+$','') end
  if folder=='' or not (folder:match('^%a:[/\\]') or folder:match('^/') or folder:match('^\\\\')) then
    return nil,'Enter an absolute folder path'
  end
  if folder:find('[%c"]') then return nil,'Invalid folder path' end
  return folder
end
function M.begin_path_batch(db,added,removed)
  local safe,why=Store.require_owned(db);if not safe then return nil,why end
  local path=type(db)=='table' and db.path or db
  local cat=catalog_for(db)
  if cat then
    -- Applied to the catalog in the first tick; same validation as below.
    return {path=path,catalog=cat,added=added,removed=removed,done=false,stage='catalog',
      lines=0,removed_paths=0,added_paths=0}
  end
  local changes={}
  for _,folder in ipairs(added) do changes[normal(folder)]='add' end
  for _,folder in ipairs(removed) do changes[normal(folder)]='remove' end
  local input,read_err=io.open(path,'rb')
  if not input then return nil,read_err end
  local source_bytes=input:seek('end') or 0;input:seek('set',0)
  local writer,write_err=BackupStore.begin_stream(path,5)
  if not writer then input:close();return nil,write_err end
  return {path=path,source=input,source_bytes=source_bytes,writer=writer,
    added=added,removed=removed,changes=changes,seen={},done=false,stage='copying',
    lines=0,removed_paths=0,added_paths=0,tick_budget_ms=6}
end
function M.begin_path_edit(db,operation,folder)
  local path,err=M.validate_folder(folder)
  if not path then return nil,err end
  if operation=='add' then return M.begin_path_batch(db,{path},{}) end
  if operation=='remove' then return M.begin_path_batch(db,{},{path}) end
  return nil,'Unsupported path edit'
end

function M.root_rename_target(folder,destination)
  local old,err=M.validate_folder(folder)
  if not old then return nil,err end
  local target,why=M.validate_folder(destination)
  if not target then return nil,why end
  old=old:gsub('\\','/')
  target=target:gsub('\\','/')
  for component in target:gmatch('[^/]+') do
    if component=='.' or component=='..' then return nil,'Enter the full destination path without relative segments' end
  end
  if target==old then return nil,'Choose a different folder path' end
  return target,old
end

local accessible_directory

function M.begin_root_rename(db,folder,destination)
  local target,old=M.root_rename_target(folder,destination)
  if not target then return nil,old end
  local api=rawget(_G,'reaper')
  local parent,expected=target:match('^(.*)/([^/]+)$')
  if parent and not target:match('^//[^/]+/[^/]+$')
      and api and type(api.EnumerateSubdirectories)=='function' then
    parent=parent..'/'
    api.EnumerateSubdirectories(parent,-1)
    local index=0
    while true do
      local child=api.EnumerateSubdirectories(parent,index)
      if child==expected then break end
      if not child or child=='' then return nil,'The destination folder was not found' end
      index=index+1
    end
  elseif api and not accessible_directory(target) then
    return nil,'The destination folder was not found'
  end
  local task,err=M.begin_path_batch(db,{},{})
  if not task then return nil,err end
  task.rename_root={old=old,new=target,files=0,registered=false}
  return task
end

local function rename_path_line(task,line,content)
  local rename=task.rename_root
  local kind=content:match('^%s*(%u+)%s+')
  if kind~='PATH' and kind~='FILE' then return line end
  local tokens,styles,starts=Codec.tokenize(content)
  if not tokens or not tokens[2] then error('Could not read a database path record') end
  local path=tokens[2]:gsub('\\','/')
  local normalized=kind=='PATH' and path:gsub('/+$','')..'/' or path
  local function key(value) return sep=='\\' and value:lower() or value end
  local from=key(rename.old:gsub('/+$','')..'/')
  local to=key(rename.new:gsub('/+$','')..'/')
  local current=key(normalized)
  local in_source=current:sub(1,#from)==from
  if from~=to and not in_source and current:sub(1,#to)==to then
    error('The destination folder already has paths in this database')
  end
  if not in_source then return line end
  if kind=='PATH' and current==from then rename.registered=true end
  if kind=='FILE' then rename.files=rename.files+1 end
  local replacement=kind=='PATH' and current==from and rename.new
    or rename.new:gsub('/+$','')..'/'..path:sub(#from+1)
  local style=styles[2]==0 and replacement:find('%s') and 1 or styles[2]
  local tail=starts[3] or (#content+1)
  local spacing=content:sub(starts[2],tail-1):match('%s*$')
  return line:sub(1,#line-#content)..content:sub(1,starts[2]-1)..Codec.token(replacement,style)
    ..spacing..content:sub(tail)
end

function M.cancel_path_edit(task)
  if not task or task.done then return true end
  if task.catalog then task.done=true;task.stage='cancelled';return true end
  if task.source then task.source:close();task.source=nil end
  local ok,err=BackupStore.abort_stream(task.writer)
  task.writer=nil;task.done=true;task.stage=ok and 'cancelled' or 'error'
  task.error=err
  return ok,err
end
function M.tick_path_edit(task,limit)
  if not task or task.done then return true,task and task.error end
  if task.catalog then
    local ok,err
    if task.rename_root then
      ok,err=task.catalog.rename_root(task.rename_root.old,task.rename_root.new)
      task.rename_root.files=ok
    else
      ok,err=task.catalog.apply_paths(task.added,task.removed)
    end
    task.done=true
    if ok then
      task.stage='done';task.added_paths=#task.added;task.removed_paths=#task.removed
    else
      task.stage='error';task.error=tostring(err)
    end
    return true,task.error
  end
  local now=(reaper and type(reaper.time_precise)=='function') and reaper.time_precise or os.clock
  local started=now()
  local ok,err=pcall(function()
    for _=1,math.max(1,tonumber(limit) or 8000) do
      if task.stage=='copying' then
        local line=task.source:read('*L')
        if line then
          task.lines=task.lines+1
          local content=task.lines==1 and line:gsub('^\239\187\191','') or line
          local old=content:match('^%s*PATH%s+') and path_token(content)
          local key=old and normal(old)
          if task.rename_root then
            local wrote,why=BackupStore.append_stream(task.writer,rename_path_line(task,line,content))
            if not wrote then error(why) end
          elseif task.changes[key]=='add' then error('Path already registered: '..old)
          elseif task.changes[key]=='remove' then
            task.seen[key]=true
            if line~=content then assert(BackupStore.append_stream(task.writer,'\239\187\191')) end
            task.removed_paths=task.removed_paths+1
          else
            local wrote,why=BackupStore.append_stream(task.writer,line)
            if not wrote then error(why) end
            task.needs_newline=line:sub(-1)~='\n'
          end
        else
          task.source:close();task.source=nil
          if task.rename_root and not task.rename_root.registered then error('Source folder is no longer registered') end
          for _,folder in ipairs(task.removed) do
            if not task.seen[normal(folder)] then error('Path no longer registered: '..folder) end
          end
          for _,folder in ipairs(task.added) do
            local wrote,why=BackupStore.append_stream(task.writer,
              (task.needs_newline and '\r\n' or '')..'PATH '..quote(folder)..'\r\n')
            if not wrote then error(why) end
            task.needs_newline=false
            task.added_paths=task.added_paths+1
          end
          task.stage='committing'
        end
      elseif task.stage=='committing' then
        if not task.writer.commit_phase then
          local f=io.open(task.path,'rb')
          if not f then error('Database disappeared before path edit commit') end
          local bytes=f:seek('end');f:close()
          if bytes~=task.source_bytes then
            error('Database changed during path edit; operation cancelled to protect newer edits')
          end
        end
        local done,why=BackupStore.commit_stream_step(task.writer)
        if why then error(why) end
        if done then task.writer=nil;task.stage='done';task.done=true end
      end
      if task.done or now()-started>=.006 then break end
    end
  end)
  if not ok then
    task.error=tostring(err);task.stage='error';task.done=true
    if task.source then task.source:close();task.source=nil end
    if task.writer then
      local restored,why=BackupStore.abort_stream(task.writer)
      if not restored then task.error=task.error..'; restore error: '..tostring(why) end
      task.writer=nil
    end
  end
  return task.done,task.error
end

-- Never treat a disconnected root as a collection of deleted files.  A
-- non-destructive preflight happens before any directory traversal or commit.
accessible_directory=function(folder)
  local api=rawget(_G,'reaper')
  if api and type(api.JS_File_Stat)=='function' then
    local worked,result=pcall(api.JS_File_Stat,folder)
    if worked and type(result)=='number' then return result==0 end
  end
  -- os.rename(path,path) is a read-only existence/access probe for folders.
  -- On macOS a /Volumes child is checked, not the always-present '/' root.
  local ok=os.rename(folder,folder)
  return ok==true
end
function M.unavailable_roots(db)
  local roots,err=M.paths(db)
  if not roots then return nil,err end
  local absent={}
  for _,root in ipairs(roots) do
    if not accessible_directory(root) then absent[#absent+1]=root end
  end
  return absent,roots
end

-- Cooperative, multi-stage MediaDB scan. Every costly O(N) phase yields to
-- REAPER's defer loop (not just directory enumeration). We keep the source
-- database unchanged until a completed temporary file can be atomically swapped.
local function clock()
  return reaper and type(reaper.time_precise)=='function' and reaper.time_precise or os.clock
end
local function exists(path)
  local f=io.open(path,'rb');if f then f:close();return true end
  return false
end
-- REAPER Media Explorer FILE records use raw byte sizes (NOT KiB).
-- JS_ReaScriptAPI, when installed, optionally supplies local file modification
-- time so same-size edits can be detected without opening the audio source.
-- This is an enhancement only: scanning also works without this extension.
local function file_stat(path,api)
  local f=io.open(path,'rb')
  if not f then return nil,nil end
  local bytes=f:seek('end')
  f:close()
  local mtime=nil
  if api and type(api.JS_File_Stat)=='function' then
    local called,rc,_,_,modified=pcall(api.JS_File_Stat,path)
    if called and tonumber(rc)==0 and type(modified)=='string' then
      local y,mo,d,h,mi,s=modified:match('^(%d%d%d%d)%.(%d%d)%.(%d%d)%s+(%d%d):(%d%d):(%d%d)$')
      if y then
        local ok,t=pcall(os.time,{year=tonumber(y),month=tonumber(mo),
          day=tonumber(d),hour=tonumber(h),min=tonumber(mi),sec=tonumber(s)})
        if ok and type(t)=='number' and t>0 then mtime=math.floor(t) end
      end
    end
  end
  return bytes,mtime
end
-- The first number after FILE path is size in bytes in native REAPER DBs.
-- Old JKK DBs mistakenly used round(bytes/1024). Recognize only an EXACT
-- rounded-KiB match, avoiding a false 'changed file' rescan on migration.
local function updated_file_record(line,bytes,mtime)
  local prefix,raw,suffix=line:match('^(%s*FILE%s+".-"%s+)(%d+)(.*)$')
  if not prefix then prefix,raw,suffix=line:match("^(%s*FILE%s+'.-'%s+)(%d+)(.*)$") end
  if not prefix then return line,false,false,false,false end
  local old=tonumber(raw)
  if not old or not bytes then return line,false,false,false,false end
  local legacy=old~=bytes and old==math.floor(bytes/1024+0.5)
  local size_changed=old~=bytes and not legacy
  local parts={}
  for token in suffix:gmatch('%S+') do parts[#parts+1]=token end
  local old_time=tonumber(parts[2])
  local time_changed=mtime and old_time and old_time>0 and math.abs(old_time-mtime)>=2 or false
  local normalized_time=false
  if legacy and #parts==2 then
    -- Legacy JKK: '<KiB> 0 0'. Native REAPER: '<bytes> 0 <mtime> 0'.
    parts[2]=tostring(mtime or 0)
    parts[3]='0'
    normalized_time=mtime~=nil
  elseif mtime and old_time==0 and #parts>=3 then
    -- Existing records with no time can gain a baseline for later rescans.
    parts[2]=tostring(mtime)
    normalized_time=true
  elseif mtime and time_changed and #parts>=3 then
    parts[2]=tostring(mtime)
  end
  local new_suffix=suffix
  if #parts>=3 and (legacy or normalized_time or time_changed) then
    new_suffix=' '..table.concat(parts,' ')
  end
  local new_line=prefix..tostring(bytes)..new_suffix
  return new_line,size_changed,time_changed,legacy,normalized_time
end
function M.refresh_existing_record(path,lines,api,plan)
  local info,err=Metadata.extract(path,api,plan,{existing_lines=lines})
  if not info then return nil,err or 'Could not read source metadata' end
  local bytes,mtime=file_stat(path,api)
  local first=updated_file_record(lines[1],bytes,mtime)
  local changed=first~=lines[1]
  lines[1]=first
  local entry={path=path,lines=lines}
  if Metadata.apply(entry,info,{authoritative=true}) or changed then return entry.lines end
  return false
end
local function fail(task,err)
  task.error=tostring(err or 'Unknown scan error')
  task.stage='error';task.done=true
  if task.source then task.source:close();task.source=nil end
  if task.source_close then pcall(task.source_close);task.source_close=nil;task.source_iter=nil end
  if task.writer then
    local restored,restore_error=BackupStore.abort_stream(task.writer)
    if not restored then task.error=task.error..'; '..tostring(restore_error) end
    task.writer=nil
  end
  return true,task.error
end
function M.cancel_rescan(task)
  if not task or task.done then return end
  if task.source then task.source:close();task.source=nil end
  if task.source_close then pcall(task.source_close);task.source_close=nil;task.source_iter=nil end
  local ok,why=true,nil
  if task.writer then ok,why=BackupStore.abort_stream(task.writer);task.writer=nil end
  task.done=true
  if not ok then task.error=tostring(why);task.stage='error' else task.stage='cancelled' end
  return ok,why
end
function M.begin_rescan(db,api,opts)
  local safe,why=Store.require_owned(db);if not safe then return nil,why end
  local path=type(db)=='table' and db.path or db
  api=api or reaper
  opts=opts or {}
  if not api or not api.EnumerateFiles or not api.EnumerateSubdirectories then
    return nil,'REAPER filesystem enumeration APIs unavailable'
  end
  local cat=catalog_for(db)
  local folder_only=opts.folder_only
  local unavailable,roots
  if folder_only then
    local why
    roots,why=M.paths(db)
    if not roots then return nil,why end
    unavailable={}
  else
    unavailable,roots=M.unavailable_roots(db)
    if not unavailable then return nil,roots end
  end
  -- Folder-scoped Rescan must never inspect or alter other PATH trees.
  -- Require an existing directory within a registered PATH, including a
  -- nested Folder Directory row, before starting any transaction.
  if folder_only then
    if type(folder_only)~='string' or folder_only=='' then
      return nil,'Select a valid folder for scoped Rescan'
    end
    local owned=false
    for _,root in ipairs(roots) do
      if inside(folder_only,root) then owned=true;break end
    end
    if not owned then return nil,'Folder is outside the selected database PATH roots' end
    if not accessible_directory(folder_only) then
      return nil,'Folder is unavailable; scoped Rescan cancelled without modifying the database'
    end
  end
  -- An explicit Rescan with zero registered PATHs clears all FILE blocks.
  -- The transactional writer/backup still handles this like any other scan.
  if #unavailable>0 and opts.missing_roots~='keep' and opts.missing_roots~='remove' then
    return nil,'Some source folders are inaccessible. Confirm whether to keep or remove their DB entries.'
  end
  local unavailable_keys={}
  for _,root in ipairs(unavailable) do unavailable_keys[normal(root)]=true end
  -- A newly registered PATH can be scanned without re-enumerating every
  -- older root. This is an explicit first-scan optimization: old FILE rows
  -- are preserved, and the next normal Missing & New still checks all roots.
  local added_roots,added_keys={},{}
  if not folder_only and opts.mode~='all' and type(opts.only_added_paths)=='table' then
    local registered={}
    for _,root in ipairs(roots) do registered[normal(root)]=root end
    for _,candidate in ipairs(opts.only_added_paths) do
      local key=normal(candidate)
      local root=registered[key]
      if not root then return nil,'New-source scan path is not registered: '..tostring(candidate) end
      if not added_keys[key] then
        added_roots[#added_roots+1]=root
        added_keys[key]=true
      end
    end
  end
  local f,err,length,source_iter,source_close
  if cat then
    -- Record lines come from the catalog; nothing is read from or written
    -- to the .ReaperFileList by this Rescan.
    local closer
    local prefix=folder_only and (normal(folder_only):gsub('/+$','')..'/') or nil
    local paths_only=opts.mode~='all'
    source_iter,closer=cat.lines(prefix,paths_only)
    if not source_iter then return nil,closer end
    source_close=closer
    length=math.max(1,cat.estimated_bytes(prefix,paths_only))
  else
    f,err=io.open(path,'rb')
    if not f then return nil,err end
    length=f:seek('end') or 0
    f:seek('set',0)
  end
  local mode=opts.mode=='all' and 'all' or 'changed'
  if #roots>0 and (type(opts.columns)~='table' or type(opts.columns.columns)~='table') then
    if f then f:close() end
    if source_close then source_close() end
    return nil,'Column Manager configuration was not loaded; metadata scan cancelled to prevent empty results'
  end
  local plan=Metadata.plan(opts.columns)
  if mode=='all' and #roots>0 and not Metadata.available(api) then
    if f then f:close() end
    if source_close then source_close() end
    return nil,'Rescan All requires REAPER media metadata APIs'
  end
  return {
    path=path,api=api,source=f,source_iter=source_iter,source_close=source_close,catalog=cat,no_write=cat~=nil,
    source_bytes=length,stage='reading',
    mode=mode,metadata_plan=plan,metadata_refreshed=0,metadata_errors=0,
    metadata_changed=0,metadata_values=0,metadata_listed=0,metadata_empty_files=0,
    metadata_origin_fixed=0,metadata_db_edits_preserved=0,
    metadata_sample=nil,metadata_unavailable=not Metadata.available(api),
    unavailable_roots=unavailable_keys,missing_roots=opts.missing_roots or 'keep',
    folder_only=folder_only,
    only_added_roots=(#added_roots>0) and added_roots or nil,
    added_root_keys=(#added_roots>0) and added_keys or nil,
    skipped_roots=#unavailable,removed_roots=0,

    parsed={roots={},records={},ordered={},prefix={}},
    read_lines=0,scanned=0,files=0,entries=0,
    queue={},queued={},index=1,found={},all_paths={},
    limit=200000,done=false,errors=0,added=0,removed=0,
    changed_paths={},new_paths={},tick_budget_ms=8,
    file_size_normalized=0,file_timestamps_added=0,file_changed_mtime=0,
  }
end
local function read_step(task)
  local line
  if task.source_iter then line=task.source_iter() else line=task.source:read('*l') end
  if not line then
    if task.source then task.source:close() end
    if task.source_close then task.source_close();task.source_close=nil end
    task.source=nil;task.source_iter=nil
    task.stage='roots';task.cursor=1
    task.read_current=nil
    return
  end
  task.read_lines=task.read_lines+1
  line=line:gsub('\r$','')
  local p=task.parsed
  local head=line:match('^%s*(%S+)')
  if head=='FILE' then
    local filepath=first_token(line)
    local current={path=filepath,lines={line}}
    p.records[#p.records+1]=current
    p.ordered[#p.ordered+1]=current
    task.read_current=current
  elseif head=='PATH' then
    task.read_current=nil
    local root=path_token(line)
    if root then p.roots[#p.roots+1]=root end
    p.ordered[#p.ordered+1]={path_line=line,root=root}
  elseif task.read_current and (head=='DATA' or head=='USER') then
    local cur=task.read_current
    cur.lines[#cur.lines+1]=line
  else
    task.read_current=nil
    p.ordered[#p.ordered+1]={line=line}
  end
  if task.source_iter then
    task.read_bytes=(task.read_bytes or 0)+#line+2
  elseif task.read_lines%64==0 then
    task.read_bytes=task.source:seek() or task.read_bytes
  end
end
local function roots_step(task)
  local roots=task.parsed.roots
  local root=roots[task.cursor]
  if not root then
    -- Queue exactly one scoped subtree, not every registered library root.
    if task.folder_only then
      task.queue={task.folder_only}
      task.queued={[normal(task.folder_only)]=true}
    end
    task.stage=#task.queue>0 and 'scanning' or 'verifying'
    task.cursor=1
    return
  end
  task.cursor=task.cursor+1
  local key=normal(root)
  task.root_keys=task.root_keys or {}
  task.root_keys[key]=true
  if task.unavailable_roots[key] or task.folder_only or
      (task.added_root_keys and not task.added_root_keys[key]) then return end
  if not task.queued[key] then
    task.queue[#task.queue+1]=root
    task.queued[key]=true
  end
end
local function scan_step(task)
  local folder=task.queue[task.index]
  if not folder then
    task.stage='verifying';task.cursor=1
    return
  end
  if (not task.scan_phase or (task.scan_phase=='files' and (task.offset or 0)==0))
      and not accessible_directory(folder) then
    return fail(task,'A scanned folder became inaccessible: '..tostring(folder)..'. Database unchanged.')
  end
  if task.scanned>=task.limit then return fail(task,'Folder scan safety limit reached; database unchanged') end
  task.scan_phase=task.scan_phase or 'files'
  task.offset=task.offset or 0
  local r=task.api
  local name
  if task.scan_phase=='files' then
    name=r.EnumerateFiles(folder,task.offset)
    if name and name~='' then
      if MediaTypes.is_media(name) then
        local filepath=folder..(folder:match('[/\\]$') and '' or sep)..name
        local key=normal(filepath)
        if not task.found[key] then
          task.found[key]=filepath;task.files=task.files+1
          task.all_paths[#task.all_paths+1]=filepath
        end
      end
      task.offset=task.offset+1
    else
      task.scan_phase='subdirectories';task.offset=0
    end
  else
    name=r.EnumerateSubdirectories(folder,task.offset)
    if name and name~='' then
      local full=folder..(folder:match('[/\\]$') and '' or sep)..name
      local key=normal(full)
      if not task.queued[key] then
        task.queue[#task.queue+1]=full;task.queued[key]=true
      end
      task.offset=task.offset+1
    else
      task.scanned=task.scanned+1;task.index=task.index+1
      task.scan_phase='files';task.offset=0
    end
  end
  task.entries=task.entries+1
  if task.entries>1000000 then return fail(task,'Scan safety limit reached; database unchanged') end
end
-- A drive or nested folder can disconnect AFTER the initial preflight.
-- Check every enumerated directory again before any missing-file deletion.
local function verify_step(task)
  local folder=task.queue[task.cursor]
  if not folder then task.stage='indexing';task.cursor=1;return end
  task.cursor=task.cursor+1
  if not accessible_directory(folder) then
    return fail(task,'Source disappeared during Rescan: '..tostring(folder)..'. Database unchanged.')
  end
end
local function index_step(task)
  local entry=task.parsed.records[task.cursor]
  if not entry then
    task.stage='cleaning';task.cursor=1;task.kept={}
    return
  end
  if entry.path then
    task.known=task.known or {}
    task.known[normal(entry.path)]=entry
  end
  task.cursor=task.cursor+1
end
-- A path belongs to a registered root when any of its directory ancestors
-- is in the root set. This avoids O(number_of_roots) comparisons for every
-- database record when a sound library has hundreds of registered folders.
local function within_registered_roots(path,roots)
  local p=normal(path)
  if roots[p] then return true end
  while true do
    local parent=p:match('^(.*)/[^/]+$')
    if not parent then return false end
    if roots[parent] then return true end
    p=parent
  end
end
local function clean_step(task)
  local entry=task.parsed.ordered[task.cursor]
  if not entry then
    task.parsed.ordered=task.kept;task.kept=nil
    task.stage='sorting';task.cursor=1
    task.sorter=nil
    return
  end
  task.cursor=task.cursor+1
  local remove=false
  -- With zero PATHs, explicit Rescan intentionally produces an empty media DB.
  -- Also remove orphan DATA/USER tokens left by malformed or older filelists;
  -- otherwise users cannot truly clear their database from the editor.
  if task.only_added_roots and entry.lines then
    -- In a first-scan of newly registered roots, existing FILE blocks are
    -- authoritative. Never remove old library files we did not enumerate.
    remove=false
  elseif task.folder_only and entry.lines and entry.path
      and not inside(entry.path,task.folder_only) then
    -- Unrelated library FILE records are strictly immutable in this job.
    remove=false
  elseif task.folder_only and entry.path_line then
    remove=false -- A folder-only scan must not delete/change PATH headers.
  elseif #(task.parsed.roots or {})==0 then
    local line=entry.line or ''
    remove=entry.lines~=nil or line:match('^%s*USER%s')~=nil
      or line:match('^%s*DATA%s')~=nil
  elseif entry.path_line and entry.root and task.missing_roots=='remove'
      and task.unavailable_roots[normal(entry.root)] then
    remove=true;task.removed_roots=task.removed_roots+1
  elseif entry.lines and entry.path then
    local in_unavailable=within_registered_roots(entry.path,task.unavailable_roots or {})
    if in_unavailable then
      remove=task.missing_roots=='remove'
    else
      local inside_root=within_registered_roots(entry.path,task.root_keys or {})
      remove=not inside_root or (not task.found[normal(entry.path)] and not exists(entry.path))
    end
  end
  if remove then
    if entry.lines and entry.path then
      task.removed=task.removed+1
      task.removed_entries=task.removed_entries or {}
      task.removed_entries[#task.removed_entries+1]=entry.path
    elseif entry.path_line then
      task.removed_root_paths=task.removed_root_paths or {}
      task.removed_root_paths[#task.removed_root_paths+1]=entry.root
    else
      task.removed_other_lines=true -- orphan DATA/USER/other lines (rare)
    end
  else task.kept[#task.kept+1]=entry end
end
-- Bottom-up merge sort: one comparison/output per scheduled work unit.
-- table.sort() on a 100k+ file collection would block an entire UI frame.
local function sort_step(task)
  local s=task.sorter
  if not s then
    local arr=task.all_paths
    if #arr<2 then task.stage='comparing';task.cursor=1;return end
    s={src=arr,dst={},width=1,pos=1,n=#arr}
    task.sorter=s
  end
  if not s.lo then
    if s.pos>s.n then
      s.src,s.dst=s.dst,s.src
      s.width=s.width*2;s.pos=1
      if s.width>=s.n then
        task.all_paths=s.src;task.sorter=nil
        task.stage='comparing';task.cursor=1
        return
      end
    end
    s.lo=s.pos;s.mid=math.min(s.n+1,s.pos+s.width)
    s.hi=math.min(s.n+1,s.pos+2*s.width)
    s.i=s.lo;s.j=s.mid;s.out=s.lo
  end
  local item
  if s.i<s.mid and (s.j>=s.hi or s.src[s.i]<=s.src[s.j]) then
    item=s.src[s.i];s.i=s.i+1
  else
    item=s.src[s.j];s.j=s.j+1
  end
  s.dst[s.out]=item;s.out=s.out+1
  if s.out>=s.hi then
    s.pos=s.hi;s.lo=nil
  end
end
local function compare_step(task)
  local filepath=task.all_paths[task.cursor]
  if not filepath then
    task.changed=task.added+#task.changed_paths
    task.stage=(task.added>0 or task.removed>0 or task.removed_roots>0
      or #task.changed_paths>0 or task.metadata_changed>0
      or task.file_size_normalized>0 or task.file_timestamps_added>0) and 'writing' or 'done'
    -- Catalog Rescan: the caller applies the recorded record changes.
    if task.no_write then task.stage='done' end
    task.cursor=1;task.write_subindex=1
    if task.stage=='done' then task.done=true end
    return
  end
  task.cursor=task.cursor+1
  local entry=task.known and task.known[normal(filepath)]
  local is_new=not entry
  local changed_size=false
  local changed_mtime=false
  -- Missing & New intentionally compares ONLY normalized paths/filenames.
  -- Do not stat, timestamp-check, or reopen metadata for existing FILE rows.
  -- Rescan All reads fresh metadata for every present source regardless of its
  -- size/date, and refreshes FILE bytes/time as before.
  local bytes,mtime
  if is_new or task.mode=='all' then bytes,mtime=file_stat(filepath,task.api) end
  if is_new then
    entry={lines={string.format('FILE %s %d 0 %d 0',
      quote(filepath),bytes or 0,mtime or 0)},path=filepath}
    task.parsed.ordered[#task.parsed.ordered+1]=entry
    task.new_entries=task.new_entries or {}
    task.new_entries[#task.new_entries+1]=entry
    task.new_paths[#task.new_paths+1]=filepath
    task.added=task.added+1
  elseif task.mode=='all' and entry.lines and entry.lines[1] and bytes then
    local previous=entry.lines[1]
    local rewritten,by_size,by_time,was_legacy,new_time=
      updated_file_record(previous,bytes,mtime)
    if was_legacy then task.file_size_normalized=task.file_size_normalized+1 end
    if new_time then task.file_timestamps_added=task.file_timestamps_added+1 end
    if by_time then task.file_changed_mtime=task.file_changed_mtime+1 end
    if rewritten~=previous then
      entry.lines[1]=rewritten
      task.changed_entries=task.changed_entries or {}
      task.changed_entries[entry]=true
    end
    changed_size=by_size
    changed_mtime=by_time
    if changed_size or changed_mtime then
      task.changed_paths[#task.changed_paths+1]=filepath
    end
  end
  if is_new or task.mode=='all' then
    if not task.metadata_unavailable then
      local info,why=Metadata.extract(filepath,task.api,task.metadata_plan,
        task.mode=='all' and {existing_lines=entry.lines} or nil)
      if info then
        task.metadata_refreshed=task.metadata_refreshed+1
        task.metadata_values=task.metadata_values+(info.matched_keys or 0)
        task.metadata_listed=task.metadata_listed+(info.listed_keys or 0)
        if (info.matched_keys or 0)==0 then
          task.metadata_empty_files=task.metadata_empty_files+1
          if not task.metadata_sample and #(info.enumeration_sample or {})>0 then
            task.metadata_sample=table.concat(info.enumeration_sample, ', ')
          end
        end
        if Metadata.apply(entry,info,{authoritative=task.mode=='all'}) then
          task.metadata_changed=task.metadata_changed+1
          if not is_new then
            task.changed_entries=task.changed_entries or {}
            task.changed_entries[entry]=true
          end
        end
        task.metadata_origin_fixed=task.metadata_origin_fixed+(info.flags_from_media or 0)
      else
        task.metadata_errors=task.metadata_errors+1
        task.last_metadata_error=why
      end
    else
      task.metadata_errors=task.metadata_errors+1
      task.last_metadata_error='REAPER metadata APIs are unavailable'
    end
  end
end
local function writing_step(task)
  if not task.writer then
    -- A PATH mutation from another script while scanning must not be lost.
    local f=io.open(task.path,'rb')
    if not f then return fail(task,'The JKK database file is missing') end
    local bytes=f:seek('end');f:close()
    if bytes~=task.source_bytes then
      return fail(task,'The JKK database file changed during the scan. Run Rescan again.')
    end
    local writer,err=BackupStore.begin_stream(task.path,5)
    if not writer then return fail(task,err) end
    task.writer=writer
  end
  local entry=task.parsed.ordered[task.cursor]
  if not entry then task.stage='committing';return end
  local line
  if entry.lines then
    line=entry.lines[task.write_subindex]
    if not line then
      task.cursor=task.cursor+1;task.write_subindex=1;return
    end
    task.write_subindex=task.write_subindex+1
  else
    line=entry.path_line or entry.line
    task.cursor=task.cursor+1
  end
  if line then
    local ok,err=BackupStore.append_stream(task.writer,line..'\r\n')
    if not ok then return fail(task,err) end
    task.written_lines=(task.written_lines or 0)+1
  end
end
local function step(task)
  local stage=task.stage
  if stage=='reading' then read_step(task)
  elseif stage=='roots' then roots_step(task)
  elseif stage=='scanning' then scan_step(task)
  elseif stage=='verifying' then verify_step(task)
  elseif stage=='indexing' then index_step(task)
  elseif stage=='cleaning' then clean_step(task)
  elseif stage=='sorting' then sort_step(task)
  elseif stage=='comparing' then compare_step(task)
  elseif stage=='writing' then writing_step(task)
  elseif stage=='committing' then
    -- Check only ONCE before the first commit step. Later steps temporarily
    -- move the old DB into the backup directory; rechecking that transient
    -- absence would falsely fail, orphaning a newly copied file.
    if not task.writer.commit_phase then
      local f=io.open(task.path,'rb')
      if not f then return fail(task,'JKK database disappeared before commit') end
      local bytes=f:seek('end');f:close()
      if bytes~=task.source_bytes then
        return fail(task,'JKK database changed during scan. Re-run Rescan to avoid overwriting edits.')
      end
    end
    local done,err=BackupStore.commit_stream_step(task.writer)
    if err then return fail(task,err) end
    if done then task.writer=nil;task.done=true;task.stage='done' end
  end
end
function M.tick(task,limit)
  if not task or task.done then return true,task and task.error end
  -- Keep a strict millisecond guard, but don't yield after just 180 trivial
  -- FILE/USER comparison steps. That old per-frame cap caused 548 defer
  -- cycles for a 0.3-second Missing & New job (17 seconds wall time).
  local budget=math.max(1,math.min(4096,math.floor(tonumber(limit) or 2048)))
  local now=clock();local started=now()
  local seconds=(task.tick_budget_ms or 6)/1000
  local ok,err=pcall(function()
    for _=1,budget do
      if task.done then break end
      step(task)
      if now()-started>=seconds then break end
    end
  end)
  if not ok then return fail(task,err) end
  return task.done,task.error
end
-- Stage-weighted estimate for the shared top progress strip. Directory totals
-- grow during recursion, so this is an estimate, not a count-based ETA.
-- Clamp against previous frames to avoid a bar jumping backward when a scan
-- discovers more subdirectories.
function M.progress(task)
  if not task then return 0 end
  local stage=task.stage
  if task.done and stage~='error' and stage~='cancelled' then return 1 end
  local function ratio(done,total)
    return math.max(0,math.min(1,(tonumber(done) or 0)/math.max(1,tonumber(total) or 1)))
  end
  local p=task.parsed or {}
  local value=0
  if stage=='reading' then value=.12*ratio(task.read_bytes,task.source_bytes)
  elseif stage=='roots' then value=.12+.04*ratio(task.cursor-1,#(p.roots or {}))
  elseif stage=='scanning' then
    -- Queue contains every discovered folder, not merely the remaining ones.
    value=.16+.50*ratio(task.scanned,#(task.queue or {})+1)
  elseif stage=='verifying' then value=.66+.02*ratio(task.cursor-1,#(task.queue or {}))
  elseif stage=='indexing' then value=.68+.06*ratio(task.cursor-1,#(p.records or {}))
  elseif stage=='cleaning' then value=.74+.08*ratio(task.cursor-1,#(p.ordered or {}))
  elseif stage=='sorting' then
    local width=task.sorter and task.sorter.width or 1
    local count=math.max(2,#(task.all_paths or {}))
    value=.82+.04*math.min(1,math.log(width+1)/math.log(count))
  elseif stage=='comparing' then value=.86+.08*ratio(task.cursor-1,#(task.all_paths or {}))
  elseif stage=='writing' then value=.94+.04*ratio(task.cursor-1,#(p.ordered or {}))
  elseif stage=='committing' then value=.985
  elseif stage=='done' then value=1 end
  value=math.min(.995,math.max(0,value))
  task._progress_last=math.max(task._progress_last or 0,value)
  return task._progress_last
end
function M.status(task)
  if not task then return 'Ready' end
  local stage=task.stage
  local p=task.parsed or {}
  if stage=='reading' then
    local percent=task.source_bytes>0 and math.floor(100*(task.read_bytes or 0)/task.source_bytes) or 0
    return string.format('Reading JKK database %d%%  (%d lines)',math.min(100,percent),task.read_lines or 0)
  elseif stage=='roots' then return 'Preparing source folders...'
  elseif stage=='scanning' then
    return string.format((task.only_added_roots and 'Scanning newly added folders: %d done / %d queued  |  %d media files' or 'Scanning folders: %d done / %d queued  |  %d media files'),
      task.scanned or 0,#(task.queue or {}),task.files or 0)
  elseif stage=='verifying' then
    return string.format('Verifying source folders: %d / %d',
      task.cursor-1,#(task.queue or {}))
  elseif stage=='indexing' then
    return string.format('Indexing records: %d / %d',
      task.cursor-1,#(p.records or {}))
  elseif stage=='cleaning' then
    return string.format('Checking missing files: %d / %d',
      task.cursor-1,#(p.ordered or {}))
  elseif stage=='sorting' then
    return string.format('Organizing results: %d media files  (merge width %d)',
      task.files or 0,task.sorter and task.sorter.width or 1)
  elseif stage=='comparing' then
    local label=task.mode=='all' and 'Reading source metadata' or 'Comparing paths (metadata for new files only)'
    return string.format(label..': %d / %d  |  %d new, %d metadata read',
      task.cursor-1,#(task.all_paths or {}),task.added or 0,task.metadata_refreshed or 0)
  elseif stage=='writing' then
    return string.format('Saving JKK database: %d / %d records',
      task.cursor-1,#(p.ordered or {}))
  elseif stage=='committing' then
    local dots=string.rep('.',1+(math.floor(clock()()*2.5)%3))
    return 'Committing '..dots..'  ('..tostring(task.writer and task.writer.commit_phase or 'prepare')..')'
  elseif stage=='error' then return 'Scan failed'
  elseif stage=='cancelled' then return 'Scan cancelled' end
  return 'Rescan complete'
end

-- Carefully update only matching shortcut values when a database is renamed
-- or archived. Existing unrelated INI keys and order remain unchanged.
function M.update_ini_references(ini_path,old_filename,new_filename,new_title)
  if not ini_path or not file_exists(ini_path) then return false,'INI not found' end
  local raw=assert(read(ini_path))
  local ls=lines(raw);local active=false;local changed=false;local matched_indices={}
  for i,line in ipairs(ls) do
    local section=line:match('^%s*%[([^%]]+)%]')
    if section then active=section:lower()=='reaper_explorer' end
    if active then
      local key,value=line:match('^%s*(Shortcut%d+)%s*=%s*(.-)%s*$')
      if key and (normal(value)==normal(old_filename) or normal(value):match('/([^/]+)$')==normal(old_filename)) then
        ls[i]=key..'='..tostring(new_filename or '')
        matched_indices[key:match('%d+')]=true;changed=true
      end
    end
  end
  if new_title and changed then
    active=false
    for i,line in ipairs(ls) do
      local section=line:match('^%s*%[([^%]]+)%]')
      if section then active=section:lower()=='reaper_explorer' end
      if active then
        local key=line:match('^%s*(ShortcutT%d+)%s*=')
        if key and matched_indices[key:match('%d+')] then ls[i]=key..'='..new_title end
      end
    end
  end
  if not changed then return true end
  return write(ini_path,serialized(ls))
end

function M.register_database(ini_path,filename,title)
  local raw,err=read(ini_path);if not raw then return nil,err end
  local ls=lines(raw);local found=false;local active=false;local maxid=-1;local section_end=#ls+1;local section_start
  for i,line in ipairs(ls) do
    local sec=line:match('^%s*%[([^%]]+)%]')
    if sec then
      if active then section_end=i;break end
      if sec:lower()=='reaper_explorer' then active=true;section_start=i end
    elseif active then
      local n,v=line:match('^%s*Shortcut(%d+)%s*=%s*(.-)%s*$')
      if n then maxid=math.max(maxid,tonumber(n));if normal(v)==normal(filename) then found=true end end
      local t=line:match('^%s*ShortcutT(%d+)%s*=')
      if t then maxid=math.max(maxid,tonumber(t)) end
    end
  end
  if found then return true end
  if not section_start then return nil,'Missing [reaper_explorer] INI section' end
  local id=maxid+1
  table.insert(ls,section_end,'Shortcut'..id..'='..filename)
  table.insert(ls,section_end+1,'ShortcutT'..id..'='..title)
  -- Do not rewrite unrelated NbShortcuts: indices may be sparse and include folders.
  return write(ini_path,serialized(ls))
end
function M.remove_ini_database(ini_path,filename)
  local raw,err=read(ini_path);if not raw then return nil,err end
  local ls=lines(raw);local active=false;local indices={}
  for _,line in ipairs(ls) do
    local sec=line:match('^%s*%[([^%]]+)%]')
    if sec then active=sec:lower()=='reaper_explorer' end
    if active then
      local i,v=line:match('^%s*Shortcut(%d+)%s*=%s*(.-)%s*$')
      if i and normal(v)==normal(filename) then indices[i]=true end
    end
  end
  if not next(indices) then return true end
  active=false
  for i=#ls,1,-1 do
    local line=ls[i];local sec=line:match('^%s*%[([^%]]+)%]')
    -- Determine section by scanning above the line rather than relying on reverse state.
    local owner=''
    for j=i,1,-1 do local s=ls[j]:match('^%s*%[([^%]]+)%]');if s then owner=s:lower();break end end
    if owner=='reaper_explorer' then
      local n=line:match('^%s*Shortcut(%d+)%s*=') or line:match('^%s*ShortcutT(%d+)%s*=')
      if n and indices[n] then table.remove(ls,i) end
    end
  end
  return write(ini_path,serialized(ls))
end
-- REAPER.ini mutations are permitted only via explicit native_integration actions.
-- DB editor never writes the native REAPER ini, regardless of caller.
local function no_native_write() return nil,'REAPER integration must use the explicit Integration UI' end
M.register_database=no_native_write
M.remove_ini_database=no_native_write
M.update_ini_references=no_native_write
M.SAFETY_MODE=false
return M
