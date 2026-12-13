--========================================================
-- @description JKK Folder Items
-- @author Junki Kim
-- @version 2.0.2
-- @changelog
--   [EN] Find JKK Shared correctly on first launch from nested ReaPack folders.
--   [KR] ReaPack 설치 폴더가 중첩된 경우에도 첫 실행 시 JKK Shared를 올바르게 찾습니다.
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
