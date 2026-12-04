-- @noindex
-- FFmpeg sink layout reference: Ultraschall CreateRenderCFG_QTMOVMP4_Video,
-- Render_Module.lua blob 0dccb3e4ed2cfed01e3c1bd3f7e128faaa13a1d9.
-- Uses REAPER's backward-compatible QT/MOV/MP4 sink. Ask the host to validate
-- the resulting container; never relabel an AVI sink as MP4/MOV.
local V = {}
V.quality_names = ' Standard\0 High\0 Ultra\0'
V.crfs = {20, 16, 12}
V.mjpeg = {85, 95, 100}
function V.is_video(idx) return idx == 6 or idx == 7 end
function V.extension(idx) return idx == 6 and 'mp4' or idx == 7 and 'mov' or nil end
function V.is_ffmpeg(tab) return tab.format_idx == 7 or (tab.format_idx == 6 and tab.vid_encoder ~= 'legacy') end
function V.encode(data)
  local a, out = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/', {}
  for i=1,#data,3 do
    local n=(data:byte(i)<<16)|((data:byte(i+1) or 0)<<8)|(data:byte(i+2) or 0)
    out[#out+1]=a:sub(((n>>18)&63)+1,((n>>18)&63)+1)
    out[#out+1]=a:sub(((n>>12)&63)+1,((n>>12)&63)+1)
    out[#out+1]=i+1<=#data and a:sub(((n>>6)&63)+1,((n>>6)&63)+1) or '='
    out[#out+1]=i+2<=#data and a:sub((n&63)+1,(n&63)+1) or '='
  end
  return table.concat(out)
end
function V.raw(tab, w, h, fps)
  local q = math.max(0, math.min(2, math.floor(tonumber(tab.vid_quality) or 2)))+1
  local mp4 = tab.format_idx == 6
  local options = mp4 and ('codec=libx264 crf='..V.crfs[q]..' preset=slow') or ''
  return string.pack('<c4I4I4I4I4I4I4I4fI4I4',
    'PMFF',3,mp4 and 0 or 2,2048,mp4 and 0 or 3,320,w,h,fps,1,V.mjpeg[q])
    .. '\0' .. options .. '\0'
end
function V.build(tab, w, h, fps, r)
  local raw = V.raw(tab,w,h,fps)
  if not r.PCM_Sink_GetExtension then return nil,'This REAPER cannot validate video containers.' end
  local ext = (r.PCM_Sink_GetExtension(raw) or ''):lower():gsub('^%.','')
  if ext ~= V.extension(tab.format_idx) then
    return nil,'REAPER did not accept the requested '..V.extension(tab.format_idx):upper()..' FFmpeg container. Open native Render to check FFmpeg support.'
  end
  return V.encode(raw)
end
function V.describe(tab,w,h,fps)
  if not V.is_ffmpeg(tab) then return 'MP4 / Windows MPEG-4' end
  local q=math.max(0,math.min(2,math.floor(tonumber(tab.vid_quality) or 2)))+1
  return string.format('%s / %s / %dx%d / %.2f fps',V.extension(tab.format_idx):upper(),
    tab.format_idx==6 and ('H.264 CRF '..V.crfs[q]..' slow / AAC 320k') or ('MJPEG '..V.mjpeg[q]..'% / PCM 24-bit'),w,h,fps)
end
return V
