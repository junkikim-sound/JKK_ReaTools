-- @noindex
-- JKK Media Browser: opt-in selection latency diagnostics.
-- This measures synchronous Lua/ReaImGui call durations, not audio output
-- latency, GPU presentation time, or the REAPER main thread outside this UI.
-- Disabled by default and never writes a file until Save Report is pressed.
local M={}
local enabled=false
local active=nil
local records={}
local frame_index=0
local frame_started=nil
local WINDOW_FRAMES=7   -- selection frame + seven following UI frames
local MAX_RECORDS=80
local last_notice=nil

local function now()
  local r=reaper
  if r and type(r.time_precise)=='function' then return r.time_precise() end
  return os.clock()
end
local function ms(seconds)
  return (tonumber(seconds) or 0)*1000
end
local function finished()
  if not active then return end
  if #records>=MAX_RECORDS then table.remove(records,1) end
  records[#records+1]=active
  active=nil
end
function M.enabled() return enabled end
function M.set_enabled(value)
  value=value==true
  if enabled and not value then finished() end
  enabled=value
  frame_started=nil
  return enabled
end
function M.clear()
  active=nil
  records={}
  frame_started=nil
  last_notice=nil
end
function M.begin_frame()
  if not enabled then return end
  frame_index=frame_index+1
  frame_started=now()
end
function M.end_frame()
  if not enabled then return end
  local t=now()
  if active and frame_started then
    local offset=frame_index-active.start_frame
    if offset>=0 then
      local frame=active.frames[#active.frames]
      if not frame or frame.offset~=offset then
        frame={offset=offset,ui_ms=0,stages={}}
        active.frames[#active.frames+1]=frame
      end
      frame.ui_ms=ms(t-frame_started)
      if offset==0 then active.timeline.first_ui_finished=ms(t-active.start_time) end
    end
    if offset>=WINDOW_FRAMES then finished() end
  end
  frame_started=nil
end
function M.begin_selection(item)
  if not enabled then return nil end
  finished()
  local filename=item and (item.filename or (type(item.path)=='string' and item.path:match('[^/\\]+$'))) or '<none>'
  -- Keyboard shortcuts run AFTER draw_layout. Their first visible frame is
  -- the next draw; mouse clicks run inside draw_layout on this frame.
  local first_visible_frame=frame_started and frame_index or (frame_index+1)
  active={filename=tostring(filename or '<unknown>'),start_frame=first_visible_frame,
    start_time=now(),frames={},stages={},timeline={},selected='single'}
  return now()
end
function M.set_selection_kind(kind)
  if enabled and active then active.selected=kind or 'single' end
end
function M.begin_scope(name)
  if not enabled then return nil end
  local started=now()
  if active then
    local event_key=({['audio.play_request']='audio_requested',
      ['waveform.open_source']='waveform_requested',
      ['waveform.peaks_fetch']='peaks_requested',
      ['waveform.canvas_render']='canvas_requested'})[name]
    if event_key and not active.timeline[event_key] then
      active.timeline[event_key]=ms(started-active.start_time)
    end
  end
  return {name=name,time=started,event=active}
end
function M.end_scope(token)
  if not token or not enabled or not active then return end
  -- A selection occurs *inside* the Results draw callback. In that frame
  -- its outer scope began before the selection event was created.
  if token.event~=active and not (token.event==nil and active.start_frame==frame_index) then return end
  local duration=ms(now()-token.time)
  local bucket=active.stages
  bucket[token.name]=(bucket[token.name] or 0)+duration
  local offset=frame_index-active.start_frame
  if offset>=0 then
    local frame=active.frames[#active.frames]
    if not frame or frame.offset~=offset then
      frame={offset=offset,ui_ms=0,stages={}}
      active.frames[#active.frames+1]=frame
    end
    frame.stages[token.name]=(frame.stages[token.name] or 0)+duration
  end
end
function M.count() return #records+(active and 1 or 0) end
local function all_records()
  local result={}
  for i=1,#records do result[#result+1]=records[i] end
  if active then result[#result+1]=active end
  return result
end
local function number(value) return string.format('%.2f',tonumber(value) or 0) end
local STAGES={
  {'selection.handler','Select handler'},
  {'selection.model','Model selection'},
  {'ui.center','Results UI'},
  {'ui.right','Inspector UI'},
  {'ui.bottom','Visualizer UI'},
  {'ui.left','Folder tree UI'},
  {'ui.panels.topbar','Topbar UI'},
  {'audio.set_item','Audio source setup'},
  {'audio.play_request','Audio play request'},
  {'waveform.open_source','Waveform source open'},
  {'waveform.scanner_init','Region scanner setup'},
  {'waveform.leading_probe','Leading-silence probe'},
  {'waveform.peak_step','Peak-scan step'},
  {'waveform.peaks_fetch','Waveform peaks fetch'},
  {'waveform.engine_tick','Visualizer engine tick'},
  {'waveform.spectrogram_prepare','Spectrogram prepare'},
  {'waveform.canvas_render','Waveform canvas render'},
  {'artwork.cache_hit','Artwork cache hit'},
  {'artwork.bytes_lookup','Artwork image lookup'},
  {'artwork.texture_create','Artwork texture create'},
}
function M.report()
  local samples=all_records()
  local lines={
    'JKK MEDIA BROWSER / SELECTION PROFILER',
    'Created: '..os.date('%Y-%m-%d %H:%M:%S'),
    'Status: '..(enabled and 'ON' or 'OFF'),
    'Selection events: '..#samples,
    'Clock: reaper.time_precise() (os.clock fallback)',
    'Units: milliseconds (ms). Window: first selection UI frame + '..WINDOW_FRAMES..' following frames.',
    'IMPORTANT: Measures synchronous Lua/UI execution only. Not actual screen-presentation or audible-onset latency.',
    'For a clean sample: enable, select 20-50 files with normal clicks/arrows, save, then disable.',
    '',
  }
  if #samples==0 then
    lines[#lines+1]='No measurements yet.'
    return table.concat(lines,'\n')
  end
  local function percentile(values,p)
    if #values==0 then return nil end
    table.sort(values)
    return values[math.max(1,math.min(#values,math.ceil(#values*p)))]
  end
  lines[#lines+1]='SUMMARY (mean / p95 / max; sample counts can vary by phase)'
  local ordered={{key='frame0',label='First selection UI frame'},{key='frame1',label='Next-frame UI total'},
    {key='frame2',label='Second-next UI total'}}
  for _,timepoint in ipairs({
    {'first_ui_finished','UI draw completed after selection'},
    {'audio_requested','Audio call started after selection'},
    {'waveform_requested','Wave source started after selection'},
    {'peaks_requested','Wave peaks started after selection'},
  }) do ordered[#ordered+1]={key='timeline.'..timepoint[1],label=timepoint[2]} end
  for _,stage in ipairs(STAGES) do ordered[#ordered+1]={key=stage[1],label=stage[2]} end
  for _,entry in ipairs(ordered) do
    local values={}
    local sum=0
    for _,sample in ipairs(samples) do
      local timeline_key=entry.key:match('^timeline%.(.+)$')
      local value=timeline_key and sample.timeline[timeline_key] or sample.stages[entry.key]
      if entry.key:match('^frame%d$') then
        local offset=tonumber(entry.key:sub(6))
        for _,frame in ipairs(sample.frames) do
          if frame.offset==offset then value=frame.ui_ms;break end
        end
      end
      if value~=nil then values[#values+1]=value;sum=sum+value end
    end
    if #values>0 then
      local p95=percentile(values,.95)
      lines[#lines+1]=string.format('%-26s n=%-3d mean=%7s p95=%7s max=%7s',
        entry.label,#values,number(sum/#values),number(p95),number(values[#values]))
    end
  end
  lines[#lines+1]=''
  lines[#lines+1]='EVENTS (newest last, up to 40)'
  for i=math.max(1,#samples-39),#samples do
    local sample=samples[i]
    lines[#lines+1]=string.format('#%d [%s] %s',i,sample.selected or 'single',sample.filename)
    local frame_parts={}
    for _,frame in ipairs(sample.frames) do
      if frame.offset<4 then
        frame_parts[#frame_parts+1]=string.format('f%d=%sms',frame.offset,number(frame.ui_ms))
      end
    end
    lines[#lines+1]='  UI frames: '..(#frame_parts>0 and table.concat(frame_parts,'  ') or '(awaiting next frame)')
    local timeline=sample.timeline or {}
    local checkpoints={}
    for _,name in ipairs({'first_ui_finished','audio_requested','waveform_requested','peaks_requested','canvas_requested'}) do
      if timeline[name] then checkpoints[#checkpoints+1]=name..'='..number(timeline[name])..'ms' end
    end
    lines[#lines+1]='  after select: '..(#checkpoints>0 and table.concat(checkpoints,'  ') or '-')
    local stage_parts={}
    for _,stage in ipairs(STAGES) do
      if sample.stages[stage[1]] then
        stage_parts[#stage_parts+1]=stage[2]..'='..number(sample.stages[stage[1]])
      end
    end
    lines[#lines+1]='  stages(ms): '..(#stage_parts>0 and table.concat(stage_parts,'  ') or '-')
  end
  return table.concat(lines,'\n')..'\n'
end
function M.save_report()
  local path,why=require('storage.generated_reports').output_path('JKK_MediaBrowser_Selection_Profile_')
  if not path then return false,why end
  local file,err=io.open(path,'wb')
  if not file then return false,err or 'Cannot write report.' end
  local ok,why=file:write(M.report())
  file:close()
  if not ok then return false,why or 'Failed to write report.' end
  return true,path
end
function M.draw_settings(ctx)
  local r=reaper
  r.ImGui_Text(ctx,'SELECTION PROFILER')
  r.ImGui_TextWrapped(ctx,'Measures selection and rendering work in the UI thread. Disabled by default; results are stored in memory until you explicitly export a report.')
  local changed,on=r.ImGui_Checkbox(ctx,'Enable selection profiling (this session only)',enabled)
  if changed then M.set_enabled(on) end
  r.ImGui_Text(ctx,'Recorded selections: '..M.count()..' / '..MAX_RECORDS)
  if r.ImGui_Button(ctx,'Clear samples##selection_profiler_clear',132,0) then
    M.clear();last_notice='Samples cleared.'
  end
  r.ImGui_SameLine(ctx,0,10)
  if r.ImGui_Button(ctx,'Copy report##selection_profiler_copy',132,0) then
    if type(r.ImGui_SetClipboardText)=='function' then
      local ok=pcall(r.ImGui_SetClipboardText,ctx,M.report())
      last_notice=ok and 'Report copied to clipboard.' or 'Clipboard unavailable; use Save report.'
    else last_notice='Clipboard unavailable; use Save report.' end
  end
  r.ImGui_SameLine(ctx,0,10)
  if r.ImGui_Button(ctx,'Save report (.txt)##selection_profiler_save',165,0) then
    local ok,result=M.save_report()
    last_notice=ok and ('Saved: '..result) or ('Save failed: '..tostring(result))
  end
  if last_notice then r.ImGui_TextWrapped(ctx,last_notice) end
  r.ImGui_Separator(ctx)
  r.ImGui_TextWrapped(ctx,'Test: enable -> close Settings -> select 20-50 files (mouse and arrow keys) -> open Settings > Performance -> Save report. Send the generated TXT file for bottleneck analysis. Disable the profiler after testing.')
  r.ImGui_TextWrapped(ctx,'Timing is CPU-side API duration; the report cannot measure when a pixel is displayed or when a speaker emits sound. Audio timing is the request call only.')
end
return M
