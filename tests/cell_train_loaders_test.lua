defines = {wire_connector_id = {circuit_red = 1, circuit_green = 2},
  direction = {north = 0, east = 4, south = 8, west = 12}}
prototypes = {max_inserter_reach_distance = 2}
local Loader = require("scripts.cell_train_loaders")
local Layout = require("scripts.cell_rate_layout")
local force, surface = {belt_stack_size_bonus = 0}, {}
local feeders = {}
surface.find_entities_filtered = function(filter)
  assert(filter.type[1] == "inserter" and filter.type[2] == "mining-drill"
    and filter.area[2][1] - filter.area[1][1] == 4 * Layout.margin and filter.limit == 1024)
  return feeders
end
local chest, wagon = {unit_number = 99}, {}
local buffers = {[99] = chest}
local function entity(id, kind, speed)
  return {valid = true, unit_number = id, type = kind, force = force, surface = surface,
    position = {x = id - 1, y = 0}, direction = defines.direction.east,
    prototype = {belt_speed = speed or 0.0625, allow_rail_interaction = true, container_distance = 1,
      loader_max_belt_stack_size = 1}, loader_belt_stack_size_override = 0,
    belt_neighbours = {inputs = {}, outputs = {}}, get_circuit_network = function() return nil end}
end
local function connect(a, b)
  a.belt_neighbours.outputs = {b}; b.belt_neighbours.inputs = {a}
end
local function arm(id, hand, height, rotation)
  return {unit_number = id, position = {x = 0, y = 0}, pickup_position = {x = 1, y = 0},
    drop_position = {x = -1, y = 0}, force = force, inserter_target_pickup_count = hand,
    prototype = {inserter_max_belt_stack_size = height,
      get_inserter_rotation_speed = function() return rotation or 0.5 end,
      get_inserter_extension_speed = function() return 0.5 end}}
end
local dropper, pickup = arm(10, 12, 4), arm(11, 12, 1)
assert(Layout.inserter_drop_height(dropper) == 1)
assert(Layout.inserter_capacity(dropper, nil, 1) == 720 / 15)
force.belt_stack_size_bonus = 3
assert(Layout.inserter_drop_height(dropper) == 4)
assert(Layout.inserter_drop_height(pickup) == 1)
assert(Layout.inserter_capacity(dropper, nil, 4) == 720 / 6)
local partial = arm(12, 6, 4)
for _, reduce in ipairs({false, true}) do
  partial.prototype.grab_less_to_match_belt_stack = reduce
  local estimate, reason = Layout.inserter_capacity(partial, nil, 4)
  assert(estimate == nil and reason == "cells-handoff-partial-stack", "A 6-item hand on 4-item stacks is unknown")
end
assert(Layout.inserter_capacity(pickup, 4) == 720 / 6, "Pickup uses the source height, independent of drop capability")
assert(Layout.inserter_capacity(pickup, 1) == 720 / 15)
force.belt_stack_size_bonus = 0
local start, belt, endpoint = entity(1, "loader"), entity(2, "transport-belt", 0.03125), entity(3, "loader-1x1")
start.loader_type, endpoint.loader_type, endpoint.loader_container = "output", "input", chest
connect(start, belt); connect(belt, endpoint)
local function rate(incoming, arms) return Loader.rate(start, buffers, "iron-plate", incoming, {arms = arms or {}}) end
assert(rate(true) == 15, "Slower belt limits both lanes to its full throughput")
assert(Loader.faces_wagon(start, wagon, nil, true, true) == false)
start.loader_container = wagon
assert(Loader.faces_wagon(start, wagon, nil, true, true), "Docked native loader targets the wagon")
start.loader_container = nil
local box = {left_top = {x = -1.1, y = -0.5}, right_bottom = {x = -0.9, y = 0.5}}
assert(Loader.faces_wagon(start, wagon, box, true, true),
  "Docked loader with nil loader_container resolves against the live wagon bounding box")
start.loader_container = chest
assert(not Loader.faces_wagon(start, wagon, box, true, true),
  "Docked loader linked to another container does not match the wagon")
start.loader_container = nil
start.direction = defines.direction.west
assert(not Loader.faces_wagon(start, wagon, box, true, true),
  "Docked loader facing away from the wagon bounding box does not match")
