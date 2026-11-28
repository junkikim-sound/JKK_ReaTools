-- @noindex
-- JKK-generated diagnostic TXT output in JKK_MediaBrowser/user_data/reports.
-- Explicit deletion only. Never traverse directories or touch database files.
local Paths=require('storage.paths')
local M={}
local PREFIXES={
  'JKK_Cache_Registry_Report_',
  'JKK_Cache_Manager_',
  'JKK_Manual_Cache_Cleanup_',
  'JKK_DB_Performance_',
  'JKK_DATA_Inspector_',
  'JKK_Metadata_Inspector_',
  'JKK_MediaBrowser_Selection_Profile_',
  'JKK_Source_Metadata_Trace_',
}
local function valid(name)
  if type(name)~='string' or name:find('[/\\]') or name:find('%.%.') then return false end
  if name=='JKK_MediaBrowser_Selection_Profile.txt' then return true end
  if not name:match('^JKK_[%w_]+_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d%.txt$') then return false end
  for _,prefix in ipairs(PREFIXES) do
    if name:sub(1,#prefix)==prefix then return true end
  end
  return false
end
M.valid_name=valid
local function join(a,b) return a:gsub('[/\\]+$','')..'/'..b end
local function size(path)
  local f=io.open(path,'rb');if not f then return nil end
  local n=f:seek('end');f:close();return n
end
function M.output_path(prefix)
  if type(prefix)~='string' then return nil,'Invalid report prefix' end
  local allowed=false
  for _,name in ipairs(PREFIXES) do if name==prefix then allowed=true;break end end
  if not allowed then return nil,'Unrecognized diagnostic report prefix' end
  return Paths.file('reports',prefix..os.date('%Y%m%d_%H%M%S')..'.txt',true)
end
local function resource()
  local r=rawget(_G,'reaper')
  local path=r and type(r.GetResourcePath)=='function' and r.GetResourcePath()
  if type(path)~='string' or path=='' then return nil end
  return path
end
function M.inventory()
  local dir,direrr=Paths.directory('reports',true)
  if not dir then return nil,tostring(direrr) end
  -- Move only older JKK diagnostic TXT names. No general REAPER files touched.
  -- Failed moves remain in REAPER root, never deleted or silently overwritten.
  local old=resource()
  local r=reaper
  if old and old~=dir and type(r.EnumerateFiles)=='function' then
    local names={}
    for i=0,99999 do
      local name=r.EnumerateFiles(old,i)
      if not name then break end
      if valid(name) then names[#names+1]=name end
    end
    -- Enumeration may invalidate its own indices after a successful move.
    for _,name in ipairs(names) do
      if not size(join(dir,name)) then
        pcall(os.rename,join(old,name),join(dir,name))
      end
    end
  end
  local r=reaper
  if type(r.EnumerateFiles)~='function' then
    return nil,'REAPER의 EnumerateFiles API를 사용할 수 없습니다.'
  end
  local files={};local total=0
  for i=0,99999 do
    local name=r.EnumerateFiles(dir,i)
    if not name then break end
    if valid(name) then
      local bytes=size(join(dir,name))
      if bytes then
        files[#files+1]={name=name,size=bytes,path=join(dir,name)}
        total=total+bytes
      end
    end
  end
  table.sort(files,function(a,b) return a.name>b.name end)
  return {entries=files,count=#files,bytes=total,dir=dir}
end
function M.delete_selected(names)
  if type(names)~='table' then return nil,'선택 항목이 잘못되었습니다.' end
  local before,err=M.inventory()
  if not before then return nil,err end
  local present={}
  for _,e in ipairs(before.entries) do present[e.name]=e end
  local unique,deleted,skipped={},0,0
  for _,name in ipairs(names) do
    if not unique[name] then
      unique[name]=true
      local entry=present[name]
      if not entry or not valid(name) then
        skipped=skipped+1
      else
        -- Exactly one verified JKK report under user_data/reports.
        local ok=os.remove(join(before.dir,name))
        if ok then deleted=deleted+1 else skipped=skipped+1 end
      end
    end
  end
  return {deleted=deleted,skipped=skipped}
end
-- Bulk clear is restricted to inventory entries that pass the same fixed
-- filename whitelist. Never recursively deletes folders or other resources.
function M.delete_all()
  local inv,err=M.inventory()
  if not inv then return nil,err end
  local names={}
  for _,entry in ipairs(inv.entries) do names[#names+1]=entry.name end
  return M.delete_selected(names)
end
return M
