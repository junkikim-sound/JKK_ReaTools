--========================================================
-- @description JKK Color Palette
-- @author Junki Kim
-- @version 1.0.1
-- @changelog
--   Add JKK Profiler callback instrumentation.
-- @provides
--   [nomain] Modules/JKK_ColorPalette_UI.lua
-- @about
--   Install JKK Shared alongside this package.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "palette", debug.getinfo(1, "S").source:sub(2))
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

local reaper = reaper

-- 토글 액션: 실행 중에는 액션 State가 On, 다시 실행하면 창이 닫힘 (다중 인스턴스 방지)
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function()
    if reaper.set_action_options then reaper.set_action_options(8) end
end)
local ctx = reaper.ImGui_CreateContext("JKK_ColorPalette")

local font = reaper.ImGui_CreateFont('Arial', 14)
reaper.ImGui_Attach(ctx, font)

local theme_module = dofile(jkk_shared_dir .. "JKK_Theme_Core.lua")
local ApplyTheme = theme_module.ApplyTheme
local ui_module = dofile(jkk_dir .. "Modules/JKK_ColorPalette_UI.lua")
local WindowChrome = dofile(jkk_shared_dir .. "JKK_WindowChrome.lua")

local is_open = true

local function Main()
    reaper.ImGui_SetNextWindowSizeConstraints(ctx, 420, 340, 1500, 1000)
    reaper.ImGui_SetNextWindowSize(ctx, 500, 370, reaper.ImGui_Cond_FirstUseEver())
    
    local style_pop, color_pop = ApplyTheme(ctx)
    reaper.ImGui_PushFont(ctx, font, 14)

    local visible, open_flag = reaper.ImGui_Begin(ctx, 'JKK Color Palette', is_open, WindowChrome.flags())

    if visible then
        local should_close = WindowChrome.header(ctx, 'JKK Color Palette', 'palette')
        if ui_module and ui_module.JKK_ColorPalette_Draw then
            should_close = ui_module.JKK_ColorPalette_Draw(ctx) or should_close
        end
        
        if should_close or reaper.ImGui_IsKeyPressed(ctx, reaper.ImGui_Key_Escape()) then 
            open_flag = false 
        end
        
    end
    reaper.ImGui_End(ctx)
    
    reaper.ImGui_PopFont(ctx)
    reaper.ImGui_PopStyleVar(ctx, style_pop)
    reaper.ImGui_PopStyleColor(ctx, color_pop)

    is_open = open_flag

    if is_open then
        if not reaper.ImGui_IsAnyItemActive(ctx) then
            if reaper.ImGui_IsKeyPressed(ctx, reaper.ImGui_Key_Space()) then reaper.Main_OnCommand(40044, 0) end
            if reaper.ImGui_IsKeyDown(ctx, reaper.ImGui_Mod_Ctrl()) and reaper.ImGui_IsKeyPressed(ctx, reaper.ImGui_Key_Z()) then reaper.Main_OnCommand(40029, 0) end
        end
        reaper.defer(Main)
    end
end

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Main=meter and meter().wrap(reaper,'JKK_ColorPalette',Main) or Main
reaper.defer(Main)