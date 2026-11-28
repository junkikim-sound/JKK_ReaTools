-- @noindex
-- JKK Media Browser: Navigation Layout controller (Side / Top / Auto).
-- Pure Lua (no reaper/ImGui): settings normalization, Auto hysteresis,
-- top panel geometry and the horizontal-scroll memory policy.
--
-- Rules (spec v1.1):
-- * The user's choice ('auto' | 'side' | 'top') is stored; the layout that
--   Auto currently shows is DERIVED state and is never written back.
-- * Auto uses the browser content width BEFORE the layout decision, so the
--   side panel's own width can never feed back into the decision.
-- * Horizontal scroll is never moved automatically. Only the clamp to a
--   shrunken range is allowed, and a remembered user position is reapplied
--   only when the Miller area becomes visible again (tab/panel/layout return).
local M={}

M.MODES={'auto','side','top'}
M.TABS={'folders','favorites','collections','history'}
M.TAB_LABELS={folders='Folders',favorites='Favorites',collections='Collections',history='History'}
local KNOWN_MODE={auto=true,side=true,top=true}
local KNOWN_TAB={folders=true,favorites=true,collections=true,history=true}

-- EDIT HERE: Auto thresholds (logical px of the browser content width).
-- The existing responsive design force-hides the inspector at ~900 px when
-- the side panel is open and the side panel itself below 600 px.
M.AUTO_TO_TOP=850   -- Side -> Top below this width
M.AUTO_TO_SIDE=950  -- Top -> Side above this width
M.AUTO_INITIAL=900  -- first decision when no layout is shown yet

-- EDIT HERE: top navigation panel sizes (logical px).
M.DEFAULT_HEIGHT=200   -- content height (breadcrumb + columns / list)
M.MIN_CONTENT=80
M.MAX_HEIGHT=1200
M.MIN_RESULTS=160      -- Search Results keeps at least this much height
M.SPLITTER_H=7

-- EDIT HERE: Miller column widths (logical px).
M.COLUMN_DEFAULT=180
M.COLUMN_MIN=110
M.COLUMN_MAX=640
M.MAX_SAVED_COLUMNS=64

local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
M.clamp=clamp

function M.defaults()
  return {
    navigation_layout='side',
    top_navigation_collapsed=false,
    top_navigation_expanded_height=M.DEFAULT_HEIGHT,
    top_navigation_active_tab='folders',
    top_folder_column_default_width=M.COLUMN_DEFAULT,
    top_folder_column_widths={},
  }
end

-- Missing or invalid values get safe defaults. Existing keys are untouched.
function M.normalize(cfg)
  if type(cfg)~='table' then return cfg end
  if not KNOWN_MODE[cfg.navigation_layout] then cfg.navigation_layout='side' end
  if type(cfg.top_navigation_collapsed)~='boolean' then cfg.top_navigation_collapsed=false end
  local h=tonumber(cfg.top_navigation_expanded_height)
  cfg.top_navigation_expanded_height=(h and h==h) and clamp(math.floor(h+0.5),M.MIN_CONTENT,M.MAX_HEIGHT) or M.DEFAULT_HEIGHT
  if not KNOWN_TAB[cfg.top_navigation_active_tab] then cfg.top_navigation_active_tab='folders' end
  local d=tonumber(cfg.top_folder_column_default_width)
  cfg.top_folder_column_default_width=(d and d==d) and clamp(math.floor(d+0.5),M.COLUMN_MIN,M.COLUMN_MAX) or M.COLUMN_DEFAULT
  local widths={}
  if type(cfg.top_folder_column_widths)=='table' then
    for k,v in pairs(cfg.top_folder_column_widths) do
      local i,w=tonumber(k),tonumber(v)
      if i and w and w==w and i>=1 and i<=M.MAX_SAVED_COLUMNS and i==math.floor(i) then
        widths[i]=clamp(math.floor(w+0.5),M.COLUMN_MIN,M.COLUMN_MAX)
      end
    end
  end
  cfg.top_folder_column_widths=widths
  return cfg
end

