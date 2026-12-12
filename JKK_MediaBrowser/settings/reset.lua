-- @noindex
-- JKK Media Browser: explicit, opt-in selective reset of PRIVATE user settings.
-- This module NEVER touches databases/, database backups, WAV, .reapeaks,
-- .jkksp or the separate REAPER resource Cache Registry.
-- Requests are staged while the browser runs and applied at NEXT startup,
-- before Session.persist and BrowserModel can read/write settings.
-- JKK_STUB_V1
return {}
