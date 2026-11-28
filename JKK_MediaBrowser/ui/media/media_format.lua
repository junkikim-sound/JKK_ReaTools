-- @noindex
-- Human-readable media format text for the Inspector's one-line spec strip.
local M = {}
local formats = {
  wav='WAVE', wave='WAVE', rf64='RF64 WAVE', ogg='Ogg Vorbis',
  opus='Ogg Opus', flac='FLAC', mp3='MPEG Layer III', aif='AIFF', aiff='AIFF',
  aifc='AIFF-C', wv='WavPack', m4a='MPEG-4 Audio', mp4='MPEG-4 Audio',
  caf='Core Audio', mid='MIDI', midi='MIDI',
}
function M.name(extension)
  local ext = tostring(extension or ''):lower():gsub('^%.', '')
  -- Container suffix is a best-effort description; .ogg can also hold Opus.
  return formats[ext] or (ext ~= '' and ext:upper() or 'Unknown')
end
function M.folder(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$') or ''
end
function M.spec(technical, extension)
  local tech = technical or {}
  local duration = tonumber(tech.duration_seconds)
  local length = '—'
  if duration then
    local minutes = math.floor(duration / 60)
    length = string.format('%d:%05.2f', minutes, duration - minutes * 60)
  end
  return string.format('%s | %s | %s ch | %s | %s',
    tech.sample_rate and string.format('%d Hz', tech.sample_rate) or '—',
    tech.bit_depth and (tostring(tech.bit_depth) .. '-bit') or '—',
    tostring(tech.channels or '—'), M.name(extension), length)
end
return M
