-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
local ViewportSafe=require('ui.window.viewport_safe')
-- v2.8.31: source-folder editor for the database currently selected in main.
-- Source folder edits are staged until Update Path; scanning is explicit.
local Editor=require('database.catalog.db_editor')
local Store=require('database.catalog.jkk_store')
local DatabaseUpdate=require('ui.database.database_update')
local IndexReload=require('ui.database.index_reload')
local Palette=require('ui.theme.theme_palette')
local WindowChrome=require('ui.window.chrome')
local FocusReturn=require('ui.window.focus_return')
local M={}
local MIN_WIN_W=600
local MIN_WIN_H=440
local function selected(model)
  if model.selection_mode=='all' then return nil end
  return model.selected_database
end

local function browse_folder(r,initial)
  if type(r.JS_Dialog_BrowseForFolder)~='function' then
    return nil,T('Install js_ReaScriptAPI for folder browsing (or paste a path).')
  end
  local ok,result,path=pcall(r.JS_Dialog_BrowseForFolder,
    T('Select database source folder'),initial or '', '')
  if not ok then return nil,tostring(result) end
  if result and result~=0 and type(path)=='string' and path~='' then return path end
  return nil -- canceled
end

-- Keep only successfully registered, not-yet-scanned source roots in RAM.
-- An explicit full scan or any source removal clears this optimization.
local function normalized_source(p)
  return tostring(p or ''):gsub('\\','/'):gsub('/+$',''):lower()
