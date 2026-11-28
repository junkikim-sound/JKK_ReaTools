-- @noindex
local dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local Startup = dofile(dir .. "Modules/JKK_Startup_Core.lua")
local _, _, _, command = reaper.get_action_context()
Startup.run(reaper, command)
