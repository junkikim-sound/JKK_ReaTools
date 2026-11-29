-- @noindex
--[[
JKK Media Browser
Module: visualizer.spectrogram.spectrogram
version: 1.0.0

Incremental, on-demand FFT spectrogram for the currently selected WAV only.
Uses a streaming WAV reader and REAPER's native FFT with a Lua fallback.
]]

local WavReader = require("visualizer.spectrogram.wav_reader")
local FFT = require("visualizer.spectrogram.fft")

local M = {}
M.VERSION = "0.1.1"

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

local function build_frequency_ranges(sample_rate, fft_size, rows, min_frequency, max_frequency)
  local ranges = {}
  local ratio = max_frequency / min_frequency
  local nyquist = sample_rate * 0.5
  for row = 1, rows do
    local low_hz = min_frequency * (ratio ^ ((row - 1) / rows))
    local high_hz = min_frequency * (ratio ^ (row / rows))
    low_hz = clamp(low_hz, 0, nyquist)
    high_hz = clamp(high_hz, 0, nyquist)
    local first_bin = math.max(1, math.floor(low_hz * fft_size / sample_rate))
    local last_bin = math.min(fft_size // 2, math.ceil(high_hz * fft_size / sample_rate))
    ranges[row] = { first = first_bin, last = math.max(first_bin, last_bin), low_hz = low_hz, high_hz = high_hz }
  end
  return ranges
end

function M.create(path, options)
  options = options or {}
  local reader, open_error = WavReader.open(path)
  if not reader then return nil, open_error end

  local fft_size = math.floor(tonumber(options.fft_size) or 2048)
  if fft_size < 256 then fft_size = 256 end
  if fft_size > 8192 then fft_size = 8192 end
  -- Round down to the nearest power of two.
  local power = 1
  while power * 2 <= fft_size do power = power * 2 end
  fft_size = power

  local columns = clamp(math.floor(tonumber(options.columns) or 192), 48, 512)
  local rows = clamp(math.floor(tonumber(options.rows) or 64), 24, 192)
  local start_time = clamp(tonumber(options.start_time) or 0, 0, reader.duration)
  local end_time = clamp(tonumber(options.end_time) or reader.duration, start_time, reader.duration)
  if end_time <= start_time then end_time = reader.duration end

  local max_frequency = math.min(tonumber(options.max_frequency) or 20000, reader.format.sample_rate * 0.5)
  local min_frequency = math.max(tonumber(options.min_frequency) or 25, 10)
  if max_frequency <= min_frequency then
    WavReader.close(reader)
    return nil, "WAV sample rate is too low for the requested spectrogram frequency range"
  end

  return {
    reader = reader,
    path = path,
    fft_size = fft_size,
    columns = columns,
    rows = rows,
    start_time = start_time,
    end_time = end_time,
    duration = reader.duration,
    sample_rate = reader.format.sample_rate,
    channel_count = reader.format.channels,
    -- Avoid pathological CPU use on very high channel-count archives while
    -- preserving per-channel FFT (rather than a phase-cancelling downmix).
    analysed_channel_count = math.min(reader.format.channels, math.floor(tonumber(options.max_channels) or 8)),
    fft_channel_limit = math.max(1,math.min(8,math.floor(tonumber(options.max_fft_channels) or 2))),
    min_frequency = min_frequency,
    max_frequency = max_frequency,
    frequency_ranges = build_frequency_ranges(reader.format.sample_rate, fft_size, rows, min_frequency, max_frequency),
    matrix = {},
    next_column = 1,
    complete = false,
    error = nil,
    floor_db = tonumber(options.floor_db) or -84,
    ceiling_db = tonumber(options.ceiling_db) or -12,
    closed = false,
  }
end

local function magnitude_to_level(magnitude, window_sum, floor_db, ceiling_db)
  local normalized = magnitude / math.max(1e-12, window_sum * 0.5)
  -- REAPER Lua does not expose math.log10; natural logarithm is portable.
  local db = 20 * math.log(math.max(1e-9, normalized)) / math.log(10)
  return clamp((db - floor_db) / (ceiling_db - floor_db), 0, 1)
end

function M.step(job, max_columns, time_budget)
  if not job or job.closed then return nil, "Spectrogram job is closed" end
  if job.error then return nil, job.error end
  if job.complete then return true, 1 end

  max_columns = clamp(math.floor(tonumber(max_columns) or 3), 1, 16)
  local clock = time_budget and ((reaper and reaper.time_precise) or os.clock)
  local deadline = clock and (clock() + time_budget)
  local processed = 0
  local reader = job.reader
  local fmt = reader.format
  local hop_duration = (job.end_time - job.start_time) / job.columns
  local half_window = job.fft_size // 2

  while processed < max_columns and job.next_column <= job.columns do
    local column = job.next_column
    local center_time = job.start_time + (column - 0.5) * hop_duration
    local center_frame = math.floor(center_time * fmt.sample_rate)
    local first_frame = center_frame - half_window
    local channel_samples, channel_count_or_error = WavReader.read_channel_windows(
      reader, first_frame, job.fft_size, job.analysed_channel_count)
    if not channel_samples then
      job.error = channel_count_or_error
      return nil, channel_count_or_error
    end

    -- FFT is the dominant cost. For multichannel ambience/FX, select the
    -- most energetic two channels in THIS window instead of ignoring rear
    -- speakers or downmixing phase-opposed material into silence.
    local chosen={}
    for channel=1,job.analysed_channel_count do
      local samples=channel_samples[channel]
      if samples then
        local energy=0
        -- Sparse RMS proxy is enough for channel selection, not spectral data.
        for i=1,job.fft_size,8 do
          local v=samples[i] or 0
          energy=energy+v*v
        end
        chosen[#chosen+1]={index=channel,energy=energy}
      end
    end
    table.sort(chosen,function(a,b) return a.energy>b.energy end)
    local channel_magnitudes, window_sum={}, nil
    local fft_channels=math.min(job.fft_channel_limit or 2,#chosen)
    for ci=1,fft_channels do
      local channel=chosen[ci].index
      local magnitudes, current_window_sum=FFT.magnitude(channel_samples[channel],job.fft_size)
      if not magnitudes then
        job.error=current_window_sum
        return nil,current_window_sum
      end
      channel_magnitudes[ci]=magnitudes
      window_sum=window_sum or current_window_sum
    end

    local row_values = {}
    for row = 1, job.rows do
      local range = job.frequency_ranges[row]
      local maximum = 0
      for channel = 1, fft_channels do
        local magnitudes = channel_magnitudes[channel]
        for bin = range.first, range.last do
          local magnitude = magnitudes[bin + 1] or 0
          if magnitude > maximum then maximum = magnitude end
        end
      end
      -- Narrow logarithmic bands may all map to the same discrete FFT bin.
      -- Interpolate at the band's geometric center to avoid flat stair-steps
      -- (without pretending that this adds real frequency resolution).
      local center_hz = math.sqrt(range.low_hz * range.high_hz)
      local exact_bin = center_hz * job.fft_size / fmt.sample_rate
      local low_bin = math.floor(exact_bin)
      local fraction = exact_bin - low_bin
      local center_maximum = 0
      for channel = 1, fft_channels do
        local mags = channel_magnitudes[channel]
        local a = mags[low_bin + 1] or 0
        local b = mags[low_bin + 2] or a
        local value = a + (b - a) * fraction
        if value > center_maximum then center_maximum = value end
      end
      local magnitude = (range.high_hz-range.low_hz)*job.fft_size/fmt.sample_rate < 1.5
          and (center_maximum*0.8 + maximum*0.2) or maximum
      row_values[row] = magnitude_to_level(magnitude, window_sum, job.floor_db, job.ceiling_db)
    end
    job.matrix[column] = row_values
    job.next_column = column + 1
    processed = processed + 1
    if deadline and clock() >= deadline then break end
  end

  if job.next_column > job.columns then
    job.complete = true
    WavReader.close(job.reader)
    job.reader = nil
  end

  return job.complete,job.complete and 1 or math.min(0.99,(job.next_column-1)/job.columns)
end

function M.close(job)
  if not job or job.closed then return end
  job.closed = true
  if job.reader then WavReader.close(job.reader); job.reader = nil end
end

function M.frequency_at_y(job, normalized_y)
  if type(job) ~= 'table' then return nil end
  local low, high = tonumber(job.min_frequency), tonumber(job.max_frequency)
  if not low or not high or low <= 0 or high <= low then return nil end
  local y = clamp(tonumber(normalized_y) or 0, 0, 1)
  return low * ((high / low) ^ (1 - y))
end

return M
