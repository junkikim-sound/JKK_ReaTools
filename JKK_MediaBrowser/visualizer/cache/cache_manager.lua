-- @noindex
-- JKK Cache Manager Phase 2: manual discovery, safe registration and cleanup.
-- No implicit directory scan, deletion, source editing, or .reapeaks access.
local Registry=require('visualizer.cache.cache_registry')
local M={}
M.VERSION='1.0.0'
M.MAX_SCAN_FILES=120000
M.MAX_SCAN_FOLDERS=20000
M.MAX_CANDIDATES=20000
local MAGIC='JKKSP02\n'
local function norm(s) return tostring(s or ''):gsub('\\','/'):lower() end
local function is_cache(s) return type(s)=='string' and s:lower():match('%.jkksp$')~=nil end
local function join(a,b) return a:gsub('[/\\]+$','')..'/'..b end
M.normalize=norm
local function absolute(s)
  return type(s)=='string' and (#s>1) and (s:match('^%a:[/\\]') or s:match('^[/\\][/\\]') or s:match('^/')) ~= nil
end

-- Inexpensive format/owner probe; validates the first record as well as magic.
-- Does not decode spectral data or open the original media file.
function M.probe(path)
  if not absolute(path) or not is_cache(path) then return nil,'NOT_JKKSP_PATH' end
  local f=io.open(path,'rb')
  if not f then return nil,'MISSING_OR_UNMOUNTED' end
  local result,why
  local ok,err=pcall(function()
    local magic=f:read(8)
    if magic~=MAGIC then why='NOT_JKKSP02';return end
    local owner=f:read('*l')
    if not absolute(owner) or #owner>4096 or owner:find('[\r\n]') then
      why='INVALID_OWNER';return
    end
    local size=f:seek('end') or 0
    f:seek('set',8+#owner+1)
    local header=f:read(8)
    if not header or #header~=8 then why='NO_RECORD';return end
    local key_size,data_size=string.unpack('<I4I4',header)
    if key_size<5 or key_size>4096 or data_size<1 or data_size>3000000 then
      why='INVALID_RECORD_LENGTH';return
    end
    if (f:seek() or 0)+key_size+data_size>size then
      why='TRUNCATED_RECORD';return
    end
    local key=f:read(key_size)
    if not key or key:sub(1,3)~='v2|' then why='INVALID_CACHE_KEY';return end
    local key_owner=key:match('^v2|(.-)|')
    if norm(key_owner)~=norm(owner) then why='OWNER_KEY_MISMATCH';return end
    result={source=owner,cache=path,size=size,format='JKKSP02'}
  end)
  f:close()
  if not ok then return nil,'READ_ERROR: '..tostring(err) end
  return result,why
end

local function registered_index()
  local report,err=Registry.inspect()
  if err then return nil,err end
  local index={}
  for path,e in pairs(report.tracked or {}) do index[norm(path)]=e end
  return index,report
end
-- Cooperative inventory: journal is read once on explicit Refresh/first tab open,
-- while expensive per-file header/source checks are spread over UI frames.
-- The synchronous inventory() API remains for the standalone utility/tests.
function M.begin_inventory()
  local index,report=registered_index()
  if not index then return nil,report end
  local result={entries={},bytes=0,valid=0,missing=0,unsafe=0,
    source_unavailable=0,events=report.events,invalid=report.invalid,
    journal_bytes=report.journal_bytes,path=report.path,count=0}
  local queued={}
  for _,e in pairs(report.tracked) do queued[#queued+1]=e end
  table.sort(queued,function(a,b) return norm(a.cache)<norm(b.cache) end)
  result.count=#queued
  return {queue=queued,index=1,total=#queued,done=#queued==0,inventory=result}
end
function M.inventory_tick(job,budget)
  if not job or job.done then return true end
  budget=math.max(1,math.min(250,math.floor(tonumber(budget) or 32)))
  local result=job.inventory
  for _=1,budget do
    local e=job.queue[job.index]
    if not e then job.done=true;break end
    local entry={source=e.source,cache=e.cache,size=e.size,last_used=e.last_used}
    local probe,reason=M.probe(e.cache)
    if probe and norm(probe.source)==norm(e.source) then
      entry.status='READY';entry.size=probe.size
      result.valid=result.valid+1;result.bytes=result.bytes+probe.size
      -- Unavailable source media can be a disconnected drive, not deletion.
      local sf=io.open(e.source,'rb')
      if sf then sf:close() else
        entry.source_unavailable=true
        result.source_unavailable=result.source_unavailable+1
      end
    elseif reason=='MISSING_OR_UNMOUNTED' then
      entry.status='CACHE_MISSING_OR_OFFLINE'
      result.missing=result.missing+1
    else
      entry.status='UNSAFE_'..(reason or 'OWNER_MISMATCH')
      result.unsafe=result.unsafe+1
    end
    result.entries[#result.entries+1]=entry
    job.index=job.index+1
    if job.index>job.total then job.done=true;break end
  end
  return job.done
end
function M.inventory()
  local job,err=M.begin_inventory()
  if not job then return nil,err end
  while not job.done do M.inventory_tick(job,250) end
  return job.inventory
end

-- Cooperative, bounded manual scan. Never infer a cache from its filename.
function M.begin_scan(root)
  if type(reaper)~='table' or type(reaper.EnumerateFiles)~='function'
      or type(reaper.EnumerateSubdirectories)~='function' then
    return nil,'REAPER directory enumeration APIs are unavailable'
  end
  if not absolute(root) then return nil,'Enter an absolute folder path' end
  local index,err=registered_index()
  if not index then return nil,err end
  local clean=root:gsub('[/\\]+$','')
  -- Do not scan a filesystem drive root by accident. Explicit narrower
  -- locations avoid enormous enumeration and junction traversal.
  if clean:match('^%a:$') or clean=='/' or norm(clean):match('^//[^/]+/[^/]+$') then
    return nil,'Choose a cache/library subfolder, not a drive or share root'
  end
  return {root=clean,stack={{dir=clean,files=0,dirs=0,phase='files'}},
    seen={[norm(clean)]=true},known=index,candidates={},
    files=0,folders=0,valid=0,already=0,invalid=0,
    errors={},done=false,limited=false,cancelled=false}
end
function M.scan_tick(job,budget)
  if not job or job.done then return true end
  budget=math.max(1,math.min(500,math.floor(tonumber(budget) or 80)))
  for _=1,budget do
    local frame=job.stack[#job.stack]
    if not frame then job.done=true;break end
    if job.files>=M.MAX_SCAN_FILES or job.folders>=M.MAX_SCAN_FOLDERS
        or #job.candidates>=M.MAX_CANDIDATES then
      job.limited=true;job.done=true;break
    end
    if frame.phase=='files' then
      local ok,name=pcall(reaper.EnumerateFiles,frame.dir,frame.files)
      if not ok then
        job.errors[#job.errors+1]='Cannot list files: '..frame.dir
        frame.phase='dirs'
      elseif not name then frame.phase='dirs'
      else
        frame.files=frame.files+1;job.files=job.files+1
        if is_cache(name) then
          local path=join(frame.dir,name)
          local data,why=M.probe(path)
          if data then
            local known=job.known[norm(path)]
            data.status=known and 'REGISTERED' or 'NEW'
            job.candidates[#job.candidates+1]=data
            if known then job.already=job.already+1 else job.valid=job.valid+1 end
          else
            job.invalid=job.invalid+1
            if #job.errors<30 then job.errors[#job.errors+1]=path..' : '..tostring(why) end
          end
        end
      end
    else
      local ok,name=pcall(reaper.EnumerateSubdirectories,frame.dir,frame.dirs)
      if not ok or not name then
        if not ok and #job.errors<30 then
          job.errors[#job.errors+1]='Cannot list subfolders: '..frame.dir
        end
        job.stack[#job.stack]=nil
      else
        frame.dirs=frame.dirs+1
        if name~='.' and name~='..' then
          local child=join(frame.dir,name)
          if not job.seen[norm(child)] then
            job.seen[norm(child)]=true
            job.stack[#job.stack+1]={dir=child,files=0,dirs=0,phase='files'}
            job.folders=job.folders+1
          end
        end
      end
    end
  end
  return job.done
end
function M.import_found(job)
  if not job or not job.done or job.cancelled or job.limited then
    return nil,'Scan must finish without exceeding safety limits'
  end
  local index,err=registered_index()
  if not index then return nil,err end
  local entries,invalid,already={},0,0
  for _,item in ipairs(job.candidates or {}) do
    if not index[norm(item.cache)] then
      local fresh=M.probe(item.cache)
      if fresh and norm(fresh.source)==norm(item.source) then
        entries[#entries+1]=fresh
      else invalid=invalid+1 end
    else already=already+1 end
  end
  if #entries>0 then
    local ok,why=Registry.register_existing_batch(entries)
    if not ok then return nil,'Journal write failed: '..tostring(why) end
  end
  return {added=#entries,already=already,rejected=invalid}
end

-- Delete ONLY registered cache containers with freshly validated ownership.
-- By default offline media and missing caches remain protected.
-- Explicit, confirmed manual cleanup may opt in to:
--   1) forgetting missing cache paths (registry event only, no os.remove)
--   2) deleting a verified, still-present cache whose owner WAV is offline.
-- Automatic LRU never passes those overrides.
function M.delete_registered(targets,options)
  options=options or {}
  if type(targets)~='table' then return nil,'Select cache paths first' end
  local index,err=registered_index()
  if not index then return nil,err end
  local seen,done={},{deleted=0,forgotten=0,offline_deleted=0,skipped=0,failed=0,
    details={},deleted_paths={}}
  for _,target in ipairs(targets) do
    local id=norm(target)
    if not seen[id] then
      seen[id]=true
      local e=index[id]
      if e then
        -- Probe again immediately before any filesystem mutation.
        local data,why=M.probe(e.cache)
        if not data and why=='MISSING_OR_UNMOUNTED' and options.forget_missing then
          -- Nothing was deleted from disk. If this was a disconnected cache
          -- drive, the file remains intact after reconnect; only the stale
          -- registry association is deliberately forgotten.
          Registry.removed(e.source,e.cache)
          done.forgotten=done.forgotten+1
          done.details[#done.details+1]='FORGOT REGISTERED PATH '..e.cache
        elseif not data or norm(data.source)~=norm(e.source) then
          done.skipped=done.skipped+1
          done.details[#done.details+1]='SKIPPED '..e.cache..' ('..tostring(why or 'OWNER_MISMATCH')..')'
        else
          -- The owner WAV may be on an unplugged drive. Preserve its cache:
          -- it cannot be regenerated while the original media is unavailable.
          local original=io.open(e.source,'rb')
          if original then original:close() end
          if not original and not options.allow_source_offline then
            done.skipped=done.skipped+1
            done.details[#done.details+1]='SKIPPED '..e.cache..' (SOURCE_MISSING_OR_OFFLINE)'
          else
            local removed,remove_err=os.remove(e.cache)
            if removed then
              Registry.removed(e.source,e.cache)
              done.deleted=done.deleted+1
              if not original then done.offline_deleted=done.offline_deleted+1 end
              done.deleted_paths[#done.deleted_paths+1]=e.cache
            else
              done.failed=done.failed+1
              done.details[#done.details+1]='FAILED '..e.cache..' ('..tostring(remove_err)..')'
            end
          end
        end
      end
    end
  end
  local ok,why=Registry.flush()
  if not ok then return nil,'Caches deleted: '..done.deleted..', but registry flush FAILED: '..tostring(why) end
  return done
end

-- User-facing maintenance works on the shared cache, never on the selected DB.
-- Discover only the fixed JKK cache directory; validate every container before
-- registration. Work is sliced by the caller outside all ImGui windows.
local function filelist_stamp(path)
  -- The native stat signature includes modification time plus sampled content.
  -- Fail closed if a FileList cannot be monitored while cleanup spans frames.
  return require('storage.cold_snapshot').quick_file_signature(path)
end
function M.begin_maintenance(mode,model,private_dir)
  if mode~='all' and mode~='unused' then return nil,'Unknown cleanup mode' end
  local job={mode=mode,phase='discover',index=0,deleted=0,forgotten=0,
    skipped=0,failed=0,sources={},candidates={},done=false}
  job.dir=require('storage.paths').directory('media_cache',false)
  if not job.dir or not reaper or not reaper.EnumerateFiles then
    return nil,'Cache directory enumeration unavailable'
  end
  local flushed,err=Registry.flush()
  if not flushed then return nil,err end
  local known,err=registered_index()
  if not known then return nil,err end
  job.known=known
  if mode=='unused' then
    job.db=model and model.sqlite and model.sqlite.catalog and model.sqlite.catalog.db
    if not job.db then
      -- Even in FileList mode, catalog-only libraries must remain protected.
      local Catalog=require('database.sqlite.catalog')
      local path=private_dir and join(private_dir,Catalog.FILENAME)
      local f=path and io.open(path,'rb')
      if f then
        f:close()
        local cat,err=Catalog.open(private_dir,{create=false,readonly=true})
        if not cat then return nil,'Cannot check all catalog libraries: '..tostring(err) end
        job.owned_catalog=cat;job.db=cat.db
      end
    end
    if job.db then
      local Schema=require('database.sqlite.schema')
      job.rule=Schema.path_rule(job.db)
      job.sql='SELECT EXISTS(SELECT 1 FROM files f JOIN library_files lf ON lf.file_id=f.id '
        ..'JOIN libraries l ON l.id=lf.library_id WHERE '
        ..Schema.path_key_sql(job.rule,'f.path')..' = '
        ..Schema.path_key_sql(job.rule,'?').." AND l.state IN ('ready','importing'))"
    end
    local list,err=require('database.catalog.jkk_store').list()
    if not list then
      if job.owned_catalog then job.owned_catalog:close() end
      return nil,'Cannot enumerate all databases: '..tostring(err)
    end
    job.filelists={};job.members={};job.stamps={}
    for _,db in ipairs(list) do
      if not db.catalog_only then
        local stamp=filelist_stamp(db.path)
        if not stamp then
          M.close_maintenance(job)
          return nil,'Cannot monitor database changes; JS_ReaScriptAPI file stat is required: '..db.path
        end
        job.filelists[#job.filelists+1]=db.path;job.stamps[db.path]=stamp
      elseif not job.db then
        return nil,'Catalog-only database cannot be checked'
      end
    end
    job.filelist_index=1
  end
  return job
end
function M.close_maintenance(job)
  if job.file then job.file:close();job.file=nil end
  if job.owned_catalog then job.owned_catalog:close();job.owned_catalog=nil end
end
local function maintenance_referenced(job,source)
  if job.members[norm(source)] then return true end
  if not job.db then return false end
  local value,err=job.db:value(job.sql,{source})
  if value==nil then error('All-database lookup failed: '..tostring(err)) end
  return tonumber(value)==1
end
function M.maintenance_tick(job,budget)
  if job.done then return true end
  budget=budget or 16
  local ok,err=pcall(function()
    if job.phase=='discover' then
      local found={}
      for _=1,budget do
        local name=reaper.EnumerateFiles(job.dir,job.index)
        if not name then job.phase='inventory';break end
        job.index=job.index+1
        if is_cache(name) then
          local entry=M.probe(join(job.dir,name))
          if entry and not job.known[norm(entry.cache)] then
            found[#found+1]=entry;job.known[norm(entry.cache)]=entry
          end
        end
      end
      if #found>0 then
        local saved,why=Registry.register_existing_batch(found)
        if not saved then error(why) end
      end
    elseif job.phase=='inventory' then
      if not job.inventory then
        local flushed,why=Registry.flush();if not flushed then error(why) end
        local inv,why=M.begin_inventory();if not inv then error(why) end
        if inv.inventory.invalid>0 then error('Invalid cache registry; no cleanup performed') end
        job.inventory=inv
      end
      M.inventory_tick(job.inventory,budget)
      if job.inventory.done then
        job.candidates=job.inventory.inventory.entries
        -- Keep memory proportional to cache count, rather than DB size.
        if job.members then
          job.wanted={}
          for _,e in ipairs(job.candidates) do job.wanted[norm(e.source)]=true end
        end
        job.phase=job.mode=='unused' and 'filelists' or 'delete';job.index=1
      end
    elseif job.phase=='filelists' then
      -- Stream ALL on-disk databases, including ones not currently selected.
      local Parser=require('database.catalog.filelist_parser')
      for _=1,budget*32 do
        if not job.file then
          local path=job.filelists[job.filelist_index]
          if not path then job.phase='delete';break end
          local f,why=io.open(path,'rb');if not f then error('Database unavailable: '..tostring(why)) end
          job.file=f
        end
        local line=job.file:read('*l')
        if not line then
          job.file:close();job.file=nil;job.filelist_index=job.filelist_index+1
        elseif line:gsub('^\239\187\191',''):match('^%s*FILE%s') then
          local tokens,why=Parser.tokenize(line:gsub('^\239\187\191',''))
          if why or not tokens or not tokens[2] then error('Cannot parse database FILE record') end
          local id=norm(tokens[2])
          if job.wanted[id] then job.members[id]=true end
        end
      end
    elseif job.phase=='delete' then
      if job.mode=='unused' then
        local list,why=require('database.catalog.jkk_store').list()
        if not list then error('Cannot recheck databases: '..tostring(why)) end
        local count=0
        for _,db in ipairs(list) do
          if not db.catalog_only then
            count=count+1
            if not job.stamps[db.path] or filelist_stamp(db.path)~=job.stamps[db.path] then
              error('Database changed during cleanup; run cleanup again')
            end
          end
        end
        if count~=#job.filelists then error('Database list changed during cleanup; run cleanup again') end
      end
      local paths={}
      local last=math.min(#job.candidates,job.index+budget-1)
      for i=job.index,last do
        local e=job.candidates[i]
        -- Recheck catalog membership immediately before each deletion batch.
        if job.mode=='all' or not maintenance_referenced(job,e.source) then
          paths[#paths+1]=e.cache
        end
      end
      if #paths>0 then
        local result,why=M.delete_registered(paths,{forget_missing=true,allow_source_offline=true})
        if not result then error(why) end
        for _,key in ipairs({'deleted','forgotten','skipped','failed'}) do job[key]=job[key]+(result[key] or 0) end
        local gone={}
        for _,path in ipairs(result.deleted_paths) do gone[norm(path)]=true end
        for i=job.index,last do
          local e=job.candidates[i]
          if gone[norm(e.cache)] then job.sources[#job.sources+1]=e.source end
        end
      end
      job.index=last+1
      if job.index>#job.candidates then job.done=true end
    end
  end)
  if not ok then job.error=tostring(err);job.done=true end
  if job.done then M.close_maintenance(job) end
  return job.done
end

function M.compact() return Registry.compact() end
function M.report(inventory)
  inventory=inventory or M.inventory()
  if not inventory then return nil,'Cannot inspect registry' end
  local fmt=function(n) return string.format('%.2f MiB',(tonumber(n) or 0)/1048576) end
  local lines={'JKK CACHE MANAGER - MANUAL INVENTORY',
    'Registry: '..tostring(inventory.path),
    'Tracked: '..inventory.count,'Valid owned cache files: '..inventory.valid,
    'Verified bytes: '..fmt(inventory.bytes),
    'Cache missing / off-line: '..inventory.missing,
    'Unsafe owner or format: '..inventory.unsafe,
    'Source media unavailable (do NOT assume deleted): '..inventory.source_unavailable,
    'Journal events: '..inventory.events,
    'Invalid journal lines: '..inventory.invalid,'',
    'Only registered caches appear here; use explicit folder import for old files.',''}
  for i,e in ipairs(inventory.entries) do
    lines[#lines+1]=string.format('%d. %s | %s | %s',i,e.status,e.cache,fmt(e.size))
    lines[#lines+1]='   Source: '..e.source
    if e.source_unavailable then lines[#lines+1]='   Source unavailable: may be on disconnected drive' end
  end
  return table.concat(lines,'\n')
end
return M
