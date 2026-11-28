-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- JKK Media Browser | Settings > Cache Manager
-- Embedded view over the proven Cache Manager backend (no separate ImGui context).
-- All filesystem mutations happen after the containing Settings window ends.
local Manager=require('visualizer.cache.cache_manager')
local Registry=require('visualizer.cache.cache_registry')
local Policy=require('visualizer.cache.cache_policy')
local UserReset=require('settings.reset')
local Splitter=require('ui.components.splitter')
local ConfirmDialog=require('ui.components.confirm_dialog')
local Palette=require('ui.theme.theme_palette')
local M={}
local PAGE_SIZE=18
local SPLIT_HANDLE_H=7
local RESET_BUTTON_H=34
local MIN_TABLE_H=55
-- Adjust the default division between Cache and User Data tables (0.0 - 1.0).
local DEFAULT_CACHE_RATIO=0.50
-- Zero means auto-fit: table height follows its two lines of content.
-- Set a positive pixel value only if you want an explicitly taller summary.
local SUMMARY_TABLE_HEIGHT=0
local CACHE_QUOTA_MIB_INPUT_WIDTH=78
local CACHE_QUOTA_ACTION_WIDTH=104
-- Cache table column widths (pixels), for direct visual tuning by the user.
-- Set filename_auto=false to make CACHE FILE NAME use the fixed filename width.
-- With filename_auto=true (default), the filename fills remaining window space.
-- NoResize keeps these widths locked against dragging in REAPER.
local CACHE_COLUMNS={
  checkbox=36,
  filename=520,
  filename_auto=true,
  size=86,
  status=125,
}

local function fmt(n) return string.format('%.2f MiB',(tonumber(n) or 0)/1048576) end
local function short(s,max)
  s=tostring(s or '')
  if #s>max then
    local start=#s-max+4
    -- ReaImGui requires valid UTF-8; never split a Korean character mid-byte.
    while start<=#s and (s:byte(start) & 0xC0)==0x80 do start=start+1 end
    return '...'..s:sub(start)
  end
  return s
end
local function available(ctx)
  local r=reaper
  if type(r.ImGui_GetContentRegionAvail)=='function' then
    local w,h=r.ImGui_GetContentRegionAvail(ctx)
    return tonumber(w) or 700,tonumber(h) or 280
  end
  return 700,280
end
local function heading(ctx,state,text)
  local theme=state.theme
  local pushed=theme and type(theme.PushText)=='function' and type(theme.PopText)=='function'
  if pushed then theme.PushText(ctx,'accent') end
  reaper.ImGui_Text(ctx,text)
  if pushed then theme.PopText(ctx) end
end
local function styled_button(ctx,state,label,style,width,height)
  local theme=state.theme
  local pushed=style and theme and type(theme.PushButton)=='function'
    and type(theme.PopButton)=='function'
  if pushed then theme.PushButton(ctx,style) end
  local clicked=reaper.ImGui_Button(ctx,label,width or 0,height or 0)
  if pushed then theme.PopButton(ctx) end
  return clicked
end
local function flag(names)
  local r=reaper
  local result=0
  for _,name in ipairs(names) do
    local fn=r['ImGui_TableFlags_'..name]
    if type(fn)=='function' then result=result | fn() end
  end
  return result
