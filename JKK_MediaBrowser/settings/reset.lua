-- @noindex
-- JKK Media Browser: explicit, opt-in selective reset of PRIVATE user settings.
-- This module NEVER touches databases/, database backups, WAV, .reapeaks,
-- .jkksp or the separate REAPER resource Cache Registry.
-- Requests are staged while the browser runs and applied at NEXT startup,
-- before Session.persist and BrowserModel can read/write settings.
local M={}
local Layout=require('settings.layout_profiles')
local FILENAME='jkk_settings_reset_pending_v1.txt'
M.GROUPS={
  {id='history',label='Search History',description='최근 검색어와 검색 기록만 초기화',keys={'recent_searches','recent_search_limit'}},
  {id='favorites',label='Favorites',description='저장된 Favorite Filters만 초기화',keys={'favorites'}},
  {id='collections',label='Collections',description='저장된 Collections만 초기화',keys={'collections'}},
  {id='workspace',label='Search Workspace',description='검색 탭, 검색 조건, 마지막 작업 세션 초기화',keys={'search_tabs','session'}},
  {id='profiles',label='Panel Presets',description='Search Results와 File Inspector 프리셋·표시 설정 초기화',keys={'results','inspector','inspector_visible','typography','left_section_order','left_folder_height','settings_table_widths'}},
  {id='aliases',label='Folder Aliases',description='폴더의 사용자 지정 별칭만 초기화',keys={'folder_aliases'}},
  {id='shortcuts',label='Shortcuts',description='JKK 키보드 단축키 설정을 기본값으로 초기화',keys={'shortcuts'}},
  {id='thesaurus',label='Thesaurus',description='동의어 그룹과 활성화 설정 초기화',keys={'thesaurus','thesaurus_enabled'}},
  {id='preferences',label='General / Theme',description='미리듣기, Theme, Artwork 등 일반 환경설정 초기화',keys={'theme_mode','artwork','preview_seek_seconds','variation_visible','variation_silence_seconds','variation_threshold_db','auto_build_region_peaks','auto_build_visualizer_peaks','reaper_multi_layout','filter_defaults','viz_colors'}},
  {id='cache_prefs',label='Cache Preferences',description='.jkksp의 캐시 용량 및 자동 정리 설정만 초기화 (캐시 파일은 유지)',keys={'spectrogram_cache'}},
  {id='columns',label='Column Schema',description='columns_config.lua를 백업한 뒤 기본 컬럼 설정으로 복원 (DB는 유지)',column_file=true},
}
local lookup={}
for _,g in ipairs(M.GROUPS) do lookup[g.id]=g end
local function join(a,b) return tostring(a):gsub('[/\\]+$','')..'/'..b end
local function file_exists(path)
  local f=io.open(path,'rb');if f then f:close();return true end;return false
end
local function read(path)
  local f=io.open(path,'rb');if not f then return nil end
  local data=f:read('*a');f:close();return data
end
local function write(path,data)
  local f,err=io.open(path,'wb');if not f then return nil,err end
  local ok,why=f:write(data);local closed,reason=f:close()
  if not ok or not closed then return nil,why or reason end
  return true
