-- @noindex
-- JKK Media Browser - sausage batch runner (Phase 3).
--
-- Turns the groups the engine proposed into files on disk: resolves output
-- names, drives sausage/writer.lua one budget at a time, records what
-- happened and writes a report.
--
-- Phase 3 only implements mode A (collect into a folder). Mode B (replace the
-- originals) stays locked behind allow_replace until Phase 6, because nothing
-- here deletes anything yet.
--
-- Spec: docs/sausage_merge_spec.md sections 5 and 9.

local Writer = require('sausage.writer')
local Naming = require('sausage.naming')
local Trash = require('sausage.trash')
local WavWriter = require('database.metadata.wav_writer')

local M = {}

M.COLLECT = 'collect'
M.REPLACE = 'replace'

M.CONFLICT_KEYS = {
  'IXML:USER:DESCRIPTION', 'IXML:USER:CATEGORY', 'IXML:USER:SUBCATEGORY',
  'IXML:USER:LIBRARY', 'IXML:USER:TRACKTITLE', 'BWF:Description',
}

M.DEFAULTS = {
  mode              = M.COLLECT,
  output_dir        = nil,     -- required for 'collect'
  naming            = nil,     -- overrides passed to sausage/naming.lua
  writer            = nil,     -- overrides passed to sausage/writer.lua
  report_conflicts  = true,    -- list metadata that differed between members
  allow_replace     = false,   -- mode B needs an explicit yes from the caller
  free_bytes        = nil,     -- caller may supply the free space it knows of
  mkdir             = nil,     -- injectable for tests
  excluded          = nil,     -- grouping leftovers, for the report only
  commit            = nil,     -- function(result) -> ok, err: index one output
  trash             = nil,     -- injectable recycle bin for tests
}

local function fail(message) return nil, message end
local function basename(path) return tostring(path):match('[^/\\]+$') or tostring(path) end

local function exists(path)
  local file = io.open(path, 'rb')
  if file then file:close() return true end
  return false
end

local function file_size(path)
  local file = io.open(path, 'rb')
  if not file then return 0 end
  local size = file:seek('end') or 0
  file:close()
  return size
end

local function ensure_directory(path, mkdir)
  if mkdir then return mkdir(path) end
  if reaper and type(reaper.RecursiveCreateDirectory) == 'function' then
    reaper.RecursiveCreateDirectory(path, 0)
    return true
  end
  local command
  if package.config:sub(1, 1) == '\\' then
    command = 'mkdir "' .. path:gsub('/', '\\') .. '" 2>nul'
  else
    command = 'mkdir -p "' .. path .. '"'
  end
  os.execute(command)
  return true
end

-- A directory is 'there' when a probe file can be created inside it.
local function directory_writable(path)
  local probe = path .. '/.jkk_sausage_probe'
  local file = io.open(probe, 'wb')
  if not file then return false end
  file:close()
  os.remove(probe)
  return true
end

----------------------------------------------------------------------
-- planning
----------------------------------------------------------------------

local function options_for(overrides)
  local merged = {}
  for key, value in pairs(M.DEFAULTS) do merged[key] = value end
  for key, value in pairs(overrides or {}) do merged[key] = value end
  return merged
end

-- Never overwrite: '<name>.wav' becomes '<name>_s.wav', then '_s2' and so on.
local function unique_target(folder, name, used)
  local stem, extension = name:match('^(.*)(%.[^%.]*)$')
  stem, extension = stem or name, extension or ''
  local candidate, attempt = name, 0
  while used[candidate:lower()] or exists(folder .. '/' .. candidate) do
    attempt = attempt + 1
    candidate = stem .. '_s' .. (attempt > 1 and tostring(attempt) or '') .. extension
    if attempt > 999 then return nil end
  end
  used[candidate:lower()] = true
  return candidate
end

