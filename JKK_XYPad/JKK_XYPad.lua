--========================================================
-- @description JKK XY Pad
-- @author Junki Kim
-- @version 1.1.1
-- @changelog
--   Close the window with Escape when it is not docked (docked keeps Escape for other uses).
--   Hide the window's own scrollbar; the layout now reflows to fit instead.
--   Add an animated comet trail to the XY pad.
--   Reflow pad controls and mapping sliders to fit narrow windows.
-- @about
--   Install JKK Shared alongside this package.
--========================================================

local jkk_dir = debug.getinfo(1, "S").source:sub(2):match("^(.+[/\\])") or ""
local jkk_shared_dir = jkk_dir .. "../JKK_Shared/Modules/"
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, jkk_shared_dir .. "JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "xy_pad", debug.getinfo(1, "S").source:sub(2))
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

local reaper = reaper
local ctx = reaper.ImGui_CreateContext('JKK_XYPad')

local Undo = dofile(jkk_shared_dir .. "JKK_UndoLabels.lua")
local GestureUndo = dofile(jkk_shared_dir .. "JKK_GestureUndo.lua")
local edit_label = Undo.Label("xy_pad.edit")
local global_state
local state_project
local saved_macros

--========================================================
-- Load Theme (JKK_Theme_Core)
--========================================================
local resource_path = reaper.GetResourcePath()
local script_dir = (debug.getinfo(1, "S").source or ""):match("^@(.+[\\/])") or ""
local theme_path = script_dir .. "../JKK_Shared/Modules/JKK_Theme_Core.lua"
if not reaper.file_exists(theme_path) then
    theme_path = resource_path .. "/Scripts/JKK_ReaTools/JKK_Shared/Modules/JKK_Theme_Core.lua"
end

local WindowChrome = dofile(script_dir .. "../JKK_Shared/Modules/JKK_WindowChrome.lua")

local theme_module = nil
if reaper.file_exists(theme_path) then
    theme_module = dofile(theme_path)
end

-- 테마 모듈 로드 실패 시를 대비한 안전장치(Fallback)
local ApplyTheme       = theme_module and theme_module.ApplyTheme       or function() return 0, 0 end
local PushFont         = theme_module and theme_module.PushFont         or function() end
local PopFont          = theme_module and theme_module.PopFont          or function() end
local PushText         = theme_module and theme_module.PushText         or function(c) reaper.ImGui_PushStyleColor(c, reaper.ImGui_Col_Text(), 0xE3DB8EFF) end
local PopText          = theme_module and theme_module.PopText          or function(c) reaper.ImGui_PopStyleColor(c, 1) end
local GetColor         = theme_module and theme_module.GetColor         or function() return 0xE3DB8EFF end
local GetSplitterColor = theme_module and theme_module.GetSplitterColor or function(act, hov)
    if act then return 0x777777FF elseif hov then return 0x555555FF else return 0x333333FF end
end

-- 테마 모듈이 없을 경우에만 기본 폰트 생성
local fallback_font = nil
if not theme_module then
    fallback_font = reaper.ImGui_CreateFont('Arial', 13)
    reaper.ImGui_Attach(ctx, fallback_font)
end

--========================================================
-- Utility: Find Track by GUID
--========================================================
local function FindTrackByGUID(guid)
    local master = reaper.GetMasterTrack(0)
    if reaper.GetTrackGUID(master) == guid then return master end
    for i = 0, reaper.CountTracks(0) - 1 do
        local tr = reaper.GetTrack(0, i)
        if reaper.GetTrackGUID(tr) == guid then return tr end
    end
    return nil
end

--========================================================
-- Serialize
--========================================================
local function SerializeMacroState(state)
    local function serialize_maps(maps)
        local t = {}
        for _, map in ipairs(maps) do
            table.insert(t, string.format("%s,%d,%d,%f,%f,%s", map.target_guid, map.fx_idx, map.param_idx, map.min_val, map.max_val, map.fx_guid or ""))
        end
        return table.concat(t, ";")
    end
    return string.format("%f,%f,%d,%d,%f,%f,%f,%f,%f|%s|%s", 
        state.x_tgt, state.y_tgt, state.x_mode, state.y_mode, 
        state.list_height or 0.0, state.glide_speed or 0.25, state.orbit_radius or 0.0, state.orbit_speed or 0.0, state.orbit_flatten or 0.0,
        serialize_maps(state.x_maps), serialize_maps(state.y_maps))
