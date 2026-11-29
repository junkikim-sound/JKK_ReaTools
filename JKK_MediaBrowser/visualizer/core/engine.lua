-- @noindex
--[[
JKK Media Browser
Module: visualizer.core.engine
version: 1.0.0

Owns the selected file's native PCM source, cached waveform data and optional
on-demand FFT spectrogram. All audio resources are released on file change or
browser shutdown.
]]

local Waveform = require("visualizer.core.waveform")
local Spectrogram = require("visualizer.spectrogram.spectrogram")
local SpectrogramCache = require("visualizer.cache.spectrogram_cache")
local NativeBatch = require("native.audio_batch")
local Analyzer = require("sound_character.analyzer")
-- A few finished spectrograms are kept in memory even when disk writes are
-- blocked (read-only library, network drive, antivirus). Bounded memory.
local recent_spectra, recent_order={},{}
local function remember(key,job)
  if not key or not job or not job.complete then return end
  if not recent_spectra[key] then recent_order[#recent_order+1]=key end
  recent_spectra[key]={matrix=job.matrix,columns=job.columns,rows=job.rows,
    start_time=job.start_time,end_time=job.end_time,
    min_frequency=job.min_frequency,max_frequency=job.max_frequency,
    sample_rate=job.sample_rate,next_column=job.columns+1,complete=true,cached=true}
  while #recent_order>3 do
    local old=table.remove(recent_order,1);recent_spectra[old]=nil
  end
end

local M = {}
M.VERSION = "0.2.0"

-- One authoritative FFT profile for live analysis AND disk cache builds.
M.QUALITY = {
  detail = { columns = 256, rows = 128, fft_size = 4096 },
}

-- Leave time for the rest of the browser frame. The soft budget is checked
-- between columns, so a slow file read or one expensive FFT can exceed it.
local LIVE_FFT_BUDGET = 0.006
local LIVE_FFT_MAX_COLUMNS = 16

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

local function round_bucket(value, step)
  return math.floor((value + step * 0.5) / step) * step
end

function M.invalidate_spectrogram_memory(paths)
  local lookup={}
  for _,path in ipairs(paths or {}) do lookup[tostring(path)]=true end
  for k in pairs(recent_spectra) do
    local path=k:match('^(.-)|%d+%.%d+|')
    if path and lookup[path] then recent_spectra[k]=nil end
  end
  local retained={}
  for _,k in ipairs(recent_order) do if recent_spectra[k] then retained[#retained+1]=k end end
  recent_order=retained
end
function M.new(options)
  options = options or {}
  return setmetatable({
    options = options,
    item_id = nil,
    path = nil,
    source = nil,
    metadata = nil,
    waveform = nil,
    waveform_key = nil,
    spectrogram = nil,
    spectrogram_key = nil,
    spectrogram_error_key = nil,
    spectrogram_error = nil,
    cache_notice = nil,
    peak_build_state = nil,
    peak_build_percent = nil,
    mode = options.mode or "hybrid",
    quality = "detail",
    status = "No file selected",
    error = nil,
    closed = false,
  }, { __index = M })
end

local function close_spectrogram(self)
  if self.native_spectrogram then NativeBatch.cancel(self.native_spectrogram);self.native_spectrogram=nil end
  if self.spectrogram then Spectrogram.close(self.spectrogram) end
  self.spectrogram = nil
end

function M:clear_current()
  close_spectrogram(self)
  self.spectrogram_key = nil
  self.spectrogram_error_key = nil
  self.spectrogram_error = nil
  self.cache_notice = nil
  if self.source then Waveform.close(self.source) end
  self.source = nil
  self.metadata = nil
  self.waveform = nil
  self.waveform_key = nil
  self.peak_build_state = nil
  self.peak_build_percent = nil
end

function M:set_item(item)
  local next_id = item and (item.id or item.path) or nil
  local next_path = item and item.path or nil
  if next_id == self.item_id and next_path == self.path then return true end

  self:clear_current()
  self.item_id = next_id
  self.path = next_path
  self.error = nil

  if not item or not next_path or next_path == "" then
    self.status = "No file selected"
    return true
  end

  local source, open_error = Waveform.open(next_path)
  if not source then
    self.error = open_error
    self.status = "Source open failed"
    return nil, open_error
  end

  self.source = source
  self.metadata = {
    path = next_path,
    filename = item.filename or next_path:match("([^/\\]+)$") or next_path,
    duration = source.duration,
    sample_rate = source.sample_rate,
    channels = source.channels,
    bit_depth = item.technical and item.technical.bit_depth,
    peak_path = source.peak_path,
  }
  self.status = "Source ready"
  return true
end

function M:set_mode(mode, view_start, view_end)
  if mode ~= "waveform" and mode ~= "spectrogram" and mode ~= "hybrid" then
    return nil, "Unknown visualizer mode: " .. tostring(mode)
  end
  local changed = self.mode ~= mode
  self.mode = mode
  if changed and mode == "waveform" then
    close_spectrogram(self)
    self.spectrogram_key = nil
    self.spectrogram_error = nil
    self.spectrogram_error_key = nil
    self.status = self.waveform and "Waveform ready" or "Source ready"
    return true
  end
  if changed and mode ~= "waveform" and self.source then
    return self:ensure_spectrogram(view_start or 0, view_end or self.source.duration)
  end
  return true
end

function M:set_quality(quality)
  quality = 'detail' -- obsolete saved Fast/Smooth options are ignored
  if self.quality == quality then return true end
  self.quality = quality
  close_spectrogram(self)
  self.spectrogram_key = nil
  self.spectrogram_error_key = nil
  self.spectrogram_error = nil
  self.status = "Spectrogram quality changed"
  return true
end

function M:ensure_waveform(view_start, view_end, pixel_width, allow_peak_build)
  if not self.source then return nil, "No selected audio source" end
  view_start = clamp(tonumber(view_start) or 0, 0, self.source.duration)
  view_end = clamp(tonumber(view_end) or self.source.duration, view_start, self.source.duration)
  if view_end <= view_start then view_start, view_end = 0, self.source.duration end

  local point_count = clamp(round_bucket((tonumber(pixel_width) or 800) * 1.5, 256), 512, 8192)
  local key = string.format("%.4f|%.4f|%d", view_start, view_end, point_count)
  if self.waveform_key == key and self.waveform then return self.waveform end
  if self.peak_build_state == "running" then return nil, "Building REAPER peak cache" end

  local data, fetch_error, diagnostic = Waveform.fetch(self.source, view_start, view_end, point_count)
  if data then
    self.waveform = data
    self.waveform_key = key
    self.peak_build_state = nil
    self.status = "Waveform ready"
    self.error = nil
    return data
  end

  -- Only the currently selected source is considered for peak generation.
  -- The Region auto-build setting does not govern the main visualizer.
  -- An independent user preference controls this implicit disk write.
  if allow_peak_build~=false and diagnostic and diagnostic.packed_result ~= nil
      and not self.peak_build_state then
    local remaining, build_error = Waveform.begin_build(self.source)
    if remaining and remaining > 0 then
      self.peak_build_state = "running"
      self.peak_build_percent = remaining
      self.status = "Building peak cache"
      self.error = nil
      return nil, self.status
    elseif build_error then
      self.error = tostring(fetch_error) .. " / " .. tostring(build_error)
    else
      -- A zero return means REAPER did not schedule a peak build. Retry once:
      -- the cache may already have become available between the first fetch
      -- and the build-begin request.
      local retry_data, retry_error = Waveform.fetch(self.source, view_start, view_end, point_count)
      if retry_data then
        self.waveform = retry_data
        self.waveform_key = key
        self.status = "Waveform ready"
        self.error = nil
        return retry_data
      end
      self.error = retry_error or fetch_error
    end
  else
    self.error = fetch_error
  end
  self.status = "Waveform unavailable"
  return nil, self.error
end

function M:step_peak_build()
  if self.peak_build_state ~= "running" or not self.source then return false end
  local remaining, build_error = Waveform.step_build(self.source)
  if remaining == nil then
    self.peak_build_state = nil
    self.error = build_error
    self.status = "Peak cache build failed"
    return nil, build_error
  end
  self.peak_build_percent = remaining
  if remaining > 0 then
    self.status = string.format("Building REAPER peak cache %.0f%% remaining", remaining)
  end
  if remaining <= 0 then
    self.peak_build_state = nil
    self.waveform_key = nil
    self.status = "Peak cache ready"
    return true
  end
  return false, remaining
end

function M:ensure_spectrogram(view_start, view_end)
  if not self.source then return nil, "No selected audio source" end
  view_start = clamp(tonumber(view_start) or 0, 0, self.source.duration)
  view_end = clamp(tonumber(view_end) or self.source.duration, view_start, self.source.duration)
  if view_end <= view_start then view_start, view_end = 0, self.source.duration end
  local key = string.format("%.3f|%.3f|%s", view_start, view_end, self.quality)
  if self.spectrogram_key == key and self.spectrogram then return true end
  if self.spectrogram_error_key == key then return nil, self.spectrogram_error end

  close_spectrogram(self)
  self.spectrogram_key = key
  self.spectrogram_error_key = nil
  self.spectrogram_error = nil

  local profile = M.QUALITY.detail
  local memory_key=tostring(self.path)..'|'..key
  local remembered=recent_spectra[memory_key]
  if remembered then
    self.spectrogram=remembered
    self.cache_notice='Spectrogram reused from session memory'
    self.status=self.cache_notice
    return true
  end
  self.spectrogram_memory_key=memory_key
  local opts = {
    start_time = view_start, end_time = view_end,
    columns = profile.columns, rows = profile.rows, fft_size = profile.fft_size,
    sample_rate = self.source.sample_rate, channel_count = self.source.channels,
    analysed_channel_count = math.min(self.source.channels, 8),
    fft_channel_limit = 2, -- pick strongest channels per window; no phase cancellation
    min_frequency = 25, max_frequency = math.min(20000, self.source.sample_rate * 0.5),
    floor_db = -84, ceiling_db = -12,
  }
  -- Prebuilt FFT jobs use the WAV reader's exact frame duration. The playback
  -- engine's source duration can differ by a few milliseconds; key matching
  -- tolerates that while remaining strict about file fingerprint and FFT size.
  -- Bulk cache creation also uses the same defaults for sample/channel rates.
  local hit_ok, cached = pcall(SpectrogramCache.load, self.path, opts, self.options.cache, self.metadata and self.metadata.peak_path)
  if hit_ok and cached then
    self.spectrogram = cached
    remember(memory_key,cached)
    self.cache_notice = "Spectrogram loaded from disk cache"
    self.status = self.cache_notice
    self.error = nil
    return true
  end
  self.cache_notice = nil
  local started,why=self:start_lua_spectrogram(opts)
  if not started then return nil,why end
  if view_start == 0 and NativeBatch.supports(self.path) and NativeBatch.available() then
    local batch=NativeBatch.start('spectrogram',{{path=self.path,duration=opts.end_time}},
      {columns=opts.columns,rows=opts.rows,fft_size=opts.fft_size,workers=1,timeout=5})
    if batch then self.native_spectrogram=batch end
  end
  return true
end

function M:start_lua_spectrogram(opts)
  -- Isolate unexpected FFT/decoder errors: a spectrogram failure should not
  -- close the whole browser or prevent the native waveform from rendering.
  local ok, job, create_error = xpcall(Spectrogram.create, debug.traceback, self.path, {
    start_time = opts.start_time,
    end_time = opts.end_time,
    columns = opts.columns,
    rows = opts.rows,
    fft_size = opts.fft_size,
    max_fft_channels = opts.fft_channel_limit,
    min_frequency = opts.min_frequency,
    max_frequency = opts.max_frequency,
  })
  if not ok then
    create_error = job
    job = nil
  end
  if not job then
    self.spectrogram_error_key = self.spectrogram_key
    self.spectrogram_error = create_error
    self.error = create_error
    self.status = "Spectrogram unavailable"
    return nil, create_error
  end
  self.spectrogram = job
  self.status = "Analyzing spectrogram"
  self.error = nil
  return true
end

function M:step_spectrogram(max_columns, time_budget)
  if not self.spectrogram then return false end
  if self.spectrogram.complete then return true, 1 end
  local ok, complete, progress_or_error
  local payload
  if self.native_spectrogram then
    local results=NativeBatch.poll(self.native_spectrogram)
    if results~=nil then
      self.native_spectrogram=nil
      local result=results and results[1]
      local fingerprint=result and Analyzer.signature(self.path)
      if fingerprint and result.signature~='' and fingerprint:sub(1,#result.signature)==result.signature then
        local opts={}
        for k,v in pairs(self.spectrogram) do opts[k]=v end
        opts.end_time=result.duration;opts.sample_rate=result.rate;opts.channel_count=result.channels
        opts.analysed_channel_count=math.min(result.channels,8)
        opts.max_frequency=math.min(20000,result.rate*.5)
        local decoded=SpectrogramCache.from_payload(self.path,opts,result.payload)
        if decoded then
          Spectrogram.close(self.spectrogram)
          self.spectrogram=decoded;payload=result.payload
          ok,complete=true,true
        end
      end
    end
  end
  if not complete then
    ok,complete,progress_or_error=xpcall(
      Spectrogram.step,debug.traceback,self.spectrogram,max_columns or 3,time_budget)
  end
  if not ok then
    progress_or_error = complete
    complete = nil
  end
  if complete == nil then
    close_spectrogram(self)
    self.spectrogram_error_key = self.spectrogram_key
    self.spectrogram_error = progress_or_error
    self.error = progress_or_error
    self.status = "Spectrogram analysis failed"
    return nil, progress_or_error
  end
  if complete then
    if self.native_spectrogram then NativeBatch.cancel(self.native_spectrogram);self.native_spectrogram=nil end
    remember(self.spectrogram_memory_key,self.spectrogram)
    local peak_path=self.metadata and self.metadata.peak_path
    local saved_ok,saved
    if payload then
      saved_ok,saved=pcall(SpectrogramCache.save_payload,self.path,self.spectrogram,payload,self.options.cache,peak_path)
    else
      saved_ok,saved=pcall(SpectrogramCache.save,self.path,self.spectrogram,self.options.cache,peak_path)
    end
    if saved_ok and saved then
      self.cache_notice='Spectrogram saved to disk cache'
      self.status='Spectrogram ready'
    else
      self.cache_notice='Spectrogram ready in memory (cache write failed; check cache folder access)'
      self.status=self.cache_notice
    end
    return true,1
  end
  -- 100% is reserved for the COMPLETE + cache-write phase, not rounded FFT.
  self.status = string.format("Analyzing spectrogram %.0f%%", math.min(99,(progress_or_error or 0)*100))
  return false, progress_or_error
end

function M:tick()
  if self.peak_build_state == "running" then self:step_peak_build() end
  if self.mode ~= "waveform" and self.spectrogram and not self.spectrogram.complete then
    self:step_spectrogram(LIVE_FFT_MAX_COLUMNS, LIVE_FFT_BUDGET)
  end
end

function M:close()
  if self.closed then return end
  self:clear_current()
  self.closed = true
  self.status = "Closed"
end

return M
