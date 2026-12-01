-- @noindex
-- Phase 5 checks for sausage/catalog_sync.lua. The SQL lives in the engine,
-- so the engine is replaced by a fake here and only the placement decisions
-- are exercised:
--   lua sausage/tests/sync_spec.lua

package.path = './?.lua;' .. package.path

local failures, checks = 0, 0
local function check(label, actual, expected)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print(string.format('FAIL  %s\n        got      %s\n        expected %s',
      label, tostring(actual), tostring(expected)))
  end
end

-- Fake engine: one library (7) rooted at D:/SFX/Lib.
local calls = { added = {}, roots = {} }
local roots = { [7] = 'D:/SFX/Lib' }
package.loaded['ui.model.sqlite_engine'] = {
  library_for_media_path = function(_, path)
    local folder = tostring(path):match('^(.*)[/\\][^/\\]+$') or ''
    for id, root in pairs(roots) do
      if folder:lower() == root:lower()
        or folder:lower():sub(1, #root + 1) == root:lower() .. '/' then return id end
    end
    return nil
  end,
  add_media_files = function(_, entries)
    for _, entry in ipairs(entries) do calls.added[#calls.added + 1] = entry end
    return #entries
  end,
  add_library_root = function(_, library_id, folder)
    calls.roots[#calls.roots + 1] = { library_id, folder }
    roots[library_id .. 0] = folder   -- a second root for the same library
    roots[library_id] = roots[library_id]
    return true
  end,
}

local Sync = require('sausage.catalog_sync')
local model = { engine = 'sqlite', sqlite = { catalog = {} } }

----------------------------------------------------------------------
print('-- availability')
----------------------------------------------------------------------

check('sqlite model is usable', Sync.available(model), true)
check('filelist model is not', Sync.available({ engine = 'filelist' }), false)
check('a plan without a catalog says so',
  Sync.plan({ engine = 'filelist' }, {}).unavailable ~= nil, true)

----------------------------------------------------------------------
print('-- placement')
----------------------------------------------------------------------

local inside = Sync.plan(model, {
  { ok = true, target = 'D:/SFX/Lib/Hit x3.wav', members = { 'D:/SFX/Lib/Hit 01.wav' } },
  { ok = false, target = 'D:/SFX/Lib/Broken x2.wav', members = { 'D:/SFX/Lib/Broken 01.wav' } },
})
check('one file placed', #inside.additions, 1)
check('placed in the owning library', inside.additions[1].library_id, 7)
check('a failed merge is not indexed', #inside.orphans, 0)
check('apply adds them', Sync.apply(model, inside), 1)
check('the engine saw the path', calls.added[1].path, 'D:/SFX/Lib/Hit x3.wav')

local outside = Sync.plan(model, {
  { ok = true, target = 'E:/Collected/Hit x3.wav', members = { 'D:/SFX/Lib/Hit 01.wav' } },
})
check('a file outside every root is an orphan', #outside.orphans, 1)
check('nothing is placed', #outside.additions, 0)
check('the output folder is remembered', outside.folder, 'E:/Collected')
check('the sources library is the fallback', outside.library_id, 7)
check('apply does nothing for orphans', Sync.apply(model, outside), 0)

----------------------------------------------------------------------
print('-- adopting the output folder')
----------------------------------------------------------------------

check('attach adds the files', Sync.attach_folder(model, outside), 1)
check('the folder became a root', calls.roots[1][2], 'E:/Collected')
check('the root went to the sources library', calls.roots[1][1], 7)
check('the orphan was indexed', calls.added[2].path, 'E:/Collected/Hit x3.wav')

local nowhere = Sync.plan(model, { { ok = true, target = 'E:/Other/X x2.wav', members = { 'E:/Other/X 01.wav' } } })
local attached, why = Sync.attach_folder(model, nowhere)
check('attach refuses without a library', attached, nil)
check('and says why', tostring(why):find('No library') ~= nil, true)

----------------------------------------------------------------------
print('-- summary line')
----------------------------------------------------------------------

check('summary counts the additions', Sync.summary(inside, 1), '1 added to the database')
check('summary names the orphans', Sync.summary(outside, 0),
  '1 file(s) are outside every library folder')
check('summary when there is nothing to do', Sync.summary({ additions = {}, orphans = {} }, 0),
  'database already up to date')

----------------------------------------------------------------------
print(string.format('\n%d checks, %d failed', checks, failures))
if failures > 0 then os.exit(1) end
