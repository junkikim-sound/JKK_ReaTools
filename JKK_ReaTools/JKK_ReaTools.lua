--========================================================
-- @description JKK ReaTools
-- @author Junki Kim
-- @version 1.1.0
-- @changelog
--   Add a resizable vertical panel layout, a compact toolbar, and a separate settings window.
--   Keep color controls in the integrated Color panel and remove the standalone launcher.
--   Install Split Dyn, Split & Takes, and Split Grid as separate Main actions.
--   Refine ItemTool controls and add options for update notifications.
-- @provides
--   [main] Actions/JKK_ReaTools_Split Dyn.lua
--   [main] Actions/JKK_ReaTools_Split & Takes.lua
--   [main] Actions/JKK_ReaTools_Split Grid.lua
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_GlobalSampler.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Home.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Loopmaker.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_MediaBrowser.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Note.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Profiler.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Renamer.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Renderer.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Search.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Setting.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Theme.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_TrackManager.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Variator.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_Visualizer.png
--   [nomain] Modules/Icons/JKK_ReaTools/Launcher_XYPad.png
--   [nomain] Modules/JKK_ReaTools_Launcher.lua
--   [nomain] Modules/JKK_ReaTools_NEW_ColorPaletteLite.lua
--   [nomain] Modules/JKK_ReaTools_NEW_ItemTool.lua
--   [nomain] Modules/JKK_ReaTools_NEW_RenamerLite.lua
--   [nomain] Modules/JKK_ReaTools_NEW_TrackTool.lua
--   [nomain] Modules/JKK_TakeMarker_Peaks.lua
-- @about
--   Install JKK Shared alongside this package.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_root = jkk_dir:gsub("[^/\\]+[/\\]$", "")
local jkk_shared_dir = jkk_root .. "JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "reatools", debug.getinfo(1, "S").source:sub(2))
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

local RPR = reaper
local WindowChrome = dofile(jkk_shared_dir .. 'JKK_WindowChrome.lua')

local update_banner_dismissed = false

local function DrawUpdateToolbarNotice(ctx, height, updates, notice)
    local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
    local clicked = RPR.ImGui_InvisibleButton(ctx, '##JKK_UpdateBanner', height, height)
    local hovered = RPR.ImGui_IsItemHovered(ctx)
    local dl = RPR.ImGui_GetWindowDrawList(ctx)
    RPR.ImGui_DrawList_AddCircleFilled(dl, x + height * 0.5, y + height * 0.5, math.max(1, height * 0.16), 0xED5454FF)
    if hovered then
        WindowChrome.update_tooltip(ctx, notice)
        if RPR.ImGui_IsMouseClicked(ctx, 1) then update_banner_dismissed = true end
    end
    if clicked and updates.open then updates.open() end
end

-- 토글 액션: 실행 중에는 액션 State가 On, 다시 실행하면 창이 닫힘 (다중 인스턴스 방지)
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function()
    reaper.DeleteExtState("JKK_ReaTools", "heartbeat", false)
    if reaper.set_action_options then reaper.set_action_options(8) end
end)
local ctx = RPR.ImGui_CreateContext("JKK_ReaTools")

---------------------------------------------------------
-- USER CONFIG: PANEL WIDTHS
---------------------------------------------------------
local PANEL_DEFAULT_WIDTHS = {
    A = 220, -- Project Memo
    B = 450, -- Controller
    C = 550, -- Rename / Take
    D = 550, -- Item Tools (items only)
    E = 500, -- Color
}

local PANEL_MIN_WIDTHS = {
    A = 160, -- Project Memo
    B = 280, -- Controller
    C = 428, -- Rename / Take
    D = 325, -- Item Tools
    E = 450, -- Color
}

local SPLITTER_WIDTH = 9
local PANEL_VERTICAL_HEIGHTS = { A = 145, B = 290, C = 315, D = 375, E = 265 }

---------------------------------------------------------
-- USER CONFIG: UI ZOOM
---------------------------------------------------------
local DESIGN_WINDOW_WIDTH = 1900
local DESIGN_WINDOW_HEIGHT = 440
local DESIGN_CONTENT_HEIGHT = 260
local BASE_FONT_SIZE = 13
local UI_SCALE_MIN = 0.2
local UI_SCALE_MAX = 2.0
local UI_SCALE_AUTO_MIN = 0.2

local UI_ZOOM_DEFAULTS = {
    auto = true,
    follow_height = true,
    size = 1.0
}

local zoom_state_section = "JKK_ReaTools_Zoom"
local function LoadZoomSetting(key, default)
    local value = RPR.GetExtState(zoom_state_section, key)
    if value == "" then return default end
    if type(default) == "boolean" then return value == "1" end
    return tonumber(value) or default
end

local ui_zoom = {
    auto = LoadZoomSetting("auto", UI_ZOOM_DEFAULTS.auto),
    follow_height = LoadZoomSetting("fit_height", UI_ZOOM_DEFAULTS.follow_height),
    size = LoadZoomSetting("size", UI_ZOOM_DEFAULTS.size)
}
local layout = {vertical = RPR.GetExtState("JKK_ReaTools", "vertical_layout") == "1"}

local function SaveZoomSettings()
    RPR.SetExtState(zoom_state_section, "auto", ui_zoom.auto and "1" or "0", true)
    RPR.SetExtState(zoom_state_section, "fit_height", ui_zoom.follow_height and "1" or "0", true)
    RPR.SetExtState(zoom_state_section, "size", string.format("%.2f", ui_zoom.size), true)
end

JKK_UI_SCALE = 1.0
local ui_font_size = BASE_FONT_SIZE
local function S(value) return value * JKK_UI_SCALE end

local function UpdateUIScale(window_width, window_height, needed_width)
    if not window_width or not window_height
        or window_width <= 0 or window_height <= 0 then return end

    local auto_factor = 1.0
    if ui_zoom.auto then
        auto_factor = window_width / math.max(1, needed_width or DESIGN_WINDOW_WIDTH)
        if ui_zoom.follow_height and not layout.vertical then
            auto_factor = math.min(auto_factor, window_height / DESIGN_CONTENT_HEIGHT)
        end
        auto_factor = math.max(UI_SCALE_AUTO_MIN, auto_factor)
    end

    local raw = auto_factor * ui_zoom.size
    if layout.vertical then raw = math.min(raw, window_width / needed_width) end
    raw = math.max(UI_SCALE_MIN, math.min(UI_SCALE_MAX, raw))

    ui_font_size = math.max(6, math.floor(BASE_FONT_SIZE * raw * 2 + 0.5) / 2)
    JKK_UI_SCALE = ui_font_size / BASE_FONT_SIZE
end

---------------------------------------------------------
-- Shared Bottom Block Helper
---------------------------------------------------------
local lower_block_heights = {}

function JKK_DrawLowerBlock(draw_ctx, id, draw_fn)
    if layout.vertical then
        RPR.ImGui_Separator(draw_ctx)
        return draw_fn()
    end
    local _, gap = RPR.ImGui_GetStyleVar(draw_ctx, RPR.ImGui_StyleVar_ItemSpacing())
    gap = gap or S(6)
    local line_gap = math.ceil(gap)
    local start_y = math.ceil(RPR.ImGui_GetCursorPosY(draw_ctx))
    local _, avail_h = RPR.ImGui_GetContentRegionAvail(draw_ctx)
    local bottom_y = math.floor(RPR.ImGui_GetCursorPosY(draw_ctx) + avail_h)

    local own_h = lower_block_heights[id] or 0

    local sep_y = math.max(start_y, bottom_y - own_h - line_gap - 1)
    RPR.ImGui_SetCursorPosY(draw_ctx, sep_y)
    RPR.ImGui_Separator(draw_ctx)

    local block_y = math.max(sep_y + 1 + line_gap, bottom_y - own_h)
    RPR.ImGui_SetCursorPosY(draw_ctx, block_y)
    local result = draw_fn()

    local measured = RPR.ImGui_GetCursorPosY(draw_ctx) - gap - block_y
    lower_block_heights[id] = math.max(0, math.ceil(measured - 0.05))
    return result
end

