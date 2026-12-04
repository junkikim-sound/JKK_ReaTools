--========================================================
-- @description JKK Variator
-- @author Junki Kim
-- @version 1.0.2
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Add JKK Profiler callback instrumentation.
--   최대 베리에이션 갯수 조정
-- @provides
--   [nomain] Modules/JKK_Variator_Item.lua
--   [nomain] Modules/JKK_Variator_Layout.lua
--   [nomain] Modules/JKK_Variator_Math.lua
--   [nomain] Modules/JKK_Variator_Model.lua
--   [nomain] Modules/JKK_Variator_Preview.lua
--   [nomain] Modules/JKK_Variator_Random.lua
--   [nomain] Modules/JKK_Variator_Session.lua
--   [nomain] Modules/JKK_Variator_UI.lua
-- @about
--   Install JKK Shared alongside this package.
-- Duplicate the selected audio items into randomized variations
-- (Volume / Pan / Pitch / Playrate, static or dynamic points), preview
-- them in the Arrange View and Apply as a single Undo point.
-- Closing the window (X / Esc) cancels and removes every preview clone.
--
-- Modules/
--   JKK_Variator_Random.lua  : deterministic sampling (pure)
--   JKK_Variator_Model.lua   : settings / Link / Lock / generations (pure)
--   JKK_Variator_Layout.lua  : Group / Individual / Gap / collisions (pure)
--   JKK_Variator_Math.lua    : static values, playrate time map, envelopes (pure)
--   JKK_Variator_Item.lua    : snapshot, clone chunk, envelope / stretch marker writer
--   JKK_Variator_Session.lua : preview session, Apply (one Undo), Cancel
--   JKK_Variator_Preview.lua : Space preview transport / restore
--   JKK_Variator_UI.lua      : ReaImGui view
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "variator", debug.getinfo(1, "S").source:sub(2))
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
local SCRIPT_TITLE = "JKK Variator"


-- Re-running the action terminates this instance (its atexit cleanup runs),
-- so two Variator sessions can never overlap.
if RPR.set_action_options then RPR.set_action_options(1 | 4) end

local script_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local function Path(filename)
    return script_dir .. "Modules/" .. filename
end

local Theme        = dofile(jkk_shared_dir .. "JKK_Theme_Core.lua")
local WindowChrome = dofile(jkk_shared_dir .. "JKK_WindowChrome.lua")
local Undo         = dofile(jkk_shared_dir .. "JKK_UndoLabels.lua")
local Session      = dofile(Path("JKK_Variator_Session.lua"))
local Preview      = dofile(Path("JKK_Variator_Preview.lua"))
local View         = dofile(Path("JKK_Variator_UI.lua")).Create({
    theme = Theme, session = Session, preview = Preview, undo = Undo,
})

local ctx = RPR.ImGui_CreateContext("JKK_Variator_Ctx")
-- Space must never "press" the focused widget: keyboard navigation off.
if RPR.ImGui_ConfigVar_Flags and RPR.ImGui_ConfigFlags_NavEnableKeyboard then
    local ok, flags = pcall(RPR.ImGui_GetConfigVar, ctx, RPR.ImGui_ConfigVar_Flags())
    if ok and flags then
        flags = math.floor(flags) & ~RPR.ImGui_ConfigFlags_NavEnableKeyboard()
        pcall(RPR.ImGui_SetConfigVar, ctx, RPR.ImGui_ConfigVar_Flags(), flags)
    end
end

local window_flags = WindowChrome.flags()
    | RPR.ImGui_WindowFlags_NoScrollbar()
    | RPR.ImGui_WindowFlags_NoScrollWithMouse()
    | RPR.ImGui_WindowFlags_AlwaysAutoResize()

local CONTENT_W = 720   -- wide layout: one row per parameter
local open = true
local started = false
local shut = false

local function Shutdown()
    if shut then return end
    shut = true
    View.Shutdown()
    if RPR.set_action_options then RPR.set_action_options(8) end
end
-- Script stop / termination / runtime error: same idempotent cleanup.
RPR.atexit(Shutdown)

local function StartSession()
    local proj = RPR.EnumProjects(-1)
    local leftovers = Session.find_leftovers(proj, nil)
    if #leftovers > 0 then
        local answer = RPR.ShowMessageBox(string.format(
            "이전 JKK Variator 세션에서 정리되지 않은 미리보기 아이템 %d개가 이 프로젝트에 남아 있습니다.\n지금 삭제할까요?",
            #leftovers), SCRIPT_TITLE, 4)
        if answer == 6 then
            Session.delete_leftovers(proj, leftovers, Undo.Label("variator.cleanup_leftovers"))
        end
    end
    local session, info = Session.start(Session.load_settings())
    View.SetSession(session, info)
end

local function Frame()
    if not started then
        started = true
        StartSession()
        if RPR.ImGui_SetNextWindowFocus then RPR.ImGui_SetNextWindowFocus(ctx) end
    end
    local scale = 1.0
    local sp, cp = Theme.ApplyTheme(ctx, scale)
    Theme.PushFont(ctx, scale, "base")
    local pad = 8 * scale
    local w = CONTENT_W * scale + pad * 2
    RPR.ImGui_SetNextWindowSizeConstraints(ctx, w, 0, w, 16384)
    local visible, open_flag = RPR.ImGui_Begin(ctx, SCRIPT_TITLE, open, window_flags)
    if visible then
        if WindowChrome.header(ctx, SCRIPT_TITLE, "variator", View.HeaderInfo()) then open_flag = false end
        if RPR.ImGui_IsWindowFocused(ctx, RPR.ImGui_FocusedFlags_RootAndChildWindows())
            and RPR.ImGui_IsKeyPressed(ctx, RPR.ImGui_Key_Escape(), false)
            and not RPR.ImGui_IsAnyItemActive(ctx)
            and not RPR.ImGui_IsPopupOpen(ctx, "", RPR.ImGui_PopupFlags_AnyPopupId() | RPR.ImGui_PopupFlags_AnyPopupLevel())
            and not (RPR.ImGui_IsWindowDocked and RPR.ImGui_IsWindowDocked(ctx)) then
            open_flag = false
        end
        if View.Draw(ctx, scale) then open_flag = false end
    end
    RPR.ImGui_End(ctx)
    Theme.PopFont(ctx)
    RPR.ImGui_PopStyleVar(ctx, sp)
    RPR.ImGui_PopStyleColor(ctx, cp)
    open = open_flag
end

local function Main()
    local ok, err = xpcall(Frame, debug.traceback)
    if not ok then
        RPR.ShowConsoleMsg("[JKK_Variator] " .. tostring(err) .. "\n")
        open = false
    end
    if open then
        RPR.defer(Main)
    else
        Shutdown()
    end
end

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Main=meter and meter().wrap(RPR,'JKK_Variator',Main) or Main
RPR.defer(Main)
