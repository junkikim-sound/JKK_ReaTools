-- @noindex
-- Search Results CSV Import/Export. The import preview is evaluated when the
-- file is chosen (and when blank-cell policy changes), before any WAV write.
local Exchange=require('database.metadata.csv_exchange')
local Actions=require('ui.metadata.edit_actions')
local WindowChrome=require('ui.window.chrome')
local Palette=require('ui.theme.theme_palette')
local Icons=require('ui.media.icons')
local M={}
local DIALOG_ID='##jkk_metadata_csv_import'
local DIALOG_WIDTH,DIALOG_HEIGHT=795,665
local PREVIEW_MIN_HEIGHT=150

local EXPORT_FILENAME='JKK_Export search results file list.csv'
local function default_path(state,mode)
  local base=state.user_data_dir or (reaper.GetResourcePath and reaper.GetResourcePath()) or '.'
  return tostring(base):gsub('[/\\]+$','')..package.config:sub(1,1)..(mode=='export' and EXPORT_FILENAME or 'jkk_wav_metadata_v1.csv')
end
local function choose(state,mode)
  local r=reaper
  local default=default_path(state,mode)
  if mode=='import' and type(r.GetUserFileNameForRead)=='function' then
    local ok,path=r.GetUserFileNameForRead(default,'Import JKK WAV Metadata CSV','.csv')
    return ok and path or nil
  end
  if mode=='export' and type(r.JS_Dialog_BrowseForSaveFile)=='function' then
    local dir=default:match('^(.*)[/\\][^/\\]+$') or '.'
    local ok,accepted,path=pcall(r.JS_Dialog_BrowseForSaveFile,
      'Export JKK WAV Metadata CSV',dir,EXPORT_FILENAME,'CSV files (*.csv)\0*.csv\0')
    if ok then return accepted and path or nil end
  end
  if type(r.GetUserInputs)=='function' then
    local title=mode=='import' and 'Import WAV Metadata CSV' or 'Export WAV Metadata CSV'
    local ok,path=r.GetUserInputs(title,1,'CSV file path,extrawidth=400',default)
    return ok and path or nil
  end
end
local function allow(model)
  local indexed={}
  local casefold=package.config:sub(1,1)=='\\'
  if model.engine=='sqlite' then
    -- Lazy path lookup (CSV rows are few; the library can be 200K+ rows).
    local Indexer=require('database.search.indexer')
    return setmetatable(indexed,{__index=function(t,norm)
      local item=model.index.path_to_item[Indexer.normalize_path(norm)]
      rawset(t,norm,item or false)
      return item
    end})
  end
  for _,item in ipairs(model.index and model.index.items or {}) do
    local norm=tostring(item.path or ''):gsub('\\','/')
    if casefold then norm=norm:lower() end
    indexed[norm]=indexed[norm] or item
  end
  return indexed
end
local function output_items(state,model)
  local selected=Actions.selected(state,model)
  if #selected>0 then return selected end
  return model.results or {}
end
local function refresh_preview(session,model)
  local summary,err=Exchange.import(session.path,allow(model),session.policy)
  session.summary=summary
  session.error=err
end
function M.import_button(ctx,state,model,height)
  if Icons.symbol_button(ctx,state,'metadata_csv_import','import',43,height,'CSV import to write metadata') then
    local path=choose(state,'import')
    if path then
      local session={path=path,policy='preserve',summary=nil,error=nil,opened=false,table_id='##csv_import_detail_preview_'..tostring(os.time())..'_'..tostring((state._csv_table_seq or 0)+1)}
      state._csv_table_seq=(state._csv_table_seq or 0)+1
      -- Make the review visible as soon as the window is opened: no extra
      -- Review Changes click, and no per-frame disk reads.
      refresh_preview(session,model)
      state.metadata_csv_import=session
    end
  end
end
function M.export_button(ctx,state,model,height)
  local r=reaper
  if Icons.symbol_button(ctx,state,'metadata_csv_export','export',43,height,'CSV export of metadata') then
    local path=choose(state,'export')
    if path then
      if not path:lower():match('%.csv$') then path=path..'.csv' end
      local f=io.open(path,'rb')
      if f then
        f:close()
        if not (r.ShowMessageBox and r.ShowMessageBox('Overwrite existing CSV?\r\n'..path,'JKK Metadata CSV',4)==6) then
          return
        end
      end
      local count,err=Exchange.export(path,output_items(state,model))
      state.notice=err or ('Exported '..count..' WAV metadata rows: '..path)
    end
  end