---------------------------------------------------------
-- Module Loading
---------------------------------------------------------
local open = true
local last_dock_id = math.tointeger(RPR.GetExtState("JKK_ReaTools", "last_dock_id"))
if not last_dock_id or last_dock_id == 0 then last_dock_id = ~0 end
local pending_dock_id
local DOCK_POPUP_ID = "##JKK_ReaTools_DockMenu"
local prev_project_state_count = RPR.GetProjectStateChangeCount(0)
local current_project_state_count = prev_project_state_count

local script_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local function ResolveModulePath(file_name)
    return script_dir .. "Modules/" .. file_name
end

local theme_path = jkk_shared_dir .. "JKK_Theme_Core.lua"
local Theme = (RPR.file_exists(theme_path) and dofile(theme_path)) or {
    ApplyTheme       = function() return 0, 0 end,
    PushButton       = function() end,
    PopButton        = function() end,
    PushText         = function() end,
    PopText          = function() end,
    PushFont         = function() end,
    PopFont          = function() end,
    GetColor         = function() return 0xEDEDEDFF end,
    GetSplitterColor = function() return 0x3C3C3CFF end,
    OpenEditor       = function() end,
}
local ApplyTheme = Theme.ApplyTheme

local function load_module(file_name, directory, optional)
    local full_path = directory and (directory .. file_name) or ResolveModulePath(file_name)
    if not RPR.file_exists(full_path) then
        if optional then return nil end
        RPR.MB("Error: Module file not found at " .. full_path, "Module Load Error: File Not Found", 0)
        return nil
    end

    local status, result = pcall(dofile, full_path)
    if not status then
        RPR.MB(
            "Error executing module:\n" .. file_name .. "\n\nError Message:\n" .. tostring(result),
            "Module Execution Error",
            0
        )
        return nil
    end
    return result
end

-- SelectionManager를 가장 먼저 로드하여 하위 모듈들이 _G.JKK_SelectionManager를 공유하도록 보장
-- One undo gesture manager shared by the Item and Track controllers.
local GestureUndo = load_module("JKK_GestureUndo.lua", jkk_shared_dir)
_G.JKK_GestureUndo = GestureUndo
local Undo = load_module("JKK_UndoLabels.lua", jkk_shared_dir)
-- Shared language setting (ExtState JKK_ReaTools/language); T() translates long text.
local I18n = load_module("JKK_I18n.lua", jkk_shared_dir)
local T = (I18n and I18n.T) or function(text) return text end
local sel_mgr              = load_module("JKK_SelectionManager.lua", jkk_shared_dir)
local item_module          = load_module("JKK_ReaTools_NEW_ItemTool.lua")
local track_module         = load_module("JKK_ReaTools_NEW_TrackTool.lua")
local renamer_lite_module  = load_module("JKK_ReaTools_NEW_RenamerLite.lua")
local color_palette_module = load_module("JKK_ReaTools_NEW_ColorPaletteLite.lua")
local track_manager_dir = script_dir .. "../JKK_TrackManager/Modules/"
local track_manager_core   = load_module("JKK_TrackManager_Core.lua", track_manager_dir, true)
_G.JKK_TrackManagerCore = track_manager_core
local track_manager_ui_lib = load_module("JKK_TrackManager_UI.lua", track_manager_dir, true)
local track_manager_view   = (track_manager_ui_lib and track_manager_ui_lib.Create and track_manager_core)
    and track_manager_ui_lib.Create({core = track_manager_core, theme = Theme}) or nil

-- Top bar launcher for the JKK window scripts (Modules/JKK_ReaTools_Launcher.lua)
local launcher_lib = load_module("JKK_ReaTools_Launcher.lua")
local launcher = (launcher_lib and launcher_lib.Create) and launcher_lib.Create({
    theme = Theme,
    i18n = I18n,
    root_dir = jkk_root,
}) or nil

-- Controller Abs/Rel mode, shared with the Item/Track tool modules.
JKK_RELATIVE_MODE = (RPR.GetExtState("JKK_ReaTools", "relative_mode") == "1")
local function SetRelativeMode(on)
    JKK_RELATIVE_MODE = on and true or false
    RPR.SetExtState("JKK_ReaTools", "relative_mode", JKK_RELATIVE_MODE and "1" or "0", true)
end

---------------------------------------------------------
-- Project Memo
---------------------------------------------------------
local project_note = ""
local stored_project_note = ""
local memo_input_active = false
local last_project_ptr = nil

local function ReadProjectNote(proj)
    local retval, note = RPR.GetProjExtState(proj or 0, "JKK_ReaTools_Note", "project_note")
    if retval <= 0 then
        retval, note = RPR.GetProjExtState(proj or 0, "JKK_ReaTools_Note", "Project_note")
    end
    return (retval > 0) and note or ""
end

local function LoadProjectNote()
    project_note = ReadProjectNote(0)
    stored_project_note = project_note
end

-- Do not write to project state on every keystroke. Commit a single named
-- undo point after editing ends (focus loss), only if the text changed.
local function SaveProjectNoteIfChanged()
    if project_note == stored_project_note then return false end
    if GestureUndo then GestureUndo.Finish() end
    RPR.Undo_BeginBlock2(0)
    RPR.SetProjExtState(0, "JKK_ReaTools_Note", "project_note", project_note)
    RPR.SetProjExtState(0, "JKK_ReaTools_Note", "Project_note", project_note)
    if RPR.MarkProjectDirty then RPR.MarkProjectDirty(0) end
    -- 8 = extension/misc configuration undo state (Project ExtState).
    RPR.Undo_EndBlock2(0, Undo.Label("memo.save_project_note"), 8)
    stored_project_note = project_note
    return true
end

LoadProjectNote()

---------------------------------------------------------
-- Selection Context (Powered by JKK_SelectionManager)
---------------------------------------------------------
local current_mode = "None"
local mode_focus_active = false
local function IsCurrentModeActive()
    if not sel_mgr then return false end
    local _, active = sel_mgr.GetMode()
    return mode_focus_active and active
end

local function UpdateFocusMode(is_window_focused)
    if not sel_mgr then
        current_mode = "None"
        mode_focus_active = false
        return current_mode
    end

    current_mode, mode_focus_active = sel_mgr.Update(is_window_focused)
    return current_mode
end

---------------------------------------------------------
-- Panels: Visibility, Order, Widths
---------------------------------------------------------
local panel_state_section = "JKK_ReaTools_Panels"
local panel_width_state_section = "JKK_ReaTools_PanelWidths"
local panel_height_state_section = "JKK_ReaTools_PanelHeights"
local panel_ids = { "A", "B", "C", "D", "E" }

local panel_titles = {
    A = "Project Memo",
    B = "Controller",
    C = "Rename / Take",
    D = "Item Tools",
    E = "Color",
}

local PANEL_DEFAULT_VISIBLE = { A = true, B = true, C = true, D = true, E = true }

local function LoadPanelVisibility()
    local visible = {}
    for _, id in ipairs(panel_ids) do
        local saved = RPR.GetExtState(panel_state_section, "visible_" .. id)
        if saved == "" then
            visible[id] = PANEL_DEFAULT_VISIBLE[id]
        else
            visible[id] = saved == "1"
        end
    end
    return visible
end

local panel_visible = LoadPanelVisibility()

local function SavePanelVisibility()
    for _, id in ipairs(panel_ids) do
        RPR.SetExtState(panel_state_section, "visible_" .. id, panel_visible[id] and "1" or "0", true)
    end
end

local function LoadPanelBaseWidths()
    local base = {}
    for _, id in ipairs(panel_ids) do
        local value = tonumber(RPR.GetExtState(panel_width_state_section, "px_" .. id))
        base[id] = (value and value > 0) and value or PANEL_DEFAULT_WIDTHS[id]
    end
    return base
end

local panel_base_widths = LoadPanelBaseWidths()

local function SavePanelBaseWidths()
    for _, id in ipairs(panel_ids) do
        RPR.SetExtState(panel_width_state_section, "px_" .. id,
            string.format("%.1f", panel_base_widths[id]), true)
    end
end

