-- @noindex
--[[
JKK Media Browser
Module: ui.panel_bottom
version: 1.0.1

Hybrid waveform/FFT lower deck with isolated SWS CF_Preview audio playback.
No REAPER project tracks/items or main transport are changed.
]]

local VisualizerEngine = require("visualizer.core.engine")
local VisualizerRenderer = require("visualizer.core.renderer")
local AudioPreview = require("audio.preview")
local MidiRenderer = require("audio.midi_renderer")
local PianoRoll = require("visualizer.midi.piano_roll")
local Artwork = require("ui.media.artwork")
local DawTransfer = require("ui.actions.daw_transfer")
local Palette=require("ui.theme.theme_palette")
local PeakColors=require("ui.theme.peak_colors")
local VizColors=require("ui.theme.viz_colors")
local Favorites = require('ui.panels.left.favorites_store')
local ResultRandom = require('ui.panels.center.result_random')
local Variations = require('visualizer.core.variations')
local ArrangeDrag = require('ui.actions.arrange_dragdrop')
local OpenParentFolder = require('ui.actions.open_parent_folder')
local RegionPeaks = require('visualizer.core.region_peak_autobuild')
local SelectionProfiler = require('ui.selection_profiler')
local Icons = require('ui.media.icons')

local M = {}
M.VERSION = "0.5.0"

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

local function format_time(seconds)
  return VisualizerRenderer.format_time(seconds)
end

local function theme_color(state, role, fallback)
  if state.theme and type(state.theme.GetColor) == "function" then
    local ok, value = pcall(state.theme.GetColor, role)
    if ok and type(value) == "number" then return value end
  end
  return fallback
end

local function ensure_engine(state)
  state.visualizer_mode = state.visualizer_mode or "hybrid"
  if not state.visualizer then
    state.visualizer = VisualizerEngine.new({ mode = state.visualizer_mode, quality = state.visualizer_quality, cache = state.layout_profiles and state.layout_profiles.spectrogram_cache })
  end
  return state.visualizer
end

-- Auto Skip must NEVER trust peaks obtained before REAPER has rendered a
-- usable waveform. A PCM_Source_GetPeaks call may return zero-filled frames
-- while REAPER is still opening/building a peak cache. Starting playback at
-- zero is safe; a late mistaken seek would irreversibly discard the attack.
local function skip_peaks_ready(engine)
  return engine and engine.source and engine.waveform
    and engine.peak_build_state~='running'
    and Variations.has_waveform_signal(engine.waveform)
end

-- A failed native peak read is often transient while REAPER opens/builds
-- its cache. Retry only when the waveform or disk cache is accessible, and
-- never on every frame. This helper is also shared by Region detection.
local function retry_failed_variation_scan(state,engine,r,waveform_ready,now)
  local scanner=state.variation_scanner
  if not waveform_ready or not scanner or not scanner.error
      or not engine or not engine.source or engine.peak_build_state=='running'
      or (state.variation_scanner_retries or 0)>=6
      or now<(state.variation_scanner_retry_at or 0) then return false end
  -- A cache pathname alone does not prove it has usable peak values.
  if not skip_peaks_ready(engine) then return false end
  local attempts=(state.variation_scanner_retries or 0)+1
  state.variation_scanner_retries=attempts
  state.variation_scanner_retry_at=now+math.min(1,0.15*2^(attempts-1))
  local cfg=state.layout_profiles or {}
  state.variation_scanner=Variations.new_scanner(engine.source,r,{
    gap=cfg.variation_silence_seconds or 0.5,
    threshold=Variations.db_to_threshold(cfg.variation_threshold_db)})
  return state.variation_scanner~=nil
end

local function ensure_preview(state)
  if not state.audio_preview then
    state.audio_preview = AudioPreview.new()
    for name, value in pairs(state.saved_preview_options or {}) do
      state.audio_preview:set_option(name, value)
    end
    state.saved_preview_options = nil
  end
  return state.audio_preview
end

local function set_preview_option(state, preview, name, value)
  local ok, err = preview:set_option(name, value)
  if not ok then state.audio_preview_notice = err end
  return ok
end

-- Reverse is a VISUAL mirror, not a reversed playhead. All canvas times are
-- in the displayed left-to-right domain; SWS always receives source times.
local function to_source_time(preview,time)
  if time==nil then return nil end
  return preview.reverse and (preview.duration-time) or time
end
local function to_display_time(preview,time)
  if time==nil then return nil end
  return preview.reverse and (preview.duration-time) or time
end
local function source_range(preview,a,b)
  if a==nil or b==nil then return a,b end
  if preview.reverse then return preview.duration-b,preview.duration-a end
  return a,b
end
local function play_selected(state, preview, restart_from_start)
  if state.midi_active_path and not preview.playback_path then
    if state.midi_browser_renderer and state.midi_browser_renderer.error then
      state.audio_preview_notice=state.midi_browser_renderer.error
      return false
    end
    state._midi_play_when_ready=true
    state.audio_preview_notice=nil
    return true
  end
  local range_selected = state.visualizer_selection_start and state.visualizer_selection_end
    and state.visualizer_selection_end - state.visualizer_selection_start >= 0.005
  -- A freshly dragged range ends with the visual cursor at Out. Start at In
  -- (or Out in reverse), rather than accidentally playing its final millisecond.
  local cursor = range_selected and nil or to_source_time(preview,state.visualizer_cursor_time)
  if cursor == nil and not range_selected and not preview.reverse
      and (state.layout_profiles or {}).auto_skip_leading_silence then
    cursor=state.variation_leading_start
  end
  local a,b=source_range(preview,state.visualizer_selection_start,state.visualizer_selection_end)
  if restart_from_start then
    -- A second click replays the complete file from the beginning of the
    -- playback direction. For reverse mode a nil cursor means source END;
    -- for normal mode an explicit 0 means source START. Ignore the old
    -- playhead, region and auto-skip, but preserve the user's region markers.
    cursor,a,b=0,nil,nil
    if preview.reverse then cursor=nil end
  end
  local profile_token=SelectionProfiler.begin_scope('audio.play_request')
  local ok, err = preview:play(cursor,a,b)
  SelectionProfiler.end_scope(profile_token)
  if ok then
    Favorites.mark_heard(state,preview.path)
    if state.model then state.last_played_item_id=state.model.selected_item_id end
    state.visualizer_cursor_time = to_display_time(preview,preview.position)
    state.audio_preview_notice = nil
  else
    state.audio_preview_notice = err
  end
  return ok
end

-- Source Reveal's range belongs to the active file only. A file change
-- first creates a lightweight preview, then later opens waveform peaks.
-- Apply at both stages so the subsequent waveform reset cannot erase the
-- temporary highlight. Playback is started at most once.
local function apply_source_reveal(state,item,preview,stage)
  local req=state._source_reveal_pending
  if not req or not item or req.id~=item.id or req.path~=item.path
      or preview.path~=item.path then return end
  local duration=tonumber(preview.duration) or 0
  if duration<=0 then return end -- wait for a valid source/metadata length
  local a=tonumber(req.start)
  local b=tonumber(req.finish)
  if a and b then
    a=clamp(a,0,duration)
    b=clamp(b,0,duration)
    if b-a<0.005 then a,b=nil,nil end
  end
  local display_a,display_b=a,b
  if a and b and preview.reverse then
    display_a,display_b=duration-b,duration-a
  end
  state.visualizer_selection_start=display_a
  state.visualizer_selection_end=display_b
  state.visualizer_cursor_time=display_a or (preview.reverse and duration or 0)
  state.variation_auto_skip_pending=false
  state._source_reveal_temporary=a and b and item.id or nil
  if not req.played then
    -- Play in the private SWS preview, not REAPER's project transport.
    -- Current preview rate/loop/reverse preferences stay untouched.
    local ok,err=preview:play(nil,a,b)
    if ok then
      req.played=true
      state.preview_paused=false
      state.last_played_item_id=item.id
      Favorites.mark_heard(state,preview.path)
      state.audio_preview_notice=nil
      state.visualizer_cursor_time=to_display_time(preview,preview.position)
    else
      state.audio_preview_notice=err
    end
  end
  if stage=='final' then state._source_reveal_pending=nil end
end

local function draw_slider_group(ctx, state, preview, total_width)
  local r = reaper
  if type(r.ImGui_SliderDouble) ~= 'function' then
    r.ImGui_TextDisabled(ctx,'SliderDouble unavailable')
    return
  end
  -- Distribute the available width across all three sliders, maintaining a
  -- single line with equal vertical positioning and no Keep Pitch widget.
  local names={'Pitch','Rate','Gain'}
  local keys={'pitch','playrate','gain_db'}
  local ids={'preview_pitch','preview_rate','preview_gain'}
  local mins={-24,0.25,-36}
  local maxs={24,2,6}
  local formats={'%.0f st','%.2fx','%.1f dB'}
  local defaults={0,1,0}
  local labels=0
  for _,label in ipairs(names) do
    labels=labels+(r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,label) or 38)
  end
  local gaps=7*3+9*2
  local slider_w=math.max(42, math.min(146, (total_width-labels-gaps)/3))
  local y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
  for i=1,3 do
    if i>1 then r.ImGui_SameLine(ctx,0,9) end
    if y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,y) end
    if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
    r.ImGui_Text(ctx,names[i])
    r.ImGui_SameLine(ctx,0,7)
    if y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,y) end
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,slider_w) end
    local changed,value=r.ImGui_SliderDouble(ctx,'##'..ids[i],preview[keys[i]],mins[i],maxs[i],formats[i])
    if changed then set_preview_option(state,preview,keys[i],value) end
    if r.ImGui_IsItemHovered and r.ImGui_IsMouseClicked and
       r.ImGui_IsItemHovered(ctx) and r.ImGui_IsMouseClicked(ctx,1) then
      set_preview_option(state,preview,keys[i],defaults[i])
    end
  end
end

local function rescan_silence(state,gap)
  local cfg=state.layout_profiles or {}
  cfg.variation_silence_seconds=clamp(math.floor((tonumber(gap) or 0.5)*10+0.5)/10,0.1,2)
  local job=state.variation_scanner
  if job and job.samples then
    local found=Variations.set_gap(job,cfg.variation_silence_seconds)
    state.variation_regions=Variations.is_variation_file(found) and found or {}
    state.variation_selected=nil
  end
end

local function rescan_threshold(state,db)
  local cfg=state.layout_profiles or {}
  cfg.variation_threshold_db=clamp(math.floor((tonumber(db) or -60)+0.5),-91,-30)
  local job=state.variation_scanner
  if job and job.samples then
    local found=Variations.set_threshold(job,cfg.variation_threshold_db)
    state.variation_regions=Variations.is_variation_file(found) and found or {}
    state.variation_selected=nil
    state.variation_leading_start=job.first_sound and math.max(0,job.first_sound-0.012) or nil
  end
end

