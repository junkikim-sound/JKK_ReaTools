--========================================================
-- @title JKK_FolderItems_GroupTracks
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
-- 선택된 트랙들을 새 상위(폴더) 트랙 하나로 묶는다.
--  * 새 폴더 트랙은 선택된 트랙 중 가장 위에 있는 트랙 자리(같은 계층)에 만들어진다.
--  * 선택된 트랙이 폴더라면 그 하위 트랙들도 함께 옮겨진다.
--  * 선택이 떨어져 있어도(사이에 다른 트랙이 있어도) 선택된 것만 모아서 묶는다.
--  * 끝나면 새 폴더 트랙만 선택된 상태가 된다. Undo 1회로 되돌릴 수 있다.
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
