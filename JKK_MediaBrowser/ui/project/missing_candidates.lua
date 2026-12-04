-- @noindex
-- Safe matching assistant: exact filename candidates only, never auto-relinks.
local M={}
local WindowChrome=require('ui.window.chrome')
local BUDGET=3500
local POPUP='Find Missing Source##jkk_missing_candidates'
local function lower(s) return tostring(s or ''):lower() end
function M.start(state,model,item)
  if not (item and item.project_missing) then return nil,'The selected file is not marked missing' end
  if not model.index or not model.index.items then return nil,'JKK library index is unavailable' end
  state._missing_candidates={filename=item.filename,path=item.path,index=model.index,
    next=1,items={},complete=false,open_pending=true}
  return true
end
function M.tick(state,model)
  local s=state._missing_candidates
  if not s or s.complete or state.open==false or state._resident_hidden then return end
  if model.index~=s.index then s.complete=true;s.error='Database changed; reopen the search.';return end
  if model.engine=='sqlite' then
    -- One indexed SQL lookup instead of a scan over every library row.
    s.items=model:find_by_filename(s.filename)
    s.next=#s.index.items+1
    s.complete=true
    table.sort(s.items,function(a,b)return lower(a.path)<lower(b.path) end)
    return
  end
  local all=s.index.items
  local finish=math.min(#all,s.next+BUDGET-1)
  local name=lower(s.filename)
  for i=s.next,finish do
    local it=all[i]
    if it and lower(it.filename)==name then s.items[#s.items+1]=it end
  end
  s.next=finish+1
  if s.next>#all then
    s.complete=true
    table.sort(s.items,function(a,b)return lower(a.path)<lower(b.path) end)
  end
end
function M.draw(ctx,state,model)
  local s=state._missing_candidates
  if not s then return end
  local r=reaper
  if type(r.ImGui_BeginPopupModal)~='function' then return end
  local flags=r.ImGui_WindowFlags_AlwaysAutoResize()|r.ImGui_WindowFlags_NoScrollbar()|r.ImGui_WindowFlags_NoScrollWithMouse()
  if not WindowChrome.begin_modal(ctx,POPUP,flags) then return end
  local closed=WindowChrome.header(ctx,'Find Missing Source','missing_candidates',state)
  local escape=r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
  if s.close_pending or closed or escape then
    state._missing_candidates=nil
    WindowChrome.end_modal(ctx,true)
    return
  end
  r.ImGui_Text(ctx,'Missing: '..tostring(s.filename or ''))
  r.ImGui_TextWrapped(ctx,'Only exact filename matches in JKK are shown. Choose a candidate, then replace this take or all uses after confirmation.')
  if s.selected_candidate then
    r.ImGui_Text(ctx,'Replacement: '..tostring(s.selected_candidate.path))
    if s.uses_error then r.ImGui_TextDisabled(ctx,tostring(s.uses_error)) end
    r.ImGui_TextDisabled(ctx,string.format('%d use(s) of the missing source',#(s.uses or {})))
    r.ImGui_Separator(ctx)
    if r.ImGui_BeginChild(ctx,'##missing_uses_scroll',0,220,0) then
      if #(s.uses or {})==0 then r.ImGui_TextDisabled(ctx,'No current project takes use this missing source.') end
      for i,use in ipairs(s.uses or {}) do
        local position=math.max(0,tonumber(use.position) or 0)
        local label=string.format('%s  |  %02d:%02d.%02d  |  %s##missing_use_%d',
          tostring(use.track_name or 'Track'),math.floor(position/60),math.floor(position%60),
          math.floor(position%1*100),tostring(use.take_name or 'Take'),i)
        if r.ImGui_Selectable(ctx,label,s.selected_use==use) then s.selected_use=use end
      end
    end
    r.ImGui_EndChild(ctx)
    local row=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24
    if r.ImGui_Button(ctx,'Replace selected take##missing_replace_one',190,row) then
      if s.selected_use then
        state.pending_result_action={kind='recover_missing_source',source_path=s.path,
          replacement_path=s.selected_candidate.path,target_takes={s.selected_use.take}}
      else state.notice='Select a project take first' end
    end
    r.ImGui_SameLine(ctx,0,8)
    if r.ImGui_Button(ctx,string.format('Replace all %d uses##missing_replace_all',#(s.uses or {})),190,row) then
      if #(s.uses or {})>0 then
        state.pending_result_action={kind='recover_missing_source',source_path=s.path,
          replacement_path=s.selected_candidate.path}
      else state.notice='No project takes use this missing source' end
    end
    if r.ImGui_Button(ctx,'Back to candidates##missing_back',130,0) then
      s.selected_candidate=nil;s.selected_use=nil;s.uses=nil;s.uses_error=nil
    end
    if r.ImGui_Button(ctx,'Close##missing_search_close_selected',110,0) then
      state._missing_candidates=nil
      if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
    end
    r.ImGui_EndPopup(ctx)
    return
  end
  if not s.complete then
    r.ImGui_TextDisabled(ctx,string.format('Checking JKK files: %d / %d',s.next-1,#s.index.items))
  elseif s.error then
    r.ImGui_TextDisabled(ctx,s.error)
  else
    r.ImGui_TextDisabled(ctx,string.format('%d candidate(s)',#s.items))
  end
  r.ImGui_Separator(ctx)
  if r.ImGui_BeginChild(ctx,'##missing_candidates_scroll',0,300,0) then
    if s.complete and #s.items==0 then
      r.ImGui_TextDisabled(ctx,'No exact filename matches in the current JKK database.')
    end
    for i=1,math.min(200,#s.items) do
      local it=s.items[i]
      if r.ImGui_Selectable(ctx,tostring(it.path)..'##missing_candidate_'..i) then
        local uses,info=require('ui.project.source_replace').find_uses(s.path)
        s.selected_candidate=it
        s.uses=uses or {}
        if uses then s.uses_error=nil else s.uses_error=info end
        break
      end
    end
    if #s.items>200 then r.ImGui_TextDisabled(ctx,'Showing first 200 candidates') end
  end
  r.ImGui_EndChild(ctx)
  if r.ImGui_Button(ctx,'Close##missing_search_close',110,0) then
    state._missing_candidates=nil
    if r.ImGui_CloseCurrentPopup then r.ImGui_CloseCurrentPopup(ctx) end
  end
  r.ImGui_EndPopup(ctx)
end
return M
