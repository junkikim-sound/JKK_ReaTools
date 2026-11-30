-- @noindex
-- Transient Unreal overlay for the existing search model, never a separate UI.
local Source=require('audio.unreal_source')
local Indexer=require('database.search.indexer')
local Paths=require('storage.paths')
local M={ROOT='jkk-unreal://root'}
local function norm(p) return tostring(p or ''):gsub('\\','/'):gsub('/+$',''):lower() end
function M.filter_path(path) return path and ('jkk-unreal://'..norm(path)) or M.ROOT end
function M.has_filter(blocks)
  for _,b in ipairs(blocks or {}) do if b.kind=='folder' and b.unreal_only then return true end end
  return false
end
local function begin_scan(state)
  local roots=Source.roots()
  state._unreal_catalog_scan={roots=roots,at=1,items={}}
end
function M.invalidate(state)
  state._unreal_catalog_ready=nil
  begin_scan(state)
end
function M.select_folder(state,model,path)
  local Chips=require('ui.search.chips')
  local blocks=Chips.ensure(state,model)
  for i=#blocks,1,-1 do
    if blocks[i].kind=='folder' or blocks[i].kind=='project' then table.remove(blocks,i) end
  end
  blocks[#blocks+1]=Chips.new_block('folder',{
    path=M.filter_path(path),unreal_only=true,unreal_root=path,
    label=path and (path:match('[^/\\]+$') or path) or 'All Assets',
  },'or')
  state.search_session_active=true
  if not state._unreal_catalog_ready and not state._unreal_catalog_scan then begin_scan(state) end
  return Chips.apply(state,model)
end
function M.resolve(item)
  if not item or not item.unreal_asset then return item end
  if item.unreal_ready then return item end
  local path,err=Source.import_path(item.unreal_asset)
  if not path then item.unreal_error=tostring(err);return nil,err end
  item.path=path
  item.record.path=path
  item.unreal_ready=true;item.unreal_error=nil
  -- Only the private WAV can reach REAPER's PCM/metadata APIs.
  local Reader=require('database.metadata.metadata_reader')
  if Reader.available(reaper) then
    local info=Reader.extract(path,reaper,Reader.plan(nil))
    if info then
      item.data=info.native_data or {};item.user=info.user or {}
      local t=info.technical or {}
      local mins,secs=tostring(t.l or ''):match('^(%d+):([%d.]+)$')
      item.technical={sample_rate=tonumber(t.s),channels=tonumber(t.n),bit_depth=tonumber(t.i),
        duration_seconds=mins and (tonumber(mins)*60+tonumber(secs)) or nil}
    end
  end
  return item
end
function M.tick(state,model)
  if state._resident_hidden or state.open==false then return end
  if not state._unreal_catalog_ready and not state._unreal_catalog_scan and M.has_filter(state.filter_blocks) then
    begin_scan(state)
  end
  local scan=state._unreal_catalog_scan
  if not scan then return end
  local start=os.clock()
  for _=1,160 do
    local root=scan.roots[scan.at]
    if not root then
      local items,by_id,by_path={},{},{}
      model._unreal_ids=model._unreal_ids or {}
      model._unreal_next_id=model._unreal_next_id or -1000000000
      local private=Paths.directory('unreal_cache',false)
      if not private then state.notice='Cannot resolve the private Unreal cache folder.';state._unreal_catalog_scan=nil;return end
      for _,asset in ipairs(scan.items) do
        local k=norm(asset.path)
        if not by_path[k] then
          local id=model._unreal_ids[k]
          if not id then id=model._unreal_next_id;model._unreal_next_id=id-1;model._unreal_ids[k]=id end
          -- Unresolved rows NEVER carry a game path as their playable path.
          local path=private..'/unresolved/'..tostring(-id)..'.wav'
          local blob=Indexer.normalize_text(asset.name..' '..asset.relative)
          local item={id=id,path=path,filename=asset.name,extension='uasset',
            unreal_asset=asset,unreal_source_path=asset.path,unreal_virtual=true,
            data={},user={},technical={},search_values={blob},search_blob=blob,
            record={path=path,filename=asset.name}}
          items[#items+1]=item;by_id[id]=item;by_path[k]=item
        end
      end
      table.sort(items,function(a,b) return a.unreal_source_path:lower()<b.unreal_source_path:lower() end)
      model.unreal_items=items;model.unreal_items_by_id=by_id
      state._unreal_catalog_scan=nil;state._unreal_catalog_ready=true
      state.notice=nil
      if M.has_filter(state.filter_blocks) then
        local _,err=model:refresh('',{quiet=true});if err then state.notice=err end
      end
      return
    end
    if not scan.worker then scan.worker=Source.scan(root) end
    if coroutine.status(scan.worker)=='dead' then scan.at=scan.at+1;scan.worker=nil
    else
      local ok,asset=coroutine.resume(scan.worker)
      if not ok then state.notice='Unreal scan: '..tostring(asset);state._unreal_catalog_scan=nil;return end
      if asset then scan.items[#scan.items+1]=asset end
    end
    if os.clock()-start>.004 then break end
  end
  state.notice=string.format('Reading Unreal assets: %d',#scan.items)
end
function M.close(state) state._unreal_catalog_scan=nil end
return M
