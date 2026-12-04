-- @noindex
-- JKK Media Browser | opt-in spectrogram cache size policy (Phase 4)
-- Only registered JKKSP02 files. No discovery, source audio, .reapeaks or DB edits.
-- Cooperative inventory and bounded deletion; disabled by default.
local Registry=require('visualizer.cache.cache_registry')
local Manager=require('visualizer.cache.cache_manager')
local Preferences=require('settings.cache_preferences')
local M={}
M.VERSION='1.0.0'
M.DEFAULT_MAX_MIB=Preferences.DEFAULT_MAX_MIB
M.MIN_MIB=Preferences.MIN_MIB
M.MAX_MIB=Preferences.MAX_MIB
M.normalize=Preferences.normalize
M.LOW_WATER_PERCENT=90
M.CHECK_INTERVAL_SEC=120
M.DELETE_PER_TICK=8
local runtime=setmetatable({}, {__mode='k'})
local function number(value,default)
  return tonumber(value) or default
end

function M.settings(state)
  local cache=state and state.layout_profiles and state.layout_profiles.spectrogram_cache
  return M.normalize(cache and cache.policy)
end
local function same_path(a,b)
  return Manager.normalize(a)==Manager.normalize(b)
end
-- Pure, deterministic LRU planning. Uses verified disk sizes and registry's
-- last access times; imported caches have registration timestamps as an
-- approximation. Missing/offline/unsafe/source-offline files are not eligible.
function M.plan(inventory,config,options)
  config=M.normalize(config)
  options=options or {}
  local limit=config.max_mib*1048576
  local current=math.max(0,number(inventory and inventory.bytes,0))
  local plan={limit=limit,current=current,triggered=current>limit,
    target=math.floor(limit*M.LOW_WATER_PERCENT/100),
    entries={},count=0,bytes=0,projected=current,
    protected=0,skipped=0,reclaimable=0}
  if not plan.triggered then return plan end
  local eligible={}
  for _,entry in ipairs(inventory and inventory.entries or {}) do
    local protected=(options.protect_source and same_path(options.protect_source,entry.source))
       or (options.protect_cache and same_path(options.protect_cache,entry.cache))
    if protected then
      plan.protected=plan.protected+1
    elseif entry.status=='READY' and not entry.source_unavailable then
      eligible[#eligible+1]=entry
      plan.reclaimable=plan.reclaimable+(number(entry.size,0))
    else
      plan.skipped=plan.skipped+1
    end
  end
  table.sort(eligible,function(a,b)
    local at=number(a.last_used,0)
    local bt=number(b.last_used,0)
    if at~=bt then return at<bt end
    return Manager.normalize(a.cache)<Manager.normalize(b.cache)
  end)
  local remaining=current
  for _,entry in ipairs(eligible) do
    if remaining<=plan.target then break end
    plan.entries[#plan.entries+1]={cache=entry.cache,source=entry.source,
      size=number(entry.size,0),last_used=number(entry.last_used,0)}
    remaining=remaining-number(entry.size,0)
    plan.bytes=plan.bytes+number(entry.size,0)
  end
  plan.count=#plan.entries
  plan.projected=math.max(0,remaining)
  return plan
end
local function job_state(state)
  local t=runtime[state]
  if not t then
    t={last_revision=-1,last_check=-1,job=nil,notice='Automatic cleanup has not run.',
      completed=nil}
    runtime[state]=t
  end
  return t
end
function M.status(state)
  if not state then return nil end
  local t=job_state(state)
  local job=t.job
  return {notice=t.notice,active=job~=nil,phase=job and job.phase,
    completed=t.completed,manual=job and job.manual,
    progress=job and job.deleted or 0,
    total=job and job.plan and job.plan.count or 0}
end
function M.cancel(state)
  local t=job_state(state)
  if not t.job then return false end
  t.notice=string.format('Cache cleanup stopped by user. Deleted %d cache(s) so far.',t.job.deleted or 0)
  t.completed={deleted=t.job.deleted or 0,failed=t.job.failed or 0,
    skipped=t.job.skipped or 0,cancelled=true}
  t.job=nil
  return true
end
function M.request_manual(state)
  if not state then return false,'Missing browser state' end
  local t=job_state(state)
  if t.job then return false,'Cleanup is already running' end
  t.job={manual=true,phase='pending',deleted=0,failed=0,skipped=0,details={}}
  t.notice='Manual cleanup queued: validating the registry and cache owners again.'
  return true
end
local function busy(state,manual)
  -- The policy must never compete with cache generation/rescan or a separate
  -- file-management task, and auto mode never runs with Settings visible.
  local db=state.db_int
  if state.db_edit_cache_queue or state.db_edit_rescan_task or state.db_edit_path_task
    or state.db_update_task or state.db_index_reload_task or state.db_update_queue
    or (db and (db.transfer or db.queue))
    or (state.visualizer and state.visualizer.spectrogram
       and not state.visualizer.spectrogram.complete) then return true end
  if not manual and state.settings_window_open then return true end
  local s=state._cache_settings_tab
  if s and s.maintenance then return true end
  if s and s.preview_load then return true end
  if s and s.pending then return true end
  if s and s.scan and not s.scan.done then return true end
  return false
end
M.busy=busy
local function finish(t,job,now)
  t.last_check=now
  t.completed={deleted=job.deleted,skipped=job.skipped,failed=job.failed,
    deleted_paths=job.deleted_paths or {},
    planned=job.plan and job.plan.count or 0,
    before=job.plan and job.plan.current or 0,
    projected=job.plan and job.plan.projected or 0}
  t.notice=string.format('%s cleanup finished: deleted %d, skipped %d, failed %d.',
    job.manual and 'Manual' or 'Automatic',job.deleted,job.skipped,job.failed)
  if job.plan and job.plan.triggered and job.plan.count==0 then
    t.notice='Cache size exceeds the limit, but all candidates are protected, unsafe or offline. No files deleted.'
  end
  t.job=nil
end
function M.report(state)
  local cfg=M.settings(state)
  local status=M.status(state)
  local lines={'JKK SPECTROGRAM CACHE QUOTA POLICY',
    'Automatic enabled: '..tostring(cfg.enabled),
    'Maximum size: '..tostring(cfg.max_mib)..' MiB',
    'Scope: registered, valid JKKSP02 cache files only.',
    'Deletion trigger: over limit; trim target: 90% of limit.',
    'Missing/unsafe/source-offline/current/just-built caches are protected.',
    'Last status: '..tostring(status.notice)}
  local c=status.completed
  if c then
    lines[#lines+1]=string.format('Last run: deleted=%d, skipped=%d, failed=%d',
      c.deleted or 0,c.skipped or 0,c.failed or 0)
    for _,p in ipairs(c.deleted_paths or {}) do lines[#lines+1]='DELETED CACHE: '..p end
  else
    lines[#lines+1]='Last run: none'
  end
  return table.concat(lines,'\n')
end
function M.tick(state)
  if not state or not state.layout_profiles then return end
  local cfg=M.settings(state)
  local t=job_state(state)
  local job=t.job
  local now=os.time()
  if job and not job.manual and not cfg.enabled then
    t.notice='Automatic cleanup disabled. Current job stopped.';t.job=nil;return
  end
  if not job then
    if not cfg.enabled or busy(state,false) then return end
    local revision=type(Registry.save_revision)=='function' and Registry.save_revision() or 0
    if t.last_check>=0 and revision==t.last_revision
       and now-t.last_check<M.CHECK_INTERVAL_SEC then return end
    t.last_revision=revision
    job={manual=false,phase='pending',deleted=0,failed=0,skipped=0,details={}}
    t.job=job
  end
  if busy(state,job.manual) then return end
  if job.phase=='pending' then
    local ok,err=Registry.flush()
    if not ok then
      t.notice='Cache registry could not flush: '..tostring(err)
      t.job=nil;t.last_check=now;return
    end
    local inv,why=Manager.begin_inventory()
    if not inv then
      t.notice='Cache inventory failed: '..tostring(why)
      t.job=nil;t.last_check=now;return
    end
    if (inv.inventory.invalid or 0)>0 then
      t.notice='Automatic deletion blocked: registry has invalid journal lines.'
      t.job=nil;t.last_check=now;return
    end
    job.inventory=inv
    job.phase='inventory'
    t.notice='Checking registered cache files (no deletion yet)...'
  end
  if job.phase=='inventory' then
    Manager.inventory_tick(job.inventory,40)
    if not job.inventory.done then return end
    local opts={protect_source=state.visualizer and state.visualizer.path,
      protect_cache=type(Registry.latest_saved)=='function' and Registry.latest_saved() or nil}
    job.plan=M.plan(job.inventory.inventory,cfg,opts)
    job.phase='cleanup';job.index=1
    if not job.plan.triggered or job.plan.count==0 then
      finish(t,job,now);return
    end
    t.notice=string.format('Cache size over limit: %d eligible LRU cache(s) scheduled.',job.plan.count)
  end
  if job.phase=='cleanup' then
    local targets={}
    local source_in_view=state.visualizer and state.visualizer.path
    local latest=type(Registry.latest_saved)=='function' and Registry.latest_saved() or nil
    local upper=math.min(#job.plan.entries,job.index+M.DELETE_PER_TICK-1)
    for i=job.index,upper do
      local candidate=job.plan.entries[i]
      -- The user may change selection or create a new cache while a multi-
      -- frame cleanup is running. Recheck these dynamic protections.
      if (source_in_view and same_path(source_in_view,candidate.source))
          or (latest and same_path(latest,candidate.cache)) then
        job.skipped=job.skipped+1
      else
        targets[#targets+1]=candidate.cache
      end
    end
    if #targets>0 then
      -- The existing manual deletion backend freshly validates owner header,
      -- registry membership and source availability immediately before remove.
      local result,err=Manager.delete_registered(targets)
      if not result then
        t.notice='Cache cleanup stopped after filesystem/registry error: '..tostring(err)
        t.completed={deleted=job.deleted,failed=job.failed,skipped=job.skipped,error=err}
        t.job=nil;t.last_check=now;return
      end
      job.deleted=job.deleted+result.deleted
      job.deleted_paths=job.deleted_paths or {}
      local gone={}
      for _,p in ipairs(result.deleted_paths or {}) do
        job.deleted_paths[#job.deleted_paths+1]=p
        gone[Manager.normalize(p)]=true
      end
      local sources={}
      for _,candidate in ipairs(job.plan.entries) do
        if gone[Manager.normalize(candidate.cache)] then
          sources[#sources+1]=candidate.source
        end
      end
      if #sources>0 then
        local loaded,Engine=pcall(require,'visualizer.core.engine')
        if loaded and type(Engine.invalidate_spectrogram_memory)=='function' then
          pcall(Engine.invalidate_spectrogram_memory,sources)
        end
      end
      job.failed=job.failed+result.failed
      job.skipped=job.skipped+result.skipped
    end
    job.index=upper+1
    if job.index>#job.plan.entries then
      finish(t,job,now)
    else
      t.notice=string.format('Cache cleanup: processed %d/%d; removed %d cache(s).',
        job.index-1,job.plan.count,job.deleted)
    end
  end
end
return M
