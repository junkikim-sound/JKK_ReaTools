-- @noindex
-- Session-only results view for paths first registered by the latest Rescan.
-- Source DBs, the search index, saved filters and per-tab history are not
-- modified. This list is discarded on a new REAPER session or real search.
local Indexer=require('database.search.indexer')
local M={}
local function key(path) return Indexer.normalize_path(path,true) end
function M.has(state,id)
  return state and state._rescan_new_tabs and state._rescan_new_tabs[id]~=nil or false
end
function M.active_count(state)
  local id=state and state.search_tabs and state.search_tabs.active
  local view=id and state._rescan_new_tabs and state._rescan_new_tabs[id]
  return view and view.count or nil
end
function M.forget(state,id)
  if state._rescan_new_tabs then state._rescan_new_tabs[id]=nil end
  if state.search_tabs and state.search_tabs.active==id then
    state._rescan_result_banner=nil
  end
end
function M.dismiss_active(state)
  local id=state and state.search_tabs and state.search_tabs.active
  if id and M.has(state,id) then
    -- Once a real query replaces this temporary list, the tab becomes an
    -- ordinary persistent workspace rather than vanishing next REAPER run.
    for _,slot in ipairs(state.search_tabs.slots or {}) do
      if slot.id==id then slot.rescan_transient=nil;break end
    end
    M.forget(state,id)
  end
end
function M.apply(state,model,id)
  local view=state._rescan_new_tabs and state._rescan_new_tabs[id]
  if not view then return nil end
  local results={}
  local matched={}
  if model.engine=='sqlite' then
    -- Look up each new path (few) instead of walking every library row.
    for path in pairs(view.paths) do
      for _,item in ipairs(model.index.path_to_items[path] or {}) do
        if not matched[path] then results[#results+1]=item;matched[path]=true end
      end
    end
    local order=model.sqlite and model.sqlite.order or {}
    table.sort(results,function(a,b)
      local oa,ob=order[a.library_id] or 0,order[b.library_id] or 0
      if oa~=ob then return oa<ob end
      return (a.seq or 0)<(b.seq or 0)
    end)
  end
  -- Process index order once, not O(new_entries * entire_database).
  for _,item in ipairs(model.engine~='sqlite' and model.index and model.index.items or {}) do
    local path=key(item.path)
    if view.paths[path] and not matched[path] then
      results[#results+1]=item
      matched[path]=true
    end
  end
  view.count=#results
  model.results=results
  model.base_items=results
  model.search_items=results
  model.total_count=#results
  model.search_active=true
  model.search_elapsed_ms=0
  model.last_error=nil
  model.selected_item_id=nil
  model.result_sort_array_ref=nil
  model.status=string.format('%d newly registered files from latest Rescan',#results)
  state._rescan_result_banner=#results
  state.suppress_initial_autoplay=true
  return results
end
function M.show(state,model,new_paths)
  if not (model and model.index and type(new_paths)=='table') then
    return nil,'No completed scan results'
  end
  local SearchTabs=require('ui.search.tabs')
  local slot,err
  -- Reuse an earlier session-only Rescan tab when a second Rescan finishes.
  -- Otherwise repeated scans would accumulate empty temporary workspaces.
  for _,candidate in ipairs(state.search_tabs and state.search_tabs.slots or {}) do
    if candidate.rescan_transient==true then
      slot,err=SearchTabs.select(state,model,candidate.id)
      break
    end
  end
  if not slot then
    slot,err=SearchTabs.add(state,model,{rescan=true})
    if not slot then return nil,err end
  end
  slot.rescan_transient=true
  local paths={}
  for _,path in ipairs(new_paths) do paths[key(path)]=true end
  state._rescan_new_tabs=state._rescan_new_tabs or {}
  state._rescan_new_tabs[slot.id]={paths=paths,count=0}
  local results=M.apply(state,model,slot.id)
  if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
  return results
end
return M
