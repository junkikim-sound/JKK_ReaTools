--========================================================
-- @title JKK_FolderItems_Toggle
-- @author Junki Kim
-- @version 1.0.0
-- @noindex
-- 마우스 아래 폴더(관리 폴더 아이템 / 폴더 트랙 Arrange 빈 공간 / 폴더 TCP)를 접기/펼치기
--  접기: 해당 폴더의 폴더 아이템별 독립 그룹
--  펼치기: 그룹 해제 후 여전히 접힌 하위 폴더 그룹을 즉시 재구성
-- 일반 MIDI 아이템: MIDI 에디터 / 오디오 아이템: ReaTools 열기 또는 포커스
-- 일반 트랙에서 Mouse Modifier 로 실행되면 백업된 원래 동작(검증된 action 만)으로 전달
--========================================================
local action_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local root_dir   = action_dir:gsub("[^\\/]+[\\/]$", "")
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, (root_dir .. "../JKK_Shared/Modules/") .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared)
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

-- Restart if another toggle arrives during the deferred track-selection guard.
if reaper.set_action_options then reaper.set_action_options(1 | 2) end

local Core       = dofile(root_dir .. "Modules/JKK_FolderItems_Core.lua")

reaper.defer(function() end)

local target = Core.resolve_mouse_target()
if target then
    if target.kind == "folder" then
        Core.toggle_folder(target.track, target.item)
    elseif target.item then
        Core.open_media_item(target.item)
    else
        Core.run_previous_behavior(target)
    end
end