end
function M.pending_path(private_dir) return join(private_dir,FILENAME) end
function M.stage(private_dir,selection)
  if type(private_dir)~='string' or private_dir=='' then return nil,'설정 폴더가 없습니다.' end
  local selected={}
  for _,group in ipairs(M.GROUPS) do if selection[group.id]==true then selected[#selected+1]=group.id end end
  if #selected==0 then return nil,'초기화 항목을 하나 이상 선택하세요.' end
  -- A fixed whitelist and line format: no paths or executable Lua are stored.
  local path=M.pending_path(private_dir)
  local temp=path..'.tmp'
  local ok,err=write(temp,'JKK-USER-RESET-v1\n'..table.concat(selected,'\n')..'\n')
  if not ok then return nil,err end
  -- A previous opt-in request must not be silently overwritten. To change
  -- selection, explicitly cancel that request first.
  if file_exists(path) then
    os.remove(temp)
    return nil,'기존 초기화 예약이 있습니다. 먼저 예약을 취소해 주세요.'
  end
  local moved,why=os.rename(temp,path)
  if not moved then os.remove(temp);return nil,why end
  return selected
end
function M.cancel_staged(private_dir)
  local path=M.pending_path(private_dir)
  if not file_exists(path) then return true end
  return os.remove(path)
end
function M.read_pending(private_dir)
  local body=read(M.pending_path(private_dir))
  if not body then return {} end
  local lines={}
  for line in (body..'\n'):gmatch('(.-)\n') do lines[#lines+1]=line end
  if lines[1]~='JKK-USER-RESET-v1' then return nil,'초기화 요청 파일의 형식이 잘못되었습니다.' end
  local selection,ids={},{}
  for i=2,#lines do
    local id=lines[i]
    if id~='' then
      if not lookup[id] then return nil,'알 수 없는 초기화 항목: '..id end
      if not selection[id] then selection[id]=true;ids[#ids+1]=id end
    end
  end
  return ids
end
local function ensure_backup_dir(path)
  local r=rawget(_G,'reaper')
  if r and type(r.RecursiveCreateDirectory)=='function' then pcall(r.RecursiveCreateDirectory,path,0) end
  -- If absent, create only the dedicated user_data/backups folder.
  local check=io.open(join(path,'.jkk_reset_probe'),'wb')
  if not check then return nil,'설정 백업 폴더를 사용할 수 없습니다: '..path end
  check:close();os.remove(join(path,'.jkk_reset_probe'))
  return true
end
local function backup_file(source,backup_dir)
  local content=read(source)
  if content==nil then return true,nil end
  local basename=source:match('([^/\\]+)$') or 'settings.lua'
  local target=join(backup_dir,basename..'.reset.'..os.date('%Y%m%d_%H%M%S'))
  for index=1,100 do
    if not file_exists(target) then break end
    target=join(backup_dir,basename..'.reset.'..os.date('%Y%m%d_%H%M%S')..'.'..index)
  end
  local ok,err=write(target,content)
  if not ok then return nil,err end
  return true,target
end
local function safety_path(path,basename)
  return type(path)=='string' and path:lower():gsub('\\','/'):match('/'..basename:gsub('%.','%%.')..'$')~=nil
end
function M.apply_on_startup(private)
  if type(private)~='table' or not private.dir then return nil,'설정 경로가 없습니다.' end
  local ids,err=M.read_pending(private.dir)
  if not ids then return nil,err end
  if #ids==0 then return {applied=0,backups={}} end
  local backup_dir=join(private.dir,'backups')
  local ready,why=ensure_backup_dir(backup_dir)
  if not ready then return nil,why end
  local selected={}
  for _,id in ipairs(ids) do selected[id]=true end
  local results={applied=#ids,backups={},groups=ids}
  local layout_changed=false
  local layout=Layout.load(private.layouts)
  local defaults=Layout.initial()
  for _,group in ipairs(M.GROUPS) do
    if selected[group.id] and group.keys then
      for _,key in ipairs(group.keys) do
        -- A missing default means remove the option; normal load initializes it.
        layout[key]=defaults[key]
      end
      layout_changed=true
    end
  end
  if layout_changed then
    if not safety_path(private.layouts,'layout_presets.lua') then return nil,'안전하지 않은 설정 경로입니다.' end
    local ok,bak=backup_file(private.layouts,backup_dir)
    if not ok then return nil,'설정 백업 실패: '..tostring(bak) end
    if bak then results.backups[#results.backups+1]=bak end
    local saved,save_err=Layout.save(private.layouts,layout)
    if not saved then return nil,'설정 초기화 저장 실패: '..tostring(save_err) end
  end
  if selected.columns then
    if not safety_path(private.columns,'columns_config.lua') then return nil,'안전하지 않은 컬럼 설정 경로입니다.' end
    local ok,bak=backup_file(private.columns,backup_dir)
    if not ok then return nil,'컬럼 백업 실패: '..tostring(bak) end
    if bak then results.backups[#results.backups+1]=bak end
    if file_exists(private.columns) then
      local removed,remove_err=os.remove(private.columns)
      if not removed then return nil,'컬럼 초기화 실패: '..tostring(remove_err) end
    end
  end
  local cleared,clear_err=os.remove(M.pending_path(private.dir))
  if not cleared then return nil,'설정은 반영되었지만 요청 파일 정리에 실패했습니다: '..tostring(clear_err) end
  return results
end
return M
