-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- v2.8.9 search toolbar, typed UCS completion and operator filter capsules.
local Chips=require('ui.search.chips')
local CharacterControls=require('ui.panels.center.character_controls')
local SearchNavigation=require('ui.search.navigation')
local Shortcuts=require('ui.input.shortcuts')
local Aliases=require('ui.panels.left.folder_aliases')
local Favorites=require('ui.panels.left.favorites_store')
local UCS=require('ui.search.ucs_popup')
local DatabaseUpdate=require('ui.database.database_update')
local DBManager=require('ui.windows.database_manager')
local Editor=require('database.catalog.db_editor')
local Palette=require('ui.theme.theme_palette')
local SearchSuggestions=require('ui.search.suggestions')
local FolderFinder=require('ui.panels.left.folder_search_aliases')
local JobResult=require('ui.notifications.job_result_notice')
local MetadataCSV=require('ui.metadata.csv_ui')
local Icons=require('ui.media.icons') -- assets/icons with text fallbacks
local M={}
local chrome
do
  local here=(debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
  local ok,module=pcall(dofile,here..'../../../JKK_Shared/Modules/JKK_WindowChrome.lua')
  if ok then chrome=module end
end
local colors={
  search={0x2A394AFF,0xE1D3AEFF},folder={0x264539FF,0xD3F5DFFF},
  metadata={0x46362EFF,0xFFF0DAFF},collection={0x403051FF,0xF5DBFFFF},
  current_project={0x223F55FF,0xA9DFFBFF},
  project={0x223F55FF,0xA9DFFBFF},
}
local cycles={['and']='or',['or']='not',['not']='and'}
function M.calculate_search_width(available_width,reserved_width,minimum_width)
  return math.max(tonumber(minimum_width) or 64,(tonumber(available_width) or 0)-(tonumber(reserved_width) or 0))
end
function M.should_use_compact(available_width,action_width,input_gap,minimum_search_width)
  return (tonumber(available_width) or 0)<(tonumber(action_width) or 0)+(tonumber(input_gap) or 0)+(tonumber(minimum_search_width) or 0)
end
local function right_align(ctx,width)
  local r=reaper
  if r.ImGui_GetContentRegionAvail and r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX then
    local room=r.ImGui_GetContentRegionAvail(ctx)
    if room>width then r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+room-width) end
  end
end
-- A search block expanded by the synonym dictionary (Settings > Thesaurus):
-- returns the 1-based synonym set number and the other terms, else nil.
local function synonym_info(state,b)
  if b.kind~='search' or type(b.alternatives)~='table' or #b.alternatives<2 then return nil end
  local profiles=state.layout_profiles
  if not profiles or profiles.thesaurus_enabled==false then return nil end
  local Thesaurus=require('database.search.thesaurus')
  local word=tostring(b.text or ''):lower():match('^%s*(.-)%s*$')
  for index,group in ipairs(Thesaurus.ensure(profiles)) do
    local terms=type(group)=='table' and (group.terms or group) or {}
    for _,term in ipairs(terms) do
      if tostring(term):lower():match('^%s*(.-)%s*$')==word then
        local others={}
        for _,alt in ipairs(b.alternatives) do if alt~=word then others[#others+1]=alt end end
        return index,others
      end
    end
  end
  return nil
end
M.synonym_info=synonym_info
local function chip_text(state,b)
  if b.kind=='search' then
    local set=synonym_info(state,b)
    if set then return ('Synonym %d: '):format(set),tostring(b.text or '') end
    return 'Search: ',tostring(b.text or '')
  end
  if b.kind=='current_project' or b.kind=='project' then
    return 'Current Project: ',b.project_status=='missing' and 'Missing' or (b.project_status=='unused' and 'Unused' or 'All Media')
  end
  if b.kind=='folder' then
    if b.unreal_only then return 'Unreal: ',b.label or 'All Assets' end
    local folder=tostring(b.path or '')
    local label=b.project_external and 'External Sources' or
      (folder:match('[^/\\]+$') or folder)
    return b.project_only and 'Project Folder: ' or 'Folder: ',
      Aliases.get(state.folder_aliases,folder,label)
  end
  if b.kind=='collection' then
    local col=require('ui.panels.left.collections_store').get(state,b.collection_id)
    return 'Collection: ',col and col.name or '(missing collection)'
  end
  if b.kind=='metadata' then
    -- UCS metadata blocks should show which field they constrain, instead
    -- of three visually indistinguishable 'Metadata:' labels.
    local names={
      ['IXML:USER:CATID']='CatID',
      ['IXML:USER:CATEGORY']='Category',
      ['IXML:USER:SUBCATEGORY']='SubCategory',
    }
    local label=b.source=='user' and names[b.key] or nil
    return (label and (label..': ') or 'Metadata: '),tostring(b.value or '')
  end
  return '',tostring(b.text or '')
end
local function pill_width(ctx,state,b)
  local r=reaper
  local prefix,value=chip_text(state,b)
  if #value>52 then value=value:sub(1,49)..'...' end
  local text_width=(r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,prefix..value)) or (#prefix+#value)*8
  -- 9px padding at each end; the explicit X/tail button is gone.
  return math.ceil(text_width)+9+3+37+3+24+9
end
local function draw_pill(ctx,state,model,index,b)
  local r=reaper
  local prefix,value=chip_text(state,b)
  if #value>52 then value=value:sub(1,49)..'...' end
  local p=Palette.get(state)
  local source=colors[b.kind] or colors.search
  local palette={Palette.mix(p.surface,source[1],p.light and .21 or .79),
    Palette.mix(p.text,source[2],p.light and .12 or .50)}
  local text_width=(r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,prefix..value)) or (#prefix+#value)*8
  local prefix_width=(r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,prefix)) or #prefix*8
  local height=math.max(24,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx)) or 24)
  local op_width,lock_width,gap=37,24,3
  local width=pill_width(ctx,state,b)
  local x,y=r.ImGui_GetCursorScreenPos(ctx)
  local op_x=x+9+text_width+gap
  local lock_x=op_x+op_width+gap
  local unique=tostring(b.id or index)
  local op=b.op or (b.kind=='folder' and 'or' or 'and')
  local function ctrl_held()
    local mods=type(r.ImGui_GetKeyMods)=='function' and r.ImGui_GetKeyMods(ctx) or 0
    return type(r.ImGui_Mod_Ctrl)=='function' and (mods & r.ImGui_Mod_Ctrl())~=0
  end
  -- A single capsule background sits behind the label and the two controls.
  -- Do not register an overlapping full-width button: ImGui can otherwise
  -- give the background mouse ownership and block AND/OR or Lock. Instead,
  -- the disjoint unobstructed areas are delete targets and they all share
  -- ONE full-width hover background. No explicit X is drawn or reserved.
  local hover_capsule=false
  local mx,my
  if type(r.ImGui_GetMousePos)=='function' then
    mx,my=r.ImGui_GetMousePos(ctx)
  end
  if type(r.ImGui_IsMouseHoveringRect)=='function' then
    hover_capsule=r.ImGui_IsMouseHoveringRect(ctx,x,y,x+width,y+height,true)==true
  elseif type(mx)=='number' and type(my)=='number' then
    hover_capsule=mx>=x and mx<x+width and my>=y and my<y+height
  end
  local over_operator=type(mx)=='number' and mx>=op_x and mx<op_x+op_width
  local over_lock=type(mx)=='number' and mx>=lock_x and mx<lock_x+lock_width
  local delete_hover=hover_capsule and not over_operator and not over_lock
  local dl=r.ImGui_GetWindowDrawList and r.ImGui_GetWindowDrawList(ctx)
  if r.ImGui_BeginGroup then r.ImGui_BeginGroup(ctx) end
  if dl and r.ImGui_DrawList_AddRectFilled then
    r.ImGui_DrawList_AddRectFilled(dl,x,y,x+width,y+height,
      delete_hover and Palette.mix(palette[1],p.accent,.19) or palette[1],height/2)
  end
  local ytext=y+math.max(0,(height-((r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx)) or 16))*.5)
  local function borderless()
    local count=0
    if r.ImGui_PushStyleColor and r.ImGui_Col_Button then
      for _,pair in ipairs({{'ImGui_Col_Button',0x00000000},{'ImGui_Col_ButtonHovered',Palette.mix(palette[1],p.accent,.18)},{'ImGui_Col_ButtonActive',Palette.mix(palette[1],p.accent,.33)}}) do
        if type(r[pair[1]])=='function' then r.ImGui_PushStyleColor(ctx,r[pair[1]](),pair[2]);count=count+1 end
      end
    end
    return count
  end
  -- The text and both narrow gaps are click-through surfaces of the
  -- background remove action. The lock/operator remain independent buttons.
  r.ImGui_SetCursorScreenPos(ctx,x,y)
  local remove_body=r.ImGui_InvisibleButton(ctx,'##del_body_'..unique,op_x-x,height)
  if b.kind=='search' and r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
    local set,others=synonym_info(state,b)
    if set then
      local T=require('ui.i18n').T
      r.ImGui_SetTooltip(ctx,T('Synonym Set %d: %s'):format(set,table.concat(b.alternatives,', ')))
    end
  end
  if dl and r.ImGui_DrawList_AddText then
    r.ImGui_DrawList_AddText(dl,x+9,ytext,p.pill_prefix,prefix)
    r.ImGui_DrawList_AddText(dl,x+9+prefix_width,ytext,palette[2],value)
  end
  r.ImGui_SetCursorScreenPos(ctx,op_x,y)
  local pushed=borderless()
  if r.ImGui_Button(ctx,(({['and']='AND',['or']='OR',['not']='−'})[op] or 'AND')..'##op_block_'..unique,op_width,height) then
    local _,err=Chips.cycle(state,model,index,ctrl_held());state.notice=err
  end
  r.ImGui_SetCursorScreenPos(ctx,op_x+op_width,y)
  local remove_gap=r.ImGui_InvisibleButton(ctx,'##del_op_gap_'..unique,gap,height)
  r.ImGui_SetCursorScreenPos(ctx,lock_x,y)
  local locked=b.locked==true
  local lock_icon=locked and '🔒' or '🔓'
  if Icons.button(ctx,state,'lock_block_'..unique,locked and 'lock_on' or 'lock_off',lock_icon,lock_width,height,{size=math.max(8,math.min(14,height-6))}) then
    local _,err=Chips.toggle_lock(state,model,index,ctrl_held());state.notice=err
  end
  r.ImGui_SetCursorScreenPos(ctx,lock_x+lock_width,y)
  local remove_tail=r.ImGui_InvisibleButton(ctx,'##del_tail_'..unique,
    math.max(1,width-(lock_x+lock_width-x)),height)
  if remove_body or remove_gap or remove_tail then
    local _,err=Chips.remove(state,model,index,ctrl_held());state.notice=err
  end
  if pushed>0 then r.ImGui_PopStyleColor(ctx,pushed) end
  -- Restore the bounding item to the FULL capsule, not the tiny X button;
  -- otherwise SameLine() uses the wrong origin and each pill adds left padding.
  r.ImGui_SetCursorScreenPos(ctx,x,y)
  if r.ImGui_Dummy then r.ImGui_Dummy(ctx,width,height) end
  if r.ImGui_EndGroup then r.ImGui_EndGroup(ctx) end
