-- @noindex
-- Run in REAPER to preview the Media Browser title's update indicator.
local r = reaper
if not r.ImGui_CreateContext or not r.ReaPack_BrowsePackages then
    r.ShowMessageBox("Install ReaImGui and ReaPack to run this preview.", "Update Notice Preview", 0)
    return
end

local dir = debug.getinfo(1, "S").source:match("^@(.+[/\\])")
local shared = dir .. "../../JKK_Shared/Modules/"
local chrome = dofile(shared .. "JKK_WindowChrome.lua")
_G.JKK_UpdateNotice = dofile(shared .. "JKK_UpdateNotice.lua")
local notice = { installed = "1.0.4", latest = "1.0.5" }
local ctx = r.ImGui_CreateContext("JKK Media Browser Update Notice Preview")

local function draw()
    r.ImGui_SetNextWindowSize(ctx, 390, 88, r.ImGui_Cond_Once())
    local visible, open = r.ImGui_Begin(ctx, "Media Browser Update Notice Preview", true, chrome.flags())
    if visible then
        local width = r.ImGui_GetContentRegionAvail(ctx)
        local close_size = r.ImGui_GetFrameHeight(ctx)
        local left = r.ImGui_GetCursorPosX(ctx)
        r.ImGui_AlignTextToFramePadding(ctx)
        chrome.icon(ctx, "mediabrowser", 19)
        chrome.title(ctx, "JKK MEDIA BROWSER", "mediabrowser",
            left + width - close_size - r.ImGui_GetCursorPosX(ctx), nil, notice)
        r.ImGui_SameLine(ctx, 0, 0)
        r.ImGui_SetCursorPosX(ctx, left + width - close_size)
        if chrome.close_button(ctx, "##close_preview", close_size) then open = false end
        r.ImGui_Separator(ctx)
        r.ImGui_Text(ctx, "Hover over the red dot. Click to open ReaPack.")
        r.ImGui_End(ctx)
    end
    if open then r.defer(draw) end
end

r.defer(draw)
