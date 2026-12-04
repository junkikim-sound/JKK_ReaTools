-- @description JKK Capture
-- @author Junki Kim
-- @version 1.0.4
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Fix the real OS file drag being much slower than before: it now renders
--   through the Monitor's fast JSFX export path onto a disposable scratch
--   track instead of always falling back to the slow manual writer.
-- @provides
--   [effect] JKK_Capture.jsfx
--   [nomain] Modules/capture_buffer.lua
--   [nomain] Modules/capture_orientation.lua
--   [nomain] Modules/capture_particles.lua
--   [nomain] Modules/capture_style.lua
--   [nomain] Modules/capture_view.lua
-- @about
--   Retrospective stereo capture from REAPER Monitoring FX.
--   Install JKK Shared and ReaImGui alongside this package.

local r = reaper
local dir = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
local shared = dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, shared .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "capture", debug.getinfo(1, "S").source:sub(2))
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
local capture = dofile(dir .. "Modules/capture_buffer.lua")
local View = dofile(dir .. "Modules/capture_view.lua")
local Style = dofile(dir .. "Modules/capture_style.lua")
local Particles = dofile(dir .. "Modules/capture_particles.lua")
local Orientation = dofile(dir .. "Modules/capture_orientation.lua")
local theme = dofile(shared .. "JKK_Theme_Core.lua")
local Chrome = dofile(shared .. "JKK_WindowChrome.lua")
local update_overlay_state = {}
local ctx = r.ImGui_CreateContext("JKK Capture")
local open, request_menu, dock_request = true, false, nil
-- Waveform drawing uses local coordinates inside the common ImGui window.
local canvas = {w = 1, h = 1, origin_x = 0, origin_y = 0, ink = 0xFFFFFFFF}
function canvas.set(red, green, blue, alpha)
    canvas.ink = r.ImGui_ColorConvertDouble4ToU32(red, green, blue, alpha or 1)
end
function canvas.screen_rect(x, y, w, h)
    r.ImGui_DrawList_AddRectFilled(r.ImGui_GetWindowDrawList(ctx),
        canvas.origin_x + x, canvas.origin_y + y, canvas.origin_x + x + w, canvas.origin_y + y + h, canvas.ink)
end
function canvas.point(x,y) return Orientation.point(canvas.vertical,canvas.physical_height,x,y) end
function canvas.rect(x,y,w,h)
    local a,b=canvas.point(x,y)
    local c,d=canvas.point(x+w,y+h)
    canvas.screen_rect(math.min(a,c),math.min(b,d),math.abs(c-a),math.abs(d-b))
end
function canvas.line(x1, y1, x2, y2)
    x1,y1=canvas.point(x1,y1)
    x2,y2=canvas.point(x2,y2)
    r.ImGui_DrawList_AddLine(r.ImGui_GetWindowDrawList(ctx),
        canvas.origin_x + x1, canvas.origin_y + y1, canvas.origin_x + x2, canvas.origin_y + y2, canvas.ink)
end
function canvas.measurestr(value) return r.ImGui_CalcTextSize(ctx, value) end
function canvas.setcursor(cursor)
    local names = {[32513] = "TextInput", [32645] = "ResizeNS", [32648] = "Arrow", [32515] = "Hand", [32649] = "ResizeAll"}
    r.ImGui_SetMouseCursor(ctx, r["ImGui_MouseCursor_" .. (names[cursor] or "Arrow")]())
end
local section = capture.section
local mac = r.GetOS():find("OSX", 1, true) or r.GetOS():find("macOS", 1, true)

local function setting(key, fallback)
    return tonumber(r.GetExtState(section, key)) or fallback
end

local function save(key, value)
    r.SetExtState(section, key, tostring(value), true)
end

local function clamp(value, low, high)
    return math.min(high, math.max(low, value))
end

