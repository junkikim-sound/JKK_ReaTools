--========================================================
-- @title JKK_WindowChrome
-- @author Junki Kim
-- @noindex
-- Shared borderless window chrome for standalone JKK scripts.
-- The host script owns Begin/End and its open/close lifecycle.
--========================================================
local R = reaper
local M = {}
local module_dir = (debug.getinfo(1, 'S').source or ''):match('^@(.+[\\/])') or ''
local icons = {
    home='Home', renderer='Renderer', renamer='Renamer', loopmaker='Loopmaker',
    variator='Variator', track_manager='TrackManager', palette='ColorPalette',
    capture='GlobalSampler', xy_pad='XYPad', theme='Theme', search='Search',
    startup='Setting', folder_items_setup='Setting', mediabrowser='MediaBrowser',
    visualizer='Visualizer', reatools='Home',
}
local images = setmetatable({}, {__mode='k'})

function M.icon(ctx, id, size, tint)
    local name = icons[id]
    if not name or not (R.ImGui_CreateImage and R.file_exists) then return false end
    local path = module_dir .. 'Icons/JKK_ReaTools/Launcher_' .. name .. '.png'
    if not R.file_exists(path) then return false end
    local cache = images[ctx]
    if not cache then cache={};images[ctx]=cache end
    local image = cache[name]
    if not image or (R.ImGui_ValidatePtr and not R.ImGui_ValidatePtr(image, 'ImGui_Image*')) then
        local ok
        ok,image=pcall(R.ImGui_CreateImage,path)
        if not ok or not image then return false end
        R.ImGui_Attach(ctx,image)
        cache[name]=image
    end
    local x,y=R.ImGui_GetCursorScreenPos(ctx)
    local line=R.ImGui_GetFrameHeight(ctx)
    R.ImGui_DrawList_AddImage(R.ImGui_GetWindowDrawList(ctx),image,
        x,y+(line-size)/2,x+size,y+(line+size)/2,0,0,1,1,tint or 0xFFFFFFFF)
    R.ImGui_Dummy(ctx,size,line)
    R.ImGui_SameLine(ctx,0,7)
    return true
end

function M.flags()
    return R.ImGui_WindowFlags_NoTitleBar() | R.ImGui_WindowFlags_NoCollapse()
end

local function blend(a,b,t)
    if not R.ImGui_ColorConvertU32ToDouble4 then return a end
    local ar,ag,ab,aa=R.ImGui_ColorConvertU32ToDouble4(a)
    local br,bg,bb,ba=R.ImGui_ColorConvertU32ToDouble4(b)
    return R.ImGui_ColorConvertDouble4ToU32(ar+(br-ar)*t,ag+(bg-ag)*t,ab+(bb-ab)*t,aa+(ba-aa)*t)
end

-- One implementation for Search and every standalone/auxiliary header.
-- Normal: seamless icon. Hover: Search's rounded rectangular highlight.
function M.close_button(ctx, id, width, height, palette, scale)
    height = height or width
    local x,y = R.ImGui_GetCursorScreenPos(ctx)
    local clicked = R.ImGui_InvisibleButton(ctx,id,width,height)
    local hovered = R.ImGui_IsItemHovered(ctx)
    local dl = R.ImGui_GetWindowDrawList(ctx)
    local theme=rawget(_G,'JKK_Theme')
    local function color(key,fallback)
        return theme and theme.GetColor and theme.GetColor(key) or fallback
    end
    local text=color('text_main',R.ImGui_GetStyleColor(ctx,R.ImGui_Col_Text()))
    local base=color('base_bg',R.ImGui_GetStyleColor(ctx,R.ImGui_Col_WindowBg()))
    local ctrl=color('control_bg',base)
    palette=palette or {text=text,muted=blend(text,base,.42),row_hover=blend(base,ctrl,.55)}
    scale=scale or 1
    if hovered then
        R.ImGui_DrawList_AddRectFilled(dl,x,y,x+width,y+height,palette.row_hover,4*scale)
    end
    local tint=hovered and palette.text or palette.muted
    local cache = images[ctx]
    if not cache then cache={};images[ctx]=cache end
    local icon = cache.close
    local path = module_dir .. 'Icons/JKK_Close.png'
    if R.ImGui_CreateImage and R.file_exists and R.file_exists(path) and
        (not icon or (R.ImGui_ValidatePtr and not R.ImGui_ValidatePtr(icon,'ImGui_Image*'))) then
        local ok,value = pcall(R.ImGui_CreateImage,path)
        if ok and value then icon=value;R.ImGui_Attach(ctx,icon);cache.close=icon end
    end
    local size=math.min(width,height)
    local left,top=x+(width-size)/2,y+(height-size)/2
    if icon then
        local pad=size*.18
        R.ImGui_DrawList_AddImage(dl,icon,left+pad,top+pad,left+size-pad,top+size-pad,0,0,1,1,tint)
    else
        local pad=size*.30
        R.ImGui_DrawList_AddLine(dl,left+pad,top+pad,left+size-pad,top+size-pad,tint,1.8*scale)
        R.ImGui_DrawList_AddLine(dl,left+size-pad,top+pad,left+pad,top+size-pad,tint,1.8*scale)
    end
    return clicked
