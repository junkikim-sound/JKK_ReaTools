-- @noindex
-- Shared frameless header for persistent auxiliary windows and dialogs.
-- This changes neither the saved window size nor the user's content widths.
local M={}
local shared_chrome
do
  local here=(debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
  local ok,module=pcall(dofile,here..'../../../JKK_Shared/Modules/JKK_WindowChrome.lua')
  if ok then shared_chrome=module end
end
function M.flags(extra)
  local r=reaper
  local flags=extra or 0
  for _,name in ipairs({'ImGui_WindowFlags_NoTitleBar','ImGui_WindowFlags_NoCollapse',
      'ImGui_WindowFlags_NoDocking'}) do
    if type(r[name])=='function' then flags=flags | r[name]() end
  end
  return flags
end
function M.begin_modal(ctx,id,flags)
  local r=reaper
  if not r.ImGui_IsPopupOpen(ctx,id) then r.ImGui_OpenPopup(ctx,id) end
  return r.ImGui_BeginPopupModal(ctx,id,nil,M.flags(flags))
end

function M.end_modal(ctx,closing)
  if closing then reaper.ImGui_CloseCurrentPopup(ctx) end
  reaper.ImGui_EndPopup(ctx)
end

-- Every auxiliary header shares the exact accent-text style of the main
-- JKK MEDIA BROWSER title. The fourth argument is optional for older callers.
function M.header(ctx,title,id,state)
  local r=reaper
  local start_x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or nil
  local available=type(r.ImGui_GetContentRegionAvail)=='function'
    and select(1,r.ImGui_GetContentRegionAvail(ctx)) or nil
  local height=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
  if shared_chrome and shared_chrome.center_on_double_click and available then
    local x,y=r.ImGui_GetCursorScreenPos(ctx)
    shared_chrome.center_on_double_click(ctx,x,y,math.max(0,available-height),height)
  end
  if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  local theme=state and state.theme
  local accent=theme and type(theme.PushText)=='function' and
    type(theme.PopText)=='function'
  if accent then theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,tostring(title or ''):upper())
  if accent then theme.PopText(ctx) end
  if r.ImGui_SameLine then r.ImGui_SameLine(ctx,0,0) end
  local width=height
  if start_x and available and r.ImGui_SetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,start_x+math.max(0,available-width))
  end
  local close_x,close_y
  if type(r.ImGui_GetCursorScreenPos)=='function' then
    close_x,close_y=r.ImGui_GetCursorScreenPos(ctx)
  end
  -- Match the main browser's unlabeled square X control.
  local shared_close=shared_chrome and type(shared_chrome.close_button)=='function'
  local pressed
  if shared_close then pressed=shared_chrome.close_button(ctx,'##jkk_aux_close_'..tostring(id),width,height)
  else pressed=r.ImGui_Button(ctx,'##jkk_aux_close_'..tostring(id),width,height) end
  if not shared_close and close_x and type(r.ImGui_GetWindowDrawList)=='function'
      and type(r.ImGui_DrawList_AddLine)=='function' then
    local dl=r.ImGui_GetWindowDrawList(ctx)
    local cx,cy=close_x+width*.5,close_y+height*.5
    local text=0xEEEEEEFF
    r.ImGui_DrawList_AddLine(dl,cx-5,cy-5,cx+5,cy+5,text,1.7)
    r.ImGui_DrawList_AddLine(dl,cx+5,cy-5,cx-5,cy+5,text,1.7)
  end
  if r.ImGui_Separator then r.ImGui_Separator(ctx) end
  return pressed
end
return M
