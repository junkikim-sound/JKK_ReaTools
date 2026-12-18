--========================================================
-- @description JKK Track Manager
-- @author Junki Kim
-- @version 2.0.4
-- @changelog
--   [EN] Respect JKK Settings language in ReaPack-missing fallback notices across TrackManager scripts
--   [KR] TrackManager 스크립트들의 ReaPack 미설치 안내 문구가 JKK Settings 언어 설정을 따르도록 수정
-- @provides
--   [main] Actions/JKK_TrackManager_Open.lua
--   [main] Actions/JKK_TrackManager_TrackActivation.lua
--   [nomain] Modules/JKK_TrackManager_Core.lua
--   [nomain] Modules/JKK_TrackManager_UI.lua
-- @about
--   Install JKK Shared alongside this package.
--========================================================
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
