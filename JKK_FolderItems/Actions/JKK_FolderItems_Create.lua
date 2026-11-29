--========================================================
-- @title JKK_FolderItems_Create
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
-- 선택된 폴더 트랙에만 폴더 아이템을 생성/갱신 (깊은 폴더부터)
-- 하위 모든 트랙 아이템(하위 폴더 아이템 포함)의 시간 범위를 겹침 기준으로 병합하고,
-- 재사용할 수 있는 폴더 아이템은 위치와 길이를 맞추고, 남는 폴더 아이템은 삭제한다.
--========================================================
local action_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local root_dir   = action_dir:gsub("[^\\/]+[\\/]$", "")
local shared_path = root_dir .. "../JKK_Shared/Modules/JKK_Dependencies.lua"
local load_shared = loadfile(shared_path)
if not load_shared then
    local korean = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    reaper.ShowMessageBox(korean and "JKK Shared를 설치한 뒤 다시 실행하세요."
        or "Install JKK Shared, then run this action again.", "JKK Shared", 0)
    return
end
local Core       = dofile(root_dir .. "Modules/JKK_FolderItems_Core.lua")

reaper.defer(function() end)
Core.run_create()
