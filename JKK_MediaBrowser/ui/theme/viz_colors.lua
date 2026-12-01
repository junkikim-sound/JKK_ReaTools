-- @noindex
-- User color adjustment for the bottom preview deck.
--
-- Waveform and spectrogram each keep a HUE shift (-180..180 degrees) and a
-- BRIGHTNESS factor (0.4..2.0). The underlying palettes (theme accent ramp
-- for the waveform, the fixed spectral stops for the FFT) are untouched;
-- every finished color simply passes through this HSV transform, so the
-- adjustment follows a theme change automatically.
--
-- Settings live in layout_profiles.viz_colors and persist with the layout.
local M={}

M.HUE_MIN,M.HUE_MAX=-180,180
M.BRIGHT_MIN,M.BRIGHT_MAX=0.4,2.0
M.SAT_MIN,M.SAT_MAX=0,2.0

local function clamp(v,low,high) return math.max(low,math.min(high,v)) end

function M.defaults()
  return {
    waveform={hue=0,brightness=1,saturation=1},
    spectrogram={hue=0,brightness=1,saturation=1},
  }
end

-- Repairs/clamps an untrusted stored table in place and returns it.
function M.normalize(data)
  local out=type(data)=='table' and data or {}
  for _,key in ipairs({'waveform','spectrogram'}) do
    local part=type(out[key])=='table' and out[key] or {}
    part.hue=clamp(tonumber(part.hue) or 0,M.HUE_MIN,M.HUE_MAX)
    part.brightness=clamp(tonumber(part.brightness) or 1,M.BRIGHT_MIN,M.BRIGHT_MAX)
    part.saturation=clamp(tonumber(part.saturation) or 1,M.SAT_MIN,M.SAT_MAX)
    out[key]=part
  end
  return out
end

-- Current settings for `which` ('waveform' | 'spectrogram'); never nil.
function M.get(state,which)
  local cfg=state and state.layout_profiles
  local colors=cfg and cfg.viz_colors
  if type(colors)~='table' or type(colors[which])~='table' then
    return M.defaults()[which] or {hue=0,brightness=1,saturation=1}
  end
  local part=colors[which]
  return {
    hue=clamp(tonumber(part.hue) or 0,M.HUE_MIN,M.HUE_MAX),
    brightness=clamp(tonumber(part.brightness) or 1,M.BRIGHT_MIN,M.BRIGHT_MAX),
    saturation=clamp(tonumber(part.saturation) or 1,M.SAT_MIN,M.SAT_MAX),
  }
end

-- Writable settings table, created on demand inside layout_profiles.
function M.store(state,which)
  local cfg=state and state.layout_profiles
  if not cfg then return nil end
  if type(cfg.viz_colors)~='table' then cfg.viz_colors=M.defaults() end
  cfg.viz_colors=M.normalize(cfg.viz_colors)
  return cfg.viz_colors[which]
end

function M.is_identity(settings)
  if not settings then return true end
  return math.abs(tonumber(settings.hue) or 0)<0.01
    and math.abs((tonumber(settings.brightness) or 1)-1)<0.001
    and math.abs((tonumber(settings.saturation) or 1)-1)<0.001
end

-- ---------------------------------------------------------------- RGB <-> HSV
local function rgb_to_hsv(r,g,b)
  local max=math.max(r,g,b)
  local min=math.min(r,g,b)
  local delta=max-min
  local h=0
  if delta>1e-9 then
    if max==r then h=((g-b)/delta)%6
    elseif max==g then h=(b-r)/delta+2
    else h=(r-g)/delta+4 end
    h=h*60
  end
  local s=max>1e-9 and delta/max or 0
  return h,s,max
end

local function hsv_to_rgb(h,s,v)
  h=h%360
  local c=v*s
  local x=c*(1-math.abs((h/60)%2-1))
  local m=v-c
  local r,g,b
  if h<60 then r,g,b=c,x,0
  elseif h<120 then r,g,b=x,c,0
  elseif h<180 then r,g,b=0,c,x
  elseif h<240 then r,g,b=0,x,c
  elseif h<300 then r,g,b=x,0,c
  else r,g,b=c,0,x end
  return r+m,g+m,b+m
end

-- Applies hue/brightness/saturation to an RGBA u32 (0xRRGGBBAA); alpha kept.
function M.apply(color,settings)
  if M.is_identity(settings) then return color end
  color=tonumber(color) or 0
  local a=color&0xFF
  local r=((color>>24)&0xFF)/255
  local g=((color>>16)&0xFF)/255
  local b=((color>>8)&0xFF)/255
  local h,s,v=rgb_to_hsv(r,g,b)
  h=h+(tonumber(settings.hue) or 0)
  s=clamp(s*(tonumber(settings.saturation) or 1),0,1)
  v=clamp(v*(tonumber(settings.brightness) or 1),0,1)
  r,g,b=hsv_to_rgb(h,s,v)
  local function B(x) return math.max(0,math.min(255,math.floor(x*255+0.5))) end
  return (B(r)<<24)|(B(g)<<16)|(B(b)<<8)|a
end

-- Stable token for cache keys; changes whenever the adjustment changes.
function M.key(settings)
  if not settings then return '0:1:1' end
  return string.format('%.2f:%.3f:%.3f',tonumber(settings.hue) or 0,
    tonumber(settings.brightness) or 1,tonumber(settings.saturation) or 1)
end

return M
