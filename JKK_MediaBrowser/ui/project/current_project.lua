-- @noindex
-- Transient catalog of file-backed sources in the current Project Media Bay.
-- The live Source Media tab is authoritative when readable. With it closed,
-- combine the active take sources with retained entries from the saved RPP.
local Indexer=require('database.search.indexer')
local Types=require('database.metadata.media_types')
local Reader=require('database.metadata.metadata_reader')
local Bay=require('ui.project.media_bay')
local M={}
M.ROOT='jkk-project://root'
M.EXTERNAL='jkk-project://external'
local BUDGET=160
local FILE_CHECK_BUDGET=24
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
local function absolute_path(path,dir)
  if type(path)~='string' or path=='' then return nil end
  if package.config:sub(1,1)~='\\' and path:find('\\',1,true) then return nil end
  if not is_absolute(path) then
    if not dir then return nil end
    path=join(dir,path)
  end
  path=path:gsub('\\','/')
  local root,rest=path:match('^(//[^/]+/[^/]+/)(.*)$')
  if not root then root,rest=path:match('^(%a:/)(.*)$') end
  if not root then root,rest=path:match('^(/)(.*)$') end
  if not root then return nil end
  local parts={}
  for part in rest:gmatch('[^/]+') do
    if part=='..' then
      if #parts==0 then return nil end
      parts[#parts]=nil
    elseif part~='.' then parts[#parts+1]=part end
  end
  return root..table.concat(parts,'/')
end
function M.path_key(path)
  local canonical=absolute_path(path)
  return canonical and norm(canonical) or nil
end
local function inside(path,folder)
  if not folder or folder=='' then return false end
  local p,f=absolute_path(path),absolute_path(folder)
  if not p or not f then return false end
  p,f=norm(p),norm(f):gsub('\\+$','')
  return p==f or p:sub(1,#f+1)==f..'\\'
end
M.inside=inside
function M.in_project_media(path,dir)
  if not dir or dir=='' then return false end
  local canonical=absolute_path(path)
  local media=absolute_path(join(dir,'Media'))
  return canonical~=nil and media~=nil and norm(canonical)~=norm(media) and inside(canonical,media)
end
local function project_info(r)
  local p,filename=0,''
  if type(r.EnumProjects)=='function' then p,filename=r.EnumProjects(-1,'') end
  local dir=(filename and filename~='') and parent(absolute_path(filename)) or nil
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
  return absolute_path(path,dir)
end
local function create_scan(r,project,version,filename,dir)
  return {project=project,version=version,filename=filename,dir=dir,
    phase='takes',item=0,take=0,count=(r.CountMediaItems and r.CountMediaItems(project)) or 0,
    file_map={},used={},take_paths={},missing={}}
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
          local key=norm(path)
          scan.used[key]=true
          scan.take_paths[key]=path
        end
      end
      scan.take=scan.take+1
      processed=processed+1
    end
    if scan.take>=n then scan.item=scan.item+1;scan.take=0 end
    if n==0 then processed=processed+1 end
  end
  if scan.item>=scan.count then scan.phase='bay' end
  return processed
end
local function collect_bay(r,scan)
  local sources=Bay.live_sources(r)
  if not sources then
    sources=Bay.saved_sources(scan.filename)
    for _,path in pairs(scan.take_paths) do sources[#sources+1]=path end
  end
  for _,source in ipairs(sources) do
    local path=absolute_path(source,scan.dir)
    if path and Types.is_media(path) then
      local key=norm(path)
      if not scan.file_map[key] then
        scan.file_map[key]=path
        if not source_exists(r,path) then scan.missing[key]=true end
      end
    end
  end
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
  local function ensure_folder(path,external_folder)
    if not path or path=='' then return root end
    local k=norm(path)
    if nodes[k] then return nodes[k] end
    local container
    if external_folder then
      local ancestor=parent(path)
      if ancestor and ancestor~='' then
        container=ensure_folder(ancestor,true)
      else
        container=nodes[norm(M.EXTERNAL)]
        if not container then
          container=node(M.EXTERNAL,'External Sources','external')
          root.children[#root.children+1]=container
        end
      end
    elseif k==norm(scan.dir) then
      container=root
    else
      container=ensure_folder(parent(path),false)
    end
    local n=node(path,base(path),external_folder and 'external_folder' or 'folder')
    container.children[#container.children+1]=n
    return n
  end
  for _,path in pairs(scan.file_map) do
    local target=ensure_folder(parent(path),not inside(path,scan.dir))
    target.file_count=target.file_count+1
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
local function commit(state,model,tracker,scan)
  local paths={}
  for k in pairs(scan.file_map) do paths[#paths+1]=k end
  table.sort(paths)
  local new_items,by_id,by_path,visible_used={},{},{},{}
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
      project_unused=scan.used[k]~=true,
      project_missing=scan.missing[k]==true,
      data={},user={},technical={},search_values={Indexer.normalize_text(filename)},
      search_blob=Indexer.normalize_text(filename),record={path=path,filename=filename}}
    new_items[#new_items+1]=item;by_id[id]=item;by_path[k]=item
    if item.project_used then visible_used[k]=true end
  end
  -- Reuse metadata for sources whose path remains in the Bay.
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
    if prior and prior._source_metadata_done and prior.project_missing==item.project_missing
        and not tracker.invalidate_metadata then
      item.data=prior.data;item.user=prior.user;item.technical=prior.technical
      item.search_values=prior.search_values;item.search_blob=prior.search_blob
      item._source_metadata_done=true
    else
      metadata_pending[#metadata_pending+1]=item
    end
  end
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
  if changed then
    tracker.metadata_queue=metadata_pending
    tracker.metadata_next=1
    tracker.metadata_plan=Reader.plan(model.column_config)
    model.project_items=new_items
    model.project_items_by_id=by_id
    model.project_items_by_path=by_path
    model.project_used_paths=visible_used
    model.project_tree=build_tree(scan)
    model.project_dir=scan.dir
  end
  state._project_scanning=false
  state._project_ready=true
  tracker.project,tracker.filename,tracker.version,tracker.dirty=scan.project,scan.filename,scan.version,scan.dirty
  tracker.scan=nil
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
function M.open_bay(state)
  local ok,err=Bay.open(reaper)
  M.invalidate(state)
  if not ok then state.notice=err end
end

function M.request(state,item)
  local t=state._project_tracker or {}
  state._project_tracker=t
  local pending=t.pending or {items={}}
  t.pending=pending
  if item then
    pending.items[item.id]=item
  else
    pending.all=true
  end
  return pending
end

function M.select_item(state,item)
  if item and item.project_virtual then M.request(state,item) end
end

function M.select_items(state,model,selected)
  for id in pairs(model.project_items_by_id or {}) do
    if selected[id] then M.request(state);return end
  end
end

function M.invalidate(state)
  local pending=M.request(state)
  pending.force=true
  pending.reload_metadata=true
  state._project_ready=false
end

function M.sync_filters(state,blocks,observe)
  local ids={}
  for _,b in ipairs(blocks) do
    if b.kind=='project' or (b.kind=='folder' and b.project_only) then ids[b.id]=true end
  end
  local previous=state._project_filter_ids or {}
  state._project_filter_ids=ids
  if observe==false then return end
  for id in pairs(ids) do
    if not previous[id] then M.request(state);return end
  end
  for id in pairs(previous) do
    if not ids[id] then M.request(state);return end
  end
end

function M.cleanup_targets(state,model,candidates,external)
  local r=reaper
  local tracker=state._project_tracker
  local project,filename,dir=project_info(r)
  if not tracker or not state._project_ready or state._project_scanning or
      tracker.project~=project or tracker.filename~=filename or
      r.GetProjectStateChangeCount(project)~=tracker.version then
    return nil,'Project changed; refresh Current Project and retry'
  end
  local seen,targets={},{}
  for _,candidate in ipairs(candidates or {}) do
    local key=M.path_key(candidate.path)
    local current=key and model.project_items_by_path and model.project_items_by_path[key]
    if current and current.project_unused and not seen[key] and
        ((external and current.project_external) or
        (not external and not current.project_missing and M.in_project_media(current.path,dir))) then
      seen[key]=true
      targets[#targets+1]=current.path
    end
  end
  return targets,nil,tracker
end

function M.validate_cleanup(r,tracker,paths,external)
  local project,filename,dir=project_info(r)
  if project~=tracker.project or filename~=tracker.filename or
      r.GetProjectStateChangeCount(project)~=tracker.version then
    return nil,'Project changed during confirmation; nothing was removed'
  end
  local scan=create_scan(r,project,tracker.version,filename,dir)
  local sources,err=Bay.live_sources(r)
  if not sources then return nil,err end
  step_takes(r,scan,math.huge)
  local registered={}
  for _,source in ipairs(sources) do
    local path=absolute_path(source,dir)
    if path then registered[norm(path)]=true end
  end
  for _,path in ipairs(paths) do
    local key=norm(path)
    if not registered[key] or scan.used[key] or
        (external and inside(path,dir)) or
        (not external and (not M.in_project_media(path,dir) or not source_exists(r,path))) then
      return nil,'A selected source is no longer eligible; nothing was removed'
    end
  end
  return true
end

function M.count_removed(retained,targets,dir)
  local remaining={}
  for _,source in ipairs(retained) do
    local path=absolute_path(source,dir)
    if path then remaining[norm(path)]=true end
  end
  local count=0
  for _,path in ipairs(targets) do
    if not remaining[norm(path)] then count=count+1 end
  end
  return count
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
  local t=state._project_tracker
  if not t or not (t.pending or t.scan or t.check or t.metadata_queue) then return end
  local r=reaper
  if not r or type(r.CountMediaItems)~='function' or type(r.GetMediaItem)~='function' then return end
  if not model or not model.index then return end

  local pending=t.pending
  if pending then
    t.pending=nil
    local proj,filename,dir=project_info(r)
    local version=type(r.GetProjectStateChangeCount)=='function' and r.GetProjectStateChangeCount(proj) or 0
    local dirty=r.IsProjectDirty and r.IsProjectDirty(proj) or 0
    local current=t.scan or t
    if pending.force or (not t.scan and not state._project_ready) or proj~=current.project or
        filename~=current.filename or version~=current.version or (current.dirty==1 and dirty==0) then
      t.scan=create_scan(r,proj,version,filename,dir)
      t.scan.dirty=dirty
      t.check=nil
      t.invalidate_metadata=pending.reload_metadata or t.invalidate_metadata
      state._project_scanning=true
      state._project_ready=false
    elseif not t.scan then
      if pending.all then
        t.check={items=model.project_items or {},next=1,all=true}
      elseif not (t.check and t.check.all) then
        local items=t.check and t.check.items or {}
        for _,item in pairs(pending.items) do items[#items+1]=item end
        t.check={items=items,next=t.check and t.check.next or 1}
      end
    end
  end

  local check=t.check
  if check then
    local last=math.min(#check.items,check.next+FILE_CHECK_BUDGET-1)
    for i=check.next,last do
      local item=check.items[i]
      local missing=not source_exists(r,item.path)
      if missing~=(item.project_missing==true) then
        t.check=nil
        M.request(state).force=true
        state._project_ready=false
        return
      end
    end
    check.next=last+1
    if check.next>#check.items then t.check=nil end
  end

  local s=t.scan
  if not s then metadata_step(state,model,t,r);return end
  -- Validate only while completing a user-requested scan.
  local project,filename=s.project,s.filename
  if r.EnumProjects then project,filename=r.EnumProjects(-1,'') end
  if (project or 0)~=s.project or (filename or '')~=s.filename or (r.GetProjectStateChangeCount and
      r.GetProjectStateChangeCount(s.project)~=s.version) then
    t.scan=nil;state._project_scanning=false
    return
  end
  if s.phase=='takes' then step_takes(r,s,BUDGET) end
  if s.phase=='bay' then
    collect_bay(r,s)
    commit(state,model,t,s)
  end
end
return M