local function LoadPanelOrder()
    local saved = RPR.GetExtState(panel_state_section, "order")
    local order, seen = {}, {}
    for id in (saved or ""):gmatch("[ABCDE]") do
        if not seen[id] then
            order[#order + 1] = id
            seen[id] = true
        end
    end
    for _, id in ipairs(panel_ids) do
        if not seen[id] then order[#order + 1] = id end
    end
    return order
end

local panel_order = LoadPanelOrder()
local panel_heights = {}
for _, id in ipairs(panel_ids) do
    local saved = tonumber(RPR.GetExtState(panel_height_state_section, id))
    panel_heights[id] = math.max(1, saved or PANEL_VERTICAL_HEIGHTS[id])
end

local function SavePanelOrder()
    RPR.SetExtState(panel_state_section, "order", table.concat(panel_order, ","), true)
end

local function SwapPanelOrder(source_id, target_id)
    if not source_id or not target_id or source_id == target_id then return end
    local source_index, target_index
    for i, id in ipairs(panel_order) do
        if id == source_id then source_index = i end
        if id == target_id then target_index = i end
    end
    if source_index and target_index then
        panel_order[source_index], panel_order[target_index] = panel_order[target_index], panel_order[source_index]
        SavePanelOrder()
    end
end

local function ResetLayout()
    panel_order = {}
    for i, id in ipairs(panel_ids) do panel_order[i] = id end
    SavePanelOrder()
    for _, id in ipairs(panel_ids) do
        panel_base_widths[id] = PANEL_DEFAULT_WIDTHS[id]
        panel_heights[id] = PANEL_VERTICAL_HEIGHTS[id]
        RPR.DeleteExtState(panel_height_state_section, id, true)
        panel_visible[id] = PANEL_DEFAULT_VISIBLE[id]
    end
    SavePanelBaseWidths()
    SavePanelVisibility()
end

local function GetVisiblePanelIds()
    local ids = {}
    for _, id in ipairs(panel_order) do
        if panel_visible[id] then
            ids[#ids + 1] = id
        end
    end
    return ids
end

local function ComputePanelWidths(ids, total_width)
    local widths, sum = {}, 0
    for _, id in ipairs(ids) do
        widths[id] = math.max(PANEL_MIN_WIDTHS[id], panel_base_widths[id]) * JKK_UI_SCALE
        sum = sum + widths[id]
    end
    local fill = (sum > 0) and (total_width / sum) or 1
    for _, id in ipairs(ids) do widths[id] = math.max(1, math.floor(widths[id] * fill)) end
    return widths, fill
end

local design_width_cache = nil
local splitter_dragging = false

local function GetDesignWidth()
    if design_width_cache and splitter_dragging then return design_width_cache end
    local sum, count = 0, 0
    for _, id in ipairs(panel_ids) do
        if panel_visible[id] then
            sum = sum + math.max(PANEL_MIN_WIDTHS[id], panel_base_widths[id])
            count = count + 1
        end
    end
    if count == 0 then return DESIGN_WINDOW_WIDTH end
    design_width_cache = sum + SPLITTER_WIDTH * (count - 1) + 20
    return design_width_cache
end

local function GetWindowBounds()
    local width, widest, tallest, total_height, count = 0, 0, 0, 0, 0
    for _, id in ipairs(GetVisiblePanelIds()) do
        width = width + PANEL_MIN_WIDTHS[id]
        widest = math.max(widest, PANEL_MIN_WIDTHS[id])
        tallest = math.max(tallest, PANEL_VERTICAL_HEIGHTS[id])
        total_height = total_height + PANEL_VERTICAL_HEIGHTS[id]
        count = count + 1
    end
    local vertical_width = math.max(300, widest + 48)
    if layout.vertical then
        local min_height = math.min(540, 102 + math.ceil(total_height * 0.48)) + count * 12
        return vertical_width, math.max(150, min_height), vertical_width
    end
    local min_scale = math.min(1, math.max(0.7, ui_zoom.size))
    local min_width = math.ceil(width * min_scale + SPLITTER_WIDTH * math.max(0, count - 1) + 32)
    local min_height = math.ceil(tallest * min_scale + 74 + count * 8)
    return math.max(340, min_width), math.ceil(math.max(150, min_height) * 0.5)
end

local pending_panel_swap = nil

-- Controller Abs / Rel switch: a pill-shaped track with a sliding thumb
-- (the thumb is drawn only; clicks go to the left/right half under the mouse).
-- The thumb eases toward the selected side, so toggling animates left/right.
local mode_switch_anim = JKK_RELATIVE_MODE and 1 or 0
local mode_switch_time = nil

local function ColorLuma(c)
    return (((c >> 24) & 255) * 0.299 + ((c >> 16) & 255) * 0.587 + ((c >> 8) & 255) * 0.114) / 255
end

local function MixColor(a, b, t)
    local function ch(c, s) return (c >> s) & 255 end
    local function m(s) return math.floor(ch(a, s) + (ch(b, s) - ch(a, s)) * t + 0.5) end
    return (m(24) << 24) | (m(16) << 16) | (m(8) << 8) | m(0)
end

local function DrawModeSwitch(width, height)
    RPR.ImGui_SameLine(ctx, 0, 0)
    local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
    local w, h = math.max(S(40), width), math.max(S(12), height)
    if RPR.ImGui_InvisibleButton(ctx, "##JKK_CtrlModeSwitch", w, h) then
        local mx = RPR.ImGui_GetMousePos(ctx)
        SetRelativeMode(mx >= x + w / 2)
    end
    local hovered = RPR.ImGui_IsItemHovered(ctx)
    if hovered then
        local mx = RPR.ImGui_GetMousePos(ctx)
        RPR.ImGui_SetTooltip(ctx, (mx >= x + w / 2)
            and T("Relative: each item/track keeps its own value and moves by the same amount")
            or T("Absolute: every selected item/track gets the same value"))
    end

    -- Animate the thumb (frame-rate independent ease toward the target side).
    local now = RPR.time_precise()
    local dt = mode_switch_time and math.min(0.1, now - mode_switch_time) or 0
    mode_switch_time = now
    local target = JKK_RELATIVE_MODE and 1 or 0
    mode_switch_anim = mode_switch_anim + (target - mode_switch_anim) * math.min(1, dt * 16)
    if math.abs(target - mode_switch_anim) < 0.002 then mode_switch_anim = target end

    local dl = RPR.ImGui_GetWindowDrawList(ctx)
    local base = Theme.GetColor("base_bg")
    local track_col = Theme.GetColor("control_bg")
    local text_col = Theme.GetColor("text_main")
    local accent = Theme.GetColor("accent_main")
    if hovered then track_col = MixColor(track_col, text_col, 0.08) end
    local r = h / 2
    RPR.ImGui_DrawList_AddRectFilled(dl, x, y, x + w, y + h, track_col, r)

    local pad = math.max(1, math.floor(S(2)))
    local half = (w - pad * 2) / 2
    local tx = x + pad + half * mode_switch_anim
    RPR.ImGui_DrawList_AddRectFilled(dl, tx, y + pad, tx + half, y + h - pad, accent, r - pad)

    local on_thumb = (ColorLuma(accent) > 0.6) and MixColor(base, 0x000000FF, 0.3) or 0xFFFFFFFF
    local muted = MixColor(text_col, base, 0.45)
    for i, label in ipairs({ "Abs", "Rel" }) do
        local cx = x + pad + half * (i - 1) + half / 2
        local tw, th = RPR.ImGui_CalcTextSize(ctx, label)
        -- Label color follows the thumb: fully "on" when the thumb is under it.
        local cover = (i == 1) and (1 - mode_switch_anim) or mode_switch_anim
        RPR.ImGui_DrawList_AddText(dl, cx - tw / 2, y + (h - th) / 2, MixColor(muted, on_thumb, cover), label)
    end
end

local function DrawPanelHeader(panel_id)
    local available_width = select(1, RPR.ImGui_GetContentRegionAvail(ctx))
    local header_title = (panel_id == "D" and current_mode == "Track")
        and "Track Manager" or panel_titles[panel_id]
    local label = header_title .. "##PanelHeader_" .. panel_id

    RPR.ImGui_PushStyleColor(ctx, RPR.ImGui_Col_Button(), 0x00000000)
    RPR.ImGui_PushStyleColor(ctx, RPR.ImGui_Col_ButtonHovered(), 0x00000000)
    RPR.ImGui_PushStyleColor(ctx, RPR.ImGui_Col_ButtonActive(), 0x00000000)
    Theme.PushFont(ctx, JKK_UI_SCALE, "heading")
    Theme.PushText(ctx, "accent")
    RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_FramePadding(), 0, 0)
    RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_ButtonTextAlign(), 0, 0.5)
    RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_FrameBorderSize(), 0)

    local header_height = math.max(S(15), RPR.ImGui_GetTextLineHeight(ctx) + S(2))
    -- Controller panel: Abs / Rel toggle at the right end of its title row.
    local show_mode_toggle = (panel_id == "B") and (current_mode == "Item" or current_mode == "Track")
    local toggle_w = show_mode_toggle and S(76) or 0
    RPR.ImGui_Button(ctx, label, math.max(1, available_width - toggle_w), header_height)
    RPR.ImGui_PopStyleVar(ctx, 3)
    Theme.PopText(ctx)
    Theme.PopFont(ctx)
    RPR.ImGui_PopStyleColor(ctx, 3)

    -- Drawn after the drag/drop handlers below, which must stay bound to the title button.
    local function DrawModeToggle()
        if not show_mode_toggle then return end
        DrawModeSwitch(toggle_w, header_height)
    end

    if RPR.ImGui_BeginDragDropSource(ctx) then
        RPR.ImGui_SetDragDropPayload(ctx, "JKK_REATOOLS_PANEL", panel_id)
        RPR.ImGui_Text(ctx, "Move " .. header_title)
        RPR.ImGui_EndDragDropSource(ctx)
    end

    if RPR.ImGui_BeginDragDropTarget(ctx) then
        local accepted, payload = RPR.ImGui_AcceptDragDropPayload(ctx, "JKK_REATOOLS_PANEL", nil)
        if accepted and payload and payload ~= panel_id then
            pending_panel_swap = { payload, panel_id }
        end
        RPR.ImGui_EndDragDropTarget(ctx)
    end

    DrawModeToggle()
