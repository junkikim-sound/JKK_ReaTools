-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- Cache and audit maintenance. Never modify .ReaperFileList, REAPER.ini or audio.
-- Audits the JKK catalog and builds caches for its media paths.
-- Filesystem audit, native peak builds and optional FFT caches run in small
-- pieces during UI defer frames, with a cancel button and deterministic cleanup.
local Waveform=require('visualizer.core.waveform')
local Spectrogram=require('visualizer.spectrogram.spectrogram')
local FFTCache=require('visualizer.cache.spectrogram_cache')
local SearchTabs=require('ui.search.tabs')
local PeakRebuild=require('visualizer.core.peak_rebuild')
local MediaTypes=require('database.metadata.media_types')
local Native=require('native.audio_batch')
local Analyzer=require('sound_character.analyzer')
local Metadata=require('database.metadata.metadata_reader')
local M={}
local function clock() return reaper and reaper.time_precise and reaper.time_precise() or os.clock() end
local function norm(path) return tostring(path or ''):gsub('\\','/'):lower() end
local function extension(path) return tostring(path or ''):match('%.([^%.\\/]+)$') end
local function valid_source(model)
  if model.selection_mode~='single' or not model.selected_database then
    return nil,T('Select a JKK database to check.')
  end
  return model.selected_database
end
local function scope_items(reader, dedupe)
  local pages, seen, loaded = {}, {}, 0
  local size = 64
  return setmetatable({}, {
    __len = function() return reader.total end,
    __index = function(_, i)
      if i < 1 or i > reader.total then return nil end
      local page = (i - 1) // size + 1
      while loaded < page do
        local rows, err = reader:read(size)
        if not rows then error(err, 0) end
        for j, item in ipairs(rows) do
          local key = item and norm(item.path)
          if not key or key == '' or (dedupe and seen[key]) then rows[j] = { scope_skip = true }
          elseif dedupe then seen[key] = true end
        end
        loaded = loaded + 1
        pages[loaded], pages[loaded - 2] = rows, nil
      end
      return pages[page][(i - 1) % size + 1] or { scope_skip = true }
    end,
  })
end
function M.reload_index(state,model)
  local db,err=valid_source(model)
  if not db then return nil,err end
  local current=SearchTabs.capture(state,model)
  local _,reload_err=model:reload()
  if reload_err then return nil,reload_err end
  if current then
    local _,restore_err=SearchTabs.apply(state,model,current,false)
    if restore_err then return nil,restore_err end
  end
  return true
