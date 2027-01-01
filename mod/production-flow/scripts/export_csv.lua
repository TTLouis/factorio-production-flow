-- Tables of the data behind each view, and their comma-separated form (RFC 4180).
-- Column names and codes are identifiers, the same in every language; only the
-- *_name columns are translated for the player who exports. export_json.lua and
-- export_sankeymatic.lua write the same tables in their own formats.
local Loc = require("scripts.locale")
local ForceScope = require("scripts.force_scope")
local Balance = require("scripts.balance")
local BalanceUI = require("scripts.balance_ui")
local CellsUI = require("scripts.cells_ui")
local History = require("scripts.history")
local SK = require("scripts.sankey_ui")
local Gr = require("scripts.groups")
local Su = require("scripts.surfaces")
local Sampler = require("scripts.sampler")
local Transfers = require("scripts.transfers")
local TransportFlows = require("scripts.transport_flows")
local SETransfers = require("scripts.se_transfer_data")
local Rail = require("scripts.cell_rail")
local RailUI = require("scripts.cell_rail_ui")
local Flow = require("scripts.cell_flow")
local PowerFlow = require("scripts.cell_power_flow")
local palette = require("shared.palette")

local Csv = {}

---------------------------------------------------------------------------
-- writer
---------------------------------------------------------------------------
-- Six decimals, without trailing zeros. Empty for a value that is not a number.
function Csv.number(value)
  if value ~= value or value == math.huge or value == -math.huge then return "" end
  if value == math.floor(value) and math.abs(value) < 1e15 then return string.format("%.0f", value) end
  local text = string.format("%.6f", value):gsub("0+$", ""):gsub("%.$", "")
  return text == "-0" and "0" or text
end

-- Spreadsheets run text that starts like a formula. Prefix such text (a train
-- stop, cell or platform name can be anything) so it stays text.
function Csv.field(value)
  if value == nil then return "" end
  if type(value) == "boolean" then return value and "1" or "0" end
  if type(value) == "number" then return Csv.number(value) end
  if value:find("^[=+%-@\t\r]") then value = "'" .. value end
  if value:find('[",\r\n]') then value = '"' .. value:gsub('"', '""') .. '"' end
  return value
end