local palette, revision, background_key, peak_colors = {}, nil, nil, {}
local function update_palette()
    local current = r.GetExtState("JKK_Theme", "revision")
    -- Follow the Visualizer's actual background, including live Editor changes.
    local bg
    if r.gmem_read(1003)>0 then
        bg={r.gmem_read(1000),r.gmem_read(1001),r.gmem_read(1002)}
    elseif r.GetExtState('JKK_Visualizer','FollowJKKTheme')=='1' then
        bg=nil -- Style applies the identical Theme base minus 5/255.
    else
        bg={}
        for i=1,3 do
            bg[i]=tonumber(r.GetExtState('JKK_Visualizer','MEM_'..(999+i))) or 25/255
        end
    end
    local key=bg and table.concat(bg,':') or 'theme'
    if current==revision and key==background_key then return end
    revision,background_key=current,key
    palette=Style.palette(theme,bg)
    for i=0,255 do
        local red,green,blue=Style.peak(palette,i/255)
        peak_colors[i]=r.ImGui_ColorConvertDouble4ToU32(red,green,blue,1)
    end
end

local function color(name, alpha)
    local rgb = palette[name]
    canvas.set(rgb[1], rgb[2], rgb[3], alpha or 1)
end

local function text(value, x, y, max_x, role, alpha)
    if max_x <= x then return end
    color(role or "text", alpha)
    local draw = r.ImGui_GetWindowDrawList(ctx)
    local line_height = r.ImGui_GetTextLineHeight(ctx)
    r.ImGui_DrawList_PushClipRect(draw, canvas.origin_x + x, canvas.origin_y + y,
        canvas.origin_x + max_x, canvas.origin_y + y + line_height, true)
    r.ImGui_DrawList_AddText(draw, canvas.origin_x + x, canvas.origin_y + y, canvas.ink, value)
    r.ImGui_DrawList_PopClipRect(draw)
end
local project = r.EnumProjects(-1)
local fx_ok, fx_error = capture.ensure_fx(project,false)
local state = capture.snapshot()
local last_heartbeat = state and state.heartbeat
local signal_time = -math.huge
local retry_time = r.time_precise() + 2
local message, message_until, export
local selection, drag, view_end, view_seconds
local pan_offset, preview_paused = 0, nil
local gain = clamp(setting("waveform_gain", 1), 0.25, 24)
local cap_before = 0
local dock_target = setting("last_dock_id", -1)
local is_docked, root_dock_id = false, 0
local particles_enabled=r.GetExtState(section,'particles')~='0'
local particles=Particles.new()
local particle_clock,particle_head
local hints = {
    "Drag: Select", "Drag selection: Insert", "Hold left: Audition", "Wheel: Waveform size",
    "Middle click: Reset size", "Middle drag: Pan", "Right-click: Options",
}

local function stop_preview()
    capture.preview()
    if preview_paused ~= nil then capture.pause(preview_paused); preview_paused = nil end
end
local function notify(value)
    message, message_until = value, r.time_precise() + 4
end

