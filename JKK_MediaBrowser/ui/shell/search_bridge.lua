-- @noindex
-- JKK Search ↔ JKK Media Browser integration.
--  1) apply(): runs a one-shot external search request (resident 'search'
--     command) in the CURRENT search tab with the browser's own engine:
--     ordinary text  -> Chips.submit       (locked filter blocks are kept)
--     '!' UCS        -> Chips.search_ucs   (user's UCS option checkboxes)
--     '@' folder     -> Chips.search_folder (aliases, history, reveal)
--  2) tick(): exports the '@' folder list (MediaDB tree + user aliases) to
--     user_data/integration/JKK_SearchBridge_Folders.tsv whenever it changes, so the
--     separate JKK_Search script can offer the same @ suggestions.
-- Never writes MediaDB, the disk tree or any media file.
local Chips=require('ui.search.chips')
local FolderFinder=require('ui.panels.left.folder_search_aliases')
local Suggestions=require('ui.search.suggestions')
local UCS=require('ui.search.ucs_popup')
local Paths=require('storage.paths')
local M={}

local function trim(x) return tostring(x or ''):match('^%s*(.-)%s*$') end

local function export_path(create)
  return Paths.file('search_bridge','JKK_SearchBridge_Folders.tsv',create)
end
M.export_path=export_path

local function clean(v) return (tostring(v or ''):gsub('[\t\r\n]',' ')) end

local last_sig=nil
function M.tick(state,model)
  if not (state and model and state._startup_ready) then return end
  local roots=type(model.get_folder_roots)=='function' and model:get_folder_roots() or nil
  if not roots then return end
  local sig=tostring(roots)..':'..tostring(state.folder_search_alias_revision or 0)
  if sig==last_sig then return end
  local path=export_path(true)
  if not path then return end
  local items=FolderFinder.folders(state,model)
  local aliases=FolderFinder.ensure(state.layout_profiles)
  local lines={'#JKK_SearchBridge_Folders\t1'}
  for _,f in ipairs(items) do
    lines[#lines+1]=clean(f.label)..'\t'..clean(aliases[f.key] or '')..'\t'..clean(f.path)
  end
  local tmp=path..'.tmp'
  local fh=io.open(tmp,'wb')
  if not fh then return end
  local wrote=fh:write(table.concat(lines,'\n'),'\n')
  local closed=fh:close()
  if not wrote or not closed then os.remove(tmp);return end
  if not os.rename(tmp,path) then
    local backup=path..'.previous'
    if not os.rename(path,backup) then os.remove(tmp);return end
    if not os.rename(tmp,path) then
      os.rename(backup,path)
      os.remove(tmp)
      return
    end
    os.remove(backup)
  end
  last_sig=sig
end

-- Resolve an @ request: an explicit path wins, otherwise best match.
local function resolve_folder(state,model,req)
  local path=trim(req.path)
  if path~='' then
    return {path=path,label=trim(req.label),alias=trim(req.alias)}
  end
  local text=trim(req.text)
  if FolderFinder.fragment(text)==nil then text='@'..text end
  local matches=FolderFinder.match(state,model,text)
  return matches and matches[1] or nil
end

-- Resolve a UCS request to the browser's own UCS list item (by CatID).
local function resolve_ucs(req)
  local code=trim(req.ucs_insert)
  if code=='' then
    local frag=tostring(req.text or ''):match('!([^!%s]*)%s*$')
    code=trim(frag)
  end
  if code=='' then return nil end
  for _,item in ipairs(UCS.match('!'..code,400) or {}) do
    if tostring(item.insert or ''):lower()==code:lower() then return item end
  end
  if trim(req.ucs_cat)~='' then
    return {insert=code,cat=trim(req.ucs_cat),sub=trim(req.ucs_sub)}
  end
  return (UCS.match('!'..code,1) or {})[1]
end

-- After an external search, keyboard focus belongs to Search Results: the
-- first row is selected (no Auto-Play) and arrow keys move through results
-- immediately, exactly like the Source Reveal handoff.
local function focus_first_result(state,model)
  state.focus_search_first=false
  state.search_input_active=false
  state._search_input_was_focused=false
  state._external_blur_search=true -- Topbar moves focus off the Search input
  state.results_typeahead_scope=true
  local items=model.results or {}
  local item=items[1]
  if not item then return end
  if type(model.select_item)=='function' then model:select_item(item.id) end
  state.selected_item_id=item.id
  state.multi_selected={[item.id]=true}
  state.multi_count=1
  state.multi_anchor_id=item.id
  state.multi_anchor_index=1
  state._validated_results_ref=items
  state._validated_selection_ref=state.multi_selected
  state.results_keyboard_selected=item.id
  state.results_keyboard_index=1
  state._keyboard_results_ref=items
  state.focus_result_row_id=item.id
  state.focus_result_row_index=1
  state.suppress_initial_autoplay=true
  pcall(function() require('ui.search.tabs').capture(state,model) end)
end
M.focus_first_result=focus_first_result

function M.apply(state,model,req)
  if type(req)~='table' then return nil,'Empty search request' end
  local kind=req.kind
  local text=trim(req.text)
  -- A plain text request that itself starts with @ or ends with !CATID is
  -- treated exactly like pressing Enter in the browser's own search field.
  if kind=='text' or kind=='' or kind==nil then
    if FolderFinder.fragment(text)~=nil then kind='folder'
    elseif text:match('![^!%s]*$') then kind='ucs' end
  end
  local result,err
  if kind=='folder' then
    local folder=resolve_folder(state,model,req)
    if not folder or trim(folder.path)=='' then return nil,'No matching @ folder for: '..text end
    result,err=Chips.search_folder(state,model,folder.path)
    if result then
      pcall(Suggestions.record,state,text~='' and text or ('@'..tostring(folder.alias or folder.label or '')),folder)
      state.pending_folder_reveal=folder.path
    end
  elseif kind=='ucs' then
    local item=resolve_ucs(req)
    if not item then return nil,'Unknown UCS CatID: '..tostring(req.ucs_insert ~= '' and req.ucs_insert or text) end
    result,err=Chips.search_ucs(state,model,item)
  else
    if text=='' then return nil,'Empty search text' end
    pcall(Suggestions.record,state,text)
    result,err=Chips.submit(state,model,text)
  end
  state.query_input=''
  state.search_suggest_kind=nil
  state.search_suggest_dismissed=true
  if result then focus_first_result(state,model) end
  if err then state.notice=err end
  return result,err
end

return M