end

function M.center_on_double_click(ctx, left, top, width, height)
    if not (R.my_getViewport and R.ImGui_PointConvertNative and
        R.ImGui_IsMouseDoubleClicked(ctx, 0) and R.ImGui_IsWindowHovered(ctx) and
        R.ImGui_IsMouseHoveringRect(ctx, left, top, left + width, top + height)) then return end
    if R.ImGui_IsWindowDocked and R.ImGui_IsWindowDocked(ctx) then return end

    local mx, my = R.GetMousePosition()
    local x1, y1, x2, y2 = R.my_getViewport(mx, my, mx + 1, my + 1, mx, my, mx + 1, my + 1, true)
    if not (x2 > x1 and y2 > y1) then return end
    local cx, cy = R.ImGui_PointConvertNative(ctx, (x1 + x2) / 2, (y1 + y2) / 2, false)
    local w, h = R.ImGui_GetWindowSize(ctx)
    R.ImGui_SetWindowPos(ctx, cx - w / 2, cy - h / 2)
end

-- Returns true when the user presses the custom close button.
-- No BeginChild/EndChild or window scope is introduced, so it can be used
-- safely in each standalone script's existing ImGui_Begin/End scope.
-- subtitle (optional): muted text right after the title (e.g. "Selected 3 Items").
-- Callers that omit it get exactly the previous header.
function M.header(ctx, title, id, subtitle)
    local theme = rawget(_G, 'JKK_Theme')
    -- Renderer uses 14 px. Follow the configured heading family/size from
    -- that baseline (the default Theme heading size is 15 px).
    local title_font = theme and type(theme.PushFont) == 'function'
    if title_font then theme.PushFont(ctx, 14 / 15, 'heading') end
    local avail_w = select(1, R.ImGui_GetContentRegionAvail(ctx))
    local start_x = R.ImGui_GetCursorPosX(ctx)
    local header_x, header_y = R.ImGui_GetCursorScreenPos(ctx)
    local button_size = math.floor(R.ImGui_GetFrameHeight(ctx))
    M.center_on_double_click(ctx, header_x, header_y, avail_w - button_size, button_size)

    R.ImGui_AlignTextToFramePadding(ctx)
    -- Match ReaTools panel headings (e.g. Controller) using the active
    -- JKK Theme's Important Text / text_accent color, not a fixed swatch.
    local title_color = 0xE3DB8EFF
    if theme and type(theme.GetColor) == 'function' then
        title_color = theme.GetColor('accent') or title_color
    end
    M.icon(ctx, id, math.max(16, R.ImGui_GetTextLineHeight(ctx) + 3), title_color)
    R.ImGui_AlignTextToFramePadding(ctx)
    R.ImGui_PushStyleColor(ctx, R.ImGui_Col_Text(), title_color)
    R.ImGui_Text(ctx, tostring(title):upper())
    R.ImGui_PopStyleColor(ctx, 1)
    if subtitle and subtitle ~= '' then
        local sub_color = 0x9A9A9AFF
        if theme and type(theme.GetColor) == 'function' then
            sub_color = theme.GetColor('status') or sub_color
        end
        R.ImGui_SameLine(ctx, 0, 10)
        R.ImGui_PushStyleColor(ctx, R.ImGui_Col_Text(), sub_color)
        R.ImGui_Text(ctx, tostring(subtitle))
        R.ImGui_PopStyleColor(ctx, 1)
    end
    R.ImGui_SameLine(ctx, 0, 0)
    R.ImGui_SetCursorPosX(ctx, start_x + math.max(0, avail_w - button_size))
    local close = M.close_button(ctx, '##jkk_header_close_' .. tostring(id), button_size, button_size)
    if title_font then theme.PopFont(ctx) end
    R.ImGui_Separator(ctx)
    return close
end

return M
