-- @noindex
--[[
JKK Media Browser
Module: ui/i18n.lua

UI language, shared with every JKK script (same rule as JKK_ReaTools):
  * One setting for all JKK tools: ExtState "JKK_ReaTools" / "language".
  * Explanatory text and selected Settings labels are translated.

Uses JKK_Shared/Modules/JKK_I18n.lua when it is installed next to this
browser; otherwise a built-in copy of the same behaviour. Media Browser's own
Korean strings live in ui/i18n_ko.lua (key = exact English text).

  local T = require('ui.i18n').T
  r.ImGui_SetTooltip(ctx, T('Long English sentence.'))
  state.notice = T('Rescan failed: ') .. err          -- translate static parts only
  T('Files checked: %d'):format(n)                       -- translate before formatting
]]

local M = {}

local function load_shared()
  local here = debug.getinfo(1, 'S').source:sub(2):gsub('\\', '/')
  local mb_root = here:match('^(.*)/ui/[^/]+$')
  local parent = mb_root and mb_root:match('^(.*)/[^/]+$')
  if not parent then return nil end
  local path = parent .. '/JKK_Shared/Modules/JKK_I18n.lua'
  local f = io.open(path, 'rb')
  if not f then return nil end
  f:close()
  local ok, mod = pcall(dofile, path)
  if ok and type(mod) == 'table' and type(mod.T) == 'function' and type(mod.Add) == 'function' then return mod end
  return nil
end

-- Same behaviour as JKK_I18n.lua, for installs without JKK Shared.
local function builtin()
  local I = { ko = {}, LANGUAGES = { { id = 'en', label = 'English' }, { id = 'ko', label = '한국어' } } }
  local SECTION, KEY = 'JKK_ReaTools', 'language'
  local cached, polled = nil, -1
  local function now() return reaper and reaper.time_precise and reaper.time_precise() or os.clock() end
  function I.GetLanguage()
    local t = now()
    if cached == nil or t - polled >= 0.25 then
      polled = t
      local v = reaper and reaper.GetExtState and reaper.GetExtState(SECTION, KEY) or ''
      cached = v == 'ko' and 'ko' or 'en'
    end
    return cached
  end
  function I.SetLanguage(lang)
    lang = lang == 'ko' and 'ko' or 'en'
    if reaper and reaper.SetExtState then reaper.SetExtState(SECTION, KEY, lang, true) end
    cached, polled = lang, now()
  end
  function I.IsKorean() return I.GetLanguage() == 'ko' end
  function I.T(text)
    if text == nil then return '' end
    if I.GetLanguage() ~= 'ko' then return text end
    return I.ko[text] or text
  end
  function I.Add(tbl)
    for k, v in pairs(tbl or {}) do if I.ko[k] == nil then I.ko[k] = v end end
  end
  return I
end

local I18n = load_shared() or builtin()
local ok, dict = pcall(require, 'ui.i18n_ko')
if ok and type(dict) == 'table' then I18n.Add(dict) end

M.LANGUAGES = I18n.LANGUAGES
function M.T(text)
  if not (reaper and reaper.GetExtState) then return text == nil and '' or text end -- headless tools
  return I18n.T(text)
end
function M.GetLanguage() return I18n.GetLanguage() end
function M.SetLanguage(lang) return I18n.SetLanguage(lang) end
function M.IsKorean() return I18n.GetLanguage() == 'ko' end
M.shared = I18n ~= nil and I18n.ko ~= nil
return M
