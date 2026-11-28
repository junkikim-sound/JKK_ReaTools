-- @noindex
-- Volatile REAPER-session preview history. SetExtState(..., false) survives
-- Lua-script restarts but is discarded when REAPER exits. Never saved in the
-- browser's layout_presets.lua.
local M={}
local SECTION='JKK_MediaBrowser_ListenSession_v2826'
local HISTORY_KEY='recent'
local function capacity(state)
  local cfg=state and state.layout_profiles and state.layout_profiles.listening_history
  return math.max(1,math.min(30,math.floor(tonumber(cfg and cfg.limit) or 10)))
end
local function key(path) return tostring(path or ''):gsub('/','\\'):lower() end
local function hash(path)
  local h=2166136261
  for i=1,#path do h=((h ~ path:byte(i))*16777619)&0xffffffff end
  return string.format('%08x',h)
end
local function encode(path)
  return tostring(path):gsub('([^%w%._%-%/\\ ])',function(c) return string.format('%%%02X',c:byte()) end)
end
local function decode(value)
  return (value:gsub('%%(%x%x)',function(hex) return string.char(tonumber(hex,16)) end))
end
local function persist_history(state,r)
  if type(r.SetExtState)=='function' then
    local encoded={}
    for _,path in ipairs(state.hearing_recent or {}) do encoded[#encoded+1]=encode(path) end
    r.SetExtState(SECTION,HISTORY_KEY,table.concat(encoded,'\n'),false)
  end
end
function M.load(state,r)
  r=r or reaper
  state.hearing_recent={}
  if type(r.GetExtState)~='function' then return state.hearing_recent end
  local content=r.GetExtState(SECTION,HISTORY_KEY) or ''
  local seen={}
  for line in (content..'\n'):gmatch('(.-)\n') do
    local path=decode(line)
    if path~='' and not seen[key(path)] then
      seen[key(path)]=true
      state.hearing_recent[#state.hearing_recent+1]=path
      if #state.hearing_recent>=capacity(state) then break end
    end
  end
  return state.hearing_recent
end
function M.mark(state,path,r)
  if not state or type(path)~='string' or path=='' then return false end
  r=r or reaper
  local normalized=key(path)
  if type(r.SetExtState)=='function' then
    r.SetExtState(SECTION,'heard_'..hash(normalized),normalized,false)
  end
  if not state.hearing_recent then M.load(state,r) end
  local history={path}
  for _,prev in ipairs(state.hearing_recent) do
    if key(prev)~=normalized and #history<capacity(state) then history[#history+1]=prev end
  end
  state.hearing_recent=history
  persist_history(state,r)
  return true
end
function M.trim(state,r)
  if not state then return end
  r=r or reaper
  local recent=state.hearing_recent or {}
  for i=#recent,capacity(state)+1,-1 do recent[i]=nil end
  state.hearing_recent=recent
  persist_history(state,r)
end
function M.was_heard(state,path,r)
  if not state then return false end
  local normalized=key(path)
  if state.heard_files and state.heard_files[normalized]~=nil then
    return state.heard_files[normalized]==true
  end
  r=r or reaper
  if type(r.GetExtState)=='function' and
     r.GetExtState(SECTION,'heard_'..hash(normalized))==normalized then
    state.heard_files=state.heard_files or {}
    state.heard_files[normalized]=true
    return true
  end
  state.heard_files=state.heard_files or {}
  state.heard_files[normalized]=false
  return false
end
M.key=key
return M