end
-- Pixel-aware UTF-8 ellipsis. Never slice the middle of a multibyte char.
function M.ellipsize_progress_text(ctx,text,width)
  local r=reaper
  text=tostring(text or '')
  width=math.max(0,tonumber(width) or 0)
  local function px(value)
    if r and type(r.ImGui_CalcTextSize)=='function' then
      local x=r.ImGui_CalcTextSize(ctx,value)
      if type(x)=='number' then return x end
    end
    return #value*7
  end
  if px(text)<=width then return text end
  local suffix='...'
  local max_w=math.max(0,width-px(suffix))
  if max_w<=0 then return suffix end
  local last=0
  if utf8 and utf8.codes then
    for pos,cp in utf8.codes(text) do
      local ending=pos+#utf8.char(cp)-1
      if px(text:sub(1,ending))>max_w then break end
      last=ending
    end
  else
    for pos=1,#text do
      if px(text:sub(1,pos))>max_w then break end
      last=pos
    end
  end
  return text:sub(1,last)..suffix
end

-- Frameless icon button: assets/icons/Icon_Window_Maximize.png (arrows out),
-- or Icon_Window_Restore.png (arrows in) while maximized. Without the file, the drawn
-- resolution-independent window glyph (no font glyph needed on any DPI).
local function maximize_button(ctx,state,height)
  local r=reaper
  local w=35
  local clicked=Icons.icon_button(ctx,state,'##browser_maximize',
    state.maximized and 'window_restore' or 'window_maximize',w,height,{
    size=math.floor(height*0.72), -- glyph margins: reads the same size as the close ×
    fallback=function(dl,x,y,bw,bh,color)
      if not (r.ImGui_DrawList_AddRect and r.ImGui_DrawList_AddLine) then return end
      local cx,cy=x+bw*.5,y+bh*.5
      if state.maximized then
        -- Two overlapping rectangles: Restore.
        r.ImGui_DrawList_AddRect(dl,cx-5,cy-4,cx+8,cy+6,color,0,0,1.5)
        r.ImGui_DrawList_AddRect(dl,cx-8,cy-1,cx+5,cy+9,color,0,0,1.5)
        r.ImGui_DrawList_AddLine(dl,cx-8,cy+1,cx+5,cy+1,color,1.5)
      else
        r.ImGui_DrawList_AddRect(dl,cx-8,cy-7,cx+8,cy+7,color,0,0,1.5)
        r.ImGui_DrawList_AddLine(dl,cx-8,cy-4,cx+8,cy-4,color,1.5)
      end
    end})
  if clicked then state.request_maximize_toggle=true end
end

-- 50124 is REAPER's native Media Explorer show/hide command. Never toggle
-- it OFF if the explorer is already visible, and only close this browser
-- after the REAPER command was dispatched.
function M.open_media_explorer(state,r)
  r=r or reaper
  if type(r.Main_OnCommand)~='function' then
    state.notice='The REAPER file browser action is unavailable.'
    return false
  end
  local already_open=type(r.GetToggleCommandState)=='function' and r.GetToggleCommandState(50124)==1
  if not already_open then
    local ok,err=pcall(r.Main_OnCommand,50124,0)
    if not ok then state.notice='Could not open the REAPER file browser: '..tostring(err);return false end
  end
  state.open=false
  return true
end

-- Topbar result text is centered over the whole available width, independent
-- of the close button at the right edge. Keep the user's dismiss-only notice.
local function result_parts(message)
  local lower=tostring(message or ''):lower()
  if lower:match('^rescan%s+fail') then
    return 'Rescan Failed',tostring(message):gsub('^[Rr][Ee][Ss][Cc][Aa][Nn]%s+[Ff][Aa][Ii][Ll][Ee]?[Dd]?', '',1)
  elseif lower:match('^rescan%s+complet') then
    return 'Rescan Complete',tostring(message):gsub('^[Rr][Ee][Ss][Cc][Aa][Nn]%s+[Cc][Oo][Mm][Pp][Ll][Ee][Tt][Ee][Dd]?', '',1)
  end
  return '',tostring(message or '')
