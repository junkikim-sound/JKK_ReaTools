-- @noindex
-- JKK Media Browser - sausage merge writer (Phase 2).
--
-- Joins N WAV files into one without decoding anything: the audio bytes of
-- every member are copied verbatim into a single data chunk. Metadata comes
-- from the FIRST member, byte for byte, with only the few fields that must
-- change patched through database/metadata/wav_writer.lua.
--
-- Cooperative: begin() plans the whole file, step() copies one budget worth
-- of bytes per call, and the result is published with an atomic rename only
-- after the temporary file passes inspection.
--
-- Spec: docs/sausage_merge_spec.md section 6.

local WavWriter = require('database.metadata.wav_writer')
local Naming = require('sausage.naming')

local M = {}

M.COPY = 1024 * 1024        -- bytes per read/write block
M.MAX_RIFF = 0xFFFFFFFF     -- 32-bit RIFF ceiling, minus the 8 byte header
M.TEMP_SUFFIX = '.jkk_sausage.tmp.wav'

-- Rebuilt or meaningless after a merge, so they are never inherited.
-- 'fact' is regenerated from the new frame count when the source had one.
M.DROP_CHUNKS = { ['cue '] = true, ['smpl'] = true, ['plst'] = true, ['fact'] = true }

M.FORMAT_PCM = 1
M.FORMAT_FLOAT = 3
M.FORMAT_EXTENSIBLE = 0xFFFE

local function fail(message) return nil, message end
local function uint(value) return string.pack('<I4', value) end

local function basename(path) return tostring(path):match('[^/\\]+$') or tostring(path) end
local function strip_extension(name) return (tostring(name):gsub('%.[^%.]*$', '')) end

local function padded(size) return size + (size % 2) end

----------------------------------------------------------------------
-- source inspection
----------------------------------------------------------------------

local function read_chunk_bytes(path, chunk)
  local file = io.open(path, 'rb')
  if not file then return fail('Cannot open ' .. path) end
  file:seek('set', chunk.at)
  local bytes = file:read(chunk.size)
  file:close()
  if not bytes or #bytes ~= chunk.size then return fail('Truncated chunk in ' .. path) end
  return bytes
end

-- An 'adtl' LIST holds cue labels; an 'INFO' LIST is metadata worth keeping.
local function is_label_list(path, chunk)
  if chunk.id ~= 'LIST' or chunk.size < 4 then return false end
  local file = io.open(path, 'rb')
  if not file then return false end
  file:seek('set', chunk.at)
  local kind = file:read(4)
  file:close()
  return kind == 'adtl'
end

local function describe_format(fmt)
  if #fmt < 16 then return fail('fmt chunk shorter than 16 bytes') end
  local tag, channels, rate, _, block, bits = string.unpack('<I2I2I4I4I2I2', fmt)
  if tag == M.FORMAT_EXTENSIBLE then
    if #fmt < 26 then return fail('WAVE_FORMAT_EXTENSIBLE without a SubFormat GUID') end
    local sub = string.unpack('<I2', fmt, 25)
    if sub ~= M.FORMAT_PCM and sub ~= M.FORMAT_FLOAT then
      return fail('Unsupported extensible SubFormat ' .. sub)
    end
  elseif tag ~= M.FORMAT_PCM and tag ~= M.FORMAT_FLOAT then
    return fail('Only PCM and IEEE float WAV files can be joined (format ' .. tag .. ')')
  end
  if rate == 0 or channels == 0 or bits == 0 then return fail('fmt chunk has a zero field') end
  if block == 0 then block = channels * math.ceil(bits / 8) end
  return { tag = tag, channels = channels, rate = rate, block = block, bits = bits }
end

-- Everything begin() needs to know about one member.
local function survey(path)
  local doc, err = WavWriter.inspect(path)
  if not doc then return fail(basename(path) .. ': ' .. tostring(err)) end

  local fmt_chunk, data_chunk, has_fact
  for _, chunk in ipairs(doc.chunks) do
    if chunk.id == 'fmt ' then fmt_chunk = chunk
    elseif chunk.id == 'data' then data_chunk = chunk
    elseif chunk.id == 'fact' then has_fact = true end
  end
  if not fmt_chunk or not data_chunk then return fail(basename(path) .. ': no fmt/data chunk') end

  local fmt, why = read_chunk_bytes(path, fmt_chunk)
  if not fmt then return nil, why end

  return { path = path, doc = doc, fmt = fmt, data = data_chunk, fact = has_fact }
end

----------------------------------------------------------------------
-- metadata changes applied to the inherited chunks (spec 6.3)
----------------------------------------------------------------------

