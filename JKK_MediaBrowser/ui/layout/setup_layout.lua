-- @noindex
-- First-run setup window: dimensions, layout and monitor-centering.
-- All editable setup window constants are here. The main browser split sizes
-- are in ui/app.lua (left_width/right_width) and user_data/layout_presets.lua.
local M={}
M.STYLE={
  width=690,                 -- initial setup window width (pixels)
  min_width=540,            -- lower bound on small displays
  step1_min_height=190,     -- compact first-frame fallback for zero/one DB
  step1_height_extra=128,   -- first-frame header/buttons/padding estimate
  step2_height=451,         -- compact first-frame metadata screen
  footer_bottom_padding=8, -- EXACT target gap under the last wizard button
  import_row_height=34,     -- pixels per native DB item
  import_table_min_height=58,
  import_table_max_height=206,
  import_table_extra=12,
  step1_content_extra=48,  -- step title, explanatory text, status area
  step2_content_height=365,
  status_extra=22,
  border=14,                -- work-area spacing, when monitor is small
}
local function finite(v)
  return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge
end
local function clamp(x,low,high)
  return math.max(low,math.min(high,x))
end
local function valid_monitor(w)
  return type(w)=='table' and finite(w.x) and finite(w.y) and
    finite(w.w) and finite(w.h) and w.w>200 and w.h>200
end
function M.import_table_height(count)
  local s=M.STYLE
  count=math.max(1,math.floor(tonumber(count) or 0))
  return clamp(count*s.import_row_height+s.import_table_extra,
    s.import_table_min_height,s.import_table_max_height)
end
function M.content_height(step,count,status)
  local s=M.STYLE
  if step==2 then return s.step2_content_height end
  local error_extra=(type(status)=='string' and status~='') and s.status_extra or 0
  return M.import_table_height(count)+s.step1_content_extra+error_extra
end
-- Capture the actual bottom of the last footer button, in parent-window
-- coordinates. On the next ImGui frame the fixed, centered window is fitted
-- to that position + an editable 8px padding. This avoids guessing how much
-- space variable font sizes, DPI and ReaImGui item spacing require.
function M.remember_footer(state,step,count,status,cursor_y)
  if not state or not state.db_int or not finite(cursor_y) or cursor_y<120 then return end
  local h=math.ceil(cursor_y+M.STYLE.footer_bottom_padding)
  state.db_int._wizard_measured={step=step,count=count or 0,status=status or '',
    height=clamp(h,160,900)}
end
function M.window_size(step,count,status,measured)
  local s=M.STYLE
  local height=step==2 and s.step2_height or
    math.max(s.step1_min_height,M.import_table_height(count)+s.step1_height_extra+
      ((type(status)=='string' and status~='') and s.status_extra or 0))
  if type(measured)=='table' and measured.step==step and
     measured.count==(count or 0) and measured.status==(status or '') and
     finite(measured.height) then
    height=measured.height
  end
  return s.width,height
end
local function mouse_monitor(ctx,r)
  -- Native REAPER work area -> ImGui coordinates; only when conversion exists.
  if type(r.GetMousePosition)~='function' or
      type(r.my_getViewport)~='function' or
      type(r.ImGui_PointConvertNative)~='function' then return nil end
  local ok,mx,my=pcall(r.GetMousePosition)
  if not ok or not finite(mx) or not finite(my) then return nil end
  local hit,l,t,right,bottom=pcall(r.my_getViewport,mx,my,mx+1,my+1,mx,my,mx+1,my+1,true)
  if not hit or not (finite(l) and finite(t) and finite(right) and finite(bottom))
      or right<=l or bottom<=t then return nil end
  local ok1,ax,ay=pcall(r.ImGui_PointConvertNative,ctx,l,t,false)
  local ok2,bx,by=pcall(r.ImGui_PointConvertNative,ctx,right,bottom,false)
  if ok1 and ok2 and finite(ax) and finite(ay) and finite(bx) and finite(by) then
    return {x=math.min(ax,bx),y=math.min(ay,by),w=math.abs(bx-ax),h=math.abs(by-ay)}
  end
end
function M.monitor(ctx,r,state,viewport_safe)
  -- Pin the setup wizard to the SAME monitor selected for the splash.
  -- Even if the pointer moves, the monitor work rectangle never changes
  -- during this setup. Keep the pin when advancing Step 1 -> Step 2.
  local work=state and state._jkk_setup_monitor_work
  if not valid_monitor(work) then work=state and state._jkk_initial_monitor_work end
  if not valid_monitor(work) then work=state and state.window_monitor_work end
  if not valid_monitor(work) and viewport_safe then
    work=viewport_safe.rect(r,ctx,'main','work','ui/layout/setup_layout.lua:main')
  end
  if not valid_monitor(work) then work=mouse_monitor(ctx,r) end
  if valid_monitor(work) then
    if state and not valid_monitor(state._jkk_setup_monitor_work) then
      state._jkk_setup_monitor_work={x=work.x,y=work.y,w=work.w,h=work.h}
    end
    return state and state._jkk_setup_monitor_work or work
  end
  return nil
end
function M.geometry(ctx,r,state,w,h,viewport_safe)
  local s=M.STYLE
  local monitor=M.monitor(ctx,r,state,viewport_safe)
  w,h=tonumber(w) or s.width,tonumber(h) or s.step1_min_height
  if not monitor then return {w=w,h=h,centered=false} end
  local gap=s.border
  local effective_w=math.max(100,math.min(w,monitor.w-gap*2))
  local effective_h=math.max(100,math.min(h,monitor.h-gap*2))
  return {x=monitor.x+math.floor((monitor.w-effective_w)/2),
    y=monitor.y+math.floor((monitor.h-effective_h)/2),
    w=effective_w,h=effective_h,centered=true}
end
function M.prepare(ctx,r,state,w,h,viewport_safe)
  local g=M.geometry(ctx,r,state,w,h,viewport_safe)
  local always=type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0
  if type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,g.w,g.h,always)
  end
  if g.centered and type(r.ImGui_SetNextWindowPos)=='function' then
    r.ImGui_SetNextWindowPos(ctx,g.x,g.y,always)
  end
  if type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
    r.ImGui_SetNextWindowSizeConstraints(ctx,g.w,g.h,g.w,g.h)
  end
  return g
end
function M.flags(r)
  local mask=0
  for _,name in ipairs({'ImGui_WindowFlags_NoResize','ImGui_WindowFlags_NoMove',
      'ImGui_WindowFlags_NoDocking','ImGui_WindowFlags_NoSavedSettings'}) do
    if type(r[name])=='function' then mask=mask | r[name]() end
  end
  return mask
end
return M
