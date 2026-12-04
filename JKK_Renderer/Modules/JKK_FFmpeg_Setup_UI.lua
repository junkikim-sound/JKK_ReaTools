-- @noindex
local R=reaper
local M={}
function M.new(core,chrome,theme)
  local self={open=false,message='',last_poll=0}
  local function ko(en,kr) return R.GetExtState('JKK_ReaTools','language')=='ko' and kr or en end
  local function open_location(target)
    if R.CF_ShellExecute then R.CF_ShellExecute(target)
    else
      local explorer=(os.getenv('SystemRoot') or 'C:/Windows')..'/explorer.exe'
      R.ExecProcess('"'..explorer..'" "'..target..'"',-2)
    end
  end
  function self:show() self.open=true;self.message='';self.status=core.status(true) end
  local function presentation(s)
    if s.busy then return 'Installing FFmpeg',ko('Please wait while setup finishes.','설치가 끝날 때까지 잠시 기다려 주세요.'),'cancel'
    elseif s.state=='RECOVERY_REQUIRED' then return 'Installation interrupted',s.message,'none'
    elseif not s.supported then return 'Automatic setup unavailable',ko('Windows x64 and REAPER 7.80 or later are required.','Windows x64와 REAPER 7.80 이상이 필요합니다.'),'none'
    elseif s.state=='RESTART_REQUIRED' then return 'Installation complete',ko('Save your projects and restart REAPER.','프로젝트를 저장하고 REAPER를 재시작해 주세요.'),'none'
    elseif s.state=='ERROR' then
      local msg=s.message or ''
      if msg:find('running scripts is disabled',1,true) or msg:find('not digitally signed',1,true) then
        return 'Manual installation required',ko('Automatic setup was blocked.\n1. Download and extract ffmpeg-9.1-full_build-shared.7z.\n2. Copy all 7 DLLs from bin into UserPlugins.\n3. Restart REAPER.',
          '자동 설치가 차단되어 수동 설치가 필요합니다.\n1. ffmpeg-9.1-full_build-shared.7z를 받아 압축을 푸세요.\n2. bin 폴더의 DLL 7개를 UserPlugins 폴더에 넣으세요.\n3. REAPER를 재시작하세요.'),'manual'
      end
      return 'Setup needs attention',msg,(s.count==0 and not s.any) and 'install' or 'none'
    elseif s.count==7 then return 'FFmpeg is already installed','','none'
    elseif s.any or s.count>0 then return 'Existing libraries need review',ko('A different or incomplete installation was found. Existing files will not be overwritten.','다른 버전이거나 일부만 설치되어 있습니다. 기존 파일은 덮어쓰지 않습니다.'),'none'
    end
    return 'FFmpeg is not installed',ko('Install FFmpeg to enable high-quality MP4 and MOV rendering.','고화질 MP4·MOV 렌더링을 위해 FFmpeg를 설치해 주세요.'),'install'
  end
  function self:draw(ctx)
    if not self.open then return end
    if R.time_precise()-self.last_poll>0.5 then self.status=core.status(true);self.last_poll=R.time_precise() end
    local actual=self.status or core.status()
    local s=actual
    local heading,explanation,action=presentation(s)
    R.ImGui_SetNextWindowSize(ctx,620,420,R.ImGui_Cond_Always())
    local visible=R.ImGui_Begin(ctx,'JKK FFmpeg Setup',true,chrome.flags() | R.ImGui_WindowFlags_NoResize() | R.ImGui_WindowFlags_NoScrollbar() | R.ImGui_WindowFlags_NoScrollWithMouse())
    if visible then
      local close=chrome.header(ctx,'JKK FFmpeg Setup','ffmpeg_setup')
      if close or (R.ImGui_IsWindowFocused(ctx,R.ImGui_FocusedFlags_RootAndChildWindows()) and R.ImGui_IsKeyPressed(ctx,R.ImGui_Key_Escape())
          and not (R.ImGui_IsWindowDocked and R.ImGui_IsWindowDocked(ctx))) then
        if actual.busy then core.cancel();self.message=ko('Cancellation requested.','취소를 요청했습니다.') else self.open=false end
      end
      local frame=R.ImGui_GetFrameHeight(ctx)
      local button_h=frame+14
      local line=R.ImGui_GetTextLineHeightWithSpacing(ctx)
      local gap_x,gap_y=R.ImGui_GetStyleVar(ctx,R.ImGui_StyleVar_ItemSpacing())
      local content_top=R.ImGui_GetCursorPosY(ctx)
      local _,window_h=R.ImGui_GetWindowSize(ctx)
      local footer_y=window_h-button_h-8
      -- The lower information table and action row stay anchored in every state.
      local rows={
        {'Status',heading},
        {'Package','FFmpeg 9.1 Full Shared'},
        {'Download size','59.8 MiB'},
        {'Source / license','Gyan.dev / GPLv3'},
        {'Website','https://www.gyan.dev/ffmpeg/builds/'},
        {'Install location',s.destination},
        {'Environment','REAPER '..R.GetAppVersion()..' / '..R.GetOS()},
        {'Library files',string.format('%d / 7',s.count or 0)},
      }
      local content_w=R.ImGui_GetContentRegionAvail(ctx)
      local cell_x,cell_y=R.ImGui_GetStyleVar(ctx,R.ImGui_StyleVar_CellPadding())
      local details_h=12+line
      for _,row in ipairs(rows) do
        local _,text_h=R.ImGui_CalcTextSize(ctx,row[2],nil,nil,false,math.max(80,content_w-12-125-cell_x*2-2))
        details_h=details_h+math.max(R.ImGui_GetTextLineHeight(ctx),text_h)+cell_y*2
      end
      details_h=self.details_h or details_h
      local status_h=math.max(80,footer_y-content_top-details_h-gap_y-6)
      if R.ImGui_BeginChild(ctx,'##ffmpeg_status',0,status_h,0) then
        local left,top=R.ImGui_GetCursorPos(ctx)
        local width,height=R.ImGui_GetContentRegionAvail(ctx)
        local texts={{heading,true}}
        if explanation~='' and not actual.busy then texts[#texts+1]={explanation} end
        if actual.busy and actual.message~='' then texts[#texts+1]={actual.message} end
        if self.message~='' then texts[#texts+1]={self.message} end
        -- Wrap at character boundaries (including Korean), then center each line.
        local lines={}
        for n,block in ipairs(texts) do
          if n>1 and not actual.busy and action~='manual' then lines[#lines+1]={text=''} end
          for paragraph in (block[1]..'\n'):gmatch('(.-)\n') do
            local current=''
            for _,codepoint in utf8.codes(paragraph) do
              local char=utf8.char(codepoint)
              if current~='' and R.ImGui_CalcTextSize(ctx,current..char)>width-24 then
                lines[#lines+1]={text=current,accent=block[2]};current=char
              else current=current..char end
            end
            lines[#lines+1]={text=current,accent=block[2]}
          end
        end
        local text_h=R.ImGui_GetTextLineHeight(ctx)
        local block_h=#lines*line+(actual.busy and (frame+6) or 0)
        R.ImGui_SetCursorPosY(ctx,top+math.max(0,(height-block_h)/2))
        for _,entry in ipairs(lines) do
          if entry.text=='' then R.ImGui_Dummy(ctx,0,text_h)
          else
            local text_w=R.ImGui_CalcTextSize(ctx,entry.text)
            R.ImGui_SetCursorPosX(ctx,left+math.max(0,(width-text_w)/2))
            if entry.accent then R.ImGui_TextColored(ctx,theme.GetColor('accent'),entry.text)
            else R.ImGui_Text(ctx,entry.text) end
          end
        end
        if actual.busy then
          local stages={CHECKING=1,DOWNLOADING=2,VERIFYING=3,EXTRACTING=4,INSTALLING=5}
          local n=stages[actual.state] or 1
          local progress_w=math.min(280,width-24)
          R.ImGui_SetCursorPosX(ctx,left+(width-progress_w)/2)
          R.ImGui_ProgressBar(ctx,(n-1)/5,progress_w,frame,tostring(n)..' / 5')
        end
        R.ImGui_EndChild(ctx)
      end
      R.ImGui_PushStyleVar(ctx,R.ImGui_StyleVar_WindowPadding(),6,6)
      if R.ImGui_BeginChild(ctx,'##ffmpeg_details',0,details_h,R.ImGui_ChildFlags_AlwaysUseWindowPadding()) then
        R.ImGui_TextColored(ctx,theme.GetColor('accent'),'DETAILS')
        local flags=R.ImGui_TableFlags_BordersInnerH()
        if R.ImGui_BeginTable(ctx,'##ffmpeg_details_table',2,flags) then
          R.ImGui_TableSetupColumn(ctx,'Property',R.ImGui_TableColumnFlags_WidthFixed(),125)
          R.ImGui_TableSetupColumn(ctx,'Value',R.ImGui_TableColumnFlags_WidthStretch())
          for _,row in ipairs(rows) do
            R.ImGui_TableNextRow(ctx);R.ImGui_TableSetColumnIndex(ctx,0);R.ImGui_Text(ctx,row[1])
            R.ImGui_TableSetColumnIndex(ctx,1);R.ImGui_TextWrapped(ctx,row[2])
          end
          R.ImGui_EndTable(ctx)
          self.details_h=R.ImGui_GetCursorPosY(ctx)-gap_y+6
        end
        R.ImGui_EndChild(ctx)
      end
      R.ImGui_PopStyleVar(ctx,1)
      R.ImGui_SetCursorPosY(ctx,footer_y)
      local width=R.ImGui_GetContentRegionAvail(ctx)
      local gap=select(1,R.ImGui_GetStyleVar(ctx,R.ImGui_StyleVar_ItemSpacing()))
      local manual=action=='manual'
      local has_action=action=='install' or action=='cancel'
      local close_w=manual and 90 or 110
      local total=close_w+(has_action and (150+gap) or 0)+(manual and (120+130+gap*2) or 0)
      R.ImGui_SetCursorPosX(ctx,R.ImGui_GetCursorPosX(ctx)+math.max(0,(width-total)/2))
      if has_action then
        theme.PushButton(ctx,action=='cancel' and 'primary' or 'confirm')
        if R.ImGui_Button(ctx,action=='cancel' and 'Cancel setup' or 'Install FFmpeg',150,button_h) then
          if action=='cancel' then core.cancel();self.message=ko('Cancellation requested.','취소를 요청했습니다.')
          else
            local ok,err=core.install()
            self.message=ok and '' or tostring(err)
            self.status=core.status(true)
          end
        end
        theme.PopButton(ctx)
      end
      if manual then
        theme.PushButton(ctx,'confirm')
        if R.ImGui_Button(ctx,'FFmpeg website',120,button_h) then
          open_location('https://github.com/GyanD/codexffmpeg/releases/tag/9.1')
        end
        R.ImGui_SameLine(ctx)
        if R.ImGui_Button(ctx,'UserPlugins folder',130,button_h) then
          R.RecursiveCreateDirectory(actual.destination,0)
          open_location(actual.destination)
        end
        theme.PopButton(ctx)
      end
      if has_action or manual then R.ImGui_SameLine(ctx) end
      R.ImGui_BeginDisabled(ctx,actual.busy)
      if R.ImGui_Button(ctx,'Close',close_w,button_h) then self.open=false end
      R.ImGui_EndDisabled(ctx)
    end
    R.ImGui_End(ctx)
  end
  function self:step() end -- retained for the Renderer and standalone action callers
  return self
end
return M
