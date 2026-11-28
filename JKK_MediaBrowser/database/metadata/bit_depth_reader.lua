-- @noindex
-- JKK Media Browser: read the source file's actual bit depth, not the
-- playback engine's floating-point processing precision.
-- SWS is optional. Header fallback reads only small headers, never samples.
local M={}

local function endian16(s,pos,big)
  local a,b=s:byte(pos,pos+1)
  if not b then return nil end
  return big and (a*256+b) or (b*256+a)
end
local function endian32(s,pos,big)
  local a,b,c,d=s:byte(pos,pos+3)
  if not d then return nil end
  if big then return ((a*256+b)*256+c)*256+d end
  return ((d*256+c)*256+b)*256+a
end
local function valid_bits(value)
  value=tonumber(value)
  if value and value>=1 and value<=64 and value%1==0 then return value end
end

local function wave(f,header,extent)
  local prefix=header:sub(1,4)
  local big=prefix=='RIFX'
  if prefix~='RIFF' and prefix~='RF64' and prefix~='BW64' and not big then return nil end
  if header:sub(9,12)~='WAVE' then return nil end
  -- fmt is normally close to the beginning. Use seeks for large metadata chunks.
  local pos,iterations=12,0
  while pos+8<=extent and pos<=32*1024*1024 and iterations<128 do
    iterations=iterations+1
    if not f:seek('set',pos) then break end
    local chunk=f:read(8)
    if not chunk or #chunk~=8 then break end
    local kind,size=chunk:sub(1,4),endian32(chunk,5,big)
    if not size then break end
    if kind=='fmt ' then
      if size<16 or size>4096 or pos+8+size>extent then return nil end
      local data=f:read(math.min(size,40))
      if not data or #data<16 then return nil end
      local codec=endian16(data,1,big)
      local container_bits=endian16(data,15,big)
      if codec==1 or codec==3 then -- PCM or IEEE float
        return valid_bits(container_bits)
      elseif codec==65534 and not big and #data>=40 then -- WAVEFORMATEXTENSIBLE
        local cbSize=endian16(data,17,false)
        local real_codec=endian16(data,25,false) -- GUID's first two bytes
        if cbSize and cbSize>=22 and (real_codec==1 or real_codec==3) then
          local valid=endian16(data,19,false)
          return valid_bits(valid) or valid_bits(container_bits)
        end
      end
      return nil -- Not safely defined for compressed/ADPCM formats.
    end
    -- An RF64 data chunk may have a placeholder length of 0xFFFFFFFF.
    if size==0xFFFFFFFF then break end
    local next_pos=pos+8+size+(size%2)
    if next_pos<=pos then break end
    pos=next_pos
  end
end

local function aiff(f,header,extent)
  if header:sub(1,4)~='FORM' then return nil end
  if header:sub(9,12)~='AIFF' and header:sub(9,12)~='AIFC' then return nil end
  local pos,iterations=12,0
  while pos+8<=extent and pos<=32*1024*1024 and iterations<128 do
    iterations=iterations+1
    if not f:seek('set',pos) then break end
    local chunk=f:read(8)
    if not chunk or #chunk~=8 then break end
    local size=endian32(chunk,5,true)
    if not size then break end
    if chunk:sub(1,4)=='COMM' then
      if size<18 or pos+8+size>extent then return nil end
      local data=f:read(math.min(size,24))
      if not data or #data<18 then return nil end
      local bits=valid_bits(endian16(data,7,true))
      if header:sub(9,12)=='AIFC' then
        local compression=#data>=22 and data:sub(19,22) or nil
        if compression~='NONE' and compression~='sowt' and compression~='fl32'
          and compression~='FL32' and compression~='fl64' then return nil end
      end
      return bits
    end
    pos=pos+8+size+(size%2)
  end
end

local function flac(f,header,extent)
  if header:sub(1,4)~='fLaC' then return nil end
  if extent<42 then return nil end
  if not f:seek('set',4) then return nil end
  local block=f:read(4)
  if not block or #block<4 then return nil end
  local kind=block:byte(1)%128
  local size=block:byte(2)*65536+block:byte(3)*256+block:byte(4)
  if kind~=0 or size~=34 then return nil end -- STREAMINFO must be first.
  local data=f:read(34)
  if not data or #data~=34 then return nil end
  return valid_bits((data:byte(13)%2)*16+math.floor(data:byte(14)/16)+1)
end

function M.from_file(path)
  if type(path)~='string' or path=='' then return nil end
  local f=io.open(path,'rb')
  if not f then return nil end
  local ok,value=pcall(function()
    local extent=f:seek('end')
    if not extent or extent<12 then return nil end
    f:seek('set',0)
    local header=f:read(12)
    if not header or #header<12 then return nil end
    if header:sub(1,4)=='fLaC' then return flac(f,header,extent) end
    return wave(f,header,extent) or aiff(f,header,extent)
  end)
  f:close()
  return ok and valid_bits(value) or nil
end

function M.from_source(api,source,path)
  -- SWS is optional, but is the most authoritative option for other codecs.
  if api and type(api.CF_GetMediaSourceBitDepth)=='function' then
    local ok,bits=pcall(api.CF_GetMediaSourceBitDepth,source)
    if ok and valid_bits(bits) then return bits,'sws' end
  end
  local bits=M.from_file(path)
  if bits then return bits,'header' end
  return nil,nil
end
return M
