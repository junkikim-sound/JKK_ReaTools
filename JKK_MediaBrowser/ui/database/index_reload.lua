-- @noindex
-- Cooperative UI index refresh. Reads ONLY JKK-owned databases.
-- Parser, index and facet builders yield at bounded checkpoints so a large
-- rescan/import can finish without a single blocking reload call.
-- JKK_STUB_V1
return {}
