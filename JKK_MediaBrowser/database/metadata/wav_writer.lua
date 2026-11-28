-- @noindex
-- JKK WAV-only metadata editor. No native media database or third-party executables.
-- The writer never decodes audio: untouched RIFF chunks are copied byte for byte.
-- For the first release only standard 32-bit RIFF/WAVE is writable; fail closed
-- on unsupported containers or malformed targeted metadata.
local M={}
M.ARTWORK_KEY='__JKK_ARTWORK_APIC' -- internal binary-only writer key, never CSV-exposed
local MAX_ARTWORK=12*1024*1024
local MAX_CHUNK=16*1024*1024 -- metadata chunks only; audio is streamed
local COPY=1024*1024
local function uint(n) return string.pack('<I4',n) end
local function chunk(id,payload)
  assert(#id==4 and #payload<0x100000000)
  return id..uint(#payload)..payload..(#payload%2==1 and '\0' or '')
end
local function trimnul(s) return tostring(s or ''):gsub('%z.*$','') end
local function fail(s) return nil,s end
local function exists(p) local f=io.open(p,'rb');if f then f:close();return true end end
local function read_chunk(f,c)
  if c.size>MAX_CHUNK then return fail('Metadata chunk too large for safe editing: '..c.id) end
  local ok=f:seek('set',c.at)
  local data=ok and f:read(c.size)
  if not data or #data~=c.size then return fail('Truncated chunk '..c.id) end
  return data
end
local function inspect_internal(path,allow_temp)
  if type(path)~='string' or not (path:lower():match('%.wav$') or (allow_temp and path:lower():match('%.wav%.jkk_metadata%.tmp$'))) then return fail('Only .wav files can be edited') end
  local f,err=io.open(path,'rb');if not f then return fail('Cannot open WAV: '..tostring(err)) end
  local total=f:seek('end') or 0
  f:seek('set',0)
  local header=f:read(12)
  if not header or #header~=12 then f:close();return fail('Truncated WAV header') end
  if header:sub(1,4)=='RF64' or header:sub(1,4)=='BW64' then f:close();return fail('RF64/BW64 files are not supported by this writer yet') end
  if header:sub(1,4)~='RIFF' or header:sub(9,12)~='WAVE' then f:close();return fail('Not a standard little-endian RIFF/WAVE file') end
  local size=string.unpack('<I4',header,5)
  if size+8~=total then f:close();return fail('RIFF size differs from actual file size (or extra trailing data)') end
  local result={path=path,bytes=total,chunks={},by_id={},info_chunks={},raw_header=header}
  local pos,hasfmt,hasdata=12,false,false
  while pos<total do
    if pos+8>total then f:close();return fail('Truncated RIFF chunk header at byte '..pos) end
    f:seek('set',pos)
    local h=f:read(8)
    local length=string.unpack('<I4',h,5)
    local after=pos+8+length+(length%2)
    if after>total then f:close();return fail('Invalid RIFF chunk size at byte '..pos) end
    local c={id=h:sub(1,4),offset=pos,at=pos+8,size=length,after=after}
    result.chunks[#result.chunks+1]=c
    if c.id=='fmt ' then hasfmt=true elseif c.id=='data' then hasdata=true end
    if c.id=='LIST' then
      if length<4 then f:close();return fail('Malformed LIST chunk') end
      f:seek('set',c.at)
      local kind=f:read(4)
      if kind=='INFO' then c.target='INFO';result.info_chunks[#result.info_chunks+1]=c end
    elseif c.id=='bext' or c.id=='iXML' or c.id=='_PMX' or c.id=='id3 ' or c.id=='ID3 ' then
      c.target=(c.id=='ID3 ' or c.id=='id3 ') and 'ID3' or c.id
    end
    if c.target then
      if result.by_id[c.target] then f:close();return fail('Duplicate '..c.target..' metadata chunks; manual cleanup required') end
      result.by_id[c.target]=c
    end
    pos=after
  end
  f:close()
  if not hasfmt or not hasdata then return fail('WAV has no fmt or data chunk') end
  return result
end
function M.inspect(path) return inspect_internal(path,false) end
local function xml_escape(s)
  return tostring(s):gsub('&','&amp;'):gsub('<','&lt;'):gsub('>','&gt;'):gsub('"','&quot;'):gsub("'",'&apos;')
end
local function xml_unescape(s)
  return tostring(s or ''):gsub('&#x(%x+);',function(n)local v=tonumber(n,16);return v and utf8.char(v) or '' end)
    :gsub('&#(%d+);',function(n)local v=tonumber(n);return v and utf8.char(v) or '' end)
    :gsub('&lt;','<'):gsub('&gt;','>'):gsub('&quot;','"'):gsub('&apos;',"'"):gsub('&amp;','&')
end
-- Non-destructive XML span parser. Untouched vendor nodes, attributes, order and
-- formatting remain byte-identical. Reject non-element markup we cannot patch.
local function parse_xml(s)
  local root={name='#doc',kids={}}
  local stack={root};local p=1
  while true do
    local a=s:find('<',p,true)
    if not a then break end
    if s:sub(a,a+3)=='<!--' then
      local b=s:find('-->',a+4,true);if not b then return fail('Unterminated XML comment') end;p=b+3
    elseif s:sub(a,a+8)=='<![CDATA[' then
      local b=s:find(']]>',a+9,true);if not b then return fail('Unterminated XML CDATA') end;p=b+3
    elseif s:sub(a,a+1)=='<?' then
      local b=s:find('?>',a+2,true);if not b then return fail('Unterminated XML PI') end;p=b+2
    elseif s:sub(a,a+1)=='<!' then return fail('Unsupported XML declaration/DOCTYPE')
    else
      local b=s:find('>',a+1,true);if not b then return fail('Unterminated XML element') end
      local head=s:sub(a+1,b-1)
      local ending=head:sub(1,1)=='/'
      local selfclose=head:match('/%s*$')~=nil
      local name=head:match('^/?%s*([%w_:%-%.]+)')
      if not name then return fail('Invalid XML element') end
      if ending then
        local active=stack[#stack]
        if #stack==1 or active.name~=name then return fail('Unbalanced XML: '..name) end
        active.close=a;active.after=b;stack[#stack]=nil
      else
        local parent=stack[#stack]
        local node={name=name,kids={},start=a,open_end=b,close=selfclose and a or nil,after=selfclose and b or nil,selfclose=selfclose}
        parent.kids[#parent.kids+1]=node
        if not selfclose then stack[#stack+1]=node end
      end
      p=b+1
    end
  end
  if #stack~=1 or #root.kids~=1 then return fail('XML must contain one complete root element') end
  return root.kids[1]
end
local function child(parent,name,index)
  local n=0
  for _,c in ipairs(parent.kids or {}) do
    if c.name==name then n=n+1;if n==(index or 1) then return c end end
  end
end
local function xml_path_for(key)
  if key=='IXML:IXML_VERSION' then return {'IXML_VERSION'} end
  if key:sub(1,5)=='ASWG:' then return {'ASWG',key:sub(6)} end
  if key:sub(1,5)=='IXML:' then
    local bits={}
    for part in key:sub(6):gmatch('[^:]+') do bits[#bits+1]=part end
    if #bits>0 then return bits end
  end
  return nil
end
local function xml_get(s,path)
  if not s then return nil end
  local root=parse_xml(s);if not root then return nil end
  local node=root
  for _,part in ipairs(path) do
    local name,index=part:match('^(.-)%[(%d+)%]$')
    node=child(node,name or part,tonumber(index))
    if not node then return nil end
  end
  if #node.kids>0 or node.selfclose then return nil end
  return xml_unescape(s:sub(node.open_end+1,node.close-1))
end
local function xml_set(s,path,value,root_name)
  if not s or s=='' then s='<?xml version="1.0" encoding="UTF-8"?>\n<'..root_name..'></'..root_name..'>' end
  for _=1,#path+1 do
    local root,err=parse_xml(s);if not root then return fail(err) end
    if root.name~=root_name then return fail('Unexpected XML root '..root.name..'; expected '..root_name) end
    local node=root;local missing=nil;local target=nil
    for i,part in ipairs(path) do
      local name,index=part:match('^(.-)%[(%d+)%]$');name=name or part
      local at=tonumber(index) or 1
      local found=child(node,name,at)
      if not found then missing={parent=node,name=name,index=at,i=i};break end
      node=found
      if i==#path then target=found end
    end
    if not missing then
      if #target.kids>0 then return fail('XML field contains nested elements; refusing to overwrite '..table.concat(path,'/')) end
      if target.selfclose then
        local rep=value==nil and '' or '<'..target.name..'>'..xml_escape(value)..'</'..target.name..'>'
        return s:sub(1,target.start-1)..rep..s:sub(target.after+1)
      end
      local old=s:sub(target.open_end+1,target.close-1)
      if old:find('<',1,true) then return fail('XML field contains CDATA or unsupported markup') end
      if value==nil then return s:sub(1,target.start-1)..s:sub(target.after+1) end
      return s:sub(1,target.open_end)..xml_escape(value)..s:sub(target.close)
    end
    if value==nil then return s end
    local m=missing
    if m.parent.selfclose then return fail('Cannot extend self-closing XML container') end
    local count=0
    for _,k in ipairs(m.parent.kids) do if k.name==m.name then count=count+1 end end
    if m.index>count+1 then return fail('XML repeated element index has a gap: '..m.name) end
    local txt=string.format('<%s></%s>',m.name,m.name)
    s=s:sub(1,m.parent.close-1)..txt..s:sub(m.parent.close)
  end
  return fail('XML edit nesting limit exceeded')
end
local function ix_path(key)
  local path=xml_path_for(key)
  if not path then return nil end
  if path[1]=='STEINBERG' and #path>=5 and path[2]=='ATTR_LIST' and path[3]=='ATTR' then
    local index=tonumber(path[5])
    if index then path[3]='ATTR['..index..']';table.remove(path,5) end
  end
  return path
end
local function bext_get(s,key)
  if not s or #s<346 then return nil end
  local where={Description={1,256},Originator={257,32},OriginatorReference={289,32}}
  local info=where[key]
  if info then return trimnul(s:sub(info[1],info[1]+info[2]-1)) end
  if key=='TimeReference' then
    local lo,hi=string.unpack('<I4I4',s,339)
    return tostring((hi<<32)|lo)
  end
end
local function bext_set(s,key,value)
  s=s or string.rep('\0',602)
  if #s<346 then return fail('Invalid BWF bext chunk (shorter than 346 bytes)') end
  local where={Description={1,256},Originator={257,32},OriginatorReference={289,32}}
  local info=where[key]
  if info then
    if value and #value>=info[2] then return fail('BWF '..key..' exceeds '..(info[2]-1)..' UTF-8 bytes') end
    local data=(value or '')..string.rep('\0',info[2]-#(value or ''))
    return s:sub(1,info[1]-1)..data..s:sub(info[1]+info[2])
  end
  if key=='TimeReference' then
    local v=tonumber(value or '0')
    if not v or v<0 or v%1~=0 or v>9007199254740991 then return fail('BWF TimeReference requires integer from 0 to 2^53-1') end
    return s:sub(1,338)..string.pack('<I4I4',v & 0xffffffff,math.floor(v/4294967296))..s:sub(347)
  end
  return fail('Unsupported BWF field: '..key)
end
local function parse_info(s)
  if s:sub(1,4)~='INFO' then return fail('Invalid LIST/INFO data') end
  local out={}
  local at=5
  while at<=#s do
    if at+7>#s then return fail('Corrupt INFO subchunk header') end
    local id=s:sub(at,at+3);local n=string.unpack('<I4',s,at+4)
    local finish=at+8+n+(n%2)
    if finish-1>#s then return fail('Corrupt INFO subchunk length') end
    out[#out+1]={id=id,value=s:sub(at+8,at+7+n),raw=s:sub(at,finish-1)}
    at=finish
  end
  return out
end
local function info_get(s,key)
  if not s then return nil end
  local entries=parse_info(s);if not entries then return nil end
  for _,e in ipairs(entries) do if e.id==key then return trimnul(e.value) end end
end
local function info_set(s,key,value)
  if not key:match('^[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]$') then return fail('Invalid INFO FOURCC: '..key) end
  local entries,err=parse_info(s or 'INFO');if not entries then return fail(err) end
  local out={'INFO'};local replaced=false
  for _,e in ipairs(entries) do
    if e.id==key then
      if not replaced and value~=nil then out[#out+1]=chunk(key,value..'\0') end
      replaced=true
    else out[#out+1]=e.raw end
  end
  if not replaced and value~=nil then out[#out+1]=chunk(key,value..'\0') end
  return table.concat(out)
end
-- ID3v2.3/v2.4: preserve all unedited frames, including APIC binary artwork.
local function syn(n)
  return string.char((n>>21)&127,(n>>14)&127,(n>>7)&127,n&127)
end
local function unsyn(s)
  local n=0
  for i=1,4 do local b=s:byte(i);if not b or b>=128 then return nil end;n=(n<<7)|b end
  return n
end
local function id3_parse(s)
  if not s then return {version=3,frames={}} end
  if #s<10 or s:sub(1,3)~='ID3' then return fail('Invalid embedded ID3 header') end
  local version,flags=s:byte(4),s:byte(6)
  if version~=3 and version~=4 then return fail('Only ID3v2.3 and v2.4 writable') end
  if flags~=0 then return fail('ID3 uses unsynchronisation, footer or extended header; editing not supported') end
  local size=unsyn(s:sub(7,10))
  if not size or size+10>#s then return fail('Corrupt ID3 size') end
  local frames={};local p=11
  while p+9<=size+10 do
    local id=s:sub(p,p+3)
    if id=='\0\0\0\0' then break end
    if not id:match('^[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]$') then return fail('Invalid ID3 frame identifier') end
    local len=(version==4) and unsyn(s:sub(p+4,p+7)) or string.unpack('>I4',s,p+4)
    if not len or len>size+11-p-10 then return fail('Invalid ID3 frame size') end
    local flags2=s:sub(p+8,p+9)
    if flags2~='\0\0' then return fail('ID3 frame compression/encryption/group flags unsupported') end
    frames[#frames+1]={id=id,data=s:sub(p+10,p+9+len),raw=s:sub(p,p+9+len),data_at=p+10}
    p=p+10+len
  end
  return {version=version,frames=frames}
end
local function utf16le_encode(s)
  local bytes={'\255\254'}
  local valid=pcall(function()
    for _,u in utf8.codes(s) do
      if u<=0xffff then bytes[#bytes+1]=string.pack('<I2',u)
      else
        u=u-0x10000
        bytes[#bytes+1]=string.pack('<I2I2',0xd800+(u>>10),0xdc00+(u&1023))
      end
    end
  end)
  return valid and table.concat(bytes) or nil
end
-- Replace all APIC frames with one ID3 front-cover picture, preserving
-- every other frame byte-for-byte. This binary operation is NOT a CSV field.
local function valid_artwork(image)
  if type(image)~='table' or type(image.bytes)~='string' then
    return fail('Artwork requires a JPEG/PNG image')
  end
  local bytes,mime=image.bytes,image.mime
  if #bytes<8 or #bytes>MAX_ARTWORK then
    return fail('Artwork must be 8 bytes to 12 MiB')
  end
  if mime=='image/jpeg' and bytes:sub(1,3)=='\255\216\255' and bytes:sub(-2)=='\255\217' then return true end
  if mime=='image/png' and bytes:sub(1,8)=='\137PNG\r\n\26\n' and bytes:sub(13,16)=='IHDR' and bytes:sub(-8,-5)=='IEND' then return true end
  return fail('Artwork data does not match the chosen JPEG/PNG format')
end
M.validate_artwork=valid_artwork
local function id3_replace_artwork(payload,image)
  local ok,why=valid_artwork(image);if not ok then return nil,why end
  local tag,err=id3_parse(payload);if not tag then return fail(err) end
  local frames={}
  for _,frame in ipairs(tag.frames) do
    if frame.id~='APIC' then frames[#frames+1]=frame.raw end
  end
  -- Encoding 0, MIME, cover type 3, empty description, binary image bytes.
  local data='\0'..image.mime..'\0\3\0'..image.bytes
  local size=tag.version==4 and syn(#data) or string.pack('>I4',#data)
  frames[#frames+1]='APIC'..size..'\0\0'..data
  local content=table.concat(frames)
  if #content>0x0fffffff then return fail('ID3 artwork exceeds tag limit') end
  return 'ID3'..string.char(tag.version,0,0)..syn(#content)..content
end
-- Return embedded JPEG/PNG bytes from the ID3 APIC frame without needing
-- a REAPER PCM source or relying on outdated DATA:j offsets.
function M.read_artwork(path)
  local doc,err=M.inspect(path);if not doc then return nil,nil,err end
  local c=doc.by_id.ID3
  if not c then return nil end
  local f=io.open(path,'rb');if not f then return nil,nil,'Cannot read WAV' end
  local payload,why=read_chunk(f,c);f:close()
  if not payload then return nil,nil,why end
  local tag,tagerr=id3_parse(payload);if not tag then return nil,nil,tagerr end
  for _,frame in ipairs(tag.frames) do
    if frame.id=='APIC' then
      local d=frame.data
      local enc=d:byte(1)
      if enc==0 or enc==3 then
        local mime_end=d:find('\0',2,true)
        if mime_end then
          local mime=d:sub(2,mime_end-1)
          local desc_end=d:find('\0',mime_end+2,true)
          if desc_end then
            local image={mime=mime,bytes=d:sub(desc_end+1)}
            if valid_artwork(image) then
              return image.bytes,image.mime,c.at+(frame.data_at-1)+desc_end,#image.bytes
            end
          end
        end
      end
    end
  end
  return nil
end
local function id3_encode(value,version)
  local ascii=value:match('^[\1-\127]*$')~=nil
  if version==4 then return '\3'..value end
  if ascii then return '\0'..value end
  local converted=utf16le_encode(value)
  return converted and '\1'..converted or nil
end
local function id3_set(s,key,value)
  local tag,err=id3_parse(s);if not tag then return fail(err) end
  if key=='APIC' or key=='APIC_TYPE' then return fail('ID3 artwork is preserved but not editable in CSV') end
  if not key:match('^[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]$') then return fail('Invalid ID3 frame ID') end
  if key:sub(1,1)~='T' and key~='COMM' then return fail('Only ID3 text frames and COMM are editable: '..key) end
  local out={};local modified=false
  for _,frame in ipairs(tag.frames) do
    if frame.id==key then
      if not modified and value~=nil then
        local data=id3_encode(value,tag.version)
        if not data then return fail('Invalid UTF-8 for ID3 field') end
        if key=='COMM' then
          local enc=data:sub(1,1)
          local description=(data:byte(1)==1) and ('\255\254\0\0') or '\0'
          data=enc..'eng'..description..data:sub(2)
        end
        local sz=tag.version==4 and syn(#data) or string.pack('>I4',#data)
        out[#out+1]=key..sz..'\0\0'..data
      end
      modified=true
    else out[#out+1]=frame.raw end
  end
  if not modified and value~=nil then
    local data=id3_encode(value,tag.version)
    if not data then return fail('Invalid UTF-8 for ID3 field') end
    if key=='COMM' then
      local enc=data:sub(1,1)
      local description=(data:byte(1)==1) and ('\255\254\0\0') or '\0'
      data=enc..'eng'..description..data:sub(2)
    end
    local sz=tag.version==4 and syn(#data) or string.pack('>I4',#data)
    out[#out+1]=key..sz..'\0\0'..data
  end
  local content=table.concat(out)
  if #content>0x0fffffff then return fail('ID3 content exceeds supported limit') end
  return 'ID3'..string.char(tag.version,0,0)..syn(#content)..content
end
local function utf16_decode(data)
  if #data<2 then return '' end
  local bom=data:sub(1,2)
  local little=bom=='\255\254'
  local big=bom=='\254\255'
  if not little and not big then return nil end
  local chars={}
  local i=3
  while i+1<=#data do
    local u=string.unpack(little and '<I2' or '>I2',data,i)
    i=i+2
    if u==0 then break end
    if u>=0xd800 and u<=0xdbff then
      if i+1>#data then return nil end
      local lo=string.unpack(little and '<I2' or '>I2',data,i)
      if lo<0xdc00 or lo>0xdfff then return nil end
      u=0x10000+(u-0xd800)*1024+(lo-0xdc00)
      i=i+2
    end
    local valid,c=pcall(utf8.char,u)
    if not valid then return nil end
    chars[#chars+1]=c
  end
  return table.concat(chars)
end
local function id3_get(s,key)
  local tag=id3_parse(s);if not tag then return nil end
  for _,frame in ipairs(tag.frames) do
    if frame.id==key or (key=='APIC_TYPE' and frame.id=='APIC') then
      if key=='APIC' or key=='APIC_TYPE' then
        local at=frame.data:find('\0',2,true)
        if key=='APIC_TYPE' then
          return at and tostring(frame.data:byte(at+1) or '') or nil
        end
        return at and ('mime:'..frame.data:sub(2,at-1)..' length:'..#frame.data..' [read-only]') or '[Binary image preserved]'
      end
      if key:sub(1,1)=='T' or key=='COMM' then
        local data=frame.data
        local enc=data:byte(1)
        if enc==0 or enc==3 then
          if key=='COMM' then
            local after=data:find('\0',5,true)
            if not after then return nil end
            data=data:sub(after+1)
          else data=data:sub(2) end
          return trimnul(data)
        elseif enc==1 or enc==2 then
          if key=='COMM' then
            -- Skip the three-byte language and the NUL-terminated UTF-16
            -- description, respecting two-byte code-unit boundaries.
            data=data:sub(5)
            local start=(data:sub(1,2)=='\255\254' or data:sub(1,2)=='\254\255') and 3 or 1
            local terminator
            for i=start,#data-1,2 do
              if data:sub(i,i+1)=='\0\0' then terminator=i;break end
            end
            if not terminator then return nil end
            data=data:sub(terminator+2)
          else data=data:sub(2) end
          return utf16_decode(data)
        end
      end
    end
  end
end
local XMP_PREFIX={dc='http://purl.org/dc/elements/1.1/',dm='http://ns.adobe.com/xmp/1.0/DynamicMedia/'}
local function xmp_path(key)
  local prefix,name,idx=key:match('^XMP:([^/]+)/([^:]+):?(%d*)$')
  if not XMP_PREFIX[prefix] or not name:match('^[%a][%w]*$') then return nil end
  return prefix,name,tonumber(idx)
end
local function xmp_find(s,prefix,name,index)
  if not s then return nil end
  local root=parse_xml(s);if not root then return nil end
  local rdf=root.name=='rdf:RDF' and root or child(root,'rdf:RDF')
  if not rdf then return nil end
  local desc=child(rdf,'rdf:Description')
  if not desc then return nil end
  local tag=(prefix=='dm' and 'xmpDM:' or 'dc:')..name
  local node=child(desc,tag)
  if not node then return nil end
  if #node.kids>0 then
    local container=child(node,'rdf:Alt') or child(node,'rdf:Seq') or child(node,'rdf:Bag')
    if not container then return nil end
    return child(container,'rdf:li',index or 1)
  end
  return node
end
local function xmp_get(s,key)
  local prefix,name,index=xmp_path(key);if not prefix then return nil end
  local node=xmp_find(s,prefix,name,index)
  if node and not node.selfclose and #node.kids==0 then
    local v=s:sub(node.open_end+1,node.close-1)
    if not v:find('<',1,true) then return xml_unescape(v) end
  end
end
local function xmp_set(s,key,value)
  local prefix,name,index=xmp_path(key)
  if not prefix then return fail('Unsupported XMP field: '..key) end
  if not s then
    s='<?xpacket begin=""?>\n<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:dc="'..XMP_PREFIX.dc..'" xmlns:xmpDM="'..XMP_PREFIX.dm..'"></rdf:Description></rdf:RDF>'
  end
  local root,err=parse_xml(s)
  if not root then return fail(err) end
  local rdf=root.name=='rdf:RDF' and root or child(root,'rdf:RDF')
  if not rdf then return fail('XMP has no rdf:RDF container') end
  local desc=child(rdf,'rdf:Description')
  if not desc then return fail('XMP has no rdf:Description container') end
  local node=xmp_find(s,prefix,name,index)
  if node then
    if #node.kids>0 or node.selfclose then return fail('Unsupported complex XMP value') end
    local old=s:sub(node.open_end+1,node.close-1)
    if old:find('<',1,true) then return fail('XMP value has nested markup') end
    if value==nil then return s:sub(1,node.start-1)..s:sub(node.after+1) end
    return s:sub(1,node.open_end)..xml_escape(value)..s:sub(node.close)
  end
  if value==nil then return s end
  if desc.selfclose then return fail('Self-closing XMP Description unsupported') end
  local tag=(prefix=='dm' and 'xmpDM:' or 'dc:')..name
  local snippet= '<'..tag..'>'..xml_escape(value)..'</'..tag..'>'
  if index and index>1 then return fail('Cannot create indexed XMP value without existing array') end
  return s:sub(1,desc.close-1)..snippet..s:sub(desc.close)
end
local aliases={
  ['Metadata:Title']='INFO:INAM',['Metadata:Artist']='INFO:IART',
  ['Metadata:Album']='INFO:IPRD',['Metadata:Track']='ID3:TRCK',
  ['Metadata:Date']='INFO:ICRD',['Metadata:Genre']='INFO:IGNR',
  ['Metadata:Comment']='INFO:ICMT',['Metadata:Description']='BWF:Description',
}
M.aliases=aliases
local function canonical(key) return aliases[key] or key end
function M.read(path,keys,allow_temp)
  local doc,err=inspect_internal(path,allow_temp);if not doc then return nil,err end
  local f=io.open(path,'rb');if not f then return fail('Cannot reopen WAV') end
  local chunks={}
  local values={}
  for _,key in ipairs(keys or {}) do
    local target=canonical(key)
    local group,field=target:match('^([^:]+):(.+)$')
    local map=({BWF='bext',INFO='INFO',IXML='iXML',ASWG='iXML',ID3='ID3',XMP='_PMX'})
    local kind=map[group]
    if not kind then f:close();return fail('Unsupported tag '..tostring(target)) end
    if chunks[kind]==nil then
      local c=doc.by_id[kind]
      local payload=nil
      if c then
        payload,err=read_chunk(f,c)
        if not payload then f:close();return nil,err end
      end
      chunks[kind]=payload or false
    end
    local payload=chunks[kind] or nil
    local value
    if group=='INFO' then value=info_get(payload,field)
    elseif group=='BWF' then value=bext_get(payload,field)
    elseif group=='IXML' or group=='ASWG' then value=xml_get(payload,ix_path(target) or {})
    elseif group=='ID3' then value=id3_get(payload,field)
    elseif group=='XMP' then value=xmp_get(payload,target) end
    if value~=nil then values[key]=value end
  end
  f:close()
  return values
end
function M.get(path,key)
  local values,err=M.read(path,{key})
  return values and values[key] or nil,err
end
local function map_payload(target,payload,key,value)
  local group,field=key:match('^([^:]+):(.+)$')
  if group=='INFO' then return info_set(payload,field,value) end
  if group=='BWF' then return bext_set(payload,field,value) end
  if group=='IXML' or group=='ASWG' then
    local path=ix_path(key);if not path then return fail('Unsupported iXML field '..key) end
    return xml_set(payload,path,value,'BWFXML')
  end
  if group=='ID3' then return id3_set(payload,field,value) end
  if group=='XMP' then return xmp_set(payload,key,value) end
  return fail('Unsupported metadata tag: '..key)
end
local function target_group(key)
  local group=key:match('^([^:]+):')
  return ({INFO='INFO',BWF='bext',IXML='iXML',ASWG='iXML',ID3='ID3',XMP='_PMX'})[group]
end
function M.prepare(path,changes)
  if type(changes)~='table' or next(changes)==nil then return fail('No metadata changes') end
  local doc,err=M.inspect(path);if not doc then return nil,err end
  local f=io.open(path,'rb');if not f then return fail('Could not reopen WAV') end
  local payloads,changed_keys={},{}
  local canonical_values={}
  local keys={}
  for k in pairs(changes) do keys[#keys+1]=k end
  table.sort(keys)
  for _,original in ipairs(keys) do
    local value=changes[original]
    if original==M.ARTWORK_KEY then
      local prev=payloads.ID3
      if prev==nil then
        local c=doc.by_id.ID3
        if c then prev,err=read_chunk(f,c);if not prev then f:close();return nil,err end end
      end
      local result,why=id3_replace_artwork(prev,value)
      if not result then f:close();return fail('Cannot replace artwork: '..tostring(why)) end
      payloads.ID3=result
      changed_keys[#changed_keys+1]=original
    else
    if value==false then value=nil end -- explicit clear sentinel
    if value~=nil and type(value)~='string' then f:close();return fail('Expected text for '..original) end
    local key=canonical(original)
    local comparable=value==nil and false or value
    local duplicate=canonical_values[key]
    if duplicate~=nil and duplicate~=comparable then
      f:close();return fail('Conflicting values for '..key..' from multiple CSV columns')
    end
    canonical_values[key]=value==nil and false or value
    local group=target_group(key)
    if not group then f:close();return fail('Unsupported key: '..key) end
    if (group=='ID3' and (key=='ID3:APIC' or key=='ID3:APIC_TYPE')) then f:close();return fail('ID3 APIC artwork is read-only and preserved') end
    local old=payloads[group]
    if old==nil then
      local c=doc.by_id[group]
      if c then old,err=read_chunk(f,c);if not old then f:close();return nil,err end
      elseif group=='INFO' then old='INFO'
      elseif group=='bext' then old=string.rep('\0',602)
      elseif group=='iXML' or group=='ID3' or group=='_PMX' then old=false end
    end
    local result,why=map_payload(group,old or nil,key,value)
    if not result then f:close();return nil,'Cannot write '..original..': '..tostring(why) end
    payloads[group]=result
    changed_keys[#changed_keys+1]=original
    end -- normal text metadata (not binary APIC)
  end
  f:close()
  return {doc=doc,payloads=payloads,keys=changed_keys,changes=changes}
end
local function copy_span(input,output,count,on_chunk)
  while count>0 do
    local block=input:read(math.min(COPY,count))
    if not block or #block==0 then return fail('Source WAV changed during copy') end
    local ok,err=output:write(block);if not ok then return fail('Write error: '..tostring(err)) end
    count=count-#block
    if on_chunk then on_chunk(#block) end
  end
  return true
end
local function produce_temp(plan,temp,on_chunk)
  local src,err=io.open(plan.doc.path,'rb');if not src then return fail('Could not reopen source WAV') end
  local dst,why=io.open(temp,'wb');if not dst then src:close();return fail('Cannot create temp WAV: '..tostring(why)) end
  local function closeall() src:close();dst:close() end
  local replacements,addition={},{}
  local ids={INFO='LIST',bext='bext',iXML='iXML',ID3='id3 ',_PMX='_PMX'}
  for key,payload in pairs(plan.payloads) do
    if plan.doc.by_id[key] then replacements[plan.doc.by_id[key]]=chunk(plan.doc.by_id[key].id,payload)
    else addition[#addition+1]={key=key,data=chunk(ids[key],payload)} end
  end
  table.sort(addition,function(a,b)return a.key<b.key end)
  local new_bytes=12
  for _,c in ipairs(plan.doc.chunks) do
    new_bytes=new_bytes+#(replacements[c] or '')
    if not replacements[c] then new_bytes=new_bytes+(c.after-c.offset) end
  end
  for _,a in ipairs(addition) do new_bytes=new_bytes+#a.data end
  if new_bytes-8>=0xffffffff then closeall();os.remove(temp);return fail('Edited WAV would exceed standard RIFF 4 GiB limit') end
  local ok,e=dst:write('RIFF'..uint(new_bytes-8)..'WAVE')
  if not ok then closeall();os.remove(temp);return fail(tostring(e)) end
  for _,c in ipairs(plan.doc.chunks) do
    if replacements[c] then ok,e=dst:write(replacements[c])
    else src:seek('set',c.offset);ok,e=copy_span(src,dst,c.after-c.offset,on_chunk) end
    if not ok then closeall();os.remove(temp);return fail(tostring(e)) end
  end
  for _,a in ipairs(addition) do
    ok,e=dst:write(a.data);if not ok then closeall();os.remove(temp);return fail(tostring(e)) end
  end
  local flush,flusherr=dst:flush()
  closeall()
  if not flush then os.remove(temp);return fail('WAV flush failed: '..tostring(flusherr)) end
  return true,new_bytes
end
-- Public writer replaces the original only after the temporary copy is checked.
function M.write(path,changes,on_chunk)
  local plan,why=M.prepare(path,changes);if not plan then return nil,why end
  local temp=path..'.jkk_metadata.tmp'
  local backup=path..'.jkk_metadata_original.bak'
  if exists(temp) or exists(backup) then return fail('Unfinished WAV edit/backup exists beside the file; inspect before retrying') end
  local success,bytes=produce_temp(plan,temp,on_chunk)
  if not success then return nil,bytes end
  local verified,verr=inspect_internal(temp,true)
  if not verified or verified.bytes~=bytes then
    os.remove(temp);return fail('Temporary WAV validation failed: '..tostring(verr))
  end
  local input=io.open(temp,'rb')
  for kind,expected in pairs(plan.payloads) do
    local slot=verified.by_id[kind]
    local data,err=slot and read_chunk(input,slot)
    if not data or data~=expected then
      input:close();os.remove(temp)
      return fail('Written '..kind..' metadata failed byte-for-byte verification: '..tostring(err))
    end
  end
  input:close()
  local moved,move_err=os.rename(path,backup)
  if not moved then
    os.remove(temp)
    return fail('Cannot replace original WAV (file in use / access denied). '
      ..'Stop playback or close any REAPER/other-app source using this WAV, '
      ..'and check folder permissions. Original file was not changed. OS: '..tostring(move_err))
  end
  local published,puberr=os.rename(temp,path)
  if not published then
    local restored,restoreerr=os.rename(backup,path)
    return fail('Cannot publish WAV: '..tostring(puberr)..(restored and ' (original restored)' or '; ORIGINAL BACKUP AT '..backup..': '..tostring(restoreerr)))
  end
  -- Keep original backup until a successful file write; if a later DB update
  -- fails the WAV remains valid and can be re-indexed from disk.
  os.remove(backup)
  return true,{keys=plan.keys,bytes=bytes}
end
return M