end

local function DeserializeMacroState(str, state)
    if not str or str == "" then return end
    local parts = {}
    for part in (str .. "|"):gmatch("([^|]*)|") do parts[#parts + 1] = part end
    if #parts >= 1 then
        local coords = {}
        for c in string.gmatch(parts[1], "([^,]+)") do table.insert(coords, tonumber(c)) end
        if #coords >= 4 then
            state.x_cur, state.x_tgt = coords[1], coords[1]
            state.y_cur, state.y_tgt = coords[2], coords[2]
            state.x_mode = coords[3] and math.floor(coords[3]) or 0
            state.y_mode = coords[4] and math.floor(coords[4]) or 0
        end
        if #coords >= 5 and coords[5] > 1.0 then state.list_height = coords[5] end
        if #coords >= 6 then state.glide_speed = coords[6] end
        if #coords >= 7 then state.orbit_radius = coords[7] end
        if #coords >= 8 then state.orbit_speed = coords[8] end
        if #coords >= 9 then state.orbit_flatten = coords[9] end
    end
    local function deserialize_maps(map_str, dest_table)
        if not map_str then return end
        for m in string.gmatch(map_str, "([^;]+)") do
            local vals = {}
            for v in string.gmatch(m, "([^,]+)") do table.insert(vals, v) end
            if #vals >= 5 then
                local guid = vals[1]
                local fx_idx = tonumber(vals[2])
                local p_idx = tonumber(vals[3])
                local fx_guid = vals[6] or ""
                
                local target_tr = FindTrackByGUID(guid)
                local tr_name = "Unknown"
                local fx_name = "Offline"
                local p_name = "Offline"
                
                if target_tr then
                    if target_tr == reaper.GetMasterTrack(0) then
                        tr_name = "Master"
                    else
                        _, tr_name = reaper.GetTrackName(target_tr)
                    end
                    local _, raw_fx = reaper.TrackFX_GetFXName(target_tr, fx_idx, "")
                    fx_name = raw_fx:gsub("^.-: ", ""):gsub("^.-:", "")
                    _, p_name = reaper.TrackFX_GetParamName(target_tr, fx_idx, p_idx, "")
                end

                table.insert(dest_table, {
                    target_guid = guid, target_name = tr_name,
                    fx_idx = fx_idx, param_idx = p_idx, fx_guid = fx_guid,
                    fx_name = fx_name, param_name = p_name, 
                    min_val = tonumber(vals[4]), max_val = tonumber(vals[5])
                })
            end
        end
    end
    deserialize_maps(parts[2], state.x_maps)
    deserialize_maps(parts[3], state.y_maps)
end

local function GetGlobalMacroState()
    local project = reaper.EnumProjects(-1)
    local _, stored = reaper.GetProjExtState(project, "JKK_XY_PAD", "MACROS")
    if not global_state or project ~= state_project or stored ~= saved_macros then
        GestureUndo.Finish()
        state_project, saved_macros = project, stored
        global_state = {
            x_tgt=0.5, x_cur=0.5, y_tgt=0.5, y_cur=0.5, list_height=nil, 
            x_mode=0, y_mode=0,
            glide_speed=0.25, orbit_radius=0.0, orbit_speed=0.0, orbit_flatten=0.0,
            orbit_angle=0.0, shape_angle=0.0,
            x_final=0.5, y_final=0.5,
            x_maps={}, y_maps={}, learn_mode=0, needs_save=false,
            learn_track=-1, learn_fx=-1, learn_param=-1, learn_val=0.0
        }
        DeserializeMacroState(stored, global_state)
    end
    return global_state
end

--========================================================
-- Validate & Sync Macros
--========================================================
local function ValidateAndSyncMacros(state)
    local changed = false
    local function sync_maps(maps)
        for i = #maps, 1, -1 do
            local m = maps[i]
            local target_tr = FindTrackByGUID(m.target_guid)
            local is_valid = false
            
            if target_tr then
                if m.fx_guid and m.fx_guid ~= "" then
                    for fx = 0, reaper.TrackFX_GetCount(target_tr) - 1 do
                        if reaper.TrackFX_GetFXGUID(target_tr, fx) == m.fx_guid then
                            if m.fx_idx ~= fx then
                                m.fx_idx = fx
                                changed = true
                            end
                            is_valid = true
                            break
                        end
                    end
                else
                    if m.fx_idx < reaper.TrackFX_GetCount(target_tr) then
                        local _, raw_fx = reaper.TrackFX_GetFXName(target_tr, m.fx_idx, "")
                        local current_fx_name = raw_fx:gsub("^.-: ", ""):gsub("^.-:", "")
                        if current_fx_name == m.fx_name then
                            is_valid = true
                            m.fx_guid = reaper.TrackFX_GetFXGUID(target_tr, m.fx_idx)
                            changed = true
                        end
                    end
                end
            end
            
            if not is_valid then
                table.remove(maps, i)
                changed = true
            end
        end
    end
    sync_maps(state.x_maps)
    sync_maps(state.y_maps)
    return changed
end

--========================================================
-- Update & Apply Macros
--========================================================
local function UpdateAndApplyMacros(state)
    if state.learn_mode > 0 then return end
    
    local speed = state.glide_speed or 0.25
    state.x_cur = state.x_cur + (state.x_tgt - state.x_cur) * speed
    state.y_cur = state.y_cur + (state.y_tgt - state.y_cur) * speed
    
    local orbit_s = state.orbit_speed or 0.0
    local radius = state.orbit_radius or 0.0
    local flatten = state.orbit_flatten or 0.0
    
    state.orbit_angle = (state.orbit_angle or 0.0) + (orbit_s * 1.2)
    if state.orbit_angle > math.pi * 2 then state.orbit_angle = state.orbit_angle - math.pi * 2 end
    if state.orbit_angle < 0 then state.orbit_angle = state.orbit_angle + math.pi * 2 end
    
    state.shape_angle = (state.shape_angle or 0.0) + (orbit_s * 0.52)
    if state.shape_angle > math.pi * 2 then state.shape_angle = state.shape_angle - math.pi * 2 end
    if state.shape_angle < 0 then state.shape_angle = state.shape_angle + math.pi * 2 end
    
    local raw_x = math.cos(state.orbit_angle) * radius
    local raw_y = math.sin(state.orbit_angle) * radius * (1.0 - flatten)
    
    local rot_x = raw_x * math.cos(state.shape_angle) - raw_y * math.sin(state.shape_angle)
    local rot_y = raw_x * math.sin(state.shape_angle) + raw_y * math.cos(state.shape_angle)
    
    local final_x_raw = state.x_cur + rot_x
    local final_y_raw = state.y_cur + rot_y
    
    state.x_final = math.max(0.0, math.min(1.0, final_x_raw))
    state.y_final = math.max(0.0, math.min(1.0, final_y_raw))
    
    local function Apply(maps, mode, axis_val_final, axis_x_final, axis_y_final)
        local shaped = axis_val_final
        if mode == 1 then -- Center Peak
            shaped = 1.0 - math.abs(axis_val_final - 0.5) * 2.0
        elseif mode == 2 then -- Radial Peak
            local dx = axis_x_final - 0.5
            local dy = axis_y_final - 0.5
            local dist = math.sqrt(dx*dx + dy*dy) * 2.0
            shaped = 1.0 - math.min(1.0, dist)
        elseif mode == 3 then -- Radial Valley
            local dx = axis_x_final - 0.5
            local dy = axis_y_final - 0.5
            local dist = math.sqrt(dx*dx + dy*dy) * 2.0
            shaped = math.min(1.0, dist)
        end
        
        for _, map in ipairs(maps) do 
            local target_tr = FindTrackByGUID(map.target_guid)
            if target_tr then
                reaper.TrackFX_SetParamNormalized(target_tr, map.fx_idx, map.param_idx, map.min_val + (map.max_val - map.min_val) * shaped)
            end
        end
    end
    
    Apply(state.x_maps, state.x_mode, state.x_final, state.x_final, state.y_final)
    Apply(state.y_maps, state.y_mode, state.y_final, state.x_final, state.y_final)
end

--========================================================
-- Rendering UI
--========================================================
local function DrawMacroMapList(ctx, state, axis_name, maps, learn_id)
    reaper.ImGui_PushID(ctx, "MacroList_" .. learn_id)
    
    local pad_x = 10
    
    reaper.ImGui_SetCursorPosX(ctx, pad_x)
    reaper.ImGui_AlignTextToFramePadding(ctx)
    reaper.ImGui_Text(ctx, axis_name .. " Axis")
    
    local cursor_x = reaper.ImGui_GetCursorPosX(ctx)
    local avail_header_w = reaper.ImGui_GetContentRegionAvail(ctx)
    local combo_w = 120 
    local btn_w = 80
    local total_w = combo_w + btn_w + 8
    
    if avail_header_w - pad_x > total_w then
        reaper.ImGui_SameLine(ctx, cursor_x + avail_header_w - total_w - pad_x)
    end
    
    local mode = (learn_id == 1) and state.x_mode or state.y_mode
    reaper.ImGui_SetNextItemWidth(ctx, combo_w)
    reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_FramePadding(), 10, 3)
    local changed_mode, new_mode = reaper.ImGui_Combo(ctx, "##mode", mode, "Normal\0Center Peak\0Radial Peak\0Radial Valley\0")
    reaper.ImGui_PopStyleVar(ctx)
    if changed_mode then
        if learn_id == 1 then state.x_mode = new_mode else state.y_mode = new_mode end
        state.needs_save = true
    end
    
    if avail_header_w > total_w then reaper.ImGui_SameLine(ctx) end

    local is_learning_visual = (state.learn_mode == learn_id)
    if is_learning_visual then reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), 0xCC3333FF) end
    
    if reaper.ImGui_Button(ctx, (is_learning_visual and "Learning..." or "Learn") .. "##learn", btn_w) then 
        if state.learn_mode == learn_id then
            state.learn_mode = 0 
        else
            state.learn_mode = learn_id 
            local ret, tr_idx, fx_idx, p_idx = reaper.GetLastTouchedFX()
            if ret then
                local t = (tr_idx == 0) and reaper.GetMasterTrack(0) or reaper.GetTrack(0, tr_idx-1)
                if t then
                    state.learn_val = reaper.TrackFX_GetParamNormalized(t, fx_idx, p_idx)
                    state.learn_track = tr_idx
                    state.learn_fx = fx_idx
                    state.learn_param = p_idx
                end
            else
                state.learn_track = -1
            end
        end
    end
    
    if is_learning_visual then reaper.ImGui_PopStyleColor(ctx) end
    
    if state.learn_mode == learn_id then
        local ret, tr_idx, fx_idx, p_idx = reaper.GetLastTouchedFX()
        if ret then
            local target_tr = (tr_idx == 0) and reaper.GetMasterTrack(0) or reaper.GetTrack(0, tr_idx-1)
            local val = 0
            if target_tr then
                val = reaper.TrackFX_GetParamNormalized(target_tr, fx_idx, p_idx)
            end
            
            local is_new_touch = false
            if tr_idx ~= state.learn_track or fx_idx ~= state.learn_fx or p_idx ~= state.learn_param then
                is_new_touch = true
            elseif math.abs(val - state.learn_val) > 0.0001 then
                is_new_touch = true
            end

            if is_new_touch and target_tr then
                local target_guid = reaper.GetTrackGUID(target_tr)
                
                for j = #state.x_maps, 1, -1 do
                    local m = state.x_maps[j]
                    if m.target_guid == target_guid and m.fx_idx == fx_idx and m.param_idx == p_idx then
                        table.remove(state.x_maps, j)
                    end
                end
                
                for j = #state.y_maps, 1, -1 do
                    local m = state.y_maps[j]
                    if m.target_guid == target_guid and m.fx_idx == fx_idx and m.param_idx == p_idx then
                        table.remove(state.y_maps, j)
                    end
                end
                
                local tr_name = "Master"
                if target_tr ~= reaper.GetMasterTrack(0) then _, tr_name = reaper.GetTrackName(target_tr) end
                local _, fx_n = reaper.TrackFX_GetFXName(target_tr, fx_idx, "")
                local _, p_n = reaper.TrackFX_GetParamName(target_tr, fx_idx, p_idx, "")
                local fx_guid = reaper.TrackFX_GetFXGUID(target_tr, fx_idx)
                
                table.insert(maps, {
                    target_guid = target_guid, target_name = tr_name,
                    fx_idx = fx_idx, param_idx = p_idx, fx_guid = fx_guid,
                    fx_name = fx_n:gsub("^.-: ", ""), param_name = p_n, 
                    min_val = 0.0, max_val = 1.0
                })
                state.needs_save = true
                
                state.learn_track = tr_idx
                state.learn_fx = fx_idx
                state.learn_param = p_idx
                state.learn_val = val
            end
        end
    end
    
    for i, map in ipairs(maps) do
        reaper.ImGui_PushID(ctx, "map"..i)
        
        reaper.ImGui_SetCursorPosX(ctx, pad_x)
        
        if reaper.ImGui_Button(ctx, "X##del") then table.remove(maps, i); state.needs_save = true; reaper.ImGui_PopID(ctx); break end
        reaper.ImGui_SameLine(ctx)
        reaper.ImGui_TextWrapped(ctx, string.format("[%s] %s: %s", map.target_name, map.fx_name, map.param_name))
        
        reaper.ImGui_Indent(ctx, 38)
        
        local avail_w = reaper.ImGui_GetContentRegionAvail(ctx)
        local compact = avail_w < 190
        local slider_w = math.max(1, compact and (avail_w - 40) or ((avail_w - pad_x) * 0.5 - 45))
        
        reaper.ImGui_SetNextItemWidth(ctx, slider_w)
        local c1, n1 = reaper.ImGui_SliderDouble(ctx, "Min##"..i, map.min_val, 0, 1)

        if not compact then reaper.ImGui_SameLine(ctx) end
        
        reaper.ImGui_SetNextItemWidth(ctx, slider_w)
        local c2, n2 = reaper.ImGui_SliderDouble(ctx, "Max##"..i, map.max_val, 0, 1)
        
        if c1 or c2 then map.min_val, map.max_val = n1, n2; state.needs_save = true end
        
        reaper.ImGui_Unindent(ctx, 38)
        reaper.ImGui_PopID(ctx)
    end
    reaper.ImGui_PopID(ctx)
