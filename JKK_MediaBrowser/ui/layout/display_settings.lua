-- @noindex
-- Per-pane typography overrides. Zero inherits the shared JKK Theme font.
local M={}
local labels={results='Center Panel',folders='Left Panel',inspector='Right Panel'}
local function clamp(n,min,max)
  return math.max(min,math.min(max,math.floor(tonumber(n) or min)))
end
function M.begin_panel(ctx,state,kind)
  local prefs=state.layout_profiles and state.layout_profiles.typography or {}
  local desired=tonumber(prefs[kind]) or 0
  if desired<=0 then return nil end
  local r=reaper
  local original=r.ImGui_GetFontSize and r.ImGui_GetFontSize(ctx) or 14
  local ratio=math.max(.5, math.min(3,desired/math.max(1,original)))
  if state.theme and type(state.theme.PushFont)=='function' then
    local ok=pcall(state.theme.PushFont,ctx,ratio,'base')
    if ok then return 'theme' end
  end
  if type(r.ImGui_SetWindowFontScale)=='function' then
    r.ImGui_SetWindowFontScale(ctx,ratio)
    return 'scale'
  end
end
function M.end_panel(ctx,state,token)
  if token=='theme' then pcall(state.theme.PopFont,ctx)
  elseif token=='scale' and reaper.ImGui_SetWindowFontScale then reaper.ImGui_SetWindowFontScale(ctx,1) end
end
function M.draw(ctx,state,kind)
  local r=reaper
  local prefs=state.layout_profiles.typography
  if type(prefs)~='table' then
    prefs={results=0,inspector=0,folders=0,row_height=27}
    state.layout_profiles.typography=prefs
  end
  local popup_id='jkk_font_settings_'..kind
  local height=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
  if r.ImGui_Button(ctx,'Aa##font_'..kind,27,height) and r.ImGui_OpenPopup then r.ImGui_OpenPopup(ctx,popup_id) end
  if r.ImGui_BeginPopup and r.ImGui_BeginPopup(ctx,popup_id) then
    r.ImGui_Text(ctx,(labels[kind] or kind)..' font size')
    -- Mention JKK Theme only when it is actually the active (shared) theme.
    r.ImGui_TextDisabled(ctx,(state.shared_theme and state.theme==state.shared_theme)
      and '0 = JKK Theme default; otherwise px' or '0 = theme default; otherwise px')
    -- Declare the current value and change state BEFORE any +/- button.
    -- The former minus handler compared nil (a global `current`) with zero,
    -- causing a hard crash when the inspector font was decreased.
    local current=tonumber(prefs[kind]) or 0
    local changed,next_value=false,current
    if r.ImGui_Button(ctx,'-##font_minus_'..kind,24,20) then
      changed=true
      next_value=(current>0 and current or 14)-1
    end
    r.ImGui_SameLine(ctx,0,4)
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,64) end
    if r.ImGui_InputInt then
      local input_changed,input_value=r.ImGui_InputInt(ctx,'##font_value_'..kind,current,0,0,0)
      if input_changed then changed=true;next_value=input_value end
    end
    r.ImGui_SameLine(ctx,0,4)
    if r.ImGui_Button(ctx,'+##font_plus_'..kind,24,20) then
      changed=true
      next_value=(current>0 and current or 14)+1
    end
    
    if changed then
      prefs[kind]=next_value<=0 and 0 or clamp(next_value,9,40)
      state.save_layout_profiles()
    end
    
    r.ImGui_SameLine(ctx,0,8)
    if r.ImGui_Button(ctx,'Use Theme##font_reset_'..kind, 0, 20) then
      prefs[kind]=0;state.save_layout_profiles()
    end
    
    if kind=='results' or kind=='inspector' then
      r.ImGui_Separator(ctx)
      r.ImGui_Text(ctx,kind=='inspector' and 'Metadata row height (px)' or 'Result row height (px)')
      local key=kind=='inspector' and 'inspector_row_height' or 'row_height'
      local row_height_val=tonumber(prefs[key]) or 27
      local change,new_height=false,row_height_val
      if r.ImGui_Button(ctx,'-##row_minus_'..kind,24,20) then
        change=true;new_height=row_height_val-1
      end
      r.ImGui_SameLine(ctx,0,4)
      if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,64) end
      if r.ImGui_InputInt then
        local input_changed,input_value=r.ImGui_InputInt(ctx,'##row_height_'..kind,row_height_val,0,0,0)
        if input_changed then change=true;new_height=input_value end
      end
      r.ImGui_SameLine(ctx,0,4)
      if r.ImGui_Button(ctx,'+##row_plus_'..kind,24,20) then
        change=true;new_height=row_height_val+1
      end
      
      if change then prefs[key]=clamp(new_height,20,90);state.save_layout_profiles() end
    end
    r.ImGui_EndPopup(ctx)
  end
end
return M