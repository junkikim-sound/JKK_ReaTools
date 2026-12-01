-- @noindex
--[[
JKK Media Browser
Module: visualizer.core.renderer
version: 1.0.0

ReaImGui DrawList renderer for the hybrid waveform / FFT spectrogram canvas.
The renderer is deliberately passive: all source access and analysis lives in
visualizer.core.engine and its submodules.
]]

local M = {}
M.VERSION = "0.2.0"

local function rgba(r, g, b, a)
  if reaper and type(reaper.ImGui_ColorConvertDouble4ToU32) == "function" then
    return reaper.ImGui_ColorConvertDouble4ToU32(r / 255, g / 255, b / 255, (a or 255) / 255)
  end
  return ((r & 0xFF) << 24) | ((g & 0xFF) << 16) | ((b & 0xFF) << 8) | ((a or 255) & 0xFF)
end

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

local function interpolate(a, b, t)
  return math.floor(a + (b - a) * t + 0.5)
end

local COLOR_STOPS = {
  { 0.00, 18, 17, 35 },
  { 0.18, 47, 30, 79 },
  { 0.40, 123, 43, 118 },
  { 0.63, 207, 67, 83 },
  { 0.82, 239, 132, 52 },
  { 1.00, 255, 225, 126 },
}

local color_lut={}
local LIGHT_COLOR_STOPS = {
  {0.00,239,242,248}, {0.18,198,214,235}, {0.40,117,160,208},
  {0.63,66,118,170}, {0.82,201,120,78}, {1.00,110,45,100},
}
local active_stops=COLOR_STOPS
local active_light=false
-- User hue/brightness adjustment for the spectrogram palette, pushed by the
-- bottom panel each frame. nil / identity keeps the stops above verbatim.
local VizColors=require('ui.theme.viz_colors')
local active_adjust=nil
local active_adjust_key='0:1:1'
function M.set_color_adjust(settings)
  local key=VizColors.key(settings)
  if key==active_adjust_key then return end
  active_adjust_key=key
  active_adjust=VizColors.is_identity(settings) and nil or settings
  -- The adjusted palette invalidates every cached pixel and vertex color.
  M.clear_texture(true)
  color_lut={}
end
function M.color_adjust_key() return active_adjust_key end
function M.set_light_mode(light)
  light=light==true
  if active_light~=light then
    active_light=light
    active_stops=light and LIGHT_COLOR_STOPS or COLOR_STOPS
    -- A theme change invalidates the uploaded bitmap palette.
    M.clear_texture(true)
    color_lut={} -- clear the theme-specific color lookup table
  end
