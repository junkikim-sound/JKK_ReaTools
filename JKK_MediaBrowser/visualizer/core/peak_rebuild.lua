-- @noindex
-- Keep a recoverable copy of a native .reapeaks cache while Rescan All
-- forces the next PCM_Source_BuildPeaks() cycle to recreate it.
-- Never modify the audio file. On failure/cancel restore the previous cache.
local M={}
local function exists(path)
  if type(path)~='string' or path=='' then return false end
  local f=io.open(path,'rb');if f then f:close();return true end
  return false
end
local function peak_name(source)
  local r=rawget(_G,'reaper')
  if not r or type(r.GetPeakFileName)~='function' then return nil end
  local ok,p=pcall(r.GetPeakFileName,source)
  return ok and type(p)=='string' and p~='' and p or nil
end
function M.begin(source)
  local peak=peak_name(source)
  if not peak or not exists(peak) then return nil end
  local backup
  for i=1,50 do
    local suffix=i==1 and '.JKK-rebuild-backup' or ('.JKK-rebuild-backup-'..i)
    local candidate=peak..suffix
    if not exists(candidate) then backup=candidate;break end
  end
  if not backup then return nil,'No available temporary peak backup name for '..peak end
  local ok,err=os.rename(peak,backup)
  if not ok then return nil,'Could not protect existing .reapeaks before rebuilding: '..tostring(err) end
  return {path=peak,backup=backup}
end
function M.finish(ticket,completed)
  if not ticket then return true end
  if completed and exists(ticket.path) then
    -- Successful native rebuild; remove only our temporary backup.
    local ok,err=os.remove(ticket.backup)
    if not ok then return nil,'New peaks created, but old peak backup remains: '..tostring(err) end
    return true
  end
  -- The old peak is still the user's best available cache. Remove only
  -- a partial native build from our own interrupted attempt before restoring.
  if exists(ticket.path) then
    local removed,removal_error=os.remove(ticket.path)
    if not removed then return nil,'Cannot clear incomplete peak before restoring old cache: '..tostring(removal_error) end
  end
  local ok,err=os.rename(ticket.backup,ticket.path)
  if not ok then return nil,'Could not restore previous peak cache: '..tostring(err) end
  return true
end
return M