end

function M.header(ctx,state,model)
  M.import_button(ctx,state,model)
  reaper.ImGui_SameLine(ctx,0,3)
  M.export_button(ctx,state,model)
end

local function centered_start(ctx,width)
  local r=reaper
  if type(r.ImGui_GetContentRegionAvail)~='function' or
     type(r.ImGui_GetCursorPosX)~='function' or
     type(r.ImGui_SetCursorPosX)~='function' then return end
  local available=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
  if available>width then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(available-width)*.5)
  end
end
local function centered_text(ctx,message,disabled)
  local r=reaper
  if type(r.ImGui_CalcTextSize)=='function' then
    local width=tonumber((r.ImGui_CalcTextSize(ctx,message))) or 0
    centered_start(ctx,width)
  end
  if disabled then r.ImGui_TextDisabled(ctx,message) else r.ImGui_Text(ctx,message) end
end
local function short(value,length)
  local s=tostring(value or ''):gsub('[\r\n]+',' ')
  length=length or 75
  if utf8 and utf8.len then
    local ok,n=pcall(utf8.len,s)
    if ok and n and n>length then
      local good,pos=pcall(utf8.offset,s,length+1)
      if good and pos then return s:sub(1,pos-1)..'...' end
    end
  end
  return s
end
local function show_cell(ctx,value)
  local r=reaper
  local abbreviated=short(value,70)
  r.ImGui_Text(ctx,abbreviated)
  if abbreviated~=tostring(value or '') and type(r.ImGui_IsItemHovered)=='function' and
      r.ImGui_IsItemHovered(ctx) and type(r.ImGui_SetTooltip)=='function' then
    r.ImGui_SetTooltip(ctx,tostring(value or ''))
  end
