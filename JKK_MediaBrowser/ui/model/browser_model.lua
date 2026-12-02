-- @noindex
--[[
JKK Media Browser
Module: ui/model/browser_model.lua
version: 1.0.0

Data-facing model for the ReaImGui browser. This module has no ImGui calls and
can be tested independently from the visual interface.
]]

local Discovery = require("database.catalog.jkk_store")
local Parser = require("database.catalog.filelist_parser")
local Indexer = require("database.search.indexer")
local FolderTree = require("database.search.folder_tree")
local Search = require("database.search.search")
local ColumnConfig = require("database.metadata.column_config")
local MetadataGroups = require("database.metadata.metadata_groups")
local ReaperIniWriter = require("database.integration.reaper_ini_writer")
local ColdSnapshot = require("storage.cold_snapshot")

local M = {}
M.VERSION = "1.0.0"

-- SQLite engine (Settings > Database engine). Loaded only when selected.
local function sqlite_engine() return require('ui.model.sqlite_engine') end
-- True while model.results is the SQLite engine's lazy result list. Code
-- that installs its own plain array (Rescan "new files", tab resets) keeps
-- working through the array-based helpers.
local function sqlite_results(self)
  local s = self.engine == 'sqlite' and self.sqlite
  return s and s.holder and self.results == s.holder.proxy or false
end
local ResultSort = nil

local function copy_array(source)
  local result = {}
  for i, value in ipairs(source or {}) do result[i] = value end
  return result
end

local function basename(path)
  return tostring(path or ""):match("([^/\\]+)$") or tostring(path or "")
end

local function normalize_path(path)
  return Indexer.normalize_path(path or "", true)
end

