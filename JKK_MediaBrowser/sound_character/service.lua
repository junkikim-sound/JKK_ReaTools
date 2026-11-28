-- @noindex
-- Engine-neutral query adapter. Bulk work reads ID/path/feature batches only;
-- hydrated metadata remains owned by the existing BrowserModel / ResultSet.
local F=require('sound_character.features')
local Analyzer=require('sound_character.analyzer')
local Store=require('sound_character.store')
local Native=require('native.audio_batch')
local M={};local S={};S.__index=S
local function clock() return reaper and reaper.time_precise and reaper.time_precise() or os.clock() end
function M.config()
 return {view='list',x='centroid',y='level',kind='all',ranges={},seed=17,zoom=1,cx=.5,cy=.5,quality='standard',color='frequency',hover_play=true,hover_immediate_v1=true}
end
function M.sanitize(c)
 c=type(c)=='table' and c or M.config()
 c.view=c.view=='map' and 'map' or 'list'
 if c.y=='length' then c.y='level' end
 for _,axis in ipairs({'x','y'}) do if c[axis]~='random' and not F.by_id[c[axis]] then c[axis]=axis=='x' and 'centroid' or 'random' end end
 for key,default in pairs({seed=17,zoom=1,cx=.5,cy=.5}) do if not F.finite(c[key]) then c[key]=default end end
 c.seed=math.floor(F.clamp(c.seed,0,0x7fffffff));c.zoom=F.clamp(c.zoom,1,128)
 if not c.hover_immediate_v1 then c.hover_play=true;c.hover_immediate_v1=true end
 for _,key in ipairs({'hover_play','flip_x','flip_y','include_unknown','show_columns'}) do c[key]=c[key]==true end
 c.cx=F.clamp(c.cx,-.1,1.1);c.cy=F.clamp(c.cy,-.1,1.1)
 -- Per-axis zoom from the Galaxy axis handles (relative to c.zoom).
 for _,key in ipairs({'zs_x','zs_y'}) do
  if c[key]~=nil and not F.finite(c[key]) then c[key]=nil end
  if c[key] then c[key]=F.clamp(c[key],1/128,512) end
 end
 -- Galaxy drag always selects files now; the old 'Set ranges' drag mode is gone.
 c.drag_mode=nil
 local valid=false;for _,kind in ipairs(F.types) do if c.kind==kind then valid=true end end
 if not valid then c.kind='all' end
 if not F.by_id[c.sort] then c.sort=nil end
 if type(c.ranges)~='table' then c.ranges={} end
 if type(c.visible_columns)~='table' then c.visible_columns={} end
 for id,v in pairs(c.ranges) do
  if not F.by_id[id] or type(v)~='table' then c.ranges[id]=nil
  else
   local f=F.by_id[id]
   if not F.finite(v.min) then v.min=f.min end;if not F.finite(v.max) then v.max=f.max end
   if v.min>v.max then v.min,v.max=v.max,v.min end
  end
 end
 return c
end
function M.ensure(model,state)
 if not model._sound_character then model._sound_character=setmetatable({model=model,cache={},cache_n=0,generation=0},S) end
 local self=model._sound_character;self.state=state
 if self.config~=state.sound_character or not self.config then state.sound_character=M.sanitize(state.sound_character) end
 self.config=state.sound_character
 return self
end
function S:open()
 if self.store then return self.store end
 if self.store_attempted then return nil,self.error end
 self.store_attempted=true;self.store,self.error=Store.open();return self.store,self.error
end
function S:restore()
 local m=self.model
 if self.view and m.results==self.view.proxy then m.results=self.base.results;m.total_count=self.base.total;m.truncated_count=self.base.truncated end
 self.view=nil
end
function S:before_refresh()
 self:restore();self.job=nil;self.map=nil;self.base=nil;self.published_config=nil;self.generation=self.generation+1
end
function S:after_refresh()
 self.base=nil;self:request()
