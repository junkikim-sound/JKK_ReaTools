-- @noindex
-- One private home for JKK-generated diagnostics, INI backups and registry data.
-- REAPER.ini and native MediaDB remain in REAPER's own locations. WAV and
-- REAPER-managed .reapeaks are never moved. JKK-generated caches use the fixed
-- script-relative user_data/runtime_cache folder (no user path override).
local M={}
local sep=package.config:sub(1,1)
local source=(debug.getinfo(1,'S').source or ''):gsub('^@','')
local root=source:match('^(.*)[/\\]storage[/\\]paths%.lua$')
local function join(a,b) return tostring(a):gsub('[/\\]+$','')..sep..b end
local function readable(path)
  local f=io.open(path,'rb');if not f then return false end
  f:close();return true
end
local function writable(dir)
  local probe=join(dir,'.jkk_path_probe.tmp')
  local f=io.open(probe,'wb')
  if not f then return false end
  f:close();os.remove(probe)
  return true
end
function M.root() return root end
function M.directory(kind,create)
  if not root then return nil,'JKK_MediaBrowser root not detected' end
  local folders={
    sound_character='sound_character',
    reaper_ini='backups/reaper_ini',reaper_ini_legacy='backups/reaper_ini/legacy',
    reports='reports',registry='cache_registry',search_bridge='integration',preferences='preferences',
    media_cache='runtime_cache/JKK_MediaBrowserCache/spectrogram',
    audio_batch='runtime_cache/audio_batch',
    unreal_cache='runtime_cache/unreal',
    unreal_imports='unreal_imports',
    project_bay='runtime_cache/project_bay',
    midi_preview_temp='runtime_cache/JKK_MIDI_Browser_Preview_Temp',
    midi_profiler_results='runtime_cache/JKK_MIDI_Profiler_Results',
    midi_profiler_temp='runtime_cache/JKK_MIDI_Profiler_Temp',
  }
  local child=folders[kind]
  if not child then return nil,'Unsupported JKK private folder' end
  local base=join(root,'user_data')
  local dir=join(base,child:gsub('/',sep))
  if create then
    if not writable(dir) then
      local r=rawget(_G,'reaper')
      if r and type(r.RecursiveCreateDirectory)=='function' then
        pcall(r.RecursiveCreateDirectory,dir,0)
      end
      if not writable(dir) then return nil,'Cannot prepare writable JKK folder: '..dir end
    end
  end
  return dir
end
function M.file(kind,name,create)
  if type(name)~='string' or name=='' or name:find('[/\\]') or name:find('..',1,true) then
    return nil,'Invalid JKK filename'
  end
  local dir,err=M.directory(kind,create)
  if not dir then return nil,err end
  return join(dir,name)
end
function M.unique(kind,name)
  local path,err=M.file(kind,name,true)
  if not path then return nil,err end
  local suffix=0;local candidate=path
  while readable(candidate) do
    suffix=suffix+1
    candidate=path..'_'..suffix
    if suffix>10000 then return nil,'Too many backups with the same name' end
  end
  return candidate
end
-- Small, browser-only preferences previously held in REAPER ExtState.
function M.text_preference(name,section,key)
  local cached
  local function set(r,value)
    local target,why=M.file('preferences',name,true)
    if not target then return nil,why end
    local ok,err=require('storage.backup_store').write_atomic(target,value,1)
    if not ok then return nil,err end
    cached=value
    if r and r.DeleteExtState then pcall(r.DeleteExtState,section,key,true) end
    return true
  end
  local function get(r)
    if cached~=nil then return cached end
    local target=M.file('preferences',name,false)
    local file=target and io.open(target,'rb')
    if file then cached=file:read('a');file:close();return cached or '' end
    local ok,legacy
    if r and r.GetExtState then ok,legacy=pcall(r.GetExtState,section,key) end
    cached=ok and type(legacy)=='string' and legacy or ''
    if cached~='' then set(r,cached) end
    return cached
  end
  return {get=get,set=set}
end
-- Keep only recent JKK-created REAPER.ini snapshots. Never prune foreign
-- .bak files or any native REAPER setting file.
function M.prune_ini_backups(keep)
  local dir=M.directory('reaper_ini')
  local r=rawget(_G,'reaper')
  if not dir or not r or type(r.EnumerateFiles)~='function' then return 0 end
  local found={}
  for i=0,99999 do
    local name=r.EnumerateFiles(dir,i)
    if not name then break end
    if name:match('^REAPER%.ini%.jkk_integration_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d_?%d*%.bak$')
      or name:match('^REAPER%.ini%.jkk_media_browser_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d_?%d*%.bak$') then
      found[#found+1]=name
    end
  end
  table.sort(found,function(a,b)return a>b end)
  local removed=0
  for i=math.max(1,(tonumber(keep) or 5)+1),#found do
    if os.remove(join(dir,found[i])) then removed=removed+1 end
  end
  return removed
end
function M.legacy_registry()
  local r=rawget(_G,'reaper')
  if not r or type(r.GetResourcePath)~='function' then return nil end
  local resource=r.GetResourcePath()
  if type(resource)~='string' or resource=='' then return nil end
  return join(join(resource,'JKK_MediaBrowserCache'),'cache_registry_v1.tsv')
end
return M
