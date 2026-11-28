-- @noindex
-- Cooperative read-only analyzer. Each step reads a bounded PCM block; defer is
-- deliberately not described as a background thread. No project accessor/take.
local F=require('sound_character.features')
local W=require('visualizer.spectrogram.wav_reader')
local FFT=require('visualizer.spectrogram.fft')
local Waveform=require('visualizer.core.waveform')
local M={FULL_SECONDS=6,MAX_WINDOWS=12,PROBES=24}
local function db(v) return 20*math.log(math.max(1e-12,v))/math.log(10) end
function M.signature(path)
 local f,err=io.open(path,'rb');if not f then return nil,err end
 local size=f:seek('end');if not size then f:close();return nil,'Cannot read file size' end
 local h=2166136261
 for _,pos in ipairs({0,math.max(0,size//2-2048),math.max(0,size-4096)}) do
  f:seek('set',pos);local s=f:read(4096) or ''
  for i=1,#s do h=((h~s:byte(i))*16777619)&0xffffffff end
 end
 f:close()
 -- Best-effort stat token; the sampled fingerprint alone cannot prove identity.
 local token=''
 if reaper and type(reaper.JS_File_Stat)=='function' then
  local ok,ret,sz,access,modified=pcall(reaper.JS_File_Stat,path)
  if ok and ret==0 and type(modified)=='string' and modified~='' then token=tostring(sz)..':'..modified end
 end
 return string.format('%d:%08x:%s',size,h,token)
end
local function open(path)
 local r=rawget(_G,'reaper')
 if r and type(r.Xen_GetMediaSourceSamples)=='function' and type(r.PCM_Source_CreateFromFile)=='function' then
  local source=r.PCM_Source_CreateFromFile(path)
  if source then
   local rate=r.GetMediaSourceSampleRate(source);local channels=r.GetMediaSourceNumChannels(source)
   local duration=r.GetMediaSourceLength(source)
   if rate>0 and channels>0 and channels<=64 and duration>0 then
    return {source=source,path=path,rate=rate,channels=channels,duration=duration,total=math.floor(rate*duration+.5),buffer=r.new_array(2048*channels+1),backend='native'}
   end
   r.PCM_Source_Destroy(source)
  end
 end
 local wav,err=W.open(path);if not wav then return nil,err end
 return {wav=wav,path=path,rate=wav.format.sample_rate,channels=wav.format.channels,duration=wav.duration,total=wav.total_frames,backend='wav'}
end
local function read_native(reader,start,n)
 local r=reaper
 -- The extension's offset includes the array header. Its capacity check
 -- also counts that offset, so reserve one extra slot for full reads.
 reader.buffer.clear()
 local got=r.Xen_GetMediaSourceSamples(reader.source,reader.buffer,1,n,reader.channels,reader.rate,start/reader.rate)
 if not F.finite(got) or got<1 or got>n or got~=math.floor(got) then return nil,'PCM decoder returned an invalid frame count: '..tostring(got) end
 if got<n and start+got<reader.total-1 then return nil,string.format('Short PCM read before end of source: %d / %d frames',got,n) end
 local raw=reader.buffer.table(1,got*reader.channels)
 if type(raw)~='table' or #raw<got*reader.channels then
  return nil,string.format('PCM array has %d samples; decoder reported %d frames x %d channels',type(raw)=='table' and #raw or 0,got,reader.channels)
 end
 local out={}
 for c=1,reader.channels do
  local a={};for i=1,n do a[i]=i<=got and (raw[(i-1)*reader.channels+c] or 0) or 0 end;out[c]=a
 end
 return out
end
local function read(reader,start,n)
 if reader.wav then return W.read_channel_windows(reader.wav,start,n) end
 local ok,channels,why=pcall(read_native,reader,start,n)
 if ok and channels then return channels end
 local native_error=tostring(ok and why or channels)
 -- This is the same read-only WAV decoder used by the proven spectrogram.
 -- A native-array compatibility error must not make every WAV fail.
 local wav,err=W.open(reader.path)
 if not wav then return nil,native_error..'; WAV fallback: '..tostring(err) end
 if wav.format.sample_rate~=reader.rate or wav.format.channels~=reader.channels then
  W.close(wav);return nil,native_error..'; WAV fallback format differs from native source'
 end
 reader.wav=wav;reader.backend='wav-fallback';reader.native_error=native_error
 if reader.source then pcall(reaper.PCM_Source_Destroy,reader.source);reader.source=nil end
 return W.read_channel_windows(wav,start,n)
end
function M.close(job)
 if not job or not job.reader then return end
 local a=job.reader
 if a.wav then W.close(a.wav) end
 if a.source then pcall(reaper.PCM_Source_Destroy,a.source) end
 job.reader=nil
end
-- One envelope value per region is enough to choose PCM windows. Use REAPER's
-- existing cache only. Starting a peak build would defeat the read budget.
local function cached_peaks(reader,cells,size)
 local r=reaper
 if not reader.source or not r or type(r.GetPeakFileName)~='function'
  or type(r.PCM_Source_GetPeaks)~='function' then return nil end
 local ok,path=pcall(r.GetPeakFileName,reader.path)
 if not ok or type(path)~='string' or path=='' then return nil end
 local f=io.open(path,'rb');if not f then return nil end;f:close()
 local points=math.min(4096,math.max(128,math.ceil(reader.duration/.025)))
 local fetched,p=pcall(Waveform.fetch,reader,0,reader.duration,points)
 if not fetched or not p or p.point_count<p.requested_points-1 then return nil end
 local candidates={}
 for i=1,p.point_count do
  local at=math.min(cells-1,math.floor((i-.5)*reader.total/p.requested_points/size))
  local candidate=candidates[at+1]
  if not candidate then candidate={pos=at*size,peak=0};candidates[at+1]=candidate end
  for _,channel in ipairs(p.channels) do
   candidate.peak=math.max(candidate.peak,math.abs(channel.minimum[i]),math.abs(channel.maximum[i]))
  end
 end
 local result={}
 for _,candidate in pairs(candidates) do result[#result+1]=candidate end
 table.sort(result,function(a,b)return a.pos<b.pos end)
 return result
end

local function select_windows(candidates,peak_source)
 local peak=0
 for _,candidate in ipairs(candidates) do peak=math.max(peak,candidate.peak) end
 local groups={{},{},{},{}}
 for _,candidate in ipairs(candidates) do
  if candidate.pos>0 then
   local v=candidate.peak
   local group=v==0 and 4 or v>=peak*.65 and 1 or v>=peak*.2 and 2 or v>=peak*.03 and 3 or 4
   local list=groups[group];list[#list+1]=candidate
  end
 end
 local remaining=M.MAX_WINDOWS-1
 local counts={}
 for i,budget in ipairs({5,3,2,1}) do counts[i]=math.min(budget,#groups[i]);remaining=remaining-counts[i] end
 for i,list in ipairs(groups) do
  local extra=math.min(remaining,#list-counts[i]);counts[i]=counts[i]+extra;remaining=remaining-extra
 end
 local regions={{pos=0,weight=1}}
 for band,list in ipairs(groups) do
  local count=counts[band]
  if count>0 then
   local selected={}
   if band==1 then
    -- Always keep the strongest window. Spread the other samples of this
    -- group through time so a single peak cluster does not use the budget.
    local highest=1
    for i=2,#list do if list[i].peak>list[highest].peak then highest=i end end
    selected[1]=table.remove(list,highest)
   end
   local rest=count-#selected
   for i=1,rest do selected[#selected+1]=list[math.floor((i-.5)*#list/rest)+1] end
   for i,candidate in ipairs(selected) do
    local weight=#list/math.max(1,rest)
    if band==1 and (i==1 or rest==0) then weight=rest==0 and #list+1 or 1 end
    regions[#regions+1]={pos=candidate.pos,weight=weight}
   end
  end
 end
 table.sort(regions,function(a,b)return a.pos<b.pos end)
 return regions,peak_source
end

function M.begin(path,signature)
 if not signature then
  local err;signature,err=M.signature(path);if not signature then return nil,err end
 end
 local reader,why=open(path);if not reader then return nil,why,path:lower():match('%.wav$') and 'error' or 'unsupported' end
 local high_size=128
 while high_size<reader.rate/25 and high_size<8192 do high_size=high_size*2 end
 local low_size=math.min(32768,high_size*4)
 local job={path=path,signature=signature,reader=reader,env={},env_n=math.max(1,math.floor(reader.rate*.002)),
  peak=0,sum=0,count=0,high_size=high_size,low_size=low_size,regions={},at=1,
  low_power=0,low_moment=0,low_weight=0,high_power=0,high_moment=0,high_weight=0,
  sampled=reader.duration>M.FULL_SECONDS}
 if not job.sampled then
  local half=low_size//2
  job.regions[1]={pos=0,n=math.min(half,reader.total),pad=half,weight=1}
  for pos=half,reader.total-1,low_size do job.regions[#job.regions+1]={pos=pos,weight=1} end
 else
  job.cells=math.ceil(reader.total/low_size)
  local candidates=cached_peaks(reader,job.cells,low_size)
  if candidates then job.regions,job.selection=select_windows(candidates,'peak cache')
  else job.probes={};job.probe_at=1 end
 end
 return job
end

local function probe(job)
 local reader=job.reader
 local count=math.min(job.cells,M.PROBES)
 local i=job.probe_at
 if i>count then
  job.regions,job.selection=select_windows(job.probes,'bounded PCM probes')
  job.probes=nil
  return 'running'
 end
 local cell=math.floor((i-1)*(job.cells-1)/math.max(1,count-1))
 local pos=cell*job.low_size
 local n=math.min(2048,reader.total-pos)
 local channels,err=read(reader,pos,n);if not channels then return nil,err end
 local peak=0
 for _,channel in ipairs(channels) do
  for j=1,n do
   local v=channel[j];if F.finite(v) then peak=math.max(peak,math.abs(v)) end
  end
 end
 job.probes[i]={pos=pos,peak=peak};job.probe_at=i+1
 return 'running'
end

local function transform(job,region,band,size,start,weight)
 local rate=job.reader.rate
 local first=math.max(1,math.ceil((band=='low' and 40 or 500)*size/rate))
 local last=math.min(size//2,band=='low' and (math.ceil(500*size/rate)-1) or math.floor(16000*size/rate))
 local power,moment=0,0
 local input={}
 for _,channel in ipairs(region.data) do
  for i=1,size do input[i]=channel[start+i-1] or 0 end
  local mag,err=FFT.magnitude(input,size);if not mag then error(err) end
  for bin=first,last do
   local p=mag[bin+1]^2
   if bin==size//2 then p=p*.5 end
   power=power+p;moment=moment+p*(bin*rate/size)
  end
 end
 -- Integrate one-sided spectral power. The Hann window's squared sum is
 -- 3(N-1)/8. Normalize before combining the two different FFT sizes.
 local scale=weight/(size*(3*(size-1)/8))
 local p,m,w=band..'_power',band..'_moment',band..'_weight'
 job[p]=job[p]+power*scale
 job[m]=job[m]+moment*scale
 job[w]=job[w]+weight
end

function M.step(job)
 local reader=job.reader;if not reader then return nil,'Analyzer closed' end
 if job.probes then return probe(job) end
 local region=job.regions[job.at]
 if not region then return 'done' end
 if not region.data then
  region.n=region.n or math.min(job.low_size,reader.total-region.pos)
  region.data={};for c=1,reader.channels do region.data[c]={} end
  region.read=0;region.high_at=1-job.high_size//2;region.sum=0;region.count=0
 end
 if region.read<region.n then
  local n=math.min(2048,region.n-region.read)
  local channels,err=read(reader,region.pos+region.read,n);if not channels then return nil,err end
  local acc=job.sampled and region or job
  local onset=not job.sampled or region.pos==0
  for i=1,n do
   local power=0
   for c,channel in ipairs(channels) do
    local v=channel[i];if not F.finite(v) then v=0 end
    region.data[c][region.read+i]=v
    job.peak=math.max(job.peak,math.abs(v));power=power+v*v
   end
   local index=region.pos+region.read+i
   acc.sum=acc.sum+power/reader.channels
   acc.count=acc.count+1
   if index%job.env_n==0 or index==reader.total or (job.sampled and region.read+i==region.n) then
    job.env[#job.env+1]={power=acc.sum/acc.count,pos=index-acc.count,weight=region.weight,
     onset=onset}
    acc.sum=0;acc.count=0
   end
  end
  region.read=region.read+n
  return 'running'
 end
 if region.high_at<=region.n then
  local start=region.high_at
  local covered=math.min(region.n,start+job.high_size-1)-math.max(1,start)+1
  transform(job,region,'high',job.high_size,start,region.weight*covered)
  region.high_at=start+job.high_size
  return 'running'
 end
 local pad=region.pad or ((job.low_size-region.n)//2)
 transform(job,region,'low',job.low_size,1-pad,region.weight*region.n)
 region.data=nil
 job.at=job.at+1
 return job.at>#job.regions and 'done' or 'running'
end

function M.finish(job)
 local reader=job.reader;if not reader then return nil,'Analyzer closed' end
 local quality='PCM channel-energy; long Hann FFT below 500 Hz; reader='..reader.backend
 if reader.native_error then quality=quality..'; native reader fallback: '..reader.native_error end
 if job.sampled then quality=quality..'; estimated from '..#job.regions..' windows ('..job.selection..')' end
 local record={path=job.path,key=F.key(job.path),signature=job.signature,version=F.ANALYZER_VERSION,
  status=job.sampled and 'partial' or 'complete',duration=reader.duration,rate=reader.rate,channels=reader.channels,
  peak=not job.sampled and db(job.peak) or nil,kind='unknown',quality=quality}
 local max_power=0
 for _,e in ipairs(job.env) do max_power=math.max(max_power,e.power) end
 local gate=math.max(1e-20,max_power*1e-5)
 local sum,count,all=0,0,0
 local onset,first,last,last_power
 local island_peak,oneshot=0,true
 local gap=math.ceil(.25*reader.rate)
 for _,e in ipairs(job.env) do
  all=all+e.weight
  if e.power>gate then
   if onset==nil and e.onset then onset=e.pos/reader.rate end
   sum=sum+e.power*e.weight;count=count+e.weight
   if not job.sampled then
    if not last or e.pos-last>gap then
     if last and last_power>=math.max(gate*4,island_peak*.04) then oneshot=false end
     first=e.pos;island_peak=0
    end
    island_peak=math.max(island_peak,e.power)
    last,last_power=e.pos,e.power
    if last-first>15*reader.rate then oneshot=false end
   end
  end
 end
 if count>0 then
  record.level=db(math.sqrt(sum/count))
  local low_weight=math.max(1,job.low_weight)
  local high_weight=math.max(1,job.high_weight)
  local power=job.low_power/low_weight+job.high_power/high_weight
  local moment=job.low_moment/low_weight+job.high_moment/high_weight
  if power>1e-20 then record.centroid=moment/power end
 end
 local name=job.path:match('[^/\\]+$') or job.path
 if name:lower():match('%f[%a]loop%f[%A]') then record.kind='loop'
 elseif not job.sampled and last then
  if oneshot and last_power<math.max(gate*4,island_peak*.04) then record.kind='oneshot'
  elseif reader.duration>5 and count/math.max(1,all)>.8 then record.kind='sustained' end
 end
 local events=onset and {{start=onset,finish=onset,quality='leading sound onset'}} or {}
 local signature,err=M.signature(job.path)
 M.close(job)
 if not signature or signature~=record.signature then return nil,err or 'File changed during analysis' end
 return record,events
end
return M