local function path_is_inside(path, folder)
  local p = normalize_path(path)
  local f = normalize_path(folder)
  if f == "" then return true end
  if p == f then return true end
  -- Indexer.normalize_path always converts separators to backslashes, even
  -- when the model is unit-tested on a non-Windows host.
  if f:sub(-1) ~= "\\" then f = f .. "\\" end
  return p:sub(1, #f) == f
end

local function has_folder_ancestor(path, folders)
  local p = normalize_path(path)
  if folders[""] or folders[p] then return true end
  while true do
    local parent = p:match("^(.*)\\[^\\]*$")
    if not parent then return false end
    if folders[parent .. "\\"] or (parent ~= "" and folders[parent]) then return true end
    p = parent
  end
end

local function item_has_metadata_value(item, filter)
  if not item or not filter then return false end
  local source = filter.source
  local key = filter.key
  local target = Indexer.normalize_text(filter.value)
  if source == 'unified' then
    return MetadataGroups.group_from_field_id('unified:'..tostring(key or ''))~=nil
      and Indexer.normalize_text(MetadataGroups.resolve(item,key))==target
  end
  if source=='technical' then
    local t=item.technical or {};local d=item.data or {}
    local value
    if key=='duration' then
      local n=tonumber(t.duration_seconds)
      value=n and string.format('%d:%05.2f',math.floor(n/60),n%60) or (d.r or d.l)
    elseif key=='sample_rate' then value=t.sample_rate or d.s
    elseif key=='channels' then value=t.channels or d.n
    elseif key=='bit_depth' then value=t.bit_depth or d.i end
    return value~=nil and Indexer.normalize_text(value)==target
  end
  local entries = source == "user" and item.user_entries or item.data_entries
  if type(entries) == "table" then
    if type(entries[1]) == "string" then
      -- Startup RAM parser uses packed key/value pairs. Preserve duplicate
      -- DATA/USER entries and metadata filter semantics.
      for i = 1, #entries, 2 do
        if entries[i] == key and Indexer.normalize_text(entries[i + 1]) == target then
          return true
        end
      end
    else
      -- Full editor/parser entries and virtual Project records stay supported.
      for _, entry in ipairs(entries) do
        local entry_key = source == "user" and entry.tag or entry.key
        if entry_key == key and Indexer.normalize_text(entry.value) == target then
          return true
        end
      end
    end
  end
  local values = source == "user" and item.user or item.data
  local value = values and values[key]
  if value ~= nil and Indexer.normalize_text(value) == target then
    return true
  end
  return false
end

local function quote_phrase(value)
  local text = tostring(value or "")
  text = text:gsub('\\', '\\\\'):gsub('"', '\\"')
  return '"' .. text .. '"'
end

local function choose_last_used(databases)
  for _, db in ipairs(databases or {}) do
    if db.exists and db.is_last_used then return db end
  end
  for _, db in ipairs(databases or {}) do
    if db.exists then return db end
  end
  return nil
end

function M.new(options)
  options = options or {}
  return setmetatable({
    options = options,
    discovery = nil,
    available_databases = {},
    selected_database = nil,
    selection_mode = "single",
    loaded_databases = {},
    parsed_databases = {},
    index = nil,
    query = "",
    filters = {},
    folder_filter = nil,
    metadata_filter = nil,
    filter_blocks = nil,
    collections = nil,
    search_items = {},
    base_items = {},
    results = {},
    total_count = 0,
    result_limit = 20000,
    truncated_count = 0,
    search_elapsed_ms = 0,
    selected_item_id = nil,
    last_error = nil,
    status = "Not initialized",
    custom_columns = {},
    column_config = nil,
    column_config_path = options.column_config_path,
    column_config_warning = nil,
    column_layout_revision = 0,
    folder_nodes_cache = nil,
    folder_roots_cache = nil,
    folder_directory_tree = nil,
    folder_directory_parsed = nil,
    project_items = {},
    project_items_by_id = {},
    project_items_by_path = {},
    project_tree = nil,
    -- 'filelist' (default) or 'sqlite'. A failed SQLite start falls back to
    -- 'filelist' for this session and records the reason in engine_notice.
    -- 'auto' tries SQLite and quietly stays on FileList when the extension
    -- is not installed; an explicit 'sqlite' reports why it could not start.
    engine = (options.database_engine == 'sqlite' or options.database_engine == 'auto') and 'sqlite' or 'filelist',
    engine_auto = options.database_engine == 'auto',
    engine_notice = nil,
    -- SQLite engine: keep .ReaperFileList copies updated automatically
    -- (false = catalog only; copies are written on Export).
    filelist_copy = options.filelist_copy == true,
    _results_version = 0,
  }, { __index = M })
end

function M:initialize()
  -- SQLite engine: the catalog lists the databases, including those that
  -- have no .ReaperFileList copy (remaining work B). Failure is harmless:
  -- load_database falls back to the FileList engine.
  if self.engine == 'sqlite' then pcall(sqlite_engine().attach_store, self) end
  local discovery, err = Discovery.discover()
  if not discovery then
    self.last_error = err
    self.status = "Discovery failed"
    return nil, err
  end

  self.discovery = discovery
  self.available_databases = {}
  for _, db in ipairs(discovery.databases or {}) do
    if db.exists then self.available_databases[#self.available_databases + 1] = db end
  end
  self.custom_columns = copy_array(discovery.custom_columns)

  if not self.column_config_path and self.options.script_dir then
    local separator = package and package.config and package.config:sub(1, 1) or "\\"
    self.column_config_path = require('storage.user_data').prepare(self.options.script_dir).columns
  end
  local column_config, config_warning = ColumnConfig.load(self.column_config_path, discovery.custom_columns)
  self.column_config = column_config
  MetadataGroups.configure(column_config)
  self.column_config_warning = config_warning

  if #self.available_databases == 0 then
    local message = "No existing .ReaperFileList database was found in " .. tostring(discovery.media_db_dir)
    self.last_error = message
    self.status = "No database found"
    return nil, message
  end

  local preferred = choose_last_used(self.available_databases)
  if self.options.startup_database_mode=='all' and #self.available_databases>1 then
    preferred='__ALL_DATABASES__'
  elseif type(self.options.startup_database_filename)=='string' then
    for _,db in ipairs(self.available_databases) do
      if db.filename==self.options.startup_database_filename then preferred=db;break end
    end
  end
  return self:load_database(preferred)
end

function M:load_database(database, options)
  -- A pending save belongs to the previous model version, never to this load.
  self._cold_snapshot_pending=nil
  local databases = {}
  local mode = "single"

  if database == "__ALL_DATABASES__" then
    mode = "all"
    for _, db in ipairs(self.available_databases) do databases[#databases + 1] = db end
  elseif type(database) == "table" and database.exists then
    databases[1] = database
  else
    return nil, "A valid discovered database entry is required"
  end

  if self.engine == 'sqlite' then
    local ok, result, err = pcall(sqlite_engine().load, self, databases, mode, options)
    if ok and result then return result end
    -- Keep the browser usable: this session continues with the FileList engine.
    local reason = tostring(ok and err or result)
    local missing = reason:find('not installed', 1, true) ~= nil
    if not (self.engine_auto and missing) then
      self.engine_notice = 'SQLite engine unavailable, using FileList: ' .. reason
    end
    self.engine = 'filelist'
    pcall(sqlite_engine().close, self)
    self.sqlite = nil
    -- The FileList engine can only open databases that have a file.
    local on_disk = {}
    for _, db in ipairs(databases) do
      local f = io.open(db.path, 'rb')
      if f then f:close(); on_disk[#on_disk + 1] = db end
    end
    if #on_disk == 0 then
      self.last_error = self.engine_notice or 'This database exists only in the SQLite catalog (no .ReaperFileList).'
      self.status = 'Database load failed'
      return nil, self.last_error
    end
    databases = on_disk
    if mode == 'single' then databases = { on_disk[1] } end
  end

  -- COLD SNAPSHOT: the authoritative .ReaperFileList and current column schema
  -- are fingerprinted before *any* cached object can be used. A cache miss,
  -- corruption or unsupported host falls back to the original parser/indexer.
  local search_columns = self.column_config
    and ColumnConfig.search_columns(self.column_config)
    or Indexer.columns_from_discovery(self.custom_columns)
  local signature, snapshot_path
  local script_dir=self.options.script_dir
  if script_dir and self.column_config_path then
    local UserData=require('storage.user_data')
    local private=UserData.prepare(script_dir)
    snapshot_path=ColdSnapshot.path(private.dir)
    -- On a first-ever cache MISS, do NOT hash a massive DB before its first
    -- parse. Fingerprinting is deferred to the background writer after the UI
    -- is usable. A cache HIT still verifies every byte before reuse.
    local existing=io.open(snapshot_path,'rb')
    if existing then
      existing:close()
      signature=ColdSnapshot.signature(databases,search_columns,script_dir,
        self._reload_checkpoint,self.column_config and self.column_config.unified)
    end
  end

  local parsed_databases,index
  if signature then
    self.status='Restoring JKK cold snapshot...'
    self._reload_stage='Restoring cold snapshot'
    local restored=ColdSnapshot.load(snapshot_path,signature,self._reload_checkpoint)
    if restored then
      parsed_databases=restored.parsed_databases
      index=restored.index
      Indexer.restore_lazy_lookups(index)
      -- The discovery objects are always from THIS execution. Keep identity
      -- consistent across Database Source, rescans and folder navigation.
      for i,db in ipairs(databases) do
        if type(parsed_databases[i])=='table' then parsed_databases[i].source_database=db end
      end
      self._cold_snapshot_pending=nil
    end
  end

  if not index then
    parsed_databases={}
    for _, db in ipairs(databases) do
      self.status = 'Reading '..tostring(db.title or db.filename)..'...'
      if self._reload_checkpoint then self._reload_stage='Reading '..tostring(db.title or db.filename) end
      local parsed,parse_error=Parser.parse_file(db.path,{
        compact_entries=true,
        bulk_read=true,
        progress_interval=10000,
        on_progress=self.options.on_progress,
        on_checkpoint=self._reload_checkpoint,
      })
      if not parsed then
        self.last_error='Could not parse '..tostring(db.path)..': '..tostring(parse_error)
        self.status='Database load failed'
        return nil,self.last_error
      end
      parsed.source_database=db
      parsed_databases[#parsed_databases+1]=parsed
    end
    if self._reload_checkpoint then self._reload_stage='Building search index' end
    local index_error
    index,index_error=Indexer.build(parsed_databases,{
      -- An empty array means filename-only search.
      search_columns=search_columns,
      -- Metadata stays indexed per item. Generic per-field value maps are
      -- constructed lazily only if the public API asks for a specific field.
      build_value_maps=false,
      compact_startup=true,
      omit_filename_buckets=true,
      lazy_path_buckets=true,
      on_checkpoint=self._reload_checkpoint,
    })
    if not index then
      self.last_error=index_error
      self.status='Index build failed'
      return nil,index_error
    end
    -- Do not serialize on the startup/UI coroutine. Save only after a fully
    -- valid model is committed, in short REAPER defer slices.
    if snapshot_path then
      self._cold_snapshot_pending={path=snapshot_path,signature=signature,
        selected=databases,search_columns=search_columns,script_dir=script_dir,
        unified=self.column_config and self.column_config.unified,
        root={parsed_databases=parsed_databases,index=index}}
    end
  end
  self.selection_mode = mode
  self.selected_database = mode == "single" and databases[1] or nil
  self.loaded_databases = databases
  self.parsed_databases = parsed_databases
  self.index = index
  self.folder_nodes_cache = nil
  self.folder_roots_cache = nil
  self.folder_directory_tree = nil
  self.folder_directory_parsed = nil
  self.filters = {}
  self.folder_filter = nil
  self.metadata_filter = nil
  self.filter_blocks = nil
  self.selected_item_id = nil
  self.last_error = nil
  self.query = ""
  self.search_active = false
  self.status = string.format("Loaded %d files from %d database(s)", index.stats.item_count, #databases)

  if self._reload_checkpoint then self._reload_stage='Refreshing search results' end
  local success,refresh_error=self:refresh()
  return success,refresh_error
end

function M:reload(options)
  if self.selection_mode == "all" then
    return self:load_database("__ALL_DATABASES__", options)
  end
  if self.selected_database then return self:load_database(self.selected_database, options) end
  return self:initialize()
end

function M:get_database_label()
  if self.selection_mode == "all" then
    return string.format("ALL DATABASES (%d)", #self.loaded_databases)
  end
  local db = self.selected_database
  if db then return tostring(db.title or db.filename) end
  return "No database"
end

function M:get_database_count()
  return #self.available_databases
end

function M:refresh(query,options)
  if self.engine == 'sqlite' and self.sqlite and self.sqlite.library_ids then
    self._character_uncapped = false
    return sqlite_engine().refresh(self, query, options)
  end
  local character=self._sound_character
  if character then character:before_refresh() end
  self._results_version = (self._results_version or 0) + 1
  local character_cap=self.result_limit
  local character_ranges=character and require('sound_character.features').active(character.config)
  self._character_uncapped=self.engine~='sqlite' and character_ranges==true and character_cap~=nil
  if self._character_uncapped then self.result_limit=nil end
  local result,err=self:_refresh_filelist(query, options)
  self.result_limit=character_cap
  if character and result then character:after_refresh() end
  return result,err
end

function M:_refresh_filelist(query,options)
  if not self.index then
    return nil, "The browser has no loaded index"
  end
  if query ~= nil then
    self.query = tostring(query)
    if self.query ~= '' then self.search_active = true end
  end
  -- Load MediaDB/index at launch, but do not populate Results until Search.
  if not self.search_active then
    self.results = {}; self.search_items = {}; self.base_items = {}
    self.total_count = 0; self.search_elapsed_ms = 0
    self.selected_item_id = nil; self.last_error = nil
    self.status = 'Ready for search'
    return self.results
  end

  local search_result, search_error
  local blocks=self.filter_blocks
  if type(blocks)=='table' then
    -- AND between filter categories. Within a category, an OR chain is a
    -- union; AND clauses intersect; NOT excludes. This makes multiple folder
    -- blocks OR by default without widening unrelated search/metadata rules.
    local QueryParser=require('database.search.query_parser')
    local collection_lookup={}
    for _,c in ipairs(self.collections or {}) do
      local paths={}
      for _,p in ipairs(c.paths or {}) do paths[normalize_path(p)]=true end
      collection_lookup[c.id]=paths
    end
    local function in_project(item)
      if item.unreal_asset then return false end
      if item.project_virtual then return true end
      local k=Indexer.normalize_path(item.path,package.config:sub(1,1)=='\\')
      return (self.project_items_by_path or {})[k]~=nil
    end
    local function matches(item,b)
      if b.kind=='folder' then
        if b.unreal_only then
          return item.unreal_asset~=nil and
            (not b.unreal_root or path_is_inside(item.unreal_source_path,b.unreal_root))
        end
        if b.project_only then
          if not in_project(item) then return false end
          if b.project_external then return not path_is_inside(item.path,self.project_dir) end
          return path_is_inside(item.path,b.path)
        end
        return path_is_inside(item.path,b.path) and not item.project_virtual and not item.unreal_asset
      end
      if b.kind=='project' then
        if not in_project(item) then return false end
        if b.project_status=='missing' then return item.project_missing==true end
        if b.project_status=='unused' then return item.project_unused==true end
        return true
      end
      if b.kind=='metadata' then return item_has_metadata_value(item,b) end
      if b.kind=='current_project' then
        local used=self.project_used_paths or {}
        local case_insensitive=package.config:sub(1,1)=='\\'
        return used[Indexer.normalize_path(item.path,case_insensitive)]==true
      end
      if b.kind=='collection' then
        local paths=collection_lookup[b.collection_id] or {}
        return paths[normalize_path(item.path)]==true
      end
      if b.kind=='search' then
        local candidates=b.alternatives or {b.text or ''}
        local blob=item.search_blob or ''
        for _,term in ipairs(candidates) do
          local needle=Indexer.normalize_text(term)
          if needle~='' and blob:find(needle,1,true) then return true end
        end
        return false
      end
      return true
    end
    local groups={search={},folder={},metadata={},collection={},current_project={},project={}}
    -- UCS mixes free-text and exact metadata in ONE Boolean group. Group
    -- results AND with all ordinary filters, including any protected blocks
    -- that survived a later UCS search. Normal category semantics stay intact.
    local ucs_groups={}
    local ucs_order={}
    for _,b in ipairs(blocks) do
      if b.ucs_group~=nil and (b.kind=='search' or b.kind=='metadata') then
        local id=tostring(b.ucs_group)
        if not ucs_groups[id] then
          ucs_groups[id]={}
          ucs_order[#ucs_order+1]=id
        end
        ucs_groups[id][#ucs_groups[id]+1]=b
      else
        local g=groups[b.kind];if g then g[#g+1]=b end
      end
    end
    local function group_matches(item,items)
      if #items==0 then return true end
      local result
      for _,b in ipairs(items) do
        local yes=matches(item,b)
        local op=b.op or (b.kind=='folder' and 'or' or 'and')
        if result==nil then
          if op=='not' or op=='-' then result=not yes else result=yes end
        elseif op=='or' then result=result or yes
        elseif op=='not' or op=='-' then result=result and not yes
        else result=result and yes end
      end
      return result==true
    end
    -- Search the transient Project overlay only when a Project block is
    -- present. A normal MediaDB search never acquires project files. With
    -- exclusively positive Project folders, inspect only Project items;
    -- don't touch 90k/300k library entries on each Project refresh.
    local project_blocks=groups.project
    local has_project=false
    local project_only=true
    local project_or=false
    for _,b in ipairs(project_blocks) do
      has_project=true
      if b.op=='not' or b.op=='-' then project_only=false end
      if b.op=='or' then project_or=true end
    end
    local has_project_folder=false
    local has_library_folder=false
    for _,b in ipairs(groups.folder) do
      if b.project_only then has_project=true;has_project_folder=true
      else has_library_folder=true end
      if b.op=='not' or b.op=='-' then project_only=false end
    end
    if not has_project or (has_library_folder and #project_blocks==0) then project_only=false end
    if #project_blocks==0 and not has_project_folder then project_only=false end
    if project_or and (#groups.search>0 or #groups.metadata>0 or #groups.collection>0 or
        #groups.folder>0) then project_only=false end
    local candidate_items=nil
    if has_project then
      if project_only then
        candidate_items=self.project_items or {}
      else
        candidate_items={}
        for _,item in ipairs(self.index.items) do candidate_items[#candidate_items+1]=item end
        -- Keep both representations until AFTER Boolean evaluation. A normal
        -- DB row may not match the Project branch even when the same path is
        -- present; pre-filter deduplication would lose correct OR results.
        for _,item in ipairs(self.project_items or {}) do candidate_items[#candidate_items+1]=item end
      end
    end
    -- Unreal uses the same folder Boolean group, with a separate transient
    -- catalog. Library-only searches never acquire Unreal rows.
    local has_unreal,only_unreal=false,#groups.folder>0 and not has_project
    for _,b in ipairs(groups.folder) do
      if b.unreal_only then has_unreal=true else only_unreal=false end
      if b.op=='not' or b.op=='-' then only_unreal=false end
    end
    if has_unreal then
      if candidate_items then
        candidate_items=copy_array(candidate_items) -- never append into the Project catalog itself
      else
        candidate_items={}
        if not only_unreal then
          for _,item in ipairs(self.index.items) do candidate_items[#candidate_items+1]=item end
        end
      end
      for _,item in ipairs(self.unreal_items or {}) do candidate_items[#candidate_items+1]=item end
    end
    -- Preserve the optimized V2 positive membership search for older saved
    -- V2 project chips until Chips.ensure migrates them to project blocks.
    search_result=Search.search(self.index,'',{limit=nil,candidate_items=candidate_items,filter_fn=function(item)
      -- The project capsule participates in the same three-state operator UI.
      -- With an existing query, OR is a union with project sources while AND
      -- intersects and NOT excludes them. A lone OR capsule still filters to
      -- current-project sources rather than matching every MediaDB record.
      local other=true
      for name,g in pairs(groups) do
        if name~='current_project' and name~='project' and not group_matches(item,g) then other=false;break end
      end
      if other then
        for _,id in ipairs(ucs_order) do
          if not group_matches(item,ucs_groups[id]) then other=false;break end
        end
      end
      local project_blocks=groups.project
      if #project_blocks==0 then return other end
      local member=group_matches(item,project_blocks)
      local has_other=false
      for name,g in pairs(groups) do
        if name~='current_project' and name~='project' and #g>0 then has_other=true;break end
      end
      if #ucs_order>0 then has_other=true end
      if project_blocks[1].op=='or' and has_other then
        return other or member
      end
      return other and member
    end})
  else
    search_result,search_error=Search.search(self.index,self.query,{limit=nil})
  end
  if not search_result then
    self.last_error = search_error
    self.status = "Search syntax error"
    return nil, search_error
  end
  if type(blocks)=='table' then
    local has_project_block=false
    for _,b in ipairs(blocks) do
      if b.kind=='project' or (b.kind=='folder' and b.project_only) then
        has_project_block=true;break
      end
    end
    if has_project_block then
      local unique,seen={},{}
      for _,item in ipairs(search_result.items) do
        local k=normalize_path(item.path)
        if not seen[k] then seen[k]=true;unique[#unique+1]=item end
      end
      search_result.items=unique
      search_result.total_count=#unique
    end
  end
  local base=search_result.items
  if type(blocks)~='table' then
    if self.folder_filter then
      local folder_items={}
      for _,item in ipairs(base) do
        if path_is_inside(item.path,self.folder_filter) then folder_items[#folder_items+1]=item end
      end
      base=folder_items
    end
    if self.metadata_filter then
      local metadata_items={}
      for _,item in ipairs(base) do
        if item_has_metadata_value(item,self.metadata_filter) then metadata_items[#metadata_items+1]=item end
      end
      base=metadata_items
    end
  end

  -- Legacy facet selections (model.filters) are no longer applied: no UI
  -- sets them, and a stale saved value must not hide results invisibly.
  if next(self.filters or {}) ~= nil then self.filters = {} end
  -- A fresh array in search order (consumers truncate / reuse it). Rows
  -- without an id were never shown (same rule as the old facet pass).
  local filtered = {}
  for _, item in ipairs(base) do
    if item.id ~= nil then filtered[#filtered + 1] = item end
  end
  local filter_count = #filtered

  self.search_items = search_result.items
  self.base_items = base
  -- Cap only the displayed rows; keep the complete count and avoid silently
  -- changing query/facet semantics. Search itself can still see all matches.
  local cap=self.result_limit
  if cap~=nil then cap=math.max(0,math.floor(tonumber(cap) or 20000)) end
  self.truncated_count=cap and math.max(0,#filtered-cap) or 0
  if cap and #filtered>cap and self.preferred_visible_path then
    local target=normalize_path(self.preferred_visible_path)
    for i=cap+1,#filtered do
      if normalize_path(filtered[i].path)==target then
        -- Keep the requested source visible while still showing exactly cap
        -- results. Retain all unaffected first-page rows, not a huge array.
        filtered[cap]=filtered[i]
        break
      end
    end
  end
  if cap and #filtered>cap then
    for i=#filtered,cap+1,-1 do filtered[i]=nil end
  end
  if options and options.quiet and type(self.results)=='table' then
    -- Background Project refreshes do not replace the array object consumed
    -- by ListClipper, keyboard selection and scroll bookkeeping. An unchanged
    -- row remains the same item, at the same index, with the same table ID.
    local live=self.results
    for i=1,#filtered do live[i]=filtered[i] end
    for i=#live,#filtered+1,-1 do live[i]=nil end
    self.results=live
    -- Resort only when a real row set changed; the existing header spec is
    -- re-read on the next frame and never uses a stale sorted-array cache.
    self.result_sort_array_ref=nil
  else
    self.results = filtered
  end
  self.total_count = filter_count
  self.search_elapsed_ms = search_result.elapsed_ms or 0
  self.last_error = nil
  self.status = string.format("%d results", filter_count)

  if self.selected_item_id then
    local still_visible = false
    for _, item in ipairs(self.results) do
      if item.id == self.selected_item_id then still_visible = true break end
    end
    if not still_visible then self.selected_item_id = nil end
  end

  return self.results
end

function M:set_metadata_filter(source, key, value)
  source = tostring(source or ""):lower()
  if source ~= "user" and source ~= "data" and source~='technical' then
    return nil, "Metadata filter source must be 'user', 'data' or 'technical'"
  end
  key = tostring(key or "")
  value = tostring(value or "")
  if key == "" then return nil, "Metadata filter key is empty" end
  if value:gsub("%s+", "") == "" then return nil, "Empty metadata values cannot be filtered" end

  self.metadata_filter = { source = source, key = key, value = value }
  self.search_active = true
  local results, err = self:refresh()
  if not results then self.metadata_filter = nil end
  return results, err
end

function M:clear_metadata_filter()
  self.metadata_filter = nil
  return self:refresh()
end

function M:set_folder(path)
  self.folder_filter = path
  if path and path ~= "" then self.search_active = true end
  return self:refresh()
end

function M:select_item(item_or_id)
  local previous=self.selected_item_id
  if type(item_or_id) == "table" then
    self.selected_item_id = item_or_id.id
  else
    self.selected_item_id = item_or_id
  end
  local item=self:get_selected_item()
  if item and item.unreal_asset and (previous~=self.selected_item_id or not item.unreal_error) then
    local ready=require('ui.project.unreal_catalog').resolve(item)
    if ready and previous~=self.selected_item_id then item.unreal_play_pending=true end
  end
  return item
end

function M:get_selected_item()
  return self:get_item(self.selected_item_id)
end

-- ---- result / item helpers (both engines) ------------------------------------
-- Use these instead of scanning model.results or model.index.items: with the
-- SQLite engine those are lazy and a full scan hydrates every row.

function M:get_item(id)
  if id == nil then return nil end
  if type(id) == 'number' and id < 0 then
    if self.unreal_items_by_id and self.unreal_items_by_id[id] then return self.unreal_items_by_id[id] end
    return self.project_items_by_id and self.project_items_by_id[id] or nil
  end
  if self.engine == 'sqlite' and self.sqlite then return sqlite_engine().get_item(self, id) end
  return self:_get_item_filelist(id)
end

function M:result_count()
  return #(self.results or {})
end

function M:result_id_at(i)
  local c=self._sound_character
  if c and c.view and self.results==c.view.proxy then return c.view.ids[i] end
  if sqlite_results(self) then return sqlite_engine().result_id_at(self, i) end
  local item = (self.results or {})[i]
  return item and item.id or nil
end

function M:result_index_of(id)
  if id == nil then return nil end
  local c=self._sound_character
  if c and c.view and self.results==c.view.proxy then return c.view.pos[id] end
  if sqlite_results(self) then return sqlite_engine().result_index_of(self, id) end
  local results = self.results or {}
  local cache = self._result_pos
  if not cache or cache.ref ~= results or cache.version ~= self._results_version or cache.n ~= #results then
    local map = {}
    for i, item in ipairs(results) do if map[item.id] == nil then map[item.id] = i end end
    cache = { ref = results, version = self._results_version, n = #results, map = map }
    self._result_pos = cache
  end
  local pos = cache.map[id]
  -- in-place edits (quiet refresh, external sort) are verified, never trusted blindly
  if pos and results[pos] and results[pos].id == id then return pos end
  if pos then self._result_pos = nil; return self:result_index_of(id) end
  return nil
end

function M:result_contains(id) return self:result_index_of(id) ~= nil end

function M:filter_result_selection(selection)
  if sqlite_results(self) then
    local matches = sqlite_engine().filter_result_selection(self, selection)
    if matches then return matches end
  end
  local matches = {}
  for id in pairs(selection) do if self:result_contains(id) then matches[id] = true end end
  return matches
end

-- All result ids in display order (cheap: no row hydration with SQLite).
function M:result_ids()
  local out, n = {}, self:result_count()
  for i = 1, n do out[i] = self:result_id_at(i) end
  return out
end

-- First position after `start` (wrapping) whose filename starts with prefix (lower-case).
function M:result_find_prefix(prefix, start)
  if sqlite_results(self) then return sqlite_engine().result_find_prefix(self, prefix, start) end
  local items = self.results or {}
  for n = 1, #items do
    local i = (((start or 0) + n - 1) % #items) + 1
    local item = items[i]
    if tostring(item.filename or tostring(item.path or ''):match('[^/\\]+$') or ''):lower():sub(1, #prefix) == prefix then return i end
  end
  return nil
end

-- Sorts the current results in place (ties keep the current order).
function M:sort_results(column, descending, cell_value)
  local c=self._sound_character
  if c and column.source=='character' then
    c.config.sort=column.key;c.config.descending=descending==true;c:request();return true
  end
  if sqlite_results(self) or (self.sqlite and self.sqlite.result_job) or (c and c.view and c.base and c.base.rs) then
    return sqlite_engine().sort_results(self, column, descending, cell_value)
  end
  if c and (c.view or c.config.sort) then
    c:restore();c.config.sort=nil
    self._results_version=(self._results_version or 0)+1
    local ok,err
    ResultSort=ResultSort or require('ui.panels.center.result_sort')
    ok,err=ResultSort.sort(self.results or {},column,descending,cell_value)
    c:request();return ok,err
  end
  self._results_version = (self._results_version or 0) + 1
  ResultSort = ResultSort or require('ui.panels.center.result_sort')
  return ResultSort.sort(self.results or {}, column, descending, cell_value)
end

-- Rows above which a header-click sort is shown as "Sorting..." for one
-- frame and run on the next (SQLite: ~0.5 s for 230k rows).
M.SORT_DEFER_ROWS = 30000
function M:sort_is_slow()
  if self.engine == 'sqlite' then return false end
  return self:result_count() >= M.SORT_DEFER_ROWS
end

function M:result_work_status()
  return self.engine == 'sqlite' and self.sqlite and self.sqlite.result_work_status or nil
end

function M:cancel_result_work()
  return self.engine == 'sqlite' and self.sqlite and sqlite_engine().cancel_results(self) or false
end

function M:after_result_publish(callback)
  local job = self.sqlite and self.sqlite.result_job
  if not job then callback(); return end
  job.on_publish = job.on_publish or {}
  job.on_publish[#job.on_publish + 1] = callback
end

function M:open_scope(scope, options)
  options = options or {}
  if scope == 'folder' and (not options.path or options.path == '') then return nil, 'Missing folder path' end
  local items = {}
  local c = self._sound_character
  local view = c and c.view and self.results == c.view.proxy and c.view
  local is_results = scope == 'results' or scope == 'matched' or scope == 'displayed'
  if not is_results and scope ~= 'library' and scope ~= 'folder' then return nil, 'Unknown catalog scope' end
  if self.engine == 'sqlite' and self.sqlite and (not is_results or sqlite_results(self) or view) then
    return sqlite_engine().open_scope(self, scope, options)
  end
  local matched = scope == 'results' or scope == 'matched'
  local source = matched and (view and view.full_ids or self.base_items)
    or scope == 'displayed' and self.results or (self.index and self.index.items)
  for _, value in ipairs(source or {}) do
    local item = matched and view and self:get_item(value) or value
    if type(item) == 'table' and item.id and (not options.members_only or not item.project_virtual)
        and (scope ~= 'folder' or path_is_inside(item.path, options.path)) then
      items[#items + 1] = item
    end
  end
  return { scope = scope, total = #items, at = 1, close = function() end,
    rewind = function(reader) reader.at = 1; return true end,
    read = function(reader, n)
      local rows = {}
      for i = reader.at, math.min(reader.at + n - 1, #items) do rows[#rows + 1] = items[i] end
      reader.at = reader.at + #rows
      return rows, reader.at > #items
    end }
end

-- true when refresh() will scan the whole SQLite catalog (no FTS term).
function M:refresh_is_slow()
  if self.engine == 'sqlite' and self.sqlite then return sqlite_engine().refresh_is_slow(self) end
  return false
end

-- Light rows { id, path, filename } for whole-library or whole-result tools.
-- scope: 'library' (default) | 'results'
function M:light_items(scope)
  local c=self._sound_character
  if scope=='results' and c and c.view and self.results==c.view.proxy then
    local out={}
    for first=1,#c.view.ids,128 do
      local ids={};for i=first,math.min(#c.view.ids,first+127) do ids[#ids+1]=c.view.ids[i] end
      local rows,err=c:light(ids);if not rows then return nil,err end
      for _,id in ipairs(ids) do
        local it=rows[id]
        if it then
          out[#out+1]={id=id,path=it.path,filename=basename(it.path),light=true,
            technical={duration_seconds=it.duration,sample_rate=it.sample_rate,channels=it.channels}}
        end
      end
    end
    return out
  end
  if self.engine == 'sqlite' and self.sqlite and (scope ~= 'results' or sqlite_results(self)) then
    return sqlite_engine().light_items(self, scope)
  end
  local source = scope == 'results' and (self.results or {}) or (self.index and self.index.items or {})
  local out = {}
  for i, item in ipairs(source) do out[i] = item end
  return out
end

-- Library items whose filename equals name (case-insensitive).
function M:find_by_filename(name)
  if self.engine == 'sqlite' and self.sqlite then return sqlite_engine().find_by_filename(self, name) end
  local out, target = {}, tostring(name or ''):lower()
  for _, item in ipairs(self.index and self.index.items or {}) do
    if tostring(item.filename or ''):lower() == target then out[#out + 1] = item end
  end
  return out
end

function M:engine_tick(state)
  if self.engine == 'sqlite' and self.sqlite then sqlite_engine().tick(self, state) end
end

-- SQLite engine: true while catalog changes are not yet saved to the
-- .ReaperFileList (FileList-writing jobs must wait). Always false for FileList.
function M:engine_busy()
  if self.engine == 'sqlite' and self.sqlite then return sqlite_engine().busy(self) end
  return false
end

function M:_get_item_filelist(id)
  local index=self.index
  if not id or not index or not index.items then return nil end
  -- Indexer assigns item.id = its exact 1-based array position. This lookup
  -- runs for EVERY Inspector + Waveform frame; a linear scan was O(DB size)
  -- per frame and repeated on every Up/Down/PageUp/PageDown key press.
  if type(id)=='number' and id<0 then
    if self.unreal_items_by_id and self.unreal_items_by_id[id] then return self.unreal_items_by_id[id] end
    return self.project_items_by_id and self.project_items_by_id[id] or nil
  end
  local direct=type(id)=='number' and index.items[id] or nil
  if direct and direct.id==id then return direct end
  -- Defensive compatibility with non-numeric IDs supplied by test/import
  -- indices; only the exceptional path needs a cached linear lookup.
  if self._fallback_lookup_index~=index then
    self._fallback_lookup_index=index
    self._fallback_lookup={}
  end
  if self._fallback_lookup[id] then return self._fallback_lookup[id] end
  for _,item in ipairs(index.items) do
    if item.id==id then
      self._fallback_lookup[id]=item
      return item
    end
  end
  return nil
end

function M:set_query_from_metadata(value)
  self.search_active = true
  local query = quote_phrase(value)
  local results, err = self:refresh(query)
  if results then return query end
  return nil, err
end

local function sort_folder_nodes(nodes)
  table.sort(nodes, function(a, b)
    local an = normalize_path(a.path)
    local bn = normalize_path(b.path)
    if an == bn then return tostring(a.path) < tostring(b.path) end
    return an < bn
  end)
  return nodes
end

-- Show a user's MediaDB folder roots instead of the OS drive hierarchy.
-- PATH records are authored by Media Explorer; the index's drive ancestors
-- are implementation details and should not consume sidebar width.
function M:refresh_folder_directory()
  if self.engine == 'sqlite' and self.sqlite and self.sqlite.library_ids then
    return sqlite_engine().refresh_folder_directory(self)
  end
  local parsed={}
  for _,db in ipairs(self.loaded_databases or {}) do
    local result,err=Parser.parse_file(db.path)
    if not result then return nil,err end
    result.source_database=db
    parsed[#parsed+1]=result
  end
  if #parsed==0 then return nil,'No loaded databases to refresh' end
  self.folder_directory_tree=FolderTree.build(parsed)
  self.folder_directory_parsed=parsed
  self.folder_directory_items={}
  for _,db in ipairs(parsed) do
    for _,item in ipairs(db.items or {}) do
      self.folder_directory_items[#self.folder_directory_items+1]=item
    end
  end
  self.folder_roots_cache=nil
  self.folder_nodes_cache=nil
  return true
end

-- Refresh mid-scan if an external Media Explorer scan changes DB file sizes.
-- The complete refresh always runs after a scan successfully commits.
function M:maybe_refresh_folder_directory(force)
  local now=reaper and type(reaper.time_precise)=='function' and reaper.time_precise() or os.clock()
  if not force and now-(self._folder_check_at or -1e9)<1.5 then return false end
  self._folder_check_at=now
  local fingerprint={}
  for _,db in ipairs(self.loaded_databases or {}) do
    local file=io.open(db.path,'rb')
    if file then
      fingerprint[#fingerprint+1]=db.path..':'..tostring(file:seek('end') or 0)
      file:close()
    end
  end
  local signature=table.concat(fingerprint,'|')
  if not force and signature==self._folder_db_signature then return false end
  local ok,err=self:refresh_folder_directory()
  if ok then self._folder_db_signature=signature end
  return ok,err
end

function M:get_folder_roots()
  if self.folder_roots_cache then return self.folder_roots_cache end
  local tree = self.folder_directory_tree or (self.index and self.index.directory_tree) or {}
  local by_path = tree.by_path or {}
  local by_normalized = {}
  for key, node in pairs(by_path) do by_normalized[Indexer.normalize_path(key, true)] = node end
  local roots, seen = {}, {}
  local function add(node)
    if node and not seen[normalize_path(node.path)] then
      seen[normalize_path(node.path)] = true
      roots[#roots + 1] = node
    end
  end
  local function get_node(path)
    local key = Indexer.normalize_path(path, true)
    return by_normalized[key] or by_normalized[key:gsub("\\+$", "")]
  end
  for _, db in ipairs(self.folder_directory_parsed or self.parsed_databases or {}) do
    for _, folder in ipairs(db.paths or {}) do
      add(get_node(folder))
    end
  end
  -- Some DBs have no PATH row. Strip unhelpful one-child chains until a
  -- meaningful branch/folder; keep all source files represented.
  if #roots == 0 then
    for _, root in ipairs(tree.roots or {}) do
      local node = root
      while #node.children == 1 and (tonumber(node.file_count) or 0) == 0 do
        node = node.children[1]
      end
      add(node)
    end
  end
  -- A DB PATH can describe a subset. Include uncovered file folders as well.
  for _, item in ipairs(self.folder_directory_items or (self.index and self.index.items) or {}) do
    if not has_folder_ancestor(item.path, seen) then
      local folder = tostring(item.path or ""):match("^(.*)[/\\][^/\\]+$")
      local node = folder and get_node(folder)
      if node then add(node) end
    end
  end
  -- Avoid duplicate descendant top-level trees when PATH roots overlap.
  table.sort(roots, function(a,b) return #a.path < #b.path end)
  local trimmed, included = {}, {}
  for _, node in ipairs(roots) do
    if not has_folder_ancestor(node.path, included) then
      trimmed[#trimmed + 1] = node
      included[normalize_path(node.path)] = true
    end
  end
  sort_folder_nodes(trimmed)
  self.folder_roots_cache = trimmed
  return trimmed
end

function M:get_folder_nodes()
  if self.folder_nodes_cache then return self.folder_nodes_cache end
  local nodes = {}
  local tree = self.folder_directory_tree or (self.index and self.index.directory_tree)
  for _, node in pairs(tree and tree.by_path or {}) do
    nodes[#nodes + 1] = node
  end
  sort_folder_nodes(nodes)
  self.folder_nodes_cache = nodes
  return nodes
end

function M:get_summary()
  return {
    database = self:get_database_label(),
    database_count = #self.loaded_databases,
    item_count = self.index and self.index.stats.item_count or 0,
    result_count = self.total_count or 0,
    search_ms = self.search_elapsed_ms or 0,
    metadata_filter = self.metadata_filter,
    selected = self:get_selected_item(),
    status = self.status,
    error = self.last_error,
  }
end


function M:get_columns(visible_only)
  return ColumnConfig.get_columns(self.column_config, visible_only)
end

function M:get_column_table_id()
  local config = self.column_config or {}
  local id = tostring(config.table_settings_id or "")
  if id == "" then
    -- v2.5 compatibility: reuse the table ID that was derived from the
    -- persisted legacy generation value before this field was introduced.
    local generation = math.max(0, math.floor(tonumber(config.layout_generation) or 0))
    id = "media_results_layout_" .. tostring(generation)
    config.table_settings_id = id
  end
  return id
end

-- Called after drawing the native table header. ReaImGui persists native
-- resize/reorder/hide state by table ID; this mirrors user hide/show changes
-- into columns_config.lua so Column Manager and the table stay consistent.
function M:sync_column_visibility(visibility_by_id)
  if not self.column_config then return false end
  local changed = ColumnConfig.sync_visibility(self.column_config, visibility_by_id)
  if not changed then return false end
  local saved, save_error = self:save_column_config()
  if not saved then return nil, save_error end
  return true
end

function M:save_column_config()
  if not self.column_config_path then
    return true -- in-memory mode is used by isolated model tests
  end
  local ok, err = ColumnConfig.save(self.column_config_path, self.column_config)
  if not ok then
    self.last_error = err
    return nil, err
  end
  return true
end

function M:rebuild_search_index()
  if self.engine == 'sqlite' and self.sqlite and self.sqlite.library_ids then
    return sqlite_engine().rebuild_search_index(self)
  end
  if not self.parsed_databases or #self.parsed_databases == 0 then
    return nil, "No parsed database is available for rebuilding the search index"
  end

  local previous_selected = self:get_selected_item()
  local previous_path = previous_selected and previous_selected.path
  local search_columns = ColumnConfig.search_columns(self.column_config)
  local index, index_error = Indexer.build(self.parsed_databases, {
    search_columns = search_columns,
    on_checkpoint=self._reload_checkpoint,
  })
  if not index then return nil, index_error end

  self.index = index
  self.folder_nodes_cache = nil
  self.folder_roots_cache = nil

  self.selected_item_id = nil
  if previous_path then
    local path_key = Indexer.normalize_path(previous_path)
    local replacement = index.path_to_item[path_key]
    if replacement then self.selected_item_id = replacement.id end
  end
  return self:refresh()
end

-- Changing a fallback priority affects only derived RAM data. No disk rescans,
-- WAV writes or .ReaperFileList changes are performed here.
function M:apply_unified_preferences()
  MetadataGroups.configure(self.column_config)
  if self.engine == 'sqlite' and self.sqlite and self.sqlite.library_ids then
    return sqlite_engine().apply_unified_preferences(self)
  end
  if self.index and self.index.items then
    for _,item in ipairs(self.index.items) do
      item.unified=MetadataGroups.precompute(item)
    end
    local result,err=self:refresh()
    -- A preference change alters cached Unified values: asynchronously replace the
    -- cold snapshot as well, instead of accepting stale values on next launch.
    if result and self.options and self.options.script_dir and self.parsed_databases then
      local private=require('storage.user_data').prepare(self.options.script_dir)
      self._cold_snapshot_pending={path=ColdSnapshot.path(private.dir),
        selected=self.loaded_databases,search_columns=ColumnConfig.search_columns(self.column_config),
        script_dir=self.options.script_dir,unified=self.column_config.unified,
        root={parsed_databases=self.parsed_databases,index=self.index}}
    end
    return result,err
  end
  return true
end
function M:create_unified_group(label,source,key)
  local group,err=ColumnConfig.add_unified_group(self.column_config,label,source,key)
  if not group then return nil,err end
  MetadataGroups.configure(self.column_config)
  local saved,why=self:save_column_config()
  if not saved then
    ColumnConfig.remove(self.column_config,'unified:'..group)
    MetadataGroups.configure(self.column_config)
    return nil,why
  end
  self.column_layout_revision=(self.column_layout_revision or 0)+1
  -- An empty group has no new raw fields to index, so there is no reason to
  -- rebuild the entire search blob. Keep creation of empty user groups fast.
  if source and self.parsed_databases and #self.parsed_databases>0 then
    local result,reason=self:rebuild_search_index()
    if not result then return nil,reason end
  end
  local ok,refresh_error=self:apply_unified_preferences()
  if not ok then return nil,refresh_error end
  return group
end

function M:set_unified_fallback(group,enabled)
  local ok,err=ColumnConfig.set_fallback(self.column_config,group,enabled)
  if not ok then return nil,err end
  local saved,why=self:save_column_config()
  if not saved then return nil,why end
  return self:apply_unified_preferences()
end
function M:move_unified_source(group,index,delta)
  local ok,err=ColumnConfig.move_source(self.column_config,group,index,delta)
  if not ok then return nil,err end
  local saved,why=self:save_column_config()
  if not saved then return nil,why end
  return self:apply_unified_preferences()
end

-- Persist one drag/drop reorder, then refresh derived Unified/Facet caches
-- once. Source order is preference-only: this never edits WAV/MediaDB files.
function M:reorder_unified_source(group,from_index,to_index)
  local ok,err=ColumnConfig.reorder_source(self.column_config,group,from_index,to_index)
  if not ok then return nil,err end
  if from_index==to_index then return true end
  local saved,why=self:save_column_config()
  if not saved then return nil,why end
  return self:apply_unified_preferences()
end

-- Unified source changes are local preferences, not edits to the WAV/DB.
-- Rebuild the in-memory index so the global search blob also includes newly
-- assigned searchable sources; no filesystem rescan takes place.
function M:add_unified_source(group,source,key)
  local before={}
  local entry=self.column_config.unified and self.column_config.unified[group]
  if not entry then return nil,'Unknown Unified group' end
  for i,v in ipairs(entry.sources) do before[i]={source=v.source,key=v.key} end
  local ok,err=ColumnConfig.add_unified_source(self.column_config,group,source,key)
  if not ok then return nil,err end
  local saved,why=self:save_column_config()
  if not saved then entry.sources=before;return nil,why end
  if self.parsed_databases and #self.parsed_databases>0 then
    local result,reason=self:rebuild_search_index()
    if not result then return nil,reason end
  end
  return self:apply_unified_preferences()
end
function M:remove_unified_source(group,index)
  local entry=self.column_config.unified and self.column_config.unified[group]
  if not entry then return nil,'Unknown Unified group' end
  local before={}
  for i,v in ipairs(entry.sources) do before[i]={source=v.source,key=v.key} end
  local ok,err=ColumnConfig.remove_unified_source(self.column_config,group,index)
  if not ok then return nil,err end
  local saved,why=self:save_column_config()
  if not saved then entry.sources=before;return nil,why end
  if self.parsed_databases and #self.parsed_databases>0 then
    local result,reason=self:rebuild_search_index()
    if not result then return nil,reason end
  end
  return self:apply_unified_preferences()
end

function M:update_column(id, changes)
  local column, update_error = ColumnConfig.update(self.column_config, id, changes)
  if not column then return nil, update_error end
  local saved, save_error = self:save_column_config()
  if not saved then return nil, save_error end

  if changes and (changes.width ~= nil or changes.visible ~= nil) then
    self.column_layout_revision = (self.column_layout_revision or 0) + 1
  end
  if changes and changes.searchable ~= nil then
    local results, rebuild_error = self:rebuild_search_index()
    if not results then return nil, rebuild_error end
  end
  return column
end

function M:move_column(id, delta)
  local moved, move_error = ColumnConfig.move(self.column_config, id, delta)
  if not moved then return nil, move_error end
  local saved, save_error = self:save_column_config()
  if not saved then return nil, save_error end
  self.column_layout_revision = (self.column_layout_revision or 0) + 1
  return true
end

local function ini_registration_paths(options)
  local dir=options.script_dir:gsub('[/\\]+$','')..'/user_data/'
  return options.ini_queue_path or (dir..'pending_reaper_ini_columns.lua'),
    options.ini_apply_script_path or (dir..'Apply_REAPER_INI_Column_Changes.ps1')
end

function M:add_column(source, key, label, width, searchable, register_in_reaper)
  local column, add_error = ColumnConfig.add(self.column_config, source, key, label, width, searchable)
  if not column then return nil, add_error end

  local saved, save_error = self:save_column_config()
  if not saved then
    ColumnConfig.remove(self.column_config, column.id)
    return nil, save_error
  end

  local registration_info
  local registration_warning
  if source == "user" and register_in_reaper then
    local script_dir = self.options and self.options.script_dir
    if not (self.discovery and self.discovery.ini_path) then
      registration_warning = "Column added locally, but the active REAPER.ini path is unavailable."
    elseif not script_dir or script_dir == "" then
      registration_warning = "Column added locally. Set script_dir to prepare the external REAPER.ini apply script."
    else
      local queue_path, apply_script_path = ini_registration_paths(self.options)
      local info, registration_error = ReaperIniWriter.queue_user_column(
        self.discovery.ini_path, queue_path, apply_script_path, key, label, 1)
      if not info then
        registration_warning = "Column added locally, but INI registration could not be prepared: " .. tostring(registration_error)
      else
        registration_info = info
        if info.registered then
          column.ini_index = info.index
          column.ini_flags = info.flags or 1
          column.ini_registered = true
          self.custom_columns[#self.custom_columns + 1] = {
            index = info.index, key = info.key or key,
            description = info.description or label, flags = info.flags or 1,
          }
        else
          column.pending_ini = true
        end
        local resaved, resave_error = self:save_column_config()
        if not resaved then
          registration_warning = "Column was added, but its registration status could not be saved: " .. tostring(resave_error)
        end
      end
    end
  end

  self.column_layout_revision = (self.column_layout_revision or 0) + 1
  local results, rebuild_error = self:rebuild_search_index()
  if not results then
    return column, "Column was added, but the search index could not be rebuilt: " .. tostring(rebuild_error), registration_info
  end
  return column, registration_warning, registration_info
end

function M:register_column_in_ini(id)
  local column = ColumnConfig.find(self.column_config, id)
  if not column then return nil, "Unknown column: " .. tostring(id) end
  if column.source ~= "user" then return nil, "Only USER metadata columns can be registered in REAPER.ini" end
  if column.ini_index ~= nil then return { added = false, registered = true, index = column.ini_index } end
  if not (self.discovery and self.discovery.ini_path) then return nil, "REAPER.ini path is unavailable" end
  local script_dir = self.options and self.options.script_dir
  if not script_dir or script_dir == "" then return nil, "Project script directory is unavailable" end

  local queue_path, apply_script_path = ini_registration_paths(self.options)
  local info, err = ReaperIniWriter.queue_user_column(
    self.discovery.ini_path, queue_path, apply_script_path, column.key, column.label, 1)
  if not info then return nil, err end

  for _, target in ipairs(self.column_config.columns) do
    if target.id == id then
      if info.registered then
        target.ini_index = info.index
        target.ini_flags = info.flags or 1
        target.ini_registered = true
        target.pending_ini = nil
      else
        target.pending_ini = true
      end
      break
    end
  end
  if info.registered then
    self.custom_columns[#self.custom_columns + 1] = {
      index = info.index, key = column.key, description = column.label, flags = info.flags or 1,
    }
  end
  local saved, save_error = self:save_column_config()
  if not saved then return info, "Registration status was prepared, but local column config could not be saved: " .. tostring(save_error) end
  return info
end

function M:remove_column(id)
  local removed, remove_error = ColumnConfig.remove(self.column_config, id)
  if not removed then return nil, remove_error end
  local saved, save_error = self:save_column_config()
  if not saved then return nil, save_error end
  self.column_layout_revision = (self.column_layout_revision or 0) + 1
  MetadataGroups.configure(self.column_config)
  if not self.parsed_databases or #self.parsed_databases==0 then return removed end
  local results, rebuild_error = self:rebuild_search_index()
  if not results then return removed, rebuild_error end
  return removed, "Removed from the browser only. The existing REAPER.ini user-column registration was preserved."
end

M.quote_phrase = quote_phrase
M.path_is_inside = path_is_inside
return M
