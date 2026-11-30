-- @noindex
--[[
JKK Media Browser
Module: database/search/search.lua
version: 1.0.0

Executes query_parser ASTs against indexer output.

Public API:
  local Search = require("database.search.search")
  local result, err = Search.search(index, 'metal impact -reverb', {
      limit = 100,
      offset = 0,
  })

Result:
  {
    query, total_count, items, offset, limit, has_more,
    elapsed_ms, ast
  }

Matching:
  * Unquoted terms use case-insensitive substring matching across search_blob.
  * Quoted phrases match within one indexed search field, so a phrase cannot
    accidentally span the boundary between filename and a metadata value.
  * Empty query returns all indexed items in original database order.
]]

local M = {}
M.VERSION = "1.0.0"

local QueryParser = require("database.search.query_parser")

local function normalize(value)
  if QueryParser and QueryParser.normalize then
    return QueryParser.normalize(value)
  end
  return string.lower(tostring(value or "")):gsub("%s+", " ")
end

local function phrase_matches(item, phrase)
  local values = item.search_values
  if type(values) == "table" then
    for _, value in ipairs(values) do
      if value:find(phrase, 1, true) then return true end
    end
    return false
  end
  local blob = item.search_blob or ""
  return blob:find(phrase, 1, true) ~= nil
end

local function term_matches(item, node)
  local value = normalize(node.value)
  if value == "" then return true end

  if node.phrase then
    return phrase_matches(item, value)
  end

  local blob = item.search_blob or ""
  return blob:find(value, 1, true) ~= nil
end

local function evaluate(item, node)
  if node.type == "all" then
    return true
  elseif node.type == "term" then
    return term_matches(item, node)
  elseif node.type == "not" then
    return not evaluate(item, node.child)
  elseif node.type == "and" then
    return evaluate(item, node.left) and evaluate(item, node.right)
  elseif node.type == "or" then
    return evaluate(item, node.left) or evaluate(item, node.right)
  end
  return false
end

M.matches = function(item, ast)
  if type(item) ~= "table" or type(ast) ~= "table" then return false end
  return evaluate(item, ast)
end

function M.search(index, query, options)
  options = options or {}
  if type(index) ~= "table" or type(index.items) ~= "table" then
    return nil, "Search expects an indexer result with an items array"
  end

  local ast = options.ast
  if ast == nil then
    local parse_error
    ast, parse_error = QueryParser.parse(query or "")
    if not ast then return nil, parse_error end
  elseif type(ast) ~= "table" or type(ast.type) ~= "string" then
    return nil, "options.ast is not a valid query AST"
  end

  local offset = math.max(0, math.floor(tonumber(options.offset) or 0))
  local limit = options.limit
  if limit ~= nil then
    limit = math.max(0, math.floor(tonumber(limit) or 0))
  end

  local clock_start = os.clock()
  local page_items = {}
  local total_count = 0
  local filter_fn = options.filter_fn

  -- A caller with a safe positive-membership filter can supply just the
  -- matching indexed candidates. All normal calls retain full-index search.
  for _, item in ipairs(options.candidate_items or index.items) do
    local matches = evaluate(item, ast)
    if matches and type(filter_fn) == "function" then
      local ok, accepted = pcall(filter_fn, item)
      matches = ok and not not accepted
    end

    if matches then
      total_count = total_count + 1
      local zero_based_position = total_count - 1
      if zero_based_position >= offset and (limit == nil or #page_items < limit) then
        page_items[#page_items + 1] = item
      end
    end
  end

  local elapsed_ms = (os.clock() - clock_start) * 1000
  local has_more = limit ~= nil and (offset + #page_items < total_count) or false

  return {
    query = query or "",
    ast = ast,
    total_count = total_count,
    items = page_items,
    offset = offset,
    limit = limit,
    has_more = has_more,
    elapsed_ms = elapsed_ms,
  }
end

return M
