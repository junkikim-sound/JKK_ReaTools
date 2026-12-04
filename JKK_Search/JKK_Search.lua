--========================================================
-- @description JKK Search
-- @author Junki Kim
-- @version 1.0.7
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Use the shared Settings PNG for the header settings button.
--   Unify header View Size controls and shared/local size preferences.
--   Respect shared View Size while preserving local size preferences.
--   Keep search usable in narrow docked windows with a compact tools menu.
-- @provides
--   [nomain] Modules/Icons/JKK_Search/Icon_Actions.png
--   [nomain] Modules/Icons/JKK_Search/Icon_AddTag.png
--   [nomain] Modules/Icons/JKK_Search/Icon_AllResult.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Close.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Collapse.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Effects.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Expand.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Favorites_mini.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Favorites.png
--   [nomain] Modules/Icons/JKK_Search/Icon_FXChains.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Instruments.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Items.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Markers.png
--   [nomain] Modules/Icons/JKK_Search/Icon_MediaBrowser.png
--   [nomain] Modules/Icons/JKK_Search/Icon_New.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Recent.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Refresh.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Search.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Setting.png
--   [nomain] Modules/Icons/JKK_Search/Icon_SidePanel.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Tag.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Tracks.png
--   [nomain] Modules/Icons/JKK_Search/Icon_TrackTemplates.png
--   [nomain] Modules/Icons/JKK_Search/Icon_ViewCompact.png
--   [nomain] Modules/Icons/JKK_Search/Icon_ViewDetailed.png
--   [nomain] Modules/JKK_Search_Actions.lua
--   [nomain] Modules/JKK_Search_Index.lua
--   [nomain] Modules/JKK_Search_Library.lua
--   [nomain] Modules/JKK_Search_MediaBrowser.lua
--   [nomain] Modules/JKK_Search_Paths.lua
--   [nomain] Modules/JKK_Search_Query.lua
--   [nomain] Modules/JKK_Search_Store.lua
--   [nomain] Modules/JKK_Search_UI.lua
-- @about
--   Install JKK Shared alongside this package.
-- REAPER 안의 거의 모든 것을 검색하고 즉시 실행하는 검색 창
--  FX(VST/VST3/CLAP/JS/VSTi...), FX Chain, Track Template, Action,
--  Track, Item, Marker/Region, 최근 프로젝트, REAPER FX 폴더(Tags)/Category/Developer
--
-- Modules/
--   JKK_Search_Store.lua   : 설정 / 최근 사용 / 즐겨찾기 저장
--   JKK_Search_Index.lua   : 검색 대상 인덱스 구축
--   JKK_Search_Query.lua   : 매칭 / 점수 / 정렬 / 하이라이트
--   JKK_Search_Actions.lua : 실행 (FX 삽입, 액션 실행 등)
--   JKK_Search_UI.lua      : 화면
--   JKK_Search_Paths.lua   : 생성 파일 보관 위치 (JKK_Search/cache/)
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "search", debug.getinfo(1, "S").source:sub(2))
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
if (tonumber(shared_deps.settings_version) or 0) < 2 then
    reaper.ShowMessageBox('Update JKK Shared in ReaPack to use the current View Size controls.', 'JKK Shared', 0)
    return
end

local RPR = reaper
local SCRIPT_TITLE = "JKK Search"
local VERSION = "1.0.1"


-- 단축키를 다시 누르면 창이 닫히도록 (토글 동작) + 툴바 버튼 점등
if RPR.set_action_options then RPR.set_action_options(1 | 4) end
RPR.atexit(function()
    if RPR.set_action_options then RPR.set_action_options(8) end
    RPR.DeleteExtState("JKK_Search", "heartbeat", false)
end)

----------------------------------------------------------
-- 모듈 로드
----------------------------------------------------------
local script_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local function Path(filename)
    return script_dir .. "Modules/" .. filename
end

local function Load(filename, directory)
    local path = directory and (directory .. filename) or Path(filename)
    if not RPR.file_exists(path) then
        RPR.ShowMessageBox(filename .. " 를 찾을 수 없습니다.\nModules 폴더 위치를 확인해 주세요.", SCRIPT_TITLE .. " Error", 0)
        return nil
    end
    return dofile(path)
end

