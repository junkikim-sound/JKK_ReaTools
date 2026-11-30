-- @noindex
--[[
JKK Media Browser - standalone SWS CF_Preview playback
Phase 4a / v2.8.0

No tracks, takes, project transport, edit cursor or media files are modified.
CF_CreatePreview doesn't own its source. Following the SWS preview reference,
release the source after CF_Preview_Play; never call CF_Preview_StopAll.
]]

local M = {}
M.VERSION = "1.0.0"

local function clamp(number, low, high)
  return math.min(high, math.max(low, tonumber(number) or low))
end

local REQUIRED = {
  "PCM_Source_CreateFromFile", "PCM_Source_Destroy", "CF_CreatePreview",
  "CF_Preview_Play", "CF_Preview_Stop", "CF_Preview_SetValue",
  "CF_Preview_GetValue",
}

function M.check_api()
  local r = reaper
  local missing = {}
  for _, name in ipairs(REQUIRED) do
    if type(r) ~= "table" or type(r[name]) ~= "function" then
      missing[#missing + 1] = name
    end
  end
  if #missing > 0 then
    return nil, "SWS Preview API missing: " .. table.concat(missing, ", ") .. ". Update SWS Extension."
  end
  return true
end

local function safe_destroy(source)
  if source and reaper and type(reaper.PCM_Source_Destroy) == "function" then
    pcall(reaper.PCM_Source_Destroy, source)
  end
end

local function safe_stop(preview)
  if preview and reaper and type(reaper.CF_Preview_Stop) == "function" then
    pcall(reaper.CF_Preview_Stop, preview)
  end
end

function M.new()
  local supported, reason = M.check_api()
  return setmetatable({
    supported = supported == true, error = reason,
    path = nil, playback_path = nil, duration = 0, preview = nil, preview_right = nil, playing = false,
    position = 0, offset = 0, region_end = 0, reversed = false,
    loop = false, auto_play = false, reverse = false, mono = false,
    pitch = 0, playrate = 1, gain_db = 0, preserve_pitch = false,
    status = supported and "Ready" or "SWS preview unavailable",
    clock_start = nil, clock_position = 0,
    -- SWS D_POSITION is the *output clock*, not the PCM source timeline.
    -- cf. sws/cfillion/preview.cpp and pitchshiftsource.cpp.
    sws_time_anchor = 0, source_time_anchor = 0, last_sws_time = nil,
    closed = false,
  }, { __index = M })
end

local function now()
  if reaper and type(reaper.time_precise) == "function" then
    local ok, value = pcall(reaper.time_precise)
    if ok and type(value) == "number" then return value end
  end
  return os.clock()
end

-- Convert SWS's real-time play clock to the exact source timeline used
-- to draw the waveform. 0.66x must advance 0.66 source seconds per second.
-- Anchors prevent discontinuity when playrate changes during playback.
function M:source_local_position(raw, allow_wrap)
  local length=math.max(0,self.region_end-self.offset)
  local output_seconds=math.max(0,tonumber(raw) or 0)
  if allow_wrap and self.loop and self.last_sws_time
      and output_seconds < self.last_sws_time - 0.05 then
    self.sws_time_anchor=0
    self.source_time_anchor=0
  end
  self.last_sws_time=output_seconds
  local value=(self.source_time_anchor or 0)
    +(output_seconds-(self.sws_time_anchor or 0))*self.playrate
  if self.loop and length>0 then return value%length end
  return clamp(value,0,length)
end

function M:clock_local_position(timestamp)
  if not self.clock_start then return self.clock_position or 0 end
  local length = math.max(0, self.region_end - self.offset)
  local value = (self.clock_position or 0) + math.max(0, timestamp - self.clock_start) * self.playrate
  if self.loop and length > 0 then return value % length end
  return math.min(length, value)
end

function M:stop()
  -- Dual-mono uses two hardware-channel previews; always release both.
  local left,right=self.preview,self.preview_right
  self.preview,self.preview_right=nil,nil -- prevent double-stop on reentry
  if right then safe_stop(right) end
  if left then safe_stop(left) end
  self.playing = false
  self.last_sws_time = nil
  self.sws_time_anchor = 0
  self.source_time_anchor = 0
  self.clock_start = nil
  self.position_mode = nil
  self.sws_base_time = nil
  self.sws_base_position = nil
  if not self.closed then self.status = "Stopped" end
end

function M:set_item(path, duration)
  path = type(path) == "string" and path or nil
  duration = math.max(0, tonumber(duration) or 0)
  if self.path == path and self.duration == duration then return false end
  self:stop()
  self.path = path
  self.playback_path = nil -- optional rendered MIDI WAV (original selection stays in path)
  self.duration = duration
  self.position = 0
  self.last_sws_time = nil
  self.sws_time_anchor = 0
  self.source_time_anchor = 0
  self.clock_position = 0
  self.clock_start = nil
  self.position_mode = nil
  self.sws_base_time = nil
  self.sws_base_position = nil
  self.offset = 0
  self.region_end = duration
  self.reversed = false
  if self.supported then self.error = nil end
  self.status = (not self.supported and "SWS preview unavailable")
    or (path and "Ready to preview" or "No file selected")
  return true
end

local function set_preview_value(preview, name, value)
  local ok, accepted = pcall(reaper.CF_Preview_SetValue, preview, name, value)
  if not ok or accepted ~= true then
    return nil, "SWS rejected " .. name .. (not ok and (": " .. tostring(accepted)) or "")
  end
  return true
end

function M:set_option(name, value)
  local fields = {
    loop = true, auto_play = true, reverse = true, mono = true,
    pitch = true, playrate = true, gain_db = true, preserve_pitch = true,
  }
  if not fields[name] then return nil, "Unknown preview option: " .. tostring(name) end
  if name == "pitch" then value = clamp(value, -24, 24)
  elseif name == "playrate" then value = clamp(value, 0.25, 2)
  elseif name == "gain_db" then value = clamp(value, -36, 6)
  else value = not not value end
  -- v2.8.11: playback rate is pure resampling (tape-style varispeed).
  -- Never re-enable the pitch-preservation stretcher from legacy saved state.
  if name == "preserve_pitch" then value = false end

  if self[name] == value then return true end
  -- When rate changes, retain the last source sample position. SWS returns
  -- output-clock D_POSITION, whose rate-independent increment was why the old
  -- playhead moved at 1x even while the sound was playing at 0.66x.
  if name=='playrate' and self.preview and self.playing then
    local ok,valid,raw=pcall(reaper.CF_Preview_GetValue,self.preview,'D_POSITION')
    if ok and valid and type(raw)=='number' then
      local source_pos=self:source_local_position(raw,true)
      self.sws_time_anchor=raw
      self.source_time_anchor=source_pos
      self.position=self.reversed and self.region_end-source_pos or self.offset+source_pos
    end
  end
  local previous_value=self[name]
  self[name] = value
  if not self.preview or not self.playing then return true end

  -- SWS's 1024 output flag is one *hardware* mono channel, not stereo.
  -- Restart both previews at the current source position when changing the
  -- topology, rather than temporarily sending mono to the left only.
  if name=='mono' then
    local position=self.position
    local ok,valid,raw=pcall(reaper.CF_Preview_GetValue,self.preview,'D_POSITION')
    if ok and valid and type(raw)=='number' then
      local source_pos=self:source_local_position(raw,true)
      position=self.reversed and self.region_end-source_pos or self.offset+source_pos
    end
    local first,last=self.offset,self.region_end
    local played,err=self:play(position,first,last)
    if not played then self[name]=previous_value;return nil,err end
    return true
  end

  -- Reverse changes the SECTION source; the UI restarts the preview explicitly.
  if name == "reverse" or name == "auto_play" then return true end
  local key, applied = nil, nil
  if name == "loop" then key, applied = "B_LOOP", value and 1 or 0
  elseif name == "pitch" then key, applied = "D_PITCH", value
  elseif name == "playrate" then key, applied = "D_PLAYRATE", value
  elseif name == "gain_db" then key, applied = "D_VOLUME", math.exp(value * math.log(10) / 20)
  elseif name == "preserve_pitch" then key, applied = "B_PPITCH", 0 end
  if key then
    for _,active in ipairs({self.preview,self.preview_right}) do
      if active then
        local ok,err=set_preview_value(active,key,applied)
        if not ok then
          self.error=err
          self:stop()
          return nil,err
        end
      end
    end
  end
  return true
end

local function select_region(self, selection_start, selection_end)
  local total = self.duration
  local a = clamp(selection_start, 0, total)
  local b = clamp(selection_end, 0, total)
  if selection_start ~= nil and selection_end ~= nil and b - a >= 0.005 then
    return a, b
  end
  return 0, total
end

function M:play(cursor, selection_start, selection_end, opts)
  if self.closed then return nil, "Preview already closed" end
  if not self.supported then return nil, self.error or "SWS preview unavailable" end
  if not self.path or self.path == "" then return nil, "No file selected" end
  if self.duration <= 0 then return nil, "Invalid audio duration" end

  self:stop()
  self.error = nil
  local offset, region_end = select_region(self, selection_start, selection_end)
  local region_length = region_end - offset
  local use_section = self.reverse or offset > 0 or region_end < self.duration
  if use_section and (type(reaper.PCM_Source_CreateFromType) ~= "function" or
                      type(reaper.CF_PCM_Source_SetSectionInfo) ~= "function") then
    self.error = "SWS SECTION API unavailable (required for range or reverse playback)"
    self.status = "Preview unavailable"
    return nil, self.error
  end

  local ok_source, source = pcall(reaper.PCM_Source_CreateFromFile, self.playback_path or self.path)
  if not ok_source or not source then
    self.error = "Could not open preview media: " .. tostring(not ok_source and source or self.path)
    self.status = "Preview unavailable"
    return nil, self.error
  end

  if use_section then
    local ok_section, section = pcall(reaper.PCM_Source_CreateFromType, "SECTION")
    if not ok_section or not section then
      safe_destroy(source)
      self.error = "Could not create SECTION preview source"
      return nil, self.error
    end
    -- For reverse, the local SECTION timeline goes from end to start.
    local ok_bind, accepted = pcall(reaper.CF_PCM_Source_SetSectionInfo,
      section, source, offset, region_length, self.reverse)
    safe_destroy(source)
    if not ok_bind or accepted == false then
      safe_destroy(section)
      self.error = "Could not configure SECTION preview source: " .. tostring(accepted)
      return nil, self.error
    end
    source = section
  end

  local ok_preview,preview=pcall(reaper.CF_CreatePreview,source)
  if not ok_preview or not preview then
    safe_destroy(source)
    self.error="SWS CF_CreatePreview failed: "..tostring(preview)
    self.status="Preview unavailable"
    return nil,self.error
  end
  local right=nil
  if self.mono then
    local ok_right,result=pcall(reaper.CF_CreatePreview,source)
    if not ok_right or not result then
      safe_stop(preview)
      safe_destroy(source)
      self.error="SWS dual-mono preview creation failed: "..tostring(result)
      self.status="Preview unavailable"
      return nil,self.error
    end
    right=result
  end
  local previews={preview}
  if right then previews[#previews+1]=right end
  local function fail_preview(message,status)
    for _,active in ipairs(previews) do safe_stop(active) end
    safe_destroy(source)
    self.error=message
    self.status=status or 'Preview setup failed'
    return nil,message
  end

  local start_position
  if type(cursor)~='number' or cursor<offset or cursor>=region_end then
    start_position=self.reverse and region_end or offset
  else
    start_position=cursor
  end
  local local_pos=self.reverse and (region_end-start_position) or (start_position-offset)
  local_pos=clamp(local_pos,0,math.max(0,region_length-0.001))
  local settings={
    {"B_LOOP",self.loop and 1 or 0},
    {"D_VOLUME",opts and opts.mute==true and 0 or math.exp(self.gain_db*math.log(10)/20)},
    {"D_PLAYRATE",self.playrate},
    {"B_PPITCH",0},
    {"D_PITCH",self.pitch},
  }
  for i,active in ipairs(previews) do
    -- Two identical native mono downmixes route independently to hardware
    -- channels 0 (left) and 1 (right). No project track or monitor FX.
    local output=self.mono and (1024+i-1) or 0
    local valid,err=set_preview_value(active,'I_OUTCHAN',output)
    if not valid then return fail_preview(err) end
    for _,kv in ipairs(settings) do
      local success,setting_err=set_preview_value(active,kv[1],kv[2])
      if not success then return fail_preview(setting_err) end
    end
  end
  for _,active in ipairs(previews) do
    local ok_play,started=pcall(reaper.CF_Preview_Play,active)
    if not ok_play or started~=true then
      return fail_preview('SWS CF_Preview_Play failed: '..tostring(started),'Preview start failed')
    end
  end
  -- The SWS preview duplicates its PCM source; release the original once.
  safe_destroy(source)
  local raw_seek=local_pos/math.max(self.playrate,0.01)
  for _,active in ipairs(previews) do
    local seek_ok,seek_err=set_preview_value(active,'D_POSITION',raw_seek)
    if not seek_ok then
      for _,pv in ipairs(previews) do safe_stop(pv) end
      self.error=seek_err
      self.status='Preview seek failed'
      return nil,seek_err
    end
  end
  self.preview=preview
  self.preview_right=right
  self.playing = true
  self.offset = offset
  self.region_end = region_end
  self.reversed = self.reverse
  self.position = start_position
  self.sws_time_anchor = raw_seek
  self.source_time_anchor = local_pos
  self.last_sws_time = raw_seek
  self.clock_position = local_pos
  self.clock_start = now()
  self.position_mode = nil
  self.sws_base_time = nil
  self.sws_base_position = nil
  self.status = "Playing"
  return true
end

function M:seek(time)
  time = clamp(time, 0, self.duration)
  if not self.playing or not self.preview then
    self.position = time
    return true
  end
  local position = clamp(time, self.offset, self.region_end)
  local local_pos = self.reversed and (self.region_end - position) or (position - self.offset)
  local_pos = clamp(local_pos, 0, math.max(0, self.region_end - self.offset - 0.001))
  -- Seeking SWS requires output-clock time, not original source seconds.
  local raw_seek=local_pos/math.max(self.playrate,0.01)
  for _,active in ipairs({self.preview,self.preview_right}) do
    if active then
      local ok,err=set_preview_value(active,"D_POSITION",raw_seek)
      if not ok then
        self.error=err
        self:stop()
        return nil,err
      end
    end
  end
  self.position = position
  self.sws_time_anchor = raw_seek
  self.source_time_anchor = local_pos
  self.last_sws_time = raw_seek
  self.clock_position = local_pos
  self.clock_start = now()
  self.position_mode = nil
  self.sws_base_time = nil
  self.sws_base_position = nil
  return true
end

function M:tick()
  if not self.playing or not self.preview then return false end
  local ok, valid, pos = pcall(reaper.CF_Preview_GetValue, self.preview, "D_POSITION")
  if not ok or not valid or type(pos) ~= "number" then
    -- Finished SWS previews are automatically destroyed at the defer boundary.
    -- Do not call Stop on an object already invalidated by SWS.
    self.preview = nil
    self.preview_right = nil
    self.playing = false
    self.status = "Playback finished"
    self.position = self.reversed and self.offset or self.region_end
    return false
  end
  -- SWS m_reg.curpos is a clock in seconds of rendered output. Its
  -- PitchShiftSource_Audio reads the ORIGINAL audio at time_s * m_rate.
  -- Convert using source-domain anchors; do not extrapolate from UI frames.
  local local_pos=self:source_local_position(pos,true)
  self.position = self.reversed and (self.region_end-local_pos) or (self.offset+local_pos)
  return true
end

function M:close()
  if self.closed then return end
  self:stop()
  self.closed = true
  self.path = nil
  self.playback_path = nil
  self.status = "Closed"
end

return M
