--========================================================
-- @description JKK ReaTools
-- @author Junki Kim
-- @version 2.0.6
-- @changelog
--   [EN] Remove the '(running: click to close)' suffix from Launcher button tooltips so only the script name is shown.
--   [KR] 런처 버튼 툴팁에서 '(running: click to close)' 문구를 제거해 스크립트 이름만 깔끔하게 표시하도록 수정했습니다.
-- @provides
--   [main] Actions/JKK_ReaTools_Split Dyn.lua
--   [main] Actions/JKK_ReaTools_Split & Takes.lua
--   [main] Actions/JKK_ReaTools_Split Grid.lua
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_GlobalSampler.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Home.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Loopmaker.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_MediaBrowser.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Note.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Profiler.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_ProjectDirectory.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_ProjectFolder.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Renamer.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Renderer.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Search.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Setting.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Theme.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_TrackManager.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Variator.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Visualizer.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_XYPad.png
--   [nomain] Modules/JKK_ReaTools_Launcher.lua
--   [nomain] Modules/JKK_ReaTools_NEW_ColorPaletteLite.lua
--   [nomain] Modules/JKK_ReaTools_NEW_ItemTool.lua
--   [nomain] Modules/JKK_ReaTools_NEW_RenamerLite.lua
--   [nomain] Modules/JKK_ReaTools_NEW_TrackTool.lua
--   [nomain] Modules/JKK_TakeMarker_Peaks.lua
-- @about
--   Install JKK Shared alongside this package.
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
