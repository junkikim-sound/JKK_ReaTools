--========================================================
-- @title JKK_ReaTools_Launcher
-- @author Junki Kim
-- @noindex
--========================================================
-- JKK_ReaTools 상단 바 오른쪽의 "JKK 윈도우 스크립트 실행" 버튼 줄.
--  * 아이콘: Modules/Icons/JKK_ReaTools/<icon>.png (흰색 + 투명 배경 권장, 테마 색으로 틴트)
--    버튼 너비는 아이콘 비율에 맞춘다(정사각형 아이콘이면 정사각형 버튼).
--    파일이 없으면 글자(R, V ...)로 표시. 2초마다 다시 확인하므로 실행 중에 넣어도 바로 나타난다.
--  * 스크립트가 실행 중이면(액션 토글 On) 버튼이 강조된다. 다시 누르면 창이 닫힌다(토글 액션).
--  * 맨 오른쪽 설정 버튼(Launcher_Setting.png, 없으면 톱니 그림):
--    버튼별 보이기/숨기기 체크박스 + 드래그앤드롭으로 순서 변경 팝업.
--  * 설치되지 않은(파일이 없는) 스크립트의 버튼은 자동으로 숨겨진다.
--    표시할 도구가 하나도 설치되지 않았으면 설정 버튼도 숨긴다.
--========================================================

local RPR = reaper
local M = {}

local EXT_SECTION = "JKK_ReaTools"
local EXT_HIDDEN  = "launcher_hidden"
local EXT_ORDER   = "launcher_order"  -- 쉼표로 구분한 id 목록 (비어 있으면 기본 순서)
local EXT_CMD     = "launcher_cmd_"   -- + id : 등록된 액션의 named command (_RS...)

-- 오른쪽 끝 설정 버튼 아이콘 (런처 항목은 아님)
local SETTINGS_ICON = { id = "__settings", icon = "Launcher_Setting" }
local DRAG_PAYLOAD = "JKK_LAUNCHER_ITEM"
local DRAG_HINT = "Drag a row up or down to change the button order.\nThe checkbox shows or hides the button."
local RESET_ORDER_HINT = "Restore the default button order."
local SETTINGS_HINT = "Show, hide or reorder the launcher buttons."

-- 기본 표시 순서. path는 Scripts/JKK_ReaTools/ 기준.
M.ITEMS = {
    { id = "search",       label = "S",  name = "JKK Search",           path = "JKK_Search/JKK_Search.lua",            icon = "Launcher_Search" },
    { id = "renamer",      label = "Rn", name = "JKK Renamer",          path = "JKK_Renamer/JKK_Renamer.lua",           icon = "Launcher_Renamer" },
    { id = "renderer",     label = "R",  name = "JKK Renderer",         path = "JKK_Renderer/JKK_Renderer.lua",          icon = "Launcher_Renderer" },
    { id = "trackmanager", label = "T",  name = "JKK Track Manager",    path = "JKK_TrackManager/JKK_TrackManager.lua",      icon = "Launcher_TrackManager" },
    { id = "variator",     label = "V",  name = "JKK Variator",         path = "JKK_Variator/JKK_Variator.lua",          icon = "Launcher_Variator" },
    { id = "loopmaker",    label = "L",  name = "JKK Loopmaker",        path = "JKK_Loopmaker/JKK_Loopmaker.lua",         icon = "Launcher_Loopmaker" },
    { id = "xypad",        label = "X",  name = "JKK XY Pad",           path = "JKK_XYPad/JKK_XYPad.lua",             icon = "Launcher_XYPad" },
    { id = "colorpalette", label = "C",  name = "JKK Color Palette",    path = "JKK_ColorPalette/JKK_ColorPalette.lua",      icon = "Launcher_ColorPalette" },
    { id = "globalsampler", label = "Cp", name = "JKK Capture",         path = "JKK_Capture/JKK_Capture.lua",        icon = "Launcher_GlobalSampler" },
    { id = "visualizer",   label = "Vz", name = "JKK Visualizer",       path = "JKK_Visualizer/JKK_Visualizer.lua",      icon = "Launcher_Visualizer" },
    { id = "profiler",     label = "Pf", name = "JKK Profiler",         path = "JKK_Profiler/JKK_Profiler.lua",          icon = "Launcher_Profiler" },
    { id = "theme",        label = "Th", name = "JKK Theme",            path = "JKK_Theme/JKK_Theme.lua",             icon = "Launcher_Theme" },
    { id = "mediabrowser", label = "M",  name = "JKK Media Browser",    path = "JKK_MediaBrowser/JKK_MediaBrowser.lua",  icon = "Launcher_MediaBrowser" },
}

local SETTINGS_POPUP = "##JKK_ReaTools_LauncherSettings"
local ICON_RECHECK = 2.0
local FILE_RECHECK = 3.0

local function Now() return RPR.time_precise and RPR.time_precise() or os.clock() end

