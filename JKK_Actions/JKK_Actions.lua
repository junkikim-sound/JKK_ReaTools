-- @description JKK Actions
-- @author Junki Kim
-- @version 2.0.1
-- @changelog
--   [EN] Suite-wide performance optimizations across UI rendering, selection polling, search, and audio/DSP loops.
--   [EN] Resolved critical stability issues across JKK Monitor/Capture/Visualizer gmem sync, Renderer, Search, Renamer, and ReaTools.
--   [EN] Updated Windows x64 and macOS Universal native extensions and hardened license/update workflows.
--   [KR] UI 렌더링·선택 감지·검색·오디오/DSP 루프 전반의 성능 최적화 및 병목 해소.
--   [KR] JKK Monitor/Capture/Visualizer gmem 동기화, Renderer, Search, Renamer, ReaTools 핵심 버그 및 안정성 개선.
--   [KR] Windows x64 / macOS Universal 네이티브 확장 바이너리 갱신 및 라이선스·업데이트 흐름 안정화.
-- @provides
--   [main=main,midi_editor] JKK_Actions_Toggle Unified Snap.lua
--   [main] JKK_Actions_Sync Snap.lua
--   [main] JKK_Actions_Insert Retroactive MIDI Tail.lua
--   [main] JKK_Actions_Wheel Vertical Zoom.lua
--   [main] JKK_Actions_MIDI CC Lane Selection.lua
-- @about
--   A collection of small, single-purpose REAPER actions.
--   Each action is installed as its own entry in the Action List.
--
--   Running this script just lists the actions contained in the package.
-- JKK_STUB_V1
local _s = (debug.getinfo(1, 'S').source or ''):match('^@(.+)')
local _root = _s and _s:match('^(.-)[/\\]JKK_[^/\\]+[/\\]')
  or (reaper.GetResourcePath() .. '/Scripts/JKK_ReaTools')
local _ok, _lic = pcall(dofile, _root .. '/JKK_Shared/Modules/JKK_License.lua')
if _ok and type(_lic) == 'table' and type(_lic.handle_stub_launch) == 'function' then
  return _lic.handle_stub_launch(_s)
end
reaper.ShowMessageBox(
  'JKK ReaTools 라이선스 인증이 필요합니다.\n'
  .. 'ReaPack에서 JKK Shared를 최신 버전으로 설치한 뒤 다시 실행해 주세요.\n'
  .. '문의: junkikim.sound@gmail.com',
  'JKK ReaTools', 0
)
