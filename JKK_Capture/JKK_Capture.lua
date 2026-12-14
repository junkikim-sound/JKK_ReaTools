-- @description JKK Capture
-- @author Junki Kim
-- @version 2.0.3
-- @changelog
--   [EN] Remove legacy JKK_Capture.jsfx from package provides; use unified JKK Monitor.
--   [KR] 구형 JKK_Capture.jsfx를 패키지 제공 목록에서 제거하고 통합 JKK Monitor를 사용하도록 정리했습니다.
--   [EN] Find JKK Shared correctly on first launch from nested ReaPack folders.
--   [KR] ReaPack 설치 폴더가 중첩된 경우에도 첫 실행 시 JKK Shared를 올바르게 찾습니다.
-- @provides
--   [nomain] Modules/capture_buffer.lua
--   [nomain] Modules/capture_orientation.lua
--   [nomain] Modules/capture_particles.lua
--   [nomain] Modules/capture_style.lua
--   [nomain] Modules/capture_view.lua
-- @about
--   Retrospective stereo capture from REAPER Monitoring FX.
--   Install JKK Shared and ReaImGui alongside this package.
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
