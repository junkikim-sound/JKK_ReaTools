-- @noindex
-- Stationary circular waveform coordinates, independent of the UI and audio bus.
local M = {}

function M.build(state, view_end, seconds, offset)
    local span = math.min(state.span, (seconds or 60) * state.rate)
    local circular = view_end == nil
    local last = circular and (math.floor(state.head / span) + 1) * span
        or math.min(state.head, math.max(state.head - state.span + span, view_end))
    return { first = last - span, last = last, span = span,
        head = state.head, oldest = state.oldest, circular = circular, offset = offset or 0 }
end

function M.frame(view, fraction)
    local phase = math.min(1, math.max(0, fraction))
    if view.circular and view.offset ~= 0 then phase = (phase - view.offset) % 1 end
    local frame = view.first + phase * view.span
    if view.circular and frame > view.head then frame = frame - view.span end
    return frame
end

function M.position(view, frame)
    if view.circular then return ((frame % view.span) / view.span + view.offset) % 1 end
    return (frame - view.first) / view.span
end

-- Split a chronological selection at the screen's circular boundary.
function M.ranges(view, first, last)
    local ranges = {}
    if not first or last <= first then return ranges end
    local function add(a, b)
        a, b = math.max(0, a), math.min(1, b)
        if b > a then ranges[#ranges + 1] = {a, b} end
    end
    if view.circular then
        first, last = first + view.offset * view.span, last + view.offset * view.span
        local cycle = math.floor(first / view.span)
        while cycle * view.span < last do
            add((first - cycle * view.span) / view.span, (last - cycle * view.span) / view.span)
            cycle = cycle + 1
        end
    else
        add((first - view.first) / view.span, (last - view.first) / view.span)
    end
    return ranges
end

-- Map the dragged screen interval to audio segments in left-to-right order.
-- Split at the write cursor (newest/oldest discontinuity) and display wrap.
function M.selection_bounds(anchor_fraction, fraction)
    return math.max(0,math.min(1,math.min(anchor_fraction,fraction))),
        math.max(0,math.min(1,math.max(anchor_fraction,fraction)))
end

function M.select(view, anchor_fraction, fraction)
    local a,b=M.selection_bounds(anchor_fraction,fraction)
    local cuts={a,b}
    if view.circular then
        for _,cut in ipairs({M.position(view,view.head),view.offset % 1}) do
            if cut>a and cut<b then cuts[#cuts+1]=cut end
        end
    end
    table.sort(cuts)
    local segments={}
    for i=1,#cuts-1 do
        local left,right=cuts[i],cuts[i+1]
        if right>left then
            local middle=(left+right)/2
            local center=M.frame(view,middle)
            local first=math.max(view.oldest,math.floor(center-(middle-left)*view.span+1e-7))
            local last=math.min(view.head,math.floor(center+(right-middle)*view.span+1e-7))
            if last>first then
                local previous=segments[#segments]
                if previous and previous.last==first then previous.last=last
                else segments[#segments+1]={first=first,last=last} end
            end
        end
    end
    return segments
end

-- Legacy single-segment coordinate helper.
function M.drag_frame(view, anchor, anchor_fraction, fraction)
    local first = anchor - anchor_fraction * view.span
    local low, high = math.max(view.oldest, first), math.min(view.head, first + view.span)
    return math.floor(math.max(low, math.min(high, first + fraction * view.span)))
end

return M
