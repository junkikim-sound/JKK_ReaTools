-- @noindex
-- JKK_STUB_V1
local M = {}
local dir = debug.getinfo(1, 'S').source:sub(2):match('^(.+[/\\])') or ''
M.shared_version = '2.0.7'
M.settings_version = 3
M.license_blocked = true
local function trigger_gate(owner_path)
    local ok, lic = pcall(dofile, dir .. 'JKK_License.lua')
    if ok and type(lic) == 'table' and type(lic.handle_stub_launch) == 'function' then
        lic.handle_stub_launch(owner_path)
    end
    return false
end
function M.check_shared() return false, 'stub' end
function M.init_shared(_, owner_path)
    M.license_blocked = true
    return trigger_gate(owner_path)
end
function M.require_reaimgui() return false end
return M