local function selected_ranges()
    local ranges={}
    if not selection or not state then return ranges end
    if selection.bounds then
        -- Keep the selected screen slots. When the write cursor passes them,
        -- their contents become the new recording without erasing the mask.
        return View.select(View.build(state,nil,nil,selection.offset),selection.bounds[1],selection.bounds[2])
    end
    for _,range in ipairs(selection.ranges or {{first=selection.first,last=selection.last}}) do
        local first,last=math.max(state.oldest,range.first),math.min(state.head,range.last)
        if last>first then ranges[#ranges+1]={first=first,last=last} end
    end
    return ranges
end

local function in_selection(frame, ranges)
    for _,range in ipairs(ranges) do
        if frame>=range.first and frame<range.last then return true end
    end
    return false
end

local function in_screen_selection(fraction, frame, ranges)
    if selection and selection.bounds then
        local a,b=View.selection_bounds(selection.bounds[1],selection.bounds[2])
        return fraction>=a and fraction<b
    end
    return in_selection(frame,ranges)
end

local function insert_range(ranges, track, pos)
    if export then notify("Saving a capture…") return end
    if #ranges==0 or not state then notify("No captured audio in that range.") return end
    track=track or r.GetSelectedTrack(project,0)
    export,message=capture.begin_export(state,ranges[1].first,ranges[1].last,project,track,
        pos or r.GetCursorPositionEx(project),ranges)
    if export then export.selection=selection else notify(message) end
end
local function dock_toggle()
    if is_docked then
        dock_target = root_dock_id
        save("last_dock_id", dock_target)
        dock_request = 0
    else
        dock_request = dock_target
    end
end

local function menu() request_menu = true end

local function draw_menu()
    if request_menu then r.ImGui_OpenPopup(ctx, "##capture_menu"); request_menu = false end
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_WindowPadding(),12,10)
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing(),8,6)
    local visible=r.ImGui_BeginPopup(ctx,"##capture_menu")
    if not visible then r.ImGui_PopStyleVar(ctx,2);return end
    local function entry(label, action, enabled)
        if r.ImGui_MenuItem(ctx,label,nil,false,enabled~=false) then action() end
    end
    entry(state and state.paused and "Resume capture" or "Pause capture",
        function() capture.pause(not state.paused) end,state~=nil)
    if r.ImGui_MenuItem(ctx,'Cursor particles',nil,particles_enabled) then
        particles_enabled=not particles_enabled
        save('particles',particles_enabled and 1 or 0)
        if not particles_enabled then particles:clear() end
    end
    entry(is_docked and "Undock window" or "Dock window",dock_toggle)
    entry("Add JKK Monitor...",function()
        fx_ok,fx_error=capture.ensure_fx(project,true)
        if not fx_ok then notify(fx_error) end
    end)
    r.ImGui_EndPopup(ctx)
    r.ImGui_PopStyleVar(ctx,2)
end
local function view(x, width)
    -- Screen slots stay stationary; their audio mapping must follow the live
    -- write cursor, including while a selection drag crosses that cursor.
    local v = View.build(state, nil, nil, drag and drag.view and drag.view.offset or pan_offset)
    local first, last, span = v.first, v.last, v.span
    return first, last, span, function(px)
        return math.floor(clamp(View.frame(v, (px - x) / width), state.oldest, state.head))
    end, v
end

local function drop_target()
    local sx, sy = r.GetMousePosition()
    local track, region = r.GetThingFromPoint(sx, sy)
    if region ~= "arrange" or track == r.GetMasterTrack(project) then return end
    local position = r.GetSet_ArrangeView2(project, false, sx, sx + 1, 0, 0)
    if r.GetToggleCommandStateEx(0, 1157) == 1 then position = r.SnapToGrid(project, position) end
    return track, math.max(0, position)
end

