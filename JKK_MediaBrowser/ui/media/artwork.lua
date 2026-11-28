-- @noindex
-- Artwork display: embedded media-db jpeg/png offset or an explicit cover.jpg/png
-- next to the media. Always reserves the configured square even when absent.
local Palette=require("ui.theme.theme_palette")
local Profiler=require('ui.selection_profiler')
local Wav=require('database.metadata.wav_writer')
local M = {}
-- EDIT HERE: Inspector artwork sizes (px). Shifted up one step: the old medium
-- is now small, the old large is now medium, large is new.
local sizes = { small = 142, medium = 210, large = 290 }
local MAX_BYTES = 12 * 1024 * 1024
local MAX_CACHED_IMAGES = 8   -- bounded ReaImGui textures, detached on eviction
local MAX_ITEM_ALIASES = 96  -- prevents repeated lookup of recently visited files
local ARTWORK_SETTLE_SECONDS = 0.11

-- REAPER imports normally supply DATA:j (image offset/length). JKK's own
-- metadata-only Rescan can create valid FILE/USER records without that
-- optional DATA:j. Recover embedded artwork lazily for the selected file,
-- using a single PCM source only when the DB lacks a usable image descriptor.
local function image_bytes(item, value)
  local mime = tostring(value or ''):match('mime:(image/[%w%+%-]+)')
  local offset = tonumber(tostring(value or ''):match('offset:(%d+)'))
  local length = tonumber(tostring(value or ''):match('length:(%d+)'))
  if mime ~= 'image/jpeg' and mime ~= 'image/png' then return nil end
  if not offset or not length or length < 8 or length > MAX_BYTES then return nil end
  local f=io.open(item.path or '', 'rb')
  if not f then return nil end
  local size=f:seek('end')
  if not size or offset+length>size then f:close();return nil end
  f:seek('set',offset)
  local bytes=f:read(length)
  f:close()
  if mime=='image/png' and bytes and bytes:sub(1,4)=='\137PNG' then return bytes end
  if mime=='image/jpeg' and bytes and bytes:sub(1,2)=='\255\216' then return bytes end
  return nil
end
local function source_artwork(item)
  local r=reaper
  if not r or type(r.PCM_Source_CreateFromFile)~='function'
    or type(r.PCM_Source_Destroy)~='function'
    or type(r.GetMediaFileMetadata)~='function' then return nil end
  local ok,source=pcall(r.PCM_Source_CreateFromFile,item.path)
  if not ok or not source then return nil end
  local result=nil
  for _,key in ipairs({'ID3:APIC','APIC'}) do
    local queried,_,value=pcall(r.GetMediaFileMetadata,source,key)
    if queried and type(value)=='string' then
      result=image_bytes(item,value)
      if result then break end
    end
  end
  pcall(r.PCM_Source_Destroy,source)
  return result
end
local function load_embedded(item)
  -- After editing, the old DB DATA:j offset refers to the pre-edit WAV.
  if item and item._jkk_artwork_revision then
    return Wav.read_artwork(item.path)
  end
  local bytes=image_bytes(item,item.data and item.data.j)
  if bytes then return bytes end
  return image_bytes(item,item.user and item.user['ID3:APIC'])