end
-- Quantized palette lookups avoid one costly Lua->REAPER color conversion
-- per uploaded pixel (100k+ conversions for a single Detail image).
local function spectral_color(value, alpha)
  value = clamp(value or 0, 0, 1)
  alpha=alpha or 255
  local index=math.floor(value*255+0.5)
  local palette=color_lut[alpha]
  if not palette then palette={};color_lut[alpha]=palette end
  if palette[index] then return palette[index] end
  value=index/255
  local stops=active_stops
  local left, right = stops[1], stops[#stops]
  for i = 1, #stops - 1 do
    if value >= stops[i][1] and value <= stops[i + 1][1] then
      left, right = stops[i], stops[i + 1]
      break
    end
  end
  local span = math.max(1e-9, right[1] - left[1])
  local t = (value - left[1]) / span
  local red=interpolate(left[2], right[2], t)
  local green=interpolate(left[3], right[3], t)
  local blue=interpolate(left[4], right[4], t)
  if active_adjust then
    local packed=VizColors.apply((red<<24)|(green<<16)|(blue<<8)|255,active_adjust)
    red,green,blue=(packed>>24)&255,(packed>>16)&255,(packed>>8)&255
  end
  local color=rgba(red,green,blue,alpha)
  palette[index]=color
  return color
end

-- Single source of truth for anything that must preview the FFT palette
-- (the Preview Colors window): same stops, theme and user adjustment.
function M.palette_sample(value,alpha)
  return spectral_color(value,alpha or 255)
end

local function format_time(seconds)
  seconds = math.max(0, tonumber(seconds) or 0)
  local minutes = math.floor(seconds / 60)
  local remain = seconds - minutes * 60
  return string.format("%d:%05.2f", minutes, remain)
end

-- Optional ReaImGui v0.10+ bitmap path.  Unlike thousands of per-frame
-- rectangles, this uploads each finished FFT column once and draws a single
-- cached GPU image.  2x interpolation eliminates the visible block boundaries.
-- Older ReaImGui versions retain the legacy rectangle renderer below.
local texture_cache
local texture_failed_job
-- CPU fallback: reuse the finished FFT's bilinear colour lattice across
-- idle frames, when neither the source matrix nor canvas dimensions change.
local gradient_cache
local gradient_builds,gradient_hits=0,0
function M.gradient_cache_stats() return gradient_builds,gradient_hits end
-- Small MRU of attached image objects: returning to a recently inspected
-- sound must not re-create/upload its texture. Each cache key is scoped to
-- path, view and FFT profile, and images stay attached only to this ctx.
local texture_pool={}
local texture_count=0
local texture_clock=0
local MAX_TEXTURES=6
local function discard_texture(entry,skip_detach)
  if skip_detach or not (entry and entry.image and entry.ctx and reaper) then return end
  if type(reaper.ImGui_Detach)~='function' then return end
  -- A native ImGui assertion can invalidate a context before Lua cleanup.
  -- Never detach a GPU image from a stale native pointer.
  if type(reaper.ImGui_ValidatePtr)=='function' then
    local ok,valid=pcall(reaper.ImGui_ValidatePtr,entry.ctx,'ImGui_Context*')
    if not ok or not valid then return end
  end
  pcall(reaper.ImGui_Detach,entry.ctx,entry.image)
end
local function prune_textures(keep_key)
  while texture_count>MAX_TEXTURES do
    local old_key, oldest
    for key,entry in pairs(texture_pool) do
      if key~=keep_key and (not oldest or entry.last_used<oldest) then
        old_key,oldest=key,entry.last_used
      end
    end
    if not old_key then break end
    discard_texture(texture_pool[old_key]);texture_pool[old_key]=nil
    texture_count=texture_count-1
  end
end
function M.clear_texture(purge,skip_detach)
  -- A file switch changes only the active view; all recently completed
  -- textures remain attached for instant back-and-forth navigation.
  texture_cache=nil
  texture_failed_job=nil
  gradient_cache=nil
  if purge then
    for _,entry in pairs(texture_pool) do discard_texture(entry,skip_detach) end
    texture_pool={};texture_count=0
  end
end
function M.texture_cache_stats()
  return texture_count,texture_cache and texture_cache.uploaded or 0
end

local function texture_supported(ctx)
  local r = reaper
  return ctx ~= nil and r
    and type(r.ImGui_CreateImageFromSize) == "function"
    and type(r.ImGui_Image_SetPixels_Array) == "function"
    and type(r.ImGui_DrawList_AddImage) == "function"
    and type(r.ImGui_Attach) == "function"
    and type(r.new_array) == "function"
end

local function level_at(values, position, row_count)
  if not values then return 0 end
  local a = clamp(math.floor(position), 1, row_count)
  local b = math.min(row_count, a + 1)
  local fraction = clamp(position - a, 0, 1)
  return (values[a] or 0) * (1 - fraction) + (values[b] or 0) * fraction
end

local function upload_texture_column(cache, column, left_values, right_values, blend)
  local height, rows = cache.height, cache.rows
  local pixels = cache.pixels
  for y = 0, height - 1 do
    -- Matrix row #1 is the lowest frequency. Image y=0 is the top.
    local row_position = rows - (y + 0.5) * rows / height + 0.5
    local left = level_at(left_values, row_position, rows)
    local right = level_at(right_values, row_position, rows)
    pixels[y + 1] = spectral_color(left + (right - left) * blend, 255)
  end
  reaper.ImGui_Image_SetPixels_Array(cache.image, column, 0, 1, height, pixels)
end

-- Tiny frequency-axis Gaussian-like filter applied to visualization only;
-- the raw dB/FFT matrix (including disk caches) remains untouched.
local function soften_rows(values,rows)
  if not values then return nil end
  local out={}
  for row=1,rows do
    local current=values[row] or 0
    local a=values[math.max(1,row-1)] or current
    local b=values[math.min(rows,row+1)] or current
    local c=values[math.max(1,row-2)] or a
    local d=values[math.min(rows,row+2)] or b
    out[row]=current*0.50+(a+b)*0.20+(c+d)*0.05
  end
  return out
end

local function texture_key(ctx,job)
  -- An analysis range/profile uniquely identifies the displayed columns.
  -- REAPER's own context identity prevents cross-context use of textures.
  return table.concat({tostring(ctx),tostring(job.path or ''),
    string.format('%.3f',job.start_time or 0),
    string.format('%.3f',job.end_time or 0),
    tostring(job.columns),tostring(job.rows),tostring(job.fft_size),'soft3x',
    active_light and 'L' or 'D',active_adjust_key},'|')
end

local function ensure_texture(ctx,job)
  if not texture_supported(ctx) or texture_failed_job==job then return nil end
  texture_clock=texture_clock+1
  local key=texture_key(ctx,job)
  if texture_cache and texture_cache.key~=key then texture_cache=nil end
  if not texture_cache then
    local cache=texture_pool[key]
    if cache and (cache.ctx~=ctx or (cache.job~=job and not job.cached)) then
      -- Reanalysed audio must never show a stale cached bitmap.
      discard_texture(cache);texture_pool[key]=nil;texture_count=texture_count-1
      cache=nil
    end
    if not cache then
      -- Upsample on the IMAGE side only: 2x horizontal/vertical does NOT
      -- require more FFTs. Spatial smoothing removes the hard 8-bit tiles.
      local width,height=job.columns*3,job.rows*3
      cache={key=key,ctx=ctx,job=job,width=width,height=height,
        rows=job.rows,uploaded=0,softened={},pixels=reaper.new_array(height),last_used=texture_clock}
      cache.image=reaper.ImGui_CreateImageFromSize(width,height)
      if not cache.image then return nil end
      reaper.ImGui_Attach(ctx,cache.image)
      texture_pool[key]=cache;texture_count=texture_count+1
      prune_textures(key)
    end
    texture_cache=cache
  end
  local cache=texture_cache
  cache.job=job;cache.last_used=texture_clock
  -- One image update per FFT column (formerly three); limited to a few
  -- milliseconds of work per UI frame. Already uploaded MRU hits are O(1).
  local available=job.complete and job.columns or math.min(job.columns,(job.next_column or 1)-1)
  local next_column=math.min(available,cache.uploaded+24)
  for col=cache.uploaded+1,next_column do
    local values=job.matrix[col]
    if not values then break end
    cache.softened[col]=soften_rows(values,job.rows)
    local here=cache.softened[col]
    local previous=cache.softened[col-1] or here
    -- Linear interpolation across column centers; repair the previous
    -- column's right-most subpixels as this FFT column becomes available.
    upload_texture_column(cache,(col-1)*3,previous,here,0.67)
    upload_texture_column(cache,(col-1)*3+1,here,here,1)
    upload_texture_column(cache,(col-1)*3+2,here,here,1)
    if col>1 then
      upload_texture_column(cache,(col-2)*3+2,previous,here,0.33)
    end
    cache.uploaded=col
  end
  return cache.image
end

local function draw_spectrogram_texture(draw_list, ctx, x, y, width, height, job, mirrored)
  if not texture_supported(ctx) or texture_failed_job == job then return false end
  local ok, image_or_error = pcall(ensure_texture, ctx, job)
  if not ok or not image_or_error then
    -- Do not retry a broken image API every frame.
    if texture_cache and texture_cache.key then
      local bad=texture_pool[texture_cache.key]
      if bad then discard_texture(bad);texture_pool[texture_cache.key]=nil;texture_count=texture_count-1 end
    end
    M.clear_texture()
    texture_failed_job=job
    return false
  end
  local ok_draw = pcall(reaper.ImGui_DrawList_AddImage,
    draw_list, image_or_error, x, y, x + width, y + height,
    mirrored and 1 or 0, 0, mirrored and 0 or 1, 1)
  if not ok_draw then
    if texture_cache and texture_cache.key then
      local bad=texture_pool[texture_cache.key]
      if bad then discard_texture(bad);texture_pool[texture_cache.key]=nil;texture_count=texture_count-1 end
    end
    M.clear_texture()
    texture_failed_job=job
    return false
  end
  return true
end

-- Bilinear CPU fallback for older ReaImGui / unavailable bitmap APIs.
-- Keep interpolation even when texture upload fails: never render 72x48
-- nearest-neighbour blocks for a disk-cached FFT again.
local function draw_spectrogram(draw_list,x,y,width,height,job,mirrored)
  if not job or not job.matrix then return 0 end
  local columns,rows=job.columns or 0,job.rows or 0
  if columns<1 or rows<1 then return 0 end
  local display_cols=math.max(1,math.min(columns,192,math.ceil(width/2)))
  local display_rows=math.max(1,math.min(rows,104,math.ceil(height/1.5)))
  local count=0
  local softened={}
  local function at(col,row)
    col=clamp(col,1,columns)
    if not softened[col] and job.matrix[col] then
      softened[col]=job.matrix[col]
    end
    return level_at(softened[col],row,rows)
  end
  for col=1,display_cols do
    local u=clamp((col-.5)*columns/display_cols+.5,1,columns)
    local a=math.floor(u);local b=math.min(columns,a+1)
    local blend=u-a
    local cx=mirrored and (display_cols-col) or (col-1)
    local x1=x+cx*width/display_cols
    local x2=x+(cx+1)*width/display_cols+.3
    for row=1,display_rows do
      local v=clamp((row-.5)*rows/display_rows+.5,1,rows)
      local level=at(a,v)*(1-blend)+at(b,v)*blend
      if level>.004 then
        local y1=y+height-row*height/display_rows
        local y2=y+height-(row-1)*height/display_rows+.3
        reaper.ImGui_DrawList_AddRectFilled(draw_list,x1,y1,x2,y2,spectral_color(level,255),0)
        count=count+1
      end
    end
  end
  return count
end

-- Display a cached FFT as antialiased GPU-interpolated gradient quads.
-- ImGui's AddRectFilledMultiColor blends four vertex colours on the GPU;
-- unlike the old pixelated rectangle fallback, this does not rely on the
-- Image_SetPixels_Array upload path (which can return an empty cached image
-- on some ReaImGui installations). Keep original 256 x 128 FFT matrix.
local function draw_spectrogram_gradient(draw_list,x,y,width,height,job,mirrored)
  local r=reaper
  if type(r.ImGui_DrawList_AddRectFilledMultiColor)~='function' then
    return draw_spectrogram(draw_list,x,y,width,height,job,mirrored)
  end
  if not job or not job.matrix then return 0 end
  local nc,nr=job.columns or 0,job.rows or 0
  if nc<2 or nr<2 or width<=0 or height<=0 then return 0 end
  -- Keep the native 256x128 Detail FFT and JKKSP cache unchanged. Only the
  -- display tessellation is capped: bilinear GPU gradients keep the visible
  -- image smooth, while the worst-case native draw calls drop ~42% compared
  -- with the former 192x104-cell mesh (144x80 ~= 11.5K quads).
  local sx=math.max(2,math.min(nc,144,math.ceil(width/2)))
  local sy=math.max(2,math.min(nr,80,math.ceil(height/1.5)))
  local ready=job.complete==true
  local mesh=gradient_cache
  if not (ready and mesh and mesh.job==job and mesh.matrix==job.matrix
      and mesh.sx==sx and mesh.sy==sy and mesh.light==active_light
      and mesh.adjust==active_adjust_key) then
    -- During FFT generation, incomplete columns change each frame. Cache the
    -- mesh only once the job is complete; never leave stale partial columns.
    local softened={}
    local function level(ci,ri)
      ci=clamp(ci,1,nc)
      -- Keep cached and live Detail FFTs identical: no additional blur.
      if not softened[ci] then softened[ci]=job.matrix[ci] end
      return level_at(softened[ci],ri,nr)
    end
    local function sample(col,row)
      local ci=clamp(col,1,nc)
      local ai=math.floor(ci);local bi=math.min(nc,ai+1)
      local t=ci-ai
      return level(ai,row)*(1-t)+level(bi,row)*t
    end
    local cols={}
    for i=0,sx do
      local u=clamp(1+i*(nc-1)/sx,1,nc)
      local values={}
      for j=0,sy do
        local v=clamp(nr-j*(nr-1)/sy,1,nr)
        values[j+1]=sample(u,v)
      end
      cols[i+1]=values
    end
    mesh={job=job,matrix=job.matrix,sx=sx,sy=sy,light=active_light,
      adjust=active_adjust_key,cells={}}
    for i=1,sx do
      local a,b=cols[i],cols[i+1]
      local column={}
      mesh.cells[i]=column
      for j=1,sy do
        local va,vb,vc,vd=a[j],b[j],b[j+1],a[j+1]
        if math.max(va,vb,vc,vd)>0.002 then
          column[j]={spectral_color(va),spectral_color(vb),
            spectral_color(vc),spectral_color(vd)}
        end
      end
    end
    gradient_builds=gradient_builds+1
    gradient_cache=ready and mesh or nil
  else
    gradient_hits=gradient_hits+1
  end
  local count=0
  for i=1,sx do
    local x1=x+(i-1)*width/sx
    local x2=x+i*width/sx
    if mirrored then x1,x2=x+width-(x2-x),x+width-(x1-x) end
    for j,colors in pairs(mesh.cells[i]) do
      local y1=y+(j-1)*height/sy
      local y2=y+j*height/sy
      local ul,ur,br,bl=colors[1],colors[2],colors[3],colors[4]
      if mirrored then ul,ur,br,bl=ur,ul,bl,br end
      r.ImGui_DrawList_AddRectFilledMultiColor(draw_list,x1,y1,x2,y2,ul,ur,br,bl)
      count=count+1
    end
  end
  return count
end

local function draw_grid(draw_list, x, y, width, height, view_start, view_end, label_color)
  local divisions = 4
  for i = 0, divisions do
    local px = x + width * (i / divisions)
    reaper.ImGui_DrawList_AddLine(draw_list, px, y, px, y + height, rgba(112, 126, 144, 48), 1)
    local time = view_start + (view_end - view_start) * (i / divisions)
    reaper.ImGui_DrawList_AddText(draw_list, px + 3, y + 3, label_color, format_time(time))
  end
end

local function draw_waveforms(draw_list, x, y, width, height, waveform, options)
  if not waveform or not waveform.channels then return 0 end
  local channels = waveform.channel_count or #waveform.channels
  if channels < 1 then return 0 end

  local enabled = options.channel_enabled or {}
  local visible_count = 0
  for ch = 1, channels do
    if enabled[ch] ~= false then visible_count = visible_count + 1 end
  end
  if visible_count < 1 then visible_count = 1 end

  local lane_h = height / visible_count
  local lane_index, lines = 0, 0
  local wave_color = options.wave_color or rgba(214, 234, 244, 240)
  local outline_color = options.outline_color or options.grid_color or rgba(255, 255, 255, 34)
  local vertical_zoom = clamp(tonumber(options.vertical_zoom) or 1,0.25,6)

  for ch = 1, channels do
    if enabled[ch] ~= false then
      local lane_y = y + lane_index * lane_h
      local center_y = lane_y + lane_h * 0.5
      local amplitude = math.max(1, lane_h * 0.43)
      local data = waveform.channels[ch]

      if lane_index > 0 then
        reaper.ImGui_DrawList_AddLine(draw_list, x, lane_y, x + width, lane_y, outline_color, 1)
      end
      reaper.ImGui_DrawList_AddLine(draw_list, x, center_y, x + width, center_y,
        options.grid_color or rgba(255, 255, 255, 45), 1)

      if data and data.maximum and data.minimum then
        local count = math.min(#data.maximum, #data.minimum)
        local step = math.max(1, math.floor(count / math.max(1, math.floor(width * 1.8))))
        for i = 1, count, step do
          local pos = (i - 1) / math.max(1, count - 1)
          local px = x + (options.mirrored and (1-pos) or pos) * width
          local maximum = clamp(tonumber(data.maximum[i]) or 0, -1.2, 1.2)
          local minimum = clamp(tonumber(data.minimum[i]) or 0, -1.2, 1.2)
          local top = clamp(center_y - maximum * amplitude * vertical_zoom,lane_y,lane_y+lane_h)
          local bottom = clamp(center_y - minimum * amplitude * vertical_zoom,lane_y,lane_y+lane_h)
          if bottom < top then top, bottom = bottom, top end
          -- Peak-strength coloring (JKK Visualizer / Global Sampler ramp) when provided.
          local line_color = wave_color
          if options.wave_color_fn then
            line_color = options.wave_color_fn(math.max(math.abs(maximum), math.abs(minimum)))
          end
          reaper.ImGui_DrawList_AddLine(draw_list, px, top, px, bottom, line_color, 1.15)
          lines = lines + 1
        end
      end
      lane_index = lane_index + 1
    end
  end
  return lines
end

function M.draw(ctx, canvas, waveform, spectrogram, options)
  options = options or {}
  local r = reaper
  local draw_list = r.ImGui_GetWindowDrawList(ctx)
  local x, y, width, height = canvas.x, canvas.y, canvas.width, canvas.height
  local mode = options.mode or "hybrid"
  local view_start = options.view_start or 0
  local view_end = options.view_end or (waveform and waveform.end_time) or 1
  local text_color = options.text_color or rgba(237, 237, 237, 255)
  local background = options.background or (active_light and rgba(240,242,247,255) or rgba(13,13,15,255))

  r.ImGui_DrawList_AddRectFilled(draw_list, x, y, x + width, y + height, background, 5)

  local use_spectrogram = mode ~= "waveform"
  local use_waveform = mode ~= "spectrogram"
  local spec_drawn = 0
  if use_spectrogram and spectrogram and spectrogram.matrix then
    -- Display the exact SAME Detail FFT matrix with the SAME vertex
    -- interpolation for fresh analysis and for every subsequent cache load.
    -- The old mixed image/gradient paths were responsible for visible
    -- sharpness changes when navigating away and back to a source.
    spec_drawn=draw_spectrogram_gradient(draw_list,x,y,width,height,spectrogram,options.mirrored)
  elseif texture_cache then
    M.clear_texture()
  end

  draw_grid(draw_list, x, y, width, height, view_start, view_end, options.grid_color or rgba(183, 195, 207, 145))

  if use_waveform then
    draw_waveforms(draw_list, x, y, width, height, waveform, options)
  end

  -- Read-only 12px region band: soft translucent fill, no resize handles.
  local regions=options.variations or {}
  local region_h=12
  local span=math.max(1e-9,view_end-view_start)
  local function region_x(t)
    if options.mirrored then t=(options.source_duration or view_end)-t end
    return x+(t-view_start)/span*width
  end
  for index,region in ipairs(regions) do
    local x1,x2=region_x(region.start),region_x(region.finish)
    if x1>x2 then x1,x2=x2,x1 end
    x1=clamp(x1,x,x+width);x2=clamp(x2,x,x+width)
    if x2>x1 then
      local selected=index==options.variation_selected
      r.ImGui_DrawList_AddRectFilled(draw_list,x1,y+region_h,x2,y+height,
        selected and rgba(100,205,247,35) or rgba(100,190,231,18),0)
      r.ImGui_DrawList_AddRectFilled(draw_list,x1,y,x2,y+region_h,
        selected and rgba(119,217,255,147) or rgba(64,157,209,110),1)
      r.ImGui_DrawList_AddRect(draw_list,x1,y,x2,y+height,
        selected and rgba(166,233,255,150) or rgba(92,192,229,95),0,0,1)
    end
  end

  local selection_start = options.selection_start
  local selection_end = options.selection_end
  if selection_start and selection_end and selection_end > selection_start then
    local span = math.max(1e-9, view_end - view_start)
    local a = clamp((selection_start - view_start) / span, 0, 1)
    local b = clamp((selection_end - view_start) / span, 0, 1)
    if b > a then
      r.ImGui_DrawList_AddRectFilled(
        draw_list, x + a * width, y, x + b * width, y + height,
        rgba(43, 153, 198, 52), 0)
      r.ImGui_DrawList_AddRect(
        draw_list, x + a * width, y, x + b * width, y + height,
        rgba(96, 205, 235, 220), 0, 0, 1.2)
      -- Inverted 12px region-style handle at the BOTTOM: grabbing this
      -- amber strip exports the manual In/Out range directly to Arrange.
      local left,right=x+a*width,x+b*width
      local top,bottom=y+height-12,y+height
      r.ImGui_DrawList_AddRectFilled(draw_list,left,top,right,bottom,
        rgba(238,176,89,167),1)
      r.ImGui_DrawList_AddLine(draw_list,left,top,right,top,
        rgba(255,211,128,240),1.2)
      if right-left>=24 and type(r.ImGui_DrawList_AddTriangleFilled)=='function' then
        r.ImGui_DrawList_AddTriangleFilled(draw_list,left,top,left+6,top,left,top+6,
          rgba(255,220,146,245))
        r.ImGui_DrawList_AddTriangleFilled(draw_list,right,top,right-6,top,right,top+6,
          rgba(255,220,146,245))
      end
    end
  end

  -- Onset guide is independent of the playhead; stays visible when paused.
  local onset=options.onset_time
  if type(onset)=='number' and onset>0.025 and onset>=view_start and onset<=view_end then
    local px=x+(onset-view_start)/math.max(1e-9,view_end-view_start)*width
    local onset_color=rgba(110,235,190,220)
    r.ImGui_DrawList_AddLine(draw_list,px,y,px,y+height,onset_color,1.5)
    r.ImGui_DrawList_AddTriangleFilled(draw_list,px-4,y+1,px+4,y+1,px,y+7,onset_color)
  end
  local cursor_time = options.cursor_time
  if cursor_time and cursor_time >= view_start and cursor_time <= view_end then
    local ratio = (cursor_time - view_start) / math.max(1e-9, view_end - view_start)
    local px = x + ratio * width
    r.ImGui_DrawList_AddLine(draw_list, px, y, px, y + height, rgba(255, 235, 150, 245), 1.5)
    r.ImGui_DrawList_AddTriangleFilled(
      draw_list, px - 5, y, px + 5, y, px, y + 7, rgba(255, 235, 150, 245))
  end

  local progress_text
  if use_spectrogram and spectrogram then
    if spectrogram.complete then
      progress_text = string.format("FFT %d / %d", spectrogram.columns, spectrogram.columns)
    else
      progress_text = string.format("FFT %d%%", math.floor(((spectrogram.next_column or 1) - 1) / math.max(1, spectrogram.columns) * 100))
    end
  elseif use_spectrogram then
    progress_text = "Spectrogram unavailable"
  else
    progress_text = "Waveform"
  end

  -- Keep diagnostic text above the bottom selection drag handle.
  local has_selection=selection_start and selection_end and selection_end>selection_start
  r.ImGui_DrawList_AddText(draw_list, x + 7, y + height - (has_selection and 31 or 18), text_color, progress_text)
  return { spectrogram_cells = spec_drawn }
end

M.format_time = format_time
return M
