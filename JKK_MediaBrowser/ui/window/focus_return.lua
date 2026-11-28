-- @noindex
-- Event-based, one-shot focus return for the MAIN JKK browser on Windows.
--  (1) JKK main -> external app -> REAPER main: restore JKK main once.
--  (2) Closing a JKK auxiliary: restore JKK main once.
--  (3) Clicking REAPER/Arrange directly: never take focus back.
-- No native window enumeration or Z-order changes in the per-frame poll.
local M={}

local AUX={
  {kind='settings',title='Settings',flag='settings_window_open'},
  {kind='db_editor',title='Edit & Rescan',flag='db_edit_window_open'},
  {kind='db_update',title='Update DB',flag='db_update_window_open'},
  {kind='shortcuts',title='Keyboard Shortcuts',flag='shortcuts_window_open'},
}
local KINDS={browser={kind='browser',title='JKK MEDIA BROWSER'}}
for _,info in ipairs(AUX) do KINDS[info.kind]=info end
local TRANSIENT={'shortcut_capture','favorite_delete_id','collection_delete_id',
  'db_edit_confirm','rename_kind','rename_profile_kind','folder_search_alias_edit'}

local function safe(r,key,...)
  if type(r[key])~='function' then return nil end
  local ok,value=pcall(r[key],...)
  if ok then return value end
end
local function transient(state)
  for _,key in ipairs(TRANSIENT) do if state[key] then return true end end
  return false
end
local function windows(r)
  return type(r.GetOS)=='function' and tostring(r.GetOS()):match('^Win')~=nil
end
local function clock(r)
  return safe(r,'time_precise') or os.clock()
end
local function alive(r,hwnd)
  if not hwnd then return false end
  if type(r.JS_Window_IsWindow)=='function' and safe(r,'JS_Window_IsWindow',hwnd)==false then return false end
  if type(r.JS_Window_IsVisible)=='function' and safe(r,'JS_Window_IsVisible',hwnd)==false then return false end
  return true