local Theme        = Load("JKK_Theme_Core.lua", jkk_shared_dir)
local WindowChrome = Load("JKK_WindowChrome.lua", jkk_shared_dir)
local Undo         = Load("JKK_UndoLabels.lua", jkk_shared_dir)
local Sel          = _G.JKK_SelectionManager or Load("JKK_SelectionManager.lua", jkk_shared_dir)
local Store        = Load("JKK_Search_Store.lua")
local Index        = Load("JKK_Search_Index.lua")
local Library      = Load("JKK_Search_Library.lua")
local QueryMod     = Load("JKK_Search_Query.lua")
local ActionsMod   = Load("JKK_Search_Actions.lua")
local UIMod        = Load("JKK_Search_UI.lua")
if not (Theme and WindowChrome and Store and Index and Library and QueryMod and ActionsMod and UIMod) then return end

-- JKK MediaBrowser 연동 (선택 사항: 없거나 실패해도 JKK Search 는 그대로 동작)
local MBLink = nil
local MBChecked = false
local function LoadMBLink()
    if MBChecked then return MBLink end
    MBChecked = true
    local path = Path("JKK_Search_MediaBrowser.lua")
    if RPR.file_exists(path) then
        local ok, mod = pcall(dofile, path)
        -- Hide browser integration when the browser package is absent.
        if ok and type(mod) == "table" and mod.Available and mod.Available() then MBLink = mod end
    end
    return MBLink
end

local Query   = QueryMod.Create({ index = Index, store = Store, library = Library })
local Actions = ActionsMod.Create({ store = Store, sel = Sel, undo = Undo })
local UI      = UIMod.Create({
    theme = Theme, store = Store, index = Index, query = Query,
    actions = Actions, library = Library, mb = MBLink, load_mb = LoadMBLink,
    sel = Sel, version = VERSION, chrome = WindowChrome,
})

----------------------------------------------------------
-- ImGui 컨텍스트
----------------------------------------------------------
local ctx = RPR.ImGui_CreateContext("JKK_Search")
RPR.SetExtState("JKK_Search", "heartbeat", tostring(RPR.time_precise()), false)

-- 방향키가 검색창 밖으로 포커스를 옮기지 않도록 키보드 내비게이션 비활성화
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

-- Start with REAPER's installed-FX list. Disk verification belongs to Refresh.
Index.Rebuild()

local function ProjectOpts()
    return {
        tracks  = Store.Get("search_tracks"),
        items   = Store.Get("search_items"),
        markers = Store.Get("search_markers"),
    }
end
local open = true
local first_frame = true
local prev_expanded = nil
local MIN_W, MIN_EXPANDED_H = 560, 340   -- 창 최소 크기
local last_w, live_h, live_h_frame = nil, nil, nil
local height_anim = nil   -- 펼침/접힘 애니메이션 { from, to, t0 }
local last_heartbeat = 0

local function RunPending(p)
    if p.open_mb then
        local mb = LoadMBLink()
        return mb and mb.Open() or false
    end
    if p.mb then
        local mb = LoadMBLink()
        if not mb then return false, "JKK MediaBrowser integration unavailable" end
        return mb.Send(p.mb)
    end
    local ok, msg = Actions.ExecuteMany(p.entries, p.opts)
    return ok, msg
end