function M.begin(groups, overrides)
  if type(groups) ~= 'table' then return fail('No groups to merge') end
  local options = options_for(overrides)

  -- Mode B removes the originals, so it never runs by accident: the caller
  -- has to say so after the user confirmed it.
  if options.mode == M.REPLACE and not options.allow_replace then
    return fail('Replace mode needs allow_replace')
  end
  if options.mode == M.REPLACE and not (options.trash or Trash).available() then
    return fail('This system has no recycle bin, and originals are never deleted permanently')
  end
  if options.mode ~= M.COLLECT and options.mode ~= M.REPLACE then
    return fail('Unknown mode: ' .. tostring(options.mode))
  end
  if options.mode == M.COLLECT then
    if type(options.output_dir) ~= 'string' or options.output_dir == '' then
      return fail('Collect mode needs an output folder')
    end
    options.output_dir = options.output_dir:gsub('[/\\]+$', ''):gsub('\\', '/')
    ensure_directory(options.output_dir, options.mkdir)
    if not directory_writable(options.output_dir) then
      return fail('Cannot write to ' .. options.output_dir)
    end
  end

  local tasks, used, bytes = {}, {}, 0
  for _, group in ipairs(groups) do
    local parts = group.parts or { group.members }
    -- A name the user typed in the review window wins over the generated one,
    -- but only when the group is a single file (parts need their own numbers).
    local names
    if group.custom_name and group.custom_name ~= '' and #parts == 1 then
      local typed = group.custom_name
      if not typed:lower():match('%.wav$') then typed = typed .. '.wav' end
      names = { basename(typed) }
    else
      names = Naming.for_group(group, options.naming)
    end
    for index, members in ipairs(parts) do
      local folder = options.mode == M.COLLECT and options.output_dir
        or (members[1].path:match('^(.*)[/\\][^/\\]+$') or '.')
      local name = unique_target(folder, names[index], used)
      if not name then return fail('Cannot find a free name for ' .. names[index]) end
      local paths, size = {}, 0
      for position, member in ipairs(members) do
        paths[position] = member.path
        size = size + file_size(member.path)
      end
      bytes = bytes + size
      tasks[#tasks + 1] = {
        group = group, members = members, paths = paths,
        name = name, target = folder .. '/' .. name,
        -- The name we wanted before collision handling. In replace mode the
        -- file that blocked it is usually a source, so once the sources are
        -- gone the output can take the name it should have had.
        ideal = names[index], folder = folder,
        part = index, parts = #parts, bytes = size,
      }
    end
  end

  if #tasks == 0 then return fail('Nothing to merge') end
  if options.free_bytes and options.free_bytes < bytes then
    return fail(string.format('Not enough free space: %d bytes needed, %d available',
      bytes, options.free_bytes))
  end

  return {
    options = options, tasks = tasks, index = 1, current = nil,
    written = 0, total = bytes, results = {}, started = os.time(),
    clock = os.clock(),
  }
end

----------------------------------------------------------------------
-- metadata differences, for the report only
----------------------------------------------------------------------

