-- @noindex
--[[
JKK Media Browser
Module: ui/app.lua
Version: 0.4.2

ReaImGui application shell. The browser model and panels are intentionally
separate so data behavior can be tested without opening the GUI.
]]

local BrowserModel = require("ui.model.browser_model")
local TopBar = require("ui.panels.topbar")
local LeftPanel = require("ui.panels.left")
local CenterPanel = require("ui.panels.center")
local RightPanel = require("ui.panels.right")
local BottomPanel = require("ui.panels.bottom")
local Splitter = require("ui.components.splitter")
local ListClipper = require("ui.components.list_clipper")
local ThemeBridge = require("ui.theme.theme_bridge")
local LayoutProfiles = require("settings.layout_profiles")
local Artwork = require("ui.media.artwork")
local ProfileControls = require("ui.layout.profile_controls")
local Session = require("ui.state.session_state")
local SearchTabs = require("ui.search.tabs")
local SourceReveal = require("ui.actions.source_reveal")
local SearchBridge = require("ui.shell.search_bridge")
local CurrentProject = require("ui.project.current_project")
local FindUsage = require("ui.project.find_usage")
local MissingCandidates = require("ui.project.missing_candidates")
local SearchNavigation = require("ui.search.navigation")
local SearchSuggestions = require("ui.search.suggestions")
local Shortcuts = require("ui.input.shortcuts")
local DisplaySettings = require('ui.layout.display_settings')
local DatabaseUpdate = require('ui.database.database_update')
local Favorites = require('ui.panels.left.favorites_store')
local Collections = require('ui.panels.left.collections_store')
local ArrangeDrag = require('ui.actions.arrange_dragdrop')
local NativeFileDrag = require('ui.actions.native_file_drag')
local DawTransfer = require('ui.actions.daw_transfer')
local WindowSafety = require('ui.window.safety')
local WindowMonitor = require('ui.window.monitor')
local ViewportSafe = require('ui.window.viewport_safe')
local StartupInit = require('ui.shell.startup_init')
local ColdSnapshotWriter = require('ui.database.cold_snapshot_writer')
local FocusReturn = require('ui.window.focus_return')
local WindowLayer = require('ui.window.layer')
local ChildWindowGuard = require('ui.components.child_window_guard')
local WorkspaceGeometry = require('ui.layout.workspace_geometry')
local PanelAnim = require('ui.layout.panel_anim')
local SelectionProfiler = require('ui.selection_profiler')
local Hearing=require('ui.panels.left.hearing_session')
local DBManager=require('ui.windows.database_manager')
local SettingsWindow=require('ui.windows.settings')
local VizColorsWindow=require('ui.windows.viz_colors')
local SausageMerge=require('ui.windows.sausage_merge')
local StartupSplash=require('ui.shell.startup_splash')
local Store=require('database.catalog.jkk_store')
local DBIntegration=require('ui.windows.db_integration')
local SetupLayout=require('ui.layout.setup_layout')
local CachePolicy=require('visualizer.cache.cache_policy')
-- v2.8.48: Native integration is explicit and opt-in; startup never writes REAPER.ini.
local Thesaurus=require('database.search.thesaurus')
local UserData=require('storage.user_data')
local UserSettingsReset=require('settings.reset')
local MetadataEdit=require('ui.metadata.edit_actions')
local BlankSelectionRelease=require('ui.input.blank_selection_release')
local NavLayout=require('ui.navigation.nav_layout')
local TopPanel=require('ui.navigation.top_panel')
local Icons=require('ui.media.icons')
local ARROW_ICON={['◄']='nav_left',['►']='nav_right',['▲']='nav_up',['▼']='nav_down'}

local M = {}
M.VERSION = "0.4.0"

local function clamp(value, minimum, maximum)
  return math.max(minimum, math.min(maximum, value))
end

-- Both side panels use the same full-height, always-accessible toggle.
local function draw_inspector_edge(ctx,state,height,side)
  side=side or 'right'
  local r=reaper
  local width=19
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local left=side=='left'
  local open=left and state.show_left~=false or (not left and state.show_inspector~=false)
  local label=left and (open and '◄' or '►') or (open and '►' or '◄')
  r.ImGui_InvisibleButton(ctx,'##'..side..'_panel_edge_toggle',width,math.max(50,height))
  local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
  if hovered and type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,0) then
    if left then
      state.show_left=not open
      state.layout_profiles.left_visible=state.show_left
    else
      state.show_inspector=not open
      state.layout_profiles.inspector_visible=state.show_inspector
    end
    state.save_layout_profiles()
  end
  -- Keep the entire side handle clickable, but display its arrow only
  -- while hovered. The idle state has no visible glyph or background.
  if hovered and type(r.ImGui_GetWindowDrawList)=='function' and
      type(r.ImGui_DrawList_AddText)=='function' then
    local dl=r.ImGui_GetWindowDrawList(ctx)
    local icon_size=12
    if not Icons.draw(ctx,state,ARROW_ICON[label],x+(width-icon_size)/2,y+math.max(4,height*0.48),icon_size,0xB4) then
      local tw=type(r.ImGui_CalcTextSize)=='function' and r.ImGui_CalcTextSize(ctx,label) or 13
      r.ImGui_DrawList_AddText(dl,x+math.max(0,(width-tw)/2),y+math.max(4,height*0.48),0xB4ADB2FF,label)
    end
  end
end

-- ReaImGui viewport work positions/sizes use the SAME coordinate system as
-- ImGui_SetNextWindowPos/Size, including on high-DPI secondary monitors.
-- JS_Window_GetViewportFromRect instead uses physical OS pixels: combining
-- those numbers with ImGui geometry caused maximum windows to overshoot.
local function current_viewport_work(ctx)
  -- A non-nil GetWindowViewport return is NOT sufficient on the first frame.
  return ViewportSafe.rect(reaper,ctx,'window','work','ui/app.lua:current_viewport_work')
end

local function viewport_work(state)
  local work=state.window_viewport_work
  if type(work)=='table' and type(work.x)=='number' and
      type(work.y)=='number' and type(work.w)=='number' and
      type(work.h)=='number' and work.w>0 and work.h>0 then
    return work.x,work.y,work.w,work.h
  end
  return nil
end