-- Source picker lives beside Auto-Play only for MIDI; preset choices require
-- no file dialog. Choosing Custom WAV opens the dialog once on demand.
local MIDI_SOURCE_WIDTH=162 -- 116px * 1.4, rounded; shared with toolbar measurement
local function draw_midi_source_controls(ctx,state,button,scale)
  local r=reaper
  local cfg=state.layout_profiles or {}
  cfg.midi_preview=cfg.midi_preview or {source='piano',custom_wav='',note_end_mode='release'}
  local mp=cfg.midi_preview
  local choices={}
  local at=1
  for _,preset in ipairs(MidiRenderer.presets()) do
    choices[#choices+1]={id=preset.id,name=preset.name}
    if mp.source==preset.id then at=#choices end
  end
  choices[#choices+1]={id='custom',name='Custom WAV'}
  if mp.source=='custom' then at=#choices end
  local choose_custom=false
  local function choose(index)
    local choice=choices[((index-1)%#choices)+1]
    if choice.id=='custom' and (mp.custom_wav or '')=='' then
      choose_custom=true
    else
      mp.source=choice.id
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
  end
  local height=r.ImGui_GetFrameHeight(ctx)
  local arrow_w=math.floor(27*(scale or 1)+0.5)
  r.ImGui_SameLine(ctx,0,7)
  if Icons.button(ctx,state,'midi_source_prev','nav_left','◀',arrow_w,height,{size=12}) then choose(at-1) end
  r.ImGui_SameLine(ctx,0,4)
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,MIDI_SOURCE_WIDTH) end
  local label='Custom WAV'
  for _,preset in ipairs(MidiRenderer.presets()) do
    if mp.source==preset.id then label=preset.name;break end
  end
  local combo_x,combo_y=r.ImGui_GetCursorScreenPos(ctx)
  local centered=type(r.ImGui_DrawList_AddText)=='function'
  local color_pushed=Palette.push_combo_text(ctx,state)
  if r.ImGui_BeginCombo(ctx,'##midi_toolbar_source',centered and '' or label) then
    for _,preset in ipairs(MidiRenderer.presets()) do
      if r.ImGui_Selectable(ctx,preset.name..'##midi_toolbar_'..preset.id,mp.source==preset.id) then
        mp.source=preset.id
        if state.save_layout_profiles then state.save_layout_profiles() end
      end
    end
    if r.ImGui_Selectable(ctx,'Custom WAV...##midi_toolbar_custom',mp.source=='custom') then
      choose_custom=true
    end
    r.ImGui_EndCombo(ctx)
  end
  Palette.pop_combo_text(ctx,color_pushed)
  if centered then
    local tw,th=r.ImGui_CalcTextSize(ctx,label)
    local face_w=MIDI_SOURCE_WIDTH-height
    local dl=r.ImGui_GetWindowDrawList(ctx)
    r.ImGui_DrawList_PushClipRect(dl,combo_x,combo_y,combo_x+face_w,combo_y+height,true)
    r.ImGui_DrawList_AddText(dl,combo_x+math.max(0,(face_w-tw)*.5),combo_y+(height-th)*.5,Palette.get(state).text,label)
    r.ImGui_DrawList_PopClipRect(dl)
  end
  r.ImGui_SameLine(ctx,0,4)
  if Icons.button(ctx,state,'midi_source_next','nav_right','▶',arrow_w,height,{size=12}) then choose(at+1) end
  -- Native file dialog starts only after the ReaImGui popup is closed.
  if choose_custom and type(r.GetUserFileNameForRead)=='function' then
    local ok,path=r.GetUserFileNameForRead(mp.custom_wav or '','Choose C4 WAV one-shot','.wav')
    if ok and type(path)=='string' and path~='' then
      mp.source='custom';mp.custom_wav=path
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
  end
  r.ImGui_SameLine(ctx,0,5)
  local one_shot=mp.note_end_mode=='one_shot'
  local pressed=button(one_shot and 'One-shot' or 'Sustain','midi_note_end_mode',80)
  if pressed then
    mp.note_end_mode=one_shot and 'release' or 'one_shot'
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
end

local function draw_transport_buttons(ctx, state, preview, scale, compact)
  local r=reaper
  local y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
  local height=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 26
  local function button(label,id,width)
    if y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,y) end
    return r.ImGui_Button(ctx,label..'##'..id,math.floor(width*(scale or 1)+0.5),height)
  end
  -- Icon button (assets/icons) with a text fallback when the icon is missing.
  local function icon_button(icon,fallback,id,width)
    if y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,y) end
    return Icons.button(ctx,state,id,icon,fallback,math.floor(width*(scale or 1)+0.5),height,{size=math.max(10,height-12)})
  end
  -- Play / Loop / Reverse / Random share one narrow width (half the old 56).
  -- A missing icon falls back to its text at a width that fits the text.
  local ICON_W=28
  local function icon_width(icon,text_width)
    return Icons.available(ctx,icon) and ICON_W or text_width
  end
  local function toggle(label,key,width,icon)
    r.ImGui_SameLine(ctx,0,4)
    local active=preview[key]==true
    local styled=false
    if active and state.theme and type(state.theme.PushButton)=='function' then
      styled=pcall(state.theme.PushButton,ctx,'confirm')
    end
    if active and not styled and r.ImGui_PushStyleColor and r.ImGui_Col_Button then
      r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Button(),0x77632EFF)
      styled='fallback'
    end
    local clicked
    if icon then clicked=icon_button(icon,label,'preview_'..key,width)
    else clicked=button(label,'preview_'..key,width) end
    if styled=='fallback' then r.ImGui_PopStyleColor(ctx,1)
    elseif styled then pcall(state.theme.PopButton,ctx) end
    if clicked then set_preview_option(state,preview,key,not active) end
    return clicked
  end
  -- ONE Play/Stop toggle: plays when stopped, stops while playing (or while
  -- a MIDI render is waiting to play). With the icon it always shows the
  -- play icon (highlighted while playing); without it the text is Play/Stop.
  local playing=preview.playing or (state.midi_active_path~=nil and state._midi_play_when_ready==true)
  local play_styled=false
  if playing and state.theme and type(state.theme.PushButton)=='function' then
    play_styled=pcall(state.theme.PushButton,ctx,'confirm')
  end
  if playing and not play_styled and r.ImGui_PushStyleColor and r.ImGui_Col_Button then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Button(),0x77632EFF)
    play_styled='fallback'
  end
  local play_clicked=icon_button('play',playing and 'Stop' or 'Play','preview_play',icon_width('play',56))
  if play_styled=='fallback' then r.ImGui_PopStyleColor(ctx,1)
  elseif play_styled then pcall(state.theme.PopButton,ctx) end
  if play_clicked then
    if state.midi_active_path then
      if playing then
        preview:stop()
        state._midi_play_when_ready=false
        preview:seek(0)
        state.visualizer_cursor_time=0
        state.preview_paused=false
      else
        state.preview_paused=false
        play_selected(state,preview)
      end
    elseif playing then
      preview:stop()
      state.preview_paused=false
      state.visualizer_cursor_time=to_display_time(preview,preview.position)
    else
      state.preview_paused=false
      play_selected(state,preview)
    end
  end
  toggle('↺','loop',ICON_W,'loop')
  if not state.midi_active_path then
    local reversed_before=preview.reverse
    if toggle('⇄','reverse',ICON_W,'reverse') then
      if preview.playing then
        state.visualizer_cursor_time=preview.duration-(state.visualizer_cursor_time or 0)
        play_selected(state,preview)
      elseif reversed_before~=preview.reverse then
        state.visualizer_cursor_time=preview.duration-(state.visualizer_cursor_time or 0)
      end
    end
  end
  if compact then return end
  r.ImGui_SameLine(ctx,0,4)
  -- Random: dice icon at the same width (text 'Random' if the icon is missing).
  if icon_button('random','Random','preview_random',icon_width('random',80)) then
    ResultRandom.play(state.model,state)
  end
  toggle('Auto-Play','auto_play',90)
  if state.midi_active_path then
    draw_midi_source_controls(ctx,state,button,scale)
  end
  if not state.midi_active_path then
  local cfg=state.layout_profiles or {}
  r.ImGui_SameLine(ctx,0,4)
  local active=cfg.variation_visible~=false
  local styled=false
  if active and state.theme and type(state.theme.PushButton)=='function' then
    styled=pcall(state.theme.PushButton,ctx,'confirm')
  end
  if active and not styled and r.ImGui_PushStyleColor and r.ImGui_Col_Button then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Button(),0x77632EFF)
    styled='fallback'
  end
  if button('Region','variation_visible',90) then
    cfg.variation_visible=not active
    if cfg.variation_visible then state._region_auto_peak_attempted=nil end
    state.variation_selected=nil
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
  if styled=='fallback' then r.ImGui_PopStyleColor(ctx,1)
  elseif styled then pcall(state.theme.PopButton,ctx) end
  -- Keep Region detection settings visible even when the Region overlay is off.
  -- Toggling Region never changes the toolbar's control count or geometry.
  if type(r.ImGui_SliderDouble)=='function' then
    r.ImGui_SameLine(ctx,0,6)
    if y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,y) end
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,98) end
    local changed,value=r.ImGui_SliderDouble(ctx,'##variation_silence_gap',
      cfg.variation_silence_seconds or 0.5,0.1,2.0,'%.1f s')
    if changed then rescan_silence(state,value) end
    -- Same reset gesture as Pitch, Rate, and Gain sliders.
    local reset=r.ImGui_IsItemHovered and r.ImGui_IsMouseClicked
      and r.ImGui_IsItemHovered(ctx) and r.ImGui_IsMouseClicked(ctx,1)
    if reset then
      rescan_silence(state,0.5)
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
    if type(r.ImGui_IsItemDeactivatedAfterEdit)=='function' then
      if r.ImGui_IsItemDeactivatedAfterEdit(ctx) and state.save_layout_profiles then
        state.save_layout_profiles()
      end
    elseif changed and state.save_layout_profiles then state.save_layout_profiles() end
    r.ImGui_SameLine(ctx,0,6)
    if y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,y) end
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,98) end
    local threshold_db=tonumber(cfg.variation_threshold_db) or -60
    local adjusted,new_db=r.ImGui_SliderDouble(ctx,'##variation_threshold_db',
      threshold_db,-91,-30,threshold_db<=-91 and '-inf dB' or '%.0f dB')
    if adjusted then rescan_threshold(state,new_db) end
    if r.ImGui_IsItemHovered and r.ImGui_IsMouseClicked and
        r.ImGui_IsItemHovered(ctx) and r.ImGui_IsMouseClicked(ctx,1) then
      rescan_threshold(state,-60)
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
    if type(r.ImGui_IsItemDeactivatedAfterEdit)=='function' then
      if r.ImGui_IsItemDeactivatedAfterEdit(ctx) and state.save_layout_profiles then state.save_layout_profiles() end
    elseif adjusted and state.save_layout_profiles then state.save_layout_profiles() end
  end
  end -- no Region detection controls in MIDI preview
end

