-- @noindex
-- Persistent preferences only. Never rewrites a tool's own zoom or window state.
if rawget(_G, 'JKK_Settings') then return _G.JKK_Settings end
local r, M = reaper, {}
local section = 'JKK_Shared_Settings'
M.windows = {
    {'reatools','ReaTools'}, {'home','Home'}, {'search','Search'},
    {'mediabrowser','Media Browser'}, {'renderer','Renderer'}, {'renamer','Renamer'},
    {'loopmaker','Loopmaker'}, {'variator','Variator'}, {'track_manager','Track Manager'},
    {'capture','Capture'}, {'visualizer','Visualizer'}, {'visualizer_editor','Visualizer Editor'},
    {'xy_pad','XY Pad'}, {'theme','Theme'}, {'profiler','Profiler'},
    {'startup','Startup'}, {'folder_items_setup','Folder Items Setup'},
    {'cache_manager','Cache Manager'}, {'settings','Settings'},
}
function M.scale()
    local value = tonumber(r.GetExtState(section, 'view_size'))
    -- Read the old value as the first default, without deleting or modifying it.
    value = value or tonumber(r.GetExtState('JKK_ReaTools_Zoom', 'size')) or 1
    if value ~= value then value = 1 end
    return math.max(.5, math.min(1.8, value))
end
function M.set_scale(value)
    value = math.max(.5, math.min(1.8, math.floor(value * 100 + .5) / 100))
    r.SetExtState(section, 'view_size', ('%.2f'):format(value), true)
end
function M.initialize()
    if r.GetExtState(section, 'view_size') == '' then
        r.SetExtState(section, 'view_size', ('%.2f'):format(M.scale()), true)
    end
end
function M.follows(id)
    return r.GetExtState(section, 'follow_' .. id) ~= '0'
end
function M.set_follows(id, enabled)
    r.SetExtState(section, 'follow_' .. id, enabled and '1' or '0', true)
end
function M.has_local_scale(id)
    return tonumber(r.GetExtState(section, 'local_size_' .. id)) ~= nil
end
function M.local_scale(id)
    local value = tonumber(r.GetExtState(section, 'local_size_' .. id))
    if not value and id == 'reatools' then value = tonumber(r.GetExtState('JKK_ReaTools_Zoom', 'size')) end
    if not value and id == 'home' then
        local percent = tonumber(r.GetExtState('JKK_Home', 'font_percent'))
        value = percent and percent / 100
    end
    if not value and id == 'search' then
        local px = tonumber(r.GetExtState('JKK_Search', 'font_size'))
        local base = tonumber(r.GetExtState('JKK_Theme', 'font_base_size')) or 13
        value = px and px > 0 and px / math.max(1, base) or nil
    end
    value = value or 1
    if value ~= value then value = 1 end
    return math.max(.5, math.min(1.8, value))
end
function M.set_local_scale(id, value)
    value = math.max(.5, math.min(1.8, math.floor(value * 100 + .5) / 100))
    r.SetExtState(section, 'local_size_' .. id, ('%.2f'):format(value), true)
end
function M.clear_local_scale(id)
    r.DeleteExtState(section, 'local_size_' .. id, true)
end
function M.manages_scale(id)
    return M.follows(id) or M.has_local_scale(id)
end
function M.factor(id)
    if M.follows(id) then return M.scale() end
    return M.has_local_scale(id) and M.local_scale(id) or 1
end
_G.JKK_Settings = M
return M
