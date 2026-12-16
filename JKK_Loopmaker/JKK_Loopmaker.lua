--========================================================
-- @description JKK Loopmaker
-- @author Junki Kim
-- @version 2.0.3
-- @changelog
--   [EN] Fix an issue where newly created loop/sequence items inherited the original source item's GUID and were muted instead of the original source item.
--   [KR] 루프/시퀀스 생성 시 새 아이템이 원본 아이템의 GUID를 그대로 복제해 원본 대신 새 루프 아이템 일부가 뮤트되던 문제를 수정했습니다.
-- @about
--   Install JKK Shared alongside this package.
--   Requires ReaImGui 0.10 or newer.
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
