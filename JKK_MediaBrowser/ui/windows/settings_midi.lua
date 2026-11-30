-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- Settings > MIDI Preview. Source selection only, no editable MIDI instrument.
local Midi=require('audio.midi_renderer')
local M={}
function M.draw(ctx,state)
 local r=reaper
 local cfg=state.layout_profiles
 cfg.midi_preview=cfg.midi_preview or {source='piano',custom_wav=''}
 local mp=cfg.midi_preview
 local accent=0x82BFE8FF
 if state.theme and type(state.theme.GetColor)=='function' then
  local ok,c=pcall(state.theme.GetColor,'accent')
  if ok and type(c)=='number' then accent=c end
 end
 r.ImGui_TextColored(ctx,accent,'MIDI PREVIEW')
 r.ImGui_Separator(ctx)
 r.ImGui_Text(ctx,'Instrument WAV source')
 local display='Custom WAV'
 for _,v in ipairs(Midi.presets()) do if mp.source==v.id then display=v.name;break end end
 if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,320) end
 if r.ImGui_BeginCombo(ctx,'##midi_source',display) then
  for _,v in ipairs(Midi.presets()) do
   if r.ImGui_Selectable(ctx,v.name..'##source_'..v.id,mp.source==v.id) then
    mp.source=v.id;state.save_layout_profiles()
   end
  end
  if r.ImGui_Selectable(ctx,'Custom WAV##source_custom',mp.source=='custom') then
   mp.source='custom';state.save_layout_profiles()
  end
  r.ImGui_EndCombo(ctx)
 end
 if mp.source=='custom' then
  if r.ImGui_Button(ctx,'Browse WAV...##midi_custom_browse',160,0) then
   if type(r.GetUserFileNameForRead)=='function' then
    local ok,path=r.GetUserFileNameForRead(mp.custom_wav or '','Choose C4 WAV one-shot','.wav')
    if ok and type(path)=='string' and path~='' then
     mp.custom_wav=path;state.save_layout_profiles()
    end
   end
  end
  r.ImGui_TextWrapped(ctx,(mp.custom_wav and mp.custom_wav~='') and mp.custom_wav or 'No custom WAV selected.')
 else
  r.ImGui_TextDisabled(ctx,T('Bundled preset; no file browsing required.'))
 end
 r.ImGui_Separator(ctx)
 r.ImGui_TextWrapped(ctx,T('Stereo output is always enabled. MIDI file tempo and time signature are ignored; JKK follows the current REAPER edit-cursor BPM and project meter.'))
 r.ImGui_TextWrapped(ctx,T('User WAV: root note C4 (MIDI 60). Supported source: PCM 16/24-bit or 32-bit float RIFF WAV, mono/stereo, up to 32 MB. Preview is limited to 60 seconds.'))
 r.ImGui_TextDisabled(ctx,T('Prototype: MIDI SMF 0/1 (PPQ). No sustain pedal, CC, or program changes.'))
end
return M