end

local function DrawSplitter(index, left_id, right_id, fill, height, splitter_width)
    RPR.ImGui_InvisibleButton(ctx, "##JKK_Splitter_" .. index, splitter_width, height)
    local hovered = RPR.ImGui_IsItemHovered(ctx)
    local active = RPR.ImGui_IsItemActive(ctx)
    if hovered or active then
        RPR.ImGui_SetMouseCursor(ctx, RPR.ImGui_MouseCursor_ResizeEW())
    end

    local min_x, min_y = RPR.ImGui_GetItemRectMin(ctx)
    local max_x, max_y = RPR.ImGui_GetItemRectMax(ctx)
    local line_x = math.floor((min_x + max_x) / 2) + 0.5
    local color = Theme.GetSplitterColor(active, hovered)
    RPR.ImGui_DrawList_AddLine(RPR.ImGui_GetWindowDrawList(ctx),
        line_x, min_y + S(4), line_x, max_y - S(4), color, active and 2 or 1)

    if active then
        local delta_x = RPR.ImGui_GetMouseDelta(ctx)
        if delta_x and delta_x ~= 0 then
            local delta = delta_x / (JKK_UI_SCALE * fill)
            local old_left = math.max(PANEL_MIN_WIDTHS[left_id], panel_base_widths[left_id])
            local new_left = math.max(PANEL_MIN_WIDTHS[left_id], old_left + delta)
            local applied = new_left - old_left
            local old_right = math.max(PANEL_MIN_WIDTHS[right_id], panel_base_widths[right_id])
            panel_base_widths[left_id] = new_left
            panel_base_widths[right_id] = math.max(PANEL_MIN_WIDTHS[right_id], old_right - applied)
        end
    end
    if RPR.ImGui_IsItemActivated(ctx) then splitter_dragging = true end
    if RPR.ImGui_IsItemDeactivated(ctx) then
        splitter_dragging = false
        SavePanelBaseWidths()
    end
end

---------------------------------------------------------
-- Settings Popup & Top Bar
---------------------------------------------------------
local settings = {open = false, focus = false}
local OpenProjectDirectory
local settings_drag_scale
local settings_zoom_dirty = false

