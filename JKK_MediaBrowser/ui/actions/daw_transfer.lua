-- @noindex
-- JKK Media Browser v2.8.19: cursor-preserving single/batch & editable transformed insert.
-- All inserts are ordinary REAPER media items; original media is never overwritten.
local M={}
local PeakGuard=require('ui.actions.send_peak_guard')
local function is_midi(path)
  return type(path)=='string' and (path:lower():match('%.midi?$') or path:lower():match('%.kar$'))~=nil
end
function M.bind_browser(state) M._browser_state=state end
local function maybe_close_after_send()
  local state=M._browser_state
  -- A completed Send to REAPER always stops the browser preview, so the
  -- inserted item and the preview never play on top of each other.
  if state and state.audio_preview and state.audio_preview.playing then
    pcall(state.audio_preview.stop,state.audio_preview)
  end
  if state and state.layout_profiles and state.layout_profiles.close_after_send==true then
    state.open=false -- regular cleanup runs at the next frame boundary
  end
end
M.MODES={selected_track=0,new_track=1,stack_new=2,stack_existing=3}
local function basename(path) return tostring(path or ''):match('[^/\\]+$') or tostring(path or '') end
local function cursor(r)
  if type(r.GetCursorPositionEx)=='function' then return r.GetCursorPositionEx(0) end
  if type(r.GetCursorPosition)=='function' then return r.GetCursorPosition() end
  return 0
end
local function restore_cursor(r,pos)
  if type(r.SetEditCurPos2)=='function' then r.SetEditCurPos2(0,pos,false,false)
  elseif type(r.SetEditCurPos)=='function' then r.SetEditCurPos(pos,false,false) end
end
local function start_undo(r)
  if r.Undo_BeginBlock2 and r.Undo_EndBlock2 then r.Undo_BeginBlock2(0);return 2 end
  if r.Undo_BeginBlock and r.Undo_EndBlock then r.Undo_BeginBlock();return 1 end
  return 0
end
local function end_undo(r,n,label)
  if n==2 then r.Undo_EndBlock2(0,label,-1)
  elseif n==1 then r.Undo_EndBlock(label,-1) end
end
local function validate(r,items,mode,options)
  if M.MODES[mode]==nil then return nil,'Unknown REAPER insert mode.' end
  if type(items)~='table' or #items==0 then return nil,'No source files selected.' end
  for _,entry in ipairs(items) do
    if type(entry.path)~='string' or entry.path=='' then return nil,'Invalid source file.' end
    if r.file_exists and not r.file_exists(entry.path) then return nil,'Source file missing: '..basename(entry.path) end
  end
  local target=options and options.track
  if (mode=='selected_track' or mode=='stack_existing') and not target and (not r.GetSelectedTrack or not r.GetSelectedTrack(0,0)) then
    return nil,'Select a REAPER track first, or choose Insert on New Track.'
  end
  return true
end
local function make_track(r,mode)
  if mode=='selected_track' then return r.GetSelectedTrack(0,0) end
  if not (r.InsertTrackAtIndex and r.GetTrack and r.CountTracks) then return nil end
  local idx=r.CountTracks(0)
  r.InsertTrackAtIndex(idx,true)
  return r.GetTrack(0,idx)
