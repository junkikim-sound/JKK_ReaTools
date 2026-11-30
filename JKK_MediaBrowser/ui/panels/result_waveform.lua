-- @noindex
-- Search Results' optional low-cost .reapeaks thumbnail column.
-- One existing cached source is sampled per settled UI frame at most.
-- No PCM peak build, source audio modification, track, take or disk write.
local Waveform=require('visualizer.core.waveform')
local M={}
local MAX_ENTRIES=192
local RETRY_SECONDS=8
-- Peak extraction/probing runs on REAPER's UI thread. Keep wheel movement free
-- of synchronous file work, and pace background thumbnail warmup at rest.
local SCROLL_SETTLE_SECONDS=0.40
local WHEEL_SETTLE_SECONDS=0.55
local READ_INTERVAL_SECONDS=0.05
local entries={}
local count=0
local tick=0
local budget=0
local clock=0
local last_probe_at=-math.huge

-- Independent of source audio playback / waveform paint. Stateful *per UI*,
-- not per cached file, so tabs do not reset the idle debounce accidentally.
function M.scroll_can_read(state,now,scroll_y,wheel_active)
  now=tonumber(now) or os.clock()
  scroll_y=tonumber(scroll_y) or 0
  local hold=tonumber(state._waveform_hold_until) or 0
  local previous=state._waveform_last_scroll_y
  if previous~=nil and math.abs(scroll_y-previous)>0.5 then
    hold=math.max(hold,now+SCROLL_SETTLE_SECONDS)
  end
  if wheel_active then
    -- Detect the wheel event itself, not only GetScrollY's (possibly delayed)
    -- change. This matters at scroll limits and on discrete wheel notches.
    hold=math.max(hold,now+WHEEL_SETTLE_SECONDS)
  end
  state._waveform_last_scroll_y=scroll_y
  state._waveform_hold_until=hold
  return now>=hold
end

local function trim_cache()
  if count<MAX_ENTRIES then return end
  local oldest_path,oldest_tick=nil,math.huge
  for path,entry in pairs(entries) do
    if entry.access<oldest_tick then
      oldest_path,oldest_tick=path,entry.access
    end
  end
  if oldest_path then entries[oldest_path]=nil;count=count-1 end
end

function M.begin_frame(now,can_read)
  clock=tonumber(now) or os.clock()
  tick=tick+1
  budget=(can_read and clock-last_probe_at>=READ_INTERVAL_SECONDS) and 1 or 0
end

local function try_peaks(path)
  local r=reaper
  if type(r.GetPeakFileName)~='function' then return nil end
  local ok,peakfile=pcall(r.GetPeakFileName,path)
  if not ok or type(peakfile)~='string' or peakfile=='' then return nil end
  local file=io.open(peakfile,'rb')
  if not file then return nil end
  file:close()

  local handle=Waveform.open(path)
  if not handle then return nil end
  -- In case the location policy changed between the presence check and open.
  if Waveform.peak_cache_missing(handle) then
    Waveform.close(handle)
    return nil
  end
  local success,result=pcall(Waveform.fetch,handle,0,handle.duration,256)
  Waveform.close(handle)
  if not success or type(result)~='table' or not result.channels then return nil end
  local maximums,minimums={},{}
  for i=1,result.point_count or 0 do
    local hi,lo=-math.huge,math.huge
    for _,channel in ipairs(result.channels) do
      local max=tonumber(channel.maximum and channel.maximum[i]) or 0
      local min=tonumber(channel.minimum and channel.minimum[i]) or 0
      if max>hi then hi=max end
      if min<lo then lo=min end
    end
    maximums[i]=math.max(-1,math.min(1,hi))
    minimums[i]=math.max(-1,math.min(1,lo))
  end
  if #maximums==0 then return nil end
  return {maximums=maximums,minimums=minimums}
end

function M.get(path)
  if type(path)~='string' or path=='' then return nil end
  local entry=entries[path]
  if entry then
    entry.access=tick
    if entry.data then return entry.data end
    if clock<(entry.retry_at or 0) then return nil end
  end
  if budget<=0 then return nil end
  budget=budget-1
  last_probe_at=clock
  local ok,data=pcall(try_peaks,path)
  if not ok then data=nil end
  if not entry then trim_cache();entry={};entries[path]=entry;count=count+1 end
  entry.access=tick
  entry.data=data
  entry.retry_at=data and nil or clock+RETRY_SECONDS
  return data
end

-- color_fn(amp 0..1) -> RGBA: optional peak-strength coloring per column.
function M.draw(ctx,item,row_h,color,color_fn)
  if item and item.unreal_asset and not item.unreal_ready then return end
  local r=reaper
  if type(r.ImGui_GetContentRegionAvail)~='function' or
      type(r.ImGui_GetCursorScreenPos)~='function' or
      type(r.ImGui_GetWindowDrawList)~='function' or
      type(r.ImGui_DrawList_AddLine)~='function' then return end
  -- ReaImGui returns TWO values (available_width, available_height).
  -- Do not pass that call directly to tonumber(): Lua interprets the
  -- height as tonumber's optional integer base, and fractional heights
  -- (common after window maximize / DPI layout) throw a Lua error.
  local width=r.ImGui_GetContentRegionAvail(ctx)
  if type(width)~='number' or width~=width or width<8 then return end
  local data=M.get(item and item.path)
  if not data then return end -- absent .reapeaks stays an empty cell
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local height=math.max(3,math.min(18,(tonumber(row_h) or 20)-4))
  local half=height*.5
  local mid=y+half
  -- Render up to 96 columns at ~1.5px spacing (previously 64 at 2.5px).
  -- Combine all peak samples within each column instead of skipping samples,
  -- so short transients survive the thumbnail downsampling.
  local source_count=#data.maximums
  local n=math.max(1,math.min(source_count,math.floor((width-4)/1.5),96))
  local draw=r.ImGui_GetWindowDrawList(ctx)
  local ink=color or 0x95AFA4DD
  local clipped=type(r.ImGui_DrawList_PushClipRect)=='function' and
      type(r.ImGui_DrawList_PopClipRect)=='function'
  if clipped then r.ImGui_DrawList_PushClipRect(draw,x,y,x+width,y+height,true) end
  for i=1,n do
    local first=math.floor((i-1)*source_count/n)+1
    local last=math.max(first,math.floor(i*source_count/n))
    local peak_max,peak_min=-math.huge,math.huge
    for sample=first,last do
      peak_max=math.max(peak_max,data.maximums[sample])
      peak_min=math.min(peak_min,data.minimums[sample])
    end
    local xline=x+2+(i-.5)*(width-4)/n
    local high=mid-peak_max*half
    local low=mid-peak_min*half
    local line_ink=ink
    if color_fn then line_ink=color_fn(math.max(math.abs(peak_max),math.abs(peak_min))) end
    r.ImGui_DrawList_AddLine(draw,xline,high,xline,low,line_ink,1)
  end
  if clipped then r.ImGui_DrawList_PopClipRect(draw) end
end

-- Pure test/reset helpers: never used in the frame hot path.
function M.reset()
  entries={};count=0;tick=0;budget=0;clock=0;last_probe_at=-math.huge
end
return M
