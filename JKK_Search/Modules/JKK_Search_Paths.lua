--========================================================
-- @title JKK_Search_Paths
-- @author Junki Kim
-- @noindex
-- JKK Search 가 만드는 모든 파일의 단일 보관 위치.
--   <...>/JKK_ReaTools/JKK_Search/cache/
-- REAPER 리소스 폴더(Data/ 등)에는 아무것도 만들지 않는다.
-- 예전 위치(<REAPER>/Data/, JKK_Search/ 루트)에 있던 파일은
-- 처음 한 번 자동으로 cache/ 로 옮기고 원본은 지운다.
--========================================================

if _G.JKK_Search_Paths then return _G.JKK_Search_Paths end

local RPR = reaper
local M = {}
_G.JKK_Search_Paths = M

local SEP = package.config:sub(1, 1) == "\\" and "\\" or "/"
local this_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local SEARCH_DIR = this_dir .. ".." .. SEP            -- JKK_Search/
local CACHE_DIR = SEARCH_DIR .. "cache"

M.CACHE_DIR = CACHE_DIR

local dir_ready = false
function M.EnsureDir()
    if dir_ready then return CACHE_DIR end
    if RPR and RPR.RecursiveCreateDirectory then
        RPR.RecursiveCreateDirectory(CACHE_DIR, 0)
    end
    dir_ready = true
    return CACHE_DIR
end

-- cache/ 안의 파일 경로
function M.File(name)
    return CACHE_DIR .. SEP .. name
end

----------------------------------------------------------
-- 예전 위치에서 1회 이전
----------------------------------------------------------
local function Exists(path)
    local f = io.open(path, "rb")
    if not f then return false end
    f:close()
    return true
end

local function MoveFile(src, dst)
    if not Exists(src) then return false end
    if Exists(dst) then os.remove(src); return false end
    if os.rename(src, dst) then return true end
    -- 다른 드라이브 등으로 rename 이 실패하면 복사 후 삭제
    local fi = io.open(src, "rb"); if not fi then return false end
    local data = fi:read("a"); fi:close()
    local fo = io.open(dst, "wb"); if not fo then return false end
    fo:write(data or ""); fo:close()
    os.remove(src)
    return true
end

local migrated = false
function M.MigrateLegacy()
    if migrated then return end
    migrated = true
    M.EnsureDir()

    local res = (RPR and RPR.GetResourcePath and RPR.GetResourcePath() or ""):gsub("[/\\]+$", "")
    local data_dir = res ~= "" and (res .. SEP .. "Data") or nil

    if data_dir then
        for _, name in ipairs({
            "JKK_Search_Tags.txt",
            "JKK_Search_KnownFX.txt",
            "JKK_Search_NewFX.txt",
        }) do
            MoveFile(data_dir .. SEP .. name, M.File(name))
        end
        -- 더 이상 쓰지 않는 잔재 (MediaBrowser 가 자기 user_data/ 안에 쓴다)
        os.remove(data_dir .. SEP .. "JKK_SearchBridge_Folders.tsv")
    end

    MoveFile(SEARCH_DIR .. "JKK_Search_IndexCache_v1.tsv", M.File("JKK_Search_IndexCache_v1.tsv"))
end

return M
