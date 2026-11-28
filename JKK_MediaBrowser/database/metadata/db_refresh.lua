-- @noindex
-- Update only successful WAV FILE records in JKK-owned .ReaperFileList files.
-- Never writes native Media Explorer database or scans unrelated media files.
local Editor=require('database.catalog.db_editor')
local Store=require('database.catalog.jkk_store')
local Native=require('database.metadata.native_data_fields')
local Reader=require('database.metadata.metadata_reader')
local Wav=require('database.metadata.wav_writer')
local M={}
local function norm(path)
  local s=tostring(path or ''):gsub('\\','/')
  return package.config:sub(1,1)=='\\' and s:lower() or s
end
local function quote(s) return '"'..tostring(s or ''):gsub('"','""'):gsub('[\r\n]',' ')..'"' end
local function user_tag(line)
  return line:match('^%s*USER%s+"(.-)"') or line:match('^%s*USER%s+(%S+)')
end
local function to_data_fields(text)
  local result={};local i=1
  local raw=text:match('^%s*DATA%s+(.*)$') or ''
  while i<=#raw do
    local a,b=raw:find('"',i,true);if not a then break end
    local buffer={};local pos=a+1
    while pos<=#raw do
      local c=raw:sub(pos,pos)
      if c=='"' then
        if raw:sub(pos+1,pos+1)=='"' then buffer[#buffer+1]='"';pos=pos+2
        else break end
      else buffer[#buffer+1]=c;pos=pos+1 end
    end
    if pos>#raw then return nil,'Unterminated DATA token' end
    result[#result+1]=table.concat(buffer)
    i=pos+1
  end
  return result
end
local function updated_data(rows,info,edits,path)
  local affected={}
  for _,field in ipairs(Native.fields) do
    for _,source in ipairs(field.tags) do
      if edits[source]~=nil then affected[field.key]=true end
    end
  end
  local replace_artwork=edits[Wav.ARTWORK_KEY]~=nil
  if not next(affected) and not replace_artwork then return rows end
  local retained,known,position={}, {}, nil
  -- position = where the first DATA line sits among the NON-DATA lines, so
  -- the rebuilt DATA line returns to its place right after FILE. (Using the
  -- token count here put DATA before FILE, attaching it to the previous record.)
  local non_data=0
  for _,line in ipairs(rows) do
    if not line:match('^%s*DATA%s+') then non_data=non_data+1 end
    if line:match('^%s*DATA%s+') then
      position=position or non_data+1
      local tokens,err=to_data_fields(line)
      if not tokens then return nil,err end
      for _,token in ipairs(tokens) do
        local key=token:match('^([^:]+):')
        if not (key and (affected[key] or (replace_artwork and key=='j'))) then retained[#retained+1]=token end
      end
    end
  end
  local changed={}
  for _,token in ipairs(retained) do
    local key=token:match('^([^:]+):')
    if key then known[key]=true end
  end
  for _,field in ipairs(Native.fields) do
    local key=field.key
    if affected[key] then
      local value=info.native_data and info.native_data[key]
      if value and value~='' then changed[#changed+1]=key..':'..value end
    end
  end
  if replace_artwork then
    local bytes,mime,offset,length=Wav.read_artwork(path)
    if not bytes or not mime or not offset then return nil,'Cannot locate new embedded artwork in saved WAV' end
    changed[#changed+1]=string.format('j:mime:%s offset:%d length:%d',mime,offset,length)
  end
  local out={}
  for _,line in ipairs(rows) do if not line:match('^%s*DATA%s+') then out[#out+1]=line end end
  if #retained+#changed>0 then
    local tokens={}
    for _,token in ipairs(retained) do tokens[#tokens+1]=quote(token) end
    for _,token in ipairs(changed) do tokens[#tokens+1]=quote(token) end
    table.insert(out,position or math.min(#out+1,2),'DATA '..table.concat(tokens,' '))
  end
  return out
end
local function patch_entry(entry,info,edits,bytes)
  local paths={}
  for key in pairs(edits) do
    local raw=Wav.aliases[key] or key
    if ({ASWG=true,IXML=true,BWF=true,ID3=true,INFO=true,XMP=true})[raw:match('^([^:]+):')] then paths[raw]=true end
  end
  local replace_artwork=edits[Wav.ARTWORK_KEY]~=nil
  if replace_artwork then
    paths['ID3:APIC']=true
    paths['ID3:APIC_TYPE']=true
  end
  local edited={}
  local all={}
  for k in pairs(paths) do all[#all+1]=k end
  if #all>0 then
    local values,err=Wav.read(entry.path,all)
    if not values then return nil,err end
    edited=values
  end
  if replace_artwork then
    local bytes,mime,offset,length=Wav.read_artwork(entry.path)
    if not bytes or not mime or not offset then return nil,'Saved WAV has no valid embedded artwork' end
    edited['ID3:APIC']=string.format('mime:%s offset:%d length:%d',mime,offset,length)
    edited['ID3:APIC_TYPE']='3'
  end
  local out,seen={},{}
  for _,line in ipairs(entry.lines or {}) do
    if line:match('^%s*USER%s+') then
      local key=user_tag(line)
      if key and paths[key] then
        if not seen[key] and edited[key]~=nil and edited[key]~='' then
          out[#out+1]='USER '..quote(key)..' '..quote(edited[key])..' 0'
        end
        seen[key]=true
      else out[#out+1]=line end
    elseif line:match('^%s*FILE%s+') then
      local pre,old,rest=line:match('^(%s*FILE%s+".-"%s+)(%d+)(.*)$')
      if not pre then pre,old,rest=line:match('^(%s*FILE%s+%S+%s+)(%d+)(.*)$') end
      out[#out+1]=pre and (pre..tostring(bytes)..rest) or line
    else out[#out+1]=line end
  end
  for _,key in ipairs(all) do
    if not seen[key] and edited[key]~=nil and edited[key]~='' then
      out[#out+1]='USER '..quote(key)..' '..quote(edited[key])..' 0'
    end
  end
  local updated,err=updated_data(out,info,edits,entry.path)
  if not updated then return nil,err end
  entry.lines=updated
  return true
end
-- The same FILE-record update as apply(), on a detached record (its FileList
-- lines). Used by the SQLite engine, which keeps the record in the catalog.
function M.patch_record(model,path,lines,changes)
  local entry={path=path,lines=lines}
  local info,exerr=Reader.extract(path,reaper,Reader.plan(model.column_config))
  if not info then return nil,'WAV saved but DB refresh could not read '..path..': '..tostring(exerr) end
  local inspected,why=Wav.inspect(path)
  if not inspected then return nil,why end
  local success,err=patch_entry(entry,info,changes,inspected.bytes)
  if not success then return nil,err end
  return entry.lines
end
function M.apply(model,successful)
  -- successful = { [wav_full_path] = { changes = { [key]=value } } }
  local groups={}
  for path,operation in pairs(successful or {}) do
    local item=operation.item
    local idx=item and item.database_index
    local db=idx and model.loaded_databases and model.loaded_databases[idx]
    if not db then return nil,'Cannot identify JKK database for '..path end
    local safe,why=Store.require_owned(db)
    if not safe then return nil,why end
    groups[db.path]=groups[db.path] or {db=db,paths={}}
    groups[db.path].paths[norm(path)]={path=path,changes=operation.changes}
  end
  local updated=0
  for database_path,group in pairs(groups) do
    local data,readerr=Editor.read(database_path)
    if not data then return nil,readerr end
    local parsed=Editor.parse(data)
    local processed={}
    for _,entry in ipairs(parsed.records) do
      local change=group.paths[norm(entry.path)]
      if change then
        local info,exerr=Reader.extract(change.path,reaper,Reader.plan(model.column_config))
        if not info then return nil,'WAV saved but DB refresh could not read '..change.path..': '..tostring(exerr) end
        local inspected,why=Wav.inspect(change.path)
        if not inspected then return nil,why end
        local success,err=patch_entry(entry,info,change.changes,inspected.bytes)
        if not success then return nil,err end
        processed[norm(entry.path)]=true
        updated=updated+1
      end
    end
    for path in pairs(group.paths) do
      if not processed[path] then return nil,'WAV saved, but no FILE record was found in JKK DB: '..path end
    end
    local lines={}
    for _,record in ipairs(parsed.ordered) do
      if record.lines then for _,line in ipairs(record.lines) do lines[#lines+1]=line end
      elseif record.path_line then lines[#lines+1]=record.path_line
      elseif record.line then lines[#lines+1]=record.line end
    end
    local ok,err=Editor.write(database_path,table.concat(lines,'\r\n')..'\r\n')
    if not ok then return nil,'WAV saved but JKK DB update failed: '..tostring(err) end
  end
  return updated
end
return M
