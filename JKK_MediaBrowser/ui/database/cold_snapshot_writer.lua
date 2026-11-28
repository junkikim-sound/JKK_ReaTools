-- @noindex
-- Phase 5: publish a Cold Start snapshot AFTER JKK becomes usable.
-- One small coroutine slice per defer frame; no synchronous startup writes.
local Snapshot=require('storage.cold_snapshot')
local M={}
local function clock()
  return reaper and type(reaper.time_precise)=='function' and reaper.time_precise() or os.clock()
end
function M.tick(model)
  if not model then return end
  local pending=model._cold_snapshot_pending
  if pending and not model._cold_snapshot_writer then
    -- A new index supersedes an older pending writer. Old temp files are
    -- disposable, and the last completed snapshot remains valid.
    local task={source=pending,slice_started=clock()}
    task.co=coroutine.create(function()
      local function checkpoint()
        if clock()-task.slice_started>=task.frame_budget then coroutine.yield() end
      end
      -- Always fingerprint after index construction, not before the first
      -- uncached startup. Also reject a database changed while rebuilding.
      local current,why=Snapshot.signature(pending.selected,pending.search_columns,
        pending.script_dir,checkpoint,pending.unified)
      if not current then return nil,why end
      if pending.signature and pending.signature~=current then
        return nil,'Database changed during indexing; snapshot not published'
      end
      return Snapshot.save(pending.path,current,pending.root,checkpoint)
    end)
    model._cold_snapshot_writer=task
    model._cold_snapshot_pending=nil
  end
  local task=model._cold_snapshot_writer
  if not task then return end
  -- A cold-cache write can allocate millions of tiny temporary objects.
  -- Stop automatic GC *only during this small coroutine slice* and restart
  -- it before drawing the next UI frame. This avoids repeated whole-heap
  -- GC work inside the encoder without suppressing UI-frame collection.
  local r=rawget(_G,'reaper')
  local play_state=(r and type(r.GetPlayState)=='function') and r.GetPlayState() or 0
  task.frame_budget=(play_state~=0) and 0.003 or 0.007
  task.slice_started=clock()
  local was_running=collectgarbage('isrunning')
  if was_running then collectgarbage('stop') end
  local ok=coroutine.resume(task.co)
  if was_running then collectgarbage('restart') end
  if ok and coroutine.status(task.co)~='dead' then return end
  model._cold_snapshot_writer=nil
end
return M
