-- @noindex
-- Ephemeral, peak-based variation detection; regions are read-only and never saved.
-- Never persists region geometry or modifies source media.
local M={}
M.SILENCE_SECONDS=0.50
M.PEAK_RATE=100
M.THRESHOLD=0.001 -- default -60 dBFS peak-amplitude cutoff.
function M.db_to_threshold(db)
  db=tonumber(db) or -60
  if db<=-91 then return 0 end -- silence means exact digital zero only
  return 10^(math.max(-90,math.min(-30,db))/20)
end
M.MIN_SOUND_SECONDS=0.06
M.MIN_REGION_SECONDS=0.025
local function clamp(v,a,b) return math.max(a,math.min(b,tonumber(v) or a)) end

-- Incremental amplitude analysis: signal islands separated by >=0.5s of
-- silence are variations; clicks/footsteps with shorter gaps remain together.
function M.new_detector(duration,opts)
  opts=opts or {}
  return {duration=math.max(0,tonumber(duration) or 0),rate=opts.rate or M.PEAK_RATE,
    threshold=opts.threshold or M.THRESHOLD,gap=opts.gap or M.SILENCE_SECONDS,
    min_sound=opts.min_sound or M.MIN_SOUND_SECONDS,next_index=0,
    start_index=nil,last_loud=nil,regions={},first_sound=nil,complete=false,
    max_regions=opts.max_regions or 1024}
