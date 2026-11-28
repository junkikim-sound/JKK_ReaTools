-- @noindex
-- Safe, bounded backups for the two local Lua settings files.
-- Does not edit REAPER.ini, MediaDB, or any audio file.
local M = {}
M.RETAIN_COLUMNS = 5
M.RETAIN_LAYOUTS = 2

local sep = package.config:sub(1,1)
local function exists(path)
  local f=io.open(path,'rb')
  if f then f:close(); return true end
  return false
end
local function parts(path)
  local dir,name=tostring(path or ''):match('^(.*)[/\\]([^/\\]+)$')
  return dir and dir~='' and dir or '.',name or path
end
local function files_in(dir)
  local r=rawget(_G,'reaper')
  if type(r)~='table' or type(r.EnumerateFiles)~='function' then return nil end
  local found={}
  for i=0,9999 do
    local name=r.EnumerateFiles(dir,i)
    if not name then break end
    found[#found+1]=name
  end
  return found
end
-- Test actual write access. REAPER's directory creator or Windows mkdir
-- may return 0/nonzero for an already-existing folder, despite usability.
local function writable_directory(dir)
  for trial=1,3 do
    local name=dir..sep..string.format('.jkk_backup_probe_%d_%d.tmp',
      os.time(),trial)
    if not exists(name) then
      local f=io.open(name,'wb')
      if f then f:close();os.remove(name);return true end
    end
  end
  return false
end
local function ensure_directory(dir)
  if writable_directory(dir) then return true end
  local r=rawget(_G,'reaper')
  if type(r)=='table' and type(r.RecursiveCreateDirectory)=='function' then
    pcall(r.RecursiveCreateDirectory,dir,0)
    if writable_directory(dir) then return true end
  end
  local safe=dir:gsub('"','')
  local command=sep=='\\' and ('mkdir "'..safe..'" >NUL 2>&1')
    or ('mkdir -p "'..safe..'" >/dev/null 2>&1')
  os.execute(command)
  return writable_directory(dir)
end
local function unique_name(dir,name)
  local target=dir..sep..name
  local suffix=1
  while exists(target) do
    target=dir..sep..name..'.'..tostring(suffix)
    suffix=suffix+1
  end
  return target
end
local function matches(name,base)
  return name==base..'.bak' or name:sub(1,#base+5)==base..'.bak.'
end
local function migrate_legacy(dir,base,backup_dir)
  for _,name in ipairs(files_in(dir) or {}) do
    if matches(name,base) then
      local source=dir..sep..name
      os.rename(source,unique_name(backup_dir,name))
      -- If migration fails, the original remains intact in the project root.
    end
  end
end
local function prune(backup_dir,base,retain)
  local files={}
  for _,name in ipairs(files_in(backup_dir) or {}) do
    if matches(name,base) then files[#files+1]=name end
  end
  table.sort(files) -- oldest timestamp first; fixed .bak sorts before dated copies
  for i=1,math.max(0,#files-retain) do
    os.remove(backup_dir..sep..files[i])
  end
end
function M.write_atomic(path,content,retain)
  if type(content)~='string' then return nil,'Expected serialized settings text' end
  local dir,base=parts(path)
  local backup_dir=dir..sep..'backups'
  if not ensure_directory(backup_dir) then
    return nil,'Could not create backup directory: '..backup_dir
  end
  migrate_legacy(dir,base,backup_dir)
  -- A common case: loading an already-normalized settings file. No need to
  -- create a new backup for unchanged bytes on every application start.
  if exists(path) then
    local original=io.open(path,'rb')
    if original then
      local previous=original:read('*a');original:close()
      if previous==content then
        prune(backup_dir,base,retain or 5)
        return true,nil
      end
    end
  end
  local temp=path..'.tmp'
  local f,err=io.open(temp,'wb')
  if not f then return nil,'Could not create settings temporary file: '..tostring(err) end
  local written,write_err=f:write(content)
  if not written then
    f:close();os.remove(temp)
    return nil,'Could not write settings: '..tostring(write_err)
  end
  f:flush();f:close()
  local prior=exists(path)
  local backup
  if prior then
    backup=unique_name(backup_dir,base..'.bak.'..os.date('%Y%m%d_%H%M%S'))
    local moved,move_err=os.rename(path,backup)
    if not moved then
      os.remove(temp)
      return nil,'Could not back up previous settings: '..tostring(move_err)
    end
  end
  local replaced,replace_err=os.rename(temp,path)
  if not replaced then
    if backup then os.rename(backup,path) end
    os.remove(temp)
    return nil,'Could not replace settings: '..tostring(replace_err)
  end
  prune(backup_dir,base,retain or 5)
  return true,backup
end
-- Cooperative MediaDB writer. A long rescan may serialize hundreds of thousands
-- of FILE/DATA/USER lines: write a bounded number of them per defer frame.
-- The original database is left untouched until commit_stream succeeds.
function M.begin_stream(path,retain)
  local dir,base=parts(path)
  local backup_dir=dir..sep..'backups'
  if not ensure_directory(backup_dir) then
    return nil,'Could not create backup directory: '..backup_dir
  end
  local temp=path..'.jkk_rescan.tmp'
  if exists(temp) then
    return nil,'Unfinished database edit temporary file exists: '..temp..'. Inspect it before retrying.'
  end
  local f,err=io.open(temp,'wb')
  if not f then return nil,'Could not create rescan temporary file: '..tostring(err) end
  return {file=f,path=path,temp=temp,dir=dir,base=base,
    backup_dir=backup_dir,retain=retain or 5}
end
function M.append_stream(writer,chunk)
  if not writer or not writer.file then return nil,'Writer is not open' end
  local ok,err=writer.file:write(chunk)
  if not ok then return nil,'Could not write the temporary database file: '..tostring(err) end
  return true
end
function M.abort_stream(writer)
  if not writer then return end
  if writer.file then pcall(function() writer.file:close() end);writer.file=nil end
  -- If a cancellation/error arrives BETWEEN backup and publish, the old
  -- database is in commit_backup and the target path is briefly absent.
  -- Restore before removing the temporary candidate. Never delete backups.
  if writer.commit_backup and not exists(writer.path) then
    local restored,why=os.rename(writer.commit_backup,writer.path)
    if not restored then
      writer.restore_error='Cannot restore original JKK database; backup retained at '..writer.commit_backup..': '..tostring(why)
    end
  end
  if writer.temp then os.remove(writer.temp) end
  return writer.restore_error==nil,writer.restore_error
end
function M.commit_stream(writer)
  if not writer or not writer.file then return nil,'Writer is not open' end
  local flushed,flush_err=writer.file:flush()
  writer.file:close();writer.file=nil
  if not flushed then
    M.abort_stream(writer)
    return nil,'Could not flush the database file: '..tostring(flush_err)
  end
  -- Preserve write_atomic's existing five-backup retention policy.
  migrate_legacy(writer.dir,writer.base,writer.backup_dir)
  local backup
  if exists(writer.path) then
    backup=unique_name(writer.backup_dir,writer.base..'.bak.'..os.date('%Y%m%d_%H%M%S'))
    local moved,err=os.rename(writer.path,backup)
    if not moved then
      M.abort_stream(writer)
      return nil,'Could not back up the database file: '..tostring(err)
    end
  end
  local replaced,err=os.rename(writer.temp,writer.path)
  if not replaced then
    if backup then os.rename(backup,writer.path) end
    M.abort_stream(writer)
    return nil,'Could not replace the database file: '..tostring(err)
  end
  prune(writer.backup_dir,writer.base,writer.retain)
  return true,backup
end
-- Transactional publishing of an already-streamed private DB snapshot.
-- One substage per defer tick prevents backup scanning/flush/rename/pruning
-- from all executing inside a single long Lua callback.
function M.commit_stream_step(w)
  if not w then return nil,'Missing writer' end
  w.commit_phase=w.commit_phase or 'flush'
  if w.commit_phase=='flush' then
    if not w.file then return nil,'Writer already closed' end
    local ok,err=w.file:flush();w.file:close();w.file=nil
    if not ok then M.abort_stream(w);return nil,err end
    w.commit_phase='backup_prepare'
  elseif w.commit_phase=='backup_prepare' then
    migrate_legacy(w.dir,w.base,w.backup_dir)
    w.commit_phase='backup'
  elseif w.commit_phase=='backup' then
    if exists(w.path) then
      w.commit_backup=unique_name(w.backup_dir,w.base..'.bak.'..os.date('%Y%m%d_%H%M%S'))
      local ok,err=os.rename(w.path,w.commit_backup)
      if not ok then M.abort_stream(w);return nil,err end
    end
    w.commit_phase='publish'
  elseif w.commit_phase=='publish' then
    local ok,err=os.rename(w.temp,w.path)
    if not ok then
      if w.commit_backup then os.rename(w.commit_backup,w.path) end
      M.abort_stream(w)
      return nil,'Publish failed: '..tostring(err)
    end
    w.commit_phase='cleanup'
  elseif w.commit_phase=='cleanup' then
    prune(w.backup_dir,w.base,w.retain)
    w.commit_phase='done'
  end
  return w.commit_phase=='done',nil
end
-- Swap in a completed transfer file without loading the entire DB into RAM.
function M.publish_temp(path,temp,retain)
  if not exists(temp) then return nil,'Transfer temp missing' end
  local dir,base=parts(path)
  local backup_dir=dir..sep..'backups'
  if not ensure_directory(backup_dir) then return nil,'Cannot prepare backup directory' end
  local backup
  if exists(path) then
    backup=unique_name(backup_dir,base..'.bak.'..os.date('%Y%m%d_%H%M%S'))
    local ok,err=os.rename(path,backup)
    if not ok then return nil,err end
  end
  local ok,err=os.rename(temp,path)
  if not ok then
    if backup then os.rename(backup,path) end
    return nil,err
  end
  prune(backup_dir,base,retain or 5)
  return true,backup
end
return M
