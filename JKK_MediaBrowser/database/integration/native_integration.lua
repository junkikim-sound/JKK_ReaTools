-- @noindex
-- Explicit user-initiated REAPER Media Explorer INI integration.
-- NEVER invoke from startup, DB editor, or scan code. The active REAPER may
-- overwrite external INI changes later; UI must not claim guaranteed persistence.
local Native=require('database.catalog.db_discovery')
local ColumnWriter=require('database.integration.reaper_ini_writer')
local JkkPaths=require('storage.paths')
local M={}
local function discover_native()
  local native,err=Native.discover()
  if not native and tostring(err):find('reaper_explorer',1,true) then
    native,err=Native.discover({ini_text='[reaper_explorer]\n'})
  end
  return native,err
end
local function read(path)
  local f,err=io.open(path,'rb');if not f then return nil,err end
  local s=f:read('*a');f:close();return s
end
local function write(path,content)
  local f,err=io.open(path,'wb');if not f then return nil,err end
  local ok,why=f:write(content)
  if ok then ok,why=f:flush() end
  f:close();if not ok then return nil,why end
  return true
end
local function exists(p) local f=io.open(p,'rb');if f then f:close();return true end;return false end
local function transactional_ini(path,old,new)
  if new==old then return {changed=false} end
  local now,err=read(path);if not now then return nil,err end
  if now~=old then return nil,'REAPER INI changed while preparing update; retry' end
  -- Store recovery copies under JKK/user_data; never litter REAPER's root.
  local backup,backup_err=JkkPaths.unique('reaper_ini','REAPER.ini.jkk_integration_'..os.date('%Y%m%d_%H%M%S')..'.bak')
  if not backup then return nil,'Cannot prepare INI backup: '..tostring(backup_err) end
  local ok,why=write(backup,old)
  if not ok then return nil,'Cannot back up INI: '..tostring(why) end
  local temp=path..'.jkk_integration.tmp'
  if exists(temp) then return nil,'Previous INI integration temporary file remains; inspect it before proceeding' end
  ok,why=write(temp,new)
  if not ok then os.remove(temp);return nil,why end
  local swap=path..'.jkk_integration.swap'
  if exists(swap) then os.remove(temp);return nil,'Previous INI swap file remains; inspect before proceeding' end
  local current=read(path)
  if current~=old then os.remove(temp);return nil,'INI changed during write, no changes applied' end
  ok,why=os.rename(path,swap)
  if not ok then os.remove(temp);return nil,'INI swap failed: '..tostring(why) end
  ok,why=os.rename(temp,path)
  if not ok then
    local restored=os.rename(swap,path)
    return nil,'INI publish failed: '..tostring(why)..(restored and ' (original restored)' or ' (restore failed; recover from '..backup..')')
  end
  local confirmed=read(path)
  if confirmed~=new then return nil,'INI write verification failed; backup: '..backup end
  os.remove(swap)
  JkkPaths.prune_ini_backups(5)
  return {changed=true,backup=backup,warning='Saved to INI; live REAPER refresh and shutdown persistence require testing.'}
end
function M.column_status()
  local native,err=discover_native()
  if not native then return nil,err end
  local by_key={}
  for _,col in ipairs(native.custom_columns or {}) do
    if col.key then by_key[col.key:lower()]=col end
  end
  return by_key,native
end
function M.register_columns(selected,register_native)
  if register_native~=true then return {added=0,skipped='REAPER integration unchecked'} end
  local native,err=discover_native()
  if not native then return nil,err end
  if not native.ini_path then return nil,'Open the REAPER file browser once to initialize its settings' end
  local old,why=read(native.ini_path);if not old then return nil,why end
  local updated,added=old,0
  if not old:lower():find('%[reaper_explorer%]') then
    updated=old..(old:sub(-1)=='\n' and '' or '\r\n')..'[reaper_explorer]\r\n'
  end
  for _,tag in ipairs(selected or {}) do
    local s,info=ColumnWriter.build_updated_text(updated,tag.key,tag.label,tag.flags or 1)
    if not s then return nil,info end
    if info.added then added=added+1 end
    updated=s
  end
  if added==0 then return {added=0,unchanged=true} end
  local result,e=transactional_ini(native.ini_path,old,updated)
  if not result then return nil,e end
  result.added=added
  return result
end
-- Apply independent REAPER checkbox changes in a single verified INI
-- transaction. JKK Column Manager is managed by the caller, not here.
function M.set_columns(to_add,to_remove)
  to_add=to_add or {};to_remove=to_remove or {}
  if #to_add==0 and #to_remove==0 then return {added=0,removed=0} end
  local native,err=discover_native()
  if not native then return nil,err end
  if not native.ini_path then return nil,'Cannot locate REAPER.ini' end
  local old,why=read(native.ini_path)
  if not old then return nil,why end
  local updated,added,removed=old,0,0
  for _,tag in ipairs(to_remove) do
    local next_text,info=ColumnWriter.build_removed_text(updated,tag.key)
    if not next_text then return nil,info end
    if info.removed then removed=removed+1 end
    updated=next_text
  end
  if #to_add>0 and not updated:lower():find('%[reaper_explorer%]') then
    updated=updated..(updated:sub(-1)=='\n' and '' or '\r\n')..'[reaper_explorer]\r\n'
  end
  for _,tag in ipairs(to_add) do
    local next_text,info=ColumnWriter.build_updated_text(updated,tag.key,tag.label,tag.flags or 1)
    if not next_text then return nil,info end
    if info.added then added=added+1 end
    updated=next_text
  end
  if updated~=old then
    local result,why=transactional_ini(native.ini_path,old,updated)
    if not result then return nil,why end
  end
  return {added=added,removed=removed}
end

function M.register_export(filename,title)
  if type(filename)~='string' or filename:find('[/\\]') or not filename:lower():match('%.reaperfilelist$') then
    return nil,'Invalid REAPER database filename'
  end
  local native,err=discover_native();if not native then return nil,err end
  -- Read the latest INI, do not reuse the copy from discovery.
  if not native.ini_path then return nil,'Open the REAPER file browser once to initialize its settings' end
  local old,why=read(native.ini_path);if not old then return nil,why end
  local sections,e=Native.parse_ini(old);if not sections then return nil,e end
  local explorer=sections.reaper_explorer or {}
  local maxid=-1
  for k,v in pairs(explorer) do
    local id=k:match('^Shortcut(%d+)$') or k:match('^ShortcutT(%d+)$')
    if id then maxid=math.max(maxid,tonumber(id)) end
    if k:match('^Shortcut%d+$') and tostring(v):lower()==filename:lower() then
      return {changed=false,registered=true}
    end
  end
  local eol=old:find('\r\n',1,true) and '\r\n' or '\n'
  local id=maxid+1
  local insert='Shortcut'..id..'='..filename..eol..'ShortcutT'..id..'='..tostring(title or filename):gsub('[\r\n]',' ')..eol
  local section_start=old:find('%[reaper_explorer%]')
  if not section_start then
    local text=old..(old:sub(-1)=='\n' and '' or eol)..'[reaper_explorer]'..eol
    local result,reg_err=transactional_ini(native.ini_path,old,text..insert)
    if result then result.registered=true end
    return result,reg_err
  end
  local next_section=old:find(eol..'%[',section_start+1)
  local updated
  if next_section then
    updated=old:sub(1,next_section)..insert..old:sub(next_section+1)
  else
    updated=old..(old:sub(-1)=='\n' and '' or eol)..insert
  end
  local result,reg_err=transactional_ini(native.ini_path,old,updated)
  if result then result.registered=true end
  return result,reg_err
end
return M
