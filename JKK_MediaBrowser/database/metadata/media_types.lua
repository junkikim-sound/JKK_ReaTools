-- @noindex
-- Single allowlist used for existing Media Explorer records and new source scans.
-- Excludes sidecars (XML, TXT, MD, CSV, JSON, images and cache files).
local M={}
local audio={
  wav=true,wave=true,bwf=true,rf64=true,w64=true,aif=true,aiff=true,aifc=true,
  flac=true,mp3=true,mp2=true,ogg=true,oga=true,opus=true,
  m4a=true,aac=true,alac=true,wma=true,wv=true,ape=true,caf=true,
  ac3=true,dts=true,dsf=true,dff=true,mid=true,midi=true,kar=true,
  snd=true,au=true,raw=true,pcm=true,
}
local video={
  mp4=true,m4v=true,mov=true,avi=true,mkv=true,webm=true,
  mpg=true,mpeg=true,m2v=true,mts=true,m2ts=true,ts=true,
  wmv=true,asf=true,flv=true,ogv=true,['3gp']=true,
}
M.audio=audio
M.video=video
function M.extension(path)
  return tostring(path or ''):lower():match('%.([^%.\\/]+)$') or ''
end
function M.is_media(path)
  local ext=M.extension(path)
  return audio[ext]==true or video[ext]==true
end
function M.is_video(path)
  return video[M.extension(path)]==true
end
return M
