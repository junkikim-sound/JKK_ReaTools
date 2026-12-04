-- @noindex
-- JKK Cache Manager (manual opt-in utility)
-- Run from REAPER Action List. Close the main JKK browser first.
-- Does NOT automatically delete caches or scan any directory.
local r=reaper
local path=(debug.getinfo(1,'S').source or ''):gsub('^@','')
local root=path:match('^(.*)[/\\][^/\\]+$')
if not root then
  r.ShowMessageBox('Keep this script in the JKK_MediaBrowser folder.','JKK Cache Manager',0)
  return
end
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, (root .. "/../JKK_Shared/Modules/") .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "cache_manager", path)
    shared_ok = ok and ready
else
    shared_ok = false
end
if not shared_ok then
    local ko = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    local message = ko and "ReaPack에서 JKK Shared를 설치, 업데이트 또는 재설치한 뒤 다시 실행하세요."
        or "Install, update, or reinstall JKK Shared in ReaPack, then run this action again."
    if reaper.ReaPack_BrowsePackages then
        local question = ko and "\n\nReaPack에서 JKK Shared를 검색할까요?" or "\n\nSearch for JKK Shared in ReaPack?"
        if reaper.ShowMessageBox(message .. question, "JKK Shared", 4) == 6 then
            reaper.ReaPack_BrowsePackages("JKK Shared")
        end
    else
        local guide = ko and "\n\nhttps://reapack.com/에서 ReaPack을 설치하고 Extensions → ReaPack → Import repositories에 아래 주소를 등록하세요."
            or "\n\nInstall ReaPack from https://reapack.com/ and add the URL below in Extensions → ReaPack → Import repositories."
        reaper.ShowMessageBox(message .. guide .. "\nhttps://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml", "JKK Shared", 0)
    end
    return
end
package.path=root..'/?.lua;'..root..'/?/init.lua;'..package.path
local loaded,Manager=pcall(require,'visualizer.cache.cache_manager')
if not loaded then
  r.ShowMessageBox('Cannot load Cache Manager: '..tostring(Manager),'JKK Cache Manager',0)
  return
end
if type(r.ImGui_CreateContext)~='function' then
  r.ShowMessageBox('ReaImGui is required. Install/enable ReaImGui first.','JKK Cache Manager',0)
  return
end
local Chrome=dofile(root..'/../JKK_Shared/Modules/JKK_WindowChrome.lua')
local Theme=dofile(root..'/../JKK_Shared/Modules/JKK_Theme_Core.lua')
local ctx=r.ImGui_CreateContext('JKK Cache Manager')
local state={open=true,root='',scan=nil,inventory=nil,notice='',selected={},page=1,
  pending=nil}
local PAGE_SIZE=40
local function mb(message,title,flags)
  return r.ShowMessageBox(message,title or 'JKK Cache Manager',flags or 0)
end
local function refresh()
  local inv,err=Manager.inventory()
  if not inv then state.notice='Registry error: '..tostring(err);return end
  state.inventory=inv
  local maxpage=math.max(1,math.ceil(inv.count/PAGE_SIZE))
  state.page=math.max(1,math.min(state.page,maxpage))
end
local function fmt(n) return string.format('%.2f MiB',(tonumber(n) or 0)/1048576) end
local function short(path,max)
  path=tostring(path or '')
  if #path>(max or 90) then return '...'..path:sub(-((max or 90)-3)) end
  return path
end
local function scan_status()
  local j=state.scan
  if not j then return 'No folder scan in progress' end
  return string.format('%s | files: %d  folders: %d  NEW: %d  registered: %d  invalid: %d',
    j.done and (j.limited and 'Stopped at safety limit' or 'Scan finished') or 'Scanning...',
    j.files,j.folders,j.valid,j.already,j.invalid)
