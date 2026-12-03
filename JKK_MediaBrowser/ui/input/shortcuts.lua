-- @noindex
local SelectionProfiler = require('ui.selection_profiler')
local Project = require('ui.project.current_project')
-- v2.8.5 configurable shortcuts. Chords have exact modifier matching so
-- Ctrl+Shift+Tab cannot also trigger Ctrl+Tab in the same frame.
local SearchTabs=require('ui.search.tabs')
local SearchNavigation=require('ui.search.navigation')
local Chips=require('ui.search.chips')
local DawTransfer=require('ui.actions.daw_transfer')
local ResultRandom=require('ui.panels.center.result_random')
local M={}
-- Input dispatch / chord defaults only. Shortcut editor widths live in
-- ui/windows/settings_shortcuts.lua, not in this per-frame module.
M.defaults={play_pause='Space',search_focus='Ctrl+F',next_tab='Ctrl+Tab',prev_tab='Ctrl+Shift+Tab',close_tab='Ctrl+W',new_tab='Ctrl+T',history_back='Alt+Left',history_forward='Alt+Right',toggle_lock='Ctrl+L',send_reaper='S',random_play='R',close_browser='Escape',clear_all_filters='Shift+X'}
M.actions={
  {id='close_browser',label='Hide browser / keep search ready'},
  {id='play_pause',label='Play / pause'},
  {id='send_reaper',label='Send to REAPER'},
  {id='search_focus',label='Focus search'},
  {id='toggle_lock',label='Toggle search lock'},
  {id='clear_all_filters',label='Clear all filter blocks'},
  {id='random_play',label='Random play on current results'},
  {id='new_tab',label='New search tab'},
  {id='close_tab',label='Close current tab'},
  {id='history_back',label='Back in search history'},
  {id='history_forward',label='Forward in search history'},
  {id='next_tab',label='Next search tab'},
  {id='prev_tab',label='Previous search tab'},
}
local Chords=require('ui.input.shortcut_chords')
local KEY=Chords.keys
local CAPTURE_KEYS=Chords.capture_keys
local chord_parts=Chords.chord_parts
local valid_chord=Chords.valid_chord
local split=Chords.split
local join=Chords.join
-- Keep only the chords that pass keep(chord); returns the "|"-joined string.
local function filter_chords(value,keep)
  local out={}
  for _,chord in ipairs(split(value)) do
    if keep(chord) then out[#out+1]=chord end
  end
  return join(out)
end
M.filter_chords=filter_chords

function M.ensure(config)
  if type(config.shortcuts)~='table' then config.shortcuts={} end
  for _,action in ipairs(M.actions) do
    local value=config.shortcuts[action.id]
    if type(value)~='string' then
      config.shortcuts[action.id]=M.defaults[action.id] -- never set: default
    elseif value~='' then
      -- "" is an explicit "no shortcut". Otherwise drop invalid chords; if
      -- nothing valid is left (corrupted entry), fall back to the default.
      local cleaned=filter_chords(value,function(c) return valid_chord(c,action.id) end)
      config.shortcuts[action.id]=cleaned~='' and cleaned or M.defaults[action.id]
    end
  end
  return config.shortcuts
end
-- Ordinary unmodified letters/digits must not compete with filename typing.
function M.typeahead_eligible(config,label)
  local shortcuts=M.ensure(config)
  local conflicts={}
  for _,action in ipairs(M.actions) do
    for _,chord in ipairs(split(shortcuts[action.id])) do
      local ctrl,shift,alt,key=chord_parts(chord)
      if not (ctrl or shift or alt) and key:match('^[A-Z0-9]$') then
        conflicts[#conflicts+1]=(label and label(action.label) or action.label)..' ('..key..')'
      end
    end
  end
  return #conflicts==0,conflicts
end
local function pressed_one(ctx,chord,route_always)
  local r=reaper
  if not (r.ImGui_IsKeyPressed and r.ImGui_GetKeyMods) then return false end
  local ctrl,shift,alt,key=chord_parts(chord)
  local fn=r[KEY[key]]
  if type(fn)~='function' then return false end
  local mods=r.ImGui_GetKeyMods(ctx) or 0
  for _,pair in ipairs({{'ImGui_Mod_Ctrl',ctrl},{'ImGui_Mod_Shift',shift},{'ImGui_Mod_Alt',alt}}) do
    local mask=type(r[pair[1]])=='function' and r[pair[1]]() or 0
    if mask == 0 and pair[2] then return false end
    if mask~=0 and ((mods & mask)~=0)~=pair[2] then return false end
  end
  -- The numeric keypad Enter is a separate key in Dear ImGui (Key_KeypadEnter);
  -- every "Enter" shortcut accepts both Enter keys.
  local key_fns={fn}
  if key=='Enter' and type(r.ImGui_Key_KeypadEnter)=='function' then
    key_fns[2]=r.ImGui_Key_KeypadEnter
  end
  -- A focused result row/button can own Space through ImGui key routing.
  -- RouteAlways is safe only AFTER our modal/text-input guards have passed.
  if route_always and type(r.ImGui_Shortcut)=='function'
      and type(r.ImGui_InputFlags_RouteAlways)=='function' then
    local routed=false
    for _,key_fn in ipairs(key_fns) do
      local ok,hit=pcall(r.ImGui_Shortcut,ctx,key_fn() | mods,r.ImGui_InputFlags_RouteAlways())
      if ok then
        routed=true
        if hit==true then return true end
      end
    end
    if routed then return false end
  end
  for _,key_fn in ipairs(key_fns) do
    if r.ImGui_IsKeyPressed(ctx,key_fn(),false) then return true end
  end
  return false
end
-- An action may hold several chords ("Ctrl+F|F3"): pressed if ANY chord is.
local function pressed(ctx,value,route_always)
  for _,chord in ipairs(split(value)) do
    if pressed_one(ctx,chord,route_always) then return true end
  end
  return false
end
M.pressed=pressed
-- Browser-wide result navigation, independent of which pane currently owns focus.
function M.navigate(model,state,key,extend)
  local items=model.results or {}
  if #items==0 then return nil end
  local lead=state.results_keyboard_selected or model.selected_item_id or state.last_played_item_id
  local index=0
  local hint=state.results_keyboard_index
  if state._keyboard_results_ref==items and hint and model:result_id_at(hint)==lead then
    index=hint
  else
    index=model:result_index_of(lead) or 0
  end
  local page=math.max(1,tonumber(state._results_page_size) or 10)
  local offsets={up=-1,down=1,pgup=-page,pgdn=page}
  local next_index
  if key=='home' then next_index=1
  elseif key=='end' then next_index=#items
  else next_index=math.max(1,math.min(#items,index+(offsets[key] or 0))) end
  local next_id=model:result_id_at(next_index)
  local item=items[next_index]
  SelectionProfiler.begin_selection(item)
  Project.select_item(state,item)
  local handler_token=SelectionProfiler.begin_scope('selection.handler')
  local chosen={}
  local count=1
  if extend then
    local anchor=state.multi_anchor_id or lead or next_id
    local anchor_index=state.multi_anchor_index
    if not (state._keyboard_results_ref==items and anchor_index and model:result_id_at(anchor_index)==anchor) then
      anchor_index=model:result_index_of(anchor)
    end
    if not anchor_index then anchor_index=index>0 and index or next_index;anchor=model:result_id_at(anchor_index) end
    state.multi_anchor_id=anchor
    state.multi_anchor_index=anchor_index
    for i=math.min(anchor_index,next_index),math.max(anchor_index,next_index) do
      local id=model:result_id_at(i)
      if id~=nil then chosen[id]=true end
    end
    count=math.abs(next_index-anchor_index)+1
  else
    chosen[next_id]=true
    state.multi_anchor_id=next_id
    state.multi_anchor_index=next_index
  end
  state.multi_selected=chosen
  state.multi_count=count
  state._validated_results_ref=items
  state._validated_selection_ref=chosen
  local model_token=SelectionProfiler.begin_scope('selection.model')
  model:select_item(count==1 and next_id or nil)
  SelectionProfiler.end_scope(model_token)
  require('ui.notifications.job_result_notice').dismiss(state)
  state.selected_item_id=count==1 and next_id or nil
  -- A previous range/marquee selection must not suppress this new single
  -- target's Auto-Play when moving by arrow/Page keys.
  state.suppress_initial_autoplay=(count>1)
  state.focus_result_row_id=next_id
  state.focus_result_row_index=next_index
  state.results_keyboard_selected=next_id
  state.results_keyboard_index=next_index
  state._keyboard_results_ref=items
  SelectionProfiler.set_selection_kind(count>1 and 'multi' or 'single')
  SelectionProfiler.end_scope(handler_token)
  return items[next_index]
end
-- Return true while *any* secondary JKK window or ImGui popup owns UI.
-- This lives at the dispatch boundary so keyboard navigation, plain S/R,
-- play/pause and tab hotkeys all respect the same rule.
function M.blocked(ctx,state,allow_search_suggestions)
  if not state then return false end
  local r=reaper
  -- Find in Project is a modal even on ReaImGui versions where a generic
  -- AnyPopup query misses it. The frame snapshot also blocks the ESC event
  -- after the popup clears its state during the same draw pass.
  if state._find_usage or state._find_usage_modal_block_frame then return true end
  if state._unreal_escape_held then
    if not r.ImGui_IsKeyDown(ctx,r.ImGui_Key_Escape()) then state._unreal_escape_held=nil end
    return true -- consume the popup's Escape through release; keep the browser open
  end
  if state._find_usage_escape_held then
    -- Keep the popup's ESC away from the global Hide Browser shortcut until
    -- the physical key is released (and suppress that release frame too).
    if type(r.ImGui_IsKeyDown)~='function' or type(r.ImGui_Key_Escape)~='function'
        or not r.ImGui_IsKeyDown(ctx,r.ImGui_Key_Escape()) then
      state._find_usage_escape_held=nil
    end
    return true
  end
  for _,flag in ipairs({
    'settings_window_open','db_edit_window_open','db_update_window_open',
    'shortcuts_window_open','favorite_delete_id','collection_delete_id',
    'rename_kind','rename_profile_kind','shortcut_capture',
    'search_suggest_kind','db_create_popup','folder_search_alias_edit',
  }) do
    if state[flag] and not (allow_search_suggestions and flag=='search_suggest_kind') then return true end
  end
  if type(r.ImGui_IsPopupOpen)=='function' then
    local popup_flags=0
    if type(r.ImGui_PopupFlags_AnyPopup)=='function' then
      popup_flags=r.ImGui_PopupFlags_AnyPopup()
    elseif type(r.ImGui_PopupFlags_AnyPopupId)=='function' and
        type(r.ImGui_PopupFlags_AnyPopupLevel)=='function' then
      popup_flags=r.ImGui_PopupFlags_AnyPopupId() |
                  r.ImGui_PopupFlags_AnyPopupLevel()
    end
    if popup_flags~=0 then
      local ok,open=pcall(r.ImGui_IsPopupOpen,ctx,'',popup_flags)
      if ok and open then return true end
    end
  end
  return false
end

-- Select visible Search Results only. Do not select hidden database rows.
function M.select_all_results(state,model)
  local items=model.results or {}
  if #items==0 then return false end
  local chosen={}
  local n=#items
  for i=1,n do
    local id=model:result_id_at(i)
    if id~=nil then chosen[id]=true end
  end
  state.multi_selected=chosen
  state.multi_count=n
  state._validated_results_ref=items
  state._validated_selection_ref=chosen
  state.multi_anchor_id=model:result_id_at(1)
  state.multi_anchor_index=1
  state.results_keyboard_selected=model:result_id_at(n)
  state.results_keyboard_index=#items
  state._keyboard_results_ref=items
  state.selected_item_id=n==1 and model:result_id_at(1) or nil
  state.suppress_initial_autoplay=true
  model:select_item(state.selected_item_id)
  require('ui.notifications.job_result_notice').dismiss(state)
  return true
end
local function handle_navigation(ctx,state,model)
  local r=reaper
  if type(r.ImGui_IsKeyPressed)~='function' then return false end
  if state.search_suggest_kind then return false end
  for _,binding in ipairs({{'UpArrow','up'},{'DownArrow','down'},
       {'PageUp','pgup'},{'PageDown','pgdn'},{'Home','home'},{'End','end'}}) do
    local fn=r['ImGui_Key_'..binding[1]]
    if type(fn)=='function' and r.ImGui_IsKeyPressed(ctx,fn(),true) then
      local mods=r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0
      local shift=r.ImGui_Mod_Shift and (mods & r.ImGui_Mod_Shift())~=0
      local ctrl=r.ImGui_Mod_Ctrl and (mods & r.ImGui_Mod_Ctrl())~=0
      local alt=r.ImGui_Mod_Alt and (mods & r.ImGui_Mod_Alt())~=0
      if ctrl or alt then return false end
      M.navigate(model,state,binding[2],shift);return binding[2]
    end
  end
  return false
end
function M.handle(ctx,state,model,bottom)
  local r=reaper
  -- The Search field consumed Escape to release input focus. Never allow
  -- the very same key event to fire the app-wide Close/Hide shortcut.
  if state._search_escape_held then
    local down=type(r.ImGui_Key_Escape)=='function' and
      type(r.ImGui_IsKeyDown)=='function' and
      r.ImGui_IsKeyDown(ctx,r.ImGui_Key_Escape())
    if down then return false end
    -- Also suppress the release frame on older APIs without IsKeyDown.
    state._search_escape_held=nil
    return false
  end
  local settings=M.ensure(state.layout_profiles)
  -- Only genuine dialogs, modal popups and secondary windows block browser
  -- navigation. Search completion is a non-modal helper for the focused input.
  if M.blocked(ctx,state,true) then
    state._search_input_result_key=nil
    return false
  end
  -- Navigation and tab-management shortcuts are allowed even when Search's
  -- InputText owns the keyboard, an autocomplete helper is visible, or a
  -- filter pill/button is active. All other shortcuts keep their text/widget
  -- safety checks below. Never hijack plain typing when users customize a
  -- navigation shortcut to a bare letter or number.
  local text_focused=state.search_input_active
  if type(r.ImGui_GetIO_WantTextInput)=='function' then
    local ok,want=pcall(r.ImGui_GetIO_WantTextInput,ctx)
    if ok and want then text_focused=true end
  end
  -- Every action may hold several chords (or none). These helpers work on
  -- the "|"-joined chord list; an empty list never triggers.
  local function nav_ok(chord)
    if not text_focused then return true end
    local ctrl,shift,alt,key=chord_parts(chord)
    return ctrl or alt or not key:match('^[A-Z0-9]$')
  end
  -- Chords of `id` usable as navigation right now ('' = none usable).
  local function nav_value(id) return filter_chords(settings[id],nav_ok) end
  -- Alt+Left/Right remain browser-navigation shortcuts even while the main
  -- Search input owns text focus; plain Left/Right still edit/seek normally.
  if pressed(ctx,nav_value('history_back'),true) then
    local _,err=SearchNavigation.back(state,model);if err then state.notice=err end
    return 'history_back'
  end
  if pressed(ctx,nav_value('history_forward'),true) then
    local _,err=SearchNavigation.forward(state,model);if err then state.notice=err end
    return 'history_forward'
  end
  state._shortcut_held=state._shortcut_held or {}
  local function any_key_down(value)
    for _,chord in ipairs(split(value)) do
      local _,_,_,name=chord_parts(chord)
      local fn=reaper[KEY[name]]
      if type(fn)=='function' and reaper.ImGui_IsKeyDown(ctx,fn()) then return true end
      if name=='Enter' and type(reaper.ImGui_Key_KeypadEnter)=='function'
          and reaper.ImGui_IsKeyDown(ctx,reaper.ImGui_Key_KeypadEnter()) then return true end
    end
    return false
  end
  -- value: optional subset of the action's chords (defaults to all of them).
  local function once(id,route_always,value)
    value=value or settings[id]
    if value=='' then return false end
    if type(reaper.ImGui_IsKeyDown)=='function' and not any_key_down(value) then
      state._shortcut_held[id]=nil;return false
    end
    if type(reaper.ImGui_IsKeyDown)~='function' then return pressed(ctx,value,route_always or id=='play_pause') end
    if not pressed(ctx,value,route_always or id=='play_pause') then return false end
    if state._shortcut_held[id] then return false end
    state._shortcut_held[id]=true
    return true
  end
  if type(reaper.ImGui_IsKeyDown)=='function' then
    for _,a in ipairs(M.actions) do
      if not any_key_down(settings[a.id]) then state._shortcut_held[a.id]=nil end
    end
  end
  -- Hide is a Resident action, NOT a full exit. Do not steal Escape from
  -- an active text editor, a popup, or a child confirmation window.
  if not text_focused and once('close_browser',false) then
    state.open=false
    return 'close_browser'
  end
  if once('new_tab',true,nav_value('new_tab')) then
    local _,err=SearchTabs.add(state,model);if err then state.notice=err end
    state._native_tab_resync=2
    return 'new_tab'
  end
  if once('close_tab',true,nav_value('close_tab')) then
    local _,err=SearchTabs.close(state,model,state.search_tabs.active)
    if err then state.notice=err end
    state._native_tab_resync=2
    return 'close_tab'
  end
  if once('prev_tab',true,nav_value('prev_tab')) then
    local _,err=SearchTabs.cycle(state,model,-1);if err then state.notice=err end
    state._native_tab_resync=2
    return 'prev_tab'
  end
  if once('next_tab',true,nav_value('next_tab')) then
    local _,err=SearchTabs.cycle(state,model,1);if err then state.notice=err end
    state._native_tab_resync=2
    return 'next_tab'
  end
  -- While the Search InputText owns focus, the six movement keys are still global results
  -- navigation. Up/Down also arrive via InputText's CallbackHistory (captured in
  -- Topbar) rather than ImGui's normal key routing. Modal dialogs and the
  -- three suggestion popups take priority; never steal their arrow keys.
  local input_arrow=state._search_input_result_key
  state._search_input_result_key=nil
  if input_arrow and state.search_input_active and not state.search_suggest_kind
      and not M.blocked(ctx,state) then
    local moved=M.navigate(model,state,input_arrow,false)
    if moved then
      state.results_typeahead_scope=true
      return input_arrow
    end
  end
  -- InputText must keep bare keys for editing, but configured modified
  -- chords (Ctrl, Alt, Shift combinations) are still JKK shortcuts.
  -- This also works while a non-modal @/! search helper is visible, while
  -- real dialogs remain blocked by M.blocked(..., true) above.
  if text_focused then
    -- Only the main Search InputText opts in. Another text editor must keep
    -- its native Ctrl/Alt shortcuts (copy, paste, undo, etc.) untouched.
    if not state.search_input_active then return false end
    -- Only the action's MODIFIED chords (Ctrl/Shift/Alt) fire while typing.
    local function modified_once(id)
      local value=filter_chords(settings[id],function(chord)
        local ctrl,shift,alt=chord_parts(chord)
        return ctrl or shift or alt
      end)
      return value~='' and once(id,true,value)
    end
    if modified_once('close_browser') then
      state.open=false;return 'close_browser'
    end
    if modified_once('clear_all_filters') then
      local _,err=Chips.clear_all(state,model)
      state.notice=err
      return 'clear_all_filters'
    end
    if modified_once('toggle_lock') then
      local enabled=not state.lock_new_filters
      Chips.set_global_lock(state,model,enabled)
      state.layout_profiles.filter_defaults.lock_new=enabled
      state.save_layout_profiles()
      return 'toggle_lock'
    end
    if modified_once('search_focus') then
      state.focus_search_first=true
      return 'search_focus'
    end
    if modified_once('send_reaper') then
      local _,message=DawTransfer.send_selection(state,model)
      state.notice=message
      return 'send_reaper'
    end
    if modified_once('random_play') then
      ResultRandom.play(model,state)
      return 'random_play'
    end
    if bottom and modified_once('play_pause') then
      bottom.toggle_preview(state)
      return 'play_pause'
    end
    return false
  end
  -- Autocomplete may be visible while the unmodified shortcuts are in use;
  -- keep protecting normal typing and non-modal suggestion navigation.
  if M.blocked(ctx,state) then return false end
  -- Ctrl+A belongs to the Search Results pane, not Search InputText,
  -- editable Inspector fields, popup windows or other browser controls.
  if state.results_typeahead_scope and not text_focused and
     not state.search_suggest_kind and pressed(ctx,'Ctrl+A',true) then
    if M.select_all_results(state,model) then return 'select_all_results' end
  end
  if type(r.ImGui_IsAnyItemActive)=='function' and r.ImGui_IsAnyItemActive(ctx) then
    -- Active result items (and non-editable widgets) must not steal Space.
    -- Earlier guards still protect InputText, modals and secondary windows.
    if bottom and pressed(ctx,settings.play_pause,true) then
      bottom.toggle_preview(state)
      return 'play_pause'
    end
    return false
  end
  if type(r.ImGui_IsPopupOpen)=='function' and type(r.ImGui_PopupFlags_AnyPopup)=='function' then
    local ok,popup=pcall(r.ImGui_IsPopupOpen,ctx,'',r.ImGui_PopupFlags_AnyPopup())
    if ok and popup then return false end
  end
  -- Top layout Folders (Miller Columns) owns the arrow keys only after a
  -- click inside it; the guards above (popups, dialogs, text input) apply.
  if state._nav_folders_focus then
    local moved=require('ui.navigation.miller_view').handle_keys(ctx,state,model)
    if moved then return moved end
  end
  local nav=handle_navigation(ctx,state,model)
  if nav then state.results_typeahead_scope=true;return nav end
  if state.layout_profiles.filename_typeahead==true
      and state.results_typeahead_scope==true
      and M.typeahead_eligible(state.layout_profiles) then
    local mods=r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0
    if mods==0 then
      for _,key in ipairs(CAPTURE_KEYS) do
        if key:match('^[A-Z0-9]$') then
          local fn=r[KEY[key]]
          if type(fn)=='function' and r.ImGui_IsKeyPressed(ctx,fn(),false) then
            local now=r.time_precise and r.time_precise() or os.clock()
            if now-(state.results_typeahead_time or -10)>0.85 then
              state.results_typeahead_query=''
            end
            state.results_typeahead_query=(state.results_typeahead_query or '')..key:lower()
            state.results_typeahead_time=now
            local items=model.results or {}
            local start=tonumber(state.results_keyboard_index) or 0
            local function search(prefix)
              return model:result_find_prefix(prefix,start)
            end
            local hit=search(state.results_typeahead_query)
            if not hit and #state.results_typeahead_query>1 then
              state.results_typeahead_query=key:lower();hit=search(state.results_typeahead_query)
            end
            if hit then
              local item=items[hit]
              Project.select_item(state,item)
              SelectionProfiler.begin_selection(item)
              local handler_token=SelectionProfiler.begin_scope('selection.handler')
              state.multi_selected={[item.id]=true}
              state.multi_count=1;state.multi_anchor_id=item.id
              state.selected_item_id=item.id
              local model_token=SelectionProfiler.begin_scope('selection.model')
              model:select_item(item.id)
              SelectionProfiler.end_scope(model_token)
              require('ui.notifications.job_result_notice').dismiss(state)
              state.results_keyboard_selected=item.id
              state.results_keyboard_index=hit
              state.focus_result_row_id=item.id
              state.focus_result_row_index=hit
              SelectionProfiler.end_scope(handler_token)
            end
            return 'filename_typeahead'
          end
        end
      end
    end
  end
  -- Explicit Clear All removes even locked filters. Text editors must keep
  -- Shift+X for typing an uppercase X; the text-focus guard above protects them.
  if once('clear_all_filters') then
    local _,err=Chips.clear_all(state,model)
    state.notice=err
    return 'clear_all_filters'
  end
  if once('toggle_lock') then
    local enabled=not state.lock_new_filters
    Chips.set_global_lock(state,model,enabled)
    state.layout_profiles.filter_defaults.lock_new=enabled
    state.save_layout_profiles()
    return 'toggle_lock'
  end
  if once('search_focus') then
    state.focus_search_first=true
    return 'search_focus'
  end
  local editing_text = state.search_input_active
  if type(reaper.ImGui_GetIO_WantTextInput)=='function' then
    local ok,needed=pcall(reaper.ImGui_GetIO_WantTextInput,ctx)
    if ok and needed then editing_text=true end
  end
  if not editing_text and not state.search_suggest_kind and bottom then
    local r=reaper
    local mods=r.ImGui_GetKeyMods and r.ImGui_GetKeyMods(ctx) or 0
    if mods==0 and type(r.ImGui_IsKeyPressed)=='function' then
      local seconds=tonumber(state.layout_profiles.preview_seek_seconds) or 5
      if type(r.ImGui_Key_LeftArrow)=='function' and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_LeftArrow(),false) then
        bottom.seek_relative(state,-seconds);return 'seek_back'
      elseif type(r.ImGui_Key_RightArrow)=='function' and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_RightArrow(),false) then
        bottom.seek_relative(state,seconds);return 'seek_forward'
      end
    end
  end
  if not editing_text and once('send_reaper') then
    local _,message=DawTransfer.send_selection(state,model)
    state.notice=message
    return 'send_reaper'
  end
  if not editing_text and once('random_play') then
    ResultRandom.play(model,state)
    return 'random_play'
  end
  if not state.search_input_active and once('play_pause') and bottom then
    bottom.toggle_preview(state)
    return 'play_pause'
  end
  return false
end
return M
