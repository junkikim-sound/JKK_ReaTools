-- @noindex
-- Unreal source registration and candidate browser; never gives .uasset to PCM.
local Source=require('audio.unreal_source')
local Chrome=require('ui.window.chrome')
local Catalog=require('ui.project.unreal_catalog')
local Center=require('ui.components.confirm_dialog')
local Folders=require('ui.project.unreal_folders')
local Clipper=require('ui.components.list_clipper')
local M={}
-- EDIT HERE: fixed Add Path dialog and control dimensions.
local ADD_W,ADD_H=580,240
local PATH_W,BROWSE_W,ROW_GAP=380,82,8
local BUTTON_W,BUTTON_H=102,32
local FOLDER_MENU_W=460 -- EDIT HERE: context menu / File Path width
function M.visibility_menu(ctx,state)
  local shown=(state.layout_profiles or {}).show_unreal_project_folder~=false
  if reaper.ImGui_MenuItem(ctx,':: Show Unreal Game Project',nil,shown) then
    state.layout_profiles.show_unreal_project_folder=not shown
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
end
function M.close(state,model,remove_cache)
  Catalog.close(state,remove_cache and model or nil)
  if not remove_cache then return true end -- resident Hide keeps its preview WAVs
  local ok,err=Source.clear_cache()
  if not ok then
    state.notice=err
    if reaper and reaper.ShowConsoleMsg then reaper.ShowConsoleMsg('JKK Unreal cache: '..tostring(err)..'\n') end
  end
  return ok,err
end
local function notice(state,ok,err)
  if not ok and err then state.notice=tostring(err) end
end
local function browse(state)
  state._unreal_add=true
  state._unreal_path=state._unreal_path or ''
end
local function select_source(state,model,path)
  local ok,err=Catalog.select_folder(state,model,path)
  notice(state,ok,err)
end
local function is_selected(state,path)
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='folder' and b.unreal_only and b.unreal_root==path then return true end
  end
  return false
end
local function folder_context_menu(ctx,state,node)
  local r,path=reaper,node.path
  r.ImGui_SetNextWindowSizeConstraints(ctx,FOLDER_MENU_W,0,FOLDER_MENU_W,10000)
  if r.ImGui_BeginPopupContextItem(ctx,'##unreal_source_context') then
    if r.ImGui_Selectable(ctx,':: Refresh') then
      Catalog.invalidate(state);Folders.refresh(state,path)
    end
    if r.ImGui_Selectable(ctx,':: Show in Explorer or Finder') then
      if type(r.CF_ShellExecute)=='function' then r.CF_ShellExecute(path)
      else state.notice='SWS Extension is required to open this folder.' end
    end
    if not node.registered then r.ImGui_BeginDisabled(ctx) end
    if r.ImGui_Selectable(ctx,':: Remove from List') then
      notice(state,Source.remove_root(path))
      Catalog.invalidate(state)
    end
    if not node.registered then r.ImGui_EndDisabled(ctx) end
    r.ImGui_Separator(ctx)
    r.ImGui_TextDisabled(ctx,'File Path')
    r.ImGui_TextWrapped(ctx,path)
    r.ImGui_EndPopup(ctx)
  end
