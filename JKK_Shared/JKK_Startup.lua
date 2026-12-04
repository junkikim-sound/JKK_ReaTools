-- @noindex
local r = reaper
local dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local modules = dir .. "Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, modules .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "startup", debug.getinfo(1, "S").source:sub(2))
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

local Startup = dofile(modules .. "JKK_Startup_Core.lua")
local Theme = dofile(modules .. "JKK_Theme_Core.lua")
local Chrome = dofile(modules .. "JKK_WindowChrome.lua")
local ctx = r.ImGui_CreateContext("JKK Startup")
local _, _, _, self_command = r.get_action_context()
local entries = Startup.load(r)
local project_mode = Startup.get_project_mode(r)
local notice, pending
local picking, open = false, true



local function stop_picker()
    if picking then r.PromptForAction(-1, 0, 0) end
    picking = false
end

if r.set_action_options then r.set_action_options(1 | 4) end
r.atexit(function()
    stop_picker()
    if r.set_action_options then r.set_action_options(8) end
end)

local function add_action(command)
    local runner = Startup.script_command(r, Startup.runner_path)
    if command == self_command or command == runner then
        notice = "Choose a different action."
        return
    end
    if Startup.action_name(r, command) == "" then
        notice = "Choose an action from the Main section."
        return
    end
    local id = Startup.action_id(r, command)
    for _, entry in ipairs(entries) do
        if entry.id == id then
            notice = "This action is already in the list."
            return
        end
    end
    entries[#entries + 1] = { id = id, enabled = true }
    notice = nil
    Startup.save(r, entries)
end

local function poll_picker()
    if not picking then return end
    local command = r.PromptForAction(0, 0, 0)
    if command ~= 0 then
        stop_picker()
        if command > 0 then add_action(command) end
    end
end

local function configure_startup()
    if not (r.NF_GetGlobalStartupAction and r.NF_SetGlobalStartupAction) then
        notice = "Update SWS to set a global startup action."
        return
    end
    local runner = Startup.script_command(r, Startup.runner_path)
    if runner == 0 then
        notice = "Install JKK Shared again to restore the startup runner."
        return
    end
    local id = Startup.action_id(r, runner)
    local ok, description, previous = r.NF_GetGlobalStartupAction()
    if not ok then notice = "Could not read the global startup action." return end
    if previous == id then notice = "JKK Startup is already configured." return end
    if previous and previous ~= "" and previous ~= "0" then
        if r.ShowMessageBox("Replace the current global startup action?\n\n"
            .. (description ~= "" and description or "Unknown action"), "JKK Startup", 4) ~= 6 then return end
    end
    notice = r.NF_SetGlobalStartupAction(id) and "JKK Startup configured."
        or "Could not set the global startup action."
end

local function center_x(width)
    local available = r.ImGui_GetContentRegionAvail(ctx)
    r.ImGui_SetCursorPosX(ctx, r.ImGui_GetCursorPosX(ctx) + math.max(0, (available - width) / 2))
end

local function draw_table()
    if not r.ImGui_BeginTable(ctx, "##actions", 3) then return end
    local height = r.ImGui_GetFrameHeight(ctx)
    local remove = "Remove"
    local pad = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_FramePadding())
    local button_width = r.ImGui_CalcTextSize(ctx, remove) + 2 * pad
    r.ImGui_TableSetupColumn(ctx, "##enabled", r.ImGui_TableColumnFlags_WidthFixed(), height + 12)
    r.ImGui_TableSetupColumn(ctx, "##name", r.ImGui_TableColumnFlags_WidthStretch())
    r.ImGui_TableSetupColumn(ctx, "##remove", r.ImGui_TableColumnFlags_WidthFixed(), button_width + 12)
    local deleted, dragged_id, destination
    r.ImGui_PushStyleVar(ctx, r.ImGui_StyleVar_SelectableTextAlign(), 0, 0.5)
    for i, entry in ipairs(entries) do
        r.ImGui_TableNextRow(ctx)
        r.ImGui_PushID(ctx, i)
        r.ImGui_TableNextColumn(ctx)
        center_x(height)
        local changed, enabled = r.ImGui_Checkbox(ctx, "##enabled", entry.enabled)
        if changed then
            entry.enabled = enabled
            Startup.save(r, entries)
        end
        r.ImGui_TableNextColumn(ctx)
        local label, available = Startup.describe(r, entry.id)
        if not available then label = label .. " (unavailable)" end
        r.ImGui_Selectable(ctx, label .. "###drag_action", false, 0, 0, height)
        if r.ImGui_BeginDragDropSource(ctx) then
            r.ImGui_SetDragDropPayload(ctx, "JKK_STARTUP_ACTION", entry.id)
            r.ImGui_Text(ctx, label)
            r.ImGui_EndDragDropSource(ctx)
        end
        if r.ImGui_BeginDragDropTarget(ctx) then
            local dropped, id = r.ImGui_AcceptDragDropPayload(ctx, "JKK_STARTUP_ACTION")
            if dropped then dragged_id, destination = id, i end
            r.ImGui_EndDragDropTarget(ctx)
        end
        r.ImGui_TableNextColumn(ctx)
        center_x(button_width)
        if r.ImGui_Button(ctx, remove) then deleted = i end
        r.ImGui_PopID(ctx)
    end
    r.ImGui_PopStyleVar(ctx)
    r.ImGui_EndTable(ctx)
    if deleted then
        table.remove(entries, deleted)
        Startup.save(r, entries)
    elseif dragged_id then
        for index, entry in ipairs(entries) do
            if entry.id == dragged_id and index ~= destination then
                table.insert(entries, destination, table.remove(entries, index))
                Startup.save(r, entries)
                break
            end
        end
    end