end
M.result_parts=result_parts
function M.draw_job_result_notice(ctx,state)
  local r=reaper
  local message=state.topbar_completed_notice
  if type(message)~='string' or message=='' then return end
  local w=tonumber(r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx)) or 600
  local x=tonumber(r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx)) or 0
  local y=tonumber(r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)) or 0
  local row_h=30
  local btn_h=24
  local font_h=tonumber(r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx)) or 16
  local max_text_w=math.max(24,w-82)
  local prefix,tail=result_parts(message)
  local function width(v)
    if type(r.ImGui_CalcTextSize)=='function' then
      return tonumber((r.ImGui_CalcTextSize(ctx,v))) or 0
    end
    return #v*7
  end
  if width(prefix)>max_text_w then prefix=M.ellipsize_progress_text(ctx,prefix,max_text_w) end
  local prefix_w=width(prefix)
  local suffix=M.ellipsize_progress_text(ctx,tail,math.max(0,max_text_w-prefix_w))
  if max_text_w-prefix_w<12 then suffix='' end
  local text_w=prefix_w+width(suffix)
  local text_y=y+math.floor((row_h-font_h)*0.5)
  if type(r.ImGui_SetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,x+math.max(0,(w-text_w)*.5))
  end
  if type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,text_y)
  end
  if prefix~='' then
    local theme=state.theme
    local accent=theme and type(theme.PushText)=='function' and type(theme.PopText)=='function'
    if accent then theme.PushText(ctx,'accent') end
    r.ImGui_Text(ctx,prefix)
    if accent then theme.PopText(ctx) end
    if suffix~='' then
      r.ImGui_SameLine(ctx,0,0)
      if type(r.ImGui_SetCursorPosX)=='function' then
        r.ImGui_SetCursorPosX(ctx,x+math.max(0,(w-text_w)*.5)+prefix_w)
      end
      if type(r.ImGui_SetCursorPosY)=='function' then
        r.ImGui_SetCursorPosY(ctx,text_y)
      end
      r.ImGui_Text(ctx,suffix)
    end
  else
    r.ImGui_Text(ctx,suffix)
  end
  if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
     and type(r.ImGui_SetTooltip)=='function' then r.ImGui_SetTooltip(ctx,message) end
  if type(r.ImGui_SameLine)=='function' then r.ImGui_SameLine(ctx,0,0) end
  if type(r.ImGui_SetCursorPosX)=='function' then
    r.ImGui_SetCursorPosX(ctx,x+math.max(0,w-30))
  end
  if type(r.ImGui_SetCursorPosY)=='function' then
    r.ImGui_SetCursorPosY(ctx,y+math.floor((row_h-btn_h)*0.5))
  end
  if r.ImGui_Button(ctx,'×##jkk_dismiss_job_result',30,btn_h) then
    JobResult.dismiss(state)
  end
  if type(r.ImGui_SetCursorPosY)=='function' then r.ImGui_SetCursorPosY(ctx,y+row_h) end
  r.ImGui_Separator(ctx)
end
-- Only the CUSTOM browser header may toggle maximize on double-click.
-- The four action buttons are deliberately excluded: a double click on a
-- button must never also resize the window. Do not use a wide InvisibleButton
-- here: it would steal mouse input from the header's existing controls.
local function item_rect(ctx)
  local r=reaper
  if type(r.ImGui_GetItemRectMin)~='function' or
     type(r.ImGui_GetItemRectMax)~='function' then return nil end
  local x1,y1=r.ImGui_GetItemRectMin(ctx)
  local x2,y2=r.ImGui_GetItemRectMax(ctx)
  if type(x1)=='number' and type(y1)=='number' and
     type(x2)=='number' and type(y2)=='number' and
     x2>x1 and y2>y1 then
    return {x1=x1,y1=y1,x2=x2,y2=y2}
  end
end

local function inside(rect,x,y)
  return rect and x>=rect.x1 and x<rect.x2 and
    y>=rect.y1 and y<rect.y2
end

-- Pure hit test, exposed for regression tests. Header boundaries are in
-- SCREEN coordinates, not local cursor coordinates (multi-monitor safe).
function M.header_double_click_hit(x,y,header,buttons)
  if type(x)~='number' or type(y)~='number' or
     not inside(header,x,y) then return false end
  for _,button in ipairs(buttons or {}) do
    if inside(button,x,y) then return false end
  end
  return true
end

local function header_double_clicked(ctx)
  local r=reaper
  return type(r.ImGui_IsMouseDoubleClicked)=='function' and
    r.ImGui_IsMouseDoubleClicked(ctx,0) and
    (type(r.ImGui_IsWindowHovered)~='function' or r.ImGui_IsWindowHovered(ctx)) and
    type(r.ImGui_GetMousePos)=='function' and
    type(r.ImGui_GetItemRectMin)=='function' and
    type(r.ImGui_GetItemRectMax)=='function' and
    type(r.ImGui_GetCursorScreenPos)=='function'
end

