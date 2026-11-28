-- @noindex
local ColumnManager=require('ui.windows.column_manager')
local Grid=require('ui.windows.settings_table')
local GeneralSettings=require('ui.windows.settings_general')
local ShortcutSettings=require('ui.windows.settings_shortcuts')
local ThesaurusSettings=require('ui.windows.settings_thesaurus')
local ThemeSettings=require('ui.windows.settings_theme')
local DBIntegration=require('ui.windows.db_integration')
local CacheSettings=require('ui.windows.settings_cache')
local SystemSettings=require('ui.windows.settings_system')
local WindowChrome=require('ui.window.chrome')
local FocusReturn=require('ui.window.focus_return')
local M={}
-- ================================================================
-- EDIT HERE: SETTINGS TABLE COLUMN WIDTHS (pixels, left to right)
-- Each tab owns its column widths; edit settings_general.lua,
-- settings_shortcuts.lua, or settings_thesaurus.lua, respectively.
-- ================================================================
-- EDIT HERE: empty left and right settings-table columns, in pixels.
-- Applies to General, Shortcuts, and Thesaurus; outer table width is unchanged.
local SETTINGS_SIDE_MARGIN_PX = 150
-- A separate child per Settings tab owns vertical scrolling. The native
-- TabBar remains in the parent window and never scrolls away with the content.
-- ReaImGui ends a clipped child automatically.
local function begin_scroll_body(ctx,id)
  local r=reaper
  if type(r.ImGui_BeginChild)=='function' then
    return r.ImGui_BeginChild(ctx,'##jkk_settings_tab_scroll_'..id,0,0,0)
  end
  return true
end
local function end_scroll_body(ctx)
  if type(reaper.ImGui_EndChild)=='function' and type(reaper.ImGui_BeginChild)=='function' then
    reaper.ImGui_EndChild(ctx)
  end
end
function M.draw(ctx,state,model)
  if not state.settings_window_open then state._settings_focus_state=nil;return end
  local r=reaper
  if r.ImGui_SetNextWindowSize then
    r.ImGui_SetNextWindowSize(ctx,1180,650,r.ImGui_Cond_FirstUseEver and r.ImGui_Cond_FirstUseEver() or 0)
  end
  if r.ImGui_SetNextWindowSizeConstraints then r.ImGui_SetNextWindowSizeConstraints(ctx,860,450,860,900) end
  if FocusReturn.consume_imgui_focus(state,r,'settings') and
      type(r.ImGui_SetNextWindowFocus)=='function' then
    r.ImGui_SetNextWindowFocus(ctx)
  end
  if state._shortcut_capture_focus_requested and type(r.ImGui_SetNextWindowFocus)=='function' then
    r.ImGui_SetNextWindowFocus(ctx)
    state._shortcut_capture_focus_requested=nil
  end
  local visible=WindowChrome.begin_modal(ctx,'Settings##jkk_global_settings')
  if visible then
    FocusReturn.observe_window(state,r,ctx,'settings')
    if WindowChrome.header(ctx,'Settings','settings',state) then state.settings_window_open=false end
    if r.ImGui_IsWindowFocused and r.ImGui_IsWindowFocused(ctx,r.ImGui_FocusedFlags_RootAndChildWindows and r.ImGui_FocusedFlags_RootAndChildWindows() or 0) and r.ImGui_IsKeyPressed and r.ImGui_Key_Escape and not state.shortcut_capture and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
      state.settings_window_open=false
    end
    local cfg=state.layout_profiles
    Grid.configure(cfg,state.save_layout_profiles)
    state._settings_side_margin_px=SETTINGS_SIDE_MARGIN_PX
    if r.ImGui_BeginTabBar(ctx,'##jkk_settings_tabs') then
      if r.ImGui_BeginTabItem(ctx,'General###settings_general') then
        local scroll_visible=begin_scroll_body(ctx,'general')
        if scroll_visible then
          GeneralSettings.draw(ctx,state,model)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'Shortcuts###settings_shortcuts') then
        local scroll_visible=begin_scroll_body(ctx,'shortcuts')
        if scroll_visible then
          ShortcutSettings.draw_controls(ctx,state)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'Thesaurus') then
        local scroll_visible=begin_scroll_body(ctx,'thesaurus')
        if scroll_visible then
          ThesaurusSettings.draw(ctx,state,model)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'Columns') then
        local scroll_visible=begin_scroll_body(ctx,'columns')
        if scroll_visible then
          ColumnManager.draw_contents(ctx,model,state)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'Theme') then
        local scroll_visible=begin_scroll_body(ctx,'theme')
        if scroll_visible then
          ThemeSettings.draw(ctx,state)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'Database & Integration') then
        local scroll_visible=begin_scroll_body(ctx,'integration')
        if scroll_visible then
          DBIntegration.draw_settings(ctx,state,model)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'Cache & Data') then
        local scroll_visible=begin_scroll_body(ctx,'jkk_files')
        if scroll_visible then
          CacheSettings.draw(ctx,state,model)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      if r.ImGui_BeginTabItem(ctx,'System') then
        local scroll_visible=begin_scroll_body(ctx,'system')
        if scroll_visible then
          SystemSettings.draw(ctx,state,model)
          end_scroll_body(ctx)
        end
        r.ImGui_EndTabItem(ctx)
      end
      r.ImGui_EndTabBar(ctx)
    end
    CacheSettings.draw_confirmation(ctx,state)
    WindowChrome.end_modal(ctx,not state.settings_window_open)
  end
end
-- Queued dialogs and file actions run outside the Settings window.
function M.after_window(state)
  CacheSettings.after_window(state)
  SystemSettings.after_window(state)
end
return M
