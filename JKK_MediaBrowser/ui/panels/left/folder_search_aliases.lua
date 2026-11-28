-- @noindex
-- @ Folder Finder: users only maintain aliases; names/paths always come from
-- the current MediaDB directory tree. Never writes to MediaDB or the disk tree.
local M={}
local MAX_CSV_BYTES=64*1024*1024
local MAX_ROWS=250000
local function trim(x) return tostring(x or ''):match('^%s*(.-)%s*$') end
function M.path_key(path)
  return tostring(path or ''):gsub('\\','/'):gsub('/+$',''):lower()
end
local function label_key(label) return trim(label):lower() end
function M.ensure(cfg)
  cfg=cfg or {}
  if type(cfg.folder_search_aliases)~='table' then cfg.folder_search_aliases={} end
  return cfg.folder_search_aliases
end
function M.get(cfg,path)
  local value=M.ensure(cfg)[M.path_key(path)]
  return type(value)=='string' and value or ''
end
function M.validate_alias(value)
  local alias=trim(value)
  if #alias>120 then return nil,'Shortcut is longer than 120 bytes' end
  if alias:find('[%c]') then return nil,'Shortcut must be a single line' end
  return alias
end
local function persist(state,map)
  local cfg=state.layout_profiles
  local previous=cfg.folder_search_aliases
  cfg.folder_search_aliases=map
  local ok,success,err=pcall(state.save_layout_profiles)
  if not ok or not success then
    cfg.folder_search_aliases=previous
    return nil,'Could not save folder shortcuts: '..tostring(err or success)
  end
  state.folder_search_alias_revision=(state.folder_search_alias_revision or 0)+1
  state._folder_search_alias_matches=nil
  return true
end
function M.set(state,path,value)
  local alias,err=M.validate_alias(value)
  if not alias then return nil,err end
  local key=M.path_key(path)
  if key=='' then return nil,'Folder path is empty' end
  local old=M.ensure(state.layout_profiles)
  if (old[key] or '')==alias then return true end
  local map={}
  for k,v in pairs(old) do map[k]=v end
  map[key]=alias~='' and alias or nil
  return persist(state,map)
