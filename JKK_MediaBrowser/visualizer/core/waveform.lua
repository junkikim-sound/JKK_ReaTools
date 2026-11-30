-- @noindex
--[[
JKK Media Browser
Module: visualizer.core.waveform
version: 1.0.0

Uses REAPER's native PCM_Source_GetPeaks API. This reads the REAPER peak cache
when available and does not create project items, tracks, takes, or accessors.
]]

local M = {}
M.VERSION = "1.0.0"

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

function M.open(path)
  local r = reaper
  local required = {
    "PCM_Source_CreateFromFile", "PCM_Source_Destroy", "PCM_Source_GetPeaks",
    "GetMediaSourceLength", "GetMediaSourceNumChannels", "GetMediaSourceSampleRate",
  }
  for _, name in ipairs(required) do
    if type(r[name]) ~= "function" then
      return nil, "Required REAPER API is unavailable: " .. name
    end
  end

  local source = r.PCM_Source_CreateFromFile(path)
  if not source then return nil, "REAPER could not open this media source" end

  local length, length_is_qn = r.GetMediaSourceLength(source)
  local channels = r.GetMediaSourceNumChannels(source)
  local sample_rate = r.GetMediaSourceSampleRate(source)
  if not length or length <= 0 or length_is_qn then
    pcall(r.PCM_Source_Destroy, source)
    return nil, "Media source does not report a valid time-based audio length"
  end
  if not channels or channels < 1 then
    pcall(r.PCM_Source_Destroy, source)
    return nil, "Media source reports no audio channels"
  end
  if not sample_rate or sample_rate < 1 then
    pcall(r.PCM_Source_Destroy, source)
    return nil, "Media source reports an invalid sample rate"
  end

  local peak_path
  if type(r.GetPeakFileName) == "function" then
    local ok, value = pcall(r.GetPeakFileName, path)
    if ok then peak_path = value end
  end

  return {
    source = source,
    path = path,
    duration = length,
    channels = channels,
    sample_rate = sample_rate,
    peak_path = peak_path,
    closed = false,
  }
end

-- Requests a min/max block for every source channel.
-- REAPER returns packed status: low 20 bits = samples returned, next 4 bits =
-- output mode, bit 24 = requested extra data is available.
function M.fetch(handle, start_time, end_time, target_points)
  if not handle or handle.closed or not handle.source then
    return nil, "No open PCM source"
  end
  local r = reaper
  start_time = clamp(tonumber(start_time) or 0, 0, handle.duration)
  end_time = clamp(tonumber(end_time) or handle.duration, start_time, handle.duration)
  local span = end_time - start_time
  if span <= 0 then return nil, "Waveform view range is empty" end

  target_points = clamp(math.floor(tonumber(target_points) or 1024), 128, 8192)
  if type(r.new_array) ~= "function" then return nil, "reaper.new_array() is unavailable" end

  local buffer_size = target_points * handle.channels * 2
  local buffer = r.new_array(buffer_size)
  if type(buffer.clear) == "function" then buffer.clear(0) end

  local peak_rate = target_points / span
  local packed_result = r.PCM_Source_GetPeaks(
    handle.source, peak_rate, start_time, handle.channels, target_points, 0, buffer)
  packed_result = tonumber(packed_result) or 0
  if packed_result < 0 then
    return nil, "PCM_Source_GetPeaks returned an error code: " .. tostring(packed_result), {
      packed_result = packed_result,
    }
  end

  local returned_points = packed_result & 0xFFFFF
  local output_mode = (packed_result >> 20) & 0x0F
  local extra_available = (packed_result & 0x1000000) ~= 0
  if returned_points < 1 then
    return nil, "REAPER returned no peak points for this source", {
      packed_result = packed_result,
      output_mode = output_mode,
      extra_available = extra_available,
      requested_points = target_points,
    }
  end

  returned_points = math.min(returned_points, target_points)
  local channel_data = {}
  -- The second output block is laid out after the full requested maximum
  -- block, even when REAPER returns fewer points near end-of-source.
  local block_stride = target_points * handle.channels

  for channel = 1, handle.channels do
    local minimums, maximums = {}, {}
    for point = 1, returned_points do
      local interleaved_index = (point - 1) * handle.channels + channel
      maximums[point] = tonumber(buffer[interleaved_index]) or 0
      minimums[point] = tonumber(buffer[block_stride + interleaved_index]) or 0
    end
    channel_data[channel] = {
      minimum = minimums,
      maximum = maximums,
    }
  end

  return {
    channels = channel_data,
    channel_count = handle.channels,
    point_count = returned_points,
    requested_points = target_points,
    start_time = start_time,
    end_time = end_time,
    duration = span,
    output_mode = output_mode,
    extra_available = extra_available,
    packed_result = packed_result,
  }
end

-- GetPeakFileName knows REAPER's centralized peak-path preferences.
-- A nil result means we cannot safely decide whether a cache is missing.
function M.peak_cache_missing(handle)
  if not handle or not handle.path then return false end
  local path=handle.peak_path
  if type(path)~='string' or path=='' then return false end
  local f=io.open(path,'rb')
  if f then f:close();return false end
  return true
end

function M.begin_build(handle)
  if not handle or handle.closed or not handle.source then
    return nil, "No open PCM source"
  end
  if type(reaper.PCM_Source_BuildPeaks) ~= "function" then
    return nil, "PCM_Source_BuildPeaks is unavailable in this REAPER version"
  end
  local remaining = reaper.PCM_Source_BuildPeaks(handle.source, 0)
  return tonumber(remaining) or 0
end

function M.step_build(handle)
  if not handle or handle.closed or not handle.source then
    return nil, "No open PCM source"
  end
  if type(reaper.PCM_Source_BuildPeaks) ~= "function" then
    return nil, "PCM_Source_BuildPeaks is unavailable in this REAPER version"
  end
  local remaining = reaper.PCM_Source_BuildPeaks(handle.source, 1)
  remaining = tonumber(remaining) or 0
  if remaining <= 0 then
    reaper.PCM_Source_BuildPeaks(handle.source, 2)
    return 0
  end
  return remaining
end

function M.close(handle)
  if not handle or handle.closed then return end
  handle.closed = true
  if handle.source and type(reaper.PCM_Source_Destroy) == "function" then
    pcall(reaper.PCM_Source_Destroy, handle.source)
  end
  handle.source = nil
end

return M