-- The custom window title and its Open/Settings/Maximize/Close controls
-- are always drawn across the entire ROOT width. Never put them inside
-- the center-only child that accommodates raised side panels.
function M.draw_title(ctx,model,state)
  local r=reaper
  -- Evaluate before any button can open a popup on this frame.
  local check_header=header_double_clicked(ctx)
  -- Right-click on the header (not on its buttons): Dock / Undock menu.
  local header_right_clicked=type(r.ImGui_IsMouseClicked)=='function' and r.ImGui_IsMouseClicked(ctx,1)
    and (type(r.ImGui_IsWindowHovered)~='function' or r.ImGui_IsWindowHovered(ctx))
  if header_right_clicked then check_header=true end
  local header_start_x,header_start_y
  local header_width=0
  local header_buttons={}
  if check_header then
    header_start_x,header_start_y=r.ImGui_GetCursorScreenPos(ctx)
    header_width=r.ImGui_GetContentRegionAvail(ctx)
  end
  local function exclude_header_button()
    if check_header then
      local rect=item_rect(ctx)
      if rect then header_buttons[#header_buttons+1]=rect
      else check_header=false end -- without the exclusion rect, fail closed
    end
  end
  Chips.ensure(state,model)
  -- The app icon is centered in a frame-height row; center the title texts
  -- in the same row (Text alone would sit at the top of it). The row keeps
  -- its top y, so the right-hand buttons stay where they were.
  local title_y=type(r.ImGui_GetCursorPosY)=='function' and r.ImGui_GetCursorPosY(ctx) or nil
  local title_pad=0
  do
    local frame_h=type(r.ImGui_GetFrameHeight)=='function' and r.ImGui_GetFrameHeight(ctx) or 0
    local line_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or frame_h
    title_pad=math.max(0,math.floor((frame_h-line_h)/2+0.5))
  end
  local function center_title_text()
    if title_y and title_pad>0 and type(r.ImGui_SetCursorPosY)=='function' then
      r.ImGui_SetCursorPosY(ctx,title_y+title_pad)
    end
  end
  local title_accent=state.theme and state.theme.GetColor('accent')
  local icon_drawn=chrome and chrome.icon and
    chrome.icon(ctx,'mediabrowser',17,title_accent or 0xFFFFFFFF)
  if not icon_drawn and title_pad>0 and type(r.ImGui_Dummy)=='function' then
    -- No icon: a zero-width row anchor keeps the row's top y for SameLine.
    r.ImGui_Dummy(ctx,0,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx)) or 0)
    r.ImGui_SameLine(ctx,0,0)
  end
  center_title_text()
  if state.theme and state.theme.PushText then state.theme.PushText(ctx,'accent') end
  if chrome and chrome.title then
    chrome.title(ctx,'JKK MEDIA BROWSER','mediabrowser',r.ImGui_GetContentRegionAvail(ctx),title_accent)
  else
    r.ImGui_Text(ctx,'JKK MEDIA BROWSER')
  end
  if state.theme and state.theme.PopText then state.theme.PopText(ctx) end
  r.ImGui_SameLine(ctx,0,9)
  center_title_text()
  r.ImGui_TextDisabled(ctx,model:get_database_label())
  local summary=model:get_summary()
  local stats=string.format('%d files  |  %d results  |  %.2f ms',summary.item_count,summary.result_count,summary.search_ms)
  -- Narrow (responsive) layout: no stats text and no Media Explorer button,
  -- so Settings / Maximize / Close always fit.
  local narrow_title=state._narrow_ui==true
  local explorer_w,settings_w,max_w,close_w=161,87,35,35
  local layout_w=32+6 -- Navigation Layout menu button (+ gap)
  if narrow_title then explorer_w=0;stats='' end
  if state.docked then max_w=-6 end -- no Maximize button (and its 6px gap)
  local buttons_w=explorer_w+settings_w+max_w+close_w+layout_w+(narrow_title and 12 or 18)
  local stats_w=narrow_title and 0 or (r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,stats) or #stats*7)+6
  if r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx)>stats_w+buttons_w+8 then
    r.ImGui_SameLine(ctx,0,6)
    right_align(ctx,stats_w+buttons_w)
  else
    -- A long database title may consume the header row. The native title
    -- bar is gone, so NEVER hide the only visible close control: place the
    -- complete button group on the following line instead.
    right_align(ctx,stats_w+buttons_w)
  end
    local row_y=r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)
    local row_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24
    local font_h=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
    if row_y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,row_y+math.max(0,(row_h-font_h)/2)) end
    if not narrow_title then
      r.ImGui_TextDisabled(ctx,stats)
      if row_y and r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,row_y) end
      r.ImGui_SameLine(ctx,0,6)
      if r.ImGui_Button(ctx,'Open REAPER Browser##open_reaper_explorer',explorer_w,row_h) then
        M.open_media_explorer(state,r)
      end
      exclude_header_button()
      r.ImGui_SameLine(ctx,0,6)
    elseif row_y and r.ImGui_SetCursorPosY then
      r.ImGui_SetCursorPosY(ctx,row_y)
    end
    local styled=state.theme and type(state.theme.PushButton)=='function'
      and pcall(state.theme.PushButton,ctx,'important')
    if r.ImGui_Button(ctx,'Settings##browser_settings',settings_w,row_h) then
      state.settings_window_open=not state.settings_window_open
    end
    exclude_header_button()
    if styled then pcall(state.theme.PopButton,ctx) end
    -- Navigation Layout (Side / Top / Auto) menu, right of Settings.
    r.ImGui_SameLine(ctx,0,6)
    require('ui.navigation.top_panel').draw_layout_button(ctx,state,row_h)
    exclude_header_button()
    if not state.docked then
      -- A docked browser is sized by its REAPER docker: no Maximize button.
      r.ImGui_SameLine(ctx,0,6)
      maximize_button(ctx,state,row_h)
      exclude_header_button()
    end
    r.ImGui_SameLine(ctx,0,6)
    -- Close: frameless icon button (assets/icons/Icon_Window_Close.png).
    -- Without the file: the shared JKK close control as before, or a drawn ×.
    local shared_close=chrome and type(chrome.close_button)=='function'
    local close_pressed
    if shared_close then
      close_pressed=chrome.close_button(ctx,'##browser_close',close_w,row_h)
    else
      close_pressed=Icons.icon_button(ctx,state,'##browser_close','window_close',close_w,row_h,{
        fallback=function(dl,x,y,bw,bh,color)
          if not r.ImGui_DrawList_AddLine then return end
          local cx,cy=x+bw*.5,y+bh*.5
          r.ImGui_DrawList_AddLine(dl,cx-6,cy-6,cx+6,cy+6,color,1.7)
          r.ImGui_DrawList_AddLine(dl,cx+6,cy-6,cx-6,cy+6,color,1.7)
        end})
    end
    if close_pressed then state.open=false end
    local close_rect=check_header and item_rect(ctx) or nil
    exclude_header_button()
    if check_header and close_rect and type(header_width)=='number' and header_width>0 then
      local mouse_x,mouse_y=r.ImGui_GetMousePos(ctx)
      local header={x1=header_start_x,y1=header_start_y,
        x2=math.min(header_start_x+header_width,close_rect.x2),
        y2=math.max(header_start_y+row_h,close_rect.y2)}
      if M.header_double_click_hit(mouse_x,mouse_y,header,header_buttons) then
        if header_right_clicked then
          r.ImGui_OpenPopup(ctx,'##jkk_browser_dock_menu')
        elseif not state.docked then
          -- Same path as the dedicated Maximize button; the actual geometry
          -- change happens in ui/app.lua after TopBar.draw has returned.
          state.request_maximize_toggle=true
        end
      end
    end
    -- Dock / Undock (applied in ui/app.lua right before the next Begin).
    if type(r.ImGui_BeginPopup)=='function' and r.ImGui_BeginPopup(ctx,'##jkk_browser_dock_menu') then
      if state.docked then
        if r.ImGui_Selectable(ctx,'Undock (floating window)') then state.request_dock=0 end
      else
        if r.ImGui_Selectable(ctx,'Dock in REAPER docker') then state.request_dock=-1 end
      end
      r.ImGui_EndPopup(ctx)
    end
  r.ImGui_Separator(ctx)
end

-- The separator ABOVE a top job strip already adds ItemSpacing.y, the one
-- below adds none: lift the strip's contents by half that spacing so the
-- empty space above and below the text / bar / buttons is equal.
function M.strip_lift(ctx)
  local r=reaper
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local ok,_,sy=pcall(r.ImGui_GetStyleVar,ctx,r.ImGui_StyleVar_ItemSpacing())
    if ok and tonumber(sy) then return math.floor(tonumber(sy)*0.5+0.5) end
  end
  return 2
end