local function draw_visualizer_settings(ctx,state,mode_width)
  local r=reaper
  -- The color button sits right of the display-mode combo and takes its
  -- width from the same slot, so the toolbar's total width is unchanged.
  local frame_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 24
  local color_gap=4
  local color_w=math.floor(frame_h)
  mode_width=math.max(60,mode_width-color_w-color_gap)
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx, mode_width) end
  local mode = state.visualizer_mode or 'hybrid'
  local modes = {waveform='Waveform',spectrogram='Spectrogram',hybrid='Waveform + Spectrogram'}
  local mode_x,mode_y
  if r.ImGui_GetCursorScreenPos then mode_x,mode_y=r.ImGui_GetCursorScreenPos(ctx) end
  -- Blank preview is intentionally overpainted with a centered caption.
  local combo_preview=type(r.ImGui_DrawList_AddText)=='function' and '' or modes[mode]
  local mode_color_pushed=Palette.push_combo_text(ctx,state)
  if r.ImGui_BeginCombo(ctx, '##viz_display_mode',combo_preview) then
    for _, choice in ipairs({'waveform','spectrogram','hybrid'}) do
      if r.ImGui_Selectable(ctx,modes[choice],mode==choice) then
        state.visualizer_mode=choice
        state.visualizer_spec_ready_at=nil -- explicit user request: no browse delay
      end
    end
    r.ImGui_EndCombo(ctx)
  end
  Palette.pop_combo_text(ctx,mode_color_pushed)
  if mode_x and type(r.ImGui_GetWindowDrawList)=='function' and type(r.ImGui_DrawList_AddText)=='function' then
    local text=modes[mode] or 'Waveform + Spectrogram'
    local width=type(r.ImGui_CalcTextSize)=='function' and r.ImGui_CalcTextSize(ctx,text) or #text*7
    local font_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 16
    local frame_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
    local x=mode_x+math.max(5,(mode_width-21-width)*.5)
    r.ImGui_DrawList_AddText(r.ImGui_GetWindowDrawList(ctx),x,mode_y+math.max(0,(frame_h-font_h)*.5),Palette.get(state).text,text)
  end
  -- Small frameless button: opens the waveform / spectrogram color window.
  r.ImGui_SameLine(ctx,0,color_gap)
  local clicked,hovered=Icons.icon_button(ctx,state,'##viz_colors_open','viz_colors',
    color_w,frame_h,{active=state.viz_colors_window_open==true,
      fallback=function(dl,bx,by,bw,bh,color)
        -- Palette glyph: a circle with three dots, drawn when the PNG is absent.
        local cx,cy=bx+bw*.5,by+bh*.5
        local radius=math.max(4,math.min(bw,bh)*.34)
        r.ImGui_DrawList_AddCircle(dl,cx,cy,radius,color,0,1.3)
        for _,point in ipairs({{-0.42,-0.3},{0.38,-0.34},{0.1,0.42}}) do
          r.ImGui_DrawList_AddCircleFilled(dl,cx+point[1]*radius*1.5,cy+point[2]*radius*1.5,
            math.max(1.1,radius*0.22),color)
        end
      end})
  if clicked then state.viz_colors_window_open=not (state.viz_colors_window_open==true) end
  if hovered and type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,'Waveform / Spectrogram colors')
  end
  -- Detail-only FFT: no quality toggle.
  state.visualizer_quality='detail'
  if state.visualizer then state.visualizer:set_quality('detail') end
end

-- A single toolbar: Pitch/Rate/Gain left, transport/regions centered in
-- the entire preview, display mode right. Showing Region must never
-- reduce the widths of controls already on screen.
local function transport_width(ctx,state,scale)
  local function scaled(w) return math.floor(w*scale+0.5) end
  local result=scaled(Icons.available(ctx,'play') and 28 or 56)
    +scaled(28)+scaled(Icons.available(ctx,'random') and 28 or 80)+scaled(90)
  if state.midi_active_path then
    result=result+2*scaled(27)+MIDI_SOURCE_WIDTH+scaled(80)+32
  else
    result=result+scaled(28)+scaled(90)+20 -- Reverse, Region, five 4px gaps
    if type(reaper.ImGui_SliderDouble)=='function' then
      result=result+2*(98+6) -- fixed-width Region sliders and their gaps
    end
  end
  return result
end
local function control_geometry(total,ctx,state)
  total=math.max(200,tonumber(total) or 1200)
  -- 'Waveform + Spectrogram' needs room: the old 115..190 slot clipped it.
  local mode_w=math.max(140,math.min(230,total*0.17))
  local right_w=mode_w
  local gap=10
  -- Let the three left-hand sliders use the free space before the
  -- centered transport. On a wide preview this grows each to ~110px;
  -- on a compact window it gracefully shrinks around the centered group.
  local slider_space=math.min(440,math.max(300,total*0.31))
  -- Calculate the same geometry in both Region states; keep existing
  -- slider/transport button widths, allowing overflow on compact windows.
  local max_transport=math.min(transport_width(ctx,state,1),
    total-2*(slider_space+gap),total-2*(right_w+gap))
  local factor=1
  if transport_width(ctx,state,factor)>max_transport then
    local low,high=0.35,1
    for _=1,16 do
      local middle=(low+high)*0.5
      if transport_width(ctx,state,middle)<=max_transport then low=middle else high=middle end
    end
    factor=low
  end
  local transport_w=transport_width(ctx,state,factor)
  local transport_x=math.max(0,(total-transport_w)*0.5)
  slider_space=math.min(slider_space,math.max(0,transport_x-gap))
  return factor,transport_w,transport_x,slider_space,mode_w,right_w,gap
end
local function draw_controls_body(ctx,state,preview)
  local r=reaper
  local total=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 1200
  local base_x=r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx) or nil
  local factor,transport_w,transport_x,slider_space,mode_w,right_w,gap=
    control_geometry(total,ctx,state)
  draw_slider_group(ctx,state,preview,slider_space)
  r.ImGui_SameLine(ctx,0,gap)
  if base_x and r.ImGui_SetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,base_x+transport_x)
  end
  draw_transport_buttons(ctx,state,preview,factor)
  if not state.midi_active_path then
    r.ImGui_SameLine(ctx,0,gap)
    if base_x and r.ImGui_SetCursorPosX then
      -- Keep the control positions stable even when Region is toggled.
      r.ImGui_SetCursorPosX(ctx,base_x+math.max(transport_x+transport_w+gap,total-right_w))
    end
    draw_visualizer_settings(ctx,state,mode_w)
  end
end

-- Expanded side panels reduce the waveform's width. Preserve every native
-- transport/Region control at its original comfortable size: when the deck
-- is narrow, scroll the toolbar itself, NOT the waveform or the whole panel.
local function draw_controls(ctx,state,preview,compact)
  local r=reaper
  if compact then
    local room=r.ImGui_GetContentRegionAvail(ctx)
    local width=(Icons.available(ctx,'play') and 28 or 56)
      +(state.midi_active_path and 32 or 64)
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.max(0,(room-width)*0.5))
    return draw_transport_buttons(ctx,state,preview,1,true)
  end
  local room=type(r.ImGui_GetContentRegionAvail)=='function'
    and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 1200
  if room>=1040 or type(r.ImGui_WindowFlags_HorizontalScrollbar)~='function'
      or type(r.ImGui_BeginChild)~='function' then
    return draw_controls_body(ctx,state,preview)
  end
  local frame=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
  local visible=r.ImGui_BeginChild(ctx,'##jkk_visualizer_toolbar_scroll',0,frame+24,0,
    r.ImGui_WindowFlags_HorizontalScrollbar())
  if visible then draw_controls_body(ctx,state,preview) end
  if visible then r.ImGui_EndChild(ctx) end
end

local function preview_canvas_gap(ctx)
  local r=reaper
  if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,1) end
  -- Reduce the existing gap by 2px without submitting a negative-size item.
  r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)-2)
end

local function draw_mode_button(ctx, state, label, mode, width)
  local r = reaper
  local selected = state.visualizer_mode == mode
  if selected and r.ImGui_PushStyleColor then
    local accent = theme_color(state, "slider", 0x268DBBFF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Button(), accent)
  end
  local clicked = r.ImGui_Button(ctx, label .. "##visual_mode_" .. mode, width or 82, 0)
  if selected and r.ImGui_PopStyleColor then r.ImGui_PopStyleColor(ctx, 1) end
  if clicked then state.visualizer_mode = mode end
end

local function map_mouse_to_time(mouse_x, canvas_x, canvas_w, view_start, view_end)
  local ratio = clamp((mouse_x - canvas_x) / math.max(1, canvas_w), 0, 1)
  return view_start + (view_end - view_start) * ratio
end

-- Read-only automatic regions. Drag directly from the 12px band to
-- REAPER Arrange; the ordinary waveform below still supports manual ranges.
local REGION_BAR_H=12
local SELECTION_BAR_H=12
local function drag_handle_cursor(ctx)
  local r=reaper
  -- Use the OS-native pointing hand for draggable range/region bands.
  -- Do not load or force a custom .cur image through js_ReaScriptAPI.
  if type(r.ImGui_SetMouseCursor)=='function' and type(r.ImGui_MouseCursor_Hand)=='function' then
    r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_Hand())
  end
end
local function selection_drag_band(ctx,state,engine,preview,canvas,mouse_x,mouse_y,inside)
  local a,b=state.visualizer_selection_start,state.visualizer_selection_end
  if not (a and b and b-a>=0.005) then return false end
  local bottom=canvas.y+canvas.height
  if not inside or mouse_y<bottom-SELECTION_BAR_H or mouse_y>bottom then return false end
  local start_time=state.visualizer_view_start or 0
  local end_time=state.visualizer_view_end or preview.duration
  local span=math.max(1e-9,end_time-start_time)
  local x1=canvas.x+clamp((a-start_time)/span,0,1)*canvas.width
  local x2=canvas.x+clamp((b-start_time)/span,0,1)*canvas.width
  if mouse_x<x1 or mouse_x>x2 then return false end
  drag_handle_cursor(ctx)
  local r=reaper
  if r.ImGui_IsMouseClicked(ctx,0) then
    local entry=DawTransfer.visual_entry(engine.path,preview.duration,preview,a,b)
    ArrangeDrag.arm(state,{entry},r)
  end
  return true
end
local function region_display(preview,region)
  if preview.reverse then return preview.duration-region.finish,preview.duration-region.start end
  return region.start,region.finish
end
local function hit_region(regions,preview,mouse_x,canvas,view_start,view_end)
  local span=math.max(1e-6,view_end-view_start)
  for i,region in ipairs(regions) do
    local a,b=region_display(preview,region)
    local x1=canvas.x+(a-view_start)/span*canvas.width
    local x2=canvas.x+(b-view_start)/span*canvas.width
    if mouse_x>=x1 and mouse_x<=x2 then return i end
  end
  return nil
end
local function region_drag_band(ctx,state,engine,preview,canvas,mouse_x,mouse_y,inside)
  if (state.layout_profiles or {}).variation_visible==false then return false end
  local r=reaper
  local in_band=inside and mouse_y>=canvas.y and mouse_y<canvas.y+REGION_BAR_H
  if not in_band then return false end
  local regions=state.variation_regions or {}
  local index=hit_region(regions,preview,mouse_x,canvas,
    state.visualizer_view_start or 0,state.visualizer_view_end or preview.duration)
  if index then drag_handle_cursor(ctx) end
  if index and r.ImGui_IsMouseClicked(ctx,0) then
    if index then
      state.variation_selected=index
      local a,b=region_display(preview,regions[index])
      local entry=DawTransfer.visual_entry(engine.path,preview.duration,preview,a,b)
      -- Global mouse tracker survives focus transfer to REAPER Arrange.
      ArrangeDrag.arm(state,{entry},r)
    end
  end
  return true
