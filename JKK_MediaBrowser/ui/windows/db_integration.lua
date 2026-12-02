-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- Database & Integration: database transfers and first-run setup.
local Store=require('database.catalog.jkk_store')
local Native=require('database.integration.native_integration')
local Tags=require('database.metadata.user_column_tags')
local ColumnConfig=require('database.metadata.column_config')
local MetadataGroups=require('database.metadata.metadata_groups')
local IndexReload=require('ui.database.index_reload')
local SetupLayout=require('ui.layout.setup_layout')
local Grid=require('ui.windows.settings_table')
local WindowChrome=require('ui.window.chrome')
local M={}
-- ================================================================
-- EDIT HERE: DATABASE & INTEGRATION TABLE DIMENSIONS (pixels)
-- These widths control the columns in the database selectors.
-- METADATA widths are intentionally fixed. No header drag handles or stored resize state.
-- ================================================================
local DB_TABLE_WIDTHS = {
  IMPORT = {CHECK=45, DATABASE=300},
  EXPORT = {CHECK=45, DATABASE=300},
  -- Change these five pixel widths to customize the fixed, non-draggable table.
  METADATA = {JKK=40, REAPER=40, LABEL=120, KEY=210, FALLBACK=120},
}
local IMPORT_EXPORT_TABLE_HEIGHT = 180
-- Setup Step 1 source buttons (REAPER / Soundminer / BaseHead), centered.
local IMPORT_SOURCE_BUTTON_W = 150
local IMPORT_SOURCE_BUTTON_GAP = 8
-- Import from REAPER popup footer buttons, centered.
local PICKER_BUTTON_W = 130
local PICKER_BUTTON_GAP = 8
-- Dim color behind the import/export popups (0xRRGGBBAA; last byte = darkness).
local PICKER_DIM_COLOR = 0x00000099

local function info(s) return tostring(s or '') end
local function is_ctrl_down(ctx)
  local r=reaper
  if type(r.ImGui_GetKeyMods)=='function' then
    local mods=r.ImGui_GetKeyMods(ctx) or 0
    local ctrl_mod=(type(r.ImGui_Mod_Ctrl)=='function' and r.ImGui_Mod_Ctrl())
      or (type(r.ImGui_KeyModFlags_Ctrl)=='function' and r.ImGui_KeyModFlags_Ctrl())
      or 0
    if ctrl_mod~=0 and (mods & ctrl_mod)~=0 then return true end
  end
  if type(r.ImGui_IsKeyDown)=='function' then
    if type(r.ImGui_Mod_Ctrl)=='function' and r.ImGui_IsKeyDown(ctx,r.ImGui_Mod_Ctrl()) then return true end
    if type(r.ImGui_Key_LeftCtrl)=='function' and r.ImGui_IsKeyDown(ctx,r.ImGui_Key_LeftCtrl()) then return true end
    if type(r.ImGui_Key_RightCtrl)=='function' and r.ImGui_IsKeyDown(ctx,r.ImGui_Key_RightCtrl()) then return true end
  end
  return false
end
-- Keep the existing Columns/General Settings visual language.
local function heading(ctx,state,label)
  local theme=state.theme
  if theme and type(theme.PushText)=='function' then theme.PushText(ctx,'accent') end
  reaper.ImGui_Text(ctx,label)
  if theme and type(theme.PopText)=='function' then theme.PopText(ctx) end
end
local function action(ctx,state,label,width,height)
  local theme=state.theme
  if theme and type(theme.PushButton)=='function' then theme.PushButton(ctx,'confirm') end
  local clicked=reaper.ImGui_Button(ctx,label,width or 0,height or 0)
  if theme and type(theme.PopButton)=='function' then theme.PopButton(ctx) end
  return clicked
end
local function center_header_cell(ctx,label)
  local r=reaper
  local avail=r.ImGui_GetContentRegionAvail and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
  local width=r.ImGui_CalcTextSize and tonumber((r.ImGui_CalcTextSize(ctx,label))) or 0
  if avail>width and r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(avail-width)*0.5)
  end
  r.ImGui_Text(ctx,label)
end
-- Move the cursor so a row of total_w pixels is centered in the available width.
local function centered_row(ctx,total_w)
  local r=reaper
  local avail=r.ImGui_GetContentRegionAvail and tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
  if avail>total_w and r.ImGui_SetCursorPosX and r.ImGui_GetCursorPosX then
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.floor((avail-total_w)*0.5))
  end
end
local function flat_begin(ctx,state,id,cols,height,outer_width,headers,resizable,center_two)
  local r=reaper
  local f=(r.ImGui_TableFlags_Borders and r.ImGui_TableFlags_Borders() or 0)
    | (not resizable and r.ImGui_TableFlags_NoSavedSettings and r.ImGui_TableFlags_NoSavedSettings() or 0)
    | (resizable and r.ImGui_TableFlags_Resizable and r.ImGui_TableFlags_Resizable() or 0)
    | (r.ImGui_TableFlags_ScrollY and r.ImGui_TableFlags_ScrollY() or 0)
    | (r.ImGui_TableFlags_SizingFixedFit and r.ImGui_TableFlags_SizingFixedFit() or 0)
    | (r.ImGui_TableFlags_ScrollX and r.ImGui_TableFlags_ScrollX() or 0)
  local padding=false
  if type(r.ImGui_StyleVar_CellPadding)=='function' and type(r.ImGui_PushStyleVar)=='function' then
    r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),10,6);padding=true
  end
  local ok=r.ImGui_BeginTable(ctx,id,#cols,f,outer_width or 0,height or 0)
  if not ok then
    if padding then r.ImGui_PopStyleVar(ctx,1) end
    return false
  end
  for _,col in ipairs(cols) do
    local fixed=r.ImGui_TableColumnFlags_WidthFixed and r.ImGui_TableColumnFlags_WidthFixed() or 0
    r.ImGui_TableSetupColumn(ctx,col.name,fixed,math.max(24,tonumber(col.width) or 130))
  end
  if headers then
    if type(r.ImGui_TableSetupScrollFreeze)=='function' then r.ImGui_TableSetupScrollFreeze(ctx,0,1) end
    if center_two and type(r.ImGui_TableNextRow)=='function' then
      r.ImGui_TableNextRow(ctx,(r.ImGui_TableRowFlags_Headers and r.ImGui_TableRowFlags_Headers() or 0))
      for idx,col in ipairs(cols) do
        r.ImGui_TableSetColumnIndex(ctx,idx-1)
        if idx<=2 then center_header_cell(ctx,col.name)
        else r.ImGui_Text(ctx,col.name) end
      end
    elseif type(r.ImGui_TableHeadersRow)=='function' then
      r.ImGui_TableHeadersRow(ctx)
    end
  end
  return {padding=padding,colors=0}
end
local function flat_row(ctx)
  local r=reaper
  r.ImGui_TableNextRow(ctx,0,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24)+6)
end
local function flat_end(ctx,token)
  if not token then return end
  local r=reaper
  r.ImGui_EndTable(ctx)
  if token.padding then r.ImGui_PopStyleVar(ctx,1) end
  if token.colors>0 then r.ImGui_PopStyleColor(ctx,token.colors) end
