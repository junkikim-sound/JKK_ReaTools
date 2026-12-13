-- @noindex
-- Part of the JKK Actions package.
-- MIDI CC Lane Selection (background toggle)
-- Setup: MIDI CC lane / left click-drag / Default = Marquee select CC.
-- Run once from the Main action list to enable; run again to stop.
-- Requires SWS and js_ReaScriptAPI. Does not change mouse preferences.
-- Plain left click: deselect events. Plain left drag: keep only events in
-- the starting lane. Cleanup occurs AFTER release, not during the marquee.
-- Modifier gestures, inline editors, and data-changing gestures are ignored.
-- CC lane hit-testing in SWS includes points/segments: click-only gestures
-- there can also deselect. Existing CC-event/segment editing modifiers are
-- not replaced; gestures that change MIDI data are left alone.
-- JKK_STUB_V1
local _s = (debug.getinfo(1, 'S').source or ''):match('^@(.+)')
local _root = _s and _s:match('^(.*)[/\\]JKK_[^/\\]+[/\\]')
local _default = reaper.GetResourcePath() .. '/Scripts/JKK_ReaTools'
local _module = '/JKK_Shared/Modules/JKK_License.lua'
local _ok, _lic = pcall(dofile, (_root or _default) .. _module)
if not _ok and _root and _root ~= _default then
  _ok, _lic = pcall(dofile, _default .. _module)
end
if _ok and type(_lic) == 'table' and type(_lic.handle_stub_launch) == 'function' then
  return _lic.handle_stub_launch(_s)
end
reaper.ShowMessageBox(
  'JKK ReaTools 라이선스 인증이 필요합니다.\n'
  .. 'ReaPack에서 JKK Shared를 최신 버전으로 설치한 뒤 다시 실행해 주세요.\n'
  .. '문의: junkikim.sound@gmail.com',
  'JKK ReaTools', 0
)
