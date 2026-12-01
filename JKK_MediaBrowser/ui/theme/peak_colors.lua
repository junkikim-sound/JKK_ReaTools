-- @noindex
-- Peak-strength waveform colors, the same 3-step ramp as JKK_Visualizer and
-- the JKK-edited Global Sampler:
--   weak   = background mixed 55% toward the accent
--   normal = accent
--   strong = accent pushed toward the highlight (dark themes) or darkened
--            accent (light themes)
-- Colors follow the active theme (shared JKK Theme or Media Browser's own).
-- A 64-step lookup table keeps per-line cost to one table read.
local M={}
local Palette=require('ui.theme.theme_palette')
local VizColors=require('ui.theme.viz_colors')

local STEPS=64
local caches={} -- per alpha: {key=..., lut=...}

local function ch(c,s) return ((tonumber(c) or 0)>>s)&255 end
local function pack(r,g,b,a)
  local function B(v) return math.max(0,math.min(255,math.floor(v+0.5))) end
  return (B(r)<<24)|(B(g)<<16)|(B(b)<<8)|B(a)
end
local function mix(a,b,t)
  return pack(ch(a,24)+(ch(b,24)-ch(a,24))*t, ch(a,16)+(ch(b,16)-ch(a,16))*t,
    ch(a,8)+(ch(b,8)-ch(a,8))*t, ch(a,0)+(ch(b,0)-ch(a,0))*t)
end
local function with_alpha(c,a) return ((tonumber(c) or 0)&0xFFFFFF00)|(a&255) end

function M.accent(state,fallback)
  local theme=state and state.theme
  if theme and type(theme.GetWaveformAccent)=='function' then
    return theme.GetWaveformAccent()
  end
  return Palette.role(state,'accent_main',fallback)
end

-- Three anchor colors (RGBA u32) for the current theme.
function M.anchors(state)
  local base=Palette.role(state,'base_bg',0x1E1E22FF)
  local accent=M.accent(state,0x068FC3FF)
  local highlight=Palette.role(state,'btn_highlight',0xE3DB8EFF)
  local light=Palette.is_light(state)
  local bg=pack(math.max(0,ch(base,24)-5),math.max(0,ch(base,16)-5),math.max(0,ch(base,8)-5),255)
  local weak=with_alpha(mix(bg,accent,0.55),255)
  local normal=with_alpha(accent,255)
  local strong
  if light then
    strong=pack(ch(accent,24)*0.42,ch(accent,16)*0.42,ch(accent,8)*0.42,255)
  else
    local m=mix(accent,highlight,0.55)
    strong=pack(math.min(255,ch(m,24)*0.8+64),math.min(255,ch(m,16)*0.8+64),math.min(255,ch(m,8)*0.8+51),255)
  end
  return weak,normal,strong
end

-- Returns a function amp(0..1) -> RGBA u32 with the given alpha (0..255).
function M.ramp(state,alpha)
  alpha=math.floor(tonumber(alpha) or 255)
  local weak,normal,strong=M.anchors(state)
  -- The user's hue/brightness adjustment is applied to the finished ramp,
  -- so the theme's own accent logic above stays untouched.
  local adjust=VizColors.get(state,'waveform')
  local key=table.concat({weak,normal,strong,VizColors.key(adjust)},':')
  local cache=caches[alpha]
  if not cache then cache={};caches[alpha]=cache end
  if cache.key~=key then
    local lut={}
    for i=0,STEPS do
      local amp=i/STEPS
      local c
      if amp<0.5 then c=mix(weak,normal,amp/0.5)
      else c=mix(normal,strong,(amp-0.5)/0.5) end
      lut[i]=VizColors.apply(with_alpha(c,alpha),adjust)
    end
    cache.key,cache.lut=key,lut
  end
  local lut=cache.lut
  return function(amp)
    amp=tonumber(amp) or 0
    if amp<0 then amp=-amp end
    if amp>1 then amp=1 end
    return lut[math.floor(amp*STEPS+0.5)]
  end
end

return M
