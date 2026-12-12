--========================================================
-- @description JKK Folder Items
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
--   [main] Actions/JKK_FolderItems_Create.lua
--   [main] Actions/JKK_FolderItems_GroupTracks.lua
--   [main] Actions/JKK_FolderItems_Toggle.lua
--   [nomain] Modules/JKK_FolderItems_Core.lua
-- @about
--   Install JKK Shared alongside this package.
-- JKK Folder Items Toggle 을 Mouse Modifier(더블클릭)에 등록/복원하는 설정 창
--  - 창을 여는 것만으로는 어떤 Mouse Modifier 도 바꾸지 않는다.
--  - 원래 값은 ExtState(JKK_FolderItems_Setup)에 context+flag 별로 백업, read-back 검증
--========================================================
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
