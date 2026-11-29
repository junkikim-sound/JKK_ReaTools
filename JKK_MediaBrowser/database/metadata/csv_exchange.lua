-- @noindex
-- Fixed, versioned CSV contract for high-volume WAV metadata editing.
local Wav=require('database.metadata.wav_writer')
local M={}
local keys={
 'Metadata:Title','Metadata:Artist','Metadata:Album','Metadata:Track','Metadata:Date','Metadata:Genre','Metadata:Comment','Metadata:Description',
 'ASWG:category','ASWG:catId','ASWG:library','ASWG:musicPublisher','ASWG:notes','ASWG:songTitle','ASWG:subCategory',
 'BWF:Description','BWF:Originator','BWF:OriginatorReference','BWF:TimeReference',
 'ID3:APIC','ID3:APIC_TYPE','ID3:COMM','ID3:TCON','ID3:TCOP','ID3:TIT1','ID3:TIT2','ID3:TIT3','ID3:TOAL','ID3:TORY',
 'ID3:TOWN','ID3:TPE1','ID3:TPE2','ID3:TPUB','ID3:TRCK','ID3:TYER',
 'INFO:IARL','INFO:IART','INFO:ICMT','INFO:ICOP','INFO:ICRD','INFO:IGNR','INFO:INAM','INFO:IPRD','INFO:ISFT',
 'IXML:BEXT:BWF_DESCRIPTION','IXML:BEXT:BWF_ORIGINATOR','IXML:BEXT:BWF_ORIGINATOR_REFERENCE',
 'IXML:BEXT:BWF_TIME_REFERENCE_HIGH','IXML:BEXT:BWF_TIME_REFERENCE_LOW','IXML:IXML_VERSION',
 'IXML:STEINBERG:ATTR_LIST:ATTR:NAME','IXML:STEINBERG:ATTR_LIST:ATTR:TYPE','IXML:STEINBERG:ATTR_LIST:ATTR:VALUE',
 'IXML:USER:ARTIST','IXML:USER:CATEGORY','IXML:USER:CATEGORYFULL','IXML:USER:CATID',
 'IXML:USER:DESCRIPTION','IXML:USER:EMBEDDER','IXML:USER:FXNAME','IXML:USER:KEYWORDS',
 'IXML:USER:LIBRARY','IXML:USER:MANUFACTURER','IXML:USER:NOTES','IXML:USER:PUBLISHER',
 'IXML:USER:RATING','IXML:USER:RELEASEDATE','IXML:USER:SOURCE','IXML:USER:SUBCATEGORY',
 'IXML:USER:TRACK','IXML:USER:TRACKTITLE','IXML:USER:TRACKYEAR','IXML:USER:URL',
 'IXML:USER:VENDORCATEGORY','IXML:USER:VOLUME',
 'XMP:dc/description','XMP:dc/description:2','XMP:dc/publisher','XMP:dc/title','XMP:dc/title:2',
 'XMP:dm/album','XMP:dm/artist','XMP:dm/comment','XMP:dm/genre','XMP:dm/logComment',
}
for i=2,10 do
  for _,name in ipairs({'NAME','TYPE','VALUE'}) do
    keys[#keys+1]='IXML:STEINBERG:ATTR_LIST:ATTR:'..name..':'..i
  end
end
M.keys=keys
M.version='JKK_WAV_METADATA_V1'
local function escape(value)
  value=tostring(value or '')
  return '"'..value:gsub('"','""')..'"'
end
local function parse_csv(text)
  if text:sub(1,3)=='\239\187\191' then text=text:sub(4) end
  local rows,row,field={}, {}, {}
  local quoted=false;local i=1
  while i<=#text do
    local c=text:sub(i,i)
    if quoted then
      if c=='"' then
        if text:sub(i+1,i+1)=='"' then field[#field+1]='"';i=i+1
        else quoted=false end
      else field[#field+1]=c end
    elseif c=='"' then
      if #field>0 then return nil,'Unexpected quote at byte '..i end
      quoted=true
    elseif c==',' then row[#row+1]=table.concat(field);field={}
    elseif c=='\n' or c=='\r' then
      if c=='\r' and text:sub(i+1,i+1)=='\n' then i=i+1 end
      row[#row+1]=table.concat(field);field={}
      if #row>1 or row[1]~='' then rows[#rows+1]=row end
      row={}
    else field[#field+1]=c end
    i=i+1
  end
  if quoted then return nil,'Unterminated CSV quoted field' end
  if #field>0 or #row>0 then row[#row+1]=table.concat(field);rows[#rows+1]=row end
  return rows
end
local function header()
  local values={'JKK_SCHEMA','FILE_PATH'}
  for _,key in ipairs(keys) do values[#values+1]=key end
  return values
end
M.header=header
function M.export(path,items)
  local f,err=io.open(path,'wb');if not f then return nil,err end
  local function put(parts)
    for i,v in ipairs(parts) do parts[i]=escape(v) end
    return f:write(table.concat(parts,',')..'\r\n')
  end
  f:write('\239\187\191') -- Excel-friendly UTF-8 BOM
  local ok,why=put(header());if not ok then f:close();return nil,why end
  local written=0
  for _,item in ipairs(items or {}) do
    if tostring(item.path or ''):lower():match('%.wav$') then
      local values,e=Wav.read(item.path,keys)
      if not values then f:close();return nil,'Cannot read '..item.path..': '..tostring(e) end
      local row={M.version,item.path}
      for _,k in ipairs(keys) do row[#row+1]=values[k] or '' end
      ok,why=put(row)
      if not ok then f:close();return nil,'CSV write failed: '..tostring(why) end
      written=written+1
    end
  end
  f:close()
  return written
end
function M.import(path,allowed_paths,blank_policy)
  local f,err=io.open(path,'rb');if not f then return nil,err end
  local data=f:read('*a');f:close()
  if #data>50*1024*1024 then return nil,'CSV larger than 50 MiB: split the batch' end
  local rows,why=parse_csv(data);if not rows then return nil,why end
  local columns=rows[1]
  if not columns then return nil,'CSV header is missing' end
  local allowed,positions,metadata_keys={}, {}, {}
  for _,key in ipairs(header()) do allowed[key]=true end
  for i,key in ipairs(columns) do
    if not allowed[key] then return nil,('CSV column %d: unknown header %q'):format(i,key) end
    if positions[key] then return nil,('CSV column %d: duplicate header %q'):format(i,key) end
    positions[key]=i
  end
  for _,key in ipairs({'JKK_SCHEMA','FILE_PATH'}) do
    if not positions[key] then return nil,'CSV header is missing required column: '..key end
  end
  for _,key in ipairs(keys) do
    if positions[key] then metadata_keys[#metadata_keys+1]=key end
  end
  local casefold=package.config:sub(1,1)=='\\'
  local function norm(path)
    local text=tostring(path or ''):gsub('\\','/')
    return casefold and text:lower() or text
  end
  local by_path,changes,seen={}, {}, {}
  local nchange,nclear=0,0
  -- Preview rows are collected during the normal validation pass; the dialog
  -- never needs to reopen every WAV just to show the pending changes.
  local preview,preview_limit={},150
  for i=2,#rows do
    local row=rows[i]
    if #row~=#columns then return nil,'CSV row '..i..': expected '..#columns..' columns, got '..#row end
    if row[positions.JKK_SCHEMA]~=M.version then return nil,'CSV row '..i..' uses a different schema version' end
    local filepath=row[positions.FILE_PATH]
    local normalized=norm(filepath)
    if seen[normalized] then return nil,'CSV contains duplicate file path at row '..i end
    seen[normalized]=true
    local item=allowed_paths[normalized]
    if not item then return nil,'CSV row '..i..': WAV is not in currently loaded JKK database: '..filepath end
    if not tostring(filepath):lower():match('%.wav$') then return nil,'CSV row '..i..': only WAV files are writable' end
    -- Compare against the CURRENT WAV (not a stale exported CSV).
    local current,why=Wav.read(filepath,metadata_keys)
    if not current then return nil,'CSV row '..i..': '..tostring(why) end
    local edits={}
    for _,key in ipairs(metadata_keys) do
      local value=row[positions[key]]
      if key~='ID3:APIC' and key~='ID3:APIC_TYPE' then
        if value~='' then
          if value~=(current[key] or '') then
            edits[key]=value;nchange=nchange+1
            if #preview<preview_limit then
              preview[#preview+1]={path=filepath,field=key,old=current[key] or '',new=value}
            end
          end
        elseif blank_policy=='clear' and current[key]~=nil and current[key]~='' then
          edits[key]=false;nchange=nchange+1;nclear=nclear+1
          if #preview<preview_limit then
            preview[#preview+1]={path=filepath,field=key,old=current[key] or '',new='',cleared=true}
          end
        end
      elseif value~='' and value~=(current[key] or '') then
        return nil,'CSV row '..i..': APIC artwork fields are read-only and must not be edited'
      end
    end
    if next(edits) then changes[filepath]={item=item,changes=edits} end
    by_path[#by_path+1]=filepath
  end
  return {files=#by_path,changed_files=(function()local n=0;for _ in pairs(changes) do n=n+1 end;return n end)(),
    fields=nchange,cleared=nclear,entries=changes,policy=blank_policy,preview=preview}
end
return M
