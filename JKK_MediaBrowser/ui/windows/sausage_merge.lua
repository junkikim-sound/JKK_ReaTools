-- @noindex
-- JKK Media Browser | Variation merge (sausage) review window.
--
-- Opened from the results right-click menu. Shows what the grouping engine
-- proposes, lets the user correct it, and only then runs the batch. Nothing
-- is written until Merge is pressed, and in this phase nothing is ever
-- deleted: the originals stay where they are.
--
-- Spec: docs/sausage_merge_spec.md section 7.

local T = require('ui.i18n').T -- JKK i18n: long explanatory text only
local WindowChrome = require('ui.window.chrome')
local Grouping = require('sausage.grouping')
local Naming = require('sausage.naming')
local Job = require('sausage.job')

local M = {}

M.WINDOW_W, M.WINDOW_H = 1040, 660
M.MIN_W, M.MIN_H = 760, 460
M.MAX_W, M.MAX_H = 2400, 1600
M.OPTIONS_W = 300
M.LABEL_W = 150              -- every field control starts at this x
M.FIELD_W = 118              -- sliders and number boxes share one width
M.BOTTOM_H = 38              -- just the button row, no dead space under it
M.BUTTON_H = 28
M.REPORT_H = 170             -- report panel under the proposal table
M.BUDGET = 2 * 1024 * 1024   -- bytes copied per UI frame

local function has(name) return type(reaper[name]) == 'function' end

-- ImGui_BeginDisabled is not in every ReaImGui build; greying out is optional.
local function disabled(ctx, on)
  if on and has('ImGui_BeginDisabled') then reaper.ImGui_BeginDisabled(ctx, true) return true end
  return false
end
local function enabled_again(ctx, pushed)
  if pushed and has('ImGui_EndDisabled') then reaper.ImGui_EndDisabled(ctx) end
end
local function cond_first_use()
  return has('ImGui_Cond_FirstUseEver') and reaper.ImGui_Cond_FirstUseEver() or 0
end

-- BeginChild's fifth argument is a ChildFlags NUMBER, never a boolean, and
-- the border flag was renamed between ReaImGui builds.
local function child_flags()
  local r = reaper
  local flags = 0
  if has('ImGui_ChildFlags_Borders') then flags = flags | r.ImGui_ChildFlags_Borders()
  elseif has('ImGui_ChildFlags_Border') then flags = flags | r.ImGui_ChildFlags_Border()
  else flags = flags | 1 end
  if has('ImGui_ChildFlags_AlwaysUseWindowPadding') then
    flags = flags | r.ImGui_ChildFlags_AlwaysUseWindowPadding()
  end
  return flags
end

