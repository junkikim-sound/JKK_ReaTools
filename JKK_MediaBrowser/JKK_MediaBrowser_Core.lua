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

local Resident=require('ui.shell.resident_bridge')
Resident.unregister_startup_action(reaper)

-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, script_dir .. "/../JKK_Shared/Modules/JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "mediabrowser", script_dir .. "/JKK_MediaBrowser.lua")
    shared_ok = ok and ready and (tonumber(shared_deps.settings_version) or 0) >= 3
else
    shared_ok = false
end
if not shared_ok then
    local shown, verdict = pcall(function()
        return require("setup.wizard").startup(reaper, { script_dir = script_dir, shared_failed = true })
    end)
    if shown and verdict == "stop" then return end
    local ko = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    local message = ko and "ReaPack에서 JKK Shared를 설치, 업데이트 또는 재설치한 뒤 다시 실행하세요."
        or "Install, update, or reinstall JKK Shared in ReaPack, then run this action again."
    if reaper.ReaPack_BrowsePackages then
        local question = ko and "\n\nReaPack에서 JKK Shared를 검색할까요?" or "\n\nSearch for JKK Shared in ReaPack?"
        if reaper.ShowMessageBox(message .. question, "JKK Shared", 4) == 6 then
            reaper.ReaPack_BrowsePackages("JKK Shared")
        end
    else
        local guide = ko and "\n\nhttps://reapack.com/에서 ReaPack을 설치하고 Extensions → ReaPack → Import repositories에 아래 주소를 등록하세요."
            or "\n\nInstall ReaPack from https://reapack.com/ and add the URL below in Extensions → ReaPack → Import repositories."
        reaper.ShowMessageBox(message .. guide .. "\nhttps://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml", "JKK Shared", 0)
    end
    return
end

-- Claim one REAPER-session resident owner BEFORE loading the large UI tree.
-- Repeated actions must use JKK_MediaBrowser.lua, the user-facing
-- short-lived command sender. This resident core keeps its Lua tables in memory
-- while the UI is hidden; do not assign shortcuts directly to this file.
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
