-- @noindex
-- Run in REAPER to preview the Media Browser title's update indicator.
local r = reaper
if not r.ImGui_CreateContext or not r.ReaPack_BrowsePackages then
    r.ShowMessageBox("Install ReaImGui and ReaPack to run this preview.", "Update Notice Preview", 0)
    return
end

local dir = debug.getinfo(1, "S").source:match("^@(.+[/\\])")
local shared = dir .. "../../JKK_Shared/Modules/"
local theme = dofile(shared .. "JKK_Theme_Core.lua")
local chrome = dofile(shared .. "JKK_WindowChrome.lua")
local updates = dofile(shared .. "JKK_UpdateNotice.lua")
local notice = {
    installed = "1.0.4",
    latest = "1.0.5",
    changelog = "Renamed the full quit action to JKK_MediaBrowser_Quit.",
}
-- Feed the shared header a sample while keeping the real tooltip and click handler.
function updates.notice(id)
    if id == "mediabrowser" then return notice end
end
_G.JKK_UpdateNotice = updates

local title = "JKK Media Browser"
local ctx = r.ImGui_CreateContext(title .. " Update Notice Preview")
local instructions = r.GetExtState("JKK_ReaTools", "language") == "ko"
    and "제목이나 빨간 점에 마우스를 올리면 버전 정보가 표시됩니다. 클릭하면 ReaPack이 열립니다."
    or "Hover over the title or red dot to see the available version. Click to open ReaPack."

local function draw()
    local style_vars, style_colors = theme.ApplyTheme(ctx, 1.0)
    theme.PushFont(ctx, 1.0, "base")
    r.ImGui_SetNextWindowSize(ctx, 460, 0, r.ImGui_Cond_Once())
    local visible, open = r.ImGui_Begin(ctx, title .. "##update_notice_preview", true, chrome.flags())
    if visible then
        if chrome.header(ctx, title, "mediabrowser") then open = false end
        r.ImGui_TextWrapped(ctx, instructions)
        r.ImGui_End(ctx)
    end
    theme.PopFont(ctx)
    r.ImGui_PopStyleColor(ctx, style_colors)
    r.ImGui_PopStyleVar(ctx, style_vars)
    if open then r.defer(draw) end
end

r.defer(draw)
