-- @noindex
-- Replace a project's source file by exact source-path identity.
-- A replacement changes take sources only; arrangement/take properties stay in place.
local Indexer=require('database.search.indexer')
local M={}
local function norm(path)
  return Indexer.normalize_path(path,package.config:sub(1,1)=='\\')
end
local function parent(path) return tostring(path or ''):match('^(.*)[/\\][^/\\]+$') end
local function absolute(path)
  return tostring(path or ''):match('^[/\\]') or tostring(path or ''):match('^%a:[/\\]')
end
local function take_path(r,take,dir)
  local src=r.GetMediaItemTake_Source and r.GetMediaItemTake_Source(take)
  if not src then return nil end
  if type(r.GetMediaSourceParent)=='function' then
    for _=1,12 do
      local p=r.GetMediaSourceParent(src)
      if not p or p==src then break end
      src=p
    end
  end
  local path=r.GetMediaSourceFileName and r.GetMediaSourceFileName(src)
  if type(path)~='string' or path=='' then return nil end
  if not absolute(path) and dir then path=dir..package.config:sub(1,1)..path end
  return path
end
local function collect_uses(r,source_path)
  local project,filename=r.EnumProjects(-1,'')
  project=project or 0
  local dir=parent(filename)
  local wanted=norm(source_path)
  local uses={}
  local item_count=r.CountMediaItems(project) or 0
  for i=0,item_count-1 do
    local item=r.GetMediaItem(project,i)
    local count=item and (r.CountTakes(item) or 0) or 0
    for ti=0,count-1 do
      local take=r.GetTake and r.GetTake(item,ti)
      local path=take and take_path(r,take,dir)
      if path and norm(path)==wanted then
        local track=r.GetMediaItemTrack and r.GetMediaItemTrack(item)
        local track_name='Track'
        if track and r.GetTrackName then
          local _,name=r.GetTrackName(track,'')
          if name and name~='' then track_name=name end
        end
        uses[#uses+1]={take=take,item=item,track=track,track_name=track_name,
          take_name=(r.GetTakeName and r.GetTakeName(take)) or '',
          position=(r.GetMediaItemInfo_Value and r.GetMediaItemInfo_Value(item,'D_POSITION')) or 0}
      end
    end
  end
  table.sort(uses,function(a,b)
    if a.position~=b.position then return a.position<b.position end
    return tostring(a.track_name):lower()<tostring(b.track_name):lower()
  end)
  return project,filename,uses
end
function M.find_uses(source_path)
  local r=reaper
  if not (r and r.EnumProjects and r.CountMediaItems and r.GetMediaItem and
      r.CountTakes and r.GetTake and r.GetMediaItemTake_Source) then
    return nil,'REAPER project item API is unavailable'
  end
  local project,filename,uses=collect_uses(r,source_path)
  return uses,{project=project,filename=filename,
    version=r.GetProjectStateChangeCount and r.GetProjectStateChangeCount(project) or nil}
