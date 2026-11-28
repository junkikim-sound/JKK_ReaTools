-- @noindex
-- Settings-only pixel-fixed table helper.
-- To edit widths, change the *named pixel constants at the top* of the
-- corresponding screen: settings_general.lua, settings_shortcuts.lua, column_manager.lua,
-- db_integration.lua.  Stored settings_table_widths are intentionally ignored.
-- Table separator dragging and proportional width saving are disabled.
local M={}
local active={}
local function flag(r,name)
  local fn=r[name]
  return type(fn)=='function' and fn() or 0
end
-- Retained for backwards compatibility with existing Settings callers.
-- We do not read/write cfg.settings_table_widths: source constants win.
function M.configure(cfg,on_save) end
local function open(ctx,id,descriptors,height,flags,hide_headers,freeze_rows,managed,compact,side_margin,scroll_x)
  local r=reaper
  -- Side padding is real empty table columns, not a narrower table.
  -- The sum of column widths remains unchanged for stable window geometry.
  local inset=math.max(0,math.floor(tonumber(side_margin) or 0))
  if inset>0 then
    local logical={}
    -- Native CellPadding adds 20px per physical column (10px each side).
    -- Account for those pixels so the two blank columns render at the
    -- configured width without enlarging the existing table.
    local blank_width=math.max(24,inset-20)
    local shrink=2*inset
    for i,c in ipairs(descriptors) do
      local width=tonumber(c.managed_width or c.width or c.weight) or 130
      logical[i]={name=c.name,width=width}
    end
    local flexible=(#logical>=2) and 2 or 1
    if logical[flexible].width<shrink+70 then inset=math.max(0,math.floor((logical[flexible].width-70)/2));shrink=2*inset end
    if inset>0 then
      blank_width=math.max(24,inset-20)
      logical[flexible].width=logical[flexible].width-shrink
      descriptors={{name='##left_inset',width=blank_width}}
      for _,c in ipairs(logical) do descriptors[#descriptors+1]=c end
      descriptors[#descriptors+1]={name='##right_inset',width=blank_width}
    end
  end
  -- Fixed pixel widths, horizontal scroll instead of shrinking columns.
  -- Do not enable Resizable or ImGui's persistent table sizing.
  local f=(flags or 0) | flag(r,'ImGui_TableFlags_Borders')
    | flag(r,'ImGui_TableFlags_SizingFixedFit')
    | (scroll_x~=false and flag(r,'ImGui_TableFlags_ScrollX') or 0)
    | flag(r,'ImGui_TableFlags_NoSavedSettings')
  -- Real table CellPadding is the only safe way to inset widgets. Calling
  -- SetCursorPos/SetCursorScreenPos inside table cells can extend the parent
  -- boundaries and makes a subsequent TableNextRow abort the ReaImGui context.
  local padded=type(r.ImGui_StyleVar_CellPadding)=='function'
    and type(r.ImGui_PushStyleVar)=='function'
    and type(r.ImGui_PopStyleVar)=='function'
  if padded then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),compact and 7 or 10,compact and 4 or 6) end
  local table_y
  if type(r.ImGui_GetCursorScreenPos)=='function' then
    local x,y=r.ImGui_GetCursorScreenPos(ctx);table_y=y
  end
  local opened=r.ImGui_BeginTable(ctx,id,#descriptors,f,0,height or 0,0)
  if not opened then
    if padded then r.ImGui_PopStyleVar(ctx,1) end
    return false
  end
  local success,reason=xpcall(function()
    local fixed=flag(r,'ImGui_TableColumnFlags_WidthFixed')
    for _,c in ipairs(descriptors) do
      local width=tonumber(c.managed_width or c.width or c.weight) or 130
      r.ImGui_TableSetupColumn(ctx,c.name,fixed,math.max(24,width))
    end
    if freeze_rows and freeze_rows>0 and type(r.ImGui_TableSetupScrollFreeze)=='function' then
      r.ImGui_TableSetupScrollFreeze(ctx,0,freeze_rows)
    end
    if not hide_headers then r.ImGui_TableHeadersRow(ctx) end
  end,debug.traceback)
  if not success then
    -- SetupColumn failures are recoverable only if the context remains valid.
    -- A native ReaImGui layout assertion is handled by the outer app instead.
    r.ImGui_EndTable(ctx)
    if padded then r.ImGui_PopStyleVar(ctx,1) end
    return false,reason
  end
  active[#active+1]={id=id,count=#descriptors,cell_offset=inset>0 and 1 or 0,padded=padded,
    managed=managed,compact=compact,positions={},table_y=table_y}
  return true
end
function M.begin(ctx,id,headers,weights,height,opts)
  local desc={}
  -- opts.fixed_widths is a pixel-width list (not stretch weights).
  local widths=opts and opts.fixed_widths or weights
  for i,name in ipairs(headers) do
    desc[i]={name=name,fixed=true,width=widths and widths[i] or 130}
  end
  local flags=0
  if opts and opts.scroll_y then flags=flags | flag(reaper,'ImGui_TableFlags_ScrollY') end
  return open(ctx,id,desc,height,flags,opts and opts.hide_headers,nil,nil,opts and opts.compact,
    opts and opts.side_margin,opts and opts.scroll_x)
end
function M.begin_columns(ctx,id,cols,height,flags,freeze_rows,managed,custom_headers)
  return open(ctx,id,cols,height,flags or 0,custom_headers==true,freeze_rows,managed)
end
function M.next(ctx)
  local r=reaper
  local entry=active[#active]
  r.ImGui_TableNextRow(ctx,0,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 25)+(entry and entry.compact and 5 or 10))
end
-- Observe visible cell positions for existing row rendering and geometry.
-- Fixed-width Settings tables no longer implement resize handles.
function M.observe_cell(ctx,index)
  local entry=active[#active]
  local r=reaper
  if not entry or not r.ImGui_GetContentRegionAvail then return end
  local width=r.ImGui_GetContentRegionAvail(ctx)
  if type(width)=='number' and width>0 then
    entry.observed=entry.observed or {}
    -- ReaImGui's GetContentRegionAvail excludes table cell padding. Adding
    -- a constant small inset prevents repeated reloads shrinking narrow cols.
    entry.observed[index]=width+8
    if entry.managed and type(r.ImGui_GetCursorScreenPos)=='function' then
      local x=r.ImGui_GetCursorScreenPos(ctx)
      if type(x)=='number' then entry.positions[index]={right=x+width+5} end
    end
  end
end
function M.cell(ctx,index)
  local r=reaper
  r.ImGui_TableSetColumnIndex(ctx,index-1+(active[#active] and active[#active].cell_offset or 0))
  M.observe_cell(ctx,index)
  if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
  -- The 10px horizontal/6px vertical padding is native ImGui CellPadding.
  -- Do NOT manually move the cursor while inside a table cell.
end
function M.width(ctx)
  if reaper.ImGui_SetNextItemWidth then reaper.ImGui_SetNextItemWidth(ctx,-14) end
end
function M.finish(ctx)
  local r=reaper
  local entry=active[#active]
  active[#active]=nil
  -- Preserve the existing bottom breathing room on normal tables.
  if not (entry and entry.compact) and r.ImGui_TableNextRow and
      r.ImGui_TableSetColumnIndex and r.ImGui_Dummy then
    r.ImGui_TableNextRow(ctx,0,8)
    r.ImGui_TableSetColumnIndex(ctx,0)
    r.ImGui_Dummy(ctx,1,6)
  end
  r.ImGui_EndTable(ctx)
  if entry and entry.padded then r.ImGui_PopStyleVar(ctx,1) end
  -- No user-width serialization, drag state or relative column ratios.
  return true,nil,entry and {positions=entry.positions,table_y=entry.table_y}
end
-- Native combo input and arrow, with the selected value painted in the available text area.
function M.centered_combo(ctx,id,width,entries,selected,label)
  local r=reaper
  local preview=label(selected)
  local draw=r.ImGui_GetCursorScreenPos and r.ImGui_GetWindowDrawList and r.ImGui_DrawList_AddText
    and r.ImGui_CalcTextSize and r.ImGui_GetFrameHeight and r.ImGui_GetStyleColor and r.ImGui_Col_Text
  local x,y,drawlist
  if draw then
    x,y=r.ImGui_GetCursorScreenPos(ctx)
    drawlist=r.ImGui_GetWindowDrawList(ctx)
  end
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,width) end
  local opened=r.ImGui_BeginCombo(ctx,id,draw and '' or preview)
  local hovered=not opened and r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx)
  if opened then
    local align=r.ImGui_StyleVar_SelectableTextAlign and r.ImGui_PushStyleVar and r.ImGui_PopStyleVar
    if align then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),.5,.5) end
    for _,entry in ipairs(entries) do
      if r.ImGui_Selectable(ctx,label(entry)..'##'..tostring(entry),selected==entry) then selected=entry end
    end
    if align then r.ImGui_PopStyleVar(ctx,1) end
    r.ImGui_EndCombo(ctx)
  end
  if draw then
    local height=r.ImGui_GetFrameHeight(ctx)
    preview=label(selected)
    local tw,th=r.ImGui_CalcTextSize(ctx,preview)
    local face_width=math.max(0,width-height)
    local clipped=tw>face_width and r.ImGui_DrawList_PushClipRect and r.ImGui_DrawList_PopClipRect
    if clipped then r.ImGui_DrawList_PushClipRect(drawlist,x,y,x+face_width,y+height,true) end
    r.ImGui_DrawList_AddText(drawlist,x+math.max(0,(face_width-tw)*.5),y+(height-th)*.5,
      r.ImGui_GetStyleColor(ctx,r.ImGui_Col_Text()),preview)
    if clipped then r.ImGui_DrawList_PopClipRect(drawlist) end
  end
  return selected,hovered
end
return M
