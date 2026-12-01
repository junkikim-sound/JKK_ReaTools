-- @noindex
-- JKK Media Browser - catalog sync for merged files (Phase 5).
--
-- A merged file that is not in the catalog cannot be searched, so every
-- successful output is appended to the library that owns its folder. The
-- SQL itself lives in ui/model/sqlite_engine.lua; this module only decides
-- WHICH library each file belongs to and reports what could not be placed.
--
-- Nothing here deletes catalog rows: in collect mode the originals stay, and
-- mode B is Phase 6.
--
-- Spec: docs/sausage_merge_spec.md section 8.

local M = {}

local function engine() return require('ui.model.sqlite_engine') end

local function folder_of(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$') or ''
end

function M.available(model)
  return model and model.engine == 'sqlite' and model.sqlite and model.sqlite.catalog and true or false
end

-- Read-only: which library each merged file would join, and which ones have
-- no home yet. Files whose folder sits outside every library root fall back
-- to the library their SOURCES came from, which is the natural place to put
-- the output folder.
function M.plan(model, results)
  local plan = { additions = {}, orphans = {}, folder = nil, library_id = nil }
  if not M.available(model) then
    plan.unavailable = 'The SQLite catalog is not open'
    return plan
  end
  local api = engine()
  for _, result in ipairs(results or {}) do
    if result.ok and result.target then
      local library = api.library_for_media_path(model, result.target)
      if library then
        plan.additions[#plan.additions + 1] = { path = result.target, library_id = library }
      else
        plan.orphans[#plan.orphans + 1] = result.target
        plan.folder = plan.folder or folder_of(result.target)
        local source = result.members and result.members[1]
        plan.library_id = plan.library_id or (source and api.library_for_media_path(model, source))
      end
    end
  end
  return plan
end

-- Index ONE finished output, called by the job right after the file is in
-- place. In replace mode it also drops the sources that really went to the
-- recycle bin: ones the bin refused stay on disk, so they stay indexed too.
-- A file with no library is marked on the result and left for the user.
function M.commit(model, result, mode)
  if not M.available(model) then return nil, 'The SQLite catalog is not open' end
  local api = engine()
  local library = api.library_for_media_path(model, result.target)
  if not library then
    local source = result.members and result.members[1]
    library = source and api.library_for_media_path(model, source) or nil
  end
  if not library then
    result.orphan = true
    return true
  end
  if mode == 'replace' then
    return api.replace_media_files(model, { library_id = library, add = result.target,
      remove = result.removed_paths or {} })
  end
  return api.add_media_files(model, { { path = result.target, library_id = library } })
end

-- Append everything that has a home. Returns how many rows were added.
function M.apply(model, plan)
  if not M.available(model) then return nil, 'The SQLite catalog is not open' end
  if #plan.additions == 0 then return 0 end
  return engine().add_media_files(model, plan.additions)
end

-- The output folder is outside every library: add it as a root of the
-- library the sources came from, then place the files.
function M.attach_folder(model, plan)
  if not M.available(model) then return nil, 'The SQLite catalog is not open' end
  if not plan.folder or not plan.library_id then
    return nil, 'No library to add the output folder to'
  end
  local ok, err = engine().add_library_root(model, plan.library_id, plan.folder)
  if not ok then return nil, err end
  local entries = {}
  for _, path in ipairs(plan.orphans) do
    entries[#entries + 1] = { path = path, library_id = plan.library_id }
  end
  return engine().add_media_files(model, entries)
end

-- One line for the window and the report.
function M.summary(plan, added)
  if plan.unavailable then return plan.unavailable end
  local parts = {}
  if added and added > 0 then parts[#parts + 1] = string.format('%d added to the database', added) end
  if #plan.orphans > 0 then
    parts[#parts + 1] = string.format('%d file(s) are outside every library folder', #plan.orphans)
  end
  if #parts == 0 then parts[#parts + 1] = 'database already up to date' end
  return table.concat(parts, ', ')
end

return M
