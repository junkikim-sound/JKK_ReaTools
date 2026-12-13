-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Toggle Unified Snap
--
--   Why two actions exist in the first place
--   ----------------------------------------
--   REAPER routes a keystroke to the action *section* that owns the focused
--   window. The arrange view uses the Main section, the MIDI editor uses
--   section 32060. They are genuinely two different switches:
--
--     arrange : Main section, action 1157 "Options: Toggle snapping"
--               -> project setting (projshowgrid bit &256), saved in the RPP
--     MIDI    : section 32060, action 1014 "View: Toggle snap to grid"
--               -> state of the MIDI editor window, no config variable
--
--   There is no single "snap" flag to flip, and no notification when either
--   one changes. So the only reliable way to link them is to be the action
--   that both windows run.
--
--   How to use it
--   -------------
--   This script is registered in the Main section AND in the MIDI Editor
--   section (see @provides in JKK_Actions.lua). Bind it to the same shortcut
--   in both sections - and put it on both toolbars in place of the stock
--   snap buttons - and snapping behaves like one switch no matter which
--   window has focus.
--
--   Whichever section the script runs in acts as the master: its snap state
--   is flipped, and the other side is forced to match. Even if the two were
--   out of sync, one press lines them up.
--
--   To also catch changes made with the *stock* snap buttons, run the
--   companion script "JKK_Actions_Sync Snap.lua" in the background.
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
