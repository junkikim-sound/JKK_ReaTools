-- @noindex
-- JKK Media Browser: UI icons (assets/icons/*.png).
--
-- Every caller passes a TEXT FALLBACK. When an icon file is missing, moved,
-- unreadable, or ReaImGui cannot create images, the button shows the text
-- instead, so the control always keeps its meaning. Nothing here raises.
--
-- Icons are white on transparent and are drawn TINTED with the theme's text
-- color, so they follow dark and light JKK themes. Images belong to one
-- ReaImGui context (attached); a rebuilt context reloads them.
local M={}

local here=(debug.getinfo(1,'S').source or ''):gsub('^@',''):gsub('\\','/')
local ROOT=here:match('^(.*)/ui/media/[^/]+$') or '.'
M.DIR=ROOT..'/assets/icons/'

-- EDIT HERE: icon name -> file in assets/icons.
M.FILES={
  play='Icon_Play_Play.png',
  loop='Icon_Play_Loop.png',
  reverse='Icon_Play_Reverse.png',
  favorite='Icon_Favorite.png',
  lock_on='Icon_Lock_On.png',
  lock_off='Icon_Lock_Off.png',
  same_folder='Icon_SameFolder.png',
  nav_up='JKK_Nav_Up.png',
  nav_down='JKK_Nav_Down.png',
  nav_left='JKK_Nav_Left.png',
  nav_right='JKK_Nav_Right.png',
  search='Icon_Search.png',
  random='Icon_Play_Random.png', -- dice (same image as JKK_Shared Launcher_Random)
  settings='Icon_Setting.png', -- gear (same image as JKK Search Settings)
  -- Bottom preview color window. EDIT HERE: replace assets/icons/Icon_Viz_Colors.png
  -- with the final artwork (white on transparent); the drawn palette glyph
  -- is used while the file is missing.
  viz_colors='Icon_Viz_Colors.png',
  refresh='Icon_Refresh.png', -- circular arrows (same image as JKK Search Refresh)
  -- Title bar, right of Settings (frameless icon buttons, glyphs without a
  -- box outline). A missing file shows the old drawn glyph in the same button.
  panel_layout='Icon_Window_PanelLayout.png', -- Navigation Layout menu, Side in effect
  panel_layout_top='Icon_Window_PanelLayout_Top.png', -- same menu, Top in effect
  window_maximize='Icon_Window_Maximize.png',
  window_restore='Icon_Window_Restore.png',
  window_close='Icon_Window_Close.png',
  import='Icon_CSV_Import.png',
  search_split_on='Icon_Search_Split_On.png',
  search_split_off='Icon_Search_Split_Off.png',
  export='Icon_CSV_Export.png',
  favorite_delete='Icon_Favorite_Delete.png',
  table='Icon_Table_View.png',
  galaxy='Icon_Galaxy_View.png',
  -- Folder Directory roots. Files not provided yet: drop them into
  -- assets/icons with these names and they appear (arrow toggle until then).
  folder_project='Icon_Folder_Project.png',
  folder_database='Icon_Folder_Database.png',
  folder_unreal='Icon_Folder_Unreal.png',
}
local RETRY_SECONDS=5 -- a missing file is checked again at most this often

local cache={ctx=nil,images={},failed={}}

local function now()
  local r=reaper
  return (type(r)=='table' and type(r.time_precise)=='function') and r.time_precise() or os.clock()
end
local function file_exists(path)
  local f=io.open(path,'rb')
  if f then f:close();return true end
  return false
end

-- Returns a ReaImGui image for this context, or nil (use the text fallback).
function M.get(ctx,name)
  local r=reaper
  if name==nil or M.FILES[name]==nil then return nil end
  if not ctx or type(r)~='table' or type(r.ImGui_CreateImage)~='function' then return nil end
  if cache.ctx~=ctx then cache.ctx=ctx;cache.images={};cache.failed={} end
  local image=cache.images[name]
  if image then
    if type(r.ImGui_ValidatePtr)=='function' then
      local ok,valid=pcall(r.ImGui_ValidatePtr,image,'ImGui_Image*')
      if ok and valid then return image end
      cache.images[name]=nil
    else
      return image
    end
  end
  local failed_at=cache.failed[name]
  if failed_at and now()-failed_at<RETRY_SECONDS then return nil end
  local file=M.FILES[name]
  local path=file and (M.DIR..file)
  if not path or not file_exists(path) then cache.failed[name]=now();return nil end
  local ok,created=pcall(r.ImGui_CreateImage,path)
  if not ok or not created then cache.failed[name]=now();return nil end
  if type(r.ImGui_Attach)=='function' and not pcall(r.ImGui_Attach,ctx,created) then
    cache.failed[name]=now();return nil
  end
  cache.failed[name]=nil
  cache.images[name]=created
  return created
end

local function tint_color(state,alpha)
  local ok,Palette=pcall(require,'ui.theme.theme_palette')
  local color=ok and Palette.get(state).text or 0xEEEEEEFF
  if alpha then color=(color & 0xFFFFFF00)|(alpha & 0xFF) end
  return color
end

-- Draws an icon into a square at (x,y). Returns true only if it was drawn.
-- raw=true keeps the PNG's own colors (no theme tint), for colored icons.
function M.draw(ctx,state,name,x,y,size,alpha,raw,color)
  local r=reaper
  if type(r.ImGui_DrawList_AddImage)~='function' or type(r.ImGui_GetWindowDrawList)~='function' then return false end
  local image=M.get(ctx,name)
  if not image then return false end
  local ok=pcall(r.ImGui_DrawList_AddImage,r.ImGui_GetWindowDrawList(ctx),image,
    x,y,x+size,y+size,0,0,1,1,color or (raw and 0xFFFFFFFF) or tint_color(state,alpha))
  return ok
end

-- Can the icon be shown? (Decide BEFORE drawing the button label.)
function M.available(ctx,name)
  local r=reaper
  return type(r.ImGui_DrawList_AddImage)=='function' and M.get(ctx,name)~=nil
end

-- A normal ImGui button showing an icon, or `fallback` text without it.
-- opts.size: icon size (default: height - 10); opts.text: label drawn next
-- to the icon; opts.disabled: dim the icon (inside BeginDisabled).
function M.button(ctx,state,id,name,fallback,width,height,opts)
  local r=reaper
  opts=opts or {}
  height=height or (type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx)) or 24
  if not M.available(ctx,name) then
    return r.ImGui_Button(ctx,tostring(fallback)..'##'..id,width,height)
  end
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local clicked=r.ImGui_Button(ctx,'##'..id,width,height)
  local size=math.max(6,math.min(opts.size or (height-10),(width or height)-8,height-4))
  local alpha=opts.disabled and 0x66 or nil
  if opts.text and type(r.ImGui_DrawList_AddText)=='function' and type(r.ImGui_CalcTextSize)=='function' then
    local tw,th=r.ImGui_CalcTextSize(ctx,opts.text)
    tw=tonumber(tw) or 0;th=tonumber(th) or 14
    local gap=5
    local left=x+math.max(4,((width or 0)-(size+gap+tw))*0.5)
    M.draw(ctx,state,name,left,y+(height-size)*0.5,size,alpha)
    r.ImGui_DrawList_AddText(r.ImGui_GetWindowDrawList(ctx),left+size+gap,y+(height-th)*0.5,
      tint_color(state,alpha),opts.text)
  else
    -- opts.color: explicit tint (e.g. accent for an ON state); dimmed when disabled.
    M.draw(ctx,state,name,x+((width or height)-size)*0.5,y+(height-size)*0.5,size,alpha,nil,
      (not opts.disabled) and opts.color or nil)
  end
  return clicked
end

-- Frameless icon button (JKK Search header style): the icon itself is the
-- click target, with no button fill, border or rounding from the theme.
--   idle    : muted icon, no background
--   hovered : full text color + soft rounded highlight
--   pressed : full text color + stronger highlight
--   opts.active : accent icon (e.g. its popup is open)
-- Without the icon file, opts.fallback(dl,x,y,w,h,color) draws the old
-- glyph inside the same frameless button. Returns clicked, hovered.
function M.icon_button(ctx,state,id,name,width,height,opts)
  local r=reaper
  opts=opts or {}
  height=height or (type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx)) or 24
  width=width or height
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local clicked
  if opts.framed then clicked=r.ImGui_Button(ctx,id,width,height)
  else clicked=r.ImGui_InvisibleButton(ctx,id,width,height) end
  local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) or false
  local held=type(r.ImGui_IsItemActive)=='function' and r.ImGui_IsItemActive(ctx) or false
  local ok,Palette=pcall(require,'ui.theme.theme_palette')
  local pal=(ok and type(Palette.get)=='function' and Palette.get(state)) or {}
  local text=pal.text or 0xEEEEEEFF
  local dl=type(r.ImGui_GetWindowDrawList)=='function' and r.ImGui_GetWindowDrawList(ctx) or nil
  local bg=not opts.framed and ((held and (pal.selected or 0x58799DFF)) or (hovered and (pal.hovered or 0x3A4A5CFF))) or nil
  if bg and dl and type(r.ImGui_DrawList_AddRectFilled)=='function' then
    r.ImGui_DrawList_AddRectFilled(dl,x,y,x+width,y+height,bg,4)
  end
  local color
  if opts.framed or held or hovered then color=text
  elseif opts.active then color=pal.accent or text
  else color=(text & 0xFFFFFF00)|0xB4 end
  local size=math.max(6,math.min(opts.size or math.floor(height*0.64),width-4,height-4))
  local drawn=name~=nil and M.draw(ctx,state,name,x+(width-size)*0.5,y+(height-size)*0.5,size,nil,false,color)
  if not drawn and dl and type(opts.fallback)=='function' then
    pcall(opts.fallback,dl,x,y,width,height,color)
  end
  return clicked,hovered
end
-- Theme-tinted line icons for view and file exchange actions.
function M.symbol_button(ctx,state,id,symbol,width,height,tooltip,active)
  local r=reaper
  local clicked,hovered=M.icon_button(ctx,state,'##'..id,symbol,width,height,{active=active,framed=symbol=='import' or symbol=='export' or symbol=='search_split_on' or symbol=='search_split_off',
    fallback=function(dl,x,y,w,h,color)
      local cx,cy=x+w*.5,y+h*.5
      local scale=math.min(w,h)/28
      local function line(x1,y1,x2,y2)
        r.ImGui_DrawList_AddLine(dl,cx+x1*scale,cy+y1*scale,cx+x2*scale,cy+y2*scale,color,1.5)
      end
      if symbol=='search_split_on' then
        line(-8,-5,-2,-5);line(-8,-5,-8,5);line(-8,5,-2,5)
        line(2,-5,8,-5);line(8,-5,8,5);line(2,5,8,5)
      elseif symbol=='search_split_off' then
        line(-8,-5,8,-5);line(-8,5,8,5);line(-8,-5,-8,5);line(8,-5,8,5)
      elseif symbol=='table' then
        for _,dy in ipairs({-6,-2,2,6}) do line(-7,dy,7,dy) end
        for _,dx in ipairs({-7,-2,3,7}) do line(dx,-6,dx,6) end
      elseif symbol=='galaxy' then
        for _,point in ipairs({{-7,3,1},{-4,-3,1.2},{0,0,2.2},{3,-5,1},{6,3,1.5},{1,6,1},{7,-2,.8}}) do
          r.ImGui_DrawList_AddCircleFilled(dl,cx+point[1]*scale,cy+point[2]*scale,point[3]*scale,color)
        end
      else
        line(-7,2,-7,7);line(-7,7,7,7);line(7,7,7,2)
        local direction=symbol=='import' and 1 or -1
        line(0,-7*direction,0,3*direction)
        line(-3,0,0,3*direction);line(3,0,0,3*direction)
      end
    end})
  if hovered and r.ImGui_SetTooltip then r.ImGui_SetTooltip(ctx,tooltip) end
  return clicked
end
return M
