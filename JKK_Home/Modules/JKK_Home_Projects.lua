-- @noindex
local R = reaper
local M = {}
local windows = R.GetOS():match("^Win") ~= nil
local note_section = "JKK_ReaTools_Note"

function M.key(path)
    return windows and path:gsub("\\", "/"):gsub("/+", "/"):lower() or path
end

local function folder_key(path)
    return M.key(path):gsub("[/\\]+$", "")
end

function M.in_folder(path, folder)
    local path_key, root_key = folder_key(path), folder_key(folder)
    return path_key == root_key or path_key:sub(1, #root_key + 1) == root_key .. "/"
end

-- Build branches from indexed project paths so media-only folders stay out of the tree.
function M.folder_tree(roots, entries)
    local tree = {}
    for _, root in ipairs(roots) do
        local root_node = {name = root:match("[^/\\]+[/\\]*$") or root, path = root, children = {}}
        local nodes = {[folder_key(root)] = root_node}
        local function add_node(path)
            local key = folder_key(path)
            if nodes[key] then return nodes[key] end
            local parent_path, name = path:gsub("[/\\]+$", ""):match("^(.*[/\\])([^/\\]+)$")
            if not parent_path then return root_node end
            local parent = add_node(parent_path)
            local node = {name = name, path = path, children = {}}
            nodes[key] = node
            parent.children[#parent.children + 1] = node
            return node
        end
        for _, item in ipairs(entries) do
            if M.in_folder(item.folder, root) then add_node(item.folder) end
        end
        for _, node in pairs(nodes) do
            table.sort(node.children, function(a, b)
                local left, right = a.name:lower(), b.name:lower()
                if left == right then return a.name < b.name end
                return left < right
            end)
        end
        tree[#tree + 1] = root_node
    end
    return tree
end

function M.open_tab(path)
    if not path or path == "" then return end
    local key = M.key(path)
    for i = 0, math.huge do
        local project, file = R.EnumProjects(i)
        if not project then break end
        if M.key(file or "") == key then return project end
    end
end

function M.live_note(project)
    local found, note = R.GetProjExtState(project, note_section, "project_note")
    if found <= 0 then
        found, note = R.GetProjExtState(project, note_section, "Project_note")
    end
    return found > 0 and note or ""
end

function M.entry(path, template)
    local filename = path:match("[^/\\]+$") or path
    local folder = path:sub(1, #path - #filename)
    if #folder > 1 and not folder:match("^%a:[/\\]$") then folder = folder:gsub("[/\\]$", "") end
    local name = filename:gsub("%.[Rr][Pp][Pp]$", "")
    return {path = path, key = M.key(path), name = name, folder = folder, template = template}
end

function M.recent()
    local ini = io.open(R.get_ini_file(), "rb")
    local entries, seen = {}, {}
    if ini then
        local in_recent, indexed = false, {}
        for line in ini:lines() do
            local line = line:gsub("^\239\187\191", "")
            local section = line:match("^%s*%[([^%]]+)%]%s*$")
            if section then
                if in_recent then break end
                in_recent = section:lower() == "recent"
            elseif in_recent then
                local index, path = line:match("^%s*[Rr][Ee][Cc][Ee][Nn][Tt](%d+)%s*=(.*)$")
                if index then
                    path = path:gsub("%z", ""):match("^%s*(.-)%s*$")
                    if path ~= "" then indexed[#indexed + 1] = {tonumber(index), path} end
                end
            end
        end
        ini:close()
        table.sort(indexed, function(a, b) return a[1] > b[1] end)
        for _, pair in ipairs(indexed) do
            local item = M.entry(pair[2])
            if not seen[item.key] then
                seen[item.key] = true
                item.missing = not R.file_exists(item.path) and not M.open_tab(item.path)
                entries[#entries + 1] = item
            end
        end
    end
    return entries
end

-- Yield during directory enumeration so a large project library can be browsed while scanning.
function M.scan(roots, template, entries)
    return coroutine.create(function()
        local seen = {}
        local function visit(folder, depth)
            if depth > 24 then return end
            local prefix = folder:gsub("[/\\]+$", "") .. "/"
            for i = 0, math.huge do
                local file = R.EnumerateFiles(folder, i)
                if not file then break end
                if file:lower():match("%.rpp$") then
                    local item = M.entry(prefix .. file, template)
                    if not seen[item.key] then
                        seen[item.key] = true
                        entries[#entries + 1] = item
                    end
                end
                coroutine.yield()
            end
            for i = 0, math.huge do
                local child = R.EnumerateSubdirectories(folder, i)
                if not child then break end
                if child:sub(1, 1) ~= "." then visit(prefix .. child, depth + 1) end
                coroutine.yield()
            end
        end
        for _, root in ipairs(roots) do visit(root, 0) end
    end)
end

function M.modified(item)
    if item.modified == nil then
        item.modified = false
        if not item.missing and R.JS_File_Stat then
            local result, _, _, stamp = R.JS_File_Stat(item.path)
            if result == 0 then
                if type(stamp) == "number" and stamp > 0 then
                    local ok, date = pcall(os.date, "%Y-%m-%d", math.floor(stamp))
                    if ok then item.modified = date end
                    local sort_ok, sortable = pcall(os.date, "!%Y-%m-%d %H:%M:%S", math.floor(stamp))
                    if sort_ok then item.modified_sort = sortable end
                elseif type(stamp) == "string" then
                    local y, m, d = stamp:match("(%d%d%d%d)[./-](%d%d)[./-](%d%d)")
                    if y then
                        item.modified = y .. "-" .. m .. "-" .. d
                        local h, minute, second = stamp:match("(%d%d):(%d%d):(%d%d)")
                        item.modified_sort = item.modified .. " " .. (h or "00") .. ":" .. (minute or "00") .. ":" .. (second or "00")
                    end
                end
            end
        end
    end
    return item.modified
end

local base64, alphabet = {}, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local note_chunk = note_section:upper()
for i = 1, 64 do
    base64[alphabet:byte(i)] = i - 1
end

local function decode_note(lines)
    local decoded = {}
    local bits, count = 0, 0
    for _, line in ipairs(lines) do
        for i = 1, #line do
            local value = base64[line:byte(i)]
            if value then
                bits, count = (bits << 6) | value, count + 6
                if count >= 8 then
                    count = count - 8
                    decoded[#decoded + 1] = string.char(bits >> count)
                    bits = bits & ((1 << count) - 1)
                end
            end
        end
    end
    return table.concat(decoded)
end

local function decode_text(value)
    local quote = value:sub(1, 1)
    if (quote == '"' or quote == "'" or quote == "`") and value:sub(-1) == quote then
        return value:sub(2, -2)
    end
    return value
end

-- RPP stores simple values as tokens and multiline/complex values as BIN chunks.
-- Count only project tracks and track items, and read only the JKK memo in EXTSTATE.
function M.preview(path)
    local file = io.open(path, "rb")
    if not file then return end
    local header = (file:read("l") or ""):gsub("^\239\187\191", "")
    if not header:match("^%s*<REAPER_PROJECT%s") then file:close() return end
    local stack = {"REAPER_PROJECT"}
    local meta = {tracks = 0, items = 0, length = 0}
    local position, duration, note_lines
    local job = {}

    function job:close()
        if file then file:close() end
        file = nil
    end

    function job:step(seconds)
        local deadline = R.time_precise() + seconds
        repeat
            for _ = 1, 256 do
                local raw = file:read("l")
                if not raw then
                    self:close()
                    return true, #stack == 0 and meta or nil
                end
                local line = raw:match("^%s*(.-)%s*$")
                local depth = #stack
                local parent = stack[depth]
                local chunk, arg = line:match("^<(%S+)%s*(.*)$")
                if line == ">" then
                    if note_lines and depth == 4 and parent == "BIN" then
                        meta.note = decode_note(note_lines)
                        note_lines = nil
                    elseif depth == 3 and parent == "ITEM" and position and duration then
                        meta.length = math.max(meta.length, position + duration)
                    end
                    stack[depth] = nil
                elseif chunk then
                    chunk = chunk:upper()
                    if depth == 1 and chunk == "TRACK" then
                        meta.tracks = meta.tracks + 1
                    elseif depth == 2 and parent == "TRACK" and chunk == "ITEM" then
                        meta.items = meta.items + 1
                        position, duration = nil, nil
                    elseif depth == 3 and stack[2] == "EXTSTATE" and parent == note_chunk
                        and chunk == "BIN" and arg:upper() == "PROJECT_NOTE" then
                        note_lines = {}
                    end
                    stack[depth + 1] = chunk
                elseif note_lines and depth == 4 then
                    note_lines[#note_lines + 1] = line
                else
                    local key, value = line:match("^(%u[%u%d_]*)%s+(.+)$")
                    if depth == 1 and key == "TEMPO" then
                        local tempo, num, den = value:match("^(%S+)%s+(%d+)%s+(%d+)")
                        meta.tempo = tonumber(tempo)
                        if num then meta.signature = num .. "/" .. den end
                    elseif depth == 1 and key == "SAMPLERATE" then
                        local rate, enabled = value:match("^(%d+)%s+(%d+)")
                        if enabled and enabled ~= "0" then meta.rate = tonumber(rate) end
                    elseif depth == 3 and parent == "ITEM" then
                        if key == "POSITION" then position = tonumber(value:match("^%S+")) end
                        if key == "LENGTH" then duration = tonumber(value:match("^%S+")) end
                    elseif depth == 3 and stack[2] == "EXTSTATE" and parent == note_chunk then
                        local note_key, note = line:match("^(%S+)%s+(.+)$")
                        if note_key and note_key:upper() == "PROJECT_NOTE" then meta.note = decode_text(note) end
                    end
                end
            end
        until R.time_precise() >= deadline
        return false
    end

    return job
end

return M
