-- @noindex
-- Shared measurement / query / coordinate contract. No UI or source writes.
local M={VERSION=1,ANALYZER_VERSION=2}
-- Measurements in use (Source type is the separate `kind`). Older records may
-- still hold the removed values (bass/treble ratio, attack, decay, secondary
-- hits/span, density, noisiness); they are simply no longer read or shown.
M.list={
 {id='centroid',label='Frequency',unit='Hz',min=40,max=16000,log=true},
 {id='level',label='Active RMS',unit='dBFS',min=-72,max=0},
 {id='peak',label='Sample peak',unit='dBFS',min=-72,max=0},
}
M.by_id={};for _,f in ipairs(M.list) do M.by_id[f.id]=f end
M.types={'all','oneshot','loop','sustained','unknown','analyzed','unanalyzed'}
function M.finite(n) return type(n)=='number' and n==n and math.abs(n)<math.huge end
function M.clamp(n,a,b) return math.max(a,math.min(b,n)) end
function M.kind(r) return r and (r.override_kind or r.kind) or 'unknown' end
function M.usable(r)
 return r and (r.status=='complete' or r.status=='partial') and (r.version==1 or r.version==M.ANALYZER_VERSION)
end
function M.value(r,id)
 if not M.by_id[id] or not M.usable(r) then return nil end
 local v=r[id];return M.finite(v) and v or nil
end
function M.normalized(r,id)
 local f=M.by_id[id];if not f then return nil end
 local v=M.value(r,id);if not v then return nil end
 local n=f.log and math.log(math.max(f.min,v)/f.min)/math.log(f.max/f.min) or (v-f.min)/(f.max-f.min)
 return M.clamp(n,0,1)
end
function M.inverse(id,n)
 local f=M.by_id[id];if not f then return nil end
 n=M.clamp(n,0,1)
 return f.log and f.min*(f.max/f.min)^n or f.min+(f.max-f.min)*n
end
function M.format(r,id)
 local v=M.value(r,id);if not v then return '--' end
 local f=M.by_id[id]
 if f.unit=='%' then return string.format('%.1f%%',v*100) end
 local prefix=r.version==M.ANALYZER_VERSION and r.status=='partial' and '~' or ''
 return prefix..string.format(id=='centroid' and '%.0f %s' or '%.2f %s',v,f.unit)
end
function M.active(c)
 if not c then return false end
 if c.kind and c.kind~='all' then return true end
 for _,v in pairs(c.ranges or {}) do if v.enabled then return true end end
 return false
end
function M.matches(r,c)
 if not M.active(c) then return true end
 local matched
 local function combine(value,op)
  if op=='not' then
   matched=matched~=false and not value
  elseif matched==nil then
   matched=value
  elseif op=='or' then
   matched=matched or value
  else
   matched=matched and value
  end
 end
 if c.kind=='analyzed' then
  combine(M.usable(r)==true,c.kind_op)
 elseif c.kind=='unanalyzed' then
  combine(not M.usable(r),c.kind_op)
 elseif c.kind and c.kind~='all' then
  combine(M.kind(r)==c.kind,c.kind_op)
 end
 for _,feature in ipairs(M.list) do
  local v=c.ranges and c.ranges[feature.id]
  if v and v.enabled then
   local n=M.value(r,feature.id)
   local inside=not v.empty and ((n==nil and c.include_unknown==true)
     or (n~=nil and (v.open_min or n>=(v.min or -math.huge))
       and (v.open_max or n<=(v.max or math.huge))))
   combine(not not inside,v.op)
  end
 end
 return matched~=false
end
-- File-system case rules, not catalog membership IDs, own analysis identity.
function M.key(path)
 local p=tostring(path or ''):gsub('\\','/')
 if package.config:sub(1,1)=='\\' then p=p:lower() end
 return p
end
function M.catalog_token(item)
 if item.catalog_token then return item.catalog_token end
 local f=item.file_fields or {}
 if f.size==nil and f.timestamp==nil then return nil end
 return tostring(f.size or '')..':'..tostring(f.timestamp or '')
end
function M.check_catalog(record,item)
 local token=M.catalog_token(item)
 if record and record.catalog_token and token and token~=record.catalog_token then
  local stale={};for k,v in pairs(record) do stale[k]=v end
  stale.status='stale';return stale
 end
 return record
end
function M.hash(s,seed)
 local h=(2166136261 ~ (seed or 0))&0xffffffff
 for i=1,#s do h=((h ~ s:byte(i))*16777619)&0xffffffff end
 return h/4294967296
end
function M.position(r,key,c)
 local x,y
 if c.x=='random' then x=M.hash(key,c.seed or 1) else x=M.normalized(r,c.x) end
 if c.y=='random' then y=M.hash(key,(c.seed or 1)~0x5bd1e995) else y=M.normalized(r,c.y) end
 if x==nil or y==nil then return nil end
 if c.flip_x then x=1-x end;if c.flip_y then y=1-y end
 return x,y
end
return M
