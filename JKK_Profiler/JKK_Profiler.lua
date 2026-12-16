-- @description JKK Profiler
-- @version 2.0.3
-- @changelog
--   [EN] Add JKK Profiler tracking for JKK Settings, JKK License Activate, JKK Actions (MIDI CC Lane), JKK FFmpeg Setup, and JKK Profiler itself; fix sub-tick timestamp tolerance so JKK Home and switched native/Lua engines report reliably.
--   [KR] JKK Settings, 라이선스 인증, JKK Actions(MIDI CC Lane), JKK FFmpeg Setup 및 JKK Profiler 자체를 분석 대상에 추가하고, JKK Home 및 네이티브/Lua 엔진 전환 시 안정적으로 측정되도록 개선했습니다.
-- @provides
--   [nomain] process_sampler.ps1
--   [nomain] profiler_metrics.lua
-- @author Junki Kim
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
