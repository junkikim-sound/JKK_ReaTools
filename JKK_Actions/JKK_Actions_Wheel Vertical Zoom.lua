-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Wheel Vertical Zoom
--
--   In the Action List, select this script and add a shortcut for it by
--   holding Alt and turning the mouse wheel while REAPER waits for the key
--   combo. That binds Alt+Wheel globally (Main section), not tied to any
--   mouse-modifier context, so it works anywhere over the track panel or
--   arrange area. Scrolling up zooms the peaks display in, scrolling down
--   zooms it out, using REAPER's own "Peaks: Increase/decrease peaks
--   display zoom for project" actions. One wheel notch = one zoom step.
--
--   Flip INVERT below if you want the directions swapped.
--
--   SENSITIVITY sets how many zoom steps happen per wheel notch. 1
--   (default) is one step per notch. Above 1 (2, 3, ...) makes it LESS
--   sensitive: that many notches scrolled the same direction are needed
--   before it zooms once. Below 1 (0.5, 0.33, 0.25, ...) makes it MORE
--   sensitive: 0.5 fires two zoom steps per notch, 0.33 fires three, etc.
--   There's no negative setting - use a fraction instead to go more
--   sensitive than 1.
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
