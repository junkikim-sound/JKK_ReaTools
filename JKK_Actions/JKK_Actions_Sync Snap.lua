-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Sync Snap (background)
--
--   Does two jobs, both of which need a watcher because REAPER sends no
--   notification when a snap setting changes:
--
--   1. Keeps the two snap switches linked.
--        arrange : Main section, action 1157 "Options: Toggle snapping"
--                  -> project setting (projshowgrid bit &256)
--        MIDI    : section 32060, action 1014 "View: Toggle snap to grid"
--                  -> state of the MIDI editor window
--      Change either one, by any means, and the other follows.
--
--   2. Keeps every toolbar button bound to "JKK_Actions_Toggle Unified Snap"
--      lit correctly - in every section it is registered in.
--
--      A one-shot script cannot keep its own toggle state reliably: REAPER
--      may clear it when the script ends, and the script only ever knows the
--      command ID of the section it just ran in, never the other one. So the
--      toggle state is owned here instead, re-asserted from the real snap
--      state on every poll. That is why the toolbar icons only animate while
--      this script is running - add it to JKK Startup to have it always on.
--
--   Run the action once to start, run it again to stop.

local r = reaper

local ARRANGE_SECTION = 0
local ARRANGE_SNAP = 1157 -- Main section: Options: Toggle snapping
local MIDI_SECTION = 32060
local MIDI_SNAP = 1014 -- MIDI Editor section: View: Toggle snap to grid

local POLL_INTERVAL = 0.05 -- seconds

-- The companion action whose toolbar buttons we keep lit.
local TOGGLE_FILENAME = "JKK_Actions_Toggle Unified Snap.lua"
local EXT_SECTION = "JKK_Actions"
-- Main, Main (alt), MIDI editor, MIDI event list, MIDI inline, Media Explorer.
local KNOWN_SECTIONS = { 0, 100, 32060, 32061, 32062, 32063 }

-- Re-running the action terminates this instance; toggle state on while running.
if r.set_action_options then r.set_action_options(1 | 4) end

local _, _, self_section, self_command = r.get_action_context()

local function set_self_toggle(on)
    if self_command and self_command ~= 0 then
        r.SetToggleCommandState(self_section, self_command, on and 1 or 0)
        r.RefreshToolbar2(self_section, self_command)
    end
end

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

---------------------------------------------------------------------------
-- Toolbar buttons of the companion toggle action
---------------------------------------------------------------------------

local buttons = {} -- { {section = n, cmd = n}, ... }
local button_keys = {}

local function add_button(section, cmd)
    if not section or not cmd or cmd == 0 then return end
    local key = section .. ":" .. cmd
    if button_keys[key] then return end
    button_keys[key] = true
    buttons[#buttons + 1] = { section = section, cmd = cmd }
end

-- reaper-kb.ini holds one "SCR <flags> <section> <RSid> ..." line per script
-- registration, so it lists every section the toggle action lives in. It is
-- written on exit, so it covers registrations from previous REAPER sessions.
local function scan_keymap()
    local path = r.GetResourcePath() .. "/reaper-kb.ini"
    local file = io.open(path, "r")
    if not file then return end
    for line in file:lines() do
        if line:find(TOGGLE_FILENAME, 1, true) then
            local section, id = line:match("^SCR%s+%d+%s+(%d+)%s+(%S+)")
            if section and id then
                add_button(tonumber(section), r.NamedCommandLookup("_" .. id))
            end
        end
    end
    file:close()
end

-- The toggle action publishes its own command ID every time it runs, which
-- covers registrations made during this REAPER session.
local function scan_extstate()
    for _, section in ipairs(KNOWN_SECTIONS) do
        local value = tonumber(r.GetExtState(EXT_SECTION, "snap_toggle_cmd_" .. section))
        add_button(section, value)
    end
end

local function light_buttons(on)
    local want = on and 1 or 0
    for _, b in ipairs(buttons) do
        if r.GetToggleCommandStateEx(b.section, b.cmd) ~= want then
            r.SetToggleCommandState(b.section, b.cmd, want)
            r.RefreshToolbar2(b.section, b.cmd)
        end
    end
end

---------------------------------------------------------------------------
-- Sync loop
---------------------------------------------------------------------------

-- Last values we observed, used to tell "the user changed this" from
-- "we changed this ourselves".
local last_arrange = arrange_state()
local last_midi = midi_state()
-- Desired MIDI state that could not be applied yet (no editor open).
local pending_midi = nil

local function apply_midi(target)
    if midi_state() == target then
        pending_midi = nil
        last_midi = target
        return true
    end
    if run_midi_action(MIDI_SNAP) then
        pending_midi = nil
        last_midi = target
        return true
    end
    pending_midi = target
    return false
end

local function apply_arrange(target)
    if arrange_state() ~= target then
        r.Main_OnCommand(ARRANGE_SNAP, 0)
    end
    last_arrange = target
end

local next_poll = 0

local function loop()
    local now = r.time_precise()
    if now >= next_poll then
        next_poll = now + POLL_INTERVAL

        local a = arrange_state()
        local m = midi_state()

        local a_changed = (a ~= last_arrange)
        local m_changed = (m ~= nil and last_midi ~= nil and m ~= last_midi)

        if a_changed then
            -- Arrange wins when both moved in the same poll.
            last_arrange = a
            apply_midi(a)
        elseif m_changed then
            last_midi = m
            apply_arrange(m)
        elseif pending_midi ~= nil then
            -- A MIDI editor may have been opened since the change.
            apply_midi(pending_midi)
        elseif m ~= nil and last_midi == nil then
            -- First time the MIDI state becomes readable: align it to arrange.
            last_midi = m
            if m ~= a then apply_midi(a) end
        end

        -- Pick up buttons registered since this script started, then make
        -- every one of them show the real snap state.
        scan_extstate()
        light_buttons(arrange_state())
    end
    r.defer(loop)
end

r.atexit(function()
    set_self_toggle(false)
    if r.set_action_options then r.set_action_options(8) end
end)

set_self_toggle(true)
scan_keymap()
scan_extstate()

-- Align both sides once at startup so they never begin out of sync.
if last_midi ~= nil and last_midi ~= last_arrange then
    apply_midi(last_arrange)
elseif last_midi == nil then
    pending_midi = last_arrange
end

light_buttons(arrange_state())
tooltip(string.format("Snap sync: ON  (%d toolbar button%s linked)",
    #buttons, #buttons == 1 and "" or "s"))

local script_dir = (debug.getinfo(1, 'S').source or ''):match('^@(.+[\\/])') or ''
local meter = loadfile(script_dir .. '../JKK_Shared/Modules/JKK_CallbackMeter.lua')
loop = meter and meter().wrap(r, 'JKK_Actions_SyncSnap', loop) or loop
loop()