end
local function title_matches(title,want)
  return type(title)=='string' and (title==want or title:sub(1,#want+2)==want..'##')
end
local function main(r) return safe(r,'GetMainHwnd') end
local function foreground(r) return safe(r,'JS_Window_GetForeground') end
local function mouse_pressed(r)
  local mask=safe(r,'JS_Mouse_GetState',3)
  return type(mask)=='number' and (mask & 3)~=0
end
local function browser_hwnd(state,r,lookup)
  local cached=state._jkk_focus_browser_hwnd
  if alive(r,cached) then return cached end
  state._jkk_focus_browser_hwnd=nil
  if not lookup then return nil end
  local hwnd=safe(r,'JS_Window_Find','JKK MEDIA BROWSER',true)
  if alive(r,hwnd) then
    state._jkk_focus_browser_hwnd=hwnd
    return hwnd
  end
  -- ReaImGui native titles may differ across versions; an observed, focused
  -- browser HWND is preferable to guessing another window's native handle.
  local observed=state._jkk_focus_last_seen
  if observed and observed.kind=='browser' and alive(r,observed.hwnd) and
      title_matches(safe(r,'JS_Window_GetTitle',observed.hwnd),'JKK MEDIA BROWSER') then
    state._jkk_focus_browser_hwnd=observed.hwnd
    return observed.hwnd
  end
end
local function owned_by_reaper(r,hwnd,reaper_main)
  if not reaper_main or not hwnd then return false end
  if safe(r,'JS_Window_GetRoot',hwnd)==reaper_main then return true end
  local current=hwnd
  for _=1,12 do
    local owner=safe(r,'JS_Window_GetRelated',current,'OWNER')
    if not owner or owner==current then break end
    if owner==reaper_main or safe(r,'JS_Window_GetRoot',owner)==reaper_main then return true end
    current=owner
  end
  return false
end
local function foreground_kind(state,r,fg,reaper_main)
  if not fg then return 'unknown' end
  if fg==reaper_main then return 'reaper_main' end
  local browser=browser_hwnd(state,r,false)
  if fg==browser then return 'browser' end
  local title=safe(r,'JS_Window_GetTitle',fg)
  if title_matches(title,'JKK MEDIA BROWSER') then
    state._jkk_focus_browser_hwnd=fg
    return 'browser'
  end
  for _,info in ipairs(AUX) do
    if state[info.flag] and title_matches(title,info.title) then return info.kind end
  end
  if owned_by_reaper(r,fg,reaper_main) then return 'reaper_child' end
  return 'external'
end
local function clear_alt(state)
  state._jkk_focus_return=nil
  state._jkk_focus_return_browser_imgui=nil
  -- Clear fields from older focus implementations, if present.
  state._jkk_focus_return_imgui=nil
  state._jkk_focus_return_imgui_hwnd=nil
end
local function queue_imgui(state,r)
  -- This only causes ImGui_SetNextWindowFocus AFTER the OS already reports
  -- that the JKK main owns foreground. Never issue a second native activation.
  state._jkk_focus_return_browser_imgui={until_time=clock(r)+0.35}
end

function M.reset(state)
  clear_alt(state)
  state._jkk_focus_main_after_close=nil
  state._jkk_focus_observed=nil
  state._jkk_focus_last_seen=nil
  state._jkk_focus_browser_hwnd=nil
end

function M.capture_aux_close(state,r)
  if not state or not state.open or not state._startup_ready then return nil end
  local flags={}
  local any=false
  for _,info in ipairs(AUX) do
    if state[info.flag]==true then flags[info.kind]=true;any=true end
  end
  if not any then return nil end
  return {flags=flags,active=state._jkk_focus_last_seen}
end

-- Called inside the native ImGui Begin() window, without JS_Window_Find().
function M.observe_window(state,r,ctx,kind)
  local info=KINDS[kind]
  if not info or not state or not state.open or
      (info.flag and state[info.flag]~=true) or
      type(r.ImGui_IsWindowFocused)~='function' then return false end
  local focus_flags=safe(r,'ImGui_FocusedFlags_RootAndChildWindows') or 0
  if not safe(r,'ImGui_IsWindowFocused',ctx,focus_flags) then return false end
  local fg=foreground(r)
  if not fg or fg==main(r) then return false end
  local title=safe(r,'JS_Window_GetTitle',fg)
  if not title_matches(title,info.title) then return false end
  if kind=='browser' then state._jkk_focus_browser_hwnd=fg end
  local entry={kind=kind,hwnd=fg,source='imgui'}
  state._jkk_focus_observed=entry
  state._jkk_focus_last_seen=entry
  return true
end

function M.note_aux_closed(state,snapshot,r)
  r=r or reaper or {}
  if not state or not state.open or not snapshot or transient(state) then return false end
  local closed=nil
  local active=snapshot.active
  if active and snapshot.flags[active.kind] then
    local info=KINDS[active.kind]
    if info and state[info.flag]~=true then closed=info end
  end
  if not closed then
    for _,info in ipairs(AUX) do
      if snapshot.flags[info.kind] and state[info.flag]~=true then closed=info;break end
    end
  end
  if not closed then return false end
  local fg=foreground(r)
  local closing_hwnd=fg and title_matches(safe(r,'JS_Window_GetTitle',fg),closed.title) and fg or nil
  if not closing_hwnd and active and active.kind==closed.kind then closing_hwnd=active.hwnd end
  -- The window may still be OS foreground for one frame after ImGui closed it.
  -- Treat THAT exact closing HWND as a safe return origin, not as an external app.
  state._jkk_focus_main_after_close={flag=closed.flag,kind=closed.kind,
    hwnd=closing_hwnd,expires=clock(r)+0.75}
  state._jkk_focus_observed=nil
  state._jkk_focus_last_seen=nil
  clear_alt(state)
  return true
end

function M.consume_main_close_focus(state,r)
  r=r or reaper or {}
  local pending=state and state._jkk_focus_main_after_close
  if not pending then return false end
  if clock(r)>pending.expires or not state.open or not state._startup_ready or
      state.setup_required or state[pending.flag]==true or
      not windows(r) or transient(state) then
    state._jkk_focus_main_after_close=nil
    return false
  end
  local fg=foreground(r)
  local reaper_main=main(r)
  local kind=foreground_kind(state,r,fg,reaper_main)
  local info=KINDS[pending.kind]
  local closing=fg and ((pending.hwnd and fg==pending.hwnd) or
    (not pending.hwnd and info and title_matches(safe(r,'JS_Window_GetTitle',fg),info.title)))
  -- A closed child still owning OS foreground is NOT an unrelated external app.
  if kind~='reaper_main' and kind~='browser' and not closing then
    state._jkk_focus_main_after_close=nil
    return false
  end
  state._jkk_focus_main_after_close=nil -- native attempt is one-shot
  if kind=='browser' then return true end
  local browser=browser_hwnd(state,r,true)
  if not browser then return false end
  if foreground(r)~=fg then return false end -- never race another user focus change
  local ok,result=pcall(r.JS_Window_SetForeground,browser)
  if not ok or result==false then return false end
  if foreground(r)==browser then return true end
  queue_imgui(state,r)
  return false
end

-- Persistent children are never automatically refocused after Alt+Tab.
function M.consume_imgui_focus(state,r,kind) return false end

-- Explicit Source Reveal is different from automatic Alt+Tab return: the
-- user *asked* REAPER to activate JKK. Do not poll for focus every frame;
-- only process this bounded, one-shot request and never steal it after the
-- user has switched to an unrelated application or held a mouse button.
function M.consume_source_reveal_focus(state,r)
  r=r or reaper or {}
  local pending=state and state._source_reveal_focus_pending
  if not pending then return false end
  if not state.open or not state._startup_ready or state.setup_required then return false end
  if pending==true then
    pending={deadline=clock(r)+1.0}
    state._source_reveal_focus_pending=pending
  end
  if clock(r)>pending.deadline or mouse_pressed(r) then
    state._source_reveal_focus_pending=nil
    return false
  end
  if windows(r) and type(r.JS_Window_SetForeground)=='function' then
    local fg=foreground(r)
    local reaper_main=main(r)
    if fg and reaper_main and fg~=reaper_main then
      local kind=foreground_kind(state,r,fg,reaper_main)
      if kind~='browser' and kind~='reaper_child' then
        state._source_reveal_focus_pending=nil
        return false
      end
    end
    local browser=browser_hwnd(state,r,true)
    if not browser then return false end -- native viewport may appear next frame
    local ok=pcall(r.JS_Window_SetForeground,browser)
    if not ok then
      state._source_reveal_focus_pending=nil
      return false
    end
    if type(r.JS_Window_SetFocus)=='function' then
      pcall(r.JS_Window_SetFocus,browser)
    end
    -- A native activation can settle one frame later. Keep the request only
    -- until foreground ownership is observed (or the short deadline expires).
    if foreground(r)==browser then state._source_reveal_focus_pending=nil end
    return true -- also focus the ImGui window (Space should reach JKK)
  end
  -- ReaImGui's logical focus fallback is safe, but transferring *OS* focus
  -- on Windows requires the optional js_ReaScriptAPI extension.
  state._source_reveal_focus_pending=nil
  return true
end

function M.consume_browser_imgui(state,r)
  local pending=state and state._jkk_focus_return_browser_imgui
  if not pending then return false end
  r=r or reaper or {}
  local until_time=type(pending)=='table' and pending.until_time or clock(r)
  if not state.open or clock(r)>until_time then
    state._jkk_focus_return_browser_imgui=nil
    return false
  end
  local browser=browser_hwnd(state,r,false)
  local fg=foreground(r)
  if browser and fg==browser then
    state._jkk_focus_return_browser_imgui=nil
    return true
  end
  -- Do not override a click in Arrange or an activation of another dialog.
  if fg~=main(r) or mouse_pressed(r) then
    state._jkk_focus_return_browser_imgui=nil
  end
  return false
end

function M.tick(state,r)
  r=r or reaper or {}
  if not state or not state.open or not state._startup_ready or state.setup_required or
     not state.layout_profiles or state.layout_profiles.restore_jkk_focus_on_return~=true or
     not windows(r) or transient(state) or
     type(r.JS_Window_GetForeground)~='function' or
     type(r.JS_Window_SetForeground)~='function' or
     type(r.GetMainHwnd)~='function' then
    if state then clear_alt(state) end
    return false
  end

  local fg=foreground(r)
  local reaper_main=main(r)
  if not fg or not reaper_main then clear_alt(state);return false end
  local kind=foreground_kind(state,r,fg,reaper_main)
  local f=state._jkk_focus_return or {last=nil,armed=false}
  state._jkk_focus_return=f
  local now=clock(r)
  local mouse=mouse_pressed(r)

  if kind=='browser' then
    f.last='browser';f.armed=false;f.external_at=nil
    f.main_handoff_until=nil
    return false
  end
  if KINDS[kind] and kind~='browser' then
    -- Settings/DB/Shortcuts are explicitly NOT an Alt+Tab restore origin.
    f.last='aux';f.armed=false;f.external_at=nil
    f.main_handoff_until=nil
    return false
  end
  if kind=='external' then
    -- A very brief REAPER-main handoff can occur while Windows is switching
    -- from JKK to another program. Do not lose the JKK origin in that case.
    if f.last=='browser' or (f.last=='reaper' and f.main_handoff_until and
        now<=f.main_handoff_until) then
      f.armed=true
      f.external_at=now
    end
    f.last='external';f.main_handoff_until=nil
    return false
  end

  local should_restore=(kind=='reaper_main' and f.last=='external' and f.armed)
  -- Clicking Arrange is an explicit choice; with no external transition it is
  -- never eligible. A mouse-held external->REAPER transition is also excluded.
  if f.last=='browser' and kind=='reaper_main' and not mouse then
    f.main_handoff_until=now+0.15
  elseif kind~='reaper_main' or mouse then
    f.main_handoff_until=nil
  end
  f.last='reaper';f.armed=false;f.external_at=nil
  if not should_restore or mouse then return false end
  if foreground(r)~=reaper_main then return false end
  local browser=browser_hwnd(state,r,true)
  if not browser then return false end
  if foreground(r)~=reaper_main or mouse_pressed(r) then return false end
  local ok,result=pcall(r.JS_Window_SetForeground,browser)
  if not ok or result==false then return false end
  queue_imgui(state,r)
  return foreground(r)==browser
end
return M
