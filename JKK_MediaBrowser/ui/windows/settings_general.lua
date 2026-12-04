-- @noindex
local I18n=require('ui.i18n')
local T=I18n.T
-- Settings > General. Rendered within the Settings host's scroll child.
local Suggestions=require('ui.search.suggestions')
local Shortcuts=require('ui.input.shortcuts')
local Grid=require('ui.windows.settings_table')
-- General alone has five physical columns: margin, label, gap, value, margin.
-- Keep the existing row renderers addressed by logical label/value indices.
local Table=Grid
Grid=setmetatable({cell=function(ctx,index) Table.cell(ctx,index==1 and 2 or 4) end}, {__index=Table})
local M={}
local here=(debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
local ViewSettings=dofile(here..'../../../JKK_Shared/Modules/JKK_Settings_Core.lua')
-- EDIT HERE: width (pixels) of the General table's label column.
local GENERAL_LABEL_WIDTH=230
local function center_cell_checkbox(ctx)
  local r=reaper
  if not (r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX and r.ImGui_GetContentRegionAvail) then return end
  local available=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
  local edge=(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx)) or 24
  if available>edge then r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.floor((available-edge)*0.5)) end
end
local function center_value_control(ctx,width)
  local r=reaper
  local available=r.ImGui_GetContentRegionAvail(ctx)
  width=math.max(1,math.min(width,available))
  r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.max(0,(available-width)*.5))
  return width
