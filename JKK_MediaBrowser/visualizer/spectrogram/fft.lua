-- @noindex
--[[
JKK Media Browser
Module: visualizer.spectrogram.fft
version: 1.0.0

Small radix-2 FFT used only for the currently selected WAV file. The routine
is intentionally self-contained so it can be tested outside REAPER.
]]

local M = {}
M.VERSION = "1.0.0"

local TWO_PI = math.pi * 2

local function reverse_bits(value, bits)
  local reversed = 0
  for _ = 1, bits do
    reversed = (reversed << 1) | (value & 1)
    value = value >> 1
  end
  return reversed
end

local function validate_size(size)
  if type(size) ~= "number" or size < 4 or (size & (size - 1)) ~= 0 then
    return nil, "FFT size must be a power of two greater than or equal to 4"
  end
  return true
end

-- FFT size is shared by many timeline columns and channels. Precompute
-- the expensive Hann/window sums, bit reversals and stage twiddles ONCE.
local plans = {}
-- Native REAPER C FFT is dramatically faster than a nested pure-Lua radix-2
-- loop. Use COMPLEX FFT (normal-order real/imag pairs) to avoid ambiguous
-- packed DC/Nyquist conventions of real FFT implementations. Reuse buffers.
-- Outside REAPER or on incompatible API versions, the pure-Lua code remains.
local native_buffers={}
local native_disabled=false
local function native_magnitude(samples,size,plan)
  local r=rawget(_G,'reaper')
  if native_disabled or not r or type(r.new_array)~='function' then return nil end
  local ok,mags=pcall(function()
    local buffers=native_buffers[size]
    if not buffers then
      local buf=r.new_array(size*2)
      if not buf or type(buf.fft)~='function' then error('missing native array FFT') end
      local input={}
      for i=2,size*2,2 do input[i]=0 end
      buffers={array=buf,input=input}
      native_buffers[size]=buffers
    end
    local buf,input=buffers.array,buffers.input
    -- Transfer the interleaved samples in bulk instead of indexing userdata
    -- for every real and imaginary value.
    for i=1,size do
      input[i*2-1]=(tonumber(samples[i]) or 0)*plan.window[i]
    end
    buf.copy(input,1,size*2,1)
    buf.fft(size,true)
    local bins=buf.table(1,size+2)
    local out={}
    for bin=0,size//2 do
      local k=bin*2+1
      local real,imag=bins[k],bins[k+1]
      out[bin+1]=math.sqrt(real*real+imag*imag)
    end
    return out
  end)
  if not ok then
    native_disabled=true -- Stop throwing errors or retrying broken API every FFT
    native_buffers={}
    return nil
  end
  return mags
end
local function plan_for(size)
  local cached=plans[size]
  if cached then return cached end
  local bits=0
  local bits_value=size
  while bits_value>1 do bits=bits+1;bits_value=bits_value>>1 end
  local window, swaps, stages={}, {}, {}
  local window_sum=0
  for i=0,size-1 do
    local weight=0.5-0.5*math.cos(TWO_PI*i/(size-1))
    window[i+1]=weight
    window_sum=window_sum+weight
    local j=reverse_bits(i,bits)
    if j>i then swaps[#swaps+1]={i+1,j+1} end
  end
  local span=2
  while span<=size do
    local angle=-TWO_PI/span
    stages[#stages+1]={span=span,half=span//2,
      step_real=math.cos(angle),step_imag=math.sin(angle)}
    span=span*2
  end
  cached={window=window,window_sum=window_sum,swaps=swaps,stages=stages}
  plans[size]=cached
  return cached
end

-- Input is a Lua array of mono floating point samples in [-1, 1].
-- Returns magnitudes for bins 0..N/2, plus the Hann window sum.
function M.magnitude(samples, size)
  local valid, validation_error = validate_size(size)
  if not valid then return nil, validation_error end
  if type(samples) ~= "table" or #samples < size then
    return nil, "FFT input must contain at least size samples"
  end
  local plan=plan_for(size)
  local native=native_magnitude(samples,size,plan)
  if native then return native,plan.window_sum end
  local real, imag={}, {}
  for i=1,size do
    real[i]=(tonumber(samples[i]) or 0)*plan.window[i]
    imag[i]=0
  end
  for _,pair in ipairs(plan.swaps) do
    local a,b=pair[1],pair[2]
    real[a],real[b]=real[b],real[a]
    imag[a],imag[b]=imag[b],imag[a]
  end
  for _,stage in ipairs(plan.stages) do
    local span,half=stage.span,stage.half
    local step_real,step_imag=stage.step_real,stage.step_imag
    for block=1,size,span do
      local wr,wi=1,0
      for j=0,half-1 do
        local even_index=block+j
        local odd_index=even_index+half
        local odd_real=real[odd_index]*wr-imag[odd_index]*wi
        local odd_imag=real[odd_index]*wi+imag[odd_index]*wr
        local even_real=real[even_index]
        local even_imag=imag[even_index]
        real[even_index]=even_real+odd_real
        imag[even_index]=even_imag+odd_imag
        real[odd_index]=even_real-odd_real
        imag[odd_index]=even_imag-odd_imag
        local next_wr=wr*step_real-wi*step_imag
        wi=wr*step_imag+wi*step_real
        wr=next_wr
      end
    end
  end
  local magnitudes={}
  for bin=0,size//2 do
    local i=bin+1
    magnitudes[i]=math.sqrt(real[i]*real[i]+imag[i]*imag[i])
  end
  return magnitudes,plan.window_sum
end

return M
