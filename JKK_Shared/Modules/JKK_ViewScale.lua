-- @noindex
-- JKK UI coordinates stay in design pixels; only the ReaImGui boundary scales.
-- This keeps fixed-size controls, custom draw lists and hit testing in the same
-- space. OS/monitor DPI remains entirely owned by ReaImGui. No media data,
-- image buffers, UVs, colors, flags, time values or native screen APIs are scaled.
if rawget(_G, 'JKK_ViewScale') then return _G.JKK_ViewScale end
local dir = (debug.getinfo(1, 'S').source or ''):match('^@(.+[\\/])') or ''
local Settings = dofile(dir .. 'JKK_Settings_Core.lua')
local M = {}
local contexts = setmetatable({}, {__mode='k'})
local objects = setmetatable({}, {__mode='k'})
local wrapped = setmetatable({}, {__mode='k'})
local owner, defer_installed = 'settings', false
local aliases = {JKK_Theme_Manager='theme', ['JKK Visualizer Editor']='visualizer_editor'}
local function state(key)
    return contexts[key] or objects[key]
end
local function factor(key)
    local s = state(key)
    return s and s.factor or 1
end
function M.window_id(ctx)
    local entry = state(ctx)
    return entry and entry.id or owner
end
local function refresh()
    for _, s in pairs(contexts) do
        if not s.active then s.factor = Settings.factor(s.id) end
    end
end
local function scale_args(args, indices, amount)
    for _, i in ipairs(indices) do
        if type(args[i]) == 'number' then args[i] = args[i] * amount end
    end
end

-- Argument indices include ctx/draw_list. Negative widths retain their ImGui
-- meaning (remaining content minus N pixels); zero remains automatic.
local dimensions = {
    Button={3,4}, InvisibleButton={3,4}, Dummy={2,3}, BeginChild={3,4},
    Selectable={5,6}, ColorButton={5,6}, Image={3,4}, ImageWithBg={3,4}, ImageButton={4,5},
    SetNextItemWidth={2}, PushItemWidth={2}, SetNextWindowSize={2,3},
    SetNextWindowSizeConstraints={2,3,4,5}, SetNextWindowContentSize={2,3},
    SetWindowSize={2,3}, SetWindowSizeEx={3,4}, SetNextWindowPos={2,3},
    SetWindowPos={2,3}, SetWindowPosEx={3,4}, SetCursorPos={2,3},
    SetCursorScreenPos={2,3}, SetCursorPosX={2}, SetCursorPosY={2},
    SameLine={2,3}, Indent={2}, Unindent={2}, PushTextWrapPos={2},
    PushClipRect={2,3,4,5}, IsMouseHoveringRect={2,3,4,5},
    PushFont={3}, SetScrollX={2}, SetScrollY={2},
    BeginTable={5,6,7}, ProgressBar={3,4}, InputTextMultiline={4,5},
    VSliderDouble={3,4}, VSliderInt={3,4},
    DrawList_AddLine={2,3,4,5,7}, DrawList_AddRect={2,3,4,5,7,9},
    DrawList_AddRectFilled={2,3,4,5,7}, DrawList_AddRectFilledMultiColor={2,3,4,5},
    DrawList_AddCircle={2,3,4,7}, DrawList_AddCircleFilled={2,3,4},
    DrawList_AddTriangle={2,3,4,5,6,7,9}, DrawList_AddTriangleFilled={2,3,4,5,6,7},
    DrawList_AddImage={3,4,5,6}, DrawList_AddImageRounded={3,4,5,6,12},
    DrawList_AddText={2,3}, DrawList_AddTextEx={3,4,5,8,9,10,11,12},
    DrawList_PathArcTo={2,3,4}, DrawList_PathLineTo={2,3}, DrawList_PathStroke={4},
    DrawList_PushClipRect={2,3,4,5}, DrawList_PushClipRectFullScreen={},
}
local read_dimensions = {
    GetContentRegionAvail=true, GetCursorPos=true, GetCursorScreenPos=true,
    GetCursorPosX=true, GetCursorPosY=true, GetWindowPos=true, GetWindowSize=true,
    GetWindowWidth=true, GetWindowHeight=true, GetItemRectMin=true, GetItemRectMax=true,
    GetItemRectSize=true, GetMousePos=true, GetMouseDelta=true, GetMouseDragDelta=true,
    GetFontSize=true, GetTextLineHeight=true, GetTextLineHeightWithSpacing=true,
    GetFrameHeight=true, GetFrameHeightWithSpacing=true, CalcItemWidth=true,
    TableGetColumnWidth=true, GetScrollX=true, GetScrollY=true, GetScrollMaxX=true,
    GetScrollMaxY=true, Viewport_GetPos=true, Viewport_GetSize=true,
    Viewport_GetWorkPos=true, Viewport_GetWorkSize=true,
}
local style_names = {
    'WindowPadding','WindowRounding','WindowBorderSize','WindowMinSize',
    'ChildRounding','ChildBorderSize','PopupRounding','PopupBorderSize',
    'FramePadding','FrameRounding','FrameBorderSize','ItemSpacing','ItemInnerSpacing',
    'IndentSpacing','CellPadding','ScrollbarSize','ScrollbarRounding','GrabMinSize',
    'GrabRounding','ImageBorderSize','TabRounding','TabBorderSize','TabBarBorderSize',
    'TabBarOverlineSize','TreeLinesSize','TreeLinesRounding',
    'SeparatorTextBorderSize','SeparatorTextPadding',
}

