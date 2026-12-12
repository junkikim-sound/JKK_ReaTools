-- @noindex
-- v2.8.39 hotfix2: identify active native window by its geometry, NOT by the
-- Lua resource wrapper returned from ImGui_GetWindowDrawList.
-- A DrawList handle is an opaque ReaImGui resource. tostring(handle) is NOT a
-- supported window identity and can even appear equal for different windows.
-- ImGui_GetWindowPos/GetWindowSize report the CURRENT native window and are
-- safe to query inside active Begin/BeginChild scopes. If a host lacks them,
-- return nil and preserve the standard BeginChild/EndChild pairing.
-- JKK_STUB_V1
return {}
