-- @noindex
-- Lightweight directory-only index. Never rebuilds search results or facets.
-- Accepts parser data read after Media Explorer/DB Editor scans.
local Indexer=require('database.search.indexer')
local M={}
local function dirname(path)
  local cleaned=tostring(path or ''):gsub('[/\\]+$','')
  local result=cleaned:match('^(.*)[/\\][^/\\]+$')
  if result=='' then return cleaned:sub(1,1) end
  return result
end
local function basename(path)
  return tostring(path or ''):match('[^/\\]+$') or tostring(path or '')
end
function M.build(databases)
  local tree={roots={},by_path={}}
  local function node_for(path)
    if type(path)~='string' or path=='' then return nil end
    local key=Indexer.normalize_path(path,true)
    if tree.by_path[key] then return tree.by_path[key] end
    local parent_path=dirname(path)
    local parent=parent_path and parent_path~=path and node_for(parent_path) or nil
    local node={path=path,name=basename(path),normalized_path=key,
      parent=parent,parent_path=parent_path,children={},child_by_path={},
      items={},file_count=0}
    tree.by_path[key]=node
    if parent then
      if not parent.child_by_path[key] then
        parent.children[#parent.children+1]=node
        parent.child_by_path[key]=node
      end
    else tree.roots[#tree.roots+1]=node end
    return node
  end
  for _,db in ipairs(databases or {}) do
    for _,root in ipairs(db.paths or {}) do node_for(root) end
    for _,item in ipairs(db.items or {}) do
      local dir=dirname(item.path)
      local node=node_for(dir)
      if node then node.file_count=node.file_count+1 end
    end
  end
  for _,node in pairs(tree.by_path) do
    table.sort(node.children,function(a,b)
      return Indexer.normalize_text(a.name)<Indexer.normalize_text(b.name)
    end)
  end
  return tree
end
return M
