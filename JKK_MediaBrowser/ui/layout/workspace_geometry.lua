-- @noindex
-- Four independent side-panel extensions. Geometry only; never changes
-- a filter, media selection, audio transport, or table setting.
--
-- Animation support: widths() takes optional open FACTORS (0..1) for the
-- left/right panels, and rects() accepts numbers (0..1) as well as booleans
-- for the four extension flags. 1 / true gives exactly the original layout,
-- so callers that pass nothing keep the previous behavior.
local M={}
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
local function factor(v)
  if v==true then return 1 end
  if type(v)=='number' then return clamp(v,0,1) end
  return 0
end
local SPLIT=7
local EDGE=19
local V_SPLITTER_HEIGHT=6
M.SPLITTER_WIDTH=SPLIT
M.EDGE_WIDTH=EDGE
M.EXTENSION_BUTTON_HEIGHT=20

-- opts.left_edge=false (Top navigation layout): no left edge toggle column;
-- its width goes to the center. Omitted opts keep the original geometry.
function M.widths(total,left_open,right_open,wanted_left,wanted_right,left_f,right_f,opts)
  local left_edge=(opts and opts.left_edge==false) and 0 or EDGE
  local left_min,left_center_min,right_min=left_open and 235 or 0,260,right_open and 230 or 0
  local usable=total-(left_open and SPLIT or 0)-(right_open and SPLIT or 0)-EDGE-left_edge
  if usable<left_min+left_center_min+right_min then return nil end
  local max_left=math.max(left_min,usable-left_center_min-right_min)
  local left=left_open and clamp(wanted_left or 255,left_min,max_left) or 0
  local max_right=math.max(right_min,usable-left-left_center_min)
  local right=right_open and clamp(wanted_right or 315,right_min,max_right) or 0
  -- Open factors: a closing/opening panel occupies only part of its width
  -- (and of its splitter); the center absorbs the difference.
  local lf=left_open and clamp(left_f or 1,0,1) or 0
  local rf=right_open and clamp(right_f or 1,0,1) or 0
  local full_left,full_right=left,right
  local lsplit,rsplit=SPLIT*lf,SPLIT*rf
  left=math.floor(left*lf+0.5)
  right=math.floor(right*rf+0.5)
  local center=total-lsplit-rsplit-EDGE-left_edge-left-right
  local cx=left+lsplit+left_edge
  return {
    left=left,center=center,right=right,max_left=max_left,max_right=max_right,
    full_left=full_left,full_right=full_right,left_factor=lf,right_factor=rf,
    center_x=cx,center_end=cx+center,
    left_split_x=left,left_edge_x=cx-left_edge,right_edge_x=cx+center,
    right_split_x=cx+center+EDGE,
    right_x=cx+center+EDGE+rsplit,
  }
end

-- top_h is the *actual rendered* header height (including wrapped filters).
-- total_h includes the header, the three-panel workspace and the preview.
function M.rects(total_w,total_h,top_h,bottom_h,widths,left_open,right_open,flags)
  flags=flags or {}
  local left_top=left_open and factor(flags.left_top) or 0
  local left_bottom=left_open and factor(flags.left_bottom) or 0
  local right_top=right_open and factor(flags.right_top) or 0
  local right_bottom=right_open and factor(flags.right_bottom) or 0
  -- The full-width titlebar stays outside the upper extension area.
  -- Zero means the original unextended layout (backwards-compatible).
  local title_h=clamp(tonumber(flags.title_height) or 0,0,top_h)
  local upper_h=math.max(190,total_h-top_h-bottom_h-V_SPLITTER_HEIGHT)
  local middle_bottom=top_h+upper_h
  local content_bottom=total_h
  local function lerp(a,b,t) return a+(b-a)*t end
  local top_x=lerp(0,widths.center_x,left_top)
  local top_right=lerp(total_w,widths.center_end,right_top)
  local bottom_x=lerp(0,widths.center_x,left_bottom)
  local bottom_right=lerp(total_w,widths.center_end,right_bottom)
  local left_y=lerp(top_h,title_h,left_top)
  local right_y=lerp(top_h,title_h,right_top)
  local left_end=lerp(middle_bottom,content_bottom,left_bottom)
  local right_end=lerp(middle_bottom,content_bottom,right_bottom)
  return {
    title={x=0,y=0,w=total_w,h=title_h},
    top={x=top_x,y=title_h,w=math.max(0,top_right-top_x),h=top_h-title_h},
    center={x=widths.center_x,y=top_h,w=widths.center,h=upper_h},
    left={x=0,y=left_y,w=widths.left,h=left_end-left_y},
    right={x=widths.right_x,y=right_y,w=widths.right,h=right_end-right_y},
    bottom={x=bottom_x,y=middle_bottom+V_SPLITTER_HEIGHT,w=math.max(0,bottom_right-bottom_x),h=math.max(1,total_h-middle_bottom-V_SPLITTER_HEIGHT)},
    split_y={x=bottom_x,y=middle_bottom,w=math.max(0,bottom_right-bottom_x),h=V_SPLITTER_HEIGHT},
    left_split={x=widths.left_split_x,y=top_h,w=SPLIT,h=upper_h},
    right_split={x=widths.right_split_x,y=top_h,w=SPLIT,h=upper_h},
    left_edge={x=widths.left_edge_x,y=top_h,w=EDGE,h=upper_h},
    right_edge={x=widths.right_edge_x,y=top_h,w=EDGE,h=upper_h},
  }
end
return M
