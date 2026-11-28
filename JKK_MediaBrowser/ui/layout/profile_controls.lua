-- @noindex
local Icons=require('ui.media.icons') -- arrow icons beside the preset combo (text fallback)
-- Compact named-layout control, shared by Results and Inspector.
local Layouts = require('settings.layout_profiles')
local Palette=require('ui.theme.theme_palette')
local WindowChrome=require('ui.window.chrome')
local M = {}
local function notify(state, error_text) if error_text then state.notice = error_text end end
local function changed(state, kind)
  state[kind .. '_profile_changed'] = true
  state.save_layout_profiles()
end
local function cycle(config, kind, step)
  local group = config[kind]
  if not group or #group.slots == 0 then return end
  local index = 1
  for i, slot in ipairs(group.slots) do if slot.id == group.active then index = i break end end
  index = ((index - 1 + step) % #group.slots) + 1
  Layouts.select(config, kind, group.slots[index].id)
end
local function begin_rename(state, kind)
  state.rename_profile_kind = kind
  state._rename_focus_pending=nil
  state.rename_profile_value = (Layouts.active(state.layout_profiles, kind) or {}).name or ''
end
function M.width(kind)
  return (kind=='inspector' and 110 or 132)+3*27+3*3+4
end
function M.draw(ctx, state, kind, capture_clone)
  local r, config = reaper, state.layout_profiles
  local height=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
  local anchor_y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
  local function aligned_same_line(spacing)
    r.ImGui_SameLine(ctx,0,spacing or 3)
    if anchor_y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,anchor_y) end
  end
  local function square(label) return r.ImGui_Button(ctx,label,27,height) end
  if not config or not config[kind] then return end
  local active = Layouts.active(config, kind)
  if Icons.button(ctx,state,'profile_prev_'..kind,'nav_left','◀',27,height,{size=12}) then cycle(config, kind, -1); changed(state,kind) end
  aligned_same_line(3)
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx, kind == 'inspector' and 110 or 132) end
  local combo_width=kind == 'inspector' and 110 or 132
  local before_x,before_y=r.ImGui_GetCursorScreenPos(ctx)
  local combo_text_pushed=Palette.push_combo_text(ctx,state)
  local combo_open=r.ImGui_BeginCombo(ctx, '##jkk_profile_'..kind,'')
  if combo_open then
    for _, slot in ipairs(config[kind].slots or {}) do
      if r.ImGui_Selectable(ctx, slot.name .. '##profile_select_'..kind..slot.id, active and active.id == slot.id) then
        Layouts.select(config, kind, slot.id); changed(state, kind)
      end
      -- A preset can also be renamed/deleted by right-clicking its entry.
      if type(r.ImGui_BeginPopupContextItem) == 'function' and r.ImGui_BeginPopupContextItem(ctx, '##preset_context_'..kind..slot.id) then
        if r.ImGui_Selectable(ctx, ':: Rename') then
          Layouts.select(config,kind,slot.id); begin_rename(state,kind); changed(state,kind)
        end
        if r.ImGui_Selectable(ctx, ':: Delete') then
          Layouts.select(config,kind,slot.id)
          local ok, err = Layouts.delete(config,kind)
          if ok then changed(state,kind) else notify(state,err) end
        end
        r.ImGui_EndPopup(ctx)
      end
    end
    r.ImGui_Separator(ctx)
    if r.ImGui_Selectable(ctx, '+ Add View Style##profile_add_'..kind) then
      local slot, err = Layouts.add_clone(config, kind)
      if slot then
        if kind == 'results' then
          slot.table_id = 'media_results_stable_v285_' .. tostring(slot.id)
          slot.stable_v285 = true
          slot.header_resize_migrated_v1 = true
          if capture_clone then capture_clone(slot) end
        end
        changed(state, kind)
      else notify(state,err) end
    end
    r.ImGui_EndCombo(ctx)
  end
  Palette.pop_combo_text(ctx,combo_text_pushed)
  -- Native BeginCombo does not expose text alignment. Paint a centered preview
  -- over its non-interactive face; keep the built-in arrow and click surface.
  if r.ImGui_GetWindowDrawList and r.ImGui_DrawList_AddText and r.ImGui_CalcTextSize then
    local name=tostring(active and active.name or 'Default')
    local max_text=combo_width-24
    while #name>2 and r.ImGui_CalcTextSize(ctx,name)>max_text do name=name:sub(1,-2) end
    local tw=r.ImGui_CalcTextSize(ctx,name)
    local line_h=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
    local text_y=before_y+math.max(0,(height-line_h)/2)
    local x=before_x+math.max(3,(combo_width-19-tw)/2)
    r.ImGui_DrawList_AddText(r.ImGui_GetWindowDrawList(ctx),x,text_y,Palette.get(state).text,name)
  end
  aligned_same_line(3)
  if Icons.button(ctx,state,'profile_next_'..kind,'nav_right','▶',27,height,{size=12}) then cycle(config,kind,1); changed(state,kind) end
  aligned_same_line(3)
  if square('...##profile_actions_'..kind) then
    if r.ImGui_OpenPopup then r.ImGui_OpenPopup(ctx, 'profile_actions_'..kind) end
  end
  if r.ImGui_BeginPopup and r.ImGui_BeginPopup(ctx, 'profile_actions_'..kind) then
    if r.ImGui_Selectable(ctx, ':: Rename...') then begin_rename(state,kind) end
    if r.ImGui_Selectable(ctx, ':: Delete') then
      local ok, err = Layouts.delete(config,kind)
      if ok then changed(state,kind) else notify(state,err) end
    end
    r.ImGui_EndPopup(ctx)
  end
