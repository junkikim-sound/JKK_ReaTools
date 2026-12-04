-- @noindex
local r = reaper
local dir = (debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
local Settings = dofile(dir .. 'JKK_Settings_Core.lua')
local I18n = dofile(dir .. 'JKK_I18n.lua')
local M = {}
function M.section(ctx, label)
    local theme = rawget(_G, 'JKK_Theme')
    local color = theme and theme.GetColor and theme.GetColor('accent') or 0xE3DB8EFF
    r.ImGui_TextColored(ctx, color, label:upper())
end

-- One responsive row for Shared Settings, tool menus and header popups.
-- id=nil edits the common value. A tool id edits only that tool's own value.
function M.size_controls(ctx, id)
    local shared = id and Settings.follows(id)
    if id then
        local changed, enabled = r.ImGui_Checkbox(ctx, 'Use shared View Size##' .. id, shared)
        if changed then Settings.set_follows(id, enabled); shared = enabled end
    end
    local value = (not id or shared) and Settings.scale() or Settings.local_scale(id)
    local function save(next_value)
        if id then Settings.set_local_scale(id, next_value) else Settings.set_scale(next_value) end
    end
    local x = r.ImGui_GetCursorPosX(ctx)
    local available = r.ImGui_GetContentRegionAvail(ctx)
    local h = r.ImGui_GetFrameHeight(ctx)
    local padding = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_FramePadding())
    local gap = math.max(2, h * .2)
    local label = ('%.0f%%'):format(value * 100)
    -- These APIs return more than one value. Capture widths first so a
    -- trailing height (including nil) cannot enter math.max or sizing.
    local maximum_label_w = r.ImGui_CalcTextSize(ctx, '180%')
    local label_w = r.ImGui_CalcTextSize(ctx, label)
    label_w = math.max(maximum_label_w, label_w)
    local reset_w = r.ImGui_CalcTextSize(ctx, 'Reset') + padding * 2
    local width = h * 2 + label_w + reset_w + gap * 3
    local left = x + math.max(0, (available - width) * .5)
    r.ImGui_SetCursorPosX(ctx, left)
    r.ImGui_BeginDisabled(ctx, shared == true)
    r.ImGui_PushID(ctx, 'view_size_' .. (id or 'shared'))
    if r.ImGui_Button(ctx, '-##minus', h, h) then save(value - .05) end
    r.ImGui_SameLine(ctx, 0, gap)
    r.ImGui_SetCursorPosX(ctx, left + h + gap + (label_w - r.ImGui_CalcTextSize(ctx, label)) * .5)
    r.ImGui_AlignTextToFramePadding(ctx)
    r.ImGui_Text(ctx, label)
    r.ImGui_SameLine(ctx, 0, 0)
    r.ImGui_SetCursorPosX(ctx, left + h + label_w + gap * 2)
    if r.ImGui_Button(ctx, '+##plus', h, h) then save(value + .05) end
    r.ImGui_SameLine(ctx, 0, gap)
    if r.ImGui_Button(ctx, 'Reset##reset', reset_w, h) then save(1) end
    r.ImGui_PopID(ctx)
    r.ImGui_EndDisabled(ctx)
end

function M.selection_controls(ctx)
    local selection = rawget(_G, 'JKK_SelectionManager') or dofile(dir .. 'JKK_SelectionManager.lua')
    M.section(ctx, 'Selection & Range Detection')
    local modes = {'Ignore','Regions / Markers','Items in Range'}
    local function range(label, id, value, setter, help)
        r.ImGui_AlignTextToFramePadding(ctx)
        r.ImGui_Text(ctx, label)
        r.ImGui_SameLine(ctx, 120)
        local available_w = r.ImGui_GetContentRegionAvail(ctx)
        r.ImGui_SetNextItemWidth(ctx, math.max(1, available_w))
        if r.ImGui_BeginCombo(ctx, id, modes[value + 1] or modes[1]) then
            for i, name in ipairs(modes) do
                if r.ImGui_Selectable(ctx, name, value == i-1) then setter(i-1) end
            end
            r.ImGui_EndCombo(ctx)
        end
        if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) then r.ImGui_SetTooltip(ctx, I18n.T(help)) end
    end
    range('Time Selection', '##shared_ts_mode', selection.GetTimeSelectionMode(), selection.SetTimeSelectionMode,
        'Choose what to target when Time Selection changes:\n- Ignore: Do not change target mode\n- Regions / Markers: Target regions & markers inside range\n- Items in Range: Auto-select media items overlapping range')
    range('Loop Points', '##shared_loop_mode', selection.GetLoopPointsMode(), selection.SetLoopPointsMode,
        'Choose what to target when Loop Points change:\n- Ignore: Do not change target mode\n- Regions / Markers: Target regions & markers inside loop\n- Items in Range: Auto-select media items overlapping loop')
    local changed, enabled = r.ImGui_Checkbox(ctx, 'Arrange Click Selects Track', selection.GetSettings().arrange_selects_track)
    if changed then selection.SetSetting('arrange_selects_track', enabled) end
    if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) then
        r.ImGui_SetTooltip(ctx, I18n.T('When on, clicking an item in the arrange view also selects its track.'))
    end
end
return M
