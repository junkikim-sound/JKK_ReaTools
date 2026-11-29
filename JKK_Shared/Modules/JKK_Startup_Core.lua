-- @noindex
local M = {}

local SECTION = "JKK_Startup"
local LIST_KEY = "actions"
local FORMAT, OLD_FORMAT = "v2|", "v1|"
local RUN_KEY = "running"
local PROJECT_MODE = "loadlastproj"
local source = debug.getinfo(1, "S").source:sub(2):gsub("\\", "/")
local root = source:match("^(.*)/JKK_Shared/Modules/[^/]+$")
if root then
    root = root:gsub("/[^/]+/%.%.$", "")
end

M.runner_path = "JKK_Shared/JKK_Startup_Run.lua"
M.defaults = {
    { id = "reatools", name = "JKK ReaTools", path = "JKK_ReaTools/JKK_ReaTools.lua" },
    { id = "home", name = "JKK Home", path = "JKK_Home/JKK_Home.lua" },
}

M.project_modes = {
    { id = 16, en = "Last active project", ko = "마지막 활성 프로젝트" },
    { id = 17, en = "Last project tabs", ko = "마지막 프로젝트 탭" },
    { id = 19, en = "New project", ko = "새 프로젝트", new = true },
    { id = 18, en = "New project (ignore default template)", ko = "새 프로젝트 (기본 템플릿 무시)", new = true },
}

local tools = {}
for _, tool in ipairs(M.defaults) do tools[tool.id] = tool end

function M.get_project_mode(r)
    local mode = r.SNM_GetIntConfigVar and r.SNM_GetIntConfigVar(PROJECT_MODE, -1)
    if mode and mode >= 0 then return mode end
    local file = r.get_ini_file and io.open(r.get_ini_file(), "rb")
    if not file then return end
    local in_reaper = false
    for line in file:lines() do
        line = line:gsub("^\239\187\191", ""):lower()
        local section = line:match("^%s*%[([^%]]+)%]")
        if section then
            if in_reaper then break end
            in_reaper = section == "reaper"
        elseif in_reaper then
            mode = tonumber(line:match("^%s*loadlastproj%s*=%s*(%d+)%s*$"))
            if mode then break end
        end
    end
    file:close()
    return mode
end

function M.can_set_project_mode(r)
    return r.SNM_GetIntConfigVar ~= nil and r.SNM_SetIntConfigVar ~= nil
        and r.BR_Win32_WritePrivateProfileString ~= nil
end

function M.set_project_mode(r, mode)
    if not M.can_set_project_mode(r) then return false end
    local valid = false
    for _, option in ipairs(M.project_modes) do
        if option.id == mode then valid = true break end
    end
    if not valid then return false end
    local previous = r.SNM_GetIntConfigVar(PROJECT_MODE, -1)
    if previous < 0 or not r.SNM_SetIntConfigVar(PROJECT_MODE, mode) then return false end
    if r.BR_Win32_WritePrivateProfileString("REAPER", PROJECT_MODE, tostring(mode), r.get_ini_file()) then return true end
    r.SNM_SetIntConfigVar(PROJECT_MODE, previous)
    return false
end

function M.is_new_project_mode(mode)
    for _, option in ipairs(M.project_modes) do
        if option.id == mode then return option.new == true end
    end
    return false
end

function M.add_defaults(entries)
    local present = {}
    for _, entry in ipairs(entries) do present[entry.id] = true end
    for _, tool in ipairs(M.defaults) do
        if not present[tool.id] then
            entries[#entries + 1] = { id = tool.id, enabled = true }
        end
    end
end

function M.load(r)
    local entries = {}
    local value = r.GetExtState(SECTION, LIST_KEY)
    if value == "" then
        M.add_defaults(entries)
    elseif value:sub(1, #FORMAT) == FORMAT or value:sub(1, #OLD_FORMAT) == OLD_FORMAT then
        local has_home = false
        for line in value:sub(#FORMAT + 1):gmatch("[^|]+") do
            local enabled, id = line:match("^([01]):(%S+)$")
            if id and (tools[id] or id:match("^_") or id:match("^%d+$")) then
                entries[#entries + 1] = { id = id, enabled = enabled == "1" }
                if id == "home" then has_home = true end
            end
        end
        if value:sub(1, #OLD_FORMAT) == OLD_FORMAT then
            if not has_home and #entries > 0 then entries[#entries + 1] = {id = "home", enabled = true} end
            M.save(r, entries)
        end
    end
    return entries
end

function M.save(r, entries)
    local lines = {}
    for i, entry in ipairs(entries) do
        lines[i] = (entry.enabled and "1:" or "0:") .. entry.id
    end
    r.SetExtState(SECTION, LIST_KEY, FORMAT .. table.concat(lines, "|"), true)
end

local function script_path(r, relative)
    return (root or (r.GetResourcePath() .. "/Scripts/JKK_ReaTools")) .. "/" .. relative
end

function M.script_command(r, relative)
    local path = script_path(r, relative)
    if not r.file_exists(path) then return 0 end
    return r.AddRemoveReaScript(true, 0, path, true) or 0
end

function M.action_name(r, command)
    if command > 0 then
        return r.kbd_getTextFromCmd(command, r.SectionFromUniqueID(0)) or ""
    end
    return ""
end

function M.action_id(r, command)
    local named = r.ReverseNamedCommandLookup(command)
    return named and named ~= "" and "_" .. named or tostring(command)
end

local function custom_command(r, id)
    local command = tonumber(id) or r.NamedCommandLookup(id)
    if command and M.action_name(r, command) ~= "" then return command end
    return 0
end

function M.describe(r, id)
    local tool = tools[id]
    if tool then return tool.name, r.file_exists(script_path(r, tool.path)) end
    local command = custom_command(r, id)
    if command == 0 then return id, false end
    return M.action_name(r, command), true
end

function M.run(r, self_command)
    if r.GetExtState(SECTION, RUN_KEY) == "1" then return end
    local entries = M.load(r)
    r.SetExtState(SECTION, RUN_KEY, "1", false)
    r.atexit(function() r.DeleteExtState(SECTION, RUN_KEY, false) end)

    local index = 0
    local dispatched = {}
    local function next_action()
        while index < #entries do
            index = index + 1
            local entry = entries[index]
            if entry.enabled then
                local tool = tools[entry.id]
                local command = tool and M.script_command(r, tool.path) or custom_command(r, entry.id)
                if command > 0 and command ~= self_command and not dispatched[command] then
                    dispatched[command] = true
                    local ok, err = pcall(r.Main_OnCommand, command, 0)
                    if not ok then r.ShowConsoleMsg("JKK Startup: " .. tostring(err) .. "\n") end
                    if index < #entries then r.defer(next_action) end
                    return
                end
            end
        end
    end
    r.defer(next_action)
end

return M
