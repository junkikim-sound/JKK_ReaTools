-- @noindex
-- JKK Media Browser | FULLY EXIT RESIDENT CORE (Phase 4)
-- Optional REAPER action: releases the in-memory search model on next defer.
if reaper.defer then reaper.defer(function() end) end
local source=debug.getinfo(1,'S').source or ''
local file=source:match('^@(.+)$')
local dir=file and file:match('^(.*)[/\\][^/\\]+$')
if not dir then return end
package.path=dir..'/?.lua;'..dir..'/?/init.lua;'..package.path
local ok,bridge=pcall(require,'ui.shell.resident_bridge')
if ok then bridge.request(reaper,'exit') end
