-- @noindex
-- The same three-stage JKK color math as Global Sampler (JKK_Edited).
local M={}
local function clamp(v) return math.max(0,math.min(1,v)) end
local function mix(a,b,t) return a+(b-a)*t end

function M.palette(theme,background)
    local bg=background or {theme.GetColorRGBA('base_bg')}
    if not background then for i=1,3 do bg[i]=clamp(bg[i]-5/255) end end
    local accent={theme.GetColorRGBA('accent_main')}
    local highlight={theme.GetColorRGBA('btn_highlight')}
    local light=0.299*bg[1]+0.587*bg[2]+0.114*bg[3]>0.5
    local weak,strong={},{}
    for i=1,3 do
        weak[i]=mix(bg[i],accent[i],0.55)
        strong[i]=light and clamp(accent[i]*0.42)
            or clamp(mix(accent[i],highlight[i],0.55)*0.8+(i==3 and 0.20 or 0.25))
    end
    return {background=bg,panel=bg,text={theme.GetColorRGBA('text_main')},
        accent=accent,weak=weak,mid=accent,strong=strong,highlight=strong,labels=highlight}
end

function M.peak(palette,amplitude)
    amplitude=clamp(amplitude)
    local a,b,t
    if amplitude<0.5 then a,b,t=palette.weak,palette.mid,amplitude*2
    else a,b,t=palette.mid,palette.strong,(amplitude-0.5)*2 end
    return mix(a[1],b[1],t),mix(a[2],b[2],t),mix(a[3],b[3],t)
end

return M
