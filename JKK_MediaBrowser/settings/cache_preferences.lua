-- @noindex
-- Pure configuration contract for JKK spectrogram cache size preferences.
-- Has no disk access, REAPER calls, cache registry, or UI dependency.
local M={}
M.DEFAULT_MAX_MIB=1024
M.MIN_MIB=1
M.MAX_MIB=1048576
local function number(n,default)
  n=tonumber(n)
  if not n or n~=n or n==math.huge or n==-math.huge then return default end
  return n
end
function M.normalize(config)
  config=type(config)=='table' and config or {}
  return {
    enabled=config.enabled==true,
    max_mib=math.floor(math.max(M.MIN_MIB,math.min(M.MAX_MIB,
      number(config.max_mib,M.DEFAULT_MAX_MIB))))
  }
end
return M
