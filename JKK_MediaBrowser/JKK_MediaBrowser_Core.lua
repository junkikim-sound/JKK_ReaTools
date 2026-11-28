-- @noindex
--[[
JKK Media Browser — ReaImGui 4-Zone UI + Audio Visualizer v2.8.57

Install the entire JKK_MediaBrowser folder in REAPER's Scripts directory.
Register JKK_MediaBrowser.lua (not this resident core) in REAPER Actions.
]]

local source = debug.getinfo(1, "S").source or ""
local script_path = source:match("^@(.+)$")
local script_dir = script_path and script_path:match("^(.*)[/\\][^/\\]+$")

if not script_dir then
  reaper.ShowMessageBox("Could not determine JKK Media Browser project folder.", "JKK Media Browser", 0)
  return
end

package.path = script_dir .. "/?.lua;" .. script_dir .. "/?/init.lua;" .. package.path

-- Claim one REAPER-session resident owner BEFORE loading the large UI tree.
-- Repeated actions must use JKK_MediaBrowser.lua, the user-facing
-- short-lived command sender. This resident core keeps its Lua tables in memory
-- while the UI is hidden; do not assign shortcuts directly to this file.
local Resident=require('ui.shell.resident_bridge')
local lease,lease_error=Resident.claim(reaper)
if not lease then
  -- A direct launch cannot bypass the resident singleton. (The native
  -- REAPER 'terminate instance' prompt is avoided by using the launcher.)
  if Resident.is_live(reaper) then Resident.request(reaper,'toggle') end
  return
end
if type(reaper.atexit)=='function' then
  reaper.atexit(function() lease:release() end)
end

-- Dependency preflight: once per resident cold start, before the UI and the
-- database (warm show/hide never gets here). Silent when everything is ready;
-- native dialogs only, so it also works without ReaImGui. A checker error
-- must never block the browser, so only an explicit 'stop' ends the start.
do
  local checked,verdict=pcall(function()
    return require('setup.wizard').startup(reaper,{script_dir=script_dir})
  end)
  if checked and verdict=='stop' then
    lease:release()
    return
  end
  lease:pulse(nil) -- a dialog may have taken longer than the heartbeat window
end

local ok, App = pcall(require, "ui.app")
if not ok then
  lease:release()
  reaper.ShowMessageBox("Could not load the UI application module:\n\n" .. tostring(App), "JKK Media Browser", 0)
  return
end

-- Every new resident core cold start shows the standalone splash;
-- warm reopen of an existing core skips it.
local started,why=pcall(function()
  return require('ui.shell.startup_splash').launch(function()
    return App.start(script_dir,{resident=lease})
  end)
end)
if not started or why==false then
  lease:release()
  if not started and reaper.ShowMessageBox then
    reaper.ShowMessageBox('Resident startup failed: '..tostring(why),'JKK Media Browser',0)
  end
end
