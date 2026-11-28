-- @noindex
-- JKK Media Browser: native search suggestions (UCS and history).
-- The InputText retains focus while a NoNavFocus auxiliary window renders
-- click targets and selection highlighting.
local M={}
local RowStyle=require('ui.search.suggestion_row_style')
-- The popup list itself (! UCS, @ Folder Finder, recent searches) is drawn by
-- ui/components/mini_popup.lua: the very same look as the JKK Search mini
-- popup (identical copy of JKK_Shared/Modules/JKK_MiniPopup.lua).
local MiniPopup=require('ui.components.mini_popup')
local POPUP_MAX_ROWS = 8     -- visible rows before the list scrolls
local POPUP_MIN_WIDTH = 440  -- px; the popup otherwise matches the Search input width

-- ! UCS popup footer: change these numbers to customize column widths (px).
-- Row height controls the vertical centering of labels and checkbox squares.
local UCS_FILTER_COL_WIDTHS = {field=110,search=80,metadata=80}
local UCS_FILTER_ROW_HEIGHT = 34

-- @ Folder Finder: number of trailing path components shown in the popup.
-- CSV export/import deliberately remains label,path,alias; this is display only.
local FOLDER_VISIBLE_PATH_PARTS = 3

-- Only the last few path components are shown in the popup. The CSV and
-- navigation always retain the original, complete path.
local function folder_display_path(path)
  local parts={}
  for part in tostring(path or ''):gmatch('[^/\\]+') do parts[#parts+1]=part end
  local count=math.max(1,math.floor(FOLDER_VISIBLE_PATH_PARTS))
  local first=math.max(1,#parts-count+1)
  local result={}
  if first>1 then result[#result+1]='…' end
  for i=first,#parts do result[#result+1]=parts[i] end
  return table.concat(result,' / ')
end
M.folder_display_path=folder_display_path

local function imgui_style_number(ctx,name,fallback,component)
  local r=reaper
  local fn=r['ImGui_StyleVar_'..name]
  if type(fn)=='function' and type(r.ImGui_GetStyleVar)=='function' then
    local ok,a,b=pcall(r.ImGui_GetStyleVar,ctx,fn())
    if ok then
      local v=component==2 and b or a
      if type(v)=='number' and v>=0 then return v end
    end
  end
  return fallback
end

local UCS=require('ui.search.ucs_popup')
local Palette=require('ui.theme.theme_palette')
local FolderFinder=require('ui.panels.left.folder_search_aliases')
local Chips=require('ui.search.chips')
local request_caret_end -- defined next to the input callback (used by M.select)
local function trim(s) return tostring(s or ''):match('^%s*(.-)%s*$') end
function M.ensure(cfg)
  cfg=cfg or {}
  if type(cfg.recent_searches)~='table' then cfg.recent_searches={} end
  cfg.recent_search_limit=math.max(1,math.min(100,math.floor(tonumber(cfg.recent_search_limit) or 100)))
  return cfg.recent_searches
end
-- Legacy recent-search entries are strings. New entries carry a kind so
-- the same list can preserve both normal text searches and @ folder visits.
-- Do not rewrite/delete old user history during migration.
local function recent_type(entry)
  return type(entry)=='table' and entry.kind=='folder' and 'folder' or 'search'
end
local function recent_query(entry)
  if type(entry)=='table' then return tostring(entry.query or '') end
  return tostring(entry or '')
end
-- Folder history records the *chosen destination*, never the incomplete
-- search fragment typed to narrow the popup. E.g. @b00m_sh + Enter on
-- b00m_SHCK must store @b00m_SHCK, including mouse selection / replay.
local function canonical_folder_query(folder)
  if type(folder)~='table' then return nil end
  local alias=trim(folder.alias)
  local label=trim(folder.label)
  local path=trim(folder.path)
  local token=alias~='' and alias or (label~='' and label or path:match('[^/\\]+$'))
  return token and token~='' and ('@'..token) or nil
end
M.canonical_folder_query=canonical_folder_query
M.recent_query=recent_query
M.recent_type=recent_type

function M.record(state,query,folder)
  query=trim(query)
  local kind=folder and 'folder' or 'search'
  if folder then
    if type(folder.path)~='string' or folder.path=='' then return end
    query=canonical_folder_query(folder) -- always the actual selected alias / folder
    if not query then return end
  elseif query=='' then return end
  local history=M.ensure(state.layout_profiles)
  local path_key=folder and FolderFinder.path_key(folder.path) or nil
  for i=#history,1,-1 do
    local entry=history[i]
    if kind=='folder' then
      if recent_type(entry)=='folder' and FolderFinder.path_key(entry.path)==path_key then
        table.remove(history,i)
      end
    elseif recent_type(entry)=='search' and recent_query(entry):lower()==query:lower() then
      table.remove(history,i)
    end
  end
  if folder then
    table.insert(history,1,{kind='folder',query=query,path=folder.path,
      label=tostring(folder.label or ''),alias=tostring(folder.alias or '')})
  else
    table.insert(history,1,query) -- preserve the legacy format for text queries
  end
  while #history>state.layout_profiles.recent_search_limit do table.remove(history) end
  if state.save_layout_profiles then state.save_layout_profiles() end
end
function M.match(state,text)
  local term=trim(text):lower()
  if term=='' or term:find('!',1,true) or FolderFinder.fragment(text)~=nil then return {} end
  local history=M.ensure(state.layout_profiles)
  local first,second={},{}
  for _,entry in ipairs(history) do
    local word=recent_query(entry):lower()
    if word~='' then
      -- A saved @ folder also matches its actual alias/name when the user
      -- starts typing without @; replay still opens the saved folder.
      local match_word=recent_type(entry)=='folder' and word:gsub('^@','') or word
      local exact=match_word==term
      if match_word:sub(1,#term)==term and (not exact or recent_type(entry)=='folder') then
        first[#first+1]=entry
      elseif (not exact or recent_type(entry)=='folder') and (
          match_word:find(term,1,true) or
          (type(entry)=='table' and tostring(entry.alias or ''):lower():find(term,1,true)) or
          (type(entry)=='table' and tostring(entry.label or ''):lower():find(term,1,true))) then
        second[#second+1]=entry
      end
    end
  end
  for _,entry in ipairs(second) do first[#first+1]=entry end
  local out={}
  for i=1,math.min(#first,12) do out[#out+1]=first[i] end
  return out
end
local function cursor_inside(state)
  local r=reaper
  local rect=state.search_suggest_rect
  if not rect or type(r.ImGui_GetMousePos)~='function' then return false end
  local x,y=r.ImGui_GetMousePos(state._search_ctx)
  return type(x)=='number' and x>=rect.x and x<rect.x+rect.w
    and type(y)=='number' and y>=rect.y and y<rect.y+rect.h
end
function M.kind(state,text,is_active)
  if state.search_suggest_dismissed then return nil end
  if is_active or state._search_input_just_changed or cursor_inside(state) then
    state._search_suggest_blur_frames=0
  else
    state._search_suggest_blur_frames=(state._search_suggest_blur_frames or 0)+1
    if not state.search_suggest_kind or state._search_suggest_blur_frames>4 then return nil end
  end
  if FolderFinder.fragment(text)~=nil then
    if state.search_suggest_kind~='folder' then state.folder_finder_feedback=nil end
    return 'folder'
  end
  if UCS.match(text,1)~=nil then return 'ucs' end
  return #M.match(state,text)>0 and 'history' or nil
end
function M.select(state,kind,item)
  local folder=(kind=='folder' and item) or
    (kind=='history' and type(item)=='table' and item.kind=='folder' and item)
  if folder then
    if type(folder.path)~='string' or folder.path=='' then
      state.notice='Recent folder shortcut has no valid path'
      return false
    end
    -- @ is a filter replacement search, unlike an ordinary folder-tree
    -- click. It clears unlocked Search/Metadata chips with the old folders.
    local result,err=Chips.search_folder(state,state.model,folder.path)
    if not result then state.notice=err;return false end
    M.record(state,kind=='history' and folder.query or state.query_input,folder)
    state.pending_folder_reveal=folder.path
    state.query_input=''
  elseif kind=='ucs' then
    -- Apply the three USER metadata chips in one refresh, rather than
    -- inserting the CatID into the text field for a second Search action.
    local result,err=Chips.search_ucs(state,state.model,item)
    if not result then state.notice=err;return false end
  else state.query_input=recent_query(item) end
  state.search_suggest_kind=nil
  state.search_suggest_dismissed=true
  state.search_suggest_rect=nil
  state.search_suggest_suppress_query=state.query_input
  state._search_suggest_key_down={}
  state.focus_search_first=true
  request_caret_end(state,state.query_input)
  -- Both folder and UCS picks have already performed their own search.
  -- The topbar must not submit their text a second time on Enter.
  return true,(folder~=nil or kind=='ucs')
end
-- Capture Up/Down through the input history callback, before ImGui uses them
-- for caret navigation. Tab is not a completion key: Enter accepts an
-- explicitly highlighted suggestion; otherwise Enter searches the raw text.
function M.attach_input_callback(ctx,state)
  local r=reaper
  if state.search_suggest_input_callback then return state.search_suggest_input_callback end
  if type(r.ImGui_CreateFunctionFromEEL)~='function'
    or type(r.ImGui_Attach)~='function'
    or type(r.ImGui_Function_SetValue)~='function'
    or type(r.ImGui_Function_GetValue)~='function'
    or type(r.ImGui_InputTextFlags_CallbackHistory)~='function'
    or type(r.ImGui_Key_UpArrow)~='function'
    or type(r.ImGui_Key_DownArrow)~='function' then return nil end
  -- CallbackAlways: after a popup pick, place the caret at the END of the
  -- text instead of selecting everything (replace_once also swaps the text
  -- if the input stayed active; caret_end lasts a few frames because the
  -- input is re-focused one frame after the pick).
  local ok,callback=pcall(r.ImGui_CreateFunctionFromEEL,[[
EventFlag == InputTextFlags_CallbackHistory ? (
  EventKey == Key_UpArrow ? (up_requested = 1;);
  EventKey == Key_DownArrow ? (down_requested = 1;);
);
EventFlag == InputTextFlags_CallbackAlways ? (
  len = strlen(#Buf);
  replace_once ? (
    strcmp(#Buf, #replace_text) != 0 ? (
      InputTextCallback_DeleteChars(0, len);
      InputTextCallback_InsertChars(0, #replace_text);
      len = strlen(#replace_text);
    );
    replace_once = 0;
  );
  caret_end > 0 ? (
    CursorPos = len;
    SelectionStart = len;
    SelectionEnd = len;
    caret_end -= 1;
  );
);
]])
  if not ok or not callback then return nil end
  local attached=pcall(r.ImGui_Attach,ctx,callback)
  if not attached then return nil end
  local always=type(r.ImGui_InputTextFlags_CallbackAlways)=='function'
    and r.ImGui_InputTextFlags_CallbackAlways() or -1
  for _,pair in ipairs({
    {'InputTextFlags_CallbackHistory',r.ImGui_InputTextFlags_CallbackHistory()},
    {'InputTextFlags_CallbackAlways',always},
    {'Key_UpArrow',r.ImGui_Key_UpArrow()},
    {'Key_DownArrow',r.ImGui_Key_DownArrow()},
    {'replace_once',0},
    {'caret_end',0},
  }) do
    r.ImGui_Function_SetValue(callback,pair[1],pair[2])
  end
  state.search_suggest_input_callback=callback
  return callback
end
function M.prepare_input(ctx,state)
  local r=reaper
  local cb=M.attach_input_callback(ctx,state)
  if not cb then return 0,nil end
  for _,name in ipairs({'up_requested','down_requested'}) do
    r.ImGui_Function_SetValue(cb,name,0)
  end
  -- An inactive input re-reads query_input when it is focused again, so a
  -- pending in-place text swap is only needed while it stays active.
  if not state._search_input_was_focused then r.ImGui_Function_SetValue(cb,'replace_once',0) end
  local flags=r.ImGui_InputTextFlags_CallbackHistory()
  if type(r.ImGui_InputTextFlags_CallbackAlways)=='function' then
    flags=flags | r.ImGui_InputTextFlags_CallbackAlways()
  end
  return flags,cb
end
-- After a popup pick: no trailing space, no select-all, caret at the end.
request_caret_end=function(state,text)
  local r=reaper
  local cb=state.search_suggest_input_callback
  if not cb or type(r.ImGui_Function_SetValue)~='function' then return end
  if type(r.ImGui_Function_SetValue_String)=='function' then
    pcall(r.ImGui_Function_SetValue_String,cb,'#replace_text',tostring(text or ''))
    r.ImGui_Function_SetValue(cb,'replace_once',1)
  end
  r.ImGui_Function_SetValue(cb,'caret_end',3)
end
M.request_caret_end=request_caret_end
local function callback_requested(state,name)
  local r=reaper
  local cb=state.search_suggest_input_callback
  if not cb or type(r.ImGui_Function_GetValue)~='function' then return false end
  local ok,val=pcall(r.ImGui_Function_GetValue,cb,name)
  return ok and val==1
end

-- Keep held Up/Down keys moving through suggestions. InputText history
-- callbacks may fire on the same frame as IsKeyPressed, so use one repeat
-- clock per physical key rather than counting both event sources.
local SUGGEST_REPEAT_DELAY=0.30
local SUGGEST_REPEAT_INTERVAL=0.055
local function key_repeat(ctx,name,state,callback,repeat_state_key)
  local r=reaper
  local fn=r['ImGui_Key_'..name]
  local key=type(fn)=='function' and fn() or nil
  repeat_state_key=repeat_state_key or '_search_suggest_key_repeat'
  state[repeat_state_key]=state[repeat_state_key] or {}
  local repeats=state[repeat_state_key]
  if key~=nil and type(r.ImGui_IsKeyDown)=='function' then
    if not r.ImGui_IsKeyDown(ctx,key) then
      repeats[name]=nil
      -- Some older ReaImGui builds expose the InputText callback even when
      -- the input owns the key and the global down-state is unavailable.
      return callback==true
    end
    local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
    local next_at=repeats[name]
    if not next_at then
      repeats[name]=now+SUGGEST_REPEAT_DELAY
      return true
    end
    if now>=next_at then
      repeats[name]=now+SUGGEST_REPEAT_INTERVAL
      return true
    end
    return false
  end
  -- Without IsKeyDown, rely on the native key-repeat or the search input's
  -- CallbackHistory. Never count both as separate movements.
  if callback then return true end
  return key~=nil and type(r.ImGui_IsKeyPressed)=='function'
    and r.ImGui_IsKeyPressed(ctx,key,true) or false
end

local function suggestion_items(state,kind)
  if kind=='folder' then return FolderFinder.match(state,state.model,state.query_input) or {} end
  if kind=='ucs' then return UCS.match(state.query_input,80) or {} end
  return M.match(state,state.query_input)
end

local function key_edge(ctx,name,state,callback)
  local r=reaper
  local fn=r['ImGui_Key_'..name]
  local key=type(fn)=='function' and fn() or nil
  state._search_suggest_key_down=state._search_suggest_key_down or {}
  -- Key state has priority: CallbackHistory and IsKeyPressed can BOTH signal
  -- the same physical press, and key-repeat callbacks can move 2+ rows.
  if key~=nil and type(r.ImGui_IsKeyDown)=='function' then
    local down=r.ImGui_IsKeyDown(ctx,key)==true
    local previous=state._search_suggest_key_down[name]==true
    state._search_suggest_key_down[name]=down
    return down and not previous
  end
  if callback then return true end
  return key~=nil and type(r.ImGui_IsKeyPressed)=='function'
    and r.ImGui_IsKeyPressed(ctx,key,false) or false
end
-- When InputText owns the keyboard, Dear ImGui normally consumes Up/Down
-- for its editing history. Route plain arrows to Search Results *only* if
-- no ! UCS, @ Folder Finder or recent-search helper owns them. The existing
-- CallbackHistory works even on ReaImGui builds where IsKeyPressed is not
-- routed to the parent window while an InputText is active.
function M.input_result_navigation(ctx,state)
  if state.search_suggest_kind or not state.search_input_active then
    state._search_input_result_repeat=nil
    return nil
  end
  local r=reaper
  local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
  if mods~=0 then
    state._search_input_result_repeat=nil
    return nil
  end
  if key_repeat(ctx,'DownArrow',state,callback_requested(state,'down_requested'),
      '_search_input_result_repeat') then return 'down' end
  if key_repeat(ctx,'UpArrow',state,callback_requested(state,'up_requested'),
      '_search_input_result_repeat') then return 'up' end
  -- InputText normally consumes Home/End/PageUp/PageDown for caret
  -- navigation. Read their physical key-down state after the InputText
  -- call and dispatch to the same results handler as unfocused shortcuts.
  -- Keep the shared repeat clock so a held Page key never double-steps.
  for _,binding in ipairs({{'PageUp','pgup'},{'PageDown','pgdn'},
                            {'Home','home'},{'End','end'}}) do
    if key_repeat(ctx,binding[1],state,false,'_search_input_result_repeat') then
      return binding[2]
    end
  end
  return nil
end

function M.keyboard(ctx,state)
  local kind=state.search_suggest_kind
  if not kind then
    state._search_suggest_key_repeat=nil
    return false
  end
  local items=suggestion_items(state,kind)
  if not items then return false end
  if #items==0 then
    if key_edge(ctx,'Escape',state,false) then
      state.search_suggest_dismissed=true;state.search_suggest_kind=nil
      state.search_suggest_rect=nil;state.focus_search_first=false
      state._search_suggest_focus_after_escape=nil
      return true
    end
    return false
  end
  local n=math.max(0,math.min(#items,tonumber(state.search_suggest_index) or 0))
  local down=key_repeat(ctx,'DownArrow',state,callback_requested(state,'down_requested'))
  local up=key_repeat(ctx,'UpArrow',state,callback_requested(state,'up_requested'))
  if down then
    state.search_suggest_index=math.min(#items,n+1)
    state.search_suggest_scroll_direction=1
    state.search_suggest_scroll_to_index=true
    return true
  end
  if up then
    state.search_suggest_index=n==0 and #items or math.max(1,n-1)
    state.search_suggest_scroll_direction=-1
    state.search_suggest_scroll_to_index=true
    return true
  end
  if key_edge(ctx,'Escape',state,false) then
    state.search_suggest_dismissed=true
    state.search_suggest_kind=nil
    state.search_suggest_rect=nil
    -- Escape dismisses and leaves Search unfocused (Topbar owns focus).
    state.focus_search_first=false
    state._search_suggest_focus_after_escape=nil
    return true
  end
  return false
end
function M.accept_selected(state)
  local n=tonumber(state.search_suggest_index) or 0
  local kind=state.search_suggest_kind
  if not kind then return false end
  if n<1 and kind=='folder' then n=1 end
  if n<1 then
    if kind=='ucs' then state.notice='Choose a UCS row from the popup' end
    return false
  end
  local items=suggestion_items(state,kind)
  local item=items and items[n]
  if not item then return false end
  return M.select(state,kind,item)
end
local function draw_folder_footer(ctx,state,model)
  local r=reaper
  local only=state.folder_search_aliases_only==true
  if r.ImGui_Button(ctx,'Export CSV##folder_finder_export',110,0) then
    FolderFinder.run_csv_action(state,model,'export')
    state.focus_search_first=true
  end
  r.ImGui_SameLine(ctx,0,7)
  if r.ImGui_Button(ctx,'Import CSV##folder_finder_import',110,0) then
    FolderFinder.run_csv_action(state,model,'import')
    state.focus_search_first=true
  end
  local label='Aliases only##folder_finder_only'
  local checkbox_width=120
  if r.ImGui_SameLine and r.ImGui_GetContentRegionAvail then
    r.ImGui_SameLine(ctx,0,8)
    local remaining=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
    if remaining>checkbox_width then r.ImGui_Dummy(ctx,remaining-checkbox_width-6,1);r.ImGui_SameLine(ctx,0,0) end
  end
  local changed,new=r.ImGui_Checkbox(ctx,label,only)
  if changed then
    state.folder_search_aliases_only=new==true
    state.search_suggest_index=0
    state.search_suggest_scroll_to_index=true
    state._folder_search_alias_matches=nil
  end
end


-- UCS options persist in the layout profile, not in the active Search tab.
-- AND, OR and NOT (−) each operate inside the UCS group; existing locked
-- blocks remain independently AND-constrained. The three widths above are
-- the only footer table values to edit when adjusting column geometry.
local function draw_ucs_footer(ctx,state)
  local r=reaper
  local options=Chips.ucs_options(state.layout_profiles)
  r.ImGui_TextDisabled(ctx,'UCS FILTERS  |  Choose fields and where to search')
  local changed=false
  local fields={
    {key='catid',title='CatID'},
    {key='category',title='Category'},
    {key='subcategory',title='SubCategory'},
  }
  local flags=0
  for _,flag in ipairs({'SizingFixedFit','NoSavedSettings'}) do
    if type(r['ImGui_TableFlags_'..flag])=='function' then
      flags=flags | r['ImGui_TableFlags_'..flag]()
    end
  end
  if type(r.ImGui_BeginTable)=='function' and
     r.ImGui_BeginTable(ctx,'##jkk_ucs_filter_options',3,flags,0,0) then
    r.ImGui_TableSetupColumn(ctx,'UCS field',0,UCS_FILTER_COL_WIDTHS.field)
    r.ImGui_TableSetupColumn(ctx,'Search text',0,UCS_FILTER_COL_WIDTHS.search)
    r.ImGui_TableSetupColumn(ctx,'Metadata',0,UCS_FILTER_COL_WIDTHS.metadata)
    local pad_x=imgui_style_number(ctx,'CellPadding',4,1)
    local pad_y=imgui_style_number(ctx,'CellPadding',2,2)
    -- Custom footer header: keep "UCS field" left-aligned, but center the
    -- two filter-type labels inside their actual (user-adjustable) columns.
    local header_flags=type(r.ImGui_TableRowFlags_Headers)=='function'
      and r.ImGui_TableRowFlags_Headers() or 0
    r.ImGui_TableNextRow(ctx,header_flags,RowStyle.header_height(ctx))
    for column,label in ipairs({'UCS field','Search text','Metadata'}) do
      local index=column-1
      r.ImGui_TableSetColumnIndex(ctx,index)
      if index>0 and type(r.ImGui_GetCursorScreenPos)=='function' and
          type(r.ImGui_SetCursorScreenPos)=='function' then
        local x,y=r.ImGui_GetCursorScreenPos(ctx)
        local width=index==1 and UCS_FILTER_COL_WIDTHS.search or UCS_FILTER_COL_WIDTHS.metadata
        if type(r.ImGui_TableGetColumnWidth)=='function' then
          local actual=r.ImGui_TableGetColumnWidth(ctx,index)
          if type(actual)=='number' and actual>0 then width=actual end
        end
        local text_w=type(r.ImGui_CalcTextSize)=='function'
          and r.ImGui_CalcTextSize(ctx,label) or #label*7
        local content_w=math.max(0,width-2*pad_x)
        r.ImGui_SetCursorScreenPos(ctx,x+math.max(0,(content_w-text_w)*.5),y)
      end
      r.ImGui_Text(ctx,label)
    end
    local text_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 16
    local frame_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 24
    local inner_h=math.max(0,UCS_FILTER_ROW_HEIGHT-2*pad_y)
    local function align_y(h)
      if type(r.ImGui_SetCursorScreenPos)=='function' then
        local x,y=r.ImGui_GetCursorScreenPos(ctx)
        r.ImGui_SetCursorScreenPos(ctx,x,y+math.max(0,(inner_h-h)*.5))
      end
    end
    for _,f in ipairs(fields) do
      r.ImGui_TableNextRow(ctx,0,UCS_FILTER_ROW_HEIGHT)
      r.ImGui_TableSetColumnIndex(ctx,0)
      align_y(text_h)
      r.ImGui_Text(ctx,f.title)
      for column,mode in ipairs({'text','meta'}) do
        r.ImGui_TableSetColumnIndex(ctx,column)
        local key=f.key..'_'..mode
        if type(r.ImGui_SetCursorScreenPos)=='function' then
          local x,y=r.ImGui_GetCursorScreenPos(ctx)
          local col_width=column==1 and UCS_FILTER_COL_WIDTHS.search or UCS_FILTER_COL_WIDTHS.metadata
          if type(r.ImGui_TableGetColumnWidth)=='function' then
            local w=r.ImGui_TableGetColumnWidth(ctx,column)
            if type(w)=='number' and w>0 then col_width=w end
          end
          -- Checkbox with an invisible label has a square frame_h hitbox.
          local cell_w=math.max(0,col_width-2*pad_x)
          r.ImGui_SetCursorScreenPos(ctx,x+math.max(0,(cell_w-frame_h)*.5),
            y+math.max(0,(inner_h-frame_h)*.5))
        end
        local toggled,value=r.ImGui_Checkbox(ctx,'##ucs_option_'..key,options[key])
        if toggled then options[key]=value==true;changed=true end
      end
    end
    r.ImGui_EndTable(ctx)
  end
  -- Align the footer label to the checkbox/radio frame baseline (rather
  -- than the default text baseline, which appears too high).
  if type(r.ImGui_AlignTextToFramePadding)=='function' then
    r.ImGui_AlignTextToFramePadding(ctx)
  end
  r.ImGui_TextDisabled(ctx,'Combine selected UCS filters:')
  if type(r.ImGui_SameLine)=='function' then r.ImGui_SameLine(ctx,0,12) end
  for i,logic in ipairs({'and','or','not'}) do
    if i>1 then r.ImGui_SameLine(ctx,0,12) end
    local display=logic=='not' and '−' or logic:upper()
    local label=display..'##ucs_logic_'..logic
    local clicked=false
    if type(r.ImGui_RadioButton)=='function' then
      clicked=r.ImGui_RadioButton(ctx,label,options.logic==logic)
    else
      clicked=r.ImGui_Button(ctx,(options.logic==logic and '[X] ' or '[ ] ')..label)
    end
    if clicked and options.logic~=logic then options.logic=logic;changed=true end
  end
  if Chips.ucs_option_count(options)==0 then
    r.ImGui_TextDisabled(ctx,'Select at least one checkbox before choosing a UCS row.')
  end
  if changed and state.save_layout_profiles then state.save_layout_profiles() end
end

-- Popup palette: the JKK Search mini popup formula on the active MB theme
-- (shared JKK Theme, or Media Browser's own theme when JKK Theme is absent).
local function popup_palette(state)
  local pal=Palette.get(state)
  return MiniPopup.Palette(
    Palette.role(state,'base_bg',pal.surface),
    Palette.role(state,'control_bg',nil),
    Palette.role(state,'text_main',pal.text),
    Palette.role(state,'accent_main',pal.accent))
end

-- The term after the trailing ! / @ trigger (or the whole query for recent
-- searches): the matching part of each row name is drawn in the accent color.
local function popup_highlight(state,kind)
  local text=tostring(state.query_input or '')
  if kind=='history' then return trim(text):lower() end
  local term=text:match('[!@]([^!@]*)$') or ''
  return trim(term):lower()
end

local HISTORY_BADGES={'Search','Folder'}

-- ! UCS columns: CatID .......... | Category | SubCategory  (Description = tooltip)
-- Every row shares the same column positions; widths are measured over the
-- FULL UCS list so nothing shifts while typing.
local ucs_columns=nil
local function popup_ucs_columns()
  if ucs_columns then return ucs_columns end
  local all=type(UCS.all)=='function' and UCS.all() or {}
  local ids,cats,subs={},{},{}
  for _,item in ipairs(all) do
    ids[#ids+1]=tostring(item.insert or '')
    cats[#cats+1]=tostring(item.cat or '')
    subs[#subs+1]=tostring(item.sub or '')
  end
  ucs_columns={{samples=ids,flex=true},{samples=cats},{samples=subs,color='muted'}}
  return ucs_columns
end

local function popup_row(state,kind,item,active_path)
  if kind=='ucs' then
    return {cols={tostring(item.insert or ''),tostring(item.cat or ''),tostring(item.sub or '')},
      tooltip=tostring(item.desc or '')}
  elseif kind=='folder' then
    local active=active_path~='' and item.key==active_path
    return {badge=tostring(item.alias or ''),
      name=(active and '• ' or '')..tostring(item.label or ''),
      detail=folder_display_path(item.path)}
  end
  local is_folder=recent_type(item)=='folder'
  return {badge=is_folder and 'Folder' or 'Search',name=recent_query(item),
    detail=is_folder and folder_display_path(item.path) or nil}
end

-- A real auxiliary ReaImGui window (drawn after the main End in app.lua), so
-- the rows own mouse input over secondary viewports. NoFocusOnAppearing keeps
-- the Search input focused while typing; Enter / arrows stay with topbar.
function M.draw_window(ctx,state)
  local r=reaper
  local kind=state.search_suggest_kind
  local anchor=state.search_suggest_anchor
  if not kind or not anchor then
    state.search_suggest_rect=nil
    return false
  end
  local items=suggestion_items(state,kind)
  if not items or (#items==0 and kind~='folder') then
    state.search_suggest_rect=nil
    return false
  end
  local width=math.max(POPUP_MIN_WIDTH,tonumber(anchor.w) or 400)
  if kind=='ucs' then
    -- Keep the footer visible when its editable column-width constants grow.
    width=math.max(width,UCS_FILTER_COL_WIDTHS.field+UCS_FILTER_COL_WIDTHS.search+
      UCS_FILTER_COL_WIDTHS.metadata+60)
  end
  local index=math.max(0,math.min(#items,tonumber(state.search_suggest_index) or 0))
  if kind=='folder' and #items>0 then index=math.max(1,index) end
  local active_path=kind=='folder' and FolderFinder.path_key(state.model and state.model.folder_filter) or ''
  local key=kind..'\31'..tostring(state.query_input or '')..
    '\31'..tostring(state.folder_search_aliases_only==true)

  local footer=nil
  if kind=='ucs' then
    footer=function(c) draw_ucs_footer(c,state) end
  elseif kind=='folder' then
    footer=function(c)
      r.ImGui_TextDisabled(c,#items..' folders  ·  Up/Down: select  ·  Enter: open  ·  Esc: close')
      draw_folder_footer(c,state,state.model)
      if state.folder_finder_feedback and state.folder_finder_feedback~='' then
        if type(r.ImGui_TextWrapped)=='function' then r.ImGui_TextWrapped(c,state.folder_finder_feedback)
        else r.ImGui_Text(c,state.folder_finder_feedback) end
      end
    end
  end

  state._search_mini_popup=state._search_mini_popup or {}
  local res=MiniPopup.Draw(ctx,state._search_mini_popup,{
    id='Search Suggestions##JKK_NATIVE_SUGGESTIONS',
    x=anchor.x,y=anchor.y,w=width,
    palette=popup_palette(state),
    count=#items,
    key=key,
    selected=index,
    ensure_visible=state.search_suggest_scroll_to_index==true,
    highlight=popup_highlight(state,kind),
    badge_samples=kind=='history' and HISTORY_BADGES or nil,
    columns=kind=='ucs' and popup_ucs_columns() or nil,
    right_from=kind=='ucs' and 2 or nil,
    max_rows=POPUP_MAX_ROWS,
    empty_text=kind=='folder' and 'No matching folders' or 'No matches',
    footer=footer,
    row=function(i)
      local item=items[i]
      return item and popup_row(state,kind,item,active_path) or nil
    end,
  })
  state.search_suggest_scroll_to_index=false
  -- Mouse hit testing (cursor_inside) uses the real window rectangle.
  state.search_suggest_rect=res.rect or {x=anchor.x,y=anchor.y,w=width,h=0}
  -- Clicking the popup (scrollbar, footer option...) moves keyboard focus to
  -- it; hand it back to the Search input once the mouse is released.
  if not res.clicked and res.focused
     and not (type(r.ImGui_IsMouseDown)=='function' and r.ImGui_IsMouseDown(ctx,0))
     and not (type(r.ImGui_IsAnyItemActive)=='function' and r.ImGui_IsAnyItemActive(ctx)) then
    state.focus_search_first=true
    request_caret_end(state,state.query_input)
  end
  -- Select AFTER End: selection clears the popup state.
  if res.clicked and items[res.clicked] then
    state.search_suggest_index=res.clicked
    M.select(state,kind,items[res.clicked])
  end
  return true
end
M.present=M.draw_window

return M