end
local function action(prompt)
  if prompt=='import' then
    local j=state.scan
    if not j or not j.done or j.limited then return end
    if j.valid<1 then state.notice='No new valid JKKSP02 cache files to import';return end
    if mb(string.format('Register %d discovered, verified JKKSP02 caches?\n\n'
      ..'No cache files, WAVs or .reapeaks will be modified.',j.valid),
      'Confirm Cache Import',4)~=6 then return end
    local result,err=Manager.import_found(j)
    if not result then state.notice='Import failed: '..tostring(err)
    else state.notice=string.format('Imported: %d  Already: %d  Rejected: %d',
      result.added,result.already,result.rejected)
      refresh() end
  elseif prompt=='delete_selected' or prompt=='delete_all' then
    local list={}
    for _,item in ipairs((state.inventory or {}).entries or {}) do
      if prompt=='delete_all' or state.selected[Manager.normalize(item.cache)] then
        list[#list+1]=item.cache
      end
    end
    if #list==0 then state.notice='No registered cache selected';return end
    local label=prompt=='delete_all' and 'ALL registered caches' or 'selected registered caches'
    local msg=string.format('Delete %d %s?\n\n'
      ..'Only files with a valid JKKSP02 header AND matching source owner can be deleted.\n'
      ..'Missing/unmounted and invalid-owner entries are SKIPPED.\n'
      ..'This is permanent and will require FFT caches to be rebuilt.\n\n'
      ..'WAV / .reapeaks / .ReaperFileList are never modified.\n\n'
      ..'Close the main JKK Media Browser before continuing.',#list,label)
    if mb(msg,'Confirm PERMANENT JKK Cache Deletion',4)~=6 then return end
    local result,err=Manager.delete_registered(list)
    if not result then state.notice='Deletion registry error: '..tostring(err)
    else
      state.notice=string.format('Deleted: %d  Skipped unsafe/offline: %d  Failed: %d',
        result.deleted,result.skipped,result.failed)
      if #result.details>0 and r.ShowConsoleMsg then
        r.ShowConsoleMsg('JKK Cache Manager deletion details:\n'..table.concat(result.details,'\n')..'\n')
      end
      state.selected={};refresh()
    end
  elseif prompt=='compact' then
    if mb('Compact registry journal?\n\n'
      ..'Current registrations are kept; superseded hit/delete history is archived in a dated .backup file.\n'
      ..'No .jkksp files are deleted.\n\nClose the main JKK browser first.',
      'Confirm Registry Compaction',4)~=6 then return end
    local result,err=Manager.compact()
    if not result then state.notice='Compaction refused: '..tostring(err)
    else state.notice=string.format('Compacted: %d events -> %d entries; backup: %s',
      result.before,result.after,tostring(result.backup)) end
    refresh()
  elseif prompt=='report' then
    refresh()
    if not state.inventory then return end
    local report=Manager.report(state.inventory)
    local output=require('storage.generated_reports').output_path('JKK_Cache_Manager_')
    if not output then state.notice='Report folder is unavailable';return end
    local f,err=io.open(output,'wb')
    if not f then state.notice='Report file failed: '..tostring(err);return end
    f:write(report);f:close()
    state.notice='Inventory report saved: '..output
    if type(r.ShowConsoleMsg)=='function' then
      r.ShowConsoleMsg(report:sub(1,10000)..(#report>10000 and '\n[Truncated in console; see saved TXT]\n' or '\n'))
    end
    mb('Read-only report saved to:\n'..output,'JKK Cache Inventory',0)
  end
end
local function begin_table(flags)
  if not r.ImGui_BeginTable then return false end
  return r.ImGui_BeginTable(ctx,'##registry_items',3,flags,0,305,0)
end
local function draw()
  local vars,colors=Theme.ApplyTheme(ctx,1)
  Theme.PushFont(ctx,1,'base')
  if r.ImGui_SetNextWindowSize then
    r.ImGui_SetNextWindowSize(ctx,970,650,r.ImGui_Cond_FirstUseEver and r.ImGui_Cond_FirstUseEver() or 0)
  end
  if r.ImGui_SetNextWindowSizeConstraints then
    r.ImGui_SetNextWindowSizeConstraints(ctx,600,400,16384,16384)
  end
  local visible,open=r.ImGui_Begin(ctx,'JKK CACHE MANAGER##standalone',state.open,Chrome.flags())
  if open~=nil then state.open=open end
  if visible then
    if Chrome.header(ctx,'JKK Cache Manager','cache_manager') then state.open=false end
    r.ImGui_Text(ctx,'JKKSP02 spectrogram caches only | Manual management | No automatic deletion')
    r.ImGui_Text(ctx,'Close the main JKK browser before importing/deleting/compacting.')
    r.ImGui_Separator(ctx)
    local inv=state.inventory
    if not inv then r.ImGui_Text(ctx,'Registry has not been loaded yet.')
    else
      r.ImGui_Text(ctx,string.format('Registered: %d | Valid: %d | Size: %s | Missing/offline: %d | Unsafe: %d',
        inv.count,inv.valid,fmt(inv.bytes),inv.missing,inv.unsafe))
      r.ImGui_Text(ctx,string.format('Original audio unavailable (including offline drives): %d | Journal events: %d',
        inv.source_unavailable,inv.events))
    end
    if r.ImGui_Button(ctx,'Refresh inventory') then refresh() end
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Save TXT report') then state.pending='report' end
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Compact journal (backup)') then state.pending='compact' end
    r.ImGui_Separator(ctx)
    r.ImGui_Text(ctx,'REGISTER EXISTING CACHES - choose a specific peaks/cache folder; scan is recursive')
    if r.ImGui_SetNextItemWidth then r.ImGui_SetNextItemWidth(ctx,-230) end
    local changed,value=r.ImGui_InputText(ctx,'##scan_root',state.root)
    if changed then state.root=value end
    r.ImGui_SameLine(ctx)
    if r.ImGui_Button(ctx,'Browse...') and type(r.JS_Dialog_BrowseForFolder)=='function' then
      local ok,selected,folder=pcall(r.JS_Dialog_BrowseForFolder,'Choose JKK cache parent folder',state.root,'')
      if ok and selected and selected~=0 and type(folder)=='string' and folder~='' then state.root=folder end
    end
    r.ImGui_SameLine(ctx)
    if not state.scan or state.scan.done then
      if r.ImGui_Button(ctx,'Scan folder') then
        local scan,err=Manager.begin_scan(state.root)
        if scan then state.scan=scan;state.notice='Manual folder scan started'
        else state.notice='Cannot scan: '..tostring(err) end
      end
    elseif r.ImGui_Button(ctx,'Cancel scan') then
      state.scan.cancelled=true;state.scan.done=true;state.notice='Scan cancelled; no entries imported'
    end
    r.ImGui_Text(ctx,scan_status())
    if state.scan and state.scan.done and not state.scan.limited and not state.scan.cancelled then
      if r.ImGui_Button(ctx,'Import discovered NEW valid caches') then state.pending='import' end
    end
    if state.scan and #state.scan.errors>0 then
      r.ImGui_Text(ctx,'Scan warnings: '..short(state.scan.errors[1],115))
    end
    r.ImGui_Separator(ctx)
    r.ImGui_Text(ctx,'REGISTERED CACHE LIST | Check paths, then choose a manual action')
    if inv and inv.count>0 then
      local pages=math.max(1,math.ceil(inv.count/PAGE_SIZE))
      r.ImGui_Text(ctx,string.format('Page %d / %d (40 entries per page)',state.page,pages))
      r.ImGui_SameLine(ctx)
      if r.ImGui_Button(ctx,'< Prev') then state.page=math.max(1,state.page-1) end
      r.ImGui_SameLine(ctx)
      if r.ImGui_Button(ctx,'Next >') then state.page=math.min(pages,state.page+1) end
      local flags=0
      for _,n in ipairs({'ScrollY','Borders','RowBg','SizingStretchProp','NoSavedSettings'}) do
        local fn=r['ImGui_TableFlags_'..n]
        if type(fn)=='function' then flags=flags | fn() end
      end
      if begin_table(flags) then
        if r.ImGui_TableSetupColumn then
          local fixed=type(r.ImGui_TableColumnFlags_WidthFixed)=='function'
            and r.ImGui_TableColumnFlags_WidthFixed() or 0
          local stretch=type(r.ImGui_TableColumnFlags_WidthStretch)=='function'
            and r.ImGui_TableColumnFlags_WidthStretch() or 0
          r.ImGui_TableSetupColumn(ctx,'Select',fixed,62)
          r.ImGui_TableSetupColumn(ctx,'Status / Size',fixed,260)
          r.ImGui_TableSetupColumn(ctx,'Cache filename (full path in TXT report)',stretch,1)
          if r.ImGui_TableHeadersRow then r.ImGui_TableHeadersRow(ctx) end
        end
        for i=(state.page-1)*PAGE_SIZE+1, math.min(state.page*PAGE_SIZE,inv.count) do
          local item=inv.entries[i];local id=Manager.normalize(item.cache)
          r.ImGui_TableNextRow(ctx)
          r.ImGui_TableSetColumnIndex(ctx,0)
          local toggle,checked=r.ImGui_Checkbox(ctx,'##cache_'..i,not not state.selected[id])
          if toggle then state.selected[id]=checked end
          r.ImGui_TableSetColumnIndex(ctx,1)
          r.ImGui_Text(ctx,item.status..' | '..fmt(item.size))
          r.ImGui_TableSetColumnIndex(ctx,2)
          r.ImGui_Text(ctx,short(item.cache,106))
        end
        r.ImGui_EndTable(ctx)
      end
      if r.ImGui_Button(ctx,'Delete SELECTED verified caches') then state.pending='delete_selected' end
      r.ImGui_SameLine(ctx)
      if r.ImGui_Button(ctx,'Delete ALL registered verified caches') then state.pending='delete_all' end
    else
      r.ImGui_Text(ctx,'No registered cache paths. Use explicit folder scan to import old caches.')
    end
    r.ImGui_Separator(ctx)
    if state.notice~='' then r.ImGui_TextWrapped(ctx,short(state.notice,260)) end
  end
  r.ImGui_End(ctx)
  Theme.PopFont(ctx)
  r.ImGui_PopStyleVar(ctx,vars)
  r.ImGui_PopStyleColor(ctx,colors)
end
refresh()
local function loop()
  if not state.open then
    if type(r.ImGui_DestroyContext)=='function' then pcall(r.ImGui_DestroyContext,ctx) end
    return
  end
  if state.scan and not state.scan.done then Manager.scan_tick(state.scan,90) end
  local ok,err=xpcall(draw,debug.traceback)
  if not ok then
    if r.ShowConsoleMsg then r.ShowConsoleMsg('JKK Cache Manager UI error:\n'..tostring(err)..'\n') end
    mb('Cache Manager encountered an error. See REAPER console.\n'..tostring(err),'JKK Cache Manager',0)
    return
  end
  if state.pending then
    local pending=state.pending;state.pending=nil
    local good,why=xpcall(function() action(pending) end,debug.traceback)
    if not good then state.notice='Action error: '..tostring(why) end
  end
  if state.open then r.defer(loop) end
end
local meter=loadfile((root.."/../JKK_Shared/Modules/")..'JKK_CallbackMeter.lua')
loop=meter and meter().wrap(r,'JKK_CacheManager',loop) or loop
r.defer(loop)