end

local function update_canvas_interaction(ctx, state, engine, preview, canvas)
  local r = reaper
  local hovered = r.ImGui_IsItemHovered(ctx)
  local mouse_x, mouse_y = r.ImGui_GetMousePos(ctx)
  local inside_x = mouse_x >= canvas.x and mouse_x <= canvas.x + canvas.width
  local inside_y = mouse_y >= canvas.y and mouse_y <= canvas.y + canvas.height
  local inside = hovered and inside_x and inside_y
  -- Pure hover feedback: no saved selection, no audio seek, no tooltip.
  state.visualizer_hover_x=nil
  local view_start, view_end = state.visualizer_view_start, state.visualizer_view_end
  local duration = engine.source and engine.source.duration or 0

  if inside and r.ImGui_IsMouseClicked(ctx, 2) then
    -- Middle-click resets both the amplitude and horizontal viewport zoom.
    state.visualizer_vertical_zoom = 1
    state.visualizer_view_start = 0
    state.visualizer_view_end = duration > 0 and duration or 1
    state.visualizer_waveform_dirty = true
  end
  if inside and type(r.ImGui_GetMouseWheel) == 'function' then
    local wheel, horizontal = r.ImGui_GetMouseWheel(ctx)
    local mods = type(r.ImGui_GetKeyMods) == 'function' and r.ImGui_GetKeyMods(ctx) or 0
    local ctrl = type(r.ImGui_Mod_Ctrl) == 'function' and (mods & r.ImGui_Mod_Ctrl()) ~= 0
    local shift = type(r.ImGui_Mod_Shift) == 'function' and (mods & r.ImGui_Mod_Shift()) ~= 0
    -- ReaImGui converts Shift+vertical wheel into the HORIZONTAL return value.
    if shift and horizontal and horizontal ~= 0 then wheel = horizontal end
    if wheel and wheel ~= 0 then
      if ctrl and duration > 0 then
        local anchor = map_mouse_to_time(mouse_x,canvas.x,canvas.width,view_start,view_end)
        local span = view_end-view_start
        local next_span=clamp(span * (wheel > 0 and 0.78 or 1.28),math.min(0.05,duration),duration)
        local ratio=(anchor-view_start)/math.max(1e-9,span)
        local next_start=clamp(anchor-next_span*ratio,0,math.max(0,duration-next_span))
        state.visualizer_view_start=next_start
        state.visualizer_view_end=next_start+next_span
        state.visualizer_waveform_dirty=true
      elseif shift and duration > 0 then
        local span=view_end-view_start
        local next_start=clamp(view_start-wheel*span*0.12,0,math.max(0,duration-span))
        state.visualizer_view_start=next_start
        state.visualizer_view_end=next_start+span
        state.visualizer_waveform_dirty=true
      else
        -- Ordinary wheel changes visible waveform amplitude, NOT time width.
        local zoom = state.visualizer_vertical_zoom or 1
        state.visualizer_vertical_zoom = clamp(zoom * (wheel > 0 and 1.2 or 1/1.2),0.25,6)
      end
    end
  end

  if region_drag_band(ctx,state,engine,preview,canvas,mouse_x,mouse_y,inside) then return end
  if selection_drag_band(ctx,state,engine,preview,canvas,mouse_x,mouse_y,inside) then return end
  if inside then
    state.visualizer_hover_x=clamp(mouse_x,canvas.x,canvas.x+canvas.width)
    if type(r.ImGui_SetMouseCursor)=='function' and type(r.ImGui_MouseCursor_TextInput)=='function' then
      r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_TextInput())
    end
  end

  if inside and r.ImGui_IsMouseClicked(ctx, 0) then
    state._source_reveal_temporary=nil
    local time = map_mouse_to_time(mouse_x, canvas.x, canvas.width, view_start, view_end)
    state.visualizer_cursor_time = time
    state.variation_auto_skip_pending=false -- an explicit user seek wins
    state.visualizer_dragging = true
    state.visualizer_drag_origin = time
    state.visualizer_selection_start = nil
    state.visualizer_selection_end = nil
  end

  if state.visualizer_dragging and r.ImGui_IsMouseDown(ctx, 0) then
    local current = map_mouse_to_time(mouse_x, canvas.x, canvas.width, view_start, view_end)
    local origin = state.visualizer_drag_origin or current
    if math.abs(current - origin) > 0.002 then
      state.visualizer_selection_start = math.min(origin, current)
      state.visualizer_selection_end = math.max(origin, current)
    end
    state.visualizer_cursor_time = current
  end

  if state.visualizer_dragging and r.ImGui_IsMouseReleased(ctx, 0) then
    local current = map_mouse_to_time(mouse_x, canvas.x, canvas.width, view_start, view_end)
    local origin = state.visualizer_drag_origin or current
    if math.abs(current - origin) <= 0.002 then
      state.visualizer_selection_start = nil
      state.visualizer_selection_end = nil
      -- A simple click seeks the private preview, never REAPER's edit cursor.
      if preview then
        local in_range=preview.playing and preview.duration and
          ((preview.offset or 0)>0.0005 or (preview.region_end or preview.duration)<preview.duration-0.0005)
        if in_range then
          -- The preview is playing a selected range: leave it and continue
          -- over the whole file from the clicked point (seek would stay
          -- clamped inside the old range).
          state.visualizer_cursor_time=current
          if play_selected(state,preview) then state.preview_paused=false end
        else
          preview:seek(to_source_time(preview,current))
        end
      end
    elseif preview and state.visualizer_selection_start and state.visualizer_selection_end
        and state.visualizer_selection_end-state.visualizer_selection_start>=0.005 then
      -- A dragged range plays at once, from its start; Loop repeats just the range.
      if play_selected(state,preview) then state.preview_paused=false end
    end
    state.visualizer_dragging = false
    state.visualizer_drag_origin = nil
  end
end

-- Global transfer controls, shown for single, multi and empty selections.
-- The Search Results header no longer contains a separate transfer-mode combo.
-- Channel toggles are left-aligned; transfer combo and the highlighted
-- Send button form a centered group to their right. No button wrapping.
local function draw_info_body(ctx,state,source,preview,width)
  local r=reaper
  if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,4) end
  -- Keep Ch 1 and Ch 2 stable while a new audio source is being opened.
  -- Hide Ch 2 only for a confirmed mono file. Unknown channel metadata is
  -- not evidence of mono; additional channels appear only for real >=3ch files.
  local actual_channels=source and tonumber(source.channels) or nil
  if not actual_channels or actual_channels<1 then
    local selected=state.model and state.model.get_selected_item
      and state.model:get_selected_item() or nil
    actual_channels=selected and selected.technical
      and tonumber(selected.technical.channels) or nil
  end
  local channel_count=math.max(1,math.min(12,math.floor(
    (actual_channels and actual_channels>=1) and actual_channels or 2)))
  local modes=DawTransfer.SEND_MODES
  -- Do NOT enumerate every search result every GUI frame just to display
  -- the transfer mode. Selection changes already update multi_count.
  local count=tonumber(state.multi_count)
  if count==nil then
    count=0
    for _ in pairs(state.multi_selected or {}) do count=count+1 end
    if count==0 and state.model and state.model.get_selected_item
        and state.model:get_selected_item() then count=1 end
  end
  local can_regions=count==1 and (state.layout_profiles or {}).variation_visible~=false
    and #(state.variation_regions or {})>=2
  local requested=(state.layout_profiles or {}).reaper_multi_layout or 'selected_track'
  local display=modes[1].label
  local valid=false
  for _,opt in ipairs(modes) do
    if opt.id==requested and (can_regions or not opt.id:match('^regions_')) then
      display=opt.label;valid=true;break
    end
  end
  if not valid then
    local fallback=DawTransfer.mode_for_selection(state,count)
    for _,opt in ipairs(modes) do if opt.id==fallback then display=opt.label;break end end
  end
  local button_w,combo_w,space,arrow_w=133,206,7,25
  local eligible={}
  for _,opt in ipairs(modes) do
    if can_regions or not opt.id:match('^regions_') then eligible[#eligible+1]=opt end
  end
  local function step_mode(delta)
    local at=1
    for i,opt in ipairs(eligible) do if opt.id==requested then at=i;break end end
    local chosen=eligible[((at-1+delta)%#eligible)+1]
    if chosen then
      state.layout_profiles.reaper_multi_layout=chosen.id
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
  end
  local frame=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 23
  local text_width=r.ImGui_CalcTextSize
  local left_controls_w=state.midi_active_path and 0 or frame+4+(text_width and text_width(ctx,'Sum Mono') or 67)
  for ch=1,(state.midi_active_path and 0 or channel_count) do
    left_controls_w=left_controls_w+4+frame+4+
      (text_width and text_width(ctx,'Ch '..ch) or 31)
  end
  local avail=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or width or 1000
  local start_x=r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx)
  local transfer_w=combo_w+arrow_w*2+space*3+button_w
  -- Sum Mono is a separate preview option, never part of the channels table.
  local mono_preview=preview or state.audio_preview
  if state.midi_active_path then
    r.ImGui_Dummy(ctx,1,frame)
  else
  local changed_mono,mono_on=r.ImGui_Checkbox(ctx,'Sum Mono##visualizer_sum_mono',
    mono_preview and mono_preview.mono==true or false)
  if changed_mono and mono_preview then
    set_preview_option(state,mono_preview,'mono',mono_on)
  end
  if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and
      type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,
      'Send the same native mono downmix to hardware outputs 1 and 2. No project tracks or Monitoring FX.')
  end
  local channels=state.visualizer_channel_enabled or {}
  for ch=1,channel_count do
    r.ImGui_SameLine(ctx,0,4)
    local changed,on=r.ImGui_Checkbox(ctx,'Ch '..ch..'##viz_channel_'..ch,channels[ch]~=false)
    if changed then
      local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
      local ctrl=type(r.ImGui_Mod_Ctrl)=='function' and (mods & r.ImGui_Mod_Ctrl())~=0
      if ctrl then
        -- Ctrl+click applies the clicked channel's NEW state to the other
        -- channels of this file. It must not modify the Sum Mono option.
        for other=1,channel_count do channels[other]=on end
      else
        channels[ch]=on
      end
      state.visualizer_channel_enabled=channels
    end
  end
  end -- MIDI always uses the native stereo hardware pair
  r.ImGui_SameLine(ctx,0,10)
  if start_x and r.ImGui_SetCursorPosX then
    local left_bound=start_x+left_controls_w+10
    local centered=start_x+(avail-transfer_w)*0.5
    r.ImGui_SetCursorPosX(ctx,math.max(left_bound,centered))
  end
  if Icons.button(ctx,state,'send_mode_prev','nav_left','◀',arrow_w,nil,{size=12}) then step_mode(-1) end
  r.ImGui_SameLine(ctx,0,space)
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,combo_w) end
  local cx,cy
  if r.ImGui_GetCursorScreenPos then cx,cy=r.ImGui_GetCursorScreenPos(ctx) end
  local preview_text=(cx and r.ImGui_DrawList_AddText) and '' or display
  local pushed=Palette.push_combo_text(ctx,state)
  if r.ImGui_BeginCombo(ctx,'##bottom_reaper_send_mode',preview_text) then
    for _,opt in ipairs(modes) do
      if can_regions or not opt.id:match('^regions_') then
        if r.ImGui_Selectable(ctx,opt.label..'##sendmode_'..opt.id,requested==opt.id) then
          state.layout_profiles=state.layout_profiles or {}
          state.layout_profiles.reaper_multi_layout=opt.id
          if state.save_layout_profiles then state.save_layout_profiles() end
        end
      end
    end
    r.ImGui_EndCombo(ctx)
  end
  Palette.pop_combo_text(ctx,pushed)
  r.ImGui_SameLine(ctx,0,space)
  if Icons.button(ctx,state,'send_mode_next','nav_right','▶',arrow_w,nil,{size=12}) then step_mode(1) end
  r.ImGui_SameLine(ctx,0,space)
  -- Highlight is a separate theme role from 'confirm'; never use a
  -- green confirmation button for an ordinary REAPER transfer.
  local styled=false
  if state.theme and type(state.theme.PushButton)=='function' then
    styled=pcall(state.theme.PushButton,ctx,'highlight')
  end
  if not styled and r.ImGui_PushStyleColor and r.ImGui_Col_Button then
    local accent=Palette.get(state).accent
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Button(),accent)
    styled='fallback'
  end
  if r.ImGui_Button(ctx,'Send to REAPER##bottom_send',button_w,0) then
    local _,message=DawTransfer.send_selection(state,state.model or {})
    state.notice=message
  end
  if styled=='fallback' then r.ImGui_PopStyleColor(ctx,1)
  elseif styled then pcall(state.theme.PopButton,ctx) end
  if cx and type(r.ImGui_GetWindowDrawList)=='function' and type(r.ImGui_DrawList_AddText)=='function' then
    local tw=r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,display) or #display*7
    local font_h=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
    local frame_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 26
    local centered_x=cx+math.max(5,(combo_w-21-tw)*0.5)
    r.ImGui_DrawList_AddText(r.ImGui_GetWindowDrawList(ctx),centered_x,cy+(frame_h-font_h)*0.5,Palette.get(state).text,display)
  end
