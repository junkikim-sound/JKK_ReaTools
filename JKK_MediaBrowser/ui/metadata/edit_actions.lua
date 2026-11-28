-- @noindex
-- In-Inspector staged editing and cooperative WAV-only batch writer.
local Groups=require('database.metadata.metadata_groups')
local Wav=require('database.metadata.wav_writer')
local Refresh=require('database.metadata.db_refresh')
local IndexReload=require('ui.database.index_reload')
local M={}
local function normalized(path)
  local s=tostring(path or ''):gsub('\\','/')
  return package.config:sub(1,1)=='\\' and s:lower() or s
end
function M.selected(state,model)
  local result,seen={},{}
  if (state.multi_count or 0)>1 then
    for id in pairs(state.multi_selected or {}) do
      local item=model.index and model.index.items[id]
      if item and item.path and not seen[normalized(item.path)] then
        result[#result+1]=item;seen[normalized(item.path)]=true
      end
    end
    table.sort(result,function(a,b)return tostring(a.path)<tostring(b.path) end)
  else
    local item=model:get_selected_item()
    if item then result[1]=item end
  end
  return result
end
local function selection_stamp(items)
  local parts={}
  for _,item in ipairs(items) do parts[#parts+1]=item.path end
  return table.concat(parts,'\0')
end
function M.editor(state,model)
  local prior=state.metadata_editor
  local selection=state.multi_selected
  local count=state.multi_count or 0
  if prior and prior._selection_ref==selection and prior._selection_count==count
    and prior._selected_id==model.selected_item_id and prior._index_ref==model.index then
    return prior
  end
  local items=M.selected(state,model)
  local stamp=selection_stamp(items)
  local editor=state.metadata_editor
  -- A different selection always cancels unsaved Inspector edits. Do not
  -- retain stale items or trap the user in a detached pending editor.
  if not editor or editor.stamp~=stamp or editor._index_ref~=model.index then
    editor={stamp=stamp,items=items,pending={},active=nil,text=''}
    state.metadata_editor=editor
    -- Keep a completed WAV-saved/DB-failed warning while the same file stays
    -- selected, but discard the prior file's result on a real selection change.
    if not state.metadata_write_feedback or
        state.metadata_write_feedback.stamp~=stamp then
      state.metadata_write_feedback=nil
    end
  end
  editor._selection_ref=selection
  editor._selection_count=count
  editor._selected_id=model.selected_item_id
  editor._index_ref=model.index
  return editor
end
function M.clear(state) state.metadata_editor=nil end
local function current(item,id)
  local group=Groups.group_from_field_id(id)
  if group then
    -- Resolve the same physical priority for every selected file. The cached
    -- unified value may have been produced by an older DB generation.
    if type(item.user)=='table' or type(item.data)=='table' then
      return Groups.resolve({user=item.user,data=item.data},group) or ''
    end
    return Groups.resolve(item,group) or ''
  end
  local source,key=tostring(id):match('^([^:]+):(.+)$')
  if source=='technical' then
    local tech=item.technical or {};local data=item.data or {}
    if key=='duration' then
      local n=tonumber(tech.duration_seconds)
      if n then return string.format('%d:%05.2f',math.floor(n/60),n%60) end
      return tostring(data.r or data.l or '')
    end
    if key=='sample_rate' then return tostring(tech.sample_rate or data.s or '') end
    if key=='channels' then return tostring(tech.channels or data.n or '') end
    if key=='bit_depth' then return tostring(tech.bit_depth or data.i or '') end
    return ''
  end
  local dict=(source=='user' and item.user) or (source=='data' and item.data) or {}
  return tostring(dict[key] or '')
end
local function compare_value(value)
  -- REAPER metadata may differ only in CRLF or harmless trailing spaces.
  -- Keep the original value for editing; normalize only for equality tests.
  return tostring(value or ''):gsub('\r\n','\n'):gsub('^%s+',''):gsub('%s+$','')
end
function M.display(editor,id)
  local p=editor.pending[id]
  if p~=nil then return p,false,true end
  local first,has=nil,false
  for _,item in ipairs(editor.items or {}) do
    local v=current(item,id)
    if not has then first=v;has=true
    elseif compare_value(first)~=compare_value(v) then return 'Multiple values',true,false end
  end
  return (first or ''),false,false
end
local data_map={t='INFO:INAM',a='INFO:IART',b='INFO:IPRD',y='INFO:ICRD',g='INFO:IGNR',c='INFO:ICMT',d='BWF:Description'}
function M.physical(item,id)
  local group=Groups.group_from_field_id(id)
  if group then
    local value,chosen=Groups.resolve_source(item,group)
    if chosen and value~='' then
      return chosen.source=='user' and chosen.key or data_map[chosen.key]
    end
    -- Fallback OFF must not silently write a lower-priority source.
    local primary=Groups.sources(group)[1]
    if primary then return primary.source=='user' and primary.key or data_map[primary.key] end
    return nil
  end
  local source,key=id:match('^([^:]+):(.+)$')
  if source=='user' then return key end
  if source=='data' then return data_map[key] end
end
function M.can_edit(id)
  if Groups.group_from_field_id(id) then return true end
  local source,key=id:match('^([^:]+):(.+)$')
  return source=='user' or (source=='data' and data_map[key]~=nil)
end
function M.stage(editor,id,value)
  if not M.can_edit(id) then return nil,'Technical/audio data is read-only' end
  value=tostring(value or '')
  if value:find('%z') then return nil,'NUL characters are not permitted in metadata' end
  editor.pending[id]=value
  editor.active=nil
  return true
end
function M.operations(editor)
  local changes={}
  for _,item in ipairs(editor.items or {}) do
    if type(item.path)=='string' and item.path:lower():match('%.wav$') then
      local edits={}
      for id,value in pairs(editor.pending or {}) do
        if M.can_edit(id) then
          local raw=M.physical(item,id)
          if not raw then return nil,'No writable WAV field for '..id end
          if value~=current(item,id) then
            local intended=value=='' and false or value
            if edits[raw]~=nil and edits[raw]~=intended then
              return nil,'Conflicting Inspector edits target '..raw..' in '..tostring(item.path)
            end
            edits[raw]=intended
          end
        end
      end
      if next(edits) then changes[item.path]={item=item,changes=edits} end
    else return nil,'Only WAV files can be edited: '..tostring(item.path) end
  end
  return changes
end
-- Apply verified on-disk metadata to the CURRENT RAM index immediately.
-- The cooperative whole-index reload may take many frames on a large library;
-- without this, Inspector shows the previous value until a second user edit.
local Native=require('database.metadata.native_data_fields')
function M.refresh_memory(model,succeeded)
  local idx=model and model.index
  if not idx then return end
  for path,operation in pairs(succeeded or {}) do
    local keys,affected={},{}
    for key in pairs(operation.changes) do
      if key~=Wav.ARTWORK_KEY then keys[#keys+1]=key end
      for _,field in ipairs(Native.fields) do
        for _,alias in ipairs(field.tags) do
          if alias==key then affected[field.key]=true end
        end
      end
    end
    for _,field in ipairs(Native.fields) do
      if affected[field.key] then
        for _,alias in ipairs(field.tags) do keys[#keys+1]=alias end
      end
    end
    local values=Wav.read(path,keys)
    if values then
      local target=normalized(path)
      local search_key=require('database.search.indexer').normalize_path(path,
        package.config:sub(1,1)=='\\')
      local rows=idx.path_to_items and idx.path_to_items[search_key]
      if not rows then
        rows={}
        for _,entry in pairs(idx.items or {}) do
          if normalized(entry.path)==target then rows[#rows+1]=entry end
        end
      end
      local Groups=require('database.metadata.metadata_groups')
      for _,item in ipairs(rows) do
        item.user=item.user or {};item.data=item.data or {}
        if operation.changes[Wav.ARTWORK_KEY] then
          local bytes,mime,offset,length=Wav.read_artwork(path)
          if bytes and offset then
            local descriptor=string.format('mime:%s offset:%d length:%d',mime,offset,length)
            item.data.j=descriptor
            item.user['ID3:APIC']=descriptor
            item.user['ID3:APIC_TYPE']='3'
          else
            item.data.j=nil;item.user['ID3:APIC']=nil
          end
        end
        for key in pairs(operation.changes) do
          local raw=Wav.aliases[key] or key
          if ({ASWG=true,IXML=true,BWF=true,ID3=true,INFO=true,XMP=true})[raw:match('^([^:]+):')] then
            item.user[raw]=values[key] or nil
          end
        end
        for _,field in ipairs(Native.fields) do
          if affected[field.key] then
            local found
            for _,alias in ipairs(field.tags) do
              if values[alias] and values[alias]~='' then found=values[alias];break end
            end
            item.data[field.key]=found
          end
        end
        item.unified=Groups.precompute(item)
      end
    end
  end
end
local function busy(state)
  return state.metadata_write_task or state.db_edit_rescan_task or state.db_edit_path_task
    or state.db_index_reload_task or state.db_update_task or state.db_edit_cache_queue
end
-- The JKK waveform engine retains a REAPER PCM_Source for the selected WAV.
-- On Windows that handle (and SWS playback) may prevent the atomic rename in
-- wav_writer.lua. Release ONLY handles pointing to WAVs in this write batch.
-- The bottom panel deliberately avoids reopening them until the batch ends.
local function release_jkk_sources(state,entries)
  local targets={}
  for path in pairs(entries) do targets[normalized(path)]=true end
  local function target(path)return path and targets[normalized(path)] end
  local released=false
  local preview=state.audio_preview
  if preview and target(preview.path) then
    if type(preview.stop)=='function' then pcall(preview.stop,preview) end
    if type(preview.set_item)=='function' then pcall(preview.set_item,preview,nil,0) end
    state.preview_paused=true;released=true
  end
  local viz=state.visualizer
  if viz and target(viz.path) then
    if type(viz.set_item)=='function' then pcall(viz.set_item,viz,nil) end
    state._visualizer_first_paint_id=nil
    state._visualizer_source_dwell_until=nil
    released=true
  end
  -- Do not auto-play a WAV just as its replacement is being finalized.
  if released then state.suppress_initial_autoplay=true end
end
M.release_jkk_sources=release_jkk_sources
function M.begin(state,model,entries)
  if busy(state) then return nil,'Finish the current metadata or database job first' end
  if not model or not model.index or not model.loaded_databases then return nil,'No loaded JKK database' end
  local paths={}
  for path,operation in pairs(entries or {}) do
    paths[#paths+1]=path
    if not operation.item or not operation.item.database_index then return nil,'File is not in the JKK database: '..path end
  end
  if #paths==0 then return nil,'No changed metadata values to save' end
  table.sort(paths)
  -- Before touching any WAV, validate the entire batch, including XML/ID3
  -- formats. An unsupported tag blocks the batch before any file is changed.
  for _,path in ipairs(paths) do
    local plan,err=Wav.prepare(path,entries[path].changes)
    if not plan then return nil,path..': '..tostring(err) end
  end
  local selected=M.selected(state,model)
  local task={paths=paths,entries=entries,index=0,succeeded={},failed={},saved=0,
    bytes=0,stage='Writing WAV metadata',finished=false,
    selection_stamp=selection_stamp(selected)}
  local function clock() return reaper and reaper.time_precise and reaper.time_precise() or os.clock() end
  task.co=coroutine.create(function()
    for i,path in ipairs(paths) do
      task.index=i;task.current=path;task.stage='Writing WAV metadata'
      local sliced=clock()
      local done,why=Wav.write(path,entries[path].changes,function(bytes)
        task.bytes=task.bytes+bytes
        if clock()-sliced>0.007 then sliced=clock();coroutine.yield() end
      end)
      if done then
        local keys={}
        for key in pairs(entries[path].changes) do
          if key~=Wav.ARTWORK_KEY then keys[#keys+1]=key end
        end
        local persisted,read_error=Wav.read(path,keys)
        local mismatch=not persisted and ('Cannot reopen saved WAV: '..tostring(read_error)) or nil
        if persisted then
          for _,key in ipairs(keys) do
            local expected=entries[path].changes[key]
            if (persisted[key] or '')~=(expected==false and '' or tostring(expected)) then
              mismatch='Readback mismatch in '..key;break
            end
          end
          local art=entries[path].changes[Wav.ARTWORK_KEY]
          if art and not mismatch then
            local bytes,mime=Wav.read_artwork(path)
            if bytes~=art.bytes or mime~=art.mime then
              mismatch='Readback mismatch in embedded ID3 artwork'
            end
          end
        end
        if mismatch then
          -- The file may already be changed. Never declare a successful DB
          -- update; report the exact file for rescan/recovery instead.
          task.failed[#task.failed+1]=path..': WAV replaced but '..mismatch..' (rescan this file)'
        else
          task.succeeded[path]=entries[path]
          task.saved=task.saved+1
        end
      else
        task.failed[#task.failed+1]=path..': '..tostring(why)
      end
      coroutine.yield()
    end
    if task.saved>0 then
      task.stage='Refreshing changed FILE records'
      local updated,why
      if model.engine=='sqlite' then
        -- Catalog first (record-level, instant); the .ReaperFileList is saved
        -- in the background by the SQLite engine.
        updated,why=require('ui.model.sqlite_engine').apply_metadata(model,task.succeeded)
      else
        updated,why=Refresh.apply(model,task.succeeded)
      end
      task.db_updated=updated or 0
      task.db_error=why
      if not why and model.engine~='sqlite' then M.refresh_memory(model,task.succeeded) end
    end
    return true
  end)
  state.metadata_write_task=task
  state.metadata_write_feedback=nil
  release_jkk_sources(state,entries)
  return task
end
function M.tick(state,model)
  local task=state.metadata_write_task
  if not task then return end
  local started=(reaper and reaper.time_precise and reaper.time_precise()) or os.clock()
  repeat
    local resumed,success,why=coroutine.resume(task.co)
    if not resumed then
      task.failed[#task.failed+1]='Metadata job exception: '..tostring(success)
      task.db_error=task.db_error or tostring(success)
      break
    end
    if coroutine.status(task.co)=='dead' then break end
  until ((reaper and reaper.time_precise and reaper.time_precise()) or os.clock())-started>0.009
  if coroutine.status(task.co)~='dead' and not task.db_error then return end
  state.metadata_write_task=nil
  local report=('WAV metadata saved: %d/%d files.'):format(task.saved,#task.paths)
  if #task.failed>0 then
    report=report..(' %d errors: %s'):format(#task.failed,table.concat(task.failed,' | '))
  end
  if task.db_error then report=report..' DB refresh failed; use Rescan All for affected WAVs: '..tostring(task.db_error)
  else report=report..(' JKK DB updated: %d FILE records.'):format(task.db_updated or 0) end
  state.metadata_result=report
  if task.saved<#task.paths or task.db_error then
    -- A durable failure, shown beside Apply rather than disappearing into
    -- the topbar notice (which is reserved for database jobs).
    state.metadata_write_feedback={stamp=task.selection_stamp,kind='error',message=report}
  else
    state.metadata_write_feedback=nil
  end
  state.notice=report
  state._topbar_pending_job_result=report
  if task.saved>0 then
    for path,operation in pairs(task.succeeded or {}) do
      if operation.changes and operation.changes[Wav.ARTWORK_KEY] then
        require('ui.media.artwork').invalidate(state,path)
      end
    end
    M.clear(state)
    if not task.db_error and model.engine=='sqlite' then
      -- Row ids are stable: re-run the current search in place; selection,
      -- scroll and tabs stay as they are.
      local ok,err=model:refresh('',{quiet=true})
      state._validated_results_ref=nil
      if not ok then state.notice=report..' Result refresh failed: '..tostring(err) end
    elseif not task.db_error then
      local selected={}
      for _,item in ipairs(M.selected(state,model)) do selected[#selected+1]=item.path end
      local _,err=IndexReload.start(state,model,{discard_search=false,clear_search=false,
        mode='reload',on_finish=function(ok,why)
          if not ok then state.notice='WAV saved but index refresh failed: '..tostring(why);return end
          -- Restore multi-selection by path, even if IDs changed on reload.
          local chosen={}
          for _,path in ipairs(selected) do
            local key=require('database.search.indexer').normalize_path(path,package.config:sub(1,1)=='\\')
            local rows=model.index and model.index.path_to_items[key]
            if rows then for _,row in ipairs(rows) do chosen[row.id]=true;break end end
          end
          local count=0;for _ in pairs(chosen) do count=count+1 end
          state.multi_selected=chosen;state.multi_count=count
          state._validated_results_ref=nil
          if count==1 then for id in pairs(chosen) do model:select_item(id) end end
        end})
      if err then state.notice=report..' Index reload failed to start: '..tostring(err) end
    end
  end
end
return M
