-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- JKK Media Browser: Miller Columns folder browser + Breadcrumb (Top layout).
--
-- * Folder selection reuses the Side tree's commands (Chips.select_folders /
--   Chips.select_project) and its right-click menu. No Miller-only search.
-- * HORIZONTAL SCROLL IS NEVER MOVED AUTOMATICALLY. New columns only grow
--   the scrollable range. ImGui's own clamp handles a shrunken range; the
--   user's last position is reapplied only when the area becomes visible
--   again (tab return, panel expand, layout switch, UI context rebuild).
-- * Folder names use Middle Ellipsis (display only; IDs use folder paths).
-- * Each column is virtualized with ListClipper; nothing walks the whole tree.
local MillerModel=require('ui.navigation.miller_model')
local NavLayout=require('ui.navigation.nav_layout')
local Ellipsis=require('ui.navigation.middle_ellipsis')
local ListClipper=require('ui.components.list_clipper')
local Splitter=require('ui.components.splitter')
local ChildGuard=require('ui.components.child_window_guard')
local Palette=require('ui.theme.theme_palette')
local Chips=require('ui.search.chips')
local Aliases=require('ui.panels.left.folder_aliases')
local Project=require('ui.project.current_project')
local Icons=require('ui.media.icons')
local M={}

M.SPLIT_W=6          -- EDIT HERE: drag boundary between columns
local ICON_W=14      -- folder icon
local PAD_L,GAP,ARROW_W,PAD_R=6,6,12,4
local CRUMB_MAX_W=220 -- one breadcrumb item (middle-ellipsized beyond this)

local function left_panel() return require('ui.panels.left') end

function M.state(state)
  state.nav=state.nav or {}
  local m=state.nav.miller
  if not m then
    m={target=nil,target_project=false,chain={},cols={},chain_dirty=true,
      synced_filter=nil,last_frame=-10,col_state={},hscroll={preferred_x=0},
      cache=Ellipsis.new_cache(),changed_in_top=false,anchor=nil,
      placeholder={path=Project.ROOT,name='Current Project',project_scope='root',children={},file_count=0}}
    state.nav.miller=m
  end
  return m
end

function M.set_target(m,path,project)
  m.target=path
  m.target_project=project==true
  m.chain_dirty=true
end

-- The forest changes only when the folder model is rebuilt (DB switch,
-- rescan, project refresh). Then the navigation path is revalidated (12.4).
local function current_forest(model,state,m)
  local roots=type(model.get_folder_roots)=='function' and model:get_folder_roots() or {}
  local show_project=(state.layout_profiles or {}).show_project_folder~=false
  local project=show_project and (model.project_tree or m.placeholder) or nil
  if m.forest==nil or m.forest_roots~=roots or m.forest_project~=project then
    m.forest_roots=roots
    m.forest_project=project
    m.forest=MillerModel.forest(roots,project)
    m.chain_dirty=true
  end
  return m.forest
end

local function resolve(m)
  if not m.chain_dirty then return end
  m.chain_dirty=false
  local chain,found=MillerModel.chain_to(m.forest,m.target,m.target_project)
  if m.target and not found then
    -- Missing folder: nearest valid ancestor, or the top level.
    m.target=#chain>0 and chain[#chain].path or nil
  end
  m.chain=chain
  m.cols=MillerModel.columns(m.forest,chain)
  m.chain_rev=(m.chain_rev or 0)+1
end

-- Called every Top-layout frame (cheap: two comparisons unless something
-- changed). Mirrors navigation selections (Side tree, history, Same Folder,
-- session restore) into the navigation path.
-- Visual restoration only: never runs a search.
function M.sync(state,model)
  local m=M.state(state)
  current_forest(model,state,m)
  local ff=model.folder_filter
  if ff~=m.synced_filter then
    m.synced_filter=ff
    if ff and MillerModel.key(ff)~=MillerModel.key(m.target) then
      local project=false
      for _,b in ipairs(state.filter_blocks or {}) do
        if b.kind=='folder' and not b.search_only and b.path==ff then project=b.project_only==true end
      end
      M.set_target(m,ff,project)
    end
  end
  if state.pending_folder_reveal then
    M.set_target(m,state.pending_folder_reveal,false)
    state.pending_folder_reveal=nil
  end
  resolve(m)
  return m
