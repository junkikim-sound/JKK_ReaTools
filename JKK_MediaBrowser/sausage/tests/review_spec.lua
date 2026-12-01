-- @noindex
-- Phase 4 checks for the logic inside ui/windows/sausage_merge.lua.
-- Drawing needs ReaImGui, so only the parts that do not draw are exercised
-- here: session setup, regrouping, manual ticks and the custom output name.
--   lua sausage/tests/review_spec.lua

package.path = './?.lua;' .. package.path

-- Minimal REAPER stand-in. The window module only touches reaper inside its
-- draw functions, but requiring ui.i18n reaches for a few globals.
rawset(_G, 'reaper', setmetatable({
  GetResourcePath = function() return '.' end,
  get_config_var_string = function() return false, '' end,
  GetExtState = function() return '' end,
  SetExtState = function() end,
  HasExtState = function() return false end,
}, { __index = function() return nil end }))

local failures, checks = 0, 0
local function check(label, actual, expected)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print(string.format('FAIL  %s\n        got      %s\n        expected %s',
      label, tostring(actual), tostring(expected)))
  end
end

local ok, Review = pcall(require, 'ui.windows.sausage_merge')
if not ok then
  print('SKIP  ui/windows/sausage_merge.lua needs REAPER: ' .. tostring(Review))
  print('\n0 checks, 0 failed')
  return
end

local Job = require('sausage.job')

local function item(name, folder, seconds)
  return {
    path = (folder or 'D:/SFX') .. '/' .. name,
    filename = name,
    technical = { sample_rate = 48000, bit_depth = 24, channels = 2,
      duration_seconds = seconds or 2 },
  }
end

local state = {}
local items = {
  item('Hit 01.wav'), item('Hit 02.wav'), item('Hit 03.wav'),
  item('Crash 01.wav'), item('Crash 02.wav'),
  item('Long Loop 01.wav', nil, 120), item('Long Loop 02.wav', nil, 120),
  item('Lonely.wav'),
}

----------------------------------------------------------------------
print('-- session')
----------------------------------------------------------------------

