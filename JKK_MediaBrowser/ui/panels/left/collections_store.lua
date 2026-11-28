-- @noindex
-- v2.8.9 virtual collections. Only path references are persisted.
local Chips=require('ui.search.chips')
local ConfirmDialog=require('ui.components.confirm_dialog')
local M={}
local function key(path) return tostring(path or ''):gsub('/','\\'):lower() end
local function basename(path) return tostring(path or ''):match('[^/\\]+$') or tostring(path or '') end
function M.ensure(config)
  if type(config.collections)~='table' then config.collections={slots={},next_id=1,visible=true,height=155} end
  local g=config.collections
  g.slots=g.slots or {};g.next_id=tonumber(g.next_id) or 1
  if g.visible==nil then g.visible=true end
  return g
end
function M.add(state,name)
  local g=M.ensure(state.layout_profiles)
  local id=g.next_id;g.next_id=id+1
  local entry={id=id,name=(name and name~='' and name or ('Collection '..string.format('%02d',id))),paths={}}
  g.slots[#g.slots+1]=entry
  if state.save_layout_profiles then state.save_layout_profiles() end
  return entry
end
function M.rename(state,id,name)
  name=tostring(name or ''):match('^%s*(.-)%s*$')
  if name=='' then return nil,'Collection name cannot be empty' end
  for _,c in ipairs(M.ensure(state.layout_profiles).slots) do
    if c.id==id then c.name=name:sub(1,80);state.save_layout_profiles();return true end
  end
  return nil,'Collection not found'
end
function M.remove(state,id)
  local g=M.ensure(state.layout_profiles)
  for i,c in ipairs(g.slots) do
    if c.id==id then table.remove(g.slots,i);state.save_layout_profiles();return true end
  end
  return nil,'Collection not found'
end
function M.add_path(state,id,path)
  if not path or path=='' then return nil,'Missing sound path' end
  for _,c in ipairs(M.ensure(state.layout_profiles).slots) do
    if c.id==id then
      for _,v in ipairs(c.paths or {}) do if key(v)==key(path) then return true end end
      c.paths[#c.paths+1]=path
      state.save_layout_profiles()
      return true
    end
  end
  return nil,'Collection not found'
end
-- A multi-selection is one collection mutation, not N layout writes.
-- Preserve existing order, deduplicate paths and persist only once.
function M.add_paths(state,id,paths)
  local collection=M.get(state,id)
  if not collection then return nil,'Collection not found' end
  collection.paths=collection.paths or {}
  local known={}
  for _,path in ipairs(collection.paths) do known[key(path)]=true end
  local added=0
  for _,path in ipairs(paths or {}) do
    if type(path)=='string' and path~='' and not known[key(path)] then
      collection.paths[#collection.paths+1]=path
      known[key(path)]=true
      added=added+1
    end
  end
  if added>0 and state.save_layout_profiles then state.save_layout_profiles() end
  return added
end
function M.activate(state,model,id)
  model.collections=M.ensure(state.layout_profiles).slots
  return Chips.collection(state,model,id)
end
function M.get(state,id)
  for _,c in ipairs(M.ensure(state.layout_profiles).slots) do if c.id==id then return c end end
end
function M.add_default_sound(state,item)
  local g=M.ensure(state.layout_profiles)
  local target
  for _,c in ipairs(g.slots) do if c.name=='Saved Sounds' then target=c;break end end
  target=target or M.add(state,'Saved Sounds')
  return M.add_path(state,target.id,item.path)
end
function M.migrate_favorites(config)
  local favorites=config.favorites
  if type(favorites)~='table' or favorites.migrated_v289 then return end
  local g=M.ensure(config)
  local sound_paths={}
  local preserved={}
  for _,e in ipairs(favorites.slots or {}) do
    if e.kind=='sound' and e.path then sound_paths[#sound_paths+1]=e.path
    elseif e.kind=='folder' and e.path then
      -- Legacy folder favorites remain accessible as filter favorites.
      e.kind='filters'
      e.snapshot={filter_blocks={{kind='folder',path=e.path,op='or'}},search_session_active=true}
      preserved[#preserved+1]=e
    elseif e.kind=='filters' then preserved[#preserved+1]=e end
  end
  if #sound_paths>0 then
    local c
    for _,entry in ipairs(g.slots) do if entry.name=='Imported Favorite Sounds' then c=entry;break end end
    if not c then c={id=g.next_id,name='Imported Favorite Sounds',paths={}};g.next_id=g.next_id+1;g.slots[#g.slots+1]=c end
    local have={}
    for _,p in ipairs(c.paths) do have[key(p)]=true end
    for _,p in ipairs(sound_paths) do if not have[key(p)] then c.paths[#c.paths+1]=p;have[key(p)]=true end end
  end
  favorites.slots=preserved
  favorites.migrated_v289=true
end
function M.draw_dialogs(ctx,state)
  local r=reaper
  if state.rename_kind and state.rename_target_id then
    local collection=state.rename_kind=='collection'
    local function clear_rename()
      state.rename_kind,state.rename_target_id,state.rename_text,state.rename_error=nil,nil,nil,nil
    end
    ConfirmDialog.draw(ctx,state,{
      id='jkk_saved_item_name',title=collection and 'Rename Collection' or 'Rename Favorite',
      action_label='OK',note=state.rename_error or 'Display name',
      draw_body=function(ctx,center)
        center(ctx,260)
        r.ImGui_SetNextItemWidth(ctx,260)
        if r.ImGui_IsWindowAppearing(ctx) then r.ImGui_SetKeyboardFocusHere(ctx,0) end
        local flags=r.ImGui_InputTextFlags_EnterReturnsTrue() | r.ImGui_InputTextFlags_AutoSelectAll()
        local entered,value=r.ImGui_InputText(ctx,'##saved_item_name',state.rename_text or '',flags)
        if type(value)=='string' and value~=state.rename_text then
          state.rename_text,state.rename_error=value,nil
        end
        return entered
      end,
      on_submit=function()
        local store=collection and M or require('ui.panels.left.favorites_store')
        local ok,err=store.rename(state,state.rename_target_id,state.rename_text)
        if ok then clear_rename() else state.rename_error=err end
        return ok
      end,
      on_cancel=clear_rename,
    })
  end
  if state.collection_delete_id then
    local id=state.collection_delete_id
    local entry=M.get(state,id)
    if not entry then state.collection_delete_id=nil;return end
    ConfirmDialog.draw(ctx,state,{
      id='jkk_collection_delete',title='Delete Collection?',
      question='Remove collection "'..tostring(entry.name)..'"?',
      note='Original sound files will never be modified.',
      on_delete=function() M.remove(state,id);state.collection_delete_id=nil end,
      on_cancel=function() state.collection_delete_id=nil end,
    })
  end
end
return M