local function metadata_conflicts(task)
  local first = WavWriter.read(task.paths[1], M.CONFLICT_KEYS)
  if not first then return {} end
  local differing, seen = {}, {}
  for index = 2, #task.paths do
    local other = WavWriter.read(task.paths[index], M.CONFLICT_KEYS) or {}
    for _, key in ipairs(M.CONFLICT_KEYS) do
      if (first[key] or '') ~= (other[key] or '') and not seen[key] then
        seen[key] = true
        differing[#differing + 1] = key
      end
    end
  end
  return differing
end

----------------------------------------------------------------------
-- running
----------------------------------------------------------------------

function M.progress(job)
  if not job or job.total == 0 then return 0 end
  local done = job.written
  if job.current then done = done + Writer.progress(job.current) * job.tasks[job.index].bytes end
  return math.min(1, done / job.total)
end

function M.status(job)
  if not job then return '' end
  local task = job.tasks[job.index]
  if job.done then
    return string.format('%d of %d file(s) written', M.counts(job))
  end
  return string.format('%d/%d  %s', job.index, #job.tasks, task and task.name or '')
end

function M.counts(job)
  local made, failed = 0, 0
  for _, result in ipairs(job.results) do
    if result.ok then made = made + 1 else failed = failed + 1 end
  end
  return made, #job.tasks, failed
end

function M.cancel(job)
  if not job or job.done then return end
  if job.current then Writer.cancel(job.current); job.current = nil end
  job.cancelled = true
  job.elapsed = os.clock() - job.clock
end

local function record(job, task, ok, err, conflicts)
  job.results[#job.results + 1] = {
    ok = ok and true or false, name = task.name, target = task.target,
    members = task.paths, count = #task.paths, part = task.part, parts = task.parts,
    warnings = task.group.warnings, conflicts = conflicts, error = err,
  }
end

-- After the output file exists: in replace mode the originals go to the
-- recycle bin, the output takes the name they were blocking, and only then
-- is the catalog told. The order matters -- if the recycle bin refuses, the
-- sources are still there and must stay indexed.
local function finish_task(job, task, result)
  local options = job.options
  if options.mode == M.REPLACE then
    local bin = options.trash or Trash
    local removed, failures = bin.send(task.paths)
    result.removed = removed
    result.trash_failures = failures
    result.removed_paths = {}
    for _, path in ipairs(task.paths) do
      if not exists(path) then result.removed_paths[#result.removed_paths + 1] = path end
    end
    if task.ideal and task.name ~= task.ideal then
      local wanted = task.folder .. '/' .. task.ideal
      if not exists(wanted) and os.rename(result.target, wanted) then
        task.name, task.target = task.ideal, wanted
        result.name, result.target = task.ideal, wanted
      end
    end
  end
  if options.commit then
    local ok, why = options.commit(result)
    result.committed = ok and true or false
    if not ok and why then result.commit_error = tostring(why) end
  end
end

-- nil while there is more to do, true when the whole batch is finished.
-- A failing group is recorded and the batch carries on.
function M.step(job, budget)
  if not job then return fail('No job') end
  if job.cancelled then return fail('Job was cancelled') end
  if job.done then return true end

  local task = job.tasks[job.index]
  if not task then
    job.done = true
    job.elapsed = os.clock() - job.clock
    return true
  end

  if not job.current then
    local writer_options = {}
    for key, value in pairs(job.options.writer or {}) do writer_options[key] = value end
    writer_options.count = #task.paths
    writer_options.part = task.part
    writer_options.parts = task.parts
    writer_options.output_name = task.name
    local started, err = Writer.begin(task.paths, task.target, writer_options)
    if not started then
      record(job, task, false, err)
      job.written = job.written + task.bytes
      job.index = job.index + 1
      return nil
    end
    job.current = started
    return nil
  end

  -- Writer.step returns (true, published path) when it finishes and
  -- (nil, reason) when it fails, so the success case is tested first.
  local done, detail = Writer.step(job.current, budget)
  if done then
    local conflicts = job.options.report_conflicts and metadata_conflicts(task) or nil
    record(job, task, true, nil, conflicts)
    finish_task(job, task, job.results[#job.results])
  elseif detail then
    record(job, task, false, detail)
  else
    return nil
  end
  job.current = nil
  job.written = job.written + task.bytes
  job.index = job.index + 1
  return nil
end

function M.run(groups, overrides)
  local job, err = M.begin(groups, overrides)
  if not job then return nil, err end
  while true do
    local done, why = M.step(job)
    if done then return job end
    if why then return nil, why end
  end
end

----------------------------------------------------------------------
-- report (spec 9)
----------------------------------------------------------------------

function M.report(job)
  if not job then return '' end
  local made, total, failed = M.counts(job)
  -- Built by appending: a nil in a table constructor would leave a hole and
  -- make # (and table.concat) unreliable.
  local lines = {}
  local function add(text) lines[#lines + 1] = text end
  add('JKK Media Browser - variation merge report')
  add(os.date('%Y-%m-%d %H:%M:%S', job.started))
  add('mode: ' .. tostring(job.options.mode))
  if job.options.output_dir then add('output: ' .. job.options.output_dir) end
  add(string.format('%d of %d output file(s) written, %d failed, %.1f s',
    made, total, failed, job.elapsed or 0))
  if job.cancelled then add('CANCELLED BY USER') end
  add('')

  for _, result in ipairs(job.results) do
    lines[#lines + 1] = string.format('%s  %s%s',
      result.ok and '[ok]' or '[FAILED]', result.name,
      result.parts > 1 and string.format('  (part %d of %d)', result.part, result.parts) or '')
    if result.error then lines[#lines + 1] = '    error: ' .. tostring(result.error) end
    if result.removed then
      lines[#lines + 1] = string.format('    %d original(s) moved to the recycle bin', result.removed)
    end
    for _, failure in ipairs(result.trash_failures or {}) do
      lines[#lines + 1] = string.format('    KEPT %s (%s)', basename(failure.path), failure.reason)
    end
    if result.commit_error then
      lines[#lines + 1] = '    database: ' .. result.commit_error
    end
    if result.warnings and #result.warnings > 0 then
      lines[#lines + 1] = '    warnings: ' .. table.concat(result.warnings, ', ')
    end
    if result.conflicts and #result.conflicts > 0 then
      lines[#lines + 1] = '    metadata dropped from members 2+: '
        .. table.concat(result.conflicts, ', ')
    end
    for index, path in ipairs(result.members) do
      lines[#lines + 1] = string.format('    %2d. %s', index, basename(path))
    end
    lines[#lines + 1] = ''
  end

  local excluded = job.options.excluded
  if excluded and #excluded > 0 then
    lines[#lines + 1] = string.format('%d file(s) left out of every group:', #excluded)
    local counts = {}
    for _, entry in ipairs(excluded) do
      counts[entry.reason] = (counts[entry.reason] or 0) + 1
    end
    for reason, count in pairs(counts) do
      lines[#lines + 1] = string.format('    %-14s %d', reason, count)
    end
    lines[#lines + 1] = ''
    for _, entry in ipairs(excluded) do
      lines[#lines + 1] = string.format('    %-14s %s', entry.reason,
        basename(entry.item and entry.item.path or entry.path or '?'))
    end
  end

  return table.concat(lines, '\n')
end

function M.write_report(job, path)
  local file, err = io.open(path, 'wb')
  if not file then return fail('Cannot write report: ' .. tostring(err)) end
  file:write((M.report(job):gsub('\n', '\r\n')))
  file:close()
  return path
end

return M
