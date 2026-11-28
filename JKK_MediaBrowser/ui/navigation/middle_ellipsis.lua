-- @noindex
-- JKK Media Browser: Middle Ellipsis for Miller Columns folder names.
--
-- "BOOM Library - Cinematic Metal Impacts - Designed" -> "BOOM Library...Designed"
--
-- * Display only. Callers keep the original name/path/ID for every action.
-- * Widths come from the caller's measure(text) (ImGui_CalcTextSize), never
--   from a character count, so fonts, UI scale and DPI are respected.
-- * UTF-8 is split into user-visible characters (approximate grapheme
--   clusters: combining marks, variation selectors, ZWJ sequences, skin tone
--   modifiers, flag pairs and Hangul jamo stay together). A byte sequence is
--   never cut in the middle.
-- * The cache is bounded: a few width buckets (LRU) x a capped entry count.
--   Dragging a column through many widths cannot grow it without limit.
-- Pure Lua: no reaper/ImGui calls, so it is tested headlessly.
local M={}
M.ELLIPSIS='...'

local function is_extend(cp)
  return (cp>=0x0300 and cp<=0x036F) -- combining diacritics
    or (cp>=0x0483 and cp<=0x0489)
    or (cp>=0x0591 and cp<=0x05BD)
    or (cp>=0x0610 and cp<=0x061A) or (cp>=0x064B and cp<=0x065F)
    or (cp>=0x0E31 and cp<=0x0E3A and cp~=0x0E32 and cp~=0x0E33) or (cp>=0x0E47 and cp<=0x0E4E)
    or (cp>=0x1160 and cp<=0x11FF) -- Hangul medial/final jamo
    or (cp>=0x1AB0 and cp<=0x1AFF) or (cp>=0x1DC0 and cp<=0x1DFF)
    or cp==0x200C or cp==0x200D -- ZWNJ / ZWJ
    or (cp>=0x20D0 and cp<=0x20FF)
    or (cp>=0x302A and cp<=0x302F) or cp==0x3099 or cp==0x309A -- kana voicing
    or (cp>=0xFE00 and cp<=0xFE0F) -- variation selectors
    or (cp>=0xFE20 and cp<=0xFE2F)
    or (cp>=0x1F3FB and cp<=0x1F3FF) -- emoji skin tones
    or (cp>=0xE0020 and cp<=0xE007F) -- emoji tag sequences
    or (cp>=0xE0100 and cp<=0xE01EF)
end
local function is_regional(cp) return cp>=0x1F1E6 and cp<=0x1F1FF end

-- Decode one UTF-8 sequence at byte i. Invalid bytes become a 1-byte unit
-- with cp=nil (kept as-is; never merged, never split further).
local function decode(s,i)
  local c=s:byte(i)
  if c<0x80 then return 1,c end
  local len,cp
  if c>=0xC2 and c<=0xDF then len,cp=2,c&0x1F
  elseif c>=0xE0 and c<=0xEF then len,cp=3,c&0x0F
  elseif c>=0xF0 and c<=0xF4 then len,cp=4,c&0x07
  else return 1,nil end
  if i+len-1>#s then return 1,nil end
  for k=1,len-1 do
    local b=s:byte(i+k)
    if b<0x80 or b>0xBF then return 1,nil end
    cp=(cp<<6)|(b&0x3F)
  end
  return len,cp
end

