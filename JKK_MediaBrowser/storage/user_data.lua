-- @noindex
-- v2.8.38: keep private settings outside the distributable Lua source tree.
-- Preserve existing settings on first run; never overwrite an existing destination.
local M={}
local sep=(package.config and package.config:sub(1,1)) or '/'
local function path(root,name) return tostring(root):gsub('[/\\]+$','')..sep..name end
local function exists(file)
  local f=io.open(file,'rb')
  if f then f:close();return true end
  return false
end
-- A folder already existing is not a creation error. On Windows both
-- RecursiveCreateDirectory and mkdir may report failure for an existing dir.
-- Verify real write access, rather than relying on their exit codes.
local function writable_dir(dir)
  for attempt=1,4 do
    local probe=path(dir,string.format('.jkk_probe_%d_%d_%d.tmp',
      os.time(),math.floor((os.clock()%1)*1000000),attempt))
    -- Lua 5.3 builds (including some REAPER hosts) do not accept 'x'.
    -- Generated probe names are checked before opening for write.
    local f=not exists(probe) and io.open(probe,'wb') or nil
    if f then
      f:close();os.remove(probe)
      return true
    end
  end
  return false
end
local function ensure_dir(dir)
  if writable_dir(dir) then return true end
  local r=rawget(_G,'reaper')
  if r and type(r.RecursiveCreateDirectory)=='function' then
    pcall(r.RecursiveCreateDirectory,dir,0)
    if writable_dir(dir) then return true end
  end
  local clean=dir:gsub('"','')
  local cmd=sep=='\\' and ('mkdir "'..clean..'" >NUL 2>&1')
    or ('mkdir -p "'..clean..'" >/dev/null 2>&1')
  os.execute(cmd)
  return writable_dir(dir)
end
local function migrate_file(old,new,backup_dir,notes)
  if exists(new) then
    if exists(old) then
      if not ensure_dir(backup_dir) then
        notes[#notes+1]='Could not prepare backup directory for legacy settings: '..old
        return new
      end
      local name=old:match('[^/\\]+$')
      local target=path(backup_dir,name..'.legacy')
      local i=1
      while exists(target) do target=path(backup_dir,name..'.legacy-'..i);i=i+1 end
      local moved,why=os.rename(old,target)
      if not moved then notes[#notes+1]='Legacy settings retained: '..old..' ('..tostring(why)..')' end
    end
    return new
  end
  if not exists(old) then return new end
  local moved,why=os.rename(old,new)
  if moved then return new end
  return nil,'Cannot move settings to user_data: '..tostring(why)..' ('..old..')'
end
-- Merge, don't rename the whole directory: user_data/backups may already
-- exist, and Windows cannot rename one directory onto another directory.
local function migrate_backups(old,new,notes)
  local r=rawget(_G,'reaper')
  if not r or type(r.EnumerateFiles)~='function' then return end
  local names={}
  for i=0,9999 do
    local name=r.EnumerateFiles(old,i)
    if not name then break end
    if type(name)=='string' then names[#names+1]=name end
  end
  if #names==0 then return end
  if not ensure_dir(new) then
    notes[#notes+1]='Cannot prepare private backup directory: '..new
    return
  end
  for _,name in ipairs(names) do
    local source=path(old,name)
    local target=path(new,name)
    if exists(target) then
      local n=1
      repeat target=path(new,name..'.legacy-'..n);n=n+1 until not exists(target)
    end
    local moved,why=os.rename(source,target)
    if not moved then notes[#notes+1]='Could not migrate backup '..source..': '..tostring(why) end
  end
  -- Removing an empty legacy directory is safe; keep it if anything remains.
  pcall(os.remove,old)
end
local function migrate_inline_backups(root,backup_dir,notes)
  local r=rawget(_G,'reaper')
  if not r or type(r.EnumerateFiles)~='function' then return end
  local found={}
  for i=0,9999 do
    local name=r.EnumerateFiles(root,i)
    if not name then break end
    if type(name)=='string' and (name:match('^columns_config%.lua%.bak')
        or name:match('^layout_presets%.lua%.bak')) then
      found[#found+1]=name
    end
  end
  if #found==0 then return end
  if not ensure_dir(backup_dir) then
    notes[#notes+1]='Could not relocate old root .bak files into '..backup_dir
    return
  end
  for _,name in ipairs(found) do
    local source=path(root,name)
    local dest=path(backup_dir,name)
    -- Never overwrite an existing backup with the same filename.
    if exists(dest) then
      local suffix=1
      repeat
        dest=path(backup_dir,name..'.legacy-'..suffix)
        suffix=suffix+1
      until not exists(dest)
    end
    local moved,why=os.rename(source,dest)
    if not moved then notes[#notes+1]='Legacy backup retained: '..source..' ('..tostring(why)..')' end
  end
end
function M.prepare(root)
  local dir=path(root,'user_data')
  local notes={}
  local private={dir=dir,columns=path(dir,'columns_config.lua'),layouts=path(dir,'layout_presets.lua'),warnings=notes}
  if not ensure_dir(dir) then
    private.error='Cannot prepare writable user_data directory: '..dir
    return private
  end
  local backups=path(dir,'backups')
  for _,key in ipairs({'columns','layouts'}) do
    local legacy=path(root,key=='columns' and 'columns_config.lua' or 'layout_presets.lua')
    local migrated,why=migrate_file(legacy,private[key],backups,notes)
    if not migrated then private.error=why;return private end
  end
  migrate_backups(path(root,'backups'),backups,notes)
  migrate_inline_backups(root,backups,notes)
  return private
end
return M
