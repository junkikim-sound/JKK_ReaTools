-- @noindex
-- Read the asset-registry record, rather than matching imported class names.
-- SoundCue/Blueprint packages can reference SoundWave without being one.
local M={}
local LIMIT=1024*1024
local function fstring(bytes,pos)
  if pos<1 or pos+3>#bytes then return nil end
  local n=string.unpack('<i4',bytes,pos);pos=pos+4
  if n==0 then return '',pos end
  if n<0 then
    n=-n
    if n>65536 or pos+n*2-1>#bytes then return nil end
    local chars,i={},0
    while i<n-1 do
      local cp=string.unpack('<I2',bytes,pos+i*2);i=i+1
      if cp>=0xD800 and cp<=0xDBFF and i<n-1 then
        local low=string.unpack('<I2',bytes,pos+i*2);i=i+1
        if low<0xDC00 or low>0xDFFF then return nil end
        cp=0x10000+((cp-0xD800)<<10)+(low-0xDC00)
      end
      chars[#chars+1]=utf8.char(cp)
    end
    if bytes:sub(pos+(n-1)*2,pos+n*2-1)~='\0\0' then return nil end
    return table.concat(chars),pos+n*2
  end
  if n<1 or n>65536 or pos+n-1>#bytes or bytes:byte(pos+n-1)~=0 then return nil end
  return bytes:sub(pos,pos+n-2),pos+n
end
local function names(name)
  local out={string.pack('<i4',#name+1)..name..'\0'}
  local units={}
  for _,cp in utf8.codes(name) do
    if cp>0xFFFF then
      cp=cp-0x10000;units[#units+1]=string.pack('<I2',0xD800+(cp>>10))
      units[#units+1]=string.pack('<I2',0xDC00+(cp&0x3FF))
    else units[#units+1]=string.pack('<I2',cp) end
  end
  units[#units+1]='\0\0'
  out[#out+1]=string.pack('<i4',-#units)..table.concat(units)
  return out
end
local function registry_class(bytes,name,total)
  for _,encoded in ipairs(names(name)) do
    local from=1
    while true do
      local at=bytes:find(encoded,from,true)
      if not at then break end
      from=at+#encoded
      -- Current UE editor registry header: dependency-data offset (int64),
      -- asset count (int32), object path (FString), class path (FString), tags.
      local header=at>=13 and string.unpack('<i4',bytes,at-4) or 0
      local dependency=at>=13 and string.unpack('<i8',bytes,at-12) or -1
      if header==1 and dependency>=0 and dependency<=total then
        local class,pos=fstring(bytes,from)
        if class and pos+3<=#bytes then
          local tags=string.unpack('<i4',bytes,pos);pos=pos+4
          if tags>=0 and tags<=10000 then
            local valid=true
            for _=1,tags do
              local k,v;k,pos=fstring(bytes,pos)
              if not k then valid=false;break end
              v,pos=fstring(bytes,pos)
              if not v then valid=false;break end
            end
            if valid then return class end
          end
        end
      end
    end
  end
end
function M.read(path)
  local file=io.open(path,'rb');if not file then return nil,'Cannot read asset' end
  local total=file:seek('end');file:seek('set',0)
  local bytes=file:read(math.min(total,65536)) or ''
  local name=path:match('([^/\\]+)%.%w+$') or ''
  local class=registry_class(bytes,name,total)
  if not class and total>#bytes then
    bytes=bytes..(file:read(math.min(total-#bytes,LIMIT-#bytes)) or '')
    class=registry_class(bytes,name,total)
  end
  file:close()
  return class,class and nil or 'No supported editor asset-registry record'
end
function M.is_soundwave(path)
  local class,err=M.read(path)
  return class=='/Script/Engine.SoundWave' or class=='SoundWave',err
end
return M
