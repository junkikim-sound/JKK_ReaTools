-- @noindex
-- ReaImGui viewport handles are opaque. Never call a Viewport_Get* accessor
-- until ValidatePtr has confirmed that the handle is an ImGui_Viewport*.
-- In particular, a successful GetWindowViewport pcall may return a non-nil
-- placeholder that isn't a valid viewport on the first native frame.
-- JKK_STUB_V1
return {}
