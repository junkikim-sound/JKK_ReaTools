-- @description JKK Capture
-- @author Junki Kim
-- @version 2.0.7
-- @changelog
--   [EN] Keep unscanned selection range bounds unclamped to match native silence-padded export, and unify context menu layout with "Open manual" and "Change new engine".
--   [KR] 구 엔진에서도 미수신 선택 구간 길이가 잘리지 않도록 유지하고, 컨텍스트 메뉴에 "Open manual" 및 "Change new engine" 항목을 통일해 배치했습니다.
--   [EN] Prioritize JKK Monitor (Monitoring FX gmem) audio input in the native Capture engine so room-correction EQ after JKK Monitor is bypassed, with automatic fallback to REAPER's hardware output hook when JKK Monitor is inactive.
--   [KR] 네이티브 Capture 엔진이 JKK Monitor(Monitoring FX gmem) 오디오 입력을 최우선으로 수신하도록 수정하여 JKK Monitor 뒤에 걸린 룸 보정 EQ 등의 영향을 피하고, JKK Monitor가 없을 때만 하드웨어 출력 훅으로 자동 폴백하도록 개선했습니다.
--   [EN] Keep JKK Profiler callback metering active across Native C++ <-> ReaImGui engine switches, and remove legacy JKK_Capture.jsfx.
--   [KR] 네이티브 C++ ↔ ReaImGui 엔진 전환 시에도 JKK Profiler가 정상 감지하도록 콜백 측정을 유지하고, 불필요한 JKK_Capture.jsfx를 제거했습니다.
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
