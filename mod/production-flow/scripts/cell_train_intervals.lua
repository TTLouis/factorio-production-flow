local Rail = require("scripts.cell_rail")
local Suggestions = require("scripts.cell_rail_suggestions")

local Intervals = {}

local Handoff = require("scripts.cell_train_handoff")

function Intervals.rail_rate(cell_rate, other_per_minute)
  if cell_rate then return math.max(0, cell_rate - (other_per_minute or 0) / 60) end
end

function Intervals.required(rail_rate, load)
  if rail_rate == 0 then return 0 end
  if rail_rate and math.abs(rail_rate) < math.huge and load then
    local per_minute = rail_rate * 60
    if per_minute ~= per_minute or per_minute == math.huge or per_minute == -math.huge then return nil end
    local interval = load / per_minute
    if math.abs(interval) < math.huge then return interval end
  end
end

-- Material evidence belongs to a registered station, independently of cell ports.
function Intervals.station_materials(record, from_tick, selected_stop, net, visits, stocks)
  local catalog = {inputs = {}, outputs = {}, by_stop = {}}
  local units, candidates, evidence = {}, {}, {}
  for unit, stop in pairs(record.stops or {}) do
    if not selected_stop or selected_stop == 0 or selected_stop == unit then
      units[unit] = true
      candidates[unit] = Suggestions.materials(Rail.name(stop))
      evidence[unit] = {inputs = {}, outputs = {}}
      local items = stocks and stocks[unit].items or Rail.stock(stop, record.surface_index)
      for _, item in ipairs(items) do
        candidates[unit][item.kind .. "/" .. item.name] = true
      end
    end
  end
  visits = visits or (from_tick and Rail.read_history(units, from_tick)) or {}
  for _, visit in ipairs(visits) do
    local stop = evidence[visit.stop]
    if stop and not visit.pending and visit.tick >= from_tick then
      for _, side in ipairs({"inputs", "outputs"}) do
        local role = record.stops[visit.stop].role
        if role == "both" or role == (side == "inputs" and "import" or "export") then
          for _, item in ipairs(side == "inputs" and visit.unloaded or visit.loaded) do
            local key = item.kind .. "/" .. item.name
            candidates[visit.stop][key], stop[side][key] = true, true
          end
        end
      end
    end
  end
  for unit, keys in pairs(candidates) do
    local role, found = record.stops[unit].role, evidence[unit]
    local entry = {inputs = {}, outputs = {}, directional_unknown = {}}
    catalog.by_stop[unit] = entry
    for key in pairs(keys) do
      local input, output = role == "import", role == "export"
      if role == "both" then
        input, output = found.inputs[key], found.outputs[key]
        local value = net and net[key]
        if type(value) == "number" and ((input and value > 0) or (output and value < 0)) then
          entry.directional_unknown[key] = true
        end
        if not input and not output then
          input, output = value == nil or value == false or value <= 0, value == nil or value == false or value >= 0
        end
      end
      if input then entry.inputs[key], catalog.inputs[key] = true, true end
      if output then entry.outputs[key], catalog.outputs[key] = true, true end
    end
  end
  return catalog
end

function Intervals.for_stop(catalog, unit)
  if not unit or unit == 0 then return catalog end
  local selected = catalog.by_stop[unit] or {inputs = {}, outputs = {}}
  local result = {inputs = {}, outputs = {}, by_stop = {}, bidirectional = {},
    partial = {inputs = {}, outputs = {}}}
  if catalog.by_stop[unit] then result.by_stop[unit] = selected end
  for _, side in ipairs({"inputs", "outputs"}) do
    for key in pairs(selected[side]) do
      result[side][key] = true
      if catalog.inputs[key] and catalog.outputs[key] then result.bidirectional[key] = true end
      for other, entry in pairs(catalog.by_stop) do
        if other ~= unit and entry[side][key] then result.partial[side][key] = true; break end
      end
    end
  end
  return result
end

