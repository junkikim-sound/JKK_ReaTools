-- @noindex
-- JKK Media Browser: Top navigation panel (Top layout) and the Navigation
-- Layout menu button.
--
--   Database Source (shared by all tabs)
--   [Folders] [Favorites] [Collections] [History]            [▲/▼]
--   active tab content (Folders = Breadcrumb + Miller Columns)
--   ───── splitter (drag = height, double-click = collapse) ─────
--   Search Results (the existing center panel, unchanged)
--
-- Switching tabs, collapsing/expanding and resizing are UI-only: they never
-- run a search, query the database or touch preview playback. Inactive tabs
-- and a collapsed panel are not rendered at all.
local NavLayout=require('ui.navigation.nav_layout')
local MillerView=require('ui.navigation.miller_view')
local DisplaySettings=require('ui.layout.display_settings')
local Splitter=require('ui.components.splitter')
local Palette=require('ui.theme.theme_palette')
local Icons=require('ui.media.icons')
local M={}

local PANEL_PADDING=4 -- same inset as the other panels (ui/app.lua)
local SPLITTER_ID='##top_nav_splitter'

local function left_panel() return require('ui.panels.left') end

function M.nav(state)
  state.nav=state.nav or {}
  local nav=state.nav
  if not nav.tabs then
    nav.tabs={favorites={y=0},collections={y=0},history={y=0}}
    for _,rec in pairs(nav.tabs) do rec.last_frame=-10 end
  end
  return nav
end

function M.header_estimate(ctx)
  local r=reaper
  local fh=type(r.ImGui_GetFrameHeightWithSpacing)=='function' and r.ImGui_GetFrameHeightWithSpacing(ctx)
    or ((type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 24)+4)
  return 2*(tonumber(fh) or 28)+2*PANEL_PADDING+4
end

function M.select_tab(state,key)
  local cfg=state.layout_profiles
  local changed=false
  if cfg.top_navigation_active_tab~=key then cfg.top_navigation_active_tab=key;changed=true end
  -- Clicking a tab of a collapsed panel opens it (9.5). Not a search.
  if cfg.top_navigation_collapsed==true then cfg.top_navigation_collapsed=false;changed=true end
  if key~='folders' then state._nav_folders_focus=false end
  if changed and type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  return changed
end

function M.set_collapsed(state,collapsed)
  local cfg=state.layout_profiles
  collapsed=collapsed==true
  local nav=M.nav(state)
  nav.drag_h=nil
  if state._splitter_drag_previous then state._splitter_drag_previous[SPLITTER_ID]=nil end
  if collapsed then state._nav_folders_focus=false end
  if (cfg.top_navigation_collapsed==true)==collapsed then return false end
  cfg.top_navigation_collapsed=collapsed
  if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  return true
end

local TAB_GAP,CHEVRON_W,ROW_GAP=2,28,12
local function frame_pad_x(ctx)
  local r=reaper
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_FramePadding)=='function' then
    return tonumber((r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_FramePadding()))) or 4
  end
  return 4
end
local function text_w(ctx,text)
  return tonumber((reaper.ImGui_CalcTextSize(ctx,text))) or #text*7
end
-- Width of the four tab buttons + the collapse button.
local function tabs_width(ctx)
  local fp=frame_pad_x(ctx)
  local w=0
  for i,key in ipairs(NavLayout.TABS) do
    w=w+text_w(ctx,NavLayout.TAB_LABELS[key])+2*fp+(i>1 and TAB_GAP or 0)
  end
  return w+8+CHEVRON_W
end

