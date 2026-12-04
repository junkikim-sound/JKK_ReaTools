--========================================================
-- @description JKK Loopmaker
-- @author Junki Kim
-- @version 1.0.3
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Hide the window's own scrollbar; the layout now reflows to fit instead.
--   Respect shared View Size while preserving local size preferences.
--   Add JKK Profiler callback instrumentation.
-- @about
--   Install JKK Shared alongside this package.
--   Requires ReaImGui 0.10 or newer.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "loopmaker", debug.getinfo(1, "S").source:sub(2))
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

package.path = reaper.ImGui_GetBuiltinPath() .. '/?.lua'
-- Match the shared theme's dynamic-size font API. The 0.9 compatibility
-- loader replaces reaper.ImGui_PushFont with a two-argument shim.
local ImGui = require 'imgui' '0.10'
-- The versioned shim creates its own API table. Apply the same coordinate
-- boundary to it and to the reaper functions that the shim may have replaced.
if _G.JKK_ViewScale then
    _G.JKK_ViewScale.wrap_api(ImGui)
    _G.JKK_ViewScale.wrap_api(reaper, 'ImGui_')
end
local RPR = reaper

-- 토글 액션: 실행 중에는 액션 State가 On, 다시 실행하면 창이 닫힘 (다중 인스턴스 방지)
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function()
    if reaper.set_action_options then reaper.set_action_options(8) end
end)

-- The preview rebuilds complex REAPER items; cap rebuild frequency while dragging.
-- Source Start uses a lightweight take-offset update and is not throttled.
local PREVIEW_REBUILD_INTERVAL = 0.04 -- seconds (25 updates/s max for Length / Sequencer sliders)

-- ==========================================
-- 1. 테마(JKK_Theme.lua) 동적 로드
-- ==========================================
local script_path = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or ""
local Undo = dofile(script_path .. "../JKK_Shared/Modules/JKK_UndoLabels.lua")
local WindowChrome = dofile(script_path .. "../JKK_Shared/Modules/JKK_WindowChrome.lua")
-- Shared JKK language setting (JKK_ReaTools Settings > Language).
local I18n = dofile(jkk_shared_dir .. "JKK_I18n.lua")
local T = (I18n and I18n.T) or function(text) return text end
if I18n then
    I18n.Add({
        ["No Same Consec."] = "같은 소스 연속 금지",
    })
end
local sel_mgr = _G.JKK_SelectionManager or dofile(jkk_shared_dir .. "JKK_SelectionManager.lua")
local theme = _G.JKK_Theme or dofile(jkk_shared_dir .. "JKK_Theme_Core.lua")

local ApplyTheme = theme.ApplyTheme or function(ctx) return 0, 0 end
local PushButton = theme.PushButton or function(ctx, kind)
    if kind == "confirm" then
        ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0x24866FFF)
        ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, 0x2A9A80FF)
        ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, 0x1B6B58FF)
    elseif kind == "highlight" then
        ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0xFFEA70FF)
        ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, 0xEFE060FF)
        ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, 0xDFD050FF)
    else
        ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0x233C4FFF)
        ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, 0x435665FF)
        ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, 0x042239FF)
    end
end
local PopButton = theme.PopButton or function(ctx)
    ImGui.PopStyleColor(ctx, 3)
end
local GetColor = theme.GetColor or function(role)
    if role == "accent" or role == "text_accent" then return 0xE3DB8EFF end
    if role == "slider" or role == "accent_main" then return 0x068FC3FF end
    if role == "btn_primary" then return 0x233C4FFF end
    return 0xEDEDEDFF
end

-- ==========================================
-- 2. 전역 상태 및 파라미터 (Persistence)
-- ==========================================
local ctx = ImGui.CreateContext('JKK_Loopmaker')
local font = ImGui.CreateFont('sans-serif')
local font_btn = ImGui.CreateFont('sans-serif')
ImGui.Attach(ctx, font)
ImGui.Attach(ctx, font_btn)

local cfg = {
    active_tab = tonumber(reaper.GetExtState("JKK_Loopmaker", "active_tab")) or 0,
    preview_vol = tonumber(reaper.GetExtState("JKK_Loopmaker", "preview_vol")) or 0.0,
    src_mode = tonumber(reaper.GetExtState("JKK_Loopmaker", "src_mode")) or 1,
    
    -- Tab 1: Loopmaker
    loop_len = tonumber(reaper.GetExtState("JKK_Loopmaker", "loop_len")) or 5.0,
    -- Length unit: 0 = seconds, 1 = project grid divisions (loop_len is then derived).
    loop_len_mode = tonumber(reaper.GetExtState("JKK_Loopmaker", "loop_len_mode")) or 0,
    loop_len_grid = math.floor(tonumber(reaper.GetExtState("JKK_Loopmaker", "loop_len_grid")) or 8),
    -- nil = automatic (the original Loopmaker seam position); numeric = seconds into the original item.
    loop_src_start = tonumber(reaper.GetExtState("JKK_Loopmaker", "loop_src_start")),
    fade_len = tonumber(reaper.GetExtState("JKK_Loopmaker", "fade_len")) or 1.0,
    glue_res = reaper.GetExtState("JKK_Loopmaker", "glue_res") ~= "false",
    shape_idx = 1,
    
    -- Tab 2: Sequencer
    seq_len = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_len")) or 5.0,
    seq_int_mode = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_int_mode")) or 0,
    seq_int_sec = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_int_sec")) or 0.25,
    seq_int_grid = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_int_grid")) or 4,
    seq_int_rpm = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_int_rpm")) or 300,
    seq_poly = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_poly")) or 1,
    seq_rel = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_rel")) or 0.0,
    seq_pitch = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_pitch")) or 0.0,
    seq_seed = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_seed")) or 1,
    seq_rand_mode = tonumber(reaper.GetExtState("JKK_Loopmaker", "seq_rand_mode")) or 0,
    seq_no_consec = reaper.GetExtState("JKK_Loopmaker", "seq_no_consec") == "true"
}

local fade_shape_names = {
    "Linear", "Inverted quadratic", "Quadratic", 
    "Inverted quartic", "Quartic", "Cosine S-curve (Equal Power)", "Quartic S-curve"
}
local seq_int_formats = {"%.2f s", "%d Grid", "%d RPM"}
local rand_modes = {"Repeat Cycle", "True Random"}

local is_session_active = false
local setup_in_progress = false
local is_valid = false
local err_msg = ""
local target_items = {}
local target_meta = {} 
local original_solos = {}
local solo_user_intervened = false
local session_project = nil
local preview_enabled = false -- Always OFF on every launch; not persisted.
local original_env = {}
local expected_env = nil
local env_changed_by_user = { cursor = false, range = false, repeat_state = false }
local preview_folder_track = nil
local preview_tracks = {}
local preview_loop_takes = {}   -- Cached take offsets for zero-rebuild Source Start dragging.
local pending_preview_mode = nil
local last_preview_rebuild = -math.huge
local apply_error = nil -- Show a failed glue without deleting any original items.

-- ==========================================
-- 3. 커브 드로잉 유틸리티
-- ==========================================
local function EvaluateFadePoint(shape, t)
    t = math.max(0, math.min(1, t))
    if shape == 0 then return t
    elseif shape == 1 then return 1 - (1 - t) ^ 2
    elseif shape == 2 then return t ^ 2
    elseif shape == 3 then return 1 - (1 - t) ^ 4
    elseif shape == 4 then return t ^ 4
    elseif shape == 5 then return (1 - math.cos(math.pi * t)) * 0.5
    elseif shape == 6 then return (t * (2 - t)) ^ 2 end
    return t
end

local function DrawFadeCurveButton(ctx, str_id, shape_idx, is_fade_out)
    local btn_h = ImGui.GetFrameHeight(ctx)
    local btn_w = 38
    local clicked = ImGui.Button(ctx, "##" .. str_id, btn_w, btn_h)
    local right_clicked = ImGui.IsItemClicked(ctx, 1)
    local p_min_x, p_min_y = ImGui.GetItemRectMin(ctx)
    local p_max_x, p_max_y = ImGui.GetItemRectMax(ctx)
    local dl = ImGui.GetWindowDrawList(ctx)
    local pad_x, pad_y = 6, 4
    local x0, x1 = p_min_x + pad_x, p_max_x - pad_x
    local y_top, y_bot = p_min_y + pad_y, p_max_y - pad_y
    local w, h = x1 - x0, y_bot - y_top
    local color = GetColor("slider")
    local steps = 16
    for i = 0, steps - 1 do
        local t1, t2 = i / steps, (i + 1) / steps
        local val1 = EvaluateFadePoint(shape_idx, is_fade_out and (1 - t1) or t1)
        local val2 = EvaluateFadePoint(shape_idx, is_fade_out and (1 - t2) or t2)
        ImGui.DrawList_AddLine(dl, x0 + t1 * w, y_bot - val1 * h, x0 + t2 * w, y_bot - val2 * h, color, 2.0)
    end
    return clicked, right_clicked
end