local function DrawSettingsWindow()
    if not settings.open then
        settings.focused = false
        settings_drag_scale = nil
        if settings_zoom_dirty then
            SaveZoomSettings()
            settings_zoom_dirty = false
        end
        return
    end

    local popup_scale = settings_drag_scale or 1
    local function S(value) return value * popup_scale end
    local style_count, color_count = ApplyTheme(ctx, popup_scale)
    RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_ItemSpacing(), S(8), S(6))
    RPR.ImGui_SetNextWindowSizeConstraints(ctx, S(320), 0, S(320), 16384)
    if settings.focus then
        RPR.ImGui_SetNextWindowFocus(ctx)
        settings.focus = false
    end
    local flags = WindowChrome.flags() | RPR.ImGui_WindowFlags_AlwaysAutoResize()
        | RPR.ImGui_WindowFlags_NoResize() | RPR.ImGui_WindowFlags_NoDocking()
        | RPR.ImGui_WindowFlags_NoScrollbar() | RPR.ImGui_WindowFlags_NoScrollWithMouse()
    local visible, open_flag = RPR.ImGui_Begin(ctx, "JKK Settings", true, flags)
    settings.open = open_flag
    settings.focused = visible and RPR.ImGui_IsWindowFocused(ctx, RPR.ImGui_FocusedFlags_RootAndChildWindows())
    if not visible then
        RPR.ImGui_PopStyleVar(ctx, style_count + 1)
        RPR.ImGui_PopStyleColor(ctx, color_count)
        return
    end
    Theme.PushFont(ctx, popup_scale, "topbar")
    if WindowChrome.header(ctx, "JKK Settings", "settings") then settings.open = false end

    -- 1. Selection & Range Detection
    RPR.ImGui_TextDisabled(ctx, T("Selection & Range Detection"))

    local range_mode_items = { "Ignore", "Regions / Markers", "Items in Range" }
    local function DrawRangeMode(id, mode, set_mode)
        local width, height = S(155), RPR.ImGui_GetFrameHeight(ctx)
        local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
        local preview = range_mode_items[mode + 1] or range_mode_items[1]
        local tw, th = RPR.ImGui_CalcTextSize(ctx, preview)
        local dl = RPR.ImGui_GetWindowDrawList(ctx)
        local color = RPR.ImGui_GetStyleColor(ctx, RPR.ImGui_Col_Text())
        RPR.ImGui_SetNextItemWidth(ctx, width)
        RPR.ImGui_SetNextWindowSizeConstraints(ctx, 0, S(80), 16384, 16384)
        local expanded = RPR.ImGui_BeginCombo(ctx, id, "", RPR.ImGui_ComboFlags_HeightLarge())
        local field_width = width - height
        RPR.ImGui_DrawList_PushClipRect(dl, x, y, x + field_width, y + height, true)
        RPR.ImGui_DrawList_AddText(dl, x + math.max(0, (field_width - tw) * 0.5), y + (height - th) * 0.5, color, preview)
        RPR.ImGui_DrawList_PopClipRect(dl)
        if expanded then
            RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_SelectableTextAlign(), 0.5, 0.5)
            for index, label in ipairs(range_mode_items) do
                if RPR.ImGui_Selectable(ctx, label, mode == index - 1) and set_mode then set_mode(index - 1) end
                if mode == index - 1 then RPR.ImGui_SetItemDefaultFocus(ctx) end
            end
            RPR.ImGui_PopStyleVar(ctx, 1)
            RPR.ImGui_EndCombo(ctx)
        end
    end

    RPR.ImGui_AlignTextToFramePadding(ctx)
    RPR.ImGui_Text(ctx, "Time Selection")
    RPR.ImGui_SameLine(ctx, S(115))
    local ts_mode = sel_mgr and sel_mgr.GetTimeSelectionMode() or 1
    DrawRangeMode("##TimeSelDetectMode", ts_mode, sel_mgr and sel_mgr.SetTimeSelectionMode)
    if RPR.ImGui_IsItemHovered(ctx) then
        RPR.ImGui_SetTooltip(ctx, T("Choose what to target when Time Selection changes:\n- Ignore: Do not change target mode\n- Regions / Markers: Target regions & markers inside range\n- Items in Range: Auto-select media items overlapping range"))
    end

    RPR.ImGui_AlignTextToFramePadding(ctx)
    RPR.ImGui_Text(ctx, "Loop Points")
    RPR.ImGui_SameLine(ctx, S(115))
    local loop_mode = sel_mgr and sel_mgr.GetLoopPointsMode() or 0
    DrawRangeMode("##LoopPointsDetectMode", loop_mode, sel_mgr and sel_mgr.SetLoopPointsMode)
    if RPR.ImGui_IsItemHovered(ctx) then
        RPR.ImGui_SetTooltip(ctx, T("Choose what to target when Loop Points change:\n- Ignore: Do not change target mode\n- Regions / Markers: Target regions & markers inside loop\n- Items in Range: Auto-select media items overlapping loop"))
    end

    if sel_mgr then
        local sel_settings = sel_mgr.GetSettings()
        local arr_changed, new_arr = RPR.ImGui_Checkbox(ctx, "Arrange Click Selects Track", sel_settings.arrange_selects_track)
        if arr_changed then
            sel_mgr.SetSetting("arrange_selects_track", new_arr)
        end
        if RPR.ImGui_IsItemHovered(ctx) then
            RPR.ImGui_SetTooltip(ctx, T("When on, clicking an item in the arrange view also selects its track."))
        end
    end

    -- 2. Panels Visibility & Layout
    RPR.ImGui_Spacing(ctx)
    RPR.ImGui_Separator(ctx)
    RPR.ImGui_TextDisabled(ctx, "Panels")

    for i, id in ipairs(panel_ids) do
        local vis_changed, new_vis = RPR.ImGui_Checkbox(ctx, panel_titles[id] .. "##Vis_" .. id, panel_visible[id])
        if vis_changed then
            panel_visible[id] = new_vis
            SavePanelVisibility()
        end
        if i % 2 == 1 and i < #panel_ids then
            RPR.ImGui_SameLine(ctx, S(145))
        end
    end

    if RPR.ImGui_Button(ctx, "Reset Layout", S(110), 0) then
        ResetLayout()
    end
    local layout_changed, vertical = RPR.ImGui_Checkbox(ctx, "Vertical layout", layout.vertical)
    if layout_changed then
        layout.vertical = vertical
        RPR.SetExtState("JKK_ReaTools", "vertical_layout", vertical and "1" or "0", true)
    end

    -- 3. UI Zoom
    RPR.ImGui_Spacing(ctx)
    RPR.ImGui_Separator(ctx)
    RPR.ImGui_TextDisabled(ctx, "UI Zoom")

    local auto_changed, new_auto = RPR.ImGui_Checkbox(ctx, "Auto Fit Width", ui_zoom.auto)
    if auto_changed then
        ui_zoom.auto = new_auto
        SaveZoomSettings()
    end

    RPR.ImGui_SameLine(ctx, S(145))
    RPR.ImGui_BeginDisabled(ctx, not ui_zoom.auto or layout.vertical)
    local height_changed, new_height = RPR.ImGui_Checkbox(ctx, "Fit Height", ui_zoom.follow_height)
    if height_changed then
        ui_zoom.follow_height = new_height
        SaveZoomSettings()
    end
    RPR.ImGui_EndDisabled(ctx)

    RPR.ImGui_AlignTextToFramePadding(ctx)
    RPR.ImGui_Text(ctx, "Scale")
    RPR.ImGui_SameLine(ctx, S(55))
    RPR.ImGui_SetNextItemWidth(ctx, S(145))
    local size_changed, new_size = RPR.ImGui_SliderDouble(ctx, "##UIZoomSize", ui_zoom.size, 0.5, 1.8, "%.2fx")
    if size_changed then
        ui_zoom.size = new_size
        settings_zoom_dirty = true
    end
    settings_drag_scale = RPR.ImGui_IsItemActive(ctx) and popup_scale or nil
    if settings_zoom_dirty and not settings_drag_scale then
        SaveZoomSettings()
        settings_zoom_dirty = false
    end
    RPR.ImGui_SameLine(ctx, 0, S(6))
    if RPR.ImGui_Button(ctx, "Reset##ZoomReset", S(52), 0) then
        ui_zoom.auto = UI_ZOOM_DEFAULTS.auto
        ui_zoom.follow_height = UI_ZOOM_DEFAULTS.follow_height
        ui_zoom.size = UI_ZOOM_DEFAULTS.size
        SaveZoomSettings()
    end

    local updates = rawget(_G, 'JKK_UpdateNotice')
    if updates and updates.mode and updates.set_mode then
        RPR.ImGui_Separator(ctx)
        RPR.ImGui_TextDisabled(ctx, "Update notifications")
        local mode = updates.mode()
        if RPR.ImGui_RadioButton(ctx, "Red dot", mode == "dot") then updates.set_mode("dot"); mode = "dot" end
        if RPR.ImGui_RadioButton(ctx, "Window on REAPER startup", mode == "startup") then
            updates.set_mode("startup")
            mode = "startup"
        end
        if mode == "startup" then
            RPR.ImGui_SameLine(ctx, 0, S(12))
            if RPR.ImGui_Button(ctx, "Open JKK Startup") then
                local startup = dofile(jkk_shared_dir .. "JKK_Startup_Core.lua")
                local command = startup.script_command(RPR, "JKK_Shared/JKK_Startup.lua")
                if command > 0 then RPR.Main_OnCommand(command, 0) end
            end
        end
        if RPR.ImGui_RadioButton(ctx, "Off", mode == "off") then updates.set_mode("off") end
    end

    -- 4. Language (shared with every JKK script via ExtState JKK_ReaTools/language)
    if I18n then
        RPR.ImGui_Spacing(ctx)
        RPR.ImGui_Separator(ctx)
        RPR.ImGui_TextDisabled(ctx, "Language")
        local cur_lang = I18n.GetLanguage()
        for i, lang in ipairs(I18n.LANGUAGES) do
            if i > 1 then RPR.ImGui_SameLine(ctx, S(145)) end
            if RPR.ImGui_RadioButton(ctx, lang.label .. "##JKK_Lang_" .. lang.id, cur_lang == lang.id) then
                I18n.SetLanguage(lang.id)
            end
            if RPR.ImGui_IsItemHovered(ctx) then
                RPR.ImGui_SetTooltip(ctx, T("Language for long tooltips and descriptions.\nShort UI labels stay in English."))
            end
        end
    end

    -- 5. Tools & Theme
    RPR.ImGui_Spacing(ctx)
    RPR.ImGui_Separator(ctx)
    RPR.ImGui_TextDisabled(ctx, "Tools & Theme")

    if RPR.ImGui_MenuItem(ctx, "Theme & Font Manager...") then
        if Theme and Theme.OpenEditor then
            Theme.OpenEditor()
        end
    end
    if RPR.ImGui_MenuItem(ctx, "Peak Display Settings...") then
        RPR.Main_OnCommand(42074, 0) -- Peaks: Show peaks display settings
    end
    if RPR.ImGui_MenuItem(ctx, "Open Project Directory") then
        OpenProjectDirectory()
    end

    Theme.PopFont(ctx)
    RPR.ImGui_End(ctx)
    RPR.ImGui_PopStyleVar(ctx, style_count + 1)
    RPR.ImGui_PopStyleColor(ctx, color_count)
end

local HOME_SCRIPT = "JKK_Home/JKK_Home.lua"
local home_available = RPR.file_exists(jkk_root .. HOME_SCRIPT)
local load_home_startup = home_available and loadfile(jkk_shared_dir .. "JKK_Startup_Core.lua")
local home_startup = load_home_startup and load_home_startup()
local home_command = home_startup and home_startup.script_command(RPR, HOME_SCRIPT) or 0

