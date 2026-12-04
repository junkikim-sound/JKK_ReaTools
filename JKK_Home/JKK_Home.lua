-- @description JKK Home
-- @author Junki Kim
-- @version 1.0.6
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Unify header View Size controls and shared/local size preferences.
--   Respect shared View Size while preserving local size preferences.
--   Show available updates for JKK Actions, JKK Folder Items, and JKK Shared in Home.
-- @provides
--   [nomain] Modules/Icons/Icon_Favorites_mini.png
--   [nomain] Modules/Icons/Icon_Search.png
--   [nomain] Modules/JKK_Home_Projects.lua
-- @about
--   Browse recent projects, project templates and folders, with JKK ReaTools project memos.
--   Install JKK Shared and ReaImGui 0.10 alongside this package.
--   Launcher workflow inspired by Project Launcher by Reapertips.

local R = reaper
local title, section = "JKK Home", "JKK_Home"
local dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local shared = dir .. "../JKK_Shared/Modules/"

-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, shared .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "home", debug.getinfo(1, "S").source:sub(2))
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
if (tonumber(shared_deps.settings_version) or 0) < 2 then
    reaper.ShowMessageBox('Update JKK Shared in ReaPack to use the current View Size controls.', 'JKK Shared', 0)
    return
end

local Theme = dofile(shared .. "JKK_Theme_Core.lua")
local Chrome = dofile(shared .. "JKK_WindowChrome.lua")
local Updates = rawget(_G, 'JKK_UpdateNotice')
local additional_update_packages = {
    {id='home_actions', title='JKK Actions'},
    {id='home_folder_items', title='JKK Folder Items'},
    {id='home_shared', title='JKK Shared'},
}
if Updates then
    Updates.watch('home_actions', dir .. '../JKK_Actions/JKK_Actions.lua')
    Updates.watch('home_folder_items', dir .. '../JKK_FolderItems/JKK_FolderItems_Setup.lua')
    if Updates.watch_owner then Updates.watch_owner('home_shared', shared .. 'JKK_Dependencies.lua') end
end