end

local function display_name(state,node)
  local original=(node.name and node.name~='') and node.name or tostring(node.path)
  local name=node.project_scope and original or Aliases.get(state.folder_aliases,node.path,original)
  return name,original
end
M.display_name=display_name

local function folder_blocks(state)
  local n=0
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='folder' or b.kind=='project' then n=n+1 end
  end
  return n
end

-- Explicit folder activation (click, breadcrumb, arrow key).
-- mods: {ctrl=bool, shift=bool}; items: the column holding node (Shift range).
function M.activate(state,model,node,items,mods)
  local m=M.state(state)
  mods=mods or {}
  local ctrl,shift=mods.ctrl==true,mods.shift==true
  local is_project=node.project_scope~=nil or node.path==Project.ROOT
  local err
  if is_project then
    _,err=Chips.select_project(state,model,(node.project_scope=='root' or node.path==Project.ROOT) and nil or node.path,
      {append=ctrl,toggle=ctrl and not shift})
  elseif not ctrl and not shift and folder_blocks(state)==1
      and left_panel().is_folder_selected(model,state,node.path) then
    -- Unchanged re-selection: only the navigation path changes, no search.
  else
    local paths={node.path}
    if shift and m.anchor then paths=MillerModel.range(items,m.anchor,node.path) end
    _,err=Chips.select_folders(state,model,paths,{append=ctrl,toggle=ctrl and not shift})
  end
  if not shift then m.anchor=node.path end
  state.folder_anchor_path=node.path
  M.set_target(m,node.path,is_project)
  m.synced_filter=model.folder_filter
  m.changed_in_top=true
  if err then state.notice=err end
end

-- Breadcrumb root ("Database Folder"): the Side tree's root row.
function M.activate_root(state,model)
  local m=M.state(state)
  local _,err=Chips.select_folder(state,model,nil)
  M.set_target(m,nil,false)
  m.anchor=nil
  state.folder_anchor_path=nil
  m.synced_filter=model.folder_filter
  m.changed_in_top=true
  if err then state.notice=err end
end

local function key_mods(r,ctx)
  local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
  return {
    ctrl=type(r.ImGui_Mod_Ctrl)=='function' and (mods & r.ImGui_Mod_Ctrl())~=0,
    shift=type(r.ImGui_Mod_Shift)=='function' and (mods & r.ImGui_Mod_Shift())~=0,
  }
end

local function font_key(r,ctx)
  local size=type(r.ImGui_GetFontSize)=='function' and r.ImGui_GetFontSize(ctx) or 0
  local font=type(r.ImGui_GetFont)=='function' and r.ImGui_GetFont(ctx) or ''
  local dpi=type(r.ImGui_GetWindowDpiScale)=='function' and r.ImGui_GetWindowDpiScale(ctx) or 1
  return string.format('%s|%.2f|%.3f',tostring(font),tonumber(size) or 0,tonumber(dpi) or 1)
end

local function begin_child(r,ctx,id,w,h,child_flags,window_flags)
  local parent=ChildGuard.current(r,ctx)
  local visible=r.ImGui_BeginChild(ctx,id,w,h,child_flags or 0,window_flags or 0)
  local scope=ChildGuard.scope(id,parent,ChildGuard.current(r,ctx))
  return visible,scope
end
local function end_child(r,ctx,scope)
  if not ChildGuard.entered(scope) then return end
  local safe,reason=ChildGuard.can_end(r,ctx,scope)
  if not safe then
    if reason=='foreign' then error('Nested ReaImGui child scope mismatch ('..scope.name..')',0) end
    return
  end
  r.ImGui_EndChild(ctx)
end

local function row_height(r,ctx)
  return math.max(24,(type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 22)+3)
end

