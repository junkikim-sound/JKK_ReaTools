-- @noindex
-- JKK Media Browser: REAL operating-system file drag (Windows).
--
-- With the optional "reaper_jkk_filedrag" extension installed, a drag that
-- leaves the browser window turns into a native file drag, exactly like
-- dragging from Windows Explorer: drop it on REAPER Arrange, on a plugin
-- (Kontakt, Phase Plant, samplers...), on Explorer, or any other program.
--
-- Without the extension (or on macOS), nothing changes: the existing
-- emulated Arrange drop (ui/actions/arrange_dragdrop.lua) keeps working.
--
-- Inside the browser the normal ReaImGui drag stays in charge, so dropping
-- onto Collections still works. Only PLAIN whole files are handed over;
-- a waveform selection or a transformed preview (reverse / rate / pitch /
-- gain) keeps the emulated path, which can insert exactly that region.
local M={}

function M.available(r)
  r=r or reaper
  return type(r.JKK_StartFileDrag)=='function'
end

local function close_to(a,b) return math.abs((tonumber(a) or 0)-(tonumber(b) or 0))<1e-6 end

-- A whole, untransformed file (what a plugin or Explorer would receive).
function M.is_plain(entry)
  if type(entry)~='table' or type(entry.path)~='string' or entry.path=='' then return false end
  -- Unreal preview files expire on full Quit. Keep these on the controlled
  -- Arrange drop path, which copies them into the destination project's Media.
  if require('audio.unreal_source').is_preview_path(entry.path) then return false end
  if entry.reverse==true then return false end
  if entry.playrate and not close_to(entry.playrate,1) then return false end
  if entry.pitch and not close_to(entry.pitch,0) then return false end
  -- Preview GAIN is a monitoring level (the bottom-panel volume knob, kept in
  -- session state), not a per-file transform: a plain whole file stays plain.
  -- Otherwise one lowered preview volume silently disables the native drag
  -- forever, because audio_preview.path keeps matching the last played file.
  if entry.start_time or entry.end_time then
    local d=tonumber(entry.duration)
    local s,e=tonumber(entry.start_time) or 0,tonumber(entry.end_time) or d
    if not (d and close_to(s,0) and e and close_to(e,d)) then return false end
  end
  return true
end

function M.all_plain(entries)
  if type(entries)~='table' or #entries==0 then return false end
  for _,entry in ipairs(entries) do
    if not M.is_plain(entry) then return false end
  end
  return true
end

-- Is the OS mouse cursor outside the browser's main window?
function M.cursor_outside_browser(state,r)
  r=r or reaper
  local rect=state._browser_rect
  local ctx=state._jkk_theme_ctx
  if not rect or not ctx or type(r.GetMousePosition)~='function' then return false end
  local ok,mx,my=pcall(r.GetMousePosition)
  if not ok or type(mx)~='number' then return false end
  if type(r.ImGui_PointConvertNative)=='function' then
    local converted,x,y=pcall(r.ImGui_PointConvertNative,ctx,mx,my,false)
    if converted and type(x)=='number' and type(y)=='number' then mx,my=x,y end
  end
  return mx<rect.x or my<rect.y or mx>=rect.x+rect.w or my>=rect.y+rect.h
end

-- Queue the native drag; it runs from run_pending(), at the very end of the
-- defer cycle (outside every ImGui window, before the next defer is
-- scheduled), because the OS drag loop blocks until the mouse is released.
function M.request(state,entries)
  local paths={}
  for _,entry in ipairs(entries or {}) do paths[#paths+1]=entry.path end
  if #paths>0 then state._native_file_drag={paths=paths} end
end

function M.run_pending(state,r)
  local pending=state._native_file_drag
  if not pending then return false end
  state._native_file_drag=nil
  r=r or reaper
  if not M.available(r) then return false end
  local ok,dropped=pcall(r.JKK_StartFileDrag,table.concat(pending.paths,'\n'))
  if not ok then
    state.notice='Native file drag failed: '..tostring(dropped)
    return false
  end
  if dropped then
    local n=#pending.paths
    state.notice=n==1 and 'Dropped 1 file.' or ('Dropped '..n..' files.')
    -- Same behavior as Send to REAPER: the preview should not keep playing.
    if state.audio_preview and state.audio_preview.playing then
      pcall(state.audio_preview.stop,state.audio_preview)
    end
  end
  return dropped==true
end

return M
