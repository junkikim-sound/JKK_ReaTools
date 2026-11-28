-- @noindex
local T=require('ui.i18n').T
-- Settings-only shortcut table and focused recording popup.
-- Keyboard dispatch remains in ui/input/shortcuts.lua.
--
-- Each action can have SEVERAL shortcuts, or none:
--   * every assigned chord is shown as a chip; click a chip to remove it
--   * "Add..." records one more chord for the action
--   * removing the last chip leaves the action without a shortcut
-- Storage stays one string per action ("Ctrl+F|F3", "" = none), so older
-- settings files load unchanged.
local Shortcuts=require('ui.input.shortcuts')
local Chords=require('ui.input.shortcut_chords')
local Grid=require('ui.windows.settings_table')
local WindowChrome=require('ui.window.chrome')
local FocusReturn=require('ui.window.focus_return')
local record_key=Chords.record_key
local M={actions=Shortcuts.actions,defaults=Shortcuts.defaults,ensure=Shortcuts.ensure}
-- EDIT HERE: Shortcuts table fixed pixel widths (Action, Shortcut, Edit).
M.TABLE_DEFAULT_WIDTHS={action=210,shortcut=468,edit=100}
-- EDIT HERE: Record popup size (px). Its content is centered both ways.
M.RECORD_POPUP_SIZE={w=440,h=170}

local function action_label(id)
  for _,action in ipairs(M.actions) do
    if action.id==id then return T(action.label) end
  end
  return tostring(id)
end

-- A modal popup owns keyboard focus independently of the shortcut table.
-- Without it, an active widget can retain key ownership and IsKeyPressed may
-- never see the event in actual ReaImGui.
local function capture_popup() return T('Record Shortcut')..'###jkk_capture_popup' end
local function close_record(state)
  state.shortcut_capture=nil
  state._shortcut_capture_armed=nil
  state._shortcut_capture_focus_requested=nil
  state.shortcut_capture_message=nil
