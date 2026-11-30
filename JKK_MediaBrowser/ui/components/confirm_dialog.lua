-- @noindex
-- Shared layout and keyboard controls for confirmation dialogs.
local WindowChrome=require('ui.window.chrome')
local M={}
local WIDTH,HEIGHT=360,130
local function is_pressed(ctx,func)
  local r=reaper
  if type(r.ImGui_IsKeyPressed)~='function' or type(r[func])~='function' then return false end
  return r.ImGui_IsKeyPressed(ctx,r[func](),false)==true
end
function M.keyboard(ctx,focused)
  if not focused then return nil end
  if is_pressed(ctx,'ImGui_Key_Escape') then return 'cancel' end
  if is_pressed(ctx,'ImGui_Key_Enter') or is_pressed(ctx,'ImGui_Key_KeypadEnter') then return 'confirm' end
  return nil
end
local function center(ctx,width)
  local r=reaper
  if type(r.ImGui_GetContentRegionAvail)=='function' and
      type(r.ImGui_GetCursorPosX)=='function' and type(r.ImGui_SetCursorPosX)=='function' then
    local available=r.ImGui_GetContentRegionAvail(ctx)
    if available>width then r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(available-width)/2) end
  end
end
local function centered(ctx,message,disabled)
  local r=reaper
  if r.ImGui_CalcTextSize then center(ctx,(r.ImGui_CalcTextSize(ctx,message))) end
  if disabled then r.ImGui_TextDisabled(ctx,message) else r.ImGui_Text(ctx,message) end
end
M.center=center
-- Measure before drawing so the whole body is centered on its first frame.
function M.lines(ctx,message,width)
  local r=reaper
  local out,line={},''
  for paragraph in (tostring(message or '')..'\n'):gmatch('(.-)\n') do
    line=''
    for char in paragraph:gmatch(utf8.charpattern) do
      if line~='' and r.ImGui_CalcTextSize(ctx,line..char)>width then
        local before,after=line:match('^(.*)%s+([^%s]*)$')
        if before and before~='' then out[#out+1]=before;line=after..char
        else out[#out+1]=line;line=char end
      else line=line..char end
    end
    out[#out+1]=line
  end
  return out
end
function M.body_start(ctx,height)
  local r=reaper
  local _,avail=r.ImGui_GetContentRegionAvail(ctx)
  r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+math.max(0,(avail-height)/2))
end
function M.text_lines(ctx,lines,disabled)
  local r=reaper
  local x,y=r.ImGui_GetCursorPosX(ctx),r.ImGui_GetCursorPosY(ctx)
  local lh=r.ImGui_GetTextLineHeight(ctx)
  for i,line in ipairs(lines) do
    r.ImGui_SetCursorPosX(ctx,x)
    r.ImGui_SetCursorPosY(ctx,y+(i-1)*lh)
    centered(ctx,line,disabled)
  end
  r.ImGui_SetCursorPosX(ctx,x)
  r.ImGui_SetCursorPosY(ctx,y+#lines*lh)
end
function M.draw(ctx,state,opts)
  local r=reaper
  local id=assert(opts.id)
  if type(r.ImGui_SetNextWindowSize)=='function' then
    local appearing=type(r.ImGui_Cond_Appearing)=='function' and r.ImGui_Cond_Appearing() or 0
    r.ImGui_SetNextWindowSize(ctx,WIDTH,HEIGHT,appearing)
  end
  if type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
    r.ImGui_SetNextWindowSizeConstraints(ctx,WIDTH,HEIGHT,WIDTH,HEIGHT)
  end
  local no_resize=type(r.ImGui_WindowFlags_NoResize)=='function' and r.ImGui_WindowFlags_NoResize() or 0
  local visible=WindowChrome.begin_modal(ctx,opts.title..'##'..id,no_resize)
  local action=nil
  if visible then
    local close=WindowChrome.header(ctx,opts.title,id,state)
    local submitted
    if opts.draw_body then
      submitted=opts.draw_body(ctx,center)
    else
      local width=r.ImGui_GetContentRegionAvail(ctx)
      local question=M.lines(ctx,opts.question,width-24)
      local note=opts.note and M.lines(ctx,opts.note,width-24) or nil
      local lh=r.ImGui_GetTextLineHeight(ctx)
      M.body_start(ctx,#question*lh+(note and (#note*lh+6) or 0)+10+32)
      M.text_lines(ctx,question,false)
      if note then
        r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+6)
        M.text_lines(ctx,note,true)
      end
    end
    if opts.draw_body and opts.note then centered(ctx,opts.note,true) end
    r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+10)
    center(ctx,212)
    local styled=state.theme and type(state.theme.PushButton)=='function' and
      pcall(state.theme.PushButton,ctx,'confirm')
    local pressed_confirm=r.ImGui_Button(ctx,(opts.action_label or 'Delete')..'##'..id,102,32)
    if styled then pcall(state.theme.PopButton,ctx) end
    r.ImGui_SameLine(ctx,0,8)
    local pressed_cancel=r.ImGui_Button(ctx,'Cancel##'..id,102,32)
    local focused=(type(r.ImGui_IsWindowFocused)~='function') or
      r.ImGui_IsWindowFocused(ctx,type(r.ImGui_FocusedFlags_RootAndChildWindows)=='function' and
        r.ImGui_FocusedFlags_RootAndChildWindows() or 0)
    action=M.keyboard(ctx,focused)
    if pressed_cancel or close then action='cancel'
    elseif action~='cancel' and (pressed_confirm or submitted) then action='confirm' end
    if action=='confirm' and opts.on_submit and not opts.on_submit() then action=nil end
    WindowChrome.end_modal(ctx,action~=nil)
  end
  if action=='confirm' and opts.on_delete then opts.on_delete()
  elseif action=='cancel' then opts.on_cancel() end
  return action
end
return M
