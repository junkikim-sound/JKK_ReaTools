-- @noindex
-- Topbar-owned, dismiss-only job result. No timer and no window-local state.
local M={}
local function nonempty(v)
  return type(v)=='string' and v~='' and v or nil
end
function M.observe(state,active)
  if active then
    if not state._topbar_work_active then
      state.topbar_completed_notice=nil
      state._topbar_report_at_start=state.db_edit_report
      state._topbar_update_at_start=state.db_update_report
    end
    state._topbar_work_active=true
    return
  end
  if not state._topbar_work_active then return end
  state._topbar_work_active=false
  local message=nonempty(state.db_edit_report)
  local extra=nonempty(state.db_update_report)
  if message==state._topbar_report_at_start then message=nil end
  if extra==state._topbar_update_at_start then extra=nil end
  if not message or message:find('Building',1,true) then
    message=extra or message
  end
  state.topbar_completed_notice=nonempty(state._topbar_pending_job_result)
    or message or 'Database operation completed.'
  state._topbar_pending_job_result=nil
  state._topbar_report_at_start=nil
  state._topbar_update_at_start=nil
end
function M.dismiss(state) state.topbar_completed_notice=nil end
return M
