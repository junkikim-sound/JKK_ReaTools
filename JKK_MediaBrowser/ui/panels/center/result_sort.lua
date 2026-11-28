-- @noindex
-- Strict, stable, deterministic result sorting.  Never mutate the source index.
local M = {}
local function number_of(item, column)
  local tech = item.technical or {}
  local ids = { duration = "duration_seconds", sample_rate = "sample_rate",
    channels = "channels", bit_depth = "bit_depth" }
  return ids[column.id] and tonumber(tech[ids[column.id]]) or nil
end

function M.sort(items, column, descending, cell_value)
  if type(items) ~= "table" or type(column) ~= "table" or type(cell_value) ~= "function" then return false end
  local decorated = {}
  for i, item in ipairs(items) do
    local value = cell_value(item, column)
    local text = tostring(value or ""):lower()
    local number = number_of(item, column)
    if number == nil and (column.source == "user" or column.source == "data") then
      number = tonumber(text)
    end
    -- NaN is not orderable. Filter it out rather than breaking Lua table.sort.
    if number ~= nil and number ~= number then number = nil end
    decorated[i] = { item = item, index = i, text = text, number = number }
  end
  local numeric_mode = column.id == "duration" or column.id == "sample_rate"
    or column.id == "channels" or column.id == "bit_depth"
  if not numeric_mode and (column.source == "user" or column.source == "data") then
    local present = false
    numeric_mode = true
    for _, value in ipairs(decorated) do
      if value.text ~= "" then
        present = true
        if value.number == nil then numeric_mode = false; break end
      end
    end
    numeric_mode = numeric_mode and present
  end
  table.sort(decorated, function(a, b)
    if numeric_mode then
      if a.number == nil and b.number ~= nil then return false end
      if a.number ~= nil and b.number == nil then return true end
      if a.number ~= nil and b.number ~= nil and a.number ~= b.number then
        if descending then return a.number > b.number end
        return a.number < b.number
      end
    elseif a.text ~= b.text then
      if descending then return a.text > b.text end
      return a.text < b.text
    end
    return a.index < b.index
  end)
  for i, entry in ipairs(decorated) do items[i] = entry.item end
  return true
end
return M
