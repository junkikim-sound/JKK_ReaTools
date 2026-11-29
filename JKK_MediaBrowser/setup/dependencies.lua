-- @noindex
--[[
JKK Media Browser
Module: setup/dependencies.lua

UI-independent dependency checker (see docs/INSTALL_SETUP_SPEC.md §3).
Runs once on a resident cold start (JKK_MediaBrowser_Core.lua, before the UI
and database start) and again only when Settings > System asks for Refresh.
It never scans libraries, opens a database or touches the network.

  local Deps = require('setup.dependencies')
  local report = Deps.check(reaper, { script_dir = dir, engine_pref = 'auto', full = false })
  report.items            -- ordered list (see ITEMS)
  report.by_id[id]        -- reaper | shared | reaimgui | sws | js | reapack | sqlite | filedrag
  report.required_ok      -- false: at least one required component needs attention
  report.attention        -- recommended items that are not READY (startup notice)
  report.signature        -- '' when nothing needs attention
  Deps.detail(item)       -- translated detail text (call while drawing)

Item fields: id, name, level ('required'|'recommended'|'optional'|'info'),
required_version, detected ('' = unknown), status (see STATUS_LABEL),
missing_api, detail_fmt + detail_args (English; Deps.detail translates),
reapack_filter, url, extension (spec of a bundled JKK DLL).

The JKK SQLite verdict comes from ui/model/sqlite_engine.lua M.check(), the
same function the engine uses when it loads, so the two never disagree.
]]

local T = require('ui.i18n').T
local Installer = require('setup.extension_installer')

local M = {}

M.MIN_REAIMGUI = { 0, 10, 0 }
local SHARED_MIN = '1.0.3'
local MODULE_DIR = debug.getinfo(1, 'S').source:sub(2):match('^(.+[/\\])') or ''
M.SETUP_SECTION = 'JKK_MediaBrowser_Setup' -- never the shared JKK_ReaTools section
M.DISMISS_KEY = 'dismissed_signature'

M.STATUS_LABEL = {
  ready = 'READY', missing = 'NOT INSTALLED', outdated = 'OUTDATED',
  incomplete = 'INCOMPLETE', restart = 'RESTART REAPER', update = 'UPDATE AVAILABLE',
  unsupported = 'NOT SUPPORTED', info = 'INFO',
}
M.LEVEL_LABEL = { required = 'Required', recommended = 'Recommended', optional = 'Optional', info = 'Info' }

M.URL = {
  shared = 'https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml',
  reaimgui = 'https://github.com/cfillion/reaimgui',
  sws = 'https://www.sws-extension.org/',
  js = 'https://forum.cockos.com/showthread.php?t=212174',
  reapack = 'https://reapack.com/',
}

