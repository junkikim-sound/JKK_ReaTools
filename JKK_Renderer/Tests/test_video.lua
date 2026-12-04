-- @noindex
local dir=debug.getinfo(1,'S').source:sub(2):match('^(.+[/\\])')
local V=dofile(dir..'../Modules/JKK_Renderer_Video.lua')
local function expect(x,msg) assert(x,msg) end
expect(V.encode('hello')=='aGVsbG8=','Base64 padding')
expect(V.encode('')=='','Empty Base64')
expect(not V.is_video(5) and V.is_video(6) and V.is_video(7) and not V.is_video(8),'Only MP4/MOV')
expect(not V.is_ffmpeg({format_idx=6,vid_encoder='legacy'}),'Legacy preserved')
local mp4={format_idx=6,vid_encoder='ffmpeg',vid_quality=1}
local mov={format_idx=7,vid_quality=2}
local raw=V.raw(mp4,1920,1080,60)
local tag,container,video,vkbps,audio,akbps,w,h,fps,aspect,q,nextpos=string.unpack('<c4I4I4I4I4I4I4I4fI4I4',raw)
expect(tag=='PMFF' and container==3 and video==0 and audio==0,'QT/MOV/MP4 H264/AAC layout')
expect(w==1920 and h==1080 and fps==60 and aspect==1 and akbps==320,'Video dimensions/FPS/AAC')
expect(raw:sub(nextpos)=='\0codec=libx264 crf=16 preset=slow\0','Audio/video options order')
for quality,crf in ipairs({20,16,12}) do
  mp4.vid_quality=quality-1
  expect(V.raw(mp4,3840,2160,59.94):find('crf='..crf..' preset=slow',1,true),'CRF preset')
end
local m=V.raw(mov,2560,1440,25)
expect(string.unpack('<I4',m,9)==2 and string.unpack('<I4',m,17)==3,'MOV MJPEG/PCM24')
expect(string.unpack('<I4',m,41)==100 and m:sub(45)=='\0\0','MOV quality/options')
local fmt,err=V.build(mp4,1920,1080,60,{PCM_Sink_GetExtension=function(data) expect(data:sub(1,4)=='PMFF');return 'avi' end})
expect(fmt==nil and err:find('container'),'Container mismatch blocked')
expect(V.build(mp4,1920,1080,60,{PCM_Sink_GetExtension=function() return '.mp4' end})~=nil,'MP4 host accepted')
expect(V.build(mov,1920,1080,60,{PCM_Sink_GetExtension=function() return 'mov' end})~=nil,'MOV host accepted')
print('PASS video configuration: Base64, MP4/MOV codec layout, CRF presets, host container validation, legacy selection')

local file=assert(io.open(dir..'../JKK_Renderer.lua','rb'));local source=file:read('*a');file:close()
local first=assert(source:find('local function Base64Encode',1,true))
local last=assert(source:find('local function GetRenderFormatExtension',first,true))
local get=assert(load(source:sub(first,last-1)..'\nreturn GetRenderFormatString','renderer_formats','t',setmetatable({
  Video=V,vid_sizes_w={3840,2560,1920,1024,640},vid_sizes_h={2160,1440,1080,720,480},vid_fps_vals={24,25,29.97,50,59.94,60}
},{__index=_G})))()
-- Golden bytes for the original Renderer's WMF pack (its first field is 8).
expect(get({format_idx=6,vid_encoder='legacy',vid_size_idx=2,vid_fps_idx=5})=='IEZNVwAAAAAAAAAACAAAAAAAAABAAQAAgAcAADgEAAAAAHBCAQAAAF8AAAAAAA==','Legacy WMF bytes unchanged')
expect(get({format_idx=0,bit_depth_idx=2})=='ZXZhdxgBAQ==','Existing WAV 24-bit fixture')
expect(get({format_idx=1,bit_depth_idx=1})=='ZmZpYRABAQ==','AIFF 16-bit fixture')
expect(get({format_idx=2,bit_depth_idx=1})=='Y2FsZhgAAAAFAAAA','FLAC 24-bit fixture')
expect(get({format_idx=3})=='bDNwbUABAAAAAAAACgAAAP////8EAAAAQAEAAAAAAAA=','MP3 320 CBR fixture')
expect(get({format_idx=4})=='SggO' and get({format_idx=5})=='vggo','Opus/Vorbis unchanged')
print('PASS regression: existing 6 audio formats and native Windows MP4 binary configuration preserved')