local function DrawFadeCurveSelectorPopup(ctx, popup_id, current_shape, is_fade_out)
    local selected_shape = nil
    if ImGui.BeginPopup(ctx, popup_id) then
        ImGui.TextDisabled(ctx, "Select Curve Shape:")
        ImGui.Spacing(ctx)
        local slider_col = GetColor("slider")
        local slider_bg_col = (slider_col & 0xFFFFFF00) | 0x88
        for idx = 0, 6 do
            ImGui.PushID(ctx, idx)
            local is_active = (current_shape == idx)
            if is_active then
                ImGui.PushStyleColor(ctx, ImGui.Col_Button, slider_bg_col)
                ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, slider_col)
            end
            local clicked = ImGui.Button(ctx, "##curve_btn", 44, 32)
            local p_min_x, p_min_y = ImGui.GetItemRectMin(ctx)
            local p_max_x, p_max_y = ImGui.GetItemRectMax(ctx)
            local dl = ImGui.GetWindowDrawList(ctx)
            local x0, x1 = p_min_x + 6, p_max_x - 6
            local y_top, y_bot = p_min_y + 5, p_max_y - 5
            local w, h = x1 - x0, y_bot - y_top
            local line_col = GetColor("text_main")
            for s = 0, 15 do
                local t1, t2 = s / 16, (s + 1) / 16
                local val1 = EvaluateFadePoint(idx, is_fade_out and (1 - t1) or t1)
                local val2 = EvaluateFadePoint(idx, is_fade_out and (1 - t2) or t2)
                ImGui.DrawList_AddLine(dl, x0 + t1 * w, y_bot - val1 * h, x0 + t2 * w, y_bot - val2 * h, line_col, 2.0)
            end
            if is_active then ImGui.PopStyleColor(ctx, 2) end
            if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, fade_shape_names[idx + 1]) end
            if clicked then selected_shape = idx; ImGui.CloseCurrentPopup(ctx) end
            ImGui.PopID(ctx)
            if (idx + 1) % 3 ~= 0 then ImGui.SameLine(ctx) end
        end
        ImGui.EndPopup(ctx)
    end
    return selected_shape
end

