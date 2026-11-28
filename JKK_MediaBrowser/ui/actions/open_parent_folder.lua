-- @noindex
-- Reveal an exact media file, with selection in the native file manager.
-- Do not open the containing folder first: doing so loses the selection.
local M={}
function M.open(path,r)
  r=r or reaper
  path=tostring(path or '')
  if path=='' then return nil,'No file selected' end
  local folder=path:match('^(.*)[/\\][^/\\]+$')
  if not folder or folder=='' then return nil,'No containing folder' end
  if type(r.CF_LocateInExplorer)=='function' then
    local ok,result=pcall(r.CF_LocateInExplorer,path)
    if ok and result~=false then return true end
  end
  -- Platform-specific fallback if SWS is missing (or shell location failed).
  local os_name=type(r.GetOS)=='function' and tostring(r.GetOS()) or ''
  if os_name:find('Win',1,true) and type(r.ExecProcess)=='function' then
    local quoted=path:gsub('"','\\"')
    local ok=pcall(r.ExecProcess,'explorer.exe /select,"'..quoted..'"',0)
    if ok then return true end
  elseif os_name:find('OSX',1,true) and type(r.ExecProcess)=='function' then
    local quoted=path:gsub('"','\\"')
    local ok=pcall(r.ExecProcess,'open -R "'..quoted..'"',0)
    if ok then return true end
  end
  return nil,'File selection unavailable. Install or update SWS / SWS 확장 필요'
end
return M