local function mouse(x, y, width, height)
    local cap = canvas.mouse_cap
    local pressed = cap & ~cap_before
    cap_before = cap
    local mx, my = canvas.mouse_x, canvas.mouse_y
    local inside = canvas.hovered and mx >= x and mx < x + width and my >= y and my < y + height
    local wheel = canvas.mouse_wheel
    canvas.mouse_wheel = 0
    if inside and pressed & 2 ~= 0 and not drag then menu() return end
    if not state then return end
    local _, _, span, frame, v = view(x, width)
    if inside and wheel ~= 0 and not drag then
        gain = clamp(gain * 1.15 ^ (wheel / 120), 0.25, 24)
        save("waveform_gain", gain)
    end
    if not drag and inside then
        if pressed & 64 ~= 0 then
            drag = {kind="pan", button=64, x=mx, y=my, offset=pan_offset}
        elseif pressed & 1 ~= 0 and not export then
            local raw = View.frame(v, (mx - x) / width)
            if state.head>0 then
                local at = frame(mx)
                local ranges = selected_ranges()
                drag = {kind="press", button=1, x=mx, y=my, at=at, view=v,
                    fraction=(mx-x)/width, started=r.time_precise(),
                    ranges=ranges, in_selection=#ranges>0 and in_screen_selection((mx-x)/width,at,ranges),
                    can_preview=raw>=state.oldest and raw<state.head}
            end
        end
    end
    if not drag then
        if inside then canvas.setcursor(in_screen_selection((mx-x)/width,frame(mx),selected_ranges()) and 32515 or 32513) end
        return
    end
    local distance = math.sqrt((mx-drag.x)^2 + (my-drag.y)^2)
    if drag.kind == "press" then
        if distance >= 4 then
            if drag.in_selection then
                drag.kind = "insert"
            else
                drag.kind = "select"
                selection = nil
            end
        elseif drag.can_preview and cap & 1 ~= 0 and r.time_precise()-drag.started >= 0.25 then
            preview_paused = state.paused
            capture.pause(true)
            capture.preview(drag.at, state.head)
            drag.kind = "preview"
        end
    end
    if drag.kind == "select" then
        local a,b=View.selection_bounds(drag.fraction,(mx-x)/width)
        local ranges=View.select(v,a,b)
        -- Keep the screen mask even if part of it has no audio yet. The write
        -- cursor must never clip or clear the user's dragged selection.
        selection=b>a and {ranges=ranges,bounds={a,b},offset=v.offset} or nil
    elseif drag.kind == "pan" then
        pan_offset = (drag.offset + (mx-drag.x)/width) % 1
        canvas.setcursor(32649)
    elseif drag.kind == "insert" then
        canvas.setcursor(32649)
        -- begin_export renders onto a disposable scratch track when the Monitor's
        -- JSFX fast path is available, so this stays fast even for a real OS drag.
        if r.JKK_StartFileDrag and r.JS_Mouse_GetState and not export and not drag.export_started and cap & 1 ~= 0 then
            local job,err = capture.begin_export(state,drag.ranges[1].first,drag.ranges[1].last,project,nil,0,drag.ranges)
            if job then
                job.export_only,job.native_drag,job.selection = true,true,selection
                export,drag.export_started = job,true
            else notify(err) end
        end
    end
    if cap & drag.button ~= 0 then return end
    if drag.kind == "preview" then
        stop_preview()
    elseif drag.kind == "pan" then
        if distance < 4 then gain=1;save("waveform_gain",gain) end
    elseif drag.kind == "insert" then
        local track,position
        if not inside then track,position = drop_target() end
        if position then
            if export and export.native_drag then
                export.native_drag,export.export_only = false,false
                export.track,export.position = track,position
            elseif not drag.export_started then
                insert_range(drag.ranges,track,position)
            end
        elseif export and export.native_drag then
            capture.cancel_export(export);export=nil
        end
    elseif drag.kind == "press" then
        selection=nil
    end
    drag=nil
