-- @noindex
-- Lightweight MIDI note visualization. No editable MIDI data.
local M={}
local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
function M.draw(ctx,state,visual,preview,canvas,palette)
 local r=reaper
 local x,y,w,h=canvas.x,canvas.y,canvas.width,canvas.height
 local dl=r.ImGui_GetWindowDrawList(ctx)
 r.ImGui_DrawList_AddRectFilled(dl,x,y,x+w,y+h,palette.canvas)
 if not visual or not visual.events then return end
 local notes=visual.events
 local minp,maxp=127,0
 for _,e in ipairs(notes) do minp=math.min(minp,e.pitch);maxp=math.max(maxp,e.pitch) end
 if minp>maxp then return end
 minp=math.max(0,minp-2);maxp=math.min(127,maxp+2)
 local rows=math.max(12,maxp-minp+1)
 local low=math.max(0,math.floor((minp+maxp-rows+1)/2))
 local high=math.min(127,low+rows-1)
 low=math.max(0,high-rows+1)
 local labelw=44
 local gx=x+labelw
 local gw=math.max(10,w-labelw)
 local duration=math.max(.001,visual.duration or 1)
 for pitch=low,high do
  local py=y+(high-pitch)*h/rows
  local is_c=pitch%12==0
  local strip=(pitch%12==1 or pitch%12==3 or pitch%12==6 or pitch%12==8 or pitch%12==10)
  if is_c then
   r.ImGui_DrawList_AddRectFilled(dl,x,py,x+w,py+h/rows,0x778DA322)
   r.ImGui_DrawList_AddText(dl,x+3,py+1,0xB8C9D9FF,'C'..tostring(pitch//12-1))
  elseif strip then
   r.ImGui_DrawList_AddRectFilled(dl,gx,py,x+w,py+h/rows,0x00000012)
  end
  r.ImGui_DrawList_AddLine(dl,gx,py,x+w,py,0x9AAABB1B,1)
 end
 local quarter=60/(visual.bpm or 120)
 local beat=quarter*4/math.max(1,visual.meter_den or 4)
 local beat_px=gw*beat/duration
 if beat_px>=8 then
  local beats=math.min(500,math.floor(duration/beat)+1)
  for i=0,beats do
   local px=gx+gw*i*beat/duration
   if px<=gx+gw then
    local major=i%math.max(1,visual.meter_num or 4)==0
    r.ImGui_DrawList_AddLine(dl,px,y,px,y+h,major and 0x93A6BB66 or 0x93A6BB27,1)
   end
  end
 end
 for _,e in ipairs(notes) do
  if e.pitch>=low and e.pitch<=high then
   local a=gx+gw*clamp(e.start/duration,0,1)
   local b=gx+gw*clamp(e.finish/duration,0,1)
   local py=y+(high-e.pitch)*h/rows
   local color=palette.accent or 0x5CABD9FF
   r.ImGui_DrawList_AddRectFilled(dl,a,py+1,math.max(a+1,b-1),py+math.max(2,h/rows-1),color,2)
  end
 end
 local position=state.visualizer_cursor_time or preview.position or 0
 local cx=gx+gw*clamp(position/duration,0,1)
 r.ImGui_DrawList_AddLine(dl,cx,y,cx,y+h,0xF9DC75EE,1.5)
 r.ImGui_DrawList_AddLine(dl,gx,y,gx,y+h,0xAABBCC66,1)
end
return M