-- Do not resize the panel interiors when toggling the extensions. Their
-- normal draw functions still own folder/inspector logic; only the enclosing
-- native Child rectangles and the top/preview available widths change.
-- EDIT HERE: responsive width thresholds (px of the browser content width).
local RESPONSIVE={compact_ui=760,hide_artwork=760,hide_waveform=640,hide_left=600}
-- Top navigation layout: the left edge toggle column is not drawn.
local TOP_NAV_GEOMETRY={left_edge=false}
local function draw_layout(ctx,model,state)
  SelectionProfiler.begin_frame()
  local r=reaper
  state._jkk_theme_ctx=ctx
  local origin_x,origin_y=r.ImGui_GetCursorScreenPos(ctx)
  local total_w,total_h=r.ImGui_GetContentRegionAvail(ctx)
  -- Navigation Layout (Side / Top / Auto) is decided from the content width
  -- BEFORE any panel is placed, so the side panel cannot feed back into it.
  -- Auto's result is derived state: the saved choice stays 'auto'.
  state._nav_frame=(state._nav_frame or 0)+1
  if state._nav_ctx~=ctx then
    -- A rebuilt UI context (Hide/Show) forgot every ImGui scroll position:
    -- a frame gap makes the navigation panel restore the remembered ones.
    state._nav_ctx=ctx
    state._nav_frame=state._nav_frame+2
  end
  local previous_nav=state._nav_effective
  local nav_layout=NavLayout.resolve(state.layout_profiles and state.layout_profiles.navigation_layout,total_w,previous_nav)
  if nav_layout~=previous_nav then
    state._nav_effective=nav_layout
    if previous_nav~=nil then
      TopPanel.on_layout_switch(state,model,previous_nav,nav_layout)
      -- Switch at once: no side-panel slide between the two layouts.
      if state._panel_anim then
        state._panel_anim.left=(nav_layout=='side' and state.show_left~=false and not state._force_hide_left) and 1 or 0
      end
    end
  end
  local top_nav=nav_layout=='top'
  local geometry_opts=top_nav and TOP_NAV_GEOMETRY or nil
  -- Panel animations: side panels slide open/closed, and the four height
  -- extensions (raise to top / extend to bottom) ease between positions.
  -- A panel stays "open" (drawn) until its closing animation has finished.
  -- Docked in a small REAPER docker, the browser can be smaller than its
  -- floating minimum size. Make room TEMPORARILY (saved settings untouched):
  -- hide the inspector first, then the folder panel, and fold the waveform
  -- panel when the docker is short. Undocking / a larger docker restores them.
  -- Responsive layout for narrow windows (e.g. a tall, thin REAPER docker).
  -- As the width shrinks, parts disappear in this order and cannot be
  -- re-opened until there is room again (saved settings are untouched):
  --   1. Inspector (right panel)   - when the three panels no longer fit
  --   2. Artwork in the waveform panel, compact header/toolbar
  --   3. Waveform panel
  --   4. Folder panel (left)
  local want_left=not top_nav and state.show_left~=false
  local want_right=state.show_inspector~=false
  local fits_right=WorkspaceGeometry.widths(total_w,want_left,true,state.left_width,state.right_width,nil,nil,geometry_opts)~=nil
  state._force_hide_right=not fits_right
  state._narrow_ui=total_w<RESPONSIVE.compact_ui
  state._force_hide_artwork=total_w<RESPONSIVE.hide_artwork
  state._force_hide_waveform=total_w<RESPONSIVE.hide_waveform
  state._force_hide_left=total_w<RESPONSIVE.hide_left
    or not WorkspaceGeometry.widths(total_w,true,false,state.left_width,state.right_width)
  if state._force_hide_right then want_right=false end
  if state._force_hide_left then want_left=false end
  local auto_fold_bottom=state._force_hide_waveform or (state.docked and total_h<520)
  local A=PanelAnim.step(state,{
    left=want_left,
    right=want_right,
    left_top=state.left_extend_top==true,
    left_bottom=state.left_extend_bottom==true,
    right_top=state.right_extend_top==true,
    right_bottom=state.right_extend_bottom==true,
    -- Waveform / preview panel fold (click the arrow on its splitter).
    bottom=not auto_fold_bottom and not (state.layout_profiles and state.layout_profiles.bottom_collapsed==true),
  })
  local left_open=A.left>0
  local right_open=A.right>0
  local left_animating=A.left<1 and left_open
  local right_animating=A.right<1 and right_open
  local widths=WorkspaceGeometry.widths(total_w,left_open,right_open,state.left_width,state.right_width,
    PanelAnim.ease(A.left),PanelAnim.ease(A.right),geometry_opts)
  if not widths then
    -- Keep the original search/navigation controls accessible even when
    -- the host window is forcibly made smaller than the supported minimum.
    local pushed=false
    if state.theme then state.theme.PushFont(ctx,1.0,'topbar');pushed=true end
    local draw_topbar=state.docked and TopBar.draw_controls or TopBar.draw
    local ok,err=xpcall(draw_topbar,debug.traceback,ctx,model,state)
    if pushed then pcall(state.theme.PopFont,ctx) end
    if not ok then error(err,0) end
    r.ImGui_TextWrapped(ctx,'The window is too narrow for the three-panel layout.')
    return
  end
  -- Extension flags are eased factors (0..1); 1 == the original "true" layout.
  local layout_flags={
    left_top=left_open and PanelAnim.ease(A.left_top) or 0,
    left_bottom=left_open and PanelAnim.ease(A.left_bottom) or 0,
    right_top=right_open and PanelAnim.ease(A.right_top) or 0,
    right_bottom=right_open and PanelAnim.ease(A.right_bottom) or 0,
  }
  local need_header_child=layout_flags.left_top>0 or layout_flags.right_top>0
  local header_x=widths.center_x*layout_flags.left_top
  local header_end=total_w+(widths.center_end-total_w)*layout_flags.right_top
  local header_w=math.max(260,header_end-header_x)

  -- Same padded Child/stack guard as the original panels. The separate
  -- 4px content padding is important for old ReaImGui ChildFlags builds.
  local PANEL_CONTENT_PADDING=4
  local function padded_child(name,w,h,flags,extra_child_flags)
    local pushed=false
    if type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_WindowPadding)=='function' then
      r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_WindowPadding(),PANEL_CONTENT_PADDING,PANEL_CONTENT_PADDING)
      pushed=true
    end
    local child_flags,border_pushed=extra_child_flags or 0,false
    if type(r.ImGui_ChildFlags_AlwaysUseWindowPadding)=='function' then
      child_flags=child_flags | r.ImGui_ChildFlags_AlwaysUseWindowPadding()
    else
      child_flags=child_flags | (type(r.ImGui_ChildFlags_Borders)=='function' and r.ImGui_ChildFlags_Borders() or 1)
      if type(r.ImGui_StyleVar_ChildBorderSize)=='function' then
        r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_ChildBorderSize(),0)
        border_pushed=true
      end
    end
    local parent_id=ChildWindowGuard.current(r,ctx)
    local visible=r.ImGui_BeginChild(ctx,name,w,h,child_flags,flags or 0)
    local child_id=ChildWindowGuard.current(r,ctx)
    if border_pushed then r.ImGui_PopStyleVar(ctx,1) end
    if pushed then r.ImGui_PopStyleVar(ctx,1) end
    return visible,ChildWindowGuard.scope(name,parent_id,child_id)
  end
  local function draw_padded(name,w,h,flags,drawer,childflags)
    local visible,scope=padded_child(name,w,h,flags,childflags)
    if not visible and not ChildWindowGuard.entered(scope) then return true end
    if not ChildWindowGuard.entered(scope) then
      state._child_stack_warning='Could not enter the '..name..' child window.'
      return false
    end
    if visible then drawer() end
    local safe,reason=ChildWindowGuard.can_end(r,ctx,scope)
    if not safe then
      if reason=='foreign' then
        error('A nested ImGui window was left open inside '..name..'; refusing unsafe EndChild',0)
      end
      state._child_stack_warning='The '..name..' child window was unexpectedly closed.'
      return false
    end
    r.ImGui_EndChild(ctx)
    return true
  end
  local function place(x,y)
    r.ImGui_SetCursorScreenPos(ctx,origin_x+x,origin_y+y)
  end
  local function recovery()
    r.ImGui_TextWrapped(ctx,state._child_stack_warning or 'The panel layout could not initialize.')
  end
  local function topbar_content(section)
    local font_pushed=false
    if state.theme then state.theme.PushFont(ctx,1.0,'topbar');font_pushed=true end
    local fn=section=='title' and TopBar.draw_title or
      section=='controls' and TopBar.draw_controls or TopBar.draw
    local profiler_token=SelectionProfiler.begin_scope('ui.panels.topbar')
    local ok,err=xpcall(fn,debug.traceback,ctx,model,state)
    SelectionProfiler.end_scope(profiler_token)
    if font_pushed then pcall(state.theme.PopFont,ctx) end
    if not ok then error(err,0) end
  end

  local top_h,title_h=0,0
  if need_header_child then
    -- The custom titlebar is NEVER shortened by upper extensions.
    -- Render it on the ROOT window first, at the entire available width.
    -- Only the controls below its separator are placed in the center child.
    if not state.docked then
      place(0,0)
      topbar_content('title')
      local _,title_end_y=r.ImGui_GetCursorScreenPos(ctx)
      title_h=math.max(0,title_end_y-origin_y)
    end

    -- Preserve child resizing on both modern and older ReaImGui builds.
    -- Store the controls height separately from the full header height:
    -- otherwise, a prior titlebar height gets added again on every frame.
    local use_auto=type(r.ImGui_ChildFlags_AutoResizeY)=='function'
    local child_flags=use_auto and r.ImGui_ChildFlags_AutoResizeY() or 0
    local inside_h=0
    local fallback_body_h=math.max(1,tonumber(state._jkk_header_body_height) or 130)
    place(header_x,title_h)
    local okay=draw_padded('topbar_extended',header_w,
      use_auto and 0 or fallback_body_h,nil,
      function()
        local _,y0=r.ImGui_GetCursorScreenPos(ctx)
        topbar_content('controls')
        local _,y1=r.ImGui_GetCursorScreenPos(ctx)
        inside_h=math.max(0,y1-y0)+2*PANEL_CONTENT_PADDING
      end,child_flags)
    if not okay then recovery();return end
    local item_h
    if type(r.ImGui_GetItemRectMin)=='function' and type(r.ImGui_GetItemRectMax)=='function' then
      local _,ymin=r.ImGui_GetItemRectMin(ctx)
      local _,ymax=r.ImGui_GetItemRectMax(ctx)
      if type(ymin)=='number' and type(ymax)=='number' then item_h=ymax-ymin end
    end
    -- When an optional filter/path row disappears, the previous fixed Child
    -- rectangle may still be tall on THIS frame (older ReaImGui builds).
    -- Reserve that actual height now to prevent overlap, but remember the
    -- newly measured content height for the NEXT frame so it can shrink.
    -- Storing max(body_h, old_height) here made the empty strips permanent.
    local body_h=use_auto and math.max(inside_h,tonumber(item_h) or 0,1)
      or math.max(inside_h,fallback_body_h,tonumber(item_h) or 0,1)
    state._jkk_header_body_height=math.max(1,inside_h)
    top_h=title_h+body_h
    state._jkk_header_height=top_h
  else
    -- Keep the original root-only rendering and focus behavior unchanged
    -- when both upper extensions are collapsed.
    place(0,0)
    topbar_content(state.docked and 'controls' or nil)
    local _,y_end=r.ImGui_GetCursorScreenPos(ctx)
    top_h=math.max(1,y_end-origin_y)
    state._jkk_header_height=top_h
  end
  if type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,0) then
    state.results_typeahead_scope=false
    -- A click inside the Miller Columns sets it again later in this frame.
    state._nav_folders_focus=false
  end

  local remain_h=total_h-top_h
  local minimum_upper=remain_h>=494 and 268 or 190
  local max_bottom=math.max(1,math.min(remain_h*.55,remain_h-minimum_upper-6))
  local wanted_bottom=clamp(state.bottom_height or 330,math.min(220,max_bottom),max_bottom)
  -- Raised side panels start BELOW the full-width custom titlebar.
  layout_flags.title_height=title_h
  -- Keep a single transport row when the waveform is folded.
  local bottom_t=PanelAnim.ease(A.bottom)
  local compact_bottom=(r.ImGui_GetFrameHeight(ctx) or 26)+2*PANEL_CONTENT_PADDING
  local effective_bottom=compact_bottom+math.max(0,wanted_bottom-compact_bottom)*bottom_t
  local rect=WorkspaceGeometry.rects(total_w,total_h,top_h,effective_bottom,widths,left_open,right_open,layout_flags)

  local function expander(side,edge,x,y,w,arrow)
    -- Full-width invisible hit target; show the arrow only on hover.
    local id='##'..side..'_'..edge..'_height_toggle'
    local height=WorkspaceGeometry.EXTENSION_BUTTON_HEIGHT
    place(x,y)
    local tx,ty=r.ImGui_GetCursorScreenPos(ctx)
    r.ImGui_InvisibleButton(ctx,id,w,height)
    local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) or false
    if hovered and type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,0) then
      local key=side..'_extend_'..edge
      state[key]=not(state[key]==true)
      state.layout_profiles[key]=state[key]
      state.save_layout_profiles()
    end
    if hovered and type(r.ImGui_GetWindowDrawList)=='function' and
        type(r.ImGui_DrawList_AddText)=='function' then
      local dl=r.ImGui_GetWindowDrawList(ctx)
      local palette=require('ui.theme.theme_palette').get(state)
      local label=(edge=='top' and (arrow and '▼' or '▲')) or (arrow and '▲' or '▼')
      local tw,th=12,15
      if type(r.ImGui_CalcTextSize)=='function' then
        tw,th=r.ImGui_CalcTextSize(ctx,label)
        tw=tonumber(tw) or 12;th=tonumber(th) or 15
      end
      local icon_size=12
      if not Icons.draw(ctx,state,ARROW_ICON[label],tx+(w-icon_size)*.5,ty+(height-icon_size)*.5,icon_size,0xB4) then -- same tone as the side edge arrows
        r.ImGui_DrawList_AddText(dl,tx+math.max(0,(w-tw)*.5),ty+math.max(0,(height-th)*.5),palette.text,label)
      end
    end
  end
  local btn_h=WorkspaceGeometry.EXTENSION_BUTTON_HEIGHT
  local function side_panel(side,box,draw_fn,typography,full_w,animating)
    if box.w<1 or box.h<2*btn_h+20 then return true end
    if animating and full_w and full_w>box.w and type(r.ImGui_PushClipRect)=='function' then
      -- Opening/closing: draw the panel at its FULL width (its own layout never
      -- squeezes) and clip it to the visible part, so it slides in from the
      -- window edge. The height toggles return when the animation ends.
      local draw_x=side=='left' and (box.x+box.w-full_w) or box.x
      r.ImGui_PushClipRect(ctx,origin_x+box.x,origin_y+box.y,origin_x+box.x+box.w,origin_y+box.y+box.h,true)
      place(draw_x,box.y+btn_h)
      local ok=draw_padded(side..'_panel',full_w,box.h-2*btn_h,nil,function()
        local font=DisplaySettings.begin_panel(ctx,state,typography)
        draw_fn(ctx,model,state)
        DisplaySettings.end_panel(ctx,state,font)
      end)
      r.ImGui_PopClipRect(ctx)
      return ok
    end
    local top_state=state[side..'_extend_top']==true
    local bottom_state=state[side..'_extend_bottom']==true
    expander(side,'top',box.x,box.y,box.w,top_state)
    place(box.x,box.y+btn_h)
    if not draw_padded(side..'_panel',box.w,box.h-2*btn_h,nil,function()
      local font=DisplaySettings.begin_panel(ctx,state,typography)
      local profiler_token=SelectionProfiler.begin_scope(side=='left' and 'ui.left' or 'ui.right')
      draw_fn(ctx,model,state)
      SelectionProfiler.end_scope(profiler_token)
      DisplaySettings.end_panel(ctx,state,font)
    end) then return false end
    expander(side,'bottom',box.x,box.y+box.h-btn_h,box.w,bottom_state)
    return true
  end
  if left_open then
    if not side_panel('left',rect.left,LeftPanel.draw,'folders',widths.full_left,left_animating) then recovery();return end
    if not left_animating then
      place(rect.left_split.x,rect.left_split.y)
      local delta=Splitter.draw(ctx,'left_splitter',rect.left_split.w,rect.left_split.h,state,'x')
      if delta~=0 then state.left_width=clamp(widths.left+delta,235,widths.max_left) end
    end
  end
  if not top_nav and not state._force_hide_left then
    place(rect.left_edge.x,rect.left_edge.y)
    draw_inspector_edge(ctx,state,rect.left_edge.h,'left')
  end
  -- Top layout: the navigation panel sits above Search Results inside the
  -- center column. The results panel itself is the SAME child ('center_panel'),
  -- so its table, scroll position and selection survive layout switches.
  local center_y,center_h=rect.center.y,rect.center.h
  if top_nav then
    local nav_ok
    nav_ok,center_y,center_h=TopPanel.draw(ctx,model,state,rect.center,place,draw_padded)
    if not nav_ok then recovery();return end
  else
    state._nav_folders_focus=false
  end
  place(rect.center.x,center_y)
  if not draw_padded('center_panel',rect.center.w,center_h,nil,function()
    local font=DisplaySettings.begin_panel(ctx,state,'results')
    local profiler_token=SelectionProfiler.begin_scope('ui.center')
    CenterPanel.draw(ctx,model,state)
    SelectionProfiler.end_scope(profiler_token)
    DisplaySettings.end_panel(ctx,state,font)
  end) then recovery();return end
  if not state._force_hide_right then
    place(rect.right_edge.x,rect.right_edge.y)
    draw_inspector_edge(ctx,state,rect.right_edge.h,'right')
  end
  if right_open then
    if not right_animating then
      place(rect.right_split.x,rect.right_split.y)
      local delta=Splitter.draw(ctx,'right_splitter',rect.right_split.w,rect.right_split.h,state,'x')
      if delta~=0 then state.right_width=clamp(widths.right-delta,230,widths.max_right) end
    end
    if not side_panel('right',rect.right,RightPanel.draw,'inspector',widths.full_right,right_animating) then recovery();return end
  end

  local bottom_folded=state.layout_profiles and state.layout_profiles.bottom_collapsed==true
  local function set_bottom_folded(folded)
    state.layout_profiles.bottom_collapsed=folded==true
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  end
  local waveform_locked=state._force_hide_waveform==true
  place(rect.split_y.x,rect.split_y.y)
  local split_x,split_y=r.ImGui_GetCursorScreenPos(ctx)
  local vertical_delta=0
  if not waveform_locked then
    vertical_delta=Splitter.draw(ctx,'bottom_splitter',rect.split_y.w,rect.split_y.h,state,'y')
  end
  local split_hovered=not waveform_locked and type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) or false
  -- Fold toggle: a click WITHOUT dragging on the arrow in the middle of the
  -- splitter folds / unfolds the waveform panel. Dragging still resizes, and
  -- dragging a folded panel's splitter unfolds it.
  local arrow_w=56
  local arrow_x0=split_x+(rect.split_y.w-arrow_w)*0.5
  if not waveform_locked and type(r.ImGui_IsItemClicked)=='function' and r.ImGui_IsItemClicked(ctx,0) then
    local mx,my=r.ImGui_GetMousePos(ctx)
    state._bottom_fold_press=(mx>=arrow_x0 and mx<=arrow_x0+arrow_w) and {x=mx,y=my} or nil
  end
  if not waveform_locked and state._bottom_fold_press and type(r.ImGui_IsItemDeactivated)=='function' and r.ImGui_IsItemDeactivated(ctx) then
    local mx,my=r.ImGui_GetMousePos(ctx)
    local press=state._bottom_fold_press
    state._bottom_fold_press=nil
    if (mx-press.x)^2+(my-press.y)^2<=16 then set_bottom_folded(not bottom_folded);bottom_folded=not bottom_folded end
  end
  if vertical_delta~=0 and not state._bottom_fold_press then
    if bottom_folded then
      set_bottom_folded(false);bottom_folded=false
    else
      state.bottom_height=clamp(wanted_bottom-vertical_delta,math.min(220,wanted_bottom),math.max(wanted_bottom,max_bottom))
    end
  end
  if not waveform_locked and (split_hovered or bottom_folded) and type(r.ImGui_GetWindowDrawList)=='function'
      and type(r.ImGui_DrawList_AddTriangleFilled)=='function' then
    -- Small pill with an arrow: ▼ folds the panel, ▲ brings it back.
    local dl=r.ImGui_GetWindowDrawList(ctx)
    local PaletteMod=require('ui.theme.theme_palette')
    local pal=PaletteMod.get(state)
    local cx,cy=split_x+rect.split_y.w*0.5,split_y+rect.split_y.h*0.5
    local pill=PaletteMod.mix(pal.surface,pal.text,0.18)
    r.ImGui_DrawList_AddRectFilled(dl,cx-arrow_w*0.5,cy-6,cx+arrow_w*0.5,cy+6,pill,6)
    local s=4
    if bottom_folded then
      r.ImGui_DrawList_AddTriangleFilled(dl,cx-s,cy+s*0.5,cx+s,cy+s*0.5,cx,cy-s*0.6,pal.text)
    else
      r.ImGui_DrawList_AddTriangleFilled(dl,cx-s,cy-s*0.5,cx+s,cy-s*0.5,cx,cy+s*0.6,pal.text)
    end
  end
  local no_scroll=type(r.ImGui_WindowFlags_NoScrollbar)=='function' and r.ImGui_WindowFlags_NoScrollbar() or 0
  local no_wheel=type(r.ImGui_WindowFlags_NoScrollWithMouse)=='function' and r.ImGui_WindowFlags_NoScrollWithMouse() or 0
  local function draw_bottom_panel(h,compact)
    return draw_padded('bottom_panel',rect.bottom.w,h,no_scroll | no_wheel,function()
      local profiler_token=SelectionProfiler.begin_scope('ui.bottom')
      BottomPanel.draw(ctx,model,state,compact)
      SelectionProfiler.end_scope(profiler_token)
    end)
  end
  local shown=true
  if A.bottom<=0 then
    place(rect.bottom.x,rect.bottom.y)
    shown=draw_bottom_panel(rect.bottom.h,true)
  elseif A.bottom>=1 then
    place(rect.bottom.x,rect.bottom.y)
    shown=draw_bottom_panel(rect.bottom.h)
  elseif A.bottom>0 then
    -- Folding / unfolding: the panel keeps its FULL height (its waveform and
    -- buttons never get a tiny or negative size) inside a clipping container
    -- that has the animated height, so it slides with the splitter.
    local full=WorkspaceGeometry.rects(total_w,total_h,top_h,wanted_bottom,widths,left_open,right_open,layout_flags)
    place(rect.bottom.x,rect.bottom.y)
    local clip_flags=no_scroll | no_wheel
    shown=draw_padded('bottom_fold_clip',rect.bottom.w,math.max(1,rect.bottom.h),clip_flags,function()
      if type(r.ImGui_SetCursorPos)=='function' then r.ImGui_SetCursorPos(ctx,0,0) end
      draw_bottom_panel(full.bottom.h)
    end)
  end
  if not shown then
    state._child_stack_warning=state._child_stack_warning or 'Preview panel unavailable.'
  else
    state._child_stack_warning=nil
  end
  -- An absolute-positioned layout must leave the parent cursor BELOW all
  -- children; otherwise ImGui's next widget could overlap the preview.
  place(0,total_h)
  -- Dear ImGui requires an ITEM after SetCursorPos when that position grows
  -- the window bounds. Normally the preview panel already reached total_h,
  -- but a folded (or folding) waveform panel does not: without this zero-size
  -- Dummy, ImGui_End raised "Code uses SetCursorPos() to extend boundaries".
  if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,0,0) end
  SelectionProfiler.end_frame()