function Intervals.observations(record, ports, side, from_tick, visits, truncated)
  local incoming = side == "inputs"
  local direction = incoming and "import" or "export"
  local rows, stops = {}, {}
  for key in pairs(ports[side]) do rows[key] = {moved = 0} end
  for unit, stop in pairs(record.stops or {}) do
    if (stop.role == direction or stop.role == "both") and (not ports.by_stop or ports.by_stop[unit]) then stops[unit] = true end
  end
  if not visits then
    visits, truncated = {}, false
    if from_tick then visits, truncated = Rail.read_history(stops, from_tick) end
  end
  if not truncated then
    for _, visit in ipairs(visits) do
      local arrival = visit.arrival or visit.tick
      if stops[visit.stop] and not visit.pending and visit.tick >= from_tick then
        local attributed = {}
        for _, entry in ipairs(incoming and visit.unloaded or visit.loaded) do
          local key = entry.kind .. "/" .. entry.name
          local row = rows[key]
          local matched = not ports.by_stop or (ports.by_stop[visit.stop] and ports.by_stop[visit.stop][side][key])
          if row and matched then row.moved = row.moved + (entry.count or 0) end
          if row and matched and arrival >= from_tick and not attributed[key] then
            attributed[key] = true
            row.visits = (row.visits or 0) + 1
            row.first = math.min(row.first or arrival, arrival)
            row.last = math.max(row.last or arrival, arrival)
          end
        end
      end
    end
  end
  for _, row in pairs(rows) do
    if truncated then row.moved = nil end
    if row.visits and row.visits > 1 then row.observed = (row.last - row.first) / (3600 * (row.visits - 1)) end
  end
  return rows
end

function Intervals.rows(record, ports, side, net, from_tick, visits, truncated, lookup)
  lookup = lookup or Rail.scheduled_lookup()
  local incoming = side == "inputs"
  local direction = incoming and "import" or "export"
  local rows, by_key = {}, {}
  for key in pairs(ports[side]) do
    local value = net and net[key]
    local row = {key = key}
    local boundary = ports.boundary or record.ports
    row.directional_unknown = (boundary and boundary.inputs[key] and boundary.outputs[key])
      or (ports.bidirectional and ports.bidirectional[key])
      or (ports.inputs and ports.outputs and ports.inputs[key] and ports.outputs[key]) or nil
    row.unresolved = value == false
    if net and value ~= false and not row.directional_unknown then row.rate = math.max(0, (value or 0) * (incoming and -1 or 1)) end
    rows[#rows + 1], by_key[key] = row, row
  end
  table.sort(rows, function(a, b) return a.key < b.key end)
  for unit, stop in pairs(record.stops or {}) do
    if stop.role == direction or stop.role == "both" then
      local station = Rail.live_stop(stop, record.surface_index)
      local station_materials = ports.by_stop and ports.by_stop[unit]
      local materials = station_materials and station_materials[side]
        or (not ports.by_stop and Suggestions.materials(Rail.name(stop))) or {}
      local counts, trains = {}, nil
      local all_materials = {}
      if station_materials then
        for key in pairs(station_materials.inputs) do all_materials[key] = true end
        for key in pairs(station_materials.outputs) do all_materials[key] = true end
      else all_materials = materials end
      for key in pairs(all_materials) do
        local kind = key:match("^([^/]+)")
        counts[kind] = (counts[kind] or 0) + 1
      end
      for key in pairs(materials) do
        local row = by_key[key]
        if row then
          if station_materials and ((station_materials.inputs[key] and station_materials.outputs[key])
            or (station_materials.directional_unknown and station_materials.directional_unknown[key])) then
            row.directional_unknown, row.rate = true, nil
          end
          trains = trains or (station and lookup(station)) or {}
          if #trains == 0 then row.unknown_load = true end
          local kind, name = key:match("^([^/]+)/(.+)$")
          row.stops = (row.stops or 0) + 1
          row.stations = row.stations or {}
          row.stations[#row.stations + 1] = {unit = unit, name = Rail.name(stop)}
          if station and row.stops == 1 and counts[kind] == 1 then
            row.handoff = Handoff.inspect(station, stop, kind, name, counts[kind] == 1, incoming, trains)
          else row.handoff = nil end
          for _, train in ipairs(trains) do
            local load = train.valid and Handoff.payload(train, kind, name, counts[kind] == 1)
            if not load or load == 0 then row.unknown_load = true
            else row.payload = math.min(row.payload or load, load) end
          end
        end
      end
    end
  end
  local observations = Intervals.observations(record, ports, side, from_tick, visits, truncated)
  for _, row in ipairs(rows) do
    if row.stations then table.sort(row.stations, function(a, b) return a.unit < b.unit end) end
    if row.unknown_load then row.payload = nil end
    local observation = observations[row.key]
    row.moved = observation.moved
    row.visits, row.first, row.last, row.observed = observation.visits, observation.first, observation.last, observation.observed
  end
  return rows
end

return Intervals
