-- @noindex
-- Results-only vertical scrollbar widening, preserving native horizontal size.
-- Dear ImGui exposes one ScrollbarSize for BOTH axes. Rather than mutate its
-- table scrollbars, extend only the vertical handle to the right of the table.
-- The native bar still owns its usual mouse handling; the extension handles
-- clicks/dragging only in the extra strip outside the table's row content.
-- JKK_STUB_V1
return {}
