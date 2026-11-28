-- @noindex
local F=require('sound_character.features')
local Service=require('sound_character.service')
local Icons=require('ui.media.icons') -- assets/icons with drawn fallbacks
local Palette=require('ui.theme.theme_palette')
local M={}
local function save(state,model)
 require('ui.search.tabs').capture(state,model)
 require('ui.search.navigation').observe(state,model)
 if state.save_layout_profiles then state.save_layout_profiles() end
end
local function combo(ctx,label,value,entries,width)
 local r=reaper;local changed=false;local shown=value
 for _,e in ipairs(entries) do if e[1]==value then shown=e[2] end end
 r.ImGui_SetNextItemWidth(ctx,width or 145)
 if r.ImGui_BeginCombo(ctx,label,tostring(shown)) then
  for _,e in ipairs(entries) do if r.ImGui_Selectable(ctx,e[2],value==e[1]) then value=e[1];changed=true end end
  r.ImGui_EndCombo(ctx)
 end
 return changed,value
end
local function axes() local a={{'random','Random'}};for _,f in ipairs(F.list) do a[#a+1]={f.id,f.label} end;return a end
M.combo=combo
function M.draw(ctx,model,state)
 local r=reaper;local svc=Service.ensure(model,state);local c=svc.config
 local changed=false
 local side=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24
 r.ImGui_AlignTextToFramePadding(ctx)
 for _,view in ipairs({{'list','table','Table View'},{'map','galaxy','Galaxy View'}}) do
  if view[1]=='map' then r.ImGui_SameLine(ctx,0,3) end
  if Icons.symbol_button(ctx,state,'character_view_'..view[1],view[2],side,side,view[3],c.view==view[1])
      and c.view~=view[1] then
   c.view=view[1];changed=true
   require('ui.panels.center.sound_map').stop(state)
  end
 end
 if svc.map and not svc.job then
  r.ImGui_SameLine(ctx);r.ImGui_AlignTextToFramePadding(ctx)
  r.ImGui_TextDisabled(ctx,string.format('%d analyzed / %d candidates',svc.map.analyzed,svc.base and svc.base.n or 0))
 end
 if svc.analysis_finished then
  r.ImGui_SameLine(ctx)
  if r.ImGui_Button(ctx,'Apply new analysis') then svc.analysis_finished=nil;changed=true end
 end
 if c.view=='map' then
  -- Galaxy view controls, right-aligned on this row. The axis selectors,
  -- Flip and min/max handles live at the axis ends inside the Galaxy.
  local function style(var,dx,dy)
   if type(r.ImGui_GetStyleVar)=='function' and type(var)=='function' then
    local ok,a,b=pcall(r.ImGui_GetStyleVar,ctx,var());if ok and tonumber(a) then return a,tonumber(b) or dy end
   end
   return dx,dy
  end
  local function tw(text)
   local w=type(r.ImGui_CalcTextSize)=='function' and r.ImGui_CalcTextSize(ctx,text) or nil
   return tonumber(w) or #text*7
  end
  local pad=style(r.ImGui_StyleVar_FramePadding,4,3)
  local gap=style(r.ImGui_StyleVar_ItemSpacing,8,4)
  local inner=style(r.ImGui_StyleVar_ItemInnerSpacing,4,4)
  local fh=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 22
  -- Hover play | Shuffle shown points (rotating arrows) | Galaxy settings (gear).
  -- Reset view is the middle-click on the Galaxy.
  local icon_w=fh
  local right_margin=8 -- keep the icons off the panel's right edge
  local group=(fh+inner+tw('Hover play'))+icon_w*2+gap*2+right_margin
  r.ImGui_SameLine(ctx)
  local avail=r.ImGui_GetContentRegionAvail(ctx)
  avail=tonumber(avail) or 0
  if avail>=group then
   if type(r.ImGui_SetCursorPosX)=='function' and type(r.ImGui_GetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+avail-group)
   end
  else r.ImGui_NewLine(ctx) end
  local a,v=r.ImGui_Checkbox(ctx,'Hover play',c.hover_play==true);if a then c.hover_play=v;if not v then require('ui.panels.center.sound_map').stop(state) end;save(state,model) end
  r.ImGui_SameLine(ctx)
  local function tip(hovered,text)
   if hovered and type(r.ImGui_SetTooltip)=='function' then r.ImGui_SetTooltip(ctx,text) end
  end
  local clicked,hovered=Icons.icon_button(ctx,state,'##galaxy_shuffle_points','refresh',icon_w,fh,{
   fallback=function(dl,x,y,w,h,color) -- rotating arrow: 3/4 circle + arrow head
    local cx,cy=x+w*.5,y+h*.5;local rad=math.min(w,h)*.28;local pts=10
    for k=0,pts-1 do
     local a1,a2=-math.pi*.5+k*1.5*math.pi/pts,-math.pi*.5+(k+1)*1.5*math.pi/pts
     r.ImGui_DrawList_AddLine(dl,cx+math.cos(a1)*rad,cy+math.sin(a1)*rad,cx+math.cos(a2)*rad,cy+math.sin(a2)*rad,color,1.6)
    end
    local ex,ey=cx-rad,cy
    r.ImGui_DrawList_AddLine(dl,ex,ey,ex-3,ey-4,color,1.6);r.ImGui_DrawList_AddLine(dl,ex,ey,ex+3,ey-4,color,1.6)
   end})
  if clicked then
   c.sample_seed=(tonumber(c.sample_seed) or 1)+1
   local rt=state._sound_map_runtime;if rt then rt.visible_cache=nil end
   save(state,model)
  end
  tip(hovered,'Shuffle shown points')
  r.ImGui_SameLine(ctx)
  local settings_open=type(r.ImGui_IsPopupOpen)=='function' and r.ImGui_IsPopupOpen(ctx,'##galaxy_settings') or false
  clicked,hovered=Icons.icon_button(ctx,state,'##galaxy_settings_button','settings',icon_w,fh,{active=settings_open,
   fallback=function(dl,x,y,w,h,color) -- gear
    local cx,cy=x+w*.5,y+h*.5;local rad=math.min(w,h)*.2
    if type(r.ImGui_DrawList_AddCircle)=='function' then r.ImGui_DrawList_AddCircle(dl,cx,cy,rad,color,0,1.5) end
    for k=0,5 do local t=k*math.pi/3
     r.ImGui_DrawList_AddLine(dl,cx+math.cos(t)*rad*1.3,cy+math.sin(t)*rad*1.3,cx+math.cos(t)*rad*1.9,cy+math.sin(t)*rad*1.9,color,2)
    end
   end})
  if clicked then r.ImGui_OpenPopup(ctx,'##galaxy_settings') end
  tip(hovered,'Galaxy settings')
 end
 if c.view=='map' then
  local a,v
  if r.ImGui_BeginPopup(ctx,'##galaxy_settings') then
   local SoundMap=require('ui.panels.center.sound_map')
   local function refresh_points()
    local rt=state._sound_map_runtime;if rt then rt.visible_cache=nil end
    save(state,model)
   end
   -- Max points drawn at once. More files in view: a random sample.
   local limits={};for _,n in ipairs(SoundMap.POINT_LIMITS) do limits[#limits+1]={tostring(n),string.format('%d,%03d',n//1000,n%1000)} end
   a,v=combo(ctx,'Max points',tostring(SoundMap.max_points(c)),limits,110)
   if a then c.max_points=tonumber(v);c.quality=nil;refresh_points() end
   -- Color: ◀ combo ▶ (the arrows step through the list).
   local entries=SoundMap.color_entries();local mode=SoundMap.color_mode(c);local at=1
   for i,e in ipairs(entries) do if e[1]==mode then at=i end end
   local fh=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 22
   local step
   if Icons.button(ctx,state,'galaxy_color_prev','nav_left','◀',27,fh,{size=12}) then step=-1 end
   r.ImGui_SameLine(ctx,0,4)
   a,v=combo(ctx,'##galaxy_color',mode,entries,240)
   if a then c.color=v;save(state,model) end
   r.ImGui_SameLine(ctx,0,4)
   if Icons.button(ctx,state,'galaxy_color_next','nav_right','▶',27,fh,{size=12}) then step=1 end
   if step then c.color=entries[((at-1+step)%#entries)+1][1];save(state,model) end
   r.ImGui_EndPopup(ctx)
  end
 end
 if svc.error then r.ImGui_TextWrapped(ctx,'Sound Character: '..tostring(svc.error)) end
 -- Analysis progress / Pause / Resume / Cancel: top job strip (TopBar.draw_analysis_strip).
 if changed then svc:request();save(state,model) end
 if not svc.observed_ref then svc:request() end
 return svc
end
local source_types={
 {'oneshot','One-shot'},{'loop','Loop'},{'sustained','Sustained / ambience'},
 {'unknown','Unclassified'},{'analyzed','Analyzed only'},{'unanalyzed','Not analyzed yet'},
}
local function apply_filters(svc,state,model)
 svc:request()
 save(state,model)
end

function M.filter_builder(ctx,model,state,width,height)
 local r=reaper
 local svc=Service.ensure(model,state)
 local c=svc.config
 if r.ImGui_Button(ctx,'+ Filter##character_filters',width,height) then
  r.ImGui_OpenPopup(ctx,'##character_filter_options')
 end
 if not r.ImGui_BeginPopup(ctx,'##character_filter_options') then return end
 r.ImGui_TextDisabled(ctx,'Source type')
 for _,source in ipairs(source_types) do
  if r.ImGui_Selectable(ctx,':: '..source[2],c.kind==source[1]) and c.kind~=source[1] then
   c.kind_op=state.default_filter_op or 'and';c.kind_locked=state.lock_new_filters==true
   c.kind=source[1]
   apply_filters(svc,state,model)
  end
 end
 r.ImGui_Separator(ctx)
 r.ImGui_TextDisabled(ctx,'Sound Character')
 for _,f in ipairs(F.list) do
  local existing=c.ranges[f.id]
  if r.ImGui_Selectable(ctx,':: '..f.label..' range',existing and existing.enabled==true or false) and not (existing and existing.enabled) then
   c.ranges[f.id]={enabled=true,min=f.min,max=f.max,open_min=true,open_max=true,
    op=state.default_filter_op or 'and',locked=state.lock_new_filters==true}
   apply_filters(svc,state,model)
  end
 end
 r.ImGui_Separator(ctx)
 if r.ImGui_Selectable(ctx,':: Include unavailable measurements',c.include_unknown==true) then
  c.include_unknown=not c.include_unknown
  apply_filters(svc,state,model)
 end
 if r.ImGui_Selectable(ctx,':: Show measurement columns',c.show_columns==true) then
  c.show_columns=not c.show_columns
  save(state,model)
 end
 r.ImGui_EndPopup(ctx)
end

function M.filter_blocks(state)
 local blocks={}
 local c=state.sound_character
 if not c then return blocks end
 for _,source in ipairs(source_types) do
  if c.kind==source[1] then blocks[#blocks+1]={id='source',text='Sound Character: '..source[2]};break end
 end
 for _,f in ipairs(F.list) do
  local range=c.ranges and c.ranges[f.id]
  if range and range.enabled then blocks[#blocks+1]={id=f.id,text=f.label,feature=f} end
 end
 return blocks
end

function M.draw_filter_block(ctx,model,state,block,height,width,dots,indicator_width)
 local r=reaper
 local svc=Service.ensure(model,state)
 local c=svc.config
 r.ImGui_PushID(ctx,'character_filter_'..block.id)
 r.ImGui_BeginGroup(ctx)
 local x,y=r.ImGui_GetCursorScreenPos(ctx)
 local palette=Palette.get(state)
 local text_w=r.ImGui_CalcTextSize(ctx,block.text)
 local op_w,lock_w=37,24
 local range=block.feature and c.ranges[block.id]
 local op=(range and range.op or (not range and c.kind_op)) or 'and'
 local locked=(range and range.locked or (not range and c.kind_locked))==true
 local text_y=y+(height-r.ImGui_GetTextLineHeight(ctx))*.5
 r.ImGui_SetCursorScreenPos(ctx,x,y)
 local op_x=x+width-op_w-lock_w-6-(indicator_width or 0)
 local body_w=range and text_w+14 or op_x-x
 local remove=r.ImGui_InvisibleButton(ctx,'##remove_body',body_w,height)
 local lock_x=op_x+op_w+3
 local slider_w=range and math.max(16,math.floor((op_x-x-body_w-9)/2)) or 0
 local slider_end=x+body_w+2*slider_w+3
 local hover=r.ImGui_IsItemHovered(ctx)
 local function remove_gap(id,gap_x,gap_w)
  if gap_w<=0 then return end
  r.ImGui_SetCursorScreenPos(ctx,gap_x,y)
  local clicked=r.ImGui_InvisibleButton(ctx,id,gap_w,height)
  hover=r.ImGui_IsItemHovered(ctx) or hover
  remove=clicked or remove
 end
 if range then
  remove_gap('##slider_gap',x+body_w+slider_w,3)
  remove_gap('##range_tail',slider_end,op_x-slider_end)
 end
 remove_gap('##operator_gap',op_x+op_w,3)
 remove_gap('##lock_tail',lock_x+lock_w,x+width-lock_x-lock_w)
 local colors={source=0x9777D6FF,centroid=0x38B5B1FF,level=0x559CE3FF,peak=0xE88758FF}
 local tint=colors[block.id] or palette.accent
 local bg=Palette.mix(palette.surface,tint,palette.light and .30 or .29)
 if hover then bg=Palette.mix(bg,palette.accent,.24) end
 local dl=r.ImGui_GetWindowDrawList(ctx)
 r.ImGui_DrawList_AddRectFilled(dl,x,y,x+width,y+height,bg,height*.5)
 r.ImGui_DrawList_AddText(dl,x+8,text_y,palette.text,block.text)
 if dots then r.ImGui_DrawList_AddText(dl,lock_x+lock_w+3,text_y,palette.text,dots) end
 if range then
  local f=block.feature
  local flags=f.log and r.ImGui_SliderFlags_Logarithmic and r.ImGui_SliderFlags_Logarithmic() or 0
  local format=f.log and '%.0f Hz' or '%.1f dBFS'
  local slider_y=y+(height-r.ImGui_GetFrameHeight(ctx))*.5
  r.ImGui_SetCursorScreenPos(ctx,x+body_w,slider_y)
  r.ImGui_SetNextItemWidth(ctx,slider_w)
  local low,lo=r.ImGui_SliderDouble(ctx,'##min',F.clamp(range.min,f.min,f.max),f.min,f.max,
   range.open_min and 'Min: any' or 'Min: '..format,flags)
  local committed=r.ImGui_IsItemDeactivatedAfterEdit(ctx)
  r.ImGui_SetCursorScreenPos(ctx,x+body_w+slider_w+3,slider_y)
  r.ImGui_SetNextItemWidth(ctx,slider_w)
  local high,hi=r.ImGui_SliderDouble(ctx,'##max',F.clamp(range.max,f.min,f.max),f.min,f.max,
   range.open_max and 'Max: any' or 'Max: '..format,flags)
  committed=r.ImGui_IsItemDeactivatedAfterEdit(ctx) or committed
  if low then
   range.min=math.min(lo,range.max)
   range.open_min=lo<=f.min or nil
  end
  if high then
   range.max=math.max(hi,range.min)
   range.open_max=hi>=f.max or nil
  end
  if low or high then
   range.empty=nil
   svc:request()
  end
  if committed then save(state,model) end
 end
 r.ImGui_SetCursorScreenPos(ctx,op_x,y)
 local symbols={['and']='AND',['or']='OR',['not']='−'}
 local pushed=0
 for _,style in ipairs({{'ImGui_Col_Button',0x00000000},
     {'ImGui_Col_ButtonHovered',Palette.mix(palette.surface,palette.accent,.25)},
     {'ImGui_Col_ButtonActive',Palette.mix(palette.surface,palette.accent,.4)}}) do
  if r[style[1]] and r.ImGui_PushStyleColor then
   r.ImGui_PushStyleColor(ctx,r[style[1]](),style[2]);pushed=pushed+1
  end
 end
 if r.ImGui_Button(ctx,(symbols[op] or 'AND')..'##operator',op_w,height) then
  local next_op=({['and']='or',['or']='not',['not']='and'})[op] or 'and'
  if range then range.op=next_op else c.kind_op=next_op end
  apply_filters(svc,state,model)
 end
 r.ImGui_SetCursorScreenPos(ctx,lock_x,y)
 if Icons.button(ctx,state,'lock',locked and 'lock_on' or 'lock_off',locked and '🔒' or '🔓',lock_w,height,{size=14}) then
  if range then range.locked=not locked else c.kind_locked=not locked end
  save(state,model)
 end
 if pushed>0 then r.ImGui_PopStyleColor(ctx,pushed) end
 if remove then
  if range then c.ranges[block.id]=nil else c.kind='all';c.kind_op=nil;c.kind_locked=nil end
  apply_filters(svc,state,model)
 end
 r.ImGui_EndGroup(ctx)
 r.ImGui_PopID(ctx)
end

function M.cell(ctx,model,state,item,column)
 local svc=model._sound_character;local record=svc and svc:record(item)
 local n=F.normalized(record,column.key)
 local r=reaper;local x,y=r.ImGui_GetCursorScreenPos(ctx)
 r.ImGui_Text(ctx,F.format(record,column.key))
 if n and r.ImGui_DrawList_AddRectFilled then
  local w=r.ImGui_GetContentRegionAvail(ctx);w=math.max(4,math.min(100,w))
  local dl=r.ImGui_GetWindowDrawList(ctx);local color=require('ui.theme.theme_palette').get(state).accent
  local line=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
  r.ImGui_DrawList_AddRectFilled(dl,x,y+line,x+w,y+line+2,(color&0xffffff00)|45)
  r.ImGui_DrawList_AddRectFilled(dl,x,y+line,x+w*n,y+line+2,color)
 end
end
function M.details(ctx,model,state,item)
 local svc=model._sound_character;if not svc or not item then return end
 local record=svc:record(item)
 reaper.ImGui_TextDisabled(ctx,'Sound Character')
 if record then
  reaper.ImGui_Text(ctx,'Source: '..F.kind(record)..' / '..tostring(record.status))
  for _,f in ipairs(F.list) do reaper.ImGui_Text(ctx,f.label..': '..F.format(record,f.id)) end
  if record.quality or record.error then
   reaper.ImGui_TextDisabled(ctx,'Analysis details')
   if reaper.ImGui_IsItemHovered(ctx) and reaper.ImGui_SetTooltip then
    local details=tostring(record.quality or record.error)
    if record.quality and record.error then details=details..'\n'..tostring(record.error) end
    reaper.ImGui_SetTooltip(ctx,details)
   end
  end
  reaper.ImGui_TextDisabled(ctx,'Override source type')
  for _,source in ipairs({{'auto','Automatic'},{'oneshot','One-shot'},{'loop','Loop'},
      {'sustained','Sustained'},{'unknown','Unclassified'}}) do
   if reaper.ImGui_Selectable(ctx,':: '..source[2]..'##character_source',(record.override_kind or 'auto')==source[1]) then
    state.pending_result_action={kind='character_override',path=item.path,source_kind=source[1]}
   end
  end
 else
  reaper.ImGui_TextDisabled(ctx,'Not analyzed')
 end
end
return M