-- ReaImGui can still process Tab with NavEnableKeyboard off.
-- Window flags block navigation requests. The item scope also covers
-- internal windows opened by widgets such as combos and menus.
local window_flags_arg = {
    Begin=4, BeginChild=6, BeginPopup=3, BeginPopupModal=4,
}
local tab_scope_begin = {
    Begin=true, BeginPopup=true, BeginPopupModal=true,
    BeginPopupContextItem=true, BeginPopupContextWindow=true,
}

function M.wrap_api(api, prefix)
    prefix = prefix or ''
    local function lookup(name)
        return rawget(api, prefix .. name)
    end
    local function constant(name)
        local value = lookup(name)
        return type(value) == 'function' and value() or value
    end
    local no_nav = constant('WindowFlags_NoNav')
    local keyboard_nav = constant('ConfigFlags_NavEnableKeyboard')
    local config_flags = constant('ConfigVar_Flags')
    local get_config, set_config = lookup('GetConfigVar'), lookup('SetConfigVar')
    local push_item, pop_item = lookup('PushItemFlag'), lookup('PopItemFlag')
    local no_tab_stop = constant('ItemFlags_NoTabStop')
    local push_tab, pop_tab = lookup('PushTabStop'), lookup('PopTabStop')
    if no_tab_stop and push_item and pop_item then
        push_tab = function(ctx) push_item(ctx, no_tab_stop, true) end
        pop_tab = pop_item
    end
    local shortcut = lookup('Shortcut')
    local tab, ctrl, shift = constant('Key_Tab'), constant('Mod_Ctrl'), constant('Mod_Shift')
    local route_global = constant('InputFlags_RouteGlobal')
    local route_over_active = constant('InputFlags_RouteOverActive') or 0
    local reserve_window_switch = shortcut and tab and ctrl and shift and route_global
    local styles = {}
    for _, name in ipairs(style_names) do
        local value = rawget(api, prefix .. 'StyleVar_' .. name)
        if type(value) == 'function' then value = value() end
        if type(value) == 'number' then styles[value] = true end
    end
    local additions = {}
    for key, fn in pairs(api) do
        local name = key:sub(1, #prefix) == prefix and key:sub(#prefix + 1) or ''
        if type(fn) == 'function' and not wrapped[fn] then
            local dims, reads = dimensions[name], read_dimensions[name]
            local special = name == 'CreateContext' or name == 'GetWindowDrawList'
                or name == 'GetForegroundDrawList' or name == 'GetBackgroundDrawList'
                or name == 'GetMainViewport' or name == 'GetWindowViewport'
                or name == 'PointConvertNative' or name == 'PushStyleVar'
                or name == 'GetStyleVar' or name == 'CalcTextSize'
                or name == 'TableSetupColumn' or name == 'End'
            local flag_index = no_nav and window_flags_arg[name]
            local scope_begin = push_tab and pop_tab and tab_scope_begin[name]
            local scope_end = push_tab and pop_tab and (name == 'End' or name == 'EndPopup')
            local reserve_switch = name == 'Begin' and reserve_window_switch
            if dims or reads or special or flag_index or scope_begin or scope_end or reserve_switch then
                local tracks_context = name == 'CreateContext' or name == 'GetWindowDrawList'
                    or name == 'GetForegroundDrawList' or name == 'GetBackgroundDrawList'
                    or name == 'GetMainViewport' or name == 'GetWindowViewport' or name == 'End'
                local wrapper = function(...)
                    local first = (...)
                    local s = factor(first)
                    -- The default 100%/opt-out path must not allocate argument
                    -- tables for the thousands of visualizer draw calls.
                    if s == 1 and not (tracks_context or flag_index or scope_begin or scope_end or reserve_switch) then return fn(...) end
                    local args = table.pack(...)
                    if flag_index then
                        args[flag_index] = (args[flag_index] or 0) | no_nav
                        args.n = math.max(args.n, flag_index)
                    end
                    if name == 'CreateContext' then
                        local ctx = fn(...)
                        if keyboard_nav and config_flags and get_config and set_config then
                            local flags = math.tointeger(get_config(ctx, config_flags))
                            if flags and flags & keyboard_nav ~= 0 then
                                set_config(ctx, config_flags, flags & ~keyboard_nav)
                            end
                        end
                        local id = aliases[args[1]] or owner
                        contexts[ctx] = {id=id, factor=Settings.factor(id)}
                        return ctx
                    elseif name == 'GetWindowDrawList' or name == 'GetForegroundDrawList'
                        or name == 'GetBackgroundDrawList' or name == 'GetMainViewport'
                        or name == 'GetWindowViewport' then
                        local result = fn(...)
                        objects[result] = state(args[1])
                        return result
                    elseif name == 'PointConvertNative' then
                        if args[4] then scale_args(args, {2,3}, s) end
                        local x, y = fn(table.unpack(args, 1, args.n))
                        if not args[4] then x, y = x / s, y / s end
                        return x, y
                    elseif name == 'PushStyleVar' then
                        if styles[args[2]] then scale_args(args, {3,4}, s) end
                    elseif name == 'GetStyleVar' then
                        local values = table.pack(fn(...))
                        if styles[args[2]] then
                            for i=1,values.n do if type(values[i])=='number' then values[i]=values[i]/s end end
                        end
                        return table.unpack(values,1,values.n)
                    elseif name == 'CalcTextSize' then
                        scale_args(args, {4}, s)
                        local values = table.pack(fn(table.unpack(args,1,args.n)))
                        for i=1,values.n do
                            if type(values[i])=='number' then values[i]=values[i]/s end
                        end
                        return table.unpack(values,1,values.n)
                    elseif name == 'TableSetupColumn' then
                        local fixed = api[prefix .. 'TableColumnFlags_WidthFixed']
                        fixed = type(fixed)=='function' and fixed() or fixed
                        if fixed and ((args[3] or 0) & fixed) ~= 0 then scale_args(args,{4},s) end
                    elseif name == 'End' then
                        local entry = contexts[args[1]]
                        local active = api[prefix .. 'IsAnyItemActive']
                        if entry and active then entry.active = active(args[1]) end
                    elseif dims then
                        scale_args(args, dims, s)
                    end
                    if scope_begin or reserve_switch then
                        local visible, open = fn(table.unpack(args, 1, args.n))
                        if reserve_switch and (visible or open ~= false) then
                            -- Global routes are shared by the entire context, including
                            -- child windows and popups. Keep them registered when the
                            -- top-level window is collapsed or clipped.
                            local route = route_global | route_over_active
                            shortcut(first, ctrl | tab, route)
                            shortcut(first, ctrl | shift | tab, route)
                        end
                        if visible and scope_begin then push_tab(first, false) end
                        return visible, open
                    end
                    if scope_end then pop_tab(first) end
                    if not reads then return fn(table.unpack(args,1,args.n)) end
                    local values = table.pack(fn(table.unpack(args,1,args.n)))
                    for i=1,values.n do if type(values[i])=='number' then values[i]=values[i]/s end end
                    return table.unpack(values,1,values.n)
                end
                wrapped[wrapper] = true
                additions[key] = wrapper
            end
        end
    end
    for key, fn in pairs(additions) do api[key] = fn end
end

function M.install(r, id)
    if id then owner = id end
    Settings.initialize()
    M.wrap_api(r, 'ImGui_')
    if r.defer and not defer_installed then
        local defer = r.defer
        r.defer = function(callback)
            return defer(function() refresh(); callback() end)
        end
        defer_installed = true
    end
end
_G.JKK_ViewScale = M
return M
