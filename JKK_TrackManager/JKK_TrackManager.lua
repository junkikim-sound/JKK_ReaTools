--========================================================
-- @description JKK Track Manager
-- @author Junki Kim
-- @version 1.0.3
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Use the shared color-blend helper instead of a duplicated copy.
--   Balance the ImGui child window lifecycle in Track Manager.
-- @provides
--   [main] Actions/JKK_TrackManager_Open.lua
--   [main] Actions/JKK_TrackManager_TrackActivation.lua
--   [nomain] Modules/JKK_TrackManager_Core.lua
--   [nomain] Modules/JKK_TrackManager_UI.lua
-- @about
--   Install JKK Shared alongside this package.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "track_manager", debug.getinfo(1, "S").source:sub(2))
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

-- 토글 액션: 실행 중에는 액션 State가 On, 다시 실행하면 창이 닫힘 (다중 인스턴스 방지)
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function()
    if reaper.set_action_options then reaper.set_action_options(8) end
end)
local script_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local function Path(filename)
    return script_dir .. "Modules/" .. filename
end

local Core = dofile(Path("JKK_TrackManager_Core.lua"))
local Theme = dofile(jkk_shared_dir .. "JKK_Theme_Core.lua")
local View = dofile(Path("JKK_TrackManager_UI.lua")).Create({core = Core, theme = Theme})
local WindowChrome = dofile(jkk_shared_dir .. "JKK_WindowChrome.lua")

local ctx = RPR.ImGui_CreateContext("JKK_TrackManager_Ctx")
local open = true
local window_flags = WindowChrome.flags()
    | RPR.ImGui_WindowFlags_NoScrollbar()
    | RPR.ImGui_WindowFlags_NoScrollWithMouse()

local function Main()
    RPR.SetExtState(Core.EXT_SEC, Core.EXT_KEYS.HEARTBEAT, tostring(RPR.time_precise()), false)
    if RPR.GetExtState(Core.EXT_SEC, Core.EXT_KEYS.FOCUS_REQ) == "1" then
        RPR.SetExtState(Core.EXT_SEC, Core.EXT_KEYS.FOCUS_REQ, "0", false)
        if RPR.ImGui_SetNextWindowFocus then RPR.ImGui_SetNextWindowFocus(ctx) end
    end

    RPR.ImGui_SetNextWindowSize(ctx, 920, 540, RPR.ImGui_Cond_FirstUseEver())
    RPR.ImGui_SetNextWindowSizeConstraints(ctx, 540, 260, 16384, 16384)
    local sp, cp = Theme.ApplyTheme(ctx, 1.0)
    local visible, open_flag = RPR.ImGui_Begin(ctx, "JKK Track Manager", open, window_flags)

    if visible then
        if WindowChrome.header(ctx, 'JKK Track Manager', 'track_manager') then open_flag = false end
        if RPR.ImGui_IsWindowFocused(ctx, RPR.ImGui_FocusedFlags_RootAndChildWindows())
            and RPR.ImGui_IsKeyPressed(ctx, RPR.ImGui_Key_Escape(), false)
            and not RPR.ImGui_IsAnyItemActive(ctx)
            and not RPR.ImGui_IsPopupOpen(ctx, "", RPR.ImGui_PopupFlags_AnyPopupId() | RPR.ImGui_PopupFlags_AnyPopupLevel())
            and not (RPR.ImGui_IsWindowDocked and RPR.ImGui_IsWindowDocked(ctx)) then
            open_flag = false
        end
        View.Draw(ctx, { embedded = false, scale = 1.0 })
    end
    RPR.ImGui_End(ctx)
    RPR.ImGui_PopStyleVar(ctx, sp)
    RPR.ImGui_PopStyleColor(ctx, cp)
    open = open_flag

    if open then
        if not RPR.ImGui_IsAnyItemActive(ctx) then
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
        RPR.SetExtState(Core.EXT_SEC, Core.EXT_KEYS.HEARTBEAT, "0", false)
        if RPR.ImGui_DestroyContext then RPR.ImGui_DestroyContext(ctx) end
    end
end

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Main=meter and meter().wrap(RPR,'JKK_TrackManager',Main) or Main
RPR.defer(Main)