end
-- The DB list must be discoverable immediately after the transfer publishes,
-- even while the potentially large index is being rebuilt in small slices.
local function refresh_private_sources(model,just_imported)
  local list,err=Store.list()
  if not list then return nil,err end
  -- EnumerateFiles may not report a just-published file on the same UI tick.
  -- Directly include only a verified, existing PRIVATE database destination.
  if just_imported and Store.is_owned(just_imported) then
    local exists=io.open(just_imported,'rb')
    if exists then
      exists:close()
      local found=false
      for _,db in ipairs(list) do if db.path==just_imported then found=true;break end end
      if not found then
        local filename=just_imported:match('[^/\\]+$')
        list[#list+1]={path=just_imported,filename=filename,
          title=filename:gsub('%.ReaperFileList$',''):gsub('%.reaperfilelist$',''),
          exists=true,is_registered=true,source='jkk_private',shortcut_indices={},titles={}}
        table.sort(list,function(x,y)return x.filename:lower()<y.filename:lower() end)
      end
    end
  end
  -- Reuse descriptors for existing databases while the current search index
  -- is still live; changing their table identity breaks combo selection.
  local previous={}
  for _,db in ipairs(model.available_databases or {}) do previous[db.path]=db end
  for i,db in ipairs(list) do
    local old=previous[db.path]
    if old then
      for k,v in pairs(db) do old[k]=v end
      list[i]=old
    end
  end
  model.available_databases=list
  model.discovery=model.discovery or {}
  model.discovery.databases=list
  return list
end
local function source_dbs(s)
  if s and s.native_list then return s.native_list,s.native_error,s.native_details end
  local native,err_or_details=Store.native()
  -- IMPORTANT: `native and nil or err_or_details` is NOT a ternary in Lua.
  -- A successful discovery's descriptor table would be returned as an error
  -- and tostring(table) displayed a memory address in the UI.
  if native then
    if s then
      s.native_list=native
      s.native_error=nil
      s.native_details=type(err_or_details)=='table' and err_or_details or nil
    end
    return native,nil,type(err_or_details)=='table' and err_or_details or nil
  end
  if s then
    s.native_list={};s.native_error=err_or_details;s.native_details=nil
  end
  return {},err_or_details,nil
end
local function refresh_native(s)
  s.native_list=nil;s.native_error=nil;s.native_details=nil
  s.registered_keys=nil
end
local function fresh(state)
  state.db_int=state.db_int or {step=1,selected={},export_selected={},columns={},new_database=false,
    new_name='My Sound Library',column_changes_jkk={},column_changes_reaper={},status='',import_status='',export_status='',
    mode='setup',transfer=nil,queue=nil,completed=0}
  state.db_int.selected=state.db_int.selected or {}
  state.db_int.export_selected=state.db_int.export_selected or {}
  state.db_int.column_changes_jkk=state.db_int.column_changes_jkk or {}
  state.db_int.column_changes_reaper=state.db_int.column_changes_reaper or {}
  state.db_int.import_status=state.db_int.import_status or ''
  state.db_int.export_status=state.db_int.export_status or ''
  return state.db_int
end
function M.begin_setup(state)
  local s=fresh(state)
  s.step=1;s.mode='setup';s.open=true;s.status='';s.import_status='';s.export_status=''
  s._wizard_measured=nil -- stale footer heights must not affect a fresh setup
  s.selected={};s.export_selected={};s.new_database=false
  s.columns={};s.column_changes_jkk={};s.column_changes_reaper={};s.confirm=nil;s.export_confirm=false;s.transfer=nil;s.queue=nil
  s.picker=nil;s.foreign=nil
  refresh_native(s)
end
-- One place for the initial setup window and its content measurements.
-- The subsequent REAPER Settings > DB integration page still uses its own
-- existing resizable layout and constant table heights.
function M.setup_dimensions(state)
  local s=fresh(state)
  if not s.open then M.begin_setup(state);s=fresh(state) end
  local step=s.step or 1
  s._wizard_measured_by_step=s._wizard_measured_by_step or {}
  local measured=s._wizard_measured_by_step[step]
  return SetupLayout.window_size(step,0,s.status,measured)
end
-- Import/create refreshes the model cooperatively, not in a single UI frame.
-- Choose the NEWLY imported DB so it appears in Database Source right away.
local function reload_model(state,model,filename,callback)
  local found,why=refresh_private_sources(model)
  if not found then return nil,why end
  local task,err=IndexReload.start(state,model,{mode='initialize',select_filename=filename,
    discard_search=model.index==nil,on_finish=function(ok,why)
      state.db_edit_paths_cache=nil;state.db_edit_reload_db=nil
      state.db_int_model_ready=ok and model.index~=nil
      if callback then callback(ok,why) end
    end})
  return task and true or nil,err
end
-- SQLite engine (remaining work B): exports read the catalog, and imports
-- go straight into the catalog when .ReaperFileList copies are off.
local function sqlite_engine() return require('ui.model.sqlite_engine') end
local function abort_transfer(t)
  if not t then return end
  if t.catalog then pcall(sqlite_engine().transfer_cancel,t.catalog) else Store.abort(t) end
end
local function catalog_mode(model)
  return model and model.engine=='sqlite' and model.sqlite and model.sqlite.catalog~=nil
end
local function start_queue(state,model,targets,after)
  local s=fresh(state)
  if s.transfer or s.queue then return nil,'Transfer already running' end
  if state.db_edit_rescan_task or state.db_edit_cache_queue or state.db_update_task or state.db_index_reload_task then
    return nil,T('Finish or cancel the current scan/cache/index job before transferring databases')
  end
  if not targets or #targets==0 then return nil,T('Select at least one database') end
  s.queue={entries=targets,index=1,after=after or 'settings',model=model}
  s.status=after=='export' and T('Starting database transfer...') or 'Importing database...'
  if after=='export' then s.export_status=s.status else s.import_status=s.status end
  return true
