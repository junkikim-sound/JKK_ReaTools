--========================================================
-- @title JKK_TrackManager_Open
-- @author Junki Kim
-- @version 1.0.1
-- @noindex
--========================================================

local RPR = reaper

local action_dir  = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local root_dir    = action_dir:gsub("[^\\/]+[\\/]$", "")
local main_script = root_dir .. "JKK_TrackManager.lua"

-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, (root_dir .. "../JKK_Shared/Modules/") .. "JKK_Dependencies.lua")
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

local hb = tonumber(RPR.GetExtState("JKK_TRACK_MGR", "HEARTBEAT")) or 0
if hb > 0 and (RPR.time_precise() - hb) < 0.5 then
    RPR.SetExtState("JKK_TRACK_MGR", "FOCUS_REQ", "1", false)
else
    if RPR.file_exists(main_script) then
        local cmd_id = RPR.AddRemoveReaScript(true, 0, main_script, true)
        if cmd_id and cmd_id ~= 0 then
            RPR.Main_OnCommand(cmd_id, 0)
        end
    else
        RPR.ShowMessageBox("Fail to find the JKK_TrackManager.lua.\nPath: " .. main_script, "JKK Track Manager", 0)
    end
end
RPR.defer(function() end)