local BWF_DESCRIPTION_MAX = 255

-- Upper case, every separator a single space: the shape Soundminer stores a
-- file name in. Used only to decide whether a name field still mirrors the
-- source file name.
function M.loose_name(text)
  local value = tostring(text or ''):upper():gsub('[^%w]+', ' ')
  return (value:gsub('^%s+', ''):gsub('%s+$', ''))
end

local function metadata_changes(first, options)
  local changes = {}
  if not options.patch_metadata then return changes end

  local wanted = { 'IXML:USER:DESCRIPTION', 'BWF:Description',
    'INFO:INAM', 'IXML:USER:FILENAME', 'IXML:USER:TRACKTITLE' }
  local values = WavWriter.read(first.path, wanted) or {}

  if options.count_token then
    local count, part, parts = options.count, options.part, options.parts
    local ixml = values['IXML:USER:DESCRIPTION']
    if ixml and ixml ~= '' then
      changes['IXML:USER:DESCRIPTION'] = Naming.token(ixml, count, part, parts)
    end
    local bwf = values['BWF:Description']
    if bwf and bwf ~= '' then
      local patched = Naming.token(bwf, count, part, parts)
      -- bext Description is a fixed 256 byte field; never lose text over a token.
      if #patched <= BWF_DESCRIPTION_MAX then changes['BWF:Description'] = patched end
    end
  end

  -- Only replace a name field that still holds the SOURCE file name. A value
  -- the user typed by hand is left alone. Soundminer stores the name folded
  -- to upper case with separators as spaces ('EXPLDSGN ENERGY TRANS 01 PGN
  -- EE'), so compare that way too and answer in the same shape.
  local source_name = basename(first.path)
  local target_name = options.output_name and basename(options.output_name) or nil
  if target_name then
    for _, key in ipairs({ 'INFO:INAM', 'IXML:USER:FILENAME', 'IXML:USER:TRACKTITLE' }) do
      local current = values[key]
      if current and current ~= '' then
        if current == source_name then changes[key] = target_name
        elseif current == strip_extension(source_name) then
          changes[key] = strip_extension(target_name)
        elseif M.loose_name(current) == M.loose_name(strip_extension(source_name)) then
          changes[key] = M.loose_name(strip_extension(target_name))
        end
      end
    end
  end

  -- A joined file has no single original timecode.
  if first.doc.by_id.bext then changes['BWF:TimeReference'] = '0' end

  return changes
end

-- bext CodingHistory is free text after the 602 byte header. wav_writer does
-- not expose it, and we own these bytes here, so the line is appended during
-- the merge instead.
local function with_coding_history(payload, format, count)
  if not payload or #payload < 602 then return payload end
  local line = string.format('A=PCM,F=%d,W=%d,M=%s,T=JKK MediaBrowser sausage %d files',
    format.rate, format.bits,
    format.channels == 1 and 'mono' or (format.channels == 2 and 'stereo' or format.channels .. 'ch'),
    count)
  local history = payload:sub(603)
  if history ~= '' and not history:match('[\r\n]$') then history = history .. '\r\n' end
  return payload:sub(1, 602) .. history .. line .. '\r\n'
end

----------------------------------------------------------------------
-- cue points and labels (spec 6.4)
----------------------------------------------------------------------

local function cue_chunks(marks)
  local points = {}
  local labels = { 'adtl' }
  for index, mark in ipairs(marks) do
    points[#points + 1] = string.pack('<I4I4c4I4I4I4', index, mark.frame, 'data', 0, 0, mark.frame)
    local text = mark.label .. '\0'
    if #text % 2 == 1 then text = text .. '\0' end
    labels[#labels + 1] = 'labl' .. uint(4 + #mark.label + 1) .. uint(index) .. text
  end
  local cue = 'cue ' .. uint(4 + #points * 24) .. uint(#points) .. table.concat(points)
  local adtl = table.concat(labels)
  return cue .. 'LIST' .. uint(#adtl) .. adtl
end

----------------------------------------------------------------------
-- planning
----------------------------------------------------------------------

M.DEFAULTS = {
  gap_seconds     = 1.0,    -- silence between variations
  markers         = true,   -- cue point + label per variation
  patch_metadata  = true,
  count_token     = true,   -- append ' x<N>' to the Description fields
  coding_history  = true,
  count           = nil,    -- defaults to the member count
  part            = nil,
  parts           = nil,
  output_name     = nil,    -- used only to patch name fields
  overwrite       = false,
}

local function options_for(overrides)
  local merged = {}
  for key, value in pairs(M.DEFAULTS) do merged[key] = value end
  for key, value in pairs(overrides or {}) do merged[key] = value end
  return merged
end

local function exists(path)
  local file = io.open(path, 'rb')
  if file then file:close() return true end
  return false
end

-- paths: the member files, already in play order. target: the .wav to create.
function M.begin(paths, target, overrides)
  if type(paths) ~= 'table' or #paths < 2 then return fail('A sausage needs at least two files') end
  if type(target) ~= 'string' or not target:lower():match('%.wav$') then
    return fail('Output must be a .wav path')
  end
  local options = options_for(overrides)
  options.count = options.count or #paths
  if not options.overwrite and exists(target) then return fail('Output already exists: ' .. target) end

  local members = {}
  for index, path in ipairs(paths) do
    local member, err = survey(path)
    if not member then return nil, err end
    members[index] = member
  end

  local format, err = describe_format(members[1].fmt)
  if not format then return nil, err end
  for index = 2, #members do
    if members[index].fmt ~= members[1].fmt then
      return fail(basename(members[index].path) .. ': format differs from ' .. basename(members[1].path))
    end
  end
  for _, member in ipairs(members) do
    if member.data.size % format.block ~= 0 then
      return fail(basename(member.path) .. ': audio size is not block aligned')
    end
  end

  local gap_frames = math.floor((tonumber(options.gap_seconds) or 0) * format.rate + 0.5)
  local gap_bytes = gap_frames * format.block
  -- 8-bit PCM is unsigned: its silence is 0x80, not zero.
  local silence_byte = (format.bits == 8 and format.tag ~= M.FORMAT_FLOAT) and '\128' or '\0'

  local audio_bytes, marks, frame = 0, {}, 0
  for index, member in ipairs(members) do
    if index > 1 then
      audio_bytes = audio_bytes + gap_bytes
      frame = frame + gap_frames
    end
    marks[#marks + 1] = { frame = frame, label = basename(member.path) }
    audio_bytes = audio_bytes + member.data.size
    frame = frame + member.data.size // format.block
  end

  local changes = metadata_changes(members[1], options)
  local plan
  if next(changes) then
    local prepared, why = WavWriter.prepare(members[1].path, changes)
    if not prepared then return fail('Cannot patch metadata: ' .. tostring(why)) end
    plan = prepared
  end

  local replacements = {}
  local extras = {}
  local GROUP_IDS = { INFO = 'LIST', bext = 'bext', iXML = 'iXML', ID3 = 'id3 ', _PMX = '_PMX' }
  for group, payload in pairs(plan and plan.payloads or {}) do
    local slot = members[1].doc.by_id[group]
    if slot then replacements[slot] = payload
    else extras[#extras + 1] = { group = group, payload = payload } end
  end
  table.sort(extras, function(a, b) return a.group < b.group end)

  -- Build the output as a list of operations in file order. Metadata keeps
  -- the place it had in the first member, so 'data' stays last as usual.
  local operations, total = {}, 12
  local function literal(bytes)
    if #bytes == 0 then return end
    operations[#operations + 1] = { kind = 'literal', bytes = bytes }
    total = total + #bytes
  end
  local function copy(path, offset, size)
    operations[#operations + 1] = { kind = 'copy', path = path, offset = offset, size = size }
    total = total + size
  end
  local function silence(size)
    if size == 0 then return end
    operations[#operations + 1] = { kind = 'silence', size = size, byte = silence_byte }
    total = total + size
  end

  local function emit_audio()
    literal('data' .. uint(audio_bytes))
    for index, member in ipairs(members) do
      if index > 1 then silence(gap_bytes) end
      copy(member.path, member.data.at, member.data.size)
    end
    if audio_bytes % 2 == 1 then literal('\0') end
  end

  local wrote_audio = false
  for _, chunk in ipairs(members[1].doc.chunks) do
    if chunk.id == 'data' then
      emit_audio()
      wrote_audio = true
    elseif M.DROP_CHUNKS[chunk.id] or is_label_list(members[1].path, chunk) then
      -- dropped: markers and loop points do not survive a join
    elseif replacements[chunk] then
      local payload = replacements[chunk]
      if chunk.id == 'bext' and options.coding_history then
        payload = with_coding_history(payload, format, #members)
      end
      literal(chunk.id .. uint(#payload) .. payload .. (#payload % 2 == 1 and '\0' or ''))
    elseif chunk.id == 'bext' and options.coding_history then
      local payload, why = read_chunk_bytes(members[1].path, chunk)
      if not payload then return nil, why end
      payload = with_coding_history(payload, format, #members)
      literal(chunk.id .. uint(#payload) .. payload .. (#payload % 2 == 1 and '\0' or ''))
    else
      copy(members[1].path, chunk.offset, chunk.after - chunk.offset)
    end
  end
  if not wrote_audio then emit_audio() end

  for _, extra in ipairs(extras) do
    local payload = extra.payload
    literal(GROUP_IDS[extra.group] .. uint(#payload) .. payload .. (#payload % 2 == 1 and '\0' or ''))
  end
  if members[1].fact then
    literal('fact' .. uint(4) .. uint(audio_bytes // format.block))
  end
  if options.markers then literal(cue_chunks(marks)) end

  if total - 8 >= M.MAX_RIFF then
    return fail('Result would exceed the 4 GiB RIFF limit; split the group')
  end

  local temp = target .. M.TEMP_SUFFIX
  if exists(temp) then return fail('Unfinished sausage temp file beside the target: ' .. temp) end
  local output, why = io.open(temp, 'wb')
  if not output then return fail('Cannot create ' .. temp .. ': ' .. tostring(why)) end
  local ok, write_error = output:write('RIFF' .. uint(total - 8) .. 'WAVE')
  if not ok then output:close(); os.remove(temp); return fail(tostring(write_error)) end

  return {
    target = target, temp = temp, output = output,
    operations = operations, index = 1, offset = 0,
    written = 12, total = total, audio_bytes = audio_bytes,
    members = members, format = format, marks = marks,
    gap_bytes = gap_bytes, changes = changes,
  }
end

----------------------------------------------------------------------
-- running
----------------------------------------------------------------------

local function close_job(job)
  if job.source then job.source:close(); job.source = nil end
  if job.output then job.output:close(); job.output = nil end
end

function M.cancel(job)
  if not job then return end
  close_job(job)
  os.remove(job.temp)
  job.cancelled = true
end

function M.progress(job)
  if not job or job.total == 0 then return 0 end
  return math.min(1, job.written / job.total)
end

local function publish(job)
  close_job(job)
  local verified, err = WavWriter.inspect(job.temp)
  if not verified then
    os.remove(job.temp)
    return fail('Merged WAV failed inspection: ' .. tostring(err))
  end
  if verified.bytes ~= job.total then
    os.remove(job.temp)
    return fail(string.format('Merged WAV is %d bytes, expected %d', verified.bytes, job.total))
  end
  local moved, why = os.rename(job.temp, job.target)
  if not moved then
    os.remove(job.temp)
    return fail('Cannot publish merged WAV: ' .. tostring(why))
  end
  job.done = true
  return true, job.target
end

-- Returns nil while there is more to do, true once the file is published.
function M.step(job, budget)
  if not job or job.cancelled then return fail('Job is not running') end
  if job.done then return true, job.target end
  budget = budget or M.COPY

  while budget > 0 do
    local operation = job.operations[job.index]
    if not operation then return publish(job) end

    if operation.kind == 'literal' then
      local ok, err = job.output:write(operation.bytes)
      if not ok then M.cancel(job); return fail('Write failed: ' .. tostring(err)) end
      job.written = job.written + #operation.bytes
      budget = budget - #operation.bytes
      job.index, job.offset = job.index + 1, 0
    else
      local remaining = operation.size - job.offset
      local take = math.min(remaining, budget, M.COPY)
      local block
      if operation.kind == 'silence' then
        block = string.rep(operation.byte, take)
      else
        if not job.source or job.source_path ~= operation.path then
          if job.source then job.source:close() end
          local file, why = io.open(operation.path, 'rb')
          if not file then M.cancel(job); return fail('Cannot read ' .. operation.path .. ': ' .. tostring(why)) end
          job.source, job.source_path = file, operation.path
        end
        job.source:seek('set', operation.offset + job.offset)
        block = job.source:read(take)
        if not block or #block ~= take then
          M.cancel(job)
          return fail('Source changed while reading ' .. basename(operation.path))
        end
      end
      local ok, err = job.output:write(block)
      if not ok then M.cancel(job); return fail('Write failed: ' .. tostring(err)) end
      job.written = job.written + take
      job.offset = job.offset + take
      budget = budget - take
      if job.offset >= operation.size then job.index, job.offset = job.index + 1, 0 end
    end
  end
  return nil
end

-- Blocking convenience for tests and command line tools.
function M.run(paths, target, overrides)
  local job, err = M.begin(paths, target, overrides)
  if not job then return nil, err end
  while true do
    local done, why = M.step(job)
    if done then return true, why end
    if why then return nil, why end
  end
end

return M
