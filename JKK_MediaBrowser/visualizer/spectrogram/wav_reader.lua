-- @noindex
--[[
JKK Media Browser
Module: visualizer.spectrogram.wav_reader
version: 1.0.0

Read-only, on-demand WAV sample reader for the selected file only.
Supported: RIFF/RIFX WAVE PCM 8/16/24/32-bit and IEEE float 32/64-bit,
including WAVE_FORMAT_EXTENSIBLE subformats PCM and IEEE float.
No full-file decode is performed; FFT windows are read by seeking to the
required sample frames. This module is deliberately not used by DB indexing.
]]

local M = {}
M.VERSION = "0.1.0"

local function read_u16(data, position, endian)
  if not data or #data < position + 1 then return nil end
  local b1, b2 = data:byte(position, position + 1)
  if endian == ">" then return b1 * 256 + b2 end
  return b1 + b2 * 256
end

local function read_u32(data, position, endian)
  if not data or #data < position + 3 then return nil end
  local b1, b2, b3, b4 = data:byte(position, position + 3)
  if endian == ">" then
    return ((b1 * 256 + b2) * 256 + b3) * 256 + b4
  end
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function read_u64(data, position, endian)
  if not data or #data < position + 7 then return nil end
  local lo, hi
  if endian == ">" then
    hi = read_u32(data, position, endian)
    lo = read_u32(data, position + 4, endian)
  else
    lo = read_u32(data, position, endian)
    hi = read_u32(data, position + 4, endian)
  end
  return hi * 4294967296 + lo
end

local function safe_seek(file, position)
  local ok, result = pcall(file.seek, file, "set", position)
  return ok and result ~= nil
end

local function parse_fmt(data, endian)
  if #data < 16 then return nil, "WAV fmt chunk is shorter than 16 bytes" end

  local format_tag = read_u16(data, 1, endian)
  local channels = read_u16(data, 3, endian)
  local sample_rate = read_u32(data, 5, endian)
  local byte_rate = read_u32(data, 9, endian)
  local block_align = read_u16(data, 13, endian)
  local bits_per_sample = read_u16(data, 15, endian)
  local valid_bits = bits_per_sample

  if format_tag == 0xFFFE then
    if #data < 40 then
      return nil, "WAVE_FORMAT_EXTENSIBLE fmt chunk is shorter than 40 bytes"
    end
    valid_bits = read_u16(data, 19, endian) or bits_per_sample
    local subformat = read_u32(data, 25, endian)
    if subformat == 1 then
      format_tag = 1
    elseif subformat == 3 then
      format_tag = 3
    else
      return nil, string.format("Unsupported WAVE extensible subformat: 0x%08X", subformat or 0)
    end
  end

  if format_tag ~= 1 and format_tag ~= 3 then
    return nil, string.format("Compressed WAV encoding is not supported for FFT spectrogram (format 0x%04X)", format_tag or 0)
  end
  if not channels or channels < 1 or channels > 64 then
    return nil, "Invalid or unsupported WAV channel count"
  end
  if not sample_rate or sample_rate < 1 then return nil, "Invalid WAV sample rate" end
  if not block_align or block_align < 1 then return nil, "Invalid WAV block alignment" end
  if format_tag == 1 and not ({ [8] = true, [16] = true, [24] = true, [32] = true })[bits_per_sample] then
    return nil, "PCM WAV must be 8, 16, 24, or 32-bit for FFT spectrogram"
  end
  if format_tag == 3 and bits_per_sample ~= 32 and bits_per_sample ~= 64 then
    return nil, "IEEE-float WAV must be 32-bit or 64-bit for FFT spectrogram"
  end

  local bytes_per_sample = math.ceil(bits_per_sample / 8)
  if block_align < channels * bytes_per_sample then
    return nil, "WAV block alignment is smaller than the interleaved channel frame"
  end

  local sample_pack
  if format_tag == 3 then
    sample_pack = bits_per_sample == 32 and "f" or "d"
  else
    sample_pack = bits_per_sample == 8 and "B" or ("i" .. bytes_per_sample)
  end
  return {
    format_tag = format_tag,
    channels = channels,
    sample_rate = sample_rate,
    byte_rate = byte_rate,
    block_align = block_align,
    bits_per_sample = bits_per_sample,
    valid_bits = valid_bits,
    bytes_per_sample = bytes_per_sample,
    endian = endian,
    sample_pack = endian .. sample_pack,
    sample_scale = format_tag == 1 and 2 ^ (1 - bits_per_sample) or nil,
    sample_bias = bits_per_sample == 8 and 128 or 0,
  }
end

