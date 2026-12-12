-- @noindex
-- JKK spectrogram cache registry, phase 1.
-- Tracks successful JKKSP02 cache loads/saves/removals without scanning media
-- folders or changing source audio / REAPER .reapeaks / .ReaperFileList.
-- REAPER Lua has no built-in SQLite binding. This append-only journal is an
-- intentionally dependency-free, recoverable staging format. It is NOT SQLite.
-- The browser never reads this journal; only the opt-in inspector does.
-- JKK_STUB_V1
return {}