end

-- Narrow side-panel extensions must not make Send to REAPER, channel toggles
-- or transfer-mode selection inaccessible. The canvas remains clipped to the
-- allotted width; only this footer receives optional horizontal scrolling.
function M.draw_info(ctx,state,source,preview,width)
  local r=reaper
  local room=type(r.ImGui_GetContentRegionAvail)=='function'
    and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 1200
  if room>=660 or type(r.ImGui_WindowFlags_HorizontalScrollbar)~='function'
      or type(r.ImGui_BeginChild)~='function' then
    return draw_info_body(ctx,state,source,preview,width)
  end
  local frame=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
  local visible=r.ImGui_BeginChild(ctx,'##jkk_visualizer_footer_scroll',0,frame+28,0,
    r.ImGui_WindowFlags_HorizontalScrollbar())
  if visible then draw_info_body(ctx,state,source,preview,width) end
  if visible then r.ImGui_EndChild(ctx) end
end

-- Match waveform/footer reservation to the actual narrow toolbar height.
-- Without this the canvas could extend over the scrolling Send controls.
local function footer_reserve(ctx)
  local r=reaper
  local w=type(r.ImGui_GetContentRegionAvail)=='function'
    and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 1200
  if w<660 and type(r.ImGui_WindowFlags_HorizontalScrollbar)=='function'
      and type(r.ImGui_BeginChild)=='function' then
    local frame=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
    return frame+36
  end
  return 38
end

-- Pure decision helper: test and tune without an actual REAPER audio source.
function M.should_prepare_spectrogram(mode,ready_at,now,fast_browse)
  if mode=='waveform' then return true end -- permit set_mode cleanup
  return fast_browse==false or ready_at==nil or (tonumber(now) or 0)>=(tonumber(ready_at) or 0)
end

-- Selection first paint: avoid opening the visualizer's second PCM source,
-- probing cached peaks or creating any FFT/texture on the same GUI frame as
-- the result click. Start SWS audio from indexed duration immediately; the
-- visualizer source is opened on the following defer cycle. Rapid keyboard
-- browsing therefore coalesces obsolete waveform opens, while File Inspector,
-- Path and the selected row can paint without waiting for disk peak work.
-- Files without a DB duration use the original synchronous initialization.
function M.can_first_paint(engine,item,pending_id)
  if not item or type(item.path)~='string' or item.path=='' then return false end
  local id=item.id or item.path
  if engine.item_id==id or pending_id==id then return false end
  return (tonumber(item.technical and item.technical.duration_seconds) or 0)>0
end

-- Header details share PREVIEW's fixed line; they never submit another layout
-- item or wrap a long filename into extra rows above the controls.
local function draw_preview_details(ctx,state,text)
  local r=reaper
  local rect=state._preview_header_details
  if not rect or rect.right<=rect.x then return end
  text=tostring(text):gsub('[\r\n\t]',' ')
  local dl=r.ImGui_GetWindowDrawList(ctx)
  r.ImGui_DrawList_PushClipRect(dl,rect.x,rect.y,rect.right,rect.bottom,true)
  r.ImGui_DrawList_AddText(dl,rect.x,rect.y,
    r.ImGui_GetStyleColor(ctx,r.ImGui_Col_TextDisabled()),text)
  r.ImGui_DrawList_PopClipRect(dl)
end

local function draw_pending_visualizer(ctx,state,item,preview,palette,compact)
  local r=reaper
  if compact then return draw_controls(ctx,state,preview,true) end
  local duration=tonumber(item.technical and item.technical.duration_seconds) or 0
  -- Preserve the normal canvas footprint while native media is pending.
  -- Never display the previous file's waveform.
  draw_preview_details(ctx,state,string.format('%s  |  %.1f sec',
    tostring(item.filename or ''),duration))
  draw_controls(ctx,state,preview)
  preview_canvas_gap(ctx)
  local available_w,available_h=r.ImGui_GetContentRegionAvail(ctx)
  local canvas_h=math.max(70,available_h-footer_reserve(ctx))
  local artwork_visible=not state._force_hide_artwork and state.layout_profiles and state.layout_profiles.artwork
    and state.layout_profiles.artwork.waveform==true
  local artwork_space=artwork_visible and (math.min(canvas_h,math.max(48,available_w*0.27))+10) or 0
  if artwork_space>0 then
    Artwork.draw(ctx,state,item,'waveform',artwork_space-10,canvas_h)
    r.ImGui_SameLine(ctx,0,10)
  end
  local canvas_w=math.max(120,available_w-artwork_space)
  local canvas_x,canvas_y=r.ImGui_GetCursorScreenPos(ctx)
  local canvas={x=canvas_x,y=canvas_y,width=canvas_w,height=canvas_h}
  r.ImGui_InvisibleButton(ctx,'##jkk_visualizer_canvas',canvas_w,canvas_h)
  VisualizerRenderer.draw(ctx,canvas,nil,nil,{
    mode='waveform',view_start=0,view_end=duration,vertical_zoom=1,
    background=palette.canvas,grid_color=palette.grid,
  })
  M.draw_info(ctx,state,nil,preview,canvas_w)
end

local function first_paint_selection(ctx,state,item,preview,palette,compact)
  local r=reaper
  local duration=tonumber(item.technical and item.technical.duration_seconds) or 0
  -- Reset cursor/regions now, so the previous file's time selection cannot
  -- accidentally affect the newly started audio preview.
  state.visualizer_cursor_time=nil
  state.visualizer_selection_start=nil
  state.visualizer_selection_end=nil
  state.visualizer_view_start=0
  state.visualizer_view_end=duration
  state.visualizer_vertical_zoom=1.0
  state.variation_regions={}
  state.variation_selected=nil
  state.variation_scanner=nil
  state.variation_leading_start=nil
  state.variation_scan_started_when_ready=false
  state.variation_auto_skip_pending=(state.layout_profiles or {}).auto_skip_leading_silence==true
  state.visualizer_last_view_key=nil
  state.visualizer_notice=nil
  state.preview_paused=false
  local allow_autoplay=not state.suppress_initial_autoplay
  state._visualizer_first_paint_autoplay=allow_autoplay
  local profile_token=SelectionProfiler.begin_scope('audio.set_item')
  preview:set_item(item.path,duration)
  SelectionProfiler.end_scope(profile_token)
  state.audio_preview_notice=nil
  local favorite=state.favorite_request_play and
    state.favorite_request_play:gsub('/','\\'):lower()==item.path:gsub('/','\\'):lower()
  if preview.path and favorite then
    state.favorite_request_play=nil
    play_selected(state,preview)
  elseif preview.path and preview.auto_play and allow_autoplay then
    play_selected(state,preview)
  end
  state.suppress_initial_autoplay=false
  apply_source_reveal(state,item,preview,'first_paint')
  if preview.playing then preview:tick() end
  draw_pending_visualizer(ctx,state,item,preview,palette,compact)
end

