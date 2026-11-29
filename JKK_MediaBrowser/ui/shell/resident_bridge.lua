-- @noindex
-- JKK Media Browser Phase 4: REAPER-session-only resident command mailbox.
-- The model lives in the deferred core script's Lua heap, NOT in ExtState.
-- No persistent ExtState or disk records are used for live process ownership.
local M = {}
local SECTION = 'JKK_MediaBrowser_Resident_Core_v1'
local STALE_RUNNING_SECONDS = 12
local STALE_LAUNCH_SECONDS = 4
local PULSE_INTERVAL = 0.50

local function clock(r)
  if r and type(r.time_precise)=='function' then
    local ok,value=pcall(r.time_precise)
    if ok and type(value)=='number' then return value end
  end
  return os.clock()
end
local function read(r,k)
  if type(r.GetExtState)~='function' then return '' end
  local ok,value=pcall(r.GetExtState,SECTION,k)
  return ok and type(value)=='string' and value or ''
end
local function write(r,k,v)
  return r.SetExtState(SECTION,k,tostring(v or ''),false)
end
local function age(r)
  local beat=tonumber(read(r,'heartbeat'))
  if not beat then return math.huge end
  local elapsed=clock(r)-beat
  if elapsed< -1 then return math.huge end
  return elapsed
end
local function status(r)
  return read(r,'status')
end
function M.is_live(r)
  r=r or reaper
  if not r or type(r.GetExtState)~='function' then return false end
  local s=status(r)
  if s=='launching' then return age(r)<STALE_LAUNCH_SECONDS end
  if s=='starting' or s=='visible' or s=='hidden' then
    return read(r,'owner')~='' and age(r)<STALE_RUNNING_SECONDS
  end
  return false
end
function M.is_visible(r)
  r=r or reaper
  return M.is_live(r) and status(r)=='visible'
end

-- One-shot source reveal requests carry their data in volatile ExtState fields.
-- Fields are written BEFORE the sequence-stamped command, avoiding path
-- serialization pitfalls for Unicode, spaces, pipes and native separators.
local function write_reveal(r,payload)
  if type(payload)~='table' or type(payload.path)~='string' or payload.path=='' then
    return false,'Source Reveal requires a file path'
  end
  write(r,'reveal_path',payload.path)
  write(r,'reveal_start',payload.start and string.format('%.12f',payload.start) or '')
  write(r,'reveal_finish',payload.finish and string.format('%.12f',payload.finish) or '')
  write(r,'reveal_notice',tostring(payload.notice or ''))
  return true
end
local function read_reveal(r)
  return {path=read(r,'reveal_path'),start=tonumber(read(r,'reveal_start')),
    finish=tonumber(read(r,'reveal_finish')),notice=read(r,'reveal_notice')}
end
-- One-shot external search requests (e.g. from JKK_Search). Like Source
-- Reveal, fields are written BEFORE the sequence-stamped command.
-- kind: 'text' | 'ucs' | 'folder'
local SEARCH_FIELDS={'kind','text','path','label','alias','ucs_insert','ucs_cat','ucs_sub'}
local function write_search(r,payload)
  if type(payload)~='table' then return false,'Search request requires a payload' end
  local kind=tostring(payload.kind or 'text')
  if kind~='text' and kind~='ucs' and kind~='folder' then return false,'Unknown search kind' end
  for _,field in ipairs(SEARCH_FIELDS) do
    local value=field=='kind' and kind or payload[field]
    write(r,'search_'..field,tostring(value or ''):gsub('[\r\n]',' '))
  end
  return true
end
local function read_search(r)
  local out={}
  for _,field in ipairs(SEARCH_FIELDS) do out[field]=read(r,'search_'..field) end
  return out
end
local function post(r,command)
  local number=math.floor(tonumber(read(r,'sequence')) or 0)+1
  write(r,'sequence',number)
  write(r,'command',tostring(number)..'|'..command..'|'..string.format('%.9f',clock(r)))
end
function M.request(r,command,payload)
  r=r or reaper
  if not r or type(r.SetExtState)~='function' then return false,'ExtState unavailable' end
  if command~='toggle' and command~='show' and command~='exit' and command~='reveal_source'
      and command~='search' then
    return false,'Unknown resident command'
  end
  if not M.is_live(r) then return false,'Resident Core is not running' end
  if command=='reveal_source' then
    local ok,err=write_reveal(r,payload)
    if not ok then return false,err end
  elseif command=='search' then
    local ok,err=write_search(r,payload)
    if not ok then return false,err end
  end
  -- Each command has a monotonically increasing sequence, so two quick
  -- launcher invocations cannot be mistaken for a duplicate command.
  post(r,command)
  return true
end

function M.unregister_startup_action(r)
  local path=read(r,'startup_action')
  if path=='' then return true end
  local ok,id=pcall(r.AddRemoveReaScript,false,0,path,true)
  if not ok or type(id)~='number' or id<=0 then
    return false,'Could not remove temporary resident script action: '..tostring(id)
  end
  write(r,'startup_action','')
  return true