end
-- Adds the recorded chord to the action's list. Returns true when the
-- recorder can close (added or cancelled).
local function finish_record(state,settings,chord)
  local active=state.shortcut_capture
  if not active then return true end
  if chord=='cancel' then close_record(state);return true end
  if Chords.contains(settings[active],chord) then
    state.shortcut_capture_message=chord..T(' is already assigned to this action.')
    return false
  end
  for _,other in ipairs(M.actions) do
    if other.id~=active and Chords.contains(settings[other.id],chord) then
      state.shortcut_capture_message=T('Already assigned to %s: %s'):format(T(other.label),chord)
      return false -- leave recorder open so the user can choose a different chord
    end
  end
  local list=Chords.split(settings[active])
  list[#list+1]=chord
  settings[active]=Chords.join(list)
  if state.save_layout_profiles then state.save_layout_profiles() end
  close_record(state)
  return true
end

local function remove_chord(state,settings,id,chord)
  local kept={}
  for _,c in ipairs(Chords.split(settings[id])) do
    if c~=chord then kept[#kept+1]=c end
  end
  settings[id]=Chords.join(kept) -- "" = no shortcut for this action
  if state.save_layout_profiles then state.save_layout_profiles() end
end

-- Text / button centered horizontally inside the current content width.
local function centered_text(ctx,text,color)
  local r=reaper
  local avail=select(1,r.ImGui_GetContentRegionAvail(ctx))
  local tw=select(1,r.ImGui_CalcTextSize(ctx,text))
  r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.max(0,(avail-tw)*0.5))
  if color and r.ImGui_TextColored then r.ImGui_TextColored(ctx,color,text) else r.ImGui_Text(ctx,text) end
end

local function capture_ui(ctx,state,settings)
  local r=reaper
  if not state.shortcut_capture then return end
  if type(r.ImGui_SetNextFrameWantCaptureKeyboard)=='function' then
    r.ImGui_SetNextFrameWantCaptureKeyboard(ctx,true)
  end
  local use_modal=type(r.ImGui_BeginPopupModal)=='function' and type(r.ImGui_OpenPopup)=='function'
    and type(r.ImGui_EndPopup)=='function'
  local opened=true
  if use_modal then
    local popup=capture_popup()
    if not state._shortcut_capture_popup_opened then
      r.ImGui_OpenPopup(ctx,popup)
      state._shortcut_capture_popup_opened=true
    end
    if type(r.ImGui_SetNextWindowSize)=='function' then
      r.ImGui_SetNextWindowSize(ctx,M.RECORD_POPUP_SIZE.w,M.RECORD_POPUP_SIZE.h,
        type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0)
    end
    local no_resize=type(r.ImGui_WindowFlags_NoResize)=='function' and r.ImGui_WindowFlags_NoResize() or 0
    local no_scroll=type(r.ImGui_WindowFlags_NoScrollbar)=='function' and r.ImGui_WindowFlags_NoScrollbar() or 0
    local visible,still_open=r.ImGui_BeginPopupModal(ctx,popup,true,WindowChrome.flags(no_resize | no_scroll))
    opened=visible
    if still_open==false then finish_record(state,settings,'cancel') end
  end
  if opened and state.shortcut_capture then
    if use_modal and WindowChrome.header(ctx,T('Record Shortcut'),'shortcut_record',state) then
      finish_record(state,settings,'cancel')
      if type(r.ImGui_CloseCurrentPopup)=='function' then r.ImGui_CloseCurrentPopup(ctx) end
    end
    if state.shortcut_capture then
      -- Everything below the header is centered horizontally AND vertically.
      local line_h=r.ImGui_GetTextLineHeightWithSpacing(ctx)
      local frame_h=r.ImGui_GetFrameHeight(ctx)
      local lines=2+(state.shortcut_capture_message and 1 or 0)
      local content_h=lines*line_h+6+frame_h
      local _,avail_h=r.ImGui_GetContentRegionAvail(ctx)
      local top=r.ImGui_GetCursorPosY(ctx)
      r.ImGui_SetCursorPosY(ctx,top+math.max(0,(avail_h-content_h)*0.5))

      centered_text(ctx,T('Add shortcut for: %s'):format(action_label(state.shortcut_capture)))
      centered_text(ctx,T('Press a key or chord.'),0xE6D69BFF)
      if state.shortcut_capture_message then
        centered_text(ctx,state.shortcut_capture_message,0xE77A7AFF)
      end
      -- The same click/Enter that armed Record must not become the new shortcut.
      if state._shortcut_capture_armed then
        local chord=record_key(ctx,state.shortcut_capture=='close_browser')
        if chord and finish_record(state,settings,chord) and use_modal
            and type(r.ImGui_CloseCurrentPopup)=='function' then
          r.ImGui_CloseCurrentPopup(ctx)
        end
      else
        state._shortcut_capture_armed=true
      end
      if state.shortcut_capture then
        r.ImGui_Dummy(ctx,1,6)
        local bw=110
        local avail=select(1,r.ImGui_GetContentRegionAvail(ctx))
        r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.max(0,(avail-bw)*0.5))
        if r.ImGui_Button(ctx,T('Cancel')..'##shortcut_record_cancel',bw,0) then
          finish_record(state,settings,'cancel')
          if use_modal and type(r.ImGui_CloseCurrentPopup)=='function' then
            r.ImGui_CloseCurrentPopup(ctx)
          end
        end
      end
    end -- still recording (custom X may have cancelled it)
  end
  if use_modal and opened then r.ImGui_EndPopup(ctx) end
end

-- One row's chips: every chord is a small button; clicking removes it.
local function draw_chips(ctx,state,settings,action,width)
  local r=reaper
  local chords=Chords.split(settings[action.id])
  if #chords==0 then
    r.ImGui_AlignTextToFramePadding(ctx)
    r.ImGui_TextDisabled(ctx,T('(none)'))
    return
  end
  local start_x=r.ImGui_GetCursorPosX(ctx)
  local x=0
  local gap=6
  local remove=nil
  for i,chord in ipairs(chords) do
    local label=chord..'  ×'
    local w=select(1,r.ImGui_CalcTextSize(ctx,label))+16
    if i>1 then
      if x+gap+w>width then
        x=0
      else
        r.ImGui_SameLine(ctx,0,gap)
        x=x+gap
      end
    end
    if x==0 then r.ImGui_SetCursorPosX(ctx,start_x) end
    if r.ImGui_Button(ctx,label..'##chip_'..action.id..'_'..i,w,0) and not state.shortcut_capture then
      remove=chord
    end
    if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
      r.ImGui_SetTooltip(ctx,T('Remove shortcut %s'):format(chord))
    end
    x=x+w
  end
  if remove then remove_chord(state,settings,action.id,remove) end
end

