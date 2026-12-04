-- @noindex
-- Part of the "JKK Actions" package (JKK_Actions.lua).
--
-- Insert Retroactive MIDI Tail
--
--   The stock action 40686 "MIDI: Insert recent retroactively recorded MIDI
--   for armed tracks" drops the whole retroactive buffer on the timeline. If
--   you have been noodling for minutes, the part you actually want is at the
--   far right end and you have to go hunting for it.
--
--   This action runs 40686, trims the new items so only the last N seconds
--   are visible (15 by default), and moves them so they START at the edit
--   cursor. When several tracks are armed they are shifted together, so
--   their relative timing is kept.
--
--   Nothing is lost. A REAPER MIDI take is a window onto its source: the
--   item's POSITION/LENGTH/SOFFS decide what you see, while the source keeps
--   the complete event list. Trimming an item edge hides notes, it does not
--   delete them - exactly like Ableton's clip edges. So you can drag the
--   item's LEFT edge back out at any time and the earlier playing reappears,
--   as far back as the buffer went.
--
--   The trim is done with the stock action 41305 "Item edit: Trim left edge
--   of item to edit cursor" rather than by writing POSITION/SOFFS by hand,
--   so the result is byte-for-byte what dragging the edge yourself produces.
--   (MIDI takes store SOFFS with an extra field; letting REAPER do it avoids
--   any guesswork.)
--
--   Caveat: keep Preferences -> Media -> MIDI set so MIDI items are NOT
--   trimmed on split/edit, otherwise REAPER really does discard the hidden
--   events and there is nothing left to pull back out.
--
--   Tail length: edit TAIL_SECONDS below.

local r = reaper

local TAIL_SECONDS = 15

local INSERT_RETRO_MIDI = 40686 -- MIDI: Insert recent retroactively recorded MIDI for armed tracks
local UNSELECT_ALL_ITEMS = 40289 -- Item: Unselect all items
local TRIM_LEFT_TO_CURSOR = 41305 -- Item edit: Trim left edge of item to edit cursor

local EPSILON = 0.000001

local function tooltip(msg)
    if not r.TrackCtl_SetToolTip then return end
    local x, y = r.GetMousePosition()
    r.TrackCtl_SetToolTip(msg, x + 16, y + 16, true)
end

local function snapshot_items()
    local set = {}
    for i = 0, r.CountMediaItems(0) - 1 do
        set[r.GetMediaItem(0, i)] = true
    end
    return set
end

local function items_added_since(before)
    local added = {}
    for i = 0, r.CountMediaItems(0) - 1 do
        local item = r.GetMediaItem(0, i)
        if not before[item] then added[#added + 1] = item end
    end
    return added
end

local function item_bounds(item)
    local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
    local len = r.GetMediaItemInfo_Value(item, "D_LENGTH")
    return pos, pos + len
end

local function select_only(items)
    r.Main_OnCommand(UNSELECT_ALL_ITEMS, 0)
    for _, item in ipairs(items) do
        r.SetMediaItemSelected(item, true)
    end
end

local function main()
    local tail = TAIL_SECONDS

    local saved_cursor = r.GetCursorPosition()
    local before = snapshot_items()

    r.Main_OnCommand(INSERT_RETRO_MIDI, 0)

    local new_items = items_added_since(before)
    if #new_items == 0 then
        tooltip("No retroactive MIDI to insert (nothing buffered, or no armed track)")
        return false
    end

    -- One common cut point for every track, so the takes stay aligned.
    local latest_end = -math.huge
    for _, item in ipairs(new_items) do
        local _, item_end = item_bounds(item)
        if item_end > latest_end then latest_end = item_end end
    end
    local cutoff = latest_end - tail

    local to_trim = {}
    for _, item in ipairs(new_items) do
        local pos, item_end = item_bounds(item)
        -- Only items that actually extend past the cut point, and that would
        -- still have length left afterwards.
        if pos < cutoff - EPSILON and item_end > cutoff + EPSILON then
            to_trim[#to_trim + 1] = item
        end
    end

    if #to_trim > 0 then
        select_only(to_trim)
        r.SetEditCurPos(cutoff, false, false)
        r.Main_OnCommand(TRIM_LEFT_TO_CURSOR, 0)
    end

    -- The trim moved the edit cursor; put it back before using it as the
    -- destination.
    r.SetEditCurPos(saved_cursor, false, false)

    -- Drop the result at the edit cursor. The earliest item start is the
    -- anchor, so several armed tracks keep their relative timing.
    local earliest = math.huge
    for _, item in ipairs(new_items) do
        local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
        if pos < earliest then earliest = pos end
    end
    local shift = saved_cursor - earliest
    if math.abs(shift) > EPSILON then
        for _, item in ipairs(new_items) do
            local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
            r.SetMediaItemInfo_Value(item, "D_POSITION", pos + shift)
        end
    end

    -- Leave every inserted item selected, ready to drag.
    select_only(new_items)

    if #to_trim > 0 then
        tooltip(string.format("Retroactive MIDI at cursor: last %gs on %d item%s"
            .. "  -  drag the LEFT edge out for more",
            tail, #new_items, #new_items == 1 and "" or "s"))
    else
        tooltip(string.format("Retroactive MIDI at cursor: %d item%s, shorter than %gs",
            #new_items, #new_items == 1 and "" or "s", tail))
    end
    return true
end

r.PreventUIRefresh(1)
r.Undo_BeginBlock()

local ok, err = pcall(main)

r.Undo_EndBlock(string.format("JKK: Insert retroactive MIDI (last %gs at cursor)", TAIL_SECONDS), -1)
r.PreventUIRefresh(-1)
r.UpdateArrange()

if not ok then
    r.ShowConsoleMsg("JKK_Actions_Insert Retroactive MIDI Tail.lua:\n" .. tostring(err) .. "\n")
end