local function home_update_options()
    if not Updates then return end
    local options = {}
    local current = Updates.notice('home')
    if current then
        options.notice = {target=title, installed=current.installed, latest=current.latest, changelog=current.changelog}
    end
    local update_lines = {'Available updates'}
    for _, package in ipairs(additional_update_packages) do
        local update = Updates.notice(package.id)
        if update then
            update_lines[#update_lines + 1] = ('%s (%s → %s)'):format(package.title, update.installed, update.latest)
        end
    end
    if #update_lines > 1 then
        options.extra = {{
            id='home_additional_updates',
            title='Additional updates available',
            notice={summary=table.concat(update_lines, '\n')},
        }}
    end
    return options
end
local Startup = dofile(shared .. "JKK_Startup_Core.lua")
local Projects = dofile(dir .. "Modules/JKK_Home_Projects.lua")
local ctx = R.ImGui_CreateContext(title)
local clipper = R.ImGui_CreateListClipper(ctx)
R.ImGui_Attach(ctx, clipper)
local function load_icon(name)
    local path = dir .. "Modules/Icons/" .. name .. ".png"
    if not R.file_exists(path) then return end
    local icon = R.ImGui_CreateImage(path)
    if icon then R.ImGui_Attach(ctx, icon) end
    return icon
end
local favorite_icon = load_icon("Icon_Favorites_mini")
local search_icon = load_icon("Icon_Search")

local function bounded(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

local button_height = {key = "button_height", default = 32, min = 26, max = 48, step = 2, suffix = " px"}
local font_size = {key = "font_percent", default = 100, min = 50, max = 180, step = 5, suffix = "%"}
for _, option in ipairs({button_height, font_size}) do
    local saved = tonumber(R.GetExtState(section, option.key))
    option.value = bounded(math.floor(saved or option.default), option.min, option.max)
end
local scale, action_height = 1, button_height.value

local open, first_frame, focus_search = true, true, true
local pending, notice
local current_view, query = "recent", ""
local available = {recent = Projects.recent(), templates = {}, folders = {}}
local selected, results, dirty = nil, {}, true
local favorite_only, favorite_cache = false, {}
local hide_missing = R.GetExtState(section, "hide_missing") ~= "0"
local folder_paths, scans, folder_tree = {}, {}, {}
local folder
local preview, preview_job, preview_item
local offline, read_only = false, false
local scroll_row, reset_scroll
local sort_column, sort_descending
local left_width = tonumber(R.GetExtState(section, "left_width"))
local splitter_width
local tab_names = {
    {"recent", "Recent"},
    {"templates", "Templates"},
    {"folders", "Folders"},
}
local new_project, new_tab, open_dialog, close_tab, new_version = 40023, 41929, 40025, 40860, 41895

if R.set_action_options then R.set_action_options(1 | 4) end
R.atexit(function()
    if preview_job then preview_job:close() end
    if R.set_action_options then R.set_action_options(8) end
end)

local function encode_path(path)
    return (path:gsub("[%%|\r\n]", function(c) return ("%%%02X"):format(c:byte()) end))
end

local function decode_path(path)
    return (path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

for path in R.GetExtState(section, "folders"):gmatch("[^|]+") do
    folder_paths[#folder_paths + 1] = decode_path(path)
end

local function save_folders()
    local encoded = {}
    -- Persistent ExtState is stored on one INI line. Escape the path separator as well.
    for i, path in ipairs(folder_paths) do encoded[i] = encode_path(path) end
    R.SetExtState(section, "folders", table.concat(encoded, "|"), true)
end

local function scan(view)
    available[view] = {}
    local roots = view == "templates" and {R.GetResourcePath() .. "/ProjectTemplates"} or folder_paths
    if view == "folders" then folder_tree = Projects.folder_tree(roots, available.folders) end
    scans[view] = Projects.scan(roots, view == "templates", available[view])
    reset_scroll, dirty = true, true
end

local function step_scan()
    local job = scans[current_view]
    if not job then return end
    local previous_count = #available[current_view]
    local deadline = R.time_precise() + 0.003
    repeat
        local ok, err = coroutine.resume(job)
        if not ok or coroutine.status(job) == "dead" then
            scans[current_view] = nil
            if not ok then notice = tostring(err) end
            break
        end
    until R.time_precise() >= deadline
    if previous_count ~= #available[current_view] then
        dirty = true
        if current_view == "folders" then folder_tree = Projects.folder_tree(folder_paths, available.folders) end
    end
end

local function favorite(item, toggle)
    local active = favorite_cache[item.key]
    if active == nil or toggle then
        local key = "star_" .. item.key:gsub(".", function(c) return ("%02x"):format(c:byte()) end)
        if toggle then
            if active then R.DeleteExtState(section, key, true)
            else R.SetExtState(section, key, "1", true) end
        end
        active = R.GetExtState(section, key) == "1"
        favorite_cache[item.key] = active
    end
    return active
end

local function refresh_results()
    if not dirty then return end
    dirty, results = false, {}
    local wanted, found = selected and selected.key
    local words = {}
    for word in query:lower():gmatch("%S+") do words[#words + 1] = word end
    for _, item in ipairs(available[current_view]) do
        local matches = (current_view ~= "folders" or not folder or Projects.in_folder(item.folder, folder))
            and (not hide_missing or not item.missing) and (not favorite_only or favorite(item))
        if matches and #words > 0 then
            local haystack = item.path:lower()
            for _, word in ipairs(words) do
                if not haystack:find(word, 1, true) then matches = false break end
            end
        end
        if matches then
            results[#results + 1] = item
            if item.key == wanted then found = item end
        end
    end
    if sort_column or current_view ~= "recent" then
        if sort_column == "modified" then
            for _, item in ipairs(results) do Projects.modified(item) end
        end
        table.sort(results, function(a, b)
            local left, right
            if sort_column == "modified" then
                left, right = a.modified_sort or "", b.modified_sort or ""
            else
                left, right = a.name:lower(), b.name:lower()
            end
            if left == right then return a.key < b.key end
            if sort_descending then return left > right end
            return left < right
        end)
    end
    selected = found or results[1]
end

local function choose_view(view)
    if current_view == view then return end
    current_view, selected, dirty, reset_scroll = view, nil, true, true
    if view ~= "recent" and not scans[view] and #available[view] == 0 then scan(view) end
end

local function add_folder()
    local accepted, path
    if R.JS_Dialog_BrowseForFolder then
        accepted, path = R.JS_Dialog_BrowseForFolder("Add project folder", folder or "")
    else
        accepted, path = R.GetUserInputs(title, 1, "Folder path,extrawidth=300", "")
    end
    if not accepted or accepted == 0 or not path or path == "" then return end
    path = path:gsub("[/\\]+$", "")
    if path == "" or path:match("^%a:$") then path = path .. "/" end
    if not path:match("^[/\\]") and not path:match("^%a:[/\\]") then
        notice = "Enter an absolute folder path."
        return
    end
    local found
    for _, existing in ipairs(folder_paths) do
        if Projects.key(existing) == Projects.key(path) then found = existing break end
    end
    if not found then
        folder_paths[#folder_paths + 1] = path
        save_folders()
    end
    folder, selected, notice = found or path, nil, nil
    scan("folders")
end

local function request_open(item, mode)
    if not item or item.missing then return end
    local use_offline, use_read_only = offline, read_only and not item.template and mode ~= "version"
    open = false
    pending = function()
        local existing = not item.template and Projects.open_tab(item.path)
        if existing and mode ~= "version" and not use_offline and not use_read_only then
            R.SelectProjectInstance(existing)
            return
        end
        if not R.file_exists(item.path) then
            R.ShowMessageBox("File unavailable." .. "\n" .. item.path, title, 0)
            return
        end
        local previous = R.EnumProjects(-1)
        local created, before_path, was_dirty
        if mode == "tab" or mode == "version" then
            R.Main_OnCommand(new_tab, 0)
            created = R.EnumProjects(-1)
            if created == previous then return end
        end
        local before
        before, before_path = R.EnumProjects(-1)
        was_dirty = R.IsProjectDirty(before) ~= 0
        local from_template = item.template and mode ~= "edit"
        local path = (use_offline and "fxoffline:" or "") .. (from_template and "template:" or "") .. item.path
        R.Main_openProject(path)
        if from_template then return end
        local project, loaded = R.EnumProjects(-1)
        local same_file = Projects.key(loaded or "") == item.key
        local cancelled = project == before and Projects.key(before_path or "") == item.key
            and was_dirty and R.IsProjectDirty(project) ~= 0
        if same_file and not cancelled then
            if use_read_only then R.GetSetProjectInfo(project, "READONLY", 1, true) end
            if mode == "version" then R.Main_OnCommand(new_version, 0) end
        elseif created and project == created and (loaded or "") == ""
            and R.CountTracks(project) == 0 and R.IsProjectDirty(project) == 0 then
            R.Main_OnCommand(close_tab, 0)
        end
    end
end

local function run_command(command)
    open = false
    pending = function() R.Main_OnCommand(command, 0) end
end

local function start_new_project()
    local project, path = R.EnumProjects(-1)
    if project and path == "" and R.IsProjectDirty(project) == 0
        and Startup.get_project_mode and Startup.is_new_project_mode(Startup.get_project_mode(R)) then
        open = false
    else
        run_command(new_project)
    end
end

local function action_button(text, confirm)
    if confirm then Theme.PushButton(ctx, "confirm") end
    local clicked = R.ImGui_Button(ctx, text, -1, action_height)
    if confirm then Theme.PopButton(ctx) end
    return clicked
end

local function heading(text)
    Theme.PushText(ctx, "accent")
    R.ImGui_Text(ctx, text)
    Theme.PopText(ctx)
end

local function panel(id, width, height, background, draw, window_flags)
    R.ImGui_PushStyleColor(ctx, R.ImGui_Col_ChildBg(), background)
    if R.ImGui_BeginChild(ctx, id, width, height, R.ImGui_ChildFlags_AlwaysUseWindowPadding(), window_flags or 0) then
        draw()
        R.ImGui_EndChild(ctx)
    end
    R.ImGui_PopStyleColor(ctx)
end

local function select_folder(path)
    if folder ~= path then
        folder, selected, dirty, reset_scroll = path, nil, true, true
    end
end

local function draw_folder_node(node, is_root)
    R.ImGui_PushID(ctx, Projects.key(node.path))
    local leaf = #node.children == 0
    local flags = R.ImGui_TreeNodeFlags_SpanAvailWidth() | R.ImGui_TreeNodeFlags_OpenOnArrow()
        | R.ImGui_TreeNodeFlags_OpenOnDoubleClick()
    if leaf then flags = flags | R.ImGui_TreeNodeFlags_Leaf() | R.ImGui_TreeNodeFlags_NoTreePushOnOpen() end
    if folder == node.path then flags = flags | R.ImGui_TreeNodeFlags_Selected() end
    flags = flags | R.ImGui_TreeNodeFlags_FramePadding()
    if is_root and not leaf then R.ImGui_SetNextItemOpen(ctx, true, R.ImGui_Cond_Once()) end
    R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_FramePadding(), 4 * scale, 5 * scale)
    local expanded = R.ImGui_TreeNodeEx(ctx, "folder", node.name, flags)
    R.ImGui_PopStyleVar(ctx)
    if R.ImGui_IsItemClicked(ctx) and not R.ImGui_IsItemToggledOpen(ctx) then select_folder(node.path) end
    local remove
    if is_root and R.ImGui_BeginPopupContextItem(ctx, "##folder_actions") then
        remove = R.ImGui_MenuItem(ctx, "Remove from Home")
        R.ImGui_EndPopup(ctx)
    elseif R.ImGui_IsItemHovered(ctx) then
        R.ImGui_SetTooltip(ctx, node.path)
    end
    if expanded and not leaf then
        for _, child in ipairs(node.children) do draw_folder_node(child, false) end
        R.ImGui_TreePop(ctx)
    end
    R.ImGui_PopID(ctx)
    return remove
end

local function draw_start()
    Theme.PushButton(ctx, "highlight")
    local create = action_button("New project")
    Theme.PopButton(ctx)
    if create then start_new_project() end
    if action_button("New tab") then run_command(new_tab) end
    if action_button("Open file…") then run_command(open_dialog) end
    R.ImGui_Spacing(ctx)
    R.ImGui_Separator(ctx)
    R.ImGui_Spacing(ctx)
    local changed
    changed, favorite_only = R.ImGui_Checkbox(ctx, "Favorites only", favorite_only)
    if changed then dirty, reset_scroll = true, true end
    if current_view == "recent" then
        changed, hide_missing = R.ImGui_Checkbox(ctx, "Hide missing", hide_missing)
        if changed then
            R.SetExtState(section, "hide_missing", hide_missing and "1" or "0", true)
            dirty, reset_scroll = true, true
        end
    elseif current_view == "folders" then
        R.ImGui_Spacing(ctx)
        R.ImGui_Separator(ctx)
        heading("Project folders")
        local removed
        local _, available_height = R.ImGui_GetContentRegionAvail(ctx)
        local _, spacing_y = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing())
        if R.ImGui_BeginChild(ctx, "##project_folders", 0, math.max(1, available_height - action_height - spacing_y)) then
            R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_SelectableTextAlign(), 0, 0.5)
            if R.ImGui_Selectable(ctx, "All folders", not folder, 0, 0,
                R.ImGui_GetTextLineHeight(ctx) + 10 * scale) then select_folder(nil) end
            R.ImGui_PopStyleVar(ctx)
            for i, node in ipairs(folder_tree) do
                if draw_folder_node(node, true) then removed = i end
            end
            R.ImGui_EndChild(ctx)
        end
        if removed then
            if folder and Projects.in_folder(folder, folder_paths[removed]) then select_folder(nil) end
            table.remove(folder_paths, removed)
            save_folders()
            scan("folders")
        end
        if action_button("Add folder…") then pending = add_folder end
    end
end

local function draw_star(x, y, width, height, color)
    local draw_list = R.ImGui_GetWindowDrawList(ctx)
    local size = math.floor(math.min(width, height) * 0.70)
    if favorite_icon then
        local left, top = x + (width - size) / 2, y + (height - size) / 2
        R.ImGui_DrawList_AddImage(draw_list, favorite_icon, left, top, left + size, top + size, 0, 0, 1, 1, color)
    else
        local w, h = R.ImGui_CalcTextSize(ctx, "★")
        R.ImGui_DrawList_AddText(draw_list, x + (width - w) / 2, y + (height - h) / 2, color, "★")
    end
end

local function draw_list()
    if #results == 0 then
        if scans[current_view] then
            R.ImGui_TextDisabled(ctx, "Scanning projects…")
        elseif query ~= "" or favorite_only then
            R.ImGui_TextDisabled(ctx, "No matching projects.")
        elseif current_view == "folders" and #folder_paths == 0 then
            R.ImGui_TextDisabled(ctx, "Add a project folder to begin.")
        else
            R.ImGui_TextDisabled(ctx, "No projects to show.")
        end
        return
    end
    local flags = R.ImGui_TableFlags_ScrollY() | R.ImGui_TableFlags_Resizable()
        | R.ImGui_TableFlags_SizingStretchProp() | R.ImGui_TableFlags_NoSavedSettings()
    local date_col = R.JS_File_Stat and 1 or 0
    local cell_pad_x, cell_pad_y = math.floor(8 * scale), math.floor(3 * scale)
    R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_CellPadding(), cell_pad_x, cell_pad_y)
    if not R.ImGui_BeginTable(ctx, "##projects", 3 + date_col, flags) then
        R.ImGui_PopStyleVar(ctx)
        return
    end
    local star_width = math.floor(24 * scale)
    R.ImGui_TableSetupColumn(ctx, "##favorite_header", R.ImGui_TableColumnFlags_WidthFixed()
        | R.ImGui_TableColumnFlags_NoResize(), star_width)
    local name_label, path_label = "Name", "Path"
    local date_label = "Modified"
    R.ImGui_TableSetupColumn(ctx, name_label, R.ImGui_TableColumnFlags_WidthStretch(), 1)
    R.ImGui_TableSetupColumn(ctx, path_label, R.ImGui_TableColumnFlags_WidthStretch(), 0.9)
    if date_col == 1 then
        local date_width = math.max(R.ImGui_CalcTextSize(ctx, "0000-00-00"), 82 * scale)
        R.ImGui_TableSetupColumn(ctx, date_label, R.ImGui_TableColumnFlags_WidthFixed(), date_width)
    end
    R.ImGui_TableSetupScrollFreeze(ctx, 0, 1)
    local line_height = R.ImGui_GetTextLineHeight(ctx)
    local text_inset = math.floor(4 * scale)
    local row_height = line_height + 2 * text_inset
    local stride = row_height + 2 * cell_pad_y
    R.ImGui_TableNextRow(ctx, R.ImGui_TableRowFlags_Headers(), stride)
    R.ImGui_TableSetColumnIndex(ctx, 0)
    local header_x, header_y = R.ImGui_GetCursorScreenPos(ctx)
    draw_star(header_x, header_y, star_width, row_height, Theme.GetColor("status"))
    for column, text in ipairs({name_label, path_label, date_col == 1 and date_label or nil}) do
        R.ImGui_TableSetColumnIndex(ctx, column)
        R.ImGui_SetCursorPosY(ctx, R.ImGui_GetCursorPosY(ctx) + text_inset)
        local key = column == 1 and "name" or column == 3 and "modified"
        local arrow = key and sort_column == key and (sort_descending and "▼" or "▲") or ""
        local hx, hy = R.ImGui_GetCursorScreenPos(ctx)
        local cell_width = R.ImGui_GetContentRegionAvail(ctx)
        R.ImGui_TableHeader(ctx, text)
        if key and R.ImGui_IsItemClicked(ctx, 0) then
            sort_descending = sort_column == key and not sort_descending or false
            sort_column, dirty, reset_scroll = key, true, true
            refresh_results()
        end
        if arrow ~= "" then
            local arrow_width = R.ImGui_CalcTextSize(ctx, arrow)
            R.ImGui_DrawList_AddText(R.ImGui_GetWindowDrawList(ctx),
                hx + cell_width - arrow_width - 4 * scale, hy, Theme.GetColor("text_main"), arrow)
        end
    end
    if reset_scroll then R.ImGui_SetScrollY(ctx, 0) end
    reset_scroll = false
    if scroll_row then
        local y, top = (scroll_row - 1) * stride, R.ImGui_GetScrollY(ctx)
        local _, height = R.ImGui_GetContentRegionAvail(ctx)
        local bottom = top + height - stride
        if y < top then R.ImGui_SetScrollY(ctx, y)
        elseif y > bottom then R.ImGui_SetScrollY(ctx, y - height + stride) end
        scroll_row = nil
    end
    R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_SelectableTextAlign(), 0, 0.5)
    R.ImGui_PushStyleColor(ctx, R.ImGui_Col_Header(), Theme.GetColor("control_bg"))
    R.ImGui_ListClipper_Begin(clipper, #results, stride)
    while R.ImGui_ListClipper_Step(clipper) do
        local first, last = R.ImGui_ListClipper_GetDisplayRange(clipper)
        for i = first + 1, last do
            local item = results[i]
            R.ImGui_PushID(ctx, item.key)
            R.ImGui_TableNextRow(ctx, 0, stride)
            R.ImGui_TableSetColumnIndex(ctx, 0)
            local starred = favorite(item)
            local x, y = R.ImGui_GetCursorScreenPos(ctx)
            if R.ImGui_InvisibleButton(ctx, "##favorite", star_width, row_height) then
                starred = favorite(item, true)
                dirty = favorite_only
            end
            local hovered = R.ImGui_IsItemHovered(ctx)
            local star_color = starred and Theme.GetColor("accent_main") or Theme.GetColor("text_main")
            if not (starred or hovered) then star_color = (star_color & 0xFFFFFF00) | 0x60 end
            draw_star(x, y, star_width, row_height, star_color)
            if hovered then
                R.ImGui_SetTooltip(ctx, starred and "Remove favorite"
                    or "Add favorite")
            end
            R.ImGui_TableNextColumn(ctx)
            if item.missing or selected == item then Theme.PushText(ctx, item.missing and "status" or "accent") end
            local clicked = R.ImGui_Selectable(ctx, item.name:gsub("#", "＃") .. "###project", selected == item,
                R.ImGui_SelectableFlags_SpanAllColumns() | R.ImGui_SelectableFlags_AllowDoubleClick(), 0, row_height)
            if item.missing or selected == item then Theme.PopText(ctx) end
            if clicked then
                selected = item
                if R.ImGui_IsMouseDoubleClicked(ctx, 0) then request_open(item, "current") end
            end
            if R.ImGui_IsItemHovered(ctx) then
                R.ImGui_SetTooltip(ctx, item.path)
                if R.ImGui_IsMouseClicked(ctx, 2) then request_open(item, "tab") end
            end
            R.ImGui_TableNextColumn(ctx)
            R.ImGui_SetCursorPosY(ctx, R.ImGui_GetCursorPosY(ctx) + text_inset)
            local tail = item.folder:match("[^/\\]+[/\\][^/\\]+$")
            R.ImGui_TextDisabled(ctx, tail and ("…/" .. tail) or item.folder)
            if date_col == 1 then
                R.ImGui_TableNextColumn(ctx)
                R.ImGui_SetCursorPosY(ctx, R.ImGui_GetCursorPosY(ctx) + text_inset)
                R.ImGui_TextDisabled(ctx, Projects.modified(item) or "—")
            end
            R.ImGui_PopID(ctx)
        end
    end
    R.ImGui_PopStyleColor(ctx)
    R.ImGui_PopStyleVar(ctx)
    R.ImGui_EndTable(ctx)
    R.ImGui_PopStyleVar(ctx)
end

local function update_preview()
    if preview_item ~= selected then
        if preview_job then preview_job:close() end
        preview_item, preview_job, preview = selected, nil, nil
        if selected then
            selected.preview_reset = true
            if not selected.missing then preview_job = Projects.preview(selected.path) end
        end
    end
    if preview_job then
        local finished
        finished, preview = preview_job:step(0.003)
        if finished then preview_job = nil end
    end
end

local function draw_details()
    if not selected then
        R.ImGui_TextDisabled(ctx, "Select a project.")
        return
    end
    local item = selected
    local project = not item.template and Projects.open_tab(item.path)
    local unavailable = item.missing == true and not project
    local _, height = R.ImGui_GetContentRegionAvail(ctx)
    local _, gap = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing())
    local button_count = 3 + (R.CF_LocateInExplorer and 1 or 0)
    local footer = button_count * (action_height + gap) + R.ImGui_GetFrameHeight(ctx) + gap + 8
    local bg = Theme.GetColor("base_bg")
    panel("##preview", 0, math.max(60, height - footer), bg, function()
        if item.preview_reset then
            R.ImGui_SetScrollY(ctx, 0)
            item.preview_reset = nil
        end
        Theme.PushFont(ctx, scale, "heading")
        Theme.PushText(ctx, "accent")
        R.ImGui_TextWrapped(ctx, item.name)
        Theme.PopText(ctx)
        Theme.PopFont(ctx)
        Theme.PushText(ctx, "status")
        local path_width = R.ImGui_GetContentRegionAvail(ctx)
        local path = item.folder
        if R.ImGui_CalcTextSize(ctx, path) > path_width then
            local offset = 1
            repeat
                offset = path:find("[^\128-\191]", offset + 1)
                if not offset then break end
            until R.ImGui_CalcTextSize(ctx, "…" .. path:sub(offset)) <= path_width
            path = offset and ("…" .. path:sub(offset)) or "…"
        end
        R.ImGui_Text(ctx, path)
        if path ~= item.folder and R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, item.folder) end
        Theme.PopText(ctx)
        if project then R.ImGui_TextDisabled(ctx, "Open in REAPER") end
        if unavailable then R.ImGui_TextDisabled(ctx, "File unavailable") end
        local meta = preview
        if project then
            local numerator, denominator, bpm = R.TimeMap_GetTimeSigAtTime(project, 0)
            local rate = R.GetSetProjectInfo(project, "PROJECT_SRATE_USE", 0, false) == 1
                and R.GetSetProjectInfo(project, "PROJECT_SRATE", 0, false) or nil
            meta = {tempo = bpm, signature = ("%d/%d"):format(numerator, denominator),
                tracks = R.CountTracks(project), items = R.CountMediaItems(project),
                length = R.GetProjectLength(project), rate = rate}
        end
        if meta then
            R.ImGui_Spacing(ctx)
            R.ImGui_Separator(ctx)
            local duration = math.tointeger(math.floor(meta.length or 0)) or 0
            local lines = {
                {"Tempo", meta.tempo and ("%.2f"):format(meta.tempo):gsub("0+$", ""):gsub("%.$", "") .. " BPM"},
                {"Time signature", meta.signature},
                {"Tracks / items", ("%d / %d"):format(meta.tracks, meta.items)},
                {"Length", ("%d:%02d"):format(duration // 60, duration % 60)},
                {"Sample rate", meta.rate and (("%g kHz"):format(meta.rate / 1000))},
            }
            R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_CellPadding(), math.floor(6 * scale), 3)
            if R.ImGui_BeginTable(ctx, "##meta", 2) then
                for _, row in ipairs(lines) do
                    if row[2] then
                        R.ImGui_TableNextRow(ctx)
                        R.ImGui_TableNextColumn(ctx)
                        R.ImGui_TextDisabled(ctx, row[1])
                        R.ImGui_TableNextColumn(ctx)
                        R.ImGui_Text(ctx, row[2])
                    end
                end
                R.ImGui_EndTable(ctx)
            end
            R.ImGui_PopStyleVar(ctx)
        end
        R.ImGui_Spacing(ctx)
        R.ImGui_Separator(ctx)
        R.ImGui_Spacing(ctx)
        heading("Project memo")
        local memo = project and Projects.live_note(project) or (meta and meta.note)
        if memo and memo ~= "" then
            R.ImGui_TextWrapped(ctx, memo)
        elseif preview_job and not project then
            R.ImGui_TextDisabled(ctx, "Reading project…")
        elseif not unavailable and (meta or project) then
            R.ImGui_TextDisabled(ctx, "No memo")
        elseif not unavailable then
            R.ImGui_TextDisabled(ctx, "Couldn't read project details.")
        end
    end)
    R.ImGui_Separator(ctx)
    R.ImGui_BeginDisabled(ctx, unavailable)
    local _, offline_flag = R.ImGui_Checkbox(ctx, "FX offline", offline)
    offline = offline_flag
    if not item.template then
        R.ImGui_SameLine(ctx, 0, 12 * scale)
        local _, read_only_flag = R.ImGui_Checkbox(ctx, "Read-only", read_only)
        read_only = read_only_flag
    end
    if action_button(item.template and "Use template" or "Open", true) then
        request_open(item, "current")
    end
    if action_button("Open in new tab") then request_open(item, "tab") end
    if item.template then
        if action_button("Edit template") then request_open(item, "edit") end
    else
        if action_button("Open as new version") then request_open(item, "version") end
    end
    if R.CF_LocateInExplorer and action_button("Show in folder") then
        pending = function() R.CF_LocateInExplorer(item.path) end
    end
    R.ImGui_EndDisabled(ctx)
end

local function keys(search_active)
    if not R.ImGui_IsWindowFocused(ctx, R.ImGui_FocusedFlags_RootAndChildWindows()) then return end
    local ctrl = R.ImGui_IsKeyDown(ctx, R.ImGui_Mod_Ctrl()) or R.ImGui_IsKeyDown(ctx, R.ImGui_Mod_Super())
    if ctrl and R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_F(), false) then focus_search = true end
    if R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_Escape(), false) then
        if query ~= "" then query, dirty, reset_scroll, focus_search = "", true, true, true
        elseif not search_active and not (R.ImGui_IsWindowDocked and R.ImGui_IsWindowDocked(ctx)) then
            open = false
        end
    end
    if selected and (search_active or not R.ImGui_IsAnyItemActive(ctx)) then
        if R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_Enter(), false)
            or R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_KeypadEnter(), false) then
            request_open(selected, ctrl and "tab" or "current")
        end
        local delta = R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_DownArrow()) and 1
            or R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_UpArrow()) and -1
        if delta then
            for i, item in ipairs(results) do
                if item == selected then
                    scroll_row = math.max(1, math.min(#results, i + delta))
                    selected = results[scroll_row]
                    break
                end
            end
        end
    end
end

local function draw_search()
    Theme.PushFont(ctx, scale * 1.35, "input")
    local line_height = R.ImGui_GetTextLineHeight(ctx)
    R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_FramePadding(), 12 * scale, math.floor(line_height * 0.45))
    local height = R.ImGui_GetFrameHeight(ctx)
    for _, tab in ipairs(tab_names) do
        Theme.PushFont(ctx, scale * 1.2, "input")
        R.ImGui_PushStyleColor(ctx, R.ImGui_Col_Text(), current_view == tab[1]
            and Theme.GetColor("text_main") or R.ImGui_GetStyleColor(ctx, R.ImGui_Col_TextDisabled()))
        R.ImGui_PushStyleColor(ctx, R.ImGui_Col_Button(), 0)
        R.ImGui_PushStyleColor(ctx, R.ImGui_Col_ButtonHovered(), 0)
        R.ImGui_PushStyleColor(ctx, R.ImGui_Col_ButtonActive(), 0)
        if R.ImGui_Button(ctx, tab[2], 0, height) then choose_view(tab[1]) end
        R.ImGui_PopStyleColor(ctx, 3)
        R.ImGui_PopStyleColor(ctx)
        Theme.PopFont(ctx)
        if current_view == tab[1] or R.ImGui_IsItemHovered(ctx) then
            local x1 = R.ImGui_GetItemRectMin(ctx)
            local x2, y = R.ImGui_GetItemRectMax(ctx)
            local color = Theme.GetColor(current_view == tab[1] and "btn_confirm" or "status")
            R.ImGui_DrawList_AddLine(R.ImGui_GetWindowDrawList(ctx), x1 + 8 * scale, y - 2,
                x2 - 8 * scale, y - 2, color, 2)
        end
        R.ImGui_SameLine(ctx)
    end
    if focus_search then R.ImGui_SetKeyboardFocusHere(ctx) end
    focus_search = false
    R.ImGui_PushStyleVar(ctx, R.ImGui_StyleVar_FramePadding(),
        search_icon and line_height + 22 * scale or 12 * scale, math.floor(line_height * 0.45))
    local x, y = R.ImGui_GetCursorScreenPos(ctx)
    R.ImGui_SetNextItemWidth(ctx, -1)
    local changed
    changed, query = R.ImGui_InputTextWithHint(ctx, "##search", "Search by name or path…", query)
    if changed then reset_scroll, dirty = true, true end
    local search_active = R.ImGui_IsItemActive(ctx)
    if search_icon then
        local left, top = x + 11 * scale, y + (height - line_height) / 2
        R.ImGui_DrawList_AddImage(R.ImGui_GetWindowDrawList(ctx), search_icon,
            left, top, left + line_height, top + line_height, 0, 0, 1, 1, Theme.GetColor("status"))
    end
    R.ImGui_PopStyleVar(ctx, 2)
    Theme.PopFont(ctx)
    return search_active
end

local function draw_footer()
    local height = R.ImGui_GetFrameHeight(ctx)
    local spacing, frame_pad = 6 * scale, R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_FramePadding())
    local options = {
        {"Button height", button_height},
        {"Font size", font_size},
    }
    local width = spacing
    for _, option in ipairs(options) do
        local setting = option[2]
        option.value_width = R.ImGui_CalcTextSize(ctx, setting.max .. (setting.suffix or "")) + 2 * frame_pad
        width = width + R.ImGui_CalcTextSize(ctx, option[1]) + 2 * height + option.value_width + 3 * spacing
    end
    local right_pad = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_WindowPadding())
    local avail = R.ImGui_GetContentRegionAvail(ctx) - right_pad
    local start = R.ImGui_GetCursorPosX(ctx)
    local status = notice or (("%d of %d projects")
        :format(#results, #available[current_view])
        .. (scans[current_view] and "  ·  Scanning…" or ""))
    R.ImGui_AlignTextToFramePadding(ctx)
    local clipped = R.ImGui_CalcTextSize(ctx, status) > avail - width - spacing
    R.ImGui_TextDisabled(ctx, clipped and "…" or status)
    if clipped and R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, status) end
    R.ImGui_SameLine(ctx, start + avail - width, 0)
    for index, option in ipairs(options) do
        local setting = option[2]
        if index > 1 then R.ImGui_SameLine(ctx, 0, spacing * 2) end
        R.ImGui_PushID(ctx, setting.key)
        R.ImGui_AlignTextToFramePadding(ctx)
        R.ImGui_TextDisabled(ctx, option[1])
        R.ImGui_SameLine(ctx, 0, spacing)
        R.ImGui_BeginDisabled(ctx, setting.value <= setting.min)
        local decrease = R.ImGui_Button(ctx, "−##decrease", height, height)
        R.ImGui_EndDisabled(ctx)
        R.ImGui_SameLine(ctx, 0, spacing)
        local value = setting.value .. (setting.suffix or "")
        local value_x = R.ImGui_GetCursorPosX(ctx)
        R.ImGui_SetCursorPosX(ctx, value_x + (option.value_width - R.ImGui_CalcTextSize(ctx, value)) / 2)
        R.ImGui_AlignTextToFramePadding(ctx)
        R.ImGui_Text(ctx, value)
        R.ImGui_SameLine(ctx, value_x + option.value_width + spacing, 0)
        R.ImGui_BeginDisabled(ctx, setting.value >= setting.max)
        local increase = R.ImGui_Button(ctx, "+##increase", height, height)
        R.ImGui_EndDisabled(ctx)
        if decrease or increase then
            setting.value = bounded(setting.value + (decrease and -setting.step or setting.step), setting.min, setting.max)
            R.SetExtState(section, setting.key, tostring(setting.value), true)
            if setting == font_size and _G.JKK_Settings then
                _G.JKK_Settings.set_follows('home', false)
                _G.JKK_Settings.set_local_scale('home', setting.value / 100)
            end
        end
        R.ImGui_PopID(ctx)
    end