OpenProjectDirectory = function()
    local _, proj_path = RPR.EnumProjects(-1)
    if proj_path and proj_path ~= "" then
        if RPR.CF_LocateInExplorer then
            RPR.CF_LocateInExplorer(proj_path)
        else
            local is_win = RPR.GetOS():find("Win") ~= nil
            local is_mac = RPR.GetOS():find("OSX") ~= nil or RPR.GetOS():find("macOS") ~= nil
            local unsafe = is_win and '["%%\n^&|<>]' or '["\'`$\\\n]'
            if proj_path:find(unsafe) then
                RPR.ShowMessageBox("경로에 보안상 허용되지 않은 특수문자가 포함되어 있습니다.", "오류", 0)
            elseif is_mac then
                os.execute(('open -R "%s"'):format(proj_path))
            elseif is_win then
                os.execute(('explorer /select,"%s"'):format(proj_path:gsub('/', '\\')))
            else
                local dir = proj_path:match("^(.*)[/\\]")
                if dir then os.execute(('xdg-open "%s"'):format(dir)) end
            end
        end
    else
        RPR.ShowMessageBox("현재 프로젝트가 아직 저장되지 않았습니다.", "알림", 0)
    end
end

local function DrawTopBar(docked)
    local icon_h = math.max(1, math.floor(RPR.ImGui_GetFrameHeight(ctx) + 0.5) + 2)
    local icon_offset_y = 0
    local row_x = RPR.ImGui_GetCursorPosX(ctx)
    local row_y = RPR.ImGui_GetCursorPosY(ctx)
    local row_w = select(1, RPR.ImGui_GetContentRegionAvail(ctx))
    local screen_x, screen_y = RPR.ImGui_GetCursorScreenPos(ctx)
    local updates = rawget(_G, 'JKK_UpdateNotice')
    local notice = docked and not update_banner_dismissed and updates and updates.notice('reatools')
    local gap, launcher_w
    local function icon_width(icon)
        return launcher and launcher.IconWidth(ctx, icon, icon_h) or icon_h
    end
    while true do
        gap = math.max(1, math.floor(icon_h * 0.15))
        local left_width = icon_width("Launcher_Note") + icon_width("Launcher_ProjectFolder")
            + icon_width("Launcher_Setting") + 2 * gap
        if home_startup then left_width = left_width + icon_width("Launcher_Home") + gap end
        if notice then left_width = left_width + icon_h + gap end
        launcher_w = launcher and launcher.Width(ctx, icon_h) or 0
        if left_width + launcher_w + (launcher_w > 0 and gap or 0) <= row_w or icon_h <= 1 then break end
        icon_h = icon_h - 1
    end

    RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_FramePadding(), 0, 0)
    -- Home / Memo / Settings use the same frameless icon button as the Search header.
    local function TopBarButton(id, icon, label, active_style)
        if launcher and launcher.IconButton then
            local drew, clicked, hovered = launcher.IconButton(
                ctx, "##" .. id, icon, icon_h, label, active_style, icon_offset_y)
            if drew then
                -- Tooltip is set by the caller after PopButton, so it uses the
                -- normal text color instead of the button's text color.
                return clicked, hovered and label or nil
            end
        end
        if active_style then
            Theme.PushButton(ctx, active_style == "highlight_running" and "highlight" or active_style)
        end
        local clicked = RPR.ImGui_Button(ctx, label:sub(1, 1) .. "##" .. id, icon_h, icon_h)
        if active_style then Theme.PopButton(ctx) end
        return clicked, RPR.ImGui_IsItemHovered(ctx) and label or nil
    end

    RPR.ImGui_SetCursorPos(ctx, row_x, row_y)
    if home_startup then
        local home_state = -1
        if home_command > 0 then
            if RPR.GetToggleCommandStateEx then
                home_state = RPR.GetToggleCommandStateEx(0, home_command)
            elseif RPR.GetToggleCommandState then
                home_state = RPR.GetToggleCommandState(home_command)
            end
        end
        local home_style = home_state == 1 and "highlight_running" or "highlight"
        local home_clicked, home_tip = TopBarButton("JKK_HomeButton", "Launcher_Home", "Home", home_style)
        if home_tip then RPR.ImGui_SetTooltip(ctx, home_tip) end
        if home_clicked then
            if home_command ~= 0 then RPR.Main_OnCommand(home_command, 0) end
        end
    end

    if home_startup then RPR.ImGui_SameLine(ctx, 0, gap) end
    local memo_on = panel_visible.A
    local memo_clicked, memo_tip
    if launcher and launcher.IconButton then
        local drew, icon_hovered
        drew, memo_clicked, icon_hovered = launcher.IconButton(
            ctx, "##JKK_MemoToggle", "Launcher_Note", icon_h, "Memo", memo_on, icon_offset_y)
        memo_tip = icon_hovered and "Memo" or nil
        if not drew then memo_clicked, memo_tip = TopBarButton("JKK_MemoToggle", "Launcher_Note", "Memo") end
    else
        memo_clicked, memo_tip = TopBarButton("JKK_MemoToggle", "Launcher_Note", "Memo")
    end
    if memo_tip then RPR.ImGui_SetTooltip(ctx, memo_tip) end
    if memo_clicked then
        if memo_on then
            SaveProjectNoteIfChanged() -- Also commit if panel is hidden mid-edit.
            memo_input_active = false
        end
        panel_visible.A = not panel_visible.A
        SavePanelVisibility()
    end

    RPR.ImGui_SameLine(ctx, 0, gap)
    local project_dir_clicked, project_dir_tip
    if launcher and launcher.IconButton then
        local drew, hovered
        drew, project_dir_clicked, hovered = launcher.IconButton(
            ctx, "##JKK_OpenProjectDirectory", "Launcher_ProjectFolder", icon_h,
            "Open project directory", nil, icon_offset_y)
        project_dir_tip = hovered and "Open project directory" or nil
        if not drew then
            project_dir_clicked = RPR.ImGui_Button(ctx, "P##JKK_OpenProjectDirectory", icon_h, icon_h)
            project_dir_tip = RPR.ImGui_IsItemHovered(ctx) and "Open project directory" or nil
        end
    else
        project_dir_clicked = RPR.ImGui_Button(ctx, "P##JKK_OpenProjectDirectory", icon_h, icon_h)
        project_dir_tip = RPR.ImGui_IsItemHovered(ctx) and "Open project directory" or nil
        project_dir_tip = RPR.ImGui_IsItemHovered(ctx) and "Open project directory" or nil
    end
    if project_dir_tip then RPR.ImGui_SetTooltip(ctx, T(project_dir_tip)) end
    if project_dir_clicked then OpenProjectDirectory() end

    RPR.ImGui_SameLine(ctx, 0, gap)
    local settings_clicked, settings_tip = TopBarButton("JKK_SettingsButton", "Launcher_Setting", "Settings")
    if settings_tip then RPR.ImGui_SetTooltip(ctx, settings_tip) end
    if settings_clicked then
        settings.open, settings.focus = true, true
    end
    if notice then
        RPR.ImGui_SameLine(ctx, 0, gap)
        DrawUpdateToolbarNotice(ctx, icon_h, updates, notice)
    end
    RPR.ImGui_PopStyleVar(ctx, 1)
    if launcher_w > 0 then
        RPR.ImGui_SameLine(ctx, 0, 0)
        RPR.ImGui_SetCursorPos(ctx, row_x + row_w - launcher_w, row_y)
        launcher.Draw(ctx, icon_h, icon_offset_y)
    end
    if docked and RPR.ImGui_IsMouseClicked(ctx, 1)
        and RPR.ImGui_IsWindowHovered(ctx)
        and not RPR.ImGui_IsAnyItemHovered(ctx)
        and RPR.ImGui_IsMouseHoveringRect(ctx, screen_x, screen_y, screen_x + row_w, screen_y + icon_h) then
        RPR.ImGui_OpenPopup(ctx, DOCK_POPUP_ID)
    end
end

