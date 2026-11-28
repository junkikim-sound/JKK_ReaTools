-- @noindex
-- V3: transient, read-only Project source catalog. Never writes MediaDB.
-- A visible JKK checks REAPER project identity/change count; only actual
-- project changes or explicit Refresh initiate a directory walk.
-- Only files actually referenced by Takes are collected from external folders.
local Indexer=require('database.search.indexer')
local Types=require('database.metadata.media_types')
local Reader=require('database.metadata.metadata_reader')
local M={}
M.ROOT='jkk-project://root'
M.EXTERNAL='jkk-project://external'
local POLL=0.75
local QUIET=0.4
local BUDGET=160
local EXTNAME='JKK_MediaBrowser'
local HIDDEN_EXTERNAL_PREFIX='project_external_hidden:'
local function now(r) return type(r.time_precise)=='function' and r.time_precise() or os.clock() end
local function norm(path) return Indexer.normalize_path(path,package.config:sub(1,1)=='\\') end
local function base(path) return tostring(path or ''):match('[^/\\]+$') or path end
local function parent(path) return tostring(path or ''):gsub('[/\\]+$',''):match('^(.*)[/\\][^/\\]+$') end
local function is_absolute(path)
  return path:match('^[/\\]') or path:match('^%a:[/\\]') or path:match('^//')
end
local function join(dir,name)
  local sep=package.config:sub(1,1)
  return tostring(dir):gsub('[/\\]+$','')..sep..name
