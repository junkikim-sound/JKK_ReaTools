-- @noindex
-- JKK MIDI render engine, based on the verified independent profiler v2.
-- SMF type 0/1, PPQ, fixed REAPER cursor BPM, stereo 16-bit PCM WAV.
-- No track, FX, project transport or project data mutations.
local M={}
local R=reaper
local Paths=require('storage.paths')
local CFG={output_sr=22050,render_frames_per_tick=4096,
 max_preview_seconds=60,max_sample_seconds=60,
 max_midi_bytes=16*1024*1024,max_sample_bytes=32*1024*1024,
 root_note=60,note_release_seconds=0.28}
local SEP=package.config:sub(1,1)
local function join(a,b) return a..SEP..b end
local function exists(path)
 if type(path)~='string' or path=='' then return false end
 local f=io.open(path,'rb');if not f then return false end;f:close();return true
end
local module_source=debug.getinfo(1,'S').source:sub(2)
local root=module_source:match('^(.*)[/\\]audio[/\\][^/\\]+$') or '.'
local ASSETS=join(join(root,'assets'),'midi_instruments')
local PRESETS={
 {id='piano',name='Piano',file='JKK_MIDIPREVIEW_PIANO_C4.wav'},
 {id='sine_key',name='Sine key',file='JKK_MIDIPREVIEW_SINEKEY_C4.wav'},
 {id='pluck_01',name='Pluck 01',file='JKK_MIDIPREVIEW_PLUCK_01_C4.wav'},
 {id='pluck_02',name='Pluck 02',file='JKK_MIDIPREVIEW_PLUCK_02_C4.wav'},
 {id='koto',name='Koto',file='JKK_MIDIPREVIEW_KOTO_C4.wav'},
}
function M.presets() return PRESETS end
function M.preset_path(id)
 for _,v in ipairs(PRESETS) do if v.id==id then return join(ASSETS,v.file) end end
 return join(ASSETS,PRESETS[1].file)
end
function M.is_midi(path)
 return type(path)=='string' and path:lower():match('%.(midi?)$')~=nil or
  type(path)=='string' and path:lower():match('%.kar$')~=nil
