--========================================================
-- @description JKK Variator
-- @author Junki Kim
-- @version 2.0.4
-- @changelog
--   [EN] Respect JKK Settings language in leftover preview item cleanup prompt and ReaPack-missing fallback notice
--   [KR] 잔여 미리보기 아이템 정리 알림 및 ReaPack 미설치 안내 문구가 JKK Settings 언어 설정을 따르도록 수정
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
local _root = _s and _s:match('^(.*)[/\\]JKK_[^/\\]+[/\\]')
local _default = reaper.GetResourcePath() .. '/Scripts/JKK_ReaTools'
local _module = '/JKK_Shared/Modules/JKK_License.lua'
local _ok, _lic = pcall(dofile, (_root or _default) .. _module)
if not _ok and _root and _root ~= _default then
  _ok, _lic = pcall(dofile, _default .. _module)
end
if _ok and type(_lic) == 'table' and type(_lic.handle_stub_launch) == 'function' then
  return _lic.handle_stub_launch(_s)
end
reaper.ShowMessageBox(
  'JKK ReaTools 라이선스 인증이 필요합니다.\n'
  .. 'ReaPack에서 JKK Shared를 최신 버전으로 설치한 뒤 다시 실행해 주세요.\n'
  .. '문의: junkikim.sound@gmail.com',
  'JKK ReaTools', 0
)
