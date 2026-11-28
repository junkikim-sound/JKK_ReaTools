-- @noindex
local M = {}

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