-- Sound Character analysis progress, in the same top strip position and
-- layout as DB rescan / cache build: text | progress | Pause-Resume | Cancel.
-- Shown while analysis runs, or while a paused queue still has files.
function M.draw_analysis_strip(ctx,model,state)
  local r=reaper
  local svc=model and model._sound_character
  if not svc or type(svc.progress_info)~='function' then return false end
  local info=svc:progress_info()
  if not info or (not info.running and not info.capturing and info.remaining<=0) then return false end
  local avail=tonumber(r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx)) or 600
  local start_x=tonumber(r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx)) or 0
  local start_y=tonumber(r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)) or 0
  local total_w=math.min(820,math.max(290,avail))
  local gap,button_w=8,76
  local progress_w=math.min(190,math.max(78,total_w*.28))
  local label_w=math.max(55,total_w-progress_w-button_w*2-gap*3)
  local x=start_x+math.max(0,(avail-total_w)*.5)
  local strip_h,btn_h,bar_h=30,24,18
  local lift=M.strip_lift(ctx)
  local text_h=tonumber(r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx)) or 16
  -- Queue state (formerly in the Analyze window): analyzed / queued / failed /
  -- unsupported, then why analysis is waiting, if it is.
  local title
  local names={matched='All matches',displayed='Displayed',library='Library',folder='Folder',selected='Selected'}
  local scope=names[info.scope] or 'Sound Character'
  local total=info.capturing and info.target or info.done+info.remaining
  local analyzed=math.min(total or 0,info.done+(info.in_flight or 0))
  if info.running and info.capturing then
    title=string.format('%s · %d / %d read · %d analyzed',scope,info.captured or 0,info.target or 0,info.done)
  else
    title=string.format('%s · %d / %d analyzed  |  %d queued',scope,analyzed,total,info.queued or info.remaining)
    if not info.running then title='Paused - '..title end
  end
  if (info.errors or 0)>0 then title=title..string.format('  |  %d failed',info.errors) end
  if (info.unsupported or 0)>0 then title=title..string.format('  |  %d unsupported',info.unsupported) end
  if info.running and info.waiting then title=title..'  (waiting: '..tostring(info.waiting)..')' end
  title=M.ellipsize_progress_text(ctx,title,label_w-5)
  if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x) end
  if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-text_h)*0.5)) end
  r.ImGui_Text(ctx,title)
  r.ImGui_SameLine(ctx,0,0)
  if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x+label_w+gap) end
  if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-bar_h)*0.5)) end
  local fraction=analyzed/math.max(1,total or 0)
  local overlay=string.format('%d%%',math.floor(fraction*100))
  if type(r.ImGui_ProgressBar)=='function' then r.ImGui_ProgressBar(ctx,fraction,progress_w,bar_h,overlay)
  else r.ImGui_Text(ctx,overlay) end
  r.ImGui_SameLine(ctx,0,0)
  if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x+label_w+gap+progress_w+gap) end
  if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-btn_h)*0.5)) end
  if r.ImGui_Button(ctx,(info.running and 'Pause' or 'Resume')..'##sound_character_pause_top',button_w,btn_h) then
    if info.running then svc:pause_analysis() else svc.running=true end
    svc.counts_at=nil
  end
  r.ImGui_SameLine(ctx,0,0)
  if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x+label_w+gap+progress_w+gap+button_w+gap) end
  if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-btn_h)*0.5)) end
  if r.ImGui_Button(ctx,'Cancel##sound_character_cancel_top',button_w,btn_h) then svc:cancel_queue() end
  if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y+strip_h) end
  r.ImGui_Separator(ctx)
  return true
end

