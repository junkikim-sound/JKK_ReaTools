-- @noindex
--[[
JKK Media Browser
Module: ui/theme/theme_bridge.lua
version: 1.0.0

Loads the shared JKK_Theme module from the sibling tool's Modules folder.
Expected user layout:
  Scripts/JKK_ReaTools/JKK_MediaBrowser
  Scripts/JKK_ReaTools/JKK_Shared/Modules/JKK_Theme_Core.lua

The browser does not copy or fork the theme. It uses the shared module so
preset and color changes made by JKK_Theme are reflected here automatically.
]]

local M = {}
M.VERSION = "0.1.0"

local function separator()
  return package and package.config and package.config:sub(1, 1) or "\\"
end

local function join(a, b)
  local sep = separator()
  a = tostring(a or ""):gsub("[/\\]+$", "")
  b = tostring(b or ""):gsub("^[/\\]+", "")
  return a .. sep .. b:gsub("[/\\]", sep)
end

local function is_file(path)
  local file = io.open(path, "rb")
  if file then file:close(); return true end
  return false
end

local function candidate_paths(script_dir)
  local parent = tostring(script_dir or ""):match("^(.*)[/\\][^/\\]+$")
  local candidates = {}
  if parent and parent ~= "" then
    local module_dir = join(join(parent, "JKK_Shared"), "Modules")
    candidates[#candidates + 1] = join(module_dir, "JKK_Theme_Core.lua")
    candidates[#candidates + 1] = join(module_dir, "JKK_Theme.lua")
    candidates[#candidates + 1] = join(module_dir, "JKK_Theme_Core")
  end

  local resource_path = reaper and reaper.GetResourcePath and reaper.GetResourcePath()
  if resource_path and resource_path ~= "" then
    local module_dir = join(join(join(resource_path, "Scripts"), "JKK_ReaTools/JKK_Shared"), "Modules")
    candidates[#candidates + 1] = join(module_dir, "JKK_Theme_Core.lua")
    candidates[#candidates + 1] = join(module_dir, "JKK_Theme.lua")
  end
  return candidates
end

-- A missing shared theme is normal for a standalone Media Browser install.
function M.load(script_dir)
  local candidates = candidate_paths(script_dir)
  for _, path in ipairs(candidates) do
    if is_file(path) then
      local chunk, load_error = loadfile(path)
      if not chunk then
        return nil, "JKK Theme file was found but could not be compiled: " .. tostring(load_error), path
      end
      local ok, result = pcall(chunk)
      if not ok then
        return nil, "JKK Theme file failed while loading: " .. tostring(result), path
      end
      local theme = type(result) == "table" and result or _G.JKK_Theme
      if type(theme) ~= "table" then
        return nil, "JKK Theme module did not return a table or set _G.JKK_Theme", path
      end
      if type(theme.ApplyTheme) ~= "function"
        or type(theme.PushFont) ~= "function"
        or type(theme.PopFont) ~= "function" then
        return nil, "JKK Theme module is missing ApplyTheme / PushFont / PopFont", path
      end
      return theme, nil, path
    end
  end

  return nil, "Could not find JKK_Theme_Core.lua or JKK_Theme.lua in the shared Modules folder", nil, true
end

-- Verify the complete style and font API against the current ReaImGui build
-- before the main defer loop starts. If this fails, the caller can destroy the
-- test context and create a clean fallback context without leaked style stacks.
function M.preflight(ctx, theme)
  if type(theme) ~= "table" then return nil, "No JKK Theme module was supplied" end
  local r = reaper

  local ok, style_var_count, style_color_count = pcall(theme.ApplyTheme, ctx, 1.0)
  if not ok then
    return nil, "JKK Theme ApplyTheme failed. Update ReaImGui or check the shared theme module: " .. tostring(style_var_count)
  end
  if type(style_var_count) ~= "number" or type(style_color_count) ~= "number" then
    return nil, "JKK Theme ApplyTheme did not return style stack counts"
  end

  local font_ok, font_error = pcall(theme.PushFont, ctx, 1.0, "base")
  if font_ok then
    local pop_ok, pop_error = pcall(theme.PopFont, ctx)
    if not pop_ok then font_ok, font_error = false, pop_error end
  end

  -- Undo the style pushes performed by ApplyTheme regardless of font success.
  if type(r.ImGui_PopStyleColor) == "function" and style_color_count > 0 then
    pcall(r.ImGui_PopStyleColor, ctx, style_color_count)
  end
  if type(r.ImGui_PopStyleVar) == "function" and style_var_count > 0 then
    pcall(r.ImGui_PopStyleVar, ctx, style_var_count)
  end

  if not font_ok then
    return nil, "JKK Theme font setup failed: " .. tostring(font_error)
  end
  return true
end

return M
