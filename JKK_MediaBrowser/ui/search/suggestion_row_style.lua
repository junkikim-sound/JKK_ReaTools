-- @noindex
-- Shared row geometry / visual state for search completions and Search Results.
-- Do not introduce a second per-popup row-height or selection palette.
local M={}
local Palette=require('ui.theme.theme_palette')

function M.height(state)
  local typography=state and state.layout_profiles and state.layout_profiles.typography
  return math.max(20,math.min(90,tonumber(typography and typography.row_height) or 27))
end

function M.header_height(ctx)
  local r=reaper
  if type(r.ImGui_GetTextLineHeightWithSpacing)=='function' then
    return math.max(20,tonumber(r.ImGui_GetTextLineHeightWithSpacing(ctx)) or 22)
  end
  return type(r.ImGui_GetFrameHeight)=='function'
    and math.max(20,tonumber(r.ImGui_GetFrameHeight(ctx)) or 22) or 22
end

function M.push(ctx,state,table_background)
  local r=reaper
  local palette=Palette.get(state)
  local color_count,var_count=0,0
  local clear_bg=type(table_background)=='number' and table_background or 0x00000000
  if type(r.ImGui_PushStyleColor)=='function' then
    for _,entry in ipairs({
      {'ImGui_Col_ChildBg',clear_bg},
      {'ImGui_Col_TableRowBg',clear_bg},
      {'ImGui_Col_TableRowBgAlt',clear_bg},
      {'ImGui_Col_TableHeaderBg',clear_bg},
      {'ImGui_Col_Header',0x00000000},
      {'ImGui_Col_HeaderHovered',0x00000000},
      {'ImGui_Col_HeaderActive',0x00000000},
      {'ImGui_Col_Text',palette.text},
    }) do
      local fn=r[entry[1]]
      if type(fn)=='function' then
        r.ImGui_PushStyleColor(ctx,fn(),entry[2]);color_count=color_count+1
      end
    end
  end
  -- Search Results explicitly uses CellPadding(5,0), so apply the very
  -- same value here. Otherwise each popup gains phantom row pixels and
  -- its clipper/scroll dimensions disagree with what the user sees.
  if type(r.ImGui_PushStyleVar)=='function' and
      type(r.ImGui_StyleVar_CellPadding)=='function' then
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),5,0)
    var_count=var_count+1
  end
  if type(r.ImGui_PushStyleVar)=='function' and
      type(r.ImGui_StyleVar_SelectableTextAlign)=='function' then
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0,0.5)
    var_count=var_count+1
  end
  return palette,color_count,var_count
end

function M.pop(ctx,colors,vars)
  local r=reaper
  if (vars or 0)>0 then r.ImGui_PopStyleVar(ctx,vars) end
  if (colors or 0)>0 then r.ImGui_PopStyleColor(ctx,colors) end
end

local function cell_text(ctx,label,top,bottom,color)
  local r=reaper
  local text_h=type(r.ImGui_GetTextLineHeight)=='function'
    and (tonumber(r.ImGui_GetTextLineHeight(ctx)) or 16) or 16
  if type(top)=='number' and type(bottom)=='number' and
      type(r.ImGui_GetCursorScreenPos)=='function' and
      type(r.ImGui_SetCursorScreenPos)=='function' then
    local x=r.ImGui_GetCursorScreenPos(ctx)
    r.ImGui_SetCursorScreenPos(ctx,x,top+math.max(0,(bottom-top-text_h)/2))
  elseif type(r.ImGui_AlignTextToFramePadding)=='function' then
    r.ImGui_AlignTextToFramePadding(ctx)
  end
  local tinted=color and type(r.ImGui_PushStyleColor)=='function'
    and type(r.ImGui_Col_Text)=='function'
  if tinted then r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),color) end
  if type(r.ImGui_TextUnformatted)=='function' then
    r.ImGui_TextUnformatted(ctx,tostring(label or ''))
  else r.ImGui_Text(ctx,tostring(label or '')) end
  if tinted then r.ImGui_PopStyleColor(ctx,1) end
end

-- Exactly like the Results table: one full-row Selectable and table-owned
-- selection/hover paint. Text is centered within the actual clickable rect.
-- cells: array of {text, color} or strings. 1st cell owns the hit target.
function M.row(ctx,state,index,selected,cells,id,palette)
  local r=reaper
  local row_h=M.height(state)
  local pal=palette or Palette.get(state)
  r.ImGui_TableNextRow(ctx,0,row_h)
  r.ImGui_TableSetColumnIndex(ctx,0)
  local first=cells[1]
  local label=type(first)=='table' and tostring(first[1] or '') or tostring(first or '')
  local first_color=type(first)=='table' and first[2] or nil
  local tinted=first_color and type(r.ImGui_PushStyleColor)=='function'
    and type(r.ImGui_Col_Text)=='function'
  if tinted then r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),first_color) end
  local flags=type(r.ImGui_SelectableFlags_SpanAllColumns)=='function'
    and r.ImGui_SelectableFlags_SpanAllColumns() or 0
  local clicked=r.ImGui_Selectable(ctx,label..'##suggest_'..tostring(id)..'_'..index,false,flags,0,row_h)
  if tinted then r.ImGui_PopStyleColor(ctx,1) end
  local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
  local top,bottom
  if type(r.ImGui_GetItemRectMin)=='function' and
      type(r.ImGui_GetItemRectMax)=='function' then
    local _,y0=r.ImGui_GetItemRectMin(ctx)
    local _,y1=r.ImGui_GetItemRectMax(ctx)
    top,bottom=y0,y1
  end
  -- The row background uses EXACTLY the Search Results palette, never
  -- ImGui's platform-dependent default Header/Hovered colors.
  if (selected or hovered) and type(r.ImGui_TableSetBgColor)=='function' and
      type(r.ImGui_TableBgTarget_RowBg0)=='function' then
    r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),
      selected and pal.selected or pal.hovered)
  end
  for col=2,#cells do
    r.ImGui_TableSetColumnIndex(ctx,col-1)
    local c=cells[col]
    local val=type(c)=='table' and c[1] or c
    local color=type(c)=='table' and c[2] or nil
    cell_text(ctx,val,top,bottom,color)
  end
  return clicked
end

return M