end
local function draw_preview(ctx,session,height)
  local r=reaper
  local s=session.summary
  if session.error then
    r.ImGui_TextColored(ctx,0xD48D82FF,'CSV validation failed:')
    r.ImGui_TextWrapped(ctx,tostring(session.error))
    return
  end
  if not s then
    r.ImGui_TextDisabled(ctx,'No CSV preview is available.')
    return
  end
  centered_text(ctx,string.format('Files: %d   |   WAVs to change: %d   |   Fields changed: %d   |   Fields cleared: %d',
    s.files,s.changed_files,s.fields,s.cleared),false)
  local rows=s.preview or {}
  if type(r.ImGui_BeginTable)=='function' and type(r.ImGui_TableNextRow)=='function' then
    local flags=0
    for _,name in ipairs({'ImGui_TableFlags_BordersInner','ImGui_TableFlags_RowBg','ImGui_TableFlags_ScrollY','ImGui_TableFlags_Resizable','ImGui_TableFlags_NoSavedSettings'}) do
      if type(r[name])=='function' then flags=flags | r[name]() end
    end
    if r.ImGui_BeginTable(ctx,session.table_id or '##csv_import_detail_preview',3,flags,0,height) then
      if type(r.ImGui_TableSetupColumn)=='function' then
        local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function' and
          r.ImGui_TableColumnFlags_WidthStretch() or 0
        r.ImGui_TableSetupColumn(ctx,'WAV file',stretch,0.26)
        r.ImGui_TableSetupColumn(ctx,'Metadata field',stretch,0.28)
        r.ImGui_TableSetupColumn(ctx,'Previous  ->  New',stretch,0.46)
        if r.ImGui_TableHeadersRow then r.ImGui_TableHeadersRow(ctx) end
      end
      for _,row in ipairs(rows) do
        r.ImGui_TableNextRow(ctx)
        r.ImGui_TableSetColumnIndex(ctx,0)
        local name=tostring(row.path or ''):match('[^/\\]+$') or tostring(row.path or '')
        show_cell(ctx,name)
        r.ImGui_TableSetColumnIndex(ctx,1)
        show_cell(ctx,row.field)
        r.ImGui_TableSetColumnIndex(ctx,2)
        local description=short(row.old or '',35)..'  ->  '..(row.cleared and '[clear]' or short(row.new,45))
        show_cell(ctx,description)
        if type(r.ImGui_IsItemHovered)=='function' and r.ImGui_IsItemHovered(ctx)
            and type(r.ImGui_SetTooltip)=='function' then
          r.ImGui_SetTooltip(ctx,'Before: '..tostring(row.old or '')..'\r\nAfter: '..(row.cleared and '[clear]' or tostring(row.new or '')))
        end
      end
      r.ImGui_EndTable(ctx)
    end
  elseif type(r.ImGui_BeginChild)=='function' then
    local border_flags=type(r.ImGui_ChildFlags_Borders)=='function' and r.ImGui_ChildFlags_Borders() or 1
    if r.ImGui_BeginChild(ctx,'##csv_preview_fallback',0,height,border_flags,0) then
      for _,row in ipairs(rows) do
        local file=tostring(row.path or ''):match('[^/\\]+$') or ''
        r.ImGui_Text(ctx,short(file,28)..'  '..row.field..': '..short(row.old,25)..' -> '..short(row.new,25))
      end
    end
    r.ImGui_EndChild(ctx)
  end
  if #rows==0 then
    centered_text(ctx,'No metadata changes detected.',true)
  elseif s.fields>#rows then
    centered_text(ctx,string.format('Showing first %d of %d field changes.',#rows,s.fields),true)
  else
    -- Reserve the same height even when there are fewer than 150 changes.
    centered_text(ctx,string.format('%d field changes previewed.',#rows),true)
  end
end
local function center_controls(ctx,session,model,state)
  local r=reaper
  local available=session.summary and session.summary.changed_files>0 and not session.error
  centered_start(ctx,248)
  if not available and type(r.ImGui_BeginDisabled)=='function' then r.ImGui_BeginDisabled(ctx,true) end
  local pushed=state.theme and type(state.theme.PushButton)=='function'
  if pushed then state.theme.PushButton(ctx,'confirm') end
  local apply=r.ImGui_Button(ctx,'Apply to WAV##csv_apply',136,32)
  if pushed then state.theme.PopButton(ctx) end
  if not available and type(r.ImGui_EndDisabled)=='function' then r.ImGui_EndDisabled(ctx) end
  r.ImGui_SameLine(ctx,0,8)
  local cancel=r.ImGui_Button(ctx,'Cancel##csv_cancel',104,32)
  if apply and available then
    local task,err=Actions.begin(state,model,session.summary.entries)
    if task then return true
    else session.error=err end
  end
  return cancel
end
function M.modal(ctx,state,model)
  local session=state.metadata_csv_import
  if not session then return end
  local r=reaper
  if not session.opened then r.ImGui_OpenPopup(ctx,DIALOG_ID);session.opened=true end
  if type(r.ImGui_SetNextWindowSize)=='function' then
    r.ImGui_SetNextWindowSize(ctx,DIALOG_WIDTH,DIALOG_HEIGHT,
      type(r.ImGui_Cond_Appearing)=='function' and r.ImGui_Cond_Appearing() or 0)
  end
  local no_resize=type(r.ImGui_WindowFlags_NoResize)=='function' and r.ImGui_WindowFlags_NoResize() or 0
  local visible,open=r.ImGui_BeginPopupModal(ctx,DIALOG_ID,true,WindowChrome.flags(no_resize))
  if visible then
    local close=WindowChrome.header(ctx,'Import WAV Metadata',DIALOG_ID,state)
    -- Modal keyboard behavior matches JKK's other custom-chrome dialogs.
    local esc=type(r.ImGui_IsKeyPressed)=='function' and type(r.ImGui_Key_Escape)=='function'
      and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
    local focused=type(r.ImGui_IsWindowFocused)~='function' or
      r.ImGui_IsWindowFocused(ctx,type(r.ImGui_FocusedFlags_RootAndChildWindows)=='function'
        and r.ImGui_FocusedFlags_RootAndChildWindows() or 0)
    if esc and focused then close=true end
    if not close then
      local avail_w,avail_h=720,570
      if type(r.ImGui_GetContentRegionAvail)=='function' then
        avail_w,avail_h=r.ImGui_GetContentRegionAvail(ctx)
      end
      local body_w=math.max(300,(tonumber(avail_w) or 720)-12)
      local body_h=math.max(300,(tonumber(avail_h) or 570)-10)
      centered_start(ctx,body_w)
      local centered=type(r.ImGui_BeginChild)=='function' and type(r.ImGui_EndChild)=='function'
      local body_open=not centered or r.ImGui_BeginChild(ctx,'##csv_import_centered_body',body_w,body_h,0,0)
      if body_open then
        local path=tostring(session.path or '')
        if #path>96 and type(r.ImGui_TextWrapped)=='function' and
           type(r.ImGui_PushStyleColor)=='function' and type(r.ImGui_Col_Text)=='function' then
          r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),
            Palette.mix(Palette.get(state).text,Palette.get(state).surface,0.5))
          r.ImGui_TextWrapped(ctx,path)
          r.ImGui_PopStyleColor(ctx,1)
        else
          r.ImGui_TextDisabled(ctx,path)
        end
        if type(r.ImGui_Spacing)=='function' then r.ImGui_Spacing(ctx) end
        local left_label='Preserve original values'
        local right_label='Clear original values'
        local frame_h=type(r.ImGui_GetFrameHeight)=='function' and
          (tonumber(r.ImGui_GetFrameHeight(ctx)) or 21) or 21
        local left_w=type(r.ImGui_CalcTextSize)=='function' and
          (tonumber((r.ImGui_CalcTextSize(ctx,left_label))) or 167) or 167
        local right_w=type(r.ImGui_CalcTextSize)=='function' and
          (tonumber((r.ImGui_CalcTextSize(ctx,right_label))) or 154) or 154
        -- Two radio buttons on a single, centered line; width includes the
        -- radio circle, the label spacing and the explicit SameLine gap.
        centered_start(ctx,left_w+right_w+2*frame_h+40)

        if r.ImGui_RadioButton(ctx,'Preserve original values##csv_blank_preserve',session.policy=='preserve') then
          session.policy='preserve';refresh_preview(session,model)
        end
        r.ImGui_SameLine(ctx,0,13)
        if r.ImGui_RadioButton(ctx,'Clear original values##csv_blank_clear',session.policy=='clear') then
          session.policy='clear';refresh_preview(session,model)
        end
        -- Reserve precisely the same space for the conditional warning.
        local warning_y=type(r.ImGui_GetCursorPosY)=='function' and r.ImGui_GetCursorPosY(ctx)
        if session.policy=='clear' then
          local warning='WARNING: Empty CSV cells will remove the corresponding existing tags.'
          if type(r.ImGui_CalcTextSize)=='function' then
            centered_start(ctx,tonumber((r.ImGui_CalcTextSize(ctx,warning))) or 0)
          end
          if type(r.ImGui_TextColored)=='function' then
            r.ImGui_TextColored(ctx,Palette.get(state).accent,warning)
          else
            r.ImGui_Text(ctx,warning)
          end
        end
        if warning_y and r.ImGui_SetCursorPosY then
          r.ImGui_SetCursorPosY(ctx,warning_y+30)
        elseif session.policy~='clear' and type(r.ImGui_Dummy)=='function' then
          r.ImGui_Dummy(ctx,1,19)
        end
        -- The preview fills all remaining space above the fixed bottom actions.
        local remaining=type(r.ImGui_GetContentRegionAvail)=='function' and
          select(2,r.ImGui_GetContentRegionAvail(ctx)) or 360
        local preview_height=math.max(PREVIEW_MIN_HEIGHT,(tonumber(remaining) or 360)-111)
        draw_preview(ctx,session,preview_height)
        -- Anchor Apply/Cancel and the safety note at the bottom, rather than
        -- centering every table row or allowing the preview to move them.
        if type(r.ImGui_GetContentRegionAvail)=='function' and type(r.ImGui_Dummy)=='function' then
          local _,space=r.ImGui_GetContentRegionAvail(ctx)
          if space and space>76 then r.ImGui_Dummy(ctx,1,space-76) end
        end
        close=center_controls(ctx,session,model,state)
        if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,1,13) end
        centered_text(ctx,'Test a small backup copy first. Original WAV files will be changed only after Apply.',true)
      end
      if centered then r.ImGui_EndChild(ctx) end
    end
    if close then
      state.metadata_csv_import=nil
      r.ImGui_CloseCurrentPopup(ctx)
    end
    r.ImGui_EndPopup(ctx)
  elseif open==false then
    state.metadata_csv_import=nil
  end
end
return M
