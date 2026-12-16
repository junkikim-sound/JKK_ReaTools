--========================================================
-- @title JKK_Visualizer
-- @author Junki Kim
-- @version 2.0.9
-- @changelog
--   [EN] Move the engine switcher out of the Visualizer Editor UI into the context menu ("Change new engine").
--   [KR] Visualizer Editor UI에서 엔진 전환 체크박스를 제거하고 컨텍스트 메뉴("Change new engine")로 일원화했습니다.
--   [EN] Remove duplicate "Open manual" item from the Visualizer context menu.
--   [KR] Visualizer 컨텍스트 메뉴에서 중복되던 "Open manual" 항목을 제거했습니다.
--   [EN] Prioritize JKK Monitor (Monitoring FX gmem) audio input in the native Visualizer engine so room-correction EQ after JKK Monitor is bypassed while maintaining smooth 60/120 FPS rendering, with automatic fallback to REAPER's hardware output hook.
--   [KR] 네이티브 Visualizer 엔진이 JKK Monitor(Monitoring FX gmem) 오디오 입력을 최우선으로 수신하도록 수정하여 룸 보정 EQ 등의 영향을 피하면서도 60/120 FPS 부드러운 렌더링을 유지하고, JKK Monitor가 없을 때만 하드웨어 출력 훅으로 자동 폴백하도록 개선했습니다.
--   [EN] Force-sync theme colors and font scale after opening or switching to the Native C++ engine, and add M/S 3rd-stage narrow-width LUFS label abbreviations.
--   [KR] 네이티브 C++ 엔진 실행·전환 직후 테마 색상과 폰트 크기를 강제 동기화해 소제목 표시를 구 엔진과 일치시키고, LUFS 초협폭 축약어(M/S) 단계를 추가했습니다.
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
