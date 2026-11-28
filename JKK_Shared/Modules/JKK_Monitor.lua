-- @noindex
-- Shared Monitoring FX installation and memory layout for Capture / Visualizer.
local r=reaper
local here=(debug.getinfo(1,'S').source or ''):match('^@(.+[\\/])') or ''
local M={gmem='JKK_Monitor_v1',capture_offset=400000}
local effect='JS: JKK Monitor'

function M.ensure(project,add)
    local master=r.GetMasterTrack(project)
    local index=-1
    -- Identify an existing instance even if its visible name was customized.
    if r.TrackFX_GetRecCount and r.TrackFX_GetNamedConfigParm then
        for i=0,r.TrackFX_GetRecCount(master)-1 do
            local ok,ident=r.TrackFX_GetNamedConfigParm(master,i|0x1000000,'fx_ident')
            if ok and ident:lower():match('jkk_monitor%.jsfx$') then index=i;break end
        end
    end
    if index<0 then index=r.TrackFX_AddByName(master,effect,true,0) end
    if index<0 and add then
        index=r.TrackFX_AddByName(master,effect,true,1)
    end
    if index<0 and add then
        -- ReaPack normally installs the effect. This fallback supports running
        -- a checkout directly without requiring Capture or Visualizer packages.
        local resource=r.GetResourcePath()..'/Effects/JKK'
        local target=resource..'/jkk_monitor.jsfx'
        local source=io.open(here..'../jkk_monitor.jsfx','rb')
        if source then
            local data=source:read('*a');source:close()
            r.RecursiveCreateDirectory(resource,0)
            local file,err=io.open(target,'wb')
            if not file then return nil,err end
            local written,write_error=file:write(data)
            local closed,close_error=file:close()
            if not written or not closed then return nil,write_error or close_error end
        end
        index=r.TrackFX_AddByName(master,'JS: JKK/jkk_monitor.jsfx',true,1)
        if index<0 then index=r.TrackFX_AddByName(master,effect,true,1) end
    end
    if index<0 then return nil,'Right-click and add JKK Monitor to Monitoring FX.' end
    local fx=index|0x1000000
    if not r.TrackFX_GetEnabled(master,fx) or r.TrackFX_GetOffline(master,fx) then
        return nil,'Enable JKK Monitor in Monitoring FX.'
    end
    return true,nil,fx
end

return M
