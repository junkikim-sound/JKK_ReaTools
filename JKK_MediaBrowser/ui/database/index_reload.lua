-- @noindex
-- Cooperative UI index refresh. Reads ONLY JKK-owned databases.
-- Parser, index and facet builders yield at bounded checkpoints so a large
-- rescan/import can finish without a single blocking reload call.
local SearchTabs=require('ui.search.tabs')
local M={}
local function clock()
  return (reaper and type(reaper.time_precise)=='function') and reaper.time_precise() or os.clock()
end
function M.start(state,model,opts)
  opts=opts or {}
  if state.db_index_reload_task then return nil,'An index reload is already in progress' end
  if not model then return nil,'No browser model available' end
  local tab= (model.index and not opts.discard_search) and SearchTabs.capture(state,model) or nil
  -- The live scroll of the results table right now: a reload of the SAME
  -- search (metadata edit, Rescan) must not move the view. The tab slot's
  -- saved scroll is only updated on tab switches and can be stale (top).
  local live=state._results_last_scroll
  local keep_scroll=tab and not opts.clear_search and live and {x=live.x or 0,y=live.y or 0} or nil
  local task={mode=opts.mode or 'reload',started=clock(),stage='Preparing index',
    status='Preparing browser index...',on_finish=opts.on_finish,
    original_filename=model.options.startup_database_filename,
    original_mode=model.options.startup_database_mode,
    original_checkpoint=model._reload_checkpoint}
  task.co=coroutine.create(function()
    model._reload_checkpoint=function()
      local now=clock()
      if now-(task.slice_started or now)>=0.005 then
        task.stage=model._reload_stage or 'Reloading browser index'
        task.status=task.stage..'...'
        coroutine.yield()
      end
    end
    if opts.select_filename then
      model.options.startup_database_filename=opts.select_filename
      model.options.startup_database_mode='single'
    end
    local result,err
    if task.mode=='initialize' then result,err=model:initialize()
    else result,err=model:reload(opts) end
    if not result then return false,err end
    if opts.clear_search then
      SearchTabs.clear_after_rescan(state,model)
    end
    if tab then
      task.status='Restoring search tabs...'
      local _,restore_error=SearchTabs.apply(state,model,tab,false)
      if restore_error then return false,restore_error end
      if keep_scroll then state.search_tab_scroll_pending=keep_scroll end
    end
    return true
  end)
  state.db_index_reload_task=task
  return task
end
function M.tick(state,model)
  local task=state.db_index_reload_task
  if not task then return end
  task.slice_started=clock()
  pcall(function() require('storage.cold_snapshot').suspend_gc_if_restoring() end)
  local resumed,success,err=coroutine.resume(task.co)
  if not resumed then err=tostring(success);success=false end
  if resumed and coroutine.status(task.co)~='dead' then return end
  state.db_index_reload_task=nil
  model.options.startup_database_filename=task.original_filename
  model.options.startup_database_mode=task.original_mode
  model._reload_checkpoint=task.original_checkpoint;model._reload_stage=nil
  pcall(function() require('storage.cold_snapshot').resume_gc_if_suspended() end)
  if not success then
    task.status='Index reload failed: '..tostring(err)
  else
    task.status='Browser index refreshed.'
  end
  if type(task.on_finish)=='function' then
    local ok,why=pcall(task.on_finish,success,err,task.status)
    if not ok then state.notice='Index completion callback failed: '..tostring(why) end
  elseif not success then state.notice=task.status end
end
return M
