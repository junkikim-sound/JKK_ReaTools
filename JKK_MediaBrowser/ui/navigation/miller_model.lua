-- @noindex
-- JKK Media Browser: Miller Columns navigation model (pure Lua).
--
-- Reuses the EXISTING folder tree (model:get_folder_roots() and the Current
-- Project tree); nothing here scans files or queries the database.
-- The navigation path ("chain") is UI state: the last explicitly selected
-- folder and its ancestors. The real search scope stays in the filter
-- blocks (multi-selection), exactly as in the Side folder tree.
local M={}

function M.key(path)
  return (tostring(path or ''):gsub('\\','/'):gsub('/+$',''):lower())
end

function M.has_children(node)
  return node~=nil and (node.project_scope=='root' or #(node.children or {})>0)
end
local function has_child_rows(node) return node~=nil and #(node.children or {})>0 end

-- Top-level column items: Current Project (optional) + database roots,
-- the same virtual roots as the Side tree.
function M.forest(db_roots,project_root)
  local out={}
  if project_root then out[#out+1]=project_root end
  for _,node in ipairs(db_roots or {}) do out[#out+1]=node end
  return out
end

-- Chain of nodes from a top-level item to target_path.
-- Returns chain, found. When the target no longer exists (rescan, deletion)
-- the chain to the NEAREST VALID ANCESTOR is returned with found=false.
-- prefer_project: search the Current Project branch first (project-only
-- folder blocks); otherwise database folders win for identical paths.
function M.chain_to(forest,target_path,prefer_project)
  if target_path==nil or target_path=='' then return {},false end
  local target=M.key(target_path)
  local function matches(node)
    local k=M.key(node.path)
    if k=='' then return nil end
    if k==target then return 'exact' end
    if target:sub(1,#k+1)==k..'/' then return 'prefix' end
    return nil
  end
  local best={}
  local function walk(nodes,chain)
    for _,node in ipairs(nodes or {}) do
      local m=matches(node)
      if m then
        chain[#chain+1]=node
        if m=='exact' then return true end
        if #chain>#best then best={table.unpack(chain)} end
        if walk(node.children,chain) then return true end
        chain[#chain]=nil
      end
    end
    -- Virtual roots (Current Project, external folders) do not share a
    -- prefix with their children's real disk paths.
    for _,node in ipairs(nodes or {}) do
      if node.project_scope=='root' or node.project_scope=='external' then
        chain[#chain+1]=node
        if walk(node.children,chain) then return true end
        chain[#chain]=nil
      end
    end
    return false
  end
  local ordered=forest or {}
  if not prefer_project then
    -- Database roots first; the project branch only if nothing matched.
    local db,project={},{}
    for _,node in ipairs(ordered) do
      if node.project_scope then project[#project+1]=node else db[#db+1]=node end
    end
    local chain={}
    if walk(db,chain) then return chain,true end
    local db_best=best
    best={}
    chain={}
    if walk(project,chain) then return chain,true end
    if #db_best>=#best then return db_best,false end
    return best,false
  end
  -- Project-only block: the Current Project branch first, then the rest.
  local project,db={},{}
  for _,node in ipairs(ordered) do
    if node.project_scope then project[#project+1]=node else db[#db+1]=node end
  end
  local chain={}
  if walk(project,chain) then return chain,true end
  local project_best=best
  best={}
  chain={}
  if walk(db,chain) then return chain,true end
  if #project_best>=#best then return project_best,false end
  return best,false
end

-- Columns for a chain: column 1 = forest; column i+1 = children of chain[i].
-- The last chain node adds a column only when it actually has sub-folders
-- (no empty column for a leaf folder).
function M.columns(forest,chain)
  local cols={{parent=nil,items=forest or {},selected=chain[1]}}
  for i,node in ipairs(chain or {}) do
    if i<#chain or has_child_rows(node) then
      cols[#cols+1]={parent=node,items=node.children or {},selected=chain[i+1]}
    end
  end
  return cols
end

function M.index_of(items,node)
  if not node then return nil end
  for i,item in ipairs(items or {}) do if item==node then return i end end
  local k=M.key(node.path)
  for i,item in ipairs(items or {}) do if M.key(item.path)==k then return i end end
  return nil
end

-- Paths between two siblings of one column (Shift+click).
function M.range(items,anchor_path,path)
  local a,b
  local ak,pk=M.key(anchor_path),M.key(path)
  for i,item in ipairs(items or {}) do
    local k=M.key(item.path)
    if k==ak then a=i end
    if k==pk then b=i end
  end
  if not a or not b then return {path} end
  local out={}
  for i=math.min(a,b),math.max(a,b) do out[#out+1]=items[i].path end
  return out
end

-- Keyboard move. Returns the node to select, or nil.
function M.key_move(forest,chain,dir)
  chain=chain or {}
  local n=#chain
  if n==0 then
    if dir=='down' or dir=='right' then return (forest or {})[1] end
    return nil
  end
  local node=chain[n]
  local siblings=n==1 and forest or (chain[n-1].children or {})
  if dir=='up' or dir=='down' then
    local i=M.index_of(siblings,node)
    if not i then return nil end
    local j=i+(dir=='up' and -1 or 1)
    return siblings[j]
  elseif dir=='left' then
    return chain[n-1]
  elseif dir=='right' then
    return (node.children or {})[1]
  end
  return nil
end
return M