end
-- Keep Settings table borders and cell padding, but never tint alternating rows.
-- The table bodies are transparent and follow the Settings background.
local function begin_table(ctx,id,columns,flags,height)
  local r=reaper
  if type(r.ImGui_BeginTable)~='function' then return false end
  local borders=type(r.ImGui_TableFlags_Borders)=='function' and r.ImGui_TableFlags_Borders() or 0
  local padded=type(r.ImGui_StyleVar_CellPadding)=='function' and type(r.ImGui_PushStyleVar)=='function'
    and type(r.ImGui_PopStyleVar)=='function'
  if padded then r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),10,6) end
  local ok=r.ImGui_BeginTable(ctx,id,columns,flags | borders,0,height or 0,0)
  if not ok then
    if padded then r.ImGui_PopStyleVar(ctx,1) end
    return false
  end
  -- One balanced pop per successful BeginTable, including the stats table.
  M._table_padding=M._table_padding or {}
  M._table_padding[#M._table_padding+1]=padded
  return true
end
local function end_table(ctx)
  reaper.ImGui_EndTable(ctx)
  local stack=M._table_padding
  if stack and #stack>0 then
    local padded=table.remove(stack)
    if padded then reaper.ImGui_PopStyleVar(ctx,1) end
  end
end
local function ui_status(message)
  local text=tostring(message or '')
  local kind,deleted,skipped,failed=text:match('^(Manual)%s+cleanup finished: deleted (%d+), skipped (%d+), failed (%d+)%.')
  if not kind then
    kind,deleted,skipped,failed=text:match('^(Automatic)%s+cleanup finished: deleted (%d+), skipped (%d+), failed (%d+)%.')
  end
  if kind then
    return string.format(T('%s cleanup finished: %s deleted, %s skipped, %s failed'),
      kind,deleted,skipped,failed)
  end
  -- Keep unfamiliar backend messages intact, including technical error details.
  return text
end

-- Display-only translations.  The reset backend keeps its stable group IDs
-- and file format, so saved selections and next-launch resets are unaffected.
local RESET_DESCRIPTIONS={
  history='Reset recent searches and search history only',
  favorites='Reset saved Favorite Filters only',
  collections='Reset saved Collections only',
  workspace='Reset search tabs, search conditions, and the last workspace',
  profiles='Reset Search Results and File Inspector presets and display settings',
  aliases='Reset custom folder aliases only',
  shortcuts='Restore default JKK keyboard shortcuts',
  thesaurus='Reset synonym groups and their enabled state',
  preferences='Reset preview, Theme, Artwork, and other general preferences',
  cache_prefs='Reset .jkksp size limit and cleanup preferences (keep cache files)',
  columns='Back up columns_config.lua and restore default columns (keep DB)',
}

local function reset_error(message)
  local map={
    ['설정 폴더가 없습니다.']=T('User settings folder is unavailable.'),
    ['초기화 항목을 하나 이상 선택하세요.']=T('Select at least one reset group.'),
    ['기존 초기화 예약이 있습니다. 먼저 예약을 취소해 주세요.']=T('A reset is already scheduled. Cancel it first.'),
  }
  return map[tostring(message)] or tostring(message)
end

-- Live ImGui input: no per-keystroke disk IO. Ctrl-click affects the current page.
local function ctrl_down(ctx)
  local r=reaper
  if type(r.ImGui_GetKeyMods)=='function' and type(r.ImGui_Mod_Ctrl)=='function' then
    return (r.ImGui_GetKeyMods(ctx) & r.ImGui_Mod_Ctrl())~=0
  end
  if type(r.ImGui_IsKeyDown)=='function' then
    for _,name in ipairs({'ImGui_Key_LeftCtrl','ImGui_Key_RightCtrl'}) do
      if type(r[name])=='function' and r.ImGui_IsKeyDown(ctx,r[name]()) then return true end
    end
  end
  return false
end
local function text_centered(ctx,text,accent,state)
  local r=reaper
  text=tostring(text)
  if type(r.ImGui_GetCursorPosX)=='function' and type(r.ImGui_SetCursorPosX)=='function'
      and type(r.ImGui_CalcTextSize)=='function' then
    local x=r.ImGui_GetCursorPosX(ctx)
    local width=select(1,available(ctx))
    local tw=select(1,r.ImGui_CalcTextSize(ctx,text)) or 0
    r.ImGui_SetCursorPosX(ctx,x+math.max(0,(width-tw)*0.5))
  end
  if accent then heading(ctx,state,text) else r.ImGui_Text(ctx,text) end
end
-- Align ordinary text to the vertical centre of framed controls.
local function align_text_to_controls(ctx)
  if type(reaper.ImGui_AlignTextToFramePadding)=='function' then
    reaper.ImGui_AlignTextToFramePadding(ctx)
  end
end

-- Width of a text label and the inter-item spacing in the current theme.
local function label_width(ctx,label)
  if type(reaper.ImGui_CalcTextSize)=='function' then
    return select(1,reaper.ImGui_CalcTextSize(ctx,label)) or (#label*7)
  end
  return #label*7
end
local function item_spacing(ctx)
  local r=reaper
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local ok,x=pcall(r.ImGui_GetStyleVar,ctx,r.ImGui_StyleVar_ItemSpacing())
    if ok and tonumber(x) then return tonumber(x) end
  end
  return 8
end
local function right_start(ctx,content_width)
  local x=reaper.ImGui_GetCursorPosX and reaper.ImGui_GetCursorPosX(ctx) or 0
  local w=select(1,available(ctx))
  return x+math.max(0,w-content_width)
end

local function disabled_button(ctx,state,label,style,enabled,width,height)
  local r=reaper
  if enabled then return styled_button(ctx,state,label,style,width,height) end
  if type(r.ImGui_BeginDisabled)=='function' and type(r.ImGui_EndDisabled)=='function' then
    r.ImGui_BeginDisabled(ctx,true)
    styled_button(ctx,state,label,style,width,height)
    r.ImGui_EndDisabled(ctx)
  else
    -- Older ReaImGui fallback: draw, but never execute a disabled action.
    styled_button(ctx,state,label,nil,width,height)
  end
  return false
end
local function ui_state(state)
  if not state._cache_settings_tab then
    state._cache_settings_tab={inventory=nil,load=nil,scan=nil,root='',notice='',
      selected={},page=1,filter='',confirm=nil,pending=nil,preview=nil,
      reset_selection={}}
  end
  return state._cache_settings_tab
end
local function refresh(s)
  -- Explicit refresh may flush deferred cache-hit events; never per UI frame.
  local ok,err=Registry.flush()
  if not ok then s.notice='Registry flush failed: '..tostring(err);return end
  local job,why=Manager.begin_inventory()
  if not job then s.notice=T('Registry inventory failed: ')..tostring(why);return end
  s.load=job;s.inventory=nil;s.page=1;s.confirm=nil;s.preview=nil
end
M.refresh=refresh
local function tick(s)
  if s.load and not s.load.done then
    Manager.inventory_tick(s.load,36)
    if s.load.done then
      s.inventory=s.load.inventory
      local known={}
      for _,item in ipairs(s.inventory.entries) do known[Manager.normalize(item.cache)]=true end
      for id in pairs(s.selected) do if not known[id] then s.selected[id]=nil end end
    end
  elseif s.load and s.load.done and not s.inventory then
    s.inventory=s.load.inventory
  end
end
-- A destructive action must not race an active Rescan, FFT render or DB build.
local function busy(state)
  if Policy.status(state).active then return true end
  local db=state.db_int
  return state.db_edit_cache_queue or state.db_edit_rescan_task or state.db_edit_path_task
    or state.db_update_task or state.db_index_reload_task or state.db_update_queue
    or (db and (db.transfer or db.queue))
    or (state.visualizer and state.visualizer.spectrogram
      and not state.visualizer.spectrogram.complete)
end
local function set_notice(s,notice)
  s.notice=ui_status(notice)
end
local function matching_items(s)
  if s._matched_inventory==s.inventory and s._matched_filter==s.filter then
    return s._matched_items or {}
  end
  local items={}
  local needle=(s.filter or ''):lower()
  for _,e in ipairs(s.inventory and s.inventory.entries or {}) do
    if needle=='' or e.cache:lower():find(needle,1,true)
        or e.source:lower():find(needle,1,true) or e.status:lower():find(needle,1,true) then
      items[#items+1]=e
    end
  end
  s._matched_inventory=s.inventory
  s._matched_filter=s.filter
  s._matched_items=items
  return items
end
local function selected_paths(s,all)
  local paths={}
  for _,e in ipairs(s.inventory and s.inventory.entries or {}) do
    if all or s.selected[Manager.normalize(e.cache)] then paths[#paths+1]=e.cache end
  end
  return paths
end
local function title_for(item)
  return tostring(item.cache or ''):match('[^/\\]+$') or tostring(item.cache or '')
end
-- Context menus copy only the containing folder, never the .jkksp filename.
local function containing_folder(path)
  return tostring(path or ''):match('^(.*)[/\\][^/\\]+$')
end
local function context_copy_path(ctx,id,path)
  local r=reaper
  if not path or path=='' or type(r.ImGui_BeginPopupContextItem)~='function' then return end
  if r.ImGui_BeginPopupContextItem(ctx,id) then
    if r.ImGui_Selectable(ctx,':: Copy Path') then
      local ok=false
      if type(r.ImGui_SetClipboardText)=='function' then
        ok=pcall(r.ImGui_SetClipboardText,ctx,path)
      end
      if not ok and type(r.CF_SetClipboard)=='function' then
        pcall(r.CF_SetClipboard,path)
      end
    end
    r.ImGui_EndPopup(ctx)
  end
end
local function item_tooltip(ctx,text)
  local r=reaper
  if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
      and type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,text)
  end
end
local function summary(ctx,state,s)
  local r=reaper
  local inv=s.inventory or s.load and s.load.inventory
  local stats={
    {'REGISTERED',inv and inv.count or 0},
    {'READY',inv and inv.valid or 0},
    {'VERIFIED SIZE',inv and fmt(inv.bytes) or '--'},
    {'NEEDS REVIEW',inv and (inv.missing+inv.unsafe+inv.source_unavailable) or 0},
  }
  local flags=flag({'BordersInnerV','BordersInnerH','NoSavedSettings','NoResize','SizingStretchSame'})
  if begin_table(ctx,'##jkk_cache_stats',4,flags,SUMMARY_TABLE_HEIGHT) then
    if type(r.ImGui_TableSetupColumn)=='function' then
      local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function'
        and r.ImGui_TableColumnFlags_WidthStretch() or 0
      for i=1,4 do r.ImGui_TableSetupColumn(ctx,'##stat'..i,stretch,1) end
    end
    r.ImGui_TableNextRow(ctx)
    for i,stat in ipairs(stats) do
      r.ImGui_TableSetColumnIndex(ctx,i-1)
      text_centered(ctx,stat[1],false,state)
      text_centered(ctx,tostring(stat[2]),true,state)
    end
    end_table(ctx)
  else
    r.ImGui_Text(ctx,string.format(T('Registered %s  |  Ready %s  |  Size %s  |  Review %s'),
      tostring(stats[1][2]),tostring(stats[2][2]),tostring(stats[3][2]),tostring(stats[4][2])))
  end
end
local function page_range(s,items)
  local pages=math.max(1,math.ceil(#items/PAGE_SIZE))
  s.page=math.max(1,math.min(s.page,pages))
  local first=(s.page-1)*PAGE_SIZE+1
  return first,math.min(first+PAGE_SIZE-1,#items),pages
end

local function selected_count(s)
  local n=0
  for _,entry in ipairs(s.inventory and s.inventory.entries or {}) do
    if s.selected[Manager.normalize(entry.cache)] then n=n+1 end
  end
  return n
end

-- A purely decorative page label: never changes pages or highlights on hover.
local function static_page_button(ctx,text,width)
  local r=reaper
  local button_color
  if type(r.ImGui_GetStyleColor)=='function' and type(r.ImGui_Col_Button)=='function' then
    local ok,color=pcall(r.ImGui_GetStyleColor,ctx,r.ImGui_Col_Button())
    if ok and type(color)=='number' then button_color=color end
  end
  if button_color and type(r.ImGui_PushStyleColor)=='function'
      and type(r.ImGui_PopStyleColor)=='function'
      and type(r.ImGui_Col_ButtonHovered)=='function'
      and type(r.ImGui_Col_ButtonActive)=='function' then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ButtonHovered(),button_color)
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ButtonActive(),button_color)
    r.ImGui_Button(ctx,text..'##jkk_cache_page_display',width)
    r.ImGui_PopStyleColor(ctx,2)
  elseif type(r.ImGui_BeginDisabled)=='function' and type(r.ImGui_EndDisabled)=='function' then
    r.ImGui_BeginDisabled(ctx,true)
    r.ImGui_Button(ctx,text..'##jkk_cache_page_display',width)
    r.ImGui_EndDisabled(ctx)
  else
    r.ImGui_Button(ctx,text..'##jkk_cache_page_display',width) -- ignored
  end
end

local function draw_search_row(ctx,s)
  local r=reaper
  local nav_w,refresh_w=30,87
  local spacing=item_spacing(ctx)
  local items=matching_items(s)
  local _,_,pages=page_range(s,items)
  local page_label=string.format('Page %d/%d',s.page,pages)
  local page_w=math.max(76,label_width(ctx,page_label)+20)
  local w=select(1,available(ctx))
  local input_w=math.max(80,w-nav_w*2-page_w-refresh_w-spacing*4)
  if type(r.ImGui_SetNextItemWidth)=='function' then r.ImGui_SetNextItemWidth(ctx,input_w) end
  local changed,query
  if type(r.ImGui_InputTextWithHint)=='function' then
    changed,query=r.ImGui_InputTextWithHint(ctx,'##jkk_cache_search','Search File name...',s.filter)
  else
    changed,query=r.ImGui_InputText(ctx,'##jkk_cache_search',s.filter)
  end
  if changed then
    s.filter=query or ''
    s.page=1
    items=matching_items(s)
    _,_,pages=page_range(s,items)
    page_label=string.format('Page %d/%d',s.page,pages)
  end
  r.ImGui_SameLine(ctx,0,spacing)
  if r.ImGui_Button(ctx,'◀##jkk_cache_prev',nav_w) then s.page=math.max(1,s.page-1) end
  r.ImGui_SameLine(ctx,0,spacing)
  static_page_button(ctx,page_label,page_w)
  r.ImGui_SameLine(ctx,0,spacing)
  if r.ImGui_Button(ctx,'▶##jkk_cache_next',nav_w) then s.page=math.min(pages,s.page+1) end
  r.ImGui_SameLine(ctx,0,spacing)
  if r.ImGui_Button(ctx,'Refresh##cache_refresh',refresh_w) then
    s.pending={kind='refresh_maintenance'}
  end
  return items
end

local function draw_list(ctx,state,s,items)
  local r=reaper
  local start,finish=page_range(s,items)
  local table_h=s.cache_table_height or 160
  local flags=flag({'ScrollY','BordersInnerH','BordersInnerV','NoSavedSettings',
    'SizingStretchProp','NoHostExtendY','NoResize'})
  if not begin_table(ctx,'##jkk_settings_cache_entries',4,flags,table_h) then
    r.ImGui_Text(ctx,T('ReaImGui table support is required to display the cache list.'))
    return
  end
  if type(r.ImGui_TableSetupColumn)=='function' then
    local fixed=type(r.ImGui_TableColumnFlags_WidthFixed)=='function'
      and r.ImGui_TableColumnFlags_WidthFixed() or 0
    local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function'
      and r.ImGui_TableColumnFlags_WidthStretch() or 0
    r.ImGui_TableSetupColumn(ctx,'',fixed,CACHE_COLUMNS.checkbox)
    r.ImGui_TableSetupColumn(ctx,'CACHE FILE NAME',
      CACHE_COLUMNS.filename_auto and stretch or fixed,
      CACHE_COLUMNS.filename_auto and 1 or CACHE_COLUMNS.filename)
    r.ImGui_TableSetupColumn(ctx,'SIZE',fixed,CACHE_COLUMNS.size)
    r.ImGui_TableSetupColumn(ctx,'STATUS',fixed,CACHE_COLUMNS.status)
    if type(r.ImGui_TableHeadersRow)=='function' then r.ImGui_TableHeadersRow(ctx) end
  end
  for i=start,finish do
    local item=items[i]
    local id=Manager.normalize(item.cache)
    r.ImGui_TableNextRow(ctx)
    r.ImGui_TableSetColumnIndex(ctx,0)
    local changed,value=r.ImGui_Checkbox(ctx,'##jkk_cache_item_'..i,s.selected[id]==true)
    if changed then
      if ctrl_down(ctx) then
        if value then
          -- Ctrl-select only this visible PAGE, respecting the live search.
          -- Keep previously selected items from other pages unchanged.
          for j=start,finish do
            local match=items[j]
            if match then s.selected[Manager.normalize(match.cache)]=true end
          end
        else
          for j=start,finish do
            local match=items[j]
            if match then s.selected[Manager.normalize(match.cache)]=nil end
          end
        end
      else
        s.selected[id]=value or nil
      end
    end
    r.ImGui_TableSetColumnIndex(ctx,1)
    local width=select(1,available(ctx))
    local max_chars=math.max(15,math.floor(width/7.5))
    r.ImGui_Text(ctx,short(title_for(item),max_chars))
    item_tooltip(ctx,item.cache..'\nSource: '..tostring(item.source))
    context_copy_path(ctx,'##jkk_cache_copy_path_'..i,containing_folder(item.cache))
    r.ImGui_TableSetColumnIndex(ctx,2)
    r.ImGui_Text(ctx,fmt(item.size))
    r.ImGui_TableSetColumnIndex(ctx,3)
    local text=item.source_unavailable and 'SOURCE OFFLINE' or item.status
    r.ImGui_Text(ctx,text)
    item_tooltip(ctx,(item.source_unavailable and T('Source media is unavailable or its drive is disconnected.\n') or '')..item.status)
  end
  end_table(ctx)
end
-- Cache quota controls deliberately share the existing Settings tab, but
-- never change the main browser's UI or the existing inventory list geometry.
local function quota_controls(ctx,state,s)
  local r=reaper
  local current=Policy.settings(state)
  state.layout_profiles.spectrogram_cache=state.layout_profiles.spectrogram_cache or {}
  local store=state.layout_profiles.spectrogram_cache
  local status=Policy.status(state)

  local spacing=item_spacing(ctx)
  local fpad_x=4
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_FramePadding)=='function' then
    local ok,x=pcall(r.ImGui_GetStyleVar,ctx,r.ImGui_StyleVar_FramePadding())
    if ok and tonumber(x) then fpad_x=tonumber(x) end
  end

  local enable_label='Enable##jkk_quota_enabled'
  local frame_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 20
  local checkbox_w=frame_h+fpad_x+label_width(ctx,'Enable')
  local btn_w=CACHE_QUOTA_ACTION_WIDTH
  -- 실제 그려지는 모든 위젯 너비 + 간격(spacing * 4)을 정확히 합산
  local controls_w=checkbox_w+label_width(ctx,'Max (MiB):')+CACHE_QUOTA_MIB_INPUT_WIDTH+btn_w+btn_w+spacing*4
  local controls_x=right_start(ctx,controls_w)

  align_text_to_controls(ctx)
  r.ImGui_Text(ctx,'Automatic Cache Limit')
  r.ImGui_SameLine(ctx,0,spacing)
  if type(r.ImGui_SetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,math.max(r.ImGui_GetCursorPosX(ctx),controls_x))
  end

  local changed,enabled=r.ImGui_Checkbox(ctx,enable_label,current.enabled)
  if changed then
    store.policy=Policy.normalize({enabled=enabled,max_mib=current.max_mib})
    if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
    if not enabled and status.active and not status.manual then Policy.cancel(state) end
    s.preview=nil
    s.notice=''
  end
  r.ImGui_SameLine(ctx,0,spacing)
  align_text_to_controls(ctx)
  r.ImGui_Text(ctx,'Max (MiB):')
  r.ImGui_SameLine(ctx,0,spacing)
  if type(r.ImGui_SetNextItemWidth)=='function' then r.ImGui_SetNextItemWidth(ctx,CACHE_QUOTA_MIB_INPUT_WIDTH) end
  if type(r.ImGui_InputInt)=='function' then
    local did,value=r.ImGui_InputInt(ctx,'##jkk_cache_quota_mib',current.max_mib,0,0)
    if did then
      store.policy=Policy.normalize({enabled=current.enabled,max_mib=value})
      if type(state.save_layout_profiles)=='function' then state.save_layout_profiles() end
      s.preview=nil
    end
  else r.ImGui_Text(ctx,tostring(current.max_mib)) end
  r.ImGui_SameLine(ctx,0,spacing)
  if r.ImGui_Button(ctx,'Dry Run##jkk_quota_preview',btn_w) then
    if not s.inventory then set_notice(s,T('Wait for the cache inventory to finish and try again.'))
    else
      s.preview=Policy.plan(s.inventory,Policy.settings(state),{
        protect_source=state.visualizer and state.visualizer.path,
        protect_cache=Registry.latest_saved()})
      s.preview_mib=Policy.settings(state).max_mib
      s.preview_inventory=s.inventory
      s.notice=''
    end
  end
  r.ImGui_SameLine(ctx,0,spacing)
  local can_apply=s.preview and s.preview.count>0
    and s.preview_mib==Policy.settings(state).max_mib
    and s.preview_inventory==s.inventory
    and not status.active
  if disabled_button(ctx,state,'Clean up##jkk_quota_apply','important',can_apply,btn_w) then
    s.confirm={kind='apply_policy',count=s.preview.count,bytes=s.preview.bytes}
  end
  item_tooltip(ctx,can_apply and T('Revalidate the LRU candidates from Dry Run before cleanup. Final confirmation is required.')
    or T('Run Dry Run first. Disabled if there are no candidates or the inventory has changed.'))
  if s.preview then
    local plan=s.preview
    local result=string.format(
      T('DRY RUN | Current %.2f / Limit %.2f MiB | Delete %d (%.2f MiB) | Remaining %.2f MiB'),
      plan.current/1048576,plan.limit/1048576,plan.count,plan.bytes/1048576,
      plan.projected/1048576)
    if type(r.ImGui_SetCursorPosX)=='function' then
      r.ImGui_SetCursorPosX(ctx,right_start(ctx,label_width(ctx,result)))
    end
    if type(r.ImGui_TextDisabled)=='function' then r.ImGui_TextDisabled(ctx,result)
    else r.ImGui_Text(ctx,result) end
    if plan.triggered and plan.projected>plan.target then
      local caution=T('Protected or unavailable caches may prevent cleanup from reaching the target size.')
      if type(r.ImGui_SetCursorPosX)=='function' then
        r.ImGui_SetCursorPosX(ctx,right_start(ctx,label_width(ctx,caution)))
      end
      if type(r.ImGui_TextDisabled)=='function' then r.ImGui_TextDisabled(ctx,caution)
      else r.ImGui_Text(ctx,caution) end
    end
  end
  if status.active then
    r.ImGui_TextWrapped(ctx,string.format(T('Cleanup in progress | %d/%d | %s'),
      status.progress,status.total,ui_status(status.notice)))
    if not status.manual then
      r.ImGui_TextWrapped(ctx,T('Automatic cleanup pauses while Settings is open and resumes when it closes.'))
    end
    if r.ImGui_Button(ctx,'Stop cleanup##jkk_quota_stop') then
      s.pending={kind='stop_policy'}
    end
  elseif state.cache_policy_error then
    r.ImGui_TextWrapped(ctx,T('Cache policy stopped due to an error: ')..tostring(state.cache_policy_error))
  end
end
-- Truncate from the middle on UTF-8 character boundaries, preserving both
-- the drive/root and the useful right-hand end of the user_data path.
local function middle_ellipsis(ctx,text,max_width)
  if label_width(ctx,text)<=max_width then return text,false end
  local chars={}
  if utf8 and utf8.codes then
    local ok=pcall(function()
      for _,cp in utf8.codes(text) do chars[#chars+1]=utf8.char(cp) end
    end)
    if not ok then chars={} end
  end
  if #chars==0 then
    for ch in text:gmatch('.') do chars[#chars+1]=ch end
  end
  local lo,hi,best=0,#chars,'...'
  while lo<=hi do
    local keep=math.floor((lo+hi)/2)
    local left=math.ceil(keep*0.46)
    local right=keep-left
    local a=table.concat(chars,'',1,left)
    local b=right>0 and table.concat(chars,'',#chars-right+1,#chars) or ''
    local candidate=a..'...'..b
    if label_width(ctx,candidate)<=max_width then
      best=candidate;lo=keep+1
    else hi=keep-1 end
  end
  return best,true
end

-- Controlled, opt-in settings reset. Read-only overview during drawing;
-- actual request file is written only after Settings has ended.
local function draw_user_data(ctx,state,s)
  local r=reaper
  align_text_to_controls(ctx)
  heading(ctx,state,'USER DATA')
  if state.user_data_dir then
    local spacing=item_spacing(ctx)
    r.ImGui_SameLine(ctx,0,spacing)
    local max_w=math.max(0,select(1,available(ctx))-2)
    if max_w>=label_width(ctx,'...') then
      local full='user_data: '..tostring(state.user_data_dir)
      local display,truncated=middle_ellipsis(ctx,full,max_w)
      if type(r.ImGui_SetCursorPosX)=='function' then
        r.ImGui_SetCursorPosX(ctx,right_start(ctx,label_width(ctx,display)))
      end
      align_text_to_controls(ctx)
      if type(r.ImGui_TextDisabled)=='function' then r.ImGui_TextDisabled(ctx,display)
      else r.ImGui_Text(ctx,display) end
      if truncated then item_tooltip(ctx,full) end
      context_copy_path(ctx,'##jkk_user_data_copy_path',state.user_data_dir)
    end
  end
  local pending=s._user_reset_pending or {}
  if #pending>0 then
    r.ImGui_TextWrapped(ctx,T('Reset scheduled for next launch: ')..table.concat(pending,', '))
    if r.ImGui_Button(ctx,'Cancel scheduled reset##jkk_reset_cancel_staged') then
      s.pending={kind='cancel_user_reset'}
    end
  end
  local flags=flag({'ScrollY','NoHostExtendY','BordersInnerH','BordersInnerV','NoResize','NoSavedSettings','SizingStretchProp'})
  local table_height=s.user_table_height or 160
  -- 하단 여백이 생기지 않도록 남은 높이를 정확히 테이블에 할당 (테이블과 버튼 사이 간격 8px만 유지)
  if type(r.ImGui_GetCursorPosY)=='function' and type(r.ImGui_GetContentRegionAvail)=='function' then
    local _,free_h=available(ctx)
    if free_h and free_h==free_h and free_h>=MIN_TABLE_H+RESET_BUTTON_H+8 then
      table_height=math.max(MIN_TABLE_H,free_h-RESET_BUTTON_H-4)
    end
  end
  s.user_table_height=table_height
  if begin_table(ctx,'##jkk_user_data_groups',2,flags,table_height) then
    if type(r.ImGui_TableSetupColumn)=='function' then
      local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function'
        and r.ImGui_TableColumnFlags_WidthStretch() or 0
      r.ImGui_TableSetupColumn(ctx,'Settings group',stretch,1)
      r.ImGui_TableSetupColumn(ctx,'Reset scope',stretch,2)
      if type(r.ImGui_TableHeadersRow)=='function' then r.ImGui_TableHeadersRow(ctx) end
    end
    for _,group in ipairs(UserReset.GROUPS) do
      r.ImGui_TableNextRow(ctx)
      r.ImGui_TableSetColumnIndex(ctx,0)
      local value=s.reset_selection[group.id]==true
      local changed,selected=r.ImGui_Checkbox(ctx,' '..group.label..'##jkk_reset_'..group.id,value)
      if changed then
        if ctrl_down(ctx) then
          if selected then
            for _,g in ipairs(UserReset.GROUPS) do s.reset_selection[g.id]=true end
          else s.reset_selection={} end
        else s.reset_selection[group.id]=selected or nil end
      end
      r.ImGui_TableSetColumnIndex(ctx,1)
      r.ImGui_Text(ctx,T(RESET_DESCRIPTIONS[group.id] or group.description))
    end
    end_table(ctx)
  else
    for _,group in ipairs(UserReset.GROUPS) do
      local changed,selected=r.ImGui_Checkbox(ctx,' '..group.label..'##jkk_reset_'..group.id,
        s.reset_selection[group.id]==true)
      if changed then
        if ctrl_down(ctx) then
          if selected then for _,g in ipairs(UserReset.GROUPS) do s.reset_selection[g.id]=true end
          else s.reset_selection={} end
        else s.reset_selection[group.id]=selected or nil end
      end
    end
  end
end

local function draw_reset_footer(ctx,state,s)
  local r=reaper
  local picked=0
  for _,group in ipairs(UserReset.GROUPS) do
    if s.reset_selection[group.id] then picked=picked+1 end
  end
  if type(r.ImGui_GetCursorPosY)=='function' and type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+(8-item_spacing(ctx)))
  end
  local _,rem_h=available(ctx)
  local btn_h=(rem_h and rem_h>0 and rem_h>=RESET_BUTTON_H) and rem_h or RESET_BUTTON_H

  if disabled_button(ctx,state,'Reset selected on next launch##jkk_user_reset',
      'confirm',picked>0,math.max(180,select(1,available(ctx))),34) then
    if picked==0 then set_notice(s,T('Select at least one settings group to reset.'))
    else
      local ids={}
      for _,group in ipairs(UserReset.GROUPS) do
        if s.reset_selection[group.id] then ids[#ids+1]=group.label end
      end
      local snapshot={}
      for id,v in pairs(s.reset_selection) do if v then snapshot[id]=true end end
      s.confirm={kind='reset_user_data',count=picked,groups=ids,selected=snapshot}
    end
  end
end

-- FileList-engine Cold Snapshot (cold_index_v2.bin and an interrupted
-- writer's .tmp/.old): unused while the SQLite engine runs. Shown with an
-- explicit, confirmed Delete; never removed automatically.
local function cold_snapshot_files(dir)
  if not dir then return {},0 end
  local base=require('storage.cold_snapshot').path(dir)
  local files,total={},0
  for _,path in ipairs({base,base..'.tmp',base..'.old'}) do
    local f=io.open(path,'rb')
    if f then
      local size=f:seek('end') or 0
      f:close()
      files[#files+1]={path=path,name=path:match('[^/\\]+$') or path,bytes=size}
      total=total+size
    end
  end
  return files,total
end
M._cold_snapshot_files=cold_snapshot_files

local function draw_cold_snapshot(ctx,state,s,model)
  local r=reaper
  if not (model and model.engine=='sqlite' and state.user_data_dir) then return end
  local now=type(r.time_precise)=='function' and r.time_precise() or os.clock()
  if not s.cold_info or (s.cold_info.at or 0)+5<now then
    local files,total=cold_snapshot_files(state.user_data_dir)
    s.cold_info={files=files,total=total,at=now}
  end
  local info=s.cold_info
  if #info.files==0 then return end
  local spacing=item_spacing(ctx)
  local btn_w=104
  local summary_text=string.format('%s | %.2f MiB',info.files[1].name,info.total/1048576)
  local controls_x=right_start(ctx,label_width(ctx,summary_text)+spacing+btn_w)
  align_text_to_controls(ctx)
  r.ImGui_Text(ctx,'FileList Cold Snapshot')
  r.ImGui_SameLine(ctx,0,spacing)
  if type(r.ImGui_SetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,math.max(r.ImGui_GetCursorPosX(ctx),controls_x))
  end
  align_text_to_controls(ctx)
  r.ImGui_Text(ctx,summary_text)
  r.ImGui_SameLine(ctx,0,spacing)
  if styled_button(ctx,state,'Delete##jkk_cold_snapshot_delete','important',btn_w) then
    local paths,names={},{}
    for _,f in ipairs(info.files) do paths[#paths+1]=f.path;names[#names+1]=f.name end
    s.confirm={kind='delete_cold_snapshot',count=#paths,bytes=info.total,paths=paths,names=names}
  end
  item_tooltip(ctx,T('SQLite does not use this snapshot. FileList rebuilds it when needed.'))
end

-- Remaining tab space is allocated to the two independently scrolling tables.
-- Nothing is resized based on a transient cache status message after this point.
local function distribute_table_height(ctx,s)
  local r=reaper
  local _,remaining=available(ctx)
  local spacing=item_spacing(ctx)
  local frame=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 26
  local line=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 18
  -- The upper table retains the splitter ratio.  The lower table is sized
  -- again from the CURRENT frame's remaining space after its header is drawn.
  -- No previous-frame feedback is used, avoiding footer oscillation.
  local fixed=RESET_BUTTON_H*2+SPLIT_HANDLE_H+frame+spacing*5
  local usable=math.max(MIN_TABLE_H*2,remaining-fixed)
  local ratio=math.max(0.15,math.min(0.85,s.cache_table_ratio or DEFAULT_CACHE_RATIO))
  local top=math.floor(usable*ratio)
  top=math.max(MIN_TABLE_H,math.min(usable-MIN_TABLE_H,top))
  s.cache_table_height=top
  s.user_table_height=usable-top
end

local function draw_table_splitter(ctx,state,s)
  local r=reaper
  local width=select(1,available(ctx))
  if type(r.ImGui_InvisibleButton)=='function' then
    local delta=Splitter.draw(ctx,'jkk_cache_user_height_splitter',width,SPLIT_HANDLE_H,state,'y')
    if delta~=0 then
      local total=(s.cache_table_height or 0)+(s.user_table_height or 0)
      if total>MIN_TABLE_H*2 then
        local next_h=math.max(MIN_TABLE_H,math.min(total-MIN_TABLE_H,(s.cache_table_height or total*.5)+delta))
        s.cache_table_ratio=next_h/total
      end
    end
    if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx) then
      if type(r.ImGui_SetMouseCursor)=='function' and type(r.ImGui_MouseCursor_ResizeNS)=='function' then
        r.ImGui_SetMouseCursor(ctx,r.ImGui_MouseCursor_ResizeNS())
      end
      item_tooltip(ctx,T('Drag to adjust the height ratio of the Cache and User Data tables.'))
    end
  else
    r.ImGui_Separator(ctx)
  end
end

function M.draw(ctx,state,model)
  local r=reaper
  local s=ui_state(state)
  if not s.load then refresh(s) end
  -- Spread filesystem checks across frames, never block the UI for a full scan.
  local policy_status=Policy.status(state)
  if policy_status.completed and s.policy_completed_token~=policy_status.completed then
    s.policy_completed_token=policy_status.completed
    refresh(s)
  end
  tick(s)
  local staged=state.user_data_dir and UserReset.read_pending(state.user_data_dir) or {}
  s._user_reset_pending=type(staged)=='table' and staged or {}
  heading(ctx,state,T('SPECTROGRAM CACHE(.jkksp) MANAGER'))
  summary(ctx,state,s)
  quota_controls(ctx,state,s)
  draw_cold_snapshot(ctx,state,s,model)
  -- Do not add a transient notice row between the policy and the cache list.
  -- User-triggered actions still keep their result in s.notice for diagnostics;
  -- serious failures are forwarded to the main app notice in after_window.
  r.ImGui_Separator(ctx)
  align_text_to_controls(ctx)
  heading(ctx,state,'REGISTERED CACHE FILES')
  do
    local caption=string.format('Selected %d / %d ',selected_count(s),s.inventory and s.inventory.count or 0)
    local spacing=item_spacing(ctx)
    r.ImGui_SameLine(ctx,0,spacing)
    if type(r.ImGui_GetCursorPosX)=='function' and type(r.ImGui_SetCursorPosX)=='function' then
      r.ImGui_SetCursorPosX(ctx,math.max(r.ImGui_GetCursorPosX(ctx),right_start(ctx,label_width(ctx,caption))))
    end
    align_text_to_controls(ctx)
    r.ImGui_Text(ctx,caption)
  end
  -- Tighten the title-to-search gap without modifying the table's row spacing.
  if type(r.ImGui_GetCursorPosY)=='function' and type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)-math.max(0,item_spacing(ctx)-3))
  end
  -- Search is immediate and RAM-only. Pager and Refresh share the same row.
  local filtered_items=draw_search_row(ctx,s)
  distribute_table_height(ctx,s)
  local inv=s.inventory
  if not inv then
    local job=s.load
    r.ImGui_Text(ctx,job and string.format(T('Checking cache files: %d/%d'),math.min(job.index-1,job.total),job.total)
      or 'Preparing cache list...')
  else
    draw_list(ctx,state,s,filtered_items)
    local spacing=item_spacing(ctx)
    local width=select(1,available(ctx))
    local usable=math.max(0,width-spacing)
    local b1=math.floor(usable*.5)
    local b2=usable-b1
    local chosen=selected_count(s)>0
    if disabled_button(ctx,state,'Delete selected caches##cache_delete_selected',
        'important',chosen,b1,RESET_BUTTON_H) then
      local paths=selected_paths(s,false)
      if #paths>0 then s.confirm={kind='delete_selected',count=#paths,paths=paths} end
    end
    r.ImGui_SameLine(ctx,0,spacing)
    if styled_button(ctx,state,'Delete ALL registered##cache_delete_all','important',b2,RESET_BUTTON_H) then
      local paths=selected_paths(s,true)
      if #paths==0 then set_notice(s,T('No registered cache files found.'))
      else s.confirm={kind='delete_all',count=#paths,paths=paths} end
    end
  end
  draw_table_splitter(ctx,state,s)
  draw_user_data(ctx,state,s)
  draw_reset_footer(ctx,state,s)
end

-- Render inside Settings so the confirmation is a nested modal.
-- Callbacks queue the action for after_window.
function M.draw_confirmation(ctx,state)
  local s=state._cache_settings_tab
  local c=s and s.confirm
  if not c then return end
  local opts={
    delete_selected={'Delete Cache?','Process '..tostring(c.count)..' selected cache entries?',
      T('Missing: forget entry. Offline: delete cache.'),'Delete'},
    delete_all={'Delete All Cache?','Delete all '..tostring(c.count)..' registered cache files?',
      T('Caches that fail validation will be skipped.'),'Delete'},
    reset_user_data={'Reset User Data?','Reset '..tostring(c.count)..T(' selected User Data groups?'),
      T('JKK closes after confirmation. Backup and reset occur on next launch.'),'Reset'},
    apply_policy={'Clean up Cache?','Clean up '..tostring(c.count)..' LRU caches?',
      T('Source files and cache ownership will be revalidated before deletion.'),'Clean up'},
    delete_cold_snapshot={'Delete Cold Snapshot?',
      string.format('%s (%.0f MiB)',table.concat(c.names or {},', '),(tonumber(c.bytes) or 0)/1048576),
      T('Only the FileList (legacy) engine uses this file. Your databases and settings are not touched. If you switch back to FileList, it is rebuilt automatically in the background.'),'Delete'},
  }
  local spec=opts[c.kind]
  if not spec then s.confirm=nil;return end
  ConfirmDialog.draw(ctx,state,{
    id='jkk_settings_cache_confirmation',title=spec[1],
    question=spec[2],note=spec[3],action_label=spec[4],
    on_delete=function()
      s.pending=c
      s.confirm=nil
    end,
    on_cancel=function() s.confirm=nil end,
  })
end

-- Called after the browser's ImGui_End, because dialog APIs and filesystem
-- changes must not run while a native ImGui BeginTable/Begin window is active.
function M.after_window(state)
  local s=state._cache_settings_tab
  if not s or not s.pending then return end
  local request=s.pending;s.pending=nil
  local r=reaper
  if request.kind~='refresh_maintenance'
      and request.kind~='stop_policy'
      and request.kind~='reset_user_data'
      and request.kind~='cancel_user_reset' and busy(state) then
    set_notice(s,T('Finish or cancel the active scan or database operation before proceeding.'))
    return
  end
  local function apply()
    if request.kind=='cancel_user_reset' then
      local ok,err=UserReset.cancel_staged(state.user_data_dir)
      if not ok then return T('Could not cancel the scheduled reset: ')..tostring(err) end
      return T('Scheduled reset cancelled. Current settings are unchanged.')
    elseif request.kind=='delete_cold_snapshot' then
      -- Only the confirmed cold_index_v2.bin(.tmp/.old) in the user data folder.
      local deleted,failed=0,{}
      local allowed={}
      for _,f in ipairs((cold_snapshot_files(state.user_data_dir))) do allowed[f.path]=true end
      for _,path in ipairs(request.paths or {}) do
        if allowed[path] then
          local ok,err=os.remove(path)
          if ok then deleted=deleted+1 else failed[#failed+1]=tostring(err) end
        end
      end
      s.cold_info=nil
      if #failed>0 then return 'Cold snapshot deletion failed: '..table.concat(failed,'; ') end
      return string.format(T('Cold snapshot deleted (%d files).'),deleted)
    elseif request.kind=='reset_user_data' then
      local groups,err=UserReset.stage(state.user_data_dir,request.selected or {})
      if not groups then return T('Could not schedule the settings reset: ')..reset_error(err) end
      -- Let the main app exit via its ordinary state.open shutdown path.
      -- This occurs after Settings has ended, so no ImGui frame is interrupted.
      state.open=false
      return 'Reset scheduled ('..#groups..T(' groups). Closing JKK Media Browser. A backup and reset will run on next launch.')
    elseif request.kind=='stop_policy' then
      return Policy.cancel(state) and T('Cleanup stopped. Caches already deleted cannot be restored.')
        or 'No cleanup is running.'
    elseif request.kind=='apply_policy' then
      if not s.preview or s.preview.count<1 then return T('Run Dry Run again before cleanup.') end
      local ok,err=Policy.request_manual(state)
      if not ok then return 'Could not start cleanup: '..tostring(err) end
      s.preview=nil
      return T('LRU cleanup started. Files will be revalidated before deletion.')
    elseif request.kind=='refresh_maintenance' then
      -- Refresh is cheap/read-only normally. Compact only when the append-only
      -- journal has significant redundant history. The compact operation is
      -- transactional with a backup and caps backup retention at three files.
      if busy(state) then
        refresh(s)
        return T('An operation is active; only the cache list was refreshed.')
      end
      local result,err=Registry.compact_if_needed()
      refresh(s)
      if not result then return T('Cache list refreshed. Journal compaction was skipped: ')..tostring(err) end
      if result.compacted then
        return string.format(T('Cache refreshed and registry compacted: %d to %d events, keeping up to 3 backups'),
          result.before,result.after)
      end
      return T('Cache list refreshed. Registry compaction was not needed.')
    elseif request.kind=='delete_selected' or request.kind=='delete_all' then
      local paths=request.paths or {}
      if #paths==0 then return 'No cache files selected.' end
      -- Only individually selected entries get the explicit offline / missing
      -- override. Delete ALL preserves both statuses by default.
      local result,err=Manager.delete_registered(paths,request.kind=='delete_selected' and
        {forget_missing=true,allow_source_offline=true} or nil)
      if not result then return 'Deletion error: '..tostring(err) end
      -- Invalidate only potentially deleted sources in the small in-memory
      -- spectrum memo, so selecting them again can regenerate disk caches.
      -- No WAV / .reapeaks / database metadata is touched.
      if result.deleted>0 then
        local ids,sources={},{}
        for _,path in ipairs(paths) do ids[Manager.normalize(path)]=true end
        for _,entry in ipairs(s.inventory and s.inventory.entries or {}) do
          if ids[Manager.normalize(entry.cache)] and entry.status=='READY' then
            sources[#sources+1]=entry.source
          end
        end
        if #sources>0 then
          local ok,Engine=pcall(require,'visualizer.core.engine')
          if ok and type(Engine.invalidate_spectrogram_memory)=='function' then
            pcall(Engine.invalidate_spectrogram_memory,sources)
          end
          local viz=state.visualizer
          if viz then
            for _,source in ipairs(sources) do
              if Manager.normalize(viz.path)==Manager.normalize(source) then
                if viz.spectrogram then
                  local good,Spectrogram=pcall(require,'visualizer.spectrogram.spectrogram')
                  if good then pcall(Spectrogram.close,viz.spectrogram) end
                end
                viz.spectrogram=nil;viz.spectrogram_key=nil
                viz.spectrogram_memory_key=nil
                state.visualizer_last_view_key=nil
                state.visualizer_spec_ready_at=nil
                break
              end
            end
          end
        end
      end
      s.selected={};refresh(s)
      return string.format(T('Deleted: %d | Registry entries forgotten: %d | Offline-source caches deleted: %d | Skipped unsafe: %d | Failed: %d'),
        result.deleted,result.forgotten or 0,result.offline_deleted or 0,
        result.skipped,result.failed)
    end
    return 'Unknown cache operation.'
  end
  local ok,message=pcall(apply)
  set_notice(s,ok and message or ('Cache action failed: '..tostring(message)))
  if not ok or (type(message)=='string' and
      (message:lower():find('failed',1,true) or message:lower():find('error',1,true))) then
    state.notice=s.notice
  end
end
return M
