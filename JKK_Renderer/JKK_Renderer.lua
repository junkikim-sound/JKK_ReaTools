--========================================================
-- @description JKK Renderer
-- @author Junki Kim
-- @version 2.0.11
-- @changelog
--   [EN] Stage 2 performance optimization: index parent folder items by track in GetFilteredRenderItems to eliminate O(N*F) parent traversal, and add a bounded width cache to SmartShortenPath.
--   [KR] 2단계 성능 최적화: GetFilteredRenderItems의 폴더 트랙 부모 탐색을 트랙별 인덱스 기반으로 O(N) 최적화하고, SmartShortenPath에 너비별 캐시를 추가했습니다.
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