end
local function waveform(x, y, width, height, status)
    color("panel")
    canvas.rect(x, y, width, height)
    if not state or state.head == 0 then
        particles:clear();particle_clock=nil;particle_head=nil
        text(status,10,math.max(0,(canvas.physical_height-r.ImGui_GetTextLineHeight(ctx))/2),
            canvas.physical_width-8,"text",0.8)
        return
    end
    local first, last, span, _, v = view(x, width)
    local function px(frame)
        return x + View.position(v, frame) * width
    end
    local highlight_ranges={}
    if selection and selection.bounds then
        local a,b=View.selection_bounds(selection.bounds[1],selection.bounds[2])
        highlight_ranges[1]={a,b}
    else
        for _,selected in ipairs(selected_ranges()) do
            for _,range in ipairs(View.ranges(v,selected.first,selected.last)) do
                highlight_ranges[#highlight_ranges+1]=range
            end
        end
    end
    for _,range in ipairs(highlight_ranges) do
        local a,b=x+range[1]*width,x+range[2]*width
        color("accent",0.22)
        canvas.rect(a,y,b-a,height)
        color("accent",0.9)
        if a>x and a<x+width then canvas.line(a,y,a,y+height-1) end
        if b>x and b<x+width then canvas.line(b,y,b,y+height-1) end
    end
    local cy_l, cy_r = y + height * 0.25, y + height * 0.75
    color("text", 0.17)
    canvas.line(x, cy_l, x + width - 1, cy_l)
    canvas.line(x, cy_r, x + width - 1, cy_r)
    local amplitude = math.max(0, height * 0.24 - 1)
    local per_pixel = span / width
    for pixel = 0, width - 1 do
        local a = View.frame(v, pixel / width)
        local left, right = capture.peaks(state, a, math.min(state.head, a + per_pixel) - 1)
        local l, rr = amplitude * math.min(1, left * gain), amplitude * math.min(1, right * gain)
        if l > 0 then
            canvas.ink=peak_colors[math.floor(clamp(left,0,1)*255+0.5)]
            canvas.line(x + pixel, cy_l - l, x + pixel, cy_l + l)
        end
        if rr > 0 then
            canvas.ink=peak_colors[math.floor(clamp(right,0,1)*255+0.5)]
            canvas.line(x + pixel, cy_r - rr, x + pixel, cy_r + rr)
        end
    end
    local now=r.time_precise()
    local dt=particle_clock and now-particle_clock or 1/30
    particle_clock=now
    if particles_enabled then
        local emitting=fx_ok and not state.paused and particle_head~=state.head
        local red,green,blue=table.unpack(palette.strong)
        particles:step(dt,px(state.head)-x,width,height,emitting,function(a,b,size,alpha)
            a,b=canvas.point(x+a,y+b)
            r.ImGui_DrawList_AddCircleFilled(r.ImGui_GetWindowDrawList(ctx),
                canvas.origin_x+a,canvas.origin_y+b,size,
                r.ImGui_ColorConvertDouble4ToU32(red,green,blue,alpha))
        end)
    end
    particle_head=state.head
    if v.circular or (state.head >= first and state.head <= last) then
        color("highlight")
        local head_pixel = clamp(px(state.head), x, x + width - 1)
        canvas.line(head_pixel, y, head_pixel, y + height - 1)
    end
    if drag and drag.kind == "preview" and state.audition >= state.oldest
        and state.audition <= state.head and (v.circular or (state.audition >= first and state.audition < last)) then
        color("text", 0.82)
        local marker = px(state.audition)
        canvas.line(marker, y, marker, y + height - 1)
    end
    if height >= 32 then
        local half_line = r.ImGui_GetTextLineHeight(ctx) / 2
        if canvas.vertical then
            local label_y=canvas.physical_height-r.ImGui_GetTextLineHeight(ctx)-5
            text('L',height*0.25-4,label_y,canvas.physical_width,'labels')
            text('R',height*0.75-4,label_y,canvas.physical_width,'labels')
        else
            text("L", x + 5, cy_l - half_line, x + width, "labels")
            text("R", x + 5, cy_r - half_line, x + width, "labels")
        end
    end
    if status and status ~= "" then
        local label_width = canvas.measurestr(status)
        local label_x = math.max(20,canvas.physical_width-label_width-16)
        color("background", 0.9)
        canvas.screen_rect(label_x-5,3,math.max(0,canvas.physical_width-label_x),
            math.min(math.max(0,canvas.physical_height-3),r.ImGui_GetTextLineHeight(ctx)+6))
        text(status,label_x,4,canvas.physical_width-4)
    end
end

local function update()
    local now = r.time_precise()
    local current = r.EnumProjects(-1)
    if current ~= project then
        particles:clear();particle_clock=nil;particle_head=nil
        project = current
        drag, selection, view_end = nil, nil, nil
        stop_preview()
        retry_time = 0
    end
    if now >= retry_time then
        fx_ok, fx_error = capture.ensure_fx(project,false)
        retry_time = now + 2
    end
    local latest = capture.snapshot()
    if state and latest and state.epoch ~= latest.epoch then
        particles:clear();particle_clock=nil;particle_head=nil
        stop_preview()
        selection, drag, view_end, view_seconds = nil, nil, nil, nil
    end
    state = latest
    if state and last_heartbeat ~= state.heartbeat then signal_time, last_heartbeat = now, state.heartbeat end
    if export then
        local job=export
        local done,err=capture.step_export(job)
        if done ~= false then
            export=nil
            if done and job.native_drag then
                if r.JS_Mouse_GetState(1) & 1 ~= 0 then
                    stop_preview()
                    local dropped=r.JKK_StartFileDrag(job.filename)
                    if not dropped then os.remove(job.filename)
                    elseif selection==job.selection then selection=nil end
                    notify(dropped and "Capture inserted" or "Drag cancelled")
                    drag=nil
                    cap_before=0
                else
                    local track,position=drop_target()
                    if position then
                        job.track,job.position=track,position
                        local inserted,insert_error=capture.insert_export(job)
                        if not inserted then os.remove(job.filename)
                        elseif selection==job.selection then selection=nil end
                        notify(inserted and "Capture inserted" or insert_error)
                    else
                        os.remove(job.filename)
                        notify("Drag cancelled")
                    end
                    drag=nil
                end
            else
                if done and selection==job.selection then selection=nil end
                notify(done and "Capture inserted" or err)
            end
        end
    end
    return now
end

local function keys()
    if not r.ImGui_IsWindowFocused(ctx, r.ImGui_FocusedFlags_RootAndChildWindows()) then return end
    if r.ImGui_IsPopupOpen(ctx, "", r.ImGui_PopupFlags_AnyPopupId() | r.ImGui_PopupFlags_AnyPopupLevel()) then return end
    if r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape(), false) then
        if selection or drag or view_end then
            selection, drag, view_end = nil, nil, nil
            stop_preview()
        elseif not (r.ImGui_IsWindowDocked and r.ImGui_IsWindowDocked(ctx)) then
            open = false
        end
    end
    if r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Space(), false) then r.Main_OnCommand(40044, 0) end
    local control = r.ImGui_IsKeyDown(ctx, mac and r.ImGui_Mod_Super() or r.ImGui_Mod_Ctrl())
    if control and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Z(), false) then
        r.Main_OnCommand(r.ImGui_IsKeyDown(ctx, r.ImGui_Mod_Shift()) and 40030 or 40029, 0)
    end
