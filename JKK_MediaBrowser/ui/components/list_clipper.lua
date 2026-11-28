-- @noindex
--[[
JKK Media Browser — Persistent ListClipper Manager

ListClipper is a ReaImGui resource. A clipper used by a deferred UI must be
attached to its ImGui context and reused across defer cycles. Never create a
new clipper from a panel's per-frame draw function.
]]

local M = {}

local CLIPPER_TYPE = "ImGui_ListClipper*"

local function api_available()
  local r = reaper
  return type(r) == "table"
    and type(r.ImGui_CreateListClipper) == "function"
    and type(r.ImGui_Attach) == "function"
    and type(r.ImGui_ListClipper_Begin) == "function"
    and type(r.ImGui_ListClipper_Step) == "function"
    and type(r.ImGui_ListClipper_GetDisplayRange) == "function"
end

function M.is_available()
  return api_available()
end

function M.create(ctx)
  local r = reaper
  if not api_available() then
    return nil, "Persistent ListClipper APIs are unavailable; using the compatibility fallback."
  end

  local ok_create, clipper = pcall(r.ImGui_CreateListClipper, ctx)
  if not ok_create or not clipper then
    return nil, "Could not create ListClipper: " .. tostring(clipper)
  end

  -- Attach is essential: without it the resource may be discarded between
  -- defer cycles, and creating a replacement every frame triggers ReaImGui's
  -- short-lived-resource protection.
  local ok_attach, attach_error = pcall(r.ImGui_Attach, ctx, clipper)
  if not ok_attach then
    return nil, "Could not attach ListClipper to its context: " .. tostring(attach_error)
  end

  return clipper
end

function M.is_valid(clipper)
  if not clipper then return false end

  local r = reaper
  if type(r.ImGui_ValidatePtr) == "function" then
    local ok, valid = pcall(r.ImGui_ValidatePtr, clipper, CLIPPER_TYPE)
    return ok and valid == true
  end

  -- The clipper is held by the application state and attached to its context.
  return true
end

function M.draw(ctx, clipper, item_count, item_height, draw_item)
  local r = reaper
  if not M.is_valid(clipper) then return false end
  if type(draw_item) ~= "function" then
    error("ListClipper.draw requires a draw_item callback", 2)
  end

  r.ImGui_ListClipper_Begin(clipper, item_count, item_height or -1)

  local completed = false
  local ok, err = xpcall(function()
    while r.ImGui_ListClipper_Step(clipper) do
      local first, last = r.ImGui_ListClipper_GetDisplayRange(clipper)
      -- ReaImGui display ranges are zero-based and end-exclusive.
      for index = first + 1, last do
        draw_item(index)
      end
    end
    -- ListClipper_Step returning false automatically calls ListClipper_End.
    completed = true
  end, debug.traceback)

  if not ok then
    -- If drawing a row fails, end the active clipper before propagating the
    -- error. This leaves the reusable resource in a clean state.
    if not completed and type(r.ImGui_ListClipper_End) == "function" then
      pcall(r.ImGui_ListClipper_End, clipper)
    end
    error(err, 0)
  end

  return true
end

function M.release(ctx, clipper)
  if not clipper then return end
  local r = reaper

  if type(r.ImGui_Detach) == "function" and M.is_valid(clipper) then
    pcall(r.ImGui_Detach, ctx, clipper)
  end
end

return M