-- MIDI selection path bypasses the native PCM waveform/FFT engine entirely.
-- Parse instantly for piano roll; generate stereo WAV in cooperative UI ticks.
local function draw_midi_preview(ctx,state,item,preview,engine,palette,compact)
 local r=reaper
 local renderer=state.midi_browser_renderer
 if not renderer then renderer=MidiRenderer.new();state.midi_browser_renderer=renderer end
 local changed=state.midi_active_path~=item.path
 if changed then
  if not state.midi_active_path then
   state._before_midi_mono=preview.mono
   state._before_midi_reverse=preview.reverse
  end
  preview:stop()
  state.midi_active_path=item.path
  preview:set_option('mono',false)
  preview:set_option('reverse',false)
  preview:set_item(item.path,0)
  state.visualizer_cursor_time=0
  state.visualizer_selection_start=nil;state.visualizer_selection_end=nil
  state.variation_regions={};state.variation_selected=nil
  state.variation_leading_start=nil;state.variation_auto_skip_pending=false
  state.preview_paused=false
  state._midi_play_when_ready=preview.auto_play and not state.suppress_initial_autoplay
  state.suppress_initial_autoplay=false
  state._visualizer_first_paint_id=nil
  state._visualizer_first_paint_autoplay=nil
  state.restart_preview_item_id=nil
  if engine.item_id~=nil then engine:set_item(nil) end
 end
 local mp=(state.layout_profiles or {}).midi_preview or {}
 local wav=mp.source=='custom' and mp.custom_wav or MidiRenderer.preset_path(mp.source or 'piano')
 local oldkey=renderer.active_key
 local visual,err=renderer:select(item.path,wav,mp.note_end_mode)
 if oldkey and renderer.active_key~=oldkey then
  -- A Settings source/BPM change invalidates the old rendered preview.
  preview:set_item(item.path,0)
  state._midi_play_when_ready=preview.auto_play
  state.visualizer_cursor_time=0
 end
 if visual and preview.duration~=visual.duration then
  preview:set_item(item.path,visual.duration)
 end
 if renderer.job then renderer:tick() end
 if renderer.rendered and preview.playback_path~=renderer.rendered then
  preview.playback_path=renderer.rendered
 end
 if state.favorite_request_play and
    state.favorite_request_play:gsub('/','\\'):lower()==item.path:gsub('/','\\'):lower() then
  state.favorite_request_play=nil
  state._midi_play_when_ready=true
 end
 if preview.playback_path and state._midi_play_when_ready then
  state._midi_play_when_ready=false
  play_selected(state,preview)
 end
 if state.restart_preview_item_id==item.id then
  state.restart_preview_item_id=nil
  if preview.auto_play then
   if preview.playback_path then play_selected(state,preview,true)
   else state._midi_play_when_ready=true end
  end
 end
 if preview.playing then
  preview:tick()
  state.visualizer_cursor_time=preview.position
 end
 if compact then
  state.audio_preview_notice=renderer.error or err
  return draw_controls(ctx,state,preview,true)
 end
 if visual then
  draw_preview_details(ctx,state,string.format('%s | %.1f sec | %d notes | %.1f BPM',
   tostring(item.filename or item.path:match('[^/\\]+$') or 'MIDI'),visual.duration,visual.notes,visual.bpm))
 else draw_preview_details(ctx,state,'MIDI file') end
 draw_controls(ctx,state,preview)
 preview_canvas_gap(ctx)
 local w,h=r.ImGui_GetContentRegionAvail(ctx)
 local canvas={width=math.max(120,w),height=math.max(70,h-footer_reserve(ctx))}
 canvas.x,canvas.y=r.ImGui_GetCursorScreenPos(ctx)
 r.ImGui_InvisibleButton(ctx,'##jkk_midi_piano_roll',canvas.width,canvas.height)
 if visual then
  PianoRoll.draw(ctx,state,visual,preview,canvas,palette)
  if r.ImGui_IsItemHovered(ctx) and r.ImGui_IsMouseClicked(ctx,0) then
   local mx=r.ImGui_GetMousePos(ctx)
   local localx=mx-canvas.x-44
   if localx>=0 then
    local seek=clamp(localx/math.max(10,canvas.width-44)*visual.duration,0,visual.duration-.001)
    preview:seek(seek)
    state.visualizer_cursor_time=seek
   end
  end
 else
  local dl=r.ImGui_GetWindowDrawList(ctx)
  r.ImGui_DrawList_AddRectFilled(dl,canvas.x,canvas.y,canvas.x+canvas.width,canvas.y+canvas.height,palette.canvas)
 end
 -- Status is painted over the piano roll, never submitted as a layout item.
 -- A render starting/finishing must not change the canvas height or toolbar.
 local status=renderer.error and ('MIDI preview: '..tostring(renderer.error))
   or (renderer.job and 'Rendering MIDI...' or nil)
 if status then
  status=status:gsub('[\r\n\t]',' ')
  local dl=r.ImGui_GetWindowDrawList(ctx)
  local tw,th=r.ImGui_CalcTextSize(ctx,status)
  local x=math.max(canvas.x+8,canvas.x+canvas.width-tw-10)
  local y=canvas.y+canvas.height-th-8
  r.ImGui_DrawList_PushClipRect(dl,canvas.x,canvas.y,canvas.x+canvas.width,canvas.y+canvas.height,true)
  r.ImGui_DrawList_AddText(dl,x,y,renderer.error and 0xEE8B79FF or theme_color(state,'accent',0xE3DB8EFF),status)
  r.ImGui_DrawList_PopClipRect(dl)
 end
 local notice=renderer.error or err
 if notice then
  state.audio_preview_notice=notice
 elseif renderer.job then
  state.audio_preview_notice=nil
 end
 M.draw_info(ctx,state,nil,preview,canvas.width)
end

