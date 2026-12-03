-- @noindex
-- Persistent, independent search workspaces. Results are recomputed from the
-- MediaDB and filters, not serialized as thousands of stale file records.
local Chips = require('ui.search.chips')
local M = {}
local function copy(value, depth)
  if type(value) ~= 'table' or (depth or 0) > 5 then return value end
  local out = {}
  for k,v in pairs(value) do
    if type(k) == 'number' or type(k) == 'string' then out[k] = copy(v, (depth or 0) + 1) end
  end
  return out
end
local function fresh_slot(id)
  return { id=id, name='New Search Tab',
    search_chips={},filter_blocks={},query_input='',search_session_active=false,folder_filter=nil,
    metadata_filter=nil,facet_filters={},folder_locked=false,metadata_locked=false,
    facet_chip_locks={},selected_item_id=nil,scroll_x=0,scroll_y=0 }
end
function M.ensure(config)
  local group=config.search_tabs
  -- A dedicated Rescan result list is a volatile REAPER-session view. Its
  -- FILE paths are deliberately not persisted; discard its placeholder tab
  -- too when reloading a previous layout from disk.
  if type(group)=='table' and type(group.slots)=='table' then
    local keep={}
    for _,slot in ipairs(group.slots) do
      if type(slot)=='table' and slot.rescan_transient~=true then
        keep[#keep+1]=slot
      end
    end
    if #keep~=#group.slots then
      group.slots=keep
      local active_found=false
      for _,slot in ipairs(keep) do if slot.id==group.active then active_found=true;break end end
      if not active_found then group.active=keep[1] and keep[1].id end
    end
  end
  if type(group) ~= 'table' or type(group.slots) ~= 'table' or #group.slots == 0 then
    config.search_tabs = {active=1,next_id=2,slots={fresh_slot(1)}}
  end
  local current=config.search_tabs
  -- V2 migration: remove the old fixed Project search tab, not user tabs.
  current.project_slot=nil
  if current.active==0 then current.active=current.last_regular or current.slots[1].id end
  if current.active~=0 then current.last_regular=current.active end
  return current
end
function M.active(group)
  if type(group) ~= 'table' then return nil end
  for _,slot in ipairs(group.slots or {}) do if slot.id == group.active then return slot end end
  return group.slots and group.slots[1] or nil
end
function M.capture(state, model)
  local slot = M.active(state.search_tabs)
  if not slot then return nil end
  slot.query_input = state.query_input or ''
  slot.search_chips = copy(state.search_chips or {})
  slot.filter_blocks = copy(state.filter_blocks or {})
  slot.search_session_active = state.search_session_active == true
  slot.folder_filter = model.folder_filter
  slot.metadata_filter = copy(model.metadata_filter)
  slot.facet_filters = copy(model.filters or {})
  slot.folder_locked = state.folder_locked == true
  slot.metadata_locked = state.metadata_locked == true
  slot.facet_chip_locks = copy(state.facet_chip_locks or {})
  slot.selected_item_id = model.selected_item_id
  slot.sound_character=copy(state.sound_character)
  return slot
end
function M.apply(state, model, slot, observe_project_filters)
  if not slot then return nil,'No search tab' end
  state.query_input = slot.query_input or ''
  state.search_chips = copy(slot.search_chips or {})
  state.filter_blocks = type(slot.filter_blocks)=='table' and copy(slot.filter_blocks) or nil
  state.search_session_active = slot.search_session_active == true
  state.folder_locked = slot.folder_locked == true
  state.metadata_locked = slot.metadata_locked == true
  state.facet_chip_locks = copy(slot.facet_chip_locks or {})
  state.sound_character=require('sound_character.service').sanitize(copy(slot.sound_character))
  local galaxy=state._sound_map_runtime
  if state._sound_map_audition and (state.sound_character.view~='map' or not galaxy or galaxy.tab~=slot.id) then
    require('ui.panels.center.sound_map').stop(state)
  end
  if model._sound_character then model._sound_character.config=state.sound_character end
  model.folder_filter = slot.folder_filter
  model.metadata_filter = copy(slot.metadata_filter)
  model.filters = copy(slot.facet_filters or {})
  state.last_folder_chip_key = tostring(model.folder_filter or '')
  local metadata = model.metadata_filter
  state.last_metadata_chip_key = metadata and tostring(metadata.source)..'|'..tostring(metadata.key)..'|'..tostring(metadata.value) or ''
  model.result_sort=nil
  state._rescan_restoring=true
  local result, err = Chips.apply(state, model, observe_project_filters)
  state._rescan_restoring=nil
  if err then return nil, err end
  local RescanNew=require('ui.database.rescan_new_results')
  if RescanNew.has(state,slot.id) then
    result,err=RescanNew.apply(state,model,slot.id)
    if err then return nil,err end
  else
    state._rescan_result_banner=nil
  end
  if slot.selected_item_id then
    local function select()
      if not model.result_contains or model:result_contains(slot.selected_item_id) then model:select_item(slot.selected_item_id) end
    end
    if model.after_result_publish then model:after_result_publish(select) else select() end
  end
  -- Workspace navigation should not trigger a burst of Auto-Play on every tab.
  -- Direct row/folder selection still honors the user's Auto-Play preference.
  local visualized_id=state.visualizer and state.visualizer.item_id
  if visualized_id ~= nil and visualized_id ~= model.selected_item_id then
    state.suppress_initial_autoplay=true
  end
  state.search_tab_scroll_pending = {x=slot.scroll_x or 0,y=slot.scroll_y or 0}
  model.result_sort_array_ref = nil
  return result
end
-- Successful Rescan resets transient search workspaces AND saved recent
-- queries. Preserve the number/identities of tabs, Favorites, Collections and
-- user-defined filters; only the search state is cleared.
function M.clear_after_rescan(state,model)
  require('ui.project.current_project').sync_filters(state,{},false)
  state._rescan_new_tabs=nil
  state._rescan_result_banner=nil
  local group=state.search_tabs
  if group then
    for _,slot in ipairs(group.slots or {}) do
      slot.query_input='';slot.search_chips={};slot.filter_blocks={}
      slot.search_session_active=false;slot.folder_filter=nil
      slot.metadata_filter=nil;slot.facet_filters={}
      slot.folder_locked=false;slot.metadata_locked=false
      slot.facet_chip_locks={};slot.selected_item_id=nil
      slot.scroll_x=0;slot.scroll_y=0
      if slot.sound_character then slot.sound_character.ranges={};slot.sound_character.kind='all' end
    end
  end
  state.query_input='';state.search_chips={};state.filter_blocks={}
  if state.sound_character then state.sound_character.ranges={};state.sound_character.kind='all' end
  state.search_session_active=false
  state.folder_locked=false;state.metadata_locked=false
  state.facet_chip_locks={}
  state.last_folder_chip_key='';state.last_metadata_chip_key=''
  state.search_suggest_kind=nil;state._search_input_just_changed=false
  state.search_tab_scroll_pending={x=0,y=0}
  if state.layout_profiles then
    state.layout_profiles.recent_searches={}
  end
  model.folder_filter=nil;model.metadata_filter=nil
  model.filters={};model.filter_blocks={};model.query=''
  model.search_active=false;model.selected_item_id=nil
  model.result_sort_array_ref=nil
  require('ui.search.navigation').reset(state,model)
  if model.index and type(model.refresh)=='function' then
    model:refresh('')
  else
    model.results={};model.search_items={};model.base_items={}
    model.total_count=0
  end
  if type(state.save_layout_profiles)=='function' then
    state.save_layout_profiles()
  end
end

function M.select(state, model, id)
  local group = state.search_tabs
  if not group then return nil,'No search tabs' end
  if group.active == id then return M.active(group) end
  local target=nil
  for _,slot in ipairs(group.slots or {}) do if slot.id == id then target=slot;break end end
  if not target then return nil,'Unknown tab' end
  M.capture(state,model)
  local Nav=require('ui.search.navigation')
  Nav.update_view(state,model,M.active(group))
  local previous_id=group.active
  group.active = id
  group.last_regular=id
  state._navigation_restoring=true
  local result,err = M.apply(state,model,target)
  state._navigation_restoring=nil
  if err then group.active=previous_id;return nil,err end
  Nav.restore_tab(state,model,id)
  if state.save_layout_profiles then state.save_layout_profiles() end
  return target
end
function M.cycle(state,model,delta)
  local group=state.search_tabs
  if not group then return nil,'No search tabs' end
  local ordered={}
  for _,slot in ipairs(group.slots) do ordered[#ordered+1]=slot end
  local index=1
  for i,slot in ipairs(ordered) do if slot.id==group.active then index=i break end end
  local target=ordered[((index-1+delta)%#ordered)+1]
  return M.select(state,model,target.id)
end
function M.add(state,model,options)
  local group=state.search_tabs
  if not group then return nil,'No search tabs' end
  -- A Rescan view is permitted one extra temporary slot, so a full 12-tab
  -- search workspace cannot silently prevent the new-file report.
  local maximum=options and options.rescan and 13 or 12
  if #group.slots>=maximum then return nil,'Maximum '..maximum..' search tabs' end
  M.capture(state,model)
  local Nav=require('ui.search.navigation')
  Nav.update_view(state,model,M.active(group))
  local slot=fresh_slot(group.next_id)
  local id=group.next_id
  group.next_id=id+1
  slot.id=id
  group.slots[#group.slots+1]=slot
  group.active=id
  group.last_regular=id
  -- The + button/Ctrl+T starts a clean search workspace, never a clone.
  state._navigation_restoring=true
  local _,err=M.apply(state,model,slot)
  state._navigation_restoring=nil
  if err then return nil,err end
  state.multi_selected={};state.multi_count=0;state.multi_anchor_id=nil
  state.results_keyboard_selected=nil;state.results_keyboard_index=nil
  state.focus_result_row_id=nil;state.focus_result_row_index=nil
  Nav.start_tab(state,model,id,slot)
  Nav.restore_tab(state,model,id)
  if state.save_layout_profiles then state.save_layout_profiles() end
  return slot
end
function M.close(state,model,id)
  local group=state.search_tabs
  if not group then return nil,'No search tabs' end
  M.capture(state,model)
  local index
  for i,slot in ipairs(group.slots) do if slot.id==id then index=i break end end
  if not index then return nil,'Tab not found' end
  local Nav=require('ui.search.navigation')
  Nav.update_view(state,model,M.active(group))
  local is_active=group.active==id
  table.remove(group.slots,index)
  require('ui.database.rescan_new_results').forget(state,id)
  Nav.forget(state,id)
  if #group.slots==0 then
    -- Close the last tab as requested: a truly empty, NEW workspace/identity.
    local new_id=group.next_id
    group.next_id=new_id+1
    local blank=fresh_slot(new_id)
    group.slots[1]=blank
    group.active=new_id
    group.last_regular=new_id
    state._navigation_restoring=true
    local _,err=M.apply(state,model,blank)
    state._navigation_restoring=nil
    if err then return nil,err end
    state.multi_selected={};state.multi_count=0;state.multi_anchor_id=nil
    state.selected_item_id=nil;state.results_keyboard_selected=nil
    state.results_keyboard_index=nil
    state.focus_result_row_id=nil;state.focus_result_row_index=nil
    Nav.start_tab(state,model,new_id,blank)
    Nav.restore_tab(state,model,new_id)
  elseif is_active then
    local next_slot=group.slots[math.min(index,#group.slots)]
    group.active=next_slot.id
    group.last_regular=next_slot.id
    state._navigation_restoring=true
    local _,err=M.apply(state,model,next_slot)
    state._navigation_restoring=nil
    if err then return nil,err end
    Nav.restore_tab(state,model,next_slot.id)
  end
  if state.save_layout_profiles then state.save_layout_profiles() end
  return true
end
function M.rename(group,id,name)
  name=tostring(name or ''):gsub('^%s+',''):gsub('%s+$',''):sub(1,48)
  if name=='' then return nil,'Tab name cannot be empty' end
  for _,slot in ipairs(group.slots or {}) do
    if slot.id==id then slot.name=name;return true end
  end
  return nil,'Tab not found'
end
-- Search tab titles are derived from the current query/folder, never renamed.
local function utf8_middle(str, limit)
  str=tostring(str or '')
  local chars={}
  if utf8 and utf8.codes then
    local ok=pcall(function() for _,cp in utf8.codes(str) do chars[#chars+1]=utf8.char(cp) end end)
    if not ok then chars={} end
  end
  if #chars==0 then for c in str:gmatch('.') do chars[#chars+1]=c end end
  if #chars<=limit then return str end
  local head,tail=math.floor((limit-3)*.57),math.ceil((limit-3)*.43)
  local a,b={},{}
  for i=1,head do a[#a+1]=chars[i] end
  for i=#chars-tail+1,#chars do b[#b+1]=chars[i] end
  return table.concat(a)..'...'..table.concat(b)
end
function M.label_for(slot,state,model)
  if not slot then return 'New Search Tab' end
  if require('ui.database.rescan_new_results').has(state,slot.id) then return 'New from Rescan' end
  local active=state and state.search_tabs and state.search_tabs.active==slot.id
  local blocks=(active and state.filter_blocks) or slot.filter_blocks or {}
  local searches,folders,metas,collections={},{},{},{}
  local project_root=false
  local seen={}
  local function add(list,text)
    text=tostring(text or ''):gsub('^%s+',''):gsub('%s+$','')
    if text~='' and not seen[text:lower()] then list[#list+1]=text;seen[text:lower()]=true end
  end
  for _,b in ipairs(blocks) do
    if b.kind=='search' then add(searches,b.text or b.value)
    elseif b.kind=='project' then project_root=true
    elseif b.kind=='folder' then
      local folder=tostring(b.path or '')
      local aliases=state and state.folder_aliases
      add(folders,b.unreal_only and ('Unreal: '..(b.label or 'All Assets')) or
        (aliases and aliases[folder]) or folder:match('[^/\\]+$') or folder)
    elseif b.kind=='metadata' or b.kind=='facet' then
      add(metas,b.value or b.text)
    elseif b.kind=='collection' then
      local group=state and state.layout_profiles and state.layout_profiles.collections
      for _,c in ipairs(group and group.slots or {}) do
        if c.id==b.collection_id then add(collections,c.name);break end
      end
    end
  end
  -- Chips represent the text query if a restored/legacy workspace has no blocks.
  local chips=(active and state.search_chips) or slot.search_chips or {}
  if #searches==0 then for _,chip in ipairs(chips) do add(searches,chip.text) end end
  if #searches>0 then return utf8_middle(table.concat(searches,' '),24) end
  local folder=(active and model and model.folder_filter) or slot.folder_filter
  if folder and folder~='' then
    local aliases=state and state.folder_aliases
    add(folders,(aliases and aliases[folder]) or tostring(folder):match('[^/\\]+$') or folder)
  end
  if #folders>0 then return utf8_middle(table.concat(folders,' '),24) end
  local meta=(active and model and model.metadata_filter) or slot.metadata_filter
  if meta and #metas==0 then add(metas,meta.value) end
  if #metas>0 then return utf8_middle(table.concat(metas,' '),24) end
  if #collections>0 then return utf8_middle(table.concat(collections,' '),24) end
  if project_root then return 'Current Project' end
  return 'New Search Tab'
end
function M.draw(ctx,state,model)
  local r=reaper
  local group=state.search_tabs
  if not group then return end
  local requested,close_id,add_new
  local syncing=(tonumber(state._native_tab_resync) or 0)>0
  -- ReaImGui can natively select a tab on a right-click before its context
  -- menu opens. Ignore that selection, including the release frame.
  local right_mouse=false
  for _,api in ipairs({'ImGui_IsMouseDown','ImGui_IsMouseClicked','ImGui_IsMouseReleased'}) do
    if type(r[api])=='function' and r[api](ctx,1) then right_mouse=true end
  end
  local context_popup_open=false
  local tab_font=false
  if state.theme and type(state.theme.PushFont)=='function' then
    tab_font=pcall(state.theme.PushFont,ctx,1.18,'topbar')
  end
  local tab_padding=false
  if type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_StyleVar_FramePadding)=='function' then
    tab_padding=pcall(r.ImGui_PushStyleVar,ctx,r.ImGui_StyleVar_FramePadding(),13,8)
  end
  if type(r.ImGui_BeginTabBar)=='function' and type(r.ImGui_BeginTabItem)=='function' and
      type(r.ImGui_EndTabBar)=='function' and type(r.ImGui_EndTabItem)=='function' then
    if r.ImGui_BeginTabBar(ctx,'##jkk_search_result_tabs') then
      local force_selected=syncing or right_mouse or
        (state._last_native_tab_id~=nil and state._last_native_tab_id~=group.active)
      for _,slot in ipairs(group.slots) do
        local selected_flag=type(r.ImGui_TabItemFlags_SetSelected)=='function' and r.ImGui_TabItemFlags_SetSelected() or 0
        local flags=(force_selected and slot.id==group.active) and selected_flag or 0
        local title=M.label_for(slot,state,model)
        if state.project_replace_browse and state.search_tabs.active==slot.id then
          title='Replace › '..title
        end
        local label=title..'###search_slot_'..tostring(slot.id)
        local visible=r.ImGui_BeginTabItem(ctx,label,nil,flags)
        if visible then
          if not force_selected and slot.id~=group.active then requested=slot.id end
          r.ImGui_EndTabItem(ctx)
        end
        if type(r.ImGui_BeginPopupContextItem)=='function' and
          r.ImGui_BeginPopupContextItem(ctx,'##jkk_slot_popup_'..slot.id) then
          context_popup_open=true
          requested=nil -- only menu commands may change an inactive tab
          if r.ImGui_Selectable(ctx,':: Close tab') then close_id=slot.id end
          r.ImGui_EndPopup(ctx)
        end
      end
      if type(r.ImGui_TabItemButton)=='function' then
        local trailing=type(r.ImGui_TabItemFlags_Trailing)=='function' and r.ImGui_TabItemFlags_Trailing() or 0
        if r.ImGui_TabItemButton(ctx,'+##new_search_tab',trailing) then add_new=true end
      end
      r.ImGui_EndTabBar(ctx)
    end
    if type(r.ImGui_TabItemButton)~='function' and r.ImGui_SmallButton(ctx,'+ Add tab') then add_new=true end
  else
    for _,slot in ipairs(group.slots) do
      if slot.id~=group.slots[1].id then r.ImGui_SameLine(ctx) end
      local title=M.label_for(slot,state,model)
      if state.project_replace_browse and state.search_tabs.active==slot.id then title='Replace › '..title end
      if r.ImGui_SmallButton(ctx,title..'##slot_'..slot.id) then requested=slot.id end
    end
    r.ImGui_SameLine(ctx)
    if r.ImGui_SmallButton(ctx,'+##add_slot') then add_new=true end
  end
  -- Mutate the active search workspace only AFTER all tab/style stacks end.
  if tab_padding then r.ImGui_PopStyleVar(ctx,1) end
  if tab_font then pcall(state.theme.PopFont,ctx) end
  if context_popup_open or right_mouse then
    -- Reset the native selected tab to the saved active workspace on the
    -- following frames; never switch a workspace just to open its menu.
    requested=nil
    state._native_tab_resync=2
  elseif syncing then
    state._native_tab_resync=state._native_tab_resync-1
  end
  state._last_native_tab_id=group.active
  if requested then local _,err=M.select(state,model,requested);if err then state.notice=err end;state._native_tab_resync=1 end
  if close_id then local _,err=M.close(state,model,close_id);if err then state.notice=err end;state._native_tab_resync=2 end
  if add_new then local _,err=M.add(state,model);if err then state.notice=err end;state._native_tab_resync=2 end
end
return M