end

--========================================================
-- UI Loop
--========================================================
local function PadSliderColumns(width)
    return width >= 270 and 3 or width >= 180 and 2 or 1
end

local function DrawComet(state, dl, x, y, w, h, accent)
    local now = reaper.time_precise()
    local nx, ny = state.x_final, 1 - state.y_final
    local trail = state.comet
    if not trail then
        trail = {x=nx, y=ny, time=now, carry=0, dust={}, ux=1, uy=0, ember=0}
        state.comet = trail
    end
    local elapsed = now - trail.time
    local dx, dy = (nx - trail.x) * w, (ny - trail.y) * h
    local distance = math.sqrt(dx*dx + dy*dy)
    if elapsed > 0.25 then trail.dust, trail.carry = {}, 0 end
    if elapsed <= 0.25 and distance > 0 then
        local ux, uy = dx / distance, dy / distance
        trail.ux, trail.uy = ux, uy
        local stride = math.max(2.5, math.min(w,h) * 0.017)
        local length = trail.carry + distance
        local count = math.floor(length / stride)
        for i = math.max(1, count - 39), count do
            local t = (i * stride - trail.carry) / distance
            local spread = (math.random() - 0.5) * 26
            local lag = 3 + math.random() * 12
            local scatter = (math.random() - 0.5) * 3
            trail.dust[#trail.dust + 1] = {
                x=trail.x + (dx*t - uy*scatter)/w, y=trail.y + (dy*t + ux*scatter)/h,
                vx=(-ux*lag - uy*spread)/w, vy=(-uy*lag + ux*spread)/h,
                time=trail.time + elapsed*t, life=0.22 + math.random()*0.34,
                radius=1.1 + math.random()*1.35,
            }
        end
        trail.carry = length % stride
    end
    if distance < 0.5 and now >= trail.ember then
        local ux, uy = trail.ux, trail.uy
        local spread = (math.random()-0.5)*8
        local edge = math.max(4, math.min(w,h)*0.02)
        trail.dust[#trail.dust+1] = {
            x=nx-ux*edge/w, y=ny-uy*edge/h,
            vx=(-ux*18-uy*spread)/w, vy=(-uy*18+ux*spread)/h,
            time=now, life=0.35+math.random()*0.14, radius=1.15+math.random()*0.6,
        }
        trail.ember = now + 0.10
    end
    trail.x, trail.y, trail.time = nx, ny, now
    local color = accent & 0xFFFFFF00
    reaper.ImGui_DrawList_PushClipRect(dl, x, y, x+w, y+h, true)
    local kept = 0
    local dust = trail.dust
    for i = math.max(1, #dust - 119), #dust do
        local p = dust[i]
        local age = now - p.time
        if age < p.life then
            kept = kept + 1
            dust[kept] = p
            local fade = 1 - age / p.life
            local px, py = x + (p.x+p.vx*age)*w, y + (p.y+p.vy*age)*h
            local radius = p.radius*(0.4 + 0.6*fade)
            reaper.ImGui_DrawList_AddCircleFilled(dl, px, py, radius*1.8, color | math.floor(56*fade))
            reaper.ImGui_DrawList_AddCircleFilled(dl, px, py, radius, color | math.floor(245*fade))
        end
    end
    for i = #dust, kept+1, -1 do dust[i] = nil end
    reaper.ImGui_DrawList_PopClipRect(dl)
end

local function DrawPadSliders(ctx, state, columns)
    local avail_w = reaper.ImGui_GetContentRegionAvail(ctx)
    local spacing = select(1, reaper.ImGui_GetStyleVar(ctx, reaper.ImGui_StyleVar_ItemSpacing()))
    local item_w = math.max(1, (avail_w - spacing * (columns - 1)) / columns)
    reaper.ImGui_SetNextItemWidth(ctx, columns == 2 and item_w or -1)
    local c1, v1 = reaper.ImGui_SliderDouble(ctx, "##glide", state.glide_speed or 0.25, 0.01, 1.0, "Glide Speed: %.2f")
    if c1 then state.glide_speed = v1; state.needs_save = true end
    if reaper.ImGui_IsItemClicked(ctx, 1) then state.glide_speed = 0.25; state.needs_save = true end

    if columns == 2 then reaper.ImGui_SameLine(ctx) end
    reaper.ImGui_SetNextItemWidth(ctx, item_w)
    local c2, v2 = reaper.ImGui_SliderDouble(ctx, "##orbit_r", state.orbit_radius or 0.0, 0.0, 0.3, "Radius: %.2f")
    if c2 then state.orbit_radius = v2; state.needs_save = true end
    if reaper.ImGui_IsItemClicked(ctx, 1) then state.orbit_radius = 0.0; state.needs_save = true end

    if columns == 3 then reaper.ImGui_SameLine(ctx) end

    reaper.ImGui_SetNextItemWidth(ctx, item_w)
    local c3, v3 = reaper.ImGui_SliderDouble(ctx, "##orbit_s", state.orbit_speed or 0.4, -1.0, 1.0, "Speed: %.2f")
    if c3 then state.orbit_speed = v3; state.needs_save = true end
    if reaper.ImGui_IsItemClicked(ctx, 1) then state.orbit_speed = 0.4; state.needs_save = true end

    if columns > 1 then reaper.ImGui_SameLine(ctx) end

    reaper.ImGui_SetNextItemWidth(ctx, item_w)
    local c4, v4 = reaper.ImGui_SliderDouble(ctx, "##orbit_f", state.orbit_flatten or 0.0, 0.0, 1.0, "Shape: %.2f")
    if c4 then state.orbit_flatten = v4; state.needs_save = true end
    if reaper.ImGui_IsItemClicked(ctx, 1) then state.orbit_flatten = 0.0; state.needs_save = true end

end

function Loop()
    GestureUndo.FrameStart()
    local style_pop_count, color_pop_count = ApplyTheme(ctx, 1.0)

    reaper.ImGui_SetNextWindowSizeConstraints(ctx, 220, 250, 9999, 9999)
    
    local window_flags = WindowChrome.flags()
        | reaper.ImGui_WindowFlags_NoScrollbar() | reaper.ImGui_WindowFlags_NoScrollWithMouse()
    local visible, open = reaper.ImGui_Begin(ctx, 'JKK_XYPad', true, window_flags)
    
    if visible then
        if theme_module then
            PushFont(ctx, 1.0, "base")
        elseif fallback_font then
            reaper.ImGui_PushFont(ctx, fallback_font, 13)
        end

        if WindowChrome.header(ctx, 'JKK XY Pad', 'xy_pad') then open = false end
        if reaper.ImGui_IsWindowFocused(ctx, reaper.ImGui_FocusedFlags_RootAndChildWindows())
            and reaper.ImGui_IsKeyPressed(ctx, reaper.ImGui_Key_Escape(), false)
            and not reaper.ImGui_IsAnyItemActive(ctx)
            and not reaper.ImGui_IsPopupOpen(ctx, "", reaper.ImGui_PopupFlags_AnyPopupId() | reaper.ImGui_PopupFlags_AnyPopupLevel())
            and not (reaper.ImGui_IsWindowDocked and reaper.ImGui_IsWindowDocked(ctx)) then
            open = false
        end

        local state = GetGlobalMacroState()
        
        if state then
            local synced = ValidateAndSyncMacros(state)
            local layout_changed = false
            
            local available_width, available_height = reaper.ImGui_GetContentRegionAvail(ctx)
            local gap = select(2, reaper.ImGui_GetStyleVar(ctx, reaper.ImGui_StyleVar_ItemSpacing()))
            local splitter_space = 3 + gap
            local frame = reaper.ImGui_GetFrameHeight(ctx)
            local columns = PadSliderColumns(available_width)
            local control_rows = columns == 1 and 4 or 2
            local min_top = math.ceil((frame + gap) * control_rows + 56)
            local min_bottom = math.ceil(frame * 3 + gap * 3)
            local available = math.max(min_top + splitter_space + min_bottom, math.floor(available_height))
            local expected_bottom = 85 + (#state.x_maps + #state.y_maps) * 55
            local list_height = math.max(min_bottom, math.min(state.list_height or expected_bottom,
                available - splitter_space - min_top))
            local top_area_h = available - list_height - splitter_space

            if reaper.ImGui_BeginChild(ctx, "PadRegion", 0, top_area_h) then
                
                DrawPadSliders(ctx, state, columns)

                local pad_avail_w, pad_avail_h = reaper.ImGui_GetContentRegionAvail(ctx)
                local pad_w = math.max(1, pad_avail_w - 12)
                local pad_h = math.max(1, pad_avail_h - 12)
                
                reaper.ImGui_SetCursorPos(ctx, reaper.ImGui_GetCursorPosX(ctx) + (pad_avail_w - pad_w) * 0.5, reaper.ImGui_GetCursorPosY(ctx) + (pad_avail_h - pad_h) * 0.5)
                local p_x, p_y = reaper.ImGui_GetCursorScreenPos(ctx)
                local draw_list = reaper.ImGui_GetWindowDrawList(ctx)
                
                reaper.ImGui_InvisibleButton(ctx, "PadBtn", pad_w, pad_h)
                
                -- 테마 ChildBg 및 Border 색상 가져오기
                local child_bg = reaper.ImGui_GetStyleColor(ctx, reaper.ImGui_Col_ChildBg())
                local pad_border_col = reaper.ImGui_GetStyleColor(ctx, reaper.ImGui_Col_Border())
                
                -- ChildBg보다 어둡게 조정 (0.72를 낮출수록 더 어두워짐)
                local r, g, b, a = reaper.ImGui_ColorConvertU32ToDouble4(child_bg)
                local pad_bg_col = reaper.ImGui_ColorConvertDouble4ToU32(r * 0.72, g * 0.72, b * 0.72, a)
                
                -- 내부 십자선은 Border 색상에 알파값(0x28)만 낮춰 희미하게 처리
                local pad_line_col = (pad_border_col & 0xFFFFFF00) | 0x28
                local pad_rounding = 8.0
                
                reaper.ImGui_DrawList_AddRectFilled(draw_list, p_x, p_y, p_x+pad_w, p_y+pad_h, pad_bg_col, pad_rounding)
                reaper.ImGui_DrawList_AddRect(draw_list, p_x, p_y, p_x+pad_w, p_y+pad_h, pad_border_col, pad_rounding)
                reaper.ImGui_DrawList_AddLine(draw_list, p_x+pad_w/2, p_y, p_x+pad_w/2, p_y+pad_h, pad_line_col) 
                reaper.ImGui_DrawList_AddLine(draw_list, p_x, p_y+pad_h/2, p_x+pad_w, p_y+pad_h/2, pad_line_col)

                if reaper.ImGui_IsItemActive(ctx) then
                    local mx, my = reaper.ImGui_GetMousePos(ctx)
                    state.x_tgt = math.max(0, math.min(1, (mx - p_x)/pad_w))
                    state.y_tgt = math.max(0, math.min(1, 1.0 - (my - p_y)/pad_h))
                    state.needs_save = true
                elseif reaper.ImGui_IsItemClicked(ctx, 1) then
                    state.x_tgt, state.y_tgt = 0.5, 0.5; state.needs_save = true
                end
                
                UpdateAndApplyMacros(state)
                
                local dot_radius = math.max(4, math.min(pad_w, pad_h) * 0.02)
                
                local guide_x = p_x + (state.x_tgt * pad_w)
                local guide_y = p_y + ((1 - state.y_tgt) * pad_h)
                local actor_x = p_x + (state.x_final * pad_w)
                local actor_y = p_y + ((1 - state.y_final) * pad_h)
                
                local accent_dot_col = GetColor("accent")
                DrawComet(state, draw_list, p_x, p_y, pad_w, pad_h, accent_dot_col)
                reaper.ImGui_DrawList_AddCircleFilled(draw_list, guide_x, guide_y, dot_radius, 0xEEEEEEFF)
                reaper.ImGui_DrawList_AddCircleFilled(draw_list, actor_x, actor_y, dot_radius, accent_dot_col)
                
                reaper.ImGui_EndChild(ctx)
            end

            reaper.ImGui_PushStyleVar(ctx, reaper.ImGui_StyleVar_ItemSpacing(), 0, 0)
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_Button(), GetSplitterColor(false, false))
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonHovered(), GetSplitterColor(false, true))
            reaper.ImGui_PushStyleColor(ctx, reaper.ImGui_Col_ButtonActive(), GetSplitterColor(true, true))
            
            reaper.ImGui_Button(ctx, "##splitter", -1, 3) 
            
            if reaper.ImGui_IsItemActive(ctx) then
                local _, delta_y = reaper.ImGui_GetMouseDelta(ctx)
                local new_top_h = top_area_h + delta_y
                
                new_top_h = math.max(min_top, math.min(new_top_h, available - splitter_space - min_bottom))
                
                state.list_height = available - new_top_h - splitter_space
                layout_changed = true
            end
            
            if reaper.ImGui_IsItemHovered(ctx) then
                reaper.ImGui_SetMouseCursor(ctx, reaper.ImGui_MouseCursor_ResizeNS())
                if reaper.ImGui_IsMouseDoubleClicked(ctx, 0) then
                    state.list_height = nil
                    layout_changed = true
                end
            end
            
            reaper.ImGui_PopStyleColor(ctx, 3)
            reaper.ImGui_PopStyleVar(ctx)

            if reaper.ImGui_BeginChild(ctx, "ListRegion", 0, list_height) then
                PushText(ctx, "accent")
                reaper.ImGui_SeparatorText(ctx, 'Macro Mapping')
                PopText(ctx)
                reaper.ImGui_AlignTextToFramePadding(ctx)
                DrawMacroMapList(ctx, state, "X", state.x_maps, 1)
                reaper.ImGui_Separator(ctx)
                reaper.ImGui_AlignTextToFramePadding(ctx)
                DrawMacroMapList(ctx, state, "Y", state.y_maps, 2)
                reaper.ImGui_EndChild(ctx)
            end

            if state.needs_save or layout_changed or synced then
                local serialized = SerializeMacroState(state)
                if serialized ~= saved_macros then
                    if state.needs_save then GestureUndo.Begin(edit_label, -1) end
                    reaper.SetProjExtState(state_project, "JKK_XY_PAD", "MACROS", serialized)
                    saved_macros = serialized
                end
                state.needs_save = false
            end
        end

        GestureUndo.FinishIdle(ctx)
        if not reaper.ImGui_IsAnyItemActive(ctx) then
            if reaper.ImGui_IsKeyPressed(ctx, reaper.ImGui_Key_Space()) then
                reaper.Main_OnCommand(40044, 0)
            end
            if reaper.ImGui_IsKeyDown(ctx, reaper.ImGui_Mod_Ctrl()) and reaper.ImGui_IsKeyPressed(ctx, reaper.ImGui_Key_Z()) then
                GestureUndo.Finish()
                local redo = reaper.ImGui_IsKeyDown(ctx, reaper.ImGui_Mod_Shift())
                reaper.Main_OnCommand(redo and 40030 or 40029, 0)
            end
        end

        if theme_module then
            PopFont(ctx)
        elseif fallback_font then
            reaper.ImGui_PopFont(ctx)
        end
        reaper.ImGui_End(ctx)
    end
    
    if style_pop_count and style_pop_count > 0 then
        reaper.ImGui_PopStyleVar(ctx, style_pop_count)
    end
    if color_pop_count and color_pop_count > 0 then
        reaper.ImGui_PopStyleColor(ctx, color_pop_count)
    end
    
    if open then reaper.defer(Loop) end
end

reaper.atexit(GestureUndo.Finish)
local meter=loadfile(jkk_shared_dir..'JKK_CallbackMeter.lua')
Loop=meter and meter().wrap(reaper,'JKK_XYPad',Loop) or Loop
reaper.defer(Loop)