-- Effective layout ('side' | 'top') for this frame.
-- current: the layout shown on the previous frame (nil on the first frame).
function M.resolve(mode,width,current)
  if mode=='side' or mode=='top' then return mode end
  width=tonumber(width) or 0
  if current~='side' and current~='top' then
    return width<M.AUTO_INITIAL and 'top' or 'side'
  end
  if current=='side' and width<M.AUTO_TO_TOP then return 'top' end
  if current=='top' and width>M.AUTO_TO_SIDE then return 'side' end
  return current
end

-- Vertical split of the center column in Top layout.
-- preferred: saved expanded content height. A small window only limits the
-- DISPLAYED height (limited=true); the preference itself is not modified.
function M.top_geometry(avail_h,header_h,preferred,collapsed)
  avail_h=math.max(0,tonumber(avail_h) or 0)
  header_h=math.max(0,tonumber(header_h) or 0)
  preferred=tonumber(preferred) or M.DEFAULT_HEIGHT
  local max_content=avail_h-header_h-M.SPLITTER_H-M.MIN_RESULTS
  local g={header_h=header_h,max_content=math.max(0,max_content),limited=false}
  if collapsed then
    g.content_h=0;g.splitter_h=0
  elseif max_content<M.MIN_CONTENT then
    -- Not enough room for even the minimum content: header only, for now.
    g.content_h=0;g.splitter_h=0;g.limited=true
  else
    g.content_h=clamp(preferred,M.MIN_CONTENT,max_content)
    g.limited=g.content_h<preferred
    g.splitter_h=M.SPLITTER_H
  end
  g.panel_h=math.min(avail_h,header_h+g.content_h)
  g.results_h=math.max(1,avail_h-g.panel_h-g.splitter_h)
  return g
end

function M.column_width(cfg,index)
  local widths=cfg and cfg.top_folder_column_widths
  local w=type(widths)=='table' and tonumber(widths[index])
  if w then return clamp(w,M.COLUMN_MIN,M.COLUMN_MAX) end
  return clamp(tonumber(cfg and cfg.top_folder_column_default_width) or M.COLUMN_DEFAULT,M.COLUMN_MIN,M.COLUMN_MAX)
end
function M.set_column_width(cfg,index,width)
  if index<1 or index>M.MAX_SAVED_COLUMNS then return M.column_width(cfg,index) end
  cfg.top_folder_column_widths=type(cfg.top_folder_column_widths)=='table' and cfg.top_folder_column_widths or {}
  local w=clamp(math.floor((tonumber(width) or M.COLUMN_DEFAULT)+0.5),M.COLUMN_MIN,M.COLUMN_MAX)
  cfg.top_folder_column_widths[index]=w
  return w
end

-- Horizontal scroll memory --------------------------------------------------
-- st: {preferred_x, last_x, last_content_w}. Called once per VISIBLE frame
-- with ImGui's actual scroll (x, max_x) and our own content/viewport width.
-- Never returns a position to apply: visible frames are read-only.
function M.scroll_observe(st,x,max_x,content_w)
  x=tonumber(x) or 0
  max_x=tonumber(max_x) or 0
  if st.preferred_x==nil or st.last_x==nil then
    st.preferred_x=x -- first observation (no restore pending): adopt it
  elseif math.abs(x-st.last_x)>0.5 then
    local clamped=st.last_x>max_x+0.5 and math.abs(x-max_x)<=0.5
    if clamped then
      -- ImGui limited the old position to a smaller range. If the CONTENT
      -- shrank (columns removed) this is the new valid position; if only the
      -- viewport grew (window resize), keep the user's position for later.
      if content_w and st.last_content_w and content_w<st.last_content_w-0.5 then
        st.preferred_x=x
      end
    else
      st.preferred_x=x -- user scrollbar / wheel / drag
    end
  end
  st.last_x=x
  st.last_content_w=content_w or st.last_content_w
end

-- Position to apply when the Miller area becomes visible again.
function M.scroll_restore_x(st,content_w,viewport_w)
  local max_x=math.max(0,(tonumber(content_w) or 0)-(tonumber(viewport_w) or 0))
  local x=clamp(tonumber(st.preferred_x) or 0,0,max_x)
  st.last_x=x
  st.last_content_w=content_w
  return x
end
return M
