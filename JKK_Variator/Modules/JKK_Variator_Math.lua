--========================================================
-- @title JKK_Variator_Math
-- @author Junki Kim
-- @noindex
-- Pure calculations for JKK_Variator (no reaper calls):
--   * static relative values (Volume / Pan / Pitch / Playrate)
--   * random curve evaluation with copied boundary anchors
--   * Dynamic Playrate ramps via native stretch marker slopes
--   * envelope composition with an existing take envelope
--
-- Time units used by the writer (see JKK_Variator_Item.lua):
--   tau "take time" = item time * take playrate. Stretch marker positions
--       and take envelope point times are assumed to use tau.
--========================================================

local M = {}

M.RATE_MIN = 0.01
M.RATE_MAX = 10.0
M.ENV_MAX_SAMPLES = 256
M.ENV_MIN_STEP = 0.005         -- seconds (tau) between composition samples

local function clamp(v, lo, hi)
    if v < lo then return lo, true end
    if v > hi then return hi, true end
    return v, false
end
M.clamp = clamp

function M.db_to_gain(db) return 10 ^ (db / 20) end

----------------------------------------------------------
-- Random curve
----------------------------------------------------------
-- Boundary anchors copy the first / last random value. They are NOT part of
-- the random point count.
function M.with_anchors(pts)
    local out = {}
    if #pts == 0 then return out end
    out[1] = { u = 0, d = pts[1].d, anchor = true }
    for i = 1, #pts do out[#out + 1] = { u = pts[i].u, d = pts[i].d, idx = pts[i].idx } end
    out[#out + 1] = { u = 1, d = pts[#pts].d, anchor = true }
    return out
end

-- Smooth = smoothstep between neighbouring points: monotone inside each
-- segment, so it never overshoots the two point values.
function M.curve_eval(pts, u, curve)
    local n = #pts
    if n == 0 then return 0 end
    if u <= pts[1].u then return pts[1].d end
    if u >= pts[n].u then return pts[n].d end
    for i = 1, n - 1 do
        local a, b = pts[i], pts[i + 1]
        if u <= b.u then
            local w = b.u - a.u
            local x = (w > 0) and ((u - a.u) / w) or 1
            if curve == "smooth" then x = x * x * (3 - 2 * x) end
            return a.d + (b.d - a.d) * x
        end
    end
    return pts[n].d
end

----------------------------------------------------------
-- Static values (relative to the original snapshot, never cumulative)
----------------------------------------------------------
function M.static_values(snap, res, preserve_pitch)
    local out = {
        vol = snap.vol, pan = snap.pan, pitch = snap.pitch,
        rate = snap.rate, ppitch = snap.ppitch, mult = 1, clamped = {}, errors = {},
    }
    local r = res.volume
    if r and r.kind == "static" then out.vol = snap.vol * M.db_to_gain(r.d) end
    r = res.pan
    if r and r.kind == "static" then
        local v, c = clamp(snap.pan + r.d / 100, -1, 1)
        out.pan = v
        if c then out.clamped.pan = true end
    end
    r = res.pitch
    if r and r.kind == "static" then out.pitch = snap.pitch + r.d end
    r = res.playrate
    if r and (r.kind == "static" or r.kind == "dynamic") then
        out.ppitch = preserve_pitch and 1 or 0
    end
    if r and r.kind == "static" then
        local mult = 1 + r.d / 100
        if not (mult > 0) then
            out.errors.playrate = "playrate multiplier must be > 0"
        else
            local rate, c = clamp(snap.rate * mult, M.RATE_MIN, M.RATE_MAX)
            out.rate = rate
            out.mult = rate / snap.rate
            if c then out.clamped.playrate = true end
        end
    end
    return out
end

----------------------------------------------------------
-- Dynamic Playrate
----------------------------------------------------------
local function find_seg(markers, key, value)
    local lo, hi = 1, #markers - 1
    while lo < hi do
        local mid = (lo + hi + 1) // 2
        if markers[mid][key] <= value then lo = mid else hi = mid - 1 end
    end
    return lo
end

-- REAPER ramps playback rate linearly in take time. Source position is
-- its integral, quadratic inside a marker segment and linear outside.
function M.source_at(markers, pos)
    local first, last = markers[1], markers[#markers]
    if not first then return pos end
    if pos <= first.pos then return first.srcpos + (pos - first.pos) end
    if pos >= last.pos then return last.srcpos + (pos - last.pos) end
    local i = find_seg(markers, "pos", pos)
    local a, b = markers[i], markers[i + 1]
    local u = (pos - a.pos) / (b.pos - a.pos)
    return a.srcpos + (b.srcpos - a.srcpos) * u * (1 - a.slope + a.slope * u)
end

function M.position_at(markers, srcpos)
    local first, last = markers[1], markers[#markers]
    if not first then return srcpos end
    if srcpos <= first.srcpos then return first.pos + (srcpos - first.srcpos) end
    if srcpos >= last.srcpos then return last.pos + (srcpos - last.srcpos) end
    local i = find_seg(markers, "srcpos", srcpos)
    local a, b = markers[i], markers[i + 1]
    local y = (srcpos - a.srcpos) / (b.srcpos - a.srcpos)
    if y == 0 then return a.pos end
    local left = 1 - a.slope
    local u = 2 * y / (left + math.sqrt(left * left + 4 * a.slope * y))
    return a.pos + (b.pos - a.pos) * u
end

local function build_stretch(pts, snap)
    local input_end = snap.len * snap.rate
    local tail_multiplier = 1 + pts[#pts].d / 100
    local rate = snap.rate * tail_multiplier
    if not (rate > 0 and rate < math.huge) then return nil, "invalid playrate" end

    -- Put the first control value at the start anchor, within the point
    -- budget. The last value is the take rate beyond the last marker.
    local markers = {}
    local prev_multiplier
    for i, point in ipairs(pts) do
        local multiplier = 1 + point.d / 100
        if not (multiplier > 0 and multiplier < math.huge) then
            return nil, "playrate multiplier must stay > 0"
        end
        local srcpos = M.source_at(snap.markers, i == 1 and 0 or point.u * input_end)
        local marker = { pos = 0, srcpos = srcpos, slope = 0 }
        local previous = markers[i - 1]
        if previous then
            local distance = srcpos - previous.srcpos
            if not (distance > 0) then return nil, "stretch markers are not strictly increasing" end
            local sum = prev_multiplier + multiplier
            previous.slope = (multiplier - prev_multiplier) / sum
            marker.pos = previous.pos + 2 * distance * tail_multiplier / sum
        end
        markers[i] = marker
        prev_multiplier = multiplier
    end

    local last = markers[#markers]
    local tail = M.source_at(snap.markers, input_end) - last.srcpos
    local length = (last.pos + tail) / rate
    if not (tail > 0 and length > 0 and length < math.huge) then
        return nil, "invalid stretch marker length"
    end
    return { markers = markers, rate = rate, length = length }
end

----------------------------------------------------------
-- Envelope composition
----------------------------------------------------------
-- conv = { from = native->amplitude, to = amplitude->native, pan_sign = +/-1 }
function M.neutral_native(param, conv)
    if param == "volume" then return conv.to(1) end
    return 0
end

function M.compose_native(param, native, d, conv)
    if param == "volume" then
        local amp = conv.from(native)
        return conv.to(amp * M.db_to_gain(d)), false
    elseif param == "pan" then
        local s = conv.pan_sign or 1
        local p, c = clamp(s * native + d / 100, -1, 1)
        return s * p, c
    end
    return native + d, false
end

-- env_plan : { pts = sorted random points, curve = "linear"|"smooth" }
-- tau_end  : output envelope length in tau
-- orig     : nil (no original envelope) or
--            { taus = { output tau of original points }, eval = function(tau_out) -> native }
-- Returns points { time, value, shape }, clamped flag.
function M.build_env_points(param, env_plan, tau_end, orig, conv)
    local pts = M.with_anchors(env_plan.pts)
    local out, clamped = {}, false
    if not orig then
        local shape = (env_plan.curve == "smooth") and 2 or 0
        local neutral = M.neutral_native(param, conv)
        for _, p in ipairs(pts) do
            local v, c = M.compose_native(param, neutral, p.d, conv)
            clamped = clamped or c
            out[#out + 1] = { time = p.u * tau_end, value = v, shape = shape }
        end
        return out, clamped
    end
    -- With an existing envelope: union of breakpoints + bounded resampling,
    -- linear segments. This is a sampled approximation, not lossless.
    local times = { 0, tau_end }
    for _, p in ipairs(pts) do times[#times + 1] = p.u * tau_end end
    for _, t in ipairs(orig.taus or {}) do
        if t > 0 and t < tau_end then times[#times + 1] = t end
    end
    table.sort(times)
    local step = math.max(M.ENV_MIN_STEP, tau_end / M.ENV_MAX_SAMPLES)
    local uniq = {}
    for _, t in ipairs(times) do
        if #uniq == 0 or t - uniq[#uniq] > 1e-7 then uniq[#uniq + 1] = t end
    end
    local dense = { uniq[1] }
    for i = 2, #uniq do
        local a, b = uniq[i - 1], uniq[i]
        local n = math.floor((b - a) / step)
        for s = 1, n do dense[#dense + 1] = a + (b - a) * s / (n + 1) end
        dense[#dense + 1] = b
    end
    for _, t in ipairs(dense) do
        local d = M.curve_eval(pts, (tau_end > 0) and (t / tau_end) or 0, env_plan.curve)
        local v, c = M.compose_native(param, orig.eval(t), d, conv)
        clamped = clamped or c
        out[#out + 1] = { time = t, value = v, shape = 0 }
    end
    return out, clamped
end

----------------------------------------------------------
-- Full plan for one clone (pure)
----------------------------------------------------------
-- snap : source snapshot (numbers only are used here)
-- res  : { volume=, pan=, pitch=, playrate= } results from Random.resolve_param
-- Returns plan with .errors (param -> message) and .clamped (param -> true).
function M.build_plan(snap, res, preserve_pitch)
    local sv = M.static_values(snap, res, preserve_pitch)
    local plan = {
        vol = sv.vol, pan = sv.pan, pitch = sv.pitch, rate = sv.rate, ppitch = sv.ppitch,
        errors = sv.errors, clamped = sv.clamped, env = {}, length = snap.len,
    }
    for _, name in ipairs({ "volume", "pan", "pitch", "playrate" }) do
        local r = res[name]
        if r and r.kind == "error" then plan.errors[name] = r.msg end
    end
    local pr = res.playrate
    if pr and pr.kind == "dynamic" then
        if snap.dynrate_block then
            plan.errors.playrate = "Dynamic Playrate not supported: " .. snap.dynrate_block
        else
            local stretch, err = build_stretch(pr.pts, snap)
            if not stretch then
                plan.errors.playrate = err
            else
                plan.stretch = stretch.markers
                plan.rate = stretch.rate
                plan.length = stretch.length
            end
        end
    elseif pr and pr.kind == "static" and not plan.errors.playrate then
        plan.length = snap.len / sv.mult
    end
    for _, name in ipairs({ "volume", "pan", "pitch" }) do
        local r = res[name]
        if r and r.kind == "dynamic" then
            local block = snap.env_block and snap.env_block[name]
            if block then
                plan.errors[name] = block
            else
                plan.env[name] = { pts = r.pts, curve = r.curve }
            end
        end
    end
    -- Fades / snap offset follow the length change.
    local f = (snap.len > 0) and (plan.length / snap.len) or 1
    plan.fadein = (snap.fadein or 0) * f
    plan.fadeout = (snap.fadeout or 0) * f
    -- auto (crossfade) lengths can be negative = "none": keep those as they are
    local fa, fb = snap.fadein_auto or 0, snap.fadeout_auto or 0
    plan.fadein_auto = (fa > 0) and fa * f or fa
    plan.fadeout_auto = (fb > 0) and fb * f or fb
    plan.snapoffs = (snap.snapoffs or 0) * f
    local sum = plan.fadein + plan.fadeout
    if sum > plan.length and sum > 0 then
        local k = plan.length / sum
        plan.fadein, plan.fadeout = plan.fadein * k, plan.fadeout * k
        plan.clamped.fade = true
    end
    return plan
end

return M
