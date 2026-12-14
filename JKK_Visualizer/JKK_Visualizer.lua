--========================================================
-- @title JKK_Visualizer
-- @author Junki Kim
-- @version 2.0.3
-- @changelog
--   [EN] Remove legacy JKK_Visualizer.jsfx from package provides; use unified JKK Monitor.
--   [KR] 구형 JKK_Visualizer.jsfx를 패키지 제공 목록에서 제거하고 통합 JKK Monitor를 사용하도록 정리했습니다.
--   [EN] Speed up LUFS item coverage checks, improve module label contrast, and keep the manual accessible in the dock.
--   [KR] LUFS 자동 리셋의 아이템 범위 조회와 모듈 이름 가독성을 개선하고 도킹 상태에서 매뉴얼을 열 수 있습니다.
--   [EN] Find JKK Shared correctly on first launch from nested ReaPack folders.
--   [KR] ReaPack 설치 폴더가 중첩된 경우에도 첫 실행 시 JKK Shared를 올바르게 찾습니다.
-- @provides
--   [nomain] visualizer_theme.lua
--   [nomain] visualizer_canvas.lua
--   [nomain] visualizer_window.lua
--   [nomain] visualizer_livingfluid.lua
--   [nomain] JKK_Visualizer Editor.lua
--   [nomain] LOGO.png
-- @about
--   Requires JKK Shared 1.2.7 or newer for theme profiles and JKK Monitor.
--   Open Visualizer Editor from the Visualizer context menu.
--   Requires ReaImGui 0.10 or newer.
-- Huge thanks to Tobokegao (Japan) for helping update (to6okegao@gmail.com)
-- he helped some features(lighter Editor saving, Target FPS setting, Low CPU Mode)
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