-- Core environment/installer checks without touching REAPER or UserPlugins.
local ext,files,commands={},{},{}
local resources=(os.getenv('TEMP') or '.')..'/JKK_FFmpeg_Unit'
reaper={
  GetResourcePath=function() return resources end,
  GetAppVersion=function() return '7.86/x64' end,
  GetOS=function() return 'Win64' end,
  time_precise=function() return 0 end,
  EnumerateFiles=function(_,i) return i==0 and files[1] or nil end,
  file_exists=function(path) for _,f in ipairs(files) do if path:sub(-#f)==f then return true end end;return false end,
  GetExtState=function(s,k) return ext[s..k] or '' end,
  SetExtState=function(s,k,v) ext[s..k]=v end,
  RecursiveCreateDirectory=function() end,
  ExecProcess=function(command,timeout) commands[#commands+1]=command;expect(timeout==-2,'Async worker');return '0' end,
}
local C=dofile(dir..'../Modules/JKK_FFmpeg_Core.lua')
expect(not C.preflight(),'Missing DLLs blocked')
files={'avcodec-63.dll','avdevice-63.dll','avfilter-12.dll','avformat-63.dll','avutil-61.dll','swresample-7.dll','swscale-10.dll'}
expect(C.preflight(),'Existing DLLs usable without mandatory test render')
expect(not C.install() and #commands==0,'Existing DLLs never overwritten')
ext.JKK_FFmpeginstall_started='1'
expect(C.preflight(),'A launch flag alone is not proof of a completed installation')
ext.JKK_FFmpeginstall_started=nil
reaper.GetAppVersion=function() return '7.79/x64' end
expect(not C.preflight(),'Old REAPER blocked')
reaper.GetAppVersion=function() return '7.8/x64' end
expect(not C.preflight(),'Version tuple: 7.8 is not 7.80')
reaper.GetAppVersion=function() return '7.86/x64' end
files={}
-- Virtual installer status file; never create folders in the actual resource path.
local real_open=io.open
local virtual={}
io.open=function(path,mode)
  if path:sub(1,#resources)==resources then
    if mode=='wb' then return {write=function(_,s) virtual[path]=s end,close=function() end} end
    if virtual[path] then return {read=function() return virtual[path] end,close=function() end} end
    return nil
  end
  return real_open(path,mode)
end
local status_path=resources..'/UserPlugins/JKK_FFmpeg/state.txt'
files={'avcodec-63.dll','avdevice-63.dll','avfilter-12.dll','avformat-63.dll','avutil-61.dll','swresample-7.dll','swscale-10.dll'}
virtual[status_path]='ERROR\nFile cannot be loaded because running scripts is disabled on this system.\n'
ext.JKK_FFmpeginstall_started='1'
expect(C.status(true).state=='LIBRARIES_DETECTED','Failed reinstall must not hide an existing complete installation')
expect(C.preflight(),'PowerShell failure does not block existing FFmpeg rendering')
expect(ext.JKK_FFmpeginstall_started=='0','Failed launch flag cleared')
virtual[status_path]='RESTART_REQUIRED\nInstalled successfully\n'
ext.JKK_FFmpeginstall_started='1'
expect(not C.preflight(),'Confirmed installation in this REAPER session requires restart')
ext.JKK_FFmpeginstall_started=nil
expect(C.preflight(),'Previous-session completed install is usable after restarting')
virtual[status_path]='ERROR\nPowerShell blocked\n'
files={'avcodec-63.dll'}
expect(C.status(true).state=='ERROR' and not C.preflight(),'Incomplete libraries still block rendering')
virtual[status_path]=nil
files={}
expect(C.install() and #commands==1,'Async install launch')
expect(not C.install() and #commands==1,'Launching state prevents duplicate worker')
virtual[resources..'/UserPlugins/JKK_FFmpeg/state.txt']=nil
files={'avcodec-63.dll','avdevice-63.dll','avfilter-12.dll','avformat-63.dll','avutil-61.dll','swresample-7.dll','swscale-10.dll'}
expect(C.install(true) and #commands==2,'Explicit preview reinstall can launch with existing DLLs')
expect(commands[2]~=commands[1],'Reinstall flag passed to encoded worker command')
expect(not commands[1]:find('ExecutionPolicy',1,true),'No security policy bypass')
expect(commands[1]:find('-EncodedCommand ',1,true),'Paths use encoded safe arguments')
io.open=real_open
print('PASS core checks: existing installation reuse, no overwrite, restart gating, version tuples, async safe launch')