local session = Review.open(state, nil, 'displayed', items)
check('window opens', state.sausage_window_open, true)
check('two groups proposed', #session.groups, 2)
check('output folder defaults beside the sources', session.output_dir, 'D:/SFX/_Sausage')
check('long files excluded by the length filter', (function()
  for _, entry in ipairs(session.excluded) do
    if entry.reason == 'too_long' then return true end
  end
  return false
end)(), true)

----------------------------------------------------------------------
print('-- manual ticks')
----------------------------------------------------------------------

session.skipped['D:/SFX/Hit 03.wav'] = true
Review.recompute(state)
local hits
for _, group in ipairs(session.groups) do
  if group.stem_key == 'hit' then hits = group end
end
check('unticked member leaves the group', #hits.members, 2)
check('output name follows the new count', session.names[hits.key][1], 'Hit x2.wav')

session.skipped['D:/SFX/Hit 02.wav'] = true
Review.recompute(state)
check('a group that drops below two disappears', #session.groups, 1)

session.skipped = {}
Review.recompute(state)
check('untick undone restores the group', #session.groups, 2)

----------------------------------------------------------------------
print('-- options change the proposal')
----------------------------------------------------------------------

session.options.max_duration = 0
Review.recompute(state)
check('turning the length filter off brings the loops back', #session.groups, 3)

session.options.max_duration = 30
session.options.min_group = 3
Review.recompute(state)
check('a higher minimum drops the pair', #session.groups, 1)
session.options.min_group = 2
Review.recompute(state)

----------------------------------------------------------------------
print('-- custom output name')
----------------------------------------------------------------------

local group = session.groups[1]
group.custom_name = 'My own name'
local planned = select(1, Job.begin({ group }, {
  output_dir = (os.getenv('TEMP') or '.'):gsub('\\', '/') .. '/jkk_sausage_review',
}))
check('typed name is used', planned and planned.tasks[1].name, 'My own name.wav')
group.custom_name = nil

----------------------------------------------------------------------
print('-- remembered options')
----------------------------------------------------------------------

local wrote = false
local prefs_state = { layout_profiles = {}, save_layout_profiles = function() wrote = true end }
local first = Review.open(prefs_state, nil, 'displayed', items)
first.options.strip_take = true
first.options.max_duration = 12
first.output.gap_seconds = 0.5
first.replace = true
Review.close(prefs_state)
check('the preferences file was written', wrote, true)
check('a grouping option is stored', prefs_state.layout_profiles.sausage.strip_take, true)
check('an output option is stored', prefs_state.layout_profiles.sausage.gap_seconds, 0.5)
check('replace mode is never stored', prefs_state.layout_profiles.sausage.replace, nil)

local second = Review.open(prefs_state, nil, 'displayed', items)
check('grouping options come back', second.options.max_duration, 12)
check('output options come back', second.output.gap_seconds, 0.5)
check('take tails come back', second.options.strip_take, true)
check('replace mode starts off every time', second.replace, false)

prefs_state.layout_profiles.sausage = { max_duration = 'nonsense' }
local third = Review.open(prefs_state, nil, 'displayed', items)
check('a corrupt preference is ignored', third.options.max_duration, 30)

----------------------------------------------------------------------
print('-- replace confirmation')
----------------------------------------------------------------------

local confirm_state = {}
local confirming = Review.open(confirm_state, nil, 'displayed', items)
confirming.replace = true
Review.start(confirm_state, nil)
check('the first press only asks', confirming.confirm ~= nil, true)
check('nothing was started', confirming.job, nil)
check('the warning counts the originals', confirming.confirm.files > 1, true)

-- Touching the options recounts, so a stale confirmation must not survive.
Review.recompute(confirm_state)
check('a changed proposal drops the confirmation', confirming.confirm, nil)

----------------------------------------------------------------------
print('-- draw smoke test')
----------------------------------------------------------------------

-- A fake ImGui that type-checks the arguments REAPER would reject. This is
-- what catches calls like BeginChild(ctx, id, w, h, true): its fifth argument
-- is a ChildFlags number, never a boolean.
local function expect(condition, message)
  if not condition then error(message, 2) end
end

local imgui = {
  ImGui_Begin = function(_, name, open, flags)
    expect(type(name) == 'string', 'Begin name')
    expect(flags == nil or type(flags) == 'number', 'Begin flags')
    return true, open
  end,
  ImGui_End = function() end,
  ImGui_BeginChild = function(_, id, w, h, flags, window_flags)
    expect(type(id) == 'string', 'BeginChild id')
    expect(type(w) == 'number' and type(h) == 'number', 'BeginChild size')
    expect(type(flags) == 'number', 'BeginChild child_flags must be a number')
    expect(window_flags == nil or type(window_flags) == 'number', 'BeginChild window_flags')
    return true
  end,
  ImGui_EndChild = function() end,
  ImGui_Checkbox = function(_, label, value)
    expect(type(label) == 'string', 'Checkbox label')
    expect(type(value) == 'boolean', 'Checkbox value must be a boolean')
    return false, value
  end,
  ImGui_InputText = function(_, label, value, flags)
    expect(type(label) == 'string', 'InputText label')
    expect(type(value) == 'string', 'InputText value must be a string')
    expect(flags == nil or type(flags) == 'number', 'InputText flags')
    return false, value
  end,
  ImGui_InputInt = function(_, label, value, step, fast)
    expect(type(label) == 'string', 'InputInt label')
    expect(math.type(value) == 'integer', 'InputInt value must be an integer')
    expect(step == nil or type(step) == 'number', 'InputInt step')
    expect(fast == nil or type(fast) == 'number', 'InputInt step_fast')
    return false, value
  end,
  ImGui_SliderInt = function(_, label, value, low, high)
    expect(type(label) == 'string', 'SliderInt label')
    expect(math.type(value) == 'integer', 'SliderInt value must be an integer')
    expect(type(low) == 'number' and type(high) == 'number', 'SliderInt range')
    return false, value
  end,
  ImGui_SliderDouble = function(_, label, value, low, high, format)
    expect(type(label) == 'string', 'SliderDouble label')
    expect(type(value) == 'number', 'SliderDouble value')
    expect(type(low) == 'number' and type(high) == 'number', 'SliderDouble range')
    expect(format == nil or type(format) == 'string', 'SliderDouble format')
    return false, value
  end,
  ImGui_Button = function(_, label, w, h)
    expect(type(label) == 'string', 'Button label')
    expect(w == nil or type(w) == 'number', 'Button width')
    expect(h == nil or type(h) == 'number', 'Button height')
    return false
  end,
  ImGui_TreeNode = function(_, label)
    expect(type(label) == 'string', 'TreeNode label')
    return true
  end,
  ImGui_TreePop = function() end,
  ImGui_Text = function(_, text) expect(type(text) == 'string', 'Text') end,
  ImGui_TextDisabled = function(_, text) expect(type(text) == 'string', 'TextDisabled') end,
  ImGui_TextWrapped = function(_, text) expect(type(text) == 'string', 'TextWrapped') end,
  ImGui_TextColored = function(_, color, text)
    expect(type(color) == 'number', 'TextColored color')
    expect(type(text) == 'string', 'TextColored text')
  end,
  ImGui_ProgressBar = function(_, fraction, w, h, overlay)
    expect(type(fraction) == 'number', 'ProgressBar fraction')
    expect(type(w) == 'number' and type(h) == 'number', 'ProgressBar size')
    expect(overlay == nil or type(overlay) == 'string', 'ProgressBar overlay')
  end,
  ImGui_SameLine = function(_, offset, spacing)
    expect(offset == nil or type(offset) == 'number', 'SameLine offset')
    expect(spacing == nil or type(spacing) == 'number', 'SameLine spacing')
  end,
  ImGui_Separator = function() end,
  ImGui_PushID = function(_, id)
    expect(type(id) == 'string' or type(id) == 'number', 'PushID')
  end,
  ImGui_PopID = function() end,
  ImGui_SetNextItemWidth = function(_, w) expect(type(w) == 'number', 'SetNextItemWidth') end,
  ImGui_SetNextWindowSize = function(_, w, h, cond)
    expect(type(w) == 'number' and type(h) == 'number', 'SetNextWindowSize')
    expect(cond == nil or type(cond) == 'number', 'SetNextWindowSize cond')
  end,
  ImGui_SetNextWindowSizeConstraints = function(_, min_w, min_h, max_w, max_h)
    expect(type(min_w) == 'number' and type(min_h) == 'number', 'constraints min')
    expect(type(max_w) == 'number' and type(max_h) == 'number', 'constraints max')
    expect(max_w > min_w and max_h > min_h, 'constraints must leave room')
  end,
  ImGui_AlignTextToFramePadding = function() end,
  ImGui_GetCursorPosX = function() return 8 end,
  ImGui_SetCursorPosX = function(_, x) expect(type(x) == 'number', 'SetCursorPosX') end,
  ImGui_GetCursorPosY = function() return 40 end,
  ImGui_SetCursorPosY = function(_, y) expect(type(y) == 'number', 'SetCursorPosY') end,
  ImGui_GetTextLineHeight = function() return 14 end,
  ImGui_GetContentRegionAvail = function() return 820, 540 end,
  ImGui_GetWindowPos = function() return 100, 80 end,
  ImGui_GetWindowSize = function() return 1040, 660 end,
  ImGui_SetNextWindowPos = function(_, x, y, cond, px, py)
    expect(type(x) == 'number' and type(y) == 'number', 'SetNextWindowPos')
    expect(cond == nil or type(cond) == 'number', 'SetNextWindowPos cond')
    expect(px == nil or type(px) == 'number', 'SetNextWindowPos pivot x')
    expect(py == nil or type(py) == 'number', 'SetNextWindowPos pivot y')
  end,
  ImGui_WindowFlags_NoTitleBar = function() return 1 end,
  ImGui_WindowFlags_NoInputs = function() return 2 end,
  ImGui_WindowFlags_AlwaysAutoResize = function() return 4 end,
  ImGui_WindowFlags_NoFocusOnAppearing = function() return 8 end,
  ImGui_Cond_FirstUseEver = function() return 4 end,
  ImGui_ChildFlags_Borders = function() return 1 end,
  ImGui_BeginDisabled = function(_, on) expect(type(on) == 'boolean', 'BeginDisabled') end,
  ImGui_EndDisabled = function() end,
  ImGui_IsItemHovered = function() return false end,
  ImGui_IsWindowFocused = function(_, flags)
    expect(flags == nil or type(flags) == 'number', 'IsWindowFocused flags')
    return true
  end,
  ImGui_IsKeyPressed = function(_, key, repeating)
    expect(type(key) == 'number', 'IsKeyPressed key')
    expect(repeating == nil or type(repeating) == 'boolean', 'IsKeyPressed repeat')
    return false
  end,
  ImGui_Key_Escape = function() return 27 end,
  ImGui_FocusedFlags_RootAndChildWindows = function() return 3 end,
  ImGui_SetTooltip = function(_, text) expect(type(text) == 'string', 'SetTooltip') end,
}
for name, fn in pairs(imgui) do rawget(_G, 'reaper')[name] = fn end

package.loaded['ui.window.chrome'] = {
  flags = function() return 0 end,
  header = function() return false end,
}
package.loaded['ui.windows.sausage_merge'] = nil
local Window = require('ui.windows.sausage_merge')

local draw_state = {}
Window.open(draw_state, nil, 'displayed', items)

local drew, draw_error = pcall(Window.draw, 'ctx', draw_state, nil)
check('idle window draws', drew and (draw_state.sausage.notice == nil), true)
if draw_state.sausage.notice then print('        notice: ' .. tostring(draw_state.sausage.notice)) end
if not drew then print('        error: ' .. tostring(draw_error)) end

-- with the replace confirmation up, which adds the notice overlay
draw_state.sausage.replace = true
Window.start(draw_state, nil)
local drew_confirm, confirm_err = pcall(Window.draw, "ctx", draw_state, nil)
if not drew_confirm then print("        error: "..tostring(confirm_err)) end
check('the confirmation notice draws', drew_confirm and (draw_state.sausage.notice == nil), true)
if draw_state.sausage.notice then print('        notice: ' .. tostring(draw_state.sausage.notice)) end
draw_state.sausage.confirm, draw_state.sausage.replace = nil, false

-- and again while a merge is running, which greys the panels out
draw_state.sausage.job = { tasks = { { name = 'x', bytes = 1 } }, index = 1,
  written = 0, total = 1, results = {}, options = {}, clock = 0 }
local drew_busy = pcall(Window.draw, 'ctx', draw_state, nil)
check('running window draws', drew_busy and (draw_state.sausage.notice == nil), true)
if draw_state.sausage.notice then print('        notice: ' .. tostring(draw_state.sausage.notice)) end
draw_state.sausage.job = nil

-- and once more after a run, when the report panel and the Open Result
-- Folder button appear
draw_state.sausage.report = 'line one\n\nline two'
draw_state.sausage.report_lines = { 'line one', '', 'line two' }
draw_state.sausage.results = { { ok = true, target = 'D:/SFX/_Sausage/Hit x3.wav' } }
-- With a notice beside the buttons, which is the row the message is centred on.
local message = '2 / 2 written, 0 failed'
draw_state.sausage.notice = message
local drew_done = pcall(Window.draw, 'ctx', draw_state, nil)
local after_draw = draw_state.sausage.notice
draw_state.sausage.notice = nil
check('finished window draws', drew_done and after_draw == message, true)
if after_draw ~= message then print('        notice: ' .. tostring(after_draw)) end

-- changing an option drops the stale report so a new merge can be started
draw_state.sausage.options.max_duration = 12
Window.recompute(draw_state)
check('a changed proposal clears the report', draw_state.sausage.report, nil)

----------------------------------------------------------------------
print(string.format('\n%d checks, %d failed', checks, failures))
if failures > 0 then os.exit(1) end
