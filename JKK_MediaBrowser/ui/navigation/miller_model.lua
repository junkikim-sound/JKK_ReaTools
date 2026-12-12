-- @noindex
-- JKK Media Browser: Miller Columns navigation model (pure Lua).
--
-- Reuses the EXISTING folder tree (model:get_folder_roots() and the Current
-- Project tree); nothing here scans files or queries the database.
-- The navigation path ("chain") is UI state: the last explicitly selected
-- folder and its ancestors. The real search scope stays in the filter
-- blocks (multi-selection), exactly as in the Side folder tree.
-- JKK_STUB_V1
return {}