end
function M.start(state,model,options)
  if state.db_update_task then return nil,T('An update is already running') end
  options=options or {}
  local db,err
  local scope=options.scope or 'library'
  if scope=='results' then scope='matched' end
  if scope=='database' then scope='library' end
  local mode=options.mode or 'audit'
  if mode~='audit' and mode~='peak' and mode~='fft' and mode~='both' then return nil,'Unknown update mode' end
  if mode=='audit' then
    db,err=valid_source(model)
    if not db then return nil,err end
  end
  local candidates,reader=options.items,options.reader
  if not candidates and not reader then reader,err=model:open_scope(scope,{path=options.path}) end
  if reader then candidates=scope_items(reader,true) end
  if not candidates then return nil,err or T('Could not read the selected files') end
  local items
  if reader or options.items_unique then
    -- Rescan supplies an already de-duplicated, stable list assembled in
    -- previous frames. Avoid a second large copy and path-normalization pass.
    items=candidates
  else
    items={}
    local known={}
    for _,item in ipairs(candidates) do
      local path=item and item.path
      if type(path)=='string' and path~='' and not known[norm(path)] then
        items[#items+1]=item;known[norm(path)]=true
      end
    end
  end
  if #items==0 then if reader then reader:close() end;return nil,T('No files in the selected scope') end
  -- A combined job runs Peaks then Spectrogram, using one progress counter
  -- and one shared cancellation point across both phases.
  local next_mode=mode=='both' and 'fft' or nil
  if mode=='both' then mode='peak' end
  local task={mode=mode,items=items,reader=reader,index=1,total=#items,processed=0,errors=0,
    new_files=0,missing_files=0,extra_paths={},skipped=0,found={},stage='work',
    scope=scope,db=db,model=model,next_mode=next_mode,
    overall_offset=options.overall_offset or 0,
    overall_total=options.overall_total or (#items*(next_mode and 2 or 1)),
    errors_prior=options.errors_prior or 0,skipped_prior=options.skipped_prior or 0,
    overwrite=options.overwrite==true,
    original_options={quality='detail',items_unique=options.items_unique==true,
      overwrite=options.overwrite==true,scope=options.scope or 'database'},
  }
  if mode=='audit' then
    task.stage='scan'
    task.queue={}
    task.queue_pos=1
    task.known={}
    local source_db
    for _,parsed in ipairs(model.parsed_databases or {}) do
      if parsed.source_database==db then source_db=parsed break end
    end
    for _,folder in ipairs(source_db and source_db.paths or {}) do
      if type(folder)=='string' and folder~='' then task.queue[#task.queue+1]=folder end
    end
    if #task.queue==0 then if reader then reader:close() end;return nil,T('Add a source folder to check this JKK database.') end
  elseif mode=='fft' then
    task.quality='detail'
    task.fft_columns_per_tick=8
    task.cache_options=state.layout_profiles and state.layout_profiles.spectrogram_cache
    local engine=require('visualizer.core.engine')
    task.fft_config=engine.QUALITY.detail
    task.overwrite=options.overwrite==true
    task.stage='fft'
  elseif mode=='peak' then task.stage='peak' end
  state.db_update_report=nil
  state.db_update_task=task
  return task
end

function M.context_action(ctx, id)
  local r=reaper
  local suffix='##maintenance_'..id
  for _,overwrite in ipairs({false,true}) do
    local coverage=overwrite and 'all' or 'missing and new'
    if r.ImGui_Selectable(ctx,':: Rebuild '..coverage..' (.reapeaks)'..suffix) then
      return 'peak',overwrite
    end
    if r.ImGui_Selectable(ctx,':: Rebuild '..coverage..' (.jkksp)'..suffix) then
      return 'fft',overwrite
    end
    if r.ImGui_Selectable(ctx,':: Analyze '..coverage..suffix) then
      return 'analyze',overwrite
    end
  end
end

function M.start_results(state,model,mode,overwrite,scope,options)
  -- Do not race a source DB transaction or its pending automatic index reload.
  if state.db_edit_rescan_task or state.db_edit_path_task
      or state.db_edit_cache_queue or state.db_edit_pending_auto_reload
      or state.db_index_reload_task then
    return nil,T('Wait until the database operation has finished')
  end
  if state.db_update_task then return nil,T('An update is already running') end
  if mode~='peak' and mode~='fft' and mode~='both' and mode~='rescan' then
    return nil,T('Choose Peaks, Spectrogram or Both')
  end
  if mode=='rescan' then
    if model.engine~='sqlite' or not model.sqlite or not model.index then
      return nil,T('Rescan current results requires a loaded SQLite catalog')
    end
    if type(model.column_config)~='table' or type(model.column_config.columns)~='table' then
      return nil,T('Column Manager configuration was not loaded; metadata scan cancelled to prevent empty results')
    end
    if not Metadata.available(reaper) then return nil,T('REAPER metadata APIs are unavailable') end
  end
  scope=scope or 'matched'
  options=options or {}
  if mode=='rescan' then
    local reader,err=model:open_scope(scope,{members_only=true,path=options.path})
    if not reader then return nil,err end
    if reader.total==0 then reader:close();return nil,T('No catalog files in the current results') end
    local items=scope_items(reader,false)
    local task={mode=mode,scope=scope,items=items,reader=reader,model=model,catalog=model.sqlite.catalog,
      plan=Metadata.plan(model.column_config),stage='work',index=1,total=#items,
      processed=0,errors=0,skipped=0,updated=0}
    state.db_update_report=nil
    state.db_update_task=task
    return task
  end
  return M.start(state,model,{mode=mode,scope=scope,path=options.path,items=options.items,
    quality='detail',overwrite=overwrite==true})
end

function M.progress(task)
  if not task then return 0 end
  local total=math.max(1,task.overall_total or task.total or 1)
  if task.mode=='audit' then
    if task.index<=#task.items then
      return math.min(0.8,(task.processed or 0)/math.max(1,task.total)*0.8)
    end
    -- Number of directories is unknown until scanning completes. Keep the
    -- progress below 100% until the queue is actually empty.
    local done=task.scanned_dirs or 0
    local remaining=math.max(0,#(task.queue or {})-(task.queue_pos or 1)+1)
    return math.min(0.99,0.8+0.19*done/math.max(1,done+remaining))
  end
  return math.max(0,math.min(1,((task.overall_offset or 0)+(task.processed or 0))/total))
end
function M.status(task)
  if not task then return nil end
  local names={peak='Waveform caches',fft='Spectrogram caches',audit='Scan folders',rescan='Rescan current results'}
  local item=task.current_item
  local filename=item and tostring(item.filename or item.path or ''):match('[^/\\]+$') or ''
  if task.mode=='audit' and task.index>task.total then filename='Scanning folders' end
  -- Truncate by Unicode codepoints when possible, never split a Korean
  -- filename inside a multibyte UTF-8 character.
  local count=utf8 and utf8.len and utf8.len(filename)
  if count and count>38 then
    filename=filename:sub(1,utf8.offset(filename,26)-1)..'...'..filename:sub(utf8.offset(filename,-9))
  elseif not count and #filename>60 then filename=filename:sub(1,57)..'...' end
  local now=(task.overall_offset or 0)+(task.processed or 0)
  local total=task.overall_total or task.total or 0
  local scopes={selected='Selected files',displayed='Displayed',matched='All matches',folder='Folder',library='Library'}
  return string.format('%s · %s  %d / %d  %s',names[task.mode] or task.mode,scopes[task.scope] or task.scope or '',now,total,filename)
end
local function close_current(task)
  if task.handle then Waveform.close(task.handle);task.handle=nil end
  if task.peak_backup then
    local ok,err=PeakRebuild.finish(task.peak_backup,task.peak_completed==true)
    if not ok then task.errors=(task.errors or 0)+1;task.last_cache_error=err end
    task.peak_backup=nil;task.peak_completed=nil
  end
  if task.spectrogram then Spectrogram.close(task.spectrogram);task.spectrogram=nil end
end
local function refresh_rescan_results(task)
  if task.mode~='rescan' or task.updated==0 then return end
  if not task.model.sqlite or task.model.sqlite.catalog~=task.catalog then return end
  local called,result,err=pcall(task.model.refresh,task.model,nil,{quiet=true})
  if not called or not result then return tostring(called and err or result) end
end
function M.cancel(state)
  local task=state.db_update_task
  if not task then return end
  if task.native_fft then Native.cancel(task.native_fft.job) end
  close_current(task)
  if task.reader then task.reader:close() end
  state.db_update_task=nil
  state.db_update_report=string.format(T('Cancelled %s after %d / %d items'),task.mode,task.processed,task.total)
  local why=refresh_rescan_results(task)
  if why then state.db_update_report=state.db_update_report..' '..why end
end
local function finish(state,task)
  if task.native_fft then Native.cancel(task.native_fft.job) end
  close_current(task)
  state.db_update_task=nil
  if task.next_mode and not task.error_message then
    local o=task.original_options or {}
    if task.reader then
      local ok,why=task.reader:rewind()
      if not ok then task.reader:close();state.db_update_report=tostring(why);return end
    end
    local next_task,err=M.start(state,task.model,{mode=task.next_mode,scope=task.scope,
      items=task.items,reader=task.reader,items_unique=o.items_unique,quality=o.quality,overwrite=o.overwrite,
      overall_offset=(task.overall_offset or 0)+task.total,
      overall_total=task.overall_total,
      errors_prior=(task.errors_prior or 0)+task.errors,
      skipped_prior=(task.skipped_prior or 0)+task.skipped})
    if next_task then return end
    if task.reader then task.reader:close() end
    state.db_update_report='Next phase failed: '..tostring(err)
    return
  end
  if task.reader then task.reader:close() end
  if task.mode=='audit' then
    state.db_update_report=T('Found %d new files and %d missing files across %d folders.'):format(task.new_files,task.missing_files,task.scanned_dirs or 0)
  elseif task.mode=='rescan' then
    local why=refresh_rescan_results(task)
    state.db_update_report=string.format(T('Rescan current results: %d checked; %d updated; %d errors'),
      task.processed,task.updated,task.errors)
    local detail=why or task.error_message
    if detail then state.db_update_report=state.db_update_report..' '..detail end
  else
    state.db_update_report=string.format(T('%s: %d / %d finished; %d unsupported/errors; %d skipped%s'),task.mode,task.processed,task.total,(task.errors_prior or 0)+task.errors,(task.skipped_prior or 0)+task.skipped,
      task.mode=='fft' and string.format(' (fast cache hits: %d)',task.cache_fast_hits or 0) or '')
    if task.error_message then state.db_update_report=state.db_update_report..' '..task.error_message end
  end
end
-- Limit audit work per UI frame; a single huge directory must not freeze
-- the progress bar for several seconds.
local function tick_audit(task)
  local r=reaper
  if task.index<=#task.items then
    local item=task.items[task.index]
    task.index=task.index+1
    if item and item.path then
      task.known[norm(item.path)]=true
      local f=io.open(item.path,'rb')
      if f then f:close() else task.missing_files=task.missing_files+1 end
    end
    task.processed=task.processed+1
    return
  end
  if not (r and r.EnumerateFiles and r.EnumerateSubdirectories) then
    task.stage='done';task.errors=task.errors+1;return
  end
  if not task.current_dir then
    while true do
      local folder=task.queue[task.queue_pos or 1]
      if not folder then task.stage='done';return end
      task.queue_pos=(task.queue_pos or 1)+1
      local key=norm(folder)
      if not task.found[key] then
        task.found[key]=true
        task.current_dir=folder
        task.file_cursor=0
        task.sub_cursor=0
        task.scan_phase='files'
        break
      end
    end
  end
  local folder=task.current_dir
  if task.scan_phase=='files' then
    for _=1,100 do
      local file=r.EnumerateFiles(folder,task.file_cursor)
      if not file then task.scan_phase='dirs';break end
      task.file_cursor=task.file_cursor+1
      local file_path=folder:gsub('[/\\]+$','')..'/'..file
      local ext=extension(file_path)
      if MediaTypes.is_media(file_path) and not task.known[norm(file_path)] then
        task.new_files=task.new_files+1
      end
    end
    return
  end
  for _=1,100 do
    local sub=r.EnumerateSubdirectories(folder,task.sub_cursor)
    if not sub then
      task.scanned_dirs=(task.scanned_dirs or 0)+1
      task.current_dir=nil
      if task.scanned_dirs>100000 then task.stage='done';task.errors=task.errors+1 end
      return
    end
    task.sub_cursor=task.sub_cursor+1
    task.queue[#task.queue+1]=folder:gsub('[/\\]+$','')..'/'..sub
  end
end
local function tick_peak(task)
  local item=task.items[task.index]
  if not item then task.stage='done';return end
  if item.scope_skip then task.skipped=task.skipped+1;task.index=task.index+1;task.processed=task.processed+1;return end
  if not task.handle then
    if task.overwrite then
      local ticket,backup_err=PeakRebuild.begin(item.path)
      if backup_err then
        task.errors=task.errors+1
        task.last_cache_error=backup_err
        task.index=task.index+1;task.processed=task.processed+1
        return
      end
      task.peak_backup=ticket
      task.peak_completed=false
    end
    local handle=Waveform.open(item.path)
    if not handle then
      task.errors=task.errors+1;close_current(task)
      task.index=task.index+1;task.processed=task.processed+1;return
    end
    task.handle=handle
    local remaining=Waveform.begin_build(handle)
    if remaining==nil then task.errors=task.errors+1;close_current(task)
    elseif remaining<=0 then task.skipped=task.skipped+1;close_current(task) end
    if not task.handle then task.index=task.index+1;task.processed=task.processed+1 end
    return
  end
  -- Native REAPER peak API is already optimized, but running just ONE
  -- BuildPeaks(src,1) call per defer frame underutilized fast CPUs. Execute
  -- at most four steps per UI frame, stopping early after ~7 ms to keep the
  -- browser responsive and allow cancellation between frame batches.
  local clock=reaper and type(reaper.time_precise)=='function' and reaper.time_precise or os.clock
  local began=clock()
  local remaining
  for _=1,4 do
    remaining=Waveform.step_build(task.handle)
    if remaining==nil or remaining<=0 or clock()-began>=0.007 then break end
  end
  if remaining==nil then task.errors=task.errors+1;close_current(task)
  elseif remaining<=0 then task.peak_completed=true;close_current(task) else return end
  task.index=task.index+1;task.processed=task.processed+1
end
local function tick_fft(task)
  local item=task.items[task.index]
  if not item then task.stage='done';return end
  if item.scope_skip then task.skipped=task.skipped+1;task.index=task.index+1;task.processed=task.processed+1;return end
  if not task.spectrogram then
    local ext=tostring(extension(item.path) or ''):lower()
    if ext~='wav' and ext~='wave' then
      task.skipped=task.skipped+1;task.index=task.index+1;task.processed=task.processed+1;return
    end
    local technical=item.technical or {}
    local duration=tonumber(technical.duration_seconds)
    local cfg=task.fft_config
    -- Fast path for repeated bulk cache builds: test the cache BEFORE
    -- allocating a streaming WAV reader / FFT job. Only use parsed,
    -- actually stored audio properties; never guess from the filename.
    -- Cache.load validates source fingerprints and the full analysis key.
    if not task.overwrite then
      local sr=tonumber(technical.sample_rate)
      local ch=tonumber(technical.channels)
      if duration and duration>0 and sr and sr>50 and ch and ch>=1 then
        local cached=FFTCache.has(item.path,{
          start_time=0,end_time=duration,columns=cfg.columns,rows=cfg.rows,
          fft_size=cfg.fft_size,sample_rate=sr,channel_count=ch,
          analysed_channel_count=math.min(ch,8),
          min_frequency=25,max_frequency=math.min(20000,sr*0.5),
          floor_db=-84,ceiling_db=-12,
        },task.cache_options)
        if cached then
          task.cache_fast_hits=(task.cache_fast_hits or 0)+1
          task.skipped=task.skipped+1
          task.index=task.index+1
          task.processed=task.processed+1
          return
        end
      end
    end
    local job=Spectrogram.create(item.path,{columns=cfg.columns,rows=cfg.rows,
      fft_size=cfg.fft_size,start_time=0,end_time=duration,
      min_frequency=25,max_frequency=20000,max_channels=8,max_fft_channels=2,
      floor_db=-84,ceiling_db=-12})
    if not job then task.errors=task.errors+1;task.index=task.index+1;task.processed=task.processed+1;return end
    task.spectrogram=job
    if not task.overwrite then
      local cached=FFTCache.load(item.path,job,task.cache_options)
      if cached then task.skipped=task.skipped+1;close_current(task);
        task.index=task.index+1;task.processed=task.processed+1;return end
    end
  end
  local job=task.spectrogram
  -- Formerly ONE FFT column per defer frame: 256 frames/file regardless of
  -- CPU speed. Process an adaptive batch while targeting ~10 ms of UI work.
  local clock=reaper and type(reaper.time_precise)=='function' and reaper.time_precise or os.clock
  local began=clock()
  local amount=task.fft_columns_per_tick or 8
  local ok,complete=pcall(Spectrogram.step,job,amount)
  local elapsed=math.max(0,clock()-began)
  task.last_fft_batch_ms=elapsed*1000
  if elapsed>0.014 then
    task.fft_columns_per_tick=math.max(1,math.floor(amount*0.65))
  elseif elapsed<0.006 then
    task.fft_columns_per_tick=math.min(16,amount+2)
  end
  if not ok or complete==nil then task.errors=task.errors+1;close_current(task)
  elseif complete then
    local saved_ok,saved=pcall(FFTCache.save,item.path,job,task.cache_options,nil,task.overwrite)
    if not saved_ok or not saved then
      task.errors=task.errors+1
      task.last_cache_error=T('Could not save spectrogram cache: ')..tostring(item.path)
    elseif task.overwrite then
      require('visualizer.core.engine').invalidate_spectrogram_memory({item.path})
    end
    close_current(task)
  else return end
  task.index=task.index+1;task.processed=task.processed+1
end

local function fft_options(cfg,duration,rate,channels)
  return {start_time=0,end_time=duration,columns=cfg.columns,rows=cfg.rows,fft_size=cfg.fft_size,
    sample_rate=rate,channel_count=channels,analysed_channel_count=math.min(channels,8),
    min_frequency=25,max_frequency=math.min(20000,rate*.5),floor_db=-84,ceiling_db=-12}
end

local function tick_native_fft(task)
  if task.native_fft_disabled or not Native.available() then tick_fft(task);return end
  if task.index>#task.items then task.stage='done';return end
  local batch=task.native_fft
  if not batch then
    batch={first=task.index,next=task.index,inputs={},entries={}}
    task.native_fft=batch
  end
  local started=clock()
  if not batch.prepared then
    local last=math.min(#task.items,batch.first+23)
    while batch.next<=last do
      local item=task.items[batch.next]
      local ext=(extension(item.path) or ''):lower()
      local entry={}
      if item.scope_skip or (ext~='wav' and ext~='wave') then
        entry.skip=true
      else
        local tech=item.technical or {}
        local duration=tonumber(tech.duration_seconds)
        local rate,channels=tonumber(tech.sample_rate),tonumber(tech.channels)
        if not task.overwrite and duration and duration>0 and rate and rate>50 and channels and channels>0
            and FFTCache.has(item.path,fft_options(task.fft_config,duration,rate,channels),task.cache_options) then
          entry.skip=true;entry.hit=true
        else
          batch.inputs[#batch.inputs+1]=item
          entry.slot=#batch.inputs
        end
      end
      batch.entries[#batch.entries+1]=entry
      batch.next=batch.next+1
      if clock()-started>=.007 then return end
    end
    batch.prepared=true
    if #batch.inputs>0 then
      batch.job=Native.start('spectrogram',batch.inputs,task.fft_config)
      if not batch.job then task.native_fft=nil;task.native_fft_disabled=true end
      return
    end
    batch.results={}
  end
  if not batch.results then
    local results=Native.poll(batch.job)
    if results==nil then return end
    if not results then task.native_fft=nil;task.native_fft_disabled=true;return end
    batch.results=results
  end
  while task.index<batch.next do
    local entry=batch.entries[task.index-batch.first+1]
    local item=task.items[task.index]
    local result=entry.slot and batch.results[entry.slot]
    local saved=false
    if entry.skip then
      task.skipped=task.skipped+1
      if entry.hit then task.cache_fast_hits=(task.cache_fast_hits or 0)+1 end
      saved=true
    elseif result and not entry.fallback then
      local signature=Analyzer.signature(item.path)
      if signature and result.signature~='' and signature:sub(1,#result.signature)==result.signature then
        local opts=fft_options(task.fft_config,result.duration,result.rate,result.channels)
        saved=FFTCache.save_payload(item.path,opts,result.payload,task.cache_options,nil,task.overwrite)
        if saved and task.overwrite then
          require('visualizer.core.engine').invalidate_spectrogram_memory({item.path})
        end
      end
    end
    if saved then task.index=task.index+1;task.processed=task.processed+1
    else
      -- Keep unsupported PCM variants and unusual sources on the original decoder.
      entry.fallback=true
      tick_fft(task)
      if task.spectrogram then return end
    end
    if clock()-started>=.007 then return end
  end
  task.native_fft=nil
end

local function tick_peak_batch(task)
  local started=clock()
  for _=1,32 do
    local index,handle=task.index,task.handle
    tick_peak(task)
    if task.stage=='done' or clock()-started>=.007 then return end
    -- A file still building used its existing per-file step allowance.
    if handle and handle==task.handle and index==task.index then return end
  end
end

local function tick_result_rescan(task)
  if not task.model.sqlite or task.model.sqlite.catalog~=task.catalog then error('The catalog changed during Rescan',0) end
  local engine=require('ui.model.sqlite_engine')
  local changes={}
  local started=clock()
  for _=1,8 do
    local item=task.items[task.index]
    if not item then break end
    if item.scope_skip then task.skipped=task.skipped+1
    else
      local change,err=engine.prepare_result_rescan(task.model,item.id,item.path,task.plan)
      if change then changes[#changes+1]=change
      elseif change==nil then task.errors=task.errors+1;task.error_message=tostring(err) end
    end
    task.index=task.index+1
    task.processed=task.processed+1
    if clock()-started>=0.005 then break end
  end
  local committed,why=engine.commit_result_rescan(task.model,changes)
  if not committed then error(why or 'Could not update catalog records',0) end
  task.updated=task.updated+#changes
  if task.index>task.total then task.stage='done' end
end

function M.tick(state)
  local task=state.db_update_task
  if not task then return end
  local ok,err=pcall(function()
    task.current_item=task.items[task.index]
    if task.mode=='audit' then tick_audit(task)
    elseif task.mode=='peak' then tick_peak_batch(task)
    elseif task.mode=='fft' then tick_native_fft(task)
    elseif task.mode=='rescan' then tick_result_rescan(task) end
  end)
  if not ok then task.errors=task.errors+1;task.error_message=tostring(err);task.stage='done' end
  -- Cache building never changes MediaDB records; do not parse a large DB
  -- just to refresh a folder tree while the cache progress UI is running.
  if task.stage=='done' then finish(state,task) end
end
-- Embedded under Edit & Rescan, so only one window owns DB actions.
function M.draw_contents(ctx,state,model)
  local r=reaper
    r.ImGui_Text(ctx,'1. DB Rescan')
    local available=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 470
    local half=math.max(160,(available-10)/2)
    if r.ImGui_Button(ctx,'Reload List##db_reload',half,30) then
      local ok,err=M.reload_index(state,model)
      state.db_update_report=ok and T('JKK search index refreshed.') or tostring(err)
    end
    r.ImGui_SameLine(ctx,0,10)
    if r.ImGui_Button(ctx,'Check Changes##db_audit',half,30) then
      local _,err=M.start(state,model,{mode='audit'})
      if err then state.db_update_report=err end
    end
    r.ImGui_TextWrapped(ctx,T('To update the JKK database, choose Rescan Missing & New in Edit & Rescan.'))
    r.ImGui_Separator(ctx)
    r.ImGui_Text(ctx,T('2. Build Waveform / Spectrogram Cache'))
    local _,peak=r.ImGui_Checkbox(ctx,T('Waveform Caches (.reapeaks)'),state.db_update_peaks==true)
    state.db_update_peaks=peak
    local _,fft=r.ImGui_Checkbox(ctx,T('Spectrogram Caches (.jkksp)'),state.db_update_fft==true)
    state.db_update_fft=fft
    -- Default checked: reuse all valid caches; rebuild missing/stale only.
    if state.db_update_changed_only==nil then state.db_update_changed_only=true end
    local _,changed_only=r.ImGui_Checkbox(ctx,T('Rebuild only changed & new'),state.db_update_changed_only)
    state.db_update_changed_only=changed_only
    if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
      and type(r.ImGui_SetTooltip)=='function' then
      r.ImGui_SetTooltip(ctx,T('Checked: reuse valid spectrogram caches and existing REAPER peaks. Unchecked: rebuild spectrogram caches. Waveform peaks follow REAPER native cache rules.'))
    end
    local push=state.theme and type(state.theme.PushButton)=='function' and pcall(state.theme.PushButton,ctx,'important')
    if r.ImGui_Button(ctx,'Build##db_start',half,34) then
      local mode=peak and (fft and 'both' or 'peak') or (fft and 'fft' or nil)
      if mode then
        local _,err=M.start(state,model,{mode=mode,
          quality='detail',overwrite=not changed_only})
        if err then state.db_update_report=err end
      else state.db_update_report=T('Select Waveform Caches or Spectrogram Caches.') end
    end
    if push then pcall(state.theme.PopButton,ctx) end
    r.ImGui_SameLine(ctx,0,10)
    if state.db_update_task then
      if r.ImGui_Button(ctx,'Cancel##db_cancel',half,34) then M.cancel(state) end
    else
      r.ImGui_TextDisabled(ctx,'Idle')
    end
    if state.db_update_report then
      local message=tostring(state.db_update_report)
      if #message>280 then message=message:sub(1,277)..'...' end
      r.ImGui_TextWrapped(ctx,message)
    end

end
local WindowChrome=require('ui.window.chrome')
local FocusReturn=require('ui.window.focus_return')
local WIN_DEFAULT_W,WIN_DEFAULT_H=510,345
local WIN_MIN_W,WIN_MIN_H=440,300
function M.draw_window(ctx,state,model)
  if not state.db_update_window_open then return end
  local r=reaper
  if r.ImGui_SetNextWindowSize then
    local cond=type(r.ImGui_Cond_FirstUseEver)=='function' and r.ImGui_Cond_FirstUseEver() or 0
    r.ImGui_SetNextWindowSize(ctx,540,395,cond)
  end
  if r.ImGui_SetNextWindowSizeConstraints then
    r.ImGui_SetNextWindowSizeConstraints(ctx,470,330,1800,1200)
  end
  if FocusReturn.consume_imgui_focus(state,r,'db_update') and
      type(r.ImGui_SetNextWindowFocus)=='function' then
    r.ImGui_SetNextWindowFocus(ctx)
  end
  local visible=WindowChrome.begin_modal(ctx,'Update DB##jkk_db_update')
  if visible then
    FocusReturn.observe_window(state,r,ctx,'db_update')
    if WindowChrome.header(ctx,'Update DB','db_update',state) then state.db_update_window_open=false end
    if r.ImGui_IsKeyPressed and r.ImGui_Key_Escape and
        r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
      state.db_update_window_open=false
    end
    M.draw_contents(ctx,state,model)
    WindowChrome.end_modal(ctx,not state.db_update_window_open)
  end
end

return M
