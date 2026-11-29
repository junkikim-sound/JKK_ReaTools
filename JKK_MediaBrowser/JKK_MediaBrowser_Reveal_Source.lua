-- @noindex
-- JKK Media Browser | REAPER Action: Reveal Selected Item Source
-- Register THIS short-lived script in REAPER's Main Action List.
-- Select an Arrange item and run the action. REAPER project data is read-only.
local r=reaper
if reaper.defer then reaper.defer(function() end) end
local source=debug.getinfo(1,'S').source or ''
local file=source:match('^@(.+)$')
local dir=file and file:match('^(.*)[/\\][^/\\]+$')
local function warn(message)
  if type(r.ShowMessageBox)=='function' then
    r.ShowMessageBox(tostring(message),'JKK Media Browser - Source Reveal',0)
  end
end
if not dir then warn('Could not locate the JKK Media Browser folder.');return end
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, (dir .. "/../JKK_Shared/Modules/") .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared)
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
package.path=dir..'/?.lua;'..dir..'/?/init.lua;'..package.path
local ok,bridge=pcall(require,'ui.shell.resident_bridge')
if not ok then warn('Could not load Resident bridge: '..tostring(bridge));return end
local item=r.GetSelectedMediaItem and r.GetSelectedMediaItem(0,0)
if not item then warn('Select one REAPER Arrange item first.');return end
local take=r.GetActiveTake and r.GetActiveTake(item)
if not take then warn('The selected item has no active take.');return end
local src=r.GetMediaItemTake_Source and r.GetMediaItemTake_Source(take)
if not src then warn('Could not read the active take media source.');return end
if type(r.TakeIsMIDI)=='function' and r.TakeIsMIDI(take) then
  warn('Source Reveal currently supports audio takes only.');return
end
-- Resolve SECTION/REVERSE wrappers for exact file-path matching, while
-- conservatively declining to invent the root-file time mapping.
local root=src
local wrapped=false
if type(r.GetMediaSourceParent)=='function' then
  for _=1,12 do
    local parent=r.GetMediaSourceParent(root)
    if not parent or parent==root then break end
    root=parent
    wrapped=true
  end
end
local path=r.GetMediaSourceFileName and r.GetMediaSourceFileName(root) or ''
if type(path)~='string' or path=='' then
  warn('This item does not reference a standalone audio file.');return
end
local source_type=type(r.GetMediaSourceType)=='function'
  and r.GetMediaSourceType(src,'') or nil
if type(source_type)=='string' and source_type~='' and source_type~='WAVE'
  and source_type~='FLAC' and source_type~='MP3' and source_type~='AIFF'
  and source_type~='WAVPACK' and source_type~='OGG' then
  -- Not an error; some native decoders use different type names. The file
  -- path still matches correctly. Only wrappers invalidate timing assumptions.
  if source_type=='SECTION' or source_type=='REVERSE' then wrapped=true end
end
local offset=tonumber(r.GetMediaItemTakeInfo_Value(take,'D_STARTOFFS')) or 0
local rate=tonumber(r.GetMediaItemTakeInfo_Value(take,'D_PLAYRATE')) or 1
local length=tonumber(r.GetMediaItemInfo_Value(item,'D_LENGTH')) or 0
local start,finish,notice=nil,nil,nil
local source_length,qn=nil,false
if type(r.GetMediaSourceLength)=='function' then
  source_length,qn=r.GetMediaSourceLength(root)
end
source_length=tonumber(source_length)
local stretched=type(r.GetTakeNumStretchMarkers)=='function'
  and (tonumber(r.GetTakeNumStretchMarkers(take)) or 0)>0
if wrapped then
  notice='Wrapped media source: original file shown; edited range not mapped.'
elseif stretched then
  notice='Stretch markers: original file shown; edited range not mapped.'
elseif length<=0 or rate<=0 then
  notice='Source range unavailable; previewing original file.'
else
  start=math.max(0,offset)
  local span=length*rate
  finish=start+span
  local looping=type(r.GetMediaItemInfo_Value)=='function'
    and (tonumber(r.GetMediaItemInfo_Value(item,'B_LOOPSRC')) or 0)~=0
  if source_length and source_length>0 and not qn then
    if looping then
      start=start%source_length
      finish=start+span
      if span>=source_length or finish>source_length then
        finish=source_length
        notice='Looped item: previewing its first continuous source segment.'
      end
    else
      start=math.min(start,source_length)
      finish=math.min(finish,source_length)
    end
  end
  if finish-start<0.005 then
    start,finish=nil,nil
    notice='Source range too short; previewing original file.'
  end
end
local payload={path=path,start=start,finish=finish,notice=notice}
local launched,reason=bridge.launch(r,dir..'/JKK_MediaBrowser_Core.lua',
  'reveal_source',payload)
if not launched then warn(reason) end