end
function M.replace_all(state,source_path,replacement_path,target_takes)
  local r=reaper
  if type(source_path)~='string' or source_path=='' or
      type(replacement_path)~='string' or replacement_path=='' then
    return nil,'Source path is missing'
  end
  if norm(source_path)==norm(replacement_path) then return nil,'Choose a different source file' end
  if not (r and r.EnumProjects and r.CountMediaItems and r.GetMediaItem and
      r.CountTakes and r.GetTake and r.GetMediaItemTake_Source and
      r.PCM_Source_CreateFromFile and r.SetMediaItemTake_Source) then
    return nil,'REAPER source replacement APIs are unavailable'
  end
  if type(r.file_exists)=='function' and not r.file_exists(replacement_path) then
    return nil,'Replacement source file no longer exists'
  end
  local project,filename,uses=collect_uses(r,source_path)
  local initial_version=r.GetProjectStateChangeCount and r.GetProjectStateChangeCount(project) or nil
  local takes={}
  local requested
  if type(target_takes)=='table' then
    requested={};for _,take in ipairs(target_takes) do requested[take]=true end
  end
  for _,use in ipairs(uses) do
    if not requested or requested[use.take] then takes[#takes+1]=use.take end
  end
  if #takes==0 then return nil,'No project takes use the selected source' end
  local source_props_api=type(r.BR_GetMediaSourceProperties)=='function' and
    type(r.BR_SetMediaSourceProperties)=='function'
  for _,take in ipairs(takes) do
    local source=r.GetMediaItemTake_Source(take)
    if source and type(r.GetMediaSourceParent)=='function' and
        r.GetMediaSourceParent(source) and not source_props_api then
      return nil,'SWS is required to preserve section or reverse source properties during Replace'
    end
  end
  local yes=r.ShowMessageBox and r.ShowMessageBox(
    string.format('Replace the source in %d project take(s)%s?\n\nFrom:\n%s\n\nTo:\n%s\n\nTake and item settings will be preserved where supported. One Undo action will restore the previous sources.',
      #takes,target_takes and ' (selected use)' or ' (all matching uses)',source_path,replacement_path),
    'Replace Source in Project',4)
  if yes~=6 then return false,'Cancelled' end
  local active_project=r.EnumProjects(-1,'')
  if active_project~=project or (initial_version and r.GetProjectStateChangeCount and
      r.GetProjectStateChangeCount(project)~=initial_version) then
    return nil,'Project changed while confirming. Start Replace again.'
  end

  local prepared={}
  for i,take in ipairs(takes) do
    local entry={take=take,old=r.GetMediaItemTake_Source(take)}
    local wrapped=entry.old and type(r.GetMediaSourceParent)=='function' and
      r.GetMediaSourceParent(entry.old)~=nil
    if source_props_api then
      local ok,success,section,start,length,fade,reverse=pcall(r.BR_GetMediaSourceProperties,
        take,false,0,0,0,false)
      if ok and success and (section==true or reverse==true) then
        entry.props={section=section,start=start,length=length,fade=fade,reverse=reverse}
      end
    end
    if wrapped and not entry.props then
      for _,prior in ipairs(prepared) do
        if prior.new and r.PCM_Source_Destroy then pcall(r.PCM_Source_Destroy,prior.new) end
      end
      return nil,'Could not read a section or reverse setting; no sources were changed'
    end
    entry.new=r.PCM_Source_CreateFromFile(replacement_path)
    if not entry.new then
      for _,prior in ipairs(prepared) do
        if prior.new and r.PCM_Source_Destroy then pcall(r.PCM_Source_Destroy,prior.new) end
      end
      return nil,'Could not open replacement source'
    end
    prepared[i]=entry
  end
  if r.Undo_BeginBlock2 then r.Undo_BeginBlock2(project)
  elseif r.Undo_BeginBlock then r.Undo_BeginBlock() end
  if r.PreventUIRefresh then r.PreventUIRefresh(1) end
  local changed=0
  local failure
  for _,entry in ipairs(prepared) do
    local ok,result
    ok,result=pcall(r.SetMediaItemTake_Source,entry.take,entry.new)
    if not ok or result==false then failure='REAPER could not replace a take source';break end
    entry.applied=true
    changed=changed+1
    if entry.props then
      local props=entry.props
      local prop_ok,prop_result=pcall(r.BR_SetMediaSourceProperties,entry.take,
        props.section,props.start,props.length,props.fade,props.reverse)
      if not prop_ok or prop_result==false then
        failure='Could not preserve a take section or reverse setting';break
      end
    end
  end
  if failure then
    for i=changed,1,-1 do
      local entry=prepared[i]
      if entry.old then pcall(r.SetMediaItemTake_Source,entry.take,entry.old) end
    end
  end
  if r.PreventUIRefresh then r.PreventUIRefresh(-1) end
  if r.Undo_EndBlock2 then r.Undo_EndBlock2(project,failure and 'Replace project source (rolled back)' or 'Replace project source',-1)
  elseif r.Undo_EndBlock then r.Undo_EndBlock(failure and 'Replace project source (rolled back)' or 'Replace project source',-1) end
  if failure then
    for _,entry in ipairs(prepared) do
      if entry.new and r.PCM_Source_Destroy then pcall(r.PCM_Source_Destroy,entry.new) end
    end
    if r.UpdateArrange then r.UpdateArrange() end
    return nil,failure
  end
  for _,entry in ipairs(prepared) do
    if entry.old and entry.old~=entry.new and r.PCM_Source_Destroy then
      pcall(r.PCM_Source_Destroy,entry.old)
    end
  end
  if r.UpdateArrange then r.UpdateArrange() end
  if state and state._project_tracker then
    state._project_tracker.version=nil
  end
  return true,string.format('Replaced %d project take(s)',#prepared)
end
return M