function M.draw(ctx, model, state, compact)
  local r = reaper
  state._preview_header_details=nil
  if not compact then
  local header_x,header_y=r.ImGui_GetCursorScreenPos(ctx)
  local header_width=r.ImGui_GetContentRegionAvail(ctx)
  r.ImGui_TextColored(ctx,theme_color(state,'accent',0xE3DB8EFF),'PREVIEW')
  state._preview_header_details={
    x=header_x+r.ImGui_CalcTextSize(ctx,'PREVIEW')+8,y=header_y,
    right=header_x+header_width,bottom=header_y+r.ImGui_GetTextLineHeight(ctx),
  }
  -- Fixed 4px gap below the title, independent of default item spacing.
  r.ImGui_SetCursorScreenPos(ctx,header_x,header_y+r.ImGui_GetTextLineHeight(ctx)+4)
  end
  local engine = ensure_engine(state)
  local preview = ensure_preview(state)
  local palette=Palette.get(state)
  VisualizerRenderer.set_light_mode(palette.light)
  VisualizerRenderer.set_color_adjust(VizColors.get(state,'spectrogram'))
  if (state.multi_count or 0)>1 then
    state._visualizer_first_paint_id=nil
    state._visualizer_first_paint_autoplay=nil
    state._visualizer_source_dwell_until=nil
    if preview.playing then preview:stop() end
    if state.midi_active_path then
      if state.midi_browser_renderer then state.midi_browser_renderer:clear_active() end
      state.midi_active_path=nil;state._midi_play_when_ready=false
      preview:set_option('mono',state._before_midi_mono==true)
      preview:set_option('reverse',state._before_midi_reverse==true)
      state._before_midi_mono=nil;state._before_midi_reverse=nil
    end
    -- Invalidate the prior single preview target exactly once when entering
    -- multi-select. Otherwise clicking that same sound afterward can appear
    -- unchanged (engine.item_id matches) and silently skip Auto-Play.
    if engine.item_id~=nil then engine:set_item(nil) end
    if preview.path~=nil then preview:set_item(nil,0) end
    -- Multi-selection information is already visible in Search Results;
    -- do not inject an extra shortcut/status line below the tabs.
    if compact then return draw_controls(ctx,state,preview,true) end
    r.ImGui_TextDisabled(ctx,'Waveform preview is hidden during multi-selection.')
    -- With no canvas, reserve the flexible middle area so the shared send
    -- controls remain at the bottom edge of the deck, not under the caption.
    if type(r.ImGui_GetContentRegionAvail)=='function' and type(r.ImGui_Dummy)=='function' then
      local _,remaining_h=r.ImGui_GetContentRegionAvail(ctx)
      if type(remaining_h)=='number' and remaining_h>45 then
        r.ImGui_Dummy(ctx,1,remaining_h-(footer_reserve(ctx)+5))
      end
    end
    M.draw_info(ctx,state,nil,preview,0)
    return
  end
  local item = model:get_selected_item()
  if item and item.unreal_asset then
    if not item.unreal_ready and not item.unreal_error then
      local ready=require('ui.project.unreal_catalog').resolve(item)
      if ready then item.unreal_play_pending=true end
    end
    if not item.unreal_ready then
      preview:set_item(nil,0)
      engine:set_item(nil)
      state.audio_preview_notice=item.unreal_error
      if compact then draw_controls(ctx,state,preview,true)
      else r.ImGui_TextWrapped(ctx,item.unreal_error or 'Preparing Unreal WAV...') end
      return -- never open the game asset, or an unresolved placeholder, as PCM
    end
    if item.unreal_play_pending then
      item.unreal_play_pending=nil
      state.favorite_request_play=item.path -- use the existing immediate audition path
    end
  end
  -- A selected WAV can be open in the waveform engine as a native PCM_Source.
  -- Never reopen it while the metadata writer is copying/publishing the file:
  -- Windows otherwise rejects os.rename() and Apply appears to do nothing.
  local metadata_job=state.metadata_write_task
  if metadata_job and item and metadata_job.entries[item.path] then
    if compact then return draw_controls(ctx,state,preview,true) end
    r.ImGui_TextDisabled(ctx,'Saving WAV metadata...')
    if type(r.ImGui_GetContentRegionAvail)=='function' and type(r.ImGui_Dummy)=='function' then
      local _,remaining_h=r.ImGui_GetContentRegionAvail(ctx)
      if type(remaining_h)=='number' and remaining_h>45 then
        r.ImGui_Dummy(ctx,1,remaining_h-(footer_reserve(ctx)+5))
      end
    end
    M.draw_info(ctx,state,nil,preview,0)
    return
  end
  if item and MidiRenderer.is_midi(item.path) then
    draw_midi_preview(ctx,state,item,preview,engine,palette,compact)
    return
  end
  if state.midi_active_path then
    if state.midi_browser_renderer then state.midi_browser_renderer:clear_active() end
    state.midi_active_path=nil
    state._midi_play_when_ready=false
    preview:stop()
    -- Restore the user's audio-only transport topology.
    preview:set_option('mono',state._before_midi_mono==true)
    preview:set_option('reverse',state._before_midi_reverse==true)
    state._before_midi_mono=nil;state._before_midi_reverse=nil
  end
  local target_id=item and (item.id or item.path) or nil
  local item_changed = engine.item_id ~= target_id
  local first_paint_id=state._visualizer_first_paint_id
  if item_changed and M.can_first_paint(engine,item,first_paint_id) then
    state._visualizer_first_paint_id=target_id
    local begin_now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
    state._visualizer_source_dwell_until=begin_now+0.12
    -- A new explicit selection overrides any replay request for the old file.
    state.restart_preview_item_id=nil
    first_paint_selection(ctx,state,item,preview,palette,compact)
    return
  end
  local staged_selection=item_changed and target_id~=nil and first_paint_id==target_id
  local source_waited=staged_selection and not preview.auto_play and not preview.playing
    and state.favorite_request_play==nil
    and ((state.layout_profiles or {}).spectrogram_cache or {}).fast_browse~=false
  -- With Auto-Play off, opening a second REAPER PCM source on an HDD can
  -- synchronously stall for 70-180ms. Coalesce fast browsing: don't open a
  -- waveform for a sound the user passes over within 120ms. Auto-Play ON,
  -- manual Play/Favorites, files without indexed duration and normal source
  -- initialization are untouched. Keep the selected row/text immediate.
  if source_waited then
    local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
    if now<(state._visualizer_source_dwell_until or 0) then
      state.restart_preview_item_id=nil
      draw_pending_visualizer(ctx,state,item,preview,palette,compact)
      return
    end
  end
  state._visualizer_first_paint_id=nil
  local staged_autoplay=state._visualizer_first_paint_autoplay
  state._visualizer_first_paint_autoplay=nil
  state._visualizer_source_dwell_until=nil
  local restart_current=(not item_changed and item and state.restart_preview_item_id==item.id)
  -- Consume the click request once, including when playback is disabled,
  -- so it cannot leak into a later file selection or Auto-Play toggle.
  state.restart_preview_item_id=nil

  if item_changed then
    -- Do not discard recent bitmap textures when moving to the next file.
    VisualizerRenderer.clear_texture()
    local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
    state.visualizer_spec_ready_at=now+0.16
    -- Coalesce rapidly-changing selections before requesting thousands of
    -- REAPER native peaks. Keystrokes + audio preview stay immediate.
    -- The 120ms idle window already coalesced stale selections. Don't add
    -- another 85ms wait before fetching peaks for the settled file.
    state.visualizer_wave_ready_at=source_waited and now or now+0.085
    state.visualizer_notice = nil
    state.visualizer_last_view_key = nil
    local profile_token=SelectionProfiler.begin_scope('waveform.open_source')
    local ok, err = engine:set_item(item)
    SelectionProfiler.end_scope(profile_token)
    state.visualizer_view_start = 0
    state.visualizer_view_end = engine.source and engine.source.duration or 1
    state.visualizer_vertical_zoom = 1.0
    state.preview_paused=false
    state.visualizer_cursor_time = nil
    state.visualizer_selection_start = nil
    state.visualizer_selection_end = nil
    state._source_reveal_temporary=nil
    state.visualizer_waveform_dirty = true
    state.variation_regions={}
    state.variation_selected=nil
    state.variation_scanner=nil
    state.variation_scanner_retries=0
    state.variation_scanner_retry_at=nil
    state._region_auto_peak_attempted=nil
    state._region_auto_peak_rebuild_pending=nil
    state.variation_leading_start=nil
    state.variation_scan_started_when_ready=false
    state.variation_auto_skip_pending=(state.layout_profiles or {}).auto_skip_leading_silence==true
    if engine.source then
      local scanner_token=SelectionProfiler.begin_scope('waveform.scanner_init')
      local scanner=Variations.new_scanner(engine.source,r,{gap=(state.layout_profiles or {}).variation_silence_seconds or 0.5,
        threshold=Variations.db_to_threshold((state.layout_profiles or {}).variation_threshold_db)})
      SelectionProfiler.end_scope(scanner_token)
      state.variation_scanner=scanner
      -- No pre-waveform probe: GetPeaks can temporarily report zero samples
      -- during cache initialization. Playback starts at 0 while the waveform
      -- loads; Auto Skip will only run after independent waveform validation.
    end
    -- Only on the initial, same-file restore: keep the prior zoom and range.
    -- A newly clicked file always starts with its full duration visible.
    local saved = state.restored_visualizer_view
    state.restored_visualizer_view = nil
    if saved and item and saved.item_id == item.id and engine.source then
      local duration = engine.source.duration or 0
      local start_at = math.max(0, tonumber(saved.view_start) or 0)
      local end_at = math.min(duration, tonumber(saved.view_end) or duration)
      if end_at > start_at + 0.001 then
        state.visualizer_view_start = start_at
        state.visualizer_view_end = end_at
      end
      state.visualizer_vertical_zoom = math.max(0.25, math.min(6, tonumber(state.saved_vertical_zoom) or 1))
      state.visualizer_selection_start = tonumber(saved.selection_start)
      state.visualizer_selection_end = tonumber(saved.selection_end)
      state.visualizer_cursor_time = tonumber(saved.cursor_time)
    end
    if not ok and err then state.visualizer_notice = err end
    -- Audio playback must never depend on spectrogram or waveform success.
    -- PCM preview opens its own source; cached/failed visualizations are irrelevant.
    local audio_path=item and item.path or nil
    local audio_duration=engine.source and engine.source.duration or
      (item and item.technical and tonumber(item.technical.duration_seconds)) or 0
    if audio_path and audio_duration<=0 and type(r.PCM_Source_CreateFromFile)=='function' then
      local ok_source,src=pcall(r.PCM_Source_CreateFromFile,audio_path)
      if ok_source and src then
        if type(r.GetMediaSourceLength)=='function' then
          local ok_len,duration=pcall(r.GetMediaSourceLength,src)
          if ok_len and type(duration)=='number' then audio_duration=duration end
        end
        if type(r.PCM_Source_Destroy)=='function' then pcall(r.PCM_Source_Destroy,src) end
      end
    end
    -- The first-paint stage has already started the SWS audio preview.
    -- Never stop/restart it just because the waveform source reports a
    -- slightly different duration; preserve that playing preview and update
    -- its duration only on a later selection or when playback is stopped.
    local already_prepared=staged_selection and preview.path==audio_path
    if not already_prepared then
      local prepare_token=SelectionProfiler.begin_scope('audio.set_item')
      preview:set_item(audio_path,audio_duration)
      SelectionProfiler.end_scope(prepare_token)
      state.audio_preview_notice = nil
    end
    if not already_prepared then
      if preview.path and state.favorite_request_play and
          state.favorite_request_play:gsub('/','\\'):lower()==tostring(engine.path or ''):gsub('/','\\'):lower() then
        state.favorite_request_play=nil
        play_selected(state,preview)
      elseif preview.path and preview.auto_play and
          (staged_selection and staged_autoplay~=false or
           not staged_selection and not state.suppress_initial_autoplay) then
        play_selected(state, preview)
      end
    end
    -- A restored selection displays its waveform without automatically playing;
    -- subsequent selection changes honor the saved Auto-Play preference.
    state.suppress_initial_autoplay = false
  end

  if not item_changed and state.favorite_request_play and preview.path and
      state.favorite_request_play:gsub('/','\\'):lower()==tostring(engine.path or ''):gsub('/','\\'):lower() then
    state.favorite_request_play=nil
    play_selected(state,preview)
  elseif restart_current and preview.auto_play and preview.path==item.path then
    -- No waveform/FFT reload: restart only the SWS audio preview.
    play_selected(state,preview,true)
  end
  apply_source_reveal(state,item,preview,'final')
  local browse_now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  local browse_fast=(state.layout_profiles and state.layout_profiles.spectrogram_cache or {}).fast_browse~=false
  local waveform_ready=not browse_fast or not state.visualizer_wave_ready_at
    or browse_now>=state.visualizer_wave_ready_at
  -- A missing cache is built only when opted in and Region is enabled;
  -- PCM_Source_BuildPeaks progresses through existing cooperative engine ticks.
  RegionPeaks.maybe_begin(state,engine,waveform_ready,r)
  RegionPeaks.restart_scanner_when_ready(state,engine,r)
  local scan_ready=waveform_ready and skip_peaks_ready(engine)
  if scan_ready and state.variation_scanner and not state.variation_scanner.complete then
    -- The scanner always begins at sample zero AFTER a usable full-waveform
    -- peak response. Do not consume placeholder zeros while the cache loads.
    state.variation_scan_started_when_ready=true
    local scan_token=SelectionProfiler.begin_scope('waveform.peak_step')
    local scan_ok,finished=pcall(Variations.step_for_frame,state.variation_scanner)
    SelectionProfiler.end_scope(scan_token)
    if not scan_ok then
      state.variation_scanner.error='Peak scan failed'
      state.variation_scanner.complete=true
    end
    if finished then
      local found=state.variation_scanner.regions
      state.variation_regions=Variations.is_variation_file(found) and found or {}
    end
  end
  -- A positive first_sound is NOT proof of an initially silent file: peak
  -- data can be stale or coarse. Cross-check its whole prefix against the
  -- independently rendered waveform; favor a missed skip over cut audio.
  local first=scan_ready and state.variation_scan_started_when_ready
    and state.variation_scanner and not state.variation_scanner.error
    and state.variation_scanner.first_sound or nil
  if first and Variations.confirm_leading_silence(engine.waveform,first) then
    state.variation_leading_start=math.max(0,first-0.012)
  else
    state.variation_leading_start=nil
  end
  preview:tick()
  if state.variation_auto_skip_pending and state.variation_leading_start
    and preview.playing and not preview.reverse
    and (state.layout_profiles or {}).auto_skip_leading_silence==true then
    local at=state.variation_leading_start
    if preview.position<at-0.05 then preview:seek(at) end
    state.variation_auto_skip_pending=false
  end
  if preview.playing and not state.visualizer_dragging then
    state.visualizer_cursor_time = to_display_time(preview,preview.position)
  end

  if compact then return draw_controls(ctx,state,preview,true) end
  if engine.metadata then
    draw_preview_details(ctx,state,string.format(
      "%s  |  %.1f sec  |  %d Hz  |  %d ch",
      tostring(engine.metadata.filename), engine.metadata.duration,
      engine.metadata.sample_rate, engine.metadata.channels))
  end

  draw_controls(ctx, state, preview)
  preview_canvas_gap(ctx)

  if not engine.source then
    local w,h=r.ImGui_GetContentRegionAvail(ctx)
    local canvas_h=math.max(70,h-footer_reserve(ctx))
    local canvas_w=math.max(120,w)
    if not state._force_hide_artwork and state.layout_profiles and state.layout_profiles.artwork and state.layout_profiles.artwork.waveform == true then
      local size=math.min(canvas_h,math.max(48,w*0.27))
      Artwork.draw(ctx,state,nil,'waveform',size,canvas_h)
      r.ImGui_SameLine(ctx,0,10)
      canvas_w=math.max(120,w-size-10)
    end
    local canvas={x=0,y=0,width=canvas_w,height=canvas_h}
    canvas.x,canvas.y=r.ImGui_GetCursorScreenPos(ctx)
    r.ImGui_InvisibleButton(ctx,'##jkk_empty_visualizer_canvas',canvas.width,canvas.height)
    VisualizerRenderer.draw(ctx,canvas,nil,nil,{mode='waveform',view_start=0,view_end=1,vertical_zoom=1,background=palette.canvas,grid_color=palette.grid})
    M.draw_info(ctx,state,nil,nil,canvas.width)
    return
  end

  local view_start = state.visualizer_view_start or 0
  local view_end = state.visualizer_view_end or engine.source.duration
  if view_end <= view_start then view_start, view_end = 0, engine.source.duration end

  -- Fast browse: show waveform/playback immediately. When arrow-keying
  -- through dozens of sounds per second, do not start disk/cache reads and
  -- GPU texture uploads for a file that is about to be replaced.
  local cache_cfg=state.layout_profiles and state.layout_profiles.spectrogram_cache or {}
  local fast_browse=cache_cfg.fast_browse~=false
  local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  local spec_ready=M.should_prepare_spectrogram(state.visualizer_mode,
    state.visualizer_spec_ready_at,now,fast_browse)
  if state.visualizer_mode ~= engine.mode and spec_ready then
    engine:set_mode(state.visualizer_mode,view_start,view_end)
  end
  if state.visualizer_mode~='waveform' and spec_ready then
    local spec_token=SelectionProfiler.begin_scope('waveform.spectrogram_prepare')
    local ok,err=engine:ensure_spectrogram(view_start,view_end)
    SelectionProfiler.end_scope(spec_token)
    if not ok and err then state.visualizer_notice=err end
  end
  if spec_ready or state.visualizer_mode=='waveform' then
    local tick_token=SelectionProfiler.begin_scope('waveform.engine_tick')
    engine:tick()
    SelectionProfiler.end_scope(tick_token)
  end

  if state.visualizer_waveform_dirty or not engine.waveform then
    engine.waveform_key = nil
    state.visualizer_waveform_dirty = false
  end
  -- Do not permanently abandon Auto Skip / Region for an early zero-peak
  -- response; this bounded retry runs between regular visualizer frames.
  local retry_now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  retry_failed_variation_scan(state,engine,r,waveform_ready,retry_now)

  local available_w, available_h = r.ImGui_GetContentRegionAvail(ctx)
  local artwork_visible = not state._force_hide_artwork and state.layout_profiles and state.layout_profiles.artwork
    and state.layout_profiles.artwork.waveform == true
  local canvas_h = math.max(70, available_h - footer_reserve(ctx))
  local artwork_space = artwork_visible and (math.min(canvas_h,math.max(48,available_w*0.27)) + 10) or 0
  if artwork_space > 0 then
    Artwork.draw(ctx,state,item,'waveform',artwork_space-10,canvas_h)
    r.ImGui_SameLine(ctx,0,10)
  end
  local canvas_w = math.max(120,available_w-artwork_space)
  local canvas_x, canvas_y = r.ImGui_GetCursorScreenPos(ctx)
  local canvas = { x = canvas_x, y = canvas_y, width = canvas_w, height = canvas_h }

  -- Waveform peaks are expensive to fetch when PageDown/arrow input replaces
  -- the current file in <85ms. Skip only that transient visual request.
  if waveform_ready then
    local wave_token=SelectionProfiler.begin_scope('waveform.peaks_fetch')
    engine:ensure_waveform(view_start,view_end,canvas_w,
      (state.layout_profiles or {}).auto_build_visualizer_peaks~=false)
    SelectionProfiler.end_scope(wave_token)
  end

  -- InvisibleButton reserves the canvas area and provides mouse hit-testing.
  r.ImGui_InvisibleButton(ctx, "##jkk_visualizer_canvas", canvas_w, canvas_h)
  update_canvas_interaction(ctx, state, engine, preview, canvas)

  -- Request higher peak resolution after the viewport changes due to mouse zoom.
  local view_key = string.format("%.4f|%.4f", state.visualizer_view_start or 0, state.visualizer_view_end or engine.source.duration)
  if state.visualizer_last_view_key ~= view_key then
    state.visualizer_last_view_key = view_key
    engine.waveform_key = nil
    if state.visualizer_mode ~= "waveform" and spec_ready then
      engine:ensure_spectrogram(state.visualizer_view_start,state.visualizer_view_end)
    end
  end

  local channel_enabled = state.visualizer_channel_enabled or {}
  local wave_color = PeakColors.accent(state, 0x69C9E7FF)
  local label_color = theme_color(state, "text_main", 0xEDEDEDFF)
  local render_token=SelectionProfiler.begin_scope('waveform.canvas_render')
  VisualizerRenderer.draw(ctx, canvas, engine.waveform,
    spec_ready and engine.spectrogram or nil, {
    mode = state.visualizer_mode or "hybrid",
    view_start = state.visualizer_view_start or 0,
    view_end = state.visualizer_view_end or engine.source.duration,
    cursor_time = state.visualizer_cursor_time,
    onset_time = (not preview.reverse and (state.layout_profiles or {}).auto_skip_leading_silence)
      and state.variation_leading_start or nil,
    selection_start = state.visualizer_selection_start,
    selection_end = state.visualizer_selection_end,
    variations = (state.layout_profiles or {}).variation_visible~=false and state.variation_regions or {},
    variation_selected = state.variation_selected,
    source_duration=engine.source.duration,
    channel_enabled = channel_enabled,
    vertical_zoom = state.visualizer_vertical_zoom or 1,
    mirrored = preview.reverse == true,
    wave_color = wave_color,
    wave_color_fn = PeakColors.ramp(state, 240),
    text_color = label_color,
    background=palette.canvas,
    grid_color=palette.grid,
  })

  -- Thin I-beam guide follows the cursor inside the waveform body and is
  -- erased on the same frame the cursor leaves or enters a drag handle.
  if state.visualizer_hover_x and type(r.ImGui_GetWindowDrawList)=='function' and
      type(r.ImGui_DrawList_AddLine)=='function' then
    local x=state.visualizer_hover_x
    local top=canvas.y+REGION_BAR_H
    local bottom=canvas.y+canvas.height-SELECTION_BAR_H
    if bottom>top then
      r.ImGui_DrawList_AddLine(r.ImGui_GetWindowDrawList(ctx),x,top,x,bottom,
        Palette.mix(palette.text,palette.canvas,0.25,0xAF),1)
    end
  end

  -- Context menu attaches to the visualizer canvas: selection & transforms
  -- are copied as editable REAPER take/item properties, not rendered audio.
  if r.ImGui_BeginPopupContextItem and r.ImGui_BeginPopupContextItem(ctx,'##waveform_to_reaper') then
    if r.ImGui_Selectable(ctx,':: Open Containing Folder in Explorer / Finder') then
      local ok,err=OpenParentFolder.open(engine.path,r)
      if not ok then state.notice=err end
    end
    r.ImGui_Separator(ctx)
    local entry=DawTransfer.visual_entry(engine.path,engine.source.duration,preview,
      state.visualizer_selection_start,state.visualizer_selection_end)
    if r.ImGui_Selectable(ctx,':: Insert Preview on Selected Track') then
      local _,message=DawTransfer.insert_many({entry},'selected_track')
      state.notice=message
    end
    if r.ImGui_Selectable(ctx,':: Insert Preview on New Track') then
      local _,message=DawTransfer.insert_many({entry},'new_track')
      state.notice=message
    end
    if (state.layout_profiles or {}).variation_visible~=false and
        state.variation_regions and #state.variation_regions>0 then
      r.ImGui_Separator(ctx)
      local function entries()
        local result={}
        for _,region in ipairs(state.variation_regions) do
          result[#result+1]=DawTransfer.visual_entry(engine.path,engine.source.duration,preview,
            preview.reverse and (preview.duration-region.finish) or region.start,
            preview.reverse and (preview.duration-region.start) or region.finish)
        end
        return result
      end
      if r.ImGui_Selectable(ctx,':: Insert All Variations on Selected Track') then
        local _,message=DawTransfer.insert_many(entries(),'selected_track')
        state.notice=message
      end
      if r.ImGui_Selectable(ctx,':: Insert All Variations on New Track') then
        local _,message=DawTransfer.insert_many(entries(),'new_track')
        state.notice=message
      end
    end
    r.ImGui_EndPopup(ctx)
  end
  M.draw_info(ctx,state,engine.source,preview,canvas_w)