-- ReaImGui functions the browser calls without a guard (ui/app.lua list +
-- the 0.10 theme colours in ui/theme/media_theme.lua).
M.REAIMGUI_API = {
  'ImGui_CreateContext', 'ImGui_GetVersion',
  'ImGui_Begin', 'ImGui_End', 'ImGui_BeginChild', 'ImGui_EndChild',
  'ImGui_BeginPopupModal', 'ImGui_EndPopup', 'ImGui_OpenPopup', 'ImGui_CloseCurrentPopup',
  'ImGui_IsPopupOpen', 'ImGui_BeginGroup', 'ImGui_EndGroup', 'ImGui_GetContentRegionAvail',
  'ImGui_GetWindowPos', 'ImGui_GetWindowSize', 'ImGui_Text', 'ImGui_TextDisabled',
  'ImGui_TextWrapped', 'ImGui_TextColored', 'ImGui_SameLine', 'ImGui_Separator', 'ImGui_Spacing',
  'ImGui_Button', 'ImGui_SmallButton', 'ImGui_InputText', 'ImGui_InputInt', 'ImGui_Checkbox',
  'ImGui_BeginCombo', 'ImGui_EndCombo', 'ImGui_Selectable', 'ImGui_BeginTable', 'ImGui_EndTable',
  'ImGui_TableSetupColumn', 'ImGui_TableHeadersRow', 'ImGui_TableNextRow', 'ImGui_TableSetColumnIndex',
  'ImGui_GetCursorScreenPos', 'ImGui_InvisibleButton', 'ImGui_IsItemActive', 'ImGui_GetMouseDragDelta',
  'ImGui_GetWindowDrawList', 'ImGui_GetMousePos', 'ImGui_GetMouseWheel', 'ImGui_IsItemHovered',
  'ImGui_IsMouseClicked', 'ImGui_IsMouseDown', 'ImGui_IsMouseReleased',
  'ImGui_DrawList_AddRectFilled', 'ImGui_DrawList_AddRect', 'ImGui_DrawList_AddLine',
  'ImGui_DrawList_AddText', 'ImGui_DrawList_AddTriangleFilled', 'ImGui_PushID', 'ImGui_PopID',
  'ImGui_Col_TabSelectedOverline', 'ImGui_Col_TreeLines', 'ImGui_Col_NavCursor',
}
-- SWS: preview playback (core of audition) + shell/clipboard helpers.
M.SWS_API = {
  'CF_CreatePreview', 'CF_Preview_Play', 'CF_Preview_Stop', 'CF_Preview_SetValue',
  'CF_Preview_GetValue', 'CF_PCM_Source_SetSectionInfo', 'CF_ShellExecute',
  'CF_LocateInExplorer', 'CF_SetClipboard', 'BR_GetMouseCursorContext',
}
-- js_ReaScriptAPI: folder/save dialogs, window focus and Arrange drag.
M.JS_API = {
  'JS_Window_Find', 'JS_Window_SetFocus', 'JS_Window_SetForeground', 'JS_Window_GetRect',
  'JS_Window_GetClientRect', 'JS_Dialog_BrowseForFolder', 'JS_Dialog_BrowseForSaveFile',
  'JS_Mouse_GetState', 'JS_LICE_CreateBitmap', 'JS_Composite',
}

-- ---- helpers -------------------------------------------------------------
local function fn(r, name) return r and type(r[name]) == 'function' end

local function call(r, name, ...)
  if not fn(r, name) then return nil end
  local ok, a, b, c = pcall(r[name], ...)
  if ok then return a, b, c end
  return nil
end