-- The tabs are RIGHT-aligned, directly left of the collapse button.
-- save_label: optional background-save status shown left of the tabs when
-- there is room (it no longer has a row of its own).
local function draw_tabs(ctx,state,cfg,save_label)
  local r=reaper
  local pal=Palette.get(state)
  local h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 24
  local can_color=type(r.ImGui_PushStyleColor)=='function' and type(r.ImGui_Col_Button)=='function'
  local collapsed=cfg.top_navigation_collapsed==true
  local button_w=CHEVRON_W
  if type(r.ImGui_GetContentRegionAvail)=='function' and type(r.ImGui_GetCursorPosX)=='function'
      and type(r.ImGui_SetCursorPosX)=='function' then
    local block_w=tabs_width(ctx) -- tabs + gap + collapse button
    local avail=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
    if save_label and avail>=text_w(ctx,save_label)+12+block_w then
      if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
      r.ImGui_TextDisabled(ctx,save_label)
      r.ImGui_SameLine(ctx,0,12)
      avail=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
    end
    if avail>block_w then r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+avail-block_w) end
  end
  for i,key in ipairs(NavLayout.TABS) do
    if i>1 then r.ImGui_SameLine(ctx,0,TAB_GAP) end
    local active=cfg.top_navigation_active_tab==key
    local pushed=0
    if can_color then
      r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Button(),active and pal.selected or Palette.mix(pal.surface,pal.text,0.07))
      pushed=1
      if type(r.ImGui_Col_ButtonHovered)=='function' then
        r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ButtonHovered(),active and pal.selected or pal.hovered);pushed=pushed+1
      end
    end
    if r.ImGui_Button(ctx,NavLayout.TAB_LABELS[key]..'##nav_tab_'..key,0,h) then M.select_tab(state,key) end
    if pushed>0 then r.ImGui_PopStyleColor(ctx,pushed) end
  end
  r.ImGui_SameLine(ctx,0,8)
  if Icons.button(ctx,state,'nav_panel_collapse',collapsed and 'nav_down' or 'nav_up',
      collapsed and '▼' or '▲',button_w,h,{size=12}) then
    M.set_collapsed(state,not collapsed)
  end
end

local function draw_content(ctx,model,state,nav,key)
  if key=='folders' then
    MillerView.draw(ctx,model,state)
    return
  end
  state._nav_folders_focus=false
  local rec=nav.tabs[key]
  if not rec then return end
  local frame_no=state._nav_frame or 0
  if rec.last_frame~=frame_no-1 then rec.restore=true;rec.restore_frames=0 end
  rec.last_frame=frame_no
  left_panel().draw_nav_section(ctx,model,state,key,rec)
end

-- box: the center column rectangle {x,y,w,h} in layout coordinates.
-- place(x,y) and draw_padded(...) are the layout helpers of ui/app.lua.
-- Returns ok, results_y, results_h (the rectangle left for Search Results).
function M.draw(ctx,model,state,box,place,draw_padded)
  local r=reaper
  local nav=M.nav(state)
  local cfg=state.layout_profiles
  -- Side -> Top: rebuild the Miller path from the current folder selection
  -- (visual only; never a search).
  MillerView.sync(state,model)
  local header_h=nav.header_h or M.header_estimate(ctx)
  local preferred=nav.drag_h or cfg.top_navigation_expanded_height
  local g=NavLayout.top_geometry(box.h,header_h,preferred,cfg.top_navigation_collapsed==true)
  nav.geometry=g
  local flags=0
  for _,name in ipairs({'ImGui_WindowFlags_NoScrollbar','ImGui_WindowFlags_NoScrollWithMouse'}) do
    if type(r[name])=='function' then flags=flags|r[name]() end
  end
  local content_drawn=false
  place(box.x,box.y)
  local ok=draw_padded('top_nav_panel',box.w,g.panel_h,flags,function()
    local font=DisplaySettings.begin_panel(ctx,state,'folders')
    local _,y0=r.ImGui_GetCursorScreenPos(ctx)
    -- One header row when it fits: [DATABASE SOURCE][Aa][combo][Edit & Rescan]
    -- [Folders][Favorites][Collections][History] ... [collapse]. The combo is
    -- short; the label goes first, then the tabs wrap to a second row.
    local avail=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 600
    local tabs_w=tabs_width(ctx)
    local combo_w=NavLayout.clamp(math.floor(avail*0.22),150,240)
    local db_w=27+5+combo_w+5+116
    local label_w=text_w(ctx,'DATABASE SOURCE')+8
    local one_row=avail>=db_w+ROW_GAP+tabs_w
    local save_label=left_panel().draw_database_source(ctx,model,state,true,{
      combo_w=combo_w,show_label=avail>=label_w+db_w+ROW_GAP+tabs_w,defer_save_label=true})
    if one_row then r.ImGui_SameLine(ctx,0,ROW_GAP) end
    draw_tabs(ctx,state,cfg,save_label)
    local _,y1=r.ImGui_GetCursorScreenPos(ctx)
    nav.header_h=math.max(1,(tonumber(y1) or 0)-(tonumber(y0) or 0))+2*PANEL_PADDING
    if g.content_h>0 then
      content_drawn=true
      draw_content(ctx,model,state,nav,cfg.top_navigation_active_tab)
    end
    DisplaySettings.end_panel(ctx,state,font)
  end)
  if not content_drawn or cfg.top_navigation_active_tab~='folders' then state._nav_folders_focus=false end
  local used=g.panel_h
  if g.splitter_h>0 then
    place(box.x,box.y+used)
    local delta=Splitter.draw(ctx,SPLITTER_ID,box.w,g.splitter_h,state,'y')
    local active=type(r.ImGui_IsItemActive)=='function' and r.ImGui_IsItemActive(ctx)
    local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
    if (active or hovered) and type(r.ImGui_SetMouseCursor)=='function' and type(r.ImGui_MouseCursor_ResizeNS)=='function' then
      r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_ResizeNS())
    end
    if hovered and type(r.ImGui_IsMouseDoubleClicked)=='function' and r.ImGui_IsMouseDoubleClicked(ctx,0) then
      M.set_collapsed(state,true)
    elseif active then
      -- The new height is kept in memory while dragging and saved once on
      -- release (never every frame). A window-limited height is never saved.
      nav.drag_h=NavLayout.clamp((nav.drag_h or g.content_h)+delta,NavLayout.MIN_CONTENT,
        math.max(NavLayout.MIN_CONTENT,g.max_content))
    end
    if nav.drag_h and not active and type(r.ImGui_IsItemDeactivated)=='function' and r.ImGui_IsItemDeactivated(ctx) then
      cfg.top_navigation_expanded_height=math.floor(nav.drag_h+0.5)
      nav.drag_h=nil
      if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
    end
    used=used+g.splitter_h
  end
  return ok,box.y+used,math.max(1,box.h-used)
