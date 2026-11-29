--========================================================
-- @title JKK_TrackManager_TrackActivation
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
--========================================================
local action_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local root_dir   = action_dir:gsub("[^\\/]+[\\/]$", "")
local load_shared = loadfile(root_dir .. "../JKK_Shared/Modules/JKK_Dependencies.lua")
if not load_shared then
    local korean = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    reaper.ShowMessageBox(korean and "JKK Shared를 설치한 뒤 다시 실행하세요."
        or "Install JKK Shared, then run this action again.", "JKK Shared", 0)
    return
end
local Core       = dofile(root_dir .. "Modules/JKK_TrackManager_Core.lua")

reaper.defer(function() end)
Core.ToggleSelectedTracksActive()
