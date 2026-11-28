-- @noindex
-- Centralized chord parsing and key enumeration shared by input and Settings UI.
local M={}
local KEY={Space='ImGui_Key_Space',Tab='ImGui_Key_Tab',PageDown='ImGui_Key_PageDown',PageUp='ImGui_Key_PageUp',
  Left='ImGui_Key_LeftArrow',Right='ImGui_Key_RightArrow',Enter='ImGui_Key_Enter',
  Up='ImGui_Key_UpArrow',Down='ImGui_Key_DownArrow',Home='ImGui_Key_Home',End='ImGui_Key_End',
  Escape='ImGui_Key_Escape',Backspace='ImGui_Key_Backspace',Delete='ImGui_Key_Delete',
  Insert='ImGui_Key_Insert'}
for c=string.byte('A'),string.byte('Z') do
  local k=string.char(c);KEY[k]='ImGui_Key_'..k
end
for i=0,9 do KEY[tostring(i)]='ImGui_Key_'..tostring(i) end
for i=1,12 do KEY['F'..i]='ImGui_Key_F'..i end
local function chord_parts(chord)
  chord=tostring(chord or '')
  return chord:find('Ctrl+',1,true)~=nil,
    chord:find('Shift+',1,true)~=nil,
    chord:find('Alt+',1,true)~=nil,
    chord:gsub('Ctrl%+',''):gsub('Shift%+',''):gsub('Alt%+','')
end
local function valid_chord(chord,action_id)
  local _,_,_,key=chord_parts(chord)
  -- Single printable keys are user-assignable. Text fields are already
  -- protected by the runtime shortcut handler's text-input guards.
  return KEY[key]~=nil and (key~='Escape' or action_id=='close_browser')
end

-- Stable enumeration makes capture predictable across Lua versions.
local CAPTURE_KEYS={'Space','Tab','Enter','Backspace','Delete','Insert','Home','End',
  'PageUp','PageDown','Left','Right','Up','Down'}
for c=string.byte('A'),string.byte('Z') do CAPTURE_KEYS[#CAPTURE_KEYS+1]=string.char(c) end
for i=0,9 do CAPTURE_KEYS[#CAPTURE_KEYS+1]=tostring(i) end
for i=1,12 do CAPTURE_KEYS[#CAPTURE_KEYS+1]='F'..i end

local function record_key(ctx,allow_escape)
  local r=reaper
  if type(r.ImGui_IsKeyPressed)~='function' then return nil end
  if r.ImGui_Key_Escape and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
    return allow_escape and 'Escape' or 'cancel'
  end
  local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
  local function has(name)
    return type(r[name])=='function' and (mods & r[name]())~=0
  end
  local ctrl,shift,alt=has('ImGui_Mod_Ctrl'),has('ImGui_Mod_Shift'),has('ImGui_Mod_Alt')
  local prefix=(ctrl and 'Ctrl+' or '') .. (shift and 'Shift+' or '') .. (alt and 'Alt+' or '')
  for _,key in ipairs(CAPTURE_KEYS) do
    local fn=r[KEY[key]]
    if type(fn)=='function' and r.ImGui_IsKeyPressed(ctx,fn(),false) then
      local chord=prefix..key
      if valid_chord(chord) then return chord end
    end
  end
  return nil
end


-- One action may have SEVERAL shortcuts (or none). They are stored in the
-- existing single string field, separated by "|": "Ctrl+F|F3". An empty
-- string means "no shortcut". Old single-chord settings remain valid.
M.SEPARATOR='|'
function M.split(value)
  local out={}
  for raw in tostring(value or ''):gmatch('[^|]+') do
    local chord=raw:match('^%s*(.-)%s*$')
    if chord~='' then out[#out+1]=chord end
  end
  return out
end
function M.join(list)
  return table.concat(list or {},M.SEPARATOR)
end
function M.contains(value,chord)
  for _,c in ipairs(M.split(value)) do if c==chord then return true end end
  return false
end

M.keys=KEY
M.capture_keys=CAPTURE_KEYS
M.chord_parts=chord_parts
M.valid_chord=valid_chord
M.record_key=record_key
return M
