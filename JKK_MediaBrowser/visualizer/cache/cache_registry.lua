-- @noindex
-- JKK spectrogram cache registry, phase 1.
-- Tracks successful JKKSP02 cache loads/saves/removals without scanning media
-- folders or changing source audio / REAPER .reapeaks / .ReaperFileList.
-- REAPER Lua has no built-in SQLite binding. This append-only journal is an
-- intentionally dependency-free, recoverable staging format. It is NOT SQLite.
-- The browser never reads this journal; only the opt-in inspector does.
local Paths=require('storage.paths')
local M = {}
M.VERSION = '1.0.0'
local HEADER = 'JKK-CACHE-REGISTRY-v1\n'
local pending, count, session_hits = {}, 0, {}
local registered_exit = false
local saved_revision, newest_saved = 0, nil
function M.save_revision() return saved_revision end
function M.latest_saved() return newest_saved end

-- Preserve an existing, validated journal during the one-time move.  If the
-- move fails (locked file, permissions, different volume), keep using the old
-- journal; never silently start an empty new registry and lose LRU history.
local resolved_path
local function registry_path()
  if resolved_path then return resolved_path end
  local dest=Paths.file('registry','cache_registry_v1.tsv',true)
  local legacy=Paths.legacy_registry()
  if not dest then return legacy end
  local function exists(p)
    if not p then return false end
    local f=io.open(p,'rb');if not f then return false end
    f:close();return true
  end
  if not exists(dest) and exists(legacy) then
    local moved=os.rename(legacy,dest)
    if not moved then
      -- Do not rewrite the append-only journal unless the move was verified.
      return legacy
    end
    -- Move only named registry safety snapshots, not unrelated REAPER files.
    local r=rawget(_G,'reaper')
    local old_dir=legacy:match('^(.*)[/\\][^/\\]+$')
    local new_dir=dest:match('^(.*)[/\\][^/\\]+$')
    if r and type(r.EnumerateFiles)=='function' and old_dir and new_dir then
      local names={}
      for i=0,9999 do
        local name=r.EnumerateFiles(old_dir,i)
        if not name then break end
        if name:match('^cache_registry_v1%.tsv%.backup_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d_?%d*$') then
          names[#names+1]=name
        end
      end
      for _,name in ipairs(names) do
        local from=old_dir..'/'..name
        local to=new_dir..'/'..name
        if not exists(to) then pcall(os.rename,from,to) end
      end
    end
  end
  resolved_path=dest
  return dest
end
M.path = registry_path

local function escape(s)
  return (tostring(s or ''):gsub('[%%\r\n\t]', function(c)
    return string.format('%%%02X', string.byte(c))
  end))
end
local function unescape(s)
  return (tostring(s or ''):gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end))
end
local function safe_size(n)
  n = tonumber(n)
  return n and n >= 0 and n <= 2147483647 and math.floor(n) or 0
end
local function parent(path)
  return type(path) == 'string' and path:match('^(.*)[/\\][^/\\]+$')
end
local function flush()
  if count == 0 then return true end
  local path = registry_path()
  if not path then return false, 'REAPER resource path unavailable' end
  local dir = parent(path)
  if not reaper or type(reaper.RecursiveCreateDirectory) ~= 'function' then
    return false, 'REAPER directory API unavailable'
  end
  local created, result = pcall(reaper.RecursiveCreateDirectory, dir, 0)
  if not created or result == false then return false, 'Unable to create registry folder' end
  local exists = io.open(path, 'rb')
  local empty = not exists
  if exists then empty = (exists:seek('end') or 0) == 0; exists:close() end
  local f, err = io.open(path, 'ab')
  if not f then return false, err end
  local ok, why = pcall(function()
    if empty then assert(f:write(HEADER)) end
    assert(f:write(table.concat(pending)))
    assert(f:flush())
  end)
  f:close()
  if not ok then return false, why end
  pending, count = {}, 0
  return true