end
local function read_wav(path)
  local f, err = io.open(path, 'rb')
  if not f then error('WAV open failed: ' .. tostring(err)) end
  local size = f:seek('end') or 0
  if size > CFG.max_sample_bytes then f:close(); error('WAV > 32 MB. Choose a short one-shot sample.') end
  f:seek('set', 0)
  local s = f:read('*a'); f:close()
  if s:sub(1, 4) ~= 'RIFF' or s:sub(9, 12) ~= 'WAVE' then error('Expected RIFF WAVE.') end
  local p, fmt, payload = 13, nil, nil
  while p + 7 <= #s do
    local id = s:sub(p, p + 3)
    local n = string.unpack('<I4', s, p + 4)
    local start = p + 8
    if n > #s - start + 1 then error('Truncated WAV chunk: ' .. id) end
    if id == 'fmt ' then
      if n < 16 then error('Invalid WAV fmt chunk.') end
      local code, chans, sr, _, block, bits = string.unpack('<I2I2I4I4I2I2', s, start)
      fmt = { code=code, chans=chans, sr=sr, block=block, bits=bits }
    elseif id == 'data' then payload = { start=start, size=n } end
    p = start + n + (n % 2)
  end
  if not fmt or not payload then error('WAV fmt/data chunks missing.') end
  if fmt.chans < 1 or fmt.chans > 2 then error('WAV must be mono/stereo.') end
  if fmt.sr < 8000 or fmt.sr > 192000 then error('Unsupported WAV sample rate.') end
  local bytes_per_sample = fmt.bits // 8
  if not ((fmt.code == 1 and (fmt.bits == 16 or fmt.bits == 24))
      or (fmt.code == 3 and fmt.bits == 32)) then
    error('Supported WAV: 16/24-bit PCM or 32-bit float (not compressed/extended).')
  end
  if fmt.block ~= bytes_per_sample * fmt.chans then error('Unsupported WAV block align.') end
  local frames = math.min(payload.size // fmt.block, math.floor(CFG.max_sample_seconds * fmt.sr))
  if frames < 2 then error('WAV sample is too short.') end
  local left, right, pos = {}, {}, payload.start
  local function decode()
    local v
    if fmt.code == 3 then
      v, pos = string.unpack('<f', s, pos)
    elseif fmt.bits == 16 then
      v, pos = string.unpack('<i2', s, pos); v = v / 32768
    else
      local a, b, c = s:byte(pos, pos+2); pos = pos+3
      v = a + 256*b + 65536*c
      if v >= 8388608 then v = v - 16777216 end
      v = v / 8388608
    end
    if v ~= v or v == math.huge or v == -math.huge then return 0 end
    return math.max(-1, math.min(1, v))
  end
  for i=1,frames do
    local a=decode()
    local b=(fmt.chans==2) and decode() or a
    left[i],right[i]=a,b
  end
  return { left=left, right=right, count=frames, sr=fmt.sr, chans=fmt.chans }
end

-- Standard MIDI File parser. Running status, overlapping notes and multi-track notes.
-- BPM, tempo changes and time signatures inside the MIDI file are ignored.
local function parse_midi(s)
  if s:sub(1,4) ~= 'MThd' then error('Not a Standard MIDI File (MThd missing).') end
  local hsize = string.unpack('>I4', s, 5)
  if hsize < 6 or #s < 8+hsize then error('Truncated MIDI header.') end
  local fmt, ntracks, division = string.unpack('>I2I2I2', s, 9)
  if fmt > 1 then error('SMF format 2 is unsupported in this experiment.') end
  if division >= 32768 or division == 0 then error('SMPTE time division unsupported (PPQ required).') end
  local notes, p = {}, 9 + hsize
  local function byte(pos, maxpos)
    if pos > maxpos then error('Truncated MIDI event.') end
    return s:byte(pos)
  end
  local function vlq(pos, maxpos)
    local v = 0
    for _=1,4 do
      local b=byte(pos,maxpos); pos=pos+1
      v=v*128+(b%128)
      if b<128 then return v,pos end
    end
    error('Invalid MIDI variable-length quantity.')
  end
  for ti=1,ntracks do
    if s:sub(p,p+3) ~= 'MTrk' then error('MTrk missing for track ' .. ti) end
    local length = string.unpack('>I4', s, p+4)
    local q, maxpos = p+8, p+7+length
    if maxpos > #s then error('Truncated MTrk payload.') end
    local tick, running, pending = 0, nil, {}
    while q <= maxpos do
      local dt; dt,q=vlq(q,maxpos); tick=tick+dt
      local b=byte(q,maxpos)
      local status
      if b>=128 then
        status=b; q=q+1
        if status<240 then running=status else running=nil end
      else
        if not running then error('MIDI running status missing on track ' .. ti) end
        status=running
      end
      if status==255 then
        local typ=byte(q,maxpos); q=q+1
        local len; len,q=vlq(q,maxpos)
        if q+len-1>maxpos then error('Truncated MIDI meta event.') end
        q=q+len
        if typ==47 then break end
      elseif status==240 or status==247 then
        local len; len,q=vlq(q,maxpos)
        if q+len-1>maxpos then error('Truncated MIDI SysEx.') end
        q=q+len
      elseif status>=240 then
        local syslen = ({[241]=1,[242]=2,[243]=1,[246]=0,[248]=0,[250]=0,[251]=0,[252]=0,[254]=0})[status]
        if syslen==nil then error('Unsupported MIDI system status: ' .. status) end
        if q+syslen-1>maxpos then error('Truncated MIDI system message.') end
        q=q+syslen
      else
        local kind=status&0xF0
        local ch=status&0x0F
        local ndata=(kind==0xC0 or kind==0xD0) and 1 or 2
        if q+ndata-1>maxpos then error('Truncated MIDI channel message.') end
        local a=byte(q,maxpos); local b2=ndata==2 and byte(q+1,maxpos) or 0
        q=q+ndata
        if kind==0x90 and b2>0 then
          local key=ch*128+a
          pending[key]=pending[key] or {}
          pending[key][#pending[key]+1]={start=tick,pitch=a,vel=b2,track=ti}
        elseif kind==0x80 or (kind==0x90 and b2==0) then
          local queue=pending[ch*128+a]
          if queue and #queue>0 then
            local note=table.remove(queue,1)
            note.finish=math.max(tick,note.start+1)
            notes[#notes+1]=note
          end
        end
      end
    end
    for _,queue in pairs(pending) do
      for _,note in ipairs(queue) do
        note.finish=math.max(tick,note.start+division//4)
        notes[#notes+1]=note
      end
    end
    p=maxpos+1
  end
  if #notes==0 then error('No pitched MIDI notes found.') end
  table.sort(notes,function(a,b)
    if a.start~=b.start then return a.start<b.start end
    return a.pitch<b.pitch
  end)
  return { notes=notes, ppq=division, format=fmt, tracks=ntracks }
end


local function file_read(path, maxbytes)
  local f,err=io.open(path,'rb')
  if not f then error('Cannot open MIDI: ' .. tostring(err)) end
  local len=f:seek('end') or 0
  if len>maxbytes then f:close(); error('MIDI file >16 MB; test limit exceeded.') end
  f:seek('set',0); local content=f:read('*a'); f:close()
  return content
end


local function tempo()
 local cursor=type(R.GetCursorPosition)=='function' and R.GetCursorPosition() or 0
 local n,d,bpm=R.TimeMap_GetTimeSigAtTime(0,cursor)
 if type(bpm)~='number' or bpm<=0 then bpm=R.TimeMap_GetTempoAtTime(0,cursor) end
 if type(bpm)~='number' or bpm<=0 then error('Cannot read REAPER project BPM') end
 return bpm,tonumber(n) or 4,tonumber(d) or 4
end
local function build_events(parsed,bpm)
 local sr=CFG.output_sr
 local ratio=sr*60/(bpm*parsed.ppq)
 local arr,sec,last={}, {},0
 for _,n in ipairs(parsed.notes) do
  local st=math.max(0,math.floor(n.start*ratio+0.5))
  local en=math.max(st+1,math.floor(n.finish*ratio+0.5))
  if st<math.floor(CFG.max_preview_seconds*sr) then
   arr[#arr+1]={start=st,finish=en,pitch=n.pitch,vel=n.vel}
   sec[#sec+1]={start=st/sr,finish=en/sr,pitch=n.pitch,vel=n.vel}
   last=math.max(last,en)
  end
 end
 if #arr==0 then error('No MIDI notes within '..CFG.max_preview_seconds..' seconds') end
 local frames=math.max(1,math.min(CFG.max_preview_seconds*sr,last+math.floor(.12*sr)))
 return arr,sec,frames
end
local function cleanup_job(self)
 local job=self.job
 self.job=nil
 if job then
  if job.file then pcall(function() job.file:close() end) end
  if job.path then os.remove(job.path) end
 end
end
function M.new()
 local dir,dir_error=Paths.directory('midi_preview_temp',true)
 return setmetatable({dir=dir,dir_error=dir_error,job=nil,active_key=nil,visual=nil,rendered=nil,
    error=nil,cache={},order={},counter=0,sample_cache=nil,
    paths={},total_render_ms=0,closed=false}, {__index=M})
end
function M:clear_active()
 cleanup_job(self)
 self.active_key=nil;self.visual=nil;self.rendered=nil;self.error=nil
end
function M:invalidate()
 self:clear_active()
 for _,entry in pairs(self.cache) do if entry.path then os.remove(entry.path) end end
 self.cache={};self.order={};self.sample_cache=nil
end
local function remember(self,key,entry)
 self.cache[key]=entry
 self.order[#self.order+1]=key
 while #self.order>8 do
  local oldest=table.remove(self.order,1)
  if oldest~=key then
   local drop=self.cache[oldest]
   self.cache[oldest]=nil
   if drop and drop.path then os.remove(drop.path) end
  end
 end
end
function M:select(path,sample_path,note_end_mode)
 if self.closed then return nil,'MIDI preview is closed' end
 if not self.dir then
  self.error='MIDI preview directory unavailable: '..tostring(self.dir_error)
  return nil,self.error
 end
 note_end_mode=note_end_mode=='one_shot' and 'one_shot' or 'release'
 local ok_bpm,bpm,n,d=pcall(tempo)
 if not ok_bpm then self.error=tostring(bpm);return nil,self.error end
 local key=table.concat({path or '',sample_path or '',string.format('%.6f',bpm),tostring(n),tostring(d),note_end_mode},'\0')
 if key==self.active_key then return self.visual,self.error end
 self:clear_active()
 self.active_key=key
 if not exists(path) then self.error='MIDI file not found';return nil,self.error end
 if not exists(sample_path) then self.error='MIDI WAV source not found. Choose Source in the preview toolbar.';return nil,self.error end
 local hit=self.cache[key]
 if hit and exists(hit.path) then
  self.visual=hit.visual;self.rendered=hit.path;return self.visual
 end
 local ok,err=pcall(function()
  local parsed=parse_midi(file_read(path,CFG.max_midi_bytes))
  local events,sec=build_events(parsed,bpm)
  local sample
  if self.sample_cache and self.sample_cache.path==sample_path then
   sample=self.sample_cache.sample
  else
   sample=read_wav(sample_path)
   self.sample_cache={path=sample_path,sample=sample}
  end
  -- The rendered WAV must contain either the full sample tail or the
  -- post-note release. Do not truncate the release at the last Note Off.
  local sr=CFG.output_sr
  local frames=0
  local release=math.ceil(CFG.note_release_seconds*sr)
  for _,event in ipairs(events) do
    local step=(sample.sr/sr)*2^((event.pitch-CFG.root_note)/12)
    local tail=event.start+math.ceil((sample.count-1)/step)
    local ends=note_end_mode=='one_shot' and tail or math.min(tail,event.finish+release)
    frames=math.max(frames,ends)
  end
  frames=math.max(1,math.min(math.floor(CFG.max_preview_seconds*sr),frames))
  self.visual={events=sec,duration=frames/sr,
    bpm=bpm,meter_num=n,meter_den=d,ppq=parsed.ppq,notes=#sec,
    tracks=parsed.tracks, sample_channels=sample.chans}
  self.counter=self.counter+1
  -- Unique filenames prevent pre-existing playback being overwritten.
  local target=join(self.dir,string.format('jkk_midi_%d_%d.wav',math.floor((R.time_precise and R.time_precise() or os.clock())*1000000)%100000000,self.counter))
  local f,reason=io.open(target,'wb')
  if not f then error('Could not write temporary WAV: '..tostring(reason)) end
  local bytes_total=frames*4
  local header=string.pack('<c4I4c4c4I4I2I2I4I4I2I2c4I4',
   'RIFF',36+bytes_total,'WAVE','fmt ',16,1,2,CFG.output_sr,CFG.output_sr*4,4,16,'data',bytes_total)
  f:write(header)
  self.job={file=f,path=target,key=key,sample=sample,events=events,
    total=frames,frame=0,next_note=1,voices={},sr=CFG.output_sr,
    visual=self.visual, note_end_mode=note_end_mode, started=R.time_precise and R.time_precise() or os.clock()}
 end)
 if not ok then
  cleanup_job(self)
  self.error=tostring(err)
  return self.visual,self.error
 end
 return self.visual
end
local function render_step(self)
 local j=self.job
 if not j then return end
 local left,right=j.sample.left,j.sample.right
 local count=j.sample.count
 local release=math.max(1,math.floor(CFG.note_release_seconds*j.sr+0.5))
 local samples,voices,events={},j.voices,j.events
 local nxt=j.next_note
 local finish_at=math.min(j.total,j.frame+CFG.render_frames_per_tick)
 for frame=j.frame,finish_at-1 do
  while nxt<=#events and events[nxt].start<=frame do
   local note=events[nxt]
   voices[#voices+1]={start=note.start,finish=note.finish,
    step=(j.sample.sr/j.sr)*2^((note.pitch-CFG.root_note)/12),
    amp=(note.vel/127)*0.64}
   nxt=nxt+1
  end
  local mix_l,mix_r=0,0
  for vi=#voices,1,-1 do
   local voice=voices[vi]
   local at=1+(frame-voice.start)*voice.step
   if at>=count or (j.note_end_mode~='one_shot' and frame>=voice.finish+release) then
    table.remove(voices,vi)
   else
    local index=math.floor(at);local frac=at-index
    local env=(j.note_end_mode=='one_shot' or frame<voice.finish) and 1 or math.max(0,1-(frame-voice.finish)/release)
    local amp=voice.amp*env
    mix_l=mix_l+(left[index]*(1-frac)+left[index+1]*frac)*amp
    mix_r=mix_r+(right[index]*(1-frac)+right[index+1]*frac)*amp
   end
  end
  mix_l=mix_l/(1+math.abs(mix_l)*.45)
  mix_r=mix_r/(1+math.abs(mix_r)*.45)
  local a=math.floor(math.max(-1,math.min(1,mix_l))*32767+.5)
  local b=math.floor(math.max(-1,math.min(1,mix_r))*32767+.5)
  samples[#samples+1]=string.char(a%256,(a//256)%256,b%256,(b//256)%256)
 end
 j.file:write(table.concat(samples))
 j.frame=finish_at;j.next_note=nxt
 if finish_at>=j.total then
  j.file:close();j.file=nil
  self.rendered=j.path
  self.total_render_ms=(R.time_precise and (R.time_precise()-j.started)*1000 or 0)
  remember(self,j.key,{path=j.path,visual=j.visual})
  self.job=nil
 end
end
function M:tick()
 if not self.job then return false end
 local ok,err=pcall(render_step,self)
 if not ok then
  cleanup_job(self)
  self.error=tostring(err)
  return false
 end
 return self.job==nil
end
function M:close()
 if self.closed then return end
 self:invalidate()
 self.closed=true
end
return M
