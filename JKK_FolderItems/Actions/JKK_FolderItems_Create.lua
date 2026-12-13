--========================================================
-- @title JKK_FolderItems_Create
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
-- 선택된 폴더 트랙에만 폴더 아이템을 생성/갱신 (깊은 폴더부터)
-- 뮤트되지 않은 하위 아이템(하위 폴더 아이템 포함)의 시간 범위를 겹침 기준으로 병합하고,
-- 재사용할 수 있는 폴더 아이템은 위치와 길이를 맞추고, 남는 폴더 아이템은 삭제한다.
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
