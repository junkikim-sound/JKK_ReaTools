-- @noindex
-- JKK Media Browser | FULLY EXIT RESIDENT CORE (Phase 4)
-- Optional REAPER action: releases the in-memory search model on next defer.
if reaper.defer then reaper.defer(function() end) end
local source=debug.getinfo(1,'S').source or ''
local file=source:match('^@(.+)$')
local dir=file and file:match('^(.*)[/\\][^/\\]+$')
if not dir then return end
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, (dir .. "/../JKK_Shared/Modules/") .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared)
    shared_ok = ok and ready
else
    shared_ok = false
end
if not shared_ok then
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
package.path=dir..'/?.lua;'..dir..'/?/init.lua;'..package.path
local ok,bridge=pcall(require,'ui.shell.resident_bridge')
if ok then bridge.request(reaper,'exit') end
