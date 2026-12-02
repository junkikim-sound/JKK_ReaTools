-- @description JKK Profiler
-- @version 1.1.0
-- @changelog
--   Rebuilt as a universal profiler: tracks every JKK script that has a
--   persistent window or background loop (not just a fixed few), shows each
--   one's CPU % of total system capacity and % of REAPER's own CPU usage, and
--   drops the earlier avg/peak/calls/RAM columns in favor of just those two.
--   Smaller, fixed-size window with a "Total (all JKK)" summary row.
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

local state={scripts={},last_live=-math.huge}
local runtime_scripts={
 {'JKK_Visualizer','JKK Visualizer','JKK_Visualizer.lua'},
 {'JKK_VisualizerEditor','JKK Visualizer Editor','JKK_Visualizer Editor.lua'},
 {'JKK_MediaBrowser','JKK Media Browser','JKK_MediaBrowser_Core.lua'},
 {'JKK_CacheManager','JKK Cache Manager','JKK_Cache_Manager.lua'},
 {'JKK_Capture','JKK Capture','JKK_Capture.lua'},
 {'JKK_ReaTools','JKK ReaTools','JKK_ReaTools.lua'},
 {'JKK_Renderer','JKK Renderer','JKK_Renderer.lua'},
 {'JKK_FolderItems_Setup','JKK Folder Items - Setup','JKK_FolderItems_Setup.lua'},
 {'JKK_Home','JKK Home','JKK_Home.lua'},
 {'JKK_Renamer','JKK Renamer','JKK_Renamer.lua'},
 {'JKK_Search','JKK Search','JKK_Search.lua'},
 {'JKK_TrackManager','JKK Track Manager','JKK_TrackManager.lua'},
 {'JKK_Variator','JKK Variator','JKK_Variator.lua'},
 {'JKK_XYPad','JKK XY Pad','JKK_XYPad.lua'},
 {'JKK_Loopmaker','JKK Loopmaker','JKK_Loopmaker.lua'},
 {'JKK_ColorPalette','JKK Color Palette','JKK_ColorPalette.lua'},
 {'JKK_Startup','JKK Startup','JKK_Startup.lua'},
 {'JKK_Actions_SyncSnap','JKK Actions · Sync Snap','JKK_Actions_Sync Snap.lua'},
 {'JKK_Theme','JKK Theme','JKK_Theme.lua'},
}
local script_actions=Metrics.find_script_actions(r,runtime_scripts)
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
 if sampler.poll then sampler:poll() end
 if now-state.last_live>=1 then
  state.last_live=now
  refresh_scripts(now)
 end
end

local function tooltip(message)
 if message and r.ImGui_IsItemHovered(ctx) then r.ImGui_SetTooltip(ctx,message) end
end
local function format(value,fmt)
 return value~=nil and string.format(fmt,value) or '—'
end
-- Offsets the cursor so text lands centered (0.5) or right-aligned (1.0) in the
-- current table cell; left-aligned (0) is a plain ImGui_Text with no offset.
local function aligned_text(text,align)
 if align and align>0 then
  local avail=r.ImGui_GetContentRegionAvail(ctx)
  local tw=r.ImGui_CalcTextSize(ctx,text)
  if avail>tw then r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(avail-tw)*align) end
 end
 r.ImGui_Text(ctx,text)
end
local function script_row(name,cpu,share,highlight)
 r.ImGui_TableNextRow(ctx)
 if highlight then Theme.PushText(ctx,'accent') end
 r.ImGui_TableSetColumnIndex(ctx,0);aligned_text(name,0)
 r.ImGui_TableSetColumnIndex(ctx,1);aligned_text(cpu,1)
 r.ImGui_TableSetColumnIndex(ctx,2);aligned_text(share,1)
 if highlight then Theme.PopText(ctx) end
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

local function readout()
 local sample=sampler.value
 r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),8,2)
 if r.ImGui_BeginTable(ctx,'overall_usage',3,r.ImGui_TableFlags_SizingStretchSame()) then
  r.ImGui_TableNextRow(ctx)
  for i,label in ipairs({'CPU %','RAM','Private commit'}) do
   r.ImGui_TableSetColumnIndex(ctx,i-1);aligned_text(label,0.5)
  end
  r.ImGui_TableNextRow(ctx)
  for i,v in ipairs({format(sample and sample.cpu,'%.2f%%'),format(sample and sample.working_mb,'%.0f MiB'),format(sample and sample.private_mb,'%.0f MiB')}) do
   r.ImGui_TableSetColumnIndex(ctx,i-1);aligned_text(v,0.5)
  end
  r.ImGui_EndTable(ctx)
 end
 r.ImGui_PopStyleVar(ctx)
 if sampler.error then r.ImGui_TextDisabled(ctx,sampler.error) end
 r.ImGui_Separator(ctx)

 if #state.scripts==0 then r.ImGui_TextDisabled(ctx,'No supported JKK scripts detected.')
 else
  r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),8,2)
  if r.ImGui_BeginTable(ctx,'script_runtime',3,r.ImGui_TableFlags_ScrollY(),0,220) then
   r.ImGui_TableSetupColumn(ctx,'Script',r.ImGui_TableColumnFlags_WidthStretch())
   r.ImGui_TableSetupColumn(ctx,'CPU %',r.ImGui_TableColumnFlags_WidthFixed(),92)
   r.ImGui_TableSetupColumn(ctx,'% of REAPER',r.ImGui_TableColumnFlags_WidthFixed(),92)
   r.ImGui_TableSetupScrollFreeze(ctx,0,2)
   r.ImGui_PushStyleColor(ctx,r.ImGui_Col_TableHeaderBg(),0x00000000)
   r.ImGui_TableHeadersRow(ctx)
   r.ImGui_PopStyleColor(ctx)

   local cores=sample and sample.cores
   local reaper_cpu=sample and sample.cpu
   local total_system_pct,any=0,false
   for _,script in ipairs(state.scripts) do
    local s=script.sample
    if s and cores then total_system_pct=total_system_pct+s.busy/10/cores;any=true end
   end
   local total_share_pct=(any and reaper_cpu and reaper_cpu>0) and total_system_pct/reaper_cpu*100 or nil
   script_row('Total (all JKK)',format(any and total_system_pct or nil,'%.2f %%'),format(total_share_pct,'%.0f %%'),true)

   local missing=false
   draw_rows(state.scripts,function(script)
    local s=script.sample
    if s then
     local system_pct=cores and s.busy/10/cores or nil
     local share_pct=(system_pct and reaper_cpu and reaper_cpu>0) and system_pct/reaper_cpu*100 or nil
     script_row(script.name,format(system_pct,'%.2f %%'),format(share_pct,'%.0f %%'))
    else
     script_row(script.name,'On · no timing','—')
     missing=true
    end
   end)
   r.ImGui_EndTable(ctx)
   if missing then r.ImGui_TextDisabled(ctx,'Reopen an unmeasured JKK script to load its callback meter.') end
  end
  r.ImGui_PopStyleVar(ctx)
 end
end

local function loop()
 local now=r.time_precise()
 update_live(now)
 r.ImGui_SetNextWindowSize(ctx,430,0,r.ImGui_Cond_Always())
 local sp,cp=Theme.ApplyTheme(ctx,1.0)
 Theme.PushFont(ctx,1.0,'base')
 local visible,open=r.ImGui_Begin(ctx,'JKK Profiler',true,Chrome.flags()|r.ImGui_WindowFlags_NoResize())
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
 return {state=state,loop=loop,refresh_scripts=refresh_scripts}
end
r.defer(loop)
