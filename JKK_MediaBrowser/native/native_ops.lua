-- @noindex
-- Lua bridge for JKK_SQLite v2.0+ native C++ background workers:
--   - JKK_Scan_*   : recursive media scan, batch metadata extraction, cache scan/inventory, library audit
--   - JKK_FileOp_* : background streaming WAV/RF64/BW64 assembly (tag write & sausage merge)
--   - JKK_Spec_*   : direct C++ JKKSP02 cache I/O & reaper_array RGBA lattice pixel renderer
-- All helpers degrade cleanly when an older DLL without these APIs is installed.
-- JKK_STUB_V1
return {}
