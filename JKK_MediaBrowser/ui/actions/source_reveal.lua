-- @noindex
-- One-shot REAPER -> JKK source navigation. Called only by the REAPER Action.
local Tabs=require('ui.search.tabs')
local Chips=require('ui.search.chips')
local Indexer=require('database.search.indexer')
local M={}

local function key(path)
  return Indexer.normalize_path(path,package.config:sub(1,1)=='\\')
end
local function parent_folder(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$')
end

function M.open(state,model,payload)
  if type(payload)~='table' or type(payload.path)~='string' or payload.path=='' then
    return nil,'The REAPER action did not provide a source path.'
  end
  if not model.index or not model.index.path_to_items then
    return nil,'JKK database index is not ready.'
  end
  local matches=model.index.path_to_items[key(payload.path)]
  -- Route strictly by source ownership, not the active folder tab or an
  -- identically-named copy under Current Project. An exact Library index
  -- match always wins. Project is an EXPLICIT fallback only.
  local library_source=matches and matches[1] or nil
  local project_source=(not library_source) and model.project_items_by_path
    and model.project_items_by_path[key(payload.path)] or nil
  local target_source=library_source or project_source
  local use_project=library_source==nil and project_source~=nil
  if not target_source then
    -- Project recordings/renders need not be registered in MediaDB, and
    -- Project browsing is deliberately lazy when the folder is collapsed.
    -- Keep the one-shot Action queued until a bounded catalog scan finishes.
    if (state.layout_profiles or {}).show_project_folder~=false
        and model.index and type(reaper)=='table'
        and type(reaper.CountMediaItems)=='function' then
      local tracker=state._project_tracker
      if not payload._wait_for_project then
        payload._wait_for_project=true
        state._source_reveal_request=payload
        require('ui.project.current_project').invalidate(state)
        return true
      end
      if tracker and (tracker.pending or tracker.scan) then
        state._source_reveal_request=payload
        return true
      end
    end
    return nil,'Source is not indexed in JKK or the current Project: '..payload.path
  end
  local folder=parent_folder(target_source.path)
  if not folder then return nil,'Cannot determine the source folder.' end
  -- Reuse the active ordinary workspace. Existing Back history retains its
  -- previous query and selection; never spawn an unbounded sequence of tabs.
  local group=state.search_tabs
  if not group then return nil,'Search workspace is unavailable.' end
  local Nav=require('ui.search.navigation')
  Nav.observe(state,model) -- establish the pre-reveal Back entry
  Nav.update_view(state,model,Tabs.active(group))
  -- An exclusive folder reveal must not retain unrelated locked chips.
  -- The previous filter set survives in the tab's Back history.
  -- A 20k display cap must not make an explicitly requested source vanish.
  -- Give the exact target a one-refresh exception without disabling the cap.
  model.preferred_visible_path=target_source.path
  model.preferred_visible_id=target_source.id
  local results,why=Chips.reveal_folder(state,model,folder,use_project)
  model.preferred_visible_path=nil
  model.preferred_visible_id=nil
  if not results then return nil,'Could not open source folder: '..tostring(why) end
  local function select_revealed()
  local selected
  local candidates=library_source and matches or {project_source}
  for _,candidate in ipairs(candidates) do
    local i
    if model.result_index_of then
      i=model:result_index_of(candidate.id)
    else
      for n,item in ipairs(model.results or {}) do if item.id==candidate.id then i=n;break end end
    end
    if i then selected={item=model.results[i],index=i};break end
  end
  if not selected then
    -- The path is indexed, but the database may have changed during the action.
    return nil,'The original file is indexed but not visible in its source folder.'
  end
  local item=selected.item
  model:select_item(item.id)
  state.selected_item_id=item.id
  state.multi_selected={[item.id]=true}
  state.multi_count=1
  state.multi_anchor_id=item.id
  state._validated_results_ref=model.results
  state._validated_selection_ref=state.multi_selected
  state.results_keyboard_selected=item.id
  state.focus_search_first=false
  state.search_input_active=false
  state.favorite_request_play=nil
  state.restart_preview_item_id=nil
  state.results_keyboard_index=selected.index
  state.focus_result_row_id=item.id
  state.focus_result_row_index=selected.index
  state.pending_folder_reveal=folder
  state._native_tab_resync=2
  -- BottomPanel stages source loading. This one-shot flag ensures the
  -- manual action is not overridden by the user's Auto-Play preference.
  state.suppress_initial_autoplay=true
  state._source_reveal_pending={id=item.id,path=item.path,
    start=tonumber(payload.start),finish=tonumber(payload.finish),
    notice=payload.notice,played=false}
  Tabs.capture(state,model)
  -- Explicit REAPER Action requested this handoff. Attempt native foreground
  -- activation once the browser is drawn, never during ordinary selection.
  state._source_reveal_focus_pending=true
  if state.save_layout_profiles then state.save_layout_profiles() end
  if payload.notice and payload.notice~='' then
    state.notice='Source Reveal: '..payload.notice
  end
  return true
  end
  if model.sqlite and model.sqlite.result_job and model.after_result_publish then
    model:after_result_publish(function()
      local ok, message=select_revealed()
      if not ok then state.notice=message end
    end)
    return true
  end
  return select_revealed()
end
return M