end
local function inside(path,folder)
  if not folder or folder=='' then return false end
  local p,f=norm(path),norm(folder)
  return p==f or p:sub(1,#f+1)==f..'\\'
end
M.inside=inside
function M.hide_external(state,path)
  local tracker=state and state._project_tracker
  local r=reaper
  if not (tracker and tracker.project and type(path)=='string' and path~='' and
      type(r.SetProjExtState)=='function') then
    return nil,'Project state API is unavailable'
  end
  if type(r.EnumProjects)=='function' then
    local active=r.EnumProjects(-1,'')
    if active~=tracker.project then return nil,'The active project changed; refresh Current Project' end
  end
  local key=HIDDEN_EXTERNAL_PREFIX..norm(path)
  if r.SetProjExtState(tracker.project,EXTNAME,key,'1')==0 then
    return nil,'Could not save the project source-list change'
  end
  M.invalidate(state)
  return true
end
function M.has_hidden_external(state)
  local tracker=state and state._project_tracker
  local r=reaper
  if not (tracker and tracker.project and type(r.EnumProjExtState)=='function') then return false end
  local index=0
  while true do
    local ok,key=r.EnumProjExtState(tracker.project,EXTNAME,index)
    if not ok then break end
    if type(key)=='string' and key:sub(1,#HIDDEN_EXTERNAL_PREFIX)==HIDDEN_EXTERNAL_PREFIX then
      return true
    end
    index=index+1
  end
  return false
end
function M.restore_hidden_external(state)
  local tracker=state and state._project_tracker
  local r=reaper
  if not (tracker and tracker.project and type(r.EnumProjExtState)=='function' and
      type(r.SetProjExtState)=='function') then return nil,'Project state API is unavailable' end
  if type(r.EnumProjects)=='function' then
    local active=r.EnumProjects(-1,'')
    if active~=tracker.project then return nil,'The active project changed; refresh Current Project' end
  end
  local keys,index={},0
  while true do
    local ok,key=r.EnumProjExtState(tracker.project,EXTNAME,index)
    if not ok then break end
    if type(key)=='string' and key:sub(1,#HIDDEN_EXTERNAL_PREFIX)==HIDDEN_EXTERNAL_PREFIX then
      keys[#keys+1]=key
    end
    index=index+1
  end
  for _,key in ipairs(keys) do r.SetProjExtState(tracker.project,EXTNAME,key,'') end
  M.invalidate(state)
  return true,#keys
end
local function project_info(r)
  local p,filename=0,''
  if type(r.EnumProjects)=='function' then p,filename=r.EnumProjects(-1,'') end
  local dir=(filename and filename~='') and parent(filename) or nil
  return p or 0,filename or '',dir
end
local function source_path(r,take,dir)
  local src=type(r.GetMediaItemTake_Source)=='function' and r.GetMediaItemTake_Source(take)
  if not src then return nil end
  if type(r.GetMediaSourceParent)=='function' then
    for _=1,12 do
      local parent_src=r.GetMediaSourceParent(src)
      if not parent_src or parent_src==src then break end
      src=parent_src
    end
  end
  local path=type(r.GetMediaSourceFileName)=='function' and r.GetMediaSourceFileName(src)
  if type(path)~='string' or path=='' then return nil end -- in-project MIDI
  if not is_absolute(path) and dir then path=join(dir,path) end
  return path
end
local function create_scan(r,project,version,filename,dir)
  local queue={}
  if dir and dir~='' and type(r.EnumerateFiles)=='function' and
      type(r.EnumerateSubdirectories)=='function' then
    queue={{path=dir,files=0,subdirs=0,phase='files',depth=0}}
  end
  return {project=project,version=version,filename=filename,dir=dir,
    phase='takes',item=0,take=0,count=(r.CountMediaItems and r.CountMediaItems(project)) or 0,
    file_map={},used={},missing={},directories={},queue=queue,qhead=1,folder_ops=0}
end
local function collect_file(scan,path,used)
  if not Types.is_media(path) then return end
  local key=norm(path)
  if key=='' then return end
  if not scan.file_map[key] then scan.file_map[key]=path end
  if used then scan.used[key]=true end
end
local function source_exists(r,path)
  if type(r.file_exists)=='function' then return r.file_exists(path)==true end
  local handle=io.open(path,'rb')
  if handle then handle:close();return true end
  return false
end
local function step_takes(r,scan,budget)
  local processed=0
  while processed<budget and scan.item<scan.count do
    local item=r.GetMediaItem(scan.project,scan.item)
    local n=(item and type(r.CountTakes)=='function') and (r.CountTakes(item) or 0) or 0
    if n<=0 then n=item and type(r.GetActiveTake)=='function' and 1 or 0 end
    while processed<budget and scan.take<n do
      local take=(type(r.GetTake)=='function' and r.GetTake(item,scan.take)) or
        (scan.take==0 and r.GetActiveTake and r.GetActiveTake(item))
      if take then
        local path=source_path(r,take,scan.dir)
        if path then
          collect_file(scan,path,true)
          if Types.is_media(path) and not source_exists(r,path) then
            scan.missing[norm(path)]=true
          end
        end
      end
      scan.take=scan.take+1
      processed=processed+1
    end
    if scan.take>=n then scan.item=scan.item+1;scan.take=0 end
    if n==0 then processed=processed+1 end
  end
  if scan.item>=scan.count then scan.phase='folders' end
  return processed
end
local function step_folders(r,scan,budget)
  local used=0
  while used<budget do
    local task=scan.queue[scan.qhead]
    if not task then scan.phase='done';break end
    if not scan.directories[norm(task.path)] then scan.directories[norm(task.path)]=task.path end
    if task.phase=='files' then
      local filename=r.EnumerateFiles(task.path,task.files)
      used=used+1
      if filename==nil then task.phase='subdirs' else
        task.files=task.files+1
        collect_file(scan,join(task.path,filename),false)
      end
    else
      local name=r.EnumerateSubdirectories(task.path,task.subdirs)
      used=used+1
      if name==nil then scan.qhead=scan.qhead+1 else
        task.subdirs=task.subdirs+1
        if name~='.' and name~='..' and task.depth<32 and #scan.queue<20000 then
          scan.queue[#scan.queue+1]={path=join(task.path,name),files=0,subdirs=0,
            phase='files',depth=task.depth+1}
        end
      end
    end
  end
  return used
end
local function build_tree(scan)
  local root={path=M.ROOT,name='Current Project',project_scope='root',children={},file_count=0}
  local nodes={}
  local function node(path,name,scope)
    local k=norm(path)
    if nodes[k] then return nodes[k] end
    local n={path=path,name=name or base(path),project_scope=scope or 'folder',children={},file_count=0}
    nodes[k]=n
    return n
  end
  local project_node=scan.dir and node(scan.dir,base(scan.dir),'folder') or nil
  if project_node then root.children[#root.children+1]=project_node end
  local external=node(M.EXTERNAL,'External Sources','external')
  root.children[#root.children+1]=external
  local dirs={}
  for _,path in pairs(scan.directories) do dirs[#dirs+1]=path end
  table.sort(dirs,function(a,b) return #a<#b end)
  for _,path in ipairs(dirs) do
    if project_node and norm(path)~=norm(scan.dir) then
      local p=parent(path)
      local parent_node=p and nodes[norm(p)] or project_node
      parent_node.children[#parent_node.children+1]=node(path,base(path),'folder')
    end
  end
  -- External sources are *not* crawled. Reconstruct just the real path
  -- ancestors of referenced Takes so the visible folder tree is faithful
  -- even when multiple libraries have same-named final folders.
  local function ensure_external_folder(path,depth)
    if not path or path=='' or (depth or 0)>32 then return external end
    local k=norm(path)
    if nodes[k] then return nodes[k] end
    local ancestor=parent(path)
    local parent_node=(ancestor and ancestor~=path and ancestor~='')
      and ensure_external_folder(ancestor,(depth or 0)+1) or external
    local n=node(path,base(path),'external_folder')
    parent_node.children[#parent_node.children+1]=n
    return n
  end
  for _,path in pairs(scan.file_map) do
    if not inside(path,scan.dir) then
      ensure_external_folder(parent(path))
    end
  end
  for _,path in pairs(scan.file_map) do
    local folder=parent(path)
    local target=folder and nodes[norm(folder)]
    if target then target.file_count=target.file_count+1 end
  end
  local function sort(n)
    table.sort(n.children,function(a,b)
      -- In PROJECT put the physical project folder before External Sources.
      if n==root and a.project_scope~=b.project_scope then
        return a.project_scope~='external'
      end
      return tostring(a.name):lower()<tostring(b.name):lower()
    end)
    for _,c in ipairs(n.children) do sort(c) end
  end
  sort(root)
  return root
end
local function commit(state,model,tracker,scan,preliminary)
  -- External sources are listed only when referenced by a take. Removing one
  -- from this browser list is project-specific and never edits its arrange use.
  local hidden_external={}
  if type(reaper.GetProjExtState)=='function' then
    for key,path in pairs(scan.file_map) do
      if not inside(path,scan.dir) then
        local retval=reaper.GetProjExtState(scan.project,EXTNAME,HIDDEN_EXTERNAL_PREFIX..key)
        if tonumber(retval or 0)>0 then
          hidden_external[#hidden_external+1]=key
        end
      end
    end
  end
  for _,key in ipairs(hidden_external) do
    scan.file_map[key]=nil
    scan.used[key]=nil
  end
  local paths={}
  for k in pairs(scan.file_map) do paths[#paths+1]=k end
  table.sort(paths)
  local new_items,by_id,by_path={},{},{}
  tracker.ids=tracker.ids or {}
  tracker.next_id=tracker.next_id or -1
  for _,k in ipairs(paths) do
    local path=scan.file_map[k]
    local id=tracker.ids[k]
    if not id then id=tracker.next_id;tracker.next_id=id-1;tracker.ids[k]=id end
    local filename=base(path)
    local item={id=id,path=path,filename=filename,extension=Types.extension(path),
      project_virtual=true,project_used=scan.used[k]==true,
      project_external=not inside(path,scan.dir),
      project_unused=scan.used[k]~=true and inside(path,scan.dir),
      project_missing=scan.missing[k]==true,
      data={},user={},technical={},search_values={Indexer.normalize_text(filename)},
      search_blob=Indexer.normalize_text(filename),record={path=path,filename=filename}}
    new_items[#new_items+1]=item;by_id[id]=item;by_path[k]=item
  end
  -- Preserve metadata even across the short Takes-only preliminary snapshot.
  -- Its subset can omit local recordings/renders discovered later in the
  -- folder walk; discarding their metadata would reopen every PCM source on
  -- project changes or explicit Refresh, potentially stalling preview.
  local old=model.project_items or {}
  tracker.item_metadata_cache=tracker.item_metadata_cache or {}
  local existing_by_path={}
  for _,prior in ipairs(old) do
    local key=norm(prior.path)
    existing_by_path[key]=prior
    if prior._source_metadata_done then tracker.item_metadata_cache[key]=prior end
  end
  local metadata_pending={}
  for _,item in ipairs(new_items) do
    local prior=existing_by_path[norm(item.path)] or tracker.item_metadata_cache[norm(item.path)]
    if prior and prior._source_metadata_done and not tracker.invalidate_metadata then
      item.data=prior.data;item.user=prior.user;item.technical=prior.technical
      item.search_values=prior.search_values;item.search_blob=prior.search_blob
      item._source_metadata_done=true
    else
      metadata_pending[#metadata_pending+1]=item
    end
  end
  local old=model.project_items or {}
  local changed=#old~=#new_items or model.project_dir~=scan.dir
  if not changed then
    for i,item in ipairs(new_items) do
      if not old[i] or old[i].path~=item.path or old[i].project_used~=item.project_used or
          old[i].project_missing~=item.project_missing or old[i].project_unused~=item.project_unused then
        changed=true;break
      end
    end
  end
  tracker.invalidate_metadata=nil
  if not preliminary then
    -- Only retain valid metadata. A missing recording must never be probed on
    -- every refresh merely because the bytes cannot be opened.
    for _,item in ipairs(new_items) do
      if item._source_metadata_done then tracker.item_metadata_cache[norm(item.path)]=item end
    end
  end
  -- If the file set and usage flags are unchanged, DO NOT swap any model
  -- arrays/tree, resubmit a table sort, reset the clipper or search again.
  -- The entire Project scan is invisible to the Search Results viewport.
  if changed then
    tracker.metadata_queue=metadata_pending
    tracker.metadata_next=1
    tracker.metadata_plan=Reader.plan(model.column_config)
    model.project_items=new_items
    model.project_items_by_id=by_id
    model.project_items_by_path=by_path
    model.project_used_paths=scan.used
    model.project_tree=build_tree(scan)
    model.project_dir=scan.dir
  elseif preliminary then
    -- The full scan may later discover other files. Do not discard metadata
    -- that was already scheduled or invalidate the active search.
  end
  state._project_scanning=false
  state._project_ready=true
  if not preliminary then
    tracker.scan=nil
    tracker.force=nil
  end
  if changed then
    -- This is an internal data publication, NOT a user navigation action.
    -- Chips.apply() also observes navigation and can reset the scroll, so
    -- never call it from a background scan.
    local dependent=false
    for _,b in ipairs(state.filter_blocks or {}) do
      if b.kind=='project' or b.kind=='current_project' or
          (b.kind=='folder' and b.project_only) then dependent=true;break end
    end
    if dependent and model.index then
      local ok,err=model:refresh('',{quiet=true})
      if not ok and err then state.notice='Project: '..tostring(err) end
    end
  end
end
function M.invalidate(state)
  -- Explicit Refresh or one-shot Source Reveal can require the catalog even
  -- while PROJECT is collapsed. Resume must NOT have this side effect.
  local t=state._project_tracker or {}
  t.next_poll=0;t.pending=true;t.dirty_at=0;t.scan=nil;t.force=true
  t.invalidate_metadata=true
  state._project_tracker=t
  state._project_ready=false
end
function M.resume(state)
  -- Resume only the lightweight project identity poll. If nothing changed
  -- while hidden, do not schedule a new folder scan or disturb results.
  local t=state._project_tracker or {}
  t.next_poll=0;t.scan=nil;t.force=nil
  t.pending=(t.project==nil or t.version==nil)
  t.dirty_at=0
  state._project_tracker=t
  state._project_scanning=false
end
-- Source files are not scanned into the permanent JKK DB. Populate the
-- equivalent in-memory USER / DATA / technical fields in small slices so the
-- normal Inspector, metadata columns and text search work unchanged.
local function metadata_step(state,model,tracker,r)
  local queue=tracker and tracker.metadata_queue
  if not queue then return end
  if not Reader.available(r) then tracker.metadata_queue=nil;return end
  local index=tracker.metadata_next or 1
  local processed=0
  local clock=now(r)
  -- Avoid prolonged stalls: at most two PCM_source opens per UI frame.
  while queue[index] and processed<2 and now(r)-clock<0.004 do
    local item=queue[index]
    local info=(not item.project_missing) and Reader.extract(item.path,r,tracker.metadata_plan) or nil
    if info then
      for k,v in pairs(info.native_data or {}) do item.data[k]=v end
      for k,v in pairs(info.technical or {}) do item.data[k]=v end
      item.user=info.user or {}
      item.technical={
        sample_rate=tonumber(info.technical and info.technical.s),
        channels=tonumber(info.technical and info.technical.n),
        bit_depth=tonumber(info.technical and info.technical.i),
      }
      local mins,secs=tostring(info.technical and info.technical.l or ''):match('^(%d+):([%d.]+)$')
      if mins then item.technical.duration_seconds=tonumber(mins)*60+(tonumber(secs) or 0) end
      local terms={Indexer.normalize_text(item.filename)}
      for _,values in ipairs({item.data,item.user}) do
        for _,value in pairs(values or {}) do
          if type(value)=='string' and value~='' then
            terms[#terms+1]=Indexer.normalize_text(value)
          end
        end
      end
      item.search_values=terms
      item.search_blob=table.concat(terms,' ')
      item._source_metadata_done=true
    elseif item.project_missing then
      -- File is absent; filename and missing state are still valid metadata.
      item._source_metadata_done=true
    end
    index=index+1;processed=processed+1
  end
  tracker.metadata_next=index
  if processed==0 then return end
  if not queue[index] then tracker.metadata_queue=nil end
  -- Metadata enrichment affects existing item objects only. Do NOT restart
  -- an active search or re-sort the viewport when this background work ends.
  -- The next deliberate filter/search evaluates the enriched metadata.
end

function M.tick(state,model)
  if state._resident_hidden or state.open==false then return end
  if not state.layout_profiles or state.layout_profiles.show_project_folder==false then return end
  local r=reaper
  if not r or type(r.CountMediaItems)~='function' or type(r.GetMediaItem)~='function' then return end
  if not model or not model.index then return end
  local t=state._project_tracker
  if not t then t={next_poll=0,pending=true,dirty_at=0};state._project_tracker=t end
  local time=now(r)
  local function needed()
    if state.expanded_folders and state.expanded_folders[M.ROOT] then return true end
    for _,b in ipairs(state.filter_blocks or {}) do
      if b.kind=='project' or b.kind=='current_project' or
          (b.kind=='folder' and (b.project_only or b.path==M.ROOT)) then return true end
    end
    return false
  end
  if time>=(t.next_poll or 0) then
    t.next_poll=time+POLL
    local proj,filename,dir=project_info(r)
    local version=type(r.GetProjectStateChangeCount)=='function' and r.GetProjectStateChangeCount(proj) or 0
    if proj~=t.project or filename~=t.filename or version~=t.version then
      t.project=proj;t.filename=filename;t.dir=dir;t.version=version
      t.pending=true;t.dirty_at=time;t.scan=nil
      state._project_ready=false
    end
  end
  local required=needed()
  if required and not t.was_needed and not t.scan and not state._project_ready then
    -- First use before the transient Project catalog exists.
    t.pending=true;t.dirty_at=time-QUIET
  end
  t.was_needed=required
  if not required and not t.force then
    -- Keep only the cheap project version check while the Project tree and
    -- filters are unused. No full directory walk and no stale background job.
    t.scan=nil;state._project_scanning=false
    return
  end
  metadata_step(state,model,t,r)
  if t.pending and not t.scan and time-(t.dirty_at or 0)>=QUIET then
    t.scan=create_scan(r,t.project,t.version,t.filename,t.dir)
    t.pending=false
    state._project_scanning=true
  end
  local s=t.scan
  if not s then return end
  -- Cancel a scan if project/timeline changes before it can be committed.
  if t.project~=s.project or (r.GetProjectStateChangeCount and
      r.GetProjectStateChangeCount(s.project)~=s.version) then
    t.scan=nil;t.pending=true;t.dirty_at=time;state._project_scanning=false
    return
  end
  local remaining=BUDGET
  if s.phase=='takes' then remaining=remaining-step_takes(r,s,remaining) end
  -- Publish only one complete snapshot. Two-phase publication moved rows
  -- while the user was scrolling through the previous results.
  if remaining>0 and s.phase=='folders' then step_folders(r,s,remaining) end
  if s.phase=='done' then commit(state,model,t,s,false) end
end
return M
