-- @noindex
--[[
JKK Media Browser
Module: setup/sha256.lua

Pure Lua 5.3+/5.4 SHA-256 (64-bit integers). Used only on explicit user
actions (setup wizard / System tab) to compare a bundled extension DLL with
the copy in REAPER's UserPlugins folder. Never runs during a normal start.

  local Sha = require('setup.sha256')
  Sha.hex(data)          -> 64 hex chars
  Sha.file(path)         -> hex | nil, err
]]

local M = {}

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local unpack = string.unpack

local function new_state()
  return { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
end

-- Processes every complete 64-byte block of data starting at offset 1.
local function blocks(H, data, count)
  local W = {}
  local h1, h2, h3, h4, h5, h6, h7, h8 = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
  local pos = 1
  for _ = 1, count do
    for j = 1, 16 do
      W[j] = unpack('>I4', data, pos); pos = pos + 4
    end
    for j = 17, 64 do
      local x, y = W[j - 15], W[j - 2]
      local s0 = ((x >> 7) | (x << 25)) ~ ((x >> 18) | (x << 14)) ~ (x >> 3)
      local s1 = ((y >> 17) | (y << 15)) ~ ((y >> 19) | (y << 13)) ~ (y >> 10)
      W[j] = (W[j - 16] + s0 + W[j - 7] + s1) & 0xffffffff
    end
    local a, b, c, d, e, f, g, h = h1, h2, h3, h4, h5, h6, h7, h8
    for j = 1, 64 do
      local e32 = e & 0xffffffff
      local S1 = ((e32 >> 6) | (e32 << 26)) ~ ((e32 >> 11) | (e32 << 21)) ~ ((e32 >> 25) | (e32 << 7))
      local ch = (e & f) ~ (~e & g)
      local t1 = h + (S1 & 0xffffffff) + ch + K[j] + W[j]
      local a32 = a & 0xffffffff
      local S0 = ((a32 >> 2) | (a32 << 30)) ~ ((a32 >> 13) | (a32 << 19)) ~ ((a32 >> 22) | (a32 << 10))
      local maj = (a & b) ~ (a & c) ~ (b & c)
      local t2 = (S0 & 0xffffffff) + maj
      h, g, f, e = g, f, e, (d + t1) & 0xffffffff
      d, c, b, a = c, b, a, (t1 + t2) & 0xffffffff
    end
    h1 = (h1 + a) & 0xffffffff; h2 = (h2 + b) & 0xffffffff
    h3 = (h3 + c) & 0xffffffff; h4 = (h4 + d) & 0xffffffff
    h5 = (h5 + e) & 0xffffffff; h6 = (h6 + f) & 0xffffffff
    h7 = (h7 + g) & 0xffffffff; h8 = (h8 + h) & 0xffffffff
  end
  H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8] = h1, h2, h3, h4, h5, h6, h7, h8
end

local function finish(H, tail, total)
  local pad = tail .. '\128' .. string.rep('\0', (55 - #tail) % 64) .. string.pack('>I8', total * 8)
  blocks(H, pad, #pad // 64)
  return string.format(string.rep('%08x', 8), H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8])
end

function M.hex(data)
  data = tostring(data or '')
  local H = new_state()
  local full = #data // 64
  blocks(H, data, full)
  return finish(H, data:sub(full * 64 + 1), #data)
end

local CHUNK = 64 * 1024 -- multiple of 64

function M.file(path)
  local f, err = io.open(path, 'rb')
  if not f then return nil, err end
  local H, total, tail = new_state(), 0, ''
  while true do
    local chunk = f:read(CHUNK)
    if not chunk then break end
    total = total + #chunk
    local data = tail .. chunk
    local full = #data // 64
    blocks(H, data, full)
    tail = data:sub(full * 64 + 1)
  end
  f:close()
  return finish(H, tail, total)
end

return M
