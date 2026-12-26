-- JSON exports. A chart becomes nodes and links, with links pointing at positions
-- in the node list the way D3, Plotly and ECharts expect. Other views become rows
-- keyed by column. Numbers match the CSV files.
local Csv = require("scripts.export_csv")

local Json = {}

local VERSION = 1
local NODE_FIELDS = { "index", "id", "kind", "name", "color", "column", "rate", "unit", "produced", "consumed",
  "other_sources", "other_uses", "group_name" }
local LINK_FIELDS = { "source", "target", "source_id", "target_id", "source_name", "target_name", "rate", "unit", "kind", "recipes" }
local LINK_COLUMNS = { source_id = "from_id", target_id = "to_id", source_name = "from_name", target_name = "to_name" }

-- One object per line keeps large files easy to read and compare.
local function list(items) return #items == 0 and "[]" or "[\n" .. table.concat(items, ",\n") .. "\n]" end

local function recipe_names(joined)
  local names = {}
  for name in (joined or ""):gmatch("[^;]+") do names[#names + 1] = name end
  return names
end

function Json.encode(data, translated)
  local quoted = {}
  local scalar
  function scalar(value)
    if value == nil then return "null" end
    if type(value) == "table" then
      local parts = {}
      for i, name in ipairs(value) do parts[i] = scalar(name) end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    if type(value) == "boolean" then return value and "true" or "false" end
    if type(value) == "number" then
      local text = Csv.number(value)
      return text ~= "" and text or "null"
    end
    -- The engine escapes text. Wrapping it in a list makes it a valid argument.
    if not quoted[value] then quoted[value] = helpers.table_to_json({ value }):sub(2, -2) end
    return quoted[value]
  end
  local function object(fields, read)
    local parts = {}
    for i, field in ipairs(fields) do parts[i] = scalar(field) .. ":" .. scalar(read(field)) end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  local function row_object(fields, row, columns)
    return object(fields, function(field) return Csv.value(data, row, columns and columns[field] or field, translated) end)
  end

  local first = data.rows[1]
  local meta = { view = data.view, subject = data.subject, surface_id = data.surface or nil,
    surface_name = data.surface and Csv.value(data, first, "surface_name", translated) or nil,
    period_seconds = data.period_seconds, recorded_seconds = data.recorded_seconds, basis = data.basis or first.basis or "measured", tick = data.tick }
  local meta_fields = { "view", "subject", "surface_id", "surface_name", "period_seconds", "recorded_seconds", "basis", "tick" }
  if data.watermark ~= nil then
    meta.generator, meta.mod_author = "Production Flow", "TTLouis"
    meta_fields[#meta_fields + 1] = "generator"
    meta_fields[#meta_fields + 1] = "mod_author"
    if data.watermark ~= "" then
      meta.watermark = data.watermark
      meta_fields[#meta_fields + 1] = "watermark"
    end
  end
  local parts = { scalar("format") .. ":" .. scalar(data.graph and "production-flow-graph" or "production-flow-table"),
    scalar("version") .. ":" .. scalar(VERSION),
    scalar("meta") .. ":" .. object(meta_fields, function(field) return meta[field] end) }
  if data.graph then
    local nodes, links = {}, {}
    for _, row in ipairs(data.rows) do
      if row.record == "node" then nodes[#nodes + 1] = row_object(NODE_FIELDS, row)
      else
        links[#links + 1] = object(LINK_FIELDS, function(field)
          if field == "recipes" then return recipe_names(row.recipes) end
          if field == "kind" then return row.record == "return" and "return" or "forward" end
          return Csv.value(data, row, LINK_COLUMNS[field] or field, translated)
        end)
      end
    end
    parts[#parts + 1] = scalar("nodes") .. ":" .. list(nodes)
    parts[#parts + 1] = scalar("links") .. ":" .. list(links)
  else
    local columns, rows = {}, {}
    for i, column in ipairs(data.columns) do columns[i] = scalar(column) end
    for i, row in ipairs(data.rows) do rows[i] = row_object(data.columns, row) end
    parts[#parts + 1] = scalar("columns") .. ":[" .. table.concat(columns, ",") .. "]"
    parts[#parts + 1] = scalar("rows") .. ":" .. list(rows)
  end
  return "{\n" .. table.concat(parts, ",\n") .. "\n}\n"
end

return Json
