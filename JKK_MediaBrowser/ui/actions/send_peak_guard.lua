-- @noindex
-- JKK Media Browser - Send to REAPER Peak Guard
-- All media source paths are checked against REAPER's configured peak cache
-- locations before ANY track/item is created. A missing cache is generated
-- cooperatively: at most one PCM_Source_BuildPeaks(mode=1) call per tick.
--
-- This module never invents a cache path, never deletes existing peak files,
-- and fails closed if REAPER cannot prove a disk peak cache is ready.
local M={}

local function filename(path)
  return tostring(path or ''):match('[^/\\]+$') or tostring(path or '')
end
local function add_unique(list, seen, path)
  if type(path)=='string' and path~='' and not seen[path] then
    seen[path]=true
    list[#list+1]=path
  end
end
local function get_paths(r,media_path)
  local candidates,seen={},{}
  -- The read and write locations can differ with centralized cache prefs.
  -- Check all REAPER-reported paths, rather than hardcoding file.reapeaks.
  if type(r.GetPeakFileNameEx2)=='function' then
    for _,write in ipairs({false,true}) do
      local ok,p=pcall(r.GetPeakFileNameEx2,media_path,'',write,'.reapeaks')
      if ok then add_unique(candidates,seen,p) end
    end
  end
  if type(r.GetPeakFileNameEx)=='function' then
    for _,write in ipairs({false,true}) do
      local ok,p=pcall(r.GetPeakFileNameEx,media_path,'',write)
      if ok then add_unique(candidates,seen,p) end
    end
  end
  if type(r.GetPeakFileName)=='function' then
    local ok,p=pcall(r.GetPeakFileName,media_path)
    if ok then add_unique(candidates,seen,p) end
  end
  return candidates
end

local function cache_exists(paths)
  for _,path in ipairs(paths) do
    local f=io.open(path,'rb')
    if f then
      local size=f:seek('end')
      f:close()
      if type(size)=='number' and size>0 then return true end
    end
  end
  return false
end

local function dispose(job)
  if job.source then
    if type(job.r.PCM_Source_Destroy)=='function' then
      pcall(job.r.PCM_Source_Destroy,job.source)
    end
    job.source=nil
  end
end
local function failed(job,message)
  dispose(job)
  job.error=message
  job.status='error'
  return 'error',message
end

-- Returns a new request (status=ready or running), or nil and a message.
-- All files are assessed before the first build. No insert may happen until
-- the entire batch is verified. Repeated region entries are deduplicated.
function M.begin(items,r)
  local job={r=r,status='running',paths={},index=1,source=nil,remaining=0}
  local seen={}
  for _,entry in ipairs(items or {}) do
    local path=entry.path
    -- MIDI has no REAPEAKS audio cache. It must never block native MIDI import.
    local midi=type(path)=='string' and
      (path:lower():match('%.midi?$') or path:lower():match('%.kar$'))
    if not midi and not seen[path] then
      seen[path]=true
      local locations=get_paths(r,path)
      if #locations==0 then
        return nil,'Cannot verify a REAPER peak-cache path for '..filename(path)..'. Transfer canceled.'
      end
      if not cache_exists(locations) then
        if type(r.PCM_Source_BuildPeaks)~='function' or
            type(r.PCM_Source_CreateFromFile)~='function' or
            type(r.PCM_Source_Destroy)~='function' then
          return nil,'REAPER peak-building APIs unavailable for '..filename(path)..'. Transfer canceled.'
        end
        job.paths[#job.paths+1]={path=path,locations=locations}
      end
    end
  end
  job.total=#job.paths
  if job.total==0 then job.status='ready';return job end
  return job
end

function M.tick(job)
  if not job then return 'error','No active peak preparation.' end
  if job.status=='ready' then return 'ready' end
  if job.status=='error' then return 'error',job.error end
  if job.status=='canceled' then return 'error','Peak preparation was canceled.' end
  local current=job.paths[job.index]
  if not current then job.status='ready';return 'ready' end
  local r=job.r
  -- A cache may have been produced by REAPER in the meantime. Don't rebuild.
  if not job.source and cache_exists(current.locations) then
    job.index=job.index+1
    if job.index>job.total then job.status='ready';return 'ready' end
    return 'working'
  end
  if not job.source then
    local ok,source=pcall(r.PCM_Source_CreateFromFile,current.path)
    if not ok or not source then
      return failed(job,'Cannot open '..filename(current.path)..' to build REAPER peaks. Transfer canceled.')
    end
    job.source=source
    local built,value=pcall(r.PCM_Source_BuildPeaks,source,0)
    if not built or type(value)~='number' or value<0 then
      return failed(job,'Peak initialization failed for '..filename(current.path)..'. Transfer canceled.')
    end
    if value==0 then
      dispose(job)
      -- REAPER says no additional building is required. Require a real cache.
      if not cache_exists(current.locations) then
        return failed(job,'REAPER did not create a disk peak cache for '..filename(current.path)..'. Transfer canceled.')
      end
      job.index=job.index+1
      if job.index>job.total then job.status='ready';return 'ready' end
    else
      job.remaining=value
    end
    return 'working'
  end
  local ok,remaining=pcall(r.PCM_Source_BuildPeaks,job.source,1)
  if not ok or type(remaining)~='number' or remaining<0 then
    return failed(job,'Peak generation failed for '..filename(current.path)..'. Transfer canceled.')
  end
  job.remaining=remaining
  if remaining>0 then return 'working' end
  local finished,finish_result=pcall(r.PCM_Source_BuildPeaks,job.source,2)
  dispose(job)
  if not finished or (type(finish_result)=='number' and finish_result<0)
      or not cache_exists(current.locations) then
    return failed(job,'Peak cache could not be verified after building '..filename(current.path)..'. Transfer canceled.')
  end
  job.index=job.index+1
  if job.index>job.total then job.status='ready';return 'ready' end
  return 'working'
end

function M.progress(job)
  if not job or job.status~='running' then return '' end
  local current=job.paths[job.index]
  return ('Preparing REAPER peaks (%d/%d): %s'):format(
    math.min(job.index,job.total),job.total,filename(current and current.path))
end

function M.cancel(job)
  if not job then return end
  dispose(job)
  job.status='canceled'
end

return M