end

function M.launch(r,core_path,initial_command,initial_payload)
  r=r or reaper
  if M.is_live(r) then return M.request(r,initial_command or 'toggle',initial_payload) end
  if type(r.AddRemoveReaScript)~='function' or type(r.Main_OnCommand)~='function' then
    return false,'REAPER script action registration APIs unavailable'
  end
  if type(core_path)~='string' or core_path=='' then return false,'Core path missing' end
  local cleaned,cleanup_error=M.unregister_startup_action(r)
  if not cleaned then return false,cleanup_error end
  -- Reserve the cold-start slot before dispatching Main_OnCommand. Repeated
  -- launcher calls while the action is starting must NOT spawn another core.
  local base=math.floor(tonumber(read(r,'sequence')) or 0)
  write(r,'owner','')
  write(r,'status','launching')
  write(r,'heartbeat',string.format('%.9f',clock(r)))
  write(r,'ack',base)
  write(r,'command','')
  if initial_command then
    if initial_command~='reveal_source' and initial_command~='search' then
      write(r,'status','stopped')
      return false,'Unsupported cold-start command'
    end
    local valid,why
    if initial_command=='search' then valid,why=write_search(r,initial_payload)
    else valid,why=write_reveal(r,initial_payload) end
    if not valid then
      write(r,'status','stopped')
      return false,why
    end
    post(r,initial_command)
  end
  -- Register temporarily so REAPER gives the Core its own deferred script
  -- lifecycle. The Core removes the action as soon as it starts.
  local ok,id=pcall(r.AddRemoveReaScript,true,0,core_path,false)
  if not ok or type(id)~='number' or id<=0 then
    write(r,'status','stopped')
    return false,'Could not register resident script action: '..tostring(id)
  end
  write(r,'startup_action',core_path)
  local dispatched,err=pcall(r.Main_OnCommand,id,0)
  local core_entered=read(r,'startup_action')==''
  cleaned,cleanup_error=M.unregister_startup_action(r)
  if status(r)=='launching' then
    write(r,'status','stopped')
  end
  if not cleaned then return false,cleanup_error end
  if not dispatched then
    return false,'Could not run resident script action: '..tostring(err)
  end
  if not core_entered and not M.is_live(r) then
    return false,'Resident script action did not start'
  end
  return true,'launched'
end

function M.claim(r)
  r=r or reaper
  if not r or type(r.SetExtState)~='function' or type(r.GetExtState)~='function' then
    return nil,'REAPER ExtState API unavailable'
  end
  local s=status(r)
  if M.is_live(r) and s~='launching' then
    return nil,'another resident instance already owns this REAPER session'
  end
  local token=string.format('%.9f:%s',clock(r),tostring({}))
  local self={r=r,token=token,last_seq=tonumber(read(r,'ack')) or 0,last_pulse=0,
    finished=false}
  write(r,'owner',token)
  write(r,'status','starting')
  write(r,'heartbeat',string.format('%.9f',clock(r)))
  self.last_pulse=clock(r)
  return setmetatable(self,{__index=M})
end

function M:owned()
  return not self.finished and read(self.r,'owner')==self.token
end
function M:pulse(visible)
  if not self:owned() then return false end
  local now=clock(self.r)
  local want=visible==nil and 'starting' or (visible and 'visible' or 'hidden')
  local previous=status(self.r)
  if now-self.last_pulse>=PULSE_INTERVAL or previous~=want then
    write(self.r,'status',want)
    write(self.r,'heartbeat',string.format('%.9f',now))
    self.last_pulse=now
    if previous~=want and visible~=nil and self.r.Undo_OnStateChangeEx2 then
      local label=visible and 'JKK_Open JKK Media Browser' or 'JKK_Close JKK Media Browser'
      self.r.Undo_OnStateChangeEx2(0,label,0,-1)
    end
  end
  return true
end
function M:poll()
  if not self:owned() then return 'lost_owner' end
  local raw=read(self.r,'command')
  local seq,action,at=raw:match('^(%d+)|([%a_]+)|([%d%.%-]+)$')
  seq=tonumber(seq)
  if not seq or seq<=self.last_seq then return nil end
  local delta=seq-self.last_seq
  self.last_seq=seq
  write(self.r,'ack',seq)
  -- Rapid double-press before the next core defer cycle means two toggles,
  -- not one. Even counts cancel so the final visibility stays unchanged.
  if action=='toggle' and delta%2==0 then return nil end
  if action=='reveal_source' then
    return action,read_reveal(self.r)
  end
  if action=='search' then
    return action,read_search(self.r)
  end
  if action=='toggle' or action=='show' or action=='exit' then
    return action,tonumber(at)
  end
  return nil
end
function M:release()
  if self.finished then return end
  if self:owned() then
    write(self.r,'status','stopped')
    write(self.r,'heartbeat','0')
    write(self.r,'owner','')
    write(self.r,'command','')
  end
  self.finished=true
end
return M
