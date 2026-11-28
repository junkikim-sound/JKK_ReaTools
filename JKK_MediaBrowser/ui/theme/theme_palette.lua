-- @noindex
-- Adaptive palette derived from the shared JKK Theme's foreground colors.
-- No config changes; theme switching updates UI colors each frame.
local M={}
local function channels(c)
  c=tonumber(c) or 0
  return (c>>24)&255,(c>>16)&255,(c>>8)&255,c&255
end
local function color(r,g,b,a)
  return ((math.floor(r)&255)<<24)|((math.floor(g)&255)<<16)|((math.floor(b)&255)<<8)|(math.floor(a or 255)&255)
end
function M.mix(a,b,f,alpha)
  local ar,ag,ab,aa=channels(a)
  local br,bg,bb,ba=channels(b)
  local t=math.max(0,math.min(1,tonumber(f) or 0))
  return color(ar+(br-ar)*t,ag+(bg-ag)*t,ab+(bb-ab)*t,alpha or aa+(ba-aa)*t)
end
function M.role(state,role,fallback)
  local theme=state and state.theme
  if theme and type(theme.GetColor)=='function' then
    local ok,result=pcall(theme.GetColor,role)
    if ok and type(result)=='number' then return result end
  end
  return fallback
end
local function luminance(c)
  local r,g,b=channels(c)
  return r*.2126+g*.7152+b*.0722
end
-- Prefer the *actual* ReaImGui surface after JKK ApplyTheme.  A theme
-- foreground role or an optional IsLightMode helper can be out of sync with
-- the active preset; using them first inverted the custom browser palette.
local function live_surface(state)
  local r=reaper
  local ctx=state and state._jkk_theme_ctx
  if not (ctx and r and type(r.ImGui_GetStyleColor)=='function') then return nil end
  for _,name in ipairs({'ImGui_Col_WindowBg','ImGui_Col_ChildBg'}) do
    if type(r[name])=='function' then
      local ok,c=pcall(r.ImGui_GetStyleColor,ctx,r[name]())
      if ok and type(c)=='number' and c>=0 and c<=0xFFFFFFFF then return c end
    end
  end
  return nil
end
function M.is_light(state)
  -- JKK_Theme_Core.lua defines base_bg, NOT bg_main. Its GetColor()
  -- silently returns text_main for unknown roles. Thus bg_main was
  -- actually the foreground and inverted the browser's mode detection.
  local base=M.role(state,'base_bg',nil)
  if type(base)=='number' then return luminance(base)>=128 end
  local live=live_surface(state)
  if live then return luminance(live)>=128 end
  return luminance(M.role(state,'text_main',0xEDEDEDFF))<135
end

function M.get(state)
  local light=M.is_light(state)
  local text=M.role(state,'text_main',light and 0x242936FF or 0xEDEDEDFF)
  -- A few shared theme presets leave the combo foreground bright in light mode.
  -- Enforce minimum contrast against a light surface for ALL painted overlays.
  local tr,tg,tb=channels(text)
  if light and (tr*.2126+tg*.7152+tb*.0722)>140 then text=0x263240FF end
  local accent=M.role(state,'accent',light and 0x395B82FF or 0xE2C785FF)
  local surface=M.role(state,'base_bg',light and 0xF2F4F8FF or 0x16191FFF)
  -- A fallback based on the theme's brightness prevents absent bg roles
  -- from accidentally bringing back the dark placeholder on the light theme.
  local sr,sg,sb=channels(surface)
  if light and (sr+sg+sb)<360 then surface=0xF2F4F8FF end
  if not light and (sr+sg+sb)>615 then surface=0x191C24FF end
  local theme=state and state.theme
  local grayscale=theme and type(theme.IsGrayscale)=='function' and theme.IsGrayscale()
  local row_accent=grayscale and 0x777777FF or (light and 0xA9C9EAFF or 0x58799DFF)
  local artwork_tint=grayscale and 0x333333FF or (light and 0xDAE1EAFF or 0x30333AFF)
  return {
    light=light,text=text,accent=accent,surface=surface,
    artwork=M.mix(surface,artwork_tint,0.54),
    canvas=M.mix(surface,light and 0xE7EAF1FF or 0x070A11FF,0.46),
    selected=M.mix(surface,row_accent,light and .46 or .51),
    hovered=M.mix(surface,row_accent,.32),
    -- Transparent BLACK overlay is blended over the *actual* table row color,
    -- unlike an opaque derived surface (which could be BRIGHTER than ChildBg).
    -- 0x28 (~16%) in light mode, 0x1C (~11%) in dark mode.
    heard=light and 0x00000028 or 0x0000001C,
    heard_text=M.mix(text,surface,light and .31 or .38),
    pill_prefix=M.mix(text,surface,.30),
    grid=M.mix(text,surface,.70),
  }
end
-- Force a theme-compatible foreground for native combo previews and popup items.
-- Some shared JKK light presets supply white ImGui_Col_Text, regardless of
-- their text_main role, so wrap just the combo rather than changing all text.
function M.push_combo_text(ctx,state)
  local r=reaper
  if not M.is_light(state) or type(r.ImGui_PushStyleColor)~='function' or
      type(r.ImGui_Col_Text)~='function' then return false end
  r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),M.get(state).text)
  return true
end
function M.pop_combo_text(ctx,pushed)
  if pushed then reaper.ImGui_PopStyleColor(ctx,1) end
end
return M
