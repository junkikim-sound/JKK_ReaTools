-- @noindex
-- UCS search helper adapted from the user-supplied JKK_Renamer auto-completion.
-- Load the user's live Renamer list first, retaining the bundled reference as
-- an offline fallback. The two apps may be installed in sibling directories.
local function load_list()
  local r=rawget(_G,'reaper')
  if r and type(r.GetResourcePath)=='function' then
    local ok,root=pcall(r.GetResourcePath)
    if ok and type(root)=='string' and root~='' then
      local path=root:gsub('[/\\]+$','')
        ..'/Scripts/JKK_ReaTools/JKK_Shared/Modules/JKK_Renamer_UCSList.lua'
      local chunk=loadfile(path)
      if chunk then
        local valid,data=pcall(chunk)
        if valid and type(data)=='table' and #data>0
          and type(data[1])=='table' and type(data[1].insert)=='string' then
          return data,path
        end
      end
    end
  end
  local valid,data=pcall(require,'ui.data.ucs_list')
  if valid and type(data)=='table' and #data>0 then
    return data,'bundled ui/data/ucs_list.lua'
  end
  return {},'UCS data unavailable'
end
local list,list_source=load_list()
local M={}
function M.source_info() return list_source,#list end
-- The full UCS list (read-only): column widths of the ! popup are measured
-- over every entry so the columns never shift while typing.
function M.all() return list end
-- CatID → UCS entry (case-insensitive). Used to display the Category /
-- SubCategory of files whose name starts with a UCS CatID ("AMBForst_...").
local by_catid=nil
function M.lookup(catid)
  if type(catid)~='string' or catid=='' then return nil end
  if not by_catid then
    by_catid={}
    for _,item in ipairs(list) do
      local code=tostring(item.insert or ''):lower()
      if code~='' then by_catid[code]=item end
    end
  end
  return by_catid[catid:lower()]
end
-- UCS file names begin with the CatID followed by "_" (e.g. AMBForst_Birds.wav).
function M.from_filename(filename)
  local head=tostring(filename or ''):match('^([%w]+)_')
  return head and M.lookup(head) or nil
end
function M.match(text,limit)
  local fragment=tostring(text or ''):match('!([^!%s]*)$')
  if fragment==nil then return nil end
  local q=fragment:lower()
  local ranked={}
  for _,item in ipairs(list) do
    local code=tostring(item.insert or ''):lower()
    local cat=tostring(item.cat or ''):lower()
    local sub=tostring(item.sub or ''):lower()
    local desc=tostring(item.desc or ''):lower()
    local score
    if q=='' then score=1
    elseif code:sub(1,#q)==q then score=500
    elseif cat:sub(1,#q)==q or sub:sub(1,#q)==q then score=400
    elseif code:find(q,1,true) then score=300
    elseif cat:find(q,1,true) or sub:find(q,1,true) then score=200
    elseif desc:find(q,1,true) then score=100 end
    if score then ranked[#ranked+1]={item=item,score=score} end
  end
  table.sort(ranked,function(a,b)
    if a.score~=b.score then return a.score>b.score end
    return tostring(a.item.insert)<tostring(b.item.insert)
  end)
  local out={}
  for i=1,math.min(#ranked,limit or 30) do out[#out+1]=ranked[i].item end
  return out
end
function M.insert(text,code)
  return (tostring(text):gsub('![^!%s]*$',code..' '))
end
-- Embedded popup: ImGui always renders a popup above later child windows.
-- Unlike a separate top-level Begin(), BeginPopup is tied to the search box.
M.POPUP_ID='##JKK_UCS_SEARCH_POPUP_NATIVE'
function M.dismiss(ctx)
  local r=reaper
  if r.ImGui_BeginPopup and r.ImGui_BeginPopup(ctx,M.POPUP_ID) then
    if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    r.ImGui_EndPopup(ctx)
  end
end
function M.draw(ctx,state,x,y,w)
  local r=reaper
  local options=M.match(state.query_input,32)
  if not options or #options==0 then state.ucs_popup_selected=1;return false end
  if not (r.ImGui_BeginPopup and r.ImGui_EndPopup) then return false end
  local flags=r.ImGui_WindowFlags_NoFocusOnAppearing and r.ImGui_WindowFlags_NoFocusOnAppearing() or 0
  if r.ImGui_SetNextWindowPos and x and y then r.ImGui_SetNextWindowPos(ctx,x,y+3) end
  if r.ImGui_SetNextWindowSize then r.ImGui_SetNextWindowSize(ctx,math.max(450,w or 450),math.min(355,50+math.min(9,#options)*28)) end
  local visible=r.ImGui_BeginPopup(ctx,M.POPUP_ID,flags)
  if not visible then return false end
  state.ucs_popup_selected=math.max(1,math.min(#options,state.ucs_popup_selected or 1))
  local function key(name)
    return state.search_input_active and type(r['ImGui_Key_'..name])=='function'
      and r.ImGui_IsKeyPressed and r.ImGui_IsKeyPressed(ctx,r['ImGui_Key_'..name](),false)
  end
  if key('DownArrow') then state.ucs_popup_selected=math.min(#options,state.ucs_popup_selected+1) end
  if key('UpArrow') then state.ucs_popup_selected=math.max(1,state.ucs_popup_selected-1) end
  local pick
  if key('Tab') or key('Enter') or key('KeypadEnter') then pick=options[state.ucs_popup_selected] end
  local flags=(r.ImGui_TableFlags_SizingStretchProp and r.ImGui_TableFlags_SizingStretchProp() or 0)
  if r.ImGui_BeginTable(ctx,'##JKK_UCS_Reference',4,flags) then
    local fixed=r.ImGui_TableColumnFlags_WidthFixed and r.ImGui_TableColumnFlags_WidthFixed() or 0
    local stretch=r.ImGui_TableColumnFlags_WidthStretch and r.ImGui_TableColumnFlags_WidthStretch() or 0
    r.ImGui_TableSetupColumn(ctx,'CatID',fixed,94)
    r.ImGui_TableSetupColumn(ctx,'Category',fixed,145)
    r.ImGui_TableSetupColumn(ctx,'SubCategory',fixed,155)
    r.ImGui_TableSetupColumn(ctx,'Description',stretch,1)
    if r.ImGui_TableHeadersRow then r.ImGui_TableHeadersRow(ctx) end
    for i,item in ipairs(options) do
      r.ImGui_TableNextRow(ctx)
      r.ImGui_TableSetColumnIndex(ctx,0)
      if r.ImGui_Selectable(ctx,tostring(item.insert)..'##ucs_'..i,i==state.ucs_popup_selected,0) then pick=item end
      if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) then state.ucs_popup_selected=i end
      r.ImGui_TableSetColumnIndex(ctx,1);r.ImGui_Text(ctx,tostring(item.cat or ''))
      r.ImGui_TableSetColumnIndex(ctx,2);r.ImGui_Text(ctx,tostring(item.sub or ''))
      r.ImGui_TableSetColumnIndex(ctx,3);r.ImGui_TextDisabled(ctx,tostring(item.desc or ''))
    end
    r.ImGui_EndTable(ctx)
  end
  if pick then
    state.query_input=M.insert(state.query_input,pick.insert)
    state.focus_search_first=true
    state.ucs_popup_selected=1
    if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    state.ucs_popup_requested=false
  end
  r.ImGui_EndPopup(ctx)
  return pick~=nil
end
return M
