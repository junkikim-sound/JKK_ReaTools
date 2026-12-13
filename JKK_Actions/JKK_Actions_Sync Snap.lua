-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Sync Snap (background)
--
--   Does two jobs, both of which need a watcher because REAPER sends no
--   notification when a snap setting changes:
--
--   1. Keeps the two snap switches linked.
--        arrange : Main section, action 1157 "Options: Toggle snapping"
--                  -> project setting (projshowgrid bit &256)
--        MIDI    : section 32060, action 1014 "View: Toggle snap to grid"
--                  -> state of the MIDI editor window
--      Change either one, by any means, and the other follows.
--
--   2. Keeps every toolbar button bound to "JKK_Actions_Toggle Unified Snap"
--      lit correctly - in every section it is registered in.
--
--      A one-shot script cannot keep its own toggle state reliably: REAPER
--      may clear it when the script ends, and the script only ever knows the
--      command ID of the section it just ran in, never the other one. So the
--      toggle state is owned here instead, re-asserted from the real snap
--      state on every poll. That is why the toolbar icons only animate while
--      this script is running - add it to JKK Startup to have it always on.
--
--   Run the action once to start, run it again to stop.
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
