-- @noindex
local R = reaper
local dir = debug.getinfo(1,'S').source:sub(2):match('^(.+[/\\])')
local Video = dofile(dir..'JKK_Renderer_Video.lua')
local M = {}
local names={'avcodec-63.dll','avdevice-63.dll','avfilter-12.dll','avformat-63.dll','avutil-61.dll','swresample-7.dll','swscale-10.dll'}
local plugins=R.GetResourcePath()..'/UserPlugins/'
local record=plugins..'JKK_FFmpeg/'
local function read(path)
  local f=io.open(path,'rb'); if not f then return '' end
  local s=f:read('*a'); f:close(); return s
end
local function write(path,s)
  local f,err=io.open(path,'wb'); if not f then return nil,err end
  f:write(s); f:close(); return true
end
local function fingerprint()
  local parts={R.GetAppVersion(),R.GetResourcePath()}
  for _,name in ipairs(names) do
    local f=io.open(plugins..name,'rb')
    if f then
      parts[#parts+1]=name..':'..f:seek('end')
      -- Hash every byte, rather than accepting the same filename/size as proof.
      f:seek('set'); local hash=0xcbf29ce484222325
      while true do
        local block=f:read(65536); if not block then break end
        for i=1,#block do hash=(hash ~ block:byte(i))*0x100000001b3 end
      end
      parts[#parts+1]=string.format('%x',hash); f:close()
    else parts[#parts+1]='missing:'..name end
  end
  return table.concat(parts,'|')
end
local checked, cache
function M.supported()
  local major,minor=R.GetAppVersion():match('^(%d+)%.(%d+)')
  return R.GetOS()=='Win64' and os.getenv('PROCESSOR_ARCHITECTURE')=='AMD64'
    and major and (tonumber(major)>7 or (tonumber(major)==7 and tonumber(minor)>=80))
end
function M.status(refresh)
  local now=R.time_precise()
  if not refresh and cache and now-(checked or 0)<1 then return cache end
  local state,message,heartbeat=read(record..'state.txt'):match('^([^\r\n]+)\r?\n([^\r\n]*)\r?\n?(%d*)')
  local busy=state and ({CHECKING=true,DOWNLOADING=true,VERIFYING=true,EXTRACTING=true,INSTALLING=true})[state]
  if busy and tonumber(heartbeat) and os.time()-tonumber(heartbeat)>900 then
    state,message,busy='ERROR','Installer stopped responding. Retry or inspect UserPlugins/JKK_FFmpeg/journal.json.',false
  end
  local count,any=0,false
  for i=0,100000 do
    local name=R.EnumerateFiles(plugins,i); if not name then break end
    if name:match('^avcodec%-%d+%.dll$') then any=true end
  end
  for _,name in ipairs(names) do if R.file_exists(plugins..name) then count=count+1 end end
  cache={state=state,message=message or '',busy=busy==true,count=count,any=any,supported=M.supported(),destination=plugins}
  -- A launch attempt is not an installation. In particular, PowerShell can
  -- refuse the worker before it downloads or writes a single library.
  if state=='ERROR' then
    R.SetExtState('JKK_FFmpeg','install_started','0',false)
  end
  if not cache.state then
    cache.state=any and 'EXISTING_UNVERIFIED' or 'NOT_INSTALLED'
    cache.message=any and 'Existing libraries found. Run Check rendering.' or 'FFmpeg Full Shared libraries are not installed.'
  end
  if count==#names and not busy then
    if state=='RESTART_REQUIRED' and R.GetExtState('JKK_FFmpeg','install_started')=='1' then
      cache.state='RESTART_REQUIRED'
      cache.message='Libraries installed. Save your projects and restart REAPER.'
    else
      cache.state='LIBRARIES_DETECTED'
      cache.message='FFmpeg 9.1 libraries detected.'
    end
  end
  if R.file_exists(record..'journal.json') and not busy then
    cache.state='RECOVERY_REQUIRED'
    cache.message='Interrupted install: inspect UserPlugins/JKK_FFmpeg/journal.json. Existing files will not be overwritten.'
  end
  if not cache.supported and not busy then cache.message='Automatic setup requires Windows x64 and REAPER 7.80+.' end
  checked=now
  return cache
end
function M.cancel() R.RecursiveCreateDirectory(record,0); return write(record..'cancel','cancel') end
local function psquote(s) return "'"..s:gsub("'","''").."'" end
function M.install(reinstall)
  local s=M.status(true)
  if not s.supported then return nil,s.message end
  if s.busy then return nil,'An installation is already running. If it was interrupted, check diagnostics before retrying.' end
  if (s.any or s.count>0) and not reinstall then return nil,'FFmpeg libraries are already installed.' end
  if R.file_exists(record..'journal.json') then return nil,'Interrupted installation: inspect UserPlugins/JKK_FFmpeg/journal.json before retrying.' end
  R.RecursiveCreateDirectory(record,0)
  local major,minor=R.GetAppVersion():match('^(%d+)%.(%d+)')
  local ps=(os.getenv('SystemRoot') or 'C:/Windows')..'/System32/WindowsPowerShell/v1.0/powershell.exe'
  local command="try { & "..psquote(dir..'install_ffmpeg_windows.ps1')..' -ResourcePath '..psquote(R.GetResourcePath())..' -ReaperMajor '..major..' -ReaperMinor '..minor
    ..(reinstall and ' -Reinstall' or '')
    .." } catch { [IO.File]::WriteAllText("..psquote(record..'state.txt')..", ('ERROR'+[char]10+$_.Exception.Message), [Text.UTF8Encoding]::new($false)) }"
  local utf16={}
  for _,c in utf8.codes(command) do
    if c<0x10000 then utf16[#utf16+1]=string.pack('<I2',c)
    else c=c-0x10000; utf16[#utf16+1]=string.pack('<I2I2',0xd800+(c>>10),0xdc00+(c&1023)) end
  end
  -- Publish the launch state before spawning: another setup window must not
  -- start a second worker while PowerShell is initializing.
  local written,err=write(record..'state.txt','CHECKING\nStarting installer...\n'..os.time())
  if not written then return nil,'Could not write installer status: '..tostring(err) end
  local result=R.ExecProcess('"'..ps..'" -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand '..Video.encode(table.concat(utf16)),-2)
  if not result or tostring(result):match('^%-') then
    write(record..'state.txt','ERROR\nCould not start PowerShell. Check your computer policy.\n'..os.time())
    return nil,'Could not start PowerShell. Check your computer policy.'
  end
  R.SetExtState('JKK_FFmpeg','install_started','1',false)
  checked=nil;cache=nil
  return true
end

-- Actual REAPER encoding check. Uses a disposable project TAB, with its own
-- generated image/audio; never changes tracks or render settings in the user's project.
-- The host calls this between ImGui frames because REAPER's renderer is modal.
function M.verify()
  local s=M.status(true)
  if s.busy then return nil,'Wait for installation to finish.' end
  if s.state=='RESTART_REQUIRED' then return nil,'Save your projects and restart REAPER before checking rendering.' end
  if not s.supported or s.count~=#names then return nil,'Install the supported FFmpeg libraries before checking rendering.' end
  if R.GetPlayState()~=0 then return nil,'Stop playback/recording before checking rendering.' end
  local original=R.EnumProjects(-1)
  local before={}; local i=0
  while true do local p=R.EnumProjects(i); if not p then break end; before[p]=true;i=i+1 end
  local work=(os.getenv('TEMP') or R.GetResourcePath())..'/JKK_FFmpeg_Check_'..R.genGuid():gsub('[^%w]','')
  R.RecursiveCreateDirectory(work,0)
  local files={work..'/image.bmp',work..'/tone.wav',work..'/check.mp4',work..'/check.mov',work..'/empty.rpp'}
  local created
  local ok,result=xpcall(function()
    -- 64x64 RGB bitmap and quarter-second stereo PCM sine.
    local pixels={}
    for y=0,63 do for x=0,63 do pixels[#pixels+1]=string.char(x*4,y*4,128) end end
    local bmp='BM'..string.pack('<I4I4I4',54+12288,0,54)..string.pack('<I4i4i4I2I2I4I4i4i4I4I4',40,64,64,1,24,0,12288,0,0,0,0)..table.concat(pixels)
    assert(write(files[1],bmp))
    local samples={};for n=0,11999 do local v=math.floor(math.sin(n*2*math.pi*440/48000)*2000);samples[#samples+1]=string.pack('<i2i2',v,v) end
    local pcm=table.concat(samples)
    assert(write(files[2],'RIFF'..string.pack('<I4',36+#pcm)..'WAVEfmt '..string.pack('<I4I2I2I4I4I2I2',16,1,2,48000,192000,4,16)..'data'..string.pack('<I4',#pcm)..pcm))
    assert(write(files[5],'<REAPER_PROJECT 0.1 7.86 0\n>\n'))
    R.Main_OnCommand(40859,0) -- New project tab
    created=R.EnumProjects(-1)
    assert(created~=original and not before[created],'Could not open a disposable project tab.')
    R.Main_openProject('noprompt:'..files[5]) -- discard only this new tab's default template
    R.InsertMedia(files[1],1); R.InsertMedia(files[2],1)
    R.GetSetProjectInfo(created,'RENDER_SETTINGS',0,true)
    R.GetSetProjectInfo(created,'RENDER_BOUNDSFLAG',0,true)
    R.GetSetProjectInfo(created,'RENDER_STARTPOS',0,true)
    R.GetSetProjectInfo(created,'RENDER_ENDPOS',0.25,true)
    R.GetSetProjectInfo(created,'RENDER_TAILFLAG',0,true)
    R.GetSetProjectInfo(created,'RENDER_SRATE',48000,true)
    R.GetSetProjectInfo(created,'RENDER_CHANNELS',2,true)
    R.GetSetProjectInfo(created,'RENDER_NORMALIZE',0,true)
    R.GetSetProjectInfo(created,'RENDER_ADDTOPROJ',0,true)
    R.GetSetProjectInfo(created,'RENDER_DITHER',0,true)
    R.GetSetProjectInfo_String(created,'RENDER_FILE',work,true)
    R.GetSetProjectInfo_String(created,'RENDER_PATTERN','check',true)
    R.GetSetProjectInfo_String(created,'RENDER_FORMAT2','',true)
    for _,idx in ipairs({6,7}) do
      local fmt,err=Video.build({format_idx=idx,vid_quality=1},64,64,24,R)
      assert(fmt,err)
      R.GetSetProjectInfo_String(created,'RENDER_FORMAT',fmt,true)
      R.Main_OnCommand(42230,0)
      local data=read(work..'/check.'..Video.extension(idx))
      assert(#data>100 and data:find('mdat',1,true),'Test render failed or was cancelled.')
      if idx==6 then
        assert(data:find('ftyp',1,true) and data:find('avc1',1,true) and data:find('mp4a',1,true),'Expected H.264/AAC MP4 output was not produced.')
      else
        assert(data:find('jpeg',1,true) and (data:find('in24',1,true) or data:find('lpcm',1,true)),'Expected MJPEG / 24-bit PCM MOV output was not produced.')
      end
    end
    return fingerprint()
  end,debug.traceback)
  local cleanup_ok,cleanup_err=pcall(function()
    if created and not before[created] then
      R.SelectProjectInstance(created)
      -- Reload the generated empty project to discard test changes without a save prompt.
      R.Main_openProject('noprompt:'..files[5])
      R.Main_OnCommand(40860,0) -- Close current project tab
      for n=0,1000 do local p=R.EnumProjects(n); if not p then break end; assert(p~=created,'Could not close test tab.') end
    end
  end)
  R.SelectProjectInstance(original)
  if not cleanup_ok then return nil,'Test project cleanup failed: '..tostring(cleanup_err)..' Test files retained at '..work end
  -- Exact generated filenames only. No recursive project-directory cleanup.
  for _,path in ipairs(files) do os.remove(path);os.remove(path..'.reapeaks') end
  os.remove(work..'/empty.rpp-bak')
  if ok then
    R.SetExtState('JKK_FFmpeg','verified',result,true)
    return true,'REAPER test passed: H.264/AAC MP4 and MJPEG/24-bit PCM MOV.'
  end
  R.DeleteExtState('JKK_FFmpeg','verified',true)
  return nil,tostring(result)
end
local verified_this_run
function M.ready(refresh)
  if refresh or verified_this_run==nil then
    local stored=R.GetExtState('JKK_FFmpeg','verified')
    verified_this_run=stored~='' and stored==fingerprint()
  end
  return verified_this_run
end
function M.preflight()
  local s=M.status(true)
  if s.busy then return nil,'Wait for FFmpeg installation to finish.' end
  if s.state=='RECOVERY_REQUIRED' then return nil,s.message end
  if s.state=='RESTART_REQUIRED' then return nil,'Save your projects and restart REAPER to load the installed libraries.' end
  if s.count~=#names then return nil,'Required FFmpeg 9.1 libraries are missing. Open FFmpeg Setup / Check.' end
  if not s.supported then return nil,'FFmpeg 9.1 rendering requires Windows x64 and REAPER 7.80+.' end
  return true
end
return M