-- This section alone yields width to left/right panels when raised. Keeping
-- its rendering separate does not alter any search, filter or path actions.
function M.draw_controls(ctx,model,state)
  local r=reaper
  -- Fixed 3-column progress strip. Text can change every frame, but neither
  -- the progress bar nor Cancel ever shifts with its measured width.
  -- Using the ImGui cursor layout (rather than an extra child window) also
  -- keeps the strip vertically centered without changing theme child BG.
  local task=state.db_update_task
  local scan=state.db_edit_rescan_task
  local applying=scan and scan.sqlite_apply
  local path_edit=state.db_edit_path_task
  local queue=state.db_edit_cache_queue
  local reload=state.db_index_reload_task or state.db_edit_pending_auto_reload
  local task_active=not not (task or scan or path_edit or queue or reload)
  local work=model.result_work_status and model:result_work_status()
  local sorting=work and work.state=='running' and work.kind=='sort'
  local result_title=(sorting or state.result_busy_label=='Sorting...') and 'Sorting...' or nil
  JobResult.observe(state,task_active)
  if task_active or result_title then
    local avail=tonumber(r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx)) or 600
    local start_x=tonumber(r.ImGui_GetCursorPosX and r.ImGui_GetCursorPosX(ctx)) or 0
    local start_y=tonumber(r.ImGui_GetCursorPosY and r.ImGui_GetCursorPosY(ctx)) or 0
    local total_w=math.min(636,math.max(210,avail))
    local gap=8
    local cancel_w=76
    local progress_w=math.min(190,math.max(78,total_w*.32))
    local label_w=math.max(55,total_w-progress_w-cancel_w-2*gap)
    local x=start_x+math.max(0,(avail-total_w)*.5)

    -- 위쪽 Separator가 이미 ItemSpacing.y만큼 여백을 주었으므로,
    -- 스트립 전체 높이를 30px로 고정하고 위/아래 여백을 대칭으로 맞춤
    local strip_h=30
    local lift=M.strip_lift(ctx)
    local btn_h=24
    local bar_h=18
    local text_h=tonumber(r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx)) or 16

    local title=task and (DatabaseUpdate.status(task) or 'Building...')
      or applying and (applying.i>applying.total and T('Finalizing scan results...') or T('Applying scan results...'))
      or scan and Editor.status(scan)
      or path_edit and ('Updating DB source path ('..tostring(path_edit.stage or 'working')..')...')
       or queue and (queue.paths and string.format('Preparing caches: %d / %d',
         math.min(#queue.paths,queue.index-1),#queue.paths)
         or string.format('Preparing caches: %d files',#queue.entries))
      or (reload and (type(reload)=='table' and reload.status or 'Updating search index...'))
      or result_title
    local visible_title=M.ellipsize_progress_text(ctx,title,label_w-5)
    local can_show_title=title and title~=visible_title and r.ImGui_IsItemHovered

    -- 1. 텍스트: strip_h 기준 완전 세로 중앙
    if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x) end
    if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-text_h)*0.5)) end
    r.ImGui_Text(ctx,visible_title)
    local title_hovered=can_show_title and r.ImGui_IsItemHovered(ctx)

    -- 2. 프로그레스 바: strip_h 기준 완전 세로 중앙
    r.ImGui_SameLine(ctx,0,0)
    if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x+label_w+gap) end
    if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-bar_h)*0.5)) end
    local fraction=task and DatabaseUpdate.progress(task)
      or applying and math.min(.99,(applying.i-1)/math.max(1,applying.total))
      or scan and Editor.progress(scan)
      or path_edit and ((path_edit.stage=='committing') and .98
        or .90*math.min(1,(path_edit.source and path_edit.source:seek() or path_edit.source_bytes or 0)
          /math.max(1,path_edit.source_bytes or 1)))
       or queue and queue.paths and .98*math.min(1,(queue.index-1)/math.max(1,#queue.paths))
      or 0
     local overlay=(queue and not queue.paths) and 'Reading...'
       or (not task and not scan and not queue and not path_edit) and 'Working...'
      or string.format('~%d%%',math.floor(fraction*100))
    if task then overlay=string.format('%d%%',math.floor(fraction*100)) end
    if applying then overlay=string.format('%d / %d',applying.i-1,applying.total) end
    if type(r.ImGui_ProgressBar)=='function' then
      r.ImGui_ProgressBar(ctx,fraction,progress_w,bar_h,overlay)
    else
      r.ImGui_Text(ctx,overlay)
    end
    if can_show_title and (title_hovered or r.ImGui_IsItemHovered(ctx)) then
      if r.ImGui_BeginTooltip and r.ImGui_EndTooltip and r.ImGui_PushTextWrapPos
        and r.ImGui_PopTextWrapPos then
        if r.ImGui_BeginTooltip(ctx) then
          r.ImGui_PushTextWrapPos(ctx,r.ImGui_GetCursorPosX(ctx)+text_h*30)
          r.ImGui_Text(ctx,title)
          r.ImGui_PopTextWrapPos(ctx)
          r.ImGui_EndTooltip(ctx)
        end
      elseif r.ImGui_SetTooltip then
        r.ImGui_SetTooltip(ctx,title)
      end
    end

    -- 3. Cancel 버튼: strip_h 기준 완전 세로 중앙
    r.ImGui_SameLine(ctx,0,0)
    if r.ImGui_SetCursorPosX then r.ImGui_SetCursorPosX(ctx,x+label_w+gap+progress_w+gap) end
    if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y-lift+math.floor((strip_h-btn_h)*0.5)) end
    local can_cancel=task_active and not applying and (task or scan or queue or path_edit)
      or (not task_active and sorting and model.cancel_result_work)
    local disabled=not can_cancel and r.ImGui_BeginDisabled and r.ImGui_EndDisabled
    if disabled then r.ImGui_BeginDisabled(ctx,true) end
    if r.ImGui_Button(ctx,'Cancel##cancel_job_top',cancel_w,btn_h) and can_cancel then
      if task_active then
        if scan or queue or path_edit then
          DBManager.cancel_pending(state)
          state.db_edit_pending_auto_reload=nil
          state.db_edit_report='Scan / cache preparation cancelled.'
        end
        if task then DatabaseUpdate.cancel(state) end
      else
        model:cancel_result_work()
      end
    end
    if disabled then r.ImGui_EndDisabled(ctx) end
    -- 불필요한 +5 여백을 없애 위/아래 여백을 대칭으로 고정
    if r.ImGui_SetCursorPosY then r.ImGui_SetCursorPosY(ctx,start_y+strip_h) end
    r.ImGui_Separator(ctx)
  else
    -- DB jobs own the strip; Sound Character analysis shows here otherwise.
    M.draw_analysis_strip(ctx,model,state)
  end
  -- Completion notices are independent from the Edit & Rescan drawer and
  -- are NEVER dismissed by elapsed time or by closing another window.
  if not task_active and type(state.topbar_completed_notice)=='string'
      and state.topbar_completed_notice~='' then
    M.draw_job_result_notice(ctx,state)
  end
  local h=34
  local search_gap=4
  local search_row_bottom
  if r.ImGui_GetCursorScreenPos and r.ImGui_SetCursorScreenPos then
    local x,y=r.ImGui_GetCursorScreenPos(ctx)
    local _,previous_bottom
    if r.ImGui_GetItemRectMax then _,previous_bottom=r.ImGui_GetItemRectMax(ctx) end
    local current_gap=previous_bottom and y-previous_bottom or 0
    if current_gap>=0 and current_gap<=12 then
      search_gap=math.max(search_gap,current_gap)
      r.ImGui_SetCursorScreenPos(ctx,x,y+search_gap-current_gap)
    else
      r.ImGui_SetCursorScreenPos(ctx,x,y+search_gap)
    end
    local _,row_y=r.ImGui_GetCursorScreenPos(ctx)
    search_row_bottom=row_y+h
  end
  -- Same 43x34 button geometry as Lock. The search suggestion overlay is
  -- non-modal, so it should not disable these navigation controls.
  local blocked=Shortcuts.blocked(ctx,state,true)
  local function history_button(id,icon,fallback,can_go,action)
    local disabled=blocked or not can_go
    if disabled and type(r.ImGui_BeginDisabled)=='function' then r.ImGui_BeginDisabled(ctx,true) end
    local clicked=Icons.button(ctx,state,id,icon,fallback,43,h,{size=16,disabled=disabled})
    if disabled and type(r.ImGui_EndDisabled)=='function' then r.ImGui_EndDisabled(ctx) end
    if clicked and not disabled then
      local _,err=action(state,model)
      if err then state.notice=err end
    end
  end
  -- Narrow (responsive) layout: Back / Forward are dropped; Alt+Left/Right
  -- shortcuts still work.
  local narrow=state._narrow_ui==true
  if not narrow then
    history_button('jkk_search_back','nav_left','◀',SearchNavigation.can_back(state),SearchNavigation.back)
    r.ImGui_SameLine(ctx,0,6)
    history_button('jkk_search_forward','nav_right','▶',SearchNavigation.can_forward(state),SearchNavigation.forward)
    r.ImGui_SameLine(ctx,0,6)
  end
  -- Same Folder: an icon button the size of Lock / AND (text if the icon is missing).
  local same_folder_w=Icons.available(ctx,'same_folder') and 43 or 0
  local same_folder_clicked=Icons.button(ctx,state,'jkk_same_folder','same_folder','Same Folder',same_folder_w,h,{size=18})
  r.ImGui_SameLine(ctx,0,6)
  local lock_on=state.lock_new_filters==true
  -- Locked: closed padlock in the accent color; unlocked: open padlock (shackle
  -- swung aside) in the normal text color, so the two states read apart.
  if Icons.button(ctx,state,'global_lock',lock_on and 'lock_on' or 'lock_off',lock_on and '🔒' or '🔓',43,h,
      {size=18,color=lock_on and (Palette.get(state) or {}).accent or nil}) then
    local enabled=not state.lock_new_filters
    local _,err=Chips.set_global_lock(state,model,enabled)
    state.notice=err
    state.layout_profiles.filter_defaults.lock_new=enabled
    state.save_layout_profiles()
  end
  r.ImGui_SameLine(ctx,0,6)
  local default_op=state.default_filter_op or 'and'
  if r.ImGui_Button(ctx,({['and']='AND',['or']='OR',['not']='−'})[default_op]..'##default_operator',46,h) then
    state.default_filter_op=cycles[default_op]
  end
  -- A header constrained by both raised side panels can be as narrow as
  -- 260px. Put the search input on the next row before computing its width;
  -- otherwise its 160px minimum protrudes into the inspector.
  if r.ImGui_GetContentRegionAvail(ctx)<380 and r.ImGui_NewLine then
    r.ImGui_NewLine(ctx)
  else
    r.ImGui_SameLine(ctx,0,6)
  end
  local available=r.ImGui_GetContentRegionAvail(ctx)
  local csv_gap=6
  local reserved=43*3+6*2+csv_gap
  local compact=available<reserved+160
  local input_w=compact and math.max(160,available-8) or math.max(160,available-reserved)
  if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,input_w) end
  local input_pre_x,input_pre_y=r.ImGui_GetCursorScreenPos(ctx)
  if state.focus_search_first and r.ImGui_SetKeyboardFocusHere then
    r.ImGui_SetKeyboardFocusHere(ctx);state.focus_search_first=false
  end
  local pushed_font=state.theme and state.theme.PushFont and pcall(state.theme.PushFont,ctx,1.32,'input')
  -- JKK Search style: a pill-shaped field with the search icon inside on
  -- the left (FramePadding leaves room for it) and an inline clear button.
  local search_line_h=type(r.ImGui_GetTextLineHeight)=='function' and r.ImGui_GetTextLineHeight(ctx) or 18
  local search_frame_h=search_line_h+14
  local pad=r.ImGui_PushStyleVar and r.ImGui_StyleVar_FramePadding and pcall(r.ImGui_PushStyleVar,ctx,r.ImGui_StyleVar_FramePadding(),search_line_h+18,7)
  local rounded=r.ImGui_PushStyleVar and type(r.ImGui_StyleVar_FrameRounding)=='function'
    and pcall(r.ImGui_PushStyleVar,ctx,r.ImGui_StyleVar_FrameRounding(),search_frame_h*0.5)
  if type(r.ImGui_SetNextItemAllowOverlap)=='function' then r.ImGui_SetNextItemAllowOverlap(ctx) end
  -- Hint stays English in every language (requested): it names the ! and @ syntax.
  local search_hint='Search... (!: UCS, @:folder)'
  local prior=state.query_input or ''
  -- EnterReturnsTrue can defer value changes until Return on older
  -- ReaImGui wrappers. Every typed character MUST reach the suggestion
  -- model immediately (particularly the single-character ! trigger).
  local changed,typed
  local input_flags,input_callback=SearchSuggestions.prepare_input(ctx,state)
  if r.ImGui_InputTextWithHint then
    if input_callback then
      changed,typed=r.ImGui_InputTextWithHint(ctx,'##global_search',search_hint,prior,input_flags,input_callback)
    else changed,typed=r.ImGui_InputTextWithHint(ctx,'##global_search',search_hint,prior) end
  elseif input_callback then
    changed,typed=r.ImGui_InputText(ctx,'##global_search',prior,input_flags,input_callback)
  else changed,typed=r.ImGui_InputText(ctx,'##global_search',prior) end
  state.search_input_active=(type(r.ImGui_IsItemActive)=='function' and r.ImGui_IsItemActive(ctx)) or
    (type(r.ImGui_IsItemFocused)=='function' and r.ImGui_IsItemFocused(ctx)) or false
  local input_x,input_y,max_x,max_y
  if r.ImGui_GetItemRectMin then input_x,input_y=r.ImGui_GetItemRectMin(ctx) end
  if r.ImGui_GetItemRectMax then max_x,max_y=r.ImGui_GetItemRectMax(ctx) end
  -- GetItemRectMin/Max are not available on all ReaImGui builds. Never
  -- disable !UCS just because one of these optional helpers is missing.
  input_x=input_x or input_pre_x
  max_y=max_y or (input_pre_y+math.max(h,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx)) or h))
  if rounded then r.ImGui_PopStyleVar(ctx,1) end
  if pad then r.ImGui_PopStyleVar(ctx,1) end
  -- Search icon inside the field (assets/icons/Icon_Search.png); without the
  -- file a drawn magnifier keeps the same meaning.
  local search_clear_clicked=false
  if type(input_y)=='number' and type(max_y)=='number' and type(r.ImGui_GetWindowDrawList)=='function' then
    local field_h=max_y-input_y
    local icon_size=math.floor(math.min(search_line_h,field_h-8))
    local ix,iy=input_x+12,input_y+(field_h-icon_size)*0.5
    local muted=Palette.mix((Palette.get(state) or {}).text or 0xEEEEEEFF,(Palette.get(state) or {}).surface or 0x202020FF,0.35)
    if not Icons.draw(ctx,state,'search',ix,iy,icon_size,0xA8) then
      local dl=r.ImGui_GetWindowDrawList(ctx)
      local rad=icon_size*0.32
      local cx,cy=ix+rad+1,iy+rad+1
      if type(r.ImGui_DrawList_AddCircle)=='function' then r.ImGui_DrawList_AddCircle(dl,cx,cy,rad,muted,0,1.6) end
      if type(r.ImGui_DrawList_AddLine)=='function' then
        r.ImGui_DrawList_AddLine(dl,cx+rad*0.7,cy+rad*0.7,ix+icon_size-1,iy+icon_size-1,muted,1.8)
      end
    end
    -- Inline clear (×) at the right end of the field while it has text.
    if (typed or prior)~='' and type(max_x)=='number' and type(r.ImGui_SetCursorScreenPos)=='function' then
      -- Inset from the pill's rounded right end so the × does not hug the edge.
      local inset=math.floor(field_h*0.25+0.5)
      r.ImGui_SameLine(ctx,0,0)
      r.ImGui_SetCursorScreenPos(ctx,max_x-field_h-inset,input_y)
      search_clear_clicked=r.ImGui_InvisibleButton(ctx,'##global_search_clear',field_h,field_h)
      local hovered=type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
      local dl=r.ImGui_GetWindowDrawList(ctx)
      local color=hovered and ((Palette.get(state) or {}).text or 0xEEEEEEFF) or muted
      local cx,cy,s=max_x-field_h*0.5-inset,input_y+field_h*0.5,field_h*0.16
      r.ImGui_DrawList_AddLine(dl,cx-s,cy-s,cx+s,cy+s,color,1.6)
      r.ImGui_DrawList_AddLine(dl,cx+s,cy-s,cx-s,cy+s,color,1.6)
    end
  end
  if pushed_font then pcall(state.theme.PopFont,ctx) end
  -- Escape is an UNFOCUS gesture, whether a completion window is open or
  -- the ordinary search field owns keyboard input. InputText may deactivate
  -- itself before returning; remember the previous frame's focus as well.
  local escape_key=type(r.ImGui_IsKeyPressed)=='function'
    and type(r.ImGui_Key_Escape)=='function'
    and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
  local escape_from_input=escape_key and
    (state.search_input_active or state._search_input_was_focused or
      state.search_suggest_kind~=nil)
  state.query_input=escape_from_input and prior or (typed or prior)
  if search_clear_clicked then
    state.query_input=''
    state.focus_search_first=true
  end
  if prior~=state.query_input then
    state.search_suggest_index=0
    if state.search_suggest_suppress_query ~= state.query_input then
      state.search_suggest_dismissed=false
      state._search_popup_closed=true
    end
  end
  state._search_input_just_changed=(prior~=state.query_input)
  state._search_ctx=ctx
  if escape_from_input then
    state._search_input_result_key=nil
    state._search_input_result_repeat=nil
    -- Never let the browser's configurable Escape shortcut close the entire
    -- browser in this frame, or when the user holds Escape down.
    state._search_escape_held=true
    state.search_suggest_dismissed=true
    state.search_suggest_kind=nil
    state.search_suggest_rect=nil
    state.search_suggest_anchor=nil
    state.search_suggest_suppress_query=state.query_input
    state.search_suggest_scroll_to_index=false
    state._search_suggest_keyboard_handled=true
    state._search_suggest_focus_after_escape=nil
    state.focus_search_first=false
    state.search_input_active=false
    state._search_input_was_focused=false
    -- Old ReaImGui builds do not always clear an InputText's keyboard owner
    -- on Escape. Move focus to an invisible, inert 1px sink. Unlike setting
    -- focus on the next Search button, this will not highlight an action.
    if type(r.ImGui_SetKeyboardFocusHere)=='function' and
       type(r.ImGui_InvisibleButton)=='function' then
      if type(r.ImGui_SameLine)=='function' then r.ImGui_SameLine(ctx,0,0) end
      r.ImGui_SetKeyboardFocusHere(ctx,0)
      r.ImGui_InvisibleButton(ctx,'##search_escape_focus_sink',1,1)
    end
  else
    state._search_input_was_focused=state.search_input_active
    state.search_suggest_kind=SearchSuggestions.kind(state,state.query_input,state.search_input_active)
    state.search_suggest_anchor=state.search_suggest_kind and
      {x=input_x,y=max_y,w=input_w,h=310} or nil
    state._search_suggest_keyboard_handled=SearchSuggestions.keyboard(ctx,state)
    -- InputText consumes arrow keys itself. Forward Up/Down to the normal
    -- Search Results navigation only when *no* search popup is active.
    state._search_input_result_key=SearchSuggestions.input_result_navigation(ctx,state)
  end
  -- External search (JKK Search) hands keyboard focus to Search Results.
  -- Release the Search input the same way Escape does: move focus to an
  -- inert 1px sink so arrow keys reach the results navigation immediately.
  if state._external_blur_search then
    state._external_blur_search=nil
    state.search_input_active=false
    state._search_input_was_focused=false
    state.search_suggest_kind=nil
    state.focus_search_first=false
    if type(r.ImGui_SetKeyboardFocusHere)=='function' and
       type(r.ImGui_InvisibleButton)=='function' then
      if type(r.ImGui_SameLine)=='function' then r.ImGui_SameLine(ctx,0,0) end
      r.ImGui_SetKeyboardFocusHere(ctx,0)
      r.ImGui_InvisibleButton(ctx,'##search_external_focus_sink',1,1)
    end
  end
  local enter=state.search_input_active and type(r.ImGui_IsKeyPressed)=='function'
    and type(r.ImGui_Key_Enter)=='function' and (r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Enter(),false)
      or (type(r.ImGui_Key_KeypadEnter)=='function' and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_KeypadEnter(),false)))
  local accepted_direct_search=false
  if enter and ((tonumber(state.search_suggest_index) or 0)>0 or
      state.search_suggest_kind=='folder' or state.search_suggest_kind=='ucs') then
    local was_ucs=state.search_suggest_kind=='ucs'
    local accepted,did_search=SearchSuggestions.accept_selected(state)
    -- Even if a UCS configuration is invalid (zero checkboxes), Enter was
    -- intended for that popup; do not submit a second, empty text search.
    accepted_direct_search=was_ucs or (accepted==true and did_search==true)
  end
  -- The actual suggestion window is drawn *after* the main End() in app.
  -- Drawing an inert overlay here had no native mouse/keyboard ownership.
  -- No Search button: Enter runs the search (as in JKK Search).
  local search_clicked,same_folder=false,same_folder_clicked
  if compact then
    right_align(ctx,43*3+6*2)
  else
    r.ImGui_SameLine(ctx,0,csv_gap)
    if r.ImGui_SetCursorScreenPos then
      local _,y=r.ImGui_GetCursorScreenPos(ctx)
      r.ImGui_SetCursorScreenPos(ctx,(max_x or input_x+input_w)+csv_gap,y)
    end
  end
  local split_on=state.layout_profiles.split_search_on_spaces~=false
  if Icons.symbol_button(ctx,state,'search_split_spaces',split_on and 'search_split_on' or 'search_split_off',43,h,
      split_on and 'Split filters on spaces: ON' or 'Split filters on spaces: OFF') then
    state.layout_profiles.split_search_on_spaces=not split_on
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
  r.ImGui_SameLine(ctx,0,6)
  MetadataCSV.import_button(ctx,state,model,h)
  r.ImGui_SameLine(ctx,0,6)
  MetadataCSV.export_button(ctx,state,model,h)
  if (search_clicked or enter) and not accepted_direct_search then
    if FolderFinder.fragment(state.query_input)~=nil then
      -- An @ query is navigation, never a literal text-search filter.
      SearchSuggestions.accept_selected(state)
    elseif state.search_suggest_kind=='ucs' then
      -- ! completion is a UCS query, never an empty ordinary text search.
      SearchSuggestions.accept_selected(state)
    else
      SearchSuggestions.record(state,state.query_input)
      local _,err=Chips.submit(state,model,state.query_input,{defer_slow=true})
      state.notice=err;state.query_input='';state.focus_search_first=true
    end
  elseif same_folder then
    local item=model:get_selected_item()
    local path=(state.audio_preview and state.audio_preview.playing and state.audio_preview.path) or (item and item.path)
    local folder=path and tostring(path):match('^(.*)[/\\][^/\\]+$')
    if folder then
      local _,err=Chips.same_folder(state,model,folder)
      state.pending_folder_reveal=folder;state.notice=err
    end
  end
  if search_row_bottom and r.ImGui_GetItemRectMax then
    local _,csv_bottom=r.ImGui_GetItemRectMax(ctx)
    local x=r.ImGui_GetCursorScreenPos(ctx)
    r.ImGui_SetCursorScreenPos(ctx,x,math.max(search_row_bottom,max_y or 0,csv_bottom or 0)+search_gap)
  end
  r.ImGui_Separator(ctx)
  local blocks={}
  for index,block in ipairs(state.filter_blocks or {}) do
    blocks[#blocks+1]={regular=block,index=index}
  end
  for _,block in ipairs(CharacterControls.filter_blocks(state)) do
    blocks[#blocks+1]={character=block}
  end
  local filter_height=math.max(24,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx)) or 24)
  if #blocks>0 then
    if r.ImGui_SetCursorPosY and r.ImGui_GetCursorPosY then
      r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+2)
    end
    local line_width=r.ImGui_GetContentRegionAvail and r.ImGui_GetContentRegionAvail(ctx) or 1000
    local clear_width,clear_gap=65,9
    -- The Clear control belongs to the filter strip, not the Search input.
    -- Position it on the strip's far right, reserving that edge for the
    -- first row even when the filter capsules wrap onto subsequent lines.
    local origin_x,origin_y=r.ImGui_GetCursorScreenPos(ctx)
    local can_place=type(r.ImGui_SetCursorScreenPos)=='function' and type(origin_x)=='number'
    if can_place then
      r.ImGui_SetCursorScreenPos(ctx,origin_x+math.max(0,line_width-clear_width),origin_y)
    else
      right_align(ctx,clear_width)
    end
    local clear_clicked=r.ImGui_Button(ctx,'Clear##clear_all_filter_blocks',clear_width,
      filter_height)
    if clear_clicked then
      local _,err=Chips.clear_all(state,model);state.notice=err
      blocks={}
    end
    if can_place then r.ImGui_SetCursorScreenPos(ctx,origin_x,origin_y)
    elseif r.ImGui_NewLine then r.ImGui_NewLine(ctx) end
    if Icons.button(ctx,state,'save_filter_favorite','favorite','★',29,filter_height,{size=14}) then
      local entry,err=Favorites.add_filters(state,model)
      state.notice=err -- do not show a persistent 'Favorite filter saved' line
    end
    if r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then r.ImGui_SetTooltip(ctx,'Favorite current filter-block combination') end
    local character=model._sound_character
    local filter_job=character and character.job
    local filter_dots=filter_job and string.rep('.',math.floor((r.time_precise and r.time_precise() or os.clock())*4)%3+1)
    local filter_indicator_width=filter_dots and math.ceil(r.ImGui_CalcTextSize(ctx,'...'))+8 or 0
    local used=29
    local pill_line_width=math.max(80,line_width-clear_width-clear_gap)
    -- Display in evaluation order; wrap before entering Clear's right gutter.
    -- Wrapped rows sit PILL_ROW_GAP px below the previous row. (NewLine()
    -- used to add a whole empty text line here: each pill is a Group that
    -- already ends its line, so the gap between rows was far too large.)
    local PILL_ROW_GAP=4
    local strip_x=origin_x
    if type(strip_x)~='number' and type(r.ImGui_GetCursorScreenPos)=='function' then
      strip_x=r.ImGui_GetCursorScreenPos(ctx)
    end
    local row_bottom=nil
    for _,block in ipairs(blocks) do
      local width
      if block.character then
        local text_width=r.ImGui_CalcTextSize(ctx,block.character.text)
        width=block.character.feature and math.min(pill_line_width,math.max(280,text_width+215)+filter_indicator_width)
          or text_width+82+filter_indicator_width
      else
        width=pill_width(ctx,state,block.regular)
      end
      if used+8+width>pill_line_width then
        if row_bottom and type(strip_x)=='number' and type(r.ImGui_SetCursorScreenPos)=='function' then
          r.ImGui_SetCursorScreenPos(ctx,strip_x,row_bottom+PILL_ROW_GAP)
        elseif r.ImGui_NewLine then
          r.ImGui_NewLine(ctx)
        end
        used=0
      else
        r.ImGui_SameLine(ctx,0,8)
      end
      if block.character then
        CharacterControls.draw_filter_block(ctx,model,state,block.character,filter_height,width,filter_dots,filter_indicator_width)
      else
        draw_pill(ctx,state,model,block.index,block.regular)
      end
      if type(r.ImGui_GetItemRectMax)=='function' then
        local _,bottom=r.ImGui_GetItemRectMax(ctx)
        if type(bottom)=='number' then row_bottom=math.max(row_bottom or bottom,bottom) end
      end
      used=used+width+8
    end
  end
  -- Do not render persistent notices below the filter blocks.
  -- Native completion popup is owned by this search field in the main window.
end

-- Retain the public entry point for the unchanged default layout and any
-- external callers. Both sections render in the original order and window.
function M.draw(ctx,model,state)
  M.draw_title(ctx,model,state)
  M.draw_controls(ctx,model,state)
end
return M
