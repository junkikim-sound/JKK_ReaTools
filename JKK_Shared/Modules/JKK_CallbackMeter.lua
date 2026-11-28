-- @noindex
-- Publish one in-memory sample per second. Totals include synchronous waits.
local M={}

function M.wrap(r,key,callback)
 if not (r.time_precise and r.atexit and r.SetExtState and r.DeleteExtState) then return callback end
 local started=r.time_precise()
 local sum,peak,count=0,0,0
 r.atexit(function()r.DeleteExtState('JKK_ProfilerRuntime',key,false)end)
 return function()
  local before=r.time_precise()
  callback()
  local after=r.time_precise()
  local elapsed=after-before
  sum=sum+elapsed
  peak=math.max(peak,elapsed)
  count=count+1
  local span=after-started
  if span>=1 then
   r.SetExtState('JKK_ProfilerRuntime',key,
    string.format('%.9f|%.3f|%.3f|%.1f',after,1000*sum/span,1000*peak,count/span),false)
   started=after
   sum,peak,count=0,0,0
  end
 end
end

return M
