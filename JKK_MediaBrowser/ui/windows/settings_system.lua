-- @noindex
local T=require('ui.i18n').T -- JKK i18n: long explanatory text only
-- JKK Media Browser | Settings > System
-- Dependency status, database engine state and setup actions
-- (docs/INSTALL_SETUP_SPEC.md §4). The status is checked when the tab is
-- first shown and on Refresh, never every frame. Native dialogs (wizard,
-- copy confirmation) run in after_window, outside the Settings window.
local Deps=require('setup.dependencies')
local Installer=require('setup.extension_installer')
local Grid=require('ui.windows.settings_table')
local M={}
-- EDIT HERE: dependency table column widths (pixels). Status takes the rest.
local COLUMNS={component=150,type=105,required=80,detected=120,action=170,status_min=150}
local ENV_LABEL_WIDTH=230
local ROOT=(debug.getinfo(1,'S').source:sub(2):gsub('\\','/')):match('^(.*)/ui/windows/[^/]+$')
M.ROOT=ROOT

local function tab(state)
  state._system_tab=state._system_tab or {}
  return state._system_tab
end
local function engine_pref(state)
  local cfg=state.layout_profiles
  return cfg and cfg.database_engine or 'auto'
end
function M.refresh(state)
  local s=tab(state)
  local ok,report=pcall(Deps.check,reaper,{script_dir=ROOT,engine_pref=engine_pref(state),full=true})
  if ok then s.report=report;s.error=nil else s.error=tostring(report) end
  s.checked=true
  return ok
end
local function heading(ctx,state,text)
  local theme=state.theme
  local pushed=theme and type(theme.PushText)=='function' and type(theme.PopText)=='function'
  if pushed then theme.PushText(ctx,'accent') end
  reaper.ImGui_Text(ctx,text)
  if pushed then theme.PopText(ctx) end
end
local function button(ctx,state,label,style,width,height)
  local theme=state.theme
  local pushed=style and theme and type(theme.PushButton)=='function' and type(theme.PopButton)=='function'
  if pushed then theme.PushButton(ctx,style) end
  local clicked=reaper.ImGui_Button(ctx,label,width or 0,height or 0)
  if pushed then theme.PopButton(ctx) end
  return clicked
end
local function tooltip(ctx,text)
  local r=reaper
  if text and text~='' and r.ImGui_IsItemHovered and r.ImGui_IsItemHovered(ctx) and r.ImGui_SetTooltip then
    r.ImGui_SetTooltip(ctx,text)
  end
end
local function wrapped(ctx,text)
  local r=reaper
  if type(r.ImGui_TextWrapped)=='function' then r.ImGui_TextWrapped(ctx,text) else r.ImGui_Text(ctx,text) end
end
local function available_width(ctx)
  local w=reaper.ImGui_GetContentRegionAvail and reaper.ImGui_GetContentRegionAvail(ctx)
  return tonumber(w) or 900
end
local function status_text(ctx,state,it)
  local label=Deps.STATUS_LABEL[it.status] or tostring(it.status)
  local warn=not (it.status=='ready' or it.status=='info')
  local theme=state.theme
  local pushed=warn and theme and type(theme.PushText)=='function' and type(theme.PopText)=='function'
  if pushed then theme.PushText(ctx,'accent') end
  reaper.ImGui_Text(ctx,label)
  if pushed then theme.PopText(ctx) end
  tooltip(ctx,Deps.detail(it))
end

-- Action buttons only queue work; dialogs and file copies run after_window.
local function action_cell(ctx,state,s,report,it)
  local r=reaper
  local drew=false
  local function same_line() if drew then r.ImGui_SameLine(ctx,0,6) end;drew=true end
  if it.extension then
    local action=it.plan and it.plan.action
    local labels={install='Install',update='Update',replace='Replace'}
    if labels[action] then
      same_line()
      if button(ctx,state,labels[action]..'##system_copy_'..it.id,action=='replace' and nil or 'confirm') then
        s.pending={kind='copy',id=it.id}
      end
      tooltip(ctx,T('Copies the extension bundled with this browser into REAPER\'s UserPlugins folder after you confirm. Restart REAPER afterwards.'))
    elseif action=='pending_restart' then
      same_line();r.ImGui_Text(ctx,'Restart REAPER')
    elseif not Deps.is_ready(it) and it.status~='unsupported' and report.reapack and it.reapack_filter then
      same_line()
      if button(ctx,state,'ReaPack##system_reapack_'..it.id) then
        pcall(r.ReaPack_BrowsePackages,it.reapack_filter)
      end
    end
  elseif not Deps.is_ready(it) and it.status~='info' then
    if report.reapack and it.reapack_filter then
      same_line()
      if button(ctx,state,'ReaPack##system_reapack_'..it.id,'confirm') then
        pcall(r.ReaPack_BrowsePackages,it.reapack_filter)
      end
      tooltip(ctx,string.format(T('Opens the ReaPack package browser filtered to "%s". Install the package there, then restart REAPER.'),it.reapack_filter))
    end
    if it.url then
      same_line()
      if button(ctx,state,'Website##system_url_'..it.id) then s.pending={kind='url',url=it.url} end
      tooltip(ctx,it.url)
    end
  end
  if not drew then r.ImGui_TextDisabled(ctx,'-') end
