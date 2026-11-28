-- @noindex
local M={}
function M.parse_sample(line,now)
 if not line then return nil,'Waiting for process sampler...' end
 if line:match('^ERROR|') then return nil,line:sub(7) end
 local pid,cpu,working,private,cores,stamp=line:match('^(%d+)|([^|]+)|(%d+)|(%d+)|(%d+)|(%d+)%s*$')
 if not pid then return nil,'Invalid process sample' end
 stamp=tonumber(stamp)
 if now and (now-stamp>5 or stamp-now>5) then return nil,'Process sample is stale' end
 return {pid=tonumber(pid),cpu=tonumber(cpu),working_mb=tonumber(working)/1048576,
  private_mb=tonumber(private)/1048576,cores=tonumber(cores),stamp=stamp}
end
function M.new_sampler(r,dir)
 local s={error='Process measurement requires Windows + js_ReaScriptAPI.'}
 if not (r.GetOS():match('Win') and r.JS_Window_AddressFromHandle and r.ExecProcess) then return s end
 local temp=os.getenv('TEMP') or os.getenv('TMP')
 if not temp then s.error='Windows temporary directory is unavailable';return s end
 local tmp=temp..'/jkk_profiler_'..tostring(os.time())..'_'..tostring({}):gsub('[^%w]','')
 s.output=tmp..'.jkk_profiler';s.heartbeat=tmp..'.jkk_alive'
 local function heartbeat()
  local f=io.open(s.heartbeat,'w');if not f then return false end
  f:write('alive');f:close();return true
 end
 local hwnd=r.JS_Window_AddressFromHandle(r.GetMainHwnd())
 if not hwnd or hwnd==0 or not heartbeat() then s.error='Cannot initialize process sampler';return s end
 local function quote(v) return '"'..v..'"' end
 local cmd='powershell.exe -NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File '
  ..quote(dir..'process_sampler.ps1')..' -WindowHandle '..string.format('%.0f',hwnd)
  ..' -OutputPath '..quote(s.output)..' -HeartbeatPath '..quote(s.heartbeat)
 r.ExecProcess(cmd,-2)
 s.error=nil;s.started=r.time_precise()
 function s:poll()
  local now=r.time_precise()
  if self.last_poll and now-self.last_poll<1 then return end
  self.last_poll=now;heartbeat()
  local f=io.open(self.output,'r');local line=f and f:read('*a');if f then f:close() end
  self.value,self.error=M.parse_sample(line,os.time())
  if not line and now-self.started>10 then self.error='Process sampler did not start (PowerShell unavailable or blocked).' end
 end
 function s:close()
  os.remove(self.heartbeat)
  os.remove(self.output)
  os.remove(self.output..'.tmp')
 end
 return s
end
-- A heartbeat proves that the instrumented callback recently returned.
-- These are elapsed callback times, including synchronous API calls.
function M.read_runtime(value,now)
 local stamp,busy,peak,fps=(value or ''):match('^([%d.]+)|([%d.]+)|([%d.]+)|([%d.]+)$')
 stamp,busy,peak,fps=tonumber(stamp),tonumber(busy),tonumber(peak),tonumber(fps)
 if not (stamp and busy and peak and fps) or stamp>now or now-stamp>3 then return nil end
 return {busy=busy,peak=peak,fps=fps}
end