end

-- A cold core always displays the same standalone splash. This replaces
-- the old oversized browser skeleton entirely, including after Full Exit.
local function draw_startup_shell(ctx,state)
  local r=reaper
  StartupSplash.draw_first_frame(ctx,r,state)
  state._startup_shell_frames=(state._startup_shell_frames or 0)+1
end

-- ReaImGui must own geometry and mouse hit-testing. Manipulating only the
-- OS HWND with JS_Window_Show causes a stretched viewport and stale mouse
-- coordinates on high-DPI/multi-monitor setups. Use ImGui window geometry.
-- Preserve the floating browser rectangle before maximize, then force the
-- *same* rectangle for a few frames on restore. A one-frame restore can be
-- overwritten by the native ImGui window's delayed resize/position update.
local function valid_browser_rect(q)
  if type(q)~='table' then return false end
  for _,key in ipairs({'x','y','w','h'}) do
    local v=q[key]
    if type(v)~='number' or v~=v or v==math.huge or v==-math.huge then return false end
  end
  return q.w>=400 and q.h>=300
end
-- Maximize / restore animation: the window rectangle eases from where it is
-- now to the target for WINDOW_ANIM_DURATION, then the regular maximize /
-- restore geometry code takes over (it already holds the final rectangle).
local WINDOW_ANIM_DURATION=0.2
local function live_window_rect(state)
  local r=reaper;local ctx=state._jkk_theme_ctx
  if not ctx or type(r.ImGui_GetWindowPos)~='function' or type(r.ImGui_GetWindowSize)~='function' then return nil end
  local ok,x,y=pcall(r.ImGui_GetWindowPos,ctx)
  local size_ok,w,h=pcall(r.ImGui_GetWindowSize,ctx)
  local q={x=x,y=y,w=w,h=h}
  if ok and size_ok and valid_browser_rect(q) then return q end
  return nil
end
local function start_window_anim(state,from,to)
  if state.docked or not valid_browser_rect(from) or not valid_browser_rect(to) then
    state._window_anim=nil;return
  end
  local r=reaper
  local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  state._window_anim={from=from,to=to,t0=now}
end
-- Returns the interpolated rectangle while animating, else nil.
local function window_anim_rect(state)
  local a=state._window_anim
  if not a then return nil end
  local r=reaper
  local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  local t=(now-a.t0)/WINDOW_ANIM_DURATION
  if t>=1 then state._window_anim=nil;return nil end
  t=t<0.5 and 4*t*t*t or 1-((-2*t+2)^3)/2 -- ease-in-out
  local function lerp(k) return a.from[k]+(a.to[k]-a.from[k])*t end
  return {x=lerp('x'),y=lerp('y'),w=lerp('w'),h=lerp('h')}
