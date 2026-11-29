-- @noindex
--[[
JKK Media Browser
Module: setup/wizard.lua

Startup dependency policy + step-by-step setup wizard.
Uses only REAPER's native ShowMessageBox / GetUserInputs, so it works even
when ReaImGui is missing (docs/INSTALL_SETUP_SPEC.md §3.4, §4).

  local Wizard = require('setup.wizard')
  local verdict, report = Wizard.startup(reaper, { script_dir = dir })  -- 'continue' | 'stop'
  local result = Wizard.run(reaper, { script_dir = dir, engine_pref = 'auto' })

Steps: 1 required (JKK Shared, ReaImGui) -> 2 recommended (SWS, js_ReaScriptAPI)
       -> 3 JKK extensions (copy SQLite / FileDrag) -> 4 restart notice.
Nothing is downloaded, installed or opened without a Yes from the user.
ReaPack's package browser and websites open only after the user chose them.

opts.dialog = { message = fn(text, title, kind), input = fn(title, n, captions, defaults) }
replaces the native dialogs (headless tests).
]]

local T = require('ui.i18n').T
local Deps = require('setup.dependencies')
local Installer = require('setup.extension_installer')

local M = {}
M.TITLE = 'JKK Media Browser - Setup'
local OK, CANCEL, YES, NO = 1, 2, 6, 7
local MB_OK, MB_OKCANCEL, MB_YESNOCANCEL, MB_YESNO = 0, 1, 3, 4

local function context(r, opts)
  opts = opts or {}
  local d = opts.dialog or {}
  local ctx = { r = r, opts = opts }
  ctx.message = d.message or function(text, title, kind)
    if r and type(r.ShowMessageBox) == 'function' then return r.ShowMessageBox(text, title, kind) end
    return kind == MB_OK and OK or CANCEL
  end
  ctx.input = d.input or function(title, n, captions, defaults)
    if r and type(r.GetUserInputs) == 'function' then return r.GetUserInputs(title, n, captions, defaults) end
    return false
  end
  return ctx
end
M.context = context
local function ask(ctx, text, kind) return ctx.message(text, M.TITLE, kind or MB_OK) end

local function check_opts(opts, full)
  local pref = opts.engine_pref or Deps.engine_preference(opts.script_dir)
  return { script_dir = opts.script_dir, engine_pref = pref, full = full, shared_failed = opts.shared_failed }
end

