-- @noindex
-- JKK Media Browser | Bottom preview color window.
--
-- Opened by the small button right of the display-mode combo. Four controls
-- only: Hue and Brightness for the waveform, and the same pair for the
-- spectrogram. Nothing here picks individual peak colors; the existing
-- palettes are rotated and scaled as a whole, so a theme change still
-- carries through.
--
-- The window is NOT modal: the deck keeps rendering behind it, and every
-- slider move is visible immediately.
local VizColors=require('ui.theme.viz_colors')
local Palette=require('ui.theme.theme_palette')
local PeakColors=require('ui.theme.peak_colors')
local WindowChrome=require('ui.window.chrome')
local VisualizerRenderer=require('visualizer.core.renderer')

local M={}

local function clamp(v,low,high) return math.max(low,math.min(high,v)) end

-- A 1-to-1 preview of what the deck will draw for amplitude 0..1.
local function draw_preview(ctx,state,which,width,height)
  local r=reaper
  if type(r.ImGui_GetWindowDrawList)~='function' then return end
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  r.ImGui_Dummy(ctx,width,height)
  local dl=r.ImGui_GetWindowDrawList(ctx)
  local steps=math.max(8,math.floor(width/3))
  -- Both ramps come from the live renderers, so the strip cannot drift
  -- away from what the deck actually draws.
  local ramp=which=='waveform' and PeakColors.ramp(state,255) or nil
  -- The spectrogram palette follows the adjustment the bottom panel pushed
  -- into the renderer this frame.
  VisualizerRenderer.set_color_adjust(VizColors.get(state,'spectrogram'))
  for i=0,steps-1 do
    local value=i/(steps-1)
    local color
    if ramp then color=ramp(value)
    else color=VisualizerRenderer.palette_sample(value,255) end
    local x1=x+i*width/steps
    r.ImGui_DrawList_AddRectFilled(dl,x1,y,x1+width/steps+0.6,y+height,color,0)
  end
  r.ImGui_DrawList_AddRect(dl,x,y,x+width,y+height,
    Palette.mix(Palette.get(state).text,Palette.get(state).canvas,0.6,0x80),3,0,1)
end

local function save(state)
  if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
end

-- One labeled slider bound to a field of the stored settings.
local function slider(ctx,state,which,field,label,low,high,format,default)
  local r=reaper
  local store=VizColors.store(state,which)
  if not store then return end
  local value=clamp(tonumber(store[field]) or default,low,high)
  if type(r.ImGui_SetNextItemWidth)=='function' then r.ImGui_SetNextItemWidth(ctx,210) end
  local changed,new_value=r.ImGui_SliderDouble(ctx,label..'##viz_'..which..'_'..field,
    value,low,high,format)
  if changed then store[field]=clamp(new_value,low,high) end
  -- Right-click restores the neutral value, as elsewhere in the deck.
  if type(r.ImGui_IsItemHovered)=='function' and type(r.ImGui_IsMouseClicked)=='function'
      and r.ImGui_IsItemHovered(ctx) and r.ImGui_IsMouseClicked(ctx,1) then
    store[field]=default
    changed=true
  end
  if type(r.ImGui_IsItemDeactivatedAfterEdit)=='function' then
    if r.ImGui_IsItemDeactivatedAfterEdit(ctx) then save(state) end
  elseif changed then save(state) end
  return changed
end

local function section(ctx,state,which,title)
  local r=reaper
  local accent=state.theme and type(state.theme.PushText)=='function'
  if accent then state.theme.PushText(ctx,'accent') end
  r.ImGui_Text(ctx,title)
  if accent then state.theme.PopText(ctx) end
  slider(ctx,state,which,'hue','Hue',VizColors.HUE_MIN,VizColors.HUE_MAX,'%.0f°',0)
  slider(ctx,state,which,'brightness','Brightness',
    VizColors.BRIGHT_MIN,VizColors.BRIGHT_MAX,'%.2f x',1)
  draw_preview(ctx,state,which,210,14)
  r.ImGui_SameLine(ctx,0,8)
  if r.ImGui_Button(ctx,'Reset##viz_reset_'..which,64,0) then
    local store=VizColors.store(state,which)
    if store then store.hue=0;store.brightness=1;save(state) end
  end
end

function M.draw(ctx,state)
  if not state.viz_colors_window_open then return end
  local r=reaper
  if type(r.ImGui_Begin)~='function' then state.viz_colors_window_open=false;return end
  if type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,300,250,
      type(r.ImGui_Cond_FirstUseEver)=='function' and r.ImGui_Cond_FirstUseEver() or 0)
  end
  if type(r.ImGui_SetNextWindowSizeConstraints)=='function' then
    r.ImGui_SetNextWindowSizeConstraints(ctx,260,200,16384,16384)
  end
  local visible,open=r.ImGui_Begin(ctx,'##jkk_viz_colors',true,WindowChrome.flags())
  if open==false then state.viz_colors_window_open=false end
  if visible then
    if WindowChrome.header(ctx,'Preview Colors','viz_colors',state) then
      state.viz_colors_window_open=false
    end
    if type(r.ImGui_IsWindowFocused)=='function' and type(r.ImGui_IsKeyPressed)=='function'
        and type(r.ImGui_Key_Escape)=='function' then
      local flags=type(r.ImGui_FocusedFlags_RootAndChildWindows)=='function'
        and r.ImGui_FocusedFlags_RootAndChildWindows() or 0
      if r.ImGui_IsWindowFocused(ctx,flags) and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false) then
        state.viz_colors_window_open=false
      end
    end
    section(ctx,state,'waveform','WAVEFORM')
    if type(r.ImGui_Separator)=='function' then r.ImGui_Separator(ctx) end
    section(ctx,state,'spectrogram','SPECTROGRAM')
    r.ImGui_End(ctx)
  end
end

return M