end
-- Draw the rename modal from the browser root, beyond the combo’s ID scope.
function M.draw_rename_window(ctx, state)
  local kind=state.rename_profile_kind
  if not kind then return end
  local r=reaper
  if r.ImGui_SetNextWindowSize then
    r.ImGui_SetNextWindowSize(ctx,375,96,
      r.ImGui_Cond_Appearing and r.ImGui_Cond_Appearing() or 0)
  end
  local visible=WindowChrome.begin_modal(ctx,
    'Rename '..(kind=='results' and 'Result' or 'Inspector')..' Preset##jkk_rename_window')
  if visible then
    if WindowChrome.header(ctx,'Rename '..(kind=='results' and 'Result' or 'Inspector')..' Preset','profile_rename',state) then
      state.rename_profile_kind=nil
    end
    if state._rename_focus_pending~=kind and type(r.ImGui_SetKeyboardFocusHere)=='function' then
      r.ImGui_SetKeyboardFocusHere(ctx)
      state._rename_focus_pending=kind
    end
    r.ImGui_Text(ctx,'Preset name')
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,258) end
    local input_flags=type(r.ImGui_InputTextFlags_EnterReturnsTrue)=='function'
      and r.ImGui_InputTextFlags_EnterReturnsTrue() or 0
    local entered,value=r.ImGui_InputText(ctx,'##jkk_rename_value',state.rename_profile_value or '',input_flags)
    if value~=nil then state.rename_profile_value=value end
    r.ImGui_SameLine(ctx,0,7)
    local clicked=r.ImGui_Button(ctx,'Rename##jkk_do_rename',85,0)
    local escape=type(r.ImGui_IsKeyPressed)=='function' and type(r.ImGui_Key_Escape)=='function'
      and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
    if escape then state.rename_profile_kind=nil;state._rename_focus_pending=nil
    elseif clicked or entered then
      local result,err=Layouts.rename(state.layout_profiles,kind,state.rename_profile_value)
      if result then changed(state,kind);state.rename_profile_kind=nil;state._rename_focus_pending=nil
      else notify(state,err) end
    end
    WindowChrome.end_modal(ctx,not state.rename_profile_kind)
  end
end

M.cycle = cycle
return M