end
function M.tick(state,model)
  local s=state.db_int
  if not s or not s.queue then return end
  local q=s.queue
  local entry=q.entries[q.index]
  if not s.transfer then
    if not entry then
      local after=q.after
      local count=#q.entries
      s.queue=nil;s.status=T('Database transfer complete. Reloading the JKK index...')
      if after=='export' then
        refresh_native(s)
        s.export_selected={}
        s.status=T('Exported %d databases. Restart REAPER to load them.'):format(count)
        if s.export_warning then s.status=s.status..' '..s.export_warning end
        s.export_status=s.status
      else
        local latest=q.entries[#q.entries]
        local filename=latest and latest.dest:match('[^/\\]+$')
        -- Import is complete: do not leave old source checkboxes selected.
        s.selected={};s.confirm=nil
        local ok,err=reload_model(state,model,filename,function(ready,why)
          if ready then
            s.status=('Imported %d JKK databases.'):format(count)
            s.import_status=s.status
            if after=='setup' then s.step=2 end
          else
            s.status=T('Import completed, but index refresh failed: ')..info(why)
            s.import_status=s.status
          end
        end)
        s.status=ok and 'Building the browser index...' or (T('Import complete; index reload could not start: ')..info(err))
        s.import_status=s.status
      end
      return
    end
    local task,err
    if entry.catalog_library and entry.direction=='export' then
      local t,why=sqlite_engine().begin_file_export(model,entry.catalog_library,entry.dest)
      if t then task={catalog=t,bytes=0,copied=0} else err=why end
    elseif entry.catalog_import then
      local t,why=sqlite_engine().begin_catalog_import(model,entry.source,entry.catalog_import,
        entry.foreign_kind,entry.preview)
      if t then task={catalog=t,bytes=0,copied=0} else err=why end
    end
    if not task and not err then task,err=Store.begin_copy(entry.source,entry.dest,entry) end
    if not task then
      s.status='Transfer failed: '..info(err)
      if q.after=='export' then s.export_status=s.status else s.import_status=s.status end
      s.queue=nil;return
    end
    s.transfer=task
  end
  local done,err
  if s.transfer.catalog then
    local status,why,n,total=sqlite_engine().transfer_step(s.transfer.catalog,entry.foreign_kind and 0.012 or 0.006)
    s.transfer.copied,s.transfer.bytes=n or 0,total or 0
    done=status~='running'
    if done and status~='done' then err=why or status end
  else
    done,err=Store.tick(s.transfer)
  end
  if err then
    s.status='Transfer failed: '..info(err)
    if q.after=='export' then s.export_status=s.status else s.import_status=s.status end
    s.queue=nil;s.transfer=nil;return
  end
  if done then
    if entry.direction=='export' then
      local result,why=Native.register_export(entry.dest:match('[^/\\]+$'),entry.title)
      if not result then
        s.status=T('DB file exported, but REAPER shortcut registration failed: ')..info(why)..'. File retained.'
        s.export_status=s.status
        s.queue=nil;s.transfer=nil;return
      end
      if result.warning then s.export_warning=result.warning end
    end
    if entry.direction=='import' then
      if not entry.catalog_import and type(Store.note_imported)=='function' then Store.note_imported(entry.dest) end
      if entry.foreign_kind and sqlite_engine().copies_on(model) then
        local id=s.transfer.catalog.job.result.library_id
        sqlite_engine().request_export(model,{id})
      end
      local found,why=refresh_private_sources(model,entry.dest)
      if not found then
        s.status=T('Imported file, but DB Source refresh failed: ')..info(why)
        s.import_status=s.status
      end
    end
    q.index=q.index+1;s.transfer=nil
  else
    local t=s.transfer
    local percent=t.bytes>0 and 100*t.copied/t.bytes or 0
    if q.after=='export' then
      s.status=T('Copying database %d/%d: %.1f%%'):format(q.index,#q.entries,percent)
    elseif #q.entries>1 then
      s.status=('Importing database %d/%d: %.1f%%'):format(q.index,#q.entries,percent)
    else
      s.status=('Importing database: %.1f%%'):format(percent)
    end
    if q.after=='export' then s.export_status=s.status else s.import_status=s.status end
  end
end
local function do_import(state,model,natives,after)
  local s=fresh(state);local targets={}
  if s.new_database and after=='setup' then
    local path,err=Store.create(s.new_name)
    if not path then s.status='Cannot create database: '..info(err);s.import_status=s.status;return end
    local filename=path:match('[^/\\]+$')
    local ok,why=reload_model(state,model,filename,function(ready,err)
      s.status=ready and T('JKK database created.') or info(err)
      s.import_status=s.status
      if ready then s.step=2 end
    end)
    s.status=ok and T('Building the JKK search index...') or info(why)
    s.import_status=s.status
    return
  end
  local reserved={}
  for _,db in ipairs(natives) do
    if s.selected[db.path] then
      local dest
      -- Import always creates a NEW JKK-private database. No replacement UI
      -- or destructive transfer path is offered by Settings.
      local name=Store.unique_name(db.title or db.filename)
      if reserved[name:lower()] then
        local base=name:gsub('%.ReaperFileList$','');local n=2
        repeat name=base..' '..n..'.ReaperFileList';n=n+1 until not reserved[name:lower()]
      end
      reserved[name:lower()]=true
      dest=Store.root()..package.config:sub(1,1)..name
      targets[#targets+1]={source=db.path,dest=dest,direction='import',replace=false,
        catalog_import=catalog_mode(model) and not sqlite_engine().copies_on(model) and name or nil}
    end
  end
  if #targets==0 then s.status=T('Select a database to import.');s.import_status=s.status;return end
  local ok,err=start_queue(state,model,targets,after)
  if not ok then s.status=info(err);s.import_status=s.status end
end
local function do_export(state,model,own,native_details)
  local s=fresh(state)
  if not native_details or not native_details.media_db_dir then
    s.export_status=T('The REAPER export folder is unavailable.')
    s.status=s.export_status
    return
  end
  local targets={}
  local reserved={}
  for _,db in ipairs(own) do
    if s.export_selected[db.path] then
      local base=db.filename:gsub('%.ReaperFileList$',''):gsub('%.reaperfilelist$','')..'_from JKK'
      local filename=Store.unique_name(base,native_details.media_db_dir)
      if reserved[filename:lower()] then
        local stem=filename:gsub('%.ReaperFileList$','')
        local n=2
        repeat filename=stem..' '..n..'.ReaperFileList';n=n+1 until not reserved[filename:lower()]
      end
      reserved[filename:lower()]=true
      local dst=native_details.media_db_dir..package.config:sub(1,1)..filename
      targets[#targets+1]={
        source=db.path,
        dest=dst,
        direction='export',
        catalog_library=catalog_mode(model) and db.filename or nil,
        native_dir=native_details.media_db_dir,
        title=filename:gsub('%.ReaperFileList$',''),
      }
    end
  end
  if #targets==0 then
    s.export_status=T('Select at least one JKK database to export.')
    s.status=s.export_status
    return
  end
  s.export_warning=nil
  local ok,err=start_queue(state,model,targets,'export')
  if not ok then s.export_status=info(err);s.status=s.export_status end
end
local function selected_count(s,list)
  local n=0
  for _,db in ipairs(list) do if s.selected[db.path] then n=n+1 end end
  return n
end
local function selected_export_count(s,own)
  local n=0
  for _,db in ipairs(own or {}) do
    if s.export_selected[db.path] then n=n+1 end
  end
  return n
end
local function import_picker(ctx,state,model,setup)
  local r=reaper;local s=fresh(state)
  local natives,why=source_dbs(s)
  local table=flat_begin(ctx,state,'##native_db_import',{
    {name='Import',fixed=true,width=DB_TABLE_WIDTHS.IMPORT.CHECK},
    {name=T('Source database'),fixed=true,width=DB_TABLE_WIDTHS.IMPORT.DATABASE},
  },IMPORT_EXPORT_TABLE_HEIGHT)
  if table then
    if #natives==0 then
      flat_row(ctx)
      r.ImGui_TableSetColumnIndex(ctx,0)
      r.ImGui_TableSetColumnIndex(ctx,1)
      r.ImGui_TextDisabled(ctx,T('No databases available to import.'))
    else
      for i,db in ipairs(natives) do
        flat_row(ctx)
        r.ImGui_TableSetColumnIndex(ctx,0)
        local checked=s.selected[db.path] and true or false
        local changed,value=r.ImGui_Checkbox(ctx,'##native_'..i,checked)
        if changed then
          if is_ctrl_down(ctx) then
            for _,item in ipairs(natives) do
              s.selected[item.path]=value and true or nil
            end
          else
            s.selected[db.path]=value and true or nil
          end
          s.confirm=nil
        end
        r.ImGui_TableSetColumnIndex(ctx,1);r.ImGui_Text(ctx,info(db.title))
      end
    end
    flat_end(ctx,table)
  end
  if #natives==0 and type(why)=='string' and why~='' then
    r.ImGui_TextDisabled(ctx,T('Could not read the source database list. ')..why)
  end
  local disabled=selected_count(s,natives)==0 or s.queue~=nil
  r.ImGui_Spacing(ctx)
  centered_row(ctx,PICKER_BUTTON_W*2+PICKER_BUTTON_GAP)
  if disabled then r.ImGui_BeginDisabled(ctx,true) end
  if action(ctx,state,'Import Selected',PICKER_BUTTON_W,30) then do_import(state,model,natives,setup and 'setup' or 'settings') end
  if disabled then r.ImGui_EndDisabled(ctx) end
  r.ImGui_SameLine(ctx,0,PICKER_BUTTON_GAP)
  if r.ImGui_Button(ctx,'Refresh',PICKER_BUTTON_W,30) then
    refresh_native(s)
    s.selected={}
  end
  if not s.queue and s.import_status~='' then r.ImGui_TextWrapped(ctx,s.import_status) end
end
local function export_picker(ctx,state,model)
  local r=reaper;local s=fresh(state)
  local own=Store.list() or {}
  local _,_,native=source_dbs(s)
  local table=flat_begin(ctx,state,'##jkk_db_export',{
    {name='Export',fixed=true,width=DB_TABLE_WIDTHS.EXPORT.CHECK},
    {name='JKK Database',fixed=true,width=DB_TABLE_WIDTHS.EXPORT.DATABASE},
  },IMPORT_EXPORT_TABLE_HEIGHT)
  if table then
    if #own==0 then
      flat_row(ctx)
      r.ImGui_TableSetColumnIndex(ctx,0)
      r.ImGui_TableSetColumnIndex(ctx,1)
      r.ImGui_TextDisabled(ctx,T('No JKK databases available.'))
    else
      for i,db in ipairs(own) do
        flat_row(ctx)
        r.ImGui_TableSetColumnIndex(ctx,0)
        local checked=s.export_selected[db.path] and true or false
        local changed,value=r.ImGui_Checkbox(ctx,'##jkk_exp_'..i,checked)
        if changed then
          if is_ctrl_down(ctx) then
            for _,item in ipairs(own) do
              s.export_selected[item.path]=value and true or nil
            end
          else
            s.export_selected[db.path]=value and true or nil
          end
          s.export_confirm=false
        end
        r.ImGui_TableSetColumnIndex(ctx,1);r.ImGui_Text(ctx,info(db.title))
      end
    end
    flat_end(ctx,table)
  end
  if s.queue and s.queue.after=='export' then
    r.ImGui_Text(ctx,s.export_status)
  else
    local sel_n=selected_export_count(s,own)
    local disabled=sel_n==0 or not native or s.queue~=nil
    if disabled and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
    if action(ctx,state,T('Export selected'),0,30) and not disabled then
      s.export_confirm=true
    end
    if disabled and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end
    if s.export_confirm and sel_n>0 then
      r.ImGui_TextWrapped(ctx,T('Export the selected JKK databases as .ReaperFileList files? Restart REAPER to load them.'))
      if action(ctx,state,'Confirm export##exp_yes') then
        do_export(state,model,own,native)
        s.export_confirm=false
      end
      r.ImGui_SameLine(ctx)
      if r.ImGui_Button(ctx,'Cancel##exp_no') then s.export_confirm=false end
    end
  end
  if s.export_status~='' and not (s.queue and s.queue.after=='export') then
    r.ImGui_TextWrapped(ctx,s.export_status)
  end
end
local function request_picker(s,kind,title)
  s.picker={kind=kind,title=title,pending=true}
end

local function choose_foreign(s,kind,label)
  local accepted,path=reaper.GetUserFileNameForRead('',('Choose a %s database'):format(label),'')
  if not accepted or not path or path=='' then return end
  local preview,err=require('database.sqlite.foreign_catalog').inspect(kind,path)
  if not preview then
    s.import_status=T('Cannot open database: ')..info(err);s.status=s.import_status
    return
  end
  s.foreign={kind=kind,path=path,preview=preview}
  request_picker(s,'foreign','Import from '..label)
end

local function foreign_centered_text(ctx,text)
  local r=reaper
  local width=r.ImGui_CalcTextSize(ctx,text)
  centered_row(ctx,width)
  r.ImGui_TextWrapped(ctx,text)
end

local function draw_foreign_volumes(ctx,volumes)
  local r=reaper
  local can_browse=type(r.JS_Dialog_BrowseForFolder)=='function'
  local browse_label='Browse...'
  local frame_padding=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_FramePadding())
  local spacing_x,spacing_y=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
  local browse_width=r.ImGui_CalcTextSize(ctx,browse_label)+2*frame_padding+2
  local row_height=r.ImGui_GetTextLineHeightWithSpacing(ctx)+r.ImGui_GetFrameHeightWithSpacing(ctx)
  local height=math.min(IMPORT_EXPORT_TABLE_HEIGHT,math.ceil(#volumes*row_height-spacing_y))
  if r.ImGui_BeginChild(ctx,'##foreign_volumes',0,height,0,r.ImGui_WindowFlags_NoBackground()) then
    for i,volume in ipairs(volumes) do
      r.ImGui_PushID(ctx,i)
      foreign_centered_text(ctx,('%s (%d)'):format(volume.path,volume.count))
      local row_width=math.max(1,(r.ImGui_GetContentRegionAvail(ctx)))
      local show_browse=can_browse and row_width>browse_width+spacing_x+24
      r.ImGui_SetNextItemWidth(ctx,show_browse and row_width-browse_width-spacing_x or row_width)
      local changed,value=r.ImGui_InputText(ctx,'##target_folder',volume.target)
      if changed then volume.target=value end
      if show_browse then
        r.ImGui_SameLine(ctx,0,spacing_x)
        if r.ImGui_Button(ctx,browse_label,browse_width) then
          local accepted,folder=r.JS_Dialog_BrowseForFolder('Choose audio folder',volume.target,'')
          if accepted and accepted~=0 and type(folder)=='string' and folder~='' then volume.target=folder end
        end
      end
      r.ImGui_PopID(ctx)
    end
    r.ImGui_EndChild(ctx)
  end
end

local function foreign_picker(ctx,state,model,setup)
  local r=reaper;local s=fresh(state);local foreign=s.foreign
  local filename=foreign.path:match('[^/\\]+$') or foreign.path
  local volumes=foreign.preview.volumes

  local flags=r.ImGui_ChildFlags_AutoResizeY() | r.ImGui_ChildFlags_AlwaysUseWindowPadding()
  r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_WindowPadding(),8,6)
  local visible=r.ImGui_BeginChild(ctx,'##foreign_import_details',0,0,flags)
  r.ImGui_PopStyleVar(ctx)
  if visible then
    local theme=state.theme
    local accent=theme and type(theme.PushText)=='function' and type(theme.PopText)=='function'
    if accent then theme.PushText(ctx,'accent') end
    foreign_centered_text(ctx,filename)
    if accent then theme.PopText(ctx) end
    foreign_centered_text(ctx,T('%d records'):format(foreign.preview.total))
    if #volumes>0 then
      foreign_centered_text(ctx,T('Map source volumes to audio folders on this computer.'))
      foreign_centered_text(ctx,T('Leave blank to use the stored path.'))
      draw_foreign_volumes(ctx,volumes)
    end
    r.ImGui_EndChild(ctx)
  end

  r.ImGui_Spacing(ctx)
  centered_row(ctx,PICKER_BUTTON_W)
  if action(ctx,state,'Import database',PICKER_BUTTON_W,30) then
    local mappings,err=require('database.sqlite.foreign_catalog').path_mappings(volumes)
    if mappings then
      local name=Store.unique_name((filename:gsub('%.[^%.]+$','')))
      local dest=Store.root()..package.config:sub(1,1)..name
      local _
      _,err=start_queue(state,model,{{source=foreign.path,dest=dest,direction='import',
        catalog_import=name,foreign_kind=foreign.kind,preview=foreign.preview}},setup and 'setup' or 'settings')
    end
    if err then s.import_status=info(err);s.status=s.import_status end
  end
  if not s.queue and s.import_status~='' then foreign_centered_text(ctx,s.import_status) end
end

local function draw_transfer_picker(ctx,state,model,setup)
  local r=reaper;local s=fresh(state)
  local picker=s.picker
  if not picker then return end
  -- Open in the same ImGui ID scope that renders the modal.
  if picker.pending then
    r.ImGui_OpenPopup(ctx,picker.title)
    picker.pending=nil
  end
  r.ImGui_SetNextWindowSize(ctx,500,0,r.ImGui_Cond_Appearing())
  -- The modal captures these colors when it begins: dark dim behind it (not
  -- the theme's light gray) and the regular window background, not PopupBg.
  local pushed=0
  if type(r.ImGui_Col_ModalWindowDimBg)=='function' then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ModalWindowDimBg(),PICKER_DIM_COLOR);pushed=pushed+1
  end
  if type(r.ImGui_GetStyleColor)=='function' and type(r.ImGui_Col_WindowBg)=='function' then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_PopupBg(),r.ImGui_GetStyleColor(ctx,r.ImGui_Col_WindowBg()))
    pushed=pushed+1
  end
  -- Frameless, JKK-style header (accent title + square X), like JKK Search.
  local visible=r.ImGui_BeginPopupModal(ctx,picker.title,nil,
    WindowChrome.flags(r.ImGui_WindowFlags_AlwaysAutoResize()))
  if pushed>0 then r.ImGui_PopStyleColor(ctx,pushed) end
  local open=true
  if visible then
    if WindowChrome.header(ctx,picker.title,'db_transfer_'..picker.kind,state) then
      r.ImGui_CloseCurrentPopup(ctx)
      open=false
    end
    if not open then
      -- closing this frame; skip drawing the body
    elseif picker.kind=='reaper' then import_picker(ctx,state,model,setup)
    elseif picker.kind=='export' then export_picker(ctx,state,model)
    else foreign_picker(ctx,state,model,setup) end
    if s.queue then
      r.ImGui_CloseCurrentPopup(ctx)
      s.foreign=nil;s.picker=nil
    end
    r.ImGui_EndPopup(ctx)
  end
  if open==false or not r.ImGui_IsPopupOpen(ctx,picker.title) then s.foreign=nil;s.picker=nil end
end

local function draw_transfer_status(ctx,state,s)
  local r=reaper
  if s.queue and s.queue.after~='export' then
    r.ImGui_AlignTextToFramePadding(ctx)
    r.ImGui_Text(ctx,s.status)
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Cancel transfer') then
      M.cancel_pending(state)
      s.status='Import cancelled.'
      s.import_status=s.status
    end
    return
  end
  if s.status~='' then r.ImGui_TextWrapped(ctx,s.status) end
  if s.queue and r.ImGui_Button(ctx,T('Cancel transfer')) then
    M.cancel_pending(state)
    s.status=T('Transfer cancelled.')
  end
end

local function draw_import_export(ctx,state,model,setup)
  local r=reaper;local s=fresh(state)
  heading(ctx,state,setup and 'STEP 1 - IMPORT DATABASE' or T('Import database'))
  local busy=s.queue~=nil or state.db_index_reload_task~=nil
  local sqlite=catalog_mode(model)
  if setup then
    -- Vertically center the button row in the space left under the heading,
    -- after reserving room for the lines drawn below it.
    local _,avail_h=r.ImGui_GetContentRegionAvail(ctx)
    local line_h=r.ImGui_GetTextLineHeightWithSpacing and r.ImGui_GetTextLineHeightWithSpacing(ctx) or 20
    local status_h=s.queue and r.ImGui_GetFrameHeightWithSpacing(ctx) or (s.status~='' and line_h or 0)
    local below=(not sqlite and line_h or 0)+status_h
    local offset=math.floor(((tonumber(avail_h) or 0)-30-below)*0.5)
    if offset>0 and r.ImGui_SetCursorPosY and r.ImGui_GetCursorPosY then
      r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+offset)
    end
  end
  if busy then r.ImGui_BeginDisabled(ctx,true) end
  -- Three source buttons, centered as one group.
  centered_row(ctx,IMPORT_SOURCE_BUTTON_W*3+IMPORT_SOURCE_BUTTON_GAP*2)
  if r.ImGui_Button(ctx,'REAPER',IMPORT_SOURCE_BUTTON_W,30) then
    refresh_native(s)
    s.selected={};s.import_status='';s.status=''
    request_picker(s,'reaper','Import from REAPER')
  end
  if not sqlite then r.ImGui_BeginDisabled(ctx,true) end
  r.ImGui_SameLine(ctx,0,IMPORT_SOURCE_BUTTON_GAP)
  if r.ImGui_Button(ctx,'Soundminer',IMPORT_SOURCE_BUTTON_W,30) then
    s.import_status='';s.status=''
    choose_foreign(s,'soundminer','Soundminer')
  end
  r.ImGui_SameLine(ctx,0,IMPORT_SOURCE_BUTTON_GAP)
  if r.ImGui_Button(ctx,'BaseHead',IMPORT_SOURCE_BUTTON_W,30) then
    s.import_status='';s.status=''
    choose_foreign(s,'basehead','BaseHead')
  end
  if not sqlite then
    r.ImGui_EndDisabled(ctx)
    r.ImGui_TextDisabled(ctx,T('Soundminer and BaseHead import require the SQLite database engine.'))
  end
  if not setup then
    r.ImGui_Spacing(ctx)
    if r.ImGui_Button(ctx,T('Export to REAPER'),0,30) then
      s.export_selected={};s.export_confirm=false;s.export_status='';s.status=''
      request_picker(s,'export',T('Export to REAPER'))
    end
  end
  if busy then r.ImGui_EndDisabled(ctx) end
  draw_transfer_picker(ctx,state,model,setup)
  draw_transfer_status(ctx,state,s)
end
local function columns_step(ctx,state,model,setup)
  local r=reaper;local s=fresh(state)
  heading(ctx,state,setup and 'STEP 2 - METADATA COLUMNS' or 'MANAGE METADATA COLUMNS')
  if not s.registered_keys then
    local status,why=Native.column_status()
    s.registered_keys=status;s.registered_error=why
  end
  local registered,err=s.registered_keys,s.registered_error
  if not registered then
    -- A fresh REAPER profile can have no Explorer section (or no INI yet).
    -- Keep JKK-local column registration usable even in that state.
    r.ImGui_TextDisabled(ctx,T('REAPER column status unavailable; JKK-only columns can still be added.'))
    registered={}
  end

  local spacing_y=4
  if type(r.ImGui_GetStyleVar)=='function' and type(r.ImGui_StyleVar_ItemSpacing)=='function' then
    local _,sy=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_ItemSpacing())
    if sy then spacing_y=sy end
  end
  local btn_h=34
  local table_h=310
  if setup then
    local _,avail_h=r.ImGui_GetContentRegionAvail(ctx)
    -- Wizard buttons live outside this child; let the table fill its remaining
    -- height instead of leaving unused space below the fixed 310px table.
    table_h=math.max(1,(tonumber(avail_h) or 310)-spacing_y)
  else
    local _,avail_h=r.ImGui_GetContentRegionAvail(ctx)
    avail_h=tonumber(avail_h) or 310
    -- There is no result/status row below Apply: reserve only the button.
    table_h=math.max(90,avail_h-btn_h-spacing_y)
  end

  local table_token=flat_begin(ctx,state,'##jkk_metadata_columns',{
    {name='JKK',fixed=true,width=DB_TABLE_WIDTHS.METADATA.JKK},
    {name='REAPER',fixed=true,width=DB_TABLE_WIDTHS.METADATA.REAPER},
    {name='Display name',fixed=true,width=DB_TABLE_WIDTHS.METADATA.LABEL},
    {name='Metadata key',fixed=true,width=DB_TABLE_WIDTHS.METADATA.KEY},
    {name='Fallback',fixed=true,width=DB_TABLE_WIDTHS.METADATA.FALLBACK},
  },table_h,nil,true,false,true) -- frozen header; JKK/REAPER header text centered
  if table_token then
    -- A tag can be registered with JKK as a Unified/Fallback source even if
    -- there is no separate raw column. Never misreport that as unregistered.
    local function member_groups(tag)
      local result={}
      for _,group in ipairs(MetadataGroups.groups(model.column_config)) do
        local entry=model.column_config and model.column_config.unified and model.column_config.unified[group]
        if entry then
          for _,source in ipairs(entry.sources or {}) do
            if source.source=='user' and source.key:lower()==tag.key:lower() then
              result[#result+1]={id=group,label=entry.label or MetadataGroups.label(group),enabled=entry.enabled~=false}
              break
            end
          end
        end
      end
      return result
    end
    local function current(tag,where)
      if where=='jkk' then
        if model.column_config then
          local column,alias=ColumnConfig.find_metadata(model.column_config,'user',tag.key)
          if column and not alias and column.source=='user' then return true end
        end
        return #member_groups(tag)>0
      end
      return registered[tag.key:lower()]~=nil
    end
    local function checked(tag,where)
      local desired=(where=='jkk' and s.column_changes_jkk or s.column_changes_reaper)[tag.key]
      if desired~=nil then return desired end
      return current(tag,where)
    end
    local function toggle(tag,where,value)
      local choices=where=='jkk' and s.column_changes_jkk or s.column_changes_reaper
      if current(tag,where)==value then choices[tag.key]=nil
      else choices[tag.key]=value end
    end
    for i,tag in ipairs(Tags) do
      flat_row(ctx)
      for col,where in ipairs({'jkk','reaper'}) do
        r.ImGui_TableSetColumnIndex(ctx,col-1)
        local new_value=checked(tag,where)
        -- Center the checkbox in its fixed JKK/REAPER column (no resizing).
        if r.ImGui_GetContentRegionAvail and r.ImGui_GetCursorPosX and r.ImGui_SetCursorPosX then
          local room=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 0
          local size=tonumber((r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx))) or 20
          if room>size then
            r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+(room-size)*0.5)
          end
        end
        local changed,val=r.ImGui_Checkbox(ctx,'##column_'..where..'_'..i,new_value)
        if changed then
          if is_ctrl_down(ctx) then
            for _,t in ipairs(Tags) do toggle(t,where,val) end
          else toggle(tag,where,val) end
          s.status=''
        end
      end
      r.ImGui_TableSetColumnIndex(ctx,2)
      r.ImGui_Text(ctx,tag.label)
      r.ImGui_TableSetColumnIndex(ctx,3)
      r.ImGui_TextDisabled(ctx,tag.key)
      r.ImGui_TableSetColumnIndex(ctx,4)
      local groups=member_groups(tag)
      if #groups>0 then
        local names={}
        for _,group in ipairs(groups) do
          names[#names+1]=group.label..(group.enabled and '' or ' (off)')
        end
        r.ImGui_TextDisabled(ctx,table.concat(names,', '))
      else
        r.ImGui_TextDisabled(ctx,'—')
      end
    end
    flat_end(ctx,table_token)
  end
  if setup then return end
  if action(ctx,state,'Apply Selected Columns##db_int_cols_apply',
      math.max(180,tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 180),btn_h) then
    local ok,why=M.apply_columns(state,model,false)
    if not ok then state.notice='Metadata columns: '..info(why) end
  end
  -- Deliberately no status text or reserved status area under Apply.
  -- Failures are surfaced through the standard JKK notice instead.
end
function M.apply_columns(state,model,setup)
  local s=fresh(state)
  local local_add,local_remove,native_add,native_remove={},{},{},{}
  local group_remove={}
  for _,tag in ipairs(Tags) do
    local jc=s.column_changes_jkk[tag.key]
    local rc=s.column_changes_reaper[tag.key]
    local existing,alias
    if model.column_config then
      existing,alias=ColumnConfig.find_metadata(model.column_config,'user',tag.key)
      -- A built-in alias is a virtual fallback field, not a removable JKK
      -- raw column. Membership is evaluated from configured group sources.
      if alias or (existing and existing.source~='user') then existing=nil end
    end
    local memberships={}
    if model.column_config then
      for _,group in ipairs(MetadataGroups.groups(model.column_config)) do
        local entry=model.column_config.unified and model.column_config.unified[group]
        if entry then
          for index,source in ipairs(entry.sources or {}) do
            if source.source=='user' and source.key:lower()==tag.key:lower() then
              memberships[#memberships+1]={group=group,index=index}
            end
          end
        end
      end
    end
    if jc==true and not existing and #memberships==0 then local_add[#local_add+1]=tag
    elseif jc==false then
      if existing then local_remove[#local_remove+1]=existing end
      for _,membership in ipairs(memberships) do
        group_remove[membership.group]=group_remove[membership.group] or {}
        table.insert(group_remove[membership.group],membership.index)
      end
    end
    if rc==true then native_add[#native_add+1]=tag
    elseif rc==false then native_remove[#native_remove+1]=tag end
  end
  -- First validate and apply REAPER's requested independent changes. A native
  -- failure must not silently remove JKK columns from the user's layout.
  local result,why=Native.set_columns(native_add,native_remove)
  if not result then
    s.status=T('REAPER column update failed; JKK columns were not changed: ')..info(why)
    return nil,why
  end
  if model.column_config then
    local grouping_changed=false
    -- Deleting a checked fallback-only entry removes its group assignment,
    -- not a nonexistent raw column. Descending indices avoid shifting.
    for group,indices in pairs(group_remove) do
      table.sort(indices,function(a,b) return a>b end)
      for _,index in ipairs(indices) do
        local removed,reason=ColumnConfig.remove_unified_source(model.column_config,group,index)
        if not removed then
          s.status=T('Cannot remove JKK fallback source: ')..info(reason)
          state.notice=s.status
          return nil,reason
        end
        grouping_changed=true
      end
    end
    for _,col in ipairs(local_remove) do
      local removed,reason=ColumnConfig.remove(model.column_config,col.id)
      if not removed then
        s.status=T('Cannot remove JKK column: ')..info(reason)
        return nil,reason
      end
    end
    for _,tag in ipairs(local_add) do
      local _,reason=ColumnConfig.add(model.column_config,'user',tag.key,tag.label,130,true)
      if reason then
        s.status='Cannot add JKK column: '..info(reason)
        return nil,reason
      end
    end
    if #local_add>0 or #local_remove>0 or grouping_changed then
      local saved,save_error=model:save_column_config()
      if saved==false then
        s.status=T('JKK column settings could not be saved: ')..info(save_error)
        return nil,save_error
      end
      if model.index then model:rebuild_search_index() end
      if grouping_changed and model.apply_unified_preferences then model:apply_unified_preferences() end
    end
  end
  refresh_native(s)
  s.column_changes_jkk={};s.column_changes_reaper={}
  -- No persistent confirmation text under Apply Selected Columns.
  s.status=''
  if setup then
    local ok,markerr=Store.mark_setup(state.db_int_private_dir)
    if not ok then s.status=T('Setup marker could not be saved: ')..info(markerr);return nil,markerr end
    s.open=false;state.setup_required=false
    state.db_int_model_ready=model.index~=nil
    if not state.db_int_model_ready then s.status=T('Create or import a JKK database in Settings before searching.') end
  end
  return true
end
-- Wizard buttons are outside the scrolling content: the primary button is
-- centered across the full window width, with symmetric 52px side buttons.
local function centered_buttons(ctx,main_btn,left_btn,right_btn)
  local r=reaper
  local spacing=8
  local avail=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 500
  local origin_x=type(r.ImGui_GetCursorPosX)=='function' and r.ImGui_GetCursorPosX(ctx) or 0
  local origin_y=type(r.ImGui_GetCursorPosY)=='function' and r.ImGui_GetCursorPosY(ctx) or 0
  local main_x=main_btn and origin_x+math.max(0,(avail-main_btn.width)*0.5)
  local btn_h=30

  local function render_btn(btn,pos_x)
    if type(r.ImGui_SetCursorPosX)=='function' then r.ImGui_SetCursorPosX(ctx,pos_x) end
    if type(r.ImGui_SetCursorPosY)=='function' then r.ImGui_SetCursorPosY(ctx,origin_y) end
    local disabled=btn.disabled==true
    if disabled and r.ImGui_BeginDisabled then r.ImGui_BeginDisabled(ctx,true) end
    local pressed
    if btn.confirm then pressed=action(ctx,btn.state,btn.label,btn.width,btn_h)
    else pressed=r.ImGui_Button(ctx,btn.label,btn.width,btn_h) end
    if disabled and r.ImGui_EndDisabled then r.ImGui_EndDisabled(ctx) end
    if pressed and not disabled then btn.callback() end
  end

  if left_btn then
    render_btn(left_btn,math.max(origin_x,main_x-spacing-left_btn.width))
  end
  if main_btn then render_btn(main_btn,main_x) end
  if right_btn then
    local right_x=main_btn and main_x+main_btn.width+spacing or origin_x+math.max(0,avail-right_btn.width)
    render_btn(right_btn,right_x)
  end

  if type(r.ImGui_SetCursorPosX)=='function' then r.ImGui_SetCursorPosX(ctx,origin_x) end
  if type(r.ImGui_SetCursorPosY)=='function' then r.ImGui_SetCursorPosY(ctx,origin_y+btn_h) end
  if type(r.ImGui_Dummy)=='function' then r.ImGui_Dummy(ctx,1,0) end
end
local function ensure_empty_then_metadata(state,model)
  local s=fresh(state)
  local existing=Store.list() or {}
  if #existing>0 then
    if model.index then s.step=2;s.status='';return end
    local ok,err=reload_model(state,model,nil,function(ready,why)
      if ready then s.step=2;s.status='' else s.status=info(why) end
    end)
    if not ok then s.status=info(err) else s.status='Building browser index...' end
    return
  end
  local name=Store.unique_name('My Sound Library')
  local path,err=Store.create(name:gsub('%.ReaperFileList$',''))
  if not path then s.status=T('Cannot create empty JKK database: ')..info(err);return end
  local filename=path:match('[^/\\]+$')
  local ok,why=reload_model(state,model,filename,function(ready,reason)
    if ready then s.step=2;s.status='' else s.status=info(reason) end
  end)
  s.status=ok and T('Creating a new empty JKK database...') or info(why)
end
local function skip_metadata(state,model)
  local s=fresh(state)
  local ok,why=Store.mark_setup(state.db_int_private_dir)
  if not ok then s.status='Cannot finish setup: '..info(why);return end
  s.open=false;state.setup_required=false;state.db_int_model_ready=model.index~=nil
end
function M.draw_wizard(ctx,state,model)
  local s=fresh(state)
  if not s.open then M.begin_setup(state);s=fresh(state) end
  local r=reaper
  heading(ctx,state,T('Welcome to JKK Media Browser'))
  r.ImGui_Separator(ctx)
  local drawn_step,drawn_status=s.step,s.status
  local content_h=SetupLayout.content_height(drawn_step,0,drawn_status)
  local child_flags=0
  if type(r.ImGui_WindowFlags_NoScrollbar)=='function' then
    child_flags=child_flags | r.ImGui_WindowFlags_NoScrollbar()
  end
  if r.ImGui_BeginChild(ctx,'##setup_content_scroll',0,content_h,0,child_flags) then
    if s.step==1 then draw_import_export(ctx,state,model,true)
    else columns_step(ctx,state,model,true) end
    r.ImGui_EndChild(ctx)
  end

  local main_w,side_w=205,52
  if s.step==1 then
    centered_buttons(ctx,
      {label='Skip##setup_skip_database',width=side_w,disabled=s.queue~=nil or state.db_index_reload_task~=nil,callback=function()
        s.selected={};ensure_empty_then_metadata(state,model)
      end}
    )
  else
    local disabled=s.queue~=nil or state.db_index_reload_task~=nil
    centered_buttons(ctx,
      {label='Apply & Finish##setup_finish',width=main_w,disabled=disabled,confirm=true,state=state,callback=function()
        M.apply_columns(state,model,true)
      end},
      {label='Back##setup_back',width=side_w,disabled=disabled,callback=function()
        s.step=1;s.status=''
      end},
      {label='Skip##setup_skip_metadata',width=side_w,disabled=disabled,callback=function()
        skip_metadata(state,model)
      end}
    )
  end

  if type(r.ImGui_GetCursorPosY)=='function' then
    local bottom_y=r.ImGui_GetCursorPosY(ctx)
    SetupLayout.remember_footer(state,drawn_step,0,drawn_status,bottom_y)
    s._wizard_measured_by_step=s._wizard_measured_by_step or {}
    s._wizard_measured_by_step[drawn_step]=s._wizard_measured
  end
end
local function database_settings(ctx,state,model)
  local r=reaper
  local cfg=state.layout_profiles
  local available_w=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 700
  local inner_w=math.max(300,available_w-48)
  local label_w=math.min(230,math.max(165,math.floor(inner_w*.35)))
  local side=state._settings_side_margin_px or 150
  local base_value_w=math.max(100,math.floor(math.max(70,inner_w-label_w-2*side)*2/3))
  local budget=math.max(300,available_w-108)
  label_w=math.min(label_w,math.max(165,budget-base_value_w-112))
  -- Match General's left and right insets, taking the reclaimed width only
  -- from the middle spacer and adding it to the value column.
  local margin_w=math.max(24,math.min(side-20,math.floor((budget-label_w-base_value_w-64)/2)))
  local gap_w=24
  local value_w=math.max(100,budget-label_w-gap_w-2*margin_w)
  heading(ctx,state,'DATABASE')
  if Grid.begin(ctx,'##settings_database_engine',{'##left','Setting','##gap','Value','##right'},
      {margin_w,label_w,gap_w,value_w,margin_w},nil,{hide_headers=true,compact=true,scroll_x=false}) then
    local active_engine_name=model.engine=='sqlite' and T('High-speed database') or T('Standard database')
    Grid.next(ctx,2)
    Grid.cell(ctx,2);r.ImGui_Text(ctx,T('Current database'))
    Grid.cell(ctx,4)
    local text_w=r.ImGui_CalcTextSize(ctx,active_engine_name)
    local cell_w=r.ImGui_GetContentRegionAvail(ctx)
    r.ImGui_SetCursorPosX(ctx,r.ImGui_GetCursorPosX(ctx)+math.max(0,(cell_w-text_w)*0.5))
    r.ImGui_Text(ctx,active_engine_name)

    -- Database engine preference takes effect on the next browser start.
    Grid.next(ctx,2)
    Grid.cell(ctx,2);r.ImGui_Text(ctx,T('Database engine (restart)'))
    Grid.cell(ctx,4)
    local engine_names={auto=T('Auto (SQLite if installed)'),sqlite='SQLite',filelist=T('FileList (legacy)')}
    local preferred_engine=cfg.database_engine or 'auto'
    local selected,hovered=Grid.centered_combo(ctx,'##database_engine',value_w,{'auto','sqlite','filelist'},
      preferred_engine,function(key) return engine_names[key] or engine_names.auto end)
    if selected~=preferred_engine then
      cfg.database_engine=selected
      state.save_layout_profiles()
    end
    if hovered and r.ImGui_SetTooltip then
      local lines={active_engine_name}
      local st=model.engine=='sqlite' and require('ui.model.sqlite_engine').status(model)
      if st then
        if st.saving then lines[#lines+1]=T('Saving to .ReaperFileList: ')..st.saving
        elseif st.copies then
          lines[#lines+1]=st.unsaved and T('Unsaved changes: saving to .ReaperFileList shortly') or T('.ReaperFileList is up to date')
        else
          lines[#lines+1]=T('.ReaperFileList copies are written only on Export.')
        end
        lines[#lines+1]=T('Last catalog backup: ')..tostring(st.last_backup or T('none yet'))
        if st.export_error then lines[#lines+1]=st.export_error end
        if st.backup_error then lines[#lines+1]=st.backup_error end
        if st.copies and st.unsaved and cfg.database_engine=='filelist' then
          lines[#lines+1]=T('Keep JKK open until saving finishes before switching to FileList.')
        end
      end
      r.ImGui_SetTooltip(ctx,table.concat(lines,'\n'))
    end

    -- Database transfers share the DATABASE table and stay in English.
    local s=fresh(state)
    local busy=s.queue~=nil or state.db_index_reload_task~=nil
    local button_h=r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 30
    local button_gap=4
    local import_button_w=(value_w-2*button_gap)/3
    Grid.next(ctx,2)
    Grid.cell(ctx,2);r.ImGui_Text(ctx,'Import database')
    Grid.cell(ctx,4)
    if busy then r.ImGui_BeginDisabled(ctx,true) end
    if r.ImGui_Button(ctx,'REAPER',import_button_w,button_h) then
      refresh_native(s)
      s.selected={};s.import_status='';s.status=''
      request_picker(s,'reaper','Import from REAPER')
    end
    local sqlite=catalog_mode(model)
    if not sqlite then r.ImGui_BeginDisabled(ctx,true) end
    r.ImGui_SameLine(ctx,0,button_gap)
    if r.ImGui_Button(ctx,'Soundminer',import_button_w,button_h) then
      s.import_status='';s.status=''
      choose_foreign(s,'soundminer','Soundminer')
    end
    r.ImGui_SameLine(ctx,0,button_gap)
    if r.ImGui_Button(ctx,'BaseHead',import_button_w,button_h) then
      s.import_status='';s.status=''
      choose_foreign(s,'basehead','BaseHead')
    end
    if not sqlite then r.ImGui_EndDisabled(ctx) end
    if busy then r.ImGui_EndDisabled(ctx) end

    Grid.next(ctx,2)
    Grid.cell(ctx,2);r.ImGui_Text(ctx,'Export')
    Grid.cell(ctx,4)
    if busy then r.ImGui_BeginDisabled(ctx,true) end
    if r.ImGui_Button(ctx,'Export to REAPER',value_w,button_h) then
      s.export_selected={};s.export_confirm=false;s.export_status='';s.status=''
      request_picker(s,'export',T('Export to REAPER'))
    end
    if busy then r.ImGui_EndDisabled(ctx) end
    Grid.finish(ctx)
  end
  draw_transfer_picker(ctx,state,model,false)
  local s=fresh(state)
  draw_transfer_status(ctx,state,s)
end

function M.draw_settings(ctx,state,model)
  local r=reaper;local s=fresh(state)
  local bg_pushed=false
  if type(r.ImGui_GetStyleColor)=='function' and type(r.ImGui_Col_WindowBg)=='function'
      and type(r.ImGui_Col_ChildBg)=='function' then
    r.ImGui_PushStyleColor(ctx,r.ImGui_Col_ChildBg(),r.ImGui_GetStyleColor(ctx,r.ImGui_Col_WindowBg()))
    bg_pushed=true
  end
  local visible=r.ImGui_BeginChild(ctx,'##integration_settings_scroll',0,0,0)
  if bg_pushed then r.ImGui_PopStyleColor(ctx,1) end
  if visible then
    database_settings(ctx,state,model)
    r.ImGui_Spacing(ctx);r.ImGui_Separator(ctx)
    columns_step(ctx,state,model,false)
  end
  if visible then r.ImGui_EndChild(ctx) end
end
function M.cancel_pending(state)
  local s=state and state.db_int
  if not s then return end
  if s.transfer then abort_transfer(s.transfer);s.transfer=nil end
  s.queue=nil
end
return M