-- One folder row: icon, middle-ellipsized name, sub-folder arrow.
local function draw_row(ctx,model,state,m,col,node,frame)
  local r=reaper
  local row_h=frame.row_h
  local is_root=node.project_scope=='root'
  r.ImGui_PushID(ctx,(node.project_scope and 'p:' or 'd:')..tostring(node.path))
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local w=frame.col_inner_w
  local pushed=0
  for _,key in ipairs({'ImGui_Col_Header','ImGui_Col_HeaderHovered','ImGui_Col_HeaderActive'}) do
    if type(r[key])=='function' and type(r.ImGui_PushStyleColor)=='function' then
      r.ImGui_PushStyleColor(ctx,r[key](),0x00000000);pushed=pushed+1
    end
  end
  local clicked=r.ImGui_Selectable(ctx,'##miller_row',false,0,0,row_h)
  if pushed>0 then r.ImGui_PopStyleColor(ctx,pushed) end
  local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) or false
  local in_filter=left_panel().is_folder_selected(model,state,node.path,node.project_scope)
  local on_path=col.selected==node
  local pal=frame.pal
  local dl=frame.dl
  if dl then
    local bg
    if in_filter then bg=pal.selected
    elseif on_path then bg=Palette.mix(pal.surface,pal.selected,0.55)
    elseif hovered then bg=pal.hovered end
    if bg then r.ImGui_DrawList_AddRectFilled(dl,x,y,x+w,y+row_h,bg) end
    -- Folder icon (drawn: no font glyph dependency).
    local ix,iy=x+PAD_L,y+math.floor((row_h-11)/2)
    local icon=is_root and 0xA9DFFBFF or Palette.mix(pal.accent,pal.text,0.25)
    -- Current Project uses its own icon when assets/icons provides it.
    if not (is_root and Icons.draw(ctx,state,'folder_project',ix,y+math.floor((row_h-ICON_W)/2),ICON_W)) then
      r.ImGui_DrawList_AddRectFilled(dl,ix,iy,ix+6,iy+3,icon,1)
      r.ImGui_DrawList_AddRectFilled(dl,ix,iy+2,ix+ICON_W,iy+11,icon,1.5)
    end
    -- Sub-folder arrow, fixed at the right edge (never pushed by the name).
    if MillerModel.has_children(node) and type(r.ImGui_DrawList_AddTriangleFilled)=='function' then
      local ax,cy=x+w-PAD_R-ARROW_W+3,y+row_h*0.5
      r.ImGui_DrawList_AddTriangleFilled(dl,ax,cy-4,ax,cy+4,ax+5,cy,Palette.mix(pal.text,pal.surface,0.35))
    end
  end
  local name,original=display_name(state,node)
  local text,cut=name,false
  if frame.text_w>0 then
    text,cut=Ellipsis.fit_in(m.cache,frame.bucket,name,frame.measure)
    if dl then
      local tx=x+PAD_L+ICON_W+GAP
      local ty=y+math.floor((row_h-frame.line_h)/2)
      local color=is_root and 0xA9DFFBFF or pal.text
      if type(r.ImGui_DrawList_PushClipRect)=='function' then
        r.ImGui_DrawList_PushClipRect(dl,tx,y,tx+frame.text_w,y+row_h,true)
        r.ImGui_DrawList_AddText(dl,tx,ty,color,text)
        r.ImGui_DrawList_PopClipRect(dl)
      else
        r.ImGui_DrawList_AddText(dl,tx,ty,color,text)
      end
    end
  else
    cut=name~=''
  end
  if cut and hovered and type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,name~=original and (name..'\n'..original) or name)
  end
  if clicked then
    local mods=key_mods(r,ctx)
    M.activate(state,model,node,col.items,mods)
  end
  left_panel().folder_context_menu(ctx,model,state,node,original)
  r.ImGui_PopID(ctx)
end