function M.status_line(it)
  local parts = { '- ' .. it.name .. ' (' .. (Deps.LEVEL_LABEL[it.level] or it.level) .. '): '
    .. (Deps.STATUS_LABEL[it.status] or it.status) }
  if it.detected ~= '' then parts[#parts + 1] = '  ' .. T('detected') .. ' ' .. it.detected end
  if it.required_version ~= '' then parts[#parts + 1] = '  ' .. T('needs') .. ' ' .. it.required_version end
  return table.concat(parts)
end

local function lines(list)
  local out = {}
  for _, it in ipairs(list) do
    if it.status ~= 'info' then out[#out + 1] = M.status_line(it) end
  end
  return table.concat(out, '\n')
end

local function missing_required(report)
  local out = {}
  for _, it in ipairs(report.items) do
    if it.level == 'required' and not Deps.is_ready(it) then
      out[#out + 1] = M.status_line(it) .. '\n  ' .. Deps.detail(it)
    end
  end
  return table.concat(out, '\n')
end

function M.show_url(ctx, url)
  local r = ctx.r
  if not url or url == '' then return end
  if r and type(r.CF_ShellExecute) == 'function' then
    if ask(ctx, string.format(T('Open this address in your web browser?\n\n%s'), url), MB_YESNO) == YES then
      pcall(r.CF_ShellExecute, url)
    end
    return
  end
  -- Without SWS there is no safe way to open a browser: show it for copying.
  ctx.input(M.TITLE, 1, T('Address (select and copy with Ctrl+C):') .. ',extrawidth=420', url)
end

-- Steps 1 and 2: components installed with ReaPack or from their website.
local function guide_component(ctx, report, it, step, result)
  local head = string.format(T('Step %d of 4: %s (%s)'), step, it.name, Deps.LEVEL_LABEL[it.level] or it.level)
  local body = Deps.detail(it)
  local extra = it.id == 'sws' and ('\n\n' .. T('SWS may not be listed in every ReaPack repository. If you cannot find it there, use the installer from sws-extension.org.')) or ''
  if report.reapack and it.reapack_filter then
    local text = head .. '\n\n' .. body .. '\n\n'
      .. string.format(T('Install with ReaPack: when this wizard ends, the ReaPack package browser opens filtered to "%s". Select the package, choose Install (or Update), press Apply, then restart REAPER.'), it.reapack_filter)
      .. extra .. '\n\n' .. T('Yes: install with ReaPack.\nNo: skip this step.\nCancel: stop the wizard.')
    local answer = ask(ctx, text, MB_YESNOCANCEL)
    if answer == CANCEL then return 'abort' end
    if answer == YES then
      result.reapack_filters[#result.reapack_filters + 1] = it.reapack_filter
      result.restart = true
    end
    return 'ok'
  end
  if it.id == 'shared' then
    ask(ctx, head .. '\n\n' .. body .. '\n\n'
      .. T('Install ReaPack from https://reapack.com/ and add the URL below in Extensions → ReaPack → Import repositories.')
      .. '\n' .. it.url, MB_OK)
    return 'ok'
  end
  local text = head .. '\n\n' .. body .. '\n\n'
    .. T('ReaPack is not installed, so install this manually: download the installer or file from the official website, install it, then restart REAPER. Installing ReaPack first (reapack.com) makes later installs and updates easier.')
    .. extra .. '\n\n' .. T('Yes: show the official website address.\nNo: skip this step.\nCancel: stop the wizard.')
  local answer = ask(ctx, text, MB_YESNOCANCEL)
  if answer == CANCEL then return 'abort' end
  if answer == YES then
    M.show_url(ctx, it.url)
    result.restart = true
  end
  return 'ok'
end

local function short_hash(h) return h and h:sub(1, 16) .. '...' or '?' end

-- Step 3: copy a bundled JKK extension into UserPlugins after confirmation.
function M.offer_extension(ctx, it, result, plan)
  local r = ctx.r
  plan = plan or it.plan or Installer.plan(r, it.extension, ctx.opts.script_dir)
  local spec = it.extension
  local action = plan.action
  if action == 'same' or action == 'unsupported' then return 'skip' end
  if action == 'pending_restart' then
    result.restart = true
    result.notes[#result.notes + 1] = string.format(T('%s is already copied; restart REAPER to load it.'), spec.name)
    return 'skip'
  end
  if action == 'no_bundle' then
    if not Deps.is_ready(it) then
      result.notes[#result.notes + 1] = string.format(T('%s: the bundled file was not found next to this browser (Scripts/JKK_ReaTools/Extensions/%s/bin). Install "%s" with ReaPack or copy %s into UserPlugins by hand.'),
        spec.name, spec.folder, spec.reapack_filter, Installer.filename(r, spec))
    end
    return 'skip'
  end
  if action == 'keep_newer' then
    result.notes[#result.notes + 1] = string.format(T('%s: the loaded version %s is newer than the bundled %s. Kept as it is.'),
      spec.name, tostring(plan.loaded_version), tostring(plan.bundled_version))
    return 'skip'
  end
  if action == 'reapack_owned' then
    result.notes[#result.notes + 1] = string.format(T('%s is managed by ReaPack. Update it in ReaPack instead.'), spec.name)
    return 'skip'
  end
  if action == 'replace' and not ctx.allow_replace then
    result.notes[#result.notes + 1] = string.format(T('%s: UserPlugins has a different build of the same version. Use Settings > System to replace it if needed.'), spec.name)
    return 'skip'
  end
  local purpose = spec.id == 'sqlite' and T('high-speed database') or T('native file drag')
  local head = string.format(T('Step 3 of 4: %s (%s, %s)'), spec.name, purpose, Deps.LEVEL_LABEL[it.level] or it.level)
  local body = {
    head, '', Deps.detail(it), '',
    T('Copy this file into REAPER\'s UserPlugins folder?'),
    T('From:') .. ' ' .. tostring(plan.src),
    T('To:') .. ' ' .. tostring(plan.dest),
    T('Version:') .. ' ' .. (plan.bundled_version ~= '' and plan.bundled_version or '?')
      .. '   (' .. T('loaded now:') .. ' ' .. (plan.loaded_version or T('none')) .. ')',
    'SHA-256: ' .. short_hash(plan.src_hash),
  }
  if action ~= 'install' then
    body[#body + 1] = T('UserPlugins file SHA-256:') .. ' ' .. short_hash(plan.dest_hash)
    body[#body + 1] = ''
    body[#body + 1] = T('The current file will be renamed to JKK_old_*.bak and the new file put in its place. Old copies are removed automatically on a later start.')
  end
  body[#body + 1] = ''
  body[#body + 1] = T('REAPER loads extensions only when it starts: restart REAPER after copying.')
  body[#body + 1] = ''
  body[#body + 1] = T('Yes: copy now.\nNo: skip.')
  if ask(ctx, table.concat(body, '\n'), MB_YESNO) ~= YES then return 'declined' end
  local ok, info = Installer.apply(r, plan)
  if ok then
    result.copied[#result.copied + 1] = spec.name .. ' ' .. tostring(plan.bundled_version or '')
    result.restart = true
    return 'copied', info
  end
  result.failed[#result.failed + 1] = spec.name .. ': ' .. tostring(info)
  ask(ctx, string.format(T('Could not copy %s:\n%s\n\nNothing was changed. You can copy the file by hand while REAPER is closed:\n%s\n->\n%s'),
    spec.name, tostring(info), tostring(plan.src), tostring(plan.dest)), MB_OK)
  return 'failed', info
end

local function finish(ctx, report, result)
  local r = ctx.r
  local out = { T('Step 4 of 4: Finish'), '' }
  if #result.copied > 0 then out[#out + 1] = T('Copied to UserPlugins:') .. ' ' .. table.concat(result.copied, ', ') end
  if #result.failed > 0 then out[#out + 1] = T('Failed:') .. ' ' .. table.concat(result.failed, '; ') end
  if #result.reapack_filters > 0 then
    out[#out + 1] = string.format(T('ReaPack: install these packages: %s. The ReaPack package browser opens when you close this message; search for the next name in its filter box.'),
      table.concat(result.reapack_filters, ', '))
  end
  for _, note in ipairs(result.notes) do out[#out + 1] = note end
  local fresh = Deps.check(r, check_opts(ctx.opts, false))
  result.report = fresh
  if result.restart then
    out[#out + 1] = ''
    out[#out + 1] = T('Restart REAPER to finish: quit REAPER completely and start it again. New or updated extensions load only when REAPER starts.')
  end
  if not fresh.required_ok then
    out[#out + 1] = ''
    out[#out + 1] = T('JKK Media Browser cannot start because a required component is missing or too old:')
    out[#out + 1] = missing_required(fresh)
  elseif result.restart then
    out[#out + 1] = T('Until then JKK Media Browser keeps using what is loaded now (the standard database if JKK SQLite is not loaded yet).')
  end
  if #out == 2 then out[#out + 1] = T('Everything needed is installed.') end
  ask(ctx, table.concat(out, '\n'), MB_OK)
  if #result.reapack_filters > 0 and r and type(r.ReaPack_BrowsePackages) == 'function' then
    pcall(r.ReaPack_BrowsePackages, result.reapack_filters[1])
  end
  return result
end

function M.run(r, opts, _)
  r = r or reaper
  opts = opts or {}
  local ctx = context(r, opts)
  ctx.allow_replace = opts.allow_replace
  local report = Deps.check(r, check_opts(opts, true))
  local result = { copied = {}, failed = {}, reapack_filters = {}, notes = {}, restart = false }
  local intro = T('This wizard checks what JKK Media Browser needs and helps you install it, step by step:\n\n1. Required: JKK Shared, ReaImGui\n2. Recommended: SWS, js_ReaScriptAPI\n3. JKK extensions: JKK SQLite (high-speed database), JKK FileDrag (optional)\n4. Restart REAPER\n\nNothing is downloaded or installed without your confirmation.')
    .. '\n\n' .. T('Current status:') .. '\n' .. lines(report.items)
  if ask(ctx, intro, MB_OKCANCEL) ~= OK then
    result.aborted = true
    result.report = report
    return result
  end
  for step, ids in ipairs({ { 'shared', 'reaimgui' }, { 'sws', 'js' } }) do
    for _, id in ipairs(ids) do
      local it = report.by_id[id]
      if it and not Deps.is_ready(it) then
        if guide_component(ctx, report, it, step, result) == 'abort' then
          result.aborted = true
          return finish(ctx, report, result)
        end
      end
    end
  end
  for _, id in ipairs(Installer.ORDER) do
    local it = report.by_id[id]
    if it and it.extension then M.offer_extension(ctx, it, result) end
  end
  return finish(ctx, report, result)
end

-- Cold-start policy. 'continue' | 'stop', report
function M.startup(r, opts)
  r = r or reaper
  opts = opts or {}
  local ctx = context(r, opts)
  if not opts.shared_failed then pcall(Installer.cleanup_old, r) end
  local report = Deps.check(r, check_opts(opts, false))
  M.last_report = report
  if not report.required_ok then
    local text = T('JKK Media Browser cannot start because a required component is missing or too old:')
      .. '\n\n' .. missing_required(report)
      .. '\n\n' .. T('Yes: open the setup wizard.\nNo: close JKK Media Browser.')
    if ask(ctx, text, MB_YESNO) == YES then M.run(r, opts, report) end
    return 'stop', report
  end
  if #report.attention == 0 then return 'continue', report end
  if Deps.is_dismissed(r, report.signature) then return 'continue', report end
  local details = {}
  for _, it in ipairs(report.attention) do details[#details + 1] = M.status_line(it) .. '\n  ' .. Deps.detail(it) end
  local text = T('JKK Media Browser can start, but some recommended components need attention:')
    .. '\n\n' .. table.concat(details, '\n') .. '\n\n'
    .. T('Yes: open the setup wizard.\nNo: continue without them.\nCancel: close JKK Media Browser.')
  local answer = ask(ctx, text, MB_YESNOCANCEL)
  if answer == YES then
    local result = M.run(r, opts, report)
    M.last_report = result.report or M.last_report
    return 'continue', report
  end
  if answer ~= NO then return 'stop', report end
  local again = ask(ctx, T('Don\'t show this notice again while the same components are missing?\n\nYes: don\'t show it again (Settings > System can turn it back on).\nNo: show it again next time.'), MB_YESNO)
  if again == YES then Deps.dismiss(r, report.signature) end
  return 'continue', report
end

return M