function M.open(path)
  if type(path) ~= "string" or path == "" then return nil, "WAV reader requires a file path" end
  local file, open_error = io.open(path, "rb")
  if not file then return nil, "Could not open selected WAV: " .. tostring(open_error) end

  local header = file:read(12)
  if not header or #header < 12 then
    file:close()
    return nil, "File is too short to be a RIFF/WAVE file"
  end

  local riff_id = header:sub(1, 4)
  local endian
  if riff_id == "RIFF" or riff_id == "RF64" then endian = "<"
  elseif riff_id == "RIFX" then endian = ">"
  else
    file:close()
    return nil, "Selected file is not a RIFF/RIFX/RF64 WAV"
  end
  if header:sub(9, 12) ~= "WAVE" then
    file:close()
    return nil, "RIFF container does not contain WAVE data"
  end

  local fmt_data, ds64_data_size, data_chunks = nil, nil, {}
  local fmt, frame_total = nil, 0

  while true do
    local chunk_header = file:read(8)
    if not chunk_header or #chunk_header < 8 then break end
    local chunk_id = chunk_header:sub(1, 4)
    local chunk_size = read_u32(chunk_header, 5, endian)
    local data_offset = file:seek()
    if not chunk_size or not data_offset then break end

    if chunk_id == "fmt " then
      local amount = math.min(chunk_size, 256)
      fmt_data = file:read(amount)
      if not fmt_data or #fmt_data < math.min(chunk_size, 16) then
        file:close()
        return nil, "Could not read the WAV fmt chunk"
      end
      fmt, open_error = parse_fmt(fmt_data, endian)
      if not fmt then
        file:close()
        return nil, open_error
      end
    elseif chunk_id == "ds64" then
      local ds64 = file:read(math.min(chunk_size, 64))
      if ds64 and #ds64 >= 16 then ds64_data_size = read_u64(ds64, 9, "<") end
    elseif chunk_id == "data" then
      local effective_size = chunk_size
      if chunk_size == 0xFFFFFFFF and ds64_data_size then effective_size = ds64_data_size end
      data_chunks[#data_chunks + 1] = {
        offset = data_offset,
        size = effective_size,
      }
    end

    local next_offset = data_offset + chunk_size + (chunk_size % 2)
    if chunk_id == "data" and chunk_size == 0xFFFFFFFF and ds64_data_size then
      next_offset = data_offset + ds64_data_size + (ds64_data_size % 2)
    end
    if not safe_seek(file, next_offset) then break end
  end

  if not fmt then
    file:close()
    return nil, "WAV fmt chunk was not found"
  end
  if #data_chunks == 0 then
    file:close()
    return nil, "WAV data chunk was not found"
  end

  for _, chunk in ipairs(data_chunks) do
    chunk.frames = math.floor(chunk.size / fmt.block_align)
    chunk.first_frame = frame_total
    frame_total = frame_total + chunk.frames
  end
  if frame_total < 1 then
    file:close()
    return nil, "WAV contains no complete sample frames"
  end

  local reader = {
    file = file,
    path = path,
    format = fmt,
    data_chunks = data_chunks,
    total_frames = frame_total,
    duration = frame_total / fmt.sample_rate,
    closed = false,
  }
  return reader
end

-- Read a time-localized mono mix window. Frames outside the file are zero-padded.
-- start_frame is zero-based and may be negative to center the FFT at file start.
function M.read_channel_windows(reader, start_frame, frame_count, max_channels)
  if not reader or reader.closed or not reader.file then
    return nil, "WAV reader is closed"
  end
  start_frame = math.floor(tonumber(start_frame) or 0)
  frame_count = math.floor(tonumber(frame_count) or 0)
  if frame_count < 1 then return nil, "WAV read window must contain at least one frame" end

  local fmt = reader.format
  local channel_count = math.min(fmt.channels, math.max(1, math.floor(tonumber(max_channels) or fmt.channels)))
  local unpack_sample = string.unpack
  local pack, scale, bias = fmt.sample_pack, fmt.sample_scale, fmt.sample_bias
  local stride, sample_bytes = fmt.block_align, fmt.bytes_per_sample
  local out = {}
  for channel = 1, channel_count do
    local samples = {}
    for frame = 1, frame_count do samples[frame] = 0 end
    out[channel] = samples
  end

  local wanted_start = math.max(0, start_frame)
  local wanted_end = math.min(reader.total_frames, start_frame + frame_count)
  if wanted_end <= wanted_start then return out, channel_count end

  for _, chunk in ipairs(reader.data_chunks) do
    local chunk_start = chunk.first_frame
    local chunk_end = chunk.first_frame + chunk.frames
    local overlap_start = math.max(wanted_start, chunk_start)
    local overlap_end = math.min(wanted_end, chunk_end)

    if overlap_end > overlap_start then
      local frames = overlap_end - overlap_start
      local chunk_frame_offset = overlap_start - chunk_start
      local byte_offset = chunk.offset + chunk_frame_offset * fmt.block_align
      local byte_count = frames * fmt.block_align
      if not safe_seek(reader.file, byte_offset) then
        return nil, "Could not seek to the selected WAV sample window"
      end
      local raw = reader.file:read(byte_count)
      if not raw or #raw < frames * fmt.block_align then
        return nil, "WAV sample data ended unexpectedly while reading the FFT window"
      end

      local output_offset = overlap_start - start_frame
      for frame = 0, frames - 1 do
        local sample_pos = frame * stride + 1
        local output_index = output_offset + frame + 1
        for channel = 1, channel_count do
          local value = unpack_sample(pack, raw, sample_pos)
          if scale then
            value = (value - bias) * scale
          elseif value ~= value then
            value = 0
          elseif value > 1 then
            value = 1
          elseif value < -1 then
            value = -1
          end
          out[channel][output_index] = value
          sample_pos = sample_pos + sample_bytes
        end
      end
    end
  end

  return out, channel_count
end

-- Compatibility helper for callers that intentionally need an arithmetic
-- downmix. The spectrogram engine uses read_channel_windows instead so
-- phase-opposed channels cannot cancel each other before spectral analysis.
function M.read_mono_window(reader, start_frame, frame_count)
  local channels, channel_count_or_error = M.read_channel_windows(reader, start_frame, frame_count)
  if not channels then return nil, channel_count_or_error end
  local channel_count = channel_count_or_error
  local frame_count_actual = math.floor(tonumber(frame_count) or 0)
  local mono = {}
  for frame = 1, frame_count_actual do
    local sum = 0
    for channel = 1, channel_count do
      sum = sum + (channels[channel][frame] or 0)
    end
    mono[frame] = sum / channel_count
  end
  return mono
end

function M.close(reader)
  if not reader or reader.closed then return end
  reader.closed = true
  if reader.file then
    pcall(reader.file.close, reader.file)
    reader.file = nil
  end
end

return M
