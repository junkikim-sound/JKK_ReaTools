--========================================================
-- @description JKK Renderer
-- @author Junki Kim
-- @version 1.1.1
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses),
--   including the FFmpeg Setup window.
--   Rebuild the Rename Tab popup on the shared borderless header/modal pattern.
--   Add FFmpeg H.264 high-quality MP4 and MJPEG with 24-bit PCM MOV render presets.
--   Add the FFmpeg Setup action with detection and Windows installation support.
-- @provides
--   [nomain] Modules/JKK_Renderer_Queue.lua
--   [main] JKK_FFmpeg_Setup.lua
--   [nomain] Modules/JKK_Renderer_Video.lua
--   [nomain] Modules/JKK_FFmpeg_Core.lua
--   [nomain] Modules/JKK_FFmpeg_Setup_UI.lua
--   [nomain] Modules/ffmpeg_manifest.json
--   [nomain] Modules/install_ffmpeg_windows.ps1
-- @about
--   Install JKK Shared alongside this package.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "renderer", debug.getinfo(1, "S").source:sub(2))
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
if not shared_deps.require_reaimgui() then return end

local r = reaper

-- 토글 액션: 실행 중에는 액션 State가 On, 다시 실행하면 창이 닫힘 (다중 인스턴스 방지)
if reaper.set_action_options then reaper.set_action_options(1 | 4) end
reaper.atexit(function()
    if reaper.set_action_options then reaper.set_action_options(8) end
end)

-- Renamer와 동일한 UCS / Wildcard 데이터 모듈을 사용한다.
local script_info = debug.getinfo(1, 'S')
local script_path = script_info.source:match([[^@?(.*[\/])]]) or ""
local Undo = dofile(script_path .. "../JKK_Shared/Modules/JKK_UndoLabels.lua")
local function LoadListModule(filename, directory)
  local ok, result = pcall(dofile, (directory or jkk_shared_dir) .. filename)
  if ok and type(result) == "table" then return result end
  return {}
end
local w_list = LoadListModule("JKK_Renamer_WildcardList.lua")
local ucs_list = LoadListModule("JKK_Renamer_UCSList.lua")
local sel_mgr = LoadListModule("JKK_SelectionManager.lua")
local MiniPopup = LoadListModule("JKK_MiniPopup.lua")
assert(type(MiniPopup.Draw) == "function", "JKK_MiniPopup.lua missing. Reinstall JKK Shared.")
local WindowChrome = LoadListModule("JKK_WindowChrome.lua")
assert(type(WindowChrome.header) == "function", "JKK_WindowChrome.lua missing. Reinstall JKK Shared.")
local RenderQueue = LoadListModule("JKK_Renderer_Queue.lua", script_path .. "Modules/")
assert(type(RenderQueue.New) == "function", "JKK_Renderer_Queue.lua missing. Reinstall JKK Renderer.")
local queue = RenderQueue.New()
local Video = dofile(script_path .. 'Modules/JKK_Renderer_Video.lua')
local FFmpeg = dofile(script_path .. 'Modules/JKK_FFmpeg_Core.lua')
local queue_run = nil  -- { ids = {...}, pos = 1, folders = {}, stop = false } while the JKK queue is rendering
local pending_video_render = nil

-- Record stages outside the user's project so a native-render stall can be located.
local function TraceVideoRender(stage)
  local temp = os.getenv('TEMP') or os.getenv('TMP')
  if not temp then return end
  local f = io.open(temp .. '/JKK_Renderer_video.log', 'a')
  if f then f:write(os.date('%Y-%m-%d %H:%M:%S') .. ' ' .. stage .. '\n'); f:close() end
end

local ctx = r.ImGui_CreateContext("JKK_Render")
local font = r.ImGui_CreateFont('Arial', 14)
local font_btn = r.ImGui_CreateFont('Arial', 18)
r.ImGui_Attach(ctx, font)
r.ImGui_Attach(ctx, font_btn)

-- Renamer와 동일한 Tab 자동완성 / 위아래 화살표 선택 콜백
--  + 미니 팝업에서 고른 뒤: 전체 선택 없이 커서를 맨 오른쪽 끝에 둔다 (caret_end 프레임 동안)
--    입력창이 켜진 채라면 replace_once로 텍스트도 직접 교체한다
local completion_callback = r.ImGui_CreateFunctionFromEEL([[
EventFlag == InputTextFlags_CallbackCompletion ? (
    tab_requested = 1;
);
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
r.ImGui_Attach(ctx, completion_callback)
r.ImGui_Function_SetValue(completion_callback, "InputTextFlags_CallbackCompletion",
  r.ImGui_InputTextFlags_CallbackCompletion())
r.ImGui_Function_SetValue(completion_callback, "InputTextFlags_CallbackHistory",
  r.ImGui_InputTextFlags_CallbackHistory())
r.ImGui_Function_SetValue(completion_callback, "InputTextFlags_CallbackAlways",
  r.ImGui_InputTextFlags_CallbackAlways())
r.ImGui_Function_SetValue(completion_callback, "replace_once", 0)
r.ImGui_Function_SetValue(completion_callback, "caret_end", 0)
r.ImGui_Function_SetValue(completion_callback, "Key_UpArrow", r.ImGui_Key_UpArrow())
r.ImGui_Function_SetValue(completion_callback, "Key_DownArrow", r.ImGui_Key_DownArrow())
r.ImGui_Function_SetValue(completion_callback, "tab_requested", 0)
r.ImGui_Function_SetValue(completion_callback, "up_requested", 0)
r.ImGui_Function_SetValue(completion_callback, "down_requested", 0)

-- File name 입력창 자동완성 상태 및 팝업 유지 관련 변수
local file_input_set_focus = true
local select_all_on_initial_file_focus = true
local popup_dismissed = false
local suppress_initial_autocomplete = true
local popup_was_open = false
local popup_rect = nil
local popup_sel_idx = 1

-- Queue panel open/close animation (0 = hidden, 1 = fully open)
local QUEUE_ANIM_DURATION = 0.18
local queue_anim = nil
local queue_anim_time = nil

-- 미니 팝업 (! / # / $) : JKK_Search와 같은 모양 (Modules/JKK_MiniPopup.lua)
local mini_popup_state = {}
local popup_scroll_to_sel = false
local last_popup_key = nil
local esc_dismissed_popup = false

-- 팝업에서 고른 결과를 파일 이름 입력창에 넣는다: 띄어쓰기 없음, 전체 선택 없이 커서는 맨 끝
local function SetFilePatternFromPopup(tab, new_text)
  tab.file_pattern = new_text
  if r.ImGui_Function_SetValue_String then
    r.ImGui_Function_SetValue_String(completion_callback, "#replace_text", new_text)
    r.ImGui_Function_SetValue(completion_callback, "replace_once", 1)
  end
  r.ImGui_Function_SetValue(completion_callback, "caret_end", 3)
  popup_dismissed = true
  file_input_set_focus = true
end

-- =======================================================
-- Preview Cache
-- =======================================================
local cached_targets = {}
local cached_previews = {}

-- =======================================================
-- Theme Module Integration
-- =======================================================
local theme_path = script_path .. "../JKK_Shared/Modules/JKK_Theme_Core.lua"
if not r.file_exists(theme_path) then
  theme_path = r.GetResourcePath() .. "/Scripts/JKK_ReaTools/JKK_Shared/Modules/JKK_Theme_Core.lua"
end

local theme = r.file_exists(theme_path) and dofile(theme_path) or {}
local FFmpegSetup = dofile(script_path .. 'Modules/JKK_FFmpeg_Setup_UI.lua').new(FFmpeg, WindowChrome, theme)
local ApplyTheme = theme.ApplyTheme or function(ctx) return 0, 0 end
local PushButton = theme.PushButton or function(ctx, kind)
  if kind == "confirm" then
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Button(), 0x24866FFF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonHovered(), 0x2A9A80FF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonActive(), 0x1B6B58FF)
  elseif kind == "highlight" then
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Button(), 0xFFEA70FF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonHovered(), 0xEFE060FF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonActive(), 0xDFD050FF)
  else
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Button(), 0x233C4FFF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonHovered(), 0x435665FF)
    r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonActive(), 0x042239FF)
  end
end
local PopButton = theme.PopButton or function(ctx)
  r.ImGui_PopStyleColor(ctx, 3)
end
local GetColor = theme.GetColor or function(role)
  if role == "accent" or role == "text_accent" then return 0xE3DB8EFF end
  if role == "slider" or role == "accent_main" then return 0x068FC3FF end
  if role == "btn_primary" then return 0x233C4FFF end
  return 0xEDEDEDFF
end
local PushText = theme.PushText or function(ctx, role)
  r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Text(), GetColor(role))
end
local PopText = theme.PopText or function(ctx)
  r.ImGui_PopStyleColor(ctx, 1)
end

-- Format Lists
local src_list = " Master mix\0 Selected tracks (stems)\0 Selected Regions (Matrix)\0 Selected Regions (Time Selection)\0 Selected media items (Grouped)\0 Selected media items (Separately)\0"
local bnd_list = " Entire project\0 Time selection\0"
local sr_values = {8000, 11025, 16000, 22050, 32000, 44100, 48000, 88200, 96000, 176400, 192000}
local format_list = " WAV\0 AIFF\0 FLAC\0 MP3\0 OGG Opus\0 OGG Vorbis\0 Video (MP4)\0 Video (MOV)\0"

-- # 단축어: 콤보박스 값 변경용. 설명(desc)도 검색 대상에 포함한다.
local render_shortcuts = {
  {insert="#srcmaster", cat="Source", sub="Source", name="Master mix", desc="Render the complete master mix"},
  {insert="#srcstem", cat="Source", sub="Source", name="Selected tracks (stems)", desc="Render selected tracks as stems"},
  {insert="#srcregionts", cat="Source", sub="Source", name="Selected Regions (Matrix)", desc="Render regions enabled in the Region Render Matrix"},
  {insert="#srcregiontime", cat="Source", sub="Source", name="Selected Regions (Time Selection)", desc="Render regions overlapping the current time selection"},
  {insert="#srcitemgrp", cat="Source", sub="Source", name="Selected media items (Grouped)", desc="Render selected media items as a group"},
  {insert="#srcitemsp", cat="Source", sub="Source", name="Selected media items (Separately)", desc="Render selected media items separately"},

  {insert="#bndwhole", cat="Bounds", sub="Bounds", name="Entire project", desc="Render the entire project"},
  {insert="#bndtime", cat="Bounds", sub="Bounds", name="Time selection", desc="Render only the current time selection"},

  {insert="#chauto", cat="Channels", sub="Channels", name="Auto (Follow Source)", desc="Automatically follow the source track channel count"},
  {insert="#chmono", cat="Channels", sub="Channels", name="Mono", desc="Render one output channel"},
  {insert="#chstereo", cat="Channels", sub="Channels", name="Stereo", desc="Render two output channels"},
  {insert="#ch3", cat="Channels", sub="Channels", name="3 channels", desc="Render three output channels"},
  {insert="#ch4", cat="Channels", sub="Channels", name="4 channels", desc="Render four output channels"},
  {insert="#ch5", cat="Channels", sub="Channels", name="5 channels", desc="Render five output channels"},
  {insert="#ch6", cat="Channels", sub="Channels", name="6 channels", desc="Render six output channels"},
  {insert="#ch7", cat="Channels", sub="Channels", name="7 channels", desc="Render seven output channels"},
  {insert="#ch8", cat="Channels", sub="Channels", name="8 channels", desc="Render eight output channels"},
  {insert="#ch9", cat="Channels", sub="Channels", name="9 channels", desc="Render nine output channels"},

  {insert="#rateauto", cat="Sample Rate", sub="Rate", name="Auto (Follow Source)", desc="Automatically follow the source item sample rate"},
  {insert="#rate8000", cat="Sample Rate", sub="Rate", name="8000 Hz", desc="Set sample rate to 8000 Hz"},
  {insert="#rate11025", cat="Sample Rate", sub="Rate", name="11025 Hz", desc="Set sample rate to 11025 Hz"},
  {insert="#rate16000", cat="Sample Rate", sub="Rate", name="16000 Hz", desc="Set sample rate to 16000 Hz"},
  {insert="#rate22050", cat="Sample Rate", sub="Rate", name="22050 Hz", desc="Set sample rate to 22050 Hz"},
  {insert="#rate32000", cat="Sample Rate", sub="Rate", name="32000 Hz", desc="Set sample rate to 32000 Hz"},
  {insert="#rate44100", cat="Sample Rate", sub="Rate", name="44100 Hz", desc="Set sample rate to 44100 Hz"},
  {insert="#rate48000", cat="Sample Rate", sub="Rate", name="48000 Hz", desc="Set sample rate to 48000 Hz"},
  {insert="#rate88200", cat="Sample Rate", sub="Rate", name="88200 Hz", desc="Set sample rate to 88200 Hz"},
  {insert="#rate96000", cat="Sample Rate", sub="Rate", name="96000 Hz", desc="Set sample rate to 96000 Hz"},
  {insert="#rate176400", cat="Sample Rate", sub="Rate", name="176400 Hz", desc="Set sample rate to 176400 Hz"},
  {insert="#rate192000", cat="Sample Rate", sub="Rate", name="192000 Hz", desc="Set sample rate to 192000 Hz"},

  {insert="#fwav", cat="Format", sub="Format", name="WAV", desc="Select WAV audio format"},
  {insert="#fmp3", cat="Format", sub="Format", name="MP3", desc="Select MP3 audio format"},
  {insert="#faiff", cat="Format", sub="Format", name="AIFF", desc="Select AIFF audio format"},
  {insert="#fflac", cat="Format", sub="Format", name="FLAC", desc="Select FLAC audio format"},
  {insert="#fogg", cat="Format", sub="Format", name="OGG Vorbis", desc="Select OGG Vorbis audio format"},
  {insert="#fopus", cat="Format", sub="Format", name="OGG Opus", desc="Select OGG Opus audio format"},
  {insert="#fmp4", cat="Format", sub="Format", name="Video (MP4)", desc="Select MP4 video format"},
  {insert="#fmov", cat="Format", sub="Format", name="Video (MOV)", desc="Select MOV video format"},

  {insert="#b8", cat="Bit Depth", sub="Bit depth", name="8-bit PCM", desc="Select 8-bit PCM bit depth; switches to WAV if needed"},
  {insert="#b16", cat="Bit Depth", sub="Bit depth", name="16-bit PCM", desc="Select 16-bit PCM bit depth; switches to WAV if needed"},
  {insert="#b32", cat="Bit Depth", sub="Bit depth", name="32-bit PCM", desc="Select 32-bit integer PCM bit depth; switches to WAV if needed"},
  {insert="#b32f", cat="Bit Depth", sub="Bit depth", name="32-bit Float", desc="Select 32-bit floating-point bit depth; switches to WAV if needed"},
  {insert="#b64f", cat="Bit Depth", sub="Bit depth", name="64-bit Float", desc="Select 64-bit floating-point bit depth; switches to WAV if needed"},
}

