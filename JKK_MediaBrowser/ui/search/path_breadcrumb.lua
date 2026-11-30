-- @noindex
-- Clickable text-like breadcrumbs beneath the filter strip.
-- A folder click changes only the folder filter. Other search/metadata blocks
-- stay intact; unlike the explicit Same Folder command.
local Chips=require('ui.search.chips')
local Palette=require('ui.theme.theme_palette')
local M={}
local BACKSLASH=string.char(92)
local function norm(path)
  return tostring(path or ''):gsub(BACKSLASH,'/'):gsub('/+$',''):lower()
end
function M.segments(path,roots)
  path=tostring(path or '')
  if path=='' then return {} end
  local unified=path:gsub(BACKSLASH,'/')
  local is_unc=unified:sub(1,2)=='//'
  local output={}
  local cursor=is_unc and '//' or (unified:sub(1,1)=='/' and '/' or '')
  for name in unified:gmatch('[^/]+') do
    local segment={name=name}
    if #output==0 then
      cursor=cursor..name
    else
      cursor=cursor..'/'..name
    end
    segment.path=cursor
    output[#output+1]=segment
  end
  if #output==0 then return output end
  local deepest=0
  local deepest_length=-1
  -- Match the precise MediaDB visible root when possible. An ancestor outside
  -- that root is not presented as a fake directory the user can navigate.
  for _,root in ipairs(roots or {}) do
    local base=norm(root.path)
    if base~='' and #base>deepest_length then
      for i=1,#output-1 do
        if norm(output[i].path)==base then
          deepest=i;deepest_length=#base;break
        end
      end
    end
  end
  if deepest>1 then
    local trimmed={}
    for i=deepest,#output do trimmed[#trimmed+1]=output[i] end
    return trimmed
  end
  return output
end
local function label_width(ctx,label)
  local r=reaper
  local tw=r.ImGui_CalcTextSize and r.ImGui_CalcTextSize(ctx,label) or (#label*8)
  return tw+5
end
local function text_click(ctx,state,text,id,ghost)
  local r=reaper
  local palette=Palette.get(state)
  local normal=Palette.mix(palette.text,palette.surface,0.53)
  local width=label_width(ctx,text)
  local height=(r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16)+4
  -- Precompute the pointer's presence inside the exact Selectable hitbox,
  -- so the text changes colour on the SAME frame (not one frame later).
  local hovered=false
  if type(r.ImGui_GetCursorScreenPos)=='function' and type(r.ImGui_GetMousePos)=='function' then
    local x,y=r.ImGui_GetCursorScreenPos(ctx)
    local mx,my=r.ImGui_GetMousePos(ctx)
    hovered=type(x)=='number' and type(y)=='number' and type(mx)=='number' and type(my)=='number'
      and mx>=x and mx<x+width and my>=y and my<y+height
  end
  local count=0
  if type(r.ImGui_PushStyleColor)=='function' then
    if type(r.ImGui_Col_Text)=='function' then
      r.ImGui_PushStyleColor(ctx,r.ImGui_Col_Text(),ghost and 0x00000000 or (hovered and palette.text or normal))
      count=count+1
    end
    for _,entry in ipairs({{'ImGui_Col_Header',0x00000000},
        {'ImGui_Col_HeaderHovered',0x00000000},
        {'ImGui_Col_HeaderActive',0x00000000}}) do
      if type(r[entry[1]])=='function' then
        r.ImGui_PushStyleColor(ctx,r[entry[1]](),entry[2]);count=count+1
      end
    end
  end
  local pressed=r.ImGui_Selectable(ctx,text..'##path_piece_'..id,false,0,width,height)
  if count>0 then r.ImGui_PopStyleColor(ctx,count) end
  return not ghost and pressed
end

-- Fit a breadcrumb into precisely one row. Hide the farthest ancestors first,
-- then shorten displayed folder/file names. Keep original paths on the click
-- targets; only display text is abbreviated. The plan is recomputed from the
-- current available width for both visible and ghost (marquee) states.
local function shorten_label(text,limit,measure,preserve_extension)
  if measure(text)<=limit then return text end
  local dots='…'
  if measure(dots)>=limit then return dots end
  local chars={}
  local valid=type(utf8)=='table' and type(utf8.codes)=='function' and
    pcall(function() for _,cp in utf8.codes(text) do chars[#chars+1]=utf8.char(cp) end end)
  if not valid then
    chars={}
    for i=1,#text do chars[i]=text:sub(i,i) end
  end
  local extension=''
  if preserve_extension then
    extension=text:match('(%.[%w]+)$') or ''
    if #extension>8 or measure(dots..extension)>=limit then extension='' end
  end
  if extension~='' then
    local ext_chars={}
    for _ in extension:gmatch('.') do ext_chars[#ext_chars+1]=true end
    for _=1,#ext_chars do chars[#chars]=nil end
  end
  local low,high,best=0,#chars,dots..extension
  while low<=high do
    local mid=math.floor((low+high)/2)
    local candidate=table.concat(chars,'',1,mid)..dots..extension
    if measure(candidate)<=limit then
      best=candidate;low=mid+1
    else high=mid-1 end
  end
  return best
end

function M.fit_one_line(parts,available,measure)
  local n=#(parts or {})
  if n==0 then return {} end
  available=math.max(24,(tonumber(available) or 700)-8)
  local gap=5
  local separator=measure('>')+gap*2
  local first=1
  local prefix=true
  local function make_plan()
    local plan={}
    if first>1 and prefix then
      plan[#plan+1]={text='…',hidden=true}
    end
    for i=first,n do
      plan[#plan+1]={text=tostring(parts[i].name),part=parts[i],final=i==n,id=i}
    end
    return plan
  end
  local function width_of(plan)
    local used=math.max(0,#plan-1)*separator
    for _,entry in ipairs(plan) do used=used+measure(entry.text) end
    return used
  end
  local plan=make_plan()
  -- Do not hide the selected file or its immediate parent unless the entire
  -- available row is too narrow even for abbreviated labels.
  while width_of(plan)>available and first<n-1 do
    first=first+1
    plan=make_plan()
  end
  local function trim(plan)
    local excess=width_of(plan)-available
    if excess<=0 then return end
    -- Keep the filename readable when possible by shortening long folder
    -- names first; truncate the filename (preserving its extension) last.
    for _,entry in ipairs(plan) do
      if excess<=0 then break end
      if entry.part and not entry.final then
        local old=measure(entry.text)
        entry.text=shorten_label(entry.text,math.max(measure('…'),old-excess),measure,false)
        excess=excess-(old-measure(entry.text))
      end
    end
    if excess>0 then
      local last=plan[#plan]
      local old=measure(last.text)
      last.text=shorten_label(last.text,math.max(measure('…'),old-excess),measure,true)
    end
  end
  trim(plan)
  -- Tiny panels: remove the immediate-parent chip before allowing overflow.
  if width_of(plan)>available and first<n then
    first=n
    plan=make_plan()
    trim(plan)
  end
  if width_of(plan)>available and prefix then
    prefix=false
    plan=make_plan()
    trim(plan)
  end
  return plan
end

-- During marquee/multi-selection the single-file target becomes nil. Keep
-- the previous ONE-LINE footprint invisibly while more than one result is
-- selected, but remove it completely once there is no selection at all.
-- This prevents layout shaking while dragging and keeps idle workspaces tight.
function M.should_draw(model,state)
  if not (state.layout_profiles and state.layout_profiles.show_path_bar~=false) then return false end
  local item=model:get_selected_item()
  if item and type(item.path)=='string' and item.path~='' then return true end
  return (tonumber(state.multi_count) or 0)>1
    and type(state.path_bar_last_parts)=='table' and #state.path_bar_last_parts>0
end

function M.draw(ctx,model,state)
  if not M.should_draw(model,state) then return end
  local r=reaper
  local item=model:get_selected_item()
  local ghost=not item or not item.path
  local height=r.ImGui_GetTextLineHeight and r.ImGui_GetTextLineHeight(ctx) or 16
  local minimum_height=height+4
  local parts
  if ghost then
    -- Preserve the same one-line geometry when marquee selection temporarily
    -- clears the single selected item. Its labels are merely transparent.
    parts=state.path_bar_last_parts
  else
    parts=M.segments(item.path,model:get_folder_roots())
    if #parts>0 then state.path_bar_last_parts=parts end
  end
  if not parts or #parts==0 then
    if r.ImGui_Dummy then r.ImGui_Dummy(ctx,1,minimum_height) end
    return
  end
  local avail=tonumber((r.ImGui_GetContentRegionAvail(ctx))) or 700
  local plan=M.fit_one_line(parts,avail,function(label) return label_width(ctx,label) end)
  if #plan==0 then
    -- The caller may already have positioned this strip. Even a clipped,
    -- zero-width plan must submit an item before the parent EndChild.
    r.ImGui_Dummy(ctx,0,minimum_height)
    return
  end
  local needs_focus=false
  for i,entry in ipairs(plan) do
    if i>1 then
      r.ImGui_SameLine(ctx,0,5)
      local muted=ghost and type(r.ImGui_PushStyleColor)=='function'
        and type(r.ImGui_Col_TextDisabled)=='function'
      if muted then r.ImGui_PushStyleColor(ctx,r.ImGui_Col_TextDisabled(),0x00000000) end
      r.ImGui_TextDisabled(ctx,'>')
      if muted then r.ImGui_PopStyleColor(ctx,1) end
      r.ImGui_SameLine(ctx,0,5)
    end
    if entry.hidden then
      local muted=ghost and type(r.ImGui_PushStyleColor)=='function'
        and type(r.ImGui_Col_TextDisabled)=='function'
      if muted then r.ImGui_PushStyleColor(ctx,r.ImGui_Col_TextDisabled(),0x00000000) end
      r.ImGui_TextDisabled(ctx,entry.text)
      if muted then r.ImGui_PopStyleColor(ctx,1) end
    else
      local pressed=text_click(ctx,state,entry.text,entry.id,ghost)
      if pressed then
        if entry.final then
          needs_focus=true
        else
          -- Ordinary navigation: replace folder filters, retain all search
          -- and metadata constraints; Same Folder intentionally differs.
          local _,err=Chips.select_folder(state,model,entry.part.path)
          state.pending_folder_reveal=entry.part.path
          if err then state.notice=err end
        end
      end
    end
  end
  if needs_focus then
    state.focus_result_row_id=item.id
    state.focus_result_row_index=nil
    state.results_keyboard_selected=item.id
    state.results_typeahead_scope=true
    state.focus_result_row_index=model:result_index_of(item.id)
  end
end
return M