end
local function pending_added(state,db)
  local entries=state._db_pending_added_roots and state._db_pending_added_roots[db.path]
  if not entries or state._db_pending_removed_source and state._db_pending_removed_source[db.path] then return nil end
  local out={}
  for _,path in pairs(entries) do out[#out+1]=path end
  table.sort(out)
  return #out>0 and out or nil
end
local function start_rescan(state,model,db,scope,missing_choice,folder_only)
  -- PATH editing, scanning and cache building are separate, explicit jobs.
  if state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue
      or state.db_index_reload_task or state.db_update_task then
    return nil,T('Wait until the current database job completes.')
  end
  local missing,roots=Editor.unavailable_roots(db)
  if not missing then state.db_edit_report=T('Cannot inspect source folders: ')..tostring(roots);return nil,roots end
  if folder_only then
    -- Other offline PATH roots are irrelevant to this selected subtree.
    missing={}
  end
  -- Zero PATHs is a deliberate empty-library Rescan. The DB engine removes
  -- its FILE blocks on explicit Rescan; PATH editing alone never does so.
  if #missing>0 and not missing_choice then
    state.db_edit_missing_roots={paths=missing,scope=scope,db_path=db.path}
    state.db_edit_report=T('Some source folders are not accessible. Choose how to handle their records before scanning.')
    return nil,'Confirmation required'
  end
  state.db_edit_missing_roots=nil
  state.db_edit_summary=nil
  state.db_edit_cache_report_pending=nil
  state.db_edit_pending_auto_reload=nil
  state._db_rescan_final_result=nil
  state._db_rescan_new_paths=nil
  if model.engine_busy and model:engine_busy() then
    local why=T('Saving recent SQLite changes to the database file. Try Rescan again in a moment.')
    state.db_edit_report=why
    return nil,why
  end
  local added=(scope=='changed' and not folder_only and #missing==0)
    and pending_added(state,db) or nil
  local task,err=Editor.begin_rescan(db,reaper,{
    mode=scope=='all' and 'all' or 'changed',
    missing_roots=missing_choice,columns=model.column_config,
    folder_only=folder_only,only_added_paths=added,
  })
  if not task then
    state.db_edit_report='Rescan failed: '..tostring(err)
    return nil,err
  end
  task.cache_scope=scope=='all' and 'all' or 'changed'
  -- Context-menu Rescan is DB-only; explicit cache rebuild is a separate
  -- menu action, even when Edit & Rescan cache options happen to be checked.
  task.cache_waveform=not folder_only and state.db_update_peaks==true
  task.cache_spectrogram=not folder_only and state.db_update_fft==true
  state.db_edit_rescan_task=task
  state.db_edit_reload_db=nil
  state.db_update_report=nil
  state.db_edit_report=scope=='all' and T('Rescan All: reading source metadata...')
    or (task.only_added_roots and T('Rescan Newly Added Folders: checking new paths only...')
      or T('Rescan Missing & New: comparing file paths...'))
  return true
end
M.start_rescan=start_rescan
function M.start_folder_rescan(state,model,path,scope)
  if not model or model.selection_mode~='single' or not model.selected_database then
    return nil,T('Choose one database before scanning a folder')
  end
  if scope~='all' and scope~='changed' then return nil,T('Invalid folder Rescan mode') end
  return start_rescan(state,model,model.selected_database,scope,nil,path)
end

local function prepare_cache_queue(state,db,mode,overwrite,path_prefix)
  local queue={db=db,index=1,entries={},seen={},mode=mode,overwrite=overwrite,path_prefix=path_prefix}
  state.db_edit_cache_queue=queue
  state.db_edit_summary=nil
  state.db_edit_cache_report_pending=nil
  state.db_update_report=nil
  state.db_edit_report=T('Preparing cache targets...')
  return queue
end

function M.start_folder_cache(state,model,path,mode,overwrite)
  if not model or model.selection_mode~='single' or not model.selected_database then
    return nil,T('Choose one database before rebuilding folder caches')
  end
  if mode~='peak' and mode~='fft' and mode~='both' then return nil,T('Choose Peaks, Spectrogram or Both') end
  if state.db_edit_rescan_task or state.db_edit_path_task
      or state.db_edit_cache_queue or state.db_index_reload_task
      or state.db_edit_pending_auto_reload or state.db_update_task then
    return nil,T('A database or cache job is already running')
  end
  local roots,err=M.cached_paths(state,model.selected_database)
  if not roots then return nil,err end
  local target=normalized_source(path)
  local owned=false
  for _,root in ipairs(roots) do
    local r=normalized_source(root)
    if target==r or target:sub(1,#r+1)==r..'/' then owned=true;break end
  end
  if not owned then return nil,T('Folder is outside this database') end
  if model.engine=='sqlite' then
    return DatabaseUpdate.start(state,model,{mode=mode,scope='folder',path=path,overwrite=overwrite==true})
  end
  return prepare_cache_queue(state,model.selected_database,mode,overwrite==true,target..'/')
end

function M.start_folder_peaks(state,model,path,overwrite)
  return M.start_folder_cache(state,model,path,'peak',overwrite)
end

-- Reading/parsing a multi-thousand-entry .ReaperFileList on *every UI frame*
-- was the primary cause of severe lag just by opening Edit & Rescan. Cache
-- PATH declarations per selected database and invalidate on known edits.
function M.cached_paths(state,db)
  local path=type(db)=='table' and db.path or db
  local cache=state.db_edit_paths_cache
  if cache and cache.path==path then return cache.roots,cache.error end
  local roots,err=Editor.paths(db)
  state.db_edit_paths_cache={path=path,roots=roots,error=err}
  return roots,err
end

-- Cache-only operations do NOT rewrite the MediaDB or enumerate directories.
-- They build missing caches (or overwrite all caches), respecting both toggles.
function M.start_cache_only(state,model,db,scope)
  if state.db_edit_rescan_task or state.db_edit_path_task or state.db_edit_cache_queue
      or state.db_edit_pending_auto_reload or state.db_index_reload_task or state.db_update_task then
    return nil,T('A scan or cache job is already running')
  end
  if not (state.db_update_peaks or state.db_update_fft) then
    state.db_edit_report=T('Enable Waveform and/or Spectrogram cache building first.')
    return nil,state.db_edit_report
  end
  local mode=state.db_update_peaks and (state.db_update_fft and 'both' or 'peak') or 'fft'
  if model.engine=='sqlite' and model.selected_database and model.selected_database.path==db.path then
    return DatabaseUpdate.start(state,model,{mode=mode,scope='library',overwrite=scope=='all'})
  end
  return prepare_cache_queue(state,db,mode,scope=='all')
end

local function close_cache_queue(state)
  local queue=state.db_edit_cache_queue
  state.db_edit_cache_queue=nil
  if queue and queue.close then queue.close() end
end

-- Cache-only targets come from a streaming database reader. Rescan already
-- supplies a unique list of paths. Both share the same per-frame budget.
local function collect_cache_targets(queue)
  if queue.db and not queue.read then
    local reader,close=Editor.open_media_paths(queue.db,queue.path_prefix)
    if not reader then error(close or 'Cannot read database',0) end
    queue.read,queue.close=reader,close
  end
  local clock=reaper and type(reaper.time_precise)=='function' and reaper.time_precise or os.clock
  local started=clock()
  for _=1,240 do
    local path,err,technical
    if queue.read then path,err,technical=queue.read() else path=queue.paths[queue.index] end
    if err then error(err,0) end
    if path==nil then return true end
    queue.index=queue.index+1
    if path and queue.seen then
      local key=normalized_source(path)
      if queue.seen[key] or (queue.path_prefix and key:sub(1,#queue.path_prefix)~=queue.path_prefix) then
        path=nil
      else
        local file=io.open(path,'rb')
        if file then file:close();queue.seen[key]=true else path=nil end
      end
    end
    if path then
      queue.entries[#queue.entries+1]={path=path,filename=path:match('[^/\\]+$') or path,technical=technical}
    end
    if clock()-started>0.005 then break end
  end
  return false
end

local function cache_queue_tick(state,model)
  local queue=state.db_edit_cache_queue
  local reader
  if queue.paths then
    local paths=queue.paths
    reader={at=1,total=#paths,close=function() end,
      rewind=function(self) self.at=1;return true end,
      read=function(self,n)
        local rows={}
        for i=self.at,math.min(self.at+n-1,self.total) do
          local path=paths[i]
          rows[#rows+1]={path=path,filename=path:match('[^/\\]+$') or path}
        end
        self.at=self.at+#rows
        return rows,self.at>self.total
      end}
  end
  local ok,done=true,true
  if not reader then ok,done=pcall(collect_cache_targets,queue) end
  if ok and not done then return end
  close_cache_queue(state)
  if not ok then
    state.db_edit_report=T('Cache preparation failed: ')..tostring(done)
    return
  end
  local count=reader and reader.total or #queue.entries
  if count==0 then
    state.db_edit_report=state.db_edit_report..T(' No registered media to cache.')
    return
  end
  local started_task,why=DatabaseUpdate.start(state,model,{
    mode=queue.mode,scope=queue.scope or (queue.path_prefix and 'folder' or 'library'),
    reader=reader,items=queue.entries,items_unique=true,
    quality='detail',overwrite=queue.overwrite,
  })
  if started_task then
    state.db_edit_cache_report_pending=true
    state.db_edit_report=(state.db_edit_report or 'Rescan complete.')..' Building '..queue.mode..' caches ('..count..' files)...'
  else
    state.db_edit_report=state.db_edit_report..' Cache build failed: '..tostring(why)
  end
end
function M.rescan_apply_status(job)
  if job.i>job.total then return T('Finalizing scan results in the database...') end
  return T('Applying scan results to the database (%d / %d)...'):format(job.i-1,job.total)
end

function M.tick(state,model)
  -- Path edits are cooperative and must NEVER trigger a rescan or index reload.
  local path_task=state.db_edit_path_task
  if path_task then
    local ok,done,err=pcall(Editor.tick_path_edit,path_task)
    if not ok then
      err=tostring(done)
      Editor.cancel_path_edit(path_task)
      done=true
    end
    if done then
      state.db_edit_path_task=nil
      state.db_edit_paths_cache=nil
      if err or path_task.error then
        state.db_edit_report=T('Path edit failed. ')..T(tostring(path_task.error or err))
      elseif path_task.rename_root then
        if state._db_pending_added_roots then state._db_pending_added_roots[path_task.path]=nil end
        state.db_edit_missing_roots=nil
        state.db_edit_reload_db=nil
        local report=T('Folder path updated. Updated file paths: %d.'):format(path_task.rename_root.files)
        state.db_edit_report=report
        local job,why=IndexReload.start(state,model,{mode='reload',on_finish=function(ok,reason)
          if not ok then
            state.db_edit_reload_db=path_task.path
            state.db_edit_report=report..' '..tostring(reason)
          end
        end})
        if not job then
          state.db_edit_reload_db=path_task.path
          state.db_edit_report=report..' '..tostring(why)
        end
      else
        if #path_task.removed==0 then
          state._db_pending_added_roots=state._db_pending_added_roots or {}
          local group=state._db_pending_added_roots[path_task.path] or {}
          for _,folder in ipairs(path_task.added) do group[normalized_source(folder)]=folder end
          state._db_pending_added_roots[path_task.path]=group
        else
          -- A removed root needs a normal Missing & New to clean FILE rows.
          state._db_pending_removed_source=state._db_pending_removed_source or {}
          state._db_pending_removed_source[path_task.path]=true
          state._db_pending_added_roots=state._db_pending_added_roots or {}
          state._db_pending_added_roots[path_task.path]=nil
        end
        state.db_edit_draft=nil
        state.db_edit_report=(T('Source folders updated (+%d / -%d). Press Rescan to update file records.'))
          :format(#path_task.added,#path_task.removed)
        if model.engine=='sqlite' then
          -- Same PATH change in the catalog (no re-import on the next load).
          local ok,applied,why=pcall(require('ui.model.sqlite_engine').apply_path_edit,model,path_task)
          if not (ok and applied) then
            state.db_edit_report=state.db_edit_report..T(' (SQLite will re-read this database: ')..tostring(ok and why or applied)..')'
          end
        end
      end
    end
    return
  end
  local task=state.db_edit_rescan_task
  if not task then
    if state.db_edit_cache_queue and not (state.db_edit_pending_auto_reload or state.db_index_reload_task) then
      cache_queue_tick(state,model)
    end
    -- DatabaseUpdate.tick runs earlier in the same app frame. When a cache
    -- job finishes, replace the stale "Building FFT caches..." drawer notice
    -- with its actual final result (including errors / fast cache hits).
    if state.db_edit_cache_report_pending and not state.db_update_task
        and not state.db_edit_cache_queue then
      state.db_edit_cache_report_pending=nil
      local result=state.db_update_report
      if result and result~='' then
        local prefix=state.db_edit_summary and 'Rescan completed. ' or ''
        state.db_edit_report=prefix..'Cache build: '..tostring(result)
      else
        state.db_edit_report=T('Cache build finished. No detailed report was provided.')
      end
    end
    -- Reload refreshes both the search index and Folder Directory. Do it
    -- before starting any optional cache work.
    local pending=state.db_edit_pending_auto_reload
    if pending and not (state.db_update_task or state.db_index_reload_task) then
      state.db_edit_pending_auto_reload=nil
      local newly_registered=state._db_rescan_new_paths
      local job,why=IndexReload.start(state,model,{
        discard_search=false,clear_search=false,mode='reload',
        skip_catalog_backup=pending.skip_catalog_backup,
        on_finish=function(success,err)
          local report=state._db_rescan_final_result or state.db_edit_report
            or 'Rescan completed.'
          if success then
            state.db_edit_reload_db=nil
            state._db_rescan_new_paths=nil
            if newly_registered then
              local ok_show,show_error=require('ui.database.rescan_new_results').show(
                state,model,newly_registered,pending.new_member_ids)
              if not ok_show then
                report=report..T(' New-file view unavailable: ')..tostring(show_error)
              end
            end
            -- Index reload is silent on success; the original Rescan result
            -- remains the topbar notice until the user dismisses it.
          else
            state.db_edit_reload_db=pending.path
            report=report..T(' Automatic index reload failed: ')..tostring(err)
              ..T('. Use Reload Index to retry.')
          end
          state.db_edit_report=report
          -- The editor may be closed while a long reload completes. Its local
          -- drawer clears state.db_edit_report each frame, so keep the final
          -- message independently until the topbar consumes it.
          state._topbar_pending_job_result=report
          state._db_rescan_final_result=nil
        end,
      })
      if not job then
        state.db_edit_reload_db=pending.path
        state.db_edit_report=(state._db_rescan_final_result or state.db_edit_report or 'Rescan completed.')
          ..T(' Automatic index reload could not start: ')..tostring(why)
          ..T('. Use Reload Index to retry.')
        state._topbar_pending_job_result=state.db_edit_report
        state._db_rescan_final_result=nil
      end
    end
    return
  end
  local ok,done,err
  if task.done and task.sqlite_apply then
    ok,done,err=true,true,nil -- scan finished; applying its records to SQLite
  else
    ok,done,err=pcall(Editor.tick,task,2048)
  end
  if not ok then
    Editor.cancel_rescan(task)
    state.db_edit_report='Rescan failed: '..tostring(done)
    state._db_rescan_new_paths=nil
    state.db_edit_rescan_task=nil
    return
  end
  if done and not (task.error or err) and model.engine=='sqlite' and not task.sqlite_applied then
    -- SQLite engine: apply exactly the records this Rescan changed, a few
    -- hundred per frame. A catalog-sourced Rescan (task.no_write) wrote no
    -- .ReaperFileList: these changes are its only result.
    local Engine=require('ui.model.sqlite_engine')
    if not task.sqlite_apply then
      local job,why=Engine.begin_rescan_apply(model,task)
      if not job then
        if task.no_write then
          state.db_edit_report='Rescan failed: '..tostring(why);state._db_rescan_new_paths=nil
          state.db_edit_rescan_task=nil;return
        end
        task.sqlite_applied=true -- FileList was written: the next load re-reads it
      else
        task.sqlite_apply=job
      end
    end
    if task.sqlite_apply and not task.sqlite_applied then
      local status,why=Engine.rescan_apply_step(task.sqlite_apply,0.008)
      if status=='running' then
        state.db_edit_report=M.rescan_apply_status(task.sqlite_apply)
        return
      end
      task.sqlite_applied=true
      if status~='done' then
        state.db_edit_rescan_task=nil;state._db_rescan_new_paths=nil
        state.db_edit_report=T('Rescan failed while saving to the database: ')..tostring(why)
        return
      end
    end
  end
  if done then
    state.db_edit_rescan_task=nil
    if task.error or err then
      state._db_rescan_new_paths=nil
      state.db_edit_report='Rescan failed: '..tostring(task.error or err)
    else
      state.db_edit_paths_cache=nil
      -- A successful first-scan consumes only the new-root hint. The next
      -- ordinary Missing & New searches the entire registered tree again.
      if not task.folder_only then
        if state._db_pending_added_roots then state._db_pending_added_roots[task.path]=nil end
        if state._db_pending_removed_source then state._db_pending_removed_source[task.path]=nil end
      end
      state.db_edit_summary={
        checked=task.files or 0,mode=task.mode or 'changed',
        configured_keys=#((task.metadata_plan and task.metadata_plan.keys) or {}),added=task.added or 0,
        changed=#(task.changed_paths or {}),removed=task.removed or 0,
        metadata_read=task.metadata_refreshed or 0,
        metadata_updated=task.metadata_changed or 0,
        metadata_values=task.metadata_values or 0,
        source_tags_verified=task.metadata_origin_fixed or 0,
        db_edits_preserved=task.metadata_db_edits_preserved or 0,
        metadata_errors=task.metadata_errors or 0,
        unavailable=task.skipped_roots or 0,
        sample=task.metadata_sample,
        last_error=task.last_metadata_error,
      }
      state._db_rescan_final_result=string.format(
        T('Rescan complete: checked %d, new %d, removed %d, metadata read %d, metadata updated %d, errors %d.'),
        task.files or 0,task.added or 0,task.removed or 0,
        task.metadata_refreshed or 0,task.metadata_changed or 0,task.metadata_errors or 0)
      state.db_edit_report=(#(task.parsed.roots or {})==0)
        and T('Rescan complete. No PATHs registered; all FILE records cleared.')
        or (task.only_added_roots and T('New source folders scanned successfully. Existing source folders were not rescanned.')
          or T('Rescan completed successfully.'))
      -- Show committed results before building optional caches.
      state.db_edit_reload_db=nil
      -- Editor adds to new_paths ONLY when the previous MediaDB had no
      -- matching FILE record; changed metadata never counts as new.
      state._db_rescan_new_paths=task.new_paths or {}
      local applied=task.no_write and task.sqlite_apply or nil
      -- Rescan already committed to the catalog. Leave the full backup to a regular load.
      state.db_edit_pending_auto_reload={path=task.path,status='Preparing search index...',
        skip_catalog_backup=applied~=nil,
        new_member_ids=applied and applied.new_member_ids}
      if (task.cache_waveform or task.cache_spectrogram) and #(task.all_paths or {})>0 then
        state.db_edit_cache_queue={
          paths=task.all_paths or {},index=1,entries={},
          mode=task.cache_waveform and (task.cache_spectrogram and 'both' or 'peak') or 'fft',
          overwrite=task.cache_scope=='all',
        }
      end
    end
  end
end

local function begin_source_edit(state,db,path,operation)
  if state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue
      or state.db_update_task or state.db_index_reload_task then
    local why=T('A database job is active. Finish or cancel it before editing Paths.')
    state.db_edit_report=why
    return nil,why
  end
  state.db_edit_summary=nil
  local folder,err=Editor.validate_folder(path)
  if not folder then state.db_edit_report=err;return nil,err end
  local roots,why=M.cached_paths(state,db)
  if not roots then state.db_edit_report=why;return nil,why end
  local draft=state.db_edit_draft
  if not draft or draft.path~=db.path then
    draft={path=db.path,roots={table.unpack(roots)}}
  end
  local function difference(a,b)
    local keys,delta={},{}
    for _,p in ipairs(b) do keys[normalized_source(p)]=true end
    for _,p in ipairs(a) do if not keys[normalized_source(p)] then delta[#delta+1]=p end end
    return delta
  end
  local found=false
  for i=#draft.roots,1,-1 do
    if normalized_source(draft.roots[i])==normalized_source(folder) then
      found=true
      if operation=='remove' then table.remove(draft.roots,i) end
    end
  end
  if operation=='add' and not found then
    draft.roots[#draft.roots+1]=folder
    state.db_edit_new_path=''
  elseif operation=='add' or not found then
    local message=found and 'Path already listed' or 'Path not listed'
    state.db_edit_report=message;return nil,message
  end
  draft.added=difference(draft.roots,roots)
  draft.removed=difference(roots,draft.roots)
  state.db_edit_draft=(#draft.added+#draft.removed>0) and draft or nil
  state.db_edit_missing_roots=nil
  state.db_edit_report=nil
  return true
end
local function add_source(state,model,db,path)
  return begin_source_edit(state,db,path,'add')
end
M.add_source=add_source
local function remove_source(state,model,db,path)
  -- PATH only. Preserve all FILE/DATA/USER records until explicit Rescan.
  return begin_source_edit(state,db,path,'remove')
end
M.remove_source=remove_source

-- Rename only the JKK-owned database file. Do not rebuild the existing index:
-- the parsed records and search results refer to the same descriptor object,
-- and the file contents have not changed. Never rename during a DB job.
function M.rename_current(state,model,db,new_name)
  if not db or model.selection_mode=='all' then
    return nil,T('Select one JKK database to rename.')
  end
  local integration=state.db_int
  if state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue or state.db_update_task
      or state.db_index_reload_task or state.db_edit_pending_auto_reload
      or (integration and (integration.queue or integration.transfer)) then
    return nil,T('Wait until database scanning, indexing, or transfer completes.')
  end
  local old_path,old_filename=db.path,db.filename
  -- SQLite engine: the catalog library is renamed together with the file.
  local Engine=require('ui.model.sqlite_engine')
  local proposed_filename=tostring(new_name or ''):match('^%s*(.-)%s*$')..'.ReaperFileList'
  if proposed_filename~=old_filename then
    local can,cwhy=Engine.rename_check(model,old_filename,proposed_filename)
    if not can then
      if cwhy=='saving' then return nil,T('The database file is being saved. Try again when saving finishes.') end
      return nil,T('The SQLite catalog already has a database with this name. Choose another name.')
    end
  end
  local new_path,err=Editor.rename(db,new_name)
  if not new_path then return nil,err end
  if new_path==old_path then
    state.db_edit_report='Database name unchanged.'
    return true
  end
  local new_filename=new_path:match('[^/\\]+$') or new_path
  local catalog_warning
  do
    local pok,renamed,rerr=pcall(Engine.rename_library,model,old_filename,new_filename)
    if not pok then catalog_warning=tostring(renamed)
    elseif renamed==nil then catalog_warning=tostring(rerr) end
  end
  -- The extension is fixed; preserve periods within user-defined DB names.
  local new_title=new_filename:sub(1,-(#'.ReaperFileList'+1))
  local function update_descriptor(entry)
    if type(entry)=='table' and entry.path==old_path then
      entry.path=new_path
      entry.filename=new_filename
      entry.title=new_title
    end
  end
  update_descriptor(db)
  for _,entry in ipairs(model.available_databases or {}) do update_descriptor(entry) end
  for _,entry in ipairs(model.loaded_databases or {}) do update_descriptor(entry) end
  for _,entry in ipairs(model.discovery and model.discovery.databases or {}) do update_descriptor(entry) end
  for _,parsed in ipairs(model.parsed_databases or {}) do
    update_descriptor(parsed.source_database)
  end
  if model.options and model.options.startup_database_filename==old_filename then
    model.options.startup_database_filename=new_filename
  end
  if state.layout_profiles then
    local session=state.layout_profiles.session
    if type(session)~='table' then session={};state.layout_profiles.session=session end
    if session.database_filename==old_filename or model.selected_database==db then
      session.database_filename=new_filename
      session.database_mode=model.selection_mode
    end
  end
  local function by_name(a,b) return tostring(a.filename or ''):lower()<tostring(b.filename or ''):lower() end
  if model.available_databases then table.sort(model.available_databases,by_name) end
  if model.discovery and model.discovery.databases
      and model.discovery.databases~=model.available_databases then
    table.sort(model.discovery.databases,by_name)
  end
  if state.db_edit_reload_db==old_path then state.db_edit_reload_db=new_path end
  state.db_edit_paths_cache=nil
  state.db_edit_name_source=new_path
  state.db_edit_name_buffer=new_title
  state.db_edit_confirm=nil
  local saved,why=true,nil
  if state.save_layout_profiles then saved,why=state.save_layout_profiles() end
  state.db_edit_report=saved~=false and ('Renamed JKK database to '..new_title..'.')
    or (T('Database renamed, but workspace settings could not be saved: ')..tostring(why))
  if catalog_warning then
    state.db_edit_report=state.db_edit_report..' '
      ..T('The SQLite catalog name could not be changed; the next start may import this database again: ')
      ..catalog_warning
  end
  return true
end

local function delete_current(state,model,db)
  if state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue or state.db_update_task or state.db_index_reload_task then return nil,T('Wait until the database job completes, or Cancel it first.') end
  local last=#(model.available_databases or {})<=1
  local created_path,created_filename
  if last then
    -- Provision an empty replacement before deleting the final JKK database.
    local name=Store.unique_name('New Database')
    local why
    created_path,why=Store.create(name:gsub('%.ReaperFileList$',''))
    if not created_path then
      state.db_edit_report=T('Cannot initialize replacement DB: ')..tostring(why)
      return nil,why
    end
    created_filename=created_path:match('[^/\\]+$')
  end
  local Engine=require('ui.model.sqlite_engine')
  -- SQLite catalog-only database (no .ReaperFileList copy): nothing to stage
  -- on disk; the catalog library is deleted once the reload succeeded.
  local file=io.open(db.path,'rb')
  if file then file:close() end
  local catalog_only=db.catalog_only and not file
  local pending_delete,err
  if not catalog_only then
    pending_delete,err=Editor.delete(db)
    if not pending_delete then
      if created_path then os.remove(created_path) end
      state.db_edit_report=tostring(err)
      return nil,err
    end
  end
  -- The catalog still lists the library until it is deleted: hide it now.
  Engine.hide_library(db.filename,true)
  if last then
    model.options.startup_database_filename=created_filename
    model.options.startup_database_mode='single'
  end
  local reloaded,reload_err=model:initialize()
  if not reloaded then
    -- A delete isn't complete until the new database index loads safely.
    Engine.hide_library(db.filename,false)
    local restored,rollback_err=true,nil
    if pending_delete then restored,rollback_err=os.rename(pending_delete,db.path) end
    if created_path then
      os.remove(created_path)
      pcall(Engine.forget_library,model,created_filename)
    end
    if last then
      model.options.startup_database_filename=db.filename
      model.options.startup_database_mode='single'
    end
    if restored then model:initialize() end
    state.db_edit_report='Database reload failed: '..tostring(reload_err)..
      (restored and ' (JKK database restored)' or
        T(' (recover the pending JKK database from ')..tostring(pending_delete)..': '..tostring(rollback_err)..')')
    return nil,reload_err
  end
  -- The staged file only exists for rollback. Remove it after the
  -- replacement index loaded successfully: Delete really means delete.
  local physically_deleted,delete_err=true,nil
  if pending_delete then physically_deleted,delete_err=os.remove(pending_delete) end
  -- SQLite engine: the deleted database's catalog library goes too (hidden
  -- now, rows reclaimed in the background). Media files are never touched.
  do
    local ok_drop,drop_err=pcall(Engine.forget_library,model,db.filename)
    Engine.hide_library(db.filename,false)
    if not ok_drop then state.notice=T('Catalog cleanup skipped: ')..tostring(drop_err) end
  end
  if last then require('ui.search.tabs').clear_after_rescan(state,model) end
  state.db_edit_report=physically_deleted and
    (last and T('JKK database deleted. New empty JKK database created.')
      or 'JKK database deleted.') or
    (T('Database removed from JKK, but its pending file could not be deleted: ')..tostring(delete_err)..
      '. Remove manually: '..tostring(pending_delete))
  state.db_edit_window_open=false
  state.db_edit_confirm=nil
  state.db_edit_rescan_task=nil
end

M.delete_current=delete_current -- tests
local function fitted_path(r,ctx,path,max_width)
  path=tostring(path or '')
  if type(r.ImGui_CalcTextSize)~='function' then return path end
  if r.ImGui_CalcTextSize(ctx,path)<=max_width then return path end
  local tail=path
  while #tail>5 and r.ImGui_CalcTextSize(ctx,'...'..tail)>max_width do
    tail=tail:sub(2)
  end
  return '...'..tail
end

-- Do not nest a negative-height BeginChild around a ScrollY table. On some
-- ReaImGui builds that produced native stack/size errors on opening Edit DB.
-- The table itself scrolls and is always EndTable-balanced even on Lua error.
local function draw_path_table(ctx,state,model,db,paths,height,busy)
  local r=reaper
  local function actions(path,i)
    if busy then r.ImGui_BeginDisabled(ctx,true) end
    if r.ImGui_Button(ctx,'Change path##change_root_'..i,104,26) then
      state.db_edit_root_rename={db_path=db.path,old=path,destination='',open=true}
    end
    if busy then r.ImGui_EndDisabled(ctx) end
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Remove##path_'..i,64,26) then remove_source(state,model,db,path);return true end
  end
  if type(r.ImGui_BeginTable)~='function' then
    for i,path in ipairs(paths) do
      r.ImGui_Text(ctx,path);r.ImGui_SameLine(ctx)
      if actions(path,i) then break end
    end
    return
  end
  local row_palette=Palette.get(state)
  local row_color=Palette.mix(row_palette.surface,0x000000FF,row_palette.light and 0.12 or 0.24)
  -- Path columns are intentionally non-resizable. Unlike Search Results,
  -- this editor table has a fixed Action column and a stretching path label.
  -- Ignore any widths previously saved when the table was resizable.
  local flags=0
  for _,name in ipairs({'Borders','ScrollY','SizingStretchProp','NoSavedSettings'}) do
    local fn=r['ImGui_TableFlags_'..name]
    if type(fn)=='function' then flags=flags | fn() end
  end
  -- The outer inset is a SINGLE perimeter, not per-cell padding. Put a
  -- fixed-height child around the table so all four gaps remain visible even
  -- when the table itself is scrollable. Never extend row bounds with
  -- SetCursorPos/SetCursorScreenPos (native ImGui layout assertion).
  local outer=10
  local has_child=type(r.ImGui_BeginChild)=='function' and type(r.ImGui_EndChild)=='function'
  local child_opened=false
  local child_padding=false
  if has_child then
    if type(r.ImGui_StyleVar_WindowPadding)=='function' and type(r.ImGui_PushStyleVar)=='function'
        and type(r.ImGui_PopStyleVar)=='function' then
      r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_WindowPadding(),outer,outer)
      child_padding=true
    end
    local child_flags=type(r.ImGui_ChildFlags_AlwaysUseWindowPadding)=='function'
      and r.ImGui_ChildFlags_AlwaysUseWindowPadding() or 0
    child_opened=r.ImGui_BeginChild(ctx,'##db_path_perimeter',0,math.max(42,(height or 220)-5)+2*outer,child_flags,0)
  end
  if not has_child then
    if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,outer) end
    if r.ImGui_Indent then r.ImGui_Indent(ctx,outer) end
  end
  local available=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 400
  local table_width=has_child and 0 or math.max(120,available-outer)
  local cell_padded=type(r.ImGui_StyleVar_CellPadding)=='function'
    and type(r.ImGui_PushStyleVar)=='function' and type(r.ImGui_PopStyleVar)=='function'
  if cell_padded then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),6,7) end
  local opened=(not has_child or child_opened)
    and r.ImGui_BeginTable(ctx,'##db_path_table',2,flags,table_width,math.max(42,(height or 220)-5),0)
  if not opened then
    if cell_padded then r.ImGui_PopStyleVar(ctx,1) end
    if has_child then
      if child_opened then r.ImGui_EndChild(ctx) end
      if child_padding then r.ImGui_PopStyleVar(ctx,1) end
    else
      if r.ImGui_Unindent then r.ImGui_Unindent(ctx,outer) end
      if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,outer) end
    end
    return
  end
  local success,message=xpcall(function()
    local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function'
      and r.ImGui_TableColumnFlags_WidthStretch() or 0
    local fixed=type(r.ImGui_TableColumnFlags_WidthFixed)=='function'
      and r.ImGui_TableColumnFlags_WidthFixed() or 0
    r.ImGui_TableSetupColumn(ctx,'Source folder',stretch,1)
    r.ImGui_TableSetupColumn(ctx,'Action',fixed,182)
    local top_offset = 3
    for i,path in ipairs(paths) do
      local frame_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 26
      -- Vertical CellPadding is symmetric (7px above AND below).
      r.ImGui_TableNextRow(ctx,0,frame_h+14+top_offset)
      if r.ImGui_TableSetBgColor and r.ImGui_TableBgTarget_RowBg0 then
        r.ImGui_TableSetBgColor(ctx,r.ImGui_TableBgTarget_RowBg0(),row_color)
      end
      r.ImGui_TableSetColumnIndex(ctx,0)
      if type(r.ImGui_SetCursorPosY)=='function' and type(r.ImGui_GetCursorPosY)=='function' then
        r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+top_offset)
      end
      if r.ImGui_AlignTextToFramePadding then r.ImGui_AlignTextToFramePadding(ctx) end
      local avail=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 400
      local label=fitted_path(r,ctx,path,math.max(75,avail-12))
      r.ImGui_Text(ctx,label)
      if label~=path and r.ImGui_IsItemHovered and r.ImGui_SetTooltip and r.ImGui_IsItemHovered(ctx) then
        r.ImGui_SetTooltip(ctx,path)
      end
      r.ImGui_TableSetColumnIndex(ctx,1)
      if type(r.ImGui_SetCursorPosY)=='function' and type(r.ImGui_GetCursorPosY)=='function' then
        local btn_align=math.max(0,(frame_h-26)*0.5)
        r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+top_offset+btn_align)
      end
      if actions(path,i) then break end
    end
  end,debug.traceback)
  r.ImGui_EndTable(ctx)
  if cell_padded then r.ImGui_PopStyleVar(ctx,1) end
  if has_child then
    r.ImGui_EndChild(ctx)
    if child_padding then r.ImGui_PopStyleVar(ctx,1) end
  else
    if r.ImGui_Unindent then r.ImGui_Unindent(ctx,outer) end
    if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,outer) end
  end
  if not success then state.db_edit_report='Source table error: '..tostring(message) end
end

local function draw_root_rename(ctx,state,model,db,busy)
  local draft=state.db_edit_root_rename
  if not draft then return end
  if draft.db_path~=db.path then state.db_edit_root_rename=nil;return end
  local r=reaper
  local title='Change source folder path##jkk_change_folder_path'
  r.ImGui_SetNextWindowSize(ctx,570,0,r.ImGui_Cond_Appearing())
  local flags=r.ImGui_WindowFlags_AlwaysAutoResize()|r.ImGui_WindowFlags_NoScrollbar()|r.ImGui_WindowFlags_NoScrollWithMouse()
  local visible=WindowChrome.begin_modal(ctx,title,flags)
  if visible then
    local closed=WindowChrome.header(ctx,'Change source folder path','change_source_folder',state)
    local escape=r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
    r.ImGui_TextWrapped(ctx,T('Use this after moving or renaming a source folder. JKK updates the stored folder and file paths.'))
    r.ImGui_TextWrapped(ctx,draft.old)
    r.ImGui_Text(ctx,T('New folder path'))
    r.ImGui_SetNextItemWidth(ctx,-100)
    local changed,destination=r.ImGui_InputText(ctx,'##new_folder_path',draft.destination)
    if changed then draft.destination=destination;draft.error=nil;draft.confirmed=false end
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,T('Browse…')) then
      local folder,why=browse_folder(r,draft.destination~='' and draft.destination or draft.old)
      if folder then draft.destination=folder;draft.confirmed=false end
      draft.error=why
    end
    local _,confirmed=r.ImGui_Checkbox(ctx,T('File names, file contents, and subfolder layout are unchanged'),draft.confirmed==true)
    draft.confirmed=confirmed
    if draft.error then r.ImGui_TextWrapped(ctx,draft.error) end
    local blocked=busy or not draft.confirmed or draft.destination=='' or model:engine_busy()
    if blocked then r.ImGui_BeginDisabled(ctx,true) end
    if r.ImGui_Button(ctx,T('Update folder path')) and not blocked then
      local task,why=Editor.begin_root_rename(db,draft.old,draft.destination)
      if task then
        state.db_edit_path_task=task
        state.db_edit_report=T('Updating folder path...')
        state.db_edit_summary=nil
        r.ImGui_CloseCurrentPopup(ctx)
        state.db_edit_root_rename=nil
      else
        draft.error=T(tostring(why))
      end
    end
    if blocked then r.ImGui_EndDisabled(ctx) end
    WindowChrome.end_modal(ctx,closed or escape)
    if closed or escape then state.db_edit_root_rename=nil end
  end
  if not r.ImGui_IsPopupOpen(ctx,title) then state.db_edit_root_rename=nil end
end

-- All conditional messages and confirmations share ONE bottom drawer.
-- Fixed height while expanded, fully collapsed when idle. Layout, buttons
-- and mouse hitboxes stay stable regardless of the length of a message.
local FEEDBACK_HEIGHT=250
-- One palette for both the primary Delete DB button and the confirmation.
-- Push and pop exactly the colors supported by the active ReaImGui build.
local function push_delete_colors(r,ctx)
  local count=0
  if type(r.ImGui_PushStyleColor)=='function' then
    for _,spec in ipairs({
      {'ImGui_Col_Button',0xA62B37FF},
      {'ImGui_Col_ButtonHovered',0xC8404DFF},
      {'ImGui_Col_ButtonActive',0x83212AFF},
    }) do
      local getter=r[spec[1]]
      if type(getter)=='function' then
        r.ImGui_PushStyleColor(ctx,getter(),spec[2])
        count=count+1
      end
    end
  end
  return count
end
local function pop_delete_colors(r,ctx,count)
  if count>0 and type(r.ImGui_PopStyleColor)=='function' then
    r.ImGui_PopStyleColor(ctx,count)
  end
end
local function feedback_lines(state)
  local summary=state.db_edit_summary
  if not summary then return nil end
  local rows={
    string.format(T('Files checked: %d   |   New: %d   |   Changed: %d   |   Removed: %d'),
      summary.checked,summary.added,summary.changed,summary.removed),
    string.format(T('Metadata files read: %d   |   Fields found: %d   |   Updated: %d   |   Errors: %d'),
      summary.metadata_read,summary.metadata_values,summary.metadata_updated,summary.metadata_errors),
    string.format(T('Source USER tags added/fixed: %d'),summary.source_tags_verified or 0),
  }
  if summary.unavailable>0 then
    rows[#rows+1]=string.format(T('Unavailable source folders preserved: %d'),summary.unavailable)
  end
  if summary.checked>0 and summary.mode=='all' and summary.metadata_read==0 then
    rows[#rows+1]=T('No metadata files were read; inspect the error count or REAPER media API.')
  elseif summary.metadata_read>0 and summary.metadata_values==0 then
    rows[#rows+1]=string.format(T('No matching tags. %d keys configured in Column Manager.'),summary.configured_keys or 0)
    if summary.sample then rows[#rows+1]='Example source tags: '..summary.sample end
  end
  if summary.last_error then rows[#rows+1]='Last metadata error: '..tostring(summary.last_error) end
  return rows
end
-- The message drawer deliberately uses *no* BeginChild/EndChild.  Some
-- ReaImGui versions/assertion paths left the parent window current after
-- BeginChild, so EndChild crashed as soon as Delete DB or Rescan exposed it.
-- Cursor-space reservation is enough for a fixed 250px drawer and keeps
-- native ImGui window nesting unchanged.
local function feedback_text_width(r,ctx,text)
  if type(r.ImGui_CalcTextSize)=='function' then
    local measured=r.ImGui_CalcTextSize(ctx,text)
    if type(measured)=='number' then return measured end
  end
  return #text*7
end

local function feedback_wrap_line(r,ctx,message,max_width)
  message=tostring(message or '')
  local lines={}
  local current=''
  for word in message:gmatch('%S+') do
    local candidate=current=='' and word or current..' '..word
    if current~='' and feedback_text_width(r,ctx,candidate)>max_width then
      lines[#lines+1]=current
      current=word
    else
      current=candidate
    end
    -- An unbroken filesystem path might exceed the drawer width.  Break it
    -- rather than drawing outside the window and invalidating hover regions.
    while current~='' and feedback_text_width(r,ctx,current)>max_width do
      local lo,hi,fit=1,#current,1
      while lo<=hi do
        local mid=math.floor((lo+hi)/2)
        if feedback_text_width(r,ctx,current:sub(1,mid))<=max_width then
          fit=mid;lo=mid+1
        else hi=mid-1 end
      end
      lines[#lines+1]=current:sub(1,fit)
      current=current:sub(fit+1)
    end
  end
  lines[#lines+1]=current
  return lines
end

local function draw_feedback_panel(ctx,state,model,db,busy,can_reload)
  local r=reaper
  local confirm_delete=state.db_edit_confirm=='delete'
  local missing=state.db_edit_missing_roots
  if missing and missing.db_path~=db.path then missing=nil end
  local report=type(state.db_edit_report)=='string' and state.db_edit_report~=''
    and state.db_edit_report or nil
  local summary=(not busy) and (not confirm_delete) and (not missing)
    and feedback_lines(state) or nil
  if not (confirm_delete or missing or report or can_reload or busy) then return end

  if r.ImGui_Separator then r.ImGui_Separator(ctx) end

  local start_x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or 0
  local start_y=type(r.ImGui_GetCursorPosY)=='function' and r.ImGui_GetCursorPosY(ctx) or 0
  local available=type(r.ImGui_GetContentRegionAvail)=='function'
    and select(1,r.ImGui_GetContentRegionAvail(ctx)) or 550
  local width=math.max(120,tonumber(available) or 550)

  -- 남은 세로 높이를 그대로 패널 높이로 사용해 하단 여백을 0px로 맞춤
  local rem_y=type(r.ImGui_GetContentRegionAvail)=='function'
    and select(2,r.ImGui_GetContentRegionAvail(ctx)) or FEEDBACK_HEIGHT
  local panel_h=math.max(120,tonumber(rem_y) or FEEDBACK_HEIGHT)

  if type(r.ImGui_GetCursorScreenPos)=='function'
      and type(r.ImGui_GetWindowDrawList)=='function'
      and type(r.ImGui_DrawList_AddRect)=='function' then
    local screen_x,screen_y=r.ImGui_GetCursorScreenPos(ctx)
    if type(screen_x)=='number' and type(screen_y)=='number' then
      local palette=Palette.get(state)
      local stroke=palette.light and 0x88888899 or 0x666666AA
      pcall(function()
        r.ImGui_DrawList_AddRect(r.ImGui_GetWindowDrawList(ctx),
          screen_x,screen_y,screen_x+width,screen_y+panel_h,
          stroke,4,0,1)
      end)
    end
  end
  local line_h=type(r.ImGui_GetTextLineHeightWithSpacing)=='function'
    and r.ImGui_GetTextLineHeightWithSpacing(ctx) or 20
  line_h=math.max(14,tonumber(line_h) or 20)

  local rows={}
  if confirm_delete then
    rows={T('Delete “%s” from the JKK catalog?'):format(tostring(db.title or db.filename))}
  elseif missing then
    rows={T('WARNING: The following source folder(s) are not accessible.'),
      T('A disconnected drive or moved folder may be responsible.'),
      T('No FILE records have been deleted.')}
    for i,path in ipairs(missing.paths or {}) do
      if i<=2 then rows[#rows+1]=tostring(path) end
    end
    if #(missing.paths or {})>2 then
      rows[#rows+1]=string.format('... and %d more',#missing.paths-2)
    end
  else
    if report then rows[#rows+1]=report end
    for _,line in ipairs(summary or {}) do rows[#rows+1]=line end
    if busy and not report then rows[#rows+1]='Operation in progress...' end
  end

  local button_height=(confirm_delete or missing or can_reload) and 42 or 0
  local max_lines=math.max(1,math.floor((panel_h-button_height-16)/line_h))
  local printable={}
  for _,line in ipairs(rows) do
    for _,part in ipairs(feedback_wrap_line(r,ctx,line,width-20)) do
      if #printable<max_lines then printable[#printable+1]=part end
    end
  end
  if #printable==max_lines and #rows>0 then
    local all_lines=0
    for _,line in ipairs(rows) do all_lines=all_lines+#feedback_wrap_line(r,ctx,line,width-20) end
    if all_lines>max_lines then printable[#printable]=T('... (additional details omitted)') end
  end

  local text_height=#printable*line_h
  local total_height=text_height+button_height
  local top_space=math.max(0,math.floor((panel_h-total_height)*0.5))
  if type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,start_y+top_space)
  elseif type(r.ImGui_Dummy)=='function' then
    r.ImGui_Dummy(ctx,1,top_space)
  end
  local function centered_text(message)
    if type(r.ImGui_SetCursorPosX)=='function' then
      local text_w=feedback_text_width(r,ctx,message)
      r.ImGui_SetCursorPosX(ctx,start_x+math.max(0,math.floor((width-text_w)*0.5)))
    end
    r.ImGui_Text(ctx,message)
  end
  for _,line in ipairs(printable) do centered_text(line) end
  local function center_buttons(w)
    if type(r.ImGui_SetCursorPosX)=='function' then
      r.ImGui_SetCursorPosX(ctx,start_x+math.max(0,math.floor((width-w)*0.5)))
    end
  end
  if confirm_delete then
    if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
    center_buttons(240)
    local red=push_delete_colors(r,ctx)
    local confirmed=r.ImGui_Button(ctx,'Confirm Delete##db_delete_yes',116,30)
    pop_delete_colors(r,ctx,red)
    if confirmed then delete_current(state,model,db) end
    r.ImGui_SameLine(ctx,0,8)
    if r.ImGui_Button(ctx,'Cancel##db_delete_no',116,30) then
      state.db_edit_confirm=nil
    end
  elseif missing then
    if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
    center_buttons(514)
    if r.ImGui_Button(ctx,'Keep records / Scan##db_missing_keep',174,30) then
      start_rescan(state,model,db,missing.scope,'keep')
    end
    r.ImGui_SameLine(ctx,0,8)
    if r.ImGui_Button(ctx,'Remove missing DB entries##db_missing_remove',196,30) then
      start_rescan(state,model,db,missing.scope,'remove')
    end
    r.ImGui_SameLine(ctx,0,8)
    if r.ImGui_Button(ctx,'Cancel##db_missing_cancel',128,30) then
      state.db_edit_missing_roots=nil
      state.db_edit_report=T('Rescan cancelled. Existing database records are unchanged.')
    end
  elseif can_reload then
    if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
    center_buttons(150)
    if r.ImGui_Button(ctx,'Reload Index##db_index_refresh',150,30) then
      local ok,err=DatabaseUpdate.reload_index(state,model)
      if ok then
        state.db_edit_reload_db=nil
        state.db_edit_report=T('JKK search index refreshed.')
        state.db_edit_summary=nil
      else
        state.db_edit_report='Reload failed: '..tostring(err)
      end
    end
  end
end

local function editor_contents(ctx,state,model)
  local r=reaper
  local db=selected(model)
  if state.db_edit_draft and (not db or state.db_edit_draft.path~=db.path) then state.db_edit_draft=nil end
  if not db then
    r.ImGui_TextWrapped(ctx,T('Select one database using the main database selector to edit its source folders.'))
    return
  end
  if state.db_edit_name_source~=db.path then
    state.db_edit_name_source=db.path
    state.db_edit_name_buffer=tostring(db.title or db.filename or '')
  end
  local button_w,gap=100,8
  if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
  r.ImGui_AlignTextToFramePadding(ctx)
  r.ImGui_Text(ctx,'Database name')
  r.ImGui_SameLine(ctx,0,gap)
  local rem_w=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 300
  if r.ImGui_SetNextItemWidth then
    r.ImGui_SetNextItemWidth(ctx,math.max(95,rem_w-button_w-gap))
  end
  local changed,name=r.ImGui_InputText(ctx,'##db_rename_input',state.db_edit_name_buffer or '')
  if changed then state.db_edit_name_buffer=name end
  r.ImGui_SameLine(ctx,0,gap)
  local proposed=tostring(state.db_edit_name_buffer or ''):match('^%s*(.-)%s*$')
  local job=state.db_int
  local cannot_rename=state.db_edit_draft or state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue or state.db_update_task
    or state.db_index_reload_task or state.db_edit_pending_auto_reload
    or (job and (job.queue or job.transfer))
  local styled=state.theme and type(state.theme.PushButton)=='function'
    and pcall(state.theme.PushButton,ctx,'important')
  local rename_disabled=cannot_rename or proposed=='' or proposed==(db.title or '')
  if rename_disabled and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
  if r.ImGui_Button(ctx,'Rename DB##db_apply_rename',button_w,0) and not rename_disabled then
    local ok,why=M.rename_current(state,model,db,proposed)
    if not ok then state.db_edit_report='Rename failed: '..tostring(why) end
  end
  if rename_disabled and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end
  if styled then pcall(state.theme.PopButton,ctx) end
  if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
  r.ImGui_TextDisabled(ctx,'Source folders')

  local _,avail_h=r.ImGui_GetContentRegionAvail(ctx)
  local paths,err=M.cached_paths(state,db)
  if state.db_edit_draft then paths=state.db_edit_draft.roots end
  local frame_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 26
  local spacing_y=4
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local _,sy=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
    if type(sy)=='number' then spacing_y=sy end
  end
  local btn_h=30
  local job_active=state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue
    or state.db_update_task or state.db_index_reload_task or state.db_edit_pending_auto_reload
  local reload_available=not job_active and state.db_edit_reload_db==db.path
  local feedback_present=state.db_edit_confirm=='delete' or state.db_edit_missing_roots
    or state.db_edit_rescan_task or state.db_edit_path_task or state.db_edit_cache_queue
    or state.db_update_task or state.db_index_reload_task or state.db_edit_pending_auto_reload
    or reload_available or (type(state.db_edit_report)=='string' and state.db_edit_report~='')

  -- 하단 고정 영역(경로 입력줄 + 체크박스줄 + 액션 버튼줄 + 간격 + 활성화된 피드백 패널)의 총 높이 계산
  -- draw_path_table 내부의 20px(outer*2) 패딩까지 포함하여 현재 남은 높이에서 정확히 차감
  local footer_reserve=20+(frame_h*2)+btn_h+(spacing_y*5)
    +(feedback_present and FEEDBACK_HEIGHT or 0)
  local path_height=math.max(48,(tonumber(avail_h) or 440)-footer_reserve)

  if not paths then
    r.ImGui_TextWrapped(ctx,'Database read failed: '..tostring(err))
    if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,path_height) end
  else
    draw_path_table(ctx,state,model,db,paths,path_height,cannot_rename)
    draw_root_rename(ctx,state,model,db,cannot_rename)
  end

  local avail=math.max(250,tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 550)
  local add_w,browse_w=100,100
  gap=6
  if r.ImGui_SetNextItemWidth then
    r.ImGui_SetNextItemWidth(ctx,math.max(85,avail-add_w-browse_w-gap*2))
  end
  local changed_p,path=r.ImGui_InputText(ctx,'##db_new_path',state.db_edit_new_path or '')
  if changed_p then state.db_edit_new_path=path end
  r.ImGui_SameLine(ctx,0,gap)
  if r.ImGui_Button(ctx,'Add Path',add_w,0) then
    add_source(state,model,db,state.db_edit_new_path)
  end
  r.ImGui_SameLine(ctx,0,gap)
  local styled_b=state.theme and type(state.theme.PushButton)=='function'
    and pcall(state.theme.PushButton,ctx,'important')
  if r.ImGui_Button(ctx,'Browse...',browse_w,0) then
    local folder,why=browse_folder(r,state.db_edit_new_path)
    if folder then add_source(state,model,db,folder)
    elseif why then state.db_edit_report=why end
  end
  if styled_b then pcall(state.theme.PopButton,ctx) end
  if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end

  local _,wave=r.ImGui_Checkbox(ctx,'Waveform (.reapeaks)',state.db_update_peaks==true)
  state.db_update_peaks=wave
  r.ImGui_SameLine(ctx,0,22)
  local _,fft=r.ImGui_Checkbox(ctx,'Spectrogram (.jkksp)',state.db_update_fft==true)
  state.db_update_fft=fft
  r.ImGui_SameLine(ctx,0,22)
  local _,only=r.ImGui_Checkbox(ctx,'Cache build only##db_cache_only',state.db_edit_cache_only==true)
  state.db_edit_cache_only=only

  local busy=state.db_edit_path_task or state.db_edit_rescan_task or state.db_edit_cache_queue or state.db_update_task
    or state.db_index_reload_task or state.db_edit_pending_auto_reload
  local bottom=math.max(250,tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 500)
  local space=8
  local usable=bottom-space*2
  local delete_width=100
  local scan_usable=usable-delete_width
  local delta_width=math.floor(scan_usable*0.5)
  local all_width=scan_usable-delta_width
  if r.ImGui_Spacing then r.ImGui_Spacing(ctx) end
  if busy then
    local important=state.theme and type(state.theme.PushButton)=='function'
      and pcall(state.theme.PushButton,ctx,'important')
    local applying=state.db_edit_rescan_task and state.db_edit_rescan_task.sqlite_apply
    local disable_cancel=applying or (state.db_index_reload_task or state.db_edit_pending_auto_reload)
      and not (state.db_edit_path_task or state.db_edit_rescan_task
        or state.db_edit_cache_queue or state.db_update_task)
    if disable_cancel and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
    if r.ImGui_Button(ctx,(applying and (T('Applying scan results...')..'##db_cancel') or
        state.db_index_reload_task and 'Updating search index##db_cancel' or
        state.db_edit_path_task and 'Cancel path edit##db_cancel' or
        'Cancel scan / cache job##db_cancel'),delta_width+space+all_width,btn_h) and not disable_cancel then
      local cancelled,why
      local was_scanning=state.db_edit_rescan_task~=nil
      if was_scanning then cancelled,why=Editor.cancel_rescan(state.db_edit_rescan_task) end
      if state.db_edit_path_task then cancelled,why=Editor.cancel_path_edit(state.db_edit_path_task) end
      state.db_edit_path_task=nil
      state.db_edit_rescan_task=nil
      close_cache_queue(state)
      if was_scanning then
        state.db_edit_pending_auto_reload=nil
      end
      DatabaseUpdate.cancel(state)
      state.db_edit_cache_report_pending=nil
      state.db_edit_report=(cancelled==false) and ('Cancel/restore failed: '..tostring(why))
        or T('Scan/cache work cancelled. Completed Rescan changes will still be indexed automatically.')
    end
    if disable_cancel and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end
    if important and state.theme.PopButton then state.theme.PopButton(ctx) end
  elseif state.db_edit_draft then
    local draft=state.db_edit_draft
    local label=('Update Path (+%d / -%d)##db_update_paths'):format(#draft.added,#draft.removed)
    if r.ImGui_Button(ctx,label,delta_width+space+all_width,btn_h) then
      local task,why
      if model and model.engine_busy and model:engine_busy() then
        why=T('Saving recent SQLite changes to the database file. Try again in a moment.')
      else
        task,why=Editor.begin_path_batch(db,draft.added,draft.removed)
      end
      state.db_edit_path_task=task
      state.db_edit_report=task and T('Updating source folders...') or tostring(why)
    end
  else
    local confirm=state.theme and type(state.theme.PushButton)=='function'
      and pcall(state.theme.PushButton,ctx,'confirm')
    local cache_only=state.db_edit_cache_only==true
    local delta_label=cache_only and 'Build only changed##db_delta'
      or 'Rescan Missing & New##db_delta'
    local all_label=cache_only and 'Rebuild All##db_all' or 'Rescan All##db_all'
    if r.ImGui_Button(ctx,delta_label,delta_width,btn_h) then
      if cache_only then M.start_cache_only(state,model,db,'changed') else start_rescan(state,model,db,'changed') end
    end
    r.ImGui_SameLine(ctx,0,space)
    if r.ImGui_Button(ctx,all_label,all_width,btn_h) then
      if cache_only then M.start_cache_only(state,model,db,'all') else start_rescan(state,model,db,'all') end
    end
    if confirm and state.theme.PopButton then state.theme.PopButton(ctx) end
  end
  r.ImGui_SameLine(ctx,0,space)
  if busy and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
  local danger_colors=push_delete_colors(r,ctx)
  if r.ImGui_Button(ctx,'Delete DB',delete_width,btn_h) and not busy then state.db_edit_confirm='delete' end
  pop_delete_colors(r,ctx,danger_colors)
  if busy and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end

  if feedback_present then
    local can_reload=not (state.db_edit_path_task or state.db_edit_rescan_task
      or state.db_edit_cache_queue or state.db_update_task or state.db_index_reload_task)
      and state.db_edit_reload_db==db.path
    draw_feedback_panel(ctx,state,model,db,busy,can_reload)
  end
end

local function drawer_wanted(state,model)
  local db=selected(model)
  if not db then return false end
  return state.db_edit_confirm=='delete'
    or (state.db_edit_missing_roots and state.db_edit_missing_roots.db_path==db.path)
    or state.db_edit_path_task or state.db_edit_rescan_task
    or state.db_edit_cache_queue or state.db_update_task
    or state.db_index_reload_task or state.db_edit_pending_auto_reload
    or state.db_edit_reload_db==db.path
    or (type(state.db_edit_report)=='string' and state.db_edit_report~='')
end
local function clear_closed_editor(state)
  state.db_edit_draft=nil
  state.db_edit_new_path=''
  state._db_edit_focus_state=nil
  state.db_edit_paths_cache=nil
  state.db_edit_root_rename=nil
  state.db_edit_ui_error=nil
  state._db_edit_drawer_visible=nil
  state._db_edit_last_size=nil
  state._db_edit_path_fixed_height=nil
  state._db_edit_path_calibrated=nil
  state._db_edit_was_open=false
  -- Closing the editor only clears its local drawer. Pending index reload
  -- and the topbar completion notice are independent of this window.
  state.db_edit_confirm=nil
  state.db_edit_missing_roots=nil
  state.db_edit_report=nil
  state.db_edit_summary=nil
  -- Preserve a failed auto-reload's manual retry target across window close.
end
-- Clamp the floating editor to the CURRENT monitor's work rectangle.
-- The notification still takes exactly 250px, but if there isn't enough
-- vertical screen space, the PATH TABLE (which has its own ScrollY) yields
-- the extra space rather than forcing a scrollbar on the whole editor.
local function monitor_work(r,ctx,last)
  if last and type(r.my_getViewport)=='function' and last.x and last.y then
    local x,y,w,h=last.x,last.y,last.w,last.h
    local ok,l,t,rr,b=pcall(r.my_getViewport,x,y,x+w,y+h,x,y,x+w,y+h,true)
    if ok and type(l)=='number' and type(t)=='number'
        and type(rr)=='number' and type(b)=='number' and rr>l and b>t then
      return {x=l,y=t,w=rr-l,h=b-t}
    end
  end
  return ViewportSafe.rect(r,ctx,'main','work','ui/windows/database_manager.lua:monitor_work')
end

function M.draw(ctx,state,model)
  if not state.db_edit_window_open then
    clear_closed_editor(state)
    return
  end
  local r=reaper
  local opening=not state._db_edit_was_open
  local visible_drawer=not not drawer_wanted(state,model)
  local old_drawer=state._db_edit_drawer_visible
  local transitioning=not opening and old_drawer~=nil and old_drawer~=visible_drawer
  local base=state._db_edit_base_size
  local last=state._db_edit_last_size
  if not base and last then
    base={w=last.w,h=math.max(MIN_WIN_H,last.h-(old_drawer and FEEDBACK_HEIGHT or 0))}
  end
  local work=monitor_work(r,ctx,last)
  local max_h=work and math.max(MIN_WIN_H,math.floor(work.h-32)) or 1600
  local effective_min_h=MIN_WIN_H+(visible_drawer and FEEDBACK_HEIGHT or 0)

  if (opening or transitioning) and type(r.ImGui_SetNextWindowSize)=='function' then
    local w=base and base.w or 700
    local desired=(base and base.h or 500)+(visible_drawer and FEEDBACK_HEIGHT or 0)
    local h=math.max(effective_min_h,math.min(max_h,desired))
    if work then w=math.min(w,math.max(MIN_WIN_W,work.w-32)) end
    r.ImGui_SetNextWindowSize(ctx,w,h,
      type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0)
    if last and work and type(r.ImGui_SetNextWindowPos)=='function'
        and type(last.x)=='number' and type(last.y)=='number' then
      local x=math.min(math.max(last.x,work.x+8),work.x+work.w-w-8)
      local y=math.min(math.max(last.y,work.y+8),work.y+work.h-h-8)
      r.ImGui_SetNextWindowPos(ctx,x,y,
        type(r.ImGui_Cond_Always)=='function' and r.ImGui_Cond_Always() or 0)
    end
  elseif type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,700,500,
      type(r.ImGui_Cond_FirstUseEver)=='function' and r.ImGui_Cond_FirstUseEver() or 0)
  end
  state._db_edit_was_open=true
  state._db_edit_drawer_visible=visible_drawer
  if r.ImGui_SetNextWindowSizeConstraints then
    r.ImGui_SetNextWindowSizeConstraints(ctx,MIN_WIN_W,math.min(max_h,effective_min_h),1800,max_h)
  end
  if FocusReturn.consume_imgui_focus(state,r,'db_editor') and
      type(r.ImGui_SetNextWindowFocus)=='function' then
    r.ImGui_SetNextWindowFocus(ctx)
  end
  local visible=WindowChrome.begin_modal(ctx,'Edit & Rescan##jkk_db_editor')
  if (opening or transitioning) and visible and type(r.ImGui_SetScrollY)=='function' then
    r.ImGui_SetScrollY(ctx,0)
  end
  if visible and type(r.ImGui_GetWindowSize)=='function' then
    local w,h=r.ImGui_GetWindowSize(ctx)
    if type(w)=='number' and type(h)=='number' and w>0 and h>0 then
      local x,y
      if type(r.ImGui_GetWindowPos)=='function' then
        x,y=r.ImGui_GetWindowPos(ctx)
      end
      state._db_edit_last_size={w=w,h=h,x=x,y=y}
      if not (opening or transitioning) then
        local clipped=visible_drawer and base and h<base.h+FEEDBACK_HEIGHT-1
        if not clipped then
          state._db_edit_base_size={w=w,h=math.max(MIN_WIN_H,h-(visible_drawer and FEEDBACK_HEIGHT or 0))}
        end
      elseif not state._db_edit_base_size then
        state._db_edit_base_size={w=w,h=math.max(MIN_WIN_H,h-(visible_drawer and FEEDBACK_HEIGHT or 0))}
      end
    end
  end
  if visible then
    FocusReturn.observe_window(state,r,ctx,'db_editor')
    local success,message=xpcall(function()
      if WindowChrome.header(ctx,'Edit & Rescan','db_editor',state) then
        state.db_edit_window_open=false;state.db_edit_confirm=nil
      end
      local focus_flags=r.ImGui_FocusedFlags_RootAndChildWindows
        and r.ImGui_FocusedFlags_RootAndChildWindows() or 0
      if r.ImGui_IsWindowFocused and r.ImGui_IsWindowFocused(ctx,focus_flags)
        and r.ImGui_IsKeyPressed and r.ImGui_Key_Escape
        and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
        state.db_edit_window_open=false;state.db_edit_confirm=nil
      end
      if state.db_edit_ui_error then
        r.ImGui_TextWrapped(ctx,T('Database editor encountered an error: ')..tostring(state.db_edit_ui_error))
        if r.ImGui_Button(ctx,'Retry Database Editor##db_retry') then
          state.db_edit_ui_error=nil;state.db_edit_paths_cache=nil
        end
      else
        editor_contents(ctx,state,model)
      end
    end,debug.traceback)
    if not success then
      state.db_edit_report='Editor UI error: '..tostring(message)
      state.db_edit_ui_error=tostring(message)
    end
    WindowChrome.end_modal(ctx,not state.db_edit_window_open)
  end
  if not state.db_edit_window_open then clear_closed_editor(state) end
end

function M.cancel_pending(state)
  if state.db_edit_path_task then
    Editor.cancel_path_edit(state.db_edit_path_task)
    state.db_edit_path_task=nil
  end
  if state.db_edit_rescan_task then
    Editor.cancel_rescan(state.db_edit_rescan_task)
    state.db_edit_rescan_task=nil
  end
  close_cache_queue(state)
  state.db_edit_cache_report_pending=nil
end
return M
