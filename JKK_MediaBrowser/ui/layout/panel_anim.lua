-- @noindex
-- Panel open/close/extension animation state for the browser layout.
-- step() advances each value (0..1) toward its boolean target at a fixed
-- speed, independent of the frame rate; ease() turns it into a smooth curve.
-- The first call snaps to the current targets (no animation when the
-- browser window opens).
local M={}
M.DURATION=0.18 -- seconds for a full open/close

function M.ease(t)
  t=math.max(0,math.min(1,tonumber(t) or 0))
  -- ease-in-out: the same smooth curve when opening and when closing
  if t<0.5 then return 4*t*t*t end
  return 1-((-2*t+2)^3)/2
end

function M.step(state,targets)
  local r=reaper
  local now=(r and type(r.time_precise)=='function') and r.time_precise() or os.clock()
  local a=state._panel_anim
  if not a then
    a={_t=now}
    for k,v in pairs(targets) do a[k]=v and 1 or 0 end
    state._panel_anim=a
    return a
  end
  local dt=math.max(0,math.min(0.1,now-(a._t or now)))
  a._t=now
  local step=dt/M.DURATION
  for k,v in pairs(targets) do
    local target=v and 1 or 0
    local cur=a[k]
    if cur==nil then cur=target end
    if cur<target then cur=math.min(target,cur+step)
    elseif cur>target then cur=math.max(target,cur-step) end
    a[k]=cur
  end
  return a
end

return M
