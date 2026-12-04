-- @description JKK Settings
-- @author Junki Kim
-- @noindex
-- Installed as a Main action by JKK Shared; keep this path stable for shortcuts.
local r = reaper
local dir = (debug.getinfo(1, 'S').source or ''):match('^@(.+[\\/])') or ''
local modules = dir .. 'Modules/'
local ok, deps = pcall(dofile, modules .. 'JKK_Dependencies.lua')
local ready = ok and type(deps)=='table' and type(deps.settings_version)=='number'
    and deps.settings_version >= 2
if ready then ok, ready = pcall(deps.init_shared, 'settings', dir .. 'JKK_Shared.lua'); ready = ok and ready end
if not ready then
    local ko = r.GetExtState('JKK_ReaTools', 'language') == 'ko'
    r.ShowMessageBox(ko and 'ReaPack에서 JKK Shared를 설치, 업데이트 또는 재설치한 뒤 JKK Settings를 다시 실행하세요.'
        or 'Install, update, or reinstall JKK Shared in ReaPack, then run JKK Settings again.', 'JKK Shared', 0)
    return
end
if not deps.require_reaimgui() then return end

-- Both the toolbar and the Main Action List execute this very same action.
-- REAPER terminates the running instance on a second execution, without a prompt.
if r.set_action_options then r.set_action_options(1 | 4) end
r.atexit(function() if r.set_action_options then r.set_action_options(8) end end)
local Settings = dofile(modules .. 'JKK_Settings_Core.lua')
local Theme = dofile(modules .. 'JKK_Theme_Core.lua')
local SettingsUI = dofile(modules .. 'JKK_Settings_UI.lua')
local Chrome = dofile(modules .. 'JKK_WindowChrome.lua')
local I18n = dofile(modules .. 'JKK_I18n.lua')
local Startup = dofile(modules .. 'JKK_Startup_Core.lua')
local updates = rawget(_G, 'JKK_UpdateNotice')
local ctx = r.ImGui_CreateContext('JKK Settings')
local open = true
local content_height = 0
local function loop()
    local vars, colors = Theme.ApplyTheme(ctx, 1)
    local padding_x, padding_y = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_WindowPadding())
    r.ImGui_PushStyleVar(ctx, r.ImGui_StyleVar_WindowPadding(), padding_x, padding_y + 2.5)
    vars = vars + 1
    Theme.PushFont(ctx, 1, 'base')
    -- Keep a fixed width and fit the content vertically. Expanding the list
    -- changes content height; dragging the window edges never resizes it.
    r.ImGui_SetNextWindowSizeConstraints(ctx, 293, content_height, 293, 16384)
    local flags = Chrome.flags() | r.ImGui_WindowFlags_NoResize()
        | r.ImGui_WindowFlags_AlwaysAutoResize() | r.ImGui_WindowFlags_NoDocking()
        | r.ImGui_WindowFlags_NoScrollbar() | r.ImGui_WindowFlags_NoScrollWithMouse()
    local visible, keep_open = r.ImGui_Begin(ctx, 'JKK Settings', open, flags)
    open = open and keep_open
    if visible then
        r.ImGui_SetScrollY(ctx, 0)
        if Chrome.header(ctx, 'JKK Settings', 'settings') then open = false end
        SettingsUI.section(ctx, 'VIEW SIZE')
        SettingsUI.size_controls(ctx)
        r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Text(), 0xFFFFFFFF)
        local expanded = r.ImGui_CollapsingHeader(ctx, 'Use shared View Size')
        r.ImGui_PopStyleColor(ctx, 1)
        if expanded then
            for _, window in ipairs(Settings.windows) do
                local changed, enabled = r.ImGui_Checkbox(ctx, window[2] .. '##follow_' .. window[1], Settings.follows(window[1]))
                if changed then Settings.set_follows(window[1], enabled) end
            end
        end
        r.ImGui_Separator(ctx)
        SettingsUI.selection_controls(ctx)
        r.ImGui_Separator(ctx)
        SettingsUI.section(ctx, 'UPDATE NOTIFICATIONS')
        if updates and updates.mode and updates.set_mode then
            local mode = updates.mode()
            if r.ImGui_RadioButton(ctx, 'Red dot', mode=='dot') then updates.set_mode('dot') end
            if r.ImGui_RadioButton(ctx, 'Window on REAPER startup', mode=='startup') then updates.set_mode('startup') end
            if mode=='startup' and r.ImGui_Button(ctx, 'Open JKK Startup') then
                local command = Startup.script_command(r, 'JKK_Shared/JKK_Startup.lua')
                if command>0 then r.Main_OnCommand(command, 0) end
            end
            if r.ImGui_RadioButton(ctx, 'Off', mode=='off') then updates.set_mode('off') end
        end
        r.ImGui_Separator(ctx)
        SettingsUI.section(ctx, 'LANGUAGE')
        for i, lang in ipairs(I18n.LANGUAGES) do
            if i>1 then r.ImGui_SameLine(ctx) end
            if r.ImGui_RadioButton(ctx, lang.label .. '##language_' .. lang.id, I18n.GetLanguage()==lang.id) then I18n.SetLanguage(lang.id) end
        end
        -- Use the actual layout height as the next frame's minimum, so
        -- viewport auto-fit cannot introduce scrolling when content grows.
        local _, spacing_y = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_ItemSpacing())
        content_height = math.ceil(r.ImGui_GetCursorPosY(ctx) - (spacing_y or 0) + padding_y + 2.5)
        if r.ImGui_IsWindowFocused(ctx, r.ImGui_FocusedFlags_RootAndChildWindows())
            and not r.ImGui_IsAnyItemActive(ctx) and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape()) then open=false end
    end
    r.ImGui_End(ctx)
    Theme.PopFont(ctx)
    r.ImGui_PopStyleVar(ctx, vars)
    r.ImGui_PopStyleColor(ctx, colors)
    if open then r.defer(loop) end
end
r.defer(loop)
