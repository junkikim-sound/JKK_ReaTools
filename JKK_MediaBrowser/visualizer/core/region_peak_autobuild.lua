-- @noindex
-- Region analysis shares the single Visualizer peak-build preference.
-- The legacy Region-only preference is intentionally no longer consulted.
-- NEVER rewrite existing cache or block UI with a full-file PCM scan.
local Waveform=require('visualizer.core.waveform')
local Variations=require('visualizer.core.variations')
local M={}
function M.maybe_begin(state,engine,waveform_ready,r)
  local cfg=state.layout_profiles or {}
  if not waveform_ready or not engine or not engine.source
      or cfg.variation_visible==false or cfg.auto_build_visualizer_peaks==false
      or state._region_auto_peak_attempted then return false end
  state._region_auto_peak_attempted=true
  if not Waveform.peak_cache_missing(engine.source) then return false end
  if engine.peak_build_state=='running' then
    state._region_auto_peak_rebuild_pending=true
    return true
  end
  local remaining=Waveform.begin_build(engine.source)
  if remaining~=nil and remaining>=0 then
    if remaining>0 then
      engine.peak_build_state='running'
      engine.peak_build_percent=remaining
    end
    -- Also retry after an immediate successful build (return=0).
    state._region_auto_peak_rebuild_pending=true
    return true
  end
  return false
end
function M.restart_scanner_when_ready(state,engine,r)
  if not state._region_auto_peak_rebuild_pending or not engine or not engine.source
     or engine.peak_build_state=='running' then return false end
  state._region_auto_peak_rebuild_pending=nil
  state.variation_scanner_retries=0
  local cfg=state.layout_profiles or {}
  state.variation_scanner=Variations.new_scanner(engine.source,r,{
    gap=cfg.variation_silence_seconds or 0.5,
    threshold=Variations.db_to_threshold(cfg.variation_threshold_db)})
  state.variation_regions={}
  state.variation_leading_start=nil
  state.variation_scan_started_when_ready=false
  return true
end
return M