end
function M.draw(ctx,state,model)
  local r=reaper
  local cfg=state.layout_profiles
  Suggestions.ensure(cfg)
  -- Avoid Settings tab horizontal scroll: budget for table borders,
  -- cell padding and a vertical scrollbar in this child region.
  local heading_pushed=state.theme and type(state.theme.PushText)=='function'
  if heading_pushed then state.theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,'GENERAL SETTING')
  if heading_pushed then state.theme.PopText(ctx) end
  local available_w=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 700
  local inner_w=math.max(300,available_w-48)
  local label_w=math.min(GENERAL_LABEL_WIDTH,math.max(165,math.floor(inner_w*0.35)))
  local side=state._settings_side_margin_px or 150
  local value_w=math.max(100,math.floor(math.max(70,inner_w-label_w-2*side)*2/3))
  local size_button_h=r.ImGui_GetFrameHeight(ctx)
  local size_gap=8
  local size_padding=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_FramePadding())
  local size_text_w=r.ImGui_CalcTextSize(ctx,'180%')
  local size_reset_min_w=r.ImGui_CalcTextSize(ctx,'Reset')+size_padding*2+12
  -- Reserve the table's horizontal cell padding as well as the wider Reset.
  value_w=math.max(value_w,math.ceil(size_button_h*2+size_text_w+size_reset_min_w+size_gap*3+20))
  local budget=math.max(300,available_w-108) -- five cells' native horizontal padding
  label_w=math.min(label_w,math.max(165,budget-value_w-112))
  local margin_w=math.max(24,math.min(side-20,math.floor((budget-label_w-value_w-64)/2)))
  local gap_w=math.max(24,budget-label_w-value_w-2*margin_w)
  local general_widths={margin_w,label_w,gap_w,value_w,margin_w}
  if Grid.begin(ctx,'##settings_general_table',{'##left','Setting','##gap','Value','##right'},general_widths,nil,{hide_headers=true,scroll_x=false}) then
    local function section(title)
      Grid.next(ctx)
      Grid.cell(ctx,1)
      if heading_pushed then state.theme.PushText(ctx,'accent') end
      r.ImGui_Text(ctx,title)
      if heading_pushed then state.theme.PopText(ctx) end
      Grid.cell(ctx,2)
    end
    local function checkbox(label,key,default_on)
      Grid.next(ctx)
      Grid.cell(ctx,1);r.ImGui_Text(ctx,T(label))
      Grid.cell(ctx,2);center_cell_checkbox(ctx)
      local on=cfg[key]==true
      if default_on then on=cfg[key]~=false end
      local changed,value=r.ImGui_Checkbox(ctx,'##general_'..key,on)
      if changed then cfg[key]=value;state.save_layout_profiles() end
    end
    section('SEARCH')
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Search Results limit'))
    Grid.cell(ctx,2)
    local result_limit=cfg.search_result_limit
    if result_limit==nil then result_limit=20000 end
    local limit=Grid.centered_combo(ctx,'##general_result_limit',value_w,{5000,10000,15000,20000,25000,30000,false},
      result_limit,function(entry) return entry==false and T('No limit') or tostring(entry) end)
    if limit~=result_limit then
      cfg.search_result_limit=limit
      model.result_limit=limit or nil
      state.save_layout_profiles()
      if model.index then
        local result,err=require('ui.search.chips').apply(state,model)
        if not result and err then state.notice=err end
      end
    end
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Recent search limit'))
    Grid.cell(ctx,2)
    local clear_w,clear_gap=50,6
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,value_w-clear_w-clear_gap) end
    local ch,n=r.ImGui_InputInt(ctx,'##history_search_limit',cfg.recent_search_limit or 20,0)
    if ch then cfg.recent_search_limit=math.max(1,math.min(100,n));state.save_layout_profiles() end
    r.ImGui_SameLine(ctx,0,clear_gap)
    if r.ImGui_Button(ctx,'Clear##settings_clear_history',clear_w,0) then
      cfg.recent_searches={};state.save_layout_profiles()
    end
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Filename type-to-select'))
    Grid.cell(ctx,2)
    center_cell_checkbox(ctx)
    local eligible,conflicts=Shortcuts.typeahead_eligible(cfg,T)
    if not eligible and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
    local modified,on=r.ImGui_Checkbox(ctx,'##general_filename_typeahead',eligible and cfg.filename_typeahead==true)
    if modified and eligible then cfg.filename_typeahead=on;state.save_layout_profiles() end
    if not eligible and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end
    if not eligible and r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
      r.ImGui_SetTooltip(ctx,T('Assign a modifier to conflicting plain-letter shortcuts before enabling filename selection.\n')..table.concat(conflicts,'\n'))
    end
    section('PREVIEW & SENDING')
    Grid.next(ctx)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Arrow-key seek step'))
    Grid.cell(ctx,2);r.ImGui_SetNextItemWidth(ctx,value_w)
    local step=tonumber(cfg.preview_seek_seconds) or 5
    local step_changed,step_value
    if type(r.ImGui_InputDouble)=='function' then
      step_changed,step_value=r.ImGui_InputDouble(ctx,'##arrow_seek_seconds',step,0,0,'%.1f s')
    elseif type(r.ImGui_InputInt)=='function' then
      step_changed,step_value=r.ImGui_InputInt(ctx,'##arrow_seek_seconds',step,0)
    else
      local text_changed,text=r.ImGui_InputText(ctx,'##arrow_seek_seconds',tostring(step))
      step_changed,step_value=text_changed,tonumber(text) or step
    end
    if step_changed then
      cfg.preview_seek_seconds=math.max(0.5,math.min(120,tonumber(step_value) or 5))
      state.save_layout_profiles()
    end
    checkbox('Auto skip leading silence','auto_skip_leading_silence')
    checkbox('Auto build .reapeaks for Visualizer','auto_build_visualizer_peaks',true)
    checkbox('Close browser after Send to REAPER','close_after_send')
    section('INTERFACE')
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Use shared View Size'))
    Grid.cell(ctx,2);center_cell_checkbox(ctx)
    local follows=ViewSettings.follows('mediabrowser')
    local follow_changed,follow_value=r.ImGui_Checkbox(ctx,'##general_shared_view_size',follows)
    if follow_changed then ViewSettings.set_follows('mediabrowser',follow_value);follows=follow_value end
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('View Size'))
    Grid.cell(ctx,2)
    r.ImGui_BeginDisabled(ctx,follows)
    local size=follows and ViewSettings.scale() or ViewSettings.local_scale('mediabrowser')
    local percent=('%.0f%%'):format(size*100)
    local percent_w=r.ImGui_CalcTextSize(ctx,percent)
    local controls_w=center_value_control(ctx,value_w)
    local size_reset_w=math.max(1,controls_w-size_button_h*2-percent_w-size_gap*3)
    if r.ImGui_Button(ctx,'-##general_view_size_minus',size_button_h,size_button_h) then
      ViewSettings.set_local_scale('mediabrowser',size-.05)
    end
    r.ImGui_SameLine(ctx,0,size_gap)
    r.ImGui_AlignTextToFramePadding(ctx)
    r.ImGui_Text(ctx,percent)
    r.ImGui_SameLine(ctx,0,size_gap)
    if r.ImGui_Button(ctx,'+##general_view_size_plus',size_button_h,size_button_h) then
      ViewSettings.set_local_scale('mediabrowser',size+.05)
    end
    r.ImGui_SameLine(ctx,0,size_gap)
    if r.ImGui_Button(ctx,'Reset##general_view_size_reset',size_reset_w,size_button_h) then
      ViewSettings.set_local_scale('mediabrowser',1)
    end
    r.ImGui_EndDisabled(ctx)
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Language'))
    Grid.cell(ctx,2)
    local language_w=center_value_control(ctx,value_w)
    local current_language=I18n.GetLanguage()
    local languages={en='English',ko='한국어'}
    local selected,hovered=Grid.centered_combo(ctx,'##general_language',language_w,{'en','ko'},current_language,
      function(id) return languages[id] or languages.en end)
    if selected~=current_language then
      I18n.SetLanguage(selected)
      cfg.language=selected;state.save_layout_profiles()
    end
    if hovered and r.ImGui_SetTooltip then
      r.ImGui_SetTooltip(ctx,T('Sets the shared display language for JKK tools.'))
    end
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Show file path bar'))
    Grid.cell(ctx,2);center_cell_checkbox(ctx)
    local path_changed,path_visible=r.ImGui_Checkbox(ctx,'##general_show_path_bar',cfg.show_path_bar~=false)
    if path_changed then cfg.show_path_bar=path_visible;state.save_layout_profiles() end
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,T('Show Current Project folder'))
    Grid.cell(ctx,2)
    center_cell_checkbox(ctx)
    local project_changed,project_on=r.ImGui_Checkbox(ctx,'##show_project_folder',cfg.show_project_folder~=false)
    if project_changed then
      cfg.show_project_folder=project_on
      state.save_layout_profiles()
    end
    checkbox('Show Unreal Game Project folder','show_unreal_project_folder',true)
    checkbox('Fill empty UCS category from filename','ucs_fill_from_filename')
    checkbox('Restore JKK after Alt+Tab','restore_jkk_focus_on_return')
    Grid.finish(ctx)
  end
end
return M