end
local SIDE_NAMES={ "cover.jpg", "folder.jpg", "cover.png", "folder.png" }
local function sidecar_candidates(item)
  local path=tostring(item.path or '')
  local folder=path:match('^(.*)[/\\][^/\\]+$')
  if not folder then return nil end
  local sep=path:find('\\',1,true) and '\\' or '/'
  local paths={}
  for _,name in ipairs(SIDE_NAMES) do paths[#paths+1]=folder..sep..name end
  return paths
end
local function load_sidecar(item, paths)
  for _,candidate in ipairs(paths or {}) do
    local f=io.open(candidate,'rb')
    if f then
      local length=f:seek('end')
      if length and length>=8 and length<=MAX_BYTES then
        f:seek('set',0)
        local bytes=f:read(length)
        f:close()
        if bytes then return bytes,candidate end
      else
        f:close()
      end
    end
  end
  return nil,nil
end
local function clock()
  local r=reaper
  return r and type(r.time_precise)=='function' and r.time_precise() or os.clock()
end
local function scoped(name,fn)
  local token=Profiler.begin_scope(name)
  local ok,a,b,c=pcall(fn)
  Profiler.end_scope(token)
  if not ok then return nil,nil,nil end
  return a,b,c
end
local function artwork_cache(state)
  if not state._artwork_cache then
    state._artwork_cache={entries={},by_item={},by_sidecar={},item_order={},item_known={},sequence=0}
  end
  return state._artwork_cache
end
local function touch(cache,entry)
  cache.sequence=cache.sequence+1
  entry.last_used=cache.sequence
  return entry
end
local function remember_item(cache,key,entry)
  -- Store false for a verified missing image. A pending lookup is never
  -- cached: it might be superseded by another selection.
  if not cache.item_known[key] then
    cache.item_known[key]=true
    cache.item_order[#cache.item_order+1]=key
    if #cache.item_order>MAX_ITEM_ALIASES then
      local old=table.remove(cache.item_order,1)
      cache.by_item[old]=nil
      cache.item_known[old]=nil
    end
  end
  cache.by_item[key]=entry
end
local function evict_old_images(ctx,state,cache)
  while #cache.entries>MAX_CACHED_IMAGES do
    local old_index,old_time=nil,math.huge
    for i,entry in ipairs(cache.entries) do
      if entry.image~=state.artwork_image and entry.last_used<old_time then
        old_index,old_time=i,entry.last_used
      end
    end
    if not old_index then break end
    local old=table.remove(cache.entries,old_index)
    if old.sidecar then cache.by_sidecar[old.sidecar]=nil end
    for key,entry in pairs(cache.by_item) do
      if entry==old then cache.by_item[key]=nil end
    end
    if ctx and reaper and type(reaper.ImGui_Detach)=='function' then
      pcall(reaper.ImGui_Detach,ctx,old.image)
    end
    old.image=nil
  end
end
local function adopt(state,cache,key,entry)
  if entry then touch(cache,entry) end
  state.artwork_image=entry and entry.image or nil
  state.artwork_key=key
  state.artwork_pending=false
  state.artwork_ready_at=nil
  return state.artwork_image
end
function M.size(state)
  return sizes[state.layout_profiles and state.layout_profiles.artwork and state.layout_profiles.artwork.size] or sizes.medium
end
function M.load_for_item(ctx,state,item)
  local r=reaper
  -- A placeholder in the waveform area must not reset an image currently
  -- visible in the Inspector. Actual empty selections display a placeholder.
  if not item or type(item.path)~='string' or item.path=='' then return nil end
  local updated=state._artwork_updated_paths and state._artwork_updated_paths[item.path]
  local key=item.path..'\0'..tostring(item.data and item.data.j or '')..'\0'..
    tostring(item.user and item.user['ID3:APIC'] or '')..'\0'..tostring(updated or '')
  local cache=artwork_cache(state)
  if state.artwork_key~=key then
    state.artwork_key=key
    local existing=cache.by_item[key]
    if existing~=nil then
      if existing==false then return adopt(state,cache,key,nil) end
      if existing.image then
        local marker=Profiler.begin_scope('artwork.cache_hit')
        local image=adopt(state,cache,key,existing)
        Profiler.end_scope(marker)
        return image
      end
      cache.by_item[key]=nil
    end
    -- Keep previous artwork visible until the new image is actually ready.
    -- Unlike the former M.close() call, no texture is detached on selection.
    state.artwork_ready_at=clock()+ARTWORK_SETTLE_SECONDS
    state.artwork_pending=true
  end
  if not state.artwork_pending then return state.artwork_image end
  if clock()<(state.artwork_ready_at or 0) then return state.artwork_image end
  state.artwork_pending=false
  if type(r.ImGui_CreateImageFromMem)~='function' then return state.artwork_image end

  local bytes,sidecar,entry=scoped('artwork.bytes_lookup',function()
    local embedded=updated and Wav.read_artwork(item.path) or load_embedded(item)
    if embedded then return embedded end
    local candidates=sidecar_candidates(item)
    -- All files using a folder.jpg/cover.jpg can share a single GPU texture.
    -- Embedded DATA:j always takes precedence over the folder image.
    for _,path in ipairs(candidates or {}) do
      local prior=cache.by_sidecar[path]
      if prior and prior.image then return nil,path,prior end
    end
    local side_bytes,source=load_sidecar(item,candidates)
    if side_bytes then return side_bytes,source end
    return source_artwork(item)
  end)
  if entry and entry.image then
    remember_item(cache,key,entry)
    local marker=Profiler.begin_scope('artwork.cache_hit')
    local image=adopt(state,cache,key,entry)
    Profiler.end_scope(marker)
    return image
  end
  if not bytes then
    remember_item(cache,key,false)
    return adopt(state,cache,key,nil)
  end
  -- Texture uploads can be costly. Never run them for a superseded selection;
  -- at this point the target has survived the 110ms settling window.
  local image=scoped('artwork.texture_create',function()
    local ok,created=pcall(r.ImGui_CreateImageFromMem,bytes)
    if not ok or not created then return nil end
    if type(r.ImGui_Attach)=='function' then
      local attached=pcall(r.ImGui_Attach,ctx,created)
      if not attached then return nil end
    end
    return created
  end)
  if not image then
    remember_item(cache,key,false)
    return adopt(state,cache,key,nil)
  end
  local fresh=touch(cache,{image=image,sidecar=sidecar})
  cache.entries[#cache.entries+1]=fresh
  if sidecar then cache.by_sidecar[sidecar]=fresh end
  remember_item(cache,key,fresh)
  local result=adopt(state,cache,key,fresh)
  evict_old_images(ctx,state,cache)
  return result
end
-- Check embedded/sidecar artwork incrementally when many WAVs are selected.
-- Compare actual image bytes, not APIC offsets (different WAVs can embed the
-- same picture at different byte offsets). Stop on the first difference.
-- One source file per frame prevents an expensive multi-selection UI stall.
function M.common_selection(state,items,stamp)
  if not items or #items==0 then return nil end
  if #items==1 then return items[1] end
  local pending=state._artwork_multi
  if not pending or pending.stamp~=stamp or pending.items~=items then
    pending={stamp=stamp,items=items,index=1,first=nil,has_first=false,done=false,matched=true}
    state._artwork_multi=pending
  end
  if pending.done then return pending.matched and pending.first and items[1] or nil end
  local item=items[pending.index]
  if item then
    local updated=state._artwork_updated_paths and state._artwork_updated_paths[item.path]
    local bytes=updated and Wav.read_artwork(item.path) or load_embedded(item)
    if not bytes then bytes=load_sidecar(item,sidecar_candidates(item)) end
    if not bytes then bytes=source_artwork(item) end
    if not pending.has_first then
      pending.first=bytes;pending.has_first=true
    elseif pending.first~=bytes then
      pending.matched=false;pending.done=true;pending.first=nil
    end
    pending.index=pending.index+1
  end
  if pending.index>#items then pending.done=true end
  return pending.done and pending.matched and pending.first and items[1] or nil
end
-- Mark a completed binary edit so newly displayed textures cannot reuse
-- cached offsets or stale textures. A new selection gets a fresh read.
function M.invalidate(state,path)
  if not state or not path then return end
  state._artwork_updated_paths=state._artwork_updated_paths or {}
  state._artwork_updated_paths[path]=(state._artwork_updated_paths[path] or 0)+1
  local cache=state._artwork_cache
  if cache then
    for key in pairs(cache.by_item) do
      if key:sub(1,#path+1)==path..'\0' then
        cache.by_item[key]=nil;cache.item_known[key]=nil
      end
    end
  end
  state.artwork_image=nil;state.artwork_key=nil;state.artwork_pending=false
  state._artwork_multi=nil
end
local function choose_artwork(ctx,state,item)
  local r=reaper
  if not item or type(item.path)~='string' or not item.path:lower():match('%.wav$') then
    state.notice='Artwork editing requires one selected WAV file.';return
  end
  if type(r.GetUserFileNameForRead)~='function' then
    state.notice='REAPER image file selection is unavailable.';return
  end
  local chosen,path=r.GetUserFileNameForRead('','Select replacement JPEG/PNG artwork','')
  if not chosen or not path then return end
  local ext=path:lower():match('%.([^./\\]+)$')
  local mime=(ext=='jpg' or ext=='jpeg') and 'image/jpeg' or (ext=='png' and 'image/png')
  if not mime then state.notice='Artwork must be JPEG (.jpg/.jpeg) or PNG (.png).';return end
  local f,err=io.open(path,'rb')
  if not f then state.notice='Cannot read image: '..tostring(err);return end
  local size=f:seek('end') or 0;f:seek('set',0)
  if size<8 or size>MAX_BYTES then
    f:close();state.notice='Artwork must be smaller than 12 MiB.';return
  end
  local bytes=f:read(size);f:close()
  local valid,why=Wav.validate_artwork({bytes=bytes,mime=mime})
  if not valid then state.notice='Invalid image: '..tostring(why);return end
  if type(r.ShowMessageBox)=='function' then
    local answer=r.ShowMessageBox('Replace embedded artwork in this WAV?\n'..item.path..
      '\n\nOriginal WAV data will be rewritten. Use a backup for testing.',
      'Replace WAV Artwork',4)
    if answer~=6 then return end
  end
  local model=state.model
  if not model then state.notice='No JKK browser model for artwork update';return end
  local Actions=require('ui.metadata.edit_actions')
  local task,why=Actions.begin(state,model,{
    [item.path]={item=item,changes={[Wav.ARTWORK_KEY]={bytes=bytes,mime=mime}}}
  })
  if not task then state.notice='Artwork edit failed: '..tostring(why) end
end
-- Export the actual JPEG/PNG artwork without touching the source WAV.
-- Embedded APIC takes precedence over folder.jpg / cover.png, just as it does
-- in the visualizer. A Save As path is explicitly selected by the user.
local function export_artwork(state,item)
  local r=reaper
  if not item or type(item.path)~='string' or
      not item.path:lower():match('%.wav$') then
    state.notice='Artwork export requires one selected WAV file.';return
  end
  local bytes,mime=Wav.read_artwork(item.path)
  if not bytes then
    bytes=load_embedded(item) or source_artwork(item)
  end
  if not bytes then bytes=select(1,load_sidecar(item,sidecar_candidates(item))) end
  if bytes and bytes:sub(1,8)=='\137PNG\r\n\26\n' then
    mime='image/png'
  elseif bytes and bytes:sub(1,2)=='\255\216' then
    mime='image/jpeg'
  else
    state.notice='No JPEG/PNG artwork can be exported from this WAV.';return
  end
  local ext=mime=='image/png' and '.png' or '.jpg'
  local suggested=item.path:gsub('%.([Ww][Aa][Vv])$','')..'_artwork'..ext
  local path
  if type(r.JS_Dialog_BrowseForSaveFile)=='function' then
    local dir=suggested:match('^(.*)[/\\][^/\\]+$') or '.'
    local name=suggested:match('[^/\\]+$') or ('artwork'..ext)
    local ok,accepted,value=pcall(r.JS_Dialog_BrowseForSaveFile,
      'Export WAV Artwork',dir,name,'Image files (*'..ext..')\0*'..ext..'\0')
    if ok and accepted and type(value)=='string' and value~='' then path=value end
    if ok and not accepted then return end
  end
  if not path and type(r.GetUserInputs)=='function' then
    local accepted,value=r.GetUserInputs('Export WAV Artwork',1,
      'Save image as,extrawidth=400',suggested)
    if accepted then path=value else return end
  end
  if not path or path=='' then
    state.notice='Artwork export requires the Save File dialog (JS_ReaScriptAPI or REAPER file path input).';return
  end
  if not path:lower():match('%.png$') and not path:lower():match('%.jpe?g$') then
    local other=path:match('%.([^./\\]+)$')
    if other then
      state.notice='Artwork export canceled: choose a '..ext..' image filename.';return
    end
    path=path..ext
  end
  if (mime=='image/png' and not path:lower():match('%.png$')) or
     (mime=='image/jpeg' and not path:lower():match('%.jpe?g$')) then
    state.notice='Artwork export canceled: file extension must match '..ext;return
  end
  local existing=io.open(path,'rb')
  if existing then
    existing:close()
    if type(r.ShowMessageBox)~='function' or
      r.ShowMessageBox('Overwrite existing artwork file?\n'..path,'Export WAV Artwork',4)~=6 then return end
  end
  local out,err=io.open(path,'wb')
  if not out then state.notice='Cannot export artwork: '..tostring(err);return end
  local wrote,why=out:write(bytes)
  local closed,close_err=out:close()
  if not wrote or not closed then
    state.notice='Artwork export failed: '..tostring(why or close_err);return
  end
  state.notice='Exported artwork: '..path
end

-- Right-click either artwork to configure both locations.
local function context_settings(ctx, state, item)
  local r = reaper
  if type(r.ImGui_BeginPopupContextItem) ~= "function" then return end
  if r.ImGui_BeginPopupContextItem(ctx, "##jkk_artwork_context") then
    local art = state.layout_profiles.artwork
    r.ImGui_TextDisabled(ctx, "Show artwork in")
    local changed, top = r.ImGui_Checkbox(ctx, ":: File Inspector", art.inspector ~= false)
    if changed then art.inspector = top; state.save_layout_profiles() end
    changed, top = r.ImGui_Checkbox(ctx, ":: Waveform left", art.waveform == true)
    if changed then art.waveform = top; state.save_layout_profiles() end
    if art.inspector ~= false then
      r.ImGui_Separator(ctx)
      r.ImGui_TextDisabled(ctx, "Inspector size")
      for _, choice in ipairs({ {"small", "Small"}, {"medium", "Medium"}, {"large", "Large"} }) do
        if r.ImGui_Selectable(ctx, ':: '..choice[2], art.size == choice[1]) then
          art.size = choice[1]
          state.save_layout_profiles()
        end
      end
    end
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx, 'Edit embedded artwork')
    if (state.multi_count or 0)>1 or not item or
        not tostring(item.path or ''):lower():match('%.wav$') then
      r.ImGui_TextDisabled(ctx,':: Export Artwork... (select one WAV)')
    elseif r.ImGui_Selectable(ctx,':: Export Artwork...',false) then
      export_artwork(state,item)
    end
    if (state.multi_count or 0)>1 or not item or
        not tostring(item.path or ''):lower():match('%.wav$') then
      r.ImGui_TextDisabled(ctx,':: Replace Artwork... (select one WAV)')
    elseif r.ImGui_Selectable(ctx,':: Replace Artwork...',false) then
      choose_artwork(ctx,state,item)
    end
    r.ImGui_EndPopup(ctx)
  end
end
function M.draw(ctx, state, item, location, max_width, deck_height, strict_selection)
  local prefs = state.layout_profiles and state.layout_profiles.artwork or {}
  if location == 'top' and prefs.inspector == false then
    return false -- Inspector draws the Show Artwork recovery button instead.
  end
  if location == 'waveform' and prefs.waveform ~= true then return false end
  local r = reaper
  local size = location == "waveform" and math.max(48, tonumber(deck_height) or 100) or M.size(state)
  if max_width then size = math.min(size, math.max(48, max_width)) end
  if location ~= "waveform" and r.ImGui_GetContentRegionAvail and r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    local width = r.ImGui_GetContentRegionAvail(ctx)
    local left = r.ImGui_GetCursorPosX(ctx)
    if width > size then r.ImGui_SetCursorPosX(ctx, left + (width - size) / 2) end
  end
  -- The visualizer calls this with nil during a first-paint placeholder.
  -- Reuse the current display texture (if any) rather than flashing empty.
  local image
  if strict_selection then
    -- Never leak the previous single-selection image into a different or
    -- still-unverified multi-selection artwork square.
    if item then
      image=M.load_for_item(ctx,state,item)
      if state.artwork_pending then image=nil end
    end
  else
    image = item and M.load_for_item(ctx, state, item) or
      ((state.model and state.model.get_selected_item and state.model:get_selected_item()) and state.artwork_image or nil)
  end
  local drawn = false
  if image and type(r.ImGui_Image) == "function" then
    drawn = pcall(r.ImGui_Image, ctx, image, size, size)
  end
  if not drawn then
    if type(r.ImGui_Dummy) == "function" then
      r.ImGui_Dummy(ctx, size, size)
    else
      r.ImGui_TextDisabled(ctx, "Artwork unavailable")
    end
    if r.ImGui_GetItemRectMin and r.ImGui_GetItemRectMax and r.ImGui_GetWindowDrawList then
      local x1,y1 = r.ImGui_GetItemRectMin(ctx)
      local x2,y2 = r.ImGui_GetItemRectMax(ctx)
      if x1 and x2 then
        r.ImGui_DrawList_AddRectFilled(r.ImGui_GetWindowDrawList(ctx), x1,y1,x2,y2,Palette.get(state).artwork,4)
      end
    end
  end
  local selected=state.model and state.model.get_selected_item and state.model:get_selected_item()
  context_settings(ctx,state,item or selected)
  return true
end
function M.close(ctx, state, skip_native_detach)
  if not state then return end
  local cache=state._artwork_cache
  if not skip_native_detach and reaper and type(reaper.ImGui_Detach)=='function' and ctx then
    local valid=true
    if type(reaper.ImGui_ValidatePtr)=='function' then
      local ok,result=pcall(reaper.ImGui_ValidatePtr,ctx,'ImGui_Context*')
      valid=ok and result==true
    end
    if valid then
      local detached={}
      for _,entry in ipairs(cache and cache.entries or {}) do
        if entry.image and not detached[entry.image] then
          pcall(reaper.ImGui_Detach,ctx,entry.image)
          detached[entry.image]=true
        end
      end
      if state.artwork_image and not detached[state.artwork_image] then
        pcall(reaper.ImGui_Detach,ctx,state.artwork_image)
      end
    end
  end
  state.artwork_image=nil; state.artwork_key=nil
  state.artwork_pending=nil; state.artwork_ready_at=nil
  state._artwork_cache=nil
  state._artwork_multi=nil
  state._artwork_updated_paths=nil
end
return M
