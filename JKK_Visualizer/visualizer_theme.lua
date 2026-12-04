-- @noindex
-- Visualizer-only Theme Manager profile. Shared UI, independent settings and presets.
local dir = debug.getinfo(1, 'S').source:sub(2):match('^(.*[/\\])') or ''
local r = reaper
local section = 'JKK_Visualizer_Theme'
local slots = {base_bg=1000, grid=1010, text_main=1020, weak=1030, accent_main=1040, strong=1050, peak_line=1060}
local function pack(a,b,c,d) return r.ImGui_ColorConvertDouble4ToU32(a,b,c,d or 1) end
local core=assert(loadfile(dir .. '../JKK_Shared/Modules/JKK_Theme_Core.lua'))
local global_theme=core()
local default_ui=core({section='JKK_Visualizer_Default_UI', defaults_only=true, managed_editor=true})
if type(default_ui.GetConfig)~='function' or type(default_ui.DrawEditor)~='function' then
    local ko=r.GetExtState('JKK_ReaTools','language')=='ko'
    r.ShowMessageBox(ko and 'JKK Shared 1.2.7 이상으로 업데이트한 뒤 Visualizer를 다시 실행하세요.'
        or 'Update to JKK Shared 1.2.7 or newer, then run JKK Visualizer again.',
        'JKK Shared',0)
    return
end
local function follows() return r.GetExtState('JKK_Visualizer','FollowJKKTheme')=='1' end
local function ui_theme() return follows() and global_theme or default_ui end
-- Layout sizes are kept together so the font step buttons can be resized directly.
local layout={window_width=400, window_height=610, label_width=125, font_step_width=28, font_size_width=28, gap=4, footer_height=28}
local fonts={'Arial','Segoe UI','Malgun Gothic','Pretendard','Consolas','Roboto','Helvetica',
    'Verdana','Tahoma','Trebuchet MS','AppleGothic','SF Pro','Times New Roman','Georgia',
    'Courier New','Comic Sans MS','Impact','Lucida Console','Gothic A1','NanumGothic'}
local function heading(ctx,title,first)
    if not first then r.ImGui_Spacing(ctx); r.ImGui_Separator(ctx); r.ImGui_Spacing(ctx) end
    r.ImGui_TextColored(ctx,ui_theme().GetColor('accent'),title)
