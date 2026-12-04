-- @description JKK Actions
-- @author Junki Kim
-- @version 1.2.7
-- @changelog
--   Add Unified Snap for arrange and MIDI Editor with background synchronization and toolbar state.
--   Add Insert Retroactive MIDI Tail, which places the trimmed item at the edit cursor.
--   Add Wheel Vertical Zoom for waveform peaks, with adjustable sensitivity and no extra undo point.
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