function M.parse_version(text)
  local parts = {}
  for n in tostring(text or ''):gmatch('%d+') do
    parts[#parts + 1] = tonumber(n)
    if #parts == 4 then break end
  end
  if #parts == 0 then return nil end
  return parts
end

-- -1 | 0 | 1, or nil when either side is unknown
function M.compare_versions(a, b)
  a = type(a) == 'table' and a or M.parse_version(a)
  b = type(b) == 'table' and b or M.parse_version(b)
  if not a or not b then return nil end
  for i = 1, math.max(#a, #b) do
    local x, y = a[i] or 0, b[i] or 0
    if x ~= y then return x < y and -1 or 1 end
  end
  return 0
end

local function missing_from(r, list)
  local out = {}
  for _, name in ipairs(list) do
    if not fn(r, name) then out[#out + 1] = name end
  end
  return out
end

local function item(id, name, level, required_version)
  return { id = id, name = name, level = level, required_version = required_version or '',
    detected = '', status = 'missing', missing_api = {}, detail_fmt = '', detail_args = {} }
end

local function set_detail(it, fmt, ...)
  it.detail_fmt = fmt
  it.detail_args = { ... }
end

function M.detail(it)
  if not it or it.detail_fmt == '' then return '' end
  local text = T(it.detail_fmt)
  local args = {}
  -- English sentence fragments passed as arguments are translated too;
  -- names, versions and paths have no dictionary entry and stay as they are.
  for i, v in ipairs(it.detail_args or {}) do args[i] = type(v) == 'string' and T(v) or v end
  if #args > 0 then
    local ok, out = pcall(string.format, text, table.unpack(args))
    if ok then return out end
    ok, out = pcall(string.format, it.detail_fmt, table.unpack(args))
    if ok then return out end
  end
  return text
end

function M.is_ready(it) return it and (it.status == 'ready' or it.status == 'update' or it.status == 'info') end

-- Database engine preference from the saved layout file, without running the
-- user_data migration (App.start does that right after the preflight).
function M.engine_preference(script_dir)
  if type(script_dir) ~= 'string' or script_dir == '' then return 'auto' end
  local candidates = { script_dir .. '/user_data/layout_presets.lua', script_dir .. '/layout_presets.lua' }
  for _, path in ipairs(candidates) do
    local f = io.open(path, 'rb')
    if f then
      f:close()
      local ok, value = pcall(function()
        return require('settings.layout_profiles').load(path).database_engine
      end)
      if ok and (value == 'sqlite' or value == 'filelist') then return value end
      return 'auto'
    end
  end
  return 'auto'
end

-- ---- individual checks ---------------------------------------------------
local function check_reaper(r)
  local it = item('reaper', 'REAPER', 'info')
  it.status = 'info'
  it.detected = tostring(call(r, 'GetAppVersion') or '')
  local os_name = tostring(call(r, 'GetOS') or '')
  set_detail(it, 'Operating system: %s', os_name ~= '' and os_name or 'Unknown')
  it.os = os_name
  return it
end

local function check_shared(init_failed)
  local it = item('shared', 'JKK Shared', 'required', SHARED_MIN .. '+')
  it.reapack_filter, it.url = 'JKK Shared', M.URL.shared
  local path = MODULE_DIR .. '../../JKK_Shared/Modules/JKK_Dependencies.lua'
  local chunk = loadfile(path)
  if not chunk then
    local file = io.open(path, 'rb')
    if file then file:close(); it.status = 'incomplete' end
  else
    local ok, shared = pcall(chunk)
    if ok and type(shared) == 'table' then
      it.detected = shared.shared_version or ''
      if type(shared.check_shared) ~= 'function' or M.compare_versions(it.detected, SHARED_MIN) == -1 then
        it.status = 'outdated'
      else
        local checked, ready = pcall(shared.check_shared)
        it.status = checked and ready and 'ready' or 'incomplete'
      end
    else
      it.status = 'incomplete'
    end
  end
  if init_failed and it.status == 'ready' then it.status = 'incomplete' end
  if it.status == 'ready' then
    set_detail(it, 'JKK Shared is ready.')
  else
    set_detail(it, 'Install, update, or reinstall JKK Shared in ReaPack, then run this action again.')
  end
  return it
end

local function check_reaimgui(r)
  local it = item('reaimgui', 'ReaImGui', 'required', '0.10+')
  it.reapack_filter, it.url = 'ReaImGui', M.URL.reaimgui
  if not fn(r, 'ImGui_CreateContext') then
    it.status = 'missing'
    set_detail(it, 'ReaImGui is not installed. JKK Media Browser draws its whole window with ReaImGui and cannot start without it.')
    return it
  end
  local _, _, reaimgui_version = call(r, 'ImGui_GetVersion')
  it.detected = tostring(reaimgui_version or '')
  it.missing_api = missing_from(r, M.REAIMGUI_API)
  local cmp = M.compare_versions(it.detected, M.MIN_REAIMGUI)
  if cmp and cmp < 0 then
    it.status = 'outdated'
    set_detail(it, 'ReaImGui %s is too old. Version 0.10 or newer is required.', it.detected)
  elseif #it.missing_api > 0 then
    it.status = 'incomplete'
    set_detail(it, 'ReaImGui is missing functions this browser needs (update ReaImGui): %s', table.concat(it.missing_api, ', '))
  else
    it.status = 'ready'
    set_detail(it, 'ReaImGui is ready.')
  end
  return it
end

local function check_api_group(r, id, name, list, version_fn, url, filter, what)
  local it = item(id, name, 'recommended')
  it.url, it.reapack_filter = url, filter
  it.missing_api = missing_from(r, list)
  local v = call(r, version_fn)
  if type(v) == 'number' then v = string.format('%.4g', v) end
  it.detected = tostring(v or '')
  if #it.missing_api == #list then
    it.status = 'missing'
    set_detail(it, '%s is not installed. Without it: %s', name, what)
    it.missing_api = {}
  elseif #it.missing_api > 0 then
    it.status = 'incomplete'
    set_detail(it, '%s is installed but too old (missing: %s). Update it. Until then: %s', name,
      table.concat(it.missing_api, ', '), what)
  else
    it.status = 'ready'
    set_detail(it, '%s is ready.', name)
  end
  return it
end

local function check_reapack(r)
  local it = item('reapack', 'ReaPack', 'optional')
  it.url = M.URL.reapack
  if fn(r, 'ReaPack_BrowsePackages') then
    it.status = 'ready'
    set_detail(it, 'ReaPack is available. Use it to install or update ReaImGui, SWS and js_ReaScriptAPI.')
  else
    it.status = 'missing'
    set_detail(it, 'ReaPack is not installed. Extensions can still be installed manually from their websites.')
  end
  return it
end

-- Shared logic for the bundled JKK extensions (SQLite, FileDrag).
local function check_extension(r, spec, script_dir, level, verdict_ok, verdict_reason, full)
  local it = item(spec.id, spec.name, level, spec.min_version and (spec.min_version .. '+') or '')
  it.extension = spec
  it.reapack_filter = spec.reapack_filter
  local loaded = Installer.loaded_version(r, spec)
  it.detected = loaded or ''
  local bundle = Installer.locate_bundle(spec, script_dir, r)
  it.bundled_version = bundle and bundle.version or ''
  it.bundle_path = bundle and bundle.path or nil
  it.installed_path = Installer.installed_path(r, spec)
  it.file_present = it.installed_path and Installer.exists(it.installed_path) or false
  if not Installer.platform_supported(r) and not Installer.sqlite_on_mac(r, spec) then
    it.status = 'unsupported'
    it.level = 'optional'
    if spec.id == 'sqlite' then
      set_detail(it, '%s requires Windows x64 or macOS 64-bit. The browser keeps working without it.', spec.name)
    else
      set_detail(it, '%s is available for Windows 64-bit REAPER only. The browser keeps working without it.', spec.name)
    end
    return it
  end
  if verdict_ok then
    it.status = 'ready'
    set_detail(it, '%s %s is loaded.', spec.name, loaded or '?')
    if it.bundled_version ~= '' and loaded and M.compare_versions(loaded, it.bundled_version) == -1 then
      it.status = 'update'
      set_detail(it, '%s %s is loaded; version %s is included with this browser. Use the setup wizard to update, then restart REAPER.',
        spec.name, loaded, it.bundled_version)
    end
  elseif loaded and verdict_reason and verdict_reason:find('too old', 1, true) then
    it.status = 'outdated'
    set_detail(it, '%s %s is too old (%s or newer required). Use the setup wizard to update it, then restart REAPER.',
      spec.name, loaded, spec.min_version or '?')
  elseif loaded then
    it.status = 'incomplete'
    set_detail(it, '%s is loaded but not usable: %s', spec.name, tostring(verdict_reason or ''))
  elseif it.file_present then
    it.status = 'restart'
    set_detail(it, '%s is in UserPlugins but not loaded yet. Restart REAPER. If this stays after a restart, run the setup wizard to copy it again.', spec.name)
  else
    it.status = 'missing'
    set_detail(it, '%s is not installed. %s', spec.name, spec.without)
  end
  if full then
    local ok, plan = pcall(Installer.plan, r, spec, script_dir)
    it.plan = ok and plan or nil
    if it.plan and it.plan.action == 'pending_restart' and it.status ~= 'missing' then
      it.status = 'restart'
      set_detail(it, '%s %s is copied to UserPlugins. Restart REAPER to load it.', spec.name, it.bundled_version)
    end
  end
  return it
end

local function sqlite_verdict()
  local ok_mod, Engine = pcall(require, 'ui.model.sqlite_engine')
  if not ok_mod then return false, 'SQLite engine module failed to load: ' .. tostring(Engine) end
  pcall(function() require('database.sqlite.bridge').reset_runtime_cache() end)
  local ok, verdict, reason = pcall(Engine.check)
  if not ok then return false, tostring(verdict) end
  return verdict == true, reason
end

-- ---- report --------------------------------------------------------------
function M.check(r, opts)
  r = r or reaper
  opts = opts or {}
  local script_dir = opts.script_dir
  local pref = opts.engine_pref or 'auto'
  local report = { items = {}, by_id = {}, engine_pref = pref, attention = {}, checked_at = os.time() }
  local function add(it) report.items[#report.items + 1] = it; report.by_id[it.id] = it end

  add(check_reaper(r))
  report.os = report.by_id.reaper.os
  add(check_shared(opts.shared_failed))
  add(check_reaimgui(r))
  add(check_api_group(r, 'sws', 'SWS', M.SWS_API, 'CF_GetSWSVersion', M.URL.sws, 'SWS',
    'audio preview, Locate in Explorer and clipboard copy are limited or disabled.'))
  add(check_api_group(r, 'js', 'js_ReaScriptAPI', M.JS_API, 'JS_ReaScriptAPI_Version', M.URL.js,
    'js_ReaScriptAPI', 'folder pickers, window focus and Arrange drag use simpler fallbacks.'))
  add(check_reapack(r))
  report.reapack = report.by_id.reapack.status == 'ready'

  local sql_ok, sql_reason = sqlite_verdict()
  local sqlite_level = pref == 'filelist' and 'optional' or 'recommended'
  add(check_extension(r, Installer.EXTENSIONS.sqlite, script_dir, sqlite_level, sql_ok, sql_reason, opts.full))
  report.sqlite_reason = sql_reason

  local drag_ok = fn(r, 'JKK_StartFileDrag')
  add(check_extension(r, Installer.EXTENSIONS.filedrag, script_dir, 'optional', drag_ok,
    drag_ok and nil or 'not installed', opts.full))

  report.required_ok = true
  for _, it in ipairs(report.items) do
    if it.level == 'required' and not M.is_ready(it) then report.required_ok = false end
  end
  local parts = {}
  for _, it in ipairs(report.items) do
    local notify = it.level == 'recommended' and it.status ~= 'ready' and it.status ~= 'info'
    if notify then
      report.attention[#report.attention + 1] = it
      parts[#parts + 1] = table.concat({ it.id, it.status, it.detected, table.concat(it.missing_api, ',') }, ':')
    end
  end
  report.signature = table.concat(parts, '|')

  local sqlite_item = report.by_id.sqlite
  report.engine = {
    pref = pref,
    expected = (pref ~= 'filelist' and sql_ok) and 'sqlite' or 'filelist',
    reason = (pref ~= 'filelist' and not sql_ok) and (sql_reason or M.detail(sqlite_item)) or nil,
  }
  return report
end

-- ---- startup notice memory (signature of the same missing state) ---------
local dismissed=require('storage.paths').text_preference('setup_dismissed.txt',M.SETUP_SECTION,M.DISMISS_KEY)
function M.dismissed_signature(r)
  return dismissed.get(r or reaper)
end
function M.is_dismissed(r, signature)
  return signature ~= nil and signature ~= '' and M.dismissed_signature(r) == signature
end
function M.dismiss(r, signature)
  return dismissed.set(r or reaper,tostring(signature or ''))
end
function M.reset_warnings(r)
  return dismissed.set(r or reaper,'')
end

return M