end
local function maximize_toggle(state)
  if state.docked then return false,'Undock the browser to maximize it (right-click the header).' end
  if state.maximized then
    local restore=state.window_restore
    if not valid_browser_rect(restore) then return false,'No valid pre-maximize window rectangle available' end
    start_window_anim(state,live_window_rect(state) or state.maximize_target,restore)
    state.maximized=false
    state.restore_window_next=false
    state._repair_window_next=nil
    state._restore_rect={x=restore.x,y=restore.y,w=restore.w,h=restore.h}
    state._restore_frames=4
    return true
  end
  local target,message=WindowMonitor.work_area(state._jkk_theme_ctx)
  if not target or target.w<400 or target.h<300 then
    return false,message or 'Cannot determine this browser monitor work area'
  end
  local previous={x=state.window_x,y=state.window_y,
    w=state.window_width,h=state.window_height}
  -- Always sample the LIVE window, not a stale cached frame, immediately
  -- before the header button/double-click toggles maximization.
  local r=reaper;local ctx=state._jkk_theme_ctx
  if ctx and type(r.ImGui_GetWindowPos)=='function' and type(r.ImGui_GetWindowSize)=='function' then
    local ok,x,y=pcall(r.ImGui_GetWindowPos,ctx)
    local size_ok,w,h=pcall(r.ImGui_GetWindowSize,ctx)
    local live={x=x,y=y,w=w,h=h}
    if ok and size_ok and valid_browser_rect(live) then previous=live end
  end
  if not valid_browser_rect(previous) then
    local fallback={window_x=nil,window_y=nil,window_width=1200,window_height=900}
    WindowSafety.startup_fit(fallback,target)
    previous={x=fallback.window_x,y=fallback.window_y,
      w=fallback.window_width,h=fallback.window_height}
  end
  state.window_restore=previous
  state._restore_rect=nil
  state._restore_frames=nil
  state.maximize_target=target
  state.maximized=true
  start_window_anim(state,previous,target)
  return true