end

local function button(label, enabled, width, height)
    r.ImGui_BeginDisabled(ctx, not enabled)
    local clicked = r.ImGui_Button(ctx, label, width, height)
    r.ImGui_EndDisabled(ctx)
    return clicked
end

local function draw_project_mode(gap)
    local caption = "Open on startup"
    local preview = project_mode == 20 and "Prompt" or "REAPER preference"
    local width = 0
    for _, option in ipairs(Startup.project_modes) do
        local name = option.en
        width = math.max(width, (r.ImGui_CalcTextSize(ctx, name)))
        if option.id == project_mode then preview = name end
    end
    local caption_width = r.ImGui_CalcTextSize(ctx, caption)
    local pad = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_FramePadding())
    local height = r.ImGui_GetFrameHeight(ctx)
    width = math.min(width + height + 4 * pad, r.ImGui_GetContentRegionAvail(ctx) - caption_width - gap)
    center_x(caption_width + gap + width)
    r.ImGui_AlignTextToFramePadding(ctx)
    r.ImGui_Text(ctx, caption)
    r.ImGui_SameLine(ctx, 0, gap)
    r.ImGui_SetNextItemWidth(ctx, width)
    local supported = Startup.can_set_project_mode(r)
    local x, y = r.ImGui_GetCursorScreenPos(ctx)
    local draw_list = r.ImGui_GetWindowDrawList(ctx)
    local text_width, text_height = r.ImGui_CalcTextSize(ctx, preview)
    local color = r.ImGui_GetStyleColor(ctx, supported and r.ImGui_Col_Text() or r.ImGui_Col_TextDisabled())
    r.ImGui_BeginDisabled(ctx, not supported)
    local expanded = r.ImGui_BeginCombo(ctx, "##startup_project_mode", "", r.ImGui_ComboFlags_HeightRegular())
    -- Center the preview within the field, leaving the dropdown arrow clear.
    local preview_width = width - height
    r.ImGui_DrawList_PushClipRect(draw_list, x, y, x + preview_width, y + height, true)
    r.ImGui_DrawList_AddText(draw_list, x + math.max(pad, (preview_width - text_width) / 2),
        y + (height - text_height) / 2, color, preview)
    r.ImGui_DrawList_PopClipRect(draw_list)
    if expanded then
        r.ImGui_PushStyleVar(ctx, r.ImGui_StyleVar_SelectableTextAlign(), 0.5, 0.5)
        for _, option in ipairs(Startup.project_modes) do
            local selected = project_mode == option.id
            if r.ImGui_Selectable(ctx, option.en, selected) and not selected then
                if Startup.set_project_mode(r, option.id) then
                    project_mode, notice = option.id, nil
                else
                    notice = "Could not save the REAPER startup preference."
                end
            end
            if selected then r.ImGui_SetItemDefaultFocus(ctx) end
        end
        r.ImGui_PopStyleVar(ctx)
        r.ImGui_EndCombo(ctx)
    end
    r.ImGui_EndDisabled(ctx)
    if not supported and r.ImGui_IsItemHovered(ctx, r.ImGui_HoveredFlags_AllowWhenDisabled()) then
        r.ImGui_SetTooltip(ctx, "Install SWS to change this preference.")
    end