end
local function append_region(job,last)
  if not job.start_index or not last then return end
  local a=job.start_index/job.rate
  local b=math.min(job.duration,(last+1)/job.rate)
  if b-a>=job.min_sound and #job.regions<job.max_regions then
    local previous=job.regions[#job.regions]
    a=math.max(0,a-0.008) -- avoid clipping short attacks
    b=math.min(job.duration,b+0.008)
    if previous then a=math.max(a,previous.finish) end
    if b-a>=M.MIN_REGION_SECONDS then
      job.regions[#job.regions+1]={start=a,finish=b}
    end
  end
  job.start_index=nil;job.last_loud=nil
end
function M.feed(job,peaks)
  if job.complete then return end
  for _,amplitude in ipairs(peaks or {}) do
    local idx=job.next_index
    local amplitude_value=math.max(0,tonumber(amplitude) or 0)
    if (job.threshold==0 and amplitude_value>0)
        or (job.threshold>0 and amplitude_value>=job.threshold) then
      if not job.first_sound then job.first_sound=idx/job.rate end
      if job.start_index and job.last_loud and
          (idx-job.last_loud-1)/job.rate>=job.gap then
        append_region(job,job.last_loud)
      end
      if not job.start_index then job.start_index=idx end
      job.last_loud=idx
    end
    job.next_index=idx+1
  end
end
function M.finish(job)
  if job.complete then return job.regions end
  append_region(job,job.last_loud)
  job.complete=true
  -- A solitary sound is a normal clip, not a variation file. Leading skip
  -- remains available through first_sound regardless of variation count.
  return job.regions
end
function M.is_variation_file(regions)
  return type(regions)=='table' and #regions>=2
end

function M.create(regions,at,finish,duration)
  duration=tonumber(duration) or math.huge
  at=clamp(at,0,duration);finish=clamp(finish,0,duration)
  if finish-at<M.MIN_REGION_SECONDS then return false end
  for i,region in ipairs(regions) do
    if at<region.finish and finish>region.start then return false,'overlap' end
  end
  local at_index=#regions+1
  for i,region in ipairs(regions) do
    if at<region.start then at_index=i;break end
  end
  table.insert(regions,at_index,{start=at,finish=finish})
  return at_index
end
function M.delete(regions,index)
  if not regions[index] then return false end
  table.remove(regions,index)
  return true
end
function M.edit(regions,index,mode,position,duration,original)
  local region=regions[index];if not region then return false end
  duration=math.max(0,tonumber(duration) or 0)
  local left=regions[index-1] and regions[index-1].finish or 0
  local right=regions[index+1] and regions[index+1].start or duration
  local a,b=region.start,region.finish
  if mode=='move' then
    local base=original or region
    local span=base.finish-base.start
    a=clamp((base.start or a)+(tonumber(position) or 0),left,math.max(left,right-span))
    b=a+span
  elseif mode=='start' then
    a=clamp(position,left,b-M.MIN_REGION_SECONDS)
  elseif mode=='finish' then
    b=clamp(position,a+M.MIN_REGION_SECONDS,right)
  else return false end
  region.start,region.finish=a,b
  return true
end
-- Next/previous sound island: LEFT from anywhere inside a region selects
-- its predecessor (not its own start). RIGHT wraps after the last region.
function M.navigate(regions,position,direction)
  if not M.is_variation_file(regions) then return nil end
  position=tonumber(position) or 0
  local n=#regions
  if direction>0 then
    for i,region in ipairs(regions) do
      if region.start>position+0.005 then return region.start,i end
    end
    return regions[1].start,1
  end
  local current=nil
  for i,region in ipairs(regions) do
    if position>=region.start-0.005 and position<region.finish then
      current=i;break
    end
  end
  if current then
    local prior=((current-2)%n)+1
    return regions[prior].start,prior
  end
  for i=n,1,-1 do
    if regions[i].finish<=position+0.005 then return regions[i].start,i end
  end
  return regions[n].start,n
end

-- Rebuild detection from the cached 100 Hz peak envelope immediately when the
-- silence-duration slider changes; no media decode or disk read is required.
function M.set_gap(job,gap)
  if not job then return {} end
  job.gap=clamp(gap,0.1,2.0)
  return M.redetect(job)
end
function M.set_threshold(job,db)
  if not job then return {} end
  job.threshold=M.db_to_threshold(db)
  return M.redetect(job)
end
function M.redetect(job)
  if not job then return {} end
  local detector=M.new_detector(job.duration,{rate=job.rate,threshold=job.threshold,
    gap=job.gap,min_sound=job.min_sound,max_regions=job.max_regions})
  M.feed(detector,job.samples or {})
  if job.complete then M.finish(detector) end
  job.regions=detector.regions
  job.start_index=detector.start_index
  job.last_loud=detector.last_loud
  job.first_sound=detector.first_sound
  job.next_index=detector.next_index
  return job.regions
end

-- Native REAPER peak scanner. A real .reapeaks file permits a larger
-- cooperative work budget, but the native API still owns the actual decode
-- path: the existence of a peak file is not a guarantee of a fast read.
function M.has_cached_peaks(source)
  local path=source and source.peak_path
  if type(path)~='string' or path=='' then return false end
  local f=io.open(path,'rb')
  if not f then return false end
  f:close()
  return true
end
function M.new_scanner(source,r,opts)
  r=r or reaper
  if not source or not source.source or type(r.PCM_Source_GetPeaks)~='function'
      or type(r.new_array)~='function' then return nil,'Native REAPER peak APIs unavailable' end
  local job=M.new_detector(source.duration,opts)
  job.source=source;job.api=r;job.samples={}
  job.total=math.ceil(job.duration*job.rate)
  job.channels=math.max(1,math.min(32,tonumber(source.channels) or 1))
  job.cached_peaks=M.has_cached_peaks(source)
  return job
end
function M.step(job,points)
  if job.complete then return true end
  local r=job.api
  local count=math.min(math.max(1,math.floor(points or 2048)),job.total-job.next_index)
  if count<=0 then M.finish(job);return true end
  local buffer=r.new_array(count*job.channels*2)
  local ok,packed=pcall(r.PCM_Source_GetPeaks,job.source.source,job.rate,
    job.next_index/job.rate,job.channels,count,0,buffer)
  if not ok then
    job.error='REAPER peak scan failed: '..tostring(packed)
    job.complete=true
    return true,job.error
  end
  if (tonumber(packed) or 0)<0 then
    job.error='REAPER returned an invalid peak status'
    job.complete=true
    return true,job.error
  end
  local got=math.min(count,(tonumber(packed) or 0) & 0xFFFFF)
  if got==0 then
    job.error='REAPER could not return peaks for this source'
    job.complete=true
    return true,job.error
  end
  local values={}
  local stride=count*job.channels
  for i=1,got do
    local level=0
    for ch=1,job.channels do
      local offset=(i-1)*job.channels+ch
      local hi=math.abs(tonumber(buffer[offset]) or 0)
      local lo=math.abs(tonumber(buffer[stride+offset]) or 0)
      level=math.max(level,hi,lo)
    end
    values[i]=level
  end
  for i=1,#values do job.samples[#job.samples+1]=values[i] end
  M.feed(job,values)
  if job.next_index>=job.total then M.finish(job);return true end
  return false
end
-- Cached Region detection scans up to 20.48 seconds of audio per UI frame
-- (four bounded 512-point reads) instead of 2.56 seconds. Stop earlier when
-- the observed elapsed time exceeds ~3 ms. If even one cached native read is
-- slow, permanently fall back to the original 256-point single-step pace for
-- this source. This avoids blocking navigation on slow/network cache drives.
-- Uncached sources use the original incremental path unchanged.
function M.step_for_frame(job)
  if not job or job.complete then return true end
  if not job.cached_peaks or job.slow_cached_read then
    return M.step(job,256)
  end
  local r=job.api
  local clock=(r and type(r.time_precise)=='function') and r.time_precise or os.clock
  local started=clock()
  for i=1,4 do
    local before=clock()
    local done,err=M.step(job,512)
    local elapsed=math.max(0,clock()-before)
    if elapsed>0.003 then job.slow_cached_read=true end
    if done then return true,err end
    if job.slow_cached_read or math.max(0,clock()-started)>=0.003 then break end
  end
  return false
end

-- A time-based peak query can produce valid-length, zero-filled results
-- before the asynchronous native cache is usable. Require a real signal in a
-- fully rendered waveform before running leading-silence detection.
function M.has_waveform_signal(wave)
  if type(wave)~='table' or (tonumber(wave.point_count) or 0)<1 then return false end
  if wave._jkk_has_signal~=nil then return wave._jkk_has_signal end
  for _,channel in ipairs(wave.channels or {}) do
    for _,array in ipairs({channel.maximum or {},channel.minimum or {}}) do
      for i=1,math.min(wave.point_count,#array) do
        if math.abs(tonumber(array[i]) or 0)>0 then
          wave._jkk_has_signal=true
          return true
        end
      end
    end
  end
  -- A new Waveform.fetch result gets a new table; never mistake one old
  -- zero-filled cache response for the next retry's independent waveform.
  wave._jkk_has_signal=false
  return false
end

-- An automatic seek must be supported by TWO readings: the scanner's onset
-- AND the displayed waveform's prefix. Any signal before the proposed onset
-- cancels the skip (including signals quieter than the Region threshold).
-- Coarse pixels that straddle the onset also veto the seek: safety first.
function M.confirm_leading_silence(wave,first_sound)
  local start=tonumber(first_sound)
  if not start or start<0.12 or not M.has_waveform_signal(wave) then return false end
  if wave._jkk_skip_checked_at==start then return wave._jkk_skip_allowed end
  local begin=tonumber(wave.start_time) or -1
  local span=tonumber(wave.duration) or 0
  local points=tonumber(wave.point_count) or 0
  if begin>0.001 or begin < -0.001 or span<start or points<1 then return false end
  local bins_before=math.floor((start-0.025)*points/span)
  if bins_before<1 then return false end
  -- inclusive: a coarse bin touching the early portion might contain an
  -- actual attack that the 100Hz scanner incorrectly overlooked.
  local safe=true
  for _,channel in ipairs(wave.channels or {}) do
    for _,array in ipairs({channel.maximum or {},channel.minimum or {}}) do
      for i=1,math.min(points,bins_before,#array) do
        if math.abs(tonumber(array[i]) or 0)>0 then safe=false;break end
      end
      if not safe then break end
    end
    if not safe then break end
  end
  -- The immutable waveform result can be reused for thousands of UI frames
  -- without rescanning thousands of peak pixels on each render pass.
  wave._jkk_skip_checked_at=start
  wave._jkk_skip_allowed=safe
  return safe
end

-- A short synchronous probe before playback avoids starting inside an initial
-- silence. Full-file variation scanning continues incrementally during UI frames.
function M.probe_first_sound(source,r,max_seconds)
  local job,err=M.new_scanner(source,r)
  if not job then return nil,err end
  local limit=math.min(job.total,math.floor((max_seconds or 30)*job.rate))
  while job.next_index<limit and not job.first_sound do
    local done=M.step(job,math.min(2048,limit-job.next_index))
    if job.error or done then break end
  end
  if job.first_sound then return math.max(0,job.first_sound-0.012) end
  return nil
end
return M