start.direction = defines.direction.east
assert(Loader.faces_wagon(start, wagon, box, false, true), "Remembered berth uses output loader orientation")
start.direction = defines.direction.west
assert(not Loader.faces_wagon(start, wagon, box, false, true), "Wrong orientation misses remembered berth")
start.direction = defines.direction.east
start.prototype.allow_rail_interaction = false
assert(not Loader.faces_wagon(start, wagon, box, false, true), "Prototype must allow rail interaction")
start.prototype.allow_rail_interaction = true
endpoint.loader_type = "output"
assert(rate(true) == 0, "Reversed chest endpoint does not transfer")
endpoint.loader_type, endpoint.loader_container = "input", {unit_number = 100}
assert(rate(true) == 0, "Unregistered chest does not transfer")
endpoint.loader_container = chest
endpoint.loader_filter_mode, endpoint.filter_slot_count = "whitelist", 1
endpoint.get_filter = function() return {name = "copper-plate"} end
assert(rate(true) == 0, "Filter rejects a different item")
endpoint.get_filter = function() return {name = "iron-plate", quality = "normal"} end
assert(rate(true) == nil, "Quality filter is unknown")
endpoint.get_filter = function() return {quality = "rare"} end
assert(rate(true) == nil, "Quality-only filter is unknown")
endpoint.get_filter = function() return {name = "iron-plate"} end
assert(rate(true) == 15, "Matching filter permits the item")
endpoint.loader_filter_mode = nil
for _, disabled in ipairs({start, endpoint}) do
  disabled.disabled_by_script = true
  local estimate, reason = rate(true)
  assert(estimate == nil and reason == "cells-handoff-script-disabled", "A script-disabled loader is unknown")
  disabled.disabled_by_script = false
end
belt.get_circuit_network = function() return {} end
assert(rate(true) == nil, "Circuit control is unknown")
belt.get_circuit_network = function() return nil end
belt.disabled_by_script = true
assert(rate(true) == 0, "Script-disabled belt has zero rate")
belt.disabled_by_script = false
belt.belt_neighbours.outputs = {endpoint, start}
assert(rate(true) == nil, "Shared or split belt is unknown")
belt.belt_neighbours.outputs = {start}
assert(rate(true) == nil, "Cycle is unknown")
belt.belt_neighbours.outputs = {endpoint}
endpoint.position.x = 17
assert(rate(true) == nil, "Traversal outside the bounded range is unknown")
endpoint.position.x = 2
start.prototype.loader_max_belt_stack_size, force.belt_stack_size_bonus = 4, 3
start.loader_belt_stack_size_override = 2
assert(rate(true) == 30, "Output stack override caps stacked belt throughput")
start.prototype.loader_max_belt_stack_size, force.belt_stack_size_bonus = 1, 0
start.loader_belt_stack_size_override = 0
endpoint.loader_container = nil
assert(rate(true, {[belt.unit_number] = {pickup}}) == 15, "Incoming belt pickup reaches buffer-side inserter")
assert(rate(true, {[belt.unit_number] = false}) == nil, "Uncertain buffer-side inserter propagates")
start.loader_type, endpoint.loader_type = "input", "output"
start.belt_neighbours.inputs = {belt}; belt.belt_neighbours.outputs = {start}
belt.belt_neighbours.inputs = {endpoint}; endpoint.belt_neighbours.outputs = {belt}
assert(rate(false, {[belt.unit_number] = {dropper}}) == 7.5, "Outgoing loose belt drop is capped at one lane")
force.belt_stack_size_bonus = 3
assert(rate(false, {[belt.unit_number] = {dropper}}) == 30, "Outgoing stacked belt drop caps one lane at four items per slot")
force.belt_stack_size_bonus = 0
endpoint.loader_container = chest
assert(rate(false) == 15, "Reverse-direction native endpoint supplies the wagon")
-- A real docking observation outranks approximation at the edge of a wagon.
wagon.unit_number = 12
start.loader_container = wagon
local berth = {}
assert(Loader.faces_wagon(start, wagon, nil, true, false, berth))
assert(next(berth) == nil, "Docked inspection must not create a saved loader table")
local loaders, previous = {}, entity(1, "loader")
previous.loader_type, previous.position = "input", {x = 10, y = 0}
Loader.remember(loaders, previous, wagon)
berth.loaders = loaders
local saved = loaders[start.unit_number]
assert(Loader.faces_wagon(start, wagon, nil, true, false, berth))
assert(berth.loaders == loaders and loaders[start.unit_number] == saved and saved.x == 10,
  "Docked inspection must not replace a saved loader observation")