function M.draw_controls(ctx,state)
  local r=reaper
  local heading_pushed=state.theme and type(state.theme.PushText)=='function'
  if heading_pushed then state.theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,'SHORTCUT KEY MAP')
  if heading_pushed then state.theme.PopText(ctx) end
  local settings=M.ensure(state.layout_profiles)
  -- Capture is handled after drawing the table, inside a focused popup.
  local _,available_h=r.ImGui_GetContentRegionAvail(ctx)
  local spacing_y=4
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local _,sy=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
    if sy then spacing_y=sy end
  end
  local btn_h=34
  local footer_h=btn_h+spacing_y
  local table_h=math.max(100,(tonumber(available_h) or 320)-footer_h)
  local table_open=Grid.begin(ctx,'##jkk_shortcuts_grid',
    {T('Action'),T('Shortcut'),T('Edit')},
    {M.TABLE_DEFAULT_WIDTHS.action,M.TABLE_DEFAULT_WIDTHS.shortcut,M.TABLE_DEFAULT_WIDTHS.edit},
    table_h,
    {hide_headers=true,scroll_y=true,side_margin=state._settings_side_margin_px or 0}
  )
  for _,action in ipairs(M.actions) do
    if table_open then Grid.next(ctx);Grid.cell(ctx,1) end
    r.ImGui_AlignTextToFramePadding(ctx)
    r.ImGui_Text(ctx,T(action.label))
    if table_open then Grid.cell(ctx,2) else r.ImGui_SameLine(ctx) end
    local cell2_w=type(r.ImGui_GetContentRegionAvail)=='function' and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 300
    draw_chips(ctx,state,settings,action,math.max(60,cell2_w))
    if table_open then Grid.cell(ctx,3) else r.ImGui_SameLine(ctx) end
    local styled=state.theme and type(state.theme.PushButton)=='function'
      and pcall(state.theme.PushButton,ctx,'important')
    local cell3_w=type(r.ImGui_GetContentRegionAvail)=='function' and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or nil
    local record_width=cell3_w and math.max(60,cell3_w) or 80
    local is_recording=state.shortcut_capture==action.id
    if r.ImGui_Button(ctx,(is_recording and T('Recording...') or 'Add...')..'##capture_'..action.id,record_width,0) then
      state.shortcut_capture=action.id
      state.shortcut_capture_message=nil
      state._shortcut_capture_popup_opened=nil
      state._shortcut_capture_armed=nil
      state._shortcut_capture_focus_requested=type(r.ImGui_BeginPopupModal)~='function'
      if type(r.ImGui_SetKeyboardFocusHere)=='function' then
        r.ImGui_SetKeyboardFocusHere(ctx,-1) -- the Add button just clicked
      end
    end
    if styled then pcall(state.theme.PopButton,ctx) end
  end
  if table_open then Grid.finish(ctx) end
  local reset_width=math.max(180,tonumber((r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx))) or 180)
  if r.ImGui_Button(ctx,T('Restore Defaults')..'###shortcut_defaults',reset_width,btn_h) and not state.shortcut_capture then
    for id,chord in pairs(M.defaults) do settings[id]=chord end
    state.save_layout_profiles()
  end
  capture_ui(ctx,state,settings)
end
function M.draw_window(ctx,state)
  if not state.shortcuts_window_open then return end
  local r=reaper
  if r.ImGui_SetNextWindowSize then
    local cond=type(r.ImGui_Cond_FirstUseEver)=='function' and r.ImGui_Cond_FirstUseEver() or 0
    r.ImGui_SetNextWindowSize(ctx,610,450,cond)
  end
  if r.ImGui_SetNextWindowSizeConstraints then
    r.ImGui_SetNextWindowSizeConstraints(ctx,485,300,1200,900)
  end
  if FocusReturn.consume_imgui_focus(state,r,'shortcuts') and
      type(r.ImGui_SetNextWindowFocus)=='function' then
    r.ImGui_SetNextWindowFocus(ctx)
  end
  local visible=WindowChrome.begin_modal(ctx,T('Keyboard Shortcuts')..'###jkk_shortcuts')
  if visible then FocusReturn.observe_window(state,r,ctx,'shortcuts') end
  if visible and not state.shortcut_capture and r.ImGui_Key_Escape and r.ImGui_IsKeyPressed and
     r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
    state.shortcuts_window_open=false
  end
  if visible then
    if WindowChrome.header(ctx,T('Keyboard Shortcuts'),'shortcuts',state) then state.shortcuts_window_open=false end
    M.draw_controls(ctx,state)
    WindowChrome.end_modal(ctx,not state.shortcuts_window_open)
  end
end
return M
