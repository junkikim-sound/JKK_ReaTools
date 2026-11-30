-- @noindex
-- v2.8.9: one canonical filter-block model shared by search, folders,
-- metadata, collections, tabs and favorites. Never edits source MediaDB.
local Thesaurus=require('database.search.thesaurus')
local M={}
local function trim(v) return tostring(v or ''):match('^%s*(.-)%s*$') end
local function folder_key(path)
  return tostring(path or ''):gsub(string.char(92),'/'):gsub('/+$',''):lower()
end
local function copy(v)
  if type(v)~='table' then return v end
  local out={};for k,x in pairs(v) do out[k]=copy(x) end;return out
end
local next_id=0
local function block(kind,fields,operator)
  next_id=next_id+1
  -- New folders/metadata are protected by default. Callers may explicitly
  -- override locked=false (e.g. restoring a user's saved preference).
  local b={kind=kind,op=operator or (kind=='folder' and 'or' or 'and'),id=next_id,
    locked=(kind=='folder' or kind=='metadata')}
  for k,v in pairs(fields or {}) do b[k]=v end
  return b
end
M.new_block=block
function M.ensure(state,model)
  if type(state.filter_blocks)~='table' then
    state.filter_blocks={}
    for _,chip in ipairs(state.search_chips or {}) do
      if chip.text and chip.text~='' then
        state.filter_blocks[#state.filter_blocks+1]=block('search',{text=chip.text,locked=chip.locked==true},chip.op or 'and')
      end
    end
    if model.folder_filter then state.filter_blocks[#state.filter_blocks+1]=block('folder',{path=model.folder_filter},'or') end
    if model.metadata_filter then state.filter_blocks[#state.filter_blocks+1]=block('metadata',copy(model.metadata_filter),'and') end
  end
  -- V2 migration: no dedicated Project tab. Existing user Project blocks
  -- remain useful, now referring to the transient Project media catalog.
  for _,b in ipairs(state.filter_blocks) do
    if b.kind=='current_project' then
      b.kind='project';b.system_only=nil
    elseif b.kind=='folder' and (b.path=='jkk-project://root' or b.path=='jkk-project://ROOT') then
      -- Old V3/V7 layouts can hold the synthetic root as a path. Treat it
      -- as the ENTIRE Project, never as a physical folder named "root".
      b.kind='project';b.path=nil;b.project_only=nil;b.project_external=nil
    end
  end
  -- Persisted filter IDs must never be reused after restarting REAPER.
  for _,b in ipairs(state.filter_blocks) do
    if type(b.id)=='number' and b.id>next_id then next_id=b.id end
  end
  local seen={}
  for _,b in ipairs(state.filter_blocks) do
    -- A manually copied/persisted block may accidentally carry an existing
    -- ID. Two visible operator buttons must never share an ImGui identity.
    if type(b.id)~='number' or seen[b.id] then
      next_id=next_id+1
      b.id=next_id
    end
    seen[b.id]=true
    -- Old saved filter blocks did not contain a per-block lock property.
    -- Migrate those with the same defaults as new blocks, without resetting
    -- any explicitly saved true/false choice.
    if b.locked==nil then b.locked=(b.kind=='folder' or b.kind=='metadata')
    else b.locked=(b.locked==true) end
    if b.kind=='folder' and not b.op then b.op='or' end
    if not b.op then b.op='and' end
  end
  return state.filter_blocks
end
function M.sync_legacy(state,model)
  local search,folders,metas={},{},{}
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='search' then search[#search+1]={text=b.text,locked=b.locked==true,op=b.op} end
    if b.kind=='folder' and not b.search_only then folders[#folders+1]=b.path end
    if b.kind=='metadata' then metas[#metas+1]=b end
  end
  state.search_chips=search
  model.folder_filter=folders[#folders] -- legacy navigation anchor
  model.metadata_filter=metas[#metas]
  model.filter_blocks=state.filter_blocks
end
function M.compose(chips)
  local parts={}
  for _,c in ipairs(chips or {}) do if trim(c.text)~='' then parts[#parts+1]='('..c.text..')' end end
  return table.concat(parts,' AND ')
end
function M.apply(state,model)
  if not state._rescan_restoring then
    require('ui.database.rescan_new_results').dismiss_active(state)
  end
  -- Only a real filter operation reaches apply; on input, the previous
  -- scan result is no longer the user's focus.
  require('ui.notifications.job_result_notice').dismiss(state)
  M.ensure(state,model)
  M.sync_legacy(state,model)
  model.search_active=state.search_session_active or #state.filter_blocks>0
  model.collections=state.layout_profiles and state.layout_profiles.collections and state.layout_profiles.collections.slots or {}
  local configured=state.layout_profiles and state.layout_profiles.search_result_limit
  if configured==false then model.result_limit=nil
  else model.result_limit=tonumber(configured) or 20000 end
  local result,err=model:refresh('') -- evaluate all blocks in BrowserModel:refresh
  if result then require('ui.search.navigation').observe(state,model) end
  return result,err
end
-- Global unlock removes only *unprotected* blocks during replacement.
-- A locked block stays active in the query and retains its identity/order.
local function remove_unlocked_character(state)
  local c=state.sound_character
  if not c then return end
  if not c.kind_locked then c.kind='all';c.kind_op=nil end
  for id,range in pairs(c.ranges or {}) do
    if not range.locked then c.ranges[id]=nil end
  end
end

local function remove_unlocked(blocks)
  for i=#blocks,1,-1 do
    if not blocks[i].locked then table.remove(blocks,i) end
  end
end
M.remove_unlocked=remove_unlocked
function M.submit(state,model,input,opts)
  local blocks=M.ensure(state,model)
  -- Global lock ON appends without clearing anything. Global lock OFF
  -- replaces only unlocked blocks; protected folders/metadata survive.
  if not state.lock_new_filters then remove_unlocked(blocks);remove_unlocked_character(state) end
  local words={}
  if state.layout_profiles.split_search_on_spaces==false then
    local text=trim(input)
    if text~='' and text:sub(1,1)~='!' then words[1]=text end
  else
    for term in tostring(input or ''):gmatch('%S+') do
      if term:sub(1,1)~='!' then words[#words+1]=term end
    end
  end
  for _,word in ipairs(words) do
    blocks[#blocks+1]=block('search',{text=word,
      alternatives=state.layout_profiles.thesaurus_enabled==false and {word} or Thesaurus.expand(word,Thesaurus.ensure(state.layout_profiles))},state.default_filter_op or 'and')
  end
  state.search_session_active=true
  if opts and opts.defer_slow and type(model.refresh_is_slow)=='function' then
    -- A whole-catalog scan (1-2 character words etc., SQLite): show
    -- "Searching..." first and run it from tick_deferred a frame later.
    M.ensure(state,model)
    M.sync_legacy(state,model)
    model.search_active=true
    local ok,slow=pcall(model.refresh_is_slow,model)
    if ok and slow then
      state.search_apply_deferred={wait=1}
      state.result_busy_label='Searching...'
      return true
    end
  end
  return M.apply(state,model)
end
-- Runs a search deferred by submit(..., {defer_slow=true}). Called once per frame.
function M.tick_deferred(state,model)
  local d=state.search_apply_deferred
  if not d then return end
  if (d.wait or 0)>0 then d.wait=d.wait-1;return end
  state.search_apply_deferred=nil
  local ok,result,err=pcall(M.apply,state,model)
  if state.result_busy_label=='Searching...' then state.result_busy_label=nil end
  if not ok then state.notice='Search failed: '..tostring(result)
  elseif not result and err then state.notice=err end
end
-- Folder navigation is independent of search replacement. A plain folder
-- click (and a new Shift/drag range) replaces ALL folder chips, even locked
-- ones. Lock only protects a block when submitting a new search query.
-- Ctrl-click toggles, Ctrl+Shift extends, and Shift/drag replaces the range.
-- Unrelated search, metadata and collection chips are never destroyed merely
-- because a folder row was clicked.
function M.select_folders(state,model,paths,options)
  local blocks=M.ensure(state,model)
  options=options or {}
  if not options.append and not options.toggle then
    for i=#blocks,1,-1 do
      if blocks[i].kind=='folder' or blocks[i].kind=='project' then table.remove(blocks,i) end
    end
  end
  local existing={}
  for i,b in ipairs(blocks) do
    if b.kind=='folder' then existing[folder_key(b.path)..(b.project_only and '#project' or '')]=i end
  end
  local toggled={}
  for _,path in ipairs(paths or {}) do
    local key=folder_key(path)
    if path and path~='' and not toggled[key] then
      toggled[key]=true
      local at=existing[key]
      if options.toggle and at then
        -- Keep other filter block identities and search terms intact.
        for i=#blocks,1,-1 do
          if blocks[i].kind=='folder' and not blocks[i].project_only and folder_key(blocks[i].path)==key then
            table.remove(blocks,i)
          end
        end
      elseif not at then
        blocks[#blocks+1]=block('folder',{path=path},'or')
      end
    end
  end
  state.search_session_active=true
  return M.apply(state,model)
end
function M.select_folder(state,model,path,options)
  return M.select_folders(state,model,path and {path} or {},options)
end
-- Project root and subfolders use transient source membership, not MediaDB
-- folder paths. No permanent path or metadata writes are made.
function M.select_project(state,model,path,options)
  if path=='jkk-project://root' then path=nil end
  options=options or {}
  local blocks=M.ensure(state,model)
  -- Clicking the Current Project ROOT is a source-browsing navigation.
  -- A stale Footsteps/UCS/Facet query must not hide all project media.
  -- Ctrl+click retains the ordinary Boolean filter-composition workflow.
  if path==nil and not options.append and not options.toggle then
    for i=#blocks,1,-1 do table.remove(blocks,i) end
    model.filters={}
    state.query_input=''
    -- A folder click is a navigation request: do not inherit stale results.
    state.search_chips={}
    if not (model.project_items and #model.project_items>0) then
      require('ui.project.current_project').invalidate(state)
    end
  end
  if not options.append and not options.toggle then
    for i=#blocks,1,-1 do
      if blocks[i].kind=='folder' or blocks[i].kind=='project' then table.remove(blocks,i) end
    end
  end
  local kind=path and 'folder' or 'project'
  local key=path and folder_key(path) or ''
  local found
  for i,b in ipairs(blocks) do
    if (kind=='project' and b.kind=='project') or
        (kind=='folder' and b.kind=='folder' and b.project_only and folder_key(b.path)==key) then
      found=i;break
    end
  end
  if found and options.toggle then table.remove(blocks,found)
  elseif not found then
    blocks[#blocks+1]=block(kind,path and {path=path,project_only=true,
      project_external=path==require('ui.project.current_project').EXTERNAL} or {},'or')
  end
  state.search_session_active=true
  return M.apply(state,model)
end
function M.add_project_filter(state,model,path,status)
  if path=='jkk-project://root' then path=nil end
  local blocks=M.ensure(state,model)
  blocks[#blocks+1]=block(path and 'folder' or 'project',path and
    {path=path,project_only=true,
      project_external=path==require('ui.project.current_project').EXTERNAL,
      locked=false} or {locked=false,project_status=status},'and')
  state.search_session_active=true
  return M.apply(state,model)
end
function M.show_project_status(state,model,status)
  local blocks=M.ensure(state,model)
  for i=#blocks,1,-1 do
    local b=blocks[i]
    if b.kind=='project' or b.kind=='folder' then table.remove(blocks,i) end
  end
  blocks[#blocks+1]=block('project',{locked=false,project_status=status},'and')
  state.search_session_active=true
  return M.apply(state,model)
end
-- @ Folder Finder is a new search context, not an ordinary tree click:
-- replace all folder chips as before, but also discard unlocked Search and
-- Metadata chips. Locked Search/Metadata and Collections are preserved.
-- Do the entire mutation before one refresh to avoid intermediate results.
function M.search_folder(state,model,path)
  path=trim(path)
  if path=='' then return nil,'No folder selected' end
  local blocks=M.ensure(state,model)
  for i=#blocks,1,-1 do
    local b=blocks[i]
    if b.kind=='folder' or
       ((b.kind=='search' or b.kind=='metadata') and b.locked~=true) then
      table.remove(blocks,i)
    end
  end
  blocks[#blocks+1]=block('folder',{path=path},'or')
  state.query_input=''
  state.search_session_active=true
  return M.apply(state,model)
end
-- The six UCS options are independent of the ordinary filter defaults.
-- Text matches the browser's indexed search blob; metadata checks the exact
-- IXML:USER field. Their grouping is evaluated by BrowserModel across kinds.
local UCS_FIELDS={
  {option='catid',field='IXML:USER:CATID',member='insert'},
  {option='category',field='IXML:USER:CATEGORY',member='cat'},
  {option='subcategory',field='IXML:USER:SUBCATEGORY',member='sub'},
}
local UCS_DEFAULTS={
  catid_text=false,catid_meta=true,
  category_text=false,category_meta=false,
  subcategory_text=false,subcategory_meta=false,
  logic='and',
}
function M.ucs_options(config)
  config=config or {}
  local saved=config.ucs_search_options
  if type(saved)~='table' then saved={} end
  local sanitized={}
  for key,default in pairs(UCS_DEFAULTS) do
    if key=='logic' then
      sanitized.logic=(saved.logic=='or' or saved.logic=='not') and saved.logic or 'and'
    elseif type(saved[key])=='boolean' then sanitized[key]=saved[key]
    else sanitized[key]=default end
  end
  config.ucs_search_options=sanitized
  return sanitized
end
function M.ucs_option_count(options)
  local count=0
  for _,f in ipairs(UCS_FIELDS) do
    if options[f.option..'_text'] then count=count+1 end
    if options[f.option..'_meta'] then count=count+1 end
  end
  return count
end
-- ! is a search context: discard only unlocked Search/Folder/Metadata chips,
-- then apply the selected UCS terms in a single refresh. Other protected
-- blocks and Collections remain. Each UCS selection has its own persistent
-- group ID so manually locked chips from earlier selections remain separate.
function M.search_ucs(state,model,item)
  if type(item)~='table' then return nil,'No UCS item selected' end
  local options=M.ucs_options(state.layout_profiles)
  if M.ucs_option_count(options)==0 then
    return nil,'Choose at least one UCS Search or Metadata checkbox'
  end
  local values={}
  for _,f in ipairs(UCS_FIELDS) do
    local v=trim(item[f.member])
    if v=='' and (options[f.option..'_text'] or options[f.option..'_meta']) then
      return nil,'Missing UCS '..f.option..' value'
    end
    values[f.option]=v
  end
  local blocks=M.ensure(state,model)
  for i=#blocks,1,-1 do
    local current=blocks[i]
    if (current.kind=='search' or current.kind=='folder' or current.kind=='metadata')
        and current.locked~=true then
      table.remove(blocks,i)
    end
  end
  local group_id=nil
  for _,f in ipairs(UCS_FIELDS) do
    local value=values[f.option]
    for _,mode in ipairs({'text','meta'}) do
      if options[f.option..'_'..mode] then
        local b
        if mode=='text' then
          -- UCS text is literal: do not unexpectedly expand it via thesaurus.
          b=block('search',{text=value,alternatives={value},locked=false},options.logic)
        else
          b=block('metadata',{
            source='user',key=f.field,value=value,locked=false,
          },options.logic)
        end
        if not group_id then group_id=b.id end
        b.ucs_group=group_id
        blocks[#blocks+1]=b
      end
    end
  end
  state.query_input=''
  state.search_session_active=true
  return M.apply(state,model)
end
-- REAPER Source Reveal is a deliberate replacement of the current tab's
-- filters, including locked filters. Navigation history is recorded first by
-- the caller, so Back restores the user's previous search unchanged.
function M.reveal_folder(state,model,path,is_project)
  if not path or path=='' then return nil,'No source folder' end
  state.filter_blocks={block('folder',{path=path,project_only=is_project==true},'or')}
  state.query_input=''
  -- Facet dropdown selections are additional constraints; an exclusive reveal
  -- must show every sibling file, not inadvertently hide the target source.
  model.filters={}
  state.facet_chip_locks={}
  state.search_session_active=true
  return M.apply(state,model)
end
-- Append a normal Boolean filter. This is invoked by the system tab's popup
-- while preserving all existing filters in the target ordinary workspace.
function M.add_current_project(state,model)
  local blocks=M.ensure(state,model)
  for _,b in ipairs(blocks) do
    if b.kind=='project' then return true end
  end
  blocks[#blocks+1]=block('project',{locked=false},'and')
  state.search_session_active=true
  return M.apply(state,model)
end
-- Same Folder is an exclusive search operation, unlike ordinary folder
-- navigation. Keep *only* user-locked blocks and the new folder; a locked
-- block is never silently destroyed. Clear pending typed input as well.
function M.same_folder(state,model,path)
  if not path or path=='' then return nil,'No selected file folder' end
  local blocks=M.ensure(state,model)
  for i=#blocks,1,-1 do
    if blocks[i].locked~=true then table.remove(blocks,i) end
  end
  local already=false
  for _,b in ipairs(blocks) do
    if b.kind=='folder' and folder_key(b.path)==folder_key(path) then already=true;break end
  end
  if not already then blocks[#blocks+1]=block('folder',{path=path},'or') end
  state.query_input=''
  state.search_session_active=true
  return M.apply(state,model)
end
function M.add_metadata(state,model,source,key,value)
  local blocks=M.ensure(state,model)
  if not state.lock_new_filters then remove_unlocked(blocks);remove_unlocked_character(state) end
  blocks[#blocks+1]=block('metadata',{source=source,key=key,value=value},'and')
  state.search_session_active=true
  return M.apply(state,model)
end
function M.collection(state,model,id)
  local blocks=M.ensure(state,model)
  if not state.lock_new_filters then remove_unlocked(blocks);remove_unlocked_character(state) end
  blocks[#blocks+1]=block('collection',{collection_id=id},'and')
  state.search_session_active=true
  return M.apply(state,model)
end
-- Plain click deletes the clicked block, even when it was manually locked.
-- Ctrl+click keeps the clicked block and all protected blocks, deleting every
-- other unlocked block irrespective of kind. Nothing is refreshed if unchanged.
function M.remove(state,model,index,ctrl)
  local blocks=M.ensure(state,model)
  local target=blocks[index]
  if not target then return false end
  if ctrl then
    local removed=false
    for i=#blocks,1,-1 do
      if i~=index and blocks[i].locked~=true then
        table.remove(blocks,i)
        removed=true
      end
    end
    if not removed then return true end
  else
    table.remove(blocks,index)
  end
  return M.apply(state,model)
end
function M.cycle(state,model,index,ctrl)
  local blocks=M.ensure(state,model)
  local b=blocks[index]
  if not b then return end
  local next_op=({['and']='or',['or']='not',['not']='and'})[b.op] or 'and'
  if ctrl then
    -- A Ctrl action applies the clicked button's NEXT state to all blocks,
    -- not a separate per-block cycle (which would leave them inconsistent).
    for _,current in ipairs(blocks) do current.op=next_op end
  else b.op=next_op end
  return M.apply(state,model)
end
function M.toggle_lock(state,model,index,ctrl)
  local blocks=M.ensure(state,model)
  local b=blocks[index]
  if not b then return end
  local next_locked=not b.locked
  if ctrl then
    for _,current in ipairs(blocks) do current.locked=next_locked end
  else b.locked=next_locked end
  -- Changing protection does not change filter results. Avoid refreshing
  -- the whole MediaDB on a simple lock click; update the legacy snapshot
  -- and let the normal session saver persist the new state.
  M.sync_legacy(state,model)
  require('ui.search.navigation').observe(state,model)
  return true
end
function M.set_global_lock(state,model,enabled)
  state.lock_new_filters=enabled==true
  return M.apply(state,model)
end
function M.reset_unlocked(state,model)
  if state.lock_new_filters then return M.apply(state,model) end
  remove_unlocked(M.ensure(state,model))
  remove_unlocked_character(state)
  state.query_input='';state.search_session_active=true
  return M.apply(state,model)
end
-- Dedicated Clear action is intentionally stronger than search replacement:
-- it removes every chip, including protected folder/metadata/search blocks.
-- It does not alter the global lock toggle or the user's lock defaults.
function M.clear_all(state,model)
  if state.sound_character then
    state.sound_character.ranges={};state.sound_character.kind='all'
    state.sound_character.kind_op=nil;state.sound_character.kind_locked=nil
  end
  state.filter_blocks={}
  state.search_chips={}
  state.query_input=''
  state.folder_anchor_path=nil
  state.folder_drag_anchor=nil
  state.folder_drag_last_path=nil
  state.search_session_active=true
  return M.apply(state,model)
end
return M