local function draw_column(ctx,model,state,m,ci,col,width,col_h,restoring,frame)
  local r=reaper
  local cs=m.col_state[ci]
  if not cs then cs={y=0};m.col_state[ci]=cs end
  local parent_key=col.parent and MillerModel.key(col.parent.path) or ''
  if cs.parent~=parent_key then
    -- A different folder's children: start at the top of the new list.
    cs.parent=parent_key;cs.y=0;cs.restore=true;cs.frames=0
  elseif restoring then
    cs.restore=true;cs.frames=0
  end
  local visible,scope=begin_child(r,ctx,'##miller_col_'..ci,width,col_h,0,0)
  if ChildGuard.entered(scope) then
    if visible then
      local spacing=type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function'
      if spacing then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing(),0,0) end
      if cs.restore then
        local sy=tonumber(r.ImGui_GetScrollY(ctx)) or 0
        if math.abs(sy-cs.y)>0.5 and (cs.frames or 0)<3 then
          r.ImGui_SetScrollY(ctx,cs.y);cs.frames=(cs.frames or 0)+1
        else
          cs.restore=false
        end
      end
      if m.key_reveal and ci==#m.chain then
        -- Keyboard Up/Down: keep the selected row visible VERTICALLY inside
        -- its own column. Horizontal scroll is never touched.
        local idx=MillerModel.index_of(col.items,m.chain[#m.chain])
        if idx then
          local sy=tonumber(r.ImGui_GetScrollY(ctx)) or 0
          local top=(idx-1)*frame.row_h
          local _,view_h=r.ImGui_GetContentRegionAvail(ctx)
          view_h=tonumber(view_h) or col_h
          if top<sy then r.ImGui_SetScrollY(ctx,top)
          elseif top+frame.row_h>sy+view_h then r.ImGui_SetScrollY(ctx,top+frame.row_h-view_h) end
        end
        m.key_reveal=nil
      end
      -- Rows draw into this column's own child-window draw list.
      frame.dl=type(r.ImGui_GetWindowDrawList)=='function' and r.ImGui_GetWindowDrawList(ctx) or nil
      local inner=r.ImGui_GetContentRegionAvail(ctx)
      frame.col_inner_w=math.max(1,tonumber(inner) or width)
      frame.text_w=math.max(0,frame.col_inner_w-PAD_L-ICON_W-GAP-ARROW_W-PAD_R)
      frame.bucket=Ellipsis.bucket(m.cache,frame.font_key,frame.text_w)
      local items=col.items
      local function draw_i(i)
        local node=items[i]
        if node then draw_row(ctx,model,state,m,col,node,frame) end
      end
      if not ListClipper.draw(ctx,frame.clipper,#items,frame.row_h,draw_i) then
        for i=1,math.min(#items,500) do draw_i(i) end
      end
      if not cs.restore then cs.y=tonumber(r.ImGui_GetScrollY(ctx)) or cs.y end
      if spacing then r.ImGui_PopStyleVar(ctx,1) end
    end
    end_child(r,ctx,scope)
  end
end

local function draw_breadcrumb(ctx,model,state,m,width)
  local r=reaper
  local crumbs={}
  local chain=m.chain
  if not (chain[1] and chain[1].project_scope) then crumbs[1]={label='Database Folder',root=true} end
  for _,node in ipairs(chain) do crumbs[#crumbs+1]={label=(display_name(state,node)),node=node} end
  local measure=function(s) return tonumber((r.ImGui_CalcTextSize(ctx,s))) or 0 end
  local fp_x=8
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_FramePadding)=='function' then
    fp_x=(tonumber((r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_FramePadding()))) or 4)*2
  end
  local sep=' > ' -- same separator glyph as the Search path breadcrumb
  local sep_w=measure(sep)
  local bucket=Ellipsis.bucket(m.cache,'crumb|'..font_key(r,ctx),CRUMB_MAX_W)
  local total=0
  for i,c in ipairs(crumbs) do
    c.text,c.cut=Ellipsis.fit_in(m.cache,bucket,c.label,measure)
    c.w=measure(c.text)+fp_x
    total=total+c.w+(i>1 and sep_w or 0)
  end
  -- Narrow: keep the first and the deepest crumbs, fold the middle into "…".
  local hidden={}
  local show={}
  for i=1,#crumbs do show[i]=true end
  if total>width and #crumbs>2 then
    local more_w=measure('…')+fp_x+sep_w
    local used=crumbs[1].w+more_w
    for i=2,#crumbs do show[i]=false end
    for i=#crumbs,2,-1 do
      if i==#crumbs or used+crumbs[i].w+sep_w<=width then
        show[i]=true;used=used+crumbs[i].w+sep_w
      else break end
    end
    for i=2,#crumbs do if not show[i] then hidden[#hidden+1]=i end end
  end
  local clicked
  local first=true
  local more_drawn=false
  for i,c in ipairs(crumbs) do
    if show[i] then
      if not first then r.ImGui_SameLine(ctx,0,0);r.ImGui_TextDisabled(ctx,sep);r.ImGui_SameLine(ctx,0,0) end
      first=false
      local last=i==#crumbs
      local pushed=last and state.theme and type(state.theme.PushText)=='function' and pcall(state.theme.PushText,ctx,'accent')
      if r.ImGui_SmallButton(ctx,c.text..'##nav_crumb_'..i) then clicked=c end
      if pushed then pcall(state.theme.PopText,ctx) end
      if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) and type(r.ImGui_SetTooltip)=='function' then
        r.ImGui_SetTooltip(ctx,c.node and tostring(c.node.path) or T('All folders of the current database'))
      end
    elseif not more_drawn and #hidden>0 then
      more_drawn=true
      r.ImGui_SameLine(ctx,0,0);r.ImGui_TextDisabled(ctx,sep);r.ImGui_SameLine(ctx,0,0)
      if r.ImGui_SmallButton(ctx,'…##nav_crumb_more') and type(r.ImGui_OpenPopup)=='function' then
        r.ImGui_OpenPopup(ctx,'##nav_crumb_more_popup')
      end
      if type(r.ImGui_BeginPopup)=='function' and r.ImGui_BeginPopup(ctx,'##nav_crumb_more_popup') then
        for _,hi in ipairs(hidden) do
          if r.ImGui_Selectable(ctx,crumbs[hi].label..'##nav_crumb_hidden_'..hi) then clicked=crumbs[hi] end
        end
        r.ImGui_EndPopup(ctx)
      end
    end
  end
  if clicked then
    if clicked.root then M.activate_root(state,model)
    else
      local node=clicked.node
      local idx
      for k,n in ipairs(chain) do if n==node then idx=k end end
      local items=(idx and idx>1) and (chain[idx-1].children or {}) or m.forest
      M.activate(state,model,node,items,{})
    end
  end
end

-- Folders tab content: breadcrumb + horizontally scrollable columns.
function M.draw(ctx,model,state)
  local r=reaper
  local m=M.sync(state,model)
  local cfg=state.layout_profiles
  local frame_no=state._nav_frame or 0
  local restoring=m.last_frame~=frame_no-1
  m.last_frame=frame_no
  local avail_w=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 400
  draw_breadcrumb(ctx,model,state,m,avail_w)
  local cols=m.cols
  local widths,content_w={},0
  for ci=1,#cols do
    widths[ci]=NavLayout.column_width(cfg,ci)
    content_w=content_w+widths[ci]+M.SPLIT_W
  end
  if restoring then
    m.hrestore={x=NavLayout.scroll_restore_x(m.hscroll,content_w,avail_w),frames=0}
  end
  local aw,ah=r.ImGui_GetContentRegionAvail(ctx)
  aw=math.max(1,tonumber(aw) or avail_w);ah=math.max(1,tonumber(ah) or 100)
  -- The horizontal scrollbar appears ONLY when the columns are wider than
  -- the area. The content size is declared for THIS frame (not measured a
  -- frame late), so the bar never flickers; the height of 1 keeps the area
  -- itself from ever scrolling vertically (each column scrolls on its own).
  local flags=type(r.ImGui_WindowFlags_HorizontalScrollbar)=='function' and r.ImGui_WindowFlags_HorizontalScrollbar() or 0
  if type(r.ImGui_SetNextWindowContentSize)=='function' then
    r.ImGui_SetNextWindowContentSize(ctx,content_w,1)
  end
  local visible,scope=begin_child(r,ctx,'##miller_area',aw,ah,0,flags)
  if not ChildGuard.entered(scope) then return end
  if visible then
    -- NOT GetContentRegionAvail here: with an explicit content size its
    -- height is the declared 1 px (columns became invisible). Use the area
    -- height minus the horizontal scrollbar, which is shown exactly when the
    -- declared content is wider than the area (ScrollMaxX > 0, same frame).
    local bar=0
    local overflow=(tonumber(r.ImGui_GetScrollMaxX(ctx)) or 0)>0.5
    if not overflow and type(r.ImGui_SetNextWindowContentSize)~='function' then overflow=content_w>aw+0.5 end
    if overflow then
      bar=14
      if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ScrollbarSize)=='function' then
        bar=tonumber((r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ScrollbarSize()))) or 14
      end
    end
    local col_h=math.max(1,ah-bar)
    if not state._miller_clipper or state._miller_clipper_ctx~=ctx or not ListClipper.is_valid(state._miller_clipper) then
      state._miller_clipper=ListClipper.create(ctx)
      state._miller_clipper_ctx=ctx
    end
    local frame={
      row_h=row_height(r,ctx),
      line_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 16,
      pal=Palette.get(state),
      font_key=font_key(r,ctx),
      measure=function(s) return tonumber((r.ImGui_CalcTextSize(ctx,s))) or 0 end,
      clipper=state._miller_clipper,
    }
    for ci,col in ipairs(cols) do
      if ci>1 then r.ImGui_SameLine(ctx,0,0) end
      -- Column rows draw into the column's own child window draw list.
      draw_column(ctx,model,state,m,ci,col,widths[ci],col_h,restoring,frame)
      r.ImGui_SameLine(ctx,0,0)
      local delta=Splitter.draw(ctx,'##miller_split_'..ci,M.SPLIT_W,col_h,state,'x')
      local split_active=type(r.ImGui_IsItemActive)=='function' and r.ImGui_IsItemActive(ctx)
      local split_hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
      if (split_active or split_hovered) and type(r.ImGui_SetMouseCursor)=='function'
          and type(r.ImGui_MouseCursor_ResizeEW)=='function' then
        r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_ResizeEW())
      end
      if delta~=0 then
        -- In memory while dragging; saved once on release (14.3).
        NavLayout.set_column_width(cfg,ci,widths[ci]+delta)
        m.widths_dirty=true
      end
      if m.widths_dirty and not split_active and type(r.ImGui_IsItemDeactivated)=='function'
          and r.ImGui_IsItemDeactivated(ctx) then
        m.widths_dirty=false
        if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
      end
    end
    -- Horizontal position: read-only on normal frames.
    local sx=tonumber(r.ImGui_GetScrollX(ctx)) or 0
    local mx=tonumber(r.ImGui_GetScrollMaxX(ctx)) or 0
    if m.hrestore then
      local want=math.min(m.hrestore.x,mx)
      if math.abs(sx-want)<=0.5 or m.hrestore.frames>=3 then
        m.hrestore=nil
        m.hscroll.last_x=sx
        m.hscroll.last_content_w=content_w
      else
        r.ImGui_SetScrollX(ctx,want)
        m.hrestore.frames=m.hrestore.frames+1
      end
    else
      NavLayout.scroll_observe(m.hscroll,sx,mx,content_w)
    end
    m.content_w=content_w
    -- Keyboard focus belongs to the Folders area after a click inside it.
    if type(r.ImGui_IsWindowHovered)=='function' and type(r.ImGui_IsMouseClicked)=='function'
        and (r.ImGui_IsMouseClicked(ctx,0) or r.ImGui_IsMouseClicked(ctx,1)) then
      local hflags=type(r.ImGui_HoveredFlags_ChildWindows)=='function' and r.ImGui_HoveredFlags_ChildWindows() or 0
      if r.ImGui_IsWindowHovered(ctx,hflags) then state._nav_folders_focus=true end
    end
  end
  end_child(r,ctx,scope)
