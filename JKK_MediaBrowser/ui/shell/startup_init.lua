-- @noindex
-- Phase 3: UI-first cooperative startup. No DB parser/index work runs before
-- the first visible ImGui shell. REAPER Lua coroutines are NOT OS threads;
-- callbacks in the parser/index/facet builder bound each frame's work.
local M={}
local function clock()
  return reaper and type(reaper.time_precise)=='function' and reaper.time_precise() or os.clock()
end
-- Production default verified with REAPER transport, UI and audio playback.
local FRAME_BUDGET_SECONDS=0.032
function M.start(state,model)
  if state.startup_task then return nil,'Startup already in progress' end
  local task={stage='Discovering databases',slice_started=clock(),
    previous_checkpoint=model._reload_checkpoint,frame_budget=FRAME_BUDGET_SECONDS}
  task.co=coroutine.create(function()
    model._reload_checkpoint=function()
      task.stage=model._reload_stage or task.stage
      if clock()-task.slice_started>=task.frame_budget then
        coroutine.yield()
      end
    end
    return model:initialize()
  end)
  state.startup_task=task
  return task
end
function M.cancel(state,model)
  local task=state and state.startup_task
  if not task then return false end
  -- Suspended Lua 5.4 coroutines can be explicitly closed after the browser
  -- is dismissed; never resume a partially loaded DB in a later callback.
  if type(coroutine.close)=='function' and coroutine.status(task.co)=='suspended' then
    pcall(coroutine.close,task.co)
  end
  model._reload_checkpoint=task.previous_checkpoint
  model._reload_stage=nil
  state.startup_task=nil
  pcall(function() require('storage.cold_snapshot').resume_gc_if_suspended() end)
  return true
end
function M.tick(state,model)
  local task=state.startup_task
  if not task then return false end
  task.slice_started=clock()
  pcall(function() require('storage.cold_snapshot').suspend_gc_if_restoring() end)
  local resumed,result,err=coroutine.resume(task.co)
  if resumed and coroutine.status(task.co)~='dead' then return false end
  model._reload_checkpoint=task.previous_checkpoint
  model._reload_stage=nil
  state.startup_task=nil
  -- Also unwind the decoder guard if the coroutine died unexpectedly.
  pcall(function() require('storage.cold_snapshot').resume_gc_if_suspended() end)
  if not resumed then
    return true,nil,tostring(result),task
  end
  return true,result,err,task
end
return M
