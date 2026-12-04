-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Toggle Unified Snap
--
--   Why two actions exist in the first place
--   ----------------------------------------
--   REAPER routes a keystroke to the action *section* that owns the focused
--   window. The arrange view uses the Main section, the MIDI editor uses
--   section 32060. They are genuinely two different switches:
--
--     arrange : Main section, action 1157 "Options: Toggle snapping"
--               -> project setting (projshowgrid bit &256), saved in the RPP
--     MIDI    : section 32060, action 1014 "View: Toggle snap to grid"
--               -> state of the MIDI editor window, no config variable
--
--   There is no single "snap" flag to flip, and no notification when either
--   one changes. So the only reliable way to link them is to be the action
--   that both windows run.
--
--   How to use it
--   -------------
--   This script is registered in the Main section AND in the MIDI Editor
--   section (see @provides in JKK_Actions.lua). Bind it to the same shortcut
--   in both sections - and put it on both toolbars in place of the stock
--   snap buttons - and snapping behaves like one switch no matter which
--   window has focus.
--
--   Whichever section the script runs in acts as the master: its snap state
--   is flipped, and the other side is forced to match. Even if the two were
--   out of sync, one press lines them up.
--
--   To also catch changes made with the *stock* snap buttons, run the
--   companion script "JKK_Actions_Sync Snap.lua" in the background.

local r = reaper

local ARRANGE_SECTION = 0
local ARRANGE_SNAP = 1157 -- Main section: Options: Toggle snapping
local MIDI_SECTION = 32060
local MIDI_SNAP = 1014 -- MIDI Editor section: View: Toggle snap to grid

local function tooltip(msg)
    if not r.TrackCtl_SetToolTip then return end
    local x, y = r.GetMousePosition()
    r.TrackCtl_SetToolTip(msg, x + 16, y + 16, true)
end

local function arrange_state()
    return r.GetToggleCommandStateEx(ARRANGE_SECTION, ARRANGE_SNAP) == 1
end

local function midi_state()
    local state = r.GetToggleCommandStateEx(MIDI_SECTION, MIDI_SNAP)
    if state < 0 then return nil end
    return state == 1
end

-- Runs a MIDI editor action in section 32060. Returns false when no MIDI
-- editor is open (REAPER cannot run a section action without one).
local function run_midi_action(cmd)
    local editor = r.MIDIEditor_GetActive()
    if editor then
        r.MIDIEditor_OnCommand(editor, cmd)
        return true
    end
    if r.MIDIEditor_LastFocused_OnCommand then
        return r.MIDIEditor_LastFocused_OnCommand(cmd, false) and true or false
    end
    return false
end

local function main()
    local _, _, section, cmd_id = r.get_action_context()
    local from_midi = (section == MIDI_SECTION)

    -- The section the user pressed the key in decides the new state.
    local master = from_midi and midi_state() or arrange_state()
    if master == nil then master = arrange_state() end
    local target = not master

    -- Arrange view
    if arrange_state() ~= target then
        r.Main_OnCommand(ARRANGE_SNAP, 0)
    end

    -- MIDI editor
    local midi_ok = true
    local m = midi_state()
    if m == nil or m ~= target then
        midi_ok = run_midi_action(MIDI_SNAP)
    end

    -- Reflect the unified state on a toolbar button bound to this action,
    -- for immediate feedback. This alone is not enough: REAPER may clear a
    -- script's toggle state when the script ends, and it knows nothing about
    -- the copy of this action registered in the *other* section. Keeping the
    -- buttons correct is the job of "JKK_Actions_Sync Snap.lua", which is why
    -- the command IDs are published here for it to pick up.
    if cmd_id and cmd_id ~= 0 then
        r.SetToggleCommandState(section, cmd_id, target and 1 or 0)
        r.RefreshToolbar2(section, cmd_id)
        r.SetExtState("JKK_Actions", "snap_toggle_cmd_" .. section, tostring(cmd_id), true)
    end

    local label = target and "ON" or "OFF"
    if midi_ok then
        tooltip("Snap: " .. label .. "  (arrange + MIDI editor)")
    else
        tooltip("Snap: " .. label .. "  (arrange only - no MIDI editor open)")
    end
end

main()

-- Keep "ReaScript: Run" out of the undo history. REAPER adds that undo point
-- when a script that touched project state returns outright; handing it an
-- empty deferred call instead lets the script end without one.
r.defer(function() end)
