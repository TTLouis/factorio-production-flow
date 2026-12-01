defines = {wire_connector_id = {circuit_red = 1, circuit_green = 2}}
local collect = require("scripts.cell_train_buffer_arms")
local force, arms = {}, {}
local surface = {find_entities_filtered = function(query)
  assert(query.type == "inserter" and query.force == force)
  return arms
end}
local function entity(id, kind)
  return {unit_number = id, type = kind, valid = true, surface = surface, force = force,
    bounding_box = {left_top = {x = 0, y = 0}, right_bottom = {x = 1, y = 1}}}
end
local chest, another, belt = entity(1, "container"), entity(2, "logistic-container"), entity(3, "transport-belt")
local proto = {get_inserter_rotation_speed = function() return 0.5 end,
  get_inserter_extension_speed = function() return 0.5 end}
local function arm(id)
  local e = entity(id, "inserter")
  e.position, e.pickup_position, e.drop_position = {x = 0, y = 0}, {x = -1, y = 0}, {x = 1, y = 0}
  e.pickup_target, e.drop_target = belt, chest
  e.prototype, e.inserter_target_pickup_count = proto, 1
  e.get_circuit_network = function() return nil end
  return e
end
local one, two = arm(4), arm(5)
arms = {one}
local buffers = {[1] = chest, [2] = another}
assert(collect(buffers, "iron-plate", true)[3][1] == one, "Belt pickup supplies registered chest")
assert(collect(buffers, "iron-plate", false)[3] == nil, "Direction is explicit")
arms = {one, two}
assert(#collect(buffers, "iron-plate", true)[3] == 2, "Overlapping chest searches deduplicate arms")
one.get_circuit_network = function() return {} end
assert(collect(buffers, "iron-plate", true)[3] == false, "Circuit control is uncertain")
one.get_circuit_network = function() return nil end
one.disabled_by_script = true
assert(collect(buffers, "iron-plate", true)[3] == false, "A script-disabled pickup makes the belt endpoint uncertain")
one.disabled_by_script = false
one.use_filters, one.filter_slot_count, one.inserter_filter_mode = true, 1, "whitelist"
one.get_filter = function() return {name = "copper-plate"} end
arms = {one}
assert(collect(buffers, "iron-plate", true)[3] == nil, "Other item filter excludes arm")
one.get_filter = function() return {name = "iron-plate", quality = "normal"} end
assert(collect(buffers, "iron-plate", true)[3] == false, "Quality-filtered arm is uncertain")
one.inserter_filter_mode = "blacklist"
one.get_filter = function() return {name = "iron-plate", quality = "rare", comparator = "="} end
assert(collect(buffers, "iron-plate", true)[3] == false,
  "An iron quality blacklist must mark the endpoint unknown instead of excluding it")
one.get_filter = function() return {name = "copper-plate", quality = "rare", comparator = "="} end
assert(collect(buffers, "iron-plate", true)[3][1] == one, "A different item's quality filter does not affect iron")
one.get_filter = function() return {quality = "rare", comparator = "="} end
assert(collect(buffers, "iron-plate", true)[3] == false, "A quality-only blacklist can match iron")
one.inserter_filter_mode = "whitelist"
assert(collect(buffers, "iron-plate", true)[3] == false, "A quality-only whitelist can match iron")
one.use_filters = false
one.pickup_target, one.drop_target = chest, belt
two.pickup_target, two.drop_target = chest, belt
assert(collect(buffers, "iron-plate", false)[3][1] == one, "Chest feeds belt")
one.disabled_by_script = true
assert(collect(buffers, "iron-plate", false)[3] == false, "A script-disabled drop makes the belt endpoint uncertain")
one.disabled_by_script = false
arms = {one, two}
assert(collect(buffers, "iron-plate", false)[3] == false, "Multiple belt drops have ambiguous lane overlap")
proto.inserter_max_belt_stack_size = 2
arms = {one}
assert(collect(buffers, "iron-plate", false)[3][1] == one, "Stack-capable belt drop reaches the rate model")
one.pickup_target, one.drop_target = belt, chest
assert(collect(buffers, "iron-plate", true)[3][1] == one, "A stack-capable belt pickup reaches the rate model")
print("CELL TRAIN BUFFER ARMS PASS")