end
M.flush = flush
local function schedule(op, source, cache, bytes)
  if type(source) ~= 'string' or source == '' or type(cache) ~= 'string'
    or cache == '' or not cache:lower():match('%.jkksp$') then return end
  local stamp = math.floor(os.time())
  count = count + 1
  pending[count] = table.concat({op, stamp, safe_size(bytes), escape(source), escape(cache)}, '\t') .. '\n'
  if not registered_exit and reaper and type(reaper.atexit) == 'function' then
    registered_exit = true
    -- Flush queued cache hits on browser shutdown, never on arrow-key events.
    pcall(reaper.atexit, function() pcall(flush) end)
  end
end
function M.saved(source, cache, bytes)
  schedule('S', source, cache, bytes)
  -- File generation has already performed disk I/O. Flush along with it.
  local ok, err = flush()
  if ok then
    saved_revision = saved_revision + 1
    newest_saved = cache -- Never delete the just-built container during a quota pass.
  end
  return ok, err
end
function M.hit(source, cache, bytes)
  -- Browsing a cached sound never performs a registry disk write.
  if session_hits[cache] then return end
  session_hits[cache] = true
  schedule('H', source, cache, bytes)
end
function M.removed(source, cache)
  session_hits[cache] = nil
  schedule('D', source, cache, 0)
  -- Batch invalidations when called repeatedly. The next save or shutdown
  -- flushes the deletion records; the inspector is eventually consistent.
end
-- Reads the small central journal ONLY when a user explicitly runs diagnostics.
-- Does not enumerate library trees. No source or cache deletion is performed.
function M.inspect(options)
  options = options or {}
  local file_path = registry_path()
  local report = {path=file_path, entries=0, total_bytes=0, events=0,
    missing=0, invalid=0, tracked={}, journal_bytes=0}
  if not file_path then return report, 'REAPER resource path unavailable' end
  local f = io.open(file_path, 'rb')
  if not f then return report end
  report.journal_bytes = f:seek('end') or 0
  f:seek('set', 0)
  local head = f:read('*l')
  if head ~= HEADER:sub(1,-2) then
    f:close()
    return report, 'Registry header not recognized (no data changed)'
  end
  for line in f:lines() do
    local op, stamp, size, source, cache = line:match('^([SHD])\t(%d+)\t(%d+)\t([^\t]*)\t(.*)$')
    if op then
      source, cache = unescape(source), unescape(cache)
      if cache:lower():match('%.jkksp$') then
        report.events = report.events + 1
        if op == 'D' then report.tracked[cache] = nil
        else
          local old = report.tracked[cache]
          report.tracked[cache] = {source=source, cache=cache,
            size=safe_size(size), last_used=tonumber(stamp) or 0}
          if op == 'H' and old and old.size > 0 and report.tracked[cache].size == 0 then
            report.tracked[cache].size=old.size
          end
        end
      else report.invalid = report.invalid + 1 end
    else report.invalid = report.invalid + 1 end
  end
  f:close()
  for cache, entry in pairs(report.tracked) do
    report.entries=report.entries+1
    report.total_bytes=report.total_bytes+entry.size
    if options.verify_files then
      local disk = io.open(cache,'rb')
      if disk then
        local magic=disk:read(8)
        local owner=magic=='JKKSP02\n' and disk:read('*l') or nil
        local size=disk:seek('end') or 0
        disk:close()
        if owner == entry.source:gsub('\\','/'):lower() then
          entry.actual_bytes=size
          report.verified=(report.verified or 0)+1
          report.actual_bytes=(report.actual_bytes or 0)+size
        else
          entry.unknown=true
          report.invalid_owner=(report.invalid_owner or 0)+1
        end
      else
        entry.missing=true
        report.missing=report.missing+1
      end
    end
  end
  return report
end
-- Batch import is invoked only after a manual, validated directory scan.
-- It writes one journal append for the complete batch, not one per entry.
function M.register_existing_batch(entries)
  if type(entries) ~= 'table' then return false,'Expected a list' end
  for _,entry in ipairs(entries) do
    if type(entry)=='table' then schedule('S',entry.source,entry.cache,entry.size) end
  end
  return flush()
end

