-- @noindex
-- Phase 6 first-session loading presentation. EDIT THIS FILE to customize
-- placement, typography, logo slot, progress and control spacing.
-- No extra ImGui window/context, image resource, blocking layout or timers.
local M={}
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
  -- Logo mounting slot: deliberately image-free until a user-owned logo is
  -- selected. Replace this placeholder with a DrawList image if desired.
  pos((width-s.logo_w)/2,0)
  if type(r.ImGui_Dummy)=='function' then
    local px,py
    if type(r.ImGui_GetCursorScreenPos)=='function' then px,py=r.ImGui_GetCursorScreenPos(ctx) end
    r.ImGui_Dummy(ctx,s.logo_w,s.logo_h)
    if type(r.ImGui_GetWindowDrawList)=='function' and type(r.ImGui_DrawList_AddRect)=='function'
       and type(px)=='number' and type(py)=='number' then
      local list=r.ImGui_GetWindowDrawList(ctx)
      r.ImGui_DrawList_AddRect(list,px,py,px+s.logo_w,py+s.logo_h,0x77777766,8,0,1)
      if type(r.ImGui_DrawList_AddText)=='function' then
        r.ImGui_DrawList_AddText(list,px+s.logo_w/2-17,py+s.logo_h/2-6,0x888888BB,'LOGO')
      end
    end
  else
    r.ImGui_TextDisabled(ctx,'[ LOGO ]')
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