end
local function make_item(r,track,entry,pos)
  if not (r.PCM_Source_CreateFromFile and r.AddMediaItemToTrack and
      r.AddTakeToMediaItem and r.SetMediaItemTake_Source and
      r.SetMediaItemInfo_Value and r.SetMediaItemTakeInfo_Value) then
    return nil,'REAPER media-item API unavailable.'
  end
  -- Force an external MIDI source rather than relying on the user's MIDI
  -- import preference, which may request project-embedded MIDI events.
  local midi=is_midi(entry.path)
  local source=(midi and type(r.PCM_Source_CreateFromFileEx)=='function')
    and r.PCM_Source_CreateFromFileEx(entry.path,true)
    or r.PCM_Source_CreateFromFile(entry.path)
  if not source then return nil,'Cannot read '..basename(entry.path) end
  -- MIDI sources report quarter-note length, while audio reports seconds.
  -- Always derive MIDI length from REAPER's time map (not indexed audio duration).
  local source_length,length_is_qn
  if midi or not entry.duration or entry.duration<=0 then
    if r.GetMediaSourceLength then
      source_length,length_is_qn=r.GetMediaSourceLength(source)
    end
  else
    source_length=tonumber(entry.duration)
  end
  source_length=tonumber(source_length) or 0
  if midi then
    if type(r.GetMediaSourceType)=='function' and
        r.GetMediaSourceType(source)~='MIDI' then
      if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end
      return nil,'The selected file was not recognized as native MIDI.'
    end
    if length_is_qn then
      if type(r.TimeMap2_timeToQN)~='function' or
          type(r.TimeMap2_QNToTime)~='function' then
        if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end
        return nil,'REAPER QN time-map APIs are required for native MIDI.'
      end
      local qn=r.TimeMap2_timeToQN(0,pos)
      source_length=r.TimeMap2_QNToTime(0,qn+source_length)-pos
    end
  end
  if source_length<=0 then
    if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end
    return nil,'Invalid source length: '..basename(entry.path)
  end
  local start=math.max(0,math.min(source_length,tonumber(entry.start_time) or 0))
  local finish=math.max(start,math.min(source_length,tonumber(entry.end_time) or source_length))
  local length=finish-start
  if length<0.005 then
    if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end
    return nil,'Selected range too short.'
  end
  local rate=math.max(0.25,math.min(4,tonumber(entry.playrate) or 1))
  local item=r.AddMediaItemToTrack(track)
  if not item then if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end;return nil,'Could not create item.' end
  local function failure(message)
    if r.DeleteTrackMediaItem then r.DeleteTrackMediaItem(track,item) end
    return nil,message
  end
  local take=r.AddTakeToMediaItem(item)
  if not take then
    if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end
    return failure('Could not create take.')
  end
  local prior_source=r.GetMediaItemTake_Source and r.GetMediaItemTake_Source(take) or nil
  if r.SetMediaItemTake_Source(take,source)==false then
    if r.PCM_Source_Destroy then r.PCM_Source_Destroy(source) end
    return failure('Could not attach source.')
  end
  -- REAPER's setter leaves the previous take source allocated. Release only
  -- that detached source, never the new PCM source now owned by the take.
  if prior_source and prior_source~=source and r.PCM_Source_Destroy then
    r.PCM_Source_Destroy(prior_source)
  end
  local reverse=entry.reverse==true
  if reverse or (entry.start_time~=nil and entry.end_time~=nil and reverse) then
    -- SWS section source handles reverse WITHOUT rendering a new WAV.
    if type(r.BR_SetMediaSourceProperties)~='function' or
       r.BR_SetMediaSourceProperties(take,true,start,length,0,reverse)==false then
      return failure('SWS BR_SetMediaSourceProperties is required for reverse.')
    end
    start=0 -- the SECTION source is already trimmed to the requested region
  end
  r.SetMediaItemInfo_Value(item,'D_POSITION',pos)
  r.SetMediaItemInfo_Value(item,'D_LENGTH',length/rate)
  r.SetMediaItemInfo_Value(item,'B_LOOPSRC',0)
  r.SetMediaItemTakeInfo_Value(take,'D_STARTOFFS',start)
  r.SetMediaItemTakeInfo_Value(take,'D_PLAYRATE',rate)
  r.SetMediaItemTakeInfo_Value(take,'D_PITCH',tonumber(entry.pitch) or 0)
  r.SetMediaItemTakeInfo_Value(take,'B_PPITCH',0)
  if entry.gain_db then r.SetMediaItemTakeInfo_Value(take,'D_VOL',10^((tonumber(entry.gain_db) or 0)/20)) end
  if r.UpdateItemInProject then r.UpdateItemInProject(item) end
  return item,length/rate
end
-- Find the track's current zero-based project index. Track numbers can move
-- when inserting new tracks, so prefer identity over cached IP_TRACKNUMBER.
local function track_index(r,target)
  if not target or not (r.CountTracks and r.GetTrack) then return nil end
  for i=0,r.CountTracks(0)-1 do
    if r.GetTrack(0,i)==target then return i end
  end
  return nil
