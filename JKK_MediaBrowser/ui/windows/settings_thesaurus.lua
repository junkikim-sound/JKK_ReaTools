-- @noindex
-- Settings > Thesaurus. Database parsing/rebuild remains in database/thesaurus.lua.
local Thesaurus=require('database.search.thesaurus')
local Grid=require('ui.windows.settings_table')
local M={}
-- EDIT HERE: Thesaurus fixed column widths (Group, Terms, Action).
local THESAURUS_COLUMN_WIDTHS={80,595,100}
function M.draw(ctx,state,model)
  local r=reaper
  local cfg=state.layout_profiles
  local heading_pushed=state.theme and type(state.theme.PushText)=='function'
  if heading_pushed then state.theme.PushText(ctx,'accent') end
  local heading_x=r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx) or nil
  local heading_width=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or nil
  r.ImGui_Text(ctx,'SETTING THEAURUS')
  if heading_pushed then state.theme.PopText(ctx) end
  local groups=Thesaurus.ensure(cfg)
  state.thesaurus_edit_buffers=state.thesaurus_edit_buffers or {}
  -- Keep Enable on the same header row, right-aligned.
  r.ImGui_SameLine(ctx,0,0)
  if heading_x and heading_width and r.ImGui_SetCursorPosX then
    local label_w=r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,'Enable Thesaurus') or 120
    r.ImGui_SetCursorPosX(ctx,heading_x+math.max(0,heading_width-label_w-30))
  end
  local changed,enabled=r.ImGui_Checkbox(ctx,'Enable Thesaurus##thesaurus_enabled',cfg.thesaurus_enabled~=false)
  if changed then
    cfg.thesaurus_enabled=enabled
    Thesaurus.rebuild_blocks(state)
    state.save_layout_profiles()
    require('ui.search.chips').apply(state,model)
  end
  r.ImGui_Spacing(ctx)
  local spacing_y=4
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local _,sy=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
    if sy then spacing_y=sy end
  end
  local btn_h=34
  local _,available_h=r.ImGui_GetContentRegionAvail(ctx)
  local table_h=math.max(100,(tonumber(available_h) or 350)-btn_h-spacing_y)
  local thesaurus_opts={hide_headers=true,side_margin=state._settings_side_margin_px or 150}
  thesaurus_opts.scroll_y=true
  if Grid.begin(ctx,'##settings_thesaurus_table',{'Synonym group','Terms (comma-separated)','Action'},THESAURUS_COLUMN_WIDTHS,table_h,thesaurus_opts) then
    for i=#groups,1,-1 do
      local group=groups[i]
      if state.thesaurus_edit_buffers[i]==nil then
        state.thesaurus_edit_buffers[i]=table.concat(group.terms or {},', ')
      end
      Grid.next(ctx,3)
      Grid.cell(ctx,1);r.ImGui_Text(ctx,'Synonym Set '..i)
      Grid.cell(ctx,2)
      if r.ImGui_SetNextItemWidth then
        r.ImGui_SetNextItemWidth(ctx, math.max(50, tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 100))
      end
    
      local updated,value=r.ImGui_InputText(ctx,'##thesaurus_'..i,state.thesaurus_edit_buffers[i])
      if updated then
        state.thesaurus_edit_buffers[i]=value
        group.terms=Thesaurus.parse(value)
        Thesaurus.rebuild_blocks(state)
        state.save_layout_profiles()
        if cfg.thesaurus_enabled~=false then require('ui.search.chips').apply(state,model) end
      end
      Grid.cell(ctx,3)
      local styled=state.theme and type(state.theme.PushButton)=='function'
        and pcall(state.theme.PushButton,ctx,'important')
      if r.ImGui_Button(ctx,'Remove##syn_'..i,math.max(70,r.ImGui_GetContentRegionAvail(ctx)-2),0) then
        table.remove(groups,i);state.thesaurus_edit_buffers={}
        Thesaurus.rebuild_blocks(state);state.save_layout_profiles()
        if cfg.thesaurus_enabled~=false then require('ui.search.chips').apply(state,model) end
      end
      if styled then pcall(state.theme.PopButton,ctx) end
    end
    Grid.finish(ctx)
  end
  local add_pushed=state.theme and type(state.theme.PushButton)=='function'
  if add_pushed then state.theme.PushButton(ctx,'confirm') end
  local ww=math.max(180,tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 180)
  local add_pressed=r.ImGui_Button(ctx,'Add Synonym Set',ww,btn_h)
  if add_pushed then state.theme.PopButton(ctx) end
  if add_pressed then
    groups[#groups+1]={terms={'new term'}}
    state.thesaurus_edit_buffers={}
    Thesaurus.rebuild_blocks(state)
    state.save_layout_profiles()
    if cfg.thesaurus_enabled~=false then require('ui.search.chips').apply(state,model) end
  end
end
return M
