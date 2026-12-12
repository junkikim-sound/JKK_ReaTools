-- @noindex
-- Phase 3: UI-first cooperative startup. No DB parser/index work runs before
-- the first visible ImGui shell. REAPER Lua coroutines are NOT OS threads;
-- callbacks in the parser/index/facet builder bound each frame's work.
-- JKK_STUB_V1
return {}
