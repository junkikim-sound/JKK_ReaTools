-- @noindex
-- Run once in REAPER to update the Main action list for a local installation.
local r = reaper
local title = "JKK Media Browser Actions"
local installed = r.GetResourcePath() .. "/Scripts/JKK_ReaTools/JKK_MediaBrowser/"
local checkout = debug.getinfo(1, "S").source:match("^@(.+[/\\])dev[/\\][^/\\]+$")
local quit = "JKK_MediaBrowser_Quit.lua"

-- Prefer the quit script next to the existing installed launcher when present.
local quit_dir = r.file_exists(installed .. quit) and installed or checkout
if not r.file_exists(quit_dir .. quit) or r.AddRemoveReaScript(true, 0, quit_dir .. quit, true) <= 0 then
    r.ShowMessageBox("Could not register " .. quit, title, 0)
    return
end

for _, dir in ipairs({installed, checkout}) do
    for _, filename in ipairs({
        "JKK_MediaBrowser_Core.lua",
        "JKK_Cache_Manager.lua",
        "JKK_MediaBrowser_Exit_Resident.lua",
        "JKK Media Browser - Quit Completely.lua",
    }) do
        r.AddRemoveReaScript(false, 0, dir .. filename, true)
    end
end

r.ShowMessageBox("Updated the Main action list. Search for " .. quit, title, 0)
