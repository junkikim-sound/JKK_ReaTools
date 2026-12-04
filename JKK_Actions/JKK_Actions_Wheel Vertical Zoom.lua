-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Wheel Vertical Zoom
--
--   In the Action List, select this script and add a shortcut for it by
--   holding Alt and turning the mouse wheel while REAPER waits for the key
--   combo. That binds Alt+Wheel globally (Main section), not tied to any
--   mouse-modifier context, so it works anywhere over the track panel or
--   arrange area. Scrolling up zooms the peaks display in, scrolling down
--   zooms it out, using REAPER's own "Peaks: Increase/decrease peaks
--   display zoom for project" actions. One wheel notch = one zoom step.
--
--   Flip INVERT below if you want the directions swapped.
--
--   SENSITIVITY sets how many zoom steps happen per wheel notch. 1
--   (default) is one step per notch. Above 1 (2, 3, ...) makes it LESS
--   sensitive: that many notches scrolled the same direction are needed
--   before it zooms once. Below 1 (0.5, 0.33, 0.25, ...) makes it MORE
--   sensitive: 0.5 fires two zoom steps per notch, 0.33 fires three, etc.
--   There's no negative setting - use a fraction instead to go more
--   sensitive than 1.

local r = reaper

local INVERT = false -- true = scroll down zooms in, scroll up zooms out
local SENSITIVITY = 0.34 -- zoom steps per wheel notch; >1 = less sensitive, <1 (e.g. 0.5) = more sensitive

local ZOOM_IN = 40155  -- Peaks: Increase peaks display zoom for project
local ZOOM_OUT = 40156 -- Peaks: Decrease peaks display zoom for project

local EXT_SECTION = "JKK_Actions"
local EXT_COUNT = "wheel_vzoom_count"
local EXT_DIR = "wheel_vzoom_dir"

local function main()
    local _, _, _, _, _, _, val = r.get_action_context()
    if not val or val == 0 then return end

    local up = val > 0
    if INVERT then up = not up end
    local dir = up and "up" or "down"

    local cmd = up and ZOOM_IN or ZOOM_OUT
    local steps = 1

    if SENSITIVITY < 1 then
        -- More sensitive than 1: fire several zoom steps per notch.
        steps = math.max(1, math.floor((1 / SENSITIVITY) + 0.5))
    elseif SENSITIVITY > 1 then
        -- Less sensitive than 1: need this many notches, same direction,
        -- before actually zooming once.
        local prev_dir = r.GetExtState(EXT_SECTION, EXT_DIR)
        local prev_count = tonumber(r.GetExtState(EXT_SECTION, EXT_COUNT)) or 0
        local count = (prev_dir == dir) and (prev_count + 1) or 1
        if count < SENSITIVITY then
            r.SetExtState(EXT_SECTION, EXT_DIR, dir, false)
            r.SetExtState(EXT_SECTION, EXT_COUNT, tostring(count), false)
            return
        end
        r.SetExtState(EXT_SECTION, EXT_DIR, dir, false)
        r.SetExtState(EXT_SECTION, EXT_COUNT, "0", false)
    end

    -- extflags = -1 tells REAPER not to create an undo point for this
    -- block, no matter what the wrapped action does internally - the peaks
    -- zoom level is a view setting, not something undo should ever touch.
    r.Undo_BeginBlock()
    for _ = 1, steps do
        r.Main_OnCommand(cmd, 0)
    end
    r.Undo_EndBlock("Wheel Vertical Zoom", -1)
end

main()

-- Keep "ReaScript: Run" out of the undo history.
r.defer(function() end)