local function parent_folder(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$')
end

----------------------------------------------------------------------
-- state
----------------------------------------------------------------------

local function defaults()
  local options = Grouping.options({})
  options.adapter = nil
  return options
end

-- The merge options the window owns on top of the grouping ones.
local function output_defaults()
  return {
    gap_seconds = 1.0,
    markers = true,
    count_token = true,
    coding_history = true,
  }
end

function M.state(state)
  return state and state.sausage
end

-- The options the window reopens with. Two things are deliberately NOT
-- remembered: the output folder (it belongs to the files being merged, not
-- to the last run) and replace mode (a destructive choice should be made on
-- purpose every time).
local REMEMBERED_GROUPING = { 'strip_numeric', 'strip_take', 'strip_alpha',
  'same_folder', 'match_groups', 'max_duration', 'exclude_keywords',
  'min_group', 'max_group' }
local REMEMBERED_OUTPUT = { 'gap_seconds', 'markers', 'count_token', 'coding_history' }

local function load_preferences(state, session)
  local saved = state and state.layout_profiles and state.layout_profiles.sausage
  if type(saved) ~= 'table' then return end
  for _, key in ipairs(REMEMBERED_GROUPING) do
    if saved[key] ~= nil and type(saved[key]) == type(session.options[key]) then
      session.options[key] = saved[key]
    end
  end
  for _, key in ipairs(REMEMBERED_OUTPUT) do
    if saved[key] ~= nil and type(saved[key]) == type(session.output[key]) then
      session.output[key] = saved[key]
    end
  end
end

-- Saved when the window closes or a merge starts, not on every click: a
-- slider drag would otherwise rewrite the preferences file every frame.
function M.save_preferences(state)
  local session = M.state(state)
  local profiles = state and state.layout_profiles
  if not session or type(profiles) ~= 'table' then return end
  local store = {}
  for _, key in ipairs(REMEMBERED_GROUPING) do store[key] = session.options[key] end
  for _, key in ipairs(REMEMBERED_OUTPUT) do store[key] = session.output[key] end
  profiles.sausage = store
  if type(state.save_layout_profiles) == 'function' then pcall(state.save_layout_profiles) end
end

function M.open(state, model, scope, items)
  local session = {
    scope = scope,
    items = items or {},
    options = defaults(),
    output = output_defaults(),
    replace = false,     -- mode B: put the merged file where the sources were
    skipped = {},        -- member paths the user unticked
    disabled = {},       -- group keys the user unticked
    renamed = {},        -- group key -> output name typed by the user
    expanded = {},
    output_dir = nil,
    job = nil,
    report = nil,
    notice = nil,
  }
  state.sausage = session
  load_preferences(state, session)

  -- Default output folder: a _Sausage folder beside the sources.
  local first = session.items[1]
  local folder = first and parent_folder(first.path)
  session.output_dir = folder and (folder .. '/_Sausage') or ''

  M.recompute(state)
  state.sausage_window_open = true
  return session
end

function M.close(state)
  M.save_preferences(state)
  state.sausage_window_open = false
end

----------------------------------------------------------------------
-- grouping
----------------------------------------------------------------------

-- Grouping is pure and reads nothing from disk, so every option change can
-- simply regroup the whole set (spec 4.3).
function M.recompute(state)
  local session = M.state(state)
  if not session then return end

  local groups, excluded, stats = Grouping.group(session.items, session.options)

  -- Apply the member ticks the user changed by hand, then rebuild the parts.
  local kept = {}
  for _, group in ipairs(groups) do
    local members = {}
    for _, member in ipairs(group.members) do
      if not session.skipped[member.path] then members[#members + 1] = member end
    end
    if #members >= math.max(2, session.options.min_group or 2) then
      group.members = members
      group.parts = Grouping.split_members(members, session.options.max_group)
      group.split = #group.parts > 1
      kept[#kept + 1] = group
    end
  end

  session.groups = kept
  session.excluded = excluded
  session.stats = stats
  -- The proposal changed, so the previous run's report no longer describes
  -- it: drop it and let the button offer a merge again. A pending replace
  -- confirmation counted the old proposal, so it goes too.
  session.report, session.report_lines, session.results = nil, nil, nil
  session.confirm, session.confirmed = nil, nil
  session.names = {}
  local naming = { count_token = session.output.count_token }
  for _, group in ipairs(kept) do
    session.names[group.key] = Naming.for_group(group, naming)
  end
end

local function enabled_groups(session)
  local list = {}
  for _, group in ipairs(session.groups or {}) do
    if not session.disabled[group.key] then list[#list + 1] = group end
  end
  return list
end

local function totals(session)
  local groups, files, outputs = 0, 0, 0
  for _, group in ipairs(enabled_groups(session)) do
    groups = groups + 1
    files = files + #group.members
    outputs = outputs + #group.parts
  end
  return groups, files, outputs
end

----------------------------------------------------------------------
-- running
----------------------------------------------------------------------

function M.start(state, model)
  local session = M.state(state)
  if not session or session.job then return end
  local groups = enabled_groups(session)
  if #groups == 0 then
    session.notice = T('Nothing is ticked to merge.')
    return
  end
  local replace = session.replace == true
  if not replace and (session.output_dir or '') == '' then
    session.notice = T('Choose an output folder first.')
    return
  end

  -- Mode B removes the originals. Ask once, in the window, before anything
  -- is written (spec 5).
  if replace and not session.confirmed then
    local files = 0
    for _, group in ipairs(groups) do files = files + #group.members end
    -- The warning lives in its own little window (draw_confirm_notice), not
    -- beside the buttons where it wrapped onto two lines.
    session.confirm = { files = files, outputs = #groups }
    return
  end
  session.confirm, session.confirmed = nil, nil
  M.save_preferences(state)

  if replace then
    -- REAPER may still hold a PCM_source for a file we are about to move;
    -- the same release the metadata writer uses.
    local sources = {}
    for _, group in ipairs(groups) do
      for _, member in ipairs(group.members) do sources[member.path] = true end
    end
    local ok, Edit = pcall(require, 'ui.metadata.edit_actions')
    if ok and type(Edit.release_jkk_sources) == 'function' then
      pcall(Edit.release_jkk_sources, state, sources)
    end
  end

  -- The name the user typed wins over the generated one.
  for _, group in ipairs(groups) do
    local custom = session.renamed[group.key]
    if custom and custom ~= '' and #group.parts == 1 then
      group.custom_name = custom
    else
      group.custom_name = nil
    end
  end

  local Sync = require('sausage.catalog_sync')
  local mode = replace and Job.REPLACE or Job.COLLECT
  local job, err = Job.begin(groups, {
    mode = mode,
    allow_replace = replace,
    output_dir = session.output_dir,
    excluded = session.excluded,
    naming = { count_token = session.output.count_token },
    -- Index each output as it lands, so a cancelled batch still leaves the
    -- catalog describing exactly what is on disk.
    commit = model and Sync.available(model)
      and function(result) return Sync.commit(model, result, mode) end or nil,
    writer = {
      gap_seconds = session.output.gap_seconds,
      markers = session.output.markers,
      count_token = session.output.count_token,
      coding_history = session.output.coding_history,
    },
  })
  if not job then
    session.notice = tostring(err)
    return
  end
  session.job = job
  session.report = nil
  session.notice = nil
end

-- Show the finished files in the file manager, with the first result
-- selected, exactly like the results list's Show in Explorer.
function M.reveal(state)
  local session = M.state(state)
  if not session then return end
  local first
  for _, result in ipairs(session.results or {}) do
    if result.ok then first = result.target break end
  end
  if first then
    local ok, err = require('ui.actions.open_parent_folder').open(first, reaper)
    if not ok then session.notice = tostring(err) end
    return
  end
  local folder = session.output_dir
  if folder and folder ~= '' and type(reaper.CF_ShellExecute) == 'function' then
    pcall(reaper.CF_ShellExecute, folder)
  end
end

local function keep_report(session, job)
  session.report = Job.report(job)
  session.report_lines = {}
  for line in (session.report .. '\n'):gmatch('([^\n]*)\n') do
    session.report_lines[#session.report_lines + 1] = line
  end
  session.results = job.results
end

function M.cancel(state)
  local session = M.state(state)
  if session and session.job then
    Job.cancel(session.job)
    keep_report(session, session.job)
    session.job = nil
    session.notice = T('Merge cancelled. Files already written were kept.')
  end
end

-- Each output is indexed by the job's commit hook the moment it lands. This
-- only adds up what happened and keeps the orphan list for the adopt button.
local function sync_catalog(session, model)
  session.sync = nil
  if not model then return end
  local Sync = require('sausage.catalog_sync')
  if not Sync.available(model) then
    session.notice = tostring(session.notice or '') .. '  |  DB: not a SQLite catalog'
    return
  end
  local added, failed = 0, 0
  for _, result in ipairs(session.results or {}) do
    if result.ok and not result.orphan then
      if result.committed == false then failed = failed + 1 else added = added + 1 end
    end
  end
  local plan = Sync.plan(model, session.results)
  session.sync = { plan = plan, added = added }
  local parts = {}
  if added > 0 then parts[#parts + 1] = string.format('%d added to the database', added) end
  if failed > 0 then parts[#parts + 1] = string.format('%d database update(s) failed', failed) end
  if #plan.orphans > 0 then
    parts[#parts + 1] = string.format('%d file(s) are outside every library folder', #plan.orphans)
  end
  if #parts > 0 then
    session.notice = tostring(session.notice or '') .. '  |  ' .. table.concat(parts, ', ')
  end
end

-- Called once per UI frame from the app loop.
function M.tick(state, model)
  local session = M.state(state)
  if not session or not session.job then return end
  local done, err = Job.step(session.job, M.BUDGET)
  if err and not done then
    session.notice = tostring(err)
    keep_report(session, session.job)
    session.job = nil
    return
  end
  if done then
    local job = session.job
    keep_report(session, job)
    session.job = nil
    local made, total, failed = Job.counts(job)
    session.notice = string.format('%d / %d written, %d failed', made, total, failed)
    local synced, why = pcall(sync_catalog, session, model)
    if not synced then session.notice = session.notice .. '  |  DB: ' .. tostring(why) end
    local path = (session.output_dir or '') ~= '' and
      (session.output_dir .. '/_sausage_report_' .. os.date('%Y%m%d_%H%M%S') .. '.txt') or nil
    if path then
      local written = Job.write_report(job, path)
      session.report_path = written or nil
    end
  end
end

function M.cancel_pending(state)
  M.cancel(state)
end

----------------------------------------------------------------------
-- options panel
----------------------------------------------------------------------

local function checkbox(ctx, label, value, id)
  local changed, result = reaper.ImGui_Checkbox(ctx, label .. '##' .. id, value and true or false)
  return changed, result
end

-- Label on the left, control on the right, every control starting at the
-- same x whatever the label's length. The control itself carries no text,
-- so nothing is clipped on the right.
local function field(ctx, label, width)
  local r = reaper
  if has('ImGui_AlignTextToFramePadding') then r.ImGui_AlignTextToFramePadding(ctx) end
  r.ImGui_Text(ctx, label)
  r.ImGui_SameLine(ctx, M.LABEL_W, 0)
  r.ImGui_SetNextItemWidth(ctx, width or M.FIELD_W)
end

local function tooltip(ctx, text)
  if has('ImGui_IsItemHovered') and reaper.ImGui_IsItemHovered(ctx) and has('ImGui_SetTooltip') then
    reaper.ImGui_SetTooltip(ctx, text)
  end
end

-- The output path is long, so it gets the full window width above the two
-- panels instead of being squeezed into the options column.
local function draw_output(ctx, session)
  local r = reaper
  local browse = has('JS_Dialog_BrowseForFolder')
  local button_w = browse and 96 or 0
  local available = has('ImGui_GetContentRegionAvail')
    and select(1, r.ImGui_GetContentRegionAvail(ctx)) or 640

  local replace = session.replace == true

  if has('ImGui_AlignTextToFramePadding') then r.ImGui_AlignTextToFramePadding(ctx) end
  r.ImGui_Text(ctx, 'OUTPUT')
  r.ImGui_SameLine(ctx, M.LABEL_W, 0)
  -- In replace mode the output goes next to its sources, so the folder box
  -- has nothing to say.
  local greyed = disabled(ctx, replace)
  r.ImGui_SetNextItemWidth(ctx, math.max(220, available - M.LABEL_W - button_w - 12))
  local edited, folder = r.ImGui_InputText(ctx, '##sausage_out',
    replace and T('(next to each source file)') or (session.output_dir or ''))
  if edited and not replace then session.output_dir = folder end
  if browse then
    r.ImGui_SameLine(ctx, 0, 8)
    if r.ImGui_Button(ctx, 'Browse...##sausage_browse', button_w, 0) and not replace then
      local ok, picked = r.JS_Dialog_BrowseForFolder('Sausage output folder', session.output_dir or '')
      if ok == 1 and picked and picked ~= '' then session.output_dir = picked:gsub('\\', '/') end
    end
  end
  enabled_again(ctx, greyed)

  local changed, value = r.ImGui_Checkbox(ctx,
    T('Replace the originals') .. '##sausage_replace', replace)
  if changed then
    session.replace = value
    session.confirm, session.confirmed = nil, nil
  end
  r.ImGui_SameLine(ctx, 0, 12)
  if replace then
    r.ImGui_TextColored(ctx, 0xE0A030FF,
      T('Sources go to the recycle bin after the merged file is written.'))
  else
    r.ImGui_TextDisabled(ctx, T('Originals are kept where they are.'))
  end
end

local function draw_options(ctx, state, session)
  local r = reaper
  local options, output = session.options, session.output
  local dirty = false

  r.ImGui_TextDisabled(ctx, 'WHAT COUNTS AS A VARIATION')
  local changed, value = checkbox(ctx, T('Number tail (Hit 01)'), options.strip_numeric, 'num')
  if changed then options.strip_numeric = value; dirty = true end
  changed, value = checkbox(ctx, T('take / version tail (Hit_v2)'), options.strip_take, 'take')
  if changed then options.strip_take = value; dirty = true end
  changed, value = checkbox(ctx, T('Single letter tail (Hit A)'), options.strip_alpha, 'alpha')
  if changed then options.strip_alpha = value; dirty = true end
  tooltip(ctx, T('Usually A and B are different sounds, not variations. Turn this on only for libraries that use letters for variations.'))

  r.ImGui_Separator(ctx)
  r.ImGui_TextDisabled(ctx, 'GROUPING')
  changed, value = checkbox(ctx, T('Same folder only'), options.same_folder, 'folder')
  if changed then options.same_folder = value; dirty = true end
  changed, value = checkbox(ctx, T('Same Library / Category / SubCategory'), options.match_groups, 'meta')
  if changed then options.match_groups = value; dirty = true end

  local limits = Grouping.DURATION_LIMITS
  field(ctx, T('Max length (s)'))
  local slid, seconds = r.ImGui_SliderInt(ctx, '##sausage_len',
    math.floor(options.max_duration or limits.default), 0, limits.max)
  if slid then options.max_duration = seconds; dirty = true end
  tooltip(ctx, T('A long file is almost always a loop or a sausage someone already made. Neither may be merged again. 0 turns the filter off.'))

  field(ctx, T('Exclude words'))
  local typed, keywords = r.ImGui_InputText(ctx, '##sausage_kw', options.exclude_keywords or '')
  if typed then options.exclude_keywords = keywords; dirty = true end

  field(ctx, T('Min files'))
  local min_changed, min_value = r.ImGui_InputInt(ctx, '##sausage_min',
    math.floor(options.min_group or 2), 0, 0)
  tooltip(ctx, T('A group with fewer files than this is left alone.'))
  if min_changed then options.min_group = math.max(2, min_value); dirty = true end

  field(ctx, T('Max files'))
  local max_changed, max_value = r.ImGui_InputInt(ctx, '##sausage_max',
    math.floor(options.max_group or 64), 0, 0)
  tooltip(ctx, T('A group with more files than this is split into several output files.'))
  if max_changed then options.max_group = math.max(2, max_value); dirty = true end

  r.ImGui_Separator(ctx)
  r.ImGui_TextDisabled(ctx, 'OUTPUT FILE')
  -- Stored in seconds, shown in 0.1 s steps (spec 6.5).
  field(ctx, T('Gap (sec)'))
  local gap_changed, gap = r.ImGui_SliderDouble(ctx, '##sausage_gap',
    tonumber(output.gap_seconds) or 1.0, 0.0, 3.0, '%.1f')
  if gap_changed then output.gap_seconds = math.floor(gap * 10 + 0.5) / 10 end
  changed, value = checkbox(ctx, T('Marker at each variation'), output.markers, 'cue')
  if changed then output.markers = value end
  changed, value = checkbox(ctx, T('Variation count in the name'), output.count_token, 'token')
  tooltip(ctx, T('Writes x4 for four variations into the file name and the Description.'))
  if changed then output.count_token = value; dirty = true end

  if dirty then M.recompute(state) end
end

----------------------------------------------------------------------
-- group tree
----------------------------------------------------------------------

local function warning_text(group)
  if not group.warnings or #group.warnings == 0 then return nil end
  local labels = {
    duplicate_tail = T('duplicate numbers'),
    duration_spread = T('very different lengths'),
    unknown_duration = T('length unknown'),
    unknown_format = T('format unknown'),
    split = T('split into parts'),
  }
  local parts = {}
  for _, warning in ipairs(group.warnings) do parts[#parts + 1] = labels[warning] or warning end
  return table.concat(parts, ', ')
end

local function draw_group(ctx, state, session, group, index)
  local r = reaper
  local names = session.names[group.key] or {}
  local on = not session.disabled[group.key]

  r.ImGui_PushID(ctx, 'sausage_group_' .. index)
  local changed, ticked = r.ImGui_Checkbox(ctx, '##on', on)
  if changed then session.disabled[group.key] = (not ticked) or nil end
  r.ImGui_SameLine(ctx, 0, 6)

  local label = (session.renamed[group.key] or names[1] or group.stem_raw or '?')
  if #group.parts > 1 then
    label = string.format('%s  (%d parts)', label, #group.parts)
  end
  local open = r.ImGui_TreeNode(ctx, string.format('%s##node', label))
  r.ImGui_SameLine(ctx, 0, 10)
  r.ImGui_TextDisabled(ctx, string.format('%d files', #group.members))

  local warning = warning_text(group)
  if warning then
    r.ImGui_SameLine(ctx, 0, 10)
    r.ImGui_TextColored(ctx, 0xE0A030FF, warning)
  end

  if open then
    if #group.parts == 1 then
      field(ctx, T('Output name'), 420)
      local typed, name = r.ImGui_InputText(ctx, '##rename',
        session.renamed[group.key] or names[1] or '')
      if typed then session.renamed[group.key] = name end
    else
      for part = 1, #group.parts do
        r.ImGui_TextDisabled(ctx, string.format('%d. %s', part, names[part] or ''))
      end
    end
    for position, member in ipairs(group.members) do
      r.ImGui_PushID(ctx, position)
      local member_on = not session.skipped[member.path]
      local member_changed, member_ticked = r.ImGui_Checkbox(ctx, '##member', member_on)
      if member_changed then
        session.skipped[member.path] = (not member_ticked) or nil
        M.recompute(state)
      end
      r.ImGui_SameLine(ctx, 0, 6)
      r.ImGui_Text(ctx, string.format('%2d. %s', position, member.filename or member.path))
      if member.duration then
        r.ImGui_SameLine(ctx, 0, 10)
        r.ImGui_TextDisabled(ctx, string.format('%.2f s', member.duration))
      end
      r.ImGui_PopID(ctx)
    end
    r.ImGui_TreePop(ctx)
  end
  r.ImGui_PopID(ctx)
end

----------------------------------------------------------------------

local function draw_contents(ctx, state, session, model)
  local r = reaper
  local running = session.job ~= nil

  local greyed_output = disabled(ctx, running)
  draw_output(ctx, session)
  enabled_again(ctx, greyed_output)
  r.ImGui_Separator(ctx)

  if has('ImGui_BeginChild') and r.ImGui_BeginChild(ctx, '##sausage_options', M.OPTIONS_W, -M.BOTTOM_H, child_flags(), 0) then
    local greyed = disabled(ctx, running)
    draw_options(ctx, state, session)
    enabled_again(ctx, greyed)
    r.ImGui_EndChild(ctx)
  end

  r.ImGui_SameLine(ctx, 0, 8)

  if has('ImGui_BeginChild') and r.ImGui_BeginChild(ctx, '##sausage_groups', 0, -M.BOTTOM_H, child_flags(), 0) then
    local report = (not running) and session.report or nil
    local groups, files, outputs = totals(session)
    r.ImGui_Text(ctx, string.format(
      T('%d group(s): %d file(s) become %d file(s)'), groups, files, outputs))
    if session.excluded and #session.excluded > 0 then
      r.ImGui_SameLine(ctx, 0, 12)
      r.ImGui_TextDisabled(ctx, string.format(T('%d left out'), #session.excluded))
    end
    r.ImGui_Separator(ctx)

    -- The proposal table, with the report of the last run underneath it.
    local tree_h = report and -(M.REPORT_H) or 0
    if has('ImGui_BeginChild') and r.ImGui_BeginChild(ctx, '##sausage_tree', 0, tree_h, 0, 0) then
      if #(session.groups or {}) == 0 then
        r.ImGui_TextWrapped(ctx, T('No variation groups found. Loosen the options on the left, or widen the search.'))
      else
        local greyed = disabled(ctx, running)
        for index, group in ipairs(session.groups) do
          draw_group(ctx, state, session, group, index)
        end
        enabled_again(ctx, greyed)
      end
      r.ImGui_EndChild(ctx)
    end

    if report then
      r.ImGui_Separator(ctx)
      if has('ImGui_BeginChild') and r.ImGui_BeginChild(ctx, '##sausage_report', 0, 0, 0, 0) then
        -- Merged into a folder no library covers: offer to adopt the folder.
        local sync = session.sync
        if sync and sync.plan and #sync.plan.orphans > 0 and sync.plan.library_id then
          if r.ImGui_Button(ctx, T('Add the output folder to the database') .. '##sausage_attach', 320, 0) then
            local Sync = require('sausage.catalog_sync')
            local added, why = Sync.attach_folder(model, sync.plan)
            if added then
              session.notice = string.format('%d added to the database', added)
              session.sync = nil
            else
              session.notice = tostring(why)
            end
          end
          r.ImGui_Separator(ctx)
        end
        for _, line in ipairs(session.report_lines or {}) do
          if line == '' then r.ImGui_Text(ctx, ' ') else r.ImGui_Text(ctx, line) end
        end
        r.ImGui_EndChild(ctx)
      end
    end
    r.ImGui_EndChild(ctx)
  end

  r.ImGui_Separator(ctx)

  if running then
    local progress = Job.progress(session.job)
    if has('ImGui_ProgressBar') then
      r.ImGui_ProgressBar(ctx, progress, -140, 0, Job.status(session.job))
    else
      r.ImGui_Text(ctx, string.format('%.0f%%  %s', progress * 100, Job.status(session.job)))
    end
    r.ImGui_SameLine(ctx, 0, 8)
    if r.ImGui_Button(ctx, T('Cancel') .. '##sausage_stop', 130, 0) then M.cancel(state) end
  else
    -- Centre the two buttons on the row (spec 7.2).
    local finished = session.report ~= nil
    local confirming = session.confirm ~= nil
    local primary = finished and T('Open Result Folder')
      or (confirming and 'Yes, replace the originals' or 'Sausage')
    local primary_w = (finished or confirming) and 220 or 160
    local total = primary_w + 8 + 120
    local available = has('ImGui_GetContentRegionAvail')
      and select(1, r.ImGui_GetContentRegionAvail(ctx)) or total
    if has('ImGui_SetCursorPosX') and has('ImGui_GetCursorPosX') and available > total then
      r.ImGui_SetCursorPosX(ctx, r.ImGui_GetCursorPosX(ctx) + (available - total) / 2)
    end

    local push = state.theme and type(state.theme.PushButton) == 'function'
      and pcall(state.theme.PushButton, ctx, 'important')
    if r.ImGui_Button(ctx, primary .. '##sausage_run', primary_w, M.BUTTON_H) then
      if finished then
        M.reveal(state)
      else
        if confirming then session.confirmed = true end
        M.start(state, model)
      end
    end
    if push then pcall(state.theme.PopButton, ctx) end
    r.ImGui_SameLine(ctx, 0, 8)
    local second = confirming and 'Cancel' or T('Close')
    if r.ImGui_Button(ctx, second .. '##sausage_close', 120, M.BUTTON_H) then
      if confirming then
        session.confirm, session.confirmed, session.notice = nil, nil, nil
      else
        M.close(state)
      end
    end
    if session.notice then
      r.ImGui_SameLine(ctx, 0, 12)
      -- The buttons are taller than a text line, so centre the message on
      -- the row instead of letting it sit at the top.
      if has('ImGui_GetCursorPosY') and has('ImGui_SetCursorPosY') and has('ImGui_GetTextLineHeight') then
        local line = r.ImGui_GetTextLineHeight(ctx)
        r.ImGui_SetCursorPosY(ctx, r.ImGui_GetCursorPosY(ctx) + math.max(0, (M.BUTTON_H - line) / 2))
      end
      r.ImGui_TextWrapped(ctx, tostring(session.notice))
    end
  end
end

-- The replace warning, in its own little overlay instead of squeezed next
-- to the buttons. It takes no input at all, so clicks still reach the Yes /
-- Cancel buttons behind it, and it carries no close button: it goes away
-- with the confirmation itself (Esc, Cancel, focus loss, option change).
local function draw_confirm_notice(ctx, state, session)
  local r = reaper
  local confirm = session.confirm
  if not confirm or not has('ImGui_Begin') then return end

  local flags = 0
  for _, name in ipairs({ 'ImGui_WindowFlags_NoTitleBar', 'ImGui_WindowFlags_NoResize',
      'ImGui_WindowFlags_NoMove', 'ImGui_WindowFlags_AlwaysAutoResize',
      'ImGui_WindowFlags_NoSavedSettings', 'ImGui_WindowFlags_NoFocusOnAppearing',
      'ImGui_WindowFlags_NoNav', 'ImGui_WindowFlags_NoInputs',
      'ImGui_WindowFlags_NoDocking' }) do
    if has(name) then flags = flags | r[name]() end
  end

  local anchor = session.window_rect
  if anchor and has('ImGui_SetNextWindowPos') then
    r.ImGui_SetNextWindowPos(ctx, anchor.x + anchor.w / 2, anchor.y + anchor.h - 90, 0, 0.5, 1)
  end
  -- No p_open: a window that cannot be dismissed on its own.
  local visible = r.ImGui_Begin(ctx, '##jkk_sausage_confirm', nil, flags)
  if visible then
    r.ImGui_TextColored(ctx, 0xE0A030FF, string.format(
      T('%d original file(s) will be moved to the recycle bin.'), confirm.files))
    r.ImGui_Text(ctx, T('Restore them from the recycle bin if you change your mind.'))
    r.ImGui_End(ctx)
  end
end

function M.draw(ctx, state, model)
  if not state.sausage_window_open then return end
  local session = M.state(state)
  if not session then state.sausage_window_open = false; return end
  local r = reaper
  if not has('ImGui_Begin') then state.sausage_window_open = false; return end

  if has('ImGui_SetNextWindowSize') then
    r.ImGui_SetNextWindowSize(ctx, M.WINDOW_W, M.WINDOW_H, cond_first_use())
  end
  -- Keep the window usable: the two panels need room, and nothing here
  -- benefits from filling a 4K screen.
  if has('ImGui_SetNextWindowSizeConstraints') then
    r.ImGui_SetNextWindowSizeConstraints(ctx, M.MIN_W, M.MIN_H, M.MAX_W, M.MAX_H)
  end
  local visible, open = r.ImGui_Begin(ctx, '##jkk_sausage_merge', true, WindowChrome.flags())
  if open == false and not session.job then M.close(state) end
  if visible then
    -- Window titles and section headers stay English, like every other
    -- JKK auxiliary window.
    if WindowChrome.header(ctx, 'Merge Variations', 'sausage_merge', state) and not session.job then
      M.close(state)
    end
    -- Esc closes it, like every other JKK auxiliary window, but never while
    -- a merge is running.
    if not session.job and has('ImGui_IsWindowFocused') and has('ImGui_IsKeyPressed')
        and has('ImGui_Key_Escape') then
      local focus = has('ImGui_FocusedFlags_RootAndChildWindows')
        and r.ImGui_FocusedFlags_RootAndChildWindows() or 0
      local focused = r.ImGui_IsWindowFocused(ctx, focus)
      if focused and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape(), false) then
        -- Esc backs out of the replace confirmation first, then closes.
        if session.confirm then
          session.confirm, session.confirmed = nil, nil
        else
          M.close(state)
        end
      elseif not focused and session.confirm then
        -- Looking elsewhere is an answer too: never leave a destructive
        -- confirmation armed behind another window.
        session.confirm, session.confirmed = nil, nil
      end
    end
    -- Where to park the confirmation notice.
    if has('ImGui_GetWindowPos') and has('ImGui_GetWindowSize') then
      local x, y = r.ImGui_GetWindowPos(ctx)
      local w, h = r.ImGui_GetWindowSize(ctx)
      session.window_rect = { x = x, y = y, w = w, h = h }
    end
    local ok, err = pcall(draw_contents, ctx, state, session, model)
    if not ok then
      session.notice = tostring(err)
      r.ImGui_TextWrapped(ctx, tostring(err))
    end
    r.ImGui_End(ctx)
  end
  draw_confirm_notice(ctx, state, session)
end

return M
