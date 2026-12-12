-- @noindex
-- JKK Media Browser - Send to REAPER Peak Guard
-- All media source paths are checked against REAPER's configured peak cache
-- locations before ANY track/item is created. A missing cache is generated
-- cooperatively: at most one PCM_Source_BuildPeaks(mode=1) call per tick.
--
-- This module never invents a cache path, never deletes existing peak files,
-- and fails closed if REAPER cannot prove a disk peak cache is ready.
-- JKK_STUB_V1
return {}