Loader.remember(loaders, start, wagon)
start.loader_container = nil
assert(Loader.faces_wagon(start, wagon, box, false, false, berth))
start.position.x = 10
assert(not Loader.faces_wagon(start, wagon, box, false, false, berth))
start.position.x = 0

local shared = {arms = {}}
assert(Loader.rate(start, buffers, "iron-plate", false, shared) == 15)
assert(Loader.rate(start, buffers, "iron-plate", false, shared) == nil,
  "Two wagon endpoints must not claim the full throughput of one belt twice")
assert(Loader.rate(belt, buffers, "iron-plate", false, {arms = {}}, {arm(13, 1, 1, 1 / 36)}) == 60 / 38,
  "A wagon-side inserter on a chest loader's belt is capped by its swing")

start.loader_type, endpoint.loader_type = "output", "input"
connect(start, belt); connect(belt, endpoint)
belt.belt_neighbours.inputs = {}
for _, bonus in ipairs({0, 3}) do
  force.belt_stack_size_bonus = bonus
  local lane = 7.5 * (1 + bonus)
  assert(Loader.rate(belt, buffers, "iron-plate", true, {arms = {}}, {dropper}) == lane,
    "Wagon inserter to buffer loader uses one lane at the drop height")
  assert(Loader.rate(belt, buffers, "iron-plate", true, {arms = {[belt.unit_number] = {pickup}}}, {dropper}) == nil,
    "Two alternative buffer endpoints are uncertain")
  endpoint.loader_container = nil
  assert(Loader.rate(belt, buffers, "iron-plate", true, {arms = {[belt.unit_number] = {pickup}}}, {dropper}) == lane,
    "Wagon inserter to buffer inserter uses the same stacked lane cap")
  endpoint.loader_container = chest
end
belt.prototype.belt_speed = 0.125
endpoint.loader_container = nil
local slow_pickup = arm(14, 12, 1, 0.025)
assert(Loader.rate(belt, buffers, "iron-plate", true, {arms = {[belt.unit_number] = {slow_pickup}}}, {dropper})
  == 720 / 44, "Stacked pickup uses one tick per stack when pickup is the bottleneck")
for _, reduce in ipairs({false, true}) do
  partial.prototype.grab_less_to_match_belt_stack = reduce
  local estimate, reason = Loader.rate(belt, buffers, "iron-plate", true, {arms = {[belt.unit_number] = {slow_pickup}}}, {partial})
  assert(estimate == nil and reason == "cells-handoff-partial-stack", "Partial hand propagates to the receiving estimate")
end

local middle = entity(4, "transport-belt")
connect(belt, middle); connect(middle, endpoint)
endpoint.loader_container = chest
dropper.drop_target = belt
feeders = {dropper}
local function inserter_run()
  return Loader.rate(belt, buffers, "iron-plate", true, {arms = {}}, {dropper})
end
assert(inserter_run() > 0, "Exclude the registered wagon feeder from the competing feed check")
for _, tile in ipairs({belt, middle}) do
  feeders[2] = {drop_target = tile, pickup_target = {unit_number = 999}}
  local estimate, reason = inserter_run()
  assert(estimate == nil and reason == "cells-handoff-belt-shared", "Ignore no unregistered feed along the belt run")
end
feeders[2] = {type = "mining-drill", drop_target = middle}
assert(inserter_run() == nil, "A drill feeding the same belt also defeats lane exclusivity")
feeders[2] = nil
prototypes.max_inserter_reach_distance = Layout.margin
assert(inserter_run() == nil, "An inserter beyond the supported scan reach leaves exclusivity unknown")
prototypes.max_inserter_reach_distance = 2
connect(start, belt)
assert(inserter_run() == nil, "The capacity of an externally fed wagon-end belt is unknown")
print("CELL TRAIN LOADERS PASS")