end
function M.folders(state,model)
  local roots=type(model.get_folder_roots)=='function' and model:get_folder_roots() or {}
  local cache=state._folder_search_alias_folders
  if cache and cache.roots==roots then return cache.items end
  local items,seen,stack={},{},{}
  for i=#roots,1,-1 do stack[#stack+1]=roots[i] end
  while #stack>0 do
    local node=table.remove(stack)
    if node and type(node.path)=='string' and node.path~='' then
      local key=M.path_key(node.path)
      if not seen[key] then
        seen[key]=true
        items[#items+1]={label=tostring(node.name or node.path:match('[^/\\]+$') or node.path),path=node.path,key=key}
      end
      for i=#(node.children or {}),1,-1 do stack[#stack+1]=node.children[i] end
    end
  end
  table.sort(items,function(a,b)
    if a.key==b.key then return a.label<b.label end
    return a.key<b.key
  end)
  state._folder_search_alias_folders={roots=roots,items=items}
  state._folder_search_alias_matches=nil
  return items
end
function M.fragment(text)
  -- @ is a dedicated mode only when it starts the search field. Spaces are
  -- allowed to search phrases in folder names and paths.
  return tostring(text or ''):match('^%s*@%s*(.-)%s*$')
end
function M.match(state,model,text)
  local term=M.fragment(text)
  if term==nil then return nil end
  local folders=M.folders(state,model)
  local cfg=state.layout_profiles
  local aliases=M.ensure(cfg)
  local only=state.folder_search_aliases_only==true
  local rev=state.folder_search_alias_revision or 0
  local cached=state._folder_search_alias_matches
  if cached and cached.folders==folders and cached.query==term and
      cached.only==only and cached.rev==rev then return cached.items end
  local q=term:lower()
  local matches={}
  for _,folder in ipairs(folders) do
    local alias=aliases[folder.key] or ''
    if (not only or alias~='') then
      local label=folder.label:lower()
      local path=folder.key
      local ali=alias:lower()
      local score
      if q=='' then score=1
      elseif ali~='' and ali:sub(1,#q)==q then score=500
      elseif label:sub(1,#q)==q then score=400
      elseif ali~='' and ali:find(q,1,true) then score=300
      elseif label:find(q,1,true) then score=200
      elseif path:find(q,1,true) then score=100 end
      if score then matches[#matches+1]={label=folder.label,path=folder.path,alias=alias,key=folder.key,score=score} end
    end
  end
  -- Always prioritize user-registered shortcuts, even for an empty '@'
  -- query. Within each group keep relevance ranking and stable path order.
  table.sort(matches,function(a,b)
    local named_a=a.alias~=''
    local named_b=b.alias~=''
    if named_a~=named_b then return named_a end
    if a.score~=b.score then return a.score>b.score end
    return a.key<b.key
  end)
  state._folder_search_alias_matches={folders=folders,query=term,only=only,rev=rev,items=matches}
  return matches
end
local function quote(value)
  local str=tostring(value or '')
  return '"'..str:gsub('"','""')..'"'
end
function M.to_csv(folders,cfg)
  local result={'\239\187\191label,path,alias\r\n'} -- UTF-8 BOM for Excel
  for _,entry in ipairs(folders) do
    result[#result+1]=quote(entry.label)..','..quote(entry.path)..','..quote(M.get(cfg,entry.path))..'\r\n'
  end
  return table.concat(result)
end
-- RFC 4180-ish parser: quoted commas, double quotes and multiline cells.
-- On invalid input, never mutate the dictionary.
function M.parse_csv(content)
  if type(content)~='string' then return nil,'Invalid CSV content' end
  if #content>MAX_CSV_BYTES then return nil,'CSV exceeds 64 MiB' end
  content=content:gsub('^\239\187\191','')
  local rows,row,field={}, {}, {}
  local i,n=1,#content
  local quoted=false
  local after_quote=false
  local function end_field()
    row[#row+1]=table.concat(field);field={};after_quote=false
  end
  local function end_row()
    end_field()
    rows[#rows+1]=row
    if #rows>MAX_ROWS then return nil,'CSV exceeds maximum row count' end
    row={}
    return true
  end
  while i<=n do
    local ch=content:sub(i,i)
    if quoted then
      if ch=='"' then
        if content:sub(i+1,i+1)=='"' then field[#field+1]='"';i=i+1
        else quoted=false;after_quote=true end
      else field[#field+1]=ch end
    elseif after_quote then
      if ch==',' then end_field()
      elseif ch=='\r' or ch=='\n' then
        local ok,err=end_row();if not ok then return nil,err end
        if ch=='\r' and content:sub(i+1,i+1)=='\n' then i=i+1 end
      elseif ch~=' ' and ch~='\t' then return nil,'Unexpected text after closing quote' end
    elseif ch=='"' then
      if #field>0 then return nil,'Unexpected quote in CSV field' end
      quoted=true
    elseif ch==',' then end_field()
    elseif ch=='\r' or ch=='\n' then
      local ok,err=end_row();if not ok then return nil,err end
      if ch=='\r' and content:sub(i+1,i+1)=='\n' then i=i+1 end
    else field[#field+1]=ch end
    i=i+1
  end
  if quoted then return nil,'Unclosed quoted CSV field' end
  if #field>0 or #row>0 or after_quote then
    local ok,err=end_row();if not ok then return nil,err end
  end
  if #rows==0 or #rows[1]~=3 or
      trim(rows[1][1]):lower()~='label' or trim(rows[1][2]):lower()~='path' or
      trim(rows[1][3]):lower()~='alias' then
    return nil,'Header must be: label,path,alias'
  end
  return rows
end
function M.import_content(state,model,content)
  local rows,err=M.parse_csv(content)
  if not rows then return nil,err end
  local found={}
  for _,folder in ipairs(M.folders(state,model)) do found[folder.key]=folder end
  local old=M.ensure(state.layout_profiles)
  local updated={}
  for k,v in pairs(old) do updated[k]=v end
  local report={total=#rows-1,updated=0,unchanged=0,blank=0,missing=0,invalid=0,duplicate=0}
  local encountered={}
  for i=2,#rows do
    local row=rows[i]
    if #row~=3 then report.invalid=report.invalid+1
    else
      local key=M.path_key(trim(row[2]))
      local folder=found[key]
      if not folder or label_key(folder.label)~=label_key(row[1]) then
        report.missing=report.missing+1
      elseif encountered[key] then
        report.duplicate=report.duplicate+1
      else
        local alias=M.validate_alias(row[3])
        if not alias then report.invalid=report.invalid+1
        elseif alias=='' then report.blank=report.blank+1
        else
          encountered[key]=true
          if alias==updated[key] then report.unchanged=report.unchanged+1
          else updated[key]=alias;report.updated=report.updated+1 end
        end
      end
    end
  end
  if report.updated>0 then
    local saved,save_err=persist(state,updated)
    if not saved then return nil,save_err end
  end
  return report
end
function M.import_file(state,model,path)
  local file,err=io.open(path,'rb')
  if not file then return nil,'Cannot read CSV: '..tostring(err) end
  local size=file:seek('end') or 0
  if size>MAX_CSV_BYTES then file:close();return nil,'CSV exceeds 64 MiB' end
  file:seek('set',0)
  local content=file:read('*a')
  file:close()
  return M.import_content(state,model,content)
end
function M.export_file(state,model,path)
  local rows=M.folders(state,model)
  local csv=M.to_csv(rows,state.layout_profiles)
  local f,err=io.open(path,'wb')
  if not f then return nil,'Cannot write CSV: '..tostring(err) end
  local ok,why=f:write(csv)
  f:close()
  if not ok then return nil,'CSV export failed: '..tostring(why) end
  return #rows
end
local function default_path(state)
  local dir=state.user_data_dir or (reaper and reaper.GetResourcePath and reaper.GetResourcePath()) or '.'
  local sep=(package.config and package.config:sub(1,1)) or '/'
  return tostring(dir):gsub('[/\\]+$','')..sep..'folder_search_aliases.csv'
end
function M.dialog(state,mode)
  local r=reaper
  local default=default_path(state)
  if mode=='import' and type(r.GetUserFileNameForRead)=='function' then
    local accepted,path=r.GetUserFileNameForRead(default,'Import Folder Shortcuts CSV','.csv')
    return accepted and path or nil
  end
  if mode=='export' and type(r.JS_Dialog_BrowseForSaveFile)=='function' then
    local dir=default:match('^(.*)[/\\][^/\\]+$') or '.'
    local ok,accepted,path=pcall(r.JS_Dialog_BrowseForSaveFile,
      'Export Folder Shortcuts CSV',dir,'folder_search_aliases.csv','CSV files (*.csv)\0*.csv\0')
    if ok then return accepted and path or nil end
  end
  if type(r.GetUserInputs)=='function' then
    local title=mode=='import' and 'Import Folder Shortcuts CSV' or 'Export Folder Shortcuts CSV'
    local accepted,path=r.GetUserInputs(title,1,'CSV file path,extrawidth=400',default)
    return accepted and path or nil
  end
  return nil
end
function M.run_csv_action(state,model,mode)
  local path=M.dialog(state,mode)
  if not path or trim(path)=='' then return end
  if mode=='export' then
    if path:lower():sub(-4)~='.csv' then path=path..'.csv' end
    local old=io.open(path,'rb')
    if old then
      old:close()
      if reaper and type(reaper.ShowMessageBox)=='function' and
        reaper.ShowMessageBox('Overwrite existing CSV?\n'..path,'Folder Shortcuts CSV',4)~=6 then return end
    end
    local rows,err=M.export_file(state,model,path)
    state.notice=err or ('Exported '..rows..' folders to CSV: '..path)
    state.folder_finder_feedback=state.notice
  else
    local summary,err=M.import_file(state,model,path)
    state.notice=err or string.format('Folder aliases imported: %d updated, %d unchanged, %d blank, %d missing, %d invalid, %d duplicates.',
      summary.updated,summary.unchanged,summary.blank,summary.missing,summary.invalid,summary.duplicate)
    state.folder_finder_feedback=state.notice
  end
end
return M
