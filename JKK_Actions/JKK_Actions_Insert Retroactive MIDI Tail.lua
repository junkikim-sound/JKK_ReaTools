-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Insert Retroactive MIDI Tail
--
--   The stock action 40686 "MIDI: Insert recent retroactively recorded MIDI
--   for armed tracks" drops the whole retroactive buffer on the timeline. If
--   you have been noodling for minutes, the part you actually want is at the
--   far right end and you have to go hunting for it.
--
--   This action runs 40686, trims the new items so only the last N seconds
--   are visible (15 by default), and moves them so they START at the edit
--   cursor. When several tracks are armed they are shifted together, so
--   their relative timing is kept.
--
--   Nothing is lost. A REAPER MIDI take is a window onto its source: the
--   item's POSITION/LENGTH/SOFFS decide what you see, while the source keeps
--   the complete event list. Trimming an item edge hides notes, it does not
--   delete them - exactly like Ableton's clip edges. So you can drag the
--   item's LEFT edge back out at any time and the earlier playing reappears,
--   as far back as the buffer went.
--
--   The trim is done with the stock action 41305 "Item edit: Trim left edge
--   of item to edit cursor" rather than by writing POSITION/SOFFS by hand,
--   so the result is byte-for-byte what dragging the edge yourself produces.
--   (MIDI takes store SOFFS with an extra field; letting REAPER do it avoids
--   any guesswork.)
--
--   Caveat: keep Preferences -> Media -> MIDI set so MIDI items are NOT
--   trimmed on split/edit, otherwise REAPER really does discard the hidden
--   events and there is nothing left to pull back out.
--
--   Tail length: edit TAIL_SECONDS below.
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