-- 미니 팝업 열 정렬 (모든 행이 같은 열 위치, 열 너비는 전체 목록 기준이라 입력 중에도 고정)
--   $ : 와일드카드 | 이름 .................. 설명(오른쪽 정렬)
--   # : 단축어     | 설정 .................. 설명(오른쪽 정렬)
--   ! : CatID ............... | Category | SubCategory   (설명은 툴팁)
local popup_columns = nil
local function PopupColumns()
  if popup_columns then return popup_columns end
  local function Field(list, key)
    local out = {}
    for _, item in ipairs(list) do out[#out + 1] = tostring(item[key] or "") end
    return out
  end
  popup_columns = {
    ["$"] = { { samples = Field(w_list, "insert") }, { samples = Field(w_list, "name"), color = "muted" } },
    ["#"] = { { samples = Field(render_shortcuts, "insert") }, { samples = Field(render_shortcuts, "name"), color = "muted" } },
    ["!"] = { { samples = Field(ucs_list, "insert"), flex = true }, { samples = Field(ucs_list, "cat") },
              { samples = Field(ucs_list, "sub"), color = "muted" } },
  }
  return popup_columns
end

local function PopupPalette()
  local function Role(role, fallback)
    if theme.GetColor then
      local ok, c = pcall(theme.GetColor, role)
      if ok and type(c) == "number" then return c end
    end
    return fallback
  end
  return MiniPopup.Palette(Role("base_bg", 0x1E1E22FF), Role("control_bg", nil),
    Role("text_main", 0xEDEDEDFF), Role("accent_main", GetColor("accent")))
end

local vid_size_list = " UHD (3840 x 2160)\0 QHD (2560 x 1440)\0 FHD (1920 x 1080)\0 HD (1024 x 720)\0 SD (640 x 480)\0"
local vid_sizes_w = {3840, 2560, 1920, 1024, 640}
local vid_sizes_h = {2160, 1440, 1080, 720, 480}

local vid_fps_list = " 24fps\0 25fps\0 29.97fps\0 50fps\0 59.94fps\0 60fps\0"
local vid_fps_vals = {24, 25, 29.97, 50, 59.94, 60}

local fade_shape_names = {
  "Linear",
  "Inverted quadratic",
  "Quadratic",
  "Inverted quartic",
  "Quartic",
  "Cosine S-curve",
  "Quartic S-curve"
}

-- =======================================================
-- Project Directory Resolution Helper
-- =======================================================
local function GetCurrentProjectFolder()
  local _, proj_fn = r.EnumProjects(-1)
  if proj_fn and proj_fn ~= "" then
    local dir = proj_fn:match("(.+)[/\\]")
    if dir and dir ~= "" then return dir end
  end
  return r.GetProjectPath("")
end

local function IsAbsolutePath(path)
  if not path or path == "" then return false end
  if path:match("^%a:[/\\]") then return true end
  if path:match("^[/\\]") then return true end
  return false
end

local function ResolveOutputDirectory(raw_dir)
  local proj_dir = GetCurrentProjectFolder()
  local trimmed = (raw_dir or ""):match("^%s*(.-)%s*$")
  if trimmed == "" then
    return proj_dir .. "\\Rendered", true, false
  end
  if IsAbsolutePath(trimmed) then
    return trimmed, false, false
  end
  local rel = trimmed:gsub("^[/\\]+", "")
  local sep = proj_dir:find("\\") and "\\" or "/"
  rel = rel:gsub("[/\\]", sep)
  return proj_dir .. sep .. rel, false, true
end

-- 탭 기본 데이터 생성
local function CreateDefaultTabState(name)
  return {
    name = name or "Render 1",
    render_source = 0,
    render_bounds = 0,
    bounds_start = 0.0,
    bounds_end = 0.0,
    sr_idx = 7,       -- 7 = 48000 (0 = Auto)
    custom_sr = 48000,
    channels = 2,     -- 2 = Stereo (0 = Auto)
    format_idx = 0,
    bit_depth_idx = 2,
    opus_bitrate = 256,
    vorbis_quality = 0.80,
    vid_size_idx = 2,
    vid_fps_idx = 5,
    vid_quality = 2,
    vid_encoder = 'ffmpeg',
    file_directory = "",
    file_pattern = "$item",
    enable_pad_start = false,
    pad_start_len = 0.000,
    enable_tail = false,
    tail_len = 1.000,
    enable_fadein = false,
    fadein_len = 0.000,
    fadein_shape = 0,
    enable_fadeout = false,
    fadeout_len = 0.000,
    fadeout_shape = 0,
    enable_norm = false,
    norm_val = -24.0,
    enable_limit = false,
    limit_val = 0.0,
    via_master = false,
    embed_take_marker = false,
    preserve_meta = false,
    embed_meta = false,
    auto_close = false,
    add_to_proj = false,
    add_to_queue = false,
    enter_to_render = false,
    open_folder = false,
  }
end

local tabs = { CreateDefaultTabState("Default") }
local favorites = {}
local active_tab_idx = 1
local pending_tab_selection = nil  -- Selected flag applied on startup and when tabs change
local rename_tab_target = nil
local rename_input_buf = ""
local request_open_rename_modal = false
local fav_name_buf = ""
local fav_modal_open = false
local open = true

-- =======================================================
-- File name shortcut helpers
-- =======================================================
-- Grouped retains the v1.1.8 selected-media-item rendering path.
-- Auto rates/channels stay disabled as requested for Grouped mode.
local function NormalizeGroupedFormat(tab)
  if tab and tab.render_source == 4 then
    if tab.channels == 0 then tab.channels = 2 end     -- Stereo
    if tab.sr_idx == 0 then tab.sr_idx = 7 end       -- 48000 Hz
  end
end

local function ApplyRenderShortcut(tab, shortcut)
  local source_map = {
    srcmaster = 0, srcstem = 1, srcregionts = 2, srcregiontime = 3,
    srcitemgrp = 4, srcitemsp = 5,
  }
  local rate_map = {
    ["8000"] = 1, ["11025"] = 2, ["16000"] = 3, ["22050"] = 4,
    ["32000"] = 5, ["44100"] = 6, ["48000"] = 7, ["88200"] = 8,
    ["96000"] = 9, ["176400"] = 10, ["192000"] = 11,
  }
  local format_map = { fwav = 0, faiff = 1, fflac = 2, fmp3 = 3, fopus = 4, fogg = 5, fmp4 = 6, fmov = 7 }

  if source_map[shortcut] ~= nil then
    tab.render_source = source_map[shortcut]
  elseif shortcut == "bndwhole" then
    tab.render_bounds = 0
  elseif shortcut == "bndtime" then
    tab.render_bounds = 1
  elseif shortcut == "chauto" then
    if tab.render_source ~= 4 then tab.channels = 0 end
  elseif shortcut == "chmono" then
    tab.channels = 1
  elseif shortcut == "chstereo" then
    tab.channels = 2
  elseif shortcut:match("^ch[3-9]$") then
    tab.channels = tonumber(shortcut:sub(3))
  elseif shortcut == "rateauto" then
    if tab.render_source ~= 4 then tab.sr_idx = 0 end
  elseif shortcut:match("^rate%d+$") then
    local sr = shortcut:sub(5)
    if rate_map[sr] then tab.sr_idx = rate_map[sr] end
  elseif format_map[shortcut] ~= nil then
    tab.format_idx = format_map[shortcut]
  elseif shortcut == "b8" then
    if tab.format_idx == 2 or tab.format_idx >= 3 then tab.format_idx = 0 end
    tab.bit_depth_idx = 0
  elseif shortcut == "b16" then
    if tab.format_idx == 2 then
      tab.bit_depth_idx = 0
    elseif tab.format_idx <= 1 then
      tab.bit_depth_idx = 1
    else
      tab.format_idx = 0
      tab.bit_depth_idx = 1
    end
  elseif shortcut == "b32" then
    if tab.format_idx == 2 then
      tab.bit_depth_idx = 2
    elseif tab.format_idx <= 1 then
      tab.bit_depth_idx = 3
    else
      tab.format_idx = 0
      tab.bit_depth_idx = 3
    end
  elseif shortcut == "b32f" then
    tab.format_idx = 0
    tab.bit_depth_idx = 4
  elseif shortcut == "b64f" then
    tab.format_idx = 0
    tab.bit_depth_idx = 5
  end
  NormalizeGroupedFormat(tab)
end

local function ScoreShortcutMatch(item, search, trigger_char)
  if search == "" then return 0 end
  local insert_text = item.insert or ""
  local command = (trigger_char == "!" and insert_text or insert_text:sub(2)):lower()
  local category = (item.cat or ""):lower()
  local subcategory = (item.sub or ""):lower()
  local name = (item.name or ""):lower()
  local description = (item.desc or ""):lower()

  if command:sub(1, #search) == search then
    return 1000 - #command
  elseif category:sub(1, #search) == search then
    return 900 - #category
  elseif command:find(search, 1, true) then
    return 800 - #command
  elseif subcategory:sub(1, #search) == search then
    return 700 - #subcategory
  elseif name:find(search, 1, true) or description:find(search, 1, true) then
    return 500 - #description
  end
  return -1
end

local function FilterShortcutList(source_list, search, trigger_char)
  local matches = {}
  search = (search or ""):lower()
  for _, item in ipairs(source_list) do
    local score = ScoreShortcutMatch(item, search, trigger_char)
    if score >= 0 then
      matches[#matches + 1] = { item = item, score = score }
    end
  end
  if search ~= "" then
    table.sort(matches, function(a, b) return a.score > b.score end)
  end
  local filtered = {}
  for _, entry in ipairs(matches) do filtered[#filtered + 1] = entry.item end
  return filtered
end

-- =======================================================
-- SAVE / LOAD SYSTEM (REAPER ExtState)
-- =======================================================
local function SerializeTable(val)
  local t = type(val)
  if t == "number" or t == "boolean" then
    return tostring(val)
  elseif t == "string" then
    return string.format("%q", val)
  elseif t == "table" then
    local str = "{"
    for k, v in pairs(val) do
      local k_str = type(k) == "number" and "["..k.."]" or '["'..k..'"]'
      str = str .. k_str .. "=" .. SerializeTable(v) .. ","
    end
    return str .. "}"
  else
    return "nil"
  end
end

local function SaveAllExtState()
  r.SetExtState("JKK_CustomRender", "TabData", SerializeTable(tabs), true)
  r.SetExtState("JKK_CustomRender", "FavData", SerializeTable(favorites), true)
  r.SetExtState("JKK_CustomRender", "DataVersion", "3", true)
  r.SetExtState("JKK_CustomRender", "ActiveTab", tostring(active_tab_idx), true)
  r.SetExtState("JKK_CustomRender", "QueueData", SerializeTable(queue.entries), true)
end

local function LoadAllExtState()
  if r.HasExtState("JKK_CustomRender", "TabData") then
    local str = r.GetExtState("JKK_CustomRender", "TabData")
    if str and str ~= "" then
      local func = load("return " .. str)
      if func then
        local success, loaded_tabs = pcall(func)
        if success and type(loaded_tabs) == "table" and #loaded_tabs > 0 then tabs = loaded_tabs end
      end
    end
  end
  if r.HasExtState("JKK_CustomRender", "FavData") then
    local str = r.GetExtState("JKK_CustomRender", "FavData")
    if str and str ~= "" then
      local func = load("return " .. str)
      if func then
        local success, loaded_favs = pcall(func)
        if success and type(loaded_favs) == "table" then favorites = loaded_favs end
      end
    end
  end
  if r.HasExtState("JKK_CustomRender", "QueueData") then
    local str = r.GetExtState("JKK_CustomRender", "QueueData")
    if str and str ~= "" then
      local func = load("return " .. str)
      if func then
        local success, loaded_queue = pcall(func)
        if success and type(loaded_queue) == "table" then queue:SetEntries(loaded_queue) end
      end
    end
  end

  local data_version = tonumber(r.GetExtState("JKK_CustomRender", "DataVersion")) or 1

  if data_version < 2 then
    for _, tab in ipairs(tabs) do
      if tab.render_source == 3 then
        tab.render_source = 4
      elseif tab.render_source == 4 then
        tab.render_source = 5
      end
    end
  end

  if data_version < 3 then
    local old_channel_map = { [0]=0, [1]=1, [2]=2, [3]=4, [4]=6, [5]=8 }
    for _, tab in ipairs(tabs) do
      if tab.channels ~= nil then
        tab.channels = old_channel_map[tab.channels] or 2
      end
    end
  end
end

LoadAllExtState()
-- Preserve saved MP4 tabs and old queue entries on their original WMF encoder.
for _, t in ipairs(tabs) do
  if t.vid_encoder == nil then t.vid_encoder = t.format_idx == 6 and 'legacy' or 'ffmpeg' end
  if t.vid_quality == nil then t.vid_quality = 2 end
end
for _, e in ipairs(queue.entries) do
  if e.settings.vid_encoder == nil then e.settings.vid_encoder = e.settings.format_idx == 6 and 'legacy' or 'ffmpeg' end
end
active_tab_idx = math.max(1, math.min(#tabs, math.floor(tonumber(r.GetExtState("JKK_CustomRender", "ActiveTab")) or 1)))
pending_tab_selection = active_tab_idx
r.atexit(SaveAllExtState)

-- All tab-creation paths use the same defaults and selection behavior.
local function AddRenderTab(name, source_tab)
  local t = CreateDefaultTabState(name or ("Render " .. tostring(#tabs + 1)))
  if source_tab then
    for k, v in pairs(source_tab) do if k ~= "name" then t[k] = v end end
  end
  tabs[#tabs + 1] = t
  active_tab_idx = #tabs
  pending_tab_selection = active_tab_idx
  SaveAllExtState()
end

local function DeleteRenderTab(index)
  if #tabs <= 1 or index < 1 or index > #tabs then return end
  table.remove(tabs, index)
  if active_tab_idx > index then
    active_tab_idx = active_tab_idx - 1
  elseif active_tab_idx == index then
    active_tab_idx = math.min(index, #tabs)
  end
  pending_tab_selection = active_tab_idx
  SaveAllExtState()
end

-- =======================================================
-- HELPER FUNCTIONS
-- =======================================================
local function Base64Encode(data)
  local alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local result = {}
  for i = 1, #data, 3 do
    local a = data:byte(i) or 0
    local b = data:byte(i + 1) or 0
    local c = data:byte(i + 2) or 0
    local n = (a << 16) | (b << 8) | c
    local i1 = ((n >> 18) & 63) + 1
    local i2 = ((n >> 12) & 63) + 1
    local i3 = ((n >> 6) & 63) + 1
    local i4 = (n & 63) + 1
    result[#result + 1] = alphabet:sub(i1, i1)
    result[#result + 1] = alphabet:sub(i2, i2)
    result[#result + 1] = (i + 1 <= #data) and alphabet:sub(i3, i3) or '='
    result[#result + 1] = (i + 2 <= #data) and alphabet:sub(i4, i4) or '='
  end
  return table.concat(result)
end

local function GetRenderFormatString(tab)
  local fmt = tab.format_idx
  local raw_cfg

  if Video.is_video(fmt) and Video.is_ffmpeg(tab) then
    return Video.build(tab, vid_sizes_w[tab.vid_size_idx + 1] or 1920,
      vid_sizes_h[tab.vid_size_idx + 1] or 1080, vid_fps_vals[tab.vid_fps_idx + 1] or 60, r)
  end

  if fmt == 0 then
    local depth_map = { [0]=8, [1]=16, [2]=24, [3]=0x21, [4]=0x20, [5]=0x40 }
    local d = depth_map[tab.bit_depth_idx] or 24
    raw_cfg = 'evaw' .. string.char(d, 1, 1)
  elseif fmt == 1 then
    local depth_map = { [0]=8, [1]=16, [2]=24, [3]=32 }
    local d = depth_map[tab.bit_depth_idx] or 24
    raw_cfg = 'ffia' .. string.char(d, 1, 1)
  elseif fmt == 2 then
    local depth_map = { [0]=16, [1]=24, [2]=32 }
    local d = depth_map[tab.bit_depth_idx] or 24
    raw_cfg = 'calf' .. string.char(d, 0, 0, 0, 5, 0, 0, 0)
  elseif fmt == 3 then
    raw_cfg = 'l3pm' .. string.char(
      0x40, 0x01, 0, 0,
      0, 0, 0, 0,
      0x0A, 0, 0, 0,
      0xFF, 0xFF, 0xFF, 0xFF,
      0x04, 0, 0, 0,
      0x40, 0x01, 0, 0, 0, 0, 0, 0
    )
  elseif fmt == 4 then return 'SggO'
  elseif fmt == 5 then return 'vggo'
  elseif fmt == 6 then
    local w = vid_sizes_w[tab.vid_size_idx + 1] or 1920
    local h = vid_sizes_h[tab.vid_size_idx + 1] or 1080
    local fps = vid_fps_vals[tab.vid_fps_idx + 1] or 60

    raw_cfg = string.pack("<c4 c8 i4 i4 i4 i4 i4 f i4 i4 c2",
      " FMW",
      string.rep("\0", 8),
      8,
      0,
      320,
      w,
      h,
      fps,
      1,
      95,
      "\0\0"
    )
  else return 'evaw' end

  return Base64Encode(raw_cfg)
end

local function GetRenderFormatExtension(tab)
  local extensions = { [0] = ".wav", [1] = ".aif", [2] = ".flac", [3] = ".mp3", [4] = ".opus", [5] = ".ogg", [6] = ".mp4", [7] = ".mov" }
  return extensions[tab.format_idx] or ".wav"
end

local function SmartShortenPath(ctx, path, max_w)
  if not path or path == "" then return "" end
  local norm = path:gsub("/", "\\")
  local text_w, _ = r.ImGui_CalcTextSize(ctx, norm)
  
  if text_w <= max_w then return norm end
  
  local parts = {}
  for part in norm:gmatch("[^\\]+") do table.insert(parts, part) end
  if #parts <= 2 then return norm end
  
  local root = parts[1]
  if norm:sub(2,2) == ":" then root = parts[1] .. "\\" end
  
  for keep_end = #parts - 1, 1, -1 do
    local end_str = ""
    for k = #parts - keep_end + 1, #parts do
      end_str = end_str .. "\\" .. parts[k]
    end
    local candidate = root .. "\\..." .. end_str
    local cw, _ = r.ImGui_CalcTextSize(ctx, candidate)
    if cw <= max_w then return candidate end
  end
  
  return root .. "\\...\\" .. parts[#parts]
end

local function EvaluateFadePoint(shape, t)
  t = math.max(0, math.min(1, t))
  if shape == 0 then return t
  elseif shape == 1 then return 1 - (1 - t) ^ 2
  elseif shape == 2 then return t ^ 2
  elseif shape == 3 then return 1 - (1 - t) ^ 4
  elseif shape == 4 then return t ^ 4
  elseif shape == 5 then return (1 - math.cos(math.pi * t)) * 0.5
  elseif shape == 6 then return (t * (2 - t)) ^ 2
  end
  return t
end

local function PushAccentButtonStyle(ctx)
  PushButton(ctx, "primary")
end

local function PopAccentButtonStyle(ctx)
  PopButton(ctx)
end

local function DrawFadeCurveButton(ctx, str_id, shape_idx, is_fade_out)
  local btn_w, btn_h = 26, 20
  local clicked = r.ImGui_Button(ctx, "##" .. str_id, btn_w, btn_h)
  local right_clicked = r.ImGui_IsItemClicked(ctx, 1)
  
  local p_min_x, p_min_y = r.ImGui_GetItemRectMin(ctx)
  local p_max_x, p_max_y = r.ImGui_GetItemRectMax(ctx)
  local dl = r.ImGui_GetWindowDrawList(ctx)
  
  local pad_x, pad_y = 5, 4
  local x0, x1 = p_min_x + pad_x, p_max_x - pad_x
  local y_top, y_bot = p_min_y + pad_y, p_max_y - pad_y
  local w, h = x1 - x0, y_bot - y_top
  
  local color = GetColor("slider")
  local steps = 12
  
  for i = 0, steps - 1 do
    local t1 = i / steps
    local t2 = (i + 1) / steps
    local val1 = EvaluateFadePoint(shape_idx, is_fade_out and (1 - t1) or t1)
    local val2 = EvaluateFadePoint(shape_idx, is_fade_out and (1 - t2) or t2)
    r.ImGui_DrawList_AddLine(dl, x0 + t1 * w, y_bot - val1 * h, x0 + t2 * w, y_bot - val2 * h, color, 1.5)
  end
  return clicked, right_clicked
end

local function DrawFadeCurveSelectorPopup(ctx, popup_id, current_shape, is_fade_out)
  local selected_shape = nil
  if r.ImGui_BeginPopup(ctx, popup_id) then
    r.ImGui_TextDisabled(ctx, "Select Curve Shape:")
    r.ImGui_Spacing(ctx)
    local cols = 3
    local slider_col = GetColor("slider")
    local slider_bg_col = (slider_col & 0xFFFFFF00) | 0x88
    for idx = 0, 6 do
      r.ImGui_PushID(ctx, idx)
      local is_active = (current_shape == idx)
      if is_active then
        r.ImGui_PushStyleColor(ctx, r.ImGui_Col_Button(), slider_bg_col)
        r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ButtonHovered(), slider_col)
      end

      local btn_w, btn_h = 44, 32
      local clicked = r.ImGui_Button(ctx, "##curve_btn", btn_w, btn_h)
      local p_min_x, p_min_y = r.ImGui_GetItemRectMin(ctx)
      local p_max_x, p_max_y = r.ImGui_GetItemRectMax(ctx)
      local dl = r.ImGui_GetWindowDrawList(ctx)
      local pad_x, pad_y = 6, 5
      local x0, x1 = p_min_x + pad_x, p_max_x - pad_x
      local y_top, y_bot = p_min_y + pad_y, p_max_y - pad_y
      local w, h = x1 - x0, y_bot - y_top
      local line_col = GetColor("text_main")
      
      local steps = 16
      for s = 0, steps - 1 do
        local t1 = s / steps
        local t2 = (s + 1) / steps
        local val1 = EvaluateFadePoint(idx, is_fade_out and (1 - t1) or t1)
        local val2 = EvaluateFadePoint(idx, is_fade_out and (1 - t2) or t2)
        r.ImGui_DrawList_AddLine(dl, x0 + t1 * w, y_bot - val1 * h, x0 + t2 * w, y_bot - val2 * h, line_col, 2.0)
      end
      if is_active then r.ImGui_PopStyleColor(ctx, 2) end
      if r.ImGui_IsItemHovered(ctx) then r.ImGui_SetTooltip(ctx, fade_shape_names[idx + 1]) end
      if clicked then selected_shape = idx; r.ImGui_CloseCurrentPopup(ctx) end
      
      r.ImGui_PopID(ctx)
      if (idx + 1) % cols ~= 0 then r.ImGui_SameLine(ctx) end
    end
    r.ImGui_EndPopup(ctx)
  end
  return selected_shape
end

-- =======================================================
-- Auto Detection Helpers
-- =======================================================
local function GetItemSampleRate(item)
  if not item then return 0 end
  local take = r.GetActiveTake(item)
  if take and not r.TakeIsMIDI(take) then
    local src = r.GetMediaItemTake_Source(take)
    if src then return r.GetMediaSourceSampleRate(src) or 0 end
  end
  return 0
end

local function GetTrackChannels(track)
  if not track then return 2 end
  return r.GetMediaTrackInfo_Value(track, "I_NCHAN") or 2
end

-- =======================================================
-- REAPER RENDER SETTINGS INJECTION ENGINE
-- =======================================================
-- opts.custom_bounds: 큐 항목은 저장해 둔 bounds_start/end를 그대로 써야 하므로
-- Time selection 대신 Custom 범위(RENDER_BOUNDSFLAG 0)로 렌더한다
local function ApplyRenderSettingsToProject(tab, p_item, explicit_pattern, opts)
  local fmt_str, fmt_err = GetRenderFormatString(tab)
  assert(fmt_str, fmt_err)
  local use_custom_bounds = opts and opts.custom_bounds
      and (tab.render_source == 0 or tab.render_source == 1) and tab.render_bounds == 1
  local proj = 0
  local resolved_dir = ResolveOutputDirectory(tab.file_directory)
  r.RecursiveCreateDirectory(resolved_dir, 0)
  r.GetSetProjectInfo_String(proj, "RENDER_FILE", resolved_dir, true)
  r.GetSetProjectInfo_String(proj, "RENDER_PATTERN", explicit_pattern or tab.file_pattern, true)
  
  local settings_val = 0
  if tab.render_source == 0 then settings_val = settings_val | 0
  elseif tab.render_source == 1 then
    if tab.via_master then settings_val = settings_val | 128 else settings_val = settings_val | 3 end
  elseif tab.render_source == 2 or tab.render_source == 3 then settings_val = settings_val | 8
  elseif tab.render_source == 4 or tab.render_source == 5 then
    if tab.via_master then settings_val = settings_val | 64 else settings_val = settings_val | 32 end
  end

  if tab.embed_take_marker and (tab.render_source == 4 or tab.render_source == 5) then settings_val = settings_val | 1024 end
  
  if tab.embed_meta then settings_val = settings_val | 512 end
  if tab.preserve_meta then settings_val = settings_val | 32768 end

  r.GetSetProjectInfo(proj, "RENDER_SETTINGS", settings_val, true)

  local bounds_val = 1
  if tab.render_source == 0 or tab.render_source == 1 then
    if tab.render_bounds == 1 then bounds_val = use_custom_bounds and 0 or 2 else bounds_val = 1 end
  elseif tab.render_source == 2 or tab.render_source == 3 then bounds_val = 3
  elseif tab.render_source == 4 or tab.render_source == 5 then bounds_val = 4 end

  r.GetSetProjectInfo(proj, "RENDER_BOUNDSFLAG", bounds_val, true)

  if tab.render_source == 0 or tab.render_source == 1 then
    r.GetSetProjectInfo(proj, "RENDER_STARTPOS", tab.bounds_start or 0.0, true)
    r.GetSetProjectInfo(proj, "RENDER_ENDPOS", tab.bounds_end or 0.0, true)
  end
  
  -- SR & CH
  local sr_val = 48000
  if tab.sr_idx == 0 then
    sr_val = (p_item and p_item.item) and GetItemSampleRate(p_item.item) or 0
    if sr_val == 0 then sr_val = r.GetSetProjectInfo(proj, "PROJECT_SRATE", 0, false) end
  elseif tab.sr_idx == 12 then sr_val = tab.custom_sr
  else sr_val = sr_values[tab.sr_idx] end
  r.GetSetProjectInfo(proj, "RENDER_SRATE", sr_val, true)
  
  local ch_val = 2
  if tab.channels == 0 then
    ch_val = (p_item and p_item.track) and GetTrackChannels(p_item.track) or 2
  else
    ch_val = math.max(1, math.min(9, tonumber(tab.channels) or 2))
  end
  r.GetSetProjectInfo(proj, "RENDER_CHANNELS", ch_val, true)

  -- Pad Start (Lead Silence) & Tail
  local pad_start_flag = 0
  if tab.enable_pad_start then
    if tab.render_source == 4 or tab.render_source == 5 then pad_start_flag = 16
    elseif tab.render_source == 2 or tab.render_source == 3 then pad_start_flag = 8
    elseif tab.render_bounds == 0 then pad_start_flag = 2
    elseif tab.render_bounds == 1 then pad_start_flag = use_custom_bounds and 1 or 4 end
  end
  r.GetSetProjectInfo(proj, "RENDER_STARTTAILFLAG", pad_start_flag, true)
  r.GetSetProjectInfo(proj, "RENDER_STARTTAILMS", (tab.pad_start_len or 0.0) * 1000, true)
  
  local tail_flag = 0
  if tab.enable_tail then
    if tab.render_source == 4 or tab.render_source == 5 then tail_flag = 16
    elseif tab.render_source == 2 or tab.render_source == 3 then tail_flag = 8
    elseif tab.render_bounds == 0 then tail_flag = 2
    elseif tab.render_bounds == 1 then tail_flag = use_custom_bounds and 1 or 4 end
  end
  r.GetSetProjectInfo(proj, "RENDER_TAILFLAG", tail_flag, true)
  r.GetSetProjectInfo(proj, "RENDER_TAILMS", tab.tail_len * 1000, true)
  
  local norm_flag = 0
  if tab.enable_norm then norm_flag = norm_flag | 1 end
  if tab.enable_limit then norm_flag = norm_flag | 64 end
  if tab.enable_fadein then norm_flag = norm_flag | 512 end
  if tab.enable_fadeout then norm_flag = norm_flag | 1024 end

  r.GetSetProjectInfo(proj, "RENDER_NORMALIZE", norm_flag, true)

  local norm_linear = 10 ^ ((tab.norm_val or -24.0) / 20)
  r.GetSetProjectInfo(proj, "RENDER_NORMALIZE_TARGET", norm_linear, true)

  local limit_linear = 10 ^ ((tab.limit_val or 0.0) / 20)
  r.GetSetProjectInfo(proj, "RENDER_BRICKWALL", limit_linear, true)

  r.GetSetProjectInfo(proj, "RENDER_FADEIN", math.max(0, tab.fadein_len or 0), true)
  r.GetSetProjectInfo(proj, "RENDER_FADEOUT", math.max(0, tab.fadeout_len or 0), true)
  r.GetSetProjectInfo(proj, "RENDER_FADEINSHAPE", tab.fadein_shape or 0, true)
  r.GetSetProjectInfo(proj, "RENDER_FADEOUTSHAPE", tab.fadeout_shape or 0, true)
  
  r.GetSetProjectInfo(proj, "RENDER_ADDTOPROJ", tab.add_to_proj and 1 or 0, true)
  r.GetSetProjectInfo(proj, "RENDER_AUTOCLOSE", tab.auto_close and 1 or 0, true)

  r.GetSetProjectInfo_String(proj, "RENDER_FORMAT", fmt_str, true)
end

local function GetProjectRegions()
  local regions = {}
  local i = 0

  while true do
    local retval, isrgn, pos, rgnend, name, markrgnindexnumber = r.EnumProjectMarkers(i)
    if retval == 0 then break end

    if isrgn then
      table.insert(regions, {
        index = markrgnindexnumber,
        start_pos = pos,
        end_pos = rgnend,
        name = (name ~= "" and name) or ("Region " .. tostring(markrgnindexnumber))
      })
    end

    i = i + 1
  end

  return regions
end

local function GetTimeSelectionRegions()
  local ts_start, ts_end = r.GetSet_LoopTimeRange(false, false, 0, 0, false)
  local regions = {}

  if ts_end <= ts_start then return 0, regions, ts_start, ts_end end

  for _, region in ipairs(GetProjectRegions()) do
    if region.start_pos < ts_end and region.end_pos > ts_start then
      table.insert(regions, region.name)
    end
  end

  return #regions, regions, ts_start, ts_end
end

local function GetMatrixRegions()
  local regions = {}
  local master_tr = r.GetMasterTrack(0)

  for _, region in ipairs(GetProjectRegions()) do
    local master_mix_selected = false

    if r.EnumRegionRenderMatrix then
      local rendertrack = 0
      while true do
        local matrix_track = r.EnumRegionRenderMatrix(0, region.index, rendertrack)
        if not matrix_track then break end
        if matrix_track == master_tr then
          master_mix_selected = true
          break
        end
        rendertrack = rendertrack + 1
      end
    elseif r.GetSetRegionRenderMatrix then
      master_mix_selected = r.GetSetRegionRenderMatrix(0, region.index, master_tr, -1) > 0
    end

    if master_mix_selected then
      table.insert(regions, region.name)
    end
  end

  return #regions, regions
end

local function GetAllMatrixTracks()
  local tracks = {r.GetMasterTrack(0)}
  for i = 0, r.CountTracks(0) - 1 do
    tracks[#tracks + 1] = r.GetTrack(0, i)
  end
  return tracks
end

local function ClearAllRegionRenderMatrix()
  if not r.SetRegionRenderMatrix then return false end

  local tracks = GetAllMatrixTracks()
  for _, region in ipairs(GetProjectRegions()) do
    for _, track in ipairs(tracks) do
      r.SetRegionRenderMatrix(0, region.index, track, -1)
    end
  end

  return true
end

local function SetMatrixFromTimeSelection()
  if not r.SetRegionRenderMatrix then return false, 0 end

  local ts_start, ts_end = r.GetSet_LoopTimeRange(false, false, 0, 0, false)
  if ts_end <= ts_start then return false, 0 end

  local master_tr = r.GetMasterTrack(0)
  local overlapping = {}

  for _, region in ipairs(GetProjectRegions()) do
    if region.start_pos < ts_end and region.end_pos > ts_start then
      overlapping[#overlapping + 1] = region
    end
  end

  r.TrackList_AdjustWindows(false)
  if not ClearAllRegionRenderMatrix() then
    r.TrackList_AdjustWindows(true)
    return false, 0
  end

  for _, region in ipairs(overlapping) do
    r.SetRegionRenderMatrix(0, region.index, master_tr, 1)
  end

  r.TrackList_AdjustWindows(true)
  r.UpdateArrange()
  return true, #overlapping
end

local function CaptureRegionRenderMatrix()
  local snapshot = {}
  if not r.EnumRegionRenderMatrix then return snapshot end

  for _, region in ipairs(GetProjectRegions()) do
    local selected_tracks = {}
    local rendertrack = 0

    while true do
      local matrix_track = r.EnumRegionRenderMatrix(0, region.index, rendertrack)
      if not matrix_track then break end
      selected_tracks[#selected_tracks + 1] = matrix_track
      rendertrack = rendertrack + 1
    end

    snapshot[region.index] = selected_tracks
  end

  return snapshot
end

local function RestoreRegionRenderMatrix(snapshot)
  if not snapshot or not r.SetRegionRenderMatrix then return end

  r.TrackList_AdjustWindows(false)
  ClearAllRegionRenderMatrix()
  for region_index, tracks in pairs(snapshot) do
    for _, track in ipairs(tracks) do
      if r.ValidatePtr(track, "MediaTrack*") then
        r.SetRegionRenderMatrix(0, region_index, track, 1)
      end
    end
  end

  r.TrackList_AdjustWindows(true)
  r.UpdateArrange()
end

local function ApplyTimeSelectionMatrix()
  local snapshot = CaptureRegionRenderMatrix()
  local success, count = SetMatrixFromTimeSelection()
  if not success then return nil, count end
  return snapshot, count
end

local function ParseWildcards(tab, pattern, sel_track, sel_item, sel_region, file_num, item_title_override)
  local out = pattern
  if not out or out == "" then return "" end

  local p_name = r.GetProjectName(0, "")
  p_name = p_name == "" and "Untitled" or p_name:gsub("%.[rR][pP][pP]$", "")
  
  local track_name = "NoTrack"
  if sel_track then _, track_name = r.GetTrackName(sel_track) end
  
  local item_name = "NoItem"
  if sel_item then
    local take = r.GetActiveTake(sel_item)
    if take then _, item_name = r.GetSetMediaItemTakeInfo_String(take, "P_NAME", "", false) end
  end
  
  if item_title_override and item_title_override ~= "" then item_name = item_title_override end

  local region_name = sel_region or "NoRegion"
  
  local sr_val = 48000
  if tab.sr_idx == 0 then
    sr_val = sel_item and GetItemSampleRate(sel_item) or 0
    if sr_val == 0 then sr_val = r.GetSetProjectInfo(0, "PROJECT_SRATE", 0, false) end
  elseif tab.sr_idx == 12 then sr_val = tab.custom_sr
  else sr_val = sr_values[tab.sr_idx] end
  local sr_k = tostring(sr_val/1000) .. "k"
  
  local ch_val = 2
  if tab.channels == 0 then
    ch_val = sel_track and GetTrackChannels(sel_track) or 2
  else
    ch_val = math.max(1, math.min(9, tonumber(tab.channels) or 2))
  end
  local ch_str = tostring(math.floor(ch_val))

  -- Use function replacements so '%'-characters in media names remain literal.
  out = out:gsub("%$project", function() return p_name end)
  out = out:gsub("%$track", function() return track_name end)
  out = out:gsub("%$region", function() return region_name end)
  out = out:gsub("%$item", function() return item_name end)
  out = out:gsub("%$sampleratek", sr_k)
  out = out:gsub("%$channels", ch_str)
  
  local fnum_str = string.format("%02d", file_num or 1)
  out = out:gsub("%$filenumber%[%d+%]", fnum_str)
  out = out:gsub("%$uniqueid%[[%wN]+%]", "ID" .. tostring(math.random(1000, 9999)))
  
  out = out:gsub("%$datetime", os.date("%Y-%m-%d %H_%M_%S"))
  out = out:gsub("%$date", os.date("%Y-%m-%d"))
  out = out:gsub("%$time", os.date("%H_%M_%S"))
  out = out:gsub("%$year2", os.date("%y"))
  out = out:gsub("%$year", os.date("%Y"))
  out = out:gsub("%$monthname", os.date("%B"))
  out = out:gsub("%$month", os.date("%m"))
  out = out:gsub("%$dayname", os.date("%A"))
  out = out:gsub("%$day", os.date("%d"))
  out = out:gsub("%$hour12", os.date("%I"))
  out = out:gsub("%$hour", os.date("%H"))
  out = out:gsub("%$ampm", os.date("%p"))
  out = out:gsub("%$minute", os.date("%M"))
  out = out:gsub("%$second", os.date("%S"))
  out = out:gsub("%$localtime", os.date("%p %I:%M, %B %d %Y"))
  
  return out
end

-- v1.1.8 Grouped selection filter (kept unchanged): selected items on
-- child tracks are omitted from the target list only when they overlap a
-- selected parent-folder item. Rendering still uses REAPER's media-item mode.
local function GetFilteredRenderItems()
  local count = r.CountSelectedMediaItems(0)
  if count == 0 then return {} end
  
  local sel_items = {}
  local folder_items = {}
  
  for i = 0, count - 1 do
    local item = r.GetSelectedMediaItem(0, i)
    local track = r.GetMediaItem_Track(item)
    table.insert(sel_items, {item = item, track = track})
    
    if r.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH") == 1 then
      local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
      local len = r.GetMediaItemInfo_Value(item, "D_LENGTH")
      table.insert(folder_items, {item = item, track = track, start_pos = pos, end_pos = pos + len})
    end
  end
  
  if #folder_items == 0 then return sel_items end
  
  local filtered_items = {}
  for _, s_item in ipairs(sel_items) do
    local is_child_of_selected_folder = false
    
    for _, f_item in ipairs(folder_items) do
      if s_item.item ~= f_item.item then
        local parent = r.GetParentTrack(s_item.track)
        local is_child = false
        while parent do
          if parent == f_item.track then
            is_child = true
            break
          end
          parent = r.GetParentTrack(parent)
        end
        
        if is_child then
          local pos = r.GetMediaItemInfo_Value(s_item.item, "D_POSITION")
          local len = r.GetMediaItemInfo_Value(s_item.item, "D_LENGTH")
          if pos < f_item.end_pos and (pos + len) > f_item.start_pos then
            is_child_of_selected_folder = true
            break
          end
        end
      end
    end
    
    if not is_child_of_selected_folder then table.insert(filtered_items, s_item) end
  end
  return filtered_items
end

local function GetDisplaySR(tab, item)
  if tab.sr_idx == 0 then
    local sr = item and GetItemSampleRate(item) or 0
    if sr == 0 then sr = r.GetSetProjectInfo(0, "PROJECT_SRATE", 0, false) end
    return string.format("%d (Auto)", math.floor(sr))
  elseif tab.sr_idx == 12 then return tostring(tab.custom_sr)
  else return tostring(sr_values[tab.sr_idx]) end
end

local function GetDisplayCH(tab, track)
  if tab.channels == 0 then
    local ch = track and GetTrackChannels(track) or 2
    return string.format("%dch (Auto)", math.floor(ch))
  else
    local ch = math.max(1, math.min(9, tonumber(tab.channels) or 2))
    if ch == 1 then return "Mono" end
    if ch == 2 then return "Stereo" end
    return tostring(ch) .. "ch"
  end
end

local function GeneratePreviewList(tab, force)
  if not tab then tab = tabs[active_tab_idx] or tabs[1] end

  if not force and sel_mgr.IsMouseDown() then
    return cached_previews, cached_targets
  end

  local previews = {}
  local num = 1
  local items_to_process = {}
  
  if tab.render_source == 4 or tab.render_source == 5 then
    if tab.render_source == 4 then
      items_to_process = GetFilteredRenderItems()
    else
      local count = r.CountSelectedMediaItems(0)
      for i = 0, count - 1 do
        local item = r.GetSelectedMediaItem(0, i)
        table.insert(items_to_process, {item = item, track = r.GetMediaItem_Track(item)})
      end
    end
  elseif tab.render_source == 1 then
    local count = r.CountSelectedTracks(0)
    for i = 0, count - 1 do table.insert(items_to_process, {track = r.GetSelectedTrack(0, i)}) end
  elseif tab.render_source == 2 then
    local count, regions = GetMatrixRegions()
    for _, r_name in ipairs(regions) do table.insert(items_to_process, {region = r_name}) end
  elseif tab.render_source == 3 then
    local count, regions = GetTimeSelectionRegions()
    for _, r_name in ipairs(regions) do table.insert(items_to_process, {region = r_name}) end
  else
    table.insert(items_to_process, {track = r.GetSelectedTrack(0,0), item = r.GetSelectedMediaItem(0,0)})
  end
  
  if #items_to_process == 0 then 
    cached_previews = {}
    cached_targets = {}
    return {}, {} 
  end
  
  for _, p_item in ipairs(items_to_process) do
    local fname = ParseWildcards(tab, tab.file_pattern, p_item.track, p_item.item, p_item.region, num) .. GetRenderFormatExtension(tab)
    table.insert(previews, {
      name = fname, 
      sr = GetDisplaySR(tab, p_item.item), 
      ch = GetDisplayCH(tab, p_item.track)
    })
    num = num + 1
  end
  
  cached_previews = previews
  cached_targets = items_to_process
  return previews, items_to_process
end

-- =======================================================
-- RENDER EXECUTION (single render + JKK queue share this path)
-- =======================================================
local function OpenFolder(render_path)
  r.RecursiveCreateDirectory(render_path, 0)
  if r.CF_ShellExecute then
    r.CF_ShellExecute(render_path)
  else
    local os_name = r.GetOS()
    if os_name:match("Win") then os.execute('explorer "' .. render_path:gsub('/', '\\') .. '"')
    else os.execute('open "' .. render_path .. '"') end
  end
end

-- 파일 상태 도장: 없으면 nil, js_ReaScriptAPI가 있으면 "크기|수정시각", 없으면 "?" (비교 불가)
local function FileStamp(path)
  if not r.file_exists(path) then return nil end
  if r.JS_File_Stat then
    local ok, rv, size, _, mtime = pcall(r.JS_File_Stat, path)
    if ok and rv == 0 then return tostring(size) .. "|" .. tostring(mtime) end
  end
  return "?"
end

-- 렌더 직전 RENDER_TARGETS를 모으고, 각 파일의 렌더 전 상태를 함께 기록한다
local function CollectRenderTargets(out)
  local ok, targets = r.GetSetProjectInfo_String(0, "RENDER_TARGETS", "", false)
  if ok and type(targets) == "string" and targets ~= "" then
    for path in targets:gmatch("[^;]+") do
      out[#out + 1] = { path = path, before = FileStamp(path) }
    end
  end
end

-- opts.queue  : JKK 큐 항목 렌더. 대상 선택을 스냅샷대로 맞추고, Custom bounds를 쓰고,
--               렌더 창은 항상 자동으로 닫는다(42230) — 다음 항목이 막히지 않도록
-- opts.matrix : 큐 항목의 Region Matrix 스냅샷 (렌더하는 동안만 적용 후 원래대로)
-- 반환: 이번 렌더의 출력 파일 목록 (RENDER_TARGETS)
local function PerformRender(tab, items_to_process, opts)
  local video_render = Video.is_video(tab.format_idx)
  local function trace(stage) if video_render then TraceVideoRender(stage) end end
  trace('START: ' .. tostring(tab.format_idx) .. ' / ' .. tostring(tab.vid_encoder))
  if Video.is_video(tab.format_idx) and Video.is_ffmpeg(tab) then
    trace('Checking installed libraries')
    local ready, why = FFmpeg.preflight()
    assert(ready, why)
    trace('Validating video sink configuration')
    local fmt, err = GetRenderFormatString(tab)
    assert(fmt, err)
    trace('Video sink configuration accepted')
    if tab.format_idx == 6 then
      local aac_rates = {[7350]=true,[8000]=true,[11025]=true,[12000]=true,[16000]=true,[22050]=true,[24000]=true,[32000]=true,[44100]=true,[48000]=true,[64000]=true,[88200]=true,[96000]=true}
      for _, target in ipairs(items_to_process) do
        local sr = tab.sr_idx == 12 and tab.custom_sr or sr_values[tab.sr_idx]
        if tab.sr_idx == 0 then
          sr = target.item and GetItemSampleRate(target.item) or 0
          if sr == 0 then sr = r.GetSetProjectInfo(0, 'PROJECT_SRATE', 0, false) end
          if sr == 0 then local _, device_rate = r.GetAudioDeviceInfo('SRATE'); sr = tonumber(device_rate) end
        end
        assert(aac_rates[sr], 'MP4 AAC does not support this sample rate. Select 48000 Hz or another AAC-compatible rate.')
        local channels = tab.channels == 0 and GetTrackChannels(target.track) or tab.channels
        assert(channels == 1 or channels == 2, 'MP4 HQ currently supports mono/stereo audio. Select 1 or 2 channels explicitly.')
      end
    end
  end
  opts = opts or {}
  local is_queue = opts.queue == true
  local render_cmd = is_queue and 42230 or 41824
  local apply_opts = is_queue and { custom_bounds = true } or nil
  local targets = {}

  local need_sequential = (tab.channels == 0 or tab.sr_idx == 0) and (#items_to_process > 1) and (tab.render_source == 1 or tab.render_source == 5)

  local init_sel_items, init_sel_tracks = {}, {}
  for i = 0, r.CountSelectedMediaItems(0) - 1 do table.insert(init_sel_items, r.GetSelectedMediaItem(0, i)) end
  for i = 0, r.CountSelectedTracks(0) - 1 do table.insert(init_sel_tracks, r.GetSelectedTrack(0, i)) end

  local matrix_snapshot = nil
  if opts.matrix then
    matrix_snapshot = CaptureRegionRenderMatrix()
    RestoreRegionRenderMatrix(opts.matrix)
  elseif tab.render_source == 3 then
    matrix_snapshot = ApplyTimeSelectionMatrix()
  end

  if need_sequential then
    for _, p_item in ipairs(items_to_process) do
      r.Main_OnCommand(40289, 0)
      r.Main_OnCommand(40297, 0)
      if p_item.item then r.SetMediaItemSelected(p_item.item, true) end
      if p_item.track then r.SetTrackSelected(p_item.track, true) end

      trace('Applying project render settings')
      ApplyRenderSettingsToProject(tab, p_item, nil, apply_opts)
      trace('Reading render targets')
      CollectRenderTargets(targets)
      trace('Calling native render action ' .. render_cmd)
      r.Main_OnCommand(render_cmd, 0)
      trace('Native render action returned')
    end
  else
    if tab.render_source == 4 then
      r.Main_OnCommand(40289, 0)
      for _, f_item in ipairs(items_to_process) do
        if f_item.item then r.SetMediaItemSelected(f_item.item, true) end
      end
      r.UpdateArrange()
    elseif is_queue and (tab.render_source == 1 or tab.render_source == 5) then
      -- 큐 항목: 현재 선택이 아니라 큐에 넣을 때의 트랙/아이템을 렌더한다
      r.Main_OnCommand(40289, 0)
      r.Main_OnCommand(40297, 0)
      for _, p_item in ipairs(items_to_process) do
        if tab.render_source == 5 and p_item.item then r.SetMediaItemSelected(p_item.item, true) end
        if tab.render_source == 1 and p_item.track then r.SetTrackSelected(p_item.track, true) end
      end
      r.UpdateArrange()
    end

    trace('Applying project render settings')
    ApplyRenderSettingsToProject(tab, items_to_process[1], nil, apply_opts)
    trace('Reading render targets')
    CollectRenderTargets(targets)
    trace('Calling native render action ' .. render_cmd)
    r.Main_OnCommand(render_cmd, 0)
    trace('Native render action returned')
  end

  if matrix_snapshot then
    RestoreRegionRenderMatrix(matrix_snapshot)
  end

  r.Main_OnCommand(40289, 0)
  r.Main_OnCommand(40297, 0)
  for _, item in ipairs(init_sel_items) do if r.ValidatePtr(item, "MediaItem*") then r.SetMediaItemSelected(item, true) end end
  for _, track in ipairs(init_sel_tracks) do if r.ValidatePtr(track, "MediaTrack*") then r.SetTrackSelected(track, true) end end
  r.UpdateArrange()

  trace('Render cleanup finished')
  return targets
end

-- =======================================================
-- JKK RENDER QUEUE (snapshot + sequential runner)
-- =======================================================
local queue_source_names = {
  [0] = "Master mix", [1] = "Selected tracks (stems)", [2] = "Selected Regions (Matrix)",
  [3] = "Selected Regions (Time Selection)", [4] = "Selected media items (Grouped)",
  [5] = "Selected media items (Separately)",
}
local queue_format_names = { [0] = "WAV", [1] = "AIFF", [2] = "FLAC", [3] = "MP3", [4] = "OGG Opus", [5] = "OGG Vorbis", [6] = "MP4", [7] = "MOV" }
local queue_depth_names = {
  [0] = { [0] = "8-bit", [1] = "16-bit", [2] = "24-bit", [3] = "32-bit", [4] = "32-bit float", [5] = "64-bit float" },
  [1] = { [0] = "8-bit", [1] = "16-bit", [2] = "24-bit", [3] = "32-bit" },
  [2] = { [0] = "16-bit", [1] = "24-bit", [2] = "32-bit" },
}

local function QueueSourceText(tab)
  local text = queue_source_names[tab.render_source] or "?"
  if tab.render_source == 0 or tab.render_source == 1 then
    if tab.render_bounds == 1 then
      text = text .. string.format(", time selection %.2fs ~ %.2fs", tab.bounds_start or 0, tab.bounds_end or 0)
    else
      text = text .. ", entire project"
    end
  end
  return text
end

local function QueueFormatText(tab, first_target)
  local fmt = queue_format_names[tab.format_idx] or "WAV"
  if Video.is_video(tab.format_idx) then
    fmt = Video.describe(tab, vid_sizes_w[tab.vid_size_idx+1] or 1920,
      vid_sizes_h[tab.vid_size_idx+1] or 1080, vid_fps_vals[tab.vid_fps_idx+1] or 60)
  end
  local depth = queue_depth_names[tab.format_idx] and queue_depth_names[tab.format_idx][tab.bit_depth_idx]
  if depth then fmt = fmt .. " " .. depth end
  first_target = first_target or {}
  return fmt .. " | " .. GetDisplaySR(tab, first_target.item) .. " | " .. GetDisplayCH(tab, first_target.track)
end

-- 큐에 넣을 때의 Region Matrix: Matrix 모드는 현재 Matrix 전체, Time Selection 모드는 겹치는 Region → Master
local function BuildQueueMatrix(tab)
  if tab.render_source == 2 then return CaptureRegionRenderMatrix() end
  if tab.render_source == 3 then
    local ts_start, ts_end = r.GetSet_LoopTimeRange(false, false, 0, 0, false)
    local matrix = {}
    if ts_end <= ts_start then return matrix end
    local master_tr = r.GetMasterTrack(0)
    for _, region in ipairs(GetProjectRegions()) do
      if region.start_pos < ts_end and region.end_pos > ts_start then matrix[region.index] = { master_tr } end
    end
    return matrix
  end
  return nil
end

local function AddTabToQueue(tab)
  if Video.is_video(tab.format_idx) and Video.is_ffmpeg(tab) then
    local ready, why = FFmpeg.preflight()
    local fmt, err = GetRenderFormatString(tab)
    if not ready or not fmt then r.ShowMessageBox(why or err, 'JKK FFmpeg', 0); return end
  end
  -- The preview can reuse the previous frame's targets during mouse gestures.
  local previews, items_to_process = GeneratePreviewList(tab, true)
  if #items_to_process == 0 then return end
  local names = {}
  for i, p in ipairs(previews or {}) do names[i] = p.name end
  queue:Add(tab, items_to_process, BuildQueueMatrix(tab), {
    summary = QueueFormatText(tab, items_to_process and items_to_process[1]),
    source_name = QueueSourceText(tab),
    previews = names,
  })
  SaveAllExtState()
end

local function RenderQueueEntry(entry)
  local items, matrix_or_err = RenderQueue.Resolve(entry)
  if not items then return false, matrix_or_err end

  -- 예전 버전에서 저장된 스냅샷에 없는 값은 기본값으로 채운다
  local tab = CreateDefaultTabState(entry.label)
  for k, v in pairs(entry.settings) do tab[k] = v end
  NormalizeGroupedFormat(tab)

  local ok, result = pcall(PerformRender, tab, items, { queue = true, matrix = matrix_or_err })
  if not ok then return false, "Script error: " .. tostring(result) end

  -- 실패 판정: 출력 파일이 없거나, 덮어쓸 파일이 렌더 전과 그대로(크기/수정시각 동일, js_ReaScriptAPI 필요)
  local targets = result
  if #targets == 0 then return true, "Rendered (output files could not be verified)" end
  local missing, unchanged = 0, 0
  for _, t in ipairs(targets) do
    local after = FileStamp(t.path)
    if not after then
      missing = missing + 1
    elseif t.before and t.before ~= "?" and after == t.before then
      unchanged = unchanged + 1
    end
  end
  if missing > 0 or unchanged > 0 then
    local parts = {}
    if missing > 0 then parts[#parts + 1] = string.format("%d missing", missing) end
    if unchanged > 0 then parts[#parts + 1] = string.format("%d not updated", unchanged) end
    return false, string.format("%s of %d output file(s) (render cancelled or failed?)", table.concat(parts, ", "), #targets)
  end
  return true, string.format("%d file(s) rendered", #targets)
end

local function StartQueueRun(ids)
  if queue_run or not ids or #ids == 0 then return end
  queue_run = { ids = ids, pos = 1, folders = {}, folder_seen = {}, stop = false }
end

local function FinishQueueRun()
  if not queue_run then return end
  for _, e in ipairs(queue.entries) do
    if e.status == RenderQueue.RUNNING then e.status = RenderQueue.PENDING end
  end
  for _, path in ipairs(queue_run.folders) do OpenFolder(path) end
  queue_run = nil
  SaveAllExtState()
end

-- 프레임마다 한 단계씩: 먼저 "Rendering..." 상태를 한 프레임 그린 뒤, 다음 프레임에서 실제로 렌더한다
local function StepQueueRun()
  if not queue_run then return end
  if queue_run.stop then FinishQueueRun() return end

  local id = queue_run.ids[queue_run.pos]
  if not id then FinishQueueRun() return end

  local entry = queue:Find(id)
  if not entry then queue_run.pos = queue_run.pos + 1 return end

  if entry.status ~= RenderQueue.RUNNING then
    entry.status = RenderQueue.RUNNING
    entry.message = ""
    return
  end

  local ok, msg = RenderQueueEntry(entry)
  entry.status = ok and RenderQueue.DONE or RenderQueue.FAILED
  entry.message = msg or ""
  entry.finished = os.date("%H:%M")
  if ok then
    entry.checked = false  -- 완료 항목은 체크 해제 (다시 체크하면 재렌더 가능)
    if entry.settings.open_folder then
      local path = ResolveOutputDirectory(entry.settings.file_directory)
      if not queue_run.folder_seen[path] then
        queue_run.folder_seen[path] = true
        queue_run.folders[#queue_run.folders + 1] = path
      end
    end
  end
  queue_run.pos = queue_run.pos + 1
  SaveAllExtState()
end

-- The selected ITEMS, not the selected tracks, are the audio contributors.
-- REAPER cannot stem-render an arbitrary subset of media items via the normal
-- folder stem source. We temporarily mute every unselected/out-of-group item,
-- preserve selected items' own mute state, and render the root's stem once.
-- Routing through any selected nested folder bus (and its FX) remains intact.
-- Both track and item mute/solo are restored after EACH render or queue add.
local function Main()
  esc_dismissed_popup = false
  r.ImGui_PushFont(ctx, font, 14)
  r.ImGui_SetNextWindowSize(ctx, 960, 900, r.ImGui_Cond_FirstUseEver())
  r.ImGui_SetNextWindowSizeConstraints(ctx, 880, 850, 3840, 2160)

  local style_pop_count, color_pop_count = ApplyTheme(ctx)
  -- Keep modal dimming dark regardless of the shared theme's default overlay.
  r.ImGui_PushStyleColor(ctx, r.ImGui_Col_ModalWindowDimBg(), 0x00000059)
  color_pop_count = color_pop_count + 1

  local visible, open_flag = r.ImGui_Begin(ctx, 'JKK_Renderer', open, WindowChrome.flags())

  open = open_flag

  -- Esc: 창 닫기. 단, ! / # / $ 미니 팝업이 떠 있으면 미니 팝업만 닫는다
  -- (InputText는 Esc를 받으면 입력 전 값으로 되돌리므로 이번 프레임의 변경은 무시한다)
  if not fav_modal_open and not FFmpegSetup.open and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape()) then
    if popup_was_open then
      esc_dismissed_popup = true
      popup_dismissed = true
      popup_was_open = false
      popup_rect = nil
      file_input_set_focus = true
      r.ImGui_Function_SetValue(completion_callback, "caret_end", 3)
    elseif not (r.ImGui_IsWindowDocked and r.ImGui_IsWindowDocked(ctx)) then
      open = false
    end
  end

  if visible then
    if WindowChrome.header(ctx, 'JKK Renderer', 'renderer') then open = false end
    local is_focused = r.ImGui_IsWindowFocused(ctx, r.ImGui_FocusedFlags_RootAndChildWindows and r.ImGui_FocusedFlags_RootAndChildWindows() or 0)
    sel_mgr.Update(is_focused)
    local is_any_item_active = r.ImGui_IsAnyItemActive(ctx)

    -- =======================================================
    -- GLOBAL KEYBOARD SHORTCUTS
    -- =======================================================
    local ctrl_down = r.ImGui_IsKeyDown(ctx, r.ImGui_Key_LeftCtrl()) or
                      r.ImGui_IsKeyDown(ctx, r.ImGui_Key_RightCtrl()) or
                      r.ImGui_IsKeyDown(ctx, r.ImGui_Key_LeftSuper()) or
                      r.ImGui_IsKeyDown(ctx, r.ImGui_Key_RightSuper())
    -- Ctrl+T / Ctrl+W work even when an input field has keyboard focus.
    if is_focused and ctrl_down then
      if r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_T(), false) then
        AddRenderTab()
      elseif r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_W(), false) then
        DeleteRenderTab(active_tab_idx)
      end
    end
    if is_focused and not is_any_item_active then
      if not ctrl_down and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Space(), false) then
        r.Main_OnCommand(40044, 0)
      end
      if ctrl_down and r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Z(), false) then
        r.Main_OnCommand(40029, 0)
      end
    end

    if r.ImGui_BeginTabBar(ctx, "RenderTabBar", r.ImGui_TabBarFlags_Reorderable()) then
      local selection_request_at_start = pending_tab_selection
      local tab_to_delete = nil
      for idx, t_data in ipairs(tabs) do
        local tab_flags = (pending_tab_selection == idx) and r.ImGui_TabItemFlags_SetSelected() or 0
        local is_selected = r.ImGui_BeginTabItem(ctx, t_data.name .. "###tab_" .. tostring(idx), nil, tab_flags)
        if is_selected then
          if active_tab_idx ~= idx then
            active_tab_idx = idx
            SaveAllExtState()
          end
          r.ImGui_EndTabItem(ctx)
        end
        if r.ImGui_BeginPopupContextItem(ctx, "tab_ctx_" .. tostring(idx)) then
          if r.ImGui_MenuItem(ctx, "Rename Tab") then
            rename_tab_target = idx
            rename_input_buf = t_data.name
            request_open_rename_modal = true
          end
          if r.ImGui_MenuItem(ctx, "Duplicate Tab") then
            AddRenderTab(t_data.name .. " (Copy)", t_data)
          end
          if #tabs > 1 and r.ImGui_MenuItem(ctx, "Delete Tab") then tab_to_delete = idx end
          r.ImGui_EndPopup(ctx)
        end
      end
      if r.ImGui_TabItemButton(ctx, "+", r.ImGui_TabItemFlags_Trailing()) then
        AddRenderTab()
      end
      if tab_to_delete then DeleteRenderTab(tab_to_delete) end
      r.ImGui_EndTabBar(ctx)
      -- Clear only the selection request that existed before drawing tabs.
      -- '+' / Duplicate may create a NEW request mid-frame for the next frame.
      if pending_tab_selection == selection_request_at_start then
        pending_tab_selection = nil
      end
    end
    
    if request_open_rename_modal then
      r.ImGui_OpenPopup(ctx, "Rename Tab##RenameTabModal")
      request_open_rename_modal = false
    end

    local rename_modal_flags = WindowChrome.flags() | r.ImGui_WindowFlags_AlwaysAutoResize()
      | r.ImGui_WindowFlags_NoScrollbar() | r.ImGui_WindowFlags_NoScrollWithMouse()
    if r.ImGui_BeginPopupModal(ctx, "Rename Tab##RenameTabModal", nil, rename_modal_flags) then
      local close_rename = WindowChrome.header(ctx, 'Rename Tab', 'rename_tab')
      local escape_rename = r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape(), false)
      r.ImGui_Text(ctx, "Enter new tab name:")
      if r.ImGui_IsWindowAppearing(ctx) then r.ImGui_SetKeyboardFocusHere(ctx) end
      local enter_rename
      enter_rename, rename_input_buf = r.ImGui_InputText(ctx, "##rename_buf", rename_input_buf,
        r.ImGui_InputTextFlags_EnterReturnsTrue())

      local body_x, body_y = r.ImGui_GetCursorPos(ctx)
      local body_w = r.ImGui_GetContentRegionAvail(ctx)
      local btn_row_w = 172 -- 80 + gap(12) + 80
      r.ImGui_SetCursorPos(ctx, body_x + math.max(0, (body_w - btn_row_w) / 2), body_y)

      PushButton(ctx, "confirm")
      local ok_clicked = r.ImGui_Button(ctx, "OK", 80, 0)
      PopButton(ctx)
      r.ImGui_SameLine(ctx, 0, 12)
      local cancel_clicked = r.ImGui_Button(ctx, "Cancel", 80, 0)

      if close_rename or escape_rename or cancel_clicked then
        r.ImGui_CloseCurrentPopup(ctx)
      elseif ok_clicked or enter_rename then
        if rename_tab_target and tabs[rename_tab_target] and rename_input_buf ~= "" then
          tabs[rename_tab_target].name = rename_input_buf
          SaveAllExtState()
        end
        r.ImGui_CloseCurrentPopup(ctx)
      end
      r.ImGui_EndPopup(ctx)
    end

    local tab = tabs[active_tab_idx] or tabs[1]
    NormalizeGroupedFormat(tab)
    local previews, items_to_process = GeneratePreviewList(tab)
    local can_render = (#previews > 0)
    
    local enter_pressed = (r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Enter()) or r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_KeypadEnter()))
    local trigger_enter_render = tab.enter_to_render and enter_pressed and is_focused and can_render and not is_any_item_active

    r.ImGui_Spacing(ctx)

    if r.ImGui_BeginTable(ctx, "LayoutTable_v4", 2, r.ImGui_TableFlags_BordersInnerV() | r.ImGui_TableFlags_Resizable()) then
      r.ImGui_TableSetupColumn(ctx, "Left", r.ImGui_TableColumnFlags_WidthFixed(), 320)
      r.ImGui_TableSetupColumn(ctx, "Right", r.ImGui_TableColumnFlags_WidthStretch())
      r.ImGui_TableNextRow(ctx)
      r.ImGui_TableSetColumnIndex(ctx, 0)
      
      -- =======================================================
      -- LEFT PANE
      -- =======================================================
      r.ImGui_TextColored(ctx, GetColor("accent"), "Source & Bounds")
      r.ImGui_Spacing(ctx)

      r.ImGui_SetNextItemWidth(ctx, 180)
      _, tab.render_source = r.ImGui_Combo(ctx, '##src', tab.render_source, src_list, 15)
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Source")

      if tab.render_source == 0 or tab.render_source == 1 then
        r.ImGui_SetNextItemWidth(ctx, 180)
        _, tab.render_bounds = r.ImGui_Combo(ctx, '##bnd', tab.render_bounds, bnd_list)
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bounds")
        
        if tab.render_bounds == 1 then
          local ts_start, ts_end = r.GetSet_LoopTimeRange(false, false, 0, 0, false)
          tab.bounds_start = ts_start
          tab.bounds_end = ts_end
        else
          tab.bounds_start = 0.0
          tab.bounds_end = r.GetProjectLength(0)
        end
        local len = math.max(0, tab.bounds_end - tab.bounds_start)
        local range_str = string.format(" Range: %.2fs ~ %.2fs (%.2fs)", tab.bounds_start, tab.bounds_end, len)
        r.ImGui_TextDisabled(ctx, range_str)
      elseif tab.render_source == 2 then
        local rgn_count = GetMatrixRegions()
        if r.ImGui_Button(ctx, "Region Matrix (" .. tostring(rgn_count) .. ")##matrix_btn", 130) then
          r.Main_OnCommand(41888, 0)
        end
        r.ImGui_SameLine(ctx)
        local ts_start, ts_end = r.GetSet_LoopTimeRange(false, false, 0, 0, false)
        local has_time_selection = ts_end > ts_start
        if not has_time_selection then r.ImGui_BeginDisabled(ctx) end
        PushAccentButtonStyle(ctx)
        if r.ImGui_Button(ctx, "Set##matrix_set_btn", 42) then
          r.Undo_BeginBlock()
          SetMatrixFromTimeSelection()
          r.Undo_EndBlock(Undo.Label("renderer.set_region_matrix_from_time_selection"), -1)
        end
        PopAccentButtonStyle(ctx)
        if not has_time_selection then r.ImGui_EndDisabled(ctx) end
        if r.ImGui_IsItemHovered(ctx) then
          r.ImGui_SetTooltip(ctx, "Clear all Region Matrix assignments and assign overlapping regions to Master mix.")
        end
      elseif tab.render_source == 3 then
        local rgn_count, _, ts_start, ts_end = GetTimeSelectionRegions()
        local range_text
        if ts_end > ts_start then
          range_text = string.format(" %d regions in Time Selection (%.2fs - %.2fs)", rgn_count, ts_start, ts_end)
        else
          range_text = "No Time Selection"
        end
        r.ImGui_TextDisabled(ctx, range_text)
      else
        r.ImGui_BeginDisabled(ctx)
        r.ImGui_SetNextItemWidth(ctx, 180)
        r.ImGui_Combo(ctx, '##bnd_dis', 0, " N/A\0")
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bounds")
        r.ImGui_EndDisabled(ctx)
      end
      r.ImGui_Separator(ctx)
      r.ImGui_Spacing(ctx)

      r.ImGui_TextColored(ctx, GetColor("accent"), "Format Settings")
      r.ImGui_Spacing(ctx)

      r.ImGui_SetNextItemWidth(ctx, 180)
      local ch_names = {}
      for i = 1, 9 do
        if i == 1 then ch_names[i] = " Mono"
        elseif i == 2 then ch_names[i] = " Stereo"
        else ch_names[i] = " " .. tostring(i) .. "ch" end
      end
      local cur_ch_text = (tab.channels == 0) and " Auto (Follow Source)"
          or (ch_names[tab.channels] or " Stereo")
      
      if r.ImGui_BeginCombo(ctx, '##ch', cur_ch_text, r.ImGui_ComboFlags_HeightLargest()) then
        for i = 1, 9 do
          if r.ImGui_Selectable(ctx, ch_names[i], tab.channels == i) then tab.channels = i end
        end
        r.ImGui_Separator(ctx)
        if tab.render_source == 4 then r.ImGui_BeginDisabled(ctx) end
        if r.ImGui_Selectable(ctx, " Auto (Follow Source)", tab.channels == 0) and tab.render_source ~= 4 then tab.channels = 0 end
        if tab.render_source == 4 then r.ImGui_EndDisabled(ctx) end
        r.ImGui_EndCombo(ctx)
      end
      if r.ImGui_IsItemHovered(ctx) and tab.channels == 0 then
        r.ImGui_SetTooltip(ctx, "Automatically uses the channel count from the source track.")
      end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Channels")
      
      r.ImGui_SetNextItemWidth(ctx, 180)
      local cur_sr_text = " 48000"
      if tab.sr_idx == 0 then cur_sr_text = " Auto (Follow Source)"
      elseif tab.sr_idx == 12 then cur_sr_text = " Custom"
      else cur_sr_text = " " .. tostring(sr_values[tab.sr_idx]) end
      
      local combo_flags = r.ImGui_ComboFlags_HeightLargest and r.ImGui_ComboFlags_HeightLargest() or 0
      if r.ImGui_BeginCombo(ctx, '##sr', cur_sr_text, combo_flags) then
        for i = 1, 11 do
          if r.ImGui_Selectable(ctx, " " .. tostring(sr_values[i]), tab.sr_idx == i) then tab.sr_idx = i end
        end
        r.ImGui_Separator(ctx)
        if r.ImGui_Selectable(ctx, " Custom", tab.sr_idx == 12) then tab.sr_idx = 12 end
        r.ImGui_Separator(ctx)
        if tab.render_source == 4 then r.ImGui_BeginDisabled(ctx) end
        if r.ImGui_Selectable(ctx, " Auto (Follow Source)", tab.sr_idx == 0) and tab.render_source ~= 4 then tab.sr_idx = 0 end
        if tab.render_source == 4 then r.ImGui_EndDisabled(ctx) end
        r.ImGui_EndCombo(ctx)
      end
      if r.ImGui_IsItemHovered(ctx) and tab.sr_idx == 0 then
        r.ImGui_SetTooltip(ctx, "Automatically uses the sample rate of the selected media item.\nFalls back to Project Sample Rate if none found.")
      end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Rate")
      
      if tab.sr_idx == 12 then
        r.ImGui_SetNextItemWidth(ctx, 180)
        _, tab.custom_sr = r.ImGui_InputInt(ctx, '##csr', tab.custom_sr)
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Custom")
      end
      
      r.ImGui_SetNextItemWidth(ctx, 180)
      local fmt_changed, new_fmt = r.ImGui_Combo(ctx, '##fmt', tab.format_idx, format_list)
      if fmt_changed then
        tab.format_idx = new_fmt
        if Video.is_video(new_fmt) then tab.vid_encoder = 'ffmpeg' end
      end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Format")
      
      r.ImGui_SetNextItemWidth(ctx, 180)
      if tab.format_idx == 0 then
        local wav_bits = " 8-bit PCM\0 16-bit PCM\0 24-bit PCM\0 32-bit PCM\0 32-bit Float\0 64-bit Float\0"
        _, tab.bit_depth_idx = r.ImGui_Combo(ctx, '##bit', tab.bit_depth_idx, wav_bits)
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bit depth")
      elseif tab.format_idx == 1 then
        local aiff_bits = " 8-bit PCM\0 16-bit PCM\0 24-bit PCM\0 32-bit PCM\0"
        if tab.bit_depth_idx > 3 then tab.bit_depth_idx = 2 end
        _, tab.bit_depth_idx = r.ImGui_Combo(ctx, '##bit', tab.bit_depth_idx, aiff_bits)
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bit depth")
      elseif tab.format_idx == 2 then
        local flac_bits = " 16-bit\0 24-bit\0 32-bit\0"
        if tab.bit_depth_idx > 2 then tab.bit_depth_idx = 1 end
        _, tab.bit_depth_idx = r.ImGui_Combo(ctx, '##bit', tab.bit_depth_idx, flac_bits)
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bit depth")
      elseif tab.format_idx == 3 then
        r.ImGui_BeginDisabled(ctx)
        r.ImGui_Combo(ctx, '##bit_dis', 0, " 320 kbps CBR\0")
        r.ImGui_EndDisabled(ctx)
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bitrate")
      elseif tab.format_idx == 4 then
        _, tab.opus_bitrate = r.ImGui_SliderInt(ctx, '##opus_br', math.floor(tab.opus_bitrate or 256), 6, 512, "%d kbps")
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Bitrate")
      elseif tab.format_idx == 5 then
        _, tab.vorbis_quality = r.ImGui_SliderDouble(ctx, '##vorbis_q', tab.vorbis_quality or 0.80, 0.0, 1.0, "%.2f VBR")
        r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Quality")
      elseif Video.is_video(tab.format_idx) then
        r.ImGui_SetNextItemWidth(ctx, 180)
        _, tab.vid_size_idx = r.ImGui_Combo(ctx, '##vid_size', tab.vid_size_idx, vid_size_list)
        r.ImGui_SameLine(ctx)
        r.ImGui_SetNextItemWidth(ctx, 80)
        _, tab.vid_fps_idx = r.ImGui_Combo(ctx, '##vid_fps', tab.vid_fps_idx, vid_fps_list)
        if tab.format_idx == 6 then
          r.ImGui_SetNextItemWidth(ctx, 180)
          local changed, idx = r.ImGui_Combo(ctx, '##video_encoder', tab.vid_encoder == 'legacy' and 1 or 0,
            ' FFmpeg H.264 (HQ)\0 Windows MPEG-4\0')
          if changed then tab.vid_encoder = idx == 1 and 'legacy' or 'ffmpeg' end
          r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, ' Encoder')
        end
        if Video.is_ffmpeg(tab) then
          r.ImGui_SetNextItemWidth(ctx, 180)
          _, tab.vid_quality = r.ImGui_Combo(ctx, '##video_quality', tab.vid_quality or 2, Video.quality_names)
          r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, ' Quality')
          PushButton(ctx, 'primary')
          if r.ImGui_Button(ctx, 'FFmpeg Setup / Check', 180, 0) then FFmpegSetup:show() end
          PopButton(ctx)
        end
      end
      
      r.ImGui_Separator(ctx)
      r.ImGui_Spacing(ctx)
      
      r.ImGui_TextColored(ctx, GetColor("accent"), "Post Processing")
      r.ImGui_Spacing(ctx)

      local chk_ps_changed, new_ps_chk = r.ImGui_Checkbox(ctx, "##ps_chk", tab.enable_pad_start or false)
      if chk_ps_changed then tab.enable_pad_start = new_ps_chk end
      
      r.ImGui_SameLine(ctx); r.ImGui_SetNextItemWidth(ctx, 160)
      local ps_changed, new_ps_len = r.ImGui_DragDouble(ctx, '##ps_val', tab.pad_start_len or 0.000, 0.05, 0.0, 3.0, "%.3f sec")
      if ps_changed then tab.pad_start_len = new_ps_len; tab.enable_pad_start = true end
      if r.ImGui_IsItemClicked(ctx, 1) then tab.pad_start_len = 0.000; tab.enable_pad_start = true end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Pad Start")

      local chk_t_changed, new_t_chk = r.ImGui_Checkbox(ctx, "##t_chk", tab.enable_tail)
      if chk_t_changed then tab.enable_tail = new_t_chk end
      
      r.ImGui_SameLine(ctx); r.ImGui_SetNextItemWidth(ctx, 160)
      local tail_changed, new_tail_len = r.ImGui_DragDouble(ctx, '##t_val', tab.tail_len, 0.1, 0.0, 10.0, "%.3f sec")
      if tail_changed then tab.tail_len = new_tail_len; tab.enable_tail = true end
      if r.ImGui_IsItemClicked(ctx, 1) then tab.tail_len = 1.000; tab.enable_tail = true end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Tail")
      
      local chk_fi_changed, new_fi_chk = r.ImGui_Checkbox(ctx, "##fi_chk", tab.enable_fadein)
      if chk_fi_changed then tab.enable_fadein = new_fi_chk end
      
      r.ImGui_SameLine(ctx); r.ImGui_SetNextItemWidth(ctx, 128)
      local fi_changed, new_fi_len = r.ImGui_DragDouble(ctx, '##fi_val', tab.fadein_len, 0.1, 0.0, 10.0, "%.3f sec")
      if fi_changed then tab.fadein_len = new_fi_len; tab.enable_fadein = true end
      if r.ImGui_IsItemClicked(ctx, 1) then tab.fadein_len = 0.000; tab.enable_fadein = true end
      r.ImGui_SameLine(ctx)
      
      local fi_clicked, fi_rclicked = DrawFadeCurveButton(ctx, "fsh_in", tab.fadein_shape, false)
      if fi_clicked then tab.fadein_shape = (tab.fadein_shape + 1) % 7; tab.enable_fadein = true end
      if fi_rclicked then r.ImGui_OpenPopup(ctx, "fi_shape_popup") end
      local new_fi_shape = DrawFadeCurveSelectorPopup(ctx, "fi_shape_popup", tab.fadein_shape, false)
      if new_fi_shape then tab.fadein_shape = new_fi_shape; tab.enable_fadein = true end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Fade in")
      
      local chk_fo_changed, new_fo_chk = r.ImGui_Checkbox(ctx, "##fo_chk", tab.enable_fadeout)
      if chk_fo_changed then tab.enable_fadeout = new_fo_chk end
      
      r.ImGui_SameLine(ctx); r.ImGui_SetNextItemWidth(ctx, 128)
      local fo_changed, new_fo_len = r.ImGui_DragDouble(ctx, '##fo_val', tab.fadeout_len, 0.1, 0.0, 10.0, "%.3f sec")
      if fo_changed then tab.fadeout_len = new_fo_len; tab.enable_fadeout = true end
      if r.ImGui_IsItemClicked(ctx, 1) then tab.fadeout_len = 0.000; tab.enable_fadeout = true end
      r.ImGui_SameLine(ctx)
      
      local fo_clicked, fo_rclicked = DrawFadeCurveButton(ctx, "fsh_out", tab.fadeout_shape, true)
      if fo_clicked then tab.fadeout_shape = (tab.fadeout_shape + 1) % 7; tab.enable_fadeout = true end
      if fo_rclicked then r.ImGui_OpenPopup(ctx, "fo_shape_popup") end
      local new_fo_shape = DrawFadeCurveSelectorPopup(ctx, "fo_shape_popup", tab.fadeout_shape, true)
      if new_fo_shape then tab.fadeout_shape = new_fo_shape; tab.enable_fadeout = true end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Fade out")
      
      r.ImGui_Spacing(ctx)
      r.ImGui_Spacing(ctx)
      
      local chk_n_changed, new_n_chk = r.ImGui_Checkbox(ctx, "##n_chk", tab.enable_norm)
      if chk_n_changed then tab.enable_norm = new_n_chk end
      r.ImGui_SameLine(ctx); r.ImGui_SetNextItemWidth(ctx, 160)
      local n_changed, new_n_val = r.ImGui_DragDouble(ctx, '##n_val', tab.norm_val, 0.5, -30.0, 0.0, "%.1f LUFS-I")
      if n_changed then tab.norm_val = new_n_val; tab.enable_norm = true end
      if r.ImGui_IsItemClicked(ctx, 1) then tab.norm_val = -24.0; tab.enable_norm = true end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Normalize")
      
      local chk_l_changed, new_l_chk = r.ImGui_Checkbox(ctx, "##l_chk", tab.enable_limit)
      if chk_l_changed then tab.enable_limit = new_l_chk end
      r.ImGui_SameLine(ctx); r.ImGui_SetNextItemWidth(ctx, 160)
      local l_changed, new_l_val = r.ImGui_DragDouble(ctx, '##l_val', tab.limit_val, 0.1, -10.0, 0.0, "%.1f dB Peak")
      if l_changed then tab.limit_val = new_l_val; tab.enable_limit = true end
      if r.ImGui_IsItemClicked(ctx, 1) then tab.limit_val = 0.0; tab.enable_limit = true end
      r.ImGui_SameLine(ctx); r.ImGui_Text(ctx, " Limit")
      
      r.ImGui_Separator(ctx)
      r.ImGui_Spacing(ctx)
      
      r.ImGui_TextColored(ctx, GetColor("accent"), "File Settings")
      r.ImGui_Spacing(ctx)

      if tab.render_source == 1 or tab.render_source == 4 or tab.render_source == 5 then
        _, tab.via_master = r.ImGui_Checkbox(ctx, ' Render via master', tab.via_master)
      else
        r.ImGui_BeginDisabled(ctx)
        r.ImGui_Checkbox(ctx, ' Render via master', false)
        r.ImGui_EndDisabled(ctx)
      end

      if tab.render_source == 4 or tab.render_source == 5 then
        _, tab.embed_take_marker = r.ImGui_Checkbox(ctx, ' Embed take marker', tab.embed_take_marker)
      else
        r.ImGui_BeginDisabled(ctx)
        r.ImGui_Checkbox(ctx, ' Embed take marker', false)
        r.ImGui_EndDisabled(ctx)
      end
      
      _, tab.preserve_meta = r.ImGui_Checkbox(ctx, ' Preserve source metadata', tab.preserve_meta)
      
      _, tab.embed_meta = r.ImGui_Checkbox(ctx, ' Embed metadata', tab.embed_meta)
      r.ImGui_SameLine(ctx)
      PushAccentButtonStyle(ctx)
      if r.ImGui_Button(ctx, "Edit", 40, 20) then
        r.Main_OnCommand(42397, 0)
      end
      PopAccentButtonStyle(ctx)
      
      r.ImGui_Separator(ctx)
      r.ImGui_Spacing(ctx)
      
      r.ImGui_TextColored(ctx, GetColor("accent"), "Output Actions")
      r.ImGui_Spacing(ctx)

      _, tab.add_to_proj = r.ImGui_Checkbox(ctx, ' Add to project', tab.add_to_proj)
      _, tab.add_to_queue = r.ImGui_Checkbox(ctx, ' Add to render queue', tab.add_to_queue)
      if r.ImGui_IsItemHovered(ctx) then
        r.ImGui_SetTooltip(ctx, "The main button adds the current settings and targets to the JKK render queue\n(shown under the preview list) instead of rendering right away.")
      end
      _, tab.enter_to_render = r.ImGui_Checkbox(ctx, ' Enter to render', tab.enter_to_render)
      _, tab.auto_close = r.ImGui_Checkbox(ctx, ' Auto-Close when finished', tab.auto_close)
      _, tab.open_folder = r.ImGui_Checkbox(ctx, ' Open folder after render', tab.open_folder)
      
      local avail_w, avail_h = r.ImGui_GetContentRegionAvail(ctx)
      local btn_h = 50
      if avail_h > btn_h then r.ImGui_SetCursorPosY(ctx, r.ImGui_GetCursorPosY(ctx) + avail_h - btn_h) end
      
      local sub_btn_w = 55
      local main_btn_w = math.max(120, avail_w - sub_btn_w - 18)

      r.ImGui_PushFont(ctx, font_btn, 23)
      PushButton(ctx, "confirm")
      local render_btn_txt = tab.add_to_queue and "Add to Queue" or "Render"

      local main_btn_disabled = (not can_render) or queue_run ~= nil or pending_video_render ~= nil
      if main_btn_disabled then r.ImGui_BeginDisabled(ctx) end
      local render_btn_clicked = r.ImGui_Button(ctx, render_btn_txt, main_btn_w, btn_h)
      if main_btn_disabled then r.ImGui_EndDisabled(ctx) end

      if (render_btn_clicked or trigger_enter_render) and not main_btn_disabled then
        if tab.add_to_queue then
          -- JKK 큐에 현재 탭 설정 + 대상을 스냅샷으로 추가 (렌더는 큐 목록의 Render Queue에서)
          AddTabToQueue(tab)
        elseif Video.is_video(tab.format_idx) then
          -- Enter native video rendering only after this ImGui frame has ended.
          local settings, targets = {}, {}
          for k,v in pairs(tab) do settings[k]=v end
          for i,v in ipairs(items_to_process) do targets[i]=v end
          pending_video_render={tab=settings,targets=targets,project=r.EnumProjects(-1)}
          TraceVideoRender('Video render requested; waiting for UI frame to finish')
        else
          local render_ok, render_err = pcall(PerformRender, tab, items_to_process)
          if not render_ok then r.ShowMessageBox(tostring(render_err), 'JKK Renderer', 0)
          else
            if tab.open_folder then OpenFolder(ResolveOutputDirectory(tab.file_directory)) end
            if tab.auto_close then open = false end
          end
        end
      end
      
      PopButton(ctx)
      r.ImGui_PopFont(ctx)

      r.ImGui_SameLine(ctx)
      PushAccentButtonStyle(ctx)
      if r.ImGui_Button(ctx, "Orig.\nRender##orig_render", sub_btn_w, btn_h) then
        r.Main_OnCommand(40015, 0) 
        open = false               
      end
      PopAccentButtonStyle(ctx)
      if r.ImGui_IsItemHovered(ctx) then
        r.ImGui_SetTooltip(ctx, "Open REAPER's original render dialog (40015) and exit script.")
      end
      
      -- =======================================================
      -- RIGHT PANE
      -- =======================================================
      r.ImGui_TableSetColumnIndex(ctx, 1)

      -- 1. Directory
      r.ImGui_AlignTextToFramePadding(ctx)
      r.ImGui_Indent(ctx, 16)
      r.ImGui_Text(ctx, "Directory:")
      r.ImGui_SameLine(ctx, 95)
      r.ImGui_SetNextItemWidth(ctx, -131)
      _, tab.file_directory = r.ImGui_InputText(ctx, '##dir', tab.file_directory)
      
      r.ImGui_SameLine(ctx)
      PushAccentButtonStyle(ctx)
      if r.ImGui_Button(ctx, 'Browse...', 80) then
        if r.JS_Dialog_BrowseForFolder then
          local start_browse_dir = ResolveOutputDirectory(tab.file_directory)
          local ret, folder = r.JS_Dialog_BrowseForFolder("Output Directory", start_browse_dir)
          if ret == 1 and folder ~= "" then tab.file_directory = folder end
        end
      end
      PopAccentButtonStyle(ctx)
      
      r.ImGui_SameLine(ctx)
      PushAccentButtonStyle(ctx)
      if r.ImGui_Button(ctx, '★##fav_btn', 35) then r.ImGui_OpenPopup(ctx, 'fav_popup') end
      PopAccentButtonStyle(ctx)
      r.ImGui_Unindent(ctx, 16)
      
      local open_add_fav_modal = false
      if r.ImGui_BeginPopup(ctx, 'fav_popup') then
        if r.ImGui_MenuItem(ctx, "+ Add Current Directory to Favorites...") then
          local resolved_fav = ResolveOutputDirectory(tab.file_directory)
          fav_name_buf = resolved_fav:match("([^\\/]+)$") or "My Favorite"
          open_add_fav_modal = true
        end
        if #favorites > 0 then
          r.ImGui_Separator(ctx)
          local del_idx = nil
          for idx, fav in ipairs(favorites) do
            local display_str = string.format("%s (%s)", fav.name, SmartShortenPath(ctx, fav.path, 220))
            if r.ImGui_MenuItem(ctx, display_str) then tab.file_directory = fav.path end
            if r.ImGui_BeginPopupContextItem(ctx, "fav_ctx_" .. tostring(idx)) then
              if r.ImGui_MenuItem(ctx, "Delete Favorite") then del_idx = idx end
              r.ImGui_EndPopup(ctx)
            end
          end
          if del_idx then table.remove(favorites, del_idx); SaveAllExtState() end
        end
        r.ImGui_EndPopup(ctx)
      end

      if open_add_fav_modal then
        r.ImGui_OpenPopup(ctx, "AddFavoriteModal")
        fav_modal_open = true
      end

      r.ImGui_SetNextWindowSize(ctx, 400, 200, r.ImGui_Cond_Always())
      local fav_modal_flags = WindowChrome.flags() | r.ImGui_WindowFlags_NoResize()
        | r.ImGui_WindowFlags_NoScrollbar() | r.ImGui_WindowFlags_NoScrollWithMouse()
      if r.ImGui_BeginPopupModal(ctx, "AddFavoriteModal", nil, fav_modal_flags) then
        local close_fav = WindowChrome.header(ctx, 'Favorite Directory', 'favorite_directory')
        local escape_fav = r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape(), false)
        local resolved_fav_dir = ResolveOutputDirectory(tab.file_directory)

        -- Center the input, path and button row together in the area below the header.
        local body_x, body_y = r.ImGui_GetCursorPos(ctx)
        local body_w, body_h = r.ImGui_GetContentRegionAvail(ctx)
        local frame_h = r.ImGui_GetFrameHeight(ctx)
        local line_h = r.ImGui_GetTextLineHeight(ctx)
        local gap = 10
        local body_content_h = frame_h * 2 + line_h + gap * 2
        local input_w = math.min(320, body_w)
        local content_y = body_y + math.max(0, (body_h - body_content_h) / 2)
        r.ImGui_SetCursorPos(ctx, body_x + (body_w - input_w) / 2,
          content_y)
        r.ImGui_SetNextItemWidth(ctx, input_w)
        if r.ImGui_IsWindowAppearing(ctx) then r.ImGui_SetKeyboardFocusHere(ctx) end
        local enter_fav
        enter_fav, fav_name_buf = r.ImGui_InputText(ctx, "##fav_name", fav_name_buf,
          r.ImGui_InputTextFlags_EnterReturnsTrue() | r.ImGui_InputTextFlags_AutoSelectAll())

        local path_text = "Path: " .. SmartShortenPath(ctx, resolved_fav_dir, input_w - r.ImGui_CalcTextSize(ctx, "Path: "))
        r.ImGui_SetCursorPos(ctx, body_x + (body_w - r.ImGui_CalcTextSize(ctx, path_text)) / 2,
          content_y + frame_h + gap)
        r.ImGui_TextDisabled(ctx, path_text)

        r.ImGui_SetCursorPos(ctx, body_x + (body_w - 172) / 2,
          content_y + frame_h + line_h + gap * 2)
        PushButton(ctx, "confirm")
        local save_fav = r.ImGui_Button(ctx, "Save", 80, frame_h)
        PopButton(ctx)
        r.ImGui_SameLine(ctx, 0, 12)
        local cancel_fav = r.ImGui_Button(ctx, "Cancel", 80, frame_h)
        if close_fav or escape_fav or cancel_fav then
          r.ImGui_CloseCurrentPopup(ctx)
          fav_modal_open = false
        elseif save_fav or enter_fav then
          if fav_name_buf ~= "" then
            table.insert(favorites, { name = fav_name_buf, path = resolved_fav_dir })
            SaveAllExtState()
          end
          r.ImGui_CloseCurrentPopup(ctx)
          fav_modal_open = false
        end
        r.ImGui_EndPopup(ctx)
      else
        fav_modal_open = false
      end

      -- 2. File name + Renamer와 동일한 자동완성 입력
      r.ImGui_AlignTextToFramePadding(ctx)
      r.ImGui_Indent(ctx, 16)
      r.ImGui_Text(ctx, "File name:")
      r.ImGui_SameLine(ctx, 95)

      local file_input_w = r.ImGui_GetContentRegionAvail(ctx) - 162
      r.ImGui_SetNextItemWidth(ctx, file_input_w)
      if file_input_set_focus then
        r.ImGui_SetKeyboardFocusHere(ctx, 0)
      end

      r.ImGui_Function_SetValue(completion_callback, "tab_requested", 0)
      r.ImGui_Function_SetValue(completion_callback, "up_requested", 0)
      r.ImGui_Function_SetValue(completion_callback, "down_requested", 0)

      local file_input_flags = r.ImGui_InputTextFlags_CallbackCompletion()
                           | r.ImGui_InputTextFlags_CallbackHistory()
                           | r.ImGui_InputTextFlags_CallbackAlways()
      if file_input_set_focus and select_all_on_initial_file_focus then
        file_input_flags = file_input_flags | r.ImGui_InputTextFlags_AutoSelectAll()
        select_all_on_initial_file_focus = false
      end

      local file_input_min_x = r.ImGui_GetCursorScreenPos(ctx)
      local file_name_changed, new_file_pattern = r.ImGui_InputText(
        ctx, '##fn', tab.file_pattern, file_input_flags, completion_callback)
      -- 입력창이 꺼져 있으면 다시 켜질 때 file_pattern을 새로 읽으므로 콜백 교체는 필요 없다
      if not r.ImGui_IsItemActive(ctx) then
        r.ImGui_Function_SetValue(completion_callback, "replace_once", 0)
      end
      if esc_dismissed_popup then file_name_changed = false end
      if file_name_changed then
        tab.file_pattern = new_file_pattern
        suppress_initial_autocomplete = false
      end
      
      local file_input_focused = r.ImGui_IsItemFocused(ctx)
      local is_input_hovered = r.ImGui_IsItemHovered(ctx)
      local file_input_max_y = select(2, r.ImGui_GetItemRectMax(ctx))
      if file_input_set_focus then file_input_set_focus = false end

      local tab_requested = r.ImGui_Function_GetValue(completion_callback, "tab_requested") == 1
      local up_requested = r.ImGui_Function_GetValue(completion_callback, "up_requested") == 1
      local down_requested = r.ImGui_Function_GetValue(completion_callback, "down_requested") == 1
      local keyboard_popup_event = tab_requested or up_requested or down_requested

      local mouse_clicked = r.ImGui_IsMouseClicked(ctx, 0)
      if popup_was_open and mouse_clicked then
          local mx, my = r.ImGui_GetMousePos(ctx)
          local in_popup = false
          if popup_rect then
              if mx >= popup_rect.min_x and mx <= popup_rect.max_x and my >= popup_rect.min_y and my <= popup_rect.max_y then
                  in_popup = true
              end
          end
          if not is_input_hovered and not in_popup then
              popup_dismissed = true
          end
      end

      r.ImGui_SameLine(ctx, 0, 6)
      if r.ImGui_Button(ctx, "?##filename_help", 24, 0) then end
      if r.ImGui_IsItemHovered(ctx) then
        r.ImGui_SetTooltip(ctx,
          "Type ! to search UCS categories.\n" ..
          "Type # to change render settings (Source, Bounds, Channels, Rate, Format and Bit Depth).\n" ..
          "Type $ to search and insert filename wildcards.\n" ..
          "Use Up/Down to navigate, Tab to select the first result, or Enter to select the highlighted result.")
      end

      r.ImGui_SameLine(ctx, 0, 8)
      PushAccentButtonStyle(ctx)
      if r.ImGui_Button(ctx, 'Wildcards', 123) then r.ImGui_OpenPopup(ctx, 'w_popup') end
      PopAccentButtonStyle(ctx)
      r.ImGui_Unindent(ctx, 16)

      local clean_search_buf = (tab.file_pattern or ""):gsub("[%s\t]+$", "")
      local trigger_char, filter_str = clean_search_buf:match(".*([!#$])([^%s!#$]*)$")
      if trigger_char == nil then popup_dismissed = false end

      local show_autocomplete = (file_input_focused or keyboard_popup_event or popup_was_open)
          and not popup_dismissed
          and not suppress_initial_autocomplete
          and trigger_char ~= nil
          and not (tab.file_pattern or ""):match("%s$")

      local filtered_shortcuts = {}
      if show_autocomplete then
        local source_list = trigger_char == "$" and w_list
            or (trigger_char == "!" and ucs_list or render_shortcuts)
        filtered_shortcuts = FilterShortcutList(source_list, filter_str, trigger_char)
        if tab.render_source == 4 and trigger_char == "#" then
          local allowed = {}
          for _, candidate in ipairs(filtered_shortcuts) do
            if candidate.insert ~= "#chauto" and candidate.insert ~= "#rateauto" then
              allowed[#allowed + 1] = candidate
            end
          end
          filtered_shortcuts = allowed
        end
        if #filtered_shortcuts == 0 then show_autocomplete = false end
      end

      -- 필터 글자가 바뀌면 선택은 첫 항목으로 (JKK_Search와 같음)
      local popup_key = tostring(trigger_char) .. "\1" .. tostring(filter_str)
      if popup_key ~= last_popup_key then
        last_popup_key = popup_key
        popup_sel_idx = 1
      end
      popup_sel_idx = math.max(1, math.min(popup_sel_idx,
          #filtered_shortcuts > 0 and #filtered_shortcuts or 1))

      if show_autocomplete then
        if up_requested then
          popup_sel_idx = math.max(1, popup_sel_idx - 1)
          popup_scroll_to_sel = true
        elseif down_requested then
          popup_sel_idx = math.min(#filtered_shortcuts, popup_sel_idx + 1)
          popup_scroll_to_sel = true
        end
      end

      -- 고른 항목 넣기: 뒤에 띄어쓰기 없음, 커서는 맨 끝 (# 는 설정만 바꾸고 글자는 지운다)
      local function SelectAutocompleteItem(selected_item)
        if not selected_item then return end
        local insert = selected_item.insert or ""
        local new_text
        if trigger_char == "#" then
          new_text = clean_search_buf:gsub("#[^%s!#$]*$", "", 1)
          ApplyRenderShortcut(tab, insert:sub(2))
        elseif trigger_char == "$" then
          new_text = clean_search_buf:gsub("%$[^%s!#$]*$", function() return insert end, 1)
        elseif trigger_char == "!" then
          new_text = clean_search_buf:gsub("![^%s!#$]*$", function() return insert end, 1)
        end
        if new_text then SetFilePatternFromPopup(tab, new_text) end
        show_autocomplete = false
      end

      -- Tab: 현재 선택된 항목 넣기 (예전에는 항상 첫 항목)
      if show_autocomplete and tab_requested then
        SelectAutocompleteItem(filtered_shortcuts[popup_sel_idx] or filtered_shortcuts[1])
      end

      if show_autocomplete and (r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Enter())
          or r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_KeypadEnter())) then
        SelectAutocompleteItem(filtered_shortcuts[popup_sel_idx])
      end
      
      if r.ImGui_BeginPopup(ctx, 'w_popup') then
        if r.ImGui_MenuItem(ctx, "Project Name ($project)") then tab.file_pattern = tab.file_pattern .. "$project" end
        if r.ImGui_MenuItem(ctx, "Selected Track Name ($track)") then tab.file_pattern = tab.file_pattern .. "$track" end
        if r.ImGui_MenuItem(ctx, "Selected Region Name ($region)") then tab.file_pattern = tab.file_pattern .. "$region" end
        if r.ImGui_MenuItem(ctx, "Selected Item ($item)") then tab.file_pattern = tab.file_pattern .. "$item" end
        if r.ImGui_MenuItem(ctx, "Files Number ($filenumber[01])") then tab.file_pattern = tab.file_pattern .. "$filenumber[01]" end
        if r.ImGui_BeginMenu(ctx, "Format") then
          if r.ImGui_MenuItem(ctx, "Sample Rate ($sampleratek)") then tab.file_pattern = tab.file_pattern .. "$sampleratek" end
          if r.ImGui_MenuItem(ctx, "Channels ($channels)") then tab.file_pattern = tab.file_pattern .. "$channels" end
          r.ImGui_EndMenu(ctx)
        end
        if r.ImGui_BeginMenu(ctx, "Time & Date") then
          if r.ImGui_MenuItem(ctx, "yyyy-mm-dd ($date)") then tab.file_pattern = tab.file_pattern .. "$date" end
          if r.ImGui_MenuItem(ctx, "hh_mm_ss ($time)") then tab.file_pattern = tab.file_pattern .. "$time" end
          if r.ImGui_MenuItem(ctx, "yyyy-mm-dd hh_mm_ss ($datetime)") then tab.file_pattern = tab.file_pattern .. "$datetime" end
          if r.ImGui_MenuItem(ctx, "yyyy ($year)") then tab.file_pattern = tab.file_pattern .. "$year" end
          if r.ImGui_MenuItem(ctx, "yy ($year2)") then tab.file_pattern = tab.file_pattern .. "$year2" end
          if r.ImGui_MenuItem(ctx, "mm ($month)") then tab.file_pattern = tab.file_pattern .. "$month" end
          if r.ImGui_MenuItem(ctx, "Month Name English ($monthname)") then tab.file_pattern = tab.file_pattern .. "$monthname" end
          if r.ImGui_MenuItem(ctx, "dd ($day)") then tab.file_pattern = tab.file_pattern .. "$day" end
          if r.ImGui_MenuItem(ctx, "Day Name English ($dayname)") then tab.file_pattern = tab.file_pattern .. "$dayname" end
          if r.ImGui_MenuItem(ctx, "hh 24-hour format ($hour)") then tab.file_pattern = tab.file_pattern .. "$hour" end
          if r.ImGui_MenuItem(ctx, "hh 12-hour format ($hour12)") then tab.file_pattern = tab.file_pattern .. "$hour12" end
          if r.ImGui_MenuItem(ctx, "AM or PM ($ampm)") then tab.file_pattern = tab.file_pattern .. "$ampm" end
          if r.ImGui_MenuItem(ctx, "mm ($minute)") then tab.file_pattern = tab.file_pattern .. "$minute" end
          if r.ImGui_MenuItem(ctx, "ss ($second)") then tab.file_pattern = tab.file_pattern .. "$second" end
          if r.ImGui_MenuItem(ctx, "Daytime, Monthname... ($localtime)") then tab.file_pattern = tab.file_pattern .. "$localtime" end
          r.ImGui_EndMenu(ctx)
        end
        if r.ImGui_MenuItem(ctx, "Unique ID ($uniqueid[N])") then tab.file_pattern = tab.file_pattern .. "$uniqueid[N]" end
        r.ImGui_EndPopup(ctx)
      end

      -- 자동완성 미니 팝업: JKK_Search와 같은 모양 (Modules/JKK_MiniPopup.lua)
      if show_autocomplete then
        local trig = trigger_char
        r.ImGui_PushFont(ctx, font, 14)
        local res = MiniPopup.Draw(ctx, mini_popup_state, {
          id = "Renderer Suggestions##jkk_renderer_mini",
          x = file_input_min_x, y = file_input_max_y, w = math.max(file_input_w, 440),
          palette = PopupPalette(),
          count = #filtered_shortcuts,
          key = tostring(trig) .. "\1" .. tostring(filter_str),
          selected = popup_sel_idx,
          ensure_visible = popup_scroll_to_sel,
          highlight = (filter_str or ""):lower(),
          columns = PopupColumns()[trig],
          right_from = (trig == "!") and 2 or nil,
          row = function(i)
            local item = filtered_shortcuts[i]
            if not item then return nil end
            if trig == "!" then
              return { cols = { item.insert, item.cat, item.sub }, tooltip = item.desc }
            end
            return { cols = { item.insert, item.name }, detail = item.desc }
          end,
        })
        r.ImGui_PopFont(ctx)
        popup_scroll_to_sel = false
        popup_was_open = true
        if res.rect then
          popup_rect = { min_x = res.rect.x, min_y = res.rect.y,
            max_x = res.rect.x + res.rect.w, max_y = res.rect.y + res.rect.h }
        end
        if res.clicked then
          popup_sel_idx = res.clicked
          SelectAutocompleteItem(filtered_shortcuts[res.clicked])
        elseif res.focused and not r.ImGui_IsMouseDown(ctx, 0) then
          -- 팝업(스크롤바 등)을 클릭해 포커스가 옮겨갔으면 입력창으로 돌려준다 (커서는 맨 끝)
          file_input_set_focus = true
          r.ImGui_Function_SetValue(completion_callback, "caret_end", 3)
        end
      else
        popup_sel_idx = 1
        popup_was_open = false
        popup_rect = nil
        popup_scroll_to_sel = false
      end
      
      r.ImGui_Spacing(ctx)

      -- PREVIEW WINDOWS
      local child_flags = r.ImGui_ChildFlags_Border and r.ImGui_ChildFlags_Border() or 0
      
      local box_h1 = 56
      if r.ImGui_BeginChild(ctx, "dir_box", 0, box_h1, child_flags) then
        local box_w, _ = r.ImGui_GetContentRegionAvail(ctx)
        local full_dir, is_empty, is_relative = ResolveOutputDirectory(tab.file_directory)
        local dir_title = is_empty and "Target Directory (project default render path):"
            or (is_relative and "Target Directory (relative to project folder):" or "Target Directory:")
        local display_dir = SmartShortenPath(ctx, full_dir, box_w - 40)
        
        local text_h = r.ImGui_GetTextLineHeight(ctx)
        local item_spacing_y = 4 
        local content_h = text_h * 2 + item_spacing_y
        r.ImGui_SetCursorPosY(ctx, (box_h1 - content_h) / 2)
        
        r.ImGui_SetCursorPosX(ctx, 16)
        r.ImGui_TextDisabled(ctx, dir_title)
        
        r.ImGui_SetCursorPosX(ctx, 16)
        r.ImGui_Text(ctx, display_dir)
        if r.ImGui_IsItemHovered(ctx) then r.ImGui_SetTooltip(ctx, full_dir) end
        
        r.ImGui_EndChild(ctx)
      end
      
      r.ImGui_Spacing(ctx)
      
      -- 큐에 항목이 있으면 미리보기 목록을 줄이고 그 아래에 큐 목록을 보여준다
      -- 큐 패널 열림/닫힘 애니메이션: 미리보기 높이가 전체 → 45%로 부드럽게 줄어든다
      local has_queue = queue:Count() > 0
      local now_t = r.time_precise()
      local anim_dt = math.max(0, math.min(0.1, now_t - (queue_anim_time or now_t)))
      queue_anim_time = now_t
      local step = anim_dt / QUEUE_ANIM_DURATION
      if queue_anim == nil then queue_anim = has_queue and 1 or 0 end -- 창을 열 때는 애니메이션 없이
      if has_queue then queue_anim = math.min(1, queue_anim + step)
      else queue_anim = math.max(0, queue_anim - step) end
      local show_queue_box = queue_anim > 0
      local preview_h = 0
      if show_queue_box then
        local _, right_avail_h = r.ImGui_GetContentRegionAvail(ctx)
        local split_h = math.max(110, math.floor(right_avail_h * 0.45))
        local t = queue_anim < 0.5 and 4 * queue_anim ^ 3 or 1 - ((-2 * queue_anim + 2) ^ 3) / 2 -- ease-in-out
        preview_h = math.floor(right_avail_h + (split_h - right_avail_h) * t)
        -- 아래 큐 상자가 최소 1px은 남도록
        preview_h = math.max(40, math.min(preview_h, right_avail_h - 6))
      end

      if r.ImGui_BeginChild(ctx, "preview_box", 0, preview_h, child_flags) then
        r.ImGui_SetCursorPosY(ctx, r.ImGui_GetCursorPosY(ctx) + 6)
        r.ImGui_SetCursorPosX(ctx, 16)
        
        local render_title_map = {
          [0] = "Master Mix to Render:", [1] = "Stems to Render (" .. tostring(#previews) .. "):",
          [2] = "Matrix Regions to Render (" .. tostring(#previews) .. "):",
          [3] = "Time Selection Regions to Render (" .. tostring(#previews) .. "):",
          [4] = "Items to Render (" .. tostring(#previews) .. "):",
          [5] = "Items to Render Separately (" .. tostring(#previews) .. "):"
        }
        local box_title = render_title_map[tab.render_source] or ("Items to Render (" .. tostring(#previews) .. "):")
        r.ImGui_TextDisabled(ctx, box_title)
        r.ImGui_SetCursorPosY(ctx, r.ImGui_GetCursorPosY(ctx) + 4)
        
        if #previews == 0 then
          local empty_msg_map = {
            [0] = " (Master mix ready)", [1] = " (No tracks selected)", [2] = " (No Matrix regions selected)",
            [3] = " (No regions overlap the Time Selection)", [4] = " (No items selected)", [5] = " (No items selected)"
          }
          local empty_msg = empty_msg_map[tab.render_source] or " (No items selected)"
          r.ImGui_SetCursorPosX(ctx, 16)
          r.ImGui_TextDisabled(ctx, empty_msg)
        else
          r.ImGui_Indent(ctx, 16)
          local table_flags = r.ImGui_TableFlags_RowBg() | r.ImGui_TableFlags_ScrollY()
          if r.ImGui_BeginTable(ctx, "PreviewTable", 3, table_flags) then
            r.ImGui_TableSetupColumn(ctx, "File Name", r.ImGui_TableColumnFlags_WidthStretch())
            r.ImGui_TableSetupColumn(ctx, "Sample Rate", r.ImGui_TableColumnFlags_WidthFixed(), 85)
            r.ImGui_TableSetupColumn(ctx, "Channels", r.ImGui_TableColumnFlags_WidthFixed(), 85)
            
            for i, p in ipairs(previews) do
              r.ImGui_TableNextRow(ctx)
              r.ImGui_TableNextColumn(ctx); r.ImGui_Text(ctx, p.name)
              r.ImGui_TableNextColumn(ctx); r.ImGui_Text(ctx, p.sr)
              r.ImGui_TableNextColumn(ctx); r.ImGui_Text(ctx, p.ch)
            end
            r.ImGui_EndTable(ctx)
          end
          r.ImGui_Unindent(ctx, 16)
        end

        r.ImGui_EndChild(ctx)
      end

      if show_queue_box then
        r.ImGui_Spacing(ctx)
        if r.ImGui_BeginChild(ctx, "queue_box", 0, 0, child_flags) then
          queue:Draw(ctx, {
            GetColor = GetColor,
            PushButton = PushButton,
            PopButton = PopButton,
            ctrl_down = ctrl_down,
            running = queue_run ~= nil,
            on_render = StartQueueRun,
            on_stop = function() if queue_run then queue_run.stop = true end end,
            on_changed = SaveAllExtState,
          })
          r.ImGui_EndChild(ctx)
        end
      end

      r.ImGui_EndTable(ctx)
    end
  end
  r.ImGui_End(ctx)
  FFmpegSetup:draw(ctx)
  
  r.ImGui_PopStyleVar(ctx, style_pop_count)
  r.ImGui_PopStyleColor(ctx, color_pop_count)
  r.ImGui_PopFont(ctx)
  FFmpegSetup:step()

  if pending_video_render then
    local request=pending_video_render
    r.defer(function()
      pending_video_render=nil
      if r.EnumProjects(-1)~=request.project then
        TraceVideoRender('Cancelled: active project changed before render')
        r.ShowMessageBox('The active project changed. Start the render again.', 'JKK Renderer', 0)
      else
        TraceVideoRender('UI frame finished; entering deferred render')
        local ok,err=pcall(PerformRender,request.tab,request.targets)
        if not ok then
          TraceVideoRender('ERROR: '..tostring(err))
          r.ShowMessageBox(tostring(err),'JKK Renderer',0)
        else
          if request.tab.open_folder then OpenFolder(ResolveOutputDirectory(request.tab.file_directory)) end
          if request.tab.auto_close then open=false end
        end
      end
      if open then r.defer(Main)
      elseif r.ImGui_DestroyContext then r.ImGui_DestroyContext(ctx) end
    end)
    return
  end

  -- JKK 큐 렌더: ImGui 프레임이 끝난 뒤 한 단계씩 진행 (렌더 명령은 끝날 때까지 블록된다)
  if open then StepQueueRun() end

  if open then r.defer(Main)
  else if r.ImGui_DestroyContext then r.ImGui_DestroyContext(ctx) end end
end

local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Main=meter and meter().wrap(r,'JKK_Renderer',Main) or Main
r.defer(Main)