-- Keep a bounded number of compact-journal safety copies. Only files matching
-- our exact backup filename pattern are eligible. Never touch cache files,
-- media, .reapeaks, user data, or unrelated backups.
local function prune_registry_backups(path,keep)
  if not reaper or type(reaper.EnumerateFiles)~='function' then return 0 end
  local dir=parent(path)
  local base=path:match('[^/\\]+$') or ''
  if not dir or base=='' then return 0 end
  local prefix=base..'.backup_'
  local found={}
  local i=0
  while i<10000 do
    local name=reaper.EnumerateFiles(dir,i)
    if not name then break end
    i=i+1
    if name:sub(1,#prefix)==prefix then
      local tail=name:sub(#prefix+1)
      local date,suffix=tail:match('^(%d%d%d%d%d%d%d%d_%d%d%d%d%d%d)(.*)$')
      if date and (suffix=='' or suffix:match('^_%d+$')) then
        found[#found+1]={name=name,date=date,seq=tonumber(suffix:match('_(%d+)$')) or 0}
      end
    end
  end
  table.sort(found,function(a,b)
    if a.date~=b.date then return a.date>b.date end
    return a.seq>b.seq
  end)
  local removed=0
  for index=math.max(1,keep+1),#found do
    local ok=os.remove(dir..'/'..found[index].name)
    if ok then removed=removed+1 end
  end
  return removed
end
-- Explicit, recoverable journal compaction. Never runs from the browser UI
-- frame loop. Keeps a timestamped backup, and refuses invalid journal lines.
function M.compact()
  local ok,why=flush()
  if not ok then return nil,'Unable to flush pending journal: '..tostring(why) end
  local report,err=M.inspect()
  if err then return nil,err end
  if report.invalid>0 then
    return nil,'Invalid journal lines detected; refusing to discard data'
  end
  local path=registry_path()
  if not path then return nil,'REAPER resource path unavailable' end
  local exists=io.open(path,'rb')
  if not exists then return {before=0,after=0,backup=nil} end
  exists:close()
  local rows={HEADER}
  local caches={}
  for name in pairs(report.tracked) do caches[#caches+1]=name end
  table.sort(caches)
  for _,name in ipairs(caches) do
    local e=report.tracked[name]
    rows[#rows+1]=table.concat({'S', tostring(math.floor(e.last_used or os.time())),
      tostring(safe_size(e.size)),escape(e.source),escape(e.cache)},'\t')..'\n'
  end
  local tmp=path..'.compact.tmp'
  local f,open_err=io.open(tmp,'wb')
  if not f then return nil,tostring(open_err) end
  local write_ok,write_err=pcall(function()
    assert(f:write(table.concat(rows)))
    assert(f:flush())
  end)
  f:close()
  if not write_ok then os.remove(tmp);return nil,tostring(write_err) end
  local backup=path..'.backup_'..os.date('%Y%m%d_%H%M%S')
  -- Avoid replacing a previous backup when compacting more than once a second.
  local n=0
  while true do
    local check=io.open(backup,'rb')
    if not check then break end
    check:close();n=n+1
    if n>100 then os.remove(tmp);return nil,'Too many backups with this timestamp' end
    backup=path..'.backup_'..os.date('%Y%m%d_%H%M%S')..'_'..n
  end
  local renamed,rename_err=os.rename(path,backup)
  if not renamed then os.remove(tmp);return nil,'Could not back up journal: '..tostring(rename_err) end
  local committed,commit_err=os.rename(tmp,path)
  if not committed then
    local restored=os.rename(backup,path)
    return nil,'Could not install compact journal: '..tostring(commit_err)
      ..(restored and ' (original restored)' or ' (restore failed; backup remains at '..backup..')')
  end
  local pruned=prune_registry_backups(path,3)
  return {before=report.events,after=#caches,backup=backup,old_backups_removed=pruned}
end

-- Called by an explicit UI Refresh only; never by ordinary browsing.
-- No new backup is created unless redundant events justify compaction.
function M.compact_if_needed()
  local ok,why=flush()
  if not ok then return nil,why end
  local report,err=M.inspect()
  if err then return nil,err end
  if report.invalid>0 then return nil,'저널 오류 줄이 있어 자동 Compact를 하지 않았습니다.' end
  local stale=math.max(0,report.events-report.entries)
  if report.events<240 or stale<120 or stale*100<report.events*40 then
    return {compacted=false,before=report.events,after=report.entries,backup=nil}
  end
  local result,compact_err=M.compact()
  if not result then return nil,compact_err end
  result.compacted=true
  return result
end
return M
