-- @noindex
-- Per-tab search navigation, volatile for the lifetime of the REAPER process.
-- Stores query/filter snapshots, NEVER copies result arrays or MediaDB rows.
-- History is kept out of layout_presets.lua and deleted on REAPER shutdown.
local M={}
local SECTION='JKK_MediaBrowser_SearchNavigation_v1'
local KEY_PREFIX='history_tab_'
local LIMIT=30 -- 12 tabs * 30 states = at most 360 search states
M.LIMIT=LIMIT
local function copy(value,depth)
  depth=depth or 0
  if type(value)~='table' or depth>=11 then return value end
  local result={}
  for k,v in pairs(value) do
    if (type(k)=='string' or type(k)=='number') and
        (type(v)=='string' or type(v)=='number' or type(v)=='boolean' or type(v)=='table') then
      result[k]=copy(v,depth+1)
    end
  end
  return result
end
local function encode(value,depth)
  depth=depth or 0
  if depth>=12 then return 'nil' end
  local kind=type(value)
  if kind=='string' then return string.format('%q',value) end
  if kind=='number' then
    if value~=value or value==math.huge or value==-math.huge then return 'nil' end
    return tostring(value)
  end
  if kind=='boolean' then return tostring(value) end
  if kind~='table' then return 'nil' end
  local parts={'{'}
  local keys={}
  for k in pairs(value) do if type(k)=='number' or type(k)=='string' then keys[#keys+1]=k end end
  table.sort(keys,function(a,b) return tostring(a)<tostring(b) end)
  for _,k in ipairs(keys) do
    parts[#parts+1]='['..encode(k,depth+1)..']='..encode(value[k],depth+1)..','
  end
  parts[#parts+1]='}'
  return table.concat(parts)
end
local function snapshot(state,model,slot)
  slot=slot or (state.search_tabs and require('ui.search.tabs').active(state.search_tabs))
  return {
    query_input=state.query_input or '',
    search_chips=copy(state.search_chips or {}),
    filter_blocks=copy(state.filter_blocks or {}),
    search_session_active=state.search_session_active==true,
    folder_filter=model.folder_filter,
    metadata_filter=copy(model.metadata_filter),
    facet_filters=copy(model.filters or {}),
    folder_locked=state.folder_locked==true,
    metadata_locked=state.metadata_locked==true,
    facet_chip_locks=copy(state.facet_chip_locks or {}),
    default_filter_op=state.default_filter_op or 'and',
    lock_new_filters=state.lock_new_filters==true,
    selected_item_id=model.selected_item_id,
    multi_selected=copy(state.multi_selected or {}),
    multi_count=state.multi_count or 0,
    multi_anchor_id=state.multi_anchor_id,
    results_keyboard_selected=state.results_keyboard_selected,
    results_keyboard_index=state.results_keyboard_index,
    result_sort=copy(model.result_sort),
    sound_character=copy(state.sound_character),
    scroll_x=slot and slot.scroll_x or 0,
    scroll_y=slot and slot.scroll_y or 0,
  }
end
M.snapshot=snapshot
-- Only the FILTER/QUERY portion creates history entries. Selection, sort and
-- scrolling update the existing entry so Back restores the exact last view.
local function query_signature(s)
  return encode({search_chips=s.search_chips,filter_blocks=s.filter_blocks,
    character_ranges=s.sound_character and s.sound_character.ranges,
    character_kind=s.sound_character and s.sound_character.kind,
    character_kind_op=s.sound_character and s.sound_character.kind_op,
    character_kind_locked=s.sound_character and s.sound_character.kind_locked,
    character_unknown=s.sound_character and s.sound_character.include_unknown,
    search_session_active=s.search_session_active,folder_filter=s.folder_filter,
    metadata_filter=s.metadata_filter,facet_filters=s.facet_filters,
    folder_locked=s.folder_locked,metadata_locked=s.metadata_locked,
    facet_chip_locks=s.facet_chip_locks})
end
local function active_id(state)
  return state.search_tabs and state.search_tabs.active
end
local function container(state)
  if not state.search_navigation then state.search_navigation={tabs={},dirty=false,dirty_tabs={}} end
  return state.search_navigation
end
local function tab_for(state,id,initial)
  if not id then return nil end
  local nav=container(state)
  local tab=nav.tabs[id]
  if not tab then
    tab={entries={initial or {}},position=1}
    nav.tabs[id]=tab
    nav.dirty=true
    nav.dirty_tabs[id]=true
  end
  return tab
end
local function mark(state)
  local nav=container(state)
  nav.dirty=true
  local id=active_id(state)
  if id then nav.dirty_tabs[id]=true end
end
function M.start_tab(state,model,id,slot)
  if not id then return end
  -- Adding/cloning a tab must NOT clone its source tab's Back/Forward stack.
  local initial
  if id==active_id(state) then initial=snapshot(state,model,slot)
  else
    initial={query_input=slot and slot.query_input or '',
      search_chips=copy(slot and slot.search_chips or {}),
      filter_blocks=copy(slot and slot.filter_blocks or {}),
      search_session_active=slot and slot.search_session_active==true,
      folder_filter=slot and slot.folder_filter,
      metadata_filter=copy(slot and slot.metadata_filter),
      facet_filters=copy(slot and slot.facet_filters or {}),
      folder_locked=slot and slot.folder_locked==true,
      metadata_locked=slot and slot.metadata_locked==true,
      facet_chip_locks=copy(slot and slot.facet_chip_locks or {}),
      sound_character=copy(slot and slot.sound_character),
      scroll_x=slot and slot.scroll_x or 0,scroll_y=slot and slot.scroll_y or 0,
      selected_item_id=slot and slot.selected_item_id}
  end
  tab_for(state,id,initial)
end
function M.forget(state,id)
  local nav=container(state)
  if nav.tabs[id] then
    nav.tabs[id]=nil;nav.dirty=true;nav.dirty_tabs[id]=true
  end
end
function M.reset(state,model)
  local nav=container(state)
  for id in pairs(nav.tabs) do nav.dirty_tabs[id]=true end
  nav.tabs={}
  nav.dirty=true
  M.start_tab(state,model,active_id(state))
end
function M.observe(state,model)
  if state._navigation_restoring or not active_id(state) then return end
  local now=snapshot(state,model)
  local tab=tab_for(state,active_id(state),now)
  local old=tab.entries[tab.position]
  if not old then tab.entries={now};tab.position=1;mark(state);return end
  if query_signature(now)~=query_signature(old) then
    -- A new search invalidates all forward history, just like a web browser.
    for i=#tab.entries,tab.position+1,-1 do tab.entries[i]=nil end
    tab.entries[#tab.entries+1]=now
    if #tab.entries>LIMIT then table.remove(tab.entries,1) end
    tab.position=#tab.entries
  else
    tab.entries[tab.position]=now
  end
  mark(state)
end
-- Called when the result table has finished laying out/scrolling each frame.
-- Keep it O(1) for normal browsing: only view fields are updated here.
function M.update_view(state,model,slot)
  if state._navigation_restoring then return end
  local tab=container(state).tabs[active_id(state)]
  if not tab then return end
  local entry=tab.entries[tab.position]
  if not entry then return end
  local x,y=slot and slot.scroll_x or 0,slot and slot.scroll_y or 0
  local selected=model.selected_item_id
  local sort=model.result_sort
  local sort_changed=(sort and (not entry.result_sort or entry.result_sort.id~=sort.id
     or entry.result_sort.descending~=sort.descending))
      or (not sort and entry.result_sort~=nil)
  local nav=container(state)
  local selection_changed=nav._view_selection_ref~=state.multi_selected
    or nav._view_count~=(state.multi_count or 0)
    or nav._view_anchor~=state.multi_anchor_id
  if entry.scroll_x~=x or entry.scroll_y~=y or entry.selected_item_id~=selected
      or entry.results_keyboard_selected~=state.results_keyboard_selected
      or entry.results_keyboard_index~=state.results_keyboard_index
      or selection_changed or entry.multi_count~=(state.multi_count or 0)
      or entry.multi_anchor_id~=state.multi_anchor_id
      or entry.query_input~=state.query_input or entry.default_filter_op~=state.default_filter_op
      or entry.lock_new_filters~=(state.lock_new_filters==true) or sort_changed then
    entry.scroll_x=x;entry.scroll_y=y;entry.selected_item_id=selected
    entry.results_keyboard_selected=state.results_keyboard_selected
    entry.results_keyboard_index=state.results_keyboard_index
    entry.multi_anchor_id=state.multi_anchor_id
    if selection_changed or entry.multi_count~=(state.multi_count or 0) then
      entry.multi_selected=copy(state.multi_selected or {})
      entry.multi_count=state.multi_count or 0
    end
    entry.query_input=state.query_input or ''
    entry.default_filter_op=state.default_filter_op or 'and'
    entry.lock_new_filters=state.lock_new_filters==true
    entry.result_sort=copy(sort)
    mark(state)
  end
  nav._view_selection_ref=state.multi_selected
  nav._view_count=state.multi_count or 0
  nav._view_anchor=state.multi_anchor_id
end
function M.can_back(state)
  local nav=state.search_navigation
  local tab=nav and nav.tabs[active_id(state)]
  return tab~=nil and tab.position>1
end
function M.can_forward(state)
  local nav=state.search_navigation
  local tab=nav and nav.tabs[active_id(state)]
  return tab~=nil and tab.position<#tab.entries
end
local function apply_entry(state,model,entry)
  local Tabs=require('ui.search.tabs')
  local slot=Tabs.active(state.search_tabs)
  if not slot then return nil,'No active tab' end
  for _,name in ipairs({'query_input','search_chips','filter_blocks','search_session_active',
      'folder_filter','metadata_filter','facet_filters','folder_locked','metadata_locked',
      'facet_chip_locks','selected_item_id','scroll_x','scroll_y','sound_character'}) do
    slot[name]=copy(entry[name])
  end
  state._navigation_restoring=true
  local ok,result,err=pcall(Tabs.apply,state,model,slot)
  state._navigation_restoring=nil
  if not ok then return nil,tostring(result) end
  if not result then return nil,err end
  state.default_filter_op=entry.default_filter_op or 'and'
  state.lock_new_filters=entry.lock_new_filters==true
  if state.layout_profiles and state.layout_profiles.filter_defaults then
    state.layout_profiles.filter_defaults.lock_new=state.lock_new_filters
  end
  M.restore_view(state,model,entry)
  return true
end
function M.restore_view(state,model,entry,published)
  if not entry then return end
  if not published then
    state.search_navigation_sort_override=copy(entry.result_sort) or false
    state.search_navigation_sort_grace=true
    model.result_sort=copy(entry.result_sort)
    model.result_sort_array_ref=nil
    local work=model.result_work_status and model:result_work_status()
    if work and work.state=='running' then
      model:after_result_publish(function() M.restore_view(state,model,entry,true) end)
      return
    end
  end
  -- Only retain selections still present in the newly evaluated results.
  local wanted={}
  local remaining=0
  local function want(id)
    if id~=nil and not wanted[id] then wanted[id]=true;remaining=remaining+1 end
  end
  want(entry.selected_item_id)
  want(entry.multi_anchor_id)
  want(entry.results_keyboard_selected)
  for id,yes in pairs(entry.multi_selected or {}) do if yes then want(id) end end
  local visible={}
  if remaining>0 then
    for id in pairs(wanted) do
      if model:result_contains(id) then visible[id]=true end
    end
  end
  local chosen={}
  local count,single=0,nil
  for id,yes in pairs(entry.multi_selected or {}) do
    if yes and visible[id] then chosen[id]=true;count=count+1;single=id end
  end
  local id=entry.selected_item_id
  if not visible[id] then id=nil end
  if count==0 and id then chosen[id]=true;count=1;single=id end
  state.multi_selected=chosen
  state.multi_count=count
  container(state)._view_selection_ref=nil
  state.multi_anchor_id=visible[entry.multi_anchor_id] and entry.multi_anchor_id or nil
  state.selected_item_id=count==1 and single or id
  model:select_item(state.selected_item_id)
  state.results_keyboard_selected=visible[entry.results_keyboard_selected]
    and entry.results_keyboard_selected or state.selected_item_id
  state.results_keyboard_index=entry.results_keyboard_index
  state._keyboard_results_ref=nil
  state._validated_results_ref=model.results
  state._validated_selection_ref=chosen
  state.focus_result_row_id=nil -- restoring scroll must not trigger auto-scrolling
  state.focus_result_row_index=nil
  state.suppress_initial_autoplay=true
  state.search_tab_scroll_pending={x=entry.scroll_x or 0,y=entry.scroll_y or 0}
  -- This override keeps result order independent of the native table's last
  -- clicked sort. A new header click releases it (see panel_center.lua).
end
function M.restore_tab(state,model,id)
  local tab=container(state).tabs[id]
  if not tab then
    M.start_tab(state,model,id)
    return
  end
  M.restore_view(state,model,tab.entries[tab.position])
end
local function move(state,model,delta)
  local nav=container(state)
  local tab=nav.tabs[active_id(state)]
  if not tab then return false end
  local target=tab.position+delta
  if target<1 or target>#tab.entries then return false end
  tab.position=target
  local ok,err=apply_entry(state,model,tab.entries[target])
  if not ok then
    tab.position=target-delta
    apply_entry(state,model,tab.entries[tab.position])
    return nil,err
  end
  mark(state)
  return true
end
function M.back(state,model) return move(state,model,-1) end
function M.forward(state,model) return move(state,model,1) end
function M.load(state,model,r)
  r=r or reaper
  local nav=container(state)
  -- Session.restore may have called Chips.apply before history initialization.
  -- Reconcile against saved tab identities, never retain those temporary keys.
  nav.tabs={}
  nav.dirty_tabs={}
  nav.dirty=false
  if type(r.GetExtState)=='function' then
    for _,slot in ipairs(state.search_tabs and state.search_tabs.slots or {}) do
      local raw=r.GetExtState(SECTION,KEY_PREFIX..slot.id) or ''
      if #raw>0 and #raw<8*1024*1024 then
        local chunk=load('return '..raw,'=JKK search history','t',{})
        if chunk then
          local ok,saved=pcall(chunk)
          if ok and type(saved)=='table' and type(saved.entries)=='table' and
              #saved.entries>0 and #saved.entries<=LIMIT then
            local valid=true
            for _,entry in ipairs(saved.entries) do
              if type(entry)~='table' or type(entry.filter_blocks)~='table' then valid=false;break end
            end
            if valid then
              nav.tabs[slot.id]={entries=saved.entries,
                position=math.max(1,math.min(#saved.entries,math.floor(tonumber(saved.position) or 1)))}
            end
          end
        end
      end
    end
  end
  for _,slot in ipairs(state.search_tabs and state.search_tabs.slots or {}) do
    M.start_tab(state,model,slot.id,slot)
  end
  -- Disk-backed session is authoritative for the currently displayed state.
  -- Scripts can stop between a Session checkpoint and ExtState's debounce.
  local current=nav.tabs[active_id(state)]
  if current then
    local live=snapshot(state,model)
    if query_signature(live)==query_signature(current.entries[current.position]) then
      -- Session.snapshot does not store multi-selection or result scrolling.
      -- Preserve the more complete view from volatile REAPER session history.
      M.restore_view(state,model,current.entries[current.position])
    else
      M.observe(state,model)
    end
  end
end
function M.persist(state,r,force)
  local nav=state.search_navigation
  if not nav or not nav.dirty then return end
  r=r or reaper
  if type(r.SetExtState)~='function' then return end
  local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  if not force and now-(nav.last_write or -1e9)<2 then return end
  -- Save only the tabs whose state changed. A scroll operation should not
  -- serialize the other 11 tabs and their histories on the GUI thread.
  for id in pairs(nav.dirty_tabs) do
    local key=KEY_PREFIX..id
    local tab=nav.tabs[id]
    if tab then
      r.SetExtState(SECTION,key,encode(tab),false)
    elseif type(r.DeleteExtState)=='function' then
      r.DeleteExtState(SECTION,key,false)
    else
      r.SetExtState(SECTION,key,'',false)
    end
    nav.dirty_tabs[id]=nil
  end
  nav.last_write=now
  nav.dirty=false
end
return M
