-- @noindex
-- Cached, read-only physical folder tree. Enumerate children only when opened.
local Source=require('audio.unreal_source')
local M={}
local function key(path) return path:gsub('\\','/'):gsub('/+$',''):lower() end
local function join(path,name) return path:gsub('[/\\]+$','')..package.config:sub(1,1)..name end
local function tree(state)
  local roots=Source.roots()
  local signature=table.concat(roots,'\n')
  local t=state._unreal_folder_tree
  if not t or t.signature~=signature then
    t={signature=signature,roots={},nodes={},revision=0}
    for _,path in ipairs(roots) do
      local n={path=path,name=path:match('[^/\\]+$') or path,registered=true}
      t.roots[#t.roots+1]=n;t.nodes[key(path)]=n
    end
    state._unreal_folder_tree=t
  end
  return t
end
local function children(t,node)
  if node.children then return node.children end
  local found={}
  local r=reaper
  r.EnumerateSubdirectories(node.path,-1)
  for i=0,19999 do
    local name=r.EnumerateSubdirectories(node.path,i)
    if not name then break end
    if name~='.' and name~='..' then
      local path=join(node.path,name)
      local n=t.nodes[key(path)] or {path=path,name=name}
      t.nodes[key(path)]=n;found[#found+1]=n
    end
  end
  table.sort(found,function(a,b) return a.name:lower()<b.name:lower() end)
  node.children=found
  return found
end
function M.rows(state)
  local t=tree(state)
  local cfg=state.layout_profiles
  cfg.unreal_expanded_folders=cfg.unreal_expanded_folders or {}
  local expanded=cfg.unreal_expanded_folders
  if t.rows and t.rows_revision==t.revision then return t.rows end
  local rows={}
  local function visit(nodes,depth,ancestors,scope)
    if depth>32 then return end
    for _,node in ipairs(nodes) do
      local k=key(node.path)
      if not ancestors[k] then
        local open=expanded[k]==true
        if open then children(t,node) end
        rows[#rows+1]={node=node,depth=depth,scope=scope or node.path,expanded=open,
          has_children=node.children==nil or #node.children>0}
        if open then
          ancestors[k]=true;visit(node.children,depth+1,ancestors,scope or node.path);ancestors[k]=nil
        end
      end
    end
  end
  visit(t.roots,1,{}) -- registered folders are children of Unreal Game Project
  t.rows=rows;t.rows_revision=t.revision
  return rows
end
function M.toggle(state,path)
  local t=tree(state)
  local expanded=state.layout_profiles.unreal_expanded_folders or {}
  state.layout_profiles.unreal_expanded_folders=expanded
  local k=key(path)
  expanded[k]=not expanded[k] or nil
  t.revision=t.revision+1
  if state.save_layout_profiles then state.save_layout_profiles() end
end
function M.refresh(state,path)
  local t=tree(state)
  local target=path and key(path)
  for k,node in pairs(t.nodes) do
    if not target or k==target or k:sub(1,#target+1)==target..'/' then node.children=nil end
  end
  t.revision=t.revision+1
end
function M.count(state,model,node)
  if state._unreal_catalog_scan then return 'Reading...' end
  local items=model.unreal_items or {}
  local cache=state._unreal_folder_counts
  if not cache or cache.items~=items then
    cache={items=items,counts={}}
    for _,item in ipairs(items) do
      local path=key(item.unreal_source_path or ''):match('^(.*)/[^/]+$')
      while path and path~='' do
        cache.counts[path]=(cache.counts[path] or 0)+1
        path=path:match('^(.*)/[^/]+$')
      end
    end
    state._unreal_folder_counts=cache
  end
  return cache.counts[key(node.path)] or 0
end
return M