----------------------------------------------------------
-- 메인 루프
----------------------------------------------------------
local function Main()
    local heartbeat_now = RPR.time_precise()
    if heartbeat_now - last_heartbeat >= 0.25 then
        RPR.SetExtState("JKK_Search", "heartbeat", tostring(heartbeat_now), false)
        last_heartbeat = heartbeat_now
    end
    local tcp = RPR.GetExtState("JKK_Search", "tcp_target")
    if tcp ~= "" then
        RPR.DeleteExtState("JKK_Search", "tcp_target", false)
        local project = RPR.EnumProjects(-1)
        local project_id, track_guid = tcp:match("^([^|]+)|(.+)$")
        tcp = project_id == tostring(project) and Actions.SetTCPTrack(track_guid, project)
        if tcp then UI.OpenForTCP() end
    end

    -- Apply TCP targets before indexing; a large index must not delay a click.
    if not first_frame then
        Index.Step(0.012)
        if UI.NeedsProjectIndex() then Index.RefreshProject(false, ProjectOpts()) end
    end

    if first_frame or tcp == true then
        if Store.Get("open_at_mouse") and RPR.GetMousePosition then
            local mx, my = RPR.GetMousePosition()
            if RPR.ImGui_PointConvertNative then
                mx, my = RPR.ImGui_PointConvertNative(ctx, mx, my, false)
            end
            RPR.ImGui_SetNextWindowPos(ctx, mx, my, RPR.ImGui_Cond_Always(), 0.5, 0.3)
        end
        if RPR.ImGui_SetNextWindowFocus then RPR.ImGui_SetNextWindowFocus(ctx) end
    end

    -- 접힘: 높이를 검색줄에 고정(너비만 조절 가능) / 펼침: 마지막으로 쓰던 높이 복원
    local expanded = UI.IsExpanded()
    local saved_h = math.max(MIN_EXPANDED_H, Store.Get("expanded_h"))
    RPR.ImGui_SetNextWindowSize(ctx, 720, saved_h, RPR.ImGui_Cond_FirstUseEver())

    -- 펼침/접힘 애니메이션: 현재 높이 → 목표 높이로 창 높이를 부드럽게 바꾼다
    local now = RPR.time_precise()
    if prev_expanded ~= nil and expanded ~= prev_expanded and live_h_frame then
        if prev_expanded and live_h then Store.Set("expanded_h", math.floor(live_h)) end
        height_anim = {
            from = live_h_frame,
            to = expanded and saved_h or UI.CollapsedHeight(),
            t0 = now,
        }
    end
    local animating = false
    if height_anim then
        local t = (now - height_anim.t0) / UI.AnimDuration
        if t >= 1 then
            height_anim = nil
        else
            local h = height_anim.from + (height_anim.to - height_anim.from) * UI.EaseOutCubic(t)
            RPR.ImGui_SetNextWindowSizeConstraints(ctx, MIN_W, h, 16384, h)
            animating = true
        end
    end
    -- 접히는 동안에는 본문을 계속 그려 내용이 함께 줄어드는 것처럼 보이게
    UI.SetBodyHold(animating and not expanded)

    if animating then
        -- 크기 제약은 위에서 설정
    elseif expanded then
        if prev_expanded == nil then
            -- 펼친 상태로 시작: 저장된 높이를 첫 프레임에 강제 (너비는 그대로)
            RPR.ImGui_SetNextWindowSizeConstraints(ctx, MIN_W, saved_h, 16384, saved_h)
        else
            RPR.ImGui_SetNextWindowSizeConstraints(ctx, MIN_W, MIN_EXPANDED_H, 16384, 16384)
        end
    else
        local ch = UI.CollapsedHeight()
        RPR.ImGui_SetNextWindowSizeConstraints(ctx, MIN_W, ch, 16384, ch)
    end
    prev_expanded = expanded

    local scale = UI.ComputeScale()
    local sp, cp = Theme.ApplyTheme(ctx, scale)
    Theme.PushFont(ctx, scale, "base")
    local visible, open_flag = RPR.ImGui_Begin(ctx, SCRIPT_TITLE, open, window_flags)
    if visible then
        last_w, live_h_frame = RPR.ImGui_GetWindowSize(ctx)
        -- 애니메이션 중간 높이는 "펼친 높이"로 기억하지 않는다
        if expanded and not animating then live_h = live_h_frame end
        if UI.Draw(ctx) then open_flag = false end
    end
    RPR.ImGui_End(ctx)
    Theme.PopFont(ctx)
    RPR.ImGui_PopStyleVar(ctx, sp)
    RPR.ImGui_PopStyleColor(ctx, cp)
    first_frame = false

    local pending = UI.TakePending()
    if pending then
        if pending.close then
            open_flag = false
        else
            UI.SetStatus(RunPending(pending))
        end
    end

    open = open_flag
    if open then
        RPR.defer(Main)
    else
        if UI.IsExpanded() and live_h then Store.Set("expanded_h", math.floor(live_h)) end
        if RPR.ImGui_DestroyContext then RPR.ImGui_DestroyContext(ctx) end
        if pending and pending.close then
            -- 창이 닫히고 REAPER 메인 창으로 포커스가 돌아간 뒤 실행
            RPR.defer(function()
                local ok, msg = RunPending(pending)
                if not ok and msg then
                    RPR.ShowConsoleMsg("[JKK Search] " .. tostring(msg) .. "\n")
                end
            end)
        end
    end
end

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Main=meter and meter().wrap(RPR,'JKK_Search',Main) or Main
RPR.defer(Main)
