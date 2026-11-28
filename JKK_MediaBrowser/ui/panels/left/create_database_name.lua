-- @noindex
-- Pure, case-insensitive Create Database suggestion. Read only, never edits DBs.
local M={}
function M.suggest(list)
  local taken={}
  for _,db in ipairs(list or {}) do
    local name=type(db)=='table' and (db.filename or db.title or db.name) or db
    if type(name)=='string' then
      local ext='.reaperfilelist'
      if name:lower():sub(-#ext)==ext then name=name:sub(1,#name-#ext) end
      taken[name:lower()]=true
    end
  end
  local n=1
  while n<100000 do
    local candidate=string.format('My New DB %02d',n)
    if not taken[candidate:lower()] then return candidate end
    n=n+1
  end
  return 'My New DB '..tostring(n)
end
function M.from_model(model,store)
  local all={}
  for _,entry in ipairs(model and model.available_databases or {}) do
    all[#all+1]=entry
  end
  if store and type(store.list)=='function' then
    local ok,private=pcall(store.list)
    if ok and type(private)=='table' then
      for _,entry in ipairs(private) do all[#all+1]=entry end
    end
  end
  return M.suggest(all)
end
return M