-- Icons and colours are markup, not part of a name. "[Mod]" is.
function Csv.plain(text)
  return (text:gsub("%[[%a%-]+=[^%]]*%]", ""):gsub("%[[/%.][%a%-]+%]", ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function text_of(value)
  return type(value) == "table" and value.name ~= nil
end

-- Name cells are {name=LocalisedString, id=fallback}. List each distinct one once.
function Csv.strings(data)
  local strings, index, ids = {}, {}, {}
  for _, row in ipairs(data.rows) do
    for i = 1, #data.columns do
      local cell = row[data.columns[i]]
      if text_of(cell) then
        local key = type(cell.name) == "table" and cell.id or nil
        if key and not index[key] then
          strings[#strings + 1] = cell.name
          index[key], ids[#ids + 1] = #strings, key
        end
      end
    end
  end
  data.string_index = index
  return strings
end

-- The value of one cell, with its name in the player's language.
function Csv.value(data, row, column, translated)
  local cell = row[column]
  if not text_of(cell) then return cell end
  local name = type(cell.name) == "string" and cell.name or translated[data.string_index[cell.id]]
  name = name and Csv.plain(name) or cell.fallback or cell.id
  return name ~= "" and name or cell.id
end

-- The byte-order mark makes spreadsheets read the names as UTF-8.
function Csv.encode(data, translated)
  local lines = { table.concat(data.columns, ",") }
  for _, row in ipairs(data.rows) do
    local fields = {}
    for i, column in ipairs(data.columns) do
      fields[i] = Csv.field(Csv.value(data, row, column, translated))
    end
    lines[#lines + 1] = table.concat(fields, ",")
  end
  return "\239\187\191" .. table.concat(lines, "\r\n") .. "\r\n"
end

---------------------------------------------------------------------------
-- shared cells
---------------------------------------------------------------------------
local function named(id, name) return { id = id, name = name } end

-- Many mods never translate their subgroups; the plain name stands in.
local function group_cell(id, group)
  return { id = Loc.join("group/", tostring(id)), name = group.localised_name or group.name,
    fallback = type(group.name) == "string" and group.name or nil }
end

local function key_parts(key) return key:match("^([%a%-]+)/(.+)$") end

local function prototype_name(kind, id)
  local prototype = prototypes[kind] and prototypes[kind][id]
  return named(Loc.join(kind, "/", id), prototype and prototype.localised_name or id)
end

local function rate_unit(fluid) return fluid and "fluid_per_second" or "items_per_second" end

local function surface_cell(sidx)
  local surface = game.surfaces[sidx]
  return named(Loc.join("surface/", tostring(sidx)), Su.localised(surface))
end

local function period_of(us) return us.period or Sampler.DEFAULT_PERIOD end

local function table_of(...) return { columns = { ... }, rows = {} } end

-- Period columns repeat on every row, so rows from several files can be combined.
local function finish(data, us, recorded, surface)
  local tail = { surface ~= false and "surface_name" or nil }
  tail[#tail + 1] = "period_seconds"
  tail[#tail + 1] = "recorded_seconds"
  for _, column in ipairs(tail) do data.columns[#data.columns + 1] = column end
  local where = surface ~= false and surface_cell(us.sidx) or nil
  for _, row in ipairs(data.rows) do
    row.surface_name, row.period_seconds, row.recorded_seconds = where, period_of(us), recorded
  end
  data.surface, data.period_seconds, data.recorded_seconds = where and us.sidx, period_of(us), recorded
  return data
end

---------------------------------------------------------------------------
-- graphs: nodes first, then links and return lines
---------------------------------------------------------------------------
local function is_fluid(n) return n.kind == "fluid" or n.flow_kind == "fluid" end

local function node_id(n)
  if n.mining or n.transport or n.kind == "group" or n.kind == "folded" then return n.key end
  local key = SK.chart.base_key(n.key)
  return n.is_cell and (key:gsub("^recipe/cell%-", "cell/")) or key
end

local function hex(color)
  local rgb = palette.rgb(color)
  return string.format("#%02x%02x%02x", rgb[1], rgb[2], rgb[3])
end

local function recipe_list(link)
  local seen, names = {}, {}
  for _, detail in ipairs(link.details or { link }) do
    local recipe = detail.recipe and detail.recipe:gsub("^recipe/", "")
    if recipe and not seen[recipe] then
      seen[recipe] = true
      names[#names + 1] = recipe
    end
  end
  table.sort(names)
  return table.concat(names, ";")
end

-- Rows also carry what other formats need beside the columns: a node's index and
-- colour, and the indexes and colour of a link. Every node keeps its own index,
-- even when two share a name.
function Csv.graph(L, us)
  local data = table_of("record", "kind", "id", "name", "from_id", "from_name", "to_id", "to_name", "rate", "unit",
    "produced", "consumed", "other_sources", "other_uses", "column", "group_name", "recipes", "basis")
  local chart, nodes = SK.chart, {}
  local function name(n)
    return named(node_id(n), n.is_cell and n.cell_name or chart.name(n))
  end
  for _, col in ipairs(L.cols) do for _, n in ipairs(col) do nodes[#nodes + 1] = n end end
  local index = {}
  for i, n in ipairs(nodes) do
    index[n] = i - 1
    local kind, rate, unit = n.kind, nil, rate_unit(is_fluid(n))
    if n.is_cell then kind, unit = "cell", nil
    elseif n.mining then kind, rate = "mining", n.mining_rate
    elseif n.transport then kind, rate = "transport", n.transport.rate
    elseif n.folded_rate then
      rate = n.folded_rate
      if n.flow_kind == "mixed" then unit = "mixed_per_second" end
    elseif kind == "recipe" then
      local crafts = (L.details and L.details.rates or L.recipe_rates or {})[(chart.base_key(n.key):gsub("^recipe/", ""))]
      rate, unit = crafts and (crafts.cps or crafts.normal), "crafts_per_second"
    else
      rate = n.prod > 0 and n.prod or n.cons
    end
    local material = kind == "item" or kind == "fluid" or kind == "group"
    data.rows[#data.rows + 1] = { record = "node", kind = kind, id = node_id(n), name = name(n), rate = rate,
      unit = rate and unit or nil, produced = material and n.prod or nil, consumed = material and n.cons or nil,
      other_sources = material and n.stub_in or nil, other_uses = material and n.stub_out or nil, column = n.ci,
      group_name = not n.is_cell and n.ginfo and group_cell(n.group, n.ginfo) or nil,
      basis = us.basis, index = i - 1, color = hex(n.is_cell and palette.GREY or n.color or n.ginfo.color) }
  end
  local function flow(record, a, b, rate, fluid, recipes, color)
    data.rows[#data.rows + 1] = { record = record, from_id = node_id(a), from_name = name(a), to_id = node_id(b), to_name = name(b),
      rate = rate, unit = rate and rate_unit(fluid) or nil, recipes = recipes, basis = us.basis,
      source = index[a], target = index[b], color = color and hex(color) }
  end
  for _, l in ipairs(L.links) do
    local material = (l.a.kind == "recipe" or l.a.is_cell) and l.b or l.a
    -- Links run from left to right. Anything else would close a loop.
    flow(l.a.ci < l.b.ci and "link" or "return", l.a, l.b, l.rate, is_fluid(material), recipe_list(l), chart.color(us, l))
    if l.fluid_rate and l.fluid_rate > 0 and l.fluid_rate < l.rate then data.rows[#data.rows].unit = "mixed_per_second" end
  end
  for _, route in ipairs(L.returns or {}) do
    for _, source in ipairs(route.sources) do
      for _, target in ipairs(route.targets) do
        -- A reversing recipe's rate counts its product, any other loop's its source.
        local material = (route.recipe or source.kind == "recipe") and target.node or source
        flow("return", source, target.node, target.rate, is_fluid(material), recipe_list(route))
      end
    end
  end
  data.graph, data.basis, data.color_from = true, us.basis, us.color_mode == "source" and "source" or "target"
  return finish(data, us, us.recorded_seconds)
end

---------------------------------------------------------------------------
-- Balance
---------------------------------------------------------------------------
local WATTS = "W" -- Stable CSV unit code.
local RATE_COLUMNS = { "produced", "consumed", "net" }

function Csv.balance(player, us)
  if us.bal_cell_entries then return Csv.cell_entries(us) end
  local cells = us.bal_cell_capacity == true
  local rows, seconds
  if cells then rows = Balance.cell_rows(us.sidx, us.bal_cell_ports == true, us.period, us.bal_cell_full_speed ~= true)
  else rows, seconds = Balance.rows(us.sidx, us.period) end
  local favourites = BalanceUI.favourites(us).items
  local data = table_of("kind", "id", "name", "group_name", "favourite", "status")
  local rate_columns = data.columns
  for _, column in ipairs(RATE_COLUMNS) do rate_columns[#rate_columns + 1] = column end
  for _, column in ipairs({ "unit", "stock", cells and "stock_capacity" or "stock_change_per_minute" }) do rate_columns[#rate_columns + 1] = column end
  if not cells then rate_columns[#rate_columns + 1] = "seconds_to_empty" end
  for _, column in ipairs({ "producer_utilisation", "consumer_utilisation", "basis" }) do rate_columns[#rate_columns + 1] = column end
  for _, row in ipairs(rows) do
    local kind, id = key_parts(row.key)
    local port = PowerFlow.port(row.key)
    local group = not port and Gr.info(player.index, Gr.of(player.index, row.key))
    data.rows[#data.rows + 1] = { kind = kind, id = id, name = port and named(row.key, port.localised_name) or prototype_name(kind, id),
      group_name = port and named("group/production-flow-electricity", Loc("elec-bal-electricity"))
        or group and group_cell(group.id, group) or nil,
      favourite = favourites[row.key] ~= nil, status = row.activity_status or row.status,
      produced = row.prod, consumed = row.cons, net = row.net, unit = port and WATTS or rate_unit(kind == "fluid"),
      stock = row.stock, stock_capacity = row.stock_max, stock_change_per_minute = row.trend, seconds_to_empty = row.eta,
      producer_utilisation = row.pu, consumer_utilisation = row.cu,
      basis = cells and us.bal_cell_full_speed == true and "full_speed" or "measured" }
  end
  return finish(data, us, seconds)
end

function Csv.cell_entries(us)
  local data = table_of("cell_id", "cell_name", "kind", "id", "name", "status", "produced", "unit", "stock", "stock_capacity",
    "output_utilisation", "input_utilisation", "input_count", "basis")
  for _, row in ipairs(Balance.cell_entries(us.sidx, us.period, us.bal_cell_full_speed ~= true)) do
    local kind, id = key_parts(row.key)
    local port = PowerFlow.port(row.key)
    data.rows[#data.rows + 1] = { cell_id = row.cell_id, cell_name = row.cell_name, kind = kind, id = id,
      name = port and named(row.key, port.localised_name) or prototype_name(kind, id),
      status = row.activity_status, produced = row.prod,
      unit = port and WATTS or row.prod and rate_unit(kind == "fluid") or nil, stock = row.stock, stock_capacity = row.stock_max,
      output_utilisation = row.pu, input_utilisation = row.cu, input_count = row.input_count,
      basis = us.bal_cell_full_speed == true and "full_speed" or "measured" }
  end
  return finish(data, us)
end

-- One row per recorded interval, then the stock readings and estimates.
function Csv.history(us, key, cell, options)
  local h
  if cell then h = History.cell_history(us.period, key, cell, options) else h = History.build(us.sidx, us.period, key) end
  if h.power_only then return end
  local kind, id = key_parts(key)
  local data = table_of("record", "kind", "id", "name", "cell_name", "start_tick", "end_tick", "seconds_ago", "produced", "consumed", "net",
    "unit", "stock", "use_id", "use_rate")
  local now = game.tick
  local function row(record, first, last, values)
    values.record, values.kind, values.id, values.name = record, kind, id, prototype_name(kind, id)
    values.cell_name, values.start_tick, values.end_tick, values.seconds_ago = cell and cell.name or nil, first, last, (now - last) / 60
    values.rate_scope = cell and "crafting_machines" or nil
    data.rows[#data.rows + 1] = values
  end
  local unit = rate_unit(kind == "fluid")
  for _, point in ipairs(h.points) do
    if point.seconds > 0 then
      row("rate", point.start_tick, point.end_tick, { produced = point.made, consumed = point.used, net = point.net, unit = unit })
      local uses = {}
      for use in pairs(point.uses or {}) do uses[#uses + 1] = use end
      table.sort(uses)
      for _, use in ipairs(uses) do
        row("estimated_use", point.start_tick, point.end_tick, { use_id = use, use_rate = point.uses[use], unit = unit })
      end
    end
  end
  local stock = h.stock or {}
  local fallback_incomplete = h.stock_transport_incomplete
  if fallback_incomplete then
    for _, point in ipairs(stock) do
      if not point.measured and point.transport_incomplete ~= nil then
        fallback_incomplete = false
        break
      end
    end
  end
  local has_incomplete_stock
  for _, point in ipairs(stock) do
    local incomplete = not point.measured
      and (point.transport_incomplete or fallback_incomplete) or nil
    has_incomplete_stock = has_incomplete_stock or incomplete
    row(point.measured and "stock_measured" or "stock_estimated", nil, point.tick,
      { stock = point.count, stock_transport_incomplete = incomplete })
  end
  finish(data, cell and { sidx = cell.surface_index, period = us.period } or us, h.seconds)
  if cell then data.columns[#data.columns + 1] = "rate_scope" end
  if has_incomplete_stock then data.columns[#data.columns + 1] = "stock_transport_incomplete" end
  return data
end

---------------------------------------------------------------------------
-- cargo
---------------------------------------------------------------------------
function Csv.platform(player, us)
  local state = us.transfers or {}
  local period = period_of(us)
  local history = state.view == "history"
  local events = history and state.axis == "events"
  local filters = history and state
    or { platform = state.platform, view = "flow", show_all_production = state.show_all_production }
  local result = Transfers.platform_view(ForceScope.view(player), game.tick, period, filters)
  local platform = result.platform and result.platform.name or nil
  local data = table_of("platform_name", "direction", "location_name", "start_tick", "end_tick", "id", "name", "count", "pods")
  if not history then data = table_of("platform_name", "direction", "location_name", "id", "name", "count", "pods") end
  if events then data.columns[#data.columns + 1] = "exchange" end
  local function items(direction, entry, location, interval)
    for _, item in ipairs(entry.items or {}) do
      data.rows[#data.rows + 1] = { platform_name = platform, direction = direction, location_name = location,
        start_tick = interval and interval.start_tick, end_tick = interval and interval.end_tick,
        exchange = events and interval.key or nil,
        id = item.name, name = prototype_name("item", item.name), count = item.count, pods = entry.pods }
    end
  end
  if history then
    for _, interval in ipairs(events and result.exchanges or result.buckets) do
      if not events or not result.exchange or interval.key == result.exchange then
        items("loaded", interval.loaded, nil, interval)
        items("unloaded", interval.unloaded, nil, interval)
      end
    end
  else
    for _, route in ipairs(result.loading) do items("loaded", route, (Transfers.describe(route.endpoint))) end
    if result.made then items("made_aboard", result.made) end
    for _, route in ipairs(result.unloading) do items("unloaded", route, (Transfers.describe(route.endpoint))) end
  end
  return finish(data, us, result.covered_seconds, false)
end

local function endpoint_name(endpoint)
  if not endpoint then return nil end
  local surface = endpoint.surface
  if surface and surface.valid then return named(Loc.join("surface/", tostring(surface.index)), Su.localised(surface)) end
  return endpoint.name or endpoint.zone and endpoint.zone.name or nil
end

function Csv.shipments(result, us)
  local data = table_of("shipment", "method", "direction", "status", "from_name", "to_name", "departure_tick", "arrival_tick",
    "id", "name", "quality", "sent", "received")
  for _, record in ipairs(result.records) do
    -- A side that was never observed stays empty instead of reading as zero.
    local rows, order = {}, {}
    for side, manifest in pairs({ sent = record.sent or {}, received = record.received or {} }) do
      for _, item in ipairs(manifest) do
        local quality = item.quality or "normal"
        local key = Loc.join(item.name, "/", quality)
        local row = rows[key]
        if not row then
          row = { id = item.name, name = prototype_name("item", item.name), quality = quality }
          rows[key], order[#order + 1] = row, key
        end
        row[side] = (row[side] or 0) + item.count
      end
    end
    table.sort(order)
    if #order == 0 then rows[""], order[1] = {}, "" end
    for _, key in ipairs(order) do
      local row = rows[key]
      if record.sent and row.id then row.sent = row.sent or 0 end
      if record.received and row.id then row.received = row.received or 0 end
      row.shipment, row.method, row.direction, row.status = record.key, record.method, record.direction, record.status
      row.from_name, row.to_name = endpoint_name(record.from), endpoint_name(record.to)
      row.departure_tick, row.arrival_tick = record.tick, record.arrival_tick
      data.rows[#data.rows + 1] = row
    end
  end
  return finish(data, us, result.seconds)
end

function Csv.transport_history(player, us)
  local filters = us.transport_history.history or {}
  return Csv.shipments(TransportFlows.history(ForceScope.view(player), game.surfaces[us.sidx], game.tick, period_of(us), {
    material = filters.material, quality = filters.quality, method = filters.method, direction = filters.direction,
    route = filters.route, timing = "either" }), us)
end

function Csv.se_transfers(player, us)
  local state = us.se_logistics or {}
  local filters = { timing = "departure" }
  if state.view == "items" then
    filters = { material = state.material, method = state.method, quality = state.quality ~= "all" and state.quality or nil, timing = "either" }
  elseif state.view == "history" then
    local h = state.history or {}
    filters = { material = h.material, quality = h.quality, method = h.method, route = h.route, direction = h.direction, timing = "either" }
  end
  return Csv.shipments(SETransfers.query(ForceScope.view(player), game.surfaces[us.sidx], game.tick, period_of(us), filters), us)
end

function Csv.trains(us)
  local state, records = us.cells, Flow.records()
  local stops = RailUI.scope(records, Flow.ids(state.sidx, state.scope), state.selected)
  local unit = state.rail and state.rail.filter
  if state.view == "train_history" and unit and stops[unit] then stops = { [unit] = stops[unit] } end
  local data = table_of("stop_id", "stop_name", "train_id", "status", "arrival_tick", "departure_tick", "direction", "kind", "id",
    "name", "quality", "count")
  for _, visit in ipairs((Rail.read_history(stops, math.max(0, game.tick - period_of(us) * 60)))) do
    local function add(direction, item)
      data.rows[#data.rows + 1] = { stop_id = visit.stop, stop_name = Rail.name(stops[visit.stop]), train_id = visit.train,
        status = visit.pending and "in_progress" or "departed", arrival_tick = visit.arrival,
        departure_tick = not visit.pending and visit.tick or nil, direction = direction, kind = item and item.kind, id = item and item.name,
        name = item and prototype_name(item.kind, item.name) or nil, quality = item and item.quality, count = item and item.count }
    end
    local empty = true
    for _, direction in ipairs({ "loaded", "unloaded" }) do
      for _, item in ipairs(visit[direction] or {}) do add(direction, item); empty = false end
    end
    if empty then add() end
  end
  return finish(data, us)
end

return Csv