-- ==========================================
-- 4. 시스템 엔진 유틸리티
-- ==========================================
function SaveSettings()
    reaper.SetExtState("JKK_Loopmaker", "active_tab", tostring(cfg.active_tab), true)
    reaper.SetExtState("JKK_Loopmaker", "preview_vol", tostring(cfg.preview_vol), true)
    reaper.SetExtState("JKK_Loopmaker", "src_mode", tostring(cfg.src_mode), true)
    reaper.SetExtState("JKK_Loopmaker", "loop_len", tostring(cfg.loop_len), true)
    reaper.SetExtState("JKK_Loopmaker", "loop_len_mode", tostring(cfg.loop_len_mode), true)
    reaper.SetExtState("JKK_Loopmaker", "loop_len_grid", tostring(cfg.loop_len_grid), true)
    reaper.SetExtState("JKK_Loopmaker", "loop_src_start", tostring(cfg.loop_src_start or ""), true)
    reaper.SetExtState("JKK_Loopmaker", "fade_len", tostring(cfg.fade_len), true)
    reaper.SetExtState("JKK_Loopmaker", "glue_res", tostring(cfg.glue_res), true)
    
    reaper.SetExtState("JKK_Loopmaker", "seq_len", tostring(cfg.seq_len), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_int_mode", tostring(cfg.seq_int_mode), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_int_sec", tostring(cfg.seq_int_sec), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_int_grid", tostring(cfg.seq_int_grid), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_int_rpm", tostring(cfg.seq_int_rpm), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_poly", tostring(cfg.seq_poly), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_rel", tostring(cfg.seq_rel), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_pitch", tostring(cfg.seq_pitch), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_seed", tostring(cfg.seq_seed), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_rand_mode", tostring(cfg.seq_rand_mode), true)
    reaper.SetExtState("JKK_Loopmaker", "seq_no_consec", tostring(cfg.seq_no_consec), true)
end

function GetSelectedOriginalItems()
    local preview_set = {}
    if preview_folder_track and reaper.ValidatePtr(preview_folder_track, "MediaTrack*") then
        preview_set[preview_folder_track] = true
    end
    for _, tr in ipairs(preview_tracks) do
        if reaper.ValidatePtr(tr, "MediaTrack*") then preview_set[tr] = true end
    end
    
    local items = {}
    local raw_items = sel_mgr and sel_mgr.GetSelectedItems() or {}
    for _, item in ipairs(raw_items) do
        local track = reaper.GetMediaItem_Track(item)
        if not preview_set[track] then table.insert(items, item) end
    end
    return items
end

function InitialValidate()
    local orig_items = GetSelectedOriginalItems()
    if #orig_items == 0 then return false, "No audio items selected.", {} end

    local track_map = {}
    local valid_items = {}
    for _, item in ipairs(orig_items) do
        local take = reaper.GetActiveTake(item)
        if not take or reaper.TakeIsMIDI(take) then
            return false, "MIDI items are not supported.", {}
        end
        local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
        if cfg.active_tab == 0 and len < 1.0 then
            return false, string.format("Items under 1s are not allowed for Loopmaker (current: %.2fs).", len), {}
        end
        local track = reaper.GetMediaItem_Track(item)
        if cfg.active_tab == 0 and track_map[track] then
            return false, "Select only one item per track for Loop, or glue them.", {}
        end
        track_map[track] = true
        table.insert(valid_items, item)
    end
    return true, "", valid_items
end

function CaptureMeta(items)
    local meta = {}
    for i, item in ipairs(items) do
        local take = reaper.GetActiveTake(item)
        local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
        local fo = reaper.GetMediaItemInfo_Value(item, "D_FADEOUTLEN")
        meta[i] = {
            len = len,
            playrate = take and reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE") or 1.0,
            fo_ratio = (len > 0) and (fo / len) or 0
        }
    end
    return meta
end

-- ==========================================
-- 5. 프리뷰 코어 로직
-- ==========================================
local last_mouse_down_state = false
local pending_items_signature = nil

-- Preview owns temporary solos, but it must never overwrite a user's changes.
-- Any non-preview solo enabled during the session means the user (or another
-- script) took control. In that case do not resurrect the old solo snapshot.
local function CurrentProject()
    return reaper.EnumProjects(-1, "")
end

local function ValidSessionTrack(tr)
    if not tr then return false end
    if reaper.ValidatePtr2 and session_project then
        return reaper.ValidatePtr2(session_project, tr, "MediaTrack*")
    end
    return reaper.ValidatePtr(tr, "MediaTrack*")
end

local function ObserveExternalChanges()
    if not is_session_active or setup_in_progress or CurrentProject() ~= session_project then return end
    local ignored = {}
    -- The temporary folder is owned by Loopmaker, so changes to its solo
    -- do not count as changes to the user's existing track solo choices.
    if ValidSessionTrack(preview_folder_track) then
        ignored[preview_folder_track] = true
    end
    for _, tr in ipairs(preview_tracks) do
        if ValidSessionTrack(tr) then ignored[tr] = true end
    end
    for i = 0, reaper.CountTracks(0) - 1 do
        local tr = reaper.GetTrack(0, i)
        if not ignored[tr] and reaper.GetMediaTrackInfo_Value(tr, "I_SOLO") ~= 0 then
            solo_user_intervened = true
            break
        end
    end
    if expected_env then
        local cursor = reaper.GetCursorPosition()
        local ts_start, ts_end = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
        local repeat_state = (reaper.GetToggleCommandState(1068) == 1)
        if math.abs(cursor - expected_env.cursor) > 0.0001 then
            env_changed_by_user.cursor = true
        end
        if math.abs(ts_start - expected_env.ts_start) > 0.0001
            or math.abs(ts_end - expected_env.ts_end) > 0.0001 then
            env_changed_by_user.range = true
        end
        if repeat_state ~= expected_env.loop then
            env_changed_by_user.repeat_state = true
        end
    end
end

local function RestoreOriginalSolos()
    ObserveExternalChanges()
    if not solo_user_intervened then
        for tr, solo in pairs(original_solos) do
            if solo ~= 0 and ValidSessionTrack(tr)
                and reaper.GetMediaTrackInfo_Value(tr, "I_SOLO") == 0 then
                reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", solo)
            end
        end
    end
    original_solos = {}
end

local function CaptureExpectedTimeline()
    if not is_session_active then return end
    local a, b = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
    expected_env = {
        cursor = reaper.GetCursorPosition(), ts_start = a, ts_end = b,
        loop = reaper.GetToggleCommandState(1068) == 1,
    }
end

-- When a different project tab is active, temporarily target the original
-- project for cleanup, then restore the user's currently selected project.
local function WithSessionProject(fn)
    local current = CurrentProject()
    local switched = false
    if session_project and current ~= session_project then
        local open_project = false
        for i = 0, 255 do
            local project = reaper.EnumProjects(i, "")
            if not project then break end
            if project == session_project then open_project = true; break end
        end
        if not open_project then return false, "Preview project was closed" end
        if not reaper.SelectProjectInstance then
            return false, "Cannot safely restore a background project"
        end
        local switch_ok = pcall(reaper.SelectProjectInstance, session_project)
        if not switch_ok then return false, "Could not select the preview project" end
        switched = true
    end
    local ok, err = xpcall(fn, debug.traceback)
    if switched and current then pcall(reaper.SelectProjectInstance, current) end
    return ok, err
end

function CheckAndSyncSelection(is_focused)
    if sel_mgr then sel_mgr.Update(is_focused) end
    local is_mouse_down = sel_mgr and sel_mgr.IsMouseDown() or false
    last_mouse_down_state = is_mouse_down

    if is_session_active and session_project and CurrentProject() ~= session_project then
        CancelAndRevert()
        preview_enabled = false -- switching project must not auto-start a new preview
    end

    if is_session_active then
        ObserveExternalChanges()
        -- Manual removal of the temporary track group should not leave the
        -- script repeatedly accessing stale MediaTrack pointers.
        if not ValidSessionTrack(preview_folder_track) then
            CancelAndRevert()
            preview_enabled = false
        end
    end

    local cur_valid, cur_err, cur_items = InitialValidate()
    if not preview_enabled then
        if is_session_active then CancelAndRevert() end
        is_valid, err_msg, target_items = cur_valid, cur_err, cur_items
        pending_items_signature = nil
        return
    end

    if not is_session_active then
        is_valid, err_msg = cur_valid, cur_err
        target_items = cur_items
        if not cur_valid then
            pending_items_signature = nil
            return
        end
        -- Do not create a preview while a selection drag is still held.
        if is_mouse_down then return end
        InitSession(cur_items)
        pending_items_signature = nil
        return
    end

    if not cur_valid then
        CancelAndRevert()
        is_valid, err_msg, target_items = false, cur_err, {}
        return
    end

    if is_mouse_down then return end
    local changed = (#cur_items ~= #target_items)
    if not changed then
        for i, it in ipairs(cur_items) do
            if it ~= target_items[i] then changed = true; break end
        end
    end
    if changed then
        CancelAndRevert()
        InitSession(cur_items)
    end
end

function InitSession(items)
    is_valid = true; err_msg = ""; apply_error = nil
    target_items = items
    target_meta = CaptureMeta(items)
    original_solos, preview_tracks, preview_loop_takes = {}, {}, {}
    pending_preview_mode = nil
    preview_folder_track = nil
    solo_user_intervened = false
    expected_env = nil
    env_changed_by_user = { cursor = false, range = false, repeat_state = false }
    session_project = CurrentProject()

    original_env.cursor = reaper.GetCursorPosition()
    original_env.ts_start, original_env.ts_end = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
    original_env.loop = reaper.GetToggleCommandState(1068) == 1

    setup_in_progress = true
    reaper.PreventUIRefresh(1)
    local ok, err = xpcall(function()
        -- Capture ALL existing track solos before creating preview tracks.
        -- Only nonzero solos are temporarily cleared.
        for i = 0, reaper.CountTracks(0) - 1 do
            local tr = reaper.GetTrack(0, i)
            local solo = reaper.GetMediaTrackInfo_Value(tr, "I_SOLO")
            original_solos[tr] = solo
            if solo ~= 0 then reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", 0) end
        end
        local base_track = reaper.GetMediaItem_Track(target_items[1])
        local base_idx = reaper.CSurf_TrackToID(base_track, false)

        reaper.InsertTrackAtIndex(base_idx - 1, false)
        preview_folder_track = reaper.GetTrack(0, base_idx - 1)
        reaper.GetSetMediaTrackInfo_String(preview_folder_track, "P_NAME", "JKK_Preview_Folder", true)
        reaper.SetMediaTrackInfo_Value(preview_folder_track, "I_FOLDERDEPTH", 1)
        reaper.SetMediaTrackInfo_Value(preview_folder_track, "I_SOLO", 2)
        local linear_vol = 10 ^ (cfg.preview_vol / 20.0)
        reaper.SetMediaTrackInfo_Value(preview_folder_track, "D_VOL", linear_vol)

        local pool_size = math.max(12, #target_items)
        for i = 1, pool_size do
            reaper.InsertTrackAtIndex(base_idx + i - 1, false)
            local prev_track = reaper.GetTrack(0, base_idx + i - 1)
            table.insert(preview_tracks, prev_track)
            reaper.SetMediaTrackInfo_Value(prev_track, "B_SHOWINTCP", 0)
            reaper.SetMediaTrackInfo_Value(prev_track, "B_SHOWINMIXER", 0)
            reaper.SetMediaTrackInfo_Value(prev_track, "I_FOLDERDEPTH", 0)
        end
    end, debug.traceback)
    reaper.PreventUIRefresh(-1)
    is_session_active = true -- allow the shared cleanup path even on partial init
    if not ok then
        CancelAndRevert() -- restore the pre-init solo snapshot even after partial creation
        setup_in_progress = false
        is_valid, err_msg = false, "Preview setup failed: " .. tostring(err)
        preview_enabled = false
        return
    end
    setup_in_progress = false
    UpdatePreview("end")
end

local function BeginLoopmakerNoAutoFades()
    if not reaper.get_config_var_string or not reaper.set_config_var_string then
        return nil
    end

    local ok, retval, old_value = pcall(reaper.get_config_var_string, "splitautoxfade")
    if not ok or not retval or old_value == nil then return nil end

    local flags = tonumber(old_value)
    if not flags then return nil end

    local disabled_flags = math.floor(flags) | 1 | 8
    if disabled_flags ~= math.floor(flags) then
        pcall(reaper.set_config_var_string, "splitautoxfade", tostring(disabled_flags), 0)
    end

    return old_value
end

local function EndLoopmakerNoAutoFades(old_value)
    if old_value ~= nil and reaper.set_config_var_string then
        pcall(reaper.set_config_var_string, "splitautoxfade", old_value, 0)
    end
end

local function ClearItemAutoFades(item)
    if not item then return end
    reaper.SetMediaItemInfo_Value(item, "D_FADEINLEN_AUTO", 0)
    reaper.SetMediaItemInfo_Value(item, "D_FADEOUTLEN_AUTO", 0)
end

local function SetLoopItemFades(item, fade_in, fade_out)
    if not item then return end
    ClearItemAutoFades(item)
    reaper.SetMediaItemInfo_Value(item, "D_FADEINLEN", math.max(0, fade_in or 0))
    reaper.SetMediaItemInfo_Value(item, "D_FADEOUTLEN", math.max(0, fade_out or 0))
end

-- Retain the exact existing tile/fade algorithm. Both the UI bounds and the
-- preview builder must use this same result so source offsets cannot run past
-- the selected item boundaries when Length / Crossfade change.
local function CalculateLoopTilePlan(orig_len, loop_len, fade_len)
    local eps = 0.000001
    loop_len = math.max(0.01, loop_len)
    local requested_fade = math.max(0, math.min(
        fade_len, orig_len * 0.45, loop_len * 0.45
    ))
    local tile_count = 1
    local step_len = loop_len
    local actual_fade = 0

    -- A single tile can only crossfade with the material beyond loop_len.
    -- When the item is only slightly longer than the loop (e.g. 14.02 s item
    -- for a 14 s loop) that leaves almost no fade, so then compare against
    -- the multi-tile plan (e.g. 2 x 7 s steps with ~8 s tiles) and keep
    -- whichever gives the longer crossfade.
    local single_fade = (orig_len > loop_len + eps)
        and math.min(requested_fade, orig_len - loop_len) or nil

    if single_fade and single_fade >= requested_fade - eps then
        tile_count = 1
        step_len = loop_len
        actual_fade = single_fade
    elseif requested_fade <= eps then
        tile_count = math.max(1, math.ceil(loop_len / math.max(orig_len, 0.01)))
        step_len = loop_len / tile_count
        actual_fade = 0
    else
        local max_count = math.max(2,
            math.ceil(loop_len / math.max(0.01, requested_fade / 0.9)) + 4)
        max_count = math.min(max_count, 10000)
        local best_count, best_step, best_fade = nil, nil, -1
        for count = 2, max_count do
            local candidate_step = loop_len / count
            local candidate_fade = math.min(
                requested_fade, candidate_step * 0.9, orig_len - candidate_step
            )
            if candidate_fade > eps and candidate_fade > best_fade + eps then
                best_count, best_step, best_fade = count, candidate_step, candidate_fade
            end
        end
        if best_count and (not single_fade or best_fade > single_fade + eps) then
            tile_count, step_len, actual_fade = best_count, best_step, best_fade
        elseif single_fade then
            tile_count, step_len, actual_fade = 1, loop_len, single_fade
        else
            tile_count = math.max(1, math.ceil(loop_len / math.max(orig_len, 0.01)))
            step_len = loop_len / tile_count
            actual_fade = 0
        end
    end
    local tile_len = step_len + actual_fade
    if tile_len > orig_len then
        actual_fade = math.max(0, orig_len - step_len)
        tile_len = step_len + actual_fade
    end
    tile_len = math.max(0.01, tile_len)
    local seam_offset = (step_len + actual_fade) * 0.5
    return tile_count, step_len, actual_fade, tile_len, seam_offset
end

-- Source Start is the point in the *original item*, in item-time seconds.
-- This is not the REAPER arrange position. The seam needs half a tile of
-- source media on each side, so its available range is computed dynamically.
local function SourceStartBounds(orig_len, seam_offset)
    local lo = math.max(0, seam_offset)
    local hi = math.max(lo, orig_len - seam_offset)
    return lo, hi
end

local function EffectiveSourceStart(orig_len, seam_offset)
    local lo, hi = SourceStartBounds(orig_len, seam_offset)
    return math.max(lo, math.min(hi, cfg.loop_src_start or lo))
end

local function DisplaySourceStartBounds()
    local item = target_items[1]
    if not item or not reaper.ValidatePtr(item, "MediaItem*") then return nil end
    local len = (is_session_active and target_meta[1] and target_meta[1].len)
        or reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    if len <= 0 then return nil end
    local _, _, _, _, seam = CalculateLoopTilePlan(len, cfg.loop_len, cfg.fade_len)
    local lo, hi = SourceStartBounds(len, seam)
    return lo, hi, EffectiveSourceStart(len, seam)
end

-- Move all previewed audio sources without deleting/recreating media items.
-- Values are calculated from their offsets at build time (not accumulated),
-- avoiding floating point drift and preserving the split seam offset.
local function UpdatePreviewSourceStart()
    if not preview_enabled or not is_session_active or not is_valid or cfg.active_tab ~= 0 then return end
    local changed = false
    for _, cache in ipairs(preview_loop_takes) do
        local requested = EffectiveSourceStart(cache.orig_len, cache.seam_offset)
        local delta = (requested - cache.built_source_start) * cache.playrate
        if math.abs(requested - cache.current_source_start) > 1e-9 then
            for _, entry in ipairs(cache.takes) do
                if reaper.ValidatePtr(entry.take, "MediaItem_Take*") then
                    reaper.SetMediaItemTakeInfo_Value(entry.take, "D_STARTOFFS", entry.built_offset + delta)
                    changed = true
                end
            end
            cache.current_source_start = requested
        end
    end
    if changed then reaper.UpdateArrange() end
end

-- Normal sliders refresh continuously while held, with a small rate limit to
-- prevent massive Sequencer rebuilds from monopolizing the UI/audio thread.
local function QueuePreviewUpdate(mode)
    pending_preview_mode = mode or "default"
end

local function FlushPreviewUpdate(force)
    if not pending_preview_mode then return end
    if not (preview_enabled and is_session_active and is_valid) then
        pending_preview_mode = nil
        return
    end
    local now = reaper.time_precise()
    if not force and now - last_preview_rebuild < PREVIEW_REBUILD_INTERVAL then return end
    local mode = pending_preview_mode
    pending_preview_mode = nil
    UpdatePreview(mode == "default" and nil or mode)
end

-- ==========================================
-- Loop length in project grid units
-- ==========================================
-- Grid mode keeps an integer count of grid divisions; the seconds value
-- (cfg.loop_len) used by the preview / glue logic is derived from it with the
-- project's tempo map, starting at the loop start (the edit cursor).
local LOOP_GRID_MIN, LOOP_GRID_MAX = 1, 24

local function LoopStartTime()
    if is_session_active and original_env.cursor then return original_env.cursor end
    return reaper.GetCursorPosition()
end

-- Current project grid division in quarter notes (1/16 grid -> 0.25 QN).
local function GridDivisionQN()
    local _, division = reaper.GetSetProjectGrid(0, false)
    division = tonumber(division) or 0.25
    if division <= 0 then division = 0.25 end
    return division * 4
end

local function GridCountToSeconds(count)
    local start = LoopStartTime()
    local start_qn = reaper.TimeMap2_timeToQN(0, start)
    local secs = reaper.TimeMap2_QNToTime(0, start_qn + count * GridDivisionQN()) - start
    return math.max(0.01, secs)
end

local function SecondsToGridCount(secs)
    local one = GridCountToSeconds(1)
    local n = math.floor((secs or 0) / math.max(0.0001, one) + 0.5)
    return math.max(LOOP_GRID_MIN, math.min(LOOP_GRID_MAX, n))
end

-- Grid mode: follow grid / tempo changes live (rebuilds the preview only when
-- the derived length actually changed).
local function SyncLoopLenFromGrid()
    if cfg.loop_len_mode ~= 1 then return end
    -- Also clamps a saved count from an older, wider range.
    cfg.loop_len_grid = math.max(LOOP_GRID_MIN, math.min(LOOP_GRID_MAX, cfg.loop_len_grid))
    local secs = GridCountToSeconds(cfg.loop_len_grid)
    if math.abs(secs - cfg.loop_len) > 1e-6 then
        cfg.loop_len = secs
        QueuePreviewUpdate("end")
    end
end

function UpdatePreviewLoop(cursor_mode)
    preview_loop_takes = {}
    local first_start, first_end, first_xfade = 0, 0, 0
    local first_result_set = false
    local start_base = original_env.cursor
    local eps = 0.000001

    -- Explicit pieces (rather than SplitMediaItem) do not depend on project
    -- automatic-fade/split settings; fades are assigned to each piece.
    for i, orig_item in ipairs(target_items) do
        local prev_track = preview_tracks[i]
        local orig_len = target_meta[i].len
        local loop_len = math.max(0.01, cfg.loop_len)

        local tile_count, step_len, actual_fade, tile_len, seam_offset =
            CalculateLoopTilePlan(orig_len, loop_len, cfg.fade_len)
        local src_start = EffectiveSourceStart(orig_len, seam_offset)
        local src_shift = (src_start - seam_offset) * target_meta[i].playrate
        if not ValidSessionTrack(prev_track) then
            error(string.format("Missing preview track for source item %d", i))
        end
        local chunk_ok, chunk = reaper.GetItemStateChunk(orig_item, "", false)
        if not chunk_ok or not chunk or chunk == "" then
            error(string.format("Unable to copy source item %d", i))
        end
        -- Build the *same* wrapped-seam geometry without splitting an item at
        -- a potentially negative project time. This is critical at cursor 0:
        -- older code first positioned the full tile at start_base-seam_offset
        -- and then SplitMediaItem() at start_base. Some REAPER project settings
        -- disallow negative item starts, so the split can fail silently.
        --
        -- The seam begins at Source Start (item-local time). The ending half
        -- reads the source immediately BEFORE that point. Their end/start
        -- therefore meet at precisely the same source sample when repeated.
        local function PlacePiece(pos, len, offset_from_segment, fade_in, fade_out)
            local item = reaper.AddMediaItemToTrack(prev_track)
            if not item or not reaper.SetItemStateChunk(item, chunk, false) then
                error(string.format("Unable to create loop piece for source item %d", i))
            end
            local take = reaper.GetActiveTake(item)
            if not take then
                error(string.format("Missing take for source item %d", i))
            end
            reaper.SetMediaItemInfo_Value(item, "B_LOOPSRC", 0)
            reaper.SetMediaItemInfo_Value(item, "I_GROUPID", 0) -- Never group preview fragments with source items.
            reaper.SetMediaItemInfo_Value(item, "C_BEHAVIOR", 1)
            reaper.SetMediaItemSelected(item, false)
            reaper.SetMediaItemInfo_Value(item, "D_POSITION", pos)
            reaper.SetMediaItemInfo_Value(item, "D_LENGTH", len)
            -- Set source offset after geometry, so no long source-item length
            -- is present when REAPER validates the new take start position.
            local original_offs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
            local adjusted = original_offs + src_shift
                + offset_from_segment * target_meta[i].playrate
            if math.abs(adjusted - original_offs) > eps then
                reaper.SetMediaItemTakeInfo_Value(take, "D_STARTOFFS", adjusted)
            end
            SetLoopItemFades(item, fade_in, fade_out)
            reaper.SetMediaItemInfo_Value(item, "C_FADEINSHAPE", cfg.shape_idx)
            reaper.SetMediaItemInfo_Value(item, "C_FADEOUTSHAPE", cfg.shape_idx)
            return item
        end

        -- First half of the seam: output begins at Source Start.
        -- tile_len / 2 == seam_offset by construction.
        PlacePiece(start_base, tile_len - seam_offset,
            seam_offset, 0, actual_fade)

        -- Full middle tiles. Because actual_fade < step_len, all start at or
        -- after start_base, including when the project cursor is at 0.
        for tile_idx = 1, tile_count - 1 do
            PlacePiece(start_base - seam_offset + tile_idx * step_len,
                tile_len, 0, actual_fade, actual_fade)
        end

        -- Other half of the seam: wrap the original source immediately before
        -- Source Start to the last seam_offset seconds of the final loop.
        PlacePiece(start_base + loop_len - seam_offset, seam_offset,
            0, actual_fade, 0)

        local built_count = reaper.CountTrackMediaItems(prev_track)
        if built_count ~= tile_count + 1 then
            error(string.format("Source %d: Expected %d loop pieces, got %d",
                i, tile_count + 1, built_count))
        end

        local cache = {
            orig_len = orig_len, seam_offset = seam_offset,
            playrate = target_meta[i].playrate, built_source_start = src_start,
            current_source_start = src_start, takes = {}
        }
        for idx = 0, reaper.CountTrackMediaItems(prev_track) - 1 do
            local take = reaper.GetActiveTake(reaper.GetTrackMediaItem(prev_track, idx))
            if take then
                cache.takes[#cache.takes + 1] = {
                    take = take, built_offset = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
                }
            end
        end
        preview_loop_takes[i] = cache

        if not first_result_set then
            first_start = start_base
            first_end = start_base + loop_len
            first_xfade = start_base + (step_len * 0.5)
            first_result_set = true
        end
    end

    if first_end > 0 then
        reaper.GetSet_LoopTimeRange(true, false, first_start, first_end, false)
        local start_cursor = math.max(first_start,
            (cursor_mode == "xfade" and first_xfade or first_end) - 1.0)
        reaper.SetEditCurPos(start_cursor, false, false)
        if reaper.GetToggleCommandState(1068) == 0 then reaper.Main_OnCommand(1068, 0) end
    end
end

local function GenerateSequence(N, required_items)
    math.randomseed(cfg.seq_seed)
    
    local function generate_bag()
        local bag = {}
        for i = 1, N do table.insert(bag, i) end
        for i = N, 2, -1 do
            local j = math.random(i)
            bag[i], bag[j] = bag[j], bag[i]
        end
        return bag
    end
    
    local sequence = {}
    local cycle_bag = generate_bag()
    
    while #sequence < required_items do
        if cfg.seq_rand_mode == 0 then
            if cfg.seq_no_consec and N > 1 and cycle_bag[N] == cycle_bag[1] then
                cycle_bag[1], cycle_bag[2] = cycle_bag[2], cycle_bag[1]
            end
            for _, item_idx in ipairs(cycle_bag) do
                table.insert(sequence, item_idx)
            end
        else
            local new_bag = generate_bag()
            if cfg.seq_no_consec and N > 1 and #sequence > 0 and new_bag[1] == sequence[#sequence] then
                local swap_idx = math.random(2, N)
                new_bag[1], new_bag[swap_idx] = new_bag[swap_idx], new_bag[1]
            end
            for _, item_idx in ipairs(new_bag) do
                table.insert(sequence, item_idx)
            end
        end
    end
    return sequence
end

function UpdatePreviewSeq()
    local interval_sec = cfg.seq_int_sec
    if cfg.seq_int_mode == 1 then
        local bpm = reaper.TimeMap_GetDividedBpmAtTime(0)
        interval_sec = (60 / bpm) * (4 / cfg.seq_int_grid)
    elseif cfg.seq_int_mode == 2 then
        interval_sec = 60 / cfg.seq_int_rpm
    end
    if interval_sec < 0.01 then interval_sec = 0.01 end

    local required_items = math.ceil(cfg.seq_len / interval_sec) + 10
    local sequence = GenerateSequence(#target_items, required_items)

    local start_base = original_env.cursor
    local rel_time = 0.0
    local item_idx = 1
    local track_busy_until = {}
    for i = 1, #preview_tracks do track_busy_until[i] = 0.0 end
    
    local placed_items = {}
    
    while rel_time < cfg.seq_len do
        local abs_time = start_base + rel_time
        local target_track_idx = 1
        local found_free = false
        local max_spill_tracks = math.min(cfg.seq_poly + 4, #preview_tracks)
        
        for i = 1, cfg.seq_poly do
            if track_busy_until[i] <= abs_time then
                target_track_idx = i; found_free = true; break
            end
        end
        if not found_free and cfg.seq_rel > 0.0 then
            for i = cfg.seq_poly + 1, max_spill_tracks do
                if track_busy_until[i] <= abs_time then
                    target_track_idx = i; found_free = true; break
                end
            end
        end
        if not found_free then
            local min_busy = 999999
            for i = 1, cfg.seq_poly do
                if track_busy_until[i] < min_busy then
                    min_busy = track_busy_until[i]
                    target_track_idx = i
                end
            end
        end
        
        local orig_i = sequence[item_idx]
        local orig_item = target_items[orig_i]
        local meta = target_meta[orig_i]
        
        for i = #placed_items, 1, -1 do
            local p_item = placed_items[i]
            if p_item.track_idx == target_track_idx and p_item.end_time > abs_time then
                local trunc_len = math.max(0.001, abs_time - p_item.start_time)
                reaper.SetMediaItemInfo_Value(p_item.item, "D_LENGTH", trunc_len)
                reaper.SetMediaItemInfo_Value(p_item.item, "D_FADEOUTLEN", trunc_len * p_item.fo_ratio)
                p_item.end_time = abs_time
                break
            end
        end

        local _, chunk = reaper.GetItemStateChunk(orig_item, "", false)
        local new_item = reaper.AddMediaItemToTrack(preview_tracks[target_track_idx])
        reaper.SetItemStateChunk(new_item, chunk, false)
        reaper.SetMediaItemSelected(new_item, false)
        
        local var_val = (math.random() * 2 - 1) * cfg.seq_pitch
        local new_rate = meta.playrate * (2 ^ (var_val / 12))
        local take = reaper.GetActiveTake(new_item)
        if take then reaper.SetMediaItemTakeInfo_Value(take, "D_PLAYRATE", new_rate) end
        
        local new_len = meta.len * (meta.playrate / new_rate)
        
        reaper.SetMediaItemInfo_Value(new_item, "D_LENGTH", new_len)
        reaper.SetMediaItemInfo_Value(new_item, "D_POSITION", abs_time)
        
        table.insert(placed_items, {item = new_item, track_idx = target_track_idx, start_time = abs_time, end_time = abs_time + new_len, fo_ratio = meta.fo_ratio})
        track_busy_until[target_track_idx] = abs_time + new_len + cfg.seq_rel
        
        rel_time = rel_time + interval_sec
        item_idx = item_idx + 1
    end
    
    reaper.GetSet_LoopTimeRange(true, false, start_base, start_base + cfg.seq_len, false)
    reaper.SetEditCurPos(start_base, false, false)
    if reaper.GetToggleCommandState(1068) == 0 then reaper.Main_OnCommand(1068, 0) end
end

function UpdatePreview(cursor_mode)
    if not preview_enabled or not is_valid or not is_session_active then return false end
    ObserveExternalChanges()
    reaper.PreventUIRefresh(1)
    local ok, why = xpcall(function()
        for _, tr in ipairs(preview_tracks) do
            if not ValidSessionTrack(tr) then error("Preview track was removed") end
            while reaper.CountTrackMediaItems(tr) > 0 do
                local item = reaper.GetTrackMediaItem(tr, 0)
                if not item or not reaper.DeleteTrackMediaItem(tr, item) then
                    error("Cannot clear an earlier preview segment")
                end
            end
        end

        if cfg.active_tab == 0 then UpdatePreviewLoop(cursor_mode)
        else
            preview_loop_takes = {}
            UpdatePreviewSeq()
        end

        local max_used = 0
        for i, tr in ipairs(preview_tracks) do
            if reaper.CountTrackMediaItems(tr) > 0 then max_used = i end
        end
        if max_used == 0 then error("No preview items were generated") end

        for i, tr in ipairs(preview_tracks) do
            if i <= max_used then
                reaper.SetMediaTrackInfo_Value(tr, "B_SHOWINTCP", 1)
                reaper.SetMediaTrackInfo_Value(tr, "B_SHOWINMIXER", 1)
                reaper.SetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH", (i == max_used) and -1 or 0)
            else
                reaper.SetMediaTrackInfo_Value(tr, "B_SHOWINTCP", 0)
                reaper.SetMediaTrackInfo_Value(tr, "B_SHOWINMIXER", 0)
                reaper.SetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH", 0)
            end
        end
        if preview_folder_track then
            reaper.SetMediaTrackInfo_Value(preview_folder_track, "I_FOLDERDEPTH", max_used > 0 and 1 or 0)
        end
    end, debug.traceback)

    -- Always balance UI refresh even when cloning or building an item fails.
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    if not ok then
        preview_loop_takes = {}
        is_valid = false
        err_msg = "Preview build failed (see REAPER console)."
        reaper.ShowConsoleMsg("JKK_Loopmaker preview: " .. tostring(why) .. "\n")
        return false
    end
    CaptureExpectedTimeline()
    last_preview_rebuild = reaper.time_precise()
    return true
end

-- ==========================================
-- Apply & Revert
-- ==========================================
-- Each selected source has its own preview track. Finalizing only the first
-- preview track silently left other loops split into multiple items.
-- Do not use the time-selection-based Glue action (41588): users may change
-- the time selection while Preview is running, so it is not a safe input.
-- 40362 is "Item: Glue items, ignoring time selection".
local GLUE_IGNORE_TIME_SELECTION = 40362
local LOOP_GLUE_EPS = 0.002 -- 2 ms tolerance for render/sample-frame rounding.

local function GlueAndVerifyLoopTracks()
    local expected_start = original_env.cursor
    local expected_len = math.max(0.01, cfg.loop_len)
    for i = 1, #target_items do
        local tr = preview_tracks[i]
        if not ValidSessionTrack(tr) then
            return false, string.format("Preview track %d is missing", i)
        end
        local n = reaper.CountTrackMediaItems(tr)
        if n < 2 then
            return false, string.format("Preview track %d has %d pieces; the loop preview is incomplete", i, n)
        end
        -- The Glue action works on the selection, not on a passed track.  Always
        -- select ONLY the pieces belonging to this source/preview track.
        reaper.Main_OnCommand(40289, 0) -- Unselect all media items.
        for j = 0, n - 1 do
            local item = reaper.GetTrackMediaItem(tr, j)
            if item then reaper.SetMediaItemSelected(item, true) end
        end
        reaper.Main_OnCommand(GLUE_IGNORE_TIME_SELECTION, 0)

        local remaining = reaper.CountTrackMediaItems(tr)
        if remaining ~= 1 then
            return false, string.format(
                "Source %d: Glue returned %d items (expected 1)", i, remaining)
        end
        -- REAPER may change selection during Glue. Always inspect the actual
        -- result on the relevant track, never GetSelectedMediaItem(0, 0).
        local glued = reaper.GetTrackMediaItem(tr, 0)
        local start_pos = reaper.GetMediaItemInfo_Value(glued, "D_POSITION")
        local length = reaper.GetMediaItemInfo_Value(glued, "D_LENGTH")
        if math.abs(start_pos - expected_start) > LOOP_GLUE_EPS
            or math.abs(length - expected_len) > LOOP_GLUE_EPS then
            return false, string.format(
                "Source %d: Glue bounds mismatch (start %.4f, length %.4f; expected %.4f, %.4f)",
                i, start_pos, length, expected_start, expected_len)
        end
        if not reaper.GetActiveTake(glued) then
            return false, string.format("Source %d: Glue returned an item without an active take", i)
        end
        reaper.SetMediaItemInfo_Value(glued, "B_LOOPSRC", 1)
        SetLoopItemFades(glued, 0, 0)
    end
    return true
end

function ApplyAndClose()
    if not preview_enabled or not is_valid or not is_session_active then return false end
    ObserveExternalChanges()
    -- Never discard source items before we know that every source has a valid
    -- glued result. Failure leaves the window open and the originals intact.
    if cfg.active_tab == 0 and cfg.glue_res then
        reaper.Undo_BeginBlock()
        reaper.PreventUIRefresh(1)
        local old_splitautoxfade = BeginLoopmakerNoAutoFades()
        local ran, finished, glue_error = xpcall(GlueAndVerifyLoopTracks, debug.traceback)
        EndLoopmakerNoAutoFades(old_splitautoxfade)
        reaper.PreventUIRefresh(-1)
        if not ran or not finished then
            apply_error = "Unable to glue loop. Originals were kept (see REAPER console)."
            reaper.ShowConsoleMsg("JKK_Loopmaker glue: " .. tostring(ran and glue_error or finished) .. "\n")
            -- The built-in action may have changed one of the temporary items;
            -- close the Undo block first, then regenerate from the originals.
            reaper.Undo_EndBlock(Undo.Label("loopmaker.glue_incomplete"), -1)
            UpdatePreview("end")
            return false
        end
    else
        reaper.Undo_BeginBlock()
    end

    reaper.PreventUIRefresh(1)
    local ok, err = xpcall(function()
        if cfg.src_mode == 0 then
            for _, orig_item in ipairs(target_items) do
                if reaper.ValidatePtr(orig_item, "MediaItem*") then
                    local orig_track = reaper.GetMediaItem_Track(orig_item)
                    reaper.DeleteTrackMediaItem(orig_track, orig_item)
                end
            end
        elseif cfg.src_mode == 1 then
            for _, orig_item in ipairs(target_items) do
                if reaper.ValidatePtr(orig_item, "MediaItem*") then
                    reaper.SetMediaItemInfo_Value(orig_item, "B_MUTE", 1)
                end
            end
        end

        local max_used = 0
        for i, tr in ipairs(preview_tracks) do
            if ValidSessionTrack(tr) and reaper.CountTrackMediaItems(tr) > 0 then max_used = i end
        end
        for i = #preview_tracks, 1, -1 do
            local tr = preview_tracks[i]
            if ValidSessionTrack(tr) then
                if i <= max_used then
                    reaper.SetMediaTrackInfo_Value(tr, "B_SHOWINTCP", 1)
                    reaper.SetMediaTrackInfo_Value(tr, "B_SHOWINMIXER", 1)
                    reaper.SetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH", (i == max_used) and -1 or 0)
                else
                    reaper.DeleteTrack(tr)
                end
            end
        end
        RestoreOriginalSolos()
        if ValidSessionTrack(preview_folder_track) then
            reaper.SetMediaTrackInfo_Value(preview_folder_track, "I_FOLDERDEPTH", max_used > 0 and 1 or 0)
            reaper.SetMediaTrackInfo_Value(preview_folder_track, "I_SOLO", 0)
        end
    end, debug.traceback)
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock(cfg.active_tab == 0 and Undo.Label("loopmaker.create_loop") or Undo.Label("loopmaker.create_sequence"), -1)
    if not ok then
        -- This is an unexpected REAPER-side failure, not an ordinary Glue
        -- validation failure. Keep a clear trace rather than claiming success.
        reaper.ShowConsoleMsg("JKK_Loopmaker apply: " .. tostring(err) .. "\n")
        apply_error = "Could not finish loop (see REAPER console)."
        return false
    end
    SaveSettings()
    is_session_active = false
    preview_loop_takes = {}
    pending_preview_mode = nil
    apply_error = nil
    return true
end

function CancelAndRevert()
    if not is_session_active then return end
    local ok, err = WithSessionProject(function()
        ObserveExternalChanges()
        reaper.PreventUIRefresh(1)
        local cleaned, cleanup_err = xpcall(function()
            -- Do not stop transport: playback may have been started by the user.
            for _, tr in ipairs(preview_tracks) do
                if ValidSessionTrack(tr) then reaper.DeleteTrack(tr) end
            end
            if ValidSessionTrack(preview_folder_track) then
                reaper.DeleteTrack(preview_folder_track)
            end
            preview_tracks, preview_folder_track = {}, nil
            RestoreOriginalSolos()
            if original_env.ts_start and not env_changed_by_user.range then
                reaper.GetSet_LoopTimeRange(true, false, original_env.ts_start, original_env.ts_end, false)
            end
            if original_env.cursor and not env_changed_by_user.cursor then
                reaper.SetEditCurPos(original_env.cursor, false, false)
            end
            if not env_changed_by_user.repeat_state
                and (reaper.GetToggleCommandState(1068) == 1) ~= original_env.loop then
                reaper.Main_OnCommand(1068, 0)
            end
        end, debug.traceback)
        reaper.PreventUIRefresh(-1)
        reaper.UpdateArrange()
        if not cleaned then error(cleanup_err) end
    end)
    if not ok then
        reaper.ShowConsoleMsg("JKK_Loopmaker cleanup: " .. tostring(err) .. "\n")
    end
    is_session_active = false
    preview_tracks, preview_folder_track = {}, nil
    original_solos, expected_env = {}, nil
    preview_loop_takes = {}
    pending_preview_mode = nil
    session_project = nil
end

-- Ensure temporary preview tracks and solo overrides are cleaned even when
-- execution aborts (e.g. a ReaScript runtime error or user stops the script).
reaper.atexit(function()
    if is_session_active then pcall(CancelAndRevert) end
end)

-- ==========================================
-- 6. 메인 UI 루프
-- ==========================================
function Loop()
    CheckAndSyncSelection()
    local style_pop, color_pop = ApplyTheme(ctx)

    ImGui.PushFont(ctx, font, 14)
    ImGui.PushStyleVar(ctx, ImGui.StyleVar_FramePadding, 6, 3)
    ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, 10, 5)
    ImGui.PushStyleVar(ctx, ImGui.StyleVar_GrabMinSize, 14)

    ImGui.SetNextWindowSizeConstraints(ctx, 500, 500, 9999, 9999)
    ImGui.SetNextWindowSize(ctx, 540, 540, ImGui.Cond_FirstUseEver)
    
    local visible, open = ImGui.Begin(ctx, 'JKK_Loopmaker', true, WindowChrome.flags()
        | reaper.ImGui_WindowFlags_NoScrollbar() | reaper.ImGui_WindowFlags_NoScrollWithMouse())
    
    if visible then
        if WindowChrome.header(ctx, 'JKK Loopmaker', 'loopmaker') then open = false end
        local enter_pressed = ImGui.IsKeyPressed(ctx, ImGui.Key_Enter) or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter)
        if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) and not (ImGui.IsWindowDocked and ImGui.IsWindowDocked(ctx)) then
            open = false
        end
        if ImGui.IsKeyPressed(ctx, ImGui.Key_Space) then reaper.Main_OnCommand(40044, 0) end
        -- Ctrl+Click slider numeric input uses Enter to commit, not to Make Loop.
        if preview_enabled and is_session_active and is_valid and enter_pressed
            and not ImGui.IsAnyItemActive(ctx) then
            FlushPreviewUpdate(true)
            if ApplyAndClose() then open = false end
        end

        local avail_w = ImGui.GetContentRegionAvail(ctx)
        
        ImGui.TextColored(ctx, GetColor("accent"), string.format("Selected %d items", #target_items))
        ImGui.Spacing(ctx)
        
        if ImGui.BeginTabBar(ctx, "MainTabs") then
            -- ================= TAB 1 : Loopmaker =================
            if ImGui.BeginTabItem(ctx, "Loopmaker") then
                if cfg.active_tab ~= 0 then 
                    cfg.active_tab = 0; SaveSettings()
                    if is_session_active then CancelAndRevert() end 
                end
                
                ImGui.Spacing(ctx)
                local label_w = 90
                
                -- Length: update while dragging; save ExtState only on mouse release.
                -- Seconds or project-grid units (button at the right toggles).
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Length")
                ImGui.SameLine(ctx, label_w)
                local unit_btn_w, unit_spacing = 38, 10
                ImGui.SetNextItemWidth(ctx, avail_w - label_w - unit_btn_w - unit_spacing)
                if cfg.loop_len_mode == 1 then
                    SyncLoopLenFromGrid()
                    local grid_fmt = "%d Grid  (" .. string.format("%.2f", cfg.loop_len) .. " s)"
                    local changed_grid, new_grid = ImGui.SliderInt(ctx, "##loop_len_grid",
                        cfg.loop_len_grid, LOOP_GRID_MIN, LOOP_GRID_MAX, grid_fmt)
                    if changed_grid then
                        cfg.loop_len_grid = math.max(LOOP_GRID_MIN, math.min(LOOP_GRID_MAX, new_grid))
                        SyncLoopLenFromGrid()
                    end
                else
                    local changed_len, new_len = ImGui.SliderDouble(ctx, "##loop_len", cfg.loop_len, 1.0, 30.0, "%.1f s")
                    if changed_len then cfg.loop_len = new_len; QueuePreviewUpdate("end") end
                end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) then
                    SaveSettings(); FlushPreviewUpdate(true)
                end
                ImGui.SameLine(ctx)
                if ImGui.Button(ctx, (cfg.loop_len_mode == 1 and "Grid" or "Sec") .. "##loop_len_unit",
                    unit_btn_w, ImGui.GetFrameHeight(ctx)) then
                    if cfg.loop_len_mode == 1 then
                        cfg.loop_len_mode = 0   -- keep the current seconds value
                    else
                        cfg.loop_len_mode = 1
                        cfg.loop_len_grid = SecondsToGridCount(cfg.loop_len)
                        SyncLoopLenFromGrid()
                    end
                    SaveSettings(); FlushPreviewUpdate(true)
                end

                -- Source Start uses item-local seconds (Ctrl+Click to type).
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Source Start")
                ImGui.SameLine(ctx, label_w)
                ImGui.SetNextItemWidth(ctx, avail_w - label_w)
                local start_min, start_max, source_start = DisplaySourceStartBounds()
                if start_min then
                    local locked = start_max - start_min < 0.000001
                    if locked then ImGui.BeginDisabled(ctx, true) end
                    local changed_start, new_start = ImGui.SliderDouble(
                        ctx, "##loop_src_start", source_start, start_min,
                        locked and (start_min + 0.001) or start_max, "%.2f s")
                    if locked then ImGui.EndDisabled(ctx) end
                    local reset_start = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                    if reset_start then changed_start = true; cfg.loop_src_start = nil end
                    if changed_start then
                        if not reset_start then
                            cfg.loop_src_start = math.max(start_min, math.min(start_max, new_start))
                        end
                        UpdatePreviewSourceStart() -- in-place, no rebuild; every drag frame
                    end
                    if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_start then SaveSettings() end
                else
                    ImGui.BeginDisabled(ctx, true)
                    ImGui.SliderDouble(ctx, "##loop_src_start", 0, 0, 1, "%.2f s")
                    ImGui.EndDisabled(ctx)
                end

                -- Crossfade: apply during the drag.
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Crossfade")
                ImGui.SameLine(ctx, label_w)
                local btn_w, spacing = 38, 10
                ImGui.SetNextItemWidth(ctx, avail_w - label_w - btn_w - spacing)
                local changed_fade, new_fade = ImGui.SliderDouble(ctx, "##fade_len", cfg.fade_len, 0.1, 5.0, "%.2f s")
                local reset_fade = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                if reset_fade then new_fade = 1.0; changed_fade = true end
                if changed_fade then cfg.fade_len = new_fade; QueuePreviewUpdate("xfade") end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_fade then
                    SaveSettings(); FlushPreviewUpdate(true)
                end
                
                ImGui.SameLine(ctx)
                local b_clk, b_rclk = DrawFadeCurveButton(ctx, "xfade_shape_btn", cfg.shape_idx, false)
                if b_clk then cfg.shape_idx = (cfg.shape_idx + 1) % 7; SaveSettings(); UpdatePreview("xfade") end
                if b_rclk then ImGui.OpenPopup(ctx, "xfade_shape_popup") end
                local new_shape = DrawFadeCurveSelectorPopup(ctx, "xfade_shape_popup", cfg.shape_idx, false)
                if new_shape then cfg.shape_idx = new_shape; SaveSettings(); UpdatePreview("xfade") end
                
                ImGui.EndTabItem(ctx)
            end
            
            -- ================= TAB 2 : Sequencer =================
            if ImGui.BeginTabItem(ctx, "Sequencer") then
                if cfg.active_tab ~= 1 then 
                    cfg.active_tab = 1; SaveSettings()
                    if is_session_active then CancelAndRevert() end 
                end
                
                ImGui.Spacing(ctx)
                
                local label_w = 90
                local content_w = avail_w - label_w
                
                -- 1. Length
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Length")
                ImGui.SameLine(ctx, label_w)
                ImGui.SetNextItemWidth(ctx, content_w)
                local c_len, n_len = ImGui.SliderDouble(ctx, "##seq_len", cfg.seq_len, 1.0, 10.0, "%.1f s")
                local reset_seq_len = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                if reset_seq_len then n_len = 5.0; c_len = true end
                if c_len then cfg.seq_len = n_len; QueuePreviewUpdate() end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_seq_len then
                    SaveSettings(); FlushPreviewUpdate(true)
                end
                
                -- 2. Interval
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Interval")
                ImGui.SameLine(ctx, label_w)
                ImGui.SetNextItemWidth(ctx, content_w)
                
                local c_val = false
                if cfg.seq_int_mode == 0 then
                    local chg, val = ImGui.SliderDouble(ctx, "##seq_int", cfg.seq_int_sec, 0.05, 2.0, seq_int_formats[1])
                    if chg then cfg.seq_int_sec = val; c_val = true end
                elseif cfg.seq_int_mode == 1 then
                    local chg, val = ImGui.SliderInt(ctx, "##seq_int", cfg.seq_int_grid, 1, 10, seq_int_formats[2])
                    if chg then cfg.seq_int_grid = val; c_val = true end
                elseif cfg.seq_int_mode == 2 then
                    local chg, val = ImGui.SliderInt(ctx, "##seq_int", cfg.seq_int_rpm, 60, 1200, seq_int_formats[3])
                    if chg then cfg.seq_int_rpm = val; c_val = true end
                end
                local cycle_interval = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                if cycle_interval then
                    cfg.seq_int_mode = (cfg.seq_int_mode + 1) % 3
                    c_val = true
                end
                if c_val then QueuePreviewUpdate() end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) or cycle_interval then
                    SaveSettings(); FlushPreviewUpdate(true)
                end
                
                -- 3. Polyphony
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Polyphony")
                ImGui.SameLine(ctx, label_w)
                ImGui.SetNextItemWidth(ctx, content_w)
                local c_poly, n_poly = ImGui.SliderInt(ctx, "##seq_poly", cfg.seq_poly, 1, 8, "%d Voices")
                local reset_poly = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                if reset_poly then n_poly = 1; c_poly = true end
                if c_poly then cfg.seq_poly = n_poly; QueuePreviewUpdate() end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_poly then
                    SaveSettings(); FlushPreviewUpdate(true)
                end
                
                -- 4. Release
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Release")
                ImGui.SameLine(ctx, label_w)
                ImGui.SetNextItemWidth(ctx, content_w)
                local c_rel, n_rel = ImGui.SliderDouble(ctx, "##seq_rel", cfg.seq_rel, 0.0, 3.0, "%.2f s")
                local reset_rel = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                if reset_rel then n_rel = 0.0; c_rel = true end
                if c_rel then cfg.seq_rel = n_rel; QueuePreviewUpdate() end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_rel then
                    SaveSettings(); FlushPreviewUpdate(true)
                end
                
                ImGui.Spacing(ctx); ImGui.Separator(ctx); ImGui.Spacing(ctx)
                
                -- 5. Pitch Var
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Pitch Var.")
                ImGui.SameLine(ctx, label_w)
                ImGui.SetNextItemWidth(ctx, content_w)
                local c_ptc, n_ptc = ImGui.SliderDouble(ctx, "##seq_pitch", cfg.seq_pitch, 0.0, 3.0, "%.2f st")
                local reset_ptc = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
                if reset_ptc then n_ptc = 0.0; c_ptc = true end
                if c_ptc then cfg.seq_pitch = n_ptc; QueuePreviewUpdate() end
                if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_ptc then
                    SaveSettings(); FlushPreviewUpdate(true)
                end

                -- 6. Rand mode, Checkbox, Shuffle
                ImGui.AlignTextToFramePadding(ctx)
                ImGui.Text(ctx, "Rand mode")
                ImGui.SameLine(ctx, label_w)
                
                local combo_w = 135
                -- Preview text is drawn centered over the combo frame (the
                -- built-in preview is always left-aligned), so pass "" here.
                local combo_x, combo_y = ImGui.GetCursorScreenPos(ctx)
                local combo_h = ImGui.GetFrameHeight(ctx)
                local combo_dl = ImGui.GetWindowDrawList(ctx)
                local combo_text = rand_modes[cfg.seq_rand_mode + 1] or ""
                ImGui.SetNextItemWidth(ctx, combo_w)
                if ImGui.BeginCombo(ctx, "##rand_mode", "") then
                    for i, mode in ipairs(rand_modes) do
                        if ImGui.Selectable(ctx, mode, cfg.seq_rand_mode == (i-1)) then
                            cfg.seq_rand_mode = i - 1; SaveSettings(); UpdatePreview()
                        end
                    end
                    ImGui.EndCombo(ctx)
                end
                do
                    -- Center in the text area (frame minus the arrow button).
                    local tw = ImGui.CalcTextSize(ctx, combo_text)
                    local area_w = combo_w - combo_h
                    local tx = combo_x + math.max(0, (area_w - tw) * 0.5)
                    local ty = combo_y + (combo_h - ImGui.GetTextLineHeight(ctx)) * 0.5
                    ImGui.DrawList_AddText(combo_dl, tx, ty, ImGui.GetStyleColor(ctx, ImGui.Col_Text), combo_text)
                end

                ImGui.SameLine(ctx)
                local chg_c, val_c = ImGui.Checkbox(ctx, T("No Same Consec.") .. "##seq_no_consec", cfg.seq_no_consec)
                if chg_c then cfg.seq_no_consec = val_c; SaveSettings(); UpdatePreview() end
                
                ImGui.SameLine(ctx)
                local shuffle_w = 80
                local slider_right_x = label_w + content_w
                ImGui.SetCursorPosX(ctx, slider_right_x - shuffle_w)
                
                PushButton(ctx, "primary")
                if ImGui.Button(ctx, "Shuffle", shuffle_w, ImGui.GetFrameHeight(ctx)) then
                    cfg.seq_seed = cfg.seq_seed + 1
                    SaveSettings(); UpdatePreview()
                end
                PopButton(ctx)

                ImGui.EndTabItem(ctx)
            end
            ImGui.EndTabBar(ctx)
        end
        
        local fh = ImGui.GetFrameHeight(ctx)
        local sp_y = 5
        local btn_height = 45
        local label_w = 90

        local bottom_h = btn_height + (fh + sp_y) * 3 + 15
        local warning_h = ImGui.GetTextLineHeight(ctx) + sp_y
        bottom_h = bottom_h + warning_h

        local _, c_avail_h = ImGui.GetContentRegionAvail(ctx)
        if c_avail_h > bottom_h then 
            ImGui.SetCursorPosY(ctx, ImGui.GetCursorPosY(ctx) + c_avail_h - bottom_h) 
        end
        
        ImGui.Separator(ctx)
        ImGui.Spacing(ctx)
        
        -- Preview Vol: set track gain immediately, persist only when finished.
        ImGui.AlignTextToFramePadding(ctx)
        ImGui.Text(ctx, "Preview Vol")
        ImGui.SameLine(ctx, label_w)
        ImGui.SetNextItemWidth(ctx, avail_w - label_w)
        local changed_vol, new_vol = ImGui.SliderDouble(ctx, "##preview_vol", cfg.preview_vol, -60.0, 12.0, "%.1f dB")
        local reset_vol = ImGui.IsItemHovered(ctx) and ImGui.IsMouseClicked(ctx, 1)
        if reset_vol then new_vol = 0.0; changed_vol = true end
        if changed_vol then
            cfg.preview_vol = new_vol
            if preview_folder_track and reaper.ValidatePtr(preview_folder_track, "MediaTrack*") then
                reaper.SetMediaTrackInfo_Value(preview_folder_track, "D_VOL", 10 ^ (new_vol / 20.0))
            end
        end
        if ImGui.IsItemDeactivatedAfterEdit(ctx) or reset_vol then SaveSettings() end
        
        -- Handling 콤보박스
        local modes = {"Replace in place", "Create new track & Mute original", "Create new track & Keep original"}
        ImGui.AlignTextToFramePadding(ctx)
        ImGui.Text(ctx, "Handling")
        ImGui.SameLine(ctx, label_w)
        ImGui.SetNextItemWidth(ctx, avail_w - label_w)
        if ImGui.BeginCombo(ctx, "##src_handling", modes[cfg.src_mode + 1]) then
            for i, mode in ipairs(modes) do
                if ImGui.Selectable(ctx, mode, cfg.src_mode == (i-1)) then cfg.src_mode = i - 1; SaveSettings() end
            end
            ImGui.EndCombo(ctx)
        end
        
        if cfg.active_tab == 0 then
            ImGui.SetCursorPosX(ctx, label_w)
            local changed_glue, new_glue = ImGui.Checkbox(ctx, "Glue final result into single item", cfg.glue_res)
            if changed_glue then cfg.glue_res = new_glue; SaveSettings() end
        else
            ImGui.Dummy(ctx, 0, fh)
        end
        
        local can_apply = preview_enabled and is_session_active and is_valid
        if apply_error then
            ImGui.TextColored(ctx, GetColor("accent"), "[!] " .. apply_error)
        elseif not can_apply then
            local status = (not preview_enabled and "Enable Preview to create a loop or sequence.")
                or ((not is_valid and err_msg ~= "") and err_msg or "Preparing preview...")
            ImGui.TextColored(ctx, GetColor("accent"), "[!] " .. status)
        else
            ImGui.Dummy(ctx, 0, ImGui.GetTextLineHeight(ctx))
        end

        -- Bottom action row: persistent toggle, dark = OFF / bright = ON.
        -- Preview must remain clickable even while Make Loop/Arrange Items
        -- is disabled; disabling the entire row would make Preview unusable.
        ImGui.PushFont(ctx, font_btn, 18)
        local preview_button_width = 110
        local action_gap = 10
        PushButton(ctx, preview_enabled and "highlight" or "primary")
        if ImGui.Button(ctx, "Preview##JKK_PreviewToggle", preview_button_width, btn_height) then
            preview_enabled = not preview_enabled
            apply_error = nil
            if not preview_enabled and is_session_active then CancelAndRevert() end
        end
        PopButton(ctx)

        ImGui.SameLine(ctx, 0, action_gap)
        -- Re-evaluate after the toggle. A newly enabled preview still has to
        -- finish setup before applying; a disabled preview can never apply.
        can_apply = preview_enabled and is_session_active and is_valid
        if not can_apply then ImGui.BeginDisabled(ctx, true) end
        PushButton(ctx, "confirm")
        local btn_text = (cfg.active_tab == 0) and " Make Loop " or " Arrange Items "
        if ImGui.Button(ctx, btn_text, -1, btn_height) then
            FlushPreviewUpdate(true)
            if ApplyAndClose() then open = false end
        end
        PopButton(ctx)
        if not can_apply then ImGui.EndDisabled(ctx) end
        ImGui.PopFont(ctx)

        -- Drags rebuild the preview continuously; the queued final value is
        -- flushed on release and before Apply.
        FlushPreviewUpdate(false)
    end
    ImGui.End(ctx)

    ImGui.PopStyleVar(ctx, 3)
    ImGui.PopFont(ctx)
    if color_pop > 0 then ImGui.PopStyleColor(ctx, color_pop) end
    if style_pop > 0 then ImGui.PopStyleVar(ctx, style_pop) end

    if open then
        reaper.defer(Loop)
    else
        SaveSettings()
        if is_session_active then CancelAndRevert() end
    end
end

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Loop=meter and meter().wrap(reaper,'JKK_Loopmaker',Loop) or Loop
reaper.defer(Loop)
