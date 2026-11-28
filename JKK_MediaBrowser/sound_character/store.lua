-- @noindex
-- Dedicated durable analysis database. The catalog and source media are read-only here.
local F=require('sound_character.features')
local M={};local S={};S.__index=S
local fields={'centroid','level','length','low','high','attack','tail','hits','hit_span','density','peak','flatness'}
M.fields=fields
local columns=table.concat(fields,',')
local select_columns='path_key,path,status,version,kind,override_kind,signature,duration,rate,channels,'..columns..',error,quality,catalog_token'
local function decode(row)
 local r={key=row[1],path=row[2],status=row[3],version=row[4],kind=row[5],override_kind=row[6],signature=row[7],duration=row[8],rate=row[9],channels=row[10]}
 for i,id in ipairs(fields) do r[id]=row[10+i] end
 r.error=row[23];r.quality=row[24];r.catalog_token=row[25];return r
end
function M.open(path)
 if not path then path= require('storage.paths').file('sound_character','character_v1.sqlite3',true) end
 if not path then return nil,'Cannot create Sound Character folder' end
 local db,err=require('database.sqlite.bridge').open(path,{create=true})
 if not db then return nil,'Sound Character needs JKK SQLite: '..tostring(err) end
 local sql=[[PRAGMA busy_timeout=40;
 CREATE TABLE IF NOT EXISTS character_meta(key TEXT PRIMARY KEY,value TEXT);
 INSERT OR IGNORE INTO character_meta VALUES('schema','1');
 CREATE TABLE IF NOT EXISTS features(path_key TEXT PRIMARY KEY,path TEXT NOT NULL,status TEXT,version INTEGER,kind TEXT,override_kind TEXT,signature TEXT,duration REAL,rate INTEGER,channels INTEGER,]]
 local defs={};for _,id in ipairs(fields) do defs[#defs+1]=id..' REAL' end
 sql=sql..table.concat(defs,',')..[[,error TEXT,quality TEXT,catalog_token TEXT);
 CREATE TABLE IF NOT EXISTS events(path_key TEXT NOT NULL,ordinal INTEGER,start REAL,finish REAL,attack REAL,tail REAL,hits INTEGER,hit_span REAL,density REAL,quality TEXT,PRIMARY KEY(path_key,ordinal));
 CREATE TABLE IF NOT EXISTS queue(path_key TEXT PRIMARY KEY,path TEXT NOT NULL,duration REAL,state TEXT NOT NULL,force INTEGER DEFAULT 0,error TEXT,catalog_token TEXT);
 CREATE INDEX IF NOT EXISTS queue_state ON queue(state);
 UPDATE queue SET state='queued' WHERE state='running';]]
 local ok,why=db:exec(sql);if not ok then db:close();return nil,why end
 local version=db:value("SELECT value FROM character_meta WHERE key='schema'")
 if version~='1' and version~='2' then db:close();return nil,'Unsupported Sound Character schema' end
 if version=='1' then
  for _,name in ipairs({'features','queue'}) do
   local exists=false;for _,r in ipairs(db:rows('PRAGMA table_info('..name..')') or {}) do if r[2]=='catalog_token' then exists=true end end
   if not exists then local ok,e=db:exec('ALTER TABLE '..name..' ADD COLUMN catalog_token TEXT');if not ok then db:close();return nil,e end end
  end
  db:exec("UPDATE character_meta SET value='2' WHERE key='schema'")
 end
 return setmetatable({db=db,revision=0},S)
end
function S:get_many(keys)
 if #keys==0 then return {} end
 local args={};for i=1,#keys do args[i]='?' end
 local rows,err=self.db:rows('SELECT '..select_columns..' FROM features WHERE path_key IN ('..table.concat(args,',')..')',keys)
 if not rows then return nil,err end
 local out={};for _,row in ipairs(rows) do local r=decode(row);out[r.key]=r end
 return out
end
function S:get(path) local rows,err=self:get_many({F.key(path)});return rows and rows[F.key(path)],err end
-- Start (s) of the first detected sound event = end of the leading silence.
function S:onset(path)
 local rows=self.db:rows('SELECT start FROM events WHERE path_key=? ORDER BY ordinal LIMIT 1',{F.key(path)})
 local v=rows and rows[1] and tonumber(rows[1][1])
 return v and v==v and v>=0 and v or nil
end
local function feature_row(r)
 local args={r.key or F.key(r.path),r.path,r.status,F.ANALYZER_VERSION,r.kind,nil,r.signature,r.duration,r.rate,r.channels}
 for i,id in ipairs(fields) do args[10+i]=r[id] end
 args[23]=r.error;args[24]=r.quality;args[25]=r.catalog_token;args.n=25
 return args
end
local marks,updates={},{}
for i=1,25 do marks[i]='?' end
for name in select_columns:gmatch('[^,]+') do
 if name~='path_key' and name~='override_kind' then updates[#updates+1]=name..'=excluded.'..name end
end
local upsert='INSERT INTO features('..select_columns..') VALUES('..table.concat(marks,',')..') ON CONFLICT(path_key) DO UPDATE SET '..table.concat(updates,',')

function S:put_many(entries,cached)
 local features,deletions,events,queue,tokens={},{},{},{},{}
 for _,entry in ipairs(entries) do
  local r=entry.record
  local args=feature_row(r)
  features[#features+1]=args
  deletions[#deletions+1]={args[1]}
  for i,event in ipairs(entry.events or {}) do
   events[#events+1]={args[1],i,event.start,event.finish,event.attack,event.tail,event.hits,event.hit_span,event.density,event.quality,n=10}
  end
  queue[#queue+1]={r.status=='error' and 'error' or r.status=='unsupported' and 'unsupported' or 'done',r.error,args[1],n=3}
 end
 for _,item in ipairs(cached or {}) do
  tokens[#tokens+1]={item.catalog_token,item.key,n=2}
  queue[#queue+1]={'done',nil,item.key,n=3}
 end
 local ok,err=self.db:transaction(function(db)
  local n,e=db:run(upsert,features);if not n then return nil,e end
  n,e=db:run('DELETE FROM events WHERE path_key=?',deletions);if not n then return nil,e end
  n,e=db:run('INSERT INTO events VALUES(?,?,?,?,?,?,?,?,?,?)',events);if not n then return nil,e end
  n,e=db:run('UPDATE features SET catalog_token=? WHERE path_key=?',tokens);if not n then return nil,e end
  n,e=db:run("UPDATE queue SET state=?,error=? WHERE path_key=?",queue);if not n then return nil,e end
  return true
 end)
 if ok then self.revision=self.revision+1 end
 return ok,err
end
function S:put(r,events) return self:put_many({{record=r,events=events}}) end
function S:override(path,kind)
 if kind=='auto' then kind=nil end
 local n,err=self.db:run('UPDATE features SET override_kind=? WHERE path_key=?',{{kind,F.key(path),n=2}})
 if n then self.revision=self.revision+1 end;return n,err
end
function S:enqueue(items,force,fast)
 local flags=(force and 1 or 0)|(fast and 2 or 0)
 local rows={};for _,it in ipairs(items) do rows[#rows+1]={F.key(it.path),it.path,it.duration or (it.technical and it.technical.duration_seconds),flags,F.catalog_token(it),n=5} end
 return self.db:transaction(function(db)
  return db:run([[INSERT INTO queue(path_key,path,duration,state,force,catalog_token) VALUES(?,?,?,'queued',?,?) ON CONFLICT(path_key) DO UPDATE SET path=excluded.path,duration=excluded.duration,state='queued',force=excluded.force,catalog_token=excluded.catalog_token,error=NULL]],rows)
 end)
end
function S:pending(limit)
 local rows,err=self.db:rows("SELECT path_key,path,duration,force,catalog_token FROM queue WHERE state='queued' ORDER BY rowid LIMIT ?",{limit})
 if not rows then return nil,err end
 local items={}
 for i,r in ipairs(rows) do
  local flags=math.tointeger(r[4]) or 0
  items[i]={key=r[1],path=r[2],duration=r[3],force=(flags&1)~=0,fast=(flags&2)~=0,catalog_token=r[5]}
 end
 return items
end
function S:claim(items)
 local keys={}
 for i,item in ipairs(items) do keys[i]={item.key} end
 return self.db:transaction(function(db)
  return db:run("UPDATE queue SET state='running' WHERE path_key=? AND state='queued'",keys)
 end)
end
function S:next()
 local items,err=self:pending(1)
 if not items then return nil,err end
 if not items[1] then return false end
 local n,why=self.db:run("UPDATE queue SET state='running' WHERE path_key=?",{{items[1].key}})
 if not n then return nil,why end
 return items[1]
end
function S:counts()
 local out={queued=0,running=0,error=0,unsupported=0,done=0}
 for _,r in ipairs(self.db:rows('SELECT state,count(*) FROM queue GROUP BY state') or {}) do out[r[1]]=r[2] end
 return out
end
function S:requeue() return self.db:exec("UPDATE queue SET state='queued' WHERE state='running'") end
function S:retry() return self.db:exec("UPDATE queue SET state='queued',error=NULL WHERE state='error'") end
-- Cancel: drop only the work not done yet. Finished measurements stay.
function S:clear_pending() return self.db:exec("DELETE FROM queue WHERE state IN ('queued','running')") end
function S:close() if self.db then self:requeue();self.db:close();self.db=nil end end
return M
