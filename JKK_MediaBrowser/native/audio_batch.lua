-- @noindex
local Paths = require('storage.paths')
local M = { WORKERS = 8, TIMEOUT = 90 }
local serial = 0
local executable

local function now()
  return reaper and reaper.time_precise and reaper.time_precise() or os.clock()
end

function M.available()
  if package.config:sub(1,1) ~= '\\' or not (reaper and reaper.ExecProcess) then return false end
  if executable == nil then
    local root = Paths.root()
    local path = root and root .. '/native/jkk_audio_batch.exe'
    local file = path and io.open(path, 'rb')
    executable = file and path or false
    if file then file:close() end
  end
  return executable ~= false
end

function M.supports(path)
  local ext = path:lower():match('%.([^./\\]+)$')
  return ext == 'wav' or ext == 'wave' or ext == 'rf64' or ext == 'bwf'
end

local function cleanup(job)
  os.remove(job.input)
  os.remove(job.output)
  os.remove(job.output .. '.tmp')
  os.remove(job.output .. '.error')
  os.remove(job.output .. '.progress')
end

function M.cancel(job)
  if not job then return end
  local marker = job.input .. '.cancel'
  local input = io.open(job.input, 'rb')
  if input then
    input:close()
    local flag = io.open(marker, 'wb')
    if flag then flag:close() end
  end
  cleanup(job)
  if not (reaper and reaper.file_exists and reaper.file_exists(job.input)) then os.remove(marker) end
end

function M.start(mode, items, config)
  if not M.available() or #items == 0 or #items > 256 then return nil, 'Audio worker unavailable' end
  serial = serial + 1
  local nonce = reaper.genGuid and reaper.genGuid():gsub('[^%da-fA-F]', '') or
    string.format('%x-%x-%x', os.time(), math.floor(now() * 1000), serial)
  local input, err = Paths.file('audio_batch', nonce .. '.request', true)
  if not input then return nil, err end
  local output = input .. '.result'
  local file, why = io.open(input, 'wb')
  if not file then return nil, why end
  local code = mode == 'character' and 1 or mode == 'character_fast' and 3 or 2
  config = config or {}
  local data = { 'JKKAW01\n', string.pack('<I4I4I4I4I4', code, config.columns or 0,
    config.rows or 0, config.fft_size or 0, #items) }
  for _, item in ipairs(items) do
    local duration = item.duration or (item.technical and item.technical.duration_seconds)
    data[#data + 1] = string.pack('<s4d', item.path, tonumber(duration) or 0)
  end
  local wrote, write_error = file:write(table.concat(data))
  local closed, close_error = file:close()
  local job = { input = input, output = output, items = items, started = now(), timeout = config.timeout or M.TIMEOUT }
  if not wrote or not closed then cleanup(job);return nil, write_error or close_error end

  local arguments = {'"' .. executable .. '"', '"' .. input .. '"', '"' .. output .. '"', tostring(config.workers or M.WORKERS)}
  local ok, launched = pcall(reaper.ExecProcess, table.concat(arguments, ' '), -2)
  if not ok or launched == nil or launched == false then cleanup(job);return nil, 'Could not start audio worker' end
  return job
end

local function decode(bytes, count)
  if bytes:sub(1, 8) ~= 'JKKAR01\n' then error('Invalid audio worker response') end
  local actual, pos = string.unpack('<I4', bytes, 9)
  if actual ~= count then error('Audio worker returned the wrong number of files') end
  local results = {}
  for i = 1, count do
    local ok
    ok, pos = string.unpack('B', bytes, pos)
    if ok == 1 then
      local rate, channels, windows, sampled, kind, duration, centroid, level, peak, onset, signature, payload
      rate, channels, windows, sampled, kind, duration, centroid, level, peak, onset, signature, payload, pos =
        string.unpack('<I4I4I4BBddddds4s4', bytes, pos)
      results[i] = { rate=rate, channels=channels, windows=windows, sampled=sampled==1, kind=kind,
        duration=duration, centroid=centroid, level=level, peak=peak, onset=onset, signature=signature, payload=payload }
    elseif ok == 0 then results[i] = false
    else error('Invalid audio worker status') end
  end
  if pos ~= #bytes + 1 then error('Audio worker response has trailing data') end
  return results
end

function M.progress(job)
  local file = io.open(job.output .. '.progress', 'rb')
  if not file then return 0 end
  local count = file:seek('end') or 0
  file:close()
  return math.min(count, #job.items)
end

-- nil means still working. false means the existing analyzer can retry the batch.
function M.poll(job)
  local file = io.open(job.output, 'rb')
  if not file then
    local failure = io.open(job.output .. '.error','rb')
    if failure then
      local reason = failure:read('a')
      failure:close()
      cleanup(job)
      return false, 'Audio worker exited (' .. tostring(reason) .. ')'
    end
    if now() - job.started < job.timeout then return nil end
    M.cancel(job)
    return false, 'Audio worker timed out'
  end
  local bytes = file:read('a')
  file:close()
  cleanup(job)
  local ok, result = pcall(decode, bytes, #job.items)
  if not ok then return false, result end
  return result
end

return M