end
local FOLDER_ACTIONS={
  toggle=Folders.toggle,select=select_source,is_selected=is_selected,
  context_menu=folder_context_menu,count=Folders.count,
}
function M.tree(ctx,model,state,h)
  local r=reaper
  local cfg=state.layout_profiles
  if cfg.show_unreal_project_folder==false then return end
  local row_h=h.left_row_height(ctx)
  h.begin_left_row(ctx,row_h)
  if h.draw_toggle(ctx,{has_children=true,root_icon='folder_unreal'},cfg.unreal_folders_expanded) then
    cfg.unreal_folders_expanded=not cfg.unreal_folders_expanded
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
  local hovered=r.ImGui_IsItemHovered(ctx)
  r.ImGui_SameLine(ctx,0,3)
  if r.ImGui_PushStyleColor then r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),0xA9DFFBFF) end
  -- Native Selectable backgrounds cover only the label. Root rows use the
  -- same theme-colored table background as Current Project / Database Folder.
  local native_header=0
  for _,key in ipairs({'ImGui_Col_Header','ImGui_Col_HeaderHovered','ImGui_Col_HeaderActive'}) do
    if r.ImGui_PushStyleColor and r[key] then
      r.ImGui_PushStyleColor(ctx,r[key](),0x00000000)
      native_header=native_header+1
    end
  end
  r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0,0.5)
  h.nudge_root_label(r,ctx)
  local activated=r.ImGui_Selectable(ctx,'Unreal Game Project##unreal_root',false,0,0,row_h-6)
  hovered=r.ImGui_IsItemHovered(ctx) or hovered
  r.ImGui_PopStyleVar(ctx,1)
  if native_header>0 then r.ImGui_PopStyleColor(ctx,native_header) end
  if activated then
    cfg.unreal_folders_expanded=true
    select_source(state,model,nil)
    if state.save_layout_profiles then state.save_layout_profiles() end
  end
  if r.ImGui_PopStyleColor then r.ImGui_PopStyleColor(ctx) end
  if r.ImGui_BeginPopupContextItem(ctx,'##unreal_root_context') then
    M.visibility_menu(ctx,state)
    if r.ImGui_Selectable(ctx,':: Add Unreal Folder...') then browse(state) end
    if r.ImGui_Selectable(ctx,':: Refresh') then Catalog.invalidate(state);Folders.refresh(state) end
    r.ImGui_EndPopup(ctx)
  end
  r.ImGui_TableSetColumnIndex(ctx,1)
  if h.root_action_button(ctx,'Add Path','unreal_add',row_h) then browse(state) end
  local root_selected=false
  for _,b in ipairs(state.filter_blocks or {}) do
    if b.kind=='folder' and b.unreal_only and not b.unreal_root then root_selected=true;break end
  end
  h.highlight_left_row(ctx,root_selected,r.ImGui_IsItemHovered(ctx) or hovered,state)
  if not cfg.unreal_folders_expanded then return end
  local roots=Source.roots()
  -- Expanding the tree must also populate its counts without requiring a
  -- folder selection. Until publication, each folder displays Reading....
  if #roots>0 and not state._unreal_catalog_ready and not state._unreal_catalog_scan then
    Catalog.invalidate(state)
  end
  if #roots==0 then
    h.begin_left_row(ctx,h.left_row_height(ctx))
    local add,over_add=h.draw_left_item_selectable(ctx,'  Add Path...##unreal_empty',row_h)
    h.highlight_left_row(ctx,false,over_add,state)
    if add then browse(state) end
  end
  local rows=Folders.rows(state)
  local function draw_row(i)
    local row=rows[i];if not row then return end
    row.actions=FOLDER_ACTIONS
    h.draw_folder_row(ctx,model,state,row)
  end
  if state._unreal_folder_clipper_ctx~=ctx or not Clipper.is_valid(state._unreal_folder_clipper) then
    state._unreal_folder_clipper=Clipper.create(ctx)
    state._unreal_folder_clipper_ctx=ctx
  end
  if not Clipper.draw(ctx,state._unreal_folder_clipper,#rows,nil,draw_row) then
    for i=1,math.min(#rows,500) do draw_row(i) end
  end
end
function M.dialogs(ctx,state)
  local r=reaper
  if state._unreal_add then r.ImGui_OpenPopup(ctx,'Add Unreal Folder##jkk_unreal_add');state._unreal_add=nil end
  r.ImGui_SetNextWindowSize(ctx,ADD_W,ADD_H,r.ImGui_Cond_Appearing())
  r.ImGui_SetNextWindowSizeConstraints(ctx,ADD_W,ADD_H,ADD_W,ADD_H)
  if r.ImGui_BeginPopupModal(ctx,'Add Unreal Folder##jkk_unreal_add',true,Chrome.flags(r.ImGui_WindowFlags_NoResize())) then
    local close=Chrome.header(ctx,'Add Unreal Folder','unreal_add',state)
    local body_x=r.ImGui_GetCursorPosX(ctx)
    local message=Center.lines(ctx,'Select a project or Content folder.\nThe source is read only; extracted audio stays in JKK user_data.',ADD_W-48)
    local errors=state._unreal_add_error and Center.lines(ctx,state._unreal_add_error,ADD_W-48)
    local lh=r.ImGui_GetTextLineHeight(ctx)
    local frame=r.ImGui_GetFrameHeight(ctx)
    Center.body_start(ctx,#message*lh+12+frame+12+BUTTON_H+(errors and (#errors*lh+8) or 0))
    Center.text_lines(ctx,message)
    r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+12)
    Center.center(ctx,PATH_W+ROW_GAP+BROWSE_W)
    local input_y=r.ImGui_GetCursorPosY(ctx)
    r.ImGui_SetNextItemWidth(ctx,PATH_W)
    local _,value=r.ImGui_InputText(ctx,'##unreal_folder_path',state._unreal_path or '')
    state._unreal_path=value
    r.ImGui_SameLine(ctx,0,ROW_GAP)
    if r.ImGui_Button(ctx,'Browse...',BROWSE_W,frame) then
      if r.JS_Dialog_BrowseForFolder then
        local ok,result,path=pcall(r.JS_Dialog_BrowseForFolder,'Select Unreal project or Content folder',value,'')
        if ok and result and result~=0 and type(path)=='string' then state._unreal_path=path end
      else state._unreal_add_error='Paste the folder path, or install js_ReaScriptAPI to browse.' end
    end
    r.ImGui_SetCursorPosX(ctx,body_x)
    r.ImGui_SetCursorPosY(ctx,input_y+frame+12)
    if errors then
      Center.text_lines(ctx,errors)
      r.ImGui_SetCursorPosY(ctx,r.ImGui_GetCursorPosY(ctx)+8)
    end
    Center.center(ctx,BUTTON_W*2+ROW_GAP)
    local styled=state.theme and type(state.theme.PushButton)=='function' and
      type(state.theme.PopButton)=='function' and pcall(state.theme.PushButton,ctx,'confirm')
    local add_path=r.ImGui_Button(ctx,'Add Path',BUTTON_W,BUTTON_H)
    if styled then state.theme.PopButton(ctx) end
    if add_path then
      local ok,err=Source.add_root(state._unreal_path)
      if ok then
        state.layout_profiles.unreal_folders_expanded=true
        Catalog.invalidate(state)
        if state.save_layout_profiles then state.save_layout_profiles() end
        state._unreal_add_error=nil;r.ImGui_CloseCurrentPopup(ctx)
      else state._unreal_add_error=err end
    end
    r.ImGui_SameLine(ctx,0,ROW_GAP)
    local cancel=r.ImGui_Button(ctx,'Cancel##unreal_add_cancel',BUTTON_W,BUTTON_H)
    local focused=r.ImGui_IsWindowFocused(ctx,r.ImGui_FocusedFlags_RootAndChildWindows())
    local escape=focused and r.ImGui_IsKeyPressed(ctx,r.ImGui_Key_Escape(),false)
    if escape then state._unreal_escape_held=true end
    if close or cancel or escape then
      state._unreal_add_error=nil
      r.ImGui_CloseCurrentPopup(ctx)
    end
    r.ImGui_EndPopup(ctx)
  end
end
return M
