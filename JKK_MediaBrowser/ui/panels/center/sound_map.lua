-- @noindex
-- Axis-based Galaxy. Logical feature positions never move under animation.
-- Drawing is bounded; overlapping files remain accessible via a paged list.
local F=require('sound_character.features')
local Palette=require('ui.theme.theme_palette')
local Preview=require('audio.preview')
local M={}
local function clock() return reaper.time_precise and reaper.time_precise() or os.clock() end
function M.stop(state)
 if state._sound_map_audition then state._sound_map_audition:close();state._sound_map_audition=nil end
 if state._sound_map_runtime then state._sound_map_runtime.hover=nil;state._sound_map_runtime.press=nil;state._sound_map_runtime.last_audition=nil end
end
local function save(state,model)
 require('ui.search.tabs').capture(state,model)
 require('ui.search.navigation').observe(state,model)
 if state.save_layout_profiles then state.save_layout_profiles() end
end
local function mods(ctx)
 local r=reaper;local v=r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0
 return r.ImGui_Mod_Ctrl and (v&r.ImGui_Mod_Ctrl())~=0,
  r.ImGui_Mod_Shift and (v&r.ImGui_Mod_Shift())~=0,
  r.ImGui_Mod_Alt and (v&r.ImGui_Mod_Alt())~=0
end
-- Per-axis zoom: the wheel scales c.zoom (both axes); the min/max handles at
-- the axis ends change c.zs_x / c.zs_y (that axis only, relative to c.zoom).
local function zooms(c)
 local z=tonumber(c.zoom) or 1
 return F.clamp(z*(tonumber(c.zs_x) or 1),1,512),F.clamp(z*(tonumber(c.zs_y) or 1),1,512)
end
M.zooms=zooms
function M.bounds(c)
 local zx,zy=zooms(c);local hx,hy=.5/zx,.5/zy
 return (c.cx or .5)-hx,(c.cy or .5)-hy,(c.cx or .5)+hx,(c.cy or .5)+hy
end
function M.point_radius(c)
 local zx,zy=zooms(c)
 return math.min(16,3.2*math.sqrt(math.max(1,math.sqrt(zx*zy)))) -- default dot radius 3.2 px (grows with zoom)
end
local function hit_radius(c) return math.max(14,M.point_radius(c)*3.2) end -- wider hover pick
function M.reset_view(c,rt)
 c.zoom=1;c.cx=.5;c.cy=.5;c.zs_x=nil;c.zs_y=nil
 rt.zoom_target=nil;rt.zoom_anchor=nil;rt.pan=nil;rt.visible_cache=nil;rt.edge=nil
 rt.offsets={};rt.magnified={}
end
local function screen(c,x,y,b)
 local zx,zy=zooms(c)
 return b.x+(x-(c.cx or .5))*zx*b.w+b.w*.5,
 b.y+b.h*.5-(y-(c.cy or .5))*zy*b.h
end
local function world(c,x,y,b)
 local zx,zy=zooms(c)
 return (c.cx or .5)+(x-b.x-b.w*.5)/(zx*b.w),
 (c.cy or .5)-(y-b.y-b.h*.5)/(zy*b.h)
end
-- Plot rectangle inside the Galaxy area: left margin for the Y min/max
-- handles, a top row for the Y axis selector, two bottom rows for the X
-- min/max handles and the X axis selector / footer.
M.EDGE_W=58
function M.plot_bounds(x,y,width,height,frame_h)
 frame_h=frame_h or 22
 local left,top,right,bottom=M.EDGE_W+8,frame_h+8,12,frame_h*2+14
 return {x=x+left,y=y+top,w=math.max(1,width-left-right),h=math.max(1,height-top-bottom)}
end
-- Stable pseudo-random rank in [0,1) for a point (changes with the seed).
local function rank(id,i,seed)
 local h=((math.type(id)=='integer' and id or i)*2654435761+(seed or 1)*40503)&0xffffffff
 h=h~(h>>16);h=(h*0x45d9f3b)&0xffffffff;h=h~(h>>16);h=(h*0x45d9f3b)&0xffffffff;h=h~(h>>16)
 return h/4294967296
