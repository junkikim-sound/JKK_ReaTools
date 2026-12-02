-- @description JKK Actions
-- @author Junki Kim
-- @version 0.9.0
-- @changelog
--   Sync Snap: add JKK Profiler callback instrumentation.
--   Wheel Vertical Zoom: wrap the zoom call in an undo block with
--   extflags = -1, so it never leaves an undo point behind for Ctrl+Z to
--   catch, whatever the underlying zoom action does internally.
--   Wheel Vertical Zoom: SENSITIVITY below 1 (e.g. 0.5) now makes it more
--   sensitive than the default, firing several zoom steps per notch.
--   Wheel Vertical Zoom: add SENSITIVITY (wheel notches per zoom step) so
--   you can tune how fast it zooms without touching the zoom-step size.
--   Fix Wheel Vertical Zoom firing several zoom steps per wheel notch
--   (way too sensitive) - now exactly one step per notch.
--   Wheel Vertical Zoom now just calls REAPER's own peaks-zoom actions
--   (40155/40156) directly based on wheel direction - no setup dialog needed.
--   Add Wheel Vertical Zoom: bind it to Alt+Wheel as an Action List shortcut
--   (not a Mouse Modifier) so it works anywhere over the track panel or
--   arrange area, zooming the waveform peaks in/out by wheel direction,
--   since REAPER's native action doesn't let you flip that.
--   Drop the separate tail-length action: the length is now just
--   TAIL_SECONDS at the top of Insert Retroactive MIDI Tail.
--   Insert Retroactive MIDI Tail now drops the trimmed items at the edit
--   cursor instead of leaving them where they were recorded.
--   Add Insert Retroactive MIDI Tail: inserts the retroactive MIDI buffer but
--   shows only the last N seconds; drag the item's left edge out to reveal
--   the earlier playing, which stays in the take's source.
--   Sync Snap now owns the toggle state of every Toggle Unified Snap button,
--   in every section, so the toolbar icons light up correctly.
--   Register the snap toggle in the MIDI Editor section as well as Main,
--   so the same shortcut works in both windows.
--   Add background snap sync (arrange <-> MIDI editor).
--   No more "ReaScript: Run" entries in the undo history.
-- @provides
--   [main=main,midi_editor] JKK_Actions_Toggle Unified Snap.lua
--   [main] JKK_Actions_Sync Snap.lua
--   [main] JKK_Actions_Insert Retroactive MIDI Tail.lua
--   [main] JKK_Actions_Wheel Vertical Zoom.lua
-- @about
--   A collection of small, single-purpose REAPER actions.
--   Each action is installed as its own entry in the Action List.
--
--   Running this script just lists the actions contained in the package.

local r = reaper

-- Keep this table in sync with the @provides block above.
local ACTIONS = {
    {
        file = "JKK_Actions_Toggle Unified Snap.lua",
        name = "Toggle Unified Snap",
        sections = "Main + MIDI Editor",
        desc = "Toggles snapping in the arrange view and the MIDI editor together, "
            .. "so the two settings always end up identical. Bind it to the same "
            .. "shortcut in both sections.",
    },
    {
        file = "JKK_Actions_Sync Snap.lua",
        name = "Sync Snap (background)",
        sections = "Main",
        desc = "Start/stop a watcher that keeps arrange snapping and MIDI editor "
            .. "snapping linked, whichever side you change, and keeps every "
            .. "Toggle Unified Snap toolbar button lit correctly. Add it to "
            .. "JKK Startup to have it running all the time.",
    },
    {
        file = "JKK_Actions_Insert Retroactive MIDI Tail.lua",
        name = "Insert Retroactive MIDI Tail",
        sections = "Main",
        desc = "Like the stock action 40686, but the inserted items show only "
            .. "the last N seconds and start at the edit cursor. The earlier "
            .. "playing stays in the take's source - drag the item's LEFT edge "
            .. "out to reveal it. Length: TAIL_SECONDS at the top of the file.",
    },
    {
        file = "JKK_Actions_Wheel Vertical Zoom.lua",
        name = "Wheel Vertical Zoom",
        sections = "Main",
        desc = "Give it an Alt+Wheel shortcut in the Action List (not a "
            .. "Mouse Modifier) so scrolling anywhere over the track panel "
            .. "or arrange area zooms the peaks display in/out (calls "
            .. "40155/40156). Flip INVERT at the top of the file to swap "
            .. "the direction.",
    },
}

local function main()
    local lines = { "JKK Actions\n", string.rep("-", 40), "\n" }
    for i, a in ipairs(ACTIONS) do
        lines[#lines + 1] = string.format("%d. %s  [%s]\n   %s\n   (%s)\n\n",
            i, a.name, a.sections or "Main", a.desc, a.file)
    end
    lines[#lines + 1] = "Each file above is registered as a separate action in the Action List.\n"
    lines[#lines + 1] = "Search the Action List for \"JKK_Actions\" to find them.\n"
    r.ShowConsoleMsg(table.concat(lines))
end

main()