end
-- Only the closed preview is centered. Popup entries always stay left aligned.
local function combo(ctx,id,preview,width,entries,on_select)
    local x,y=r.ImGui_GetCursorScreenPos(ctx)
    local dl=r.ImGui_GetWindowDrawList(ctx)
    local frame=r.ImGui_GetFrameHeight(ctx)
    local text_color=r.ImGui_GetStyleColor(ctx,r.ImGui_Col_Text())
    local line=r.ImGui_GetTextLineHeightWithSpacing(ctx)
    local _,padding_y=r.ImGui_GetStyleVar(ctx,r.ImGui_StyleVar_WindowPadding())
    local work_h=800
    if r.ImGui_GetWindowViewport and r.ImGui_Viewport_GetWorkSize and r.ImGui_ValidatePtr then
        local ok,v=pcall(r.ImGui_GetWindowViewport,ctx)
        if ok and v and r.ImGui_ValidatePtr(v,'ImGui_Viewport*') then
            local valid,_,h=pcall(r.ImGui_Viewport_GetWorkSize,v)
            if valid and h and h>0 then work_h=h end
        end
    end
    local max_rows=math.max(3,math.floor((work_h*0.65-2*padding_y-16)/line))
    local columns=math.max(1,math.ceil(#entries/max_rows))
    local rows=math.ceil(#entries/columns)
    local cell_width=100
    for _,entry in ipairs(entries) do cell_width=math.max(cell_width,select(1,r.ImGui_CalcTextSize(ctx,entry.label))+24) end
    local popup_width=math.max(width,columns*cell_width+20)
    -- Let the combo fit its actual table height; a forced minimum left blank space below the last row.
    local bottom_padding = 2
    local popup_height = rows * r.ImGui_GetTextLineHeight(ctx)
        + padding_y * 2 + bottom_padding

    r.ImGui_SetNextWindowSizeConstraints(
        ctx, popup_width, popup_height, popup_width, popup_height
    )
    r.ImGui_SetNextItemWidth(ctx,width)
    local opened=r.ImGui_BeginCombo(ctx,id,'',r.ImGui_ComboFlags_HeightLargest())
    local tw,th=r.ImGui_CalcTextSize(ctx,preview)
    local right=x+width-frame
    r.ImGui_DrawList_PushClipRect(dl,x+3,y,right,y+frame,true)
    r.ImGui_DrawList_AddText(dl,math.max(x+3,x+(width-frame-tw)/2),y+(frame-th)/2,text_color,preview)
    r.ImGui_DrawList_PopClipRect(dl)
    if opened then
        r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_SelectableTextAlign(),0,0)
        r.ImGui_PushStyleVar(ctx,r.ImGui_StyleVar_CellPadding(),0,0)
        if r.ImGui_BeginTable(ctx,id..'_choices',columns,r.ImGui_TableFlags_SizingStretchSame()) then
            for row=1,rows do
                r.ImGui_TableNextRow(ctx)
                for col=1,columns do
                    r.ImGui_TableSetColumnIndex(ctx,col-1)
                    local entry=entries[(col-1)*rows+row]
                    if entry then
                        if entry.heading then r.ImGui_TextDisabled(ctx,entry.label)
                        elseif r.ImGui_Selectable(ctx,entry.label..'##'..id..'_'..col..'_'..row,entry.label==preview) then
                            on_select(entry.label); r.ImGui_CloseCurrentPopup(ctx)
                        end
                    end
                end
            end
            r.ImGui_EndTable(ctx)
        end
        r.ImGui_PopStyleVar(ctx,2)
        r.ImGui_EndCombo(ctx)
    end
end
local function settings_table(ctx,id,draw)
    if r.ImGui_BeginTable(ctx,id,2,r.ImGui_TableFlags_SizingStretchProp()) then
        r.ImGui_TableSetupColumn(ctx,'Label',r.ImGui_TableColumnFlags_WidthFixed(),layout.label_width)
        r.ImGui_TableSetupColumn(ctx,'Control',r.ImGui_TableColumnFlags_WidthStretch(),1)
        draw()
        r.ImGui_EndTable(ctx)
    end
end
local function row_label(ctx,label)
    r.ImGui_TableNextRow(ctx)
    r.ImGui_TableSetColumnIndex(ctx,0)
    r.ImGui_AlignTextToFramePadding(ctx); r.ImGui_Text(ctx,label)
    r.ImGui_TableSetColumnIndex(ctx,1)
end
local function font_row(ctx,c,label,role,save)
    row_label(ctx,label)
    local w=r.ImGui_GetContentRegionAvail(ctx)
    local button=layout.font_step_width
    local input=layout.font_size_width
    local gap=layout.gap
    local size_key='font_'..role..'_size'
    local family_key='font_'..role..'_family'
    local size=math.floor(c[size_key]+0.5)
    local function set_size(value) c[size_key]=math.max(8,math.min(72,value)); save() end
    r.ImGui_PushID(ctx,role)
    if r.ImGui_Button(ctx,'-',button,r.ImGui_GetFrameHeight(ctx)) then set_size(size-1) end
    r.ImGui_SameLine(ctx,0,gap); r.ImGui_SetNextItemWidth(ctx,input)
    local changed,value=r.ImGui_InputInt(ctx,'##size',size,0,0)
    if changed then set_size(value) end
    r.ImGui_SameLine(ctx,0,gap)
    if r.ImGui_Button(ctx,'+',button,r.ImGui_GetFrameHeight(ctx)) then set_size(size+1) end
    r.ImGui_SameLine(ctx,0,gap)
    local entries,known={},false
    for _,name in ipairs(fonts) do entries[#entries+1]={label=name}; if name==c[family_key] then known=true end end
    if not known then table.insert(entries,1,{label=c[family_key]}) end
    combo(ctx,'##family',c[family_key],math.max(60,w-button*2-input-gap*3),entries,function(name)c[family_key]=name;save()end)
    r.ImGui_PopID(ctx)
end
local theme = core({
    section=section, title='JKK Visualizer Editor', id='visualizer_editor',
    managed_editor=true,
    fixed_size={width=layout.window_width,height=layout.window_height},
    ui_theme=ui_theme, lock_custom=follows,
    heading=heading,
    preset_combo=function(ctx,id,selected,width,groups,load)
        local entries={}
        for _,group in ipairs(groups) do
            if #group.items>0 then
                entries[#entries+1]={label=group.name,heading=true}
                for _,name in ipairs(group.items) do entries[#entries+1]={label=name} end
            end
        end
        combo(ctx,id,selected,width,entries,load)
    end,
    footer=function(ctx,width,reset)
        r.ImGui_Spacing(ctx); r.ImGui_Separator(ctx); r.ImGui_Spacing(ctx)
        local y=r.ImGui_GetCursorPosY(ctx)
        local _,remaining=r.ImGui_GetContentRegionAvail(ctx)
        r.ImGui_SetCursorPosY(ctx,math.max(y,y+remaining-layout.footer_height))
        local button_width=(width-8)/2
        local active=follows()
        if active then ui_theme().PushButton(ctx,'confirm') end
        local clicked=r.ImGui_Button(ctx,'Use JKK Theme',button_width,layout.footer_height)
        if active then ui_theme().PopButton(ctx) end
        r.ImGui_SameLine(ctx,0,8)
        if active then r.ImGui_BeginDisabled(ctx) end
        if r.ImGui_Button(ctx,'Reset All to Default',button_width,layout.footer_height) then reset() end
        if active then r.ImGui_EndDisabled(ctx) end
        if clicked then r.SetExtState('JKK_Visualizer','FollowJKKTheme',active and '0' or '1',true) end
    end,
    configure=function(defaults, presets)
        local function extend(c)
            for k,v in pairs(defaults) do if c[k]==nil then c[k]=v end end
            c.grid = (c.text_main & 0xFFFFFF00) | 76
            c.weak = (c.accent_main & 0xFFFFFF00) | 40
            c.strong = c.btn_highlight
            c.peak_line = c.text_main
            c.font_heading_size = 13
            return c
        end
        extend(defaults)
        for _, c in pairs(presets) do extend(c) end
    end,
    draw=function(ctx,c,save)
        local locked=follows()
        if locked then r.ImGui_BeginDisabled(ctx) end
        heading(ctx,'FONTS (SIZE & FAMILY)')
        settings_table(ctx,'##fonts',function()
            font_row(ctx,c,'Labels & Scale','base',save)
            font_row(ctx,c,'LUFS Values','heading',save)
        end)
        heading(ctx,'VISUALIZER COLORS')
        settings_table(ctx,'##colors',function()
            for _,row in ipairs({{'Background','base_bg'},{'Grid & Lines','grid'},
                {'Text & Labels','text_main'},{'Weak Signal','weak'},{'Normal Signal','accent_main'},
                {'Strong Signal','strong'},{'Spectrum Peak Line','peak_line'}}) do
                row_label(ctx,row[1])
                local col=c[row[2]]
                local hex=string.format('#%06X',(col>>8)&0xFFFFFF)
                local frame=r.ImGui_GetFrameHeight(ctx)
                local text_width=r.ImGui_CalcTextSize(ctx,hex)
                local width=r.ImGui_GetContentRegionAvail(ctx)
                local x=r.ImGui_GetCursorPosX(ctx)
                r.ImGui_SetCursorPosX(ctx,x+math.max(0,width-frame-text_width-8))
                r.ImGui_AlignTextToFramePadding(ctx); r.ImGui_TextDisabled(ctx,hex)
                r.ImGui_SameLine(ctx,0,8); r.ImGui_SetNextItemWidth(ctx,frame)
                local changed,value=r.ImGui_ColorEdit4(ctx,'##'..row[2],col,
                    r.ImGui_ColorEditFlags_NoInputs() | r.ImGui_ColorEditFlags_NoLabel() |
                    r.ImGui_ColorEditFlags_AlphaBar() | r.ImGui_ColorEditFlags_AlphaPreviewHalf())
                if changed then c[row[2]]=value;save() end
            end
        end)
        if locked then r.ImGui_EndDisabled(ctx) end
        heading(ctx,'RESPONSE & PERFORMANCE')
        settings_table(ctx,'##performance',function()
            for _,row in ipairs({{'Response Speed','Attack',4},{'Decay Speed','Release',5}}) do
                row_label(ctx,row[1]);r.ImGui_SetNextItemWidth(ctx,-1)
                local value=tonumber(r.GetExtState('JKK_Visualizer',row[2])) or 1
                local changed,new=r.ImGui_SliderDouble(ctx,'##'..row[2],value,0.1,1,'%.2fx')
                if changed then r.gmem_write(row[3],new);r.SetExtState('JKK_Visualizer',row[2],tostring(new),true) end
            end
            row_label(ctx,'Target FPS')
            local fps=tonumber(r.GetExtState('JKK_Visualizer','TargetFps')) or 30
            local entries={}
            for _,n in ipairs({30,15,10,6,5}) do entries[#entries+1]={label=tostring(n)} end
            combo(ctx,'##fps',tostring(fps),r.ImGui_GetContentRegionAvail(ctx),entries,
                function(value)r.SetExtState('JKK_Visualizer','TargetFps',value,true)end)
            row_label(ctx,'Low CPU Mode')
            local changed,lite=r.ImGui_Checkbox(ctx,'##low_cpu',r.GetExtState('JKK_Visualizer','PerfLite')=='1')
            if changed then r.SetExtState('JKK_Visualizer','PerfLite',lite and '1' or '0',true) end
        end)
    end,
})
-- One-time migration preserves the current visual palette and typography.
if r.GetExtState(section,'Migrated')~='1' then
    local c=theme.GetConfig()
    for key,mem in pairs(slots) do
        if r.HasExtState('JKK_Visualizer','MEM_'..(mem+3)) then
            local v={}
            for i=0,3 do v[i+1]=tonumber(r.GetExtState('JKK_Visualizer','MEM_'..(mem+i))) or 0 end
            c[key]=pack(table.unpack(v))
        end
    end
    local name=r.GetExtState('JKK_Visualizer','FontName')
    if name~='' then c.font_base_family=name; c.font_heading_family=name end
    c.font_base_size=13*(tonumber(r.GetExtState('JKK_Visualizer','FontScale')) or 1)
    c.font_heading_size=13*(tonumber(r.GetExtState('JKK_Visualizer','LufsValScale')) or 1)
    theme.SaveConfig()
    r.SetExtState(section,'Migrated','1',true)
end
local last_revision=nil
local own_config=theme.GetConfig
function theme.GetConfig()
    if not follows() then return own_config() end
    local c={}
    for k,v in pairs(own_config()) do c[k]=v end
    local g=global_theme.GetConfig()
    for k,v in pairs(g) do c[k]=v end
    local bg={global_theme.GetColorRGBA('base_bg')}
    local ac={global_theme.GetColorRGBA('accent_main')}
    local hl={global_theme.GetColorRGBA('btn_highlight')}
    local weak,strong={},{}
    for i=1,3 do bg[i]=math.max(0,bg[i]-5/255) end
    local light=bg[1]*0.299+bg[2]*0.587+bg[3]*0.114>0.5
    for i=1,3 do
        weak[i]=bg[i]+(ac[i]-bg[i])*0.55
        strong[i]=light and ac[i]*0.42 or math.min(1,(ac[i]+(hl[i]-ac[i])*0.55)*0.8+(i==3 and 0.20 or 0.25))
    end
    c.base_bg=pack(bg[1],bg[2],bg[3],1)
    c.grid=(g.text_main & 0xFFFFFF00)|56
    c.weak=pack(weak[1],weak[2],weak[3],0.22)
    c.strong=pack(strong[1],strong[2],strong[3],1)
    c.peak_line=(g.text_main & 0xFFFFFF00)|217
    return c
end
function theme.SyncVisualizer()
    local rev=tostring(theme.GetRevision())..":"..tostring(follows())..":"..tostring(global_theme.GetRevision())
    if last_revision==rev then return false end
    local c=theme.GetConfig()
    for key,mem in pairs(slots) do
        local values={r.ImGui_ColorConvertU32ToDouble4(c[key])}
        for i=0,3 do
            r.gmem_write(mem+i,values[i+1])
            r.SetExtState('JKK_Visualizer','MEM_'..(mem+i),tostring(values[i+1]),true)
        end
    end
    r.gmem_write(1300,c.font_base_size/13)
    r.gmem_write(1301,c.font_heading_size/13)
    last_revision=rev
    return true
end
-- Chrome and editor controls use global JKK Theme or fixed default styling.
for _,key in ipairs({"ApplyTheme","PushFont","PopFont","PushButton","PopButton","PushText","PopText","GetColor","NavButton"}) do
    theme[key]=function(...) return ui_theme()[key](...) end
end
-- Window chrome reads this script-local theme instance.
_G.JKK_Theme=theme
return theme