local function DrawVerticalPanelGrip(id, next_id, width, height, weight_per_pixel)
    RPR.ImGui_InvisibleButton(ctx, "##JKK_PanelHeight_" .. id, width, height)
    local hovered, active = RPR.ImGui_IsItemHovered(ctx), RPR.ImGui_IsItemActive(ctx)
    if hovered or active then
        RPR.ImGui_SetMouseCursor(ctx, RPR.ImGui_MouseCursor_ResizeNS())
    end
    local x1, y1 = RPR.ImGui_GetItemRectMin(ctx)
    local x2, y2 = RPR.ImGui_GetItemRectMax(ctx)
    local y = math.floor((y1 + y2) * 0.5) + 0.5
    RPR.ImGui_DrawList_AddLine(RPR.ImGui_GetWindowDrawList(ctx), x1 + S(4), y, x2 - S(4), y,
        Theme.GetSplitterColor(active, hovered), active and 2 or 1)
    if active then
        local _, dy = RPR.ImGui_GetMouseDelta(ctx)
        if dy ~= 0 then
            local pair_weight = panel_heights[id] + panel_heights[next_id]
            local minimum = math.min(pair_weight * 0.5, math.max(1, 38 * weight_per_pixel))
            local top = math.max(minimum, math.min(pair_weight - minimum, panel_heights[id] + dy * weight_per_pixel))
            panel_heights[id], panel_heights[next_id] = top, pair_weight - top
        end
    end
    if RPR.ImGui_IsItemDeactivated(ctx) then
        RPR.SetExtState(panel_height_state_section, id, string.format("%.1f", panel_heights[id]), true)
        RPR.SetExtState(panel_height_state_section, next_id, string.format("%.1f", panel_heights[next_id]), true)
    end
end

---------------------------------------------------------
-- Panel Drawers
---------------------------------------------------------
local function DrawPanelA()
    local available_width, available_height = RPR.ImGui_GetContentRegionAvail(ctx)
    local changed_note, new_note = RPR.ImGui_InputTextMultiline(
        ctx, "##proj_note", project_note,
        math.max(1, available_width), math.max(S(40), available_height)
    )
    if changed_note then project_note = new_note end
    memo_input_active = RPR.ImGui_IsItemActive(ctx)
    if RPR.ImGui_IsItemDeactivatedAfterEdit(ctx) then
        SaveProjectNoteIfChanged()
    end

end

local function DrawPanelB()
    RPR.ImGui_BeginDisabled(ctx, not IsCurrentModeActive())

    if current_mode == "Item" then
        if item_module and item_module.JKK_ItemTool_Draw then
            item_module.JKK_ItemTool_Draw(
                ctx,
                prev_project_state_count,
                current_project_state_count,
                "item",
                track_module
            )
        else
            RPR.ImGui_Text(ctx, "Item tools module is unavailable.")
        end
    elseif current_mode == "Track" then
        if track_module and track_module.JKK_TrackTool_Draw then
            track_module.JKK_TrackTool_Draw(ctx, "track")
        else
            RPR.ImGui_Text(ctx, "Track tools module is unavailable.")
        end
    elseif current_mode == "Region/Marker" then
        if track_module and track_module.JKK_TrackTool_DrawTimelineActions then
            track_module.JKK_TrackTool_DrawTimelineActions(ctx)
        else
            RPR.ImGui_Text(ctx, "Timeline tools module is unavailable.")
        end
    else
        if item_module and item_module.JKK_ItemTool_Draw then
            item_module.JKK_ItemTool_Draw(
                ctx,
                prev_project_state_count,
                current_project_state_count,
                "item",
                track_module
            )
        end
    end

    RPR.ImGui_EndDisabled(ctx)
end

local function DrawPanelC()
    local mode_active = IsCurrentModeActive()

    if renamer_lite_module and renamer_lite_module.JKK_RenamerLite_Draw then
        renamer_lite_module.JKK_RenamerLite_Draw(ctx, current_mode, mode_active)
    else
        RPR.ImGui_Text(ctx, "Renamer Lite module is unavailable.")
    end

    if current_mode == "Item" and item_module and item_module.JKK_ItemTool_DrawMetadata then
        JKK_DrawLowerBlock(ctx, "C", function()
            RPR.ImGui_BeginDisabled(ctx, not mode_active)
            item_module.JKK_ItemTool_DrawMetadata(ctx)
            RPR.ImGui_EndDisabled(ctx)
        end)
    end
end

local function DrawPanelD()
    if current_mode == "Track" then
        -- Embedded Track Manager owns the entire toolbar including the launcher.
        if track_manager_view then
            -- No standalone launcher here: the top bar launcher opens Track Manager.
            track_manager_view.Draw(ctx, {
                embedded = true,
                scale = JKK_UI_SCALE,
            })
        else
            RPR.ImGui_TextDisabled(ctx, "Track Manager UI is unavailable.")
        end
        return
    end

    if item_module and item_module.JKK_ItemTool_DrawEditingUtilities then
        local item_active = (current_mode == "Item") and IsCurrentModeActive()
        RPR.ImGui_BeginDisabled(ctx, not item_active)
        item_module.JKK_ItemTool_DrawEditingUtilities(ctx, item_active)
        RPR.ImGui_EndDisabled(ctx)
    else
        RPR.ImGui_Text(ctx, "Item editing utilities are unavailable.")
    end
end

local panel_drawers = {
    A = DrawPanelA,
    B = DrawPanelB,
    C = DrawPanelC,
    D = DrawPanelD,
    E = function()
        if color_palette_module and color_palette_module.JKK_ColorPalette_Draw then
            color_palette_module.JKK_ColorPalette_Draw(ctx, current_mode, IsCurrentModeActive())
        else
            RPR.ImGui_Text(ctx, "Color module is unavailable.")
        end
    end,
}

