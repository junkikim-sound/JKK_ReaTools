-- @description JKK FFmpeg Setup
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
-- Installed as an additional action of JKK Renderer; modules have one owner.
local dir=debug.getinfo(1,'S').source:sub(2):match('^(.+[/\\])')
local shared=dir..'../JKK_Shared/Modules/'
local ok,deps=pcall(dofile,shared..'JKK_Dependencies.lua')
if not ok or not deps.init_shared('renderer',debug.getinfo(1,'S').source:sub(2)) or not deps.require_reaimgui() then return end
local R=reaper
if R.set_action_options then R.set_action_options(1|4) end
local theme=dofile(shared..'JKK_Theme_Core.lua')
local chrome=dofile(shared..'JKK_WindowChrome.lua')
local core=dofile(dir..'Modules/JKK_FFmpeg_Core.lua')
local ui=dofile(dir..'Modules/JKK_FFmpeg_Setup_UI.lua').new(core,chrome,theme)
local ctx=R.ImGui_CreateContext('JKK FFmpeg Setup')
ui:show()
local function loop()
  local vars,colors=theme.ApplyTheme(ctx)
  ui:draw(ctx)
  R.ImGui_PopStyleVar(ctx,vars);R.ImGui_PopStyleColor(ctx,colors)
  ui:step()
  if ui.open then R.defer(loop) elseif R.ImGui_DestroyContext then R.ImGui_DestroyContext(ctx) end
end
R.defer(loop)
