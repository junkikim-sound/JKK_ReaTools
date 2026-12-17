--========================================================
-- @description JKK Renderer
-- @author Junki Kim
-- @version 2.0.4
-- @changelog
--   [EN] Fix Open Folder after rendering falling back to Documents on Korean/Unicode paths or wildcard directories by encoding PowerShell commands in UTF-16LE Base64 and resolving $project/wildcard folders safely.
--   [KR] 렌더링 완료 후 한글/유니코드 경로 및 와일드카드 경로에서 문서(Documents) 폴더가 열리던 문제를 수정했습니다(PowerShell UTF-16LE Base64 인코딩 명령 적용 및 와일드카드 폴더 안전 해석).
--   [EN] Change JKK_FFmpeg_Setup.lua to [nomain] so it no longer clutters the Action List, and add JKK Profiler support to FFmpeg Setup.
--   [KR] JKK_FFmpeg_Setup.lua를 [nomain]으로 변경하여 액션 리스트에 노출되지 않도록 정리하고, FFmpeg Setup에 JKK Profiler 측정을 추가했습니다.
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
