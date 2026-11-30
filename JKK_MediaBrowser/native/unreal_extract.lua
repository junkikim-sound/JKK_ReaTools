-- @noindex
-- Hidden native conversion of PRIVATE staged SoundWave packages only.
local Paths=require('storage.paths')
local M={VERSION='1'}
local function normal(path)
  path=tostring(path or ''):gsub('\\','/'):gsub('/+$','')
  for part in path:gmatch('[^/]+') do if part=='.' or part=='..' then return nil end end
  return path:lower()
end
local function inside(path,folder)
  local p,f=normal(path),normal(folder)
  return p and f and p~=f and p:sub(1,#f+1)==f..'/'
end
local function quote(path)
  if type(path)~='string' or path:find('["%c]') then return nil end
  return '"'..path..'"'
end
function M.available()
  if package.config:sub(1,1)~='\\' then return nil,'Unreal WAV extraction currently requires Windows.' end
  local root=Paths.root()
  local path=root and (root..'/native/jkk_unreal_extract.exe')
  local f=path and io.open(path,'rb')
  if not f then return nil,'Unreal WAV converter is missing: native/jkk_unreal_extract.exe' end
  f:close()
  return path
end
function M.extract(job)
  local executable,err=M.available();if not executable then return nil,err end
  local cache=Paths.directory('unreal_cache',false)
  if not cache or not inside(job.work_dir,cache) or
      not inside(job.input,job.work_dir..'/source') or not inside(job.output,job.work_dir) then
    return nil,'Unreal conversion was blocked: inputs and outputs must stay in the private cache.'
  end
  local arguments={quote(executable),quote(job.input),quote(job.output)}
  if not arguments[1] or not arguments[2] or not arguments[3] then return nil,'Invalid Unreal conversion path.' end
  if not reaper or type(reaper.ExecProcess)~='function' then return nil,'REAPER process API is unavailable.' end
  os.remove(job.output)
  -- ExecProcess captures output without opening a console window. The native
  -- helper has no Editor/project dependency and writes only job.output.
  local ok,response=pcall(reaper.ExecProcess,table.concat(arguments,' '),10000)
  if not ok or type(response)~='string' then return nil,'Could not start the Unreal WAV converter.' end
  local code=tonumber(response:match('^([%-]?%d+)'))
  if code~=0 or not response:find('JKK_UNREAL_WAV_OK ',1,true) then
    os.remove(job.output)
    local reason=response:match('JKK_UNREAL_WAV_ERROR ([^\r\n]+)')
    return nil,reason or 'Unreal WAV conversion failed or timed out.'
  end
  return true
end
function M.clear_cache()
  local executable,err=M.available();if not executable then return nil,err end
  if not reaper or type(reaper.ExecProcess)~='function' then return nil,'REAPER process API is unavailable.' end
  local ok,response=pcall(reaper.ExecProcess,quote(executable)..' --clear-cache',10000)
  if ok and type(response)=='string' and tonumber(response:match('^([%-]?%d+)'))==0 and
      response:find('JKK_UNREAL_CACHE_CLEARED ',1,true) then return true end
  return nil,(type(response)=='string' and response:match('JKK_UNREAL_WAV_ERROR ([^\r\n]+)'))
    or 'Could not delete the Unreal temporary cache.'
end
return M