end

local function draw()
    if Chrome.header(ctx, "JKK Startup", "startup") then open = false end
    if notice then r.ImGui_TextWrapped(ctx, notice) end
    local add = "Add Action"
    local setup = "Set Up Startup"
    local run = "Run Now"
    local gap_x, gap_y = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_ItemSpacing())
    local avail_w, avail_h = r.ImGui_GetContentRegionAvail(ctx)
    local width = math.min((avail_w - 2 * gap_x) / 3,
        math.max(128, r.ImGui_CalcTextSize(ctx, add) + 28, r.ImGui_CalcTextSize(ctx, setup) + 28,
            r.ImGui_CalcTextSize(ctx, run) + 28))
    local height = r.ImGui_GetFrameHeight(ctx) + 10
    local combo_height = r.ImGui_GetFrameHeight(ctx)
    if r.ImGui_BeginChild(ctx, "##startup_list", 0, math.max(1, avail_h - height - combo_height - 2 * gap_y)) then
        draw_table()
        r.ImGui_EndChild(ctx)
    end
    draw_project_mode(gap_x)
    center_x(3 * width + 2 * gap_x)
    if button(add, not picking, width, height) then
        r.PromptForAction(1, 0, 0)
        picking = true
    end
    r.ImGui_SameLine(ctx)
    Theme.PushButton(ctx, "confirm")
    local configure = r.ImGui_Button(ctx, setup, width, height)
    Theme.PopButton(ctx)
    if configure then configure_startup() end
    r.ImGui_SameLine(ctx)
    if button(run, #entries > 0, width, height) then
        pending = function()
            local command = Startup.script_command(r, Startup.runner_path)
            if command > 0 then r.Main_OnCommand(command, 0) end
        end
    end
end

local function frame()
    poll_picker()
    r.ImGui_SetNextWindowSize(ctx, 540, 340)

    local style, colors = Theme.ApplyTheme(ctx, 1.0)
    Theme.PushFont(ctx, 1.0, "base")
    local visible
    visible, open = r.ImGui_Begin(ctx, "JKK Startup", open,
        Chrome.flags() | r.ImGui_WindowFlags_NoResize() | r.ImGui_WindowFlags_NoScrollbar()
        | r.ImGui_WindowFlags_NoScrollWithMouse())
    if visible then
        draw()
        if r.ImGui_IsWindowFocused(ctx, r.ImGui_FocusedFlags_RootAndChildWindows())
            and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape(), false)
            and not r.ImGui_IsPopupOpen(ctx, "", r.ImGui_PopupFlags_AnyPopupId() | r.ImGui_PopupFlags_AnyPopupLevel())
            and not (r.ImGui_IsWindowDocked and r.ImGui_IsWindowDocked(ctx)) then
            open = false
        end
        r.ImGui_End(ctx)
    end
    Theme.PopFont(ctx)
    r.ImGui_PopStyleColor(ctx, colors)
    r.ImGui_PopStyleVar(ctx, style)
    if pending then
        local execute = pending
        pending = nil
        execute()
    end
    if open then r.defer(frame) end
end

local meter=loadfile(modules..'JKK_CallbackMeter.lua')
frame=meter and meter().wrap(r,'JKK_Startup',frame) or frame
r.defer(frame)
