-- @description JKK Profiler
-- @version 1.0.0
-- @provides
--   [nomain] process_sampler.ps1
--   [nomain] profiler_metrics.lua
-- @author Junki Kim

local r=reaper
local dir=(debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
local shared=dir..'../JKK_Shared/Modules/'
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, shared .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "profiler", debug.getinfo(1, "S").source:sub(2))
    shared_ok = ok and ready
else
    shared_ok = false
end
if not shared_ok then
    local ko = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    local message = ko and "ReaPack에서 JKK Shared를 설치, 업데이트 또는 재설치한 뒤 다시 실행하세요."
        or "Install, update, or reinstall JKK Shared in ReaPack, then run this action again."
    if reaper.ReaPack_BrowsePackages then
        local question = ko and "\n\nReaPack에서 JKK Shared를 검색할까요?" or "\n\nSearch for JKK Shared in ReaPack?"
        if reaper.ShowMessageBox(message .. question, "JKK Shared", 4) == 6 then
            reaper.ReaPack_BrowsePackages("JKK Shared")
        end
    else
        local guide = ko and "\n\nhttps://reapack.com/에서 ReaPack을 설치하고 Extensions → ReaPack → Import repositories에 아래 주소를 등록하세요."
            or "\n\nInstall ReaPack from https://reapack.com/ and add the URL below in Extensions → ReaPack → Import repositories."
        reaper.ShowMessageBox(message .. guide .. "\nhttps://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml", "JKK Shared", 0)
    end
    return
end
if not shared_deps.require_reaimgui() then return end
local Theme=dofile(shared..'JKK_Theme_Core.lua')
local Chrome=dofile(shared..'JKK_WindowChrome.lua')
local Metrics=dofile(dir..'profiler_metrics.lua')
local sampler=Metrics.new_sampler(r,dir)
local ctx=r.ImGui_CreateContext('JKK Profiler')
if r.set_action_options then r.set_action_options(1|4) end
r.atexit(function()
 if sampler.close then sampler:close() end
 if r.set_action_options then r.set_action_options(8) end
end)

local state={scripts={},last_live=-math.huge,gap=0,display_gap=nil}
local runtime_scripts={
 {'JKK_Visualizer','JKK Visualizer','JKK_Visualizer.lua'},
 {'JKK_MediaBrowser','JKK Media Browser','JKK_MediaBrowser_Core.lua'},
 {'JKK_Capture','JKK Capture','JKK_Capture.lua'},
 {'JKK_ReaTools','JKK ReaTools','JKK_ReaTools.lua'},
}
local script_actions=Metrics.find_script_actions(r,runtime_scripts)
local function device_value(key)
 if not r.GetAudioDeviceInfo then return nil end
 local ok,value=r.GetAudioDeviceInfo(key)
 value=ok and tonumber(value)
 return value and value>0 and value or nil
end
local function audio_device()
 return {rate=device_value('SRATE'),buffer=device_value('BSIZE')}
end
local function age_ms(stamp,now)
 if type(stamp)~='number' or stamp==0 or type(now)~='number' then return nil end
 return (now-stamp)&0xffffffff
