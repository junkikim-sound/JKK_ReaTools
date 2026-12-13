--========================================================
-- @description JKK Renderer
-- @author Junki Kim
-- @version 2.0.2
-- @changelog
--   [EN] Find JKK Shared correctly on first launch from nested ReaPack folders.
--   [KR] ReaPack 설치 폴더가 중첩된 경우에도 첫 실행 시 JKK Shared를 올바르게 찾습니다.
-- @provides
--   [nomain] Modules/JKK_Renderer_Queue.lua
--   [main] JKK_FFmpeg_Setup.lua
--   [nomain] Modules/JKK_Renderer_Video.lua
--   [nomain] Modules/JKK_FFmpeg_Core.lua
--   [nomain] Modules/JKK_FFmpeg_Setup_UI.lua
--   [nomain] Modules/ffmpeg_manifest.json
--   [nomain] Modules/install_ffmpeg_windows.ps1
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