end

local function engine_rows(ctx,state,model,report)
  local r=reaper
  local names={auto=T('Auto (SQLite if installed)'),sqlite='SQLite',filelist='FileList (legacy)'}
  local pref=engine_pref(state)
  local active=model and model.engine
  local rows={
    {'REAPER',(report.by_id.reaper.detected~='' and report.by_id.reaper.detected or 'Unknown')},
    {'OS',(report.os and report.os~='' and report.os or 'Unknown')},
    {'Database engine (setting)',names[pref] or names.auto},
    {T('Current database'),active=='sqlite' and T('High-speed database')..' (SQLite)'
      or (active=='filelist' and T('Standard database')..' (FileList)' or 'Unknown')},
  }
  local reason
  if active=='filelist' and pref~='filelist' then
    reason=(model and model.engine_notice) or (report.engine and report.engine.reason)
      or T('The high-speed database starts after REAPER is restarted.')
  elseif active=='sqlite' and pref=='filelist' then
    reason=T('The engine setting changes when JKK Media Browser starts again.')
  end
  if reason then rows[#rows+1]={T('Fallback reason'),T(tostring(reason))} end
  rows[#rows+1]={'UserPlugins',Installer.userplugins_dir(r) or 'Unknown'}
  for _,row in ipairs(rows) do
    Grid.next(ctx,2)
    Grid.cell(ctx,1);r.ImGui_Text(ctx,row[1])
    Grid.cell(ctx,2);r.ImGui_Text(ctx,row[2])
    if row[1]=='UserPlugins' then tooltip(ctx,row[2]) end
  end
end

function M.draw(ctx,state,model)
  local r=reaper
  local s=tab(state)
  if not s.checked then M.refresh(state) end
  heading(ctx,state,'SYSTEM')
  wrapped(ctx,T('Checks the extensions JKK Media Browser uses. The status is checked when JKK starts and when you press Refresh, not continuously.'))
  r.ImGui_Spacing(ctx)
  local gap=8
  local width=(available_width(ctx)-2*gap)/3
  local height=math.max(34,(r.ImGui_GetFrameHeight and r.ImGui_GetFrameHeight(ctx) or 24)+10)
  if button(ctx,state,'Refresh##system_refresh',nil,width,height) then
    M.refresh(state)
    s.notice=T('Dependency status refreshed.')
  end
  r.ImGui_SameLine(ctx,0,gap)
  if button(ctx,state,'Open setup wizard##system_wizard',nil,width,height) then s.pending={kind='wizard'} end
  tooltip(ctx,T('Step-by-step setup: ReaImGui, SWS, js_ReaScriptAPI, JKK SQLite and JKK FileDrag. Nothing is installed without your confirmation.'))
  r.ImGui_SameLine(ctx,0,gap)
  if button(ctx,state,'Reset startup warnings##system_reset_warnings',nil,width,height) then
    local ok,err=Deps.reset_warnings(r)
    s.notice=ok and T('Startup warnings will be shown again the next time JKK Media Browser starts.') or tostring(err)
  end
  tooltip(ctx,T('Shows the startup notice about missing recommended components again, even if you chose not to see it.'))
  local report=s.report
  if s.notice then r.ImGui_TextDisabled(ctx,s.notice) end
  if s.error then wrapped(ctx,T('Dependency check failed: ')..s.error) end
  if not report then return end
  r.ImGui_Spacing(ctx)

  local avail=available_width(ctx)
  local side=state._settings_side_margin_px or 150
  local inner_w=math.max(300,avail-48)
  local label_w=math.min(ENV_LABEL_WIDTH,math.max(165,math.floor(inner_w*0.35)))
  heading(ctx,state,'ENVIRONMENT')
  if Grid.begin(ctx,'##settings_system_env',{'Item','Value'},{label_w,math.max(100,inner_w-label_w)},nil,
      {hide_headers=true,side_margin=side,compact=true,scroll_x=false}) then
    engine_rows(ctx,state,model,report)
    Grid.finish(ctx)
  end

  heading(ctx,state,'DEPENDENCIES')
  -- Status is the flexible second column: the side inset is taken from it.
  local inset=math.max(0,math.min(side,math.floor((avail-820)/2)))
  local fixed=COLUMNS.component+COLUMNS.type+COLUMNS.required+COLUMNS.detected+COLUMNS.action
  local budget=avail-6*14-16 -- Compact cell padding and table borders.
  local status_w=math.max(COLUMNS.status_min,budget-fixed)
  local widths={COLUMNS.component,status_w,COLUMNS.type,COLUMNS.required,COLUMNS.detected,COLUMNS.action}
  local scale=math.min(1,budget/(fixed+status_w))
  for i,w in ipairs(widths) do widths[i]=math.floor(w*scale) end
  if Grid.begin(ctx,'##settings_system_deps',{'Component','Status','Type','Required','Detected','Action'},
      widths,nil,{side_margin=inset,compact=true,scroll_x=false}) then
    for _,it in ipairs(report.items) do
      if it.status~='info' then
        Grid.next(ctx)
        Grid.cell(ctx,1);r.ImGui_Text(ctx,it.name)
        Grid.cell(ctx,2);status_text(ctx,state,it)
        Grid.cell(ctx,3);r.ImGui_Text(ctx,Deps.LEVEL_LABEL[it.level] or it.level)
        Grid.cell(ctx,4);r.ImGui_Text(ctx,it.required_version~='' and it.required_version or '-')
        Grid.cell(ctx,5);r.ImGui_Text(ctx,it.detected~='' and it.detected or 'Unknown')
        if it.bundled_version and it.bundled_version~='' then
          tooltip(ctx,T('Bundled with this browser:')..' '..it.bundled_version)
        end
        Grid.cell(ctx,6);action_cell(ctx,state,s,report,it)
      end
    end
    Grid.finish(ctx)
  end
  -- Details as text, so the state never depends on colour alone.
  for _,it in ipairs(report.items) do
    if it.status~='info' and it.status~='ready' then
      wrapped(ctx,it.name..': '..Deps.detail(it))
    end
  end
  r.ImGui_Spacing(ctx)
  heading(ctx,state,'MAINTENANCE')
  wrapped(ctx,T('Cache cleanup and the settings reset are in Settings > Cache & Data. Uninstall and full cleanup tools are planned for a later update.'))
end

function M.after_window(state)
  local s=state._system_tab
  if not s or not s.pending then return end
  local request=s.pending;s.pending=nil
  local r=reaper
  local Wizard=require('setup.wizard')
  local opts={script_dir=ROOT,engine_pref=engine_pref(state)}
  if request.kind=='wizard' then
    local ok,result=pcall(Wizard.run,r,opts)
    M.refresh(state)
    if not ok then s.notice=T('Setup wizard failed: ')..tostring(result)
    elseif result.restart then s.notice=T('Restart REAPER to finish the setup.')
    else s.notice=T('Setup wizard finished.') end
  elseif request.kind=='copy' then
    local it=s.report and s.report.by_id[request.id]
    if not (it and it.extension) then return end
    local ctx=Wizard.context(r,opts)
    ctx.allow_replace=true
    local result={copied={},failed={},reapack_filters={},notes={},restart=false}
    local ok,outcome,info=pcall(Wizard.offer_extension,ctx,it,result,Installer.plan(r,it.extension,ROOT))
    M.refresh(state)
    if not ok then s.notice=T('Copy failed: ')..tostring(outcome)
    elseif outcome=='copied' then s.notice=string.format(T('%s copied. Restart REAPER to load it.'),it.name)
    elseif outcome=='failed' then s.notice=T('Copy failed: ')..tostring(info)
    elseif result.notes[1] then s.notice=result.notes[1] end
  elseif request.kind=='url' then
    pcall(Wizard.show_url,Wizard.context(r,opts),request.url)
  end
end
return M