end
function M.start(script_dir,options)
  local r = reaper
  local resident=type(options)=='table' and options.resident or nil
  if type(r) ~= "table" or type(r.ImGui_CreateContext) ~= "function" then
    if r and r.ShowMessageBox then
      r.ShowMessageBox("ReaImGui is not available. Install or update the ReaImGui extension, then run this script again.", "JKK Media Browser", 0)
    end
    return false
  end

  -- The prototype relies on the ReaImGui table API (0.9+) and core widgets.
  -- Detect incomplete/older installations before creating a half-working UI.
  local required_api = {
    "ImGui_Begin", "ImGui_End", "ImGui_BeginChild", "ImGui_EndChild",
    "ImGui_BeginPopupModal", "ImGui_EndPopup", "ImGui_OpenPopup",
    "ImGui_CloseCurrentPopup", "ImGui_IsPopupOpen",
    "ImGui_BeginGroup", "ImGui_EndGroup",
    "ImGui_GetContentRegionAvail", "ImGui_GetWindowPos", "ImGui_GetWindowSize",
    "ImGui_Text", "ImGui_TextDisabled",
    "ImGui_TextWrapped", "ImGui_TextColored", "ImGui_SameLine",
    "ImGui_Separator", "ImGui_Spacing", "ImGui_Button", "ImGui_SmallButton",
    "ImGui_InputText", "ImGui_InputTextFlags_EnterReturnsTrue",
    "ImGui_InputInt", "ImGui_Checkbox",
    "ImGui_BeginCombo", "ImGui_EndCombo", "ImGui_Selectable",
    "ImGui_BeginTable", "ImGui_EndTable", "ImGui_TableSetupColumn",
    "ImGui_TableHeadersRow", "ImGui_TableNextRow", "ImGui_TableSetColumnIndex",
    "ImGui_GetCursorScreenPos", "ImGui_InvisibleButton", "ImGui_IsItemActive",
    "ImGui_GetMouseDragDelta", "ImGui_GetWindowDrawList", "ImGui_GetMousePos",
    "ImGui_GetMouseWheel", "ImGui_IsItemHovered", "ImGui_IsMouseClicked",
    "ImGui_IsMouseDown", "ImGui_IsMouseReleased",
    "ImGui_DrawList_AddRectFilled", "ImGui_DrawList_AddRect",
    "ImGui_DrawList_AddLine", "ImGui_DrawList_AddText",
    "ImGui_DrawList_AddTriangleFilled", "ImGui_PushID", "ImGui_PopID",
  }
  local missing_api = {}
  for _, name in ipairs(required_api) do
    if type(r[name]) ~= "function" then
      missing_api[#missing_api + 1] = name
    end
  end
  if #missing_api > 0 then
    r.ShowMessageBox(
      "Your ReaImGui installation is missing required APIs. Update ReaImGui (0.9 or newer is required for tables).\n\nMissing APIs:\n" .. table.concat(missing_api, "\n"),
      "JKK Media Browser — ReaImGui API check", 0)
    return false
  end
  -- Read the lightweight workspace BEFORE loading a potentially huge MediaDB.
  -- This avoids loading last-used DB and then reloading a different saved DB.
  local private=UserData.prepare(script_dir)
  if private.error then
    r.ShowMessageBox(private.error,'JKK Media Browser',0)
    return false
  end
  local store_ok,store_error=Store.configure(private.dir)
  if not store_ok then
    r.ShowMessageBox('Cannot initialize private JKK database store: '..tostring(store_error),'JKK Media Browser',0)
    return false
  end
  -- A selective user-data reset is staged, never performed in a live UI frame.
  -- Apply it before loading layout/session and column schema. DB files excluded.
  local reset_done,reset_err=UserSettingsReset.apply_on_startup(private)
  if not reset_done and reset_err then
    private.warnings[#private.warnings+1]='Selective reset deferred: '..tostring(reset_err)
  elseif reset_done and (reset_done.applied or 0)>0 then
    private.warnings[#private.warnings+1]='Selected user settings reset at startup. Backups: '..tostring(#reset_done.backups)
  end
  local profile_path=private.layouts
  local layout_profiles = LayoutProfiles.load(profile_path)
  local saved_session=type(layout_profiles.session)=='table' and layout_profiles.session or {}
  -- SAFETY FIX: REAPER owns its active reaper.ini. The previous automatic
  -- USER-column registration replaced the INI file while REAPER was running,
  -- which could race with Media Explorer changes and erase live preferences.
  -- Columns may still be queued for an explicit OFFLINE apply after shutdown.
  local model = BrowserModel.new({
    startup_database_mode=saved_session.database_mode,
    startup_database_filename=saved_session.database_filename,
    database_engine=layout_profiles.database_engine,
    filelist_copy=layout_profiles.sqlite_filelist_copy==true,
    script_dir = script_dir,
    column_config_path = private.columns,
    on_progress = nil,
  })

  -- UI FIRST: defer ALL MediaDB parsing, index construction and Facet work
  -- until the ReaImGui shell has drawn at least two frames. The existing
  -- model reload checkpoints allow cooperative time-budgeted slices afterward.
  local setup_required=false

  -- Keep the v2.5 context label unchanged: ReaImGui uses this label as a
  -- settings namespace. Reusing it preserves existing docking/window layout.
  -- JKK handles result/navigation keys explicitly. Dear ImGui's own
  -- directional widget navigation must not select Search/Path/other buttons.
  -- Only clear the NavEnableKeyboard bit: InputText, mouse and our manual
  -- ImGui_IsKeyPressed shortcuts remain enabled.
  local function disable_native_nav(context)
    if not context or type(r.ImGui_GetConfigVar)~='function' or
        type(r.ImGui_SetConfigVar)~='function' or
        type(r.ImGui_ConfigVar_Flags)~='function' or
        type(r.ImGui_ConfigFlags_NavEnableKeyboard)~='function' then return end
    local var=r.ImGui_ConfigVar_Flags()
    local ok,flags=pcall(r.ImGui_GetConfigVar,context,var)
    if ok and type(flags)=='number' then
      local current=math.floor(flags)
      local next_flags=current & (~r.ImGui_ConfigFlags_NavEnableKeyboard())
      if next_flags~=current then r.ImGui_SetConfigVar(context,var,next_flags) end
    end
  end
  local context_label = "JKK Media Browser v2.5.0"
  local function observe_browser_dock(context, state)
    if not r.ImGui_GetWindowDockID then return end
    local ok, raw_id=pcall(r.ImGui_GetWindowDockID,context)
    local id=ok and LayoutProfiles.valid_dock_id(raw_id)
    if not id then return end
    state.docked=id~=0

    -- A nested ImGui dockspace can have a positive ID inside a native docker.
    if id>0 and r.JS_Window_Find and r.DockIsChildOfDock then
      local hwnd=r.JS_Window_Find(context_label,true)
      if hwnd then
        local found,index=pcall(r.DockIsChildOfDock,hwnd)
        index=found and math.tointeger(index)
        if index and index>=0 and index<16 then id=~index end
      end
    end

    local lp=state.layout_profiles
    if not lp then return end
    local previous_sample=state._observed_dock_id
    state._observed_dock_id=id
    -- REAPER can report an intermediate node while the tab is being moved.
    if previous_sample~=id then return end
    local last=id~=0 and id or lp.last_dock_id
    if lp.dock_id~=id or lp.last_dock_id~=last then
      lp.dock_id,lp.last_dock_id=id,last
      if state.save_layout_profiles then state.save_layout_profiles() end
    end
  end
  local ctx = r.ImGui_CreateContext(context_label)
  disable_native_nav(ctx)
  if not ctx then
    r.ShowMessageBox("Could not create a ReaImGui context.", "JKK Media Browser", 0)
    return false
  end

  local theme, theme_error, theme_path, theme_absent = ThemeBridge.load(script_dir)
  if theme then
    local theme_ok, preflight_error = ThemeBridge.preflight(ctx, theme)
    if not theme_ok then
      theme_error = preflight_error
      theme = nil
      -- The preflight may have partially initialized resources. Destroy this
      -- context and create a fresh one before falling back to default styling.
      if type(r.ImGui_DestroyContext) == "function" then pcall(r.ImGui_DestroyContext, ctx) end
      ctx = r.ImGui_CreateContext(context_label)
      disable_native_nav(ctx)
      if not ctx then
        r.ShowMessageBox("JKK Theme preflight failed and a clean ReaImGui context could not be created.\n\n" .. tostring(theme_error), "JKK Media Browser", 0)
        return false
      end
    end
  end

  -- Load the Media Browser's isolated copy of the attached Theme Manager.
  -- It does not register _G.JKK_Theme or write shared JKK_Theme ExtState.
  local local_theme,local_theme_error
  local local_loaded,local_result=pcall(require,'ui.theme.media_theme')
  if local_loaded and type(local_result)=='table' then
    local_theme=local_result
    local passed,err=ThemeBridge.preflight(ctx,local_theme)
    if not passed then
      local_theme=nil
      local_theme_error=tostring(err)
      -- Recreate a clean context after an incomplete style/font push.
      if type(r.ImGui_DestroyContext)=='function' then pcall(r.ImGui_DestroyContext,ctx) end
      ctx=r.ImGui_CreateContext(context_label)
      disable_native_nav(ctx)
      if not ctx then
        r.ShowMessageBox('Could not restore the theme context.\n'..local_theme_error,'JKK Media Browser',0)
        return false
      end
      if theme then
        local restored,restore_error=ThemeBridge.preflight(ctx,theme)
        if not restored then theme_error=restore_error;theme=nil end
      end
    end
  else
    local_theme_error=tostring(local_result)
  end
  -- Without a usable shared JKK_Theme the browser simply runs on its own
  -- independent theme, as if that had always been the only option.
  local use_local_theme=(layout_profiles.theme_mode=='local' or not theme)
  if use_local_theme and local_theme then
    local initialized,init_error=pcall(local_theme.EnsureInitialized,theme~=nil)
    if not initialized then
      local_theme_error=tostring(init_error)
      local_theme=nil
    end
  end

  -- Only report a shared theme that is installed but broken, and only when
  -- no independent theme can take over. "Not installed" is never an error.
  if not theme and theme_error and not theme_absent and not local_theme
      and layout_profiles.theme_mode~='local' and r.ShowMessageBox then
    r.ShowMessageBox("The shared JKK Theme could not be loaded. The browser will continue with default ReaImGui styling.\n\n" .. tostring(theme_error) .. "\n\nExpected location:\nScripts/JKK_ReaTools/JKK_Shared/Modules/JKK_Theme_Core.lua", "JKK Media Browser — Theme Notice", 0)
  end

  -- ListClipper instances are context-bound ReaImGui resources. Create one
  -- persistent instance per independently clipped panel and attach both to
  -- this context. Panels must never create clippers from their draw functions.
  local folder_clipper, folder_clipper_error = ListClipper.create(ctx)
  local project_folder_clipper = ListClipper.create(ctx)
  local results_clipper, results_clipper_error = ListClipper.create(ctx)
  local folder_suggest_clipper = ListClipper.create(ctx)

  local default_result_profile = layout_profiles.results and layout_profiles.results.slots
    and layout_profiles.results.slots[1]
  -- This table ID depends on column configuration read during DB discovery.
  -- Fix it only AFTER model initialization, not before the UI first frame.
  local search_tabs=SearchTabs.ensure(layout_profiles)
  Shortcuts.ensure(layout_profiles)
  Thesaurus.ensure(layout_profiles)
  SearchSuggestions.ensure(layout_profiles)
  Favorites.ensure(layout_profiles)
  Collections.ensure(layout_profiles)
  local state = {
    search_tabs = search_tabs,
    layout_profiles = layout_profiles,
    layout_profile_path = profile_path,
    user_data_dir = private.dir,
    save_layout_profiles = function()
      local success, save_error = LayoutProfiles.save(profile_path, layout_profiles)
      if not success then
        -- Keep the settings error available without opening REAPER's console.
      end
      return success
    end,
    open = true,
    query_input = '',
    search_chips = {},
    filter_blocks = nil,
    default_filter_op = "and",
    search_session_active = false,
    lock_new_filters = layout_profiles.filter_defaults and layout_profiles.filter_defaults.lock_new == true,
    show_inspector = layout_profiles.inspector_visible ~= false,
    show_left = layout_profiles.left_visible ~= false,
    focus_search_first = true,
    selected_item_id = nil,
    left_width = 255,
    right_width = 315,
    bottom_height = 330,
    left_extend_top = layout_profiles.left_extend_top==true,
    left_extend_bottom = layout_profiles.left_extend_bottom==true,
    right_extend_top = layout_profiles.right_extend_top==true,
    right_extend_bottom = layout_profiles.right_extend_bottom==true,
    notice = (#private.warnings>0 and table.concat(private.warnings,'; ')) or model.column_config_warning,
    shared_theme = theme,
    local_theme = local_theme,
    local_theme_error = local_theme_error,
    theme = (use_local_theme and local_theme) or theme or local_theme,
    jkk_theme_absent = theme_absent == true,
    theme_warning = (not theme) and theme_error or nil,
    column_manager_open = false, -- legacy flag: Columns now belongs to Settings
    column_label_buffers = {},
    column_add_source = "user",
    column_add_key = "",
    column_add_label = "",
    column_add_width = 130,
    column_add_search = true,
    column_add_register = true,
    column_add_preset_label = nil,
    folder_clipper = folder_clipper,
    project_folder_clipper = project_folder_clipper,
    results_clipper = results_clipper,
    folder_suggest_clipper = folder_suggest_clipper,
    folder_aliases = layout_profiles.folder_aliases,
    setup_required=false, db_int_private_dir=private.dir,
    db_int_model_ready=false, _startup_loading=true,
  }
  Hearing.load(state,r) -- volatile across script restarts, reset at REAPER exit
  DawTransfer.bind_browser(state)
  state.model=model -- playback history stores the last played row for global navigation
  -- Restore ONLY lightweight geometry and panel sizes. Session.restore
  -- touches search results and requires a complete index; it runs after DB
  -- initialization instead. Do not capture an empty search tab here.
  WindowSafety.restore(state,saved_session)
  for _,key in ipairs({'left_width','right_width','bottom_height'}) do
    local value=tonumber(saved_session[key])
    if value and value>=80 and value<4000 then state[key]=value end
  end
  if saved_session.inspector_visible~=nil then
    state.show_inspector=saved_session.inspector_visible~=false
  end

  -- Initialize with a normal-sized window, not a persisted fullscreen
  -- rectangle copied from a different monitor. The per-frame constraints
  -- belong next to Begin() below (ImGui next-window settings are one-shot).
  state.window_width,state.window_height=WindowSafety.size(state.window_width,state.window_height)
  -- Keep saved windowed position (including negative X for a left monitor).
  -- Only first launch/no previous geometry uses the main monitor's center.
  local has_saved_position=type(state.window_x)=='number' and type(state.window_y)=='number'
  local first_work=ViewportSafe.rect(r,ctx,'main','work','ui/app.lua:startup_main_viewport')
  if first_work then
    -- Correct offscreen geometry only after validating the native viewport.
    local saved_work=WindowSafety.saved_monitor(state,first_work,r)
    state._startup_geometry_repaired=WindowSafety.startup_fit(state,saved_work)
    state.window_monitor_work=saved_work
    state.window_viewport_work=saved_work
  end
  -- The setup wizard is intentionally a compact window. Preserve the
  -- original browser rectangle and restore it after setup is finished.
  -- Force the first launch rectangle. ImGui may have its OWN saved .ini
  -- geometry; passing no condition allows that old rectangle to win.
  -- The splash owns the first ImGui Begin. Never leave browser next-window
  -- geometry queued for it: restore the browser's saved rectangle on the
  -- first real browser Begin, AFTER the splash has disappeared.
  state._initial_browser_geometry_pending=true
  StartupInit.start(state,model)
  local function complete_initialization(loaded,load_error)
    if not loaded and #(Store.list() or {})>0 then
      state._startup_error=tostring(load_error or 'Database initialization failed')
      state._startup_loading=false
      return
    end
    state.setup_required=not Store.setup_done(private.dir) or not loaded
    state.db_int_model_ready=loaded and true or false
    if not state.notice and model.column_config_warning then
      state.notice=model.column_config_warning
    end
    if default_result_profile and default_result_profile.table_id=='media_results_persistent' then
      default_result_profile.table_id=model:get_column_table_id()
    end
    if model.engine_notice and not state.notice then state.notice=model.engine_notice end
    -- Result ids are engine-specific: forget selections saved by the other engine.
    local foreign_ids=(saved_session.database_engine or 'filelist')~=model.engine
    Session.drop_foreign_ids(saved_session,model.engine)
    if foreign_ids then
      for _,slot in ipairs(state.search_tabs and state.search_tabs.slots or {}) do slot.selected_item_id=nil end
    end
    if loaded then
      local ok,why=pcall(Session.restore,state,model,saved_session,
        {skip_geometry=true,skip_database_reload=true})
      if not ok then state.notice='Workspace restore skipped: '..tostring(why) end
    end
    Thesaurus.rebuild_blocks(state)
    model.collections=Collections.ensure(layout_profiles).slots
    SearchTabs.capture(state,model)
    SearchNavigation.load(state,model,r)
    state._native_tab_resync=2
    if state.setup_required then
      -- Keep the user's normal browser geometry intact. Setup window size
      -- and placement are applied before ImGui_Begin on EVERY setup frame.
      state._setup_restore_window={x=state.window_x,y=state.window_y,
        w=state.window_width,h=state.window_height}
      state._repair_window_next=nil
      state._initial_browser_geometry_pending=nil
      state._reopen_maximized=nil
      state.maximized=false
      state.restore_window_next=false
    end
    state._startup_loading=false
    state._startup_ready=true
  end
  local context_destroyed = false
  local function context_valid()
    if context_destroyed or not ctx then return false end
    if type(r.ImGui_ValidatePtr) == "function" then
      local ok, valid = pcall(r.ImGui_ValidatePtr, ctx, "ImGui_Context*")
      return ok and valid == true
    end
    return true
  end

  local function destroy_context()
    pcall(require('sound_character.service').close,model)
    -- Full exit must release Resident ownership even if the native UI context
    -- was previously destroyed by Hide. The search model still belongs here.
    if resident then resident:release() end
    if context_destroyed then
      if not state._session_shutdown_saved and state._startup_ready
         and not state._ui_fatal_error then
        pcall(Session.persist,state,model,true)
        pcall(SearchNavigation.persist,state,r,true)
        state._session_shutdown_saved=true
      end
      pcall(BottomPanel.close,state,true)
      pcall(DawTransfer.cancel_pending)
      pcall(StartupInit.cancel,state,model)
      pcall(DatabaseUpdate.cancel,state)
      pcall(DBManager.cancel_pending,state)
      pcall(DBIntegration.cancel_pending,state)
      pcall(require('ui.project.unreal_project').close,state,model,true)
      return
    end
    -- Exit the Resident Core only on full shutdown or fatal UI failure.
    -- Never release ownership when the ordinary window is merely hidden.
    local was_valid = context_valid()
    context_destroyed = true
    -- Release selected PCM source, unfinished spectrogram reader and other
    -- visualizer resources before destroying the ReaImGui context.
    if not state._ui_fatal_error and state._startup_ready then
      pcall(Session.persist, state, model, true)
      pcall(SearchNavigation.persist,state,r,true)
      state._session_shutdown_saved=true
    end
    pcall(BottomPanel.close, state, not was_valid or state._ui_fatal_error)
    pcall(DawTransfer.cancel_pending)
    pcall(StartupInit.cancel,state,model)
    pcall(DatabaseUpdate.cancel,state)
    pcall(DBManager.cancel_pending,state)
    pcall(DBIntegration.cancel_pending,state)
    pcall(Artwork.close, ctx, state, not was_valid or state._ui_fatal_error)
    ArrangeDrag.cancel(state)
    pcall(require('ui.project.unreal_project').close,state,model,true)

    -- Detach explicitly before destroying the context so the attached resource
    -- references can be released cleanly. Context destruction is still guarded
    -- in case the extension has already invalidated a resource after an error.
    if was_valid and not state._ui_fatal_error then
      ListClipper.release(ctx, state.folder_clipper)
      ListClipper.release(ctx, state.project_folder_clipper)
      ListClipper.release(ctx, state.results_clipper)
      ListClipper.release(ctx, state.folder_suggest_clipper)
    end
    state.folder_clipper = nil
    state.project_folder_clipper = nil
    state.results_clipper = nil
    state.folder_suggest_clipper = nil

    if was_valid and type(r.ImGui_DestroyContext) == "function" then
      pcall(r.ImGui_DestroyContext, ctx)
    end
  end

  -- Hidden resident sessions should retain the expensive search model, NOT a
  -- stale native ReaImGui window. In particular, Windows may recreate native
  -- window/viewport state when the user Alt-Tabs to another application.
  -- Destroy ONLY the UI context when hiding; rebuild it on the next show.
  -- This also frees fonts, image textures and callback pointers tied to ctx.
  local function suspend_ui_context()
    if context_destroyed then return end
    local valid=context_valid()
    pcall(BottomPanel.close,state,not valid)
    pcall(Artwork.close,ctx,state,not valid)
    if valid then
      ListClipper.release(ctx,state.folder_clipper)
      ListClipper.release(ctx,state.project_folder_clipper)
      ListClipper.release(ctx,state.results_clipper)
      ListClipper.release(ctx,state.folder_suggest_clipper)
      -- Both theme implementations can own ReaImGui fonts. The shared
      -- JKK_Theme_Core (external to this project) must not keep fonts from
      -- this context when a new context is created on the next Show.
      -- Wrapper records avoid ipairs() stopping when the shared theme is nil.
      local released={}
      for _,slot in ipairs({{theme=state.shared_theme},{theme=state.local_theme}}) do
        local font_theme=slot.theme
        if font_theme and not released[font_theme] then
          released[font_theme]=true
          if type(font_theme.ReleaseContextFonts)=='function' then
            pcall(font_theme.ReleaseContextFonts,ctx)
          end
        end
      end
    end
    state.folder_clipper=nil
    state.project_folder_clipper=nil
    state.results_clipper=nil
    state.folder_suggest_clipper=nil
    state.search_suggest_input_callback=nil
    state.search_suggest_kind=nil
    state.search_suggest_rect=nil
    state._search_ctx=nil
    state._jkk_theme_ctx=nil
    state._resident_focus_next=nil
    context_destroyed=true
    if valid and type(r.ImGui_DestroyContext)=='function' then
      pcall(r.ImGui_DestroyContext,ctx)
    end
    ctx=nil
  end

  local function resume_ui_context()
    if not context_destroyed then return context_valid() end
    local created, new_ctx=pcall(r.ImGui_CreateContext,context_label)
    if not created or not new_ctx then
      return false,'Could not recreate the ReaImGui context: '..tostring(new_ctx)
    end
    ctx=new_ctx
    disable_native_nav(ctx)
    context_destroyed=false
    -- IMPORTANT: the external JKK_Theme_Core has a private font cache keyed
    -- by ReaImGui context. The OS/extension may reuse the same pointer value
    -- for a DIFFERENT context on a rapid Hide -> Show, so preflighting the
    -- old theme table is insufficient: its cached ImGui_Font* may be stale.
    -- Load a FRESH module instance for each new context, independent of
    -- whether the external theme exports ReleaseContextFonts().
    local fresh_shared,shared_error,_,shared_absent=ThemeBridge.load(script_dir)
    state.shared_theme=fresh_shared
    theme=fresh_shared -- drop the original startup module reference too
    state.jkk_theme_absent=shared_absent==true
    if not fresh_shared and not shared_absent then
      state.theme_warning='Shared theme reload: '..tostring(shared_error)
    else
      state.theme_warning=nil
    end
    -- Check shared and local independently. A missing shared theme must NOT
    -- cause ipairs to skip the available local fallback.
    local function validate_theme(candidate,which)
      if not candidate then return nil end
      local valid_theme,why=ThemeBridge.preflight(ctx,candidate)
      if valid_theme then return candidate end
      state.notice=which..' theme recovery: '..tostring(why)
      return nil
    end
    state.shared_theme=validate_theme(state.shared_theme,'Shared')
    state.local_theme=validate_theme(state.local_theme,'Local')
    state.theme=(state.layout_profiles.theme_mode=='local' and state.local_theme)
      or state.shared_theme or state.local_theme
    state.folder_clipper=ListClipper.create(ctx)
    state.project_folder_clipper=ListClipper.create(ctx)
    state.results_clipper=ListClipper.create(ctx)
    state.folder_suggest_clipper=ListClipper.create(ctx)
    state._window_monitor_probe=nil
    -- Preserve geometry while allowing the native window to be created anew.
    if not state.maximized then
      state._repair_window_next={x=state.window_x,y=state.window_y,
        w=state.window_width,h=state.window_height}
    end
    return true
  end

  -- Closing the browser window is NOT the same as terminating its model.
  -- Keep search/index/facet/tabs in this deferred Lua heap until REAPER exits
  -- or the separate FULL EXIT action explicitly asks to terminate the core.
  local function hide_browser()
    pcall(require('sound_character.service').pause,model)
    if state._resident_hidden then return end
    state._resident_hidden=true
    if state._startup_ready then
      pcall(Session.persist,state,model,true)
      pcall(SearchNavigation.persist,state,r,true)
    end
    -- Stop audition immediately, but retain its configuration and current
    -- visualizer/index objects for a truly warm reopen.
    if state.audio_preview then pcall(state.audio_preview.stop,state.audio_preview) end
    pcall(require('ui.project.unreal_project').close,state)
    pcall(ArrangeDrag.cancel,state,r)
    pcall(DawTransfer.cancel_pending)
    pcall(DatabaseUpdate.cancel,state)
    pcall(DBManager.cancel_pending,state)
    pcall(DBIntegration.cancel_pending,state)
    state.pending_folder_action=nil
    -- Where the user was looking. Reopening rebuilds the ImGui windows, so
    -- without this both lists would come back at the top.
    local live=state._results_last_scroll
    state._hidden_scroll={results_x=live and live.x or 0,results_y=live and live.y or 0,
      folder_y=state._folder_last_scroll or 0}
    -- Auxiliary windows are owned by the UI, not the persistent search core.
    state.settings_window_open=false
    state.db_edit_window_open=false
    state.db_update_window_open=false
    state.shortcuts_window_open=false
    state._settings_focus_state=nil
    FocusReturn.reset(state)
    suspend_ui_context()
  end

  local function show_browser(launcher_time)
    if state.open then return end
    state.open=true
    state._resident_hidden=false
    -- Rebuild the preview in a stopped state on warm Show. Keeping the
    -- Auto-Play preference must NOT immediately replay the old selection.
    -- The next deliberate item selection re-enables normal Auto-Play.
    state.suppress_initial_autoplay=true
    -- New native window gets its initial focus from ReaImGui. Forcing a
    -- SetNextWindowFocus on the first frame after an external Alt-Tab is
    -- unnecessary and has been implicated in native focus transitions.
    state._resident_focus_next=nil
    FocusReturn.reset(state)
    -- Put both lists back where they were when the browser was hidden.
    local saved=state._hidden_scroll
    if saved then
      if not state.search_tab_scroll_pending then
        state.search_tab_scroll_pending={x=saved.results_x or 0,y=saved.results_y or 0}
      end
      state._folder_scroll_pending={y=saved.folder_y or 0}
    end
    -- Search tabs, filters, selected item, model.index
    -- deliberately stay intact. No Session.restore or model:initialize here.
  end

  local function process_startup()
    -- Background work continues cooperatively even when the user hides the
    -- first-start shell. This lets the next opener use the warmed index.
    if not state._startup_loading or state._startup_error then return end
    if (state._startup_shell_frames or 0)<2 and state.open then return end
    if state._startup_retry_pending then
      state._startup_retry_pending=nil
      StartupInit.start(state,model)
    end
    local done,loaded,load_error=StartupInit.tick(state,model)
    if done then
      local completed,why=pcall(complete_initialization,loaded,load_error)
      if not completed then
        state._startup_error='Workspace initialization failed: '..tostring(why)
        state._startup_loading=false
      elseif state._startup_ready then
        -- Keep the standalone splash visible on initialization errors so
        -- Retry/Close remain usable; finish only when the real browser or
        -- first-run wizard can replace the splash.
        StartupSplash.finish()
      end
    end
  end

  local loop
  local function draw_cycle()
    if resident then
      -- Process mailbox *before* checking UI context: hidden cores deliberately
      -- have no ReaImGui context, while search/index RAM remains resident.
      local command,when=resident:poll()
      if command=='lost_owner' or command=='exit' then
        destroy_context()
        return
      elseif command=='reveal_source' then
        -- A pending action opens the browser but never shifts REAPER's edit
        -- cursor, transport or media items. If startup is still warming,
        -- keep only the latest one-shot request until the index is ready.
        state._source_reveal_request=when
        if state._resident_hidden then
          local recovered,why=resume_ui_context()
          if not recovered then
            state._ui_fatal_error=true
            destroy_context()
            if type(r.ShowMessageBox)=='function' then
              r.ShowMessageBox(tostring(why),'JKK Resident Core',0)
            end
            return
          end
        end
        if not state.open then show_browser() end
      elseif command=='search' then
        -- External search (JKK_Search). Runs in the CURRENT tab with the
        -- browser's own engine once the index is ready; only the latest
        -- request is kept. Shows/resumes the browser, never toggles it off.
        state._external_search_request=when
        if state._resident_hidden then
          local recovered,why=resume_ui_context()
          if not recovered then
            state._ui_fatal_error=true
            destroy_context()
            if type(r.ShowMessageBox)=='function' then
              r.ShowMessageBox(tostring(why),'JKK Resident Core',0)
            end
            return
          end
        end
        if state.open then state._resident_focus_next=true else show_browser() end
      elseif command=='toggle' or command=='show' then
        if command=='show' or not state.open then
          if state._resident_hidden then
            local recovered,why=resume_ui_context()
            if not recovered then
              state._ui_fatal_error=true
              destroy_context()
              if type(r.ShowMessageBox)=='function' then
                r.ShowMessageBox(tostring(why),'JKK Resident Core',0)
              end
              return
            end
          end
          show_browser(when)
        else
          state.open=false
        end
      end
      if not state.open then
        hide_browser()
        -- Never poke an old viewport/window handle during a hidden defer
        -- cycle. Only the Lua model and REAPER mailbox stay live.
        process_startup()
        -- A paused large-cache decoder must not keep Lua GC disabled while
        -- the resident browser stays hidden for an arbitrarily long time.
        pcall(require('storage.cold_snapshot').resume_gc_if_suspended)
        if state._startup_ready then
          -- Project scans are completely paused while Resident is hidden.
          ColdSnapshotWriter.tick(model)
          pcall(SearchBridge.tick,state,model)
        end
        resident:pulse(false)
        r.defer(loop)
        return
      end
      resident:pulse(true)
    elseif not state.open then
      destroy_context()
      return
    end
    if not context_valid() then destroy_context(); return end
    if state._source_reveal_request and state._startup_ready and not state.setup_required then
      local request=state._source_reveal_request
      state._source_reveal_request=nil
      local worked,success,why=pcall(SourceReveal.open,state,model,request)
      if not worked then
        state.notice='Source Reveal failed: '..tostring(success)
      elseif not success then
        state.notice='Source Reveal: '..tostring(why)
      end
    end
    if state._external_search_request and state._startup_ready and not state.setup_required then
      local request=state._external_search_request
      state._external_search_request=nil
      local worked,result,why=pcall(SearchBridge.apply,state,model,request)
      if not worked then
        state.notice='JKK Search request failed: '..tostring(result)
      elseif not result and why then
        state.notice='JKK Search: '..tostring(why)
      end
    end
    if state._startup_ready and not state.setup_required then
      pcall(SearchBridge.tick,state,model)
      CurrentProject.tick(state,model)
      require('ui.project.unreal_catalog').tick(state,model)
      FindUsage.tick(state)
      MissingCandidates.tick(state,model)
    end
    local theme_style_vars, theme_style_colors = 0, 0
    local theme_font_pushed = false
    local window_began = false
    -- Snapshot the foreground auxiliary before any ImGui widgets can close it.
    local aux_before_draw=FocusReturn.capture_aux_close(state,r)
    -- Apply mode changes on the NEXT frame, never midway through a style stack.
    state.theme = (state.layout_profiles.theme_mode=='local' and state.local_theme) or state.shared_theme or state.local_theme
    local active_theme=state.theme
    local ok, error_message = xpcall(function()
      if state.theme then
        theme_style_vars, theme_style_colors = state.theme.ApplyTheme(ctx, 1.0)
        state.theme.PushFont(ctx, 1.0, "base")
        theme_font_pushed = true
      end

      if type(r.ImGui_Col_ModalWindowDimBg)=='function' and type(r.ImGui_PushStyleColor)=='function' then
        r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ModalWindowDimBg(),0x00000059)
        theme_style_colors=(theme_style_colors or 0)+1
      end

      local splash_active=(state._startup_loading or state._startup_error) and StartupSplash.active()
      -- Only COLD starts use this fixed, undraggable splash window. A warm
      -- Resident reopen skips startup and immediately draws the main browser.
      local flags = type(r.ImGui_WindowFlags_NoCollapse) == "function"
        and r.ImGui_WindowFlags_NoCollapse() or 0
      -- The main browser can be docked in a REAPER docker (header right-click
      -- > Dock / Undock). It has no native title bar, so it is never docked by
      -- accident. Splash/setup windows keep their own NoDocking flags.
      local docking_api=type(r.ImGui_SetNextWindowDockID)=='function'
      if not docking_api and type(r.ImGui_WindowFlags_NoDocking)=='function' then
        flags=flags | r.ImGui_WindowFlags_NoDocking()
      end
      -- Re-dock on launch if the browser was docked last time.
      if docking_api and not splash_active and not state.setup_required and not state._dock_restored then
        state._dock_restored=true
        local saved=LayoutProfiles.valid_dock_id(state.layout_profiles and state.layout_profiles.dock_id)
        if saved and saved~=0 and state.request_dock==nil then state.request_dock=saved end
      end
      if docking_api and not splash_active and state.request_dock~=nil then
        local id=LayoutProfiles.valid_dock_id(state.request_dock) or 0
        state.request_dock=nil
        state._observed_dock_id=nil
        r.ImGui_SetNextWindowDockID(ctx,id,type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0)
        if id==0 and valid_browser_rect({x=state.window_x,y=state.window_y,w=state.window_width,h=state.window_height}) then
          -- Undock: return to the last floating rectangle.
          state._repair_window_next={x=state.window_x,y=state.window_y,w=state.window_width,h=state.window_height}
        end
        state._window_anim=nil
      end
      local window_title='JKK MEDIA BROWSER'
      if splash_active then
        window_title,flags=StartupSplash.begin_window(ctx,r,state)
      else
        if type(r.ImGui_WindowFlags_NoTitleBar)=='function' then
          flags=flags | r.ImGui_WindowFlags_NoTitleBar()
        end
        if type(r.ImGui_WindowFlags_NoNavInputs)=='function' then
          flags=flags | r.ImGui_WindowFlags_NoNavInputs()
        end
        if state._initial_browser_geometry_pending then
          state._initial_browser_geometry_pending=nil
          -- The first native viewport is often invalid while the splash is
          -- being created. Its saved X/Y may therefore still be nil when the
          -- database becomes ready. Re-evaluate monitor geometry at the FIRST
          -- real browser frame, never submit nil to ImGui_SetNextWindowPos.
          local work=state.window_monitor_work or
            ViewportSafe.rect(r,ctx,'main','work','ui/app.lua:browser_after_splash')
          if work then
            local monitor=WindowSafety.saved_monitor(state,work,r)
            WindowSafety.startup_fit(state,monitor)
            state.window_monitor_work=monitor
            state.window_viewport_work=monitor
          end
          if not state._repair_window_next and not state.maximized then
            state._repair_window_next={x=state.window_x,y=state.window_y,
              w=state.window_width,h=state.window_height}
          end
        end
      end
      if not splash_active and not state.setup_required and state._setup_restore_window then
        state._repair_window_next=state._setup_restore_window
        state._setup_restore_window=nil
      end
      -- JKK_SETUP_UI_CENTER_LOCK_261120
      if not splash_active and state.setup_required then
        local setup_w,setup_h=DBIntegration.setup_dimensions(state)
        SetupLayout.prepare(ctx,r,state,setup_w,setup_h,ViewportSafe)
        flags=flags | SetupLayout.flags(r)
      end
      if not splash_active and state._repair_window_next and not state.maximized then
        -- Apply ONLY before Begin: changing native size inside Begin can
        -- invalidate ReaImGui child windows during Windows resize events.
        local target=state._repair_window_next
        state._repair_window_next=nil
        local always=type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0
        -- Apply valid dimensions independently of position. If X/Y are not
        -- available yet, let ImGui place the first browser window safely.
        local placed,sized=WindowSafety.apply_next_rect(r,ctx,target,always)
        if placed then state.window_x,state.window_y=target.x,target.y end
        if sized then state.window_width,state.window_height=target.w,target.h end
      end
      local anim_rect=(not splash_active and not state.setup_required and not state.docked) and window_anim_rect(state) or nil
      if state.docked and not splash_active then
        -- Docked: the REAPER docker owns position and size.
      elseif anim_rect then
        -- Maximize / restore animation frame (the final rect is applied by
        -- the branches below once the animation has finished).
        local always=type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0
        WindowSafety.apply_next_rect(r,ctx,anim_rect,always)
      elseif not splash_active and state.maximized then
        local target=state.maximize_target
        if target then
          local always=type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0
          WindowSafety.apply_next_rect(r,ctx,target,always)
        end
      elseif not splash_active and state._restore_rect and not state.setup_required then
        local q=state._restore_rect
        local always=type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0
        if valid_browser_rect(q) then
          -- Use the safe helper if this production build provides it;
          -- otherwise strictly validate before each native call.
          if type(WindowSafety.apply_next_rect)=='function' then
            WindowSafety.apply_next_rect(r,ctx,q,always)
          else
            if type(r.ImGui_SetNextWindowPos)=='function' then
              r.ImGui_SetNextWindowPos(ctx,q.x,q.y,always)
            end
            if type(r.ImGui_SetNextWindowSize)=='function' then
              r.ImGui_SetNextWindowSize(ctx,q.w,q.h,always)
            end
          end
          state.window_x,state.window_y=q.x,q.y
          state.window_width,state.window_height=q.w,q.h
          state._restore_frames=(state._restore_frames or 1)-1
          if state._restore_frames<=0 then state._restore_finish_pending=true end
        else
          state._restore_rect=nil
          state._restore_frames=nil
        end
      end
      -- ReaImGui sizing limits are one-shot, and must immediately precede
      -- Begin(). Never apply a larger minimum than the monitor can display.
      local min_w,min_h
      if state.setup_required then min_w,min_h=540,420
      else min_w,min_h=WindowSafety.minimum(state.maximized and state.maximize_target or state.window_monitor_work) end
      if not splash_active and not state.setup_required and not state.docked and type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
        r.ImGui_SetNextWindowSizeConstraints(ctx,min_w,min_h,10000,10000)
      end
      -- Closing Settings/Edit & Rescan/etc. returns focus to the browser,
      -- independently of the optional Alt+Tab restore feature. Consume only
      -- once, after the auxiliary's previous native frame has ended.
      local return_from_aux=FocusReturn.consume_main_close_focus(state,r)
      local return_from_external=FocusReturn.consume_browser_imgui(state,r)
      local source_reveal_focus=FocusReturn.consume_source_reveal_focus(state,r)
      if state._resident_focus_next or return_from_aux or return_from_external or source_reveal_focus then
        state._resident_focus_next=nil
        if type(r.ImGui_SetNextWindowFocus)=='function' then
          r.ImGui_SetNextWindowFocus(ctx)
        end
      end
      local visible, open = r.ImGui_Begin(ctx, window_title, state.open, flags)
      window_began = visible
      if not splash_active and not state.setup_required then observe_browser_dock(ctx,state) end
      state.open = open
      if visible and state.open then
        if not splash_active and not state.setup_required then
          FocusReturn.observe_window(state,r,ctx,'browser')
        end
        if splash_active then
          -- The viewport can become valid only AFTER the first ImGui_Begin.
          -- Capture it during the splash so the browser has a monitor work
          -- rectangle when its saved X/Y were absent at startup.
          if not state.window_monitor_work then
            local work=current_viewport_work(ctx)
            if work then
              state.window_monitor_work=work
              state.window_viewport_work=work
            end
          end
          -- Don't record splash position/size as the user's browser geometry.
          draw_startup_shell(ctx,state)
        else
          local x,y=r.ImGui_GetWindowPos(ctx)
          local w,h=r.ImGui_GetWindowSize(ctx)
          -- Live browser rectangle (ImGui coords) for the native file-drag hand-off.
          state._browser_rect={x=x,y=y,w=w,h=h}
          if not state.maximized and not state._restore_rect and not state.setup_required and not state.docked then
            state.window_x,state.window_y=x,y
          end
          state.window_viewport_work=current_viewport_work(ctx) or state.window_viewport_work
          local safe_w,safe_h
          if state.setup_required then
            safe_w,safe_h=DBIntegration.setup_dimensions(state)
          else
            -- A floating viewport can be the size of its window. Resolve the
            -- OS monitor separately, and refresh the work area as the window moves.
            local probe=state._window_monitor_probe
            if not probe or math.abs(x-probe.x)>=32 or math.abs(y-probe.y)>=32 then
              state._window_monitor_probe={x=x,y=y}
              state.window_monitor_work=WindowMonitor.work_area(ctx) or state.window_monitor_work
            end
            safe_w,safe_h=WindowSafety.minimum(state.window_monitor_work)
          end
          if not state.maximized and not state._restore_rect and not state.docked and type(w)=='number' and type(h)=='number' then
            if w<safe_w or h<safe_h then
              -- SetNextWindowSize takes effect on the next Begin. Keep rendering
              -- the current frame without submitting invalid child dimensions.
              state._repair_window_next={w=math.max(w,safe_w),h=math.max(h,safe_h)}
            elseif not state.setup_required then
              state.window_width,state.window_height=w,h
            end
          end
          if state.setup_required then
            DBIntegration.draw_wizard(ctx,state,model)
          else
            -- The Inspector metadata table is meaningful even between text items.
            -- Reset its bounds before the right panel measures the current frame.
            state._jkk_metadata_selection_rect=nil
            state._results_focus_rect=nil
            state._jkk_results_blank_selection_rect=nil
            draw_layout(ctx, model, state)
            if type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,0)
                and type(r.ImGui_GetMousePos)=='function' then
              local mx,my=r.ImGui_GetMousePos(ctx)
              local rect=state._results_focus_rect
              if not (rect and mx>=rect.x1 and mx<rect.x2
                  and my>=rect.y1 and my<rect.y2) then
                state.results_typeahead_scope=false
              end
            end
            -- Complete clicks only within the Search Results table's blank area.
            -- Other windows and browser panels must preserve selection.
            if BlankSelectionRelease.update(ctx,state,r,Shortcuts.blocked(ctx,state,true)) then
              CenterPanel.clear_selection(state,model)
            end
          end
          if state._reopen_maximized and state._startup_ready and not state.setup_required then
            -- Restore the previous maximized state only after a valid native
            -- frame gives WindowMonitor the current monitor work area.
            state._reopen_maximized=nil
            local maximized_ok,maximized_message=maximize_toggle(state)
            if not maximized_ok and not state.docked then state.notice=maximized_message end
          end
          if state.request_maximize_toggle then
            state.request_maximize_toggle=nil
            local worked,message=maximize_toggle(state)
            if not worked then state.notice=message end
          end
          -- Only the MAIN browser and its child panes own application shortcuts.
          -- AnyWindow also matched the separate Settings/Edit DB windows, causing
          -- plain S while typing a database name to Send to REAPER.
          local flags = type(r.ImGui_FocusedFlags_RootAndChildWindows)=='function'
            and r.ImGui_FocusedFlags_RootAndChildWindows() or 0
          local focused = type(r.ImGui_IsWindowFocused)~='function'
            or r.ImGui_IsWindowFocused(ctx, flags)
          if focused and state._startup_ready and not state.setup_required then
            -- Confirmation dialogs own Enter/Escape; prevent browser navigation
            -- or global S shortcuts while a delete/rename dialog is open.
            if not Shortcuts.blocked(ctx,state,true) then
              Shortcuts.handle(ctx,state,model,BottomPanel)
              -- Native thumb buttons only when the browser, not a modal popup,
              -- owns input. REAPER/ReaImGui mouse buttons X1=3 and X2=4.
              if type(r.ImGui_IsMouseClicked)=='function' then
                if r.ImGui_IsMouseClicked(ctx,3) then
                  local _,err=SearchNavigation.back(state,model)
                  if err then state.notice=err end
                elseif r.ImGui_IsMouseClicked(ctx,4) then
                  local _,err=SearchNavigation.forward(state,model)
                  if err then state.notice=err end
                end
              end
            end
            if type(r.ImGui_SetNextFrameWantCaptureKeyboard) == 'function' then r.ImGui_SetNextFrameWantCaptureKeyboard(ctx,true) end
          end
          if state.open and state._startup_ready and not state.setup_required then
            LeftPanel.draw_folder_alias_editor(ctx,state)
            ProfileControls.draw_rename_window(ctx,state)
            SettingsWindow.draw(ctx,state,model)
            DBManager.draw(ctx,state,model)
            Favorites.draw_confirmation(ctx,state)
            Collections.draw_dialogs(ctx,state)
          end
        end -- browser only; the splash skips all browser UI/geometry/shortcuts
      end
      if visible then r.ImGui_End(ctx) end
      if state._restore_finish_pending then
        state._restore_finish_pending=nil
        state._restore_rect=nil
        state._restore_frames=nil
      end
      window_began = false
      SettingsWindow.after_window(state)
      -- Search suggestions stay interactive alongside the search field.
      if state.open and state._startup_ready and not state.setup_required then SearchSuggestions.draw_window(ctx,state) end
      -- Preview color window: non-modal, so the deck keeps redrawing behind it.
      if state.open and state._startup_ready and not state.setup_required then
        VizColorsWindow.draw(ctx,state)
        SausageMerge.draw(ctx,state,model)
      end
      -- Poll the OS mouse state even when the browser window has lost focus.
      -- REAPER Arrange is outside the browser's ReaImGui context.
      ArrangeDrag.tick(state,r)
      -- Cooperatively finish missing .reapeaks BEFORE any requested insert.
      -- Never run this inside a ReaImGui Begin/End pair.
      DawTransfer.tick()
      -- Arm a ONE-TIME return only if the foreground JKK auxiliary actually
      -- closed this frame (Esc / its close button / native close).
      FocusReturn.note_aux_closed(state,aux_before_draw,r)
      -- External -> REAPER Alt+Tab restoration remains separately opt-in.
      FocusReturn.tick(state,r)
      WindowLayer.tick(state,r)
    end, debug.traceback)

    -- A failure BEFORE Begin (e.g. invalid SetNextWindowPos) must unwind
    -- theme stacks, or ReaImGui reports Missing PopStyleColor on teardown.
    -- A failure INSIDE Begin may leave a child open: never pop blindly there.
    if (ok or not window_began) and context_valid() then
      if theme_font_pushed and active_theme then pcall(active_theme.PopFont, ctx) end
      if theme_style_colors > 0 and type(r.ImGui_PopStyleColor) == "function" then
        pcall(r.ImGui_PopStyleColor, ctx, theme_style_colors)
      end
      if theme_style_vars > 0 and type(r.ImGui_PopStyleVar) == "function" then
        pcall(r.ImGui_PopStyleVar, ctx, theme_style_vars)
      end
    end

    if not ok then
      state._ui_fatal_error=true
      state.open = false
      -- Immediately release private preview and context; never defer an extra
      -- draw cycle after the first error or attempt PopFont on a stale ctx.
      destroy_context()
      if type(r.ShowMessageBox) == "function" then
        r.ShowMessageBox("JKK Media Browser UI error:\n\n" .. tostring(error_message), "JKK Media Browser", 0)
      end
      return
    end
    -- Only resume expensive MediaDB work after the shell has been submitted.
    -- A second frame gives REAPER one paint opportunity before a large load.
    process_startup()
    if state.open then
      -- Execute Folder Directory context actions outside all ReaImGui
      -- Begin/End scopes. They share the ordinary progress, cancel and
      -- auto-index-reload lifecycle with Edit & Rescan.
      local folder_action=state.pending_folder_action
      state.pending_folder_action=nil
      if folder_action then
        local kind=folder_action.kind
        local ok,err
        if kind=='rescan_changed' or kind=='rescan_all' then
          ok,err=DBManager.start_folder_rescan(state,model,folder_action.path,
            kind=='rescan_all' and 'all' or 'changed')
        elseif kind=='cache' then
          ok,err=DBManager.start_folder_cache(state,model,folder_action.path,folder_action.mode,folder_action.overwrite)
        elseif kind=='analyze' then
          local svc=require('sound_character.service').ensure(model,state)
          ok,err=svc:analyze('folder',folder_action.overwrite,false,{path=folder_action.path})
        else err='Unknown folder action' end
        if not ok then state.notice='Folder operation: '..tostring(err) end
      end
      if state._startup_ready then
        DatabaseUpdate.tick(state)
        SausageMerge.tick(state,model) -- cooperative variation merge, one budget per frame
        DBManager.tick(state,model)
        MetadataEdit.tick(state,model)
        DBIntegration.tick(state,model)
        require('ui.database.index_reload').tick(state,model)
        ColdSnapshotWriter.tick(model) -- idle, cooperative derived-index cache publisher
        model:engine_tick(state) -- SQLite engine: background FileList save, purge of replaced libraries
        if model._sound_character then
          local worked,why=pcall(model._sound_character.tick,model._sound_character)
          if not worked then
            model._sound_character:cancel()
            model._sound_character:map_error(tostring(why))
          end
        end
        -- A slow search submitted last frame with "Searching..." shown (chips.submit defer_slow).
        if state.search_apply_deferred then require('ui.search.chips').tick_deferred(state,model) end
        -- Cooperative, opt-in .jkksp quota enforcement; never during startup.
        if not state.cache_policy_error then
          local quota_ok,quota_err=pcall(CachePolicy.tick,state)
          if not quota_ok then state.cache_policy_error=tostring(quota_err) end
        end
        pcall(Session.persist,state,model,false)
        pcall(SearchNavigation.persist,state,r,false)
      end
      -- Native OS file drag (blocks until the mouse is released): run it here,
      -- outside every ImGui window and BEFORE the next defer is scheduled.
      pcall(NativeFileDrag.run_pending,state,r)
      r.defer(loop)
    elseif resident then
      hide_browser()
      resident:pulse(false)
      r.defer(loop)
    else destroy_context() end
  end

  -- Additional guard for REAPER action termination outside normal window close.
  if type(r.atexit) == "function" then
    r.atexit(function()
      pcall(require('sound_character.service').close,model)
      if resident then resident:release() end
      if not state._session_shutdown_saved and not state._ui_fatal_error and state._startup_ready then
        pcall(Session.persist,state,model,true)
        pcall(SearchNavigation.persist,state,r,true)
        state._session_shutdown_saved=true
      end
      pcall(BottomPanel.close,state)
      pcall(DBManager.cancel_pending,state)
      pcall(DBIntegration.cancel_pending,state)
      -- The SQLite extension keeps connections for the whole REAPER session:
      -- release this browser's catalog connection on exit.
      if model and model.engine=='sqlite' then pcall(require('ui.model.sqlite_engine').close,model) end
      -- Also unlink optional Arrange drag ghost when REAPER terminates the
      -- action without taking the normal destroy_context() path.
      pcall(ArrangeDrag.cancel,state,r)
      pcall(DawTransfer.cancel_pending)
      pcall(StartupInit.cancel,state,model)
      pcall(require('ui.project.unreal_project').close,state,model,true)
    end)
  end
  local script_path=debug.getinfo(1,'S').source:sub(2):gsub('\\','/')
  local script_root=script_path:match('^(.*)/ui/app%.lua$')
  local meter=script_root and loadfile(script_root..'/../JKK_Shared/Modules/JKK_CallbackMeter.lua')
  loop=meter and meter().wrap(r,'JKK_MediaBrowser',draw_cycle) or draw_cycle
  r.defer(loop)
  return true
end

return M
