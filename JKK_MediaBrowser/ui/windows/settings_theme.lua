-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- JKK Media Browser | Settings > Theme
-- The shared mode is the default. The local manager uses its own ExtState
-- namespace and never calls JKK_Theme's setters or preset editor.
local M={}

function M.draw(ctx,state)
  local r=reaper
  local heading_pushed=state.theme and type(state.theme.PushText)=='function'
  if heading_pushed then state.theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,'SETTING COLOR THEME')
  if heading_pushed then state.theme.PopText(ctx) end
  local cfg=state.layout_profiles
  -- Without JKK_Theme the browser theme is the ONLY theme: no shared/independent
  -- switch and no import button — just the editor, as if it were always so.
  local shared_available=state.shared_theme~=nil
  if not shared_available then
    if not state.local_theme then
      r.ImGui_TextWrapped(ctx,T('The browser theme is unavailable: ')..tostring(state.local_theme_error or 'unknown error'))
      return
    end
    if not state._local_theme_initialized then
      state._local_theme_initialized=true
      pcall(state.local_theme.EnsureInitialized,false)
    end
    M.draw_editor(ctx,state)
    return
  end
  local is_local=cfg.theme_mode=='local'
  local changed,wants_local=r.ImGui_Checkbox(ctx,'Use independent Media Browser theme##media_theme_mode',is_local)
  if is_local and state.shared_theme then
    local label='Import current JKK Theme settings##media_theme_import'
    local button_w=math.max(225,select(1,r.ImGui_CalcTextSize(ctx,T('Import current JKK Theme settings')))+20)
    local avail_w=r.ImGui_GetContentRegionAvail(ctx)
    local x=r.ImGui_GetCursorPosX(ctx)+avail_w-button_w
    r.ImGui_SameLine(ctx)
    r.ImGui_SetCursorPosX(ctx,math.max(r.ImGui_GetCursorPosX(ctx)+8,x))
    if r.ImGui_Button(ctx,label,button_w,0) then state.theme_import_confirm=true end
    if r.ImGui_IsItemHovered(ctx) then
      r.ImGui_SetTooltip(ctx,T('Replace browser colors and fonts with the current shared JKK Theme.'))
    end
  end
  if changed then
    if wants_local and not state.local_theme then
      state.theme_tab_notice=T('The independent theme is unavailable: ')..tostring(state.local_theme_error or 'unknown error')
    else
      if wants_local then
        local ok,err=pcall(state.local_theme.EnsureInitialized)
        if not ok then
          state.theme_tab_notice=T('Could not initialize the browser theme: ')..tostring(err)
          wants_local=false
        end
      end
      cfg.theme_mode=wants_local and 'local' or 'shared'
      state.save_layout_profiles()
      if wants_local then
        state.theme_tab_notice=nil
      else
        state.theme_import_confirm=false
        state.theme_tab_notice=nil
      end
    end
  end
  if state.theme_tab_notice then
    r.ImGui_TextWrapped(ctx,state.theme_tab_notice)
  end
  if cfg.theme_mode~='local' then
    if not state.shared_theme then
      r.ImGui_Spacing(ctx)
      r.ImGui_TextWrapped(ctx,T('Shared JKK Theme is not available. ')..tostring(state.theme_warning or T('Check JKK_Theme_Core.lua installation.')))
    end
    return
  end

  if state.theme_import_confirm then
    r.ImGui_Spacing(ctx)
    r.ImGui_TextWrapped(ctx,T('Replace the current Media Browser theme with the shared JKK Theme colors and fonts? The existing custom presets remain saved.'))
    if r.ImGui_Button(ctx,'Import and replace##media_theme_import_yes') then
      local ok,err=pcall(state.local_theme.CopyFromShared)
      if not ok then state.theme_tab_notice='Theme import failed: '..tostring(err)
      else state.theme_tab_notice=nil end
      state.theme_import_confirm=false
    end
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Cancel##media_theme_import_cancel') then
      state.theme_import_confirm=false
    end
  end
  M.draw_editor(ctx,state)
end

-- Theme editor body (shared by both the switchable and the theme-only layout)
function M.draw_editor(ctx,state)
  local r=reaper
  r.ImGui_Separator(ctx)
  -- Editor scrolls independently; preview and reset stay at the tab bottom.
  -- Match the window background rather than using the darker ChildBg.
  local avail_w,avail_h=r.ImGui_GetContentRegionAvail(ctx)
  local footer_h=76
  local editor_h=math.max(70,avail_h-footer_h)
  local bg=state.local_theme.GetColor('base_bg')
  r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ChildBg(),bg)
  local visible=r.ImGui_BeginChild(ctx,'##media_theme_manager_contents',0,editor_h,0)
  if visible then state.local_theme.DrawEditor(ctx) end
  if visible then r.ImGui_EndChild(ctx) end
  r.ImGui_PopStyleColor(ctx,1)
  r.ImGui_Separator(ctx)
  state.local_theme.DrawEditorFooter(ctx)
end

return M
