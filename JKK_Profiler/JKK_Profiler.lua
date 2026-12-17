-- @description JKK Profiler
-- @version 2.0.4
-- @changelog
--   [EN] Prevent outer window scrollbars from flickering while moving JKK Profiler (only the inner Script/CPU table scrolls).
--   [KR] Profiler 창을 이동할 때 외곽 윈도우 오른쪽에 스크롤바가 생겼다 사라지는 문제를 수정했습니다(내부 테이블만 스크롤).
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