function M.Create(opts)
    opts = opts or {}
    local Theme = opts.theme or {}
    local root_dir = opts.root_dir or (RPR.GetResourcePath() .. "/Scripts/JKK_ReaTools/")
    local icon_dir = opts.icon_dir or (root_dir .. "JKK_Shared/Modules/Icons/JKK_ReaTools/")
    local L = { ICON_DIR = icon_dir }
    local T = (opts.i18n and opts.i18n.T) or function(text) return text end
    local media_browser_status
    local bridge_path = root_dir .. "JKK_MediaBrowser/ui/shell/resident_bridge.lua"
    if RPR.file_exists(bridge_path) and loadfile then
        local chunk = loadfile(bridge_path)
        if chunk then
            local ok, bridge = pcall(chunk)
            if ok and type(bridge) == "table" then media_browser_status = bridge end
        end
    end

    -- 숨김 목록
    local hidden = {}
    for id in (RPR.GetExtState(EXT_SECTION, EXT_HIDDEN) or ""):gmatch("[^,]+") do hidden[id] = true end
    local function SaveHidden()
        local list = {}
        for _, it in ipairs(M.ITEMS) do if hidden[it.id] then list[#list + 1] = it.id end end
        RPR.SetExtState(EXT_SECTION, EXT_HIDDEN, table.concat(list, ","), true)
    end

    -- 표시 순서 (숨김 목록과 같은 방식으로 ExtState에 저장)
    --  * 저장된 순서가 없으면 M.ITEMS의 기본 순서.
    --  * 저장된 목록에 없는 항목(새로 추가된 버튼)은 기본 순서에서 바로 앞에 오는
    --    항목 뒤에 끼워 넣는다. 알 수 없는 id와 중복은 버린다.
    local item_by_id = {}
    for _, it in ipairs(M.ITEMS) do item_by_id[it.id] = it end
    local order, ordered = {}, {}   -- order: id 목록, ordered: 같은 순서의 항목 테이블
    local function RebuildOrdered()
        local list = {}
        for _, id in ipairs(order) do list[#list + 1] = item_by_id[id] end
        ordered = list   -- 새 테이블로 교체 (그리는 중인 반복문에 영향 없음)
    end
    local function IndexOf(id)
        for i, v in ipairs(order) do if v == id then return i end end
        return nil
    end
    local function LoadOrder()
        local list, seen = {}, {}
        for id in (RPR.GetExtState(EXT_SECTION, EXT_ORDER) or ""):gmatch("[^,]+") do
            if item_by_id[id] and not seen[id] then
                list[#list + 1] = id
                seen[id] = true
            end
        end
        local prev_pos = 0
        for _, it in ipairs(M.ITEMS) do
            if seen[it.id] then
                for p, id in ipairs(list) do
                    if id == it.id then prev_pos = p break end
                end
            else
                prev_pos = prev_pos + 1
                table.insert(list, prev_pos, it.id)
                seen[it.id] = true
            end
        end
        order = list
        RebuildOrdered()
    end
    local function SaveOrder()
        RPR.SetExtState(EXT_SECTION, EXT_ORDER, table.concat(order, ","), true)
    end
    local function ResetOrder()
        RPR.SetExtState(EXT_SECTION, EXT_ORDER, "", true)
        LoadOrder()
    end
    -- src를 target 자리로 옮긴다: 아래로 끌면 target 뒤, 위로 끌면 target 앞.
    local function MoveItem(src_id, target_id)
        local si, ti = IndexOf(src_id), IndexOf(target_id)
        if not si or not ti or si == ti then return end
        local list = {}
        for i, v in ipairs(order) do list[i] = v end
        local moved = table.remove(list, si)
        table.insert(list, ti, moved)
        order = list
        RebuildOrdered()
        SaveOrder()
    end
    LoadOrder()

    -- 설치 여부 (파일 존재) 캐시
    local exists, exists_checked, has_installed = {}, -math.huge, false
    local function RefreshExists()
        local now = Now()
        if now - exists_checked < FILE_RECHECK then return end
        exists_checked = now
        has_installed = false
        for _, it in ipairs(M.ITEMS) do
            local installed = RPR.file_exists(root_dir .. it.path)
            exists[it.id] = installed
            has_installed = has_installed or installed
        end
    end

    local function Visible()
        local list = {}
        for _, it in ipairs(ordered) do
            if exists[it.id] and not hidden[it.id] then list[#list + 1] = it end
        end
        return list
    end

    -- 액션 ID 찾기
    --  1) reaper-kb.ini에 이미 등록된 스크립트(SCR 줄)의 경로를 비교해 ID를 얻는다.
    --     → 단축키/툴바/액션 리스트 등 어떤 방법으로 켜도 REAPER의 토글 상태를
    --       매 프레임 읽으므로 버튼 색이 바로 바뀐다 (각 스크립트를 고칠 필요 없음).
    --  2) 등록되어 있지 않으면 처음 누를 때 등록(AddRemoveReaScript)하고 기억한다.
    local cmd_cache = {}
    local KB_RESCAN = 10.0      -- 아직 ID를 모르는 버튼이 있을 때만 다시 읽는 간격(초)
    local kb_checked = -math.huge

    local function NormPath(p)
        return tostring(p or ""):gsub("\\", "/"):gsub("/+", "/"):lower()
    end

    local function ScanKeymap()
        kb_checked = Now()
        local want, any = {}, false
        for _, it in ipairs(M.ITEMS) do
            if (cmd_cache[it.id] or 0) == 0 then
                want[NormPath("JKK_ReaTools/" .. it.path)] = it
                any = true
            end
        end
        if not any then return end
        local f = io.open(RPR.GetResourcePath() .. "/reaper-kb.ini", "r")
        if not f then return end
        for line in f:lines() do
            if line:sub(1, 4) == "SCR " then
                -- SCR <flags> <section> <RSid> "<description>" <path or "path with spaces">
                local section, id, rest = line:match('^SCR%s+%d+%s+(%d+)%s+(%S+)%s+"[^"]*"%s+(.-)%s*$')
                if section == "0" and id then
                    local path = NormPath((rest:gsub('^"(.*)"$', "%1")))
                    for suffix, it in pairs(want) do
                        if path == suffix or path:sub(-(#suffix + 1)) == "/" .. suffix then
                            local c = RPR.NamedCommandLookup("_" .. id)
                            if c and c ~= 0 then
                                cmd_cache[it.id] = c
                                want[suffix] = nil
                            end
                        end
                    end
                end
            end
        end
        f:close()
    end

    local function KnownCommand(it)
        local c = cmd_cache[it.id]
        if c and c ~= 0 then return c end
        if c == nil then
            local named = RPR.GetExtState(EXT_SECTION, EXT_CMD .. it.path)
            c = (named ~= "" and RPR.NamedCommandLookup(named)) or 0
            cmd_cache[it.id] = c
        end
        return c
    end

    -- 시작할 때 한 번 읽고, 모르는 ID가 남아 있으면 가끔 다시 읽는다
    -- (REAPER를 끄지 않고 새로 등록한 스크립트도 따라잡는다).
    ScanKeymap()
    local function MaybeRescan(list)
        if Now() - kb_checked < KB_RESCAN then return end
        for _, it in ipairs(list) do
            if KnownCommand(it) == 0 then ScanKeymap() return end
        end
        kb_checked = Now()
    end
    local function EnsureCommand(it)
        if not RPR.file_exists(root_dir .. it.path) then return 0 end
        local c = KnownCommand(it)
        if c ~= 0 then return c end
        if not RPR.AddRemoveReaScript then return 0 end
        c = RPR.AddRemoveReaScript(true, 0, root_dir .. it.path, true) or 0
        cmd_cache[it.id] = c
        if c ~= 0 and RPR.ReverseNamedCommandLookup then
            local named = RPR.ReverseNamedCommandLookup(c)
            if named and named ~= "" then
                RPR.SetExtState(EXT_SECTION, EXT_CMD .. it.path, "_" .. named:gsub("^_", ""), true)
            end
        end
        return c
    end
    local function IsRunning(it)
        if it.id == "mediabrowser" then
            return media_browser_status and media_browser_status.is_visible
                and media_browser_status.is_visible(RPR) or false
        end
        local c = KnownCommand(it)
        if c == 0 then return false end
        local state = RPR.GetToggleCommandStateEx and RPR.GetToggleCommandStateEx(0, c)
            or RPR.GetToggleCommandState(c)
        return state == 1
    end
    local function Launch(it)
        local c = EnsureCommand(it)
        if c ~= 0 then
            RPR.Main_OnCommand(c, 0)
        else
            RPR.ShowMessageBox("Could not run " .. it.name .. ":\n" .. root_dir .. it.path,
                "JKK_ReaTools", 0)
        end
    end

    -- A confirmed empty slot on Windows can be handled before REAPER opens
    -- Add FX. Keep the dialog-based path for clicks that bypass the hook.
    if RPR.GetThingFromPoint and RPR.JS_Window_ListAllChild and RPR.JS_WindowMessage_Intercept and
        RPR.JS_Window_GetFocus and RPR.JS_Window_ClientToScreen then
        local down_msg, up_msg = "WM_LBUTTONDOWN", "WM_LBUTTONUP"
        local direct = RPR.GetOS and RPR.GetOS():match("^Win") and
            RPR.JS_Window_FromPoint and RPR.JS_Window_ScreenToClient and RPR.JS_WindowMessage_PassThrough
        local search = M.ITEMS[1]
        local windows, checked = {}, -math.huge
        local hover, request, last_dialog, was_left_down
        local add_fx = "Add FX to "
        local localized_add_fx = RPR.JS_Localize and RPR.JS_Localize(add_fx, "fxadd") or add_fx

        local function Release(hwnd, w)
            if w.has_down then RPR.JS_WindowMessage_Release(hwnd, down_msg) end
            if w.has_up then RPR.JS_WindowMessage_Release(hwnd, up_msg) end
        end
        local function StopTCPFX()
            for hwnd, w in pairs(windows) do
                Release(hwnd, w)
                windows[hwnd] = nil
            end
            checked, hover, request, last_dialog, was_left_down = -math.huge, nil, nil, nil, false
        end
        RPR.atexit(StopTCPFX)

        local function ReadTCPWindows()
            local _, addresses = RPR.JS_Window_ListAllChild(RPR.GetMainHwnd())
            local current = {}
            for address in (addresses or ""):gmatch("[^,]+") do
                local hwnd = RPR.JS_Window_HandleFromAddress(tonumber(address))
                if hwnd and RPR.JS_Window_GetClassName(hwnd) == "REAPERTCPDisplay" then
                    if windows[hwnd] then
                        current[hwnd] = windows[hwnd]
                    else
                        local has_down = RPR.JS_WindowMessage_Intercept(hwnd, down_msg, true) == 1
                        local has_up = direct and RPR.JS_WindowMessage_Intercept(hwnd, up_msg, true) == 1
                        if has_down or has_up then
                        current[hwnd] = {
                            down_time = 0, up_time = 0,
                            has_down = has_down, has_up = has_up,
                            blocked = false,
                        }
                        end
                    end
                end
            end
            for hwnd, w in pairs(windows) do
                if not current[hwnd] then Release(hwnd, w) end
            end
            windows = current
        end

        local function BlankInsert(x, y, project)
            local track, info = RPR.GetThingFromPoint(x, y)
            if not track or not info then return end
            -- Occupied FX slots carry an extra fx: suffix. A plain fxparm
            -- index at or beyond the FX count is the empty insertion slot.
            local slot = tonumber(info:match("^tcp%.fxparm (%d+)$"))
            if slot and slot >= RPR.TrackFX_GetCount(track) then
                return track, true
            end
            if track and info and (info == "tcp.fxlist" or info:match("^tcp%.fxlist %d+$")) then
                return track, false
            end
        end

        -- The dialog can cover the click before the next defer cycle.
        -- For that case, REAPER's dialog title includes the destination track.
        local function DialogTrack(dialog)
            local title = RPR.JS_Window_GetTitle(dialog)
            local suffix = title:sub((title:sub(1, #add_fx) == add_fx and #add_fx or #localized_add_fx) + 1)
            local track_label = RPR.JS_Localize and RPR.JS_Localize("Track", "common") or "Track"
            for _, prefix in ipairs({ "Track ", track_label .. " " }) do
                if suffix:sub(1, #prefix) == prefix then
                    local num = tonumber(suffix:sub(#prefix + 1):match("^%d+"))
                    if num and num > 0 then return RPR.GetTrack(0, num - 1) end
                end
            end
            local master = RPR.JS_Localize and RPR.JS_Localize("Master Track", "common") or "Master Track"
            if suffix == "Master Track" or suffix == master then return RPR.GetMasterTrack(0) end
        end

        local function FindAddFXParent(hwnd)
            for _ = 1, 8 do
                if not hwnd or hwnd == RPR.GetMainHwnd() then break end
                local title = RPR.JS_Window_GetTitle(hwnd)
                if title and RPR.JS_Window_IsVisible(hwnd) and (title:sub(1, #add_fx) == add_fx or
                    (localized_add_fx ~= "" and title:sub(1, #localized_add_fx) == localized_add_fx)) then
                    return hwnd
                end
                hwnd = RPR.JS_Window_GetParent(hwnd)
            end
        end

        local function AddFXDialog()
            return FindAddFXParent(RPR.JS_Window_GetFocus()) or
                FindAddFXParent(RPR.JS_Window_GetForeground())
        end

        local function SearchCommand(track, project)
            if not RPR.ImGui_CreateContext or not track or
                not RPR.ValidatePtr2(project, track, "MediaTrack*") then return 0 end
            return EnsureCommand(search)
        end

        local function OpenSearch(track, project, cmd)
            RPR.SetExtState("JKK_Search", "tcp_target",
                tostring(project) .. "|" .. RPR.GetTrackGUID(track), false)
            local heartbeat = tonumber(RPR.GetExtState("JKK_Search", "heartbeat"))
            if not heartbeat or Now() - heartbeat > 3 then RPR.Main_OnCommand(cmd, 0) end
        end

        local function BlockClick(hwnd, w, block)
            if not w.has_up or w.blocked == block then return end
            local down_ok = not w.has_down or RPR.JS_WindowMessage_PassThrough(hwnd, down_msg, not block) == 1
            local up_ok = RPR.JS_WindowMessage_PassThrough(hwnd, up_msg, not block) == 1
            if down_ok and up_ok then
                w.blocked = block
            else
                Release(hwnd, w)
                windows[hwnd] = nil
            end
        end

        local function ReadClick(hwnd, w, message, stamp_key)
            local seen, pass, stamp, keys, high, x, y = RPR.JS_WindowMessage_Peek(hwnd, message)
            if not seen or stamp <= w[stamp_key] then return end
            w[stamp_key] = stamp
            local sx, sy = RPR.JS_Window_ClientToScreen(hwnd, x, y)
            return {pass = pass, keys = keys, high = high, x = x, y = y, sx = sx, sy = sy}
        end

        local function SendClick(hwnd, msg, e)
            RPR.JS_WindowMessage_Send(hwnd, msg, e.keys, e.high, e.x, e.y)
        end

        local function Near(click, x, y)
            return math.abs(click.sx - x) <= 4 and math.abs(click.sy - y) <= 4
        end

        function L.PollTCPFX()
            if RPR.GetExtState("JKK_Search", "replace_tcp_fx_browser") ~= "1" then
                if checked ~= -math.huge then StopTCPFX() end
                return
            end
            local now = Now()
            if now - checked > 1 then
                checked = now
                ReadTCPWindows()
            end
            local x, y = RPR.GetMousePosition()
            local project = RPR.EnumProjects(-1)
            local buttons = RPR.JS_Mouse_GetState(63)
            local plain = (buttons & 62) == 0
            local left_down = (buttons & 1) ~= 0
            local track, can_block = BlankInsert(x, y, project)
            local under_mouse = can_block and direct and RPR.JS_Window_FromPoint(x, y)
            for hwnd, w in pairs(windows) do
                local down = w.has_down and ReadClick(hwnd, w, down_msg, "down_time")
                local up = w.has_up and ReadClick(hwnd, w, up_msg, "up_time")
                local replayed = false
                if not w.has_down and w.has_up and w.blocked and left_down and not was_left_down
                    and hwnd == under_mouse and plain and track then
                    local cmd = SearchCommand(track, project)
                    if cmd ~= 0 then
                        w.suppress_up = true
                        was_left_down = true
                        OpenSearch(track, project, cmd)
                        return
                    end
                end
                if w.suppress_up then
                    if up or not left_down then
                        w.suppress_up = nil
                        BlockClick(hwnd, w, false)
                    end
                else
                if down then
                    request = nil
                    local target, confirmed = BlankInsert(down.sx, down.sy, project)
                    if not down.pass then
                        local cmd = confirmed and down.keys == 1 and plain and target
                            and SearchCommand(target, project) or 0
                        if cmd ~= 0 then
                            w.suppress_up = true
                            was_left_down = true
                            OpenSearch(target, project, cmd)
                            return
                        end
                        down.track, down.project = confirmed and down.keys == 1 and plain and target, project
                        w.held = down
                    elseif down.keys == 1 and plain then
                        if not target and hover and hover.project == project and hover.hwnd == hwnd and
                            Near(down, hover.x, hover.y) then target = hover.track end
                        if target then
                            request = {track = target, project = project, expires = now + 2}
                            local cmd = SearchCommand(target, project)
                            if cmd ~= 0 then OpenSearch(target, project, cmd) end
                        end
                    end
                end
                if w.held then
                    local press = w.held
                    local release_track = up and BlankInsert(up.sx, up.sy, project)
                    local accepted = press.track and project == press.project and plain and
                        up and up.keys == 0 and release_track == press.track and Near(press, up.sx, up.sy)
                    local cmd = accepted and SearchCommand(press.track, project) or 0
                    if cmd ~= 0 then
                        w.held = nil
                        request = nil
                        BlockClick(hwnd, w, false)
                        OpenSearch(press.track, project, cmd)
                        return
                    end
                    if up or not press.track or not plain or not left_down or
                        press.project ~= project or not Near(press, x, y) then
                        w.held = nil
                        BlockClick(hwnd, w, false)
                        if press.project == project then
                            SendClick(hwnd, down_msg, press)
                            if up and not up.pass then
                                SendClick(hwnd, up_msg, up)
                            elseif not up and not left_down then
                                local cx, cy = RPR.JS_Window_ScreenToClient(hwnd, x, y)
                                SendClick(hwnd, up_msg, {keys = 0, high = 0, x = cx, y = cy})
                            end
                        end
                        replayed = true
                    end
                elseif up and not up.pass then
                    SendClick(hwnd, up_msg, up)
                end
                if not w.held and not replayed then
                    local arm = hwnd == under_mouse and plain and not left_down and
                        SearchCommand(track, project) ~= 0
                    BlockClick(hwnd, w, arm)
                end
                end
            end

            -- If another script owns the click message, mouse state can still
            -- launch Search during the press. The dialog path below closes the
            -- native browser if REAPER opens it on release.
            if left_down and not was_left_down and not request and plain then
                local target = can_block and track or nil
                if not target and hover and hover.project == project and hover.hwnd
                    and math.abs(x - hover.x) <= 4 and math.abs(y - hover.y) <= 4 then
                    target = hover.track
                end
                if target then
                    local cmd = SearchCommand(target, project)
                    if cmd ~= 0 then
                        request = {track = target, project = project, expires = now + 2}
                        OpenSearch(target, project, cmd)
                    end
                end
            end

            local dialog = AddFXDialog()
            local handled_dialog = false
            if request then
                if project ~= request.project or (not dialog and now > request.expires) then
                    request = nil
                elseif dialog and not left_down then
                    local target = request
                    request = nil
                    local dialog_track = DialogTrack(dialog)
                    -- Some REAPER themes/locales omit the numeric track label
                    -- from the Add FX title. The recent click still identifies
                    -- the target, provided the dialog appeared promptly.
                    local same_target = dialog_track == target.track or
                        (not dialog_track and now <= target.expires)
                    local cmd = same_target and SearchCommand(target.track, project) or 0
                    if cmd ~= 0 then
                        RPR.JS_WindowMessage_Send(dialog, "WM_CLOSE", 0, 0, 0, 0)
                        OpenSearch(target.track, project, cmd)
                        handled_dialog = true
                    end
                end
            end

            -- A different script may already own WM_LBUTTONDOWN, in which
            -- case our interception cannot be installed. Catch a newly opened
            -- Add FX dialog using the empty slot hovered just before it opened.
            if dialog and dialog ~= last_dialog and not handled_dialog and not request and hover
                and hover.project == project and hover.hwnd
                and RPR.JS_Window_GetClassName(hover.hwnd) == "REAPERTCPDisplay"
                and DialogTrack(dialog) == hover.track then
                local cmd = SearchCommand(hover.track, project)
                if cmd ~= 0 then
                    RPR.JS_WindowMessage_Send(dialog, "WM_CLOSE", 0, 0, 0, 0)
                    OpenSearch(hover.track, project, cmd)
                end
            end
            last_dialog = dialog

            hover = track and { x = x, y = y, track = track, project = project,
                hwnd = RPR.JS_Window_FromPoint and RPR.JS_Window_FromPoint(x, y) } or nil
            was_left_down = left_down
        end
    end

    -- PNG 아이콘 (없으면 nil → 글자 표시). 두 번째 반환값은 가로/세로 비율.
    local icon_cache = {}
    local function GetIcon(ctx, it)
        if not RPR.ImGui_CreateImage then return nil end
        local c = icon_cache[it.id]
        if c and c.img then
            if not RPR.ImGui_ValidatePtr or RPR.ImGui_ValidatePtr(c.img, "ImGui_Image*") then
                return c.img, c.aspect
            end
            c = nil
        end
        local now = Now()
        if c and c.missing and (now - c.checked) < ICON_RECHECK then return nil end
        local path = icon_dir .. it.icon .. ".png"
        if not RPR.file_exists(path) then
            icon_cache[it.id] = { missing = true, checked = now }
            return nil
        end
        local ok, img = pcall(RPR.ImGui_CreateImage, path)
        if not ok or not img then
            icon_cache[it.id] = { missing = true, checked = now }
            return nil
        end
        pcall(RPR.ImGui_Attach, ctx, img)
        local aspect = 1
        if RPR.ImGui_Image_GetSize then
            local ok_size, iw, ih = pcall(RPR.ImGui_Image_GetSize, img)
            if ok_size and type(iw) == "number" and type(ih) == "number" and iw > 0 and ih > 0 then
                aspect = math.max(0.25, math.min(4, iw / ih))
            end
        end
        icon_cache[it.id] = { img = img, aspect = aspect }
        return img, aspect
    end

    -- 아이콘 여백과 버튼 너비: 아이콘 높이는 버튼 높이 - 위아래 여백,
    -- 너비는 아이콘 비율을 따른다. 아이콘이 없으면 정사각형.
    local function IconPad(h) return math.floor(h * 0.18) end
    local function ButtonWidth(ctx, it, h)
        local img, aspect = GetIcon(ctx, it)
        if not img then return h end
        local pad = IconPad(h)
        return math.max(1, math.floor((h - 2 * pad) * (aspect or 1) + 2 * pad + 0.5))
    end
    local function DrawIcon(dl, img, x, y, w, h, col)
        local pad = IconPad(h)
        return pcall(RPR.ImGui_DrawList_AddImage, dl, img, x + pad, y + pad, x + w - pad, y + h - pad,
            0, 0, 1, 1, col)
    end

    local function Color(role, fallback)
        if Theme.GetColor then
            local ok, c = pcall(Theme.GetColor, role)
            if ok and type(c) == "number" then return c end
        end
        return fallback
    end

    local function DarkenColor(col, amount)
        local r = math.max(0, ((col >> 24) & 0xFF) - amount)
        local g = math.max(0, ((col >> 16) & 0xFF) - amount)
        local b = math.max(0, ((col >> 8) & 0xFF) - amount)
        return (r << 24) | (g << 16) | (b << 8) | (col & 0xFF)
    end

    local function DrawGear(dl, x, y, s, col)
        local cx, cy = x + s / 2, y + s / 2
        local r1, r2 = s * 0.17, s * 0.30
        for k = 0, 7 do
            local a = k * math.pi / 4
            RPR.ImGui_DrawList_AddLine(dl, cx + math.cos(a) * r1, cy + math.sin(a) * r1,
                cx + math.cos(a) * r2, cy + math.sin(a) * r2, col, math.max(1.5, s * 0.11))
        end
        RPR.ImGui_DrawList_AddCircle(dl, cx, cy, s * 0.20, col, 20, math.max(1.2, s * 0.09))
    end

    local function Gap(h) return math.max(2, math.floor(h * 0.15)) end

    -- 다른 상단 바 버튼(Home / Memo 등)용 아이콘 버튼.
    --  id: "##..." 형태의 버튼 ID, icon: Icons/JKK_ReaTools/ 안의 파일 이름(.png 제외),
    --  label: 이미지를 못 그렸을 때 버튼 위에 쓸 글자.
    --  아이콘 파일이 있으면 아이콘 크기 버튼을 그리고 true, clicked, hovered를 돌려준다.
    --  없으면 아무것도 그리지 않고 false → 호출 측이 기존 글자 버튼을 그린다.
    --  아이콘 색은 현재 버튼 글자색(Col_Text)을 따른다 (Theme.PushButton 색 포함).
    local extra_icons = {}
    function L.IconButton(ctx, id, icon, h, label, active, icon_offset_y)
        local it = extra_icons[icon]
        if not it then
            it = { id = "__icon_" .. icon, icon = icon }
            extra_icons[icon] = it
        end
        local img = GetIcon(ctx, it)
        if not img then return false end
        local w = ButtonWidth(ctx, it, h)
        local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
        local clicked = RPR.ImGui_InvisibleButton(ctx, id, w, h)
        local hovered = RPR.ImGui_IsItemHovered(ctx)
        local dl = RPR.ImGui_GetWindowDrawList(ctx)
        if active or hovered then
            local is_highlight = active == "highlight" or active == "highlight_running"
            local active_bg = is_highlight and Color("btn_highlight", 0xFFEA70FF)
                or Color("accent_main", 0x24866FFF)
            if active == "highlight_running" then active_bg = DarkenColor(active_bg, 30) end
            local bg = active and active_bg
                or (RPR.ImGui_GetColor and RPR.ImGui_Col_FrameBgHovered
                    and RPR.ImGui_GetColor(ctx, RPR.ImGui_Col_FrameBgHovered()) or 0xFFFFFF20)
            local bg_y = y
            if id == "##JKK_HomeButton" or id == "##JKK_MemoToggle" then
                bg_y = bg_y + (icon_offset_y or 0)
            end
            RPR.ImGui_DrawList_AddRectFilled(dl, x, bg_y, x + w, bg_y + h, bg, math.max(2, h * 0.15))
        end
        local col = (active == "highlight" or active == "highlight_running") and 0x000000FF
            or ((RPR.ImGui_GetColor and RPR.ImGui_Col_Text)
                and RPR.ImGui_GetColor(ctx, RPR.ImGui_Col_Text()) or Color("text_main", 0xEDEDEDFF))
        if not DrawIcon(dl, img, x, y + (icon_offset_y or 0), w, h, col) then
            -- 이미지를 못 그렸으면 버튼 위에 이름이라도 표시
            local name = label or ""
            local tw, th = RPR.ImGui_CalcTextSize(ctx, name)
            RPR.ImGui_DrawList_AddText(RPR.ImGui_GetWindowDrawList(ctx), x + (w - tw) / 2, y + (h - th) / 2, col, name)
        end
        return true, clicked, hovered
    end

    -- 오른쪽 정렬을 위한 전체 너비 (런처 버튼들 + 간격 + 설정 버튼)
    function L.Width(ctx, h)
        RefreshExists()
        if not has_installed then return 0 end
        local gap = Gap(h)
        local w = ButtonWidth(ctx, SETTINGS_ICON, h)
        for _, it in ipairs(Visible()) do w = w + ButtonWidth(ctx, it, h) + gap end
        return w
    end

    -- 버튼 하나: 아이콘이 있으면 아이콘 크기의 이미지 버튼, 없으면 정사각형 글자 버튼
    local function LauncherButton(ctx, it, h, icon_offset_y)
        local running = IsRunning(it)
        local w = ButtonWidth(ctx, it, h)
        local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
        local clicked = RPR.ImGui_InvisibleButton(ctx, "##JKK_Launcher_" .. it.id, w, h)
        local hovered = RPR.ImGui_IsItemHovered(ctx)
        local dl = RPR.ImGui_GetWindowDrawList(ctx)
        if running or hovered then
            local bg = running and Color("accent_main", 0x24866FFF)
                or (RPR.ImGui_GetColor and RPR.ImGui_Col_FrameBgHovered
                    and RPR.ImGui_GetColor(ctx, RPR.ImGui_Col_FrameBgHovered()) or 0xFFFFFF20)
            RPR.ImGui_DrawList_AddRectFilled(dl, x, y, x + w, y + h, bg, math.max(2, h * 0.15))
        end
        local text_col = Color("text_main", 0xEDEDEDFF)
        local img = GetIcon(ctx, it)
        local drawn = false
        if img then
            local offset = it.id == "search" and 0 or (icon_offset_y or 0)
            drawn = DrawIcon(dl, img, x, y + offset, w, h, text_col)
        end
        if not drawn and it.id == "globalsampler" then
            for i, amplitude in ipairs({ 0.16, 0.36, 0.54, 0.30, 0.19 }) do
                local px = x + h * (0.17 + i * 0.11)
                local py = y + h * 0.5
                local half = h * amplitude / 2
                RPR.ImGui_DrawList_AddLine(dl, px, py - half, px, py + half, text_col, math.max(1, h * 0.065))
            end
            drawn = true
        end
        if not drawn then
            local tw, th = RPR.ImGui_CalcTextSize(ctx, it.label)
            RPR.ImGui_DrawList_AddText(dl, x + (h - tw) / 2, y + (h - th) / 2, text_col, it.label)
        end
        if hovered then
            RPR.ImGui_SetTooltip(ctx, it.name .. (running and "  (running: click to close)" or ""))
        end
        if clicked then Launch(it) end
    end

    local function DrawSettingsPopup(ctx)
        -- Always fit the content and never show a scrollbar: moving the window
        -- near a screen edge must not make a scrollbar flicker in and out.
        local popup_flags = RPR.ImGui_WindowFlags_AlwaysAutoResize()
            | RPR.ImGui_WindowFlags_NoScrollbar()
            | RPR.ImGui_WindowFlags_NoScrollWithMouse()
        if not RPR.ImGui_BeginPopup(ctx, SETTINGS_POPUP, popup_flags) then return end
        RPR.ImGui_TextDisabled(ctx, "Launcher Buttons")
        RPR.ImGui_SameLine(ctx)
        RPR.ImGui_TextDisabled(ctx, "(?)")
        if RPR.ImGui_IsItemHovered(ctx) then RPR.ImGui_SetTooltip(ctx, T(DRAG_HINT)) end
        RefreshExists()

        -- One row per installed button, top to bottom = left to right on the bar:
        --   [grip] [icon] [x] Name  (label)
        -- The whole row is a drag source and a drop target (an overlapping
        -- Selectable underneath); the checkbox on top still toggles on click.
        local frame_h = RPR.ImGui_GetFrameHeight(ctx)
        local inner_x = select(1, RPR.ImGui_GetStyleVar(ctx, RPR.ImGui_StyleVar_ItemInnerSpacing()))
        local grip_w = math.floor(frame_h * 0.6)
        local icon_w = frame_h
        local text_w = 0
        for _, it in ipairs(ordered) do
            if exists[it.id] then
                text_w = math.max(text_w, (RPR.ImGui_CalcTextSize(ctx, it.name)))
            end
        end
        local row_w = grip_w + inner_x + icon_w + inner_x + frame_h + inner_x + text_w
        local sel_flags = 0
        if RPR.ImGui_SelectableFlags_AllowOverlap then
            sel_flags = RPR.ImGui_SelectableFlags_AllowOverlap()
        elseif RPR.ImGui_SelectableFlags_AllowItemOverlap then
            sel_flags = RPR.ImGui_SelectableFlags_AllowItemOverlap()
        end
        -- A plain click on a row (outside the checkbox) must not close the popup.
        if RPR.ImGui_SelectableFlags_NoAutoClosePopups then
            sel_flags = sel_flags | RPR.ImGui_SelectableFlags_NoAutoClosePopups()
        elseif RPR.ImGui_SelectableFlags_DontClosePopups then
            sel_flags = sel_flags | RPR.ImGui_SelectableFlags_DontClosePopups()
        end
        local no_rect = RPR.ImGui_DragDropFlags_AcceptNoDrawDefaultRect
            and RPR.ImGui_DragDropFlags_AcceptNoDrawDefaultRect() or 0
        local dl = RPR.ImGui_GetWindowDrawList(ctx)
        local text_col = Color("text_main", 0xEDEDEDFF)
        local dim_col = (text_col & 0xFFFFFF00) | 0x70  -- text color at ~45% alpha
        local line_col = Color("slider", 0x068FC3FF)    -- accent_main
        local can_drag = RPR.ImGui_BeginDragDropSource and RPR.ImGui_SetDragDropPayload
            and RPR.ImGui_BeginDragDropTarget and RPR.ImGui_AcceptDragDropPayload

        local function DragSource(it)
            if can_drag and RPR.ImGui_BeginDragDropSource(ctx) then
                RPR.ImGui_SetDragDropPayload(ctx, DRAG_PAYLOAD, it.id)
                RPR.ImGui_Text(ctx, it.name)
                RPR.ImGui_EndDragDropSource(ctx)
            end
        end

        local rows = ordered   -- MoveItem replaces `ordered`; keep iterating this frame's list
        for _, it in ipairs(rows) do
            if exists[it.id] then
                local sx, sy = RPR.ImGui_GetCursorScreenPos(ctx)
                RPR.ImGui_Selectable(ctx, "##LauncherRow_" .. it.id, false, sel_flags, row_w, frame_h)
                DragSource(it)
                if can_drag and RPR.ImGui_BeginDragDropTarget(ctx) then
                    -- Insertion line: above the row when moving up, below when moving down.
                    local src_id
                    if RPR.ImGui_GetDragDropPayload then
                        local ok_p, has, ptype, pdata = pcall(RPR.ImGui_GetDragDropPayload, ctx)
                        if ok_p and has and ptype == DRAG_PAYLOAD then src_id = pdata end
                    end
                    local si, ti = src_id and IndexOf(src_id), IndexOf(it.id)
                    if si and ti and si ~= ti then
                        local ly = (si > ti) and sy or (sy + frame_h)
                        RPR.ImGui_DrawList_AddLine(dl, sx, ly, sx + row_w, ly, line_col, 2)
                    end
                    local accepted, payload = RPR.ImGui_AcceptDragDropPayload(ctx, DRAG_PAYLOAD, no_rect)
                    if accepted and payload then MoveItem(payload, it.id) end
                    RPR.ImGui_EndDragDropTarget(ctx)
                end

                -- grip (three short lines)
                local gx, gy = sx + grip_w * 0.2, sy + frame_h * 0.5
                for k = -1, 1 do
                    local ly = gy + k * frame_h * 0.18
                    RPR.ImGui_DrawList_AddLine(dl, gx, ly, gx + grip_w * 0.6, ly, dim_col, 1)
                end
                -- icon preview (nothing when the button has no icon file)
                local img = GetIcon(ctx, it)
                local ix = sx + grip_w + inner_x
                if img then
                    local pad = math.floor(icon_w * 0.12)
                    pcall(RPR.ImGui_DrawList_AddImage, dl, img, ix + pad, sy + pad, ix + icon_w - pad,
                        sy + frame_h - pad, 0, 0, 1, 1, hidden[it.id] and dim_col or text_col)
                end

                RPR.ImGui_SetCursorScreenPos(ctx, ix + icon_w + inner_x, sy)
                local changed, on = RPR.ImGui_Checkbox(ctx,
                    string.format("%s##LauncherVis_%s", it.name, it.id), not hidden[it.id])
                DragSource(it)
                if changed then
                    hidden[it.id] = (not on) or nil
                    SaveHidden()
                end
            end
        end

        -- Show All / Hide All / Default Order: centered in the popup
        RPR.ImGui_Spacing(ctx)
        local pad_x = select(1, RPR.ImGui_GetStyleVar(ctx, RPR.ImGui_StyleVar_FramePadding()))
        local function BW(label) return (RPR.ImGui_CalcTextSize(ctx, label)) + 2 * pad_x end
        local bw = math.max(BW("Show All"), BW("Hide All"))
        local ow = BW("Default Order")
        local spacing = select(1, RPR.ImGui_GetStyleVar(ctx, RPR.ImGui_StyleVar_ItemSpacing()))
        local avail = select(1, RPR.ImGui_GetContentRegionAvail(ctx))
        RPR.ImGui_SetCursorPosX(ctx, RPR.ImGui_GetCursorPosX(ctx)
            + math.max(0, (avail - (bw * 2 + ow + spacing * 2)) * 0.5))
        if RPR.ImGui_Button(ctx, "Show All##LauncherShowAll", bw, 0) then
            for _, it in ipairs(ordered) do
                if exists[it.id] then hidden[it.id] = nil end
            end
            SaveHidden()
        end
        RPR.ImGui_SameLine(ctx, 0, spacing)
        if RPR.ImGui_Button(ctx, "Hide All##LauncherHideAll", bw, 0) then
            for _, it in ipairs(ordered) do
                if exists[it.id] then hidden[it.id] = true end
            end
            SaveHidden()
        end
        RPR.ImGui_SameLine(ctx, 0, spacing)
        if RPR.ImGui_Button(ctx, "Default Order##LauncherDefaultOrder", ow, 0) then
            ResetOrder()
        end
        if RPR.ImGui_IsItemHovered(ctx) then RPR.ImGui_SetTooltip(ctx, T(RESET_ORDER_HINT)) end
        RPR.ImGui_EndPopup(ctx)
    end

    -- 현재 커서 위치부터 버튼들을 그린다 (호출 측이 오른쪽 정렬 위치를 잡는다)
    function L.Draw(ctx, h, icon_offset_y)
        RefreshExists()
        if not has_installed then return end
        local gap = Gap(h)
        local list = Visible()
        MaybeRescan(list)
        RPR.ImGui_PushStyleVar(ctx, RPR.ImGui_StyleVar_FramePadding(), 0, 0)
        for i, it in ipairs(list) do
            if i > 1 then RPR.ImGui_SameLine(ctx, 0, gap) end
            LauncherButton(ctx, it, h, icon_offset_y)
        end
        -- 맨 오른쪽: 버튼 보이기/숨기기/순서 설정 (Launcher_Setting.png, 없으면 톱니 그림)
        if #list > 0 then RPR.ImGui_SameLine(ctx, 0, gap) end
        local x, y = RPR.ImGui_GetCursorScreenPos(ctx)
        local sw = ButtonWidth(ctx, SETTINGS_ICON, h)
        if RPR.ImGui_InvisibleButton(ctx, "##JKK_LauncherSettings", sw, h) then
            RPR.ImGui_OpenPopup(ctx, SETTINGS_POPUP)
        end
        local hovered = RPR.ImGui_IsItemHovered(ctx)
        local dl = RPR.ImGui_GetWindowDrawList(ctx)
        if hovered then
            local bg = (RPR.ImGui_GetColor and RPR.ImGui_Col_FrameBgHovered)
                and RPR.ImGui_GetColor(ctx, RPR.ImGui_Col_FrameBgHovered()) or 0xFFFFFF20
            RPR.ImGui_DrawList_AddRectFilled(dl, x, y, x + sw, y + h, bg, math.max(2, h * 0.15))
        end
        local text_col = Color("text_main", 0xEDEDEDFF)
        local img = GetIcon(ctx, SETTINGS_ICON)
        if not (img and DrawIcon(dl, img, x, y + (icon_offset_y or 0), sw, h, text_col)) then
            DrawGear(dl, x + h * 0.15, y + h * 0.15, h * 0.7, text_col)
        end
        if hovered then RPR.ImGui_SetTooltip(ctx, T(SETTINGS_HINT)) end
        RPR.ImGui_PopStyleVar(ctx, 1)
        DrawSettingsPopup(ctx)
    end

    return L
end

return M
