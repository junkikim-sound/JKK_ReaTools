-- @noindex
-- Phase 6 first-session loading presentation. EDIT THIS FILE to customize
-- placement, typography, logo slot, progress and control spacing.
-- Uses the shared logo in the existing ImGui context; no extra window or timers.
local M={}
local source=(debug.getinfo(1,'S').source or ''):gsub('^@',''):gsub('\\','/')
local root=source:match('^(.*)/JKK_MediaBrowser/ui/shell/[^/]+$')
local logo_path=root and (root..'/JKK_Shared/Modules/Icons/JKK_LOGO.png')
local logo_ctx,logo_image
local function get_logo(ctx,r)
  if logo_ctx~=ctx then logo_ctx=ctx;logo_image=nil end
  if logo_image and type(r.ImGui_ValidatePtr)=='function' then
    local ok,valid=pcall(r.ImGui_ValidatePtr,logo_image,'ImGui_Image*')
    if not ok or not valid then logo_image=nil end
  end
  if not logo_image and logo_path and type(r.ImGui_CreateImage)=='function' and r.file_exists(logo_path) then
    local ok,image=pcall(r.ImGui_CreateImage,logo_path)
    if ok and image then
      if type(r.ImGui_Attach)=='function' and not pcall(r.ImGui_Attach,ctx,image) then return nil end
      logo_image=image
    end
  end
  return logo_image
end
M.STYLE={width=330,height=218,outer_w=374,outer_h=254,logo_w=72,logo_h=56,progress_h=8,
  gap=12,button_w=106,accent_text='JKK MEDIA BROWSER'}
function M.window_size() return M.STYLE.outer_w,M.STYLE.outer_h end
local function draw_text_center(r,ctx,text,width)
  text=tostring(text or '')
  local tw=type(r.ImGui_CalcTextSize)=='function' and r.ImGui_CalcTextSize(ctx,text) or #text*7
  local x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or 0
  if type(r.ImGui_SetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,x+math.max(0,(width-tw)/2))
  end
  r.ImGui_Text(ctx,text)
end
function M.draw(ctx,r,state,stage,fraction)
  local s=M.STYLE
  local aw,ah=0,0
  if type(r.ImGui_GetContentRegionAvail)=='function' then
    aw,ah=r.ImGui_GetContentRegionAvail(ctx)
  end
  if type(aw)~='number' then aw=0 end
  if type(ah)~='number' then ah=0 end
  -- Coordinate changes are inside the existing main window. All visible
  -- pieces share the same horizontal center, with the whole group vertically
  -- centered in the available client area instead of hugging the top-left.
  local x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or 0
  local y=type(r.ImGui_GetCursorPosY)=='function' and r.ImGui_GetCursorPosY(ctx) or 0
  local width=math.max(1,math.min(s.width,aw>0 and aw-18 or s.width))
  local cx=x+math.max(0,(aw-width)/2)
  local cy=y+math.max(0,(ah-s.height)/2)
  local function pos(dx,dy)
    if type(r.ImGui_SetCursorPos)=='function' then r.ImGui_SetCursorPos(ctx,cx+dx,cy+dy)
    elseif type(r.ImGui_SetCursorPosX)=='function' and type(r.ImGui_SetCursorPosY)=='function' then
      r.ImGui_SetCursorPosX(ctx,cx+dx);r.ImGui_SetCursorPosY(ctx,cy+dy)
    end
  end
  local logo=get_logo(ctx,r)
  if logo and type(r.ImGui_Image)=='function' then
    local iw,ih=r.ImGui_Image_GetSize(logo)
    local scale=math.min(s.logo_w/math.max(1,iw),s.logo_h/math.max(1,ih))
    local lw,lh=iw*scale,ih*scale
    pos((width-lw)/2,(s.logo_h-lh)/2)
    r.ImGui_Image(ctx,logo,lw,lh)
  else
    pos((width-s.logo_w)/2,0)
    if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,s.logo_w,s.logo_h) end
  end
  pos(0,70);draw_text_center(r,ctx,s.accent_text,width)
  pos(0,99);draw_text_center(r,ctx,'Preparing your library',width)
  pos(0,128)
  if type(r.ImGui_ProgressBar)=='function' then
    r.ImGui_ProgressBar(ctx,fraction,width,s.progress_h,'')
  end
  pos(0,151)
  local caption=tostring((state and state._startup_error) or stage or 'Preparing database index')
  -- Bound dynamic line length in the compact UI; this is status, not a log.
  if #caption>52 then caption=caption:sub(1,49)..'...' end
  draw_text_center(r,ctx,caption,width)
  if state and state._startup_error then
    -- An error must never trap the user in a buttonless, immovable window.
    pos((width-2*s.button_w-12)/2,185)
    if type(r.ImGui_Button)=='function' and r.ImGui_Button(ctx,'Retry##startup_retry',s.button_w,26) then
      state._startup_error=nil
      state._startup_loading=true
      state._startup_shell_frames=0
      state._startup_retry_pending=true
    end
    pos((width-2*s.button_w-12)/2+s.button_w+12,185)
    if type(r.ImGui_Button)=='function' and r.ImGui_Button(ctx,'Close##startup_error_cancel',s.button_w,26) then
      state.open=false
    end
  else
    pos((width-s.button_w)/2,185)
    if type(r.ImGui_Button)=='function' and r.ImGui_Button(ctx,'Close##startup_cancel',s.button_w,26) then
      if state then state.open=false end
    end
  end
  return true
end
return M
