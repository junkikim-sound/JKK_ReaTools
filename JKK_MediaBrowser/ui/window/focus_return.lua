-- @noindex
-- Event-based, one-shot focus return for the MAIN JKK browser on Windows.
--  (1) JKK main -> external app -> REAPER main: restore JKK main once.
--  (2) Closing a JKK auxiliary: restore JKK main once.
--  (3) Clicking REAPER/Arrange directly: never take focus back.
-- No native window enumeration or Z-order changes in the per-frame poll.
-- JKK_STUB_V1
return {}