end

-- Call inside the main window when it is focused and text widgets aren't active.
-- Invoked by the shared shortcut dispatcher. The focused widget must not
-- change which browser transport receives Play/Pause.
function M.toggle_preview(state)
  local preview=ensure_preview(state)
  if state.midi_active_path and not preview.playback_path then
    state._midi_play_when_ready=not state._midi_play_when_ready
    return true
  end
  if preview.playing then
    preview:tick()
    state.visualizer_cursor_time=to_display_time(preview,preview.position)
    preview:stop()
    state.preview_paused=true
  else
    local cursor=state.preview_paused and to_source_time(preview,state.visualizer_cursor_time)
      or ((not preview.reverse and (state.layout_profiles or {}).auto_skip_leading_silence) and state.variation_leading_start or nil)
    local a,b=source_range(preview,state.visualizer_selection_start,state.visualizer_selection_end)
    local ok,err=preview:play(cursor,a,b)
    if ok then
      Favorites.mark_heard(state,preview.path)
      if state.model then state.last_played_item_id=state.model.selected_item_id end
      state.visualizer_cursor_time=to_display_time(preview,preview.position)
      state.preview_paused=false
      state.audio_preview_notice=nil
    else state.audio_preview_notice=err end
  end
  return true
end
function M.seek_relative(state,seconds)
  local preview=ensure_preview(state)
  if not preview or not preview.path or (preview.duration or 0)<=0 then return false end
  if preview.playing then preview:tick() end
  local old=preview.playing and preview.position or
    to_source_time(preview,state.visualizer_cursor_time or preview.position or 0)
  local target=clamp((old or 0)+(tonumber(seconds) or 0),0,preview.duration)
  local navigating=(state.layout_profiles or {}).variation_visible~=false
    and state.variation_regions and #state.variation_regions>=2
  if navigating then
    local at,index=Variations.navigate(state.variation_regions,old,seconds>=0 and
      (preview.reverse and -1 or 1) or (preview.reverse and 1 or -1))
    if at then
      target=preview.reverse and state.variation_regions[index].finish or at
      state.variation_selected=index
    end
  end
  state.variation_auto_skip_pending=false -- user navigation overrides auto-skip
  local ok,err
  if navigating and not preview.playing then
    ok,err=preview:play(target)
    if ok then Favorites.mark_heard(state,preview.path) end
  else ok,err=preview:seek(target) end
  if not ok then state.audio_preview_notice=err;return false end
  state.visualizer_cursor_time=to_display_time(preview,target)
  state.preview_paused=not preview.playing
  return true
end

function M.handle_shortcuts(ctx,state)
  -- Compatibility wrapper for existing diagnostics; new configurable keyboard
  -- bindings are resolved in ui.shortcuts and call toggle_preview directly.
  local r=reaper
  if not (r.ImGui_IsKeyPressed and r.ImGui_Key_Space) then return false end
  if r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Space(),false) then
    local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
    if type(r.ImGui_Mod_Shift)=='function' and (mods & r.ImGui_Mod_Shift())~=0 then return false end
    return M.toggle_preview(state)
  end
  return false
end

function M.close(state,skip_native_detach)
  if state and state.audio_preview then
    -- Resident Hide destroys the native preview object. Keep *preferences*
    -- separately so reopening does not reset Auto-Play/Loop/Reverse etc.
    -- Do not preserve the live playback handle or resume audible playback.
    local saved={}
    for _,key in ipairs({'loop','auto_play','reverse','mono','pitch','playrate','gain_db'}) do
      local value=state.audio_preview[key]
      if key=='mono' and state.midi_active_path then value=state._before_midi_mono==true end
      if key=='reverse' and state.midi_active_path then value=state._before_midi_reverse==true end
      if type(value)=='boolean' or type(value)=='number' then saved[key]=value end
    end
    state.saved_preview_options=saved
    pcall(state.audio_preview.close, state.audio_preview)
    state.audio_preview = nil
  end
  if state and state.midi_browser_renderer then
    pcall(state.midi_browser_renderer.close,state.midi_browser_renderer)
    state.midi_browser_renderer=nil;state.midi_active_path=nil
  end
  if skip_native_detach then
    VisualizerRenderer.clear_texture(true,true)
  else
    VisualizerRenderer.clear_texture(true)
  end
  if state and state.visualizer then
    pcall(state.visualizer.close, state.visualizer)
    state.visualizer = nil
  end
end

M.update_canvas_interaction = update_canvas_interaction
M.draw_controls=draw_controls -- deterministic GUI-layout regression testing
return M