end
local function create_track(r,index,tracks_created)
  if not (r.InsertTrackAtIndex and r.GetTrack) then return nil end
  r.InsertTrackAtIndex(index,true)
  local track=r.GetTrack(0,index)
  if track then tracks_created[#tracks_created+1]=track end
  return track
end

-- Placement is a file-layout decision, not a playback transformation:
-- selected_track: files sequential on the selected track (legacy default)
-- new_track: files sequential on one newly-created track (legacy default)
-- stack_new: one new track per file, all at the original edit cursor
-- stack_existing: selected track and tracks below it; create tracks at the
--                 end only when there are not enough existing tracks.
-- On successful transfer, follow the newly inserted item(s) in the Arrange.
-- Horizontal scrolling uses the native time viewport; vertical scrolling
-- uses action 40913 with a TEMPORARY target-track selection. Restore the
-- user's original track selection afterwards (item selection stays changed).
local function follow_inserted_items(r,created_items)
  if #created_items==0 then return end
  local earliest,latest,first_track=nil,nil,nil
  for _,record in ipairs(created_items) do
    local item=record.item
    if not first_track then first_track=record.track end
    if item and type(r.GetMediaItemInfo_Value)=='function' then
      local ok_start,start=pcall(r.GetMediaItemInfo_Value,item,'D_POSITION')
      local ok_length,length=pcall(r.GetMediaItemInfo_Value,item,'D_LENGTH')
      if ok_start and ok_length and type(start)=='number' and type(length)=='number'
          and length>0 and start==start and length==length then
        earliest=math.min(earliest or start,start)
        latest=math.max(latest or start+length,start+length)
      end
    end
  end
  if earliest and latest and type(r.GetSet_ArrangeView2)=='function' then
    local ok,view_start,view_end=pcall(r.GetSet_ArrangeView2,0,false,0,0,0,0)
    if ok and type(view_start)=='number' and type(view_end)=='number'
        and view_end>view_start then
      local current_span=view_end-view_start
      local target_span=math.max(current_span,(latest-earliest)*1.18)
      local center=(earliest+latest)/2
      local left=math.max(0,center-target_span/2)
      pcall(r.GetSet_ArrangeView2,0,true,0,0,left,left+target_span)
    end
  end
  if first_track and type(r.Main_OnCommand)=='function' and
      type(r.SetTrackSelected)=='function' and
      type(r.CountSelectedTracks)=='function' and
      type(r.GetSelectedTrack)=='function' then
    local prior={}
    local ok,count=pcall(r.CountSelectedTracks,0)
    if ok and type(count)=='number' then
      for i=0,count-1 do
        local good,track=pcall(r.GetSelectedTrack,0,i)
        if good and track then prior[#prior+1]=track end
      end
      pcall(function()
        if type(r.SetOnlyTrackSelected)=='function' then
          r.SetOnlyTrackSelected(first_track)
        else
          for _,track in ipairs(prior) do r.SetTrackSelected(track,false) end
          r.SetTrackSelected(first_track,true)
        end
        r.Main_OnCommand(40913,0) -- Track: Vertical scroll selected tracks into view
      end)
      -- Preserve the project's original track selection even if scrolling fails.
      pcall(r.SetTrackSelected,first_track,false)
      for _,track in ipairs(prior) do pcall(r.SetTrackSelected,track,true) end
    end
  end
end

-- Select only newly created items and bring REAPER forward after scrolling.
local function finish_selection(r,created_items,manual)
  if manual and #created_items>0 and type(r.SetMediaItemSelected)=='function' then
    if type(r.SelectAllMediaItems)=='function' then pcall(r.SelectAllMediaItems,0,false) end
    for _,record in ipairs(created_items) do pcall(r.SetMediaItemSelected,record.item,true) end
  end
  follow_inserted_items(r,created_items)
  if type(r.UpdateArrange)=='function' then pcall(r.UpdateArrange) end
  if type(r.GetMainHwnd)=='function' then
    local ok,hwnd=pcall(r.GetMainHwnd)
    if ok and hwnd then
      if type(r.JS_Window_SetForeground)=='function' then
        pcall(r.JS_Window_SetForeground,hwnd)
        if type(r.JS_Window_SetFocus)=='function' then pcall(r.JS_Window_SetFocus,hwnd) end
      elseif type(r.BR_Win32_SetForegroundWindow)=='function' then
        pcall(r.BR_Win32_SetForegroundWindow,hwnd)
        if type(r.BR_Win32_SetFocus)=='function' then pcall(r.BR_Win32_SetFocus,hwnd) end
      end
    end
  end
end

-- Keep pending peak preparation separate from the project mutation/Undo.
-- Repeated Send requests cannot interleave with an unfinished batch.
local function copy_entries(items)
  local result={}
  for _,item in ipairs(items) do
    local copy={}
    for k,v in pairs(item) do copy[k]=v end
    result[#result+1]=copy
  end
  return result
end
local function copy_options(options)
  local copy={}
  for k,v in pairs(options or {}) do copy[k]=v end
  return copy
end
function M.cancel_pending()
  if M._peak_pending then PeakGuard.cancel(M._peak_pending.guard) end
  M._peak_pending=nil
end
function M.peak_pending() return M._peak_pending~=nil end

-- Call once per normal UI defer frame (outside an ImGui Begin/End pair).
-- The original drop position, target track, project and file list are frozen
-- when the user releases the drag; never re-read the mouse after build.
function M.tick()
  local pending=M._peak_pending
  if not pending then return false end
  -- The Region/Waveform engine may already be building this same file.
  -- Let its active PCM_Source_BuildPeaks job finish first; never run two
  -- builders against the same cache concurrently. If it fails, we retry here.
  local state=M._browser_state
  local engine=state and state.visualizer
  local current=pending.guard.paths[pending.guard.index]
  if engine and engine.peak_build_state=='running' and engine.source and
      current and current.path==engine.source.path and not pending.guard.source then
    state.notice='Waiting for active REAPER peak build: '..basename(current.path)
    return false
  end
  local status,reason=PeakGuard.tick(pending.guard)
  if status=='working' then
    if M._browser_state then
      M._browser_state.notice=PeakGuard.progress(pending.guard)
    end
    return false
  end
  M._peak_pending=nil
  if status=='error' then
    if M._browser_state then M._browser_state.notice=reason end
    return false,reason
  end
  local r=pending.api
  if pending.project and type(r.EnumProjects)=='function' then
    local ok,active=pcall(r.EnumProjects,-1,'')
    if not ok or active~=pending.project then
      reason='REAPER project changed while preparing peaks. Transfer canceled.'
    end
  end
  if not reason and pending.options.track and type(r.ValidatePtr2)=='function' then
    local ok,valid=pcall(r.ValidatePtr2,0,pending.options.track,'MediaTrack*')
    if not ok or not valid then
      reason='Destination track changed while preparing peaks. Transfer canceled.'
    end
  end
  if reason then
    if M._browser_state then M._browser_state.notice=reason end
    return false,reason
  end
  pending.options._peaks_verified=true
  local success,message=M.insert_many(pending.items,pending.mode,r,pending.options)
  if M._browser_state then M._browser_state.notice=message end
  return success,message
end

function M.insert_many(items,mode,api,options)
  local r=api or reaper
  options=options or {}
  local allowed,err=validate(r,items,mode,options)
  if not allowed then return false,err end
  local manual=(r.AddMediaItemToTrack and r.AddTakeToMediaItem and r.PCM_Source_CreateFromFile)
  if not manual and not r.InsertMedia then return false,'REAPER import API unavailable.' end
  if (mode=='stack_new' or mode=='stack_existing') and
     (not manual or not r.InsertTrackAtIndex or not r.GetTrack or not r.CountTracks) then
    return false,'REAPER track/item APIs are required for vertical insertion.'
  end
  if not options._peaks_verified then
    if M._peak_pending then
      return false,'REAPER peak preparation already in progress. Finish or cancel it first.'
    end
    local guard,peak_err=PeakGuard.begin(items,r)
    if not guard then return false,peak_err end
    if guard.status~='ready' then
      -- The wait may last many frames. Freeze the destination NOW.
      -- The normal insert function restores the CURRENT edit cursor later.
      local frozen=copy_options(options)
      if frozen.position==nil then frozen.position=cursor(r) end
      if frozen.track==nil and type(r.GetSelectedTrack)=='function' then
        frozen.track=r.GetSelectedTrack(0,0)
      end
      local project
      if type(r.EnumProjects)=='function' then
        local ok,current=pcall(r.EnumProjects,-1,'')
        if ok then project=current end
      end
      M._peak_pending={guard=guard,items=copy_entries(items),mode=mode,
        api=r,options=frozen,project=project}
      return true,PeakGuard.progress(guard)
    end
  end
  local original=cursor(r)
  local drop_position=tonumber(options.position)
  if drop_position~=nil and (drop_position~=drop_position or drop_position<0 or drop_position==math.huge) then
    return false,'Invalid drop position.'
  end
  -- Explicit position/track are supplied only by Arrange drag-drop. The edit
  -- cursor is NEVER moved for direct media-item insertion.
  local insert_position=drop_position or original
  local target_track=options.track
  local undo=start_undo(r)
  local count=0
  local created_items,created_tracks={},{}
  local ok,reason=pcall(function()
    if r.PreventUIRefresh then r.PreventUIRefresh(1) end
    local track=nil
    local starting_index=nil
    if manual then
      if mode=='selected_track' then
        track=target_track or r.GetSelectedTrack(0,0)
      elseif mode=='new_track' then
        if not r.CountTracks then error('REAPER track API unavailable.') end
        local idx=target_track and track_index(r,target_track)
        track=create_track(r,idx and (idx+1) or r.CountTracks(0),created_tracks)
      elseif mode=='stack_existing' then
        starting_index=track_index(r,target_track or r.GetSelectedTrack(0,0))
        if starting_index==nil then error('Cannot locate selected track.') end
      elseif mode=='stack_new' then
        local selected=target_track or (r.GetSelectedTrack and r.GetSelectedTrack(0,0))
        starting_index=selected and track_index(r,selected) or nil
        if starting_index==nil then starting_index=r.CountTracks(0)-1 end
        starting_index=starting_index+1
      end
      if (mode=='selected_track' or mode=='new_track') and not track then
        error('Unable to create/find target REAPER track.')
      end
    end
    local position=insert_position
    for index,entry in ipairs(items) do
      if manual then
        local destination=track
        if mode=='stack_new' then
          destination=create_track(r,starting_index+index-1,created_tracks)
        elseif mode=='stack_existing' then
          local ti=starting_index+index-1
          if ti<r.CountTracks(0) then destination=r.GetTrack(0,ti)
          else destination=create_track(r,ti,created_tracks) end
        end
        if not destination then error('Unable to find/create destination track.') end
        local item,duration=make_item(r,destination,entry,position)
        if not item then error(duration) end
        created_items[#created_items+1]={track=destination,item=item}
        if mode=='selected_track' or mode=='new_track' then position=position+duration end
      else
        if mode=='stack_new' or mode=='stack_existing' then
          error('Direct media-item API required for vertical insertion.')
        end
        if entry.reverse or entry.start_time or entry.end_time or entry.pitch or entry.playrate~=nil then
          error('REAPER direct media-item API is required for transformed insert.')
        end
        restore_cursor(r,position)
        local result=r.InsertMedia(entry.path,M.MODES[mode])
        if not result or result==0 then error('REAPER could not import '..basename(entry.path)) end
        if #items>1 then error('This REAPER build requires direct media-item API for batch insert.') end
      end
      count=count+1
    end
  end)
  if not ok then
    if r.DeleteTrackMediaItem then
      for i=#created_items,1,-1 do
        local item=created_items[i]
        pcall(r.DeleteTrackMediaItem,item.track,item.item)
      end
    end
    if r.DeleteTrack then
      for i=#created_tracks,1,-1 do pcall(r.DeleteTrack,created_tracks[i]) end
    end
  end
  if r.PreventUIRefresh then pcall(r.PreventUIRefresh,-1) end
  restore_cursor(r,original)
  local label = ok and ('JKK_Media Browser: Insert %d %s'):format(count, count == 1 and 'Sound' or 'Sounds')
    or 'JKK_Media Browser: Insert Failed'
  end_undo(r,undo,label)
  if r.UpdateArrange then r.UpdateArrange() end
  if not ok then return false,'REAPER insert failed: '..tostring(reason) end
  finish_selection(r,created_items,manual)
  if M._browser_state then
    require('ui.notifications.job_result_notice').dismiss(M._browser_state)
  end
  maybe_close_after_send()
  return true,'Inserted '..count..' sound(s) into REAPER.'
end
function M.insert(path,mode,api)
  return M.insert_many({{path=path}},mode,api)
end
-- Extract visual selection in source-time order, including a mirrored Reverse display.
function M.visual_entry(path,duration,preview,selection_start,selection_end)
  local entry={path=path,duration=duration}
  if preview then
    entry.reverse=preview.reverse==true
    entry.playrate=preview.playrate or 1
    entry.pitch=preview.pitch or 0
    entry.gain_db=preview.gain_db or 0
  end
  if selection_start and selection_end and selection_end-selection_start>=0.005 then
    local a,b=selection_start,selection_end
    if entry.reverse then a,b=duration-selection_end,duration-selection_start end
    entry.start_time=math.max(0,a)
    entry.end_time=math.min(duration,b)
  end
  return entry
end
-- A single shared send-path for footer and keyboard shortcut. Region-split
-- modes only apply to ONE selected file; multi-selection always sends files.
M.SEND_MODES={
 {id='selected_track',label='Sequential · selected track'},
 {id='new_track',label='Sequential · new track'},
 {id='stack_new',label='Stack · new tracks'},
 {id='stack_existing',label='Stack · existing tracks'},
 {id='regions_selected',label='Each region · selected track'},
 {id='regions_new',label='Each region · new track'},
}
function M.selection_entries(state,model)
  local entries={}
  local function prepare(item)
    if not item.unreal_asset then return true end
    local ready,err=require('ui.project.unreal_catalog').resolve(item)
    if not ready then state.notice='Unreal: '..tostring(err);return false end
    return true
  end
  local selected=state.multi_selected or {}
  -- Result order, selected rows only (positions from the model: no full scan).
  local positions={}
  for id in pairs(selected) do
    local pos=model.result_index_of and model:result_index_of(id)
    if pos then positions[#positions+1]=pos end
  end
  table.sort(positions)
  for _,pos in ipairs(positions) do
    local item=model.results[pos]
    if item then
      if not prepare(item) then return {} end
      entries[#entries+1]={path=item.path,duration=item.technical and item.technical.duration_seconds}
    end
  end
  if #entries==0 and model.get_selected_item then
    local item=model:get_selected_item()
    if item and not prepare(item) then return {} end
    if item then entries[1]={path=item.path,duration=item.technical and item.technical.duration_seconds} end
  end
  return entries
end
function M.mode_for_selection(state,count)
  local layout=state.layout_profiles or {}
  local requested=layout.reaper_multi_layout or 'selected_track'
  local single_regions=count==1 and layout.variation_visible~=false and
    #(state.variation_regions or {})>=2
  if requested=='regions_selected' or requested=='regions_new' then
    if single_regions then
      return requested=='regions_selected' and 'selected_track' or 'new_track',true
    end
    return requested=='regions_selected' and 'selected_track' or 'new_track',false
  end
  return M.MODES[requested]~=nil and requested or 'selected_track',false
end
function M.send_selection(state,model)
  local entries=M.selection_entries(state,model)
  if #entries==0 then return false,'Select a sound to send to REAPER.' end
  local mode,split=M.mode_for_selection(state,#entries)
  local preview=state.audio_preview
  if #entries==1 and preview and preview.path==entries[1].path
      and not is_midi(entries[1].path) then
    if split then
      local regions=state.variation_regions
      local result={}
      for _,region in ipairs(regions) do
        -- visual_entry expects the displayed left-to-right coordinate system.
        local a=preview.reverse and (preview.duration-region.finish) or region.start
        local b=preview.reverse and (preview.duration-region.start) or region.finish
        result[#result+1]=M.visual_entry(entries[1].path,preview.duration,preview,a,b)
      end
      entries=result
    else
      entries[1]=M.visual_entry(entries[1].path,preview.duration,preview,
        state.visualizer_selection_start,state.visualizer_selection_end)
    end
  end
  return M.insert_many(entries,mode)
end

return M
