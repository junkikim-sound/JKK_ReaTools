-- @description JKK Home
-- @author Junki Kim
-- @version 2.0.3
-- @changelog
--   [EN] Improve JKK Profiler compatibility and runtime metric cleanup when launching actions from JKK Home.
--   [KR] JKK Home 실행 및 종료 시 JKK Profiler가 정확히 분석할 수 있도록 런타임 메트릭 처리를 개선했습니다.
-- @provides
--   [nomain] Modules/Icons/Icon_Favorites_mini.png
--   [nomain] Modules/Icons/Icon_Search.png
--   [nomain] Modules/JKK_Home_Projects.lua
-- @about
--   Browse recent projects, project templates and folders, with JKK ReaTools project memos.
--   Install JKK Shared and ReaImGui 0.10 alongside this package.
--   Launcher workflow inspired by Project Launcher by Reapertips.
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
