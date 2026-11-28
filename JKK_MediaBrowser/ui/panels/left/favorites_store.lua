-- @noindex
local CharacterFeatures=require('sound_character.features')
-- JKK Media Browser v2.8.8: persistent unified favorites and listened history.
-- This module only stores references/filter expressions, never edits media files.
local Chips = require('ui.search.chips')
local Aliases = require('ui.panels.left.folder_aliases')
local Indexer = require('database.search.indexer')
local Collections = require('ui.panels.left.collections_store')
local ConfirmDialog = require('ui.components.confirm_dialog')
local Hearing=require('ui.panels.left.hearing_session')
local M = {}
local function copy(value,depth)
  if type(value)~='table' or (depth or 0)>7 then return value end
  local out={}
  for k,v in pairs(value) do
    if type(k)=='string' or type(k)=='number' then
      if type(v)~='function' and type(v)~='userdata' then out[k]=copy(v,(depth or 0)+1) end
    end
  end
  return out
end
local function basename(path)
  return tostring(path or ''):match('[^/\\]+$') or tostring(path or '')
end
local function folder_of(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$')
end
local function path_key(path)
  return tostring(path or ''):gsub('/','\\'):lower()
end
function M.ensure(config)
  if type(config.favorites)~='table' then config.favorites={} end
  Collections.migrate_favorites(config)
  local g=config.favorites
  if type(g.slots)~='table' then g.slots={} end
  g.next_id=math.max(1,tonumber(g.next_id) or 1)
  if g.visible==nil then g.visible=true end
  return g
end
function M.was_heard(state,path)
  return Hearing.was_heard(state,path)
end
function M.mark_heard(state,path)
  if type(path)~='string' or path=='' or not state then return false end
  state.heard_files=state.heard_files or {}
  local normalized=path_key(path)
  local first=not Hearing.was_heard(state,path)
  Hearing.mark(state,path)
  state.heard_files[normalized]=true
  return first
end

local function name_filter(state,model)
  local names={}
  for _,chip in ipairs(state.search_chips or {}) do
    if chip.text and chip.text~='' then names[#names+1]=chip.text end
  end
  local folder=model.folder_filter
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='folder' then folder=b.path end
  end
  if folder then
    names[#names+1]=Aliases.get(state.folder_aliases,folder,basename(folder))
  end
  if model.metadata_filter then names[#names+1]=tostring(model.metadata_filter.value or '') end
  if CharacterFeatures.active(state.sound_character) then names[#names+1]='Sound Character' end
  if #names==0 then return 'All filters' end
  local title=table.concat(names,' + ')
  if #title>57 then title=title:sub(1,54)..'...' end
  return title
end
local function add(state,kind,path,snapshot,name)
  local g=M.ensure(state.layout_profiles)
  if #g.slots>=500 then return nil,'Maximum 500 favorites' end
  -- Avoid duplicate sound/folder entries. Filter snapshots may differ with lock state.
  if kind~='filters' then
    for _,entry in ipairs(g.slots) do
      if entry.kind==kind and path_key(entry.path)==path_key(path) then return entry end
    end
  end
  local id=g.next_id
  g.next_id=id+1
  local entry={id=id,kind=kind,path=path,snapshot=snapshot,name=name}
  g.slots[#g.slots+1]=entry
  if state.save_layout_profiles then state.save_layout_profiles() end
  return entry
end
function M.add_filters(state,model)
  local snap={
    search_chips=copy(state.search_chips or {}),
    query_input=state.query_input or '',
    search_session_active=state.search_session_active==true,
    folder_filter=model.folder_filter,
    metadata_filter=copy(model.metadata_filter),
    facet_filters=copy(model.filters or {}),
    folder_locked=state.folder_locked==true,
    metadata_locked=state.metadata_locked==true,
    facet_chip_locks=copy(state.facet_chip_locks or {}),
    filter_blocks=copy(state.filter_blocks or {}),
    character=CharacterFeatures.active(state.sound_character) and {
      kind=state.sound_character.kind,ranges=copy(state.sound_character.ranges),
      include_unknown=state.sound_character.include_unknown,
      kind_op=state.sound_character.kind_op,kind_locked=state.sound_character.kind_locked,
    } or nil,
  }
  if #snap.search_chips==0 and #(snap.filter_blocks or {})==0 and not snap.folder_filter and not snap.metadata_filter and not next(snap.facet_filters) and not snap.character then
    return nil,'There are no filters to favorite'
  end
  return add(state,'filters',nil,snap,name_filter(state,model))
end
function M.add_sound(state,item)
  if not item or not item.path or item.path=='' then return nil,'Select a sound first' end
  return Collections.add_default_sound(state,item)
end
function M.add_folder(state,path)
  if type(path)~='string' or path=='' then return nil,'Select a folder first' end
  return add(state,'filters',nil,{filter_blocks={{kind='folder',path=path,op='or'}},search_session_active=true},Aliases.get(state.folder_aliases,path,basename(path)))
end
function M.remove(state,id)
  local g=M.ensure(state.layout_profiles)
  for i,item in ipairs(g.slots) do
    if item.id==id then
      table.remove(g.slots,i)
      if state.save_layout_profiles then state.save_layout_profiles() end
      return true
    end
  end
  return nil,'Favorite no longer exists'
end
function M.activate(state,model,entry)
  if not entry then return nil,'Favorite no longer exists' end
  if entry.kind=='filters' or entry.kind=='folder' then
    local snap=entry.snapshot or {}
    local saved=copy(snap.filter_blocks)
    if type(saved)~='table' or #saved==0 then
      saved=Chips.ensure({search_chips=snap.search_chips},
        {folder_filter=snap.folder_filter or entry.path,metadata_filter=snap.metadata_filter})
    end
    if #saved==0 and not snap.character then return nil,'Favorite has no filter blocks' end
    if snap.character then
      local svc=require('sound_character.service').ensure(model,state)
      svc.config.kind=snap.character.kind or 'all'
      svc.config.kind_op=snap.character.kind_op;svc.config.kind_locked=snap.character.kind_locked
      svc.config.ranges=copy(snap.character.ranges or {})
      svc.config.include_unknown=snap.character.include_unknown==true
    end
    local blocks=Chips.ensure(state,model)
    local ucs_groups={}
    for _,saved_block in ipairs(saved) do
      saved_block.id=nil
      local b=Chips.new_block(saved_block.kind,saved_block)
      if b.ucs_group~=nil then
        local group=tostring(b.ucs_group)
        ucs_groups[group]=ucs_groups[group] or b.id
        b.ucs_group=ucs_groups[group]
      end
      -- A saved folder or project block filters results without selecting a navigation row.
      if b.kind=='folder' or b.kind=='project' or b.kind=='current_project' then b.search_only=true end
      blocks[#blocks+1]=b
    end
    state.search_session_active=true
    return Chips.apply(state,model)
  end
  if entry.kind=='sound' then
    -- Resolve a path against the LIVE MediaDB, not a stale serialized item id.
    local key=Indexer.normalize_path(entry.path)
    local lookup=model.index and model.index.path_to_item
    local item=lookup and (lookup[key] or lookup[Indexer.normalize_path(entry.path,true)])
    if not item then return nil,'Sound is missing from the current JKK database: '..tostring(entry.path) end
    local directory=folder_of(item.path)
    if not directory then return nil,'Sound has no parent folder' end
    -- A sound favorite is an explicit navigation; do not let a prior query hide it.
    state.search_chips={}
    state.metadata_locked=false
    model.metadata_filter=nil
    model.filters={}
    local results,err=Chips.select_folder(state,model,directory)
    if not results then return nil,err end
    model:select_item(item.id)
    state.selected_item_id=item.id
    state.pending_folder_reveal=directory
    state.favorite_request_play=item.path -- handled after selected source opens
    return item
  end
  return nil,'Unknown favorite type'
end
function M.rename(state,id,name)
  name=tostring(name or ''):match('^%s*(.-)%s*$')
  if name=='' then return nil,'Favorite name cannot be blank' end
  for _,e in ipairs(M.ensure(state.layout_profiles).slots) do
    if e.id==id then e.name=name:sub(1,80);state.save_layout_profiles();return true end
  end
  return nil,'Favorite not found'
end
function M.label(entry)
  return (entry.kind=='filters' and 'Filter blocks') or
    (entry.kind=='sound' and 'Sound') or 'Folder'
end
function M.draw_confirmation(ctx,state)
  local id=state.favorite_delete_id
  if not id then return end
  local entry
  for _,slot in ipairs(M.ensure(state.layout_profiles).slots) do
    if slot.id==id then entry=slot;break end
  end
  if not entry then state.favorite_delete_id=nil;return end
  ConfirmDialog.draw(ctx,state,{
    id='jkk_favorite_confirm',title='Delete Favorite?',
    question='Remove favorite "'..tostring(entry.name)..'"?',
    on_delete=function() M.remove(state,id);state.favorite_delete_id=nil end,
    on_cancel=function() state.favorite_delete_id=nil end,
  })
end
return M