end

-- Navigation Layout menu button (title bar). Returns its width.
local MODE_LABELS={auto='Auto',side='Side',top='Top'}
function M.draw_layout_button(ctx,state,height)
  local r=reaper
  local w=32
  local cfg=state.layout_profiles or {}
  -- Frameless icon button: assets/icons/Icon_Window_PanelLayout.png (Side in
  -- effect) or Icon_Window_PanelLayout_Top.png (Top in effect; the Side image
  -- if that file is missing). Without any file: the drawn frame with the
  -- navigation area filled. Accent while its menu is open.
  local menu_open=type(r.ImGui_IsPopupOpen)=='function' and r.ImGui_IsPopupOpen(ctx,'##nav_layout_menu') or false
  local icon='panel_layout'
  if state._nav_effective=='top' and Icons.available(ctx,'panel_layout_top') then icon='panel_layout_top' end
  local clicked=Icons.icon_button(ctx,state,'##nav_layout_button',icon,w,height,{
    active=menu_open,
    size=math.floor(height*0.72), -- glyph margins: reads the same size as the close ×
    fallback=function(dl,x,y,bw,bh,color)
      if type(r.ImGui_DrawList_AddRect)~='function' then return end
      local x1,y1,x2,y2=x+9,y+math.floor(bh*0.5)-6,x+bw-9,y+math.floor(bh*0.5)+6
      r.ImGui_DrawList_AddRect(dl,x1,y1,x2,y2,color,1.5,0,1.2)
      if state._nav_effective=='top' then
        r.ImGui_DrawList_AddRectFilled(dl,x1,y1,x2,y1+4,color)
      else
        r.ImGui_DrawList_AddRectFilled(dl,x1,y1,x1+5,y2,color)
      end
    end})
  if clicked and type(r.ImGui_OpenPopup)=='function' then
    r.ImGui_OpenPopup(ctx,'##nav_layout_menu')
  end
  if type(r.ImGui_BeginPopup)=='function' and r.ImGui_BeginPopup(ctx,'##nav_layout_menu') then
    r.ImGui_TextDisabled(ctx,'Navigation Layout')
    for _,mode in ipairs(NavLayout.MODES) do
      local label=MODE_LABELS[mode]
      if mode=='auto' and state._nav_effective then
        label=label..'  ('..MODE_LABELS[state._nav_effective]..')'
      end
      if r.ImGui_Selectable(ctx,label..'##nav_layout_'..mode,cfg.navigation_layout==mode) then
        M.set_mode(state,mode)
      end
    end
    r.ImGui_EndPopup(ctx)
  end
  return w
end

function M.set_mode(state,mode)
  local cfg=state.layout_profiles
  if not cfg or cfg.navigation_layout==mode then return false end
  cfg.navigation_layout=mode
  if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  return true
end

-- Effective layout changed (manual switch or Auto). UI state only.
function M.on_layout_switch(state,model,previous,current)
  state._nav_folders_focus=false
  if previous=='top' and current=='side' then
    local m=state.nav and state.nav.miller
    if m and m.changed_in_top and #(m.chain or {})>0 then
      -- Show the folder chosen in Top inside the Side tree (ancestors only).
      pcall(left_panel().reveal_ancestors,state,model,m.chain)
    end
    if m then m.changed_in_top=false end
  end
end
return M