end

-- Arrow keys while the Folders area owns keyboard focus. Called by
-- ui/input/shortcuts.lua after its popup/modal/text-input guards.
local KEYS={{'UpArrow','up'},{'DownArrow','down'},{'LeftArrow','left'},{'RightArrow','right'}}
function M.handle_keys(ctx,state,model)
  local m=state.nav and state.nav.miller
  if not m or not state._nav_folders_focus then return false end
  local r=reaper
  if type(r.ImGui_IsKeyPressed)~='function' then return false end
  local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
  if mods~=0 then return false end
  for _,binding in ipairs(KEYS) do
    local fn=r['ImGui_Key_'..binding[1]]
    if type(fn)=='function' and r.ImGui_IsKeyPressed(ctx,fn(),true) then
      local dir=binding[2]
      local node=MillerModel.key_move(m.forest,m.chain,dir)
      if node then
        local chain=m.chain
        local items
        if dir=='right' then items=chain[#chain] and chain[#chain].children or m.forest
        elseif dir=='left' then items=#chain>2 and (chain[#chain-2].children or {}) or m.forest
        else items=#chain>1 and (chain[#chain-1].children or {}) or m.forest end
        M.activate(state,model,node,items,{})
        m.key_reveal=true
      end
      return 'miller_'..dir
    end
  end
  return false
end
return M
