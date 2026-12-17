--========================================================
-- @description JKK Renderer
-- @author Junki Kim
-- @version 2.0.9
-- @changelog
--   [EN] Add horizontal column padding between File Name, Sample Rate, and Channels in the render preview file list so long filenames stay cleanly separated.
--   [KR] 렌더 미리보기 파일 목록에서 파일명·샘플레이트·채널 열 사이에 가로 여백(CellPadding)을 추가해 긴 파일명도 가독성 있게 구분되도록 개선했습니다.
-- @provides
--   [nomain] Modules/JKK_Renderer_Queue.lua
--   [nomain] JKK_FFmpeg_Setup.lua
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
