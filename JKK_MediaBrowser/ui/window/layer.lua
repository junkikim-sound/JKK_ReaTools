-- @noindex
-- Keep independently opened JKK editor windows above the browser when the
-- browser itself is newly raised.  Never scan native windows or change Z-order
-- continuously while a Settings/DB window is open.
local M={}
local AUX_WINDOWS={
  {open='settings_window_open',title='Settings'},
  {open='db_edit_window_open',title='Edit & Rescan'},
}

local function is_above(r,a,b)
  if type(r.JS_Window_GetRelated)~='function' then return nil end
  local current=a
  for _=1,100 do
    current=r.JS_Window_GetRelated(current,'NEXT')
    if not current or current==a then return false end
    if current==b then return true end
  end
  return false
end

function M.keep_above_browser(state)
  local r=reaper
  if not state then return false end
  local signature=(state.settings_window_open and 'S' or '')..
    (state.db_edit_window_open and 'D' or '')
  if signature=='' then
    state._aux_layer_last_browser_foreground=false
    state._aux_layer_open_signature=''
    return false
  end
  if type(r.JS_Window_GetForeground)~='function' then return false end
  local foreground=r.JS_Window_GetForeground()
  local title=foreground and type(r.JS_Window_GetTitle)=='function' and r.JS_Window_GetTitle(foreground)
  local browser_focused=(title=='JKK MEDIA BROWSER' or title=='JKK MEDIA BROWSER##jkk')
  local was_browser=state._aux_layer_last_browser_foreground==true
  local old_sig=state._aux_layer_open_signature
  state._aux_layer_last_browser_foreground=browser_focused
  state._aux_layer_open_signature=signature
  -- Opening Settings is not a reason to enumerate OS windows.  The native
  -- window is naturally placed above its creator.  Only respond if a user
  -- later raises the browser while an auxiliary remains open.
  if not browser_focused or was_browser or old_sig~=signature then return false end
  if type(r.JS_Window_Find)~='function' or type(r.JS_Window_SetZOrder)~='function' then return false end
  local browser=foreground
  local wins={}
  for _,info in ipairs(AUX_WINDOWS) do
    if state[info.open] then
      local hwnd=r.JS_Window_Find(info.title,true)
      if hwnd and hwnd~=browser then wins[#wins+1]=hwnd end
    end
  end
  if #wins==0 then return false end
  local lowest=wins[1]
  for i=2,#wins do
    if is_above(r,lowest,wins[i])==true then lowest=wins[i] end
  end
  local ok,result=pcall(r.JS_Window_SetZOrder,browser,'INSERT_AFTER',lowest)
  return ok and result==true
end
return M
