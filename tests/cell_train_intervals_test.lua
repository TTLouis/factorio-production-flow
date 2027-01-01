local visits = {}
local native_rail = require("scripts.cell_rail")
local read_history = native_rail.read_history
local rail = {
  reindex = native_rail.reindex,
  live_stop = function(stop) return stop.entity end,
  scheduled_lookup = function()
    return function(station) return station.get_train_stop_trains() end
  end,
  name = function(stop) return stop.name end,
  stock = function(stop) return stop.stock or {} end,
  read_history = function(stops)
    local result = {}
    for _, visit in ipairs(visits) do if stops[visit.stop] then result[#result + 1] = visit end end
    return result
  end,
}
package.loaded["scripts.cell_rail"] = setmetatable(rail, {__index = native_rail})
defines = { inventory = { cargo_wagon = 1 }, wire_connector_id = {circuit_red = 2, circuit_green = 3} }
prototypes = { item = { plate = {stack_size = 100}, ore = {stack_size = 50} }, fluid = { oil = {} } }

local function cargo(size, bar, filters)
  local inventory = setmetatable({
    supports_bar = function() return bar ~= nil end,
    get_bar = function() return bar end,
    get_filter = function(i) return type(filters[i]) == "string" and {name = filters[i]} or filters[i] end,
  }, {__len = function() return size end})
  return {type = "cargo-wagon", get_inventory = function() return inventory end}
end

local function station(role, name, trains)
  return {role = role, name = name, entity = {get_train_stop_trains = function() return trains end}}
end

local first = {valid = true, carriages = {cargo(40, 31, {[1] = "ore"})}}
local second = {valid = true, carriages = {cargo(40, 21, {})}}
local record = {stops = {[1] = station("import", "[item=plate]", {first, second})}}
local ports = {inputs = {["item/plate"] = true}, outputs = {}}
local model = require("scripts.cell_train_intervals")

visits = {
  {stop = 1, arrival = 3600, tick = 3900, loaded = {}, unloaded = {{kind = "item", name = "plate"}}},
  {stop = 1, arrival = 3600 * 3, tick = 3600 * 4, loaded = {},
    unloaded = {{kind = "item", name = "plate"}, {kind = "item", name = "plate"}}},
  {stop = 1, tick = 3600 * 4, pending = true},
  {stop = 1, arrival = 0, tick = 3600, loaded = {}, unloaded = {{kind = "item", name = "plate"}}},
  {stop = 1, arrival = 3600 * 5, tick = 3600 * 6, loaded = {{kind = "item", name = "plate"}}, unloaded = {}},
}
local rows = model.rows(record, ports, "inputs", {["item/plate"] = -10}, 3600)
local function required(row, other) return model.required(model.rail_rate(row.rate, other), row.payload) end
assert(rows[1].payload == 2000 and math.abs(required(rows[1]) - 10/3) < 1e-8 and rows[1].observed == 2)
assert(rows[1].visits == 2 and rows[1].first == 3600 and rows[1].last == 3600 * 3,
  "Spacing uses arrivals within the window for completed visits unloading this material, once per visit")
assert(math.abs(required(rows[1], 300) - 20/3) < 1e-8)
assert(required(rows[1], 0) == required(rows[1]) and required(rows[1], 600) == 0 and required(rows[1], 650) == 0)
assert(model.required(0, nil) == 0 and model.required(model.rail_rate(nil, 300), 2000) == nil)
for _, value in ipairs({0 / 0, math.huge, -math.huge}) do
  assert(model.required(1, value) == nil and model.required(value, 100) == nil, "Non-finite intervals are unknown")
end
assert(model.required(1e-100, 60) == 1e100 and model.required(1e-100, 1e300) == nil,
  "Keep a finite interval for tiny rates and reject overflow")
assert(model.required(1e307, 60) == nil, "A per-minute rate that overflows must leave the interval unknown")
assert(model.rows(record, ports, "inputs", {["item/plate"] = false}, 0)[1].rate == nil)
local original = rail.read_history
rail.read_history = function() return visits, true end
assert(not model.rows(record, ports, "inputs", {}, 0)[1].observed)
rail.read_history = original
ports.inputs, ports.outputs = {}, {["item/plate"] = true}
rows = model.rows(record, ports, "outputs", {["item/plate"] = 10}, 0)
assert(rows[1].rate == 10 and required(rows[1]) == nil and rows[1].observed == nil)

record.stops[1] = station("export", "[item=plate] [item=ore]", {first})
rows = model.rows(record, ports, "outputs", {["item/plate"] = 10}, 0)
assert(required(rows[1]) == nil, "Unfiltered slots on a mixed train do not establish a payload")
first.carriages = {cargo(40, nil, {[1] = "plate", [2] = "ore"})}
rows = model.rows(record, ports, "outputs", {["item/plate"] = 10}, 0)
assert(rows[1].payload == 100 and required(rows[1]) == 1 / 6)

record.stops[1] = station("export", "[fluid=oil]", {{valid = true, carriages = {
  {type = "fluid-wagon", get_fluid_capacity = function(index) assert(index == 1); return 50000 end},
}}})
ports.inputs, ports.outputs = {["item/plate"] = true}, {["fluid/oil"] = true}
rows = model.rows(record, ports, "outputs", {["fluid/oil"] = 250}, 0)
assert(rows[1].payload == 50000 and math.abs(required(rows[1]) - 10/3) < 1e-8)
assert(model.rows(record, ports, "outputs", {}, 0)[1].rate == 0)
assert(model.rows(record, ports, "outputs", nil, 0)[1].rate == nil)
local Handoff = require("scripts.cell_train_handoff")
for _, filter in ipairs({{quality = "rare"}, {name = "plate", quality = "rare"}}) do
  local uncertain = {valid = true, carriages = {cargo(5, nil, {}), cargo(5, nil, {[1] = filter})}}
  assert(Handoff.payload(uncertain, "item", "plate", true) == nil, "Ambiguous slot makes the full train payload unknown")
  local mixed = {stops = {[1] = station("import", "[item=plate]", {first, uncertain})}}
  assert(model.rows(mixed, ports, "inputs", {}, 0)[1].payload == nil,
    "A known scheduled train does not hide an ambiguous train's payload")
end
assert(Handoff.payload({carriages = {cargo(5, 3, {[3] = {quality = "rare"}})}}, "item", "plate", true) == 200,
  "A barred slot cannot affect payload")
assert(Handoff.payload({carriages = {cargo(5, nil, {[1] = {name = "ore", quality = "rare"}, [2] = "plate"})}},
  "item", "plate", false) == 100, "Another item's qualified slot cannot carry this item")
local small, large = cargo(1, nil, {}), cargo(3, nil, {})
local function box(x)
  return {left_top = {x = x - 1, y = 0}, right_bottom = {x = x + 1, y = 2}}
end
small.unit_number, small.bounding_box = 11, box(0)
large.unit_number, large.bounding_box = 12, box(7)
local force, arms = {}, {}
local surface = {find_entities_filtered = function(filter)
  assert(filter.type[1] == "inserter" and filter.type[2] == "loader" and filter.force == force)
  return arms
end}
local buffer = {unit_number = 20, type = "container", valid = true, force = force, surface = surface}
local speed = {get_inserter_rotation_speed = function() return 0.5 end,
  get_inserter_extension_speed = function() return 0.5 end}
local function unloader(wagon, x)
  return {type = "inserter", force = force, position = {x = x, y = 2}, pickup_position = {x = x, y = 1}, drop_position = {x = x, y = 3},
    pickup_target = wagon, drop_target = buffer, inserter_target_pickup_count = 1, prototype = speed,
    get_circuit_network = function() return nil end}
end
arms = {unloader(small, 0), unloader(small, 0.5), unloader(large, 7)}
local freight = {id = 9, valid = true, carriages = {small, large},
  schedule = {current = 1, records = {{station = "Transfer", wait_conditions = {{type = "time", ticks = 1200}}}}}}
local docked = freight
local stop_entity = {backer_name = "Transfer", position = {x = 3, y = 4}, direction = 0, force = force, surface = surface,
  get_stopped_train = function() return docked end}
local stop = {buffers = {[buffer.unit_number] = buffer}, berth = {train = freight, slots = {[11] = box(0), [12] = box(7)},
  direction = 0, position = {x = 3, y = 4}}}

local removed_stop = {role = "import", name = stop_entity.backer_name, entity = stop_entity, buffers = stop.buffers}
stop_entity.get_train_stop_trains = function() return {freight} end
local removed_record = {stops = {[1] = removed_stop}}
local removed_visits = {{stop = 1, tick = 3600, loaded = {},
  unloaded = {{kind = "item", name = "removed-mod-item", count = 42}}}}
local removed_ports = model.station_materials(removed_record, 0, nil, nil, removed_visits)
local removed_row = model.rows(removed_record, removed_ports, "inputs", {}, 0, removed_visits, false)[1]
assert(removed_row.key == "item/removed-mod-item" and removed_row.moved == 42 and removed_row.payload == nil
  and removed_row.handoff.rate == nil and removed_row.handoff.seconds == nil,
  "Retained cargo stays readable with unknown payload and handling after its prototype is removed")

do
  local old_lookup = rail.scheduled_lookup
  local old_candidates = stop_entity.get_train_stop_trains
  rail.scheduled_lookup = native_rail.scheduled_lookup
  surface.index = 1
  freight.front_stock = {valid = true, surface = surface, force = force}
  local remote_locomotive = {valid = true, carriages = {},
    front_stock = {valid = true, surface = {index = 2}, force = force}}
  stop_entity.get_train_stop_trains = function() return {freight, remote_locomotive} end
  local key = "item/plate"
  local ports = {inputs = {[key] = true}, by_stop = {[1] = {inputs = {[key] = true}, outputs = {}}}}
  local rows = model.rows(removed_record, ports, "inputs", {[key] = -20}, 0, {}, false)
  assert(rows[1].payload == 400 and model.required(rows[1].rate, rows[1].payload) == 1 / 3,
    "A same-name locomotive on another surface must not invalidate a local freight interval")
  freight.front_stock, surface.index = nil, nil
  rail.scheduled_lookup, stop_entity.get_train_stop_trains = old_lookup, old_candidates
end

local function inspect(incoming)
  return Handoff.inspect(stop_entity, stop, "item", "plate", true, incoming, {freight})
end
-- At 15 items/s per arm, the single arm on the 300-item wagon determines dwell.
local transfer = inspect(true)
assert(transfer.seconds == 20 and transfer.rate == 20 and transfer.dwell == 20,
  "A faster wagon cannot compensate for a slower wagon while they unload in parallel")
assert(inspect(false).rate == 0, "Unloading arms must not count toward outbound transfer")
assert(Handoff.status(transfer, model.rail_rate(40, 1200)) == "fits" and Handoff.status(transfer, 40) == "slow")
arms[1].disabled_by_script = true
local disabled_transfer = inspect(true)
assert(disabled_transfer.rate == nil and Handoff.status(disabled_transfer, 20) == "unknown",
  "A script-disabled wagon arm makes the transfer uncertain even with a parallel arm")
arms[1].disabled_by_script = false
local wagon_arms = arms
arms = {wagon_arms[3]}
arms[1].disabled_by_script = true
assert(inspect(true).rate == nil, "A zero-rate first wagon cannot hide an unknown second wagon")
arms[1].disabled_by_script = false
arms = wagon_arms
freight.schedule.records[1].wait_conditions[1].ticks = 2400
assert(Handoff.status(inspect(true), 15) == "occupied", "Fixed dwell can occupy a stop past the next required arrival")
freight.schedule.records[1].wait_conditions[1].ticks = 1199
assert(Handoff.status(inspect(true), 20) == "short")
freight.schedule.records[1].wait_conditions[2] = {type = "inactivity", ticks = 60}
assert(Handoff.status(inspect(true), 20) == "dwell", "Conditional dwell must not be presented as a fixed time")
assert(Handoff.status(transfer, 0) == "idle" and Handoff.status(transfer, nil) == "unknown")

arms[1].use_filters, arms[1].filter_slot_count, arms[1].inserter_filter_mode = true, 1, "blacklist"
arms[1].get_filter = function() return {name = "plate", quality = "rare"} end
assert(inspect(true).rate == nil, "A wagon arm that excludes one quality is uncertain")
arms[1].get_filter = function() return {quality = "rare"} end
assert(inspect(true).rate == nil, "A quality-only wagon arm filter is uncertain")
arms[1].use_filters = false

for _, arm in ipairs(arms) do
  arm.pickup_position, arm.drop_position = arm.drop_position, arm.pickup_position
  arm.pickup_target, arm.drop_target = arm.drop_target, arm.pickup_target
end
assert(inspect(false).rate == 20 and inspect(true).rate == 0, "Reverse both ends for outbound loading")
arms[1].get_circuit_network = function(id) return id == defines.wire_connector_id.circuit_green and {} or nil end
assert(inspect(false).rate == nil, "Circuit-controlled matching arms make the result uncertain")
arms[1].get_circuit_network = function() return nil end

docked, small.bounding_box, large.bounding_box = nil, box(80), box(87)
for _, arm in ipairs(arms) do arm.drop_target = nil end
assert(inspect(false).rate == 20, "Use the last berth while the same scheduled train is elsewhere")
arms[3].drop_position.x = 8
assert(inspect(false).rate == 0, "A changed arm whose endpoint misses the remembered wagon cannot serve it")
arms[3].drop_position.x = 7
assert(Handoff.inspect(stop_entity, stop, "item", "plate", true, false, {}).rate == nil,
  "The previously docked train must still be scheduled")
stop_entity.direction = 4
assert(inspect(false).rate == nil, "A rotated stop invalidates its berth")
stop_entity.direction = 0
stop_entity.position.x = 4
assert(inspect(false).rate == nil, "A moved stop invalidates its berth")

do
  local wagon = {valid = true, unit_number = 22, type = "fluid-wagon", bounding_box = box(0),
    get_fluid_capacity = function() return 300 end}
  local tank = {valid = true, type = "storage-tank", force = force, fluids_count = 1,
    has_fluid_segment = function(index) return index == 1 end,
    get_fluid_segment_id = function() return 1 end}
  local filter, connected = nil, true
  local pump = {unit_number = 23, position = {x = 2, y = 1}, direction = 4,
    pump_input_rail_targets = {wagon}, pump_output_rail_targets = {}, fluids_count = 1,
    get_fluid_filter = function() return filter end,
    get_fluid_box_pipe_connections = function()
      return connected and {{target = tank, target_fluidbox_index = 1, flow_direction = "output"}} or {}
    end,
    get_circuit_network = function() return nil end,
    prototype = {get_pumping_speed = function() return 1 end}}
  local pump_surface = {find_entities_filtered = function(filter)
    assert(filter.type == "pump" and filter.force == force)
    return {pump}
  end}
  tank.surface = pump_surface
  local train = {id = 10, valid = true, carriages = {wagon},
    schedule = {current = 1, records = {{station = "Fluid", wait_conditions = {{type = "time", ticks = 300}}}}}}
  local at_stop = train
  local fluid_station = {backer_name = "Fluid", force = force, surface = pump_surface,
    direction = 0, position = {x = 2, y = 0}, get_stopped_train = function() return at_stop end,
    get_train_stop_trains = function() return {train} end}
  local fluid_stop = {buffers = {[21] = tank}}
  local function inspect_fluid()
    return Handoff.inspect(fluid_station, fluid_stop, "fluid", "oil", true, true, {train})
  end
  assert(Handoff.status(inspect_fluid(), 60) == "fits", "A connected pump can transfer the load during dwell")
  pump.disabled_by_script = true
  local disabled_pump = inspect_fluid()
  assert(disabled_pump.rate == nil and Handoff.status(disabled_pump, 60) == "unknown",
    "A script-disabled pump makes the transfer uncertain")
  pump.disabled_by_script = false
  fluid_stop.berth = {train = train, slots = {[22] = wagon.bounding_box}, direction = 0, position = fluid_station.position}
  Handoff.remember_pumps(fluid_stop.berth, fluid_station)
  at_stop, pump.pump_input_rail_targets = nil, {}
  assert(inspect_fluid().rate == 60, "The same scheduled train can use its verified pump link while away")
  pump.pump_input_rail_targets = {{valid = true, position = {x = 0, y = 1}}}
  assert(inspect_fluid().unavailable == "cells-handoff-pump-link-unknown",
    "A different live rail target inside the berth cannot stand in for the saved link")
  pump.pump_input_rail_targets = {}
  pump.direction = 12
  assert(inspect_fluid().unavailable == "cells-handoff-pump-link-unknown", "A flipped pump must dock again")
  pump.direction, pump.position.x = 4, 3
  assert(inspect_fluid().unavailable == "cells-handoff-pump-link-unknown", "A moved pump must dock again")
  pump.position.x = 2
  filter = {name = "water"}
  assert(inspect_fluid().rate == 0, "Check the live filter against the remembered link")
  filter, connected = nil, false
  assert(inspect_fluid().rate == 0, "Check the live tank connection against the remembered link")
  connected, fluid_stop.berth.pumps = true, nil
  assert(inspect_fluid().unavailable == "cells-handoff-pump-link-unknown", "An older berth has no verified pump link")

  fluid_stop.role, fluid_stop.entity, fluid_stop.name = "import", fluid_station, "Fluid"
  local history = {{stop = 1, tick = 3600, loaded = {}, unloaded = {{kind = "fluid", name = "removed-oil", count = 42}}}}
  local removed = {stops = {[1] = fluid_stop}}
  local materials = model.station_materials(removed, 0, nil, nil, history)
  local row = model.rows(removed, materials, "inputs", {}, 0, history, false)[1]
  assert(row.key == "fluid/removed-oil" and row.moved == 42 and row.payload == nil
    and row.handoff.rate == nil and row.handoff.unavailable == "cells-handoff-material-removed",
    "Retain the removed fluid name and quantity without inferring its payload or handoff")
end

-- Editing other transport must recolor from the unrounded interval immediately.
local interval_ui = require("scripts.cell_train_interval_ui")
local function label()
  local style = {}
  return setmetatable({}, {
    __index = function(_, key) if key == "style" then return style end end,
    __newindex = function(t, key, value)
      if key == "style" then rawset(t, "style_name", value) else rawset(t, key, value) end
    end,
  })
end
local observed, handoff = label(), label()
local Loc = require("scripts.locale")
local comparison = {required = {}, observed = observed, required_header = {}, measured_header = {}, rate_header = {},
  cadence_header = {}, required_rate = {tooltip = "required rate"}, measured_rate = {tooltip = "measured rate"}}
local card = {comparison = comparison, heading = {edit_other = {}}}
local field = {text = "", tags = {ssk_interval_other = "item/plate", cell = 1, side = "inputs",
  rate = 1, payload = 60, observed = 1.00001, first = 0, last = 3600.036, visits = 2,
  value_width = 100, compare_width = 60, units = Loc("cells-interval-items-minute")}}
card.metrics = {parent = card, other = field, handoff = handoff, handoff_label = {}, other_label = {}, buffer = {}}
field.parent = card.metrics
local state = {view = "train_history", selected = 1}
storage = {production_cells = {records = {[1] = {}}}}
assert(interval_ui.change_other(field, state) and observed.style_name == "red_label",
  "Rounded-looking intervals must compare at full precision")
assert(field.tags.editing == true, "Typing marks the field as actively edited")
field.tags.observed = 1
interval_ui.change_other(field, state)
assert(observed.style_name == "green_label", "Equal intervals meet the required cadence")
field.tags.observed, field.text = 1.5, "30"
interval_ui.change_other(field, state)
assert(observed.style_name == "green_label", "Other transport immediately changes the required cadence")
assert(state.other_transport[1]["inputs/item/plate"] == 30)
field.text = "60"
interval_ui.change_other(field, state)
assert(observed.style_name == "label", "No rail requirement is neutral")
field.text, field.tags.observed = "", nil
interval_ui.change_other(field, state)
assert(observed.style_name == "label", "Unknown observation is neutral")
assert(not state.other_transport, "Clearing the last adjustment drops the empty cell map")
field.tags.observed, field.tags.payload = 1, nil
interval_ui.change_other(field, state)
assert(observed.style_name == "label", "Unknown required interval is neutral")

local station_a = station("both", "[item=plate]", {first})
station_a.stock = {{kind = "item", name = "ore"}}
local station_b = station("export", "[fluid=oil]", {first})
local catalog_record = {stops = {[1] = station_a, [2] = station_b}}
visits = {
  {stop = 1, arrival = 3600, tick = 3601, unloaded = {{kind = "item", name = "plate"}}, loaded = {}},
  {stop = 1, arrival = 7200, tick = 7201, unloaded = {{kind = "item", name = "plate"}}, loaded = {}},
  {stop = 2, arrival = 3600, tick = 3601, unloaded = {}, loaded = {{kind = "item", name = "ore"}}},
  {stop = 1, arrival = 9000, tick = 9001, pending = true},
}
local catalog = model.station_materials(catalog_record, 0, nil, {["item/ore"] = 1})
assert(catalog.inputs["item/plate"] and not catalog.outputs["item/plate"], "Visit direction resolves both-role station")
assert(catalog.outputs["item/ore"] and not catalog.inputs["item/ore"], "Stock uses net direction for both-role station")
assert(catalog.outputs["fluid/oil"] and catalog.by_stop[2].outputs["item/ore"], "Icons and completed visits identify export materials")
local selected = model.station_materials(catalog_record, 0, 1, {["item/ore"] = 1})
assert(not selected.by_stop[2] and not selected.outputs["fluid/oil"], "Selected stop limits material evidence")
local catalog_rows = model.rows(catalog_record, catalog, "inputs", {["item/plate"] = -1}, 0)
assert(#catalog_rows == 1 and catalog_rows[1].observed == 1 and catalog_rows[1].stations[1].unit == 1,
  "Rows use material's matching station and attributed visits")
local no_ports = model.station_materials({stops = {}}, 0)
assert(not next(no_ports.inputs) and not next(no_ports.outputs), "No registered stops means no entries")
visits[#visits + 1] = {stop = 2, arrival = 8000, tick = 8001,
  unloaded = {{kind = "item", name = "plate"}}, loaded = {}}
local supplied = model.station_materials(catalog_record, 0, nil, {["item/ore"] = 1}, visits)
assert(not supplied.by_stop[2].outputs["item/plate"], "Wrong-direction visit cannot create an export candidate")
assert(model.station_materials(catalog_record, 0, 0, nil, visits).by_stop[2], "Zero selects all stations")
station_b.name = "[item=ore]"
station_a.name = "[item=plate] [item=ore]"
supplied = model.station_materials(catalog_record, 0, nil, {["item/ore"] = 1}, visits)
local scoped = model.for_stop(supplied, 1)
assert(scoped.outputs["item/ore"] and scoped.partial.outputs["item/ore"] and not scoped.by_stop[2],
  "Selected stop marks same-direction material shared with another stop")
assert(model.for_stop(supplied, 0) == supplied and model.for_stop(supplied, nil) == supplied)
local observed_scoped = model.observations(catalog_record, scoped, "inputs", 0, visits, false)
assert(observed_scoped["item/plate"].observed == 1, "Supplied history stays scoped to matching station")
assert(not model.observations(catalog_record, scoped, "inputs", 0, visits, true)["item/plate"].observed,
  "Truncated supplied history remains unknown")
local scoped_rows = model.rows(catalog_record, scoped, "inputs", {["item/plate"] = -1}, 0, visits, false)
assert(scoped_rows[1].observed == 1 and #scoped_rows[1].stations == 1, "Rows reuse supplied history")

do
  local key = "item/plate"
  local observed = {{stop = 1, tick = 1, unloaded = {{kind = "item", name = "plate", count = 1}}, loaded = {}}}
  local net = {[key] = 1}
  local function directional_rows(side)
    local entries = model.station_materials(catalog_record, 0, 1, net, observed)
    return model.rows(catalog_record, model.for_stop(entries, 1), side, net, 0, observed, false)
  end
  local function assert_unknown(rows)
    for _, row in ipairs(rows) do
      if row.key == key then
        assert(row.directional_unknown and row.rate == nil and required(row) == nil)
        return
      end
    end
    error("Missing bidirectional cargo")
  end
  assert_unknown(directional_rows("inputs")) -- Incoming cargo despite positive cell net.
  observed[1].loaded = observed[1].unloaded
  net[key] = 0
  assert_unknown(directional_rows("inputs"))
  assert_unknown(directional_rows("outputs"))
  local both = {inputs = {[key] = true}, outputs = {[key] = true}}
  assert_unknown(model.rows({stops = {}}, both, "inputs", net, 0, {}, false))
  assert_unknown(model.rows({stops = {}}, both, "outputs", net, 0, {}, false))

  local split = {stops = {
    [1] = station("export", "[item=plate]", {first}),
    [2] = station("import", "[item=plate]", {first}),
  }}
  net[key] = 5
  local catalog = model.station_materials(split, 0, nil, net, {})
  for _, side in ipairs({"inputs", "outputs"}) do
    local stop = side == "inputs" and 2 or 1
    assert_unknown(model.rows(split, model.for_stop(catalog, 0), side, net, 0, {}, false))
    assert_unknown(model.rows(split, model.for_stop(catalog, stop), side, net, 0, {}, false))
  end
end

local movements = {
  {stop = 1, arrival = 80, tick = 101, unloaded = {{kind = "item", name = "plate", count = 10}}, loaded = {}},
  {stop = 1, arrival = 110, tick = 140, unloaded = {{kind = "item", name = "plate", count = 3},
    {kind = "item", name = "plate", count = 2, quality = "rare"}}, loaded = {}},
  {stop = 2, arrival = 110, tick = 140, unloaded = {{kind = "item", name = "plate", count = 50}}, loaded = {}},
}
local metric = model.observations(catalog_record, scoped, "inputs", 100, movements, false)["item/plate"]
assert(metric.moved == 15 and metric.visits == 1 and not metric.observed,
  "Count all quantities at completed departures and distinct in-window arrivals for the selected stop")
assert(not model.observations(catalog_record, scoped, "inputs", 100, movements, true)["item/plate"].moved)

-- Exercise the Train History refresh with the real retention flags.
do
  local compact = require("scripts.compact_number")
  local function find_tip(value, key)
    if type(value) ~= "table" then return end
    if value[1] == "production-flow." .. key then return value end
    for i = 2, #value do
      local found = find_tip(value[i], key)
      if found then return found end
    end
  end
  local function expect(entry, key, ...)
    local tip = assert(find_tip(entry.tooltip, key), key)
    assert(#tip == select("#", ...) + 1, key)
    for i = 1, #tip - 1 do
      local expected = select(i, ...)
      if type(expected) == "table" then
        assert(tip[i + 1][1] == expected[1] and tip[i + 1][2] == expected[2], key)
      else
        assert(tip[i + 1] == expected, key)
      end
    end
  end
  local loaded = {{kind = "item", name = "plate", count = 10}}
  local function export_visit(unit, tick)
    return {id = tick, stop = unit, tick = tick, unloaded = {}, loaded = loaded}
  end
  storage = {production_cells = {records = {[12] = {}}}, cell_rail = {stops = {}, visits = {}, history = {
    [1] = {lost_tick = 500, rows = {export_visit(1, 2000)}},
    [2] = {rows = {export_visit(2, 3600), export_visit(2, 7200)}},
  }}}
  game = {tick = 9000}
  rail.read_history = read_history
  local flow = require("scripts.cell_flow")
  local measured, capacity, capacity_error, dwell = 1, 1, nil, 30
  flow.boundary_rates = function(_, mode)
    if mode == "measured" then return {["item/plate"] = measured}, 60 end
    if capacity_error then return nil, {status = capacity_error, reason = capacity_error} end
    return {["item/plate"] = capacity}
  end
  local stops = {[1] = station("export", "A", {first}), [2] = station("export", "B [item=plate]", {first})}
  local train_record = {id = 12, since = 0, stops = stops, ports = {inputs = {}, outputs = {}}}
  local inspect = Handoff.inspect
  Handoff.inspect = function()
    return {station = "B", train = 12, payload = 200, rate = 10, seconds = 20,
      slowest_load = 100, slowest_rate = 5, dwell = dwell}
  end

  local function element(spec)
    local e = label()
    e.valid = true
    for key, value in pairs(spec) do if key ~= "style" then e[key] = value end end
    e.children, e.tags = {}, e.tags or {}
    e.add = function(child_spec)
      local child = element(child_spec)
      child.parent = e
      if child.name then e[child.name] = child end
      e.children[#e.children + 1] = child
      return child
    end
    e.clear = function() e.children = {} end
    e.scroll_to_top = function() e.scrolled = true end
    e.focus = function() e.focused = true end
    e.select_all = function() e.selected_all = true end
    return e
  end
  local function render_filter(filter, other_transport)
    local view = {rail = {filter = filter}, other_transport = other_transport, selected = train_record.id,
      view = "train_history"}
    local panel = element {tags = {width = 500}}
    interval_ui.render(panel, train_record, view, false)
    return panel, panel.children[2].ssk_train_columns.children[1], view
  end
  local _, all = render_filter(0)
  assert(all.comparison.observed.caption == "—", "All stops must report in-window truncation")
  local _, busy = render_filter(1)
  assert(busy.comparison.observed.caption == "—", "The filtered stop's own truncation still suppresses cadence")
  local panel, filtered, view = render_filter(2)
  local rate_scroll = panel.ssk_rail_rate_list
  local comparison, edit_field = filtered.comparison, filtered.metrics.other
  assert(comparison.observed.caption == "1" and edit_field.tags.partial,
    "An unrelated truncated stop must not hide cadence or shared material evidence")
  local load = edit_field.tags.payload
  local metrics = filtered.metrics
  expect(comparison.required_rate, "train-rate-required-calc", "1", "60")
  expect(comparison.measured_rate, "train-rate-measured-calc", "60", "1", "60")
  expect(comparison.required, "train-rate-required-interval-calc", compact(load, 4), "60", compact(load / 60, 4))
  expect(comparison.observed, "train-rate-observed-calc", "1", "1", "1")
  expect(comparison.measured_header, "cells-interval-filtered-tip")
  expect(comparison.rate_header, "train-rate-measured-calc", "60", "1", "60")
  expect(comparison.cadence_header, "train-rate-observed-calc", "1", "1", "1")
  expect(comparison.required_header, "train-rate-required-calc", "1", "60")
  expect(metrics.other_label, "train-rate-rail-calc", "60", "0", "60")
  expect(metrics.payload_label, "train-rate-item-load-calc", compact(load, 4))
  expect(metrics.buffer, "train-rate-buffer-calc", "200", "20", "600")
  expect(metrics.transfer, "train-rate-transfer-calc", "100", "5", "20")
  expect(metrics.dwell, "train-rate-dwell-calc", compact(1800, 4), "30")
  expect(metrics.buffer, "rail-shared-rate-tip")
  expect(metrics.handoff, "rail-shared-rate-tip")
  assert(not find_tip(metrics.buffer.tooltip, "train-rate-buffer-target"))
  assert(not find_tip(metrics.handoff.tooltip, "train-rate-handoff-calc"))
  for _, name in ipairs({"other", "payload", "buffer", "transfer", "dwell", "handoff"}) do
    assert(metrics[name].tooltip == metrics[name .. "_label"].tooltip, name)
  end
  edit_field.text = "30"
  assert(interval_ui.change_other(edit_field, view))
  expect(comparison.required, "train-rate-required-interval-calc", compact(load, 4), "30", compact(load / 30, 4))
  expect(comparison.cadence_header, "train-rate-rail-calc", "60", "30", "30")
  expect(metrics.other, "train-rate-rail-calc", "60", "30", "30")
  expect(metrics.buffer, "rail-shared-rate-tip")
  expect(metrics.handoff_label, "rail-shared-rate-tip")
  edit_field.text = ""
  assert(interval_ui.change_other(edit_field, view) and interval_ui.confirm_other(edit_field))
  assert(comparison.children[4].style.maximal_width > comparison.required.style.maximal_width
    and comparison.observed.style.maximal_width == edit_field.tags.compare_width
    and comparison.measured_rate.style.maximal_width == edit_field.tags.compare_width
    and filtered.metrics.handoff.style.maximal_width == edit_field.tags.value_width,
    "Unit labels and status text get wider columns and comparison values retain their width")
  interval_ui.render(panel, train_record, view, true)
  assert(comparison.observed.caption == "1" and comparison.observed.style.maximal_width == edit_field.tags.compare_width)
  local pencil = filtered.children[1].children[3]
  assert(not pencil.toggled and not edit_field.visible)
  interval_ui.edit_other(pencil)
  assert(pencil.toggled and edit_field.visible and filtered.metrics.other_label.visible and edit_field.focused and edit_field.selected_all)
  local previous_cargo = panel.tags.cargo
  edit_field.text = "30."
  stops[2].stock = {{kind = "item", name = "ore"}}
  measured, capacity = 2, 3
  assert(comparison.measured_rate.caption == "60")
  interval_ui.render(panel, train_record, view, true)
  local cards = panel.children[2].ssk_train_columns.children
  assert(#cards == 1 and cards[1] == filtered and filtered.metrics.other == edit_field
    and edit_field.visible and edit_field.focused and edit_field.text == "30." and panel.tags.cargo == previous_cargo,
    "A newly identified material must not rebuild the focused edit during automatic refresh")
  assert(comparison.measured_rate.caption == "120" and edit_field.tags.rate == 3)
  assert(comparison.required_rate.caption == "180" and comparison.observed.style_name == "label")
  assert(comparison.required.caption == string.format("%.4g", edit_field.tags.payload / 150))
  expect(comparison.required_header, "train-rate-rail-calc", "180", "30", "150")
  expect(comparison.measured_rate, "train-rate-measured-calc", "60", "2", "120")
  capacity_error = "numerical"
  interval_ui.render(panel, train_record, view, true)
  assert(edit_field.tags.rate == nil and edit_field.text == "30." and edit_field.focused)
  assert(comparison.required_rate.caption == "—" and comparison.required.caption == "—"
    and comparison.required.tooltip[1] == "production-flow.cells-rate-numerical")
  capacity_error = nil
  edit_field.text = ""
  interval_ui.edit_other(pencil)
  assert(not pencil.toggled and not edit_field.visible and not filtered.metrics.other_label.visible
    and edit_field.tags.editing == false)
  interval_ui.edit_other(pencil)
  interval_ui.render(panel, train_record, view, false)
  cards = panel.children[2].ssk_train_columns.children
  assert(#cards == 2 and cards[1].tags.ssk_interval_card == "item/ore" and cards[2] ~= filtered
    and panel.tags.cargo ~= previous_cargo, "Manual refresh rebuilds the cards even when an edit is open")
  assert(panel.ssk_rail_rate_list == rate_scroll and not rate_scroll.scrolled,
    "A manual Train History refresh must preserve the train-rate scroll pane")
  stops[2].stock = nil
  local saved_panel, adjusted, saved_view = render_filter(2, {[12] = {["outputs/item/plate"] = 30}})
  local saved_scroll = saved_panel.ssk_rail_rate_list
  local saved_field = adjusted.metrics.other
  local saved_pencil = adjusted.heading.edit_other
  assert(not saved_pencil.toggled and saved_field.visible and not saved_field.focused
    and saved_field.tags.editing ~= true and saved_field.text == "30",
    "A saved adjustment starts visible and unfocused")
  interval_ui.edit_other(saved_pencil)
  assert(saved_pencil.toggled and saved_field.tags.editing and saved_field.focused and saved_field.selected_all)
  assert(interval_ui.confirm_other(saved_field))
  assert(not saved_pencil.toggled and not saved_field.tags.editing and saved_field.visible)
  interval_ui.edit_other(saved_pencil)
  interval_ui.edit_other(saved_pencil)
  assert(not saved_pencil.toggled and not saved_field.tags.editing and saved_field.visible
    and adjusted.metrics.other_label.visible, "Closing a positive adjustment clears the active edit")
  local saved_cargo = saved_panel.tags.cargo
  stops[2].stock = {{kind = "item", name = "ore"}}
  interval_ui.render(saved_panel, train_record, saved_view, true)
  local saved_cards = saved_panel.children[2].ssk_train_columns.children
  assert(#saved_cards == 2 and saved_cards[1].tags.ssk_interval_card == "item/ore"
    and saved_cards[2] ~= adjusted and saved_panel.tags.cargo ~= saved_cargo,
    "Closing a positive adjustment must allow automatic card rebuilds when new cargo arrives")
  assert(saved_panel.ssk_rail_rate_list == saved_scroll and not saved_scroll.scrolled,
    "New cargo on an automatic refresh must preserve the train-rate scroll pane")
  assert(saved_cards[2].metrics.other.visible and saved_cards[2].metrics.other.text == "30",
    "The rebuilt card still displays the saved adjustment")

  stops[2].stock, capacity, dwell = nil, 15, 30
  local _, share = render_filter(2)
  assert(share.comparison.required_rate.caption == "900" and share.metrics.buffer.caption == "600")
  assert(share.metrics.handoff.caption[1] == "production-flow.transfers-unknown" and share.metrics.handoff.style_name == "grey_label",
    "A shared 600/min stop must not fail against the whole cell's 900/min requirement")
  expect(share.comparison.required, "rail-shared-rate-tip")
  dwell = 19
  _, share = render_filter(2)
  assert(share.metrics.handoff.caption[1] == "production-flow.cells-handoff-short" and share.metrics.handoff.style_name == "red_label",
    "The 20-second transfer still exceeds this stop's 19-second dwell")

  stops[1], capacity = station("import", "A [item=plate]", {first}), 5
  storage.cell_rail.history[1] = {rows = {{id = 1, stop = 1, tick = 2400, unloaded = loaded, loaded = {}}}}
  local function check_direction(filter, side)
    local pane = render_filter(filter)
    local function find_card(element)
      if element.tags.side == side and element.tags.ssk_interval_card == "item/plate" then return element end
      for _, child in ipairs(element.children) do
        local card = find_card(child)
        if card then return card end
      end
    end
    local card = assert(find_card(pane))
    assert(card.comparison.measured_rate.caption == "—" and card.comparison.measured_rate.style_name == "label")
    expect(card.comparison.measured_rate, "cells-interval-directional-unknown")
  end
  for _, net in ipairs({2, -2}) do
    measured = net
    check_direction(0, "inputs")
    check_direction(0, "outputs")
    check_direction(1, "inputs")
    check_direction(2, "outputs")
  end
  local rail_ui = require("scripts.cell_rail_ui")
  local _, _, stop_row = rail_ui.station_rates(train_record, stops, {
    [1] = {items = {}}, [2] = {items = loaded},
  }, 2, {rail = {}})
  assert(stop_row.key == "item/plate" and stop_row.directional_unknown == true and stop_row.rate == nil,
    "Train Stops preserves opposite-direction evidence from another stop")
  Handoff.inspect = inspect
  print("TRAIN HISTORY TOOLTIPS PASS: live parameters on renders, refreshes, and non-rail edits")
end

do
  local Cells = require("scripts.cells")
  local Scope = require("scripts.force_scope")
  package.loaded["mod-gui"] = {}
  local UI = require("scripts.ui")
  local primary, ally = {index = 1, name = "player", valid = true}, {index = 2, name = "ally", valid = true}
  local players = {{index = 1, force = primary, gui = {screen = {}}}, {index = 2, force = ally}, {index = 3, force = primary}}
  local views = {{view = "train_history"}, {view = "train_history"}, {view = "train_history"}}
  storage = {ui = {{cells = views[1]}, {cells = views[2]}, {cells = views[3]}}}
  game = {tick = 1, forces = {player = primary}, get_player = function(index) return players[index] end}
  local function record(id, surface)
    return {id = id, surface_index = surface, members = {}, stops = {}}
  end
  local function cells(records)
    return {records = records, drafts = {}, deletions = {}}
  end
  local key = "outputs/item/plate"
  storage.production_cells = cells({[1] = record(1, 1)})
  assert(Scope.register(ally))
  Scope.team(ally).production_cells = cells({[1] = record(1, 1), [2] = record(2, 1)})
  assert(Scope.run(ally, Cells.save_transport_adjustment, views[2], 2, key, 60))
  assert(Cells.save_transport_adjustment(views[1], 1, key, 30))
  for id = 2, 21 do
    local saved = record(id, 2)
    storage.production_cells.records[id] = saved
    assert(Cells.save_transport_adjustment(views[1], id, key, 90))
    assert(Cells.save_transport_adjustment(views[3], id, key, 10))
    if id % 2 == 0 then
      storage.production_cells.deletions[1] = {id = id, record = saved}
      Cells.finish_delete(players[1], true)
    else
      Scope.each(Cells.on_surface_deleted, 2)
    end
    assert(next(views[1].other_transport) == 1 and next(views[1].other_transport, 1) == nil and not views[3].other_transport)
    assert(not Cells.save_transport_adjustment(views[3], id, key, 10), "A stale edit cannot recreate the deleted entry")
    assert(views[2].other_transport[2][key] == 60, "Force-local cell IDs may overlap")
  end
  views[1].other_transport[50] = {[key] = 5} -- Stale state from before cleanup existed.
  views[2].other_transport[1] = {}
  UI.sanitize_saved_states()
  Scope.each(Cells.prune_transport_adjustments)
  assert(views[1].view == "train_history" and views[1].other_transport[1][key] == 30 and not views[1].other_transport[50])
  assert(views[2].other_transport[2][key] == 60 and not views[2].other_transport[1])
  print("CELL NON-RAIL ADJUSTMENT LIFECYCLE PASS: deletion, surface removal, force scope and configuration cleanup")
end
print("CELL TRAIN INTERVALS PASS: payload, mixed transport, observed arrivals, wagon handling, conditional dwell and last berth")