local function AllocateVerticalPanelHeights(ids, height)
    local weight, previous, total, heights = 0, 0, 0, {}
    for _, id in ipairs(ids) do total = total + panel_heights[id] end
    for index, id in ipairs(ids) do
        weight = weight + panel_heights[id]
        local bottom = index == #ids and height or math.floor(height * weight / total + 0.5)
        bottom = math.max(previous + 1, math.min(height - (#ids - index), bottom))
        heights[id], previous = bottom - previous, bottom
    end
    return heights, total / height
end

local function DrawPanels()
    local dock_bottom_safety = math.floor(S(6))
    local available_width, available_height = RPR.ImGui_GetContentRegionAvail(ctx)
    available_width = math.max(1, math.floor(available_width))
    local strip_height = math.max(1, math.floor(available_height) - dock_bottom_safety)

    local ids = GetVisiblePanelIds()
    if #ids == 0 then
        RPR.ImGui_TextDisabled(ctx, T("All panels are hidden. Turn them on in Settings."))
        return
    end

    local splitter_width = math.max(5, math.floor(S(SPLITTER_WIDTH)))
    local strip_flags = RPR.ImGui_WindowFlags_NoScrollbar() | RPR.ImGui_WindowFlags_NoScrollWithMouse()
    local widths, fill
    local heights, weight_per_pixel, grip_height, panel_gap
    if layout.vertical then
        if strip_height < #ids then return end
        local _, spacing = RPR.ImGui_GetStyleVar(ctx, RPR.ImGui_StyleVar_ItemSpacing())
        local room = #ids > 1 and math.floor((strip_height - #ids) / (#ids - 1)) or 0
        grip_height = math.min(splitter_width, room)
        panel_gap = math.min(math.ceil(spacing), math.floor((room - grip_height) * 0.5))
        local panel_space = strip_height - (#ids - 1) * (grip_height + 2 * panel_gap)
        heights, weight_per_pixel = AllocateVerticalPanelHeights(ids, panel_space)
    else
        local splitters_total = splitter_width * (#ids - 1)
        widths, fill = ComputePanelWidths(ids, available_width - splitters_total)
    end

    if not RPR.ImGui_BeginChild(ctx, "##JKK_PanelStrip", available_width, strip_height,
        RPR.ImGui_ChildFlags_None(), strip_flags) then
        return
    end

    local vertical_y = RPR.ImGui_GetCursorPosY(ctx)
    for index, id in ipairs(ids) do
        if layout.vertical then RPR.ImGui_SetCursorPosY(ctx, vertical_y) end
        local panel_width = layout.vertical and 0 or widths[id]
        local panel_height = layout.vertical and heights[id] or strip_height
        local panel_flags = layout.vertical and 0
            or RPR.ImGui_WindowFlags_NoScrollbar() | RPR.ImGui_WindowFlags_NoScrollWithMouse()
        RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_WindowPadding(), S(8), S(4))
        local panel_open = RPR.ImGui_BeginChild(ctx, "##JKK_Panel_" .. id, panel_width, panel_height,
            RPR.ImGui_ChildFlags_AlwaysUseWindowPadding(), panel_flags)
        RPR.ImGui_PopStyleVar(ctx, 1)
        if panel_open then
            DrawPanelHeader(id)
            panel_drawers[id]()
            RPR.ImGui_EndChild(ctx)
        end

        if layout.vertical then
            vertical_y = vertical_y + panel_height
            if index < #ids and grip_height > 0 then
                RPR.ImGui_SetCursorPosY(ctx, vertical_y + panel_gap)
                DrawVerticalPanelGrip(id, ids[index + 1], available_width, grip_height, weight_per_pixel)
                vertical_y = vertical_y + grip_height + 2 * panel_gap
            end
        elseif index < #ids then
            RPR.ImGui_SameLine(ctx, 0, 0)
            DrawSplitter(index, id, ids[index + 1], fill, panel_height, splitter_width)
            RPR.ImGui_SameLine(ctx, 0, 0)
        end
    end

    RPR.ImGui_EndChild(ctx)

    if pending_panel_swap then
        SwapPanelOrder(pending_panel_swap[1], pending_panel_swap[2])
        pending_panel_swap = nil
    end
end

---------------------------------------------------------
-- Main UI Loop
---------------------------------------------------------
local Main
local function draw_cycle()
    if not open then
        DrawSettingsWindow()
        if settings.open then RPR.defer(Main) end
        return
    end
    RPR.SetExtState("JKK_ReaTools", "heartbeat", tostring(RPR.time_precise()), false)
    if RPR.GetExtState("JKK_ReaTools", "request_focus") == "1" then
        RPR.DeleteExtState("JKK_ReaTools", "request_focus", false)
        RPR.ImGui_SetNextWindowFocus(ctx)
    end
    if launcher and launcher.PollTCPFX then launcher.PollTCPFX() end
    if GestureUndo then GestureUndo.FrameStart() end
    -- Maintain inactive track invariants in either Item or Track mode.
    if track_manager_core then
        local hide_tcp, hide_mcp = track_manager_core.GetHideFlags()
        track_manager_core.EnforceInactive(hide_tcp, hide_mcp)
    end
    prev_project_state_count = current_project_state_count
    current_project_state_count = RPR.GetProjectStateChangeCount(0)

    local current_project_ptr = RPR.EnumProjects(-1)
    if current_project_ptr ~= last_project_ptr then
        -- A project tab change must never save the old text into the new tab.
        LoadProjectNote()
        memo_input_active = false
        last_project_ptr = current_project_ptr
    elseif not memo_input_active and project_note == stored_project_note
        and prev_project_state_count ~= current_project_state_count then
        -- Refresh memo after REAPER Undo/Redo or an external project edit.
        local actual_note = ReadProjectNote(0)
        if actual_note ~= stored_project_note then
            project_note = actual_note
            stored_project_note = actual_note
        end
    end

    RPR.ImGui_SetNextWindowSize(
        ctx, DESIGN_WINDOW_WIDTH, DESIGN_WINDOW_HEIGHT, RPR.ImGui_Cond_Once()
    )
    local min_width, min_height, vertical_design_width = GetWindowBounds()
    RPR.ImGui_SetNextWindowSizeConstraints(ctx, min_width, min_height, 16384, 16384)
    local style_pop_count, color_pop_count = ApplyTheme(ctx, JKK_UI_SCALE)

    if pending_dock_id ~= nil then
        RPR.ImGui_SetNextWindowDockID(ctx, pending_dock_id)
        pending_dock_id = nil
    end
    local visible, open_flag = RPR.ImGui_Begin(
        ctx,
        "JKK_ReaTools",
        open,
        WindowChrome.flags()
            | RPR.ImGui_WindowFlags_NoScrollbar()
            | RPR.ImGui_WindowFlags_NoScrollWithMouse()
    )

    if visible then
        local is_focused = RPR.ImGui_IsWindowFocused(ctx, RPR.ImGui_FocusedFlags_RootAndChildWindows())
        UpdateFocusMode(is_focused)

        local window_width, window_height = RPR.ImGui_GetWindowSize(ctx)
        UpdateUIScale(window_width, window_height, vertical_design_width or GetDesignWidth())

        Theme.PushFont(ctx, JKK_UI_SCALE, "base")
        local docked = RPR.ImGui_IsWindowDocked(ctx)
        if docked then
            local dock_id = RPR.ImGui_GetWindowDockID(ctx)
            if dock_id ~= 0 and dock_id ~= last_dock_id then
                last_dock_id = dock_id
                RPR.SetExtState("JKK_ReaTools", "last_dock_id", tostring(dock_id), true)
            end
        else
            local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
            local width = RPR.ImGui_GetContentRegionAvail(ctx)
            local height = RPR.ImGui_GetFrameHeight(ctx)
            local dock_click = RPR.ImGui_IsMouseClicked(ctx, 1)
                and RPR.ImGui_IsWindowHovered(ctx)
                and RPR.ImGui_IsMouseHoveringRect(ctx, x, y, x + width - height, y + height)
            if WindowChrome.header(ctx, "JKK ReaTools", "reatools") then open = false end
            if dock_click then RPR.ImGui_OpenPopup(ctx, DOCK_POPUP_ID) end
        end
        RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_ItemSpacing(), S(8), S(6))

        DrawTopBar(docked)
        RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_WindowPadding(), 12, 10)
        RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_ItemSpacing(), 8, 6)
        if RPR.ImGui_BeginPopup(ctx, DOCK_POPUP_ID) then
            if RPR.ImGui_MenuItem(ctx, docked and "Undock window" or "Dock window") then
                pending_dock_id = docked and 0 or last_dock_id
            end
            RPR.ImGui_EndPopup(ctx)
        end
        RPR.ImGui_PopStyleVar(ctx, 2)
        RPR.ImGui_Separator(ctx)
        DrawPanels()
        if not panel_visible.A then
            SaveProjectNoteIfChanged() -- Settings can also hide the memo panel.
            memo_input_active = false
        end
        if GestureUndo then GestureUndo.FinishIdle(ctx) end

        RPR.ImGui_PopStyleVar(ctx, 1)
        Theme.PopFont(ctx)
        RPR.ImGui_End(ctx)
    else
        UpdateFocusMode(false)
        if GestureUndo then GestureUndo.Finish() end
    end

    RPR.ImGui_PopStyleVar(ctx, style_pop_count)
    RPR.ImGui_PopStyleColor(ctx, color_pop_count)

    open = open and open_flag
    DrawSettingsWindow()

    if open then
        if not settings.focused and not RPR.ImGui_IsAnyItemActive(ctx) then
            if RPR.ImGui_IsKeyPressed(ctx, RPR.ImGui_Key_Space()) then
                RPR.Main_OnCommand(40044, 0)
            end
            if RPR.ImGui_IsKeyDown(ctx, RPR.ImGui_Mod_Ctrl())
                and RPR.ImGui_IsKeyPressed(ctx, RPR.ImGui_Key_Z()) then
                local redo = RPR.ImGui_IsKeyDown(ctx, RPR.ImGui_Mod_Shift())
                RPR.Main_OnCommand(redo and 40030 or 40029, 0)
            end
        end
        RPR.defer(Main)
    else
        SaveProjectNoteIfChanged()
        if GestureUndo then GestureUndo.Finish() end
        if settings.open then
            RPR.defer(Main)
        elseif RPR.ImGui_DestroyContext then
            RPR.ImGui_DestroyContext(ctx)
        end
        return
    end
end

RPR.atexit(function()
    -- Window-close/REAPER-quit fallback if focus-deactivation was not drawn.
    pcall(SaveProjectNoteIfChanged)
    if settings_zoom_dirty then pcall(SaveZoomSettings) end
    if GestureUndo then GestureUndo.Finish() end
    if item_module and item_module.JKK_ItemTool_Cleanup then
        pcall(item_module.JKK_ItemTool_Cleanup)
    end
end)

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Main=meter and meter().wrap(RPR,'JKK_ReaTools',draw_cycle) or draw_cycle
RPR.defer(Main)