end
local function refresh_scripts(now)
 local scripts={}
 for _,script in ipairs(runtime_scripts) do
  local key,name=script[1],script[2]
  local sample=Metrics.read_runtime(r.GetExtState('JKK_ProfilerRuntime',key),now)
  if sample or Metrics.script_is_on(r,script_actions[key]) then
   scripts[#scripts+1]={name=name,sample=sample}
  end
 end
 table.sort(scripts,function(a,b)
  local x,y=a.sample and a.sample.busy or -1,b.sample and b.sample.busy or -1
  if x~=y then return x>y end
  return a.name<b.name
 end)
 state.scripts=scripts
end
local function update_live(now)
 local gap=state.previous and (now-state.previous)*1000 or 0
 state.previous=now
 state.gap=math.max(state.gap,gap)
 if sampler.poll then sampler:poll() end
 if r.GetUnderrunTime then
  local audio,media,stamp=r.GetUnderrunTime()
  state.audio_age,state.media_age=age_ms(audio,stamp),age_ms(media,stamp)
 end
 if now-state.last_live>=1 then
  state.last_live=now
  state.display_gap,state.gap=state.gap,0
  state.device=audio_device()
  refresh_scripts(now)
  state.tracks,state.track_status=Metrics.read_track_cpu(r)
 end
end

-- A read-only scan of actual reported plug-in delay, while the table is open.
local function collect_fx(project)
 local rows={}
 local track_api={get=r.TrackFX_GetNamedConfigParm,name=r.TrackFX_GetFXName,
  enabled=r.TrackFX_GetEnabled,offline=r.TrackFX_GetOffline}
 local take_api={get=r.TakeFX_GetNamedConfigParm,name=r.TakeFX_GetFXName,
  enabled=r.TakeFX_GetEnabled,offline=r.TakeFX_GetOffline}
 local function add(owner,api,index,kind,label,instrument)
  if not api.enabled(owner,index) or api.offline(owner,index) then
   coroutine.yield();return
  end
  local ok,value=api.get(owner,index,'pdc')
  local samples=ok and math.tointeger(tonumber(value) or -1) or nil
  if samples and samples>0 then
   local _,fx=api.name(owner,index)
   fx=fx or 'FX'
   if kind=='Track FX' and (index==instrument or fx:match('^[%w]+i:')) then kind='Instrument' end
   rows[#rows+1]={name=fx,kind=kind,location=label,samples=samples}
  end
  coroutine.yield()
 end
 local function track_fx(track,label,is_master)
  local enabled=is_master or not r.GetMediaTrackInfo_Value or r.GetMediaTrackInfo_Value(track,'B_FXEN')~=0
  local instrument=not is_master and r.TrackFX_GetInstrument and r.TrackFX_GetInstrument(track)
  if enabled then
   for i=0,r.TrackFX_GetCount(track)-1 do add(track,track_api,i,is_master and 'Master FX' or 'Track FX',label,instrument) end
  end
  for i=0,r.TrackFX_GetRecCount(track)-1 do
   add(track,track_api,0x1000000+i,is_master and 'Monitor FX' or 'Input FX',label)
  end
  if is_master then return end
  for i=0,r.CountTrackMediaItems(track)-1 do
   local item=r.GetTrackMediaItem(track,i)
   local take=r.GetActiveTake(item)
   if take then
    local count=r.TakeFX_GetCount(take)
    if count>0 then
     local name=r.GetTakeName(take)
     local position=r.GetMediaItemInfo_Value(item,'D_POSITION')
     local location=string.format('%s / %s @ %.2fs',label,(name and name~='' and name) or 'Take',position)
     for j=0,count-1 do add(take,take_api,j,'Take FX',location) end
    end
   end
   coroutine.yield()
  end
  coroutine.yield()
 end
 local master=r.GetMasterTrack(project)
 if master then track_fx(master,'Master',true) end
 for i=0,r.CountTracks(project)-1 do
  local track=r.GetTrack(project,i)
  local _,name=r.GetTrackName(track)
  track_fx(track,string.format('#%d %s',i+1,name or ''),false)
 end
 table.sort(rows,function(a,b)
  if a.samples~=b.samples then return a.samples>b.samples end
  if a.location~=b.location then return a.location<b.location end
  return a.name<b.name
 end)
 return rows
end
local function step_fx(now)
 local project=r.EnumProjects(-1,'')
 if not project then return end
 local revision=r.GetProjectStateChangeCount(project)
 if state.fx_project~=project or state.fx_revision~=revision then
  state.fx_project,state.fx_revision=project,revision
  state.fx_rows,state.fx_job,state.fx_next,state.fx_error=nil,nil,nil,nil
 end
 if not state.fx_job then
  if state.fx_next and now<state.fx_next then return end
  state.fx_job=coroutine.create(function()return collect_fx(project)end)
 end
 local started=r.time_precise()
 repeat
  local ok,result=coroutine.resume(state.fx_job)
  if not ok then
   state.fx_rows,state.fx_job,state.fx_error=nil,nil,true
   state.fx_next=now+2;return
  end
  if coroutine.status(state.fx_job)=='dead' then
   state.fx_rows,state.fx_job,state.fx_error=result,nil,nil
   state.fx_next=now+2;return
  end
 until r.time_precise()-started>=.003
end

local function tooltip(message)
 if message and r.ImGui_IsItemHovered(ctx) then r.ImGui_SetTooltip(ctx,message) end
end
local function format(value,fmt)
 return value~=nil and string.format(fmt,value) or '—'
end
local function last_event(age)
 if not r.GetUnderrunTime then return '—' end
 return age and format(age/1000,'%.1f s ago') or 'None reported'
end
local function table_header(id,headers,flags,height)
 if not r.ImGui_BeginTable(ctx,id,#headers,r.ImGui_TableFlags_RowBg()|(flags or 0),0,height or 0) then return false end
 for _,label in ipairs(headers) do r.ImGui_TableSetupColumn(ctx,label) end
 if height then r.ImGui_TableSetupScrollFreeze(ctx,0,1) end
 r.ImGui_TableHeadersRow(ctx)
 return true
end
local function table_row(...)
 r.ImGui_TableNextRow(ctx)
 for i=1,select('#',...) do
  r.ImGui_TableSetColumnIndex(ctx,i-1)
  r.ImGui_Text(ctx,(select(i,...)))
 end
end

local clipper
local function draw_rows(rows,draw_row)
 if r.ImGui_CreateListClipper then
  if not clipper then
   clipper=r.ImGui_CreateListClipper(ctx)
   r.ImGui_Attach(ctx,clipper)
  end
  r.ImGui_ListClipper_Begin(clipper,#rows)
  while r.ImGui_ListClipper_Step(clipper) do
   local first,last=r.ImGui_ListClipper_GetDisplayRange(clipper)
   for i=first+1,last do draw_row(rows[i]) end
  end
 else
  for _,row in ipairs(rows) do draw_row(row) end
 end
end

local track_status_text={
 closed='Open REAPER Performance Meter to read live track CPU.',
 empty='Right-click Performance Meter and enable Display FX and Media Item CPU use.',
 columns='Track CPU columns could not be read. View the native Performance Meter.',
 unavailable='Track CPU is available in the native Performance Meter.',
}

local function readout()
 local sample=sampler.value
 local audio=state.device or {}
 local buffer=audio.rate and audio.buffer and audio.buffer/audio.rate*1000
 r.ImGui_Text(ctx,'REAPER CPU  '..format(sample and sample.cpu,'%.2f%%'))
 tooltip(sampler.error or 'REAPER process CPU across all logical cores. Bridged FX processes are excluded.')
 r.ImGui_SameLine(ctx,0,24)
 r.ImGui_Text(ctx,'RAM  '..format(sample and sample.working_mb,'%.0f MiB'))
 tooltip('Working set: memory currently resident in physical RAM, including shared pages.')
 r.ImGui_SameLine(ctx,0,24)
 r.ImGui_Text(ctx,'Private commit  '..format(sample and sample.private_mb,'%.0f MiB'))
 tooltip('Committed private memory for the REAPER process. Some may be outside physical RAM.')
 r.ImGui_Text(ctx,'UI callback gap  '..format(state.display_gap,'max %.1f ms'))
 tooltip('Longest observed interval between Profiler callbacks in the latest sample.')
 r.ImGui_SameLine(ctx,0,24)
 r.ImGui_Text(ctx,'Audio buffer  '..format(buffer,'%.1f ms'))
 r.ImGui_Text(ctx,'Audio dropout  '..last_event(state.audio_age))
 r.ImGui_SameLine(ctx,0,24)
 r.ImGui_Text(ctx,'Media dropout  '..last_event(state.media_age))
 r.ImGui_SameLine(ctx,0,24)
 if r.ImGui_Button(ctx,'REAPER Performance Meter') then r.Main_OnCommand(40240,0) end
 tooltip('Live per-track FX and media CPU, real-time audio CPU and disk activity.')
 r.ImGui_Separator(ctx)

 r.ImGui_Text(ctx,'Live track CPU')
 tooltip('CPU as reported by REAPER Performance Meter. Media CPU includes take FX and media processing.')
 if not state.tracks then
  r.ImGui_TextDisabled(ctx,track_status_text[state.track_status] or track_status_text.closed)
 elseif table_header('track_cpu',{'Track','FX CPU','Media CPU'},r.ImGui_TableFlags_ScrollY(),155) then
  draw_rows(state.tracks,function(track)
   table_row(track.name,format(track.fx,'%.2f%%'),format(track.media,'%.2f%%'))
  end)
  r.ImGui_EndTable(ctx)
 end

 r.ImGui_Text(ctx,'Live script callbacks')
 tooltip('Measured JKK callback time includes synchronous waits and excludes asynchronous GPU work. On is the action toggle state.')
 if #state.scripts==0 then r.ImGui_TextDisabled(ctx,'No supported JKK scripts detected.')
 elseif table_header('script_runtime',{'Script','Callback (ms/s)','Avg (ms/call)','Peak (ms/call)','Calls/s'}) then
  local missing=false
  for _,script in ipairs(state.scripts) do
   local s=script.sample
   if s then
    table_row(script.name,format(s.busy,'%.1f'),format(s.fps>0 and s.busy/s.fps or nil,'%.2f'),format(s.peak,'%.2f'),format(s.fps,'%.1f'))
   else
    table_row(script.name,'On · no timing','—','—','—')
    missing=true
   end
  end
  r.ImGui_EndTable(ctx)
  if missing then r.ImGui_TextDisabled(ctx,'Reopen an unmeasured JKK script to load its callback meter.') end
 end

 state.fx_visible=r.ImGui_CollapsingHeader(ctx,'Live FX latency (PDC)')
 if state.fx_visible then
  tooltip('Plug-in delay compensation in samples or milliseconds. CPU and RAM are not exposed per plug-in or item.')
  local rows=state.fx_rows
  if state.fx_error then r.ImGui_TextDisabled(ctx,'FX latency unavailable.')
  elseif not rows then r.ImGui_TextDisabled(ctx,'Reading FX latency…')
  elseif #rows==0 then r.ImGui_TextDisabled(ctx,'No enabled FX reported extra delay.')
  elseif table_header('fx_latency',{'FX','Chain','Track / Take','Delay'},r.ImGui_TableFlags_ScrollY(),220) then
   draw_rows(rows,function(fx)
    local delay=audio.rate and string.format('%.2f ms',fx.samples/audio.rate*1000) or string.format('%d spl',fx.samples)
    table_row(fx.name,fx.kind,fx.location,delay)
   end)
   r.ImGui_EndTable(ctx)
  end
 else
  state.fx_job,state.fx_next,state.fx_rows,state.fx_error=nil,nil,nil,nil
 end
end

local function loop()
 local now=r.time_precise()
 update_live(now)
 if state.fx_visible then step_fx(now) end
 r.ImGui_SetNextWindowSize(ctx,780,480,r.ImGui_Cond_FirstUseEver())
 r.ImGui_SetNextWindowSizeConstraints(ctx,660,320,16384,16384)
 local sp,cp=Theme.ApplyTheme(ctx,1.0)
 Theme.PushFont(ctx,1.0,'base')
 local visible,open=r.ImGui_Begin(ctx,'JKK Profiler',true,Chrome.flags())
 if visible then
  if Chrome.header(ctx,'JKK Profiler','profiler') then open=false end
  if r.ImGui_IsWindowFocused(ctx,r.ImGui_FocusedFlags_RootAndChildWindows())
    and not r.ImGui_IsAnyItemActive(ctx) and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then open=false end
  readout()
  r.ImGui_End(ctx)
 end
 Theme.PopFont(ctx)
 r.ImGui_PopStyleVar(ctx,sp)
 r.ImGui_PopStyleColor(ctx,cp)
 if open then r.defer(loop) end
end

if rawget(_G,'JKK_PROFILER_TEST') then
 return {state=state,loop=loop,refresh_scripts=refresh_scripts,collect_fx=collect_fx,
  audio_device=audio_device,age_ms=age_ms}
end
r.defer(loop)
