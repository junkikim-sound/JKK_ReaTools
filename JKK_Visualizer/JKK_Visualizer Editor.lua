--========================================================
-- @title JKK_Visualizer Editor
-- @author Junki Kim
-- @version 1.1.0
-- @changelog
--   Replace gain and module controls with Visualizer-only theme presets, fonts and colors.
-- @provides
--   [nomain] LOGO.png
--========================================================

local script_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local shared_dir = script_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "visualizer_editor", debug.getinfo(1, "S").source:sub(2))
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
if not shared_deps.require_reaimgui() then return end

-- Reuse the Theme Manager layout with a Visualizer-only profile.
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function() if reaper.set_action_options then reaper.set_action_options(8) end end)
reaper.gmem_attach('JKK_Monitor_v1')
local Theme = dofile(script_dir .. 'visualizer_theme.lua')
Theme.OpenEditor()