end

local function draw(now)
    local paused = state and state.paused
    is_docked=r.ImGui_IsWindowDocked(ctx)
    root_dock_id=r.ImGui_GetWindowDockID(ctx)
    local hint_text=table.concat(hints,"   ·   ")
    if not is_docked then
        local frames=0
        for _,range in ipairs(selected_ranges()) do frames=frames+range.last-range.first end
        local detail=frames>0 and ("%.2f s selected"):format(frames/state.rate)
            or state and ("Stereo  ·  %.0f s"):format(state.span/state.rate) or "Stereo"
        if Chrome.header(ctx,"JKK Capture","capture",detail) then open=false end
    end
    local width,available_height=r.ImGui_GetContentRegionAvail(ctx)
    local footer=0
    if not is_docked then
        local _,hint_height=r.ImGui_CalcTextSize(ctx,hint_text,nil,nil,false,width)
        local _,gap_y=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
        footer=hint_height+gap_y
    end
    local height=math.max(1,available_height-footer)
    canvas.origin_x, canvas.origin_y = r.ImGui_GetCursorScreenPos(ctx)
    canvas.physical_width,canvas.physical_height=width,height
    local vertical,logical_width,logical_height=Orientation.layout(width,height)
    if canvas.vertical~=vertical then
        stop_preview();drag=nil;particles:clear()
    end
    canvas.vertical,canvas.w,canvas.h=vertical,logical_width,logical_height
    r.ImGui_InvisibleButton(ctx, "##waveform", width, height,
        r.ImGui_ButtonFlags_MouseButtonLeft() | r.ImGui_ButtonFlags_MouseButtonRight() | r.ImGui_ButtonFlags_MouseButtonMiddle())
    local hover_flags = r.ImGui_HoveredFlags_AllowWhenBlockedByActiveItem()
    canvas.hovered = r.ImGui_IsItemHovered(ctx,hover_flags)
    local mx,my = r.ImGui_GetMousePos(ctx)
    local cap=0
    if r.JS_Mouse_GetState then
        cap=r.JS_Mouse_GetState(1|2|64)
        local nx,ny=r.GetMousePosition()
        mx,my=r.ImGui_PointConvertNative(ctx,nx,ny,false)
    else
        for _,button in ipairs({{0,1},{1,2},{2,64}}) do
            if r.ImGui_IsMouseDown(ctx,button[1]) then cap=cap|button[2] end
        end
    end
    canvas.mouse_x,canvas.mouse_y=Orientation.inverse(vertical,height,mx-canvas.origin_x,my-canvas.origin_y)
    local update_overlay = is_docked and Chrome.prepare_update_overlay(ctx, 'capture',
        update_overlay_state, canvas.origin_x, canvas.origin_y, width, height)
    if update_overlay and update_overlay.blocked then
        cap=0;canvas.hovered=false;canvas.mouse_x,canvas.mouse_y=-1e6,-1e6
    end
    canvas.mouse_cap = cap
    canvas.mouse_wheel = update_overlay and update_overlay.blocked and 0 or r.ImGui_GetMouseWheel(ctx) * 120
    mouse(0,0,logical_width,logical_height)
    local waiting = not fx_ok and fx_error or now - signal_time > 0.75 and "Waiting for Monitoring FX audio"
    local status = message_until and now < message_until and message or export and "Saving capture…" or waiting
    local draw_list = r.ImGui_GetWindowDrawList(ctx)
    r.ImGui_DrawList_PushClipRect(draw_list, canvas.origin_x, canvas.origin_y,
        canvas.origin_x + width, canvas.origin_y + height, true)
    waveform(0,0,logical_width,logical_height,status or (paused and "Paused" or ""))
    r.ImGui_DrawList_PopClipRect(draw_list)
    Chrome.draw_update_overlay(ctx, update_overlay)
    if not is_docked then
        r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),r.ImGui_GetStyleColor(ctx,r.ImGui_Col_TextDisabled()))
        r.ImGui_TextWrapped(ctx,hint_text)
        r.ImGui_PopStyleColor(ctx)
    end
    draw_menu()
    keys()