end
M.rank=rank
M.RANDOM_SAMPLE_LIMIT=50 -- random sampling up to 50x the point limit in view
function M.visible(map,c,budget)
 local x1,y1,x2,y2=M.bounds(c)
 local zx,zy=zooms(c)
 -- More files in view than the limit: draw a RANDOM sample of `budget`
 -- (Galaxy settings > Shuffle shown points picks another sample). The same
 -- seed keeps the same points while panning; zooming in only adds points.
 do
  local grid=map.grid
  local a,b=math.max(0,math.floor(x1*grid)),math.min(grid-1,math.floor(x2*grid))
  local d,e=math.max(0,math.floor(y1*grid)),math.min(grid-1,math.floor(y2*grid))
  local cells={};local count=0
  local represented=0
  for y=d,e do for x=a,b do local key=x+y*grid;local bucket=map.cells[key];if bucket then
   cells[#cells+1]=bucket;count=count+#bucket;represented=represented+(map.cell_counts and map.cell_counts[key] or #bucket)
  end end end
  if count<=budget*M.RANDOM_SAMPLE_LIMIT then
   local keep=count<=budget and 2 or budget/count
   local seed=tonumber(c.sample_seed) or 1
   local out={}
   for _,bucket in ipairs(cells) do
    for _,p in ipairs(bucket) do
     if map.xs[p]>=x1 and map.xs[p]<=x2 and map.ys[p]>=y1 and map.ys[p]<=y2
       and (keep>1 or rank(map.ids[p],p,seed)<keep) then out[#out+1]=p end
    end
   end
   if #out>budget then for i=#out,budget+1,-1 do out[i]=nil end end
   return out,represented
  end
 end
 -- Very large maps: bounded level-of-detail (cost independent of file count).
 if math.max(zx,zy)<=2 and map.coarse then
  local reps={};local total=0
  for gy=math.max(0,math.floor(y1*64)),math.min(63,math.floor(y2*64)) do
   for gx=math.max(0,math.floor(x1*64)),math.min(63,math.floor(x2*64)) do
    local cell=map.coarse[gx+gy*64]
    if cell then
     total=total+cell.count
     local i=cell.point
     if map.xs[i]>=x1 and map.xs[i]<=x2 and map.ys[i]>=y1 and map.ys[i]<=y2 then reps[#reps+1]=i end
    end
   end
  end
  if #reps<=budget then return reps,total end
  local out={};local stride=math.ceil(#reps/budget)
  for i=1,#reps,stride do out[#out+1]=reps[i] end
  return out,total
 end
 local grid=map.grid
 local a,b=math.max(0,math.floor(x1*grid)),math.min(grid-1,math.floor(x2*grid))
 local d,e=math.max(0,math.floor(y1*grid)),math.min(grid-1,math.floor(y2*grid))
 local cells={};local count=0
 for y=d,e do for x=a,b do local bucket=map.cells[x+y*grid];if bucket then cells[#cells+1]=bucket;count=count+#bucket end end end
 local out={};local stride=math.max(1,math.ceil(count/budget));local phase=0
 for _,bucket in ipairs(cells) do
  -- Skip in O(visible cells + render budget), never scan all bucket members.
  local start=1+((stride-phase)%stride)
  for i=start,#bucket,stride do
   local p=bucket[i]
   if map.xs[p]>=x1 and map.xs[p]<=x2 and map.ys[p]>=y1 and map.ys[p]<=y2 then out[#out+1]=p end
   if #out>=budget then return out,count end
  end
  phase=(phase+#bucket)%stride
 end
 return out,count
end
function M.near(map,c,b,mx,my,offsets)
 local hit=hit_radius(c)
 local radius=hit+(offsets and 13 or 0)
 local zx,zy=zooms(c)
 local x,y=world(c,mx,my,b);local rx=radius/(b.w*zx);local ry=radius/(b.h*zy)
 local g=map.grid;local best,dist=nil,hit*hit+1;local overlap=nil;local overlap_count=0
 for gy=math.max(0,math.floor((y-ry)*g)),math.min(g-1,math.floor((y+ry)*g)) do
  for gx=math.max(0,math.floor((x-rx)*g)),math.min(g-1,math.floor((x+rx)*g)) do
   local bucket=map.cells[gx+gy*g]
   if bucket then
    for i=1,math.min(256,#bucket) do
     local p=bucket[i];local sx,sy=screen(c,map.xs[p],map.ys[p],b)
     local off=offsets and offsets[p];if off then sx=sx+off.x;sy=sy+off.y end
     local ds=(sx-mx)^2+(sy-my)^2
     if ds<dist then best=p;dist=ds;overlap=bucket;overlap_count=map.cell_counts and map.cell_counts[gx+gy*g] or #bucket end
    end
   end
  end
 end
 return best,overlap,overlap_count
end
local function audition(state,model,rt,id,c)
 if not c.hover_play or not id or rt.last_audition==id then return end
 local item=model:get_item(id);if not item then return end
 rt.last_audition=id;rt.last_start=clock()
 if tostring(item.path):lower():match('%.mid[i]?$') then return end
 if state.audio_preview then state.audio_preview:stop() end
 local p=state._sound_map_audition or Preview.new();state._sound_map_audition=p
 p:set_item(item.path,item.technical and item.technical.duration_seconds or 0)
 if state.audio_preview then
  for _,key in ipairs({'gain_db','pitch','playrate','preserve_pitch','mono'}) do p[key]=state.audio_preview[key] end
 end
 -- Settings > Auto skip leading silence applies here too: start at the first
 -- sound event found by the analysis (unanalyzed files start at 0).
 local start=0
 if (state.layout_profiles or {}).auto_skip_leading_silence==true and model._sound_character then
  local onset=model._sound_character:onset(item)
  local duration=tonumber(item.technical and item.technical.duration_seconds) or 0
  if onset and onset>.005 and (duration<=0 or onset<duration-.05) then start=onset-.005 end
 end
 local ok,err=p:play(start);if not ok then rt.audio_error=tostring(err) end
end
local function range(c,axis,a,b)
 local id=c[axis];if id=='random' then return end
 local f=F.by_id[id];if not f then return end
 if c['flip_'..axis] then a,b=1-b,1-a end
 local v={enabled=true,min=F.inverse(id,a),max=F.inverse(id,b)}
 v.open_min=a<=0;v.open_max=b>=1
 c.ranges[id]=v
end
local function begin_selection(rt,map,c,p,b,model,state)
 local ax,ay=world(c,p.x,p.y,b);local bx,by=world(c,p.last_x,p.last_y,b)
 local x1,x2=math.min(ax,bx),math.max(ax,bx);local y1,y2=math.min(ay,by),math.max(ay,by)
 -- Dragging ONLY selects files. It never sets ranges (ranges exclude files
 -- from Table and Galaxy; they are edited in the Sound Character popup).
 local selected={}
 if p.ctrl then for id in pairs(state.multi_selected or {}) do selected[id]=true end end
 rt.selection=coroutine.create(function()
  for i,id in ipairs(map.ids) do
   if map.xs[i]>=x1 and map.xs[i]<=x2 and map.ys[i]>=y1 and map.ys[i]<=y2 then selected[id]=true end
   if i%2048==0 then coroutine.yield() end
  end
  state.multi_selected=selected;local n,single=0,nil
  for id in pairs(selected) do n=n+1;single=id end
  state.multi_count=n;model:select_item(n==1 and single or nil)
  require('ui.project.current_project').select_items(state,model,selected)
 end)
end
-- Axis values use "nice" numbers only (1 / 2 / 3 / 5 x 10^n on log axes such
-- as Frequency: 50, 100, 200, 500, 1k, 2k, 5k ...; round steps on linear
-- axes). Handles snap to them while dragged; ticks are drawn only on them.
local function nice_step(x)
 if not (x and x>0) then return 1 end
 local p=10^math.floor(math.log(x,10));local m=x/p
 return (m<=1 and 1 or m<=2 and 2 or m<=5 and 5 or 10)*p
end
local ladder_cache={}
local function ladder(f)
 local cached=ladder_cache[f.id];if cached then return cached end
 local out={}
 if f.log then
  local seen={}
  local function add(v) local key=string.format('%.6g',v);if not seen[key] then seen[key]=true;out[#out+1]=v end end
  add(f.min);add(f.max)
  for k=-4,6 do for _,m in ipairs({1,2,3,5}) do
   local v=m*10^k;if v>=f.min*(1-1e-9) and v<=f.max*(1+1e-9) then add(v) end
  end end
 else
  local step=nice_step((f.max-f.min)/40)
  for i=math.ceil(f.min/step-1e-9),math.floor(f.max/step+1e-9) do out[#out+1]=i*step end
 end
 table.sort(out);ladder_cache[f.id]=out;return out
end
local function forward(f,v)
 local n=f.log and math.log(math.max(f.min,v)/f.min)/math.log(f.max/f.min) or (v-f.min)/(f.max-f.min)
 return F.clamp(n,0,1)
end
local function nearest(f,v)
 local best,dist=v,math.huge
 for _,x in ipairs(ladder(f)) do
  local d=f.log and math.abs(math.log(x/math.max(1e-12,v))) or math.abs(x-v)
  if d<dist then best,dist=x,d end
 end
 return best
end
local function trim(s) s=s:gsub('(%.%d-)0+$','%1');s=s:gsub('%.$','');return s end
function M.format_value(f,v)
 local function int(x) return string.format('%d',math.floor(x+.5)) end
 if f.unit=='%' then return int(v*100)..'%' end
 if f.unit=='Hz' then
  if v>=1000 then return trim(string.format('%.1f',v/1000))..'k' end
  return int(v)
 end
 if f.unit=='dBFS' or f.unit=='count' then return int(v) end
 if f.unit=='ms' or f.unit=='s' then
  return (v>=1 and int(v) or trim(string.format('%.3f',v)))..' '..f.unit
 end
 return trim(string.format('%.2f',v))
end
-- Value shown for world position n on an axis (flip applied), as the
-- nearest nice number.
function M.axis_text(c,axis,n)
 local nd=F.clamp(c['flip_'..axis] and 1-n or n,0,1)
 local f=F.by_id[c[axis]]
 if not f then return string.format('%d%%',math.floor(nd*20+.5)*5) end -- Random axis: position only
 return M.format_value(f,nearest(f,F.inverse(f.id,nd)))
end
-- Grid / label positions for the visible window [lo,hi] (world units).
function M.ticks(c,axis,lo,hi,pixels)
 local f=F.by_id[c[axis]];local flip=c['flip_'..axis];local out={}
 if not f then for t=1,3 do out[#out+1]={n=lo+(hi-lo)*t/4} end;return out end
 local d1,d2=flip and 1-hi or lo,flip and 1-lo or hi
 local c1,c2=F.clamp(d1,0,1),F.clamp(d2,0,1)
 local most=math.max(2,math.floor((pixels or 400)/(axis=='x' and 70 or 34)))
 local values={}
 if c2>c1 then
  local vlo,vhi=F.inverse(f.id,c1),F.inverse(f.id,c2)
  if f.log then
   local sets={{[1]=true,[2]=true,[3]=true,[5]=true},{[1]=true,[2]=true,[5]=true},{[1]=true}}
   for _,set in ipairs(sets) do
    values={}
    for _,v in ipairs(ladder(f)) do
     local m=v/10^math.floor(math.log(v,10)+1e-9);local mi=math.floor(m+.5)
     if v>=vlo*(1-1e-9) and v<=vhi*(1+1e-9) and set[mi] and math.abs(m-mi)<1e-6 then values[#values+1]=v end
    end
    if #values<=most then break end
   end
   while #values>most do local thin={};for i=1,#values,2 do thin[#thin+1]=values[i] end;values=thin end
  else
   local step=nice_step((vhi-vlo)/math.max(2,math.min(6,most)))
   for i=math.ceil(vlo/step-1e-9),math.floor(vhi/step+1e-9) do values[#values+1]=i*step end
  end
 end
 for _,v in ipairs(values) do
  local nd=forward(f,v)
  out[#out+1]={n=flip and 1-nd or nd,label=M.format_value(f,v)}
 end
 return out
end
M.ladder=ladder;M.forward=forward;M.nearest=nearest
local function axis_window(c,axis)
 local zx,zy=zooms(c);local z=axis=='x' and zx or zy
 local center=axis=='x' and (c.cx or .5) or (c.cy or .5)
 return center-.5/z,center+.5/z
end
local function set_axis_window(c,axis,lo,hi)
 local span=F.clamp(hi-lo,1/512,1)
 c['zs_'..axis]=(1/span)/math.max(1,tonumber(c.zoom) or 1)
 if axis=='x' then c.cx=(lo+hi)*.5 else c.cy=(lo+hi)*.5 end
end
M.axis_window=axis_window;M.set_axis_window=set_axis_window
-- Typed values (double-click on a handle) are shown exactly while that edge
-- stays where the value put it; any drag / zoom / reset shows nice values.
function M.edge_text(c,axis,edge,world)
 local typed=c['typed_'..axis..'_'..edge];local f=F.by_id[c[axis]]
 if type(typed)=='table' and f and tonumber(typed.v) and tonumber(typed.n) and math.abs(typed.n-world)<1e-7 then
  return M.format_value(f,typed.v)
 end
 return M.axis_text(c,axis,world)
end
-- "5k", "5000", "5 kHz", "-12 dB", "250 ms", "40%" ... -> value in the axis unit.
function M.parse_value(f,text)
 local s=tostring(text or ''):lower():gsub('%s','')
 s=s:gsub('hz$','')
 local mult=1
 if f and f.unit=='Hz' and s:match('k$') then mult=1000;s=s:sub(1,-2) end
 if f and f.unit=='ms' then s=s:gsub('ms$','') elseif f and f.unit=='s' then s=s:gsub('s$','') end
 s=s:gsub('dbfs$',''):gsub('db$',''):gsub('%%$','')
 local v=tonumber(s);if not v or v~=v or math.abs(v)==math.huge then return nil end
 v=v*mult
 if not f or f.unit=='%' then v=v/100 end -- Random axis: percent position
 return v
end
function M.apply_typed(c,axis,edge,text)
 local f=F.by_id[c[axis]]
 local v=M.parse_value(f,text);if not v then return false,'Enter a number' end
 local nd
 if f then v=F.clamp(v,f.min,f.max);nd=forward(f,v) else nd=F.clamp(v,0,1) end
 local world=c['flip_'..axis] and 1-nd or nd
 local lo,hi=axis_window(c,axis)
 if edge=='min' then
  if world>=hi-1/512 then return false,'Must be below the other end' end
  set_axis_window(c,axis,world,hi)
 else
  if world<=lo+1/512 then return false,'Must be above the other end' end
  set_axis_window(c,axis,lo,world)
 end
 c['typed_'..axis..'_'..edge]=f and {v=v,n=world} or nil
 return true
end
local function api(name) local f=reaper[name];return type(f)=='function' and f or nil end
-- Mouse lock while a handle is dragged: the OS cursor is hidden and put back
-- at its press point every frame (needs js_ReaScriptAPI); without it the
-- drag still follows the mouse anywhere until the button is released.
local function begin_edge_drag(ctx,rt,c,axis,edge)
 local r=reaper
 local lo,hi=axis_window(c,axis)
 local world=edge=='min' and lo or hi
 local e={axis=axis,edge=edge,pos=c['flip_'..axis] and 1-world or world,span=hi-lo}
 if api('GetMousePosition') and api('JS_Mouse_SetPosition') then
  local ok,mx,my=pcall(r.GetMousePosition)
  if ok and tonumber(mx) and tonumber(my) then e.os_x,e.os_y=mx,my end
 end
 if not e.os_x then local mx,my=r.ImGui_GetMousePos(ctx);e.last_x=tonumber(mx) or 0;e.last_y=tonumber(my) or 0 end
 local os_name=tostring(api('GetOS') and r.GetOS() or '')
 e.flip_os=e.os_x~=nil and (os_name:match('OSX')~=nil or os_name:match('macOS')~=nil)
 rt.edge=e
end
-- Min / max handle at an axis end: a button showing the value at that edge.
-- Y handles: drag up / down. X handles: drag left / right. Double-click:
-- type a value; right-click: reset that end. Not a slider.
M.DRAG_SENSITIVITY=.0016 -- share of the visible span per pixel (was .004)
-- Proximity magnification: dots within MAGNIFY_RADIUS px of the cursor grow,
-- up to (1 + MAGNIFY_GAIN) x their size right under it (was 60 px / 1.8).
M.MAGNIFY_RADIUS=80
M.MAGNIFY_GAIN=1.5
local function edge_handle(ctx,c,rt,axis,edge,hx,hy,hw,hh)
 local r=reaper
 if api('ImGui_SetCursorScreenPos') then r.ImGui_SetCursorScreenPos(ctx,hx,hy) end
 local lo,hi=axis_window(c,axis)
 r.ImGui_Button(ctx,M.edge_text(c,axis,edge,edge=='min' and lo or hi)..'##galaxy_'..axis..'_'..edge,hw,hh)
 local hov=api('ImGui_IsItemHovered') and r.ImGui_IsItemHovered(ctx)
 local e=rt.edge
 local mine=e and e.axis==axis and e.edge==edge
 local cursor=axis=='x' and 'ImGui_MouseCursor_ResizeEW' or 'ImGui_MouseCursor_ResizeNS'
 if hov and not mine and api('ImGui_SetMouseCursor') and api(cursor) then
  r.ImGui_SetMouseCursor(ctx,r[cursor]())
 end
 -- Double-click: type a value. Right-click: reset this end to the full range.
 if hov and api('ImGui_IsMouseDoubleClicked') and r.ImGui_IsMouseDoubleClicked(ctx,0) then
  rt.edge=nil
  rt.edge_input={axis=axis,edge=edge,text=M.axis_text(c,axis,edge=='min' and lo or hi):gsub('%s*m?s$',''):gsub('%%$',''),focus=true}
  if api('ImGui_OpenPopup') then r.ImGui_OpenPopup(ctx,'##galaxy_edge_input') end
  return
 end
 if hov and not e and r.ImGui_IsMouseClicked(ctx,1) then
  if edge=='min' then set_axis_window(c,axis,0,hi) else set_axis_window(c,axis,lo,1) end
  c['typed_'..axis..'_'..edge]=nil
  rt.zoom_target=nil;rt.visible_cache=nil;rt.save_after=clock()+.5
  return
 end
 if hov and not e and r.ImGui_IsMouseClicked(ctx,0) then begin_edge_drag(ctx,rt,c,axis,edge);e=rt.edge;mine=true end
 if not mine then
  if hov and api('ImGui_SetTooltip') then
   r.ImGui_SetTooltip(ctx,(axis=='x' and 'Drag left / right' or 'Drag up / down')..' to change. Double-click: type a value. Right-click: reset.')
  end
  return
 end
 if not r.ImGui_IsMouseDown(ctx,0) then rt.edge=nil;rt.save_after=clock()+.2;return end
 if api('ImGui_SetMouseCursor') and api('ImGui_MouseCursor_None') then
  r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_None())
 end
 local dx,dy=0,0
 if e.os_x then
  local ok,mx,my=pcall(r.GetMousePosition)
  if ok and tonumber(mx) and tonumber(my) then
   dx=mx-e.os_x;dy=my-e.os_y;if e.flip_os then dy=-dy end
   if mx~=e.os_x or my~=e.os_y then pcall(r.JS_Mouse_SetPosition,e.os_x,e.os_y) end
  end
 else
  local mx,my=r.ImGui_GetMousePos(ctx);mx=tonumber(mx) or e.last_x;my=tonumber(my) or e.last_y
  dx=mx-(e.last_x or mx);dy=my-e.last_y;e.last_x=mx;e.last_y=my
 end
 -- Larger shown value: up on Y handles, right on X handles.
 local step=axis=='x' and dx or -dy
 if step==0 then return end
 -- Positions are in DISPLAY units (flip applied).
 e.pos=F.clamp(e.pos+step*e.span*M.DRAG_SENSITIVITY,0,1)
 local f=F.by_id[c[axis]];local nd
 if not f then nd=math.floor(e.pos*20+.5)/20
 else nd=forward(f,nearest(f,F.inverse(f.id,math.min(e.pos,1)))) end
 local world=c['flip_'..axis] and 1-nd or nd
 -- The handle on a screen side always moves that side's world edge.
 if edge=='min' then
  if world<hi-1/512 then set_axis_window(c,axis,world,hi) end
 else
  if world>lo+1/512 then set_axis_window(c,axis,lo,world) end
 end
 rt.zoom_target=nil;rt.visible_cache=nil;rt.save_after=clock()+.5
end
local function axis_combo(ctx,c,axis,width)
 local r=reaper;local changed=false
 local f=F.by_id[c[axis]]
 local shown=axis:upper()..'   '..(f and (f.label..(f.unit and f.unit~='' and ' ('..f.unit..')' or '')) or 'Random')
 if api('ImGui_SetNextItemWidth') then r.ImGui_SetNextItemWidth(ctx,width) end
 -- HeightLargest: the list is as tall as needed, never a scrolling list.
 local flags=api('ImGui_ComboFlags_HeightLargest') and r.ImGui_ComboFlags_HeightLargest() or 0
 if r.ImGui_BeginCombo(ctx,'##galaxy_axis_'..axis,shown,flags) then
  local entries={{'random','Random'}};for _,e in ipairs(F.list) do entries[#entries+1]={e.id,e.label} end
  for _,e in ipairs(entries) do
   if r.ImGui_Selectable(ctx,e[2]..'##galaxy_axis_'..axis..'_'..e[1],c[axis]==e[1]) and c[axis]~=e[1] then c[axis]=e[1];changed=true end
  end
  r.ImGui_EndCombo(ctx)
 end
 return changed
end
local function text_w(ctx,text)
 local r=reaper
 if api('ImGui_CalcTextSize') then local w=r.ImGui_CalcTextSize(ctx,text);if tonumber(w) then return w end end
 return #text*7
end
-- Axis selectors at the far end of each axis (Y: above its top end, X: under
-- its right end), with Flip next to them, and the four min/max handles.
local function draw_axes(ctx,model,state,svc,c,rt,b,x,y,width,height,frame_h,p,dl)
 local r=reaper;local changed=false
 if not api('ImGui_SetCursorScreenPos') then return end
 local ew=M.EDGE_W
 -- Y handles: left of the axis, aligned with its top (max) and bottom (min).
 edge_handle(ctx,c,rt,'y','max',x+4,b.y,ew,frame_h)
 edge_handle(ctx,c,rt,'y','min',x+4,b.y+b.h-frame_h,ew,frame_h)
 -- X handles: under the axis, aligned with its left (min) and right (max).
 local hy=b.y+b.h+4
 edge_handle(ctx,c,rt,'x','min',b.x,hy,ew,frame_h)
 edge_handle(ctx,c,rt,'x','max',b.x+b.w-ew,hy,ew,frame_h)
 -- Value typed after a double-click on a handle.
 local inp=rt.edge_input
 if inp and api('ImGui_BeginPopup') and r.ImGui_BeginPopup(ctx,'##galaxy_edge_input') then
  local f=F.by_id[c[inp.axis]]
  r.ImGui_Text(ctx,string.format('%s %s  (%s)',inp.axis:upper(),inp.edge,f and (f.unit=='%' and '%' or f.unit) or '% of axis'))
  if inp.focus and api('ImGui_SetKeyboardFocusHere') then r.ImGui_SetKeyboardFocusHere(ctx);inp.focus=false end
  if api('ImGui_SetNextItemWidth') then r.ImGui_SetNextItemWidth(ctx,110) end
  local flags=api('ImGui_InputTextFlags_EnterReturnsTrue') and r.ImGui_InputTextFlags_EnterReturnsTrue() or 0
  local entered,text=r.ImGui_InputText(ctx,'##galaxy_edge_value',inp.text,flags)
  if type(text)=='string' then inp.text=text end
  r.ImGui_SameLine(ctx)
  if r.ImGui_Button(ctx,'OK##galaxy_edge_ok') then entered=true end
  if entered then
   local ok,why=M.apply_typed(c,inp.axis,inp.edge,inp.text)
   if ok then
    rt.zoom_target=nil;rt.visible_cache=nil;rt.save_after=clock()+.2;rt.edge_input=nil
    if api('ImGui_CloseCurrentPopup') then r.ImGui_CloseCurrentPopup(ctx) end
   else inp.error=why end
  end
  if inp.error then r.ImGui_TextDisabled(ctx,inp.error) end
  r.ImGui_EndPopup(ctx)
 elseif inp then rt.edge_input=nil end
 local combo_w=math.max(120,math.min(230,b.w*.4))
 -- Y selector above the top end of the Y axis.
 r.ImGui_SetCursorScreenPos(ctx,b.x,y+3)
 if axis_combo(ctx,c,'y',combo_w) then changed=true end
 r.ImGui_SameLine(ctx)
 local a,v=r.ImGui_Checkbox(ctx,'Flip Y##galaxy_flip_y',c.flip_y==true);if a then c.flip_y=v;changed=true end
 if c.x=='random' or c.y=='random' then
  r.ImGui_SameLine(ctx)
  if r.ImGui_Button(ctx,'Shuffle random axis##galaxy_shuffle') then c.seed=(c.seed or 17)+1;changed=true end
 end
 -- X selector under the right end of the X axis, Flip X just before it.
 local row_y=hy+frame_h+4
 local flip_w=frame_h+4+text_w(ctx,'Flip X')
 local combo_x=b.x+b.w-combo_w
 local flip_x=combo_x-10-flip_w
 r.ImGui_SetCursorScreenPos(ctx,flip_x,row_y)
 a,v=r.ImGui_Checkbox(ctx,'Flip X##galaxy_flip_x',c.flip_x==true);if a then c.flip_x=v;changed=true end
 r.ImGui_SetCursorScreenPos(ctx,combo_x,row_y)
 if axis_combo(ctx,c,'x',combo_w) then changed=true end
 -- Footer (left of the X selector, only when it fits).
 local map=svc.map;local zx,zy=zooms(c)
 local zoom_text=math.abs(zx-zy)<.01 and string.format('%.1fx',zx) or string.format('X %.1fx  Y %.1fx',zx,zy)
 local line_h=api('ImGui_GetTextLineHeight') and r.ImGui_GetTextLineHeight(ctx) or 16
 for _,footer in ipairs({
   string.format('%d mapped / %d unavailable  |  %s  |  Wheel: zoom   Middle: pan / click: reset   Drag: select (Ctrl: add)',map and (map.mapped or map.n) or 0,map and map.unknown or 0,zoom_text),
   string.format('%d mapped / %d unavailable  |  %s',map and (map.mapped or map.n) or 0,map and map.unknown or 0,zoom_text)}) do
  if x+4+text_w(ctx,footer)<flip_x-12 then
   r.ImGui_DrawList_AddText(dl,x+4,row_y+(frame_h-line_h)*.5,p.heard_text,footer);break
  end
 end
 if changed then
  rt.visible_cache=nil
  svc:request();save(state,model)
 end
end
-- Galaxy settings > Max points: 1,200 / 3,000 / 7,000 drawn at once.
M.POINT_LIMITS={1200,3000,7000}
function M.max_points(c)
 local n=tonumber(c.max_points)
 for _,v in ipairs(M.POINT_LIMITS) do if n==v then return v end end
 return c.quality=='low' and 1200 or c.quality=='high' and 7000 or 3000
end
-- Galaxy settings > Color. Gradients use the active JKK theme's colors;
-- random modes pick from the 10 JKK ColorPalette presets (JKK_Shared).
local color_palettes
local function palettes()
 if color_palettes then return color_palettes end
 color_palettes={}
 local here=(debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
 local ok,data=pcall(dofile,here..'../../../../JKK_Shared/Modules/JKK_ColorPalette_Data.lua')
 if ok and type(data)=='table' and type(data.default_palettes)=='table' then
  for _,p in ipairs(data.default_palettes) do
   if type(p)=='table' and type(p.colors)=='table' and #p.colors>0 then color_palettes[#color_palettes+1]={name=tostring(p.name or ('Palette '..(#color_palettes+1))),colors=p.colors} end
   if #color_palettes>=10 then break end
  end
 end
 if #color_palettes==0 then -- JKK_Shared not installed: one built-in set
  color_palettes[1]={name='Default',colors={0xE65B55FF,0xE97945FF,0xDDA13FFF,0xE5C64AFF,0xA9C94DFF,0x6FBF54FF,0x42AE68FF,0x39B99AFF,0x42B6D6FF,0x4E7FD1FF,0x835BCCFF,0xCE59B5FF}}
 end
 return color_palettes
end
function M.color_entries()
 local out={{'x','Gradient: X axis (theme)'},{'y','Gradient: Y axis (theme)'},{'xy','Gradient: X + Y (theme)'}}
 for i,p in ipairs(palettes()) do out[#out+1]={'random'..i,'Random colors: '..p.name} end
 return out
end
function M.color_mode(c)
 local v=c.color
 if v=='x' or v=='y' or v=='xy' then return v end
 local k=type(v)=='string' and tonumber(v:match('^random(%d+)$'))
 if k and k>=1 and k<=#palettes() then return v end
 return 'x' -- old 'frequency' / 'single' / unknown
end
local function point_color(c,map,i,palette,state)
 local mode=M.color_mode(c)
 local key=mode..'|'..tostring(palette.accent)..'|'..tostring(palette.text)
 if map.colors_key~=key then map.colors={};map.colors_key=key end
 local cached=map.colors[i];if cached then return cached end
 local color
 local k=tonumber(mode:match('^random(%d+)$'))
 if k then
  local set=palettes()[k].colors
  color=set[math.floor(rank(map.ids[i],i,k*7919)*#set)+1] or palette.accent
 else
  local a=Palette.role(state,'accent_main',0x569CD6FF)
  local b=Palette.role(state,'text_accent',0xECAA62FF)
  if mode=='x' then color=Palette.mix(a,b,map.xs[i])
  elseif mode=='y' then color=Palette.mix(a,b,map.ys[i])
  else
   local c2=Palette.role(state,'btn_confirm',0x2A9A80FF)
   local d=Palette.mix(b,0xD9534FFF,.55)
   color=Palette.mix(Palette.mix(a,b,map.xs[i]),Palette.mix(c2,d,map.xs[i]),map.ys[i])
  end
 end
 color=(color&0xFFFFFF00)|0xFF
 map.colors[i]=color;return color
end
function M.draw(ctx,model,state,svc,width,height,center)
 local r=reaper;local c=svc.config
 c.zoom=F.clamp(tonumber(c.zoom) or 1,1,128);c.cx=F.clamp(tonumber(c.cx) or .5,-.1,1.1);c.cy=F.clamp(tonumber(c.cy) or .5,-.1,1.1)
 local rt=state._sound_map_runtime or {};state._sound_map_runtime=rt
 local dt=math.min(.1,math.max(.001,clock()-(rt.frame_time or clock())));rt.frame_time=clock()
 local map=svc.map
 local interactive=map and not svc.job
 if rt.revision~=(map and map.revision) or rt.tab~=state.search_tabs.active then
  M.stop(state);rt.selection=nil;rt.press=nil;rt.context_id=nil;rt.context_bucket=nil;rt.magnified={};rt.offsets={};rt.visible_cache=nil;rt.revision=map and map.revision;rt.tab=state.search_tabs.active
 end
 if not interactive then rt.selection=nil;rt.press=nil;rt.context_id=nil;rt.context_bucket=nil end
 if state._sound_map_audition then state._sound_map_audition:tick() end
 if rt.selection then
  local ok,err=coroutine.resume(rt.selection)
  if not ok then state.notice=err;rt.selection=nil
  elseif coroutine.status(rt.selection)=='dead' then rt.selection=nil end
 end
 local x,y=r.ImGui_GetCursorScreenPos(ctx)
 local frame_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 22
 local b=M.plot_bounds(x,y,width,height,frame_h)
 if rt.zoom_target and rt.zoom_anchor then
  c.zoom=c.zoom+(rt.zoom_target-c.zoom)*(1-math.exp(-dt*16))
  if math.abs(c.zoom-rt.zoom_target)<.001 then c.zoom=rt.zoom_target;rt.zoom_target=nil end
  local zx,zy=zooms(c)
  local a=rt.zoom_anchor;c.cx=a.x-a.px/zx;c.cy=a.y+a.py/zy
 end
 do
  local zx,zy=zooms(c);local hx,hy=.5/zx,.5/zy
  c.cx=F.clamp(c.cx,-hx*.1,1+hx*.1);c.cy=F.clamp(c.cy,-hy*.1,1+hy*.1)
 end
 local base_radius=M.point_radius(c)
 state._results_focus_rect={x1=x,y1=y,x2=x+width,y2=y+height}
 -- The canvas hit area is the plot only: the axis handles and selectors in
 -- the margins are normal widgets and must receive their own mouse input.
 if type(r.ImGui_SetCursorScreenPos)=='function' then r.ImGui_SetCursorScreenPos(ctx,b.x,b.y) end
 r.ImGui_InvisibleButton(ctx,'##jkk_galaxy_canvas',b.w,b.h)
 local hovered=r.ImGui_IsItemHovered(ctx);local active=r.ImGui_IsItemActive(ctx)
 local popup=r.ImGui_IsPopupOpen and r.ImGui_PopupFlags_AnyPopupId and r.ImGui_PopupFlags_AnyPopupLevel
  and r.ImGui_IsPopupOpen(ctx,'',r.ImGui_PopupFlags_AnyPopupId()|r.ImGui_PopupFlags_AnyPopupLevel())
 if popup then hovered=false;M.stop(state) end
 if popup then rt.pan=nil end
 local dl=r.ImGui_GetWindowDrawList(ctx);local p=Palette.get(state)
 r.ImGui_DrawList_AddRectFilled(dl,x,y,x+width,y+height,p.canvas)
 r.ImGui_DrawList_AddRect(dl,b.x,b.y,b.x+b.w,b.y+b.h,Palette.mix(p.text,p.canvas,.75))
 local x1,y1,x2,y2=M.bounds(c)
 -- Grid lines and labels sit on nice values only (100, 1k, 5k ...). Labels
 -- that would touch the min/max handles at the axis ends are skipped.
 local grid=Palette.mix(p.text,p.canvas,.91)
 for _,a in ipairs({'x','y'}) do
  local lo,hi=a=='x' and x1 or y1,a=='x' and x2 or y2
  for _,t in ipairs(M.ticks(map and map.config or c,a,lo,hi,a=='x' and b.w or b.h)) do
   local s=(t.n-lo)/math.max(1e-12,hi-lo)
   if s>.001 and s<.999 then
    if a=='x' then
     local sx=b.x+b.w*s
     r.ImGui_DrawList_AddLine(dl,sx,b.y,sx,b.y+b.h,grid)
     if t.label then
      local tw=#t.label*7
      if sx-tw*.5>b.x+M.EDGE_W+4 and sx+tw*.5<b.x+b.w-M.EDGE_W-4 then r.ImGui_DrawList_AddText(dl,sx-tw*.5,b.y+b.h+3+(frame_h-16)*.5,p.heard_text,t.label) end
     end
    else
     local sy=b.y+b.h-b.h*s
     r.ImGui_DrawList_AddLine(dl,b.x,sy,b.x+b.w,sy,grid)
     if t.label and sy-7>b.y+frame_h+2 and sy+9<b.y+b.h-frame_h-2 then r.ImGui_DrawList_AddText(dl,x+6,sy-7,p.heard_text,t.label) end
    end
   end
  end
 end
 local xf=F.by_id[c.x];local yf=F.by_id[c.y]
 r.ImGui_DrawList_PushClipRect(dl,b.x,b.y,b.x+b.w,b.y+b.h,true)
 local mx,my=r.ImGui_GetMousePos(ctx);local inside=hovered and mx>=b.x and mx<=b.x+b.w and my>=b.y and my<=b.y+b.h
 local hit,bucket,count
 local visible={}
 rt.magnified=rt.magnified or {}
 rt.offsets=rt.offsets or {}
 if map then
  local budget=M.max_points(c)
  local cache=rt.visible_cache
  if not cache or cache.zoom~=c.zoom or cache.cx~=c.cx or cache.cy~=c.cy or cache.budget~=budget or cache.seed~=c.sample_seed
    or cache.zs_x~=c.zs_x or cache.zs_y~=c.zs_y then
   local points,total=M.visible(map,c,budget)
   cache={points=points,total=total,zoom=c.zoom,cx=c.cx,cy=c.cy,zs_x=c.zs_x,zs_y=c.zs_y,budget=budget,seed=c.sample_seed};rt.visible_cache=cache
  end
  local total=cache.total;visible=cache.points
  rt.drawn=#visible;rt.visible=total
  local animated=0
  local magnified={}
  local offsets={}
  for _,i in ipairs(visible) do
   local sx,sy=screen(c,map.xs[i],map.ys[i],b)
   local distance=(sx-mx)^2+(sy-my)^2
   local near=inside and distance<M.MAGNIFY_RADIUS^2 and animated<128
   local strength=near and (1-math.sqrt(distance)/M.MAGNIFY_RADIUS) or 0
   local target=1+M.MAGNIFY_GAIN*strength^3 -- keep the radius, concentrate enlargement near the cursor
   if near then animated=animated+1 end
   local tx,ty=0,0
   if near and (c.x=='random' or c.y=='random') then
    local vx,vy=sx-mx,sy-my;local length=math.sqrt(distance)
    if length<.01 then local angle=F.hash(tostring(map.ids[i]),7)*math.pi*2;vx=math.cos(angle);vy=math.sin(angle);length=1 end
    if c.x=='random' then tx=vx/length*13*strength^2 end
    if c.y=='random' then ty=vy/length*13*strength^2 end
   end
   local off=rt.offsets[i];local ease=1-math.exp(-dt*14)
   local ox,oy=off and off.x or 0,off and off.y or 0
   local dx,dy=ox+(tx-ox)*ease,oy+(ty-oy)*ease
   if math.abs(dx)+math.abs(dy)>.05 then offsets[i]={x=dx,y=dy} end
   sx=sx+dx;sy=sy+dy
   local size=rt.magnified[i] or 1
   size=size+(target-size)*(1-math.exp(-dt*14))
   if math.abs(size-1)>=.01 then magnified[i]=size end
   r.ImGui_DrawList_AddCircleFilled(dl,sx,sy,base_radius*size,point_color(c,map,i,p,state),8)
  end
  rt.magnified=magnified
  rt.offsets=offsets
  if inside and interactive then hit,bucket,count=M.near(map,c,b,mx,my,rt.offsets) end
  if inside and rt.hover and map.positions[rt.hover] and hit then
   local old=map.positions[rt.hover]
   local ox,oy=screen(c,map.xs[old],map.ys[old],b)
   local nx,ny=screen(c,map.xs[hit],map.ys[hit],b)
   local oo,no=rt.offsets[old],rt.offsets[hit]
   if oo then ox=ox+oo.x;oy=oy+oo.y end;if no then nx=nx+no.x;ny=ny+no.y end
   if (ox-mx)^2+(oy-my)^2<=math.min((hit_radius(c)+2)^2,(nx-mx)^2+(ny-my)^2+9) then hit=old end
  end
  -- Selected points remain visible independently of LOD. A bounded prefix is
  -- highlighted; all selected IDs remain in the existing selection model.
  local selected=state.multi_selected or {};local drawn=0
  local lookup=map.positions
  if lookup then
   local function ring(id)
    local i=lookup[id];if not i then return end
    local sx,sy=screen(c,map.xs[i],map.ys[i],b)
    local off=rt.offsets[i];if off then sx=sx+off.x;sy=sy+off.y end
    r.ImGui_DrawList_AddCircle(dl,sx,sy,base_radius+3,p.accent,12,1.5)
   end
   if model.selected_item_id then ring(model.selected_item_id) end
   for id in pairs(selected) do ring(id);drawn=drawn+1;if drawn>=256 then break end end
  end
  if hit then
   local sx,sy=screen(c,map.xs[hit],map.ys[hit],b)
   local off=rt.offsets[hit];if off then sx=sx+off.x;sy=sy+off.y end
   local pulse=1+math.sin(clock()*6)*.12
   r.ImGui_DrawList_AddCircleFilled(dl,sx,sy,base_radius*2.65*pulse,p.accent,14)
   r.ImGui_DrawList_AddCircle(dl,sx,sy,math.max(9,base_radius*3),p.text,16,1)
  end
 end
 local id=hit and map.ids[hit]
 if rt.hover~=id then rt.hover=id;rt.hover_time=clock();rt.last_audition=nil end
 if inside then rt.left_at=nil
 elseif not rt.press then
  rt.left_at=rt.left_at or clock()
  if clock()-rt.left_at>.15 and state._sound_map_audition then M.stop(state) end
 end
 local ctrl,shift,alt=mods(ctx)
 if inside then
  local wheel=r.ImGui_GetMouseWheel(ctx)
  if wheel~=0 then
   local wx,wy=world(c,mx,my,b)
   rt.zoom_target=F.clamp((rt.zoom_target or c.zoom)*1.22^wheel,1,128)
   rt.zoom_anchor={x=wx,y=wy,px=(mx-b.x-b.w*.5)/b.w,py=(my-b.y-b.h*.5)/b.h}
   rt.save_after=clock()+.5
  end
  if r.ImGui_IsMouseClicked(ctx,2) then M.stop(state);rt.zoom_target=nil;rt.pan={x=mx,y=my,cx=c.cx,cy=c.cy,dragged=false} end
  if r.ImGui_IsMouseClicked(ctx,1) then
   M.stop(state);rt.context_id=id;rt.context_bucket=bucket;rt.overlap_page=0
   if id then r.ImGui_OpenPopup(ctx,'##galaxy_point_menu') end
  end
 end
 if hovered and interactive and r.ImGui_IsMouseClicked(ctx,0) then
  rt.press={x=mx,y=my,last_x=mx,last_y=my,id=id,ctrl=ctrl,alt=alt,shift=shift,generation=svc.generation}
  state.results_typeahead_scope=true
 end
 if rt.pan then
  local pan=rt.pan
  pan.dragged=pan.dragged or (mx-pan.x)^2+(my-pan.y)^2>25
  if r.ImGui_IsMouseDown(ctx,2) then
   if pan.dragged then c.cx=pan.cx-(mx-pan.x)/(b.w*c.zoom);c.cy=pan.cy+(my-pan.y)/(b.h*c.zoom) end
  else
   if r.ImGui_IsMouseReleased(ctx,2) and not pan.dragged then M.reset_view(c,rt) end
   rt.pan=nil;rt.save_after=clock()+.5
  end
 end
 local press=rt.press
 if press then
  press.last_x=mx;press.last_y=my
  if press.generation~=svc.generation or popup then rt.press=nil
  else
   local moved=(mx-press.x)^2+(my-press.y)^2>25
   press.drag=press.drag or moved
   if press.drag and press.alt and press.id and not press.armed then
    local item=model:get_item(press.id)
    if item then
     if not (state.multi_selected and state.multi_selected[item.id]) and model.selected_item_id~=item.id then center.select_row(model,state,item,ctx) end
     local files=center.selection_entries(state,model,item)
     if #files==1 and state.audio_preview and state.audio_preview.path==files[1].path then
      files[1]=require('ui.actions.daw_transfer').visual_entry(files[1].path,state.audio_preview.duration,state.audio_preview,state.visualizer_selection_start,state.visualizer_selection_end)
     end
     require('ui.actions.arrange_dragdrop').arm(state,files,r);press.armed=true
    end
   end
   if press.drag and not press.alt then
    r.ImGui_DrawList_AddRectFilled(dl,math.min(press.x,mx),math.min(press.y,my),math.max(press.x,mx),math.max(press.y,my),(p.accent&0xffffff00)|30)
    r.ImGui_DrawList_AddRect(dl,math.min(press.x,mx),math.min(press.y,my),math.max(press.x,mx),math.max(press.y,my),p.accent)
   end
   if r.ImGui_IsMouseReleased(ctx,0) then
    if press.drag then
     -- Drag (Ctrl: add to the selection) = box-select files. Alt-drag = to REAPER.
     if not press.alt and map then begin_selection(rt,map,c,press,b,model,state) end
    elseif press.id and press.id==id then
     M.stop(state);local item=model:get_item(id)
     local was_single=model.selected_item_id==id and (state.multi_count or 0)<=1
     local count=center.select_row(model,state,item,ctx)
     if was_single and count==1 and not ctrl and not shift and not alt then state.restart_preview_item_id=id end
     state.results_keyboard_index=model:result_index_of(id);state.results_keyboard_selected=id
    elseif not press.id and not id and hovered then
     M.stop(state);rt.selection=nil
     if state.audio_preview then state.audio_preview:stop() end
     center.clear_selection(state,model)
    end
    rt.press=nil
   end
  end
 end
 if not rt.press then -- no hover audition while a click or box-select is held
  if inside and not rt.pan and not r.ImGui_IsMouseReleased(ctx,2) then audition(state,model,rt,id,c) end
 end
 r.ImGui_DrawList_PopClipRect(dl)
 if id and clock()-(rt.hover_time or 0)>.25 then
  local item=model:get_item(id)
  if item and r.ImGui_BeginTooltip(ctx) then
   r.ImGui_TextColored(ctx,p.accent,item.filename or item.path)
   local record=svc:record(item)
   if xf then r.ImGui_Text(ctx,xf.label..': '..F.format(record,c.x)) end
   if yf then r.ImGui_Text(ctx,yf.label..': '..F.format(record,c.y)) end
   if (count or 0)>1 then r.ImGui_TextDisabled(ctx,tostring(count)..' files in this cell; right-click > Nearby files') end
   r.ImGui_EndTooltip(ctx)
  end
 end
 if r.ImGui_BeginPopup(ctx,'##galaxy_point_menu') then
  local item=model:get_item(rt.context_id)
  if item then
   if r.ImGui_Selectable(ctx,':: Select / inspect') then center.select_row(model,state,item,ctx) end
   if r.ImGui_Selectable(ctx,':: Send selection to REAPER') then
    if not (state.multi_selected and state.multi_selected[item.id]) then center.result_selection(state,model,item,false,false) end
    require('ui.actions.daw_transfer').send_selection(state,model,state.audio_preview)
   end
   if r.ImGui_BeginMenu(ctx,':: Nearby files') then
    local list=rt.context_bucket or {};local page=rt.overlap_page or 0
    if r.ImGui_Button(ctx,'Previous') then page=math.max(0,page-1) end;r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Next') then page=math.min(math.max(0,math.ceil(#list/32)-1),page+1) end
    rt.overlap_page=page;r.ImGui_TextDisabled(ctx,string.format('%d files / page %d',#list,page+1))
    for i=page*32+1,math.min(#list,(page+1)*32) do
     local target=map and model:get_item(map.ids[list[i]])
     if target and r.ImGui_Selectable(ctx,':: '..(target.filename or target.path)..'##near'..i) then M.stop(state);center.select_row(model,state,target,ctx) end
    end
    r.ImGui_EndMenu(ctx)
   end
   center.item_menu(ctx,model,state,item)
  end
  r.ImGui_EndPopup(ctx)
 end
 if not map and not svc.job then
  r.ImGui_DrawList_AddText(dl,b.x+12,b.y+12,p.text,'No mapped results. Analyze files, or choose Random axes.')
 elseif map and not svc.job and map.n==0 then r.ImGui_DrawList_AddText(dl,b.x+12,b.y+12,p.text,'No evaluated coordinates. Analyze files or use Random axes.') end
 draw_axes(ctx,model,state,svc,c,rt,b,x,y,width,height,frame_h,p,dl)
 -- Restore the layout extent of the whole Galaxy area (one item, no input).
 if api('ImGui_SetCursorScreenPos') and api('ImGui_Dummy') then
  r.ImGui_SetCursorScreenPos(ctx,x,y);r.ImGui_Dummy(ctx,math.max(1,width),math.max(1,height))
 end
 if rt.save_after and clock()>rt.save_after then save(state,model);rt.save_after=nil end
 if not r.ImGui_IsWindowFocused(ctx) and not hovered and not r.ImGui_IsMouseDown(ctx,0) then M.stop(state) end
end
M.screen=screen;M.world=world
M.range=range
return M