end

local function draw()
    action_height = math.max(button_height.value, R.ImGui_GetTextLineHeight(ctx) + 4)
    if Chrome.header(ctx, title, "home", nil, home_update_options()) then open = false end
    local search_active = draw_search()
    R.ImGui_Separator(ctx)

    step_scan()
    refresh_results()
    keys(search_active)
    local width, height = R.ImGui_GetContentRegionAvail(ctx)
    local gap, gap_y = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing())
    local left = math.max(128 * scale, math.min(174, width * 0.16))
    if current_view == "folders" then left = math.max(left, math.min(250, width * 0.24)) end
    local checkbox_width = R.ImGui_CalcTextSize(ctx, "FX offline")
        + R.ImGui_CalcTextSize(ctx, "Read-only")
        + 2 * R.ImGui_GetFrameHeight(ctx) + 48 * scale
    local right = math.max(225, checkbox_width, math.min(312, width * 0.27))
    local splitter = 6 * scale
    local max_left = math.max(128 * scale, width - right - 200 * scale - gap)
    left = bounded(left_width or left, 128 * scale, max_left)
    local body_height = math.max(1, height - R.ImGui_GetFrameHeight(ctx) - 2 * gap_y - 3)
    local base = Theme.GetColor("base_bg")
    local edge = ((base >> 24) & 255) > 150 and 12 or 8
    local list_bg = 255
    for shift = 8, 24, 8 do list_bg = list_bg | (math.max(0, ((base >> shift) & 255) - edge) << shift) end
    panel("##start", left, body_height, base, draw_start,
        R.ImGui_WindowFlags_NoScrollbar() | R.ImGui_WindowFlags_NoScrollWithMouse())
    refresh_results()
    R.ImGui_SameLine(ctx, 0, 0)
    local sx, sy = R.ImGui_GetCursorScreenPos(ctx)
    R.ImGui_InvisibleButton(ctx, "##left_splitter", splitter, body_height)
    if R.ImGui_IsItemActivated(ctx) then splitter_width = left end
    if R.ImGui_IsItemActive(ctx) then
        local dx = R.ImGui_GetMouseDragDelta(ctx, 0)
        left_width = bounded((splitter_width or left) + dx, 128 * scale, max_left)
    end
    if R.ImGui_IsItemDeactivated(ctx) and left_width then
        R.SetExtState(section, "left_width", tostring(left_width), true)
    end
    if R.ImGui_IsItemHovered(ctx) or R.ImGui_IsItemActive(ctx) then
        R.ImGui_SetMouseCursor(ctx, R.ImGui_MouseCursor_ResizeEW())
        R.ImGui_DrawList_AddLine(R.ImGui_GetWindowDrawList(ctx), sx + splitter / 2, sy,
            sx + splitter / 2, sy + body_height, Theme.GetColor("accent_main"), 2)
    end
    R.ImGui_SameLine(ctx, 0, 0)
    panel("##list", math.max(1, width - left - right - splitter - gap), body_height, list_bg, draw_list)
    R.ImGui_SameLine(ctx)
    update_preview()
    panel("##details", right, body_height, base, draw_details)
    R.ImGui_Separator(ctx)
    draw_footer()
