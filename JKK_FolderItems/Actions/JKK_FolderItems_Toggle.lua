--========================================================
-- @title JKK_FolderItems_Toggle
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
-- 마우스 아래 폴더(관리 폴더 아이템 / 폴더 트랙 Arrange 빈 공간 / 폴더 TCP)를 접기/펼치기
--  접기: 해당 폴더의 폴더 아이템별 독립 그룹
--  펼치기: 그룹 해제 후 여전히 접힌 하위 폴더 그룹을 즉시 재구성
-- 일반 MIDI 아이템: MIDI 에디터 / 오디오 아이템: ReaTools 열기 또는 포커스
-- 일반 트랙에서 Mouse Modifier 로 실행되면 백업된 원래 동작(검증된 action 만)으로 전달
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