-- Split into user-visible characters (approximate grapheme clusters).
function M.clusters(s)
  s=tostring(s or '')
  local out,i,n=({}),1,#s
  local prev_zwj,ri_open=false,false
  while i<=n do
    local len,cp=decode(s,i)
    local piece=s:sub(i,i+len-1)
    local attach=false
    if #out>0 and cp then
      if is_extend(cp) or prev_zwj then attach=true
      elseif is_regional(cp) and ri_open then attach=true end
    end
    if attach then out[#out]=out[#out]..piece else out[#out+1]=piece end
    if cp and is_regional(cp) then ri_open=not attach -- a flag is a PAIR of regional indicators
    elseif not (cp and is_extend(cp)) then ri_open=false end
    prev_zwj=(cp==0x200D)
    i=i+len
  end
  return out
end

local function trim_front(text) return (text:gsub('[%s%-]+$','')) end
local function trim_back(text) return (text:gsub('^[%s%-]+','')) end

-- Returns display_text, was_shortened.
-- avail: real text width in pixels (icon/arrow/padding already excluded).
function M.fit(name,avail,measure)
  name=tostring(name or '')
  avail=tonumber(avail) or 0
  if measure(name)<=avail then return name,false end
  local cl=M.clusters(name)
  local n=#cl
  local ell=M.ELLIPSIS
  local ell_w=measure(ell)
  if n<=1 then
    -- One (very wide) character: show it clipped by the caller's clip rect.
    return name,true
  end
  local w={}
  for i=1,n do w[i]=measure(cl[i]) end
  local budget=avail-ell_w
  if budget<w[1]+w[n] then
    -- Exceptionally narrow: cannot show "first...last". Show what fits;
    -- the caller clips and shows the full name in a tooltip.
    local acc,k=0,0
    while k<n-1 and acc+w[k+1]<=budget do k=k+1;acc=acc+w[k] end
    if k>=1 then return trim_front(table.concat(cl,'',1,k))..ell,true end
    if ell_w<=avail then return ell,true end
    return cl[1],true
  end
  -- Balanced by pixel width: front up to half, back takes the remainder,
  -- leftovers go back to the front. At least one character is omitted.
  local half=budget/2
  local f,fw=1,w[1]
  local b,bw=n,w[n]
  while f+2<b and fw+w[f+1]<=half do f=f+1;fw=fw+w[f] end
  while b-2>f and fw+bw+w[b-1]<=budget do b=b-1;bw=bw+w[b] end
  while f+2<b and fw+bw+w[f+1]<=budget do f=f+1;fw=fw+w[f] end
  -- Sound libraries put the distinguishing part LAST ("Designed",
  -- "Construction Kit", "96kHz"). If the suffix starts inside a word, move
  -- its start back to the word boundary when that costs at most 40% of the
  -- prefix width: "BOOM Library...struction Kit" -> "BOOM Libr...Construction Kit".
  local function is_sep(ch) return ch==' ' or ch=='-' or ch=='_' or ch=='.' or ch=='(' or ch=='[' end
  if b>f+2 and not is_sep(cl[b-1]) and not is_sep(cl[b]) then
    local j,need=b,0
    while j-1>f+2 and not is_sep(cl[j-1]) do j=j-1;need=need+w[j] end
    if j<b and is_sep(cl[j-1]) and need<=fw*0.4 then
      local nf,nfw,freed=f,fw,0
      while freed<need and nf>1 do freed=freed+w[nf];nfw=nfw-w[nf];nf=nf-1 end
      if freed>=need and nf+2<=j then
        f,fw=nf,nfw
        for k=j,b-1 do bw=bw+w[k] end
        b=j
      end
    end
  end
  local function build()
    local front=trim_front(table.concat(cl,'',1,f))
    local back=trim_back(table.concat(cl,'',b,n))
    if front=='' then front=cl[1] end
    if back=='' then back=cl[n] end
    return front..ell..back
  end
  local out=build()
  -- Verify with a real measurement (kerning/rounding) and shrink if needed.
  local guard=0
  while measure(out)>avail and guard<n do
    guard=guard+1
    if fw>=bw and f>1 then fw=fw-w[f];f=f-1
    elseif b<n then bw=bw-w[b];b=b+1
    elseif f>1 then fw=fw-w[f];f=f-1
    else break end
    out=build()
  end
  return out,true
end

-- Bounded cache -----------------------------------------------------------
function M.new_cache(max_buckets,max_entries)
  return {max_buckets=max_buckets or 12,max_entries=max_entries or 2048,
    buckets={},bucket_count=0,tick=0,computed=0}
end

-- One bucket per (font, available width). Look it up once per column and
-- reuse it for every visible row of that column.
-- font_key must change with the font, its size and the DPI scale.
function M.bucket(cache,font_key,avail)
  avail=math.floor(tonumber(avail) or 0)
  local key=tostring(font_key)..'|'..avail
  cache.tick=cache.tick+1
  local bucket=cache.buckets[key]
  if not bucket then
    if cache.bucket_count>=cache.max_buckets then
      local oldest,oldest_tick
      for k,b in pairs(cache.buckets) do
        if not oldest_tick or b.tick<oldest_tick then oldest,oldest_tick=k,b.tick end
      end
      if oldest then cache.buckets[oldest]=nil;cache.bucket_count=cache.bucket_count-1 end
    end
    bucket={map={},count=0,tick=cache.tick}
    cache.buckets[key]=bucket
    cache.bucket_count=cache.bucket_count+1
  end
  bucket.tick=cache.tick
  bucket.avail=avail
  return bucket
end

function M.fit_in(cache,bucket,name,measure)
  local hit=bucket.map[name]
  if hit then return hit[1],hit[2] end
  if bucket.count>=cache.max_entries then bucket.map={};bucket.count=0 end
  local text,cut=M.fit(name,bucket.avail,measure)
  cache.computed=cache.computed+1
  bucket.map[name]={text,cut}
  bucket.count=bucket.count+1
  return text,cut
end

function M.cached_fit(cache,font_key,name,avail,measure)
  return M.fit_in(cache,M.bucket(cache,font_key,avail),name,measure)
end

function M.cache_size(cache)
  local total=0
  for _,b in pairs(cache.buckets) do total=total+b.count end
  return total,cache.bucket_count
end
return M