end

local first_frame, window_width, window_height = true
local run
local function draw_cycle()
    local now = update()
    r.ImGui_SetNextWindowSize(ctx, math.max(setting("width", 840), 260),
        math.max(setting("height", 260), 180), r.ImGui_Cond_FirstUseEver())
    local compact=is_docked
    if dock_request~=nil then compact=dock_request~=0 end
    r.ImGui_SetNextWindowSizeConstraints(ctx,compact and 1 or 260,compact and 1 or 180,16384,16384)
    if first_frame and setting("x") and setting("y") then
        r.ImGui_SetNextWindowPos(ctx, setting("x"), setting("y"), r.ImGui_Cond_FirstUseEver())
    end
    first_frame = false
    if dock_request then r.ImGui_SetNextWindowDockID(ctx, dock_request); dock_request = nil end
    local vars, colors = theme.ApplyTheme(ctx, 1)
    update_palette()
    -- Keep the header and bezel on the shared window base, as in JKK Search.
    -- waveform() paints the audio panel background within the canvas only.
    -- Docking changes are visible after Begin; the cached root state applies
    -- padding on the next frame, including manually dragging into a docker.
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_WindowPadding(),compact and 0 or 8,compact and 0 or 8)
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_WindowBorderSize(),compact and 0 or 1)
    vars=vars+2
    theme.PushFont(ctx, 1, "base")
    local visible, open_flag = r.ImGui_Begin(ctx, "JKK Capture", open,
        Chrome.flags() | r.ImGui_WindowFlags_NoScrollbar() | r.ImGui_WindowFlags_NoScrollWithMouse())
    if visible then
        draw(now)
        if not r.ImGui_IsWindowDocked(ctx) then
            window_width, window_height = r.ImGui_GetWindowSize(ctx)
        end
        r.ImGui_End(ctx)
    end
    theme.PopFont(ctx)
    r.ImGui_PopStyleColor(ctx, colors)
    r.ImGui_PopStyleVar(ctx, vars)
    open = open and open_flag
    if open then r.defer(run) end
end

if r.set_action_options then r.set_action_options(1 | 4) end
r.atexit(function()
    stop_preview()
    if export then capture.cancel_export(export) end
    if window_width then save("width", window_width); save("height", window_height) end
    if r.set_action_options then r.set_action_options(8) end
end)
local meter=loadfile(shared..'JKK_CallbackMeter.lua')
run=meter and meter().wrap(r,'JKK_Capture',draw_cycle) or draw_cycle
r.defer(run)