end

local function main()
    if first_frame then
        R.ImGui_SetNextWindowSize(ctx, 1110, 620, R.ImGui_Cond_FirstUseEver())
        R.ImGui_SetNextWindowFocus(ctx)
    end
    local managed = _G.JKK_Settings and _G.JKK_Settings.manages_scale('home')
    font_size.value = managed and math.floor(_G.JKK_Settings.factor('home') * 100 + .5)
        or bounded(tonumber(R.GetExtState(section, font_size.key)) or font_size.default, font_size.min, font_size.max)
    scale = managed and 1 or font_size.value / 100
    R.ImGui_SetNextWindowSizeConstraints(ctx, 760, 460, 16384, 16384)
    local vars, colors = Theme.ApplyTheme(ctx, 1.0)
    Theme.PushFont(ctx, scale, "base")
    local flags = Chrome.flags() | R.ImGui_WindowFlags_NoScrollbar() | R.ImGui_WindowFlags_NoScrollWithMouse()
    local visible, open_flag = R.ImGui_Begin(ctx, title, open, flags)
    if visible then
        draw()
        R.ImGui_End(ctx)
    end
    Theme.PopFont(ctx)
    R.ImGui_PopStyleColor(ctx, colors)
    R.ImGui_PopStyleVar(ctx, vars)
    first_frame = false
    local action = pending
    pending = nil
    if open and open_flag then
        if action then action() end
        R.defer(main)
    elseif action then
        R.defer(action)
    end
end

local meter=loadfile(shared..'JKK_CallbackMeter.lua')
main=meter and meter().wrap(R,'JKK_Home',main) or main
R.defer(main)
