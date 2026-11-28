-- @noindex
-- Results-only vertical scrollbar widening, preserving native horizontal size.
-- Dear ImGui exposes one ScrollbarSize for BOTH axes. Rather than mutate its
-- table scrollbars, extend only the vertical handle to the right of the table.
-- The native bar still owns its usual mouse handling; the extension handles
-- clicks/dragging only in the extra strip outside the table's row content.
local M={}
local TARGET_WIDTH=18 -- 20px old search-results override, reduced by 2px.
local function style_number(ctx,name,fallback)
  local r=reaper
  if type(r.ImGui_GetStyleVar)~='function' or type(r[name])~='function' then
    return fallback
  end
  local ok,value=pcall(r.ImGui_GetStyleVar,ctx,r[name]())
  return ok and type(value)=='number' and value>0 and value or fallback
end
local function scrollbar_width(ctx)
  return style_number(ctx,'ImGui_StyleVar_ScrollbarSize',14)
end
local function clamp(value,min,max)
  return math.max(min,math.min(max,value))
end

function M.reserve(ctx,viewport_height,item_count,row_height)
  -- Do not reserve an unexplained 4px right gap when the table fits.
  local overflow=(tonumber(item_count) or 0)*math.max(1,tonumber(row_height) or 27)
    + 48 > (tonumber(viewport_height) or 0)
  if not overflow then return 0 end
  local extra=clamp(TARGET_WIDTH-scrollbar_width(ctx),0,TARGET_WIDTH)
  return extra
end

function M.update(ctx,state,right_x,top_y,table_height,extra,has_horizontal)
  local r=reaper
  if not extra or extra<0.5 or
      type(r.ImGui_GetScrollMaxY)~='function' or
      type(r.ImGui_GetScrollY)~='function' then
    state._results_vscroll_extra_drag=nil
    return nil
  end
  local max_scroll=r.ImGui_GetScrollMaxY(ctx)
  if type(max_scroll)~='number' or max_scroll<=0 then
    state._results_vscroll_extra_drag=nil
    return nil
  end
  local native_width=scrollbar_width(ctx)
  local track_top=top_y+1
  local track_height=math.max(1,table_height-2-(has_horizontal and native_width or 0))
  local grab_min=style_number(ctx,'ImGui_StyleVar_GrabMinSize',15)
  local thumb_h=clamp(track_height*track_height/(track_height+max_scroll),
    math.min(track_height,grab_min),track_height)
  local thumb_space=math.max(0,track_height-thumb_h)
  local scroll_y=clamp(r.ImGui_GetScrollY(ctx) or 0,0,max_scroll)
  local thumb_top=track_top+(scroll_y/max_scroll)*thumb_space
  local drag=state._results_vscroll_extra_drag
  local has_mouse=type(r.ImGui_GetMousePos)=='function' and
    type(r.ImGui_IsMouseDown)=='function' and
    type(r.ImGui_IsMouseClicked)=='function'
  if has_mouse then
    local mx,my=r.ImGui_GetMousePos(ctx)
    local down=r.ImGui_IsMouseDown(ctx,0)
    local clicked=r.ImGui_IsMouseClicked(ctx,0)
    if not down then
      drag=nil
    elseif clicked and mx>=right_x and mx<right_x+extra and
        my>=track_top and my<=track_top+track_height then
      -- Clicking the thumb holds its relative position; track clicks jump.
      local offset=(my>=thumb_top and my<=thumb_top+thumb_h)
        and my-thumb_top or thumb_h*.5
      drag={offset=offset}
    end
    if drag and down and thumb_space>0 and type(r.ImGui_SetScrollY)=='function' then
      local fraction=clamp((my-track_top-drag.offset)/thumb_space,0,1)
      local target=fraction*max_scroll
      if math.abs(target-scroll_y)>.5 then
        r.ImGui_SetScrollY(ctx,target)
        scroll_y=target
        thumb_top=track_top+fraction*thumb_space
      end
    end
  else
    drag=nil
  end
  state._results_vscroll_extra_drag=drag
  return {x=right_x,y=thumb_top,w=extra,h=thumb_h}
end

function M.paint(ctx,state,thumb)
  local r=reaper
  if not (type(r.ImGui_GetWindowDrawList)=='function' and
      type(r.ImGui_DrawList_AddRectFilled)=='function') then return end
  local color
  if type(r.ImGui_GetStyleColor)=='function' and
      type(r.ImGui_Col_ScrollbarGrab)=='function' then
    local ok,value=pcall(r.ImGui_GetStyleColor,ctx,r.ImGui_Col_ScrollbarGrab())
    if ok and type(value)=='number' then color=value end
  end
  if not color then
    local palette=state._results_palette
    color=palette and palette.accent or 0x9BB0BADD
  end
  local dl=r.ImGui_GetWindowDrawList(ctx)
  r.ImGui_DrawList_AddRectFilled(dl,thumb.x,thumb.y,
    thumb.x+thumb.w,thumb.y+thumb.h,color,0)
end

return M
