--========================================================
-- @description JKK Theme
-- @author Junki Kim
-- @version 1.0.0
-- @about
--   Install JKK Shared alongside this package.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
local load_shared = loadfile(jkk_shared_dir .. "JKK_Dependencies.lua")
if not load_shared then
    local korean = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    local message = korean and "ReaPack에서 JKK Shared를 설치한 뒤 다시 실행하세요."
        or "Install JKK Shared from ReaPack, then run this action again."
    reaper.ShowMessageBox(message, "JKK Shared", 0)
    return
end
if not load_shared().require_reaimgui() then return end

local Theme = _G.JKK_Theme or dofile(jkk_shared_dir .. "JKK_Theme_Core.lua")

-- REAPER Action List에서 직접 실행된 경우에만 에디터 창을 단독으로 연다.
-- (다른 스크립트에서 dofile/require로 불러온 경우 debug.getinfo(2, "S")가 존재함)
if debug.getinfo(2, "S") == nil then
    -- 토글 액션: 실행 중에는 액션 State가 On, 다시 실행하면 창이 닫힘 (다중 인스턴스 방지)
    if reaper.set_action_options then reaper.set_action_options(1 | 4) end
    reaper.atexit(function()
        if reaper.set_action_options then reaper.set_action_options(8) end
    end)
    Theme.OpenEditor()
end

return Theme
