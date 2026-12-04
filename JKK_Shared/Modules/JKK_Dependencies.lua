-- @noindex
local M = {}
local dir = debug.getinfo(1, 'S').source:sub(2):match('^(.+[/\\])') or ''
M.shared_version = '1.2.5'
M.settings_version = 3

local shared_modules = {
    'JKK_CallbackMeter.lua', 'JKK_ColorPalette_Data.lua', 'JKK_GestureUndo.lua',
    'JKK_I18n.lua', 'JKK_MiniPopup.lua', 'JKK_Monitor.lua', 'JKK_Renamer_UCSList.lua',
    'JKK_Renamer_WildcardList.lua', 'JKK_SelectionManager.lua', 'JKK_Startup_Core.lua',
    'JKK_Theme_Core.lua', 'JKK_UndoLabels.lua', 'JKK_WindowChrome.lua',
    'JKK_Settings_Core.lua', 'JKK_Settings_UI.lua', 'JKK_ViewScale.lua',
}

function M.check_shared()
    -- Checking loadability should not publish module globals or run a theme
    -- preference migration. The app still initializes its own modules.
    local probe = setmetatable({}, { __index = _G })
    probe._G = probe
    probe.reaper = setmetatable({ SetExtState = function() end }, { __index = reaper })
    probe.dofile = function(path) return assert(loadfile(path, 't', probe))() end
    for _, name in ipairs(shared_modules) do
        local ok, module = pcall(probe.dofile, dir .. name)
        if not ok or type(module) ~= 'table' then return false, name end
    end
    for _, name in ipairs({'../JKK_Startup.lua', '../JKK_Startup_Run.lua', '../JKK_Settings.lua', 'JKK_UpdateWorker.lua'}) do
        if not loadfile(dir .. name) then return false, name end
    end
    local ok, updates = pcall(dofile, dir .. 'JKK_UpdateNotice.lua')
    if not ok or type(updates) ~= 'table' or type(updates.start) ~= 'function'
        or type(updates.watch) ~= 'function' or type(updates.notice) ~= 'function' then
        return false, 'JKK_UpdateNotice.lua'
    end
    return true, nil, updates
end

function M.init_shared(id, owner_path)
    local ready, _, checked = M.check_shared()
    if not ready then return false end
    if id then
        local scale = dofile(dir .. 'JKK_ViewScale.lua')
        scale.install(reaper, id)
    end
    local updates = rawget(_G, 'JKK_UpdateNotice') or checked
    _G.JKK_UpdateNotice = updates
    updates.watch(id, owner_path)
    if updates.mode() == 'dot' then pcall(updates.start) end
    return true
end

function M.require_reaimgui()
    if type(reaper.ImGui_CreateContext) == "function" then return true end

    local korean = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    local message = korean and "ReaImGui가 필요합니다. ReaPack에서 ReaImGui를 설치한 뒤 다시 실행하세요."
        or "ReaImGui is required. Install ReaImGui from ReaPack, then run this action again."
    local open = reaper.ReaPack_BrowsePackages
    if type(open) == "function" then
        local question = korean and "\n\nReaPack에서 ReaImGui를 검색할까요?"
            or "\n\nSearch for ReaImGui in ReaPack?"
        if reaper.ShowMessageBox(message .. question, "JKK ReaTools", 4) == 6 then open("ReaImGui") end
    else
        reaper.ShowMessageBox(message, "JKK ReaTools", 0)
    end
    return false
end

return M