function M.find_script_actions(r,scripts)
 local actions={}
 if not (r.GetResourcePath and r.NamedCommandLookup and r.GetToggleCommandStateEx) then return actions end
 local file=io.open(r.GetResourcePath()..'/reaper-kb.ini','r')
 if not file then return actions end
 local keys={}
 for _,script in ipairs(scripts) do keys[script[3]:lower()]=script[1] end
 for line in file:lines() do
  local section,id,path=line:match('^SCR%s+%d+%s+(%d+)%s+([%w_]+)%s+"[^"]*"%s+(.+)$')
  local name=path and path:match('([^/\\"]+%.lua)"?%s*$')
  local key=name and keys[name:lower()]
  if key then
   local cmd=r.NamedCommandLookup('_'..id:gsub('^_',''))
   if cmd>0 then
    actions[key]=actions[key] or {}
    actions[key][#actions[key]+1]={tonumber(section),cmd}
   end
  end
 end
 file:close()
 return actions
end

function M.script_is_on(r,actions)
 for _,action in ipairs(actions or {}) do
  if r.GetToggleCommandStateEx(action[1],action[2])==1 then return true end
 end
 return false
end

local function meter_columns(r,list)
 local header=r.JS_ListView_GetHeader(list)
 local count=header and r.JS_Header_GetItemCount(header) or 0
 if count<3 then return {} end
 local buffer=r.JS_Mem_Alloc(192)
 if not buffer then return {} end
 local ok,columns=pcall(function()
  local address=math.tointeger(r.JS_Window_AddressFromHandle(buffer))
  local found={}
  -- LVCOLUMNW with LVCF_TEXT. Keep the UTF-16 buffer after the struct.
  local ptr_size=r.GetOS()=='Win64' and 8 or 4
  local column=string.pack(ptr_size==8 and '<I4i4i4xxxxI8i4' or '<I4i4i4I4i4',4,0,0,address+64,64)
  if not r.JS_Mem_FromString(buffer,0,column,#column) then return found end
  for i=0,count-1 do
   if r.JS_WindowMessage_Send(list,'0x105F',i,0,address,0)==1 then -- LVM_GETCOLUMNW
    local read,bytes=r.JS_String(buffer,64,128)
    if read then
     local chars={}
     for offset=1,#bytes-1,2 do
      local code=string.unpack('<I2',bytes,offset)
      if code==0 then break end
      chars[#chars+1]=code<128 and string.char(code) or '?'
     end
     found[table.concat(chars):lower()]=i
    end
   end
  end
  return found
 end)
 r.JS_Mem_Free(buffer)
 return ok and columns or {}
end

local function percent(text)
 local value=(text or ''):match('^%s*([%d.,]+)%s*%%')
 return value and tonumber((value:gsub(',','.'))) or nil
end

function M.read_track_cpu(r)
 local title='Performance Meter'
 if not (r.GetOS and r.GetOS():match('^Win')) then return nil,'unavailable' end
 for _,api in ipairs({'GetMainHwnd','JS_Window_FindTop','JS_Window_FindChild','JS_Window_GetParent',
  'JS_Window_GetClassName','JS_Window_IsVisible','JS_ListView_GetItemCount','JS_ListView_GetItemText',
  'JS_ListView_GetHeader','JS_Header_GetItemCount','JS_WindowMessage_Send','JS_Window_AddressFromHandle',
  'JS_Mem_Alloc','JS_Mem_Free','JS_Mem_FromString','JS_String'}) do
  if not r[api] then return nil,'unavailable' end
 end
 if r.GetToggleCommandState and r.GetToggleCommandState(40240)==0 then return nil,'closed' end
 local main=r.GetMainHwnd()
 local hwnd=r.JS_Window_FindTop(title,true)
 if not hwnd or r.JS_Window_GetParent(hwnd)~=main then hwnd=r.JS_Window_FindChild(main,title,true) end
 if not hwnd or r.JS_Window_GetClassName(hwnd)~='#32770' or not r.JS_Window_IsVisible(hwnd) then
  return nil,'closed'
 end
 local list=r.JS_Window_FindChild(hwnd,'List1',true)
 if not list or r.JS_Window_GetClassName(list)~='SysListView32' then return nil,'columns' end
 local count=r.JS_ListView_GetItemCount(list)
 if not r.JS_Window_IsVisible(list) or count<=0 then return nil,'empty' end
 local cols=meter_columns(r,list)
 if not (cols.track and (cols['fx cpu'] or cols['media cpu'])) then return nil,'columns' end
 local rows={}
 for i=0,count-1 do
  local name=r.JS_ListView_GetItemText(list,i,cols.track)
  local fx=cols['fx cpu'] and percent(r.JS_ListView_GetItemText(list,i,cols['fx cpu']))
  local media=cols['media cpu'] and percent(r.JS_ListView_GetItemText(list,i,cols['media cpu']))
  if name and name~='' and (fx or media) then rows[#rows+1]={name=name,fx=fx,media=media} end
 end
 if #rows==0 then return nil,'columns' end
 table.sort(rows,function(a,b)
  local x,y=(a.fx or 0)+(a.media or 0),(b.fx or 0)+(b.media or 0)
  if x~=y then return x>y end
  return a.name<b.name
 end)
 return rows
end

return M
