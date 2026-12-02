-- @noindex
local M={}
local CHECK_INTERVAL=0.10
local POSITION_FLAGS='NOMOVE NOSIZE NOACTIVATE NOOWNERZORDER'

local function owned_by_main(r,hwnd,main,browser)
  for _=1,16 do
    local owner=r.JS_Window_GetRelated(hwnd,'OWNER')
    if not owner or owner==browser or owner==hwnd then return false end
    if owner==main then return true end
    hwnd=owner
  end
  return false
end

function M.tick(state,r)
  if not state.open or not state._startup_ready or state.setup_required or state.docked then
    state._floating_window_layer=nil
    return
  end
  if not (r.GetOS and r.GetOS():match('^Win') and r.GetMainHwnd
    and r.JS_Window_Find and r.JS_Window_IsVisible and r.JS_Window_GetForeground
    and r.JS_Window_GetRelated and r.JS_Window_SetPosition) then return end

  local layer=state._floating_window_layer
  if not layer then
    layer={}
    state._floating_window_layer=layer
  end
  local foreground=r.JS_Window_GetForeground()
  local now=r.time_precise and r.time_precise() or os.clock()
  local mouse=foreground==layer.browser and r.JS_Mouse_GetState and r.JS_Mouse_GetState(3)
  if foreground==layer.foreground and mouse==layer.mouse and now<(layer.next_check or 0) then return end
  layer.foreground,layer.mouse,layer.next_check=foreground,mouse,now+CHECK_INTERVAL

  local main=r.GetMainHwnd()
  if not main or not foreground then return end
  local browser=layer.browser
  if not browser or not r.JS_Window_IsVisible(browser) then
    browser=r.JS_Window_Find('JKK MEDIA BROWSER',true)
    if not browser or browser==main or not r.JS_Window_IsVisible(browser) then return end
    layer.browser=browser
  end
  if foreground~=browser and foreground~=main
    and not owned_by_main(r,foreground,main,browser) then return end

  -- Only consider windows between the browser and REAPER's main window.
  -- A click on Arrange can still leave the browser behind the main window.
  local current,lowest=browser,nil
  for _=1,256 do
    current=r.JS_Window_GetRelated(current,'NEXT')
    if not current or current==browser then return end
    if current==main then
      if lowest then
        -- js_ReaScriptAPI accepts a stringified HWND as the insert-after target.
        r.JS_Window_SetPosition(browser,0,0,0,0,tostring(lowest),POSITION_FLAGS)
      end
      return
    end
    if r.JS_Window_IsVisible(current) and owned_by_main(r,current,main,browser) then
      lowest=current
    end
  end
end

return M
