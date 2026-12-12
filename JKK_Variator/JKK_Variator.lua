--========================================================
-- @description JKK Variator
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
--   [nomain] Modules/JKK_Variator_Item.lua
--   [nomain] Modules/JKK_Variator_Layout.lua
--   [nomain] Modules/JKK_Variator_Math.lua
--   [nomain] Modules/JKK_Variator_Model.lua
--   [nomain] Modules/JKK_Variator_Preview.lua
--   [nomain] Modules/JKK_Variator_Random.lua
--   [nomain] Modules/JKK_Variator_Session.lua
--   [nomain] Modules/JKK_Variator_UI.lua
-- @about
--   Install JKK Shared alongside this package.
-- Duplicate the selected audio items into randomized variations
-- (Volume / Pan / Pitch / Playrate, static or dynamic points), preview
-- them in the Arrange View and Apply as a single Undo point.
-- Closing the window (X / Esc) cancels and removes every preview clone.
--
-- Modules/
--   JKK_Variator_Random.lua  : deterministic sampling (pure)
--   JKK_Variator_Model.lua   : settings / Link / Lock / generations (pure)
--   JKK_Variator_Layout.lua  : Group / Individual / Gap / collisions (pure)
--   JKK_Variator_Math.lua    : static values, playrate time map, envelopes (pure)
--   JKK_Variator_Item.lua    : snapshot, clone chunk, envelope / stretch marker writer
--   JKK_Variator_Session.lua : preview session, Apply (one Undo), Cancel
--   JKK_Variator_Preview.lua : Space preview transport / restore
--   JKK_Variator_UI.lua      : ReaImGui view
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
