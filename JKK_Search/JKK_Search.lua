--========================================================
-- @description JKK Search
-- @author Junki Kim
-- @version 2.0.0
-- @changelog
--   [EN] Unified design system and layout rules across the entire JKK ReaTools suite.
--   [EN] Enhanced visual clarity, typography hierarchy, and overall workflow accessibility.
--   [EN] Major v2.0 core architecture refresh for improved stability and responsiveness.
--   [KR] JKK ReaTools 전반에 통합 UI/UX 디자인 규칙 적용 및 일관성 강화.
--   [KR] 화면 시인성·가독성 및 작업 접근성 전면 개선.
--   [KR] 안정성과 반응성을 높인 v2.0 코어 아키텍처 개편.
-- @provides
--   [nomain] Modules/Icons/JKK_Search/Icon_Actions.png
--   [nomain] Modules/Icons/JKK_Search/Icon_AddTag.png
--   [nomain] Modules/Icons/JKK_Search/Icon_AllResult.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Close.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Collapse.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Effects.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Expand.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Favorites_mini.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Favorites.png
--   [nomain] Modules/Icons/JKK_Search/Icon_FXChains.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Instruments.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Items.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Markers.png
--   [nomain] Modules/Icons/JKK_Search/Icon_MediaBrowser.png
--   [nomain] Modules/Icons/JKK_Search/Icon_New.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Recent.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Refresh.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Search.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Setting.png
--   [nomain] Modules/Icons/JKK_Search/Icon_SidePanel.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Tag.png
--   [nomain] Modules/Icons/JKK_Search/Icon_Tracks.png
--   [nomain] Modules/Icons/JKK_Search/Icon_TrackTemplates.png
--   [nomain] Modules/Icons/JKK_Search/Icon_ViewCompact.png
--   [nomain] Modules/Icons/JKK_Search/Icon_ViewDetailed.png
--   [nomain] Modules/JKK_Search_Actions.lua
--   [nomain] Modules/JKK_Search_Index.lua
--   [nomain] Modules/JKK_Search_Library.lua
--   [nomain] Modules/JKK_Search_MediaBrowser.lua
--   [nomain] Modules/JKK_Search_Paths.lua
--   [nomain] Modules/JKK_Search_Query.lua
--   [nomain] Modules/JKK_Search_Store.lua
--   [nomain] Modules/JKK_Search_UI.lua
-- @about
--   Install JKK Shared alongside this package.
-- REAPER 안의 거의 모든 것을 검색하고 즉시 실행하는 검색 창
--  FX(VST/VST3/CLAP/JS/VSTi...), FX Chain, Track Template, Action,
--  Track, Item, Marker/Region, 최근 프로젝트, REAPER FX 폴더(Tags)/Category/Developer
--
-- Modules/
--   JKK_Search_Store.lua   : 설정 / 최근 사용 / 즐겨찾기 저장
--   JKK_Search_Index.lua   : 검색 대상 인덱스 구축
--   JKK_Search_Query.lua   : 매칭 / 점수 / 정렬 / 하이라이트
--   JKK_Search_Actions.lua : 실행 (FX 삽입, 액션 실행 등)
--   JKK_Search_UI.lua      : 화면
--   JKK_Search_Paths.lua   : 생성 파일 보관 위치 (JKK_Search/cache/)
--========================================================
-- JKK_STUB_V1
local _s = (debug.getinfo(1, 'S').source or ''):match('^@(.+)')
local _root = _s and _s:match('^(.-)[/\\]JKK_[^/\\]+[/\\]')
  or (reaper.GetResourcePath() .. '/Scripts/JKK_ReaTools')
local _ok, _lic = pcall(dofile, _root .. '/JKK_Shared/Modules/JKK_License.lua')
if _ok and type(_lic) == 'table' and type(_lic.handle_stub_launch) == 'function' then
  return _lic.handle_stub_launch(_s)
end
reaper.ShowMessageBox(
  'JKK ReaTools 라이선스 인증이 필요합니다.\n'
  .. 'ReaPack에서 JKK Shared를 최신 버전으로 설치한 뒤 다시 실행해 주세요.\n'
  .. '문의: junkikim.sound@gmail.com',
  'JKK ReaTools', 0
)