end
function S:source()
 local m=self.model
 if self.view and m.results==self.view.proxy and self.base then return self.base end
 local s=m.engine=='sqlite' and m.sqlite
 local source={results=m.results,total=m.total_count,truncated=m.truncated_count,n=#(m.results or {}),version=m._results_version,uncapped=m._character_uncapped}
 if s and s.holder and m.results==s.holder.proxy then
  source.rs=s.rs;source.extra=s.full_extra or {};source.n=s.rs.total+#source.extra;source.uncapped=true
 elseif m.base_items and not source.uncapped then
  source.results=m.base_items;source.n=#m.base_items
 end
 return source
end
function S:id(source,i)
 if source.ids then return source.ids[i] end
 if source.rs then
  if i<=source.rs.total then
   local page=source.id_page
   if not page or i<page.first or i>page.last then
    local first=(i-1)//64*64+1;local last=math.min(first+63,source.rs.total)
    page={first=first,last=last,ids=assert(source.rs:ids_between(first,last))};source.id_page=page
   end
   return page.ids[i-page.first+1]
  end
  local item=source.extra[i-source.rs.total];return item and item.id
 end
 local it=source.results[i];return it and it.id
end
function S:light(ids)
 local out={};local m=self.model;local sqlids={}
 for _,id in ipairs(ids) do
  if m.engine=='sqlite' and m.sqlite and type(id)=='number' and id>0 then sqlids[#sqlids+1]=id
  else
   local it=m:get_item(id)
   if it then
    local t=it.technical or {}
    out[id]={id=id,path=it.path,duration=t.duration_seconds,sample_rate=t.sample_rate,
     channels=t.channels,catalog_token=F.catalog_token(it)}
   end
  end
 end
 if #sqlids>0 then
  local marks={};for i=1,#sqlids do marks[i]='?' end
  local rows,err=m.sqlite.catalog.db:rows('SELECT lf.id,coalesce(lf.path_override,f.path),lf.duration,lf.size,lf.mtime,lf.sample_rate,lf.channels FROM library_files lf JOIN files f ON f.id=lf.file_id WHERE lf.id IN ('..table.concat(marks,',')..')',sqlids)
  if not rows then return nil,err end
  for _,r in ipairs(rows) do
   out[r[1]]={id=r[1],path=r[2],duration=r[3],sample_rate=r[6],channels=r[7],
    catalog_token=(r[4]~=nil or r[5]~=nil) and tostring(r[4] or '')..':'..tostring(r[5] or '') or nil}
  end
 end
 return out
end
function S:sync_feature_cache()
 if self.cache_revision~=self.store.revision then
  self.cache={};self.cache_n=0;self.cache_revision=self.store.revision
 end
end
local function remember_feature(self,key,record)
 if self.cache_n<32768 then
  self.cache[key]=record or false;self.cache_n=self.cache_n+1
 end
end
function S:features(items)
 if not self.store then return {} end
 self:sync_feature_cache()
 local keys,seen,rows={},{},{}
 for _,it in pairs(items) do
  local key=F.key(it.path)
  if not seen[key] then
   seen[key]=true
   if self.cache[key]==nil then keys[#keys+1]=key end
  end
 end
 local fetched={}
 if #keys>0 then
  local err
  fetched,err=self.store:get_many(keys);if not fetched then return nil,err end
  for _,key in ipairs(keys) do remember_feature(self,key,fetched[key]) end
 end
 for id,it in pairs(items) do
  local key=F.key(it.path)
  rows[id]=F.check_catalog(self.cache[key] or fetched[key],it)
 end
 return rows
end
function S:record(item)
 if not item then return nil end
 if not self:open() then return nil end
 self:sync_feature_cache()
 local key=F.key(item.path)
 if self.cache[key]~=nil then return self.cache[key] and F.check_catalog(self.cache[key],item) or nil end
 local r,err=self.store:get(item.path);if err then self.error=err end
 if not err then remember_feature(self,key,r) end
 return F.check_catalog(r,item)
end
local function same_filter(a,b)
 if not a or a.kind~=b.kind or a.kind_op~=b.kind_op or a.include_unknown~=b.include_unknown or a.sort~=b.sort or a.descending~=b.descending then return false end
 local function compare(left,right)
  for key,range in pairs(left or {}) do
   local v=right and right[key]
   if not v then return false end
   for _,field in ipairs({'enabled','min','max','open_min','open_max','empty','op'}) do
    if range[field]~=v[field] then return false end
   end
  end
  return true
 end
 return compare(a.ranges,b.ranges) and compare(b.ranges,a.ranges)
end

function S:request()
 if self.job and self.job.staged then
  local old=self.job
  if not self:stage_results(old.source,old.complete,old.clear_sort) then old.complete() end
  return
 end
 local m=self.model;local wanted=m.engine~='sqlite' and F.active(self.config) and m.result_limit~=nil
 if m.search_active and m.index and wanted~=(m._character_uncapped==true) then
  -- Ranges are predicates, so the FileList cap is applied AFTER matching.
  -- Otherwise matching files beyond the first 20k could never be found.
  self:restore();self.base=nil;return m:refresh()
 end
 self.generation=self.generation+1;self.job=nil
 local c=self.config or M.config()
 local needs=F.active(c) or c.view=='map' or c.sort~=nil
 local base=self:source()
 local same=self.base and self.base.version==base.version and self.base.results==base.results and same_filter(self.published_config,c)
 if not same or c.view~='map' then self.map=nil end
 if not needs then self:restore() end
 self.base=self:source()
 self.observed_ref=self.model.results;self.observed_version=self.model._results_version
 if not needs then return end
 if same and c.view~='map' and self.view and m.results==self.view.proxy then return end
 self:begin_map_job(self.base,c,same and self.view and m.results==self.view.proxy)
end

function S:begin_map_job(source,c,reuse_view)
 if (c.x~='random' or c.y~='random' or F.active(c) or c.sort) then self:open() end
 if self.store then
  local version=self.store.db:value('PRAGMA data_version')
  if version then
   if self.feature_data_version~=version then self.cache={};self.cache_n=0 end
   self.feature_data_version=version
  end
 end
 -- A feature DB failure must never hide the ordinary results.
 if (F.active(c) or c.sort) and not self.store then return end
 local copy={};for k,v in pairs(c) do copy[k]=v end
 copy.ranges={};for k,v in pairs(c.ranges or {}) do local a={};for n,x in pairs(v) do a[n]=x end;copy.ranges[k]=a end
 self.job={source=source,at=1,ids={},positions={},keys={},generation=self.generation,c=copy,
  reuse_view=reuse_view,
  map={ids={},xs={},ys={},positions={},cells={},cell_counts={},weights={},coarse={},unknown=0,analyzed=0,n=0,grid=128,
   per_cell=source.n>20000 and 2 or nil, seed=copy.seed},started=clock()}
 return self.job
end

function S:stage_results(source,complete,clear_sort)
 self.generation=self.generation+1;self.job=nil
 local c=self.config or M.config()
 if clear_sort and c.sort then local copy={};for k,v in pairs(c) do copy[k]=v end;copy.sort=nil;c=copy end
 if not (F.active(c) or c.sort or c.view=='map') then return false end
 local j=self:begin_map_job(source,c)
 if not j then return false end
 j.staged=true;j.complete=complete;j.clear_sort=clear_sort
 self.observed_ref=self.model.results;self.observed_version=self.model._results_version
 return true
end

function S:cancel_staged()
 if self.job and self.job.staged then self.job=nil;self.generation=self.generation+1 end
end

function S:map_error(err)
 local job=self.job
 self.error=err;self.job=nil
 if job and job.staged then job.complete(nil,err) end
end
local function append_point(map,id,x,y)
 map.mapped=(map.mapped or 0)+1
 local cell=math.min(map.grid-1,math.floor(x*map.grid))+map.grid*math.min(map.grid-1,math.floor(y*map.grid))
 local bucket=map.cells[cell];if not bucket then bucket={};map.cells[cell]=bucket end
 map.cell_counts[cell]=(map.cell_counts[cell] or 0)+1
 local key=math.min(63,math.floor(x*64))+64*math.min(63,math.floor(y*64))
 local summary=map.coarse[key]
 if summary then summary.count=summary.count+1 end
 local weight=map.per_cell and F.hash(tostring(id), map.seed) or 0
 local i
 if map.per_cell and #bucket>=map.per_cell then
  local worst=bucket[1]
  for _,slot in ipairs(bucket) do if map.weights[slot]>map.weights[worst] then worst=slot end end
  if weight>=map.weights[worst] then return end
  map.positions[map.ids[worst]]=nil;i=worst
 else
  i=#map.ids+1;bucket[#bucket+1]=i;map.n=i
 end
 if not summary then map.coarse[key]={point=i,count=1} end
 map.ids[i],map.xs[i],map.ys[i],map.weights[i]=id,x,y,weight
 map.positions[id]=i
end
local function sort_job(job)
 -- Bottom-up mergesort, yielding between bounded merge blocks. Empty last,
 -- ties preserve the unfiltered baseline regardless of previous sort clicks.
 local ids=job.ids;local tmp={};local n=#ids;local width=1
 local function before(a,b)
  local x,y=job.keys[a],job.keys[b]
  if x==nil then return y==nil and job.positions[a]<job.positions[b] end
  if y==nil then return true end
  if x==y then return job.positions[a]<job.positions[b] end
  return job.c.descending and x>y or (not job.c.descending and x<y)
 end
 while width<n do
  local ops=0
  for left=1,n,width*2 do
   local mid=math.min(left+width,n+1);local right=math.min(left+width*2-1,n);local a,b=left,mid
   for k=left,right do
    if a<mid and (b>right or before(ids[a],ids[b])) then tmp[k]=ids[a];a=a+1 else tmp[k]=ids[b];b=b+1 end
    ops=ops+1;if ops>=2048 then ops=0;coroutine.yield() end
   end
  end
  ids,tmp=tmp,ids;width=width*2;coroutine.yield()
 end
 job.ids=ids
 for i,id in ipairs(ids) do job.positions[id]=i;if i%2048==0 then coroutine.yield() end end
end
local function finalize_job(job,limit)
 if job.c.sort then sort_job(job) end
 job.matched=#job.ids
 job.full_ids=job.ids
 job.ids={};job.positions={};job.catalog_ids={};job.full_catalog_ids={}
 for i,id in ipairs(job.full_ids) do
  if type(id)=='number' and id>0 then
   job.full_catalog_ids[#job.full_catalog_ids+1]=id
   if not limit or i<=limit then job.catalog_ids[#job.catalog_ids+1]=id end
  end
  if not limit or i<=limit then job.ids[i]=id;job.positions[id]=i end
  if i%2048==0 then coroutine.yield() end
 end
end
function S:publish(job)
 if job.generation~=self.generation then return end
 if job.staged then self.job=nil;job.complete(job);return end
 local m=self.model;self.map=job.c.view=='map' and job.map or nil;self.published_config=job.c
 if self.map then self.map.revision=self.generation;self.map.build_ms=(clock()-job.started)*1000;self.map.config=job.c end
 if (F.active(job.c) or job.c.sort) and not job.reuse_view then
  local view={ids=job.ids,pos=job.positions,full_ids=job.full_ids,catalog_ids=job.catalog_ids,full_catalog_ids=job.full_catalog_ids}
  view.proxy=setmetatable({}, {__len=function()return #view.ids end,
   __index=function(_,i)if type(i)=='number' then return m:get_item(view.ids[i]) end end,
   __newindex=function() error('Sound Character result view is read-only') end})
  self.view=view;m.results=view.proxy;m.total_count=job.matched or #view.ids;m.truncated_count=math.max(0,m.total_count-#view.ids);m._results_version=(m._results_version or 0)+1
  if job.c.sort or m.result_sort_array_ref==self.base.results then m.result_sort_array_ref=m.results
  else m.result_sort_array_ref=nil end
  if m.selected_item_id and not view.pos[m.selected_item_id] then m:select_item(nil) end
 elseif not (F.active(job.c) or job.c.sort) then
  self:restore()
 end
 self.observed_ref=m.results;self.observed_version=m._results_version;self.job=nil
end
function S:build_step()
 local j=self.job;if not j then return end
 if j.sorter then
  local ok,err=coroutine.resume(j.sorter)
  if not ok then self:map_error(err);return end
  if coroutine.status(j.sorter)=='dead' then self:publish(j) end
  return
 end
 local ids={};local last=math.min(j.source.n,j.at+63)
 for i=j.at,last do local id=self:id(j.source,i);if id~=nil then ids[#ids+1]=id end end
 local items,err=self:light(ids);if not items then self:map_error(err);return end
 local records,why=self:features(items);if not records then self:map_error(why);return end
 for _,id in ipairs(ids) do
  local it=items[id]
  if it then
   local key=F.key(it.path);local record=records[id]
   if F.usable(record) then j.map.analyzed=j.map.analyzed+1 end
   if F.matches(record,j.c) then
    if not j.reuse_view and (F.active(j.c) or j.c.sort) then
     j.ids[#j.ids+1]=id;j.positions[id]=#j.ids
     if j.c.sort then j.keys[id]=F.value(record,j.c.sort) end
    end
    if j.c.view=='map' then
     local x,y=F.position(record,key,j.c)
     if x then append_point(j.map,id,x,y) else j.map.unknown=j.map.unknown+1 end
    end
   end
  end
 end
 j.at=last+1
 if j.at>j.source.n then
  local limit=tonumber(self.model.result_limit)
  if not j.reuse_view and (F.active(j.c) or j.c.sort) then j.sorter=coroutine.create(function()finalize_job(j,limit)end)
  else self:publish(j) end
 end
end
function S:analyze(scope,force,fast,options)
 if not self:open() then return nil,self.error end
 if self.running or self.enqueue_job then return nil,'Finish or cancel the current analysis before starting another scope' end
 local queued,err=self.store:counts()
 if not queued then return nil,err end
 if (queued.queued or 0)+(queued.running or 0)>0 then return nil,'Resume or cancel the queued analysis before starting another scope' end
 scope=scope=='results' and 'matched' or scope
 local job={at=1,force=force,fast=fast,scope=scope}
 if scope=='selected' then
  local ids=options and options.ids
  if not ids then
   ids={}
   for id in pairs(self.state.multi_selected or {}) do ids[#ids+1]=id end
   if #ids==0 and self.model.selected_item_id then ids[1]=self.model.selected_item_id end
  end
  job.ids=ids;job.total=#ids
 else
  local reader,err=self.model:open_scope(scope,options)
  if not reader then return nil,err end
  job.reader=reader;job.total=reader.total
 end
 if job.total==0 then if job.reader then job.reader:close() end;return nil,'No files in the selected scope' end
 self.enqueue_job=job
 self.analysis_scope=scope;self.analysis_target_count=job.total
 self.running=true;self.done=0;self.failed=0;self.last_analysis_error=nil;self.analysis_finished=nil;self.counts_at=nil
 return true
end
function S:pause_analysis()
 self.running=false
 if self.analysis then Analyzer.close(self.analysis);self.analysis=nil end
 if self.native_batch then Native.cancel(self.native_batch.job);self.native_batch=nil end
 if self.store then self.store:requeue() end
 self.current=nil
end
function S:cancel()
 self:pause_analysis()
 if self.enqueue_job and self.enqueue_job.reader then self.enqueue_job.reader:close() end
 self.enqueue_job=nil
end
-- Leading-silence end of an analyzed file (cached), or nil if unknown.
function S:onset(item)
 if not item or not item.path or not self.store or type(self.store.onset)~='function' then return nil end
 self.onsets=self.onsets or {};self.onsets_n=self.onsets_n or 0
 local key=F.key(item.path)
 local v=self.onsets[key]
 if v==nil then
  local ok,got=pcall(self.store.onset,self.store,item.path)
  v=ok and got or false
  if self.onsets_n>2048 then self.onsets={};self.onsets_n=0 end
  self.onsets[key]=v;self.onsets_n=self.onsets_n+1
 end
 return v or nil
end
-- Cancel the whole analysis: stop and drop the files still queued.
function S:cancel_queue()
 self:cancel()
 self.last_analysis_error=nil
 if self.store then
  local ok,err=self.store:clear_pending();if not ok then self.error=err end
 end
 self.counts_at=nil
end
-- Progress for the top job strip (queue counts are read at most twice a second).
function S:progress_info()
 if not self.store or self.closed then return nil end
 local now=clock()
 if not self.counts_at or now-self.counts_at>.5 then
  local ok,counts=pcall(self.store.counts,self.store)
  if ok and type(counts)=='table' then
   self.queue_counts=counts
   self.queue_done_at_counts=self.done or 0
  end
  self.counts_at=now
 end
 local q=self.queue_counts or {}
 local batch=self.native_batch
 local in_flight=batch and (batch.results and batch.analyzed or Native.progress(batch.job)) or 0
 local processed_since_count=math.max(0,(self.done or 0)-(self.queue_done_at_counts or self.done or 0))
 local remaining=math.max(0,(q.queued or 0)+(q.running or 0)-processed_since_count)
 return {running=self.running==true,capturing=self.enqueue_job~=nil,waiting=self.waiting,
  scope=self.analysis_scope,target=self.analysis_target_count,captured=self.enqueue_job and self.enqueue_job.at-1,
  done=self.done or 0,in_flight=in_flight,failed=self.failed or 0,remaining=remaining,
  queued=math.min(q.queued or 0,remaining),errors=q.error or 0,unsupported=q.unsupported or 0}
end

local native_kinds={[1]='oneshot',[2]='sustained'}
local NATIVE_BATCH_SIZE=192
local function reusable(item,old)
 return not item.force and F.usable(old) and old.version==F.ANALYZER_VERSION
  and (item.fast or not (old.quality and old.quality:find('fast library sampling',1,true)))
end
local function native_record(item,result,signature)
 local filename=item.path:match('[^/\\]+$') or item.path
 local kind=filename:lower():match('%f[%a]loop%f[%A]') and 'loop' or (native_kinds[result.kind] or 'unknown')
 local function field(value) return F.finite(value) and value or nil end
 local quality='PCM channel-energy; long Hann FFT below 500 Hz; reader=parallel WAV'
 if result.sampled then
  local method=item.fast and 'fast library sampling' or 'bounded PCM probes'
  quality=quality..'; estimated from '..result.windows..' windows ('..method..')'
 end
 local record={path=item.path,key=item.key,signature=signature,kind=kind,
  status=result.sampled and 'partial' or 'complete',duration=result.duration,rate=result.rate,
  channels=result.channels,peak=field(result.peak),level=field(result.level),centroid=field(result.centroid),
  quality=quality,catalog_token=item.catalog_token}
 local onset=field(result.onset)
 return {record=record,events=onset and {{start=onset,finish=onset,quality='leading sound onset'}} or {}}
end

function S:native_step()
 local batch=self.native_batch
 if batch then
  if not batch.results then
   local results,err=Native.poll(batch.job)
   if results==nil then return true end
   if not results then
    self.native_disabled=true;self.native_batch=nil
    self.last_analysis_error=tostring(err)
    local released,why=self.store:requeue()
    if not released then self.error=why;self.running=false end
    return true
   end
   batch.results=results
   batch.analyzed=0
   for _,result in ipairs(results) do if result then batch.analyzed=batch.analyzed+1 end end
  end
  local item=batch.job.items[batch.at]
  if item then
   local result=batch.results[batch.at]
   local signature=result and Analyzer.signature(item.path)
   if signature and result.signature~='' and signature:sub(1,#result.signature)==result.signature then
    batch.entries[#batch.entries+1]=native_record(item,result,signature)
   else
    self.native_rejected=self.native_rejected or {}
    self.native_rejected[item.key]=true
    batch.retry=true
   end
   batch.at=batch.at+1
   return true
  end
  local ok,err=self.store:put_many(batch.entries)
  if not ok then self.error=err;self:cancel();return true end
  if batch.retry then
   local released,why=self.store:requeue()
   if not released then self.error=why;self.running=false end
  end
  self.done=(self.done or 0)+#batch.entries
  self.native_batch=nil;self.onsets=nil
  return true
 end

 if self.native_disabled or not self.store.pending or not Native.available() then return false end
 local pending,err=self.store:pending(NATIVE_BATCH_SIZE)
 if not pending then self.error=err;self:cancel();return true end
 local items,keys,cached={},{},{}
 local fast
 for _,item in ipairs(pending) do
  if Native.supports(item.path) and not (self.native_rejected and self.native_rejected[item.key]) then
   if fast==nil then fast=item.fast==true end
   if fast==(item.fast==true) then items[#items+1]=item;keys[#keys+1]=item.key end
  end
 end
 if #items==0 then return false end
 local known,why=self.store:get_many(keys)
 if not known then self.error=why;self:cancel();return true end
 local work,started={},clock()
 for _,item in ipairs(items) do
  local old=known[item.key]
  if reusable(item,old) and Analyzer.signature(item.path)==old.signature then
   cached[#cached+1]=item
  else
   work[#work+1]=item
  end
  if clock()-started>=.008 then break end
 end
 if #cached>0 then
  local ok,save_error=self.store:put_many({},cached)
  if not ok then self.error=save_error;self:cancel();return true end
  self.done=(self.done or 0)+#cached
 end
 if #work==0 then return true end
 local job,launch_error=Native.start(fast and 'character_fast' or 'character',work)
 if not job then
  self.native_disabled=true;self.last_analysis_error=launch_error
  return false
 end
 local ok,claim_error=self.store:claim(work)
 if not ok then Native.cancel(job);self.error=claim_error;self:cancel();return true end
 self.native_batch={job=job,at=1,entries={}}
 return true
end

function S:analysis_step()
 if not self.running or not self.store then return end
 if self.enqueue_job then
  local j=self.enqueue_job
  local list,finished={},false
  if j.reader then
   local rows,done=j.reader:read(64)
   if not rows then self.error=done;self:cancel();return end
   for _,item in ipairs(rows) do
    if item then
     list[#list+1]={id=item.id,path=item.path,duration=item.duration or (item.technical or {}).duration_seconds,
      catalog_token=item.catalog_token or F.catalog_token(item)}
    end
   end
   j.at=j.at+#rows;finished=done
  else
   local ids={}
   local last=math.min(j.total,j.at+63)
   for i=j.at,last do ids[#ids+1]=j.ids[i] end
   local items,err=self:light(ids)
   if not items then self.error=err;self:cancel();return end
   for _,id in ipairs(ids) do if items[id] then list[#list+1]=items[id] end end
   j.at=last+1;finished=j.at>j.total
  end
  local ok,err=self.store:enqueue(list,j.force,j.fast)
  if not ok then self.error=err;self:cancel();return end
  if finished then
   if j.reader then j.reader:close() end
   self.enqueue_job=nil;self.counts_at=nil
  end
 end
 if self.native_batch then self:native_step();return end
 local state=self.state
 if state.audio_preview and state.audio_preview.playing then self.waiting='Preview playing';return end
 if state._sound_map_audition and state._sound_map_audition.playing then self.waiting='Map audition';return end
 if reaper and reaper.GetPlayState and reaper.GetPlayState()~=0 then self.waiting='REAPER transport';return end
 self.waiting=nil
 if not self.analysis then
  if self:native_step() then return end
  local item,err=self.store:next()
  if item==nil then self.error=err;self.running=false;return end
  if item==false then
   if not self.enqueue_job then self.running=false;self.analysis_finished=true end
   return
  end
  self.current=item
  local signature=Analyzer.signature(item.path)
  local old=self.store:get(item.path)
  if reusable(item,old) and signature and old.signature==signature then
   self.store.db:run('UPDATE features SET catalog_token=? WHERE path_key=?',{{item.catalog_token,item.key,n=2}})
   self.store.db:run("UPDATE queue SET state='done' WHERE path_key=?",{{item.key}})
   self.done=(self.done or 0)+1;self.current=nil;return
  end
  local job,why,kind=Analyzer.begin(item.path,signature)
  if not job then self:analysis_error(why,kind);return end
  self.analysis=job
 end
 local ok,status,err=pcall(Analyzer.step,self.analysis)
 if not ok or not status then self:analysis_error(err or status);return end
 if status=='done' then
  local safe,record,events=pcall(Analyzer.finish,self.analysis)
  if not safe or not record then self:analysis_error(events or record);return end
  record.catalog_token=self.current and self.current.catalog_token
  local saved,why=self.store:put(record,events)
  if not saved then self.error=why;self:cancel();return end
  self.done=(self.done or 0)+1;self.analysis=nil;self.current=nil
  self.last_analysis_error=nil;self.onsets=nil
  -- Do not rebuild a live result/map automatically on each finished file.
 end
end
function S:analysis_error(message,kind)
 if self.analysis then Analyzer.close(self.analysis) end
 local item=self.current;self.analysis=nil;self.current=nil;self.failed=(self.failed or 0)+1
 if item then
  local status=kind=='unsupported' and 'unsupported' or 'error'
  local old=self.store:get(item.path)
  local ok,err
  if old and old.signature then
   -- An unplugged drive / failed decoder must not destroy prior measurements
   -- or event geometry. Mark unavailable and retain them for recovery.
   ok,err=self.store.db:transaction(function(db)
    local n,e=db:run('UPDATE features SET status=?,error=? WHERE path_key=?',{{status,tostring(message),item.key}})
    if not n then return nil,e end
    return db:run('UPDATE queue SET state=?,error=? WHERE path_key=?',{{status,tostring(message),item.key}})
   end)
   if ok then self.store.revision=self.store.revision+1 end
  else ok,err=self.store:put({key=item.key,path=item.path,status=status,kind='unknown',error=tostring(message)},nil) end
  if not ok then self.error=err;self.running=false end
 end
 self.last_analysis_error=tostring(message)
end
function S:tick()
 if self.closed then return end
 local m=self.model
 if self.observed_ref~=m.results or self.observed_version~=m._results_version then self:request() end
 local map_start=clock()
 while self.job and clock()-map_start<M.MAP_FRAME_BUDGET do
  local ok,err=pcall(self.build_step,self)
  if not ok then self:map_error(err) end
 end
 -- Analysis used to advance ONE 2048-frame block per UI frame (~1.3x real
 -- time at 48 kHz / 30 fps) although a block costs only a few ms. Keep
 -- stepping until this frame's time budget is used, so the UI stays
 -- responsive while analysis runs several times faster. Same results.
 local started=clock()
 repeat
  self:analysis_step()
 until not self.running or self.waiting or self.closed
  or (self.native_batch and not self.native_batch.results) or clock()-started>=M.FRAME_BUDGET
end
-- EDIT HERE: seconds of analysis work per UI frame (0.012 = 12 ms).
M.FRAME_BUDGET=0.012
M.MAP_FRAME_BUDGET=0.004
function S:close()
 if self.closed then return end
  self:restore()
 self:cancel();self.closed=true
 if self.store then self.store:close() end
end
function M.close(model)
 if model and model._sound_character then
  local s=model._sound_character
  if s.state then require('ui.panels.center.sound_map').stop(s.state) end
  s:close();model._sound_character=nil
 end
end
function M.pause(model)
 if model and model._sound_character then
  local s=model._sound_character;s:cancel()
  if s.state then require('ui.panels.center.sound_map').stop(s.state) end
 end
end
return M
