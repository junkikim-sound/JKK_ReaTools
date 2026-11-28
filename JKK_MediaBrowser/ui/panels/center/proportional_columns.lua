-- @noindex
-- Search Results' header-only, INDEPENDENT pixel-width resize handles.
-- Horizontal overflow belongs to the native ScrollX table; resizing one
-- column never stretches or shrinks its neighbours.
local M={}
local MIN=46
local function wanted(col,profile)
  local value=profile and profile.widths and profile.widths[col.id]
  return math.floor(math.max(MIN,math.min(1400,tonumber(value) or tonumber(col.width) or 130)))
end
-- Avoid phantom horizontal scroll from artificial per-column padding.
-- ReaImGui fixed widths already represent their full native column widths.
function M.needs_horizontal_scroll(total,available)
  local sum=math.max(0,tonumber(total) or 0)
  local width=math.max(0,tonumber(available) or 0)
  return width>0 and sum>width+0.5
end
function M.visible(col,profile)
  local pref=profile and profile.visible and profile.visible[col.id]
  if pref~=nil then return pref==true end
  return col.visible~=false
end
function M.prepare(cols,profile)
  local widths,indices={},{}
  local total=0
  for i,col in ipairs(cols) do
    local w=wanted(col,profile)
    widths[i]=w
    if M.visible(col,profile) then
      indices[#indices+1]=i
      total=total+w
    end
  end
  return widths,indices,total
end
-- Resize the selected column only. A positive delta increases the
-- table's virtual content width instead of taking pixels from other columns.
function M.resize(base,visible,selected,delta,minimum)
  minimum=minimum or MIN
  local found=false
  for _,index in ipairs(visible or {}) do
    if index==selected then found=true;break end
  end
  if not found or type(base[selected])~='number' then return base,false end
  local out={table.unpack(base)}
  local new=math.max(minimum,math.min(1400,base[selected]+(tonumber(delta) or 0)))
  if math.abs(new-base[selected])<0.25 then return out,false end
  out[selected]=new
  return out,true
end
-- ReaImGui scopes style stacks to native windows.  Earlier versions
-- spawned BeginChild/EndChild at each header boundary.  A caller can have
-- outstanding style vars (e.g. CellPadding and GrabMinSize) while this runs;
-- a nested child then raises "Missing PopStyleVar()" on EndChild even though
-- this module did not push one.  Do not create any window/item/stack here.
-- Read the pointer position directly against the already-measured header
-- geometry, and preserve the resize gesture across frames in state.
function M.draw_handles(ctx,state,cols,profile,indices,widths,positions,table_y,table_key,revision_key,header_bottom_y,viewport,blocked)
  local r=reaper
  if not (profile and type(positions)=='table' and type(table_y)=='number'
    and type(r.ImGui_GetMousePos)=='function' and type(r.ImGui_IsMouseClicked)=='function'
    and type(r.ImGui_IsMouseDown)=='function') then return end

  -- Reordered headers must resize the columns to their VISUAL right.
  local visual={table.unpack(indices)}
  table.sort(visual,function(a,b)
    local ax=positions[a] and positions[a].right or (a*100000)
    local bx=positions[b] and positions[b].right or (b*100000)
    return ax<bx
  end)
  revision_key=revision_key or '_results_proportional_revision'
  local drag_key='_absolute_drag_'..tostring(table_key):gsub('[^%w]','_')
  local mouse_x,mouse_y=r.ImGui_GetMousePos(ctx)
  if type(mouse_x)~='number' or type(mouse_y)~='number' then return end
  local mouse_down=r.ImGui_IsMouseDown(ctx,0)==true
  local clicked=r.ImGui_IsMouseClicked(ctx,0)==true
  local drag=state[drag_key]

  -- Last frame of the gesture: apply + save exactly once, regardless of
  -- whether the pointer was released over the header or outside the browser.
  -- The new width is applied ONLY here: applying it means a new native table
  -- ID, and a brand-new scrolling table cannot keep its scroll position on its
  -- first frame. Applying it every drag frame made the list jump to the top.
  if drag and not mouse_down then
    state[drag_key]=nil
    local w=drag.preview_width
    if w and drag.id and w~=drag.base[drag.column] then
      profile.widths=profile.widths or {}
      profile.widths[drag.id]=w
      -- Restore the LIVE scroll (not a tab snapshot, which can be stale).
      local live=state._results_last_scroll
      if live then state.search_tab_scroll_pending={x=live.x or 0,y=live.y or 0} end
      state[revision_key]=(state[revision_key] or 0)+1
    end
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
    drag=nil
  end

  if blocked then state._results_resize_grip_hover=false;return end
  local hovered=nil
  -- The optional measured header bottom excludes the first body row even
  -- on high-DPI ReaImGui themes with nonstandard header height.
  -- Native TableHeadersRow can report the last submitted *header item* rect,
  -- not the full row. The old min() sometimes collapsed this hit area to
  -- a few pixels. Table headers are at least ~24px with normal DPI.
  local header_end=math.max(table_y+28,math.min(header_bottom_y or (table_y+30),table_y+46))
  -- Do not gate an otherwise exact screen-coordinate hit on
  -- IsWindowHovered(RootAndChildWindows). ReaImGui reports the table's
  -- internal scrolling child as hovered, not always its containing panel.
  for _,idx in ipairs(visual) do
    local x=positions[idx] and positions[idx].right
    if (not viewport or (x and x>=viewport.x and x<=viewport.x+viewport.w
        and mouse_x>=viewport.x and mouse_x<viewport.x+viewport.w))
      and type(x)=='number' and math.abs(mouse_x-x)<=10
      and mouse_y>=table_y and mouse_y<header_end then
      hovered=idx
      break
    end
  end
  -- Read by the results table BEFORE BeginTable next frame: disables native
  -- header reordering while an edge is hovered/dragged (see center.lua).
  state._results_resize_grip_hover=(hovered~=nil)
  if (hovered or drag) and type(r.ImGui_SetMouseCursor)=='function'
    and type(r.ImGui_MouseCursor_ResizeEW)=='function' then
    r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_ResizeEW())
  end

  if not drag and clicked and mouse_down and hovered then
    drag={key=table_key,column=hovered,base={table.unpack(widths)},start_x=mouse_x}
    state[drag_key]=drag
  end
  if not (drag and mouse_down) then return end

  local adjusted=M.resize(drag.base,visual,drag.column,mouse_x-drag.start_x,MIN)
  drag.id=cols[drag.column].id
  drag.preview_width=math.floor(adjusted[drag.column]+0.5)
  -- While dragging, show where the column edge will be (a guide line); the
  -- table itself (and its scroll position) is untouched until release.
  local edge=positions[drag.column] and positions[drag.column].right
  if type(edge)=='number' then
    local x=edge+(drag.preview_width-(widths[drag.column] or drag.preview_width))
    local y1=table_y
    local y2=viewport and (viewport.y+viewport.h) or (table_y+600)
    local dl=(type(r.ImGui_GetForegroundDrawList)=='function' and r.ImGui_GetForegroundDrawList(ctx))
      or (type(r.ImGui_GetWindowDrawList)=='function' and r.ImGui_GetWindowDrawList(ctx))
    if dl and type(r.ImGui_DrawList_AddLine)=='function' then
      r.ImGui_DrawList_AddLine(dl,x,y1,x,y2,0xE4C984FF,2)
    end
  end
end
return M
