-- @noindex
local dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local item_tools = dofile(dir .. "../Modules/JKK_ReaTools_NEW_ItemTool.lua")
item_tools.Splitter.dynamic()
