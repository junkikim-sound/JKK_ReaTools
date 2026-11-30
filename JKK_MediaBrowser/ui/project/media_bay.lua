-- @noindex
local M={}
local SHOW_BAY=41157 -- View: Show project bay window

function M.saved_sources(filename)
  local file=filename and filename~='' and io.open(filename,'rb')
  if not file then return {} end
  local sources,in_bay,depth={},false,0
  for line in file:lines() do
    local body=line:match('^%s*(.-)%s*$')
    if body=='>' then
      if in_bay and depth==2 then break end
      depth=depth-1
    elseif body:sub(1,1)=='<' then
      if depth==1 and body:match('^<PROJBAY%f[%W]') then in_bay=true end
      depth=depth+1
    elseif in_bay and depth==2 then
      local fields=body:match('^ITEM%s+1%s+(.+)$')
      if fields then
        local quote=fields:sub(1,1)
        local path
        if quote=='"' or quote=="'" or quote=='`' then
          local last=fields:find(quote,2,true)
          path=last and fields:sub(2,last-1)
        else
          path=fields:match('^%S+')
        end
        if path then sources[#sources+1]=path end
      end
    end
  end
  file:close()
  return sources
end

local function localized(r,text,section)
  return r.LocalizeString and r.LocalizeString(text,section,0) or text
end

local function source_list(r,open)
  for _,api in ipairs({'JS_Window_ListFind','JS_Window_GetParent','JS_Window_FindChildByID','JS_Window_GetTitle',
      'JS_Window_ListAllChild','JS_Window_HandleFromAddress','JS_Window_GetLong',
      'JS_Window_IsVisible','JS_Window_GetClassName','JS_ListView_GetItemCount',
      'JS_ListView_GetItemText','JS_ListView_GetHeader','JS_Header_GetItemCount'}) do
    if not r[api] then return nil,'js_ReaScriptAPI is required to read the current Project Bay' end
  end
  local title=localized(r,'Project Bay','DLG_456')
  local function find_bay()
    local main=r.GetMainHwnd()
    local _,matches=r.JS_Window_ListFind(title,true)
    for address in (matches or ''):gmatch('[^,]+') do
      local candidate=r.JS_Window_HandleFromAddress(address)
      local owner=candidate
      for _=1,16 do
        if not owner then break end
        if owner==main then return candidate end
        owner=r.JS_Window_GetParent(owner)
      end
    end
  end
  local bay=find_bay()
  if open and (not bay or not r.JS_Window_IsVisible(bay)) then
    r.Main_OnCommand(SHOW_BAY,0)
    bay=find_bay()
  end
  if not bay or not r.JS_Window_IsVisible(bay) then return nil,'Open the current Project Bay on the Source Media tab and retry' end
  local project_button=r.JS_Window_FindChildByID(bay,1542)
  local filter=r.JS_Window_FindChildByID(bay,1324)
  if not project_button or r.JS_Window_GetTitle(project_button)~=localized(r,'(current project)','DLG_456')
      or not filter or r.JS_Window_GetTitle(filter)~='' then
    return nil,'Select (current project) and clear the Project Bay filter, then retry'
  end
  local _,children=r.JS_Window_ListAllChild(bay)
  for address in (children or ''):gmatch('[^,]+') do
    local list=r.JS_Window_HandleFromAddress(address)
    if list and r.JS_Window_IsVisible(list) and r.JS_Window_GetLong(list,'ID')==1071 and
        r.JS_Window_GetClassName(list)=='SysListView32' then
      local header=r.JS_ListView_GetHeader(list)
      if header and r.JS_Header_GetItemCount(header)==11 then return list end
    end
  end
  return nil,'Select the Source Media tab in the current Project Bay, then retry'
end

function M.open(r)
  local list,err=source_list(r,true)
  return list~=nil,err
end

function M.state(r)
  local list=source_list(r,false)
  if list then return tostring(list)..':'..r.JS_ListView_GetItemCount(list) end
end

function M.live_sources(r)
  local list,err=source_list(r,false)
  if not list then return nil,err end
  local paths={}
  for row=0,r.JS_ListView_GetItemCount(list)-1 do
    local path=r.JS_ListView_GetItemText(list,row,9)
    if path and path~='' then paths[#paths+1]=path end
  end
  return paths
end

function M.remove(r,paths,key)
  local list,err=source_list(r,false)
  if not list then return nil,err end
  if not (r.JS_ListView_SetItemState and r.JS_ListView_ListAllSelItems and r.JS_WindowMessage_Send) then
    return nil,'js_ReaScriptAPI does not support Project Bay selection'
  end
  local wanted,rows,selected_before={},{},{}
  for _,path in ipairs(paths) do wanted[key(path)]=true end
  local count=r.JS_ListView_GetItemCount(list)
  local _,selection=r.JS_ListView_ListAllSelItems(list)
  for index in (selection or ''):gmatch('%d+') do selected_before[#selected_before+1]=tonumber(index) end
  for row=0,count-1 do
    local path=r.JS_ListView_GetItemText(list,row,9)
    local status=r.JS_ListView_GetItemText(list,row,1)
    local normalized=path and key(path)
    if normalized and wanted[normalized] and status==localized(r,'inactive','projbay') then
      rows[#rows+1]=row
      wanted[normalized]=nil
    end
  end
  if next(wanted) then return nil,'Some selected sources are no longer inactive in the current Project Bay' end
  for _,row in ipairs(selected_before) do r.JS_ListView_SetItemState(list,row,0,3) end
  for _,row in ipairs(rows) do r.JS_ListView_SetItemState(list,row,2,2) end
  local selected,indices=r.JS_ListView_ListAllSelItems(list)
  local expected={}
  for _,row in ipairs(rows) do expected[row]=true end
  for row in (indices or ''):gmatch('%d+') do expected[tonumber(row)]=nil end
  if selected~=#rows or next(expected) then
    for _,row in ipairs(rows) do r.JS_ListView_SetItemState(list,row,0,3) end
    for _,row in ipairs(selected_before) do r.JS_ListView_SetItemState(list,row,2,2) end
    return nil,'Could not select exactly the requested Project Bay sources'
  end
  r.JS_WindowMessage_Send(list,'WM_KEYDOWN',46,0,0,0) -- Delete in Source Media removes inactive entries.
  return #rows
end

return M
