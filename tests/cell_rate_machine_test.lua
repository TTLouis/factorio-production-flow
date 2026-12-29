local Cells = require("scripts.cells")
local Flow = require("scripts.cell_flow")
local Linear = require("scripts.cell_rate_linear")
local MachineRate = require("scripts.cell_rate_machine")
local Capacity = require("scripts.cell_capacity")

local ore, plate, gear, scrap = "item/ore", "item/plate", "item/gear", "item/scrap"
local fuel, missing = "item/fuel", "item/missing"
local force = {}
game = { forces = { player = force } }
prototypes = { item = { fuel = { name = "fuel", fuel_value = 120, fuel_categories = {"chemical"} } } }
storage = { graph = { recipes = {} }, cell_burner_prototypes = {} }

local function recipe(name, inputs, outputs, productivity)
  local r = { energy = 1, ingredients = {}, products = {}, max_productivity = productivity }
  for key, amount in pairs(inputs) do r.ingredients[#r.ingredients + 1] = { key = key, amount = amount } end
  for key, amount in pairs(outputs) do
    r.products[#r.products + 1] = { key = key, amount = amount, prod = amount }
  end
  storage.graph.recipes[name] = r
  return r
end

local function machine(unit, name, speed, bonus, research)
  return { unit_number = unit, name = "assembler", valid = true, type = "assembling-machine",
    force = force, surface_index = 1, crafting_speed = speed, productivity_bonus = bonus,
    get_recipe = function() return name and {name = name, productivity_bonus = research} end }
end

local function near(value, expected)
  assert(value and math.abs(value - expected) < 1e-7, tostring(value) .. " expected " .. expected)
end

recipe("smelt", {[ore] = 1}, {[plate] = 1})
recipe("gears", {[plate] = 2}, {[gear] = 1})
local record = { surface_index = 1, ports = { inputs = {[ore] = true}, outputs = {[gear] = true} } }
local smelter, assembler = machine(30, "smelt", 2), machine(12, "gears", 2)
record.members = {[30] = smelter, [12] = assembler}

local result = MachineRate.calculate(record)
assert(result.status == "ok" and #result.rows == 2 and #result.recipes == 2)
near(result.net[ore], -2)
near(result.net[gear], 1)
near(result.net[plate], 0)
assert(result.bottlenecks[1].key == plate and not result.bottlenecks[1].missing)
assert(result.rows[1].key == gear and result.rows[1].side == "outputs")
near(result.rows[1].raw_out, 2)
near(result.rows[1].balanced, 1)
near(result.rows[1].gap, 1)
assert(result.rows[2].key == ore and result.rows[2].side == "inputs")

smelter.crafting_speed = 8
result = MachineRate.calculate(record)
near(result.net[ore], -4)
near(result.net[gear], 2)
near(result.net[plate], 0)
near(result.recipes[2].max_cps, 8)
near(result.recipes[2].balanced_cps, 4)
near(result.recipes[2].inputs[1].raw, 8)
near(result.recipes[2].inputs[1].balanced, 4)
near(Flow.boundary_rates(record, "capacity", 60, record.ports)[ore], -4)
near((Cells.boundary_flows(record.members, record.ports.inputs))[ore], -8)

local original_solve = Linear.solve
for _, reason in ipairs({"complex", "infeasible", "unbounded", "numerical", "invalid"}) do
  Linear.solve = function() return nil, reason end
  result = MachineRate.calculate(record)
  assert(result.status == (reason == "invalid" and "numerical" or reason) and result.reason == reason)
  assert(result.net == nil and result.rows[1].balanced == nil and result.recipes[1].outputs[1].raw > 0)
  assert(not MachineRate.net(record))
  local net, meta = Flow.boundary_rates(record, "capacity", 60, record.ports)
  assert(net == nil and meta.reason == reason and Flow.capacity_warning(meta))
end
Linear.solve = original_solve

record.members = {[12] = assembler}
record.ports.inputs[missing] = true
result = MachineRate.calculate(record)
near(result.net[gear], 0)
near(result.recipes[1].balanced_cps, 0)
assert(result.bottlenecks[1].key == plate and result.bottlenecks[1].missing)
assert(result.rows[2].key == missing and result.rows[2].balanced == 0)
assert(result.rows[3].key == ore and result.rows[3].balanced == 0)

-- Both targets compete for plates. The first pass meets the same fraction
-- of each, and a third output with independent supply uses its spare capacity.
local other = "item/other"
recipe("scrap", {[plate] = 1}, {[scrap] = 1})
recipe("other", {[ore] = 1}, {[other] = 1})
record.ports.outputs = {[gear] = true, [scrap] = true, [other] = true}
smelter.crafting_speed = 3
record.members = {[30] = smelter, [12] = assembler, [3] = machine(3, "scrap", 2), [4] = machine(4, "other", 5)}
result = MachineRate.calculate(record)
near(result.net[gear], 0.9)
near(result.net[scrap], 1.2)
near(result.net[other], 5)
near(result.net[ore], -8)

-- Returned catalyst receives no productivity; a recycler supplies the missing part.
local catalyst = recipe("catalyst", {[ore] = 1, [plate] = 2}, {[gear] = 2, [plate] = 1, [scrap] = 1}, 0.5)
for _, product in ipairs(catalyst.products) do if product.key == plate then product.prod = 0 end end
recipe("recycle", {[scrap] = 1}, {[plate] = 1})
record.ports = {inputs = {[ore] = true}, outputs = {[gear] = true, [plate] = true}}
record.members = {[1] = machine(1, "catalyst", 2, 0.4, 0.2), [2] = machine(2, "recycle", 2)}
result = MachineRate.calculate(record)
near(result.net[gear], 4)
near(result.net[plate], 2 / 3)
assert(result.rows[2].key == plate)
near(result.rows[2].balanced, 2 / 3)

local burner = machine(1, "smelt", 2)
burner.name, burner.quality, burner.consumption_bonus = "burner", "rare", -0.5
burner.prototype = {get_max_energy_usage = function(quality) assert(quality == "rare"); return 4 end}
storage.cell_burner_prototypes.burner = {effectivity = 0.5, fuel_categories = {chemical = true}}
record.ports = {inputs = {[ore] = true, [fuel] = true}, outputs = {[plate] = true}}
record.members = {[1] = burner}
near(MachineRate.calculate(record).net[fuel], -2)
burner.burner = {currently_burning = {name = prototypes.item.fuel, quality = "normal"}}
record.ports.inputs[fuel] = nil
result = MachineRate.calculate(record)
assert(result.bottlenecks[1].key == fuel and result.bottlenecks[1].missing)
near(result.net[plate], 0)
recipe("make-fuel", {[ore] = 1}, {[fuel] = 1})
burner.burner = nil
record.members[2] = machine(2, "make-fuel", 3)
result = MachineRate.calculate(record)
near(result.net[fuel], 0)
near(result.net[plate], 2)
near(result.net[ore], -4)

local Intervals = require("scripts.cell_train_intervals")
local fuel2 = "item/fuel2"
prototypes.item.fuel2 = {name = "fuel2", fuel_value = 60, fuel_categories = {"chemical"}}
record.members = {[1] = burner}
local function unresolved_fuel(reason, inputs, expected_candidates)
  record.ports.inputs = inputs
  local net, meta = Flow.boundary_rates(record, "capacity", 60, record.ports)
  local unresolved = assert(meta.unresolved_burners[1])
  assert(meta.status == "ok" and unresolved.reason == reason and #unresolved.candidates == expected_candidates)
  assert(net[ore] == false and net[plate] == false and net[fuel] == false)
  assert(meta.unresolved_materials[fuel] and meta.rows[1].balanced == nil and meta.recipes[1].balanced_cps == nil)
  assert(MachineRate.calculate(record).net[fuel] == false)
  local station_ports = {inputs = {[fuel] = true}, outputs = {[plate] = true}}
  for _, side in ipairs({"inputs", "outputs"}) do
    local row = Intervals.rows(record, station_ports, side, net, 0, {}, false)[1]
    assert(row.unresolved and row.rate == nil and Intervals.required(row.rate, 100) == nil)
  end
  return unresolved
end
local ambiguous = unresolved_fuel("ambiguous", {[ore] = true, [fuel] = true, [fuel2] = true}, 2)
assert(ambiguous.candidates[1] == fuel and ambiguous.candidates[2] == fuel2)
unresolved_fuel("no_fuel", {[ore] = true}, 0)
prototypes.item.fuel.fuel_value = 0
unresolved_fuel("invalid_fuel", {[ore] = true, [fuel] = true}, 1)
prototypes.item.fuel.fuel_value = 120
storage.cell_burner_prototypes.burner.effectivity = 0
unresolved_fuel("invalid_fuel", {[ore] = true, [fuel] = true}, 1)

-- A burner can also leave downstream export capacity unknown.
record.ports.outputs = {[gear] = true}
record.members[2] = assembler
result = MachineRate.calculate(record)
assert(result.net[gear] == false and result.unresolved_materials[gear])

local heavy, light, gas = "fluid/heavy-oil", "fluid/light-oil", "fluid/petroleum-gas"
do
  local water, steam, decompressed = "fluid/water", "fluid/steam", "fluid/se-decompressing-steam"
  recipe("se-electric-boiling-steam-165", {[water] = 100}, {[steam] = 100})
  recipe("se-big-turbine-internal", {[steam] = 100}, {[steam] = 21, [decompressed] = 98})
  prototypes.fluid = { steam = {default_temperature = 15}, ["se-decompressing-steam"] = {default_temperature = 15} }
  prototypes.recipe = {
    ["se-electric-boiling-steam-165"] = {ingredients = {{type = "fluid", name = "water", amount = 100}},
      products = {{type = "fluid", name = "steam", amount = 100, temperature = 165}}},
    ["se-big-turbine-internal"] = {ingredients = {{type = "fluid", name = "steam", amount = 100, minimum_temperature = 4999}},
      products = {{type = "fluid", name = "steam", amount = 21, temperature = 500},
        {type = "fluid", name = "se-decompressing-steam", amount = 98, temperature = 5000}}},
  }
  local boiler, turbine = machine(10, "se-electric-boiling-steam-165", 1), machine(11, "se-big-turbine-internal", 1)
  local plan = { id = 1, surface_index = 1, members = {boiler, turbine},
    ports = {inputs = {[water] = true}, outputs = {[steam] = true, [decompressed] = true}} }
  near(MachineRate.calculate(plan).net[decompressed], 0)
  prototypes.recipe["se-electric-boiling-steam-165"].products[1].temperature = 5000
  assert(MachineRate.calculate(plan).net[decompressed] > 0)
  local demand = prototypes.recipe["se-big-turbine-internal"].ingredients[1]
  local supply = prototypes.recipe["se-electric-boiling-steam-165"].products[1]
  for _, exact in ipairs({true, false}) do
    demand.temperature = exact and 5000 or nil
    demand.minimum_temperature = not exact and 5000 or nil
    demand.maximum_temperature = not exact and 5000 or nil
    supply.temperature = 165
    near(MachineRate.calculate(plan).net[decompressed], 0)
    supply.temperature = 5001
    near(MachineRate.calculate(plan).net[decompressed], 0)
    supply.temperature = 5000
    assert(MachineRate.calculate(plan).net[decompressed] > 0)
  end
  supply.temperature = 165
  plan.ports.inputs[steam] = true
  assert(MachineRate.calculate(plan).net[decompressed] > 0)
  prototypes.recipe = nil
end

do
  local previous_index, previous_version = storage.cell_burner_prototypes, storage.cell_fuel_index_version
  prototypes.fluid = {
    water = { name = "water", fuel_value = 0 },
    ["light-oil"] = { name = "light-oil", fuel_value = 120 },
    ["petroleum-gas"] = { name = "petroleum-gas", fuel_value = 60 },
  }
  local fuel_box, recipe_box = {}, {}
  local source = {fluid_box = fuel_box, burns_fluid = true, effectivity = 0.5,
    minimum_input_temperature = 100, maximum_input_temperature = 200}
  local furnace = machine(2, "smelt", 2)
  furnace.name, furnace.type, furnace.fluids_count = "bob-fluid-furnace", "furnace", 2
  furnace.prototype = {fluid_energy_source_prototype = source, get_max_energy_usage = function() return 2 end}
  furnace.get_fluid_box_prototype = function(i) return i == 1 and recipe_box or { fuel_box, {} } end
  local live = {name = "light-oil", temperature = 100}
  furnace.get_fluid = function(i) return i == 1 and {name = "petroleum-gas"} or live end
  prototypes.get_entity_filtered = function() return {[furnace.name] = furnace.prototype} end
  assert(Capacity.fuel_index()[furnace.name].fluid, "A saved item-only fuel index must be refreshed")
  local plan = { id = 2, surface_index = 1, members = {furnace},
    ports = {inputs = {[ore] = true, [light] = true}, outputs = {[plate] = true}} }
  near(MachineRate.calculate(plan).net[light], -2)
  local _, fuels = Capacity.rates(plan.members, nil, plan.ports.inputs, true)
  near(fuels[light].smelt, 2)
  live.temperature = 200
  near(MachineRate.calculate(plan).net[light], -2)
  for _, temperature in ipairs({99, 201}) do
    live.temperature = temperature
    local rejected = MachineRate.calculate(plan)
    assert(rejected.net[plate] == false and rejected.unresolved_burners[1].reason == "invalid_fuel",
      "A live fuel outside the allowed temperatures must leave machine rates unresolved")
    _, fuels = Capacity.rates(plan.members, nil, plan.ports.inputs, true)
    assert(not next(fuels), "Capacity must omit estimates for an unusable live fuel")
  end
  live.temperature = 150
  plan.ports.inputs[light] = nil
  near(MachineRate.calculate(plan).net[plate], 0)
  live = nil
  local unknown = MachineRate.calculate(plan)
  assert(unknown.net[plate] == false and unknown.unresolved_burners[1].reason == "no_fuel")
  plan.ports.inputs[light], plan.ports.inputs[gas] = true, true
  assert(MachineRate.calculate(plan).unresolved_burners[1].reason == "ambiguous")
  fuel_box.filter = prototypes.fluid["light-oil"]
  near(MachineRate.calculate(plan).net[light], -2)
  prototypes.get_entity_filtered = nil
  storage.cell_burner_prototypes, storage.cell_fuel_index_version = previous_index, previous_version
end

recipe("refine", {[ore] = 1}, {[heavy] = 1, [light] = 1, [gas] = 1})
recipe("crack", {[heavy] = 1}, {[light] = 1})
record.members = {[1] = machine(1, "refine", 1)}
record.ports = {inputs = {[ore] = true}, outputs = {[gas] = true}}
result = MachineRate.calculate(record)
near(result.net[gas], 0)
assert(#result.bottlenecks == 2)
assert(result.bottlenecks[1].key == heavy and result.bottlenecks[1].surplus)
assert(result.bottlenecks[2].key == light and result.bottlenecks[2].surplus)
record.members[2] = machine(2, "crack", 1)
record.ports.outputs[light] = true
result = MachineRate.calculate(record)
near(result.net[gas], 1)
near(result.net[light], 2)
near(result.net[heavy], 0)
-- The finite internal heavy-oil outlet caps both declared exports.
record.members[2].crafting_speed = 0.25
result = MachineRate.calculate(record)
near(result.net[gas], 0.25)
near(result.net[light], 0.5)
assert(result.bottlenecks[1].key == heavy and result.bottlenecks[1].surplus)

recipe("blocked", {[plate] = 1, [missing] = 1}, {[gear] = 1})
recipe("standalone-gear", {[ore] = 1}, {[gear] = 1})
record.members = {[1] = machine(1, "smelt", 1), [2] = machine(2, "blocked", 1), [3] = machine(3, "standalone-gear", 1)}
record.ports.outputs = {[plate] = true, [gear] = true}
result = MachineRate.calculate(record)
near(result.net[plate], 1)
near(result.net[gear], 1)

-- Three exports on a separate supply pin the common floor at one third.
-- The first two exports then tie in Phase 2, with room to shift the split.
local common, trade_a, trade_b, feed = "item/common", "item/trade-a", "item/trade-b", "item/feed"
recipe("supply", {[ore] = 1}, {[common] = 1})
recipe("common-a", {[common] = 1}, {[trade_a] = 1})
recipe("common-b", {[common] = 1}, {[trade_b] = 1})
recipe("feed", {[ore] = 1}, {[feed] = 1})
record.members = {[1] = machine(1, "common-a", 1), [2] = machine(2, "common-b", 1),
  [3] = machine(3, "supply", 1), [4] = machine(4, "feed", 1)}
record.ports.outputs = {[trade_b] = true, [trade_a] = true}
for i = 1, 3 do
  local name, product = "floor-" .. i, "item/floor-" .. i
  recipe(name, {[feed] = 1}, {[product] = 1})
  record.members[i + 4] = machine(i + 4, name, 1)
  record.ports.outputs[product] = true
end
local chosen
local groups, targets = 7, 5
Linear.solve = function(count, constraints, objective, budget)
  local value, plan, duals = original_solve(count, constraints, objective, budget)
  -- The first two group variables are common-a/common-b. The Phase 2
  -- objective uses only target variables (the total target fraction).
  if count == groups + 1 + targets and objective[groups + 2] == 1 then chosen = plan end
  return value, plan, duals
end
result = MachineRate.calculate(record)
Linear.solve = original_solve
assert(chosen and math.abs(chosen[1] - chosen[2]) > 0.3, "Phase 2 must resolve a genuine tie")
near(result.net[trade_a], chosen[1])
near(result.net[trade_b], chosen[2])
near(result.net[trade_a] + result.net[trade_b], 1)
assert(result.net[trade_a] >= 1 / 3 - 1e-7 and result.net[trade_b] >= 1 / 3 - 1e-7)
local repeated = MachineRate.calculate(record)
near(repeated.net[trade_a], result.net[trade_a])
near(repeated.net[trade_b], result.net[trade_b])

record.ports = {inputs = {}, outputs = {}}
record.members = {[1] = machine(1, "smelt", 1)}
result = MachineRate.calculate(record)
assert(#result.rows == 0)
near(result.net[ore], 0)
near(result.net[plate], 0)
record.ports = nil
result = MachineRate.calculate(record)
assert(#result.rows == 2 and result.rows[1].key == plate and result.rows[2].key == ore)
near(result.net[ore], -1)
near(result.net[plate], 1)
assert(#MachineRate.calculate(record, nil, {inputs = {}, outputs = {}}).rows == 0)

recipe("consume", {[ore] = 2}, {})
record.ports = {inputs = {[ore] = true}, outputs = {}}
record.members = {}
for unit = 1, 3000 do record.members[unit] = machine(unit, "consume", 1) end
result = MachineRate.calculate(record)
assert(#result.recipes == 1 and result.recipes[1].count == 3000)
near(result.net[ore], -6000)
assert(result.rows[1].key == ore and result.rows[1].side == "inputs")

record.members = {[1] = machine(1, nil, 1), [2] = machine(2, "smelt", 0)}
record.ports.outputs[gear] = true
result = MachineRate.calculate(record)
assert(result.status == "ok" and #result.recipes == 0)
assert(#result.rows == 2 and result.rows[1].balanced == 0 and next((MachineRate.net(record))) == nil)

local function linear(constraints, objective)
  return Linear.solve(1, constraints, objective or {1}, {left = 1000})
end
local value, plan, duals = linear({{coeffs = {1}, limit = 1}, {coeffs = {1e12}, limit = 1e12 - 5000}})
assert(value < 1 and plan[1] * 1e12 <= 1e12 - 5000 and math.abs(duals[2] - 1e-12) < 1e-20)
for _, rates in ipairs({{1e12, 1}, {1e12, 0.05}, {1e12, 1e-3}, {1e12, 1e-6}, {1e15, 1}}) do
  value, plan = Linear.solve(2, {
    {coeffs = {1, 0}, limit = 1},
    {coeffs = {0, 1}, limit = 1},
    {coeffs = rates, limit = rates[1]},
  }, {1, 1}, {left = 1000})
  assert(value and plan[1] < 1 and plan[2] == 1)
  assert(rates[1] * plan[1] + rates[2] * plan[2] <= rates[1])
end
for _, rate in ipairs({0.05, 1e-6}) do
  value, plan, duals = Linear.solve(2, {
    {coeffs = {1}, limit = 1},
    {coeffs = {[2] = 1}, limit = 1},
    {coeffs = {1e12, rate}, limit = 0},
  }, {1, 1}, {left = 1000})
  assert(value == 0 and (plan[1] or 0) == 0 and (plan[2] or 0) == 0)
  near(duals[3], 1 / rate)
end

-- The equality forces y to zero, then the earlier mixed row forces x to zero.
local propagated = {{coeffs = {1, -2}, limit = 0}, {coeffs = {[2] = -1}, limit = 0, eq = true}}
value, plan, duals = Linear.solve(2, propagated, {1, 1}, {left = 1000})
assert(value == 0 and duals[1] == 1 and duals[2] == -3)
propagated[3] = {coeffs = {1}, limit = 1, eq = true}
local impossible, failure = Linear.solve(2, propagated, {1, 1}, {left = 1000})
assert(impossible == nil and failure == "infeasible")

recipe("mixed-scale-large", {}, {[gear] = 1, [scrap] = 1e12})
recipe("mixed-scale-small", {}, {[plate] = 1, [scrap] = 0.05})
recipe("mixed-scale-sink", {[scrap] = 1}, {[plate] = 1})
local mixed_ports = {inputs = {}, outputs = {[gear] = true, [plate] = true}}
local large = machine(1, "mixed-scale-large", 1, 0)
for _, small in ipairs({"mixed-scale-small", "mixed-scale-sink"}) do
  local mixed = MachineRate.calculate(record, {[1] = large, [2] = machine(2, small, 1, 0)}, mixed_ports)
  assert(mixed.status == "ok", "Mixed-scale coproduct balance: " .. tostring(mixed.reason))
  if small == "mixed-scale-small" then
    assert(mixed.recipes[1].balanced_cps == 0 and mixed.recipes[2].balanced_cps == 0)
    assert(#mixed.bottlenecks == 1 and mixed.bottlenecks[1].key == scrap and mixed.bottlenecks[1].surplus)
  else
    assert(mixed.recipes[1].balanced_cps == 1e-12 and mixed.recipes[2].balanced_cps == 1)
  end
  assert(mixed.net[scrap] == 0)
end

value, plan = linear({{coeffs = {1e-9}, limit = 0}})
assert(value == 0 and (plan[1] or 0) == 0)
for _, invalid in ipairs({0/0, math.huge, -math.huge}) do
  local function rejected(v, reason) assert(v == nil and reason == "invalid") end
  rejected(linear({{coeffs = {invalid}, limit = 1}}))
  rejected(linear({{coeffs = {1}, limit = invalid}}))
  rejected(linear({{coeffs = {1}, limit = 1}}, {invalid}))
end
local _, reason = linear({{coeffs = {0}, limit = -1e-15}})
assert(reason == "infeasible")
_, reason = linear({{coeffs = {0}, limit = 1e-10, eq = true}})
assert(reason == "infeasible")
assert(linear({{coeffs = {0}, limit = -1e-13, eq = true}, {coeffs = {1}, limit = 1}}) == 1)
print("CELL RATE MACHINE PASS")

do
  local Balance = require("scripts.balance")
  local ForceScope = require("scripts.force_scope")
  local finished, outside = "item/finished", "item/outside"
  recipe("finish", {[gear] = 1}, {[finished] = 1})
  recipe("outside", {}, {[outside] = 1})
  assert(#Balance.cell_rows(1) == 0 and #Balance.cell_rows(1, true) == 0)

  local shared = machine(101, "smelt", 5, 0.2)
  local internal = machine(102, "gears", 1)
  local receiver = machine(103, "gears", 2)
  local finisher = machine(104, "finish", 1.75)
  local away = machine(105, "outside", 10)
  away.surface_index = 2
  local other_force = {index = 2, name = "other"}
  local other_team = machine(106, "outside", 3)
  other_team.force = other_force
  local removed = {unit_number = 107, valid = false}
  local draft_only = machine(108, "outside", 25)
  local no_recipe = machine(109, nil, 1)
  local records = {
    [20] = {surface_index = 1, members = {[101] = shared, [103] = receiver, [104] = finisher},
      ports = {inputs = {[plate] = true, [gear] = true}, outputs = {[finished] = true}}},
    [10] = {surface_index = 1, members = {[101] = shared, [102] = internal, [105] = away,
        [106] = other_team, [107] = removed, [109] = no_recipe},
      ports = {inputs = {[ore] = true}, outputs = {[plate] = true, [ore] = true}}},
    [11] = {surface_index = 1, parent_id = 10, members = {[102] = internal},
      ports = {inputs = {[plate] = true}, outputs = {[gear] = true}}},
    [30] = {surface_index = 2, members = {[105] = away}},
  }
  storage.production_cells = {records = records, drafts = {{members = {[108] = draft_only}}}}
  storage.force_production = {[2] = {force = other_force,
    production_cells = {records = {{surface_index = 1, members = {[106] = other_team}}}}}}

  local function by_key(rows, details)
    local result = {}
    for _, row in ipairs(rows) do
      assert(not result[row.key])
      assert(row.trend == nil and row.eta == nil)
      if not details then assert(row.stock == nil and row.pu == nil and row.cu == nil) end
      result[row.key] = row
    end
    return result
  end

  local all = Balance.cell_rows(1)
  local rows = by_key(all)
  assert(#all == 4 and all[1].key == ore and all[1].status == "deficit")
  near(rows[ore].cons, 5)
  near(rows[ore].netp, -1)
  near(rows[plate].prod, 6)
  near(rows[plate].cons, 6)
  assert(rows[plate].status == "ok")
  near(rows[gear].prod, 3)
  near(rows[gear].cons, 1.75)
  near(rows[gear].net, 1.25)
  assert(rows[gear].status == "surplus" and not rows[outside])

  local ports = by_key(Balance.cell_rows(1, true))
  near(ports[ore].cons, 5)
  near(ports[ore].prod, 0)
  near(ports[plate].prod, 4)
  near(ports[plate].cons, 4)
  assert(ports[plate].status == "ok" and not ports[gear] and not ports[outside])
  near(ports[finished].prod, 1.75)
  near(by_key(Balance.cell_rows(2, true))[outside].prod, 10)
  assert(#Balance.cell_rows(3) == 0 and #Balance.cell_rows(3, true) == 0)
  for _, ports_only in ipairs({false, true}) do
    local scoped = ForceScope.run(other_force, Balance.cell_rows, 1, ports_only)
    assert(#scoped == 1 and scoped[1].key == outside and scoped[1].prod == 3)
  end

  local Sampler = require("scripts.sampler")
  local saved_sources, saved_rates = Sampler.rate_sources, Sampler.cell_rates
  local bins, sources, covered = {}, 0, true
  local recorded_only = "item/recorded-only"
  local old_process = recipe("old-process", {[ore] = 2}, {[recorded_only] = 3})
  records[20].ports.outputs[recorded_only] = true
  records[10].since, records[20].since = 25, 50
  Sampler.rate_sources = function(sidx, period)
    assert(sidx == 1 and period == 60)
    sources = sources + 1
    return bins, 3
  end
  Sampler.cell_rates = function(id, sidx, period, since, exclusive, input_bins, start)
    assert((id == 10 or id == 20) and sidx == 1 and period == 60 and since == records[id].since)
    assert(exclusive and input_bins == bins and start == 3)
    if id == 10 then return {gears = {normal_cps = 0.25, cps = 3}}, 60 end
    return {gears = {normal_cps = 1, cps = 2}, ["old-process"] = {normal_cps = 0.25, cps = 0.75}}, covered and 30 or 0
  end

  defines = {inventory = {chest = 1}}
  prototypes.item.gear, prototypes.item.finished, prototypes.item.plate = {name = "gear"}, {name = "finished"}, {name = "plate"}
  prototypes.fluid = {["heavy-oil"] = {name = "heavy-oil"}}
  local surface = {index = 1}
  local function chest(unit, contents, free, item_name, quality)
    return {unit_number = unit, type = "container", valid = true, force = force, surface = surface,
      get_inventory = function(which)
        assert(which == defines.inventory.chest)
        return {get_contents = function() return contents end, get_insertable_count = free and function(item)
          assert(item.name == item_name and item.quality == quality)
          return free
        end}
      end}
  end
  local function stop(unit, name, buffers)
    return {entity = {unit_number = unit, type = "train-stop", valid = true, force = force, surface = surface,
      backer_name = name}, role = "export", buffers = buffers}
  end
  local mixed = chest(301, {{name = "plate", quality = "normal", count = 5}, {name = "plate", quality = "rare", count = 7}})
  local finish_products = storage.graph.recipes.finish.products
  finish_products[#finish_products + 1] = {key = heavy, amount = 1, prod = 1}
  local tank = setmetatable({unit_number = 302, type = "storage-tank", valid = true, force = force, surface = surface,
    prototype = {fluidbox_prototypes = {{}}}, get_fluid_contents = function() return {["heavy-oil"] = 13.5} end,
    get_fluid_capacity = function(index) assert(index == 1); return 13.5 end},
    {__index = function(_, key) error("Unsupported LuaEntity member: " .. key) end})
  local foreign = chest(303, {{name = "plate", count = 17}})
  foreign.force = other_force
  records[11].stops = {
    [201] = stop(201, "[item=gear]", {[301] = mixed, [303] = foreign}),
    [202] = stop(202, "[item=gear]", {[304] = chest(304, {})}),
    [203] = stop(203, "[item=finished]", {[302] = tank}),
  }
  records[20].stops = {[205] = stop(205, "Unrelated", {[301] = mixed, [305] = chest(305, {{name = "outside", count = 1}})})}
  local measured = by_key(Balance.cell_rows(1, false, 60), true)
  assert(sources == 1 and measured[ore].cu == nil and measured[plate].pu == nil)
  near(measured[plate].cu, 1.25 / 3)
  near(measured[gear].pu, 1.25 / 3)
  near(measured[finished].pu, 0)
  near(measured[plate].stock, 12)
  near(measured[gear].stock, 0)
  near(measured[heavy].stock, 13.5)
  assert(measured[finished].stock == nil and measured[ore].stock == nil)
  local measured_ports = by_key(Balance.cell_rows(1, true, 60), true)
  assert(sources == 2 and measured_ports[plate].pu == nil and not measured_ports[gear])
  near(measured_ports[plate].cu, 0.5)
  near(measured_ports[plate].stock, 12)

  local observed = by_key(Balance.cell_rows(1, false, 60, true), true)
  assert(sources == 3 and not observed[plate].pu and observed[plate].prod == 0)
  near(observed[plate].cons, 2.5)
  near(observed[gear].prod, 5)
  near(observed[recorded_only].prod, 2.25)
  near(observed[ore].cons, 0.5)
  assert(observed[recorded_only].pu == nil, "A recorded recipe can outlast its current capacity")
  assert(observed[finished].prod == 0 and observed[finished].netp == 0 and observed[finished].pu == 0
    and observed[finished].activity_status == "starved", "Recorded idle capacity must keep its row and activity")
  near(observed[plate].stock, 12)
  local observed_ports = by_key(Balance.cell_rows(1, true, 60, true), true)
  near(observed_ports[plate].cons, 2)
  near(observed_ports[recorded_only].prod, 2.25)
  assert(not observed_ports[gear] and not observed_ports[ore] and observed_ports[finished].prod == 0)
  old_process.products[2] = {key = plate, amount = 1, prod = 1}
  observed_ports = by_key(Balance.cell_rows(1, true, 60, true), true)
  near(observed_ports[plate].cons, 1.25)
  assert(observed_ports[plate].prod == 0, "Net each cell before summing its configured input and output rates")
  old_process.products[2] = nil
  local members = records[20].members
  records[20].members = {}
  observed = by_key(Balance.cell_rows(1, false, 60, true), true)
  near(observed[recorded_only].prod, 2.25)
  records[20].members = members

  covered = false
  measured = by_key(Balance.cell_rows(1, false, 60), true)
  assert(measured[finished].pu == nil and measured[gear].pu == nil and measured[plate].cu == nil)
  assert(not measured[finished].activity_status and not measured[gear].activity_status)
  near(measured[plate].stock, 12)
  observed = by_key(Balance.cell_rows(1, false, 60, true), true)
  assert(not observed[finished] and not observed[recorded_only], "Unrecorded contributions must not look idle")
  near(observed[gear].prod, 3)
  near(observed[plate].cons, 0.5)

  covered = true
  local plate_input = stop(206, "[item=plate]", {[306] = chest(306, {}, 80, "plate", "normal")})
  plate_input.role = "import"
  local finished_output = stop(207, "[item=finished]", {
    [307] = chest(307, {{name = "finished", quality = "rare", count = 17}}, 0, "finished", "rare"),
  })
  records[11].stops = {[207] = finished_output}
  records[20].stops = {[206] = plate_input}
  local signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].status == "ok" and signals[plate].activity_status == "limited")
  assert(signals[plate].stock == 0 and signals[plate].stock_max == 80)
  assert(signals[finished].stock == 17 and signals[finished].stock_max == 17)
  assert(signals[finished].activity_status == "starved", "A full buffer in another cell cannot explain measured activity")
  records[11].stops, records[20].stops[207] = {}, finished_output
  local tank_output = stop(208, "[fluid=heavy-oil]", {[302] = tank})
  records[20].stops[208] = tank_output
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[finished].activity_status == "overbuilt" and signals[heavy].activity_status == "overbuilt")
  near(signals[heavy].stock_max, 13.5)

  plate_input.role, finished_output.role = "both", "both"
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].activity_status == "limited" and signals[plate].stock == 0 and signals[plate].stock_max == 80,
    "Both with a clear input must match Import")
  assert(signals[finished].activity_status == "overbuilt" and signals[finished].stock == 17 and signals[finished].stock_max == 17,
    "Both with a clear output must match Export")
  records[20].ports.outputs[plate] = true
  local cargo = {{kind = "item", name = "plate", quality = "normal", count = 10}}
  local history, saved_rail = {{unloaded = cargo, loaded = {}}}, storage.cell_rail
  storage.cell_rail = {history = {[206] = {rows = history}}}
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].activity_status == "starved" and signals[plate].stock == 0 and signals[plate].stock_max == 80,
    "Both with an input and output port for the same material must keep its direction unknown")
  records[20].ports.outputs[plate], records[20].ports.inputs[plate] = nil, nil
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].activity_status == "limited", "Recorded unloading supplies direction when no port is configured")
  history[2] = {unloaded = {}, loaded = cargo}
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].activity_status == "starved", "Recorded cargo moving both ways leaves direction unknown")
  storage.cell_rail, records[20].ports.inputs[plate] = saved_rail, true
  plate_input.role, finished_output.role = "import", "export"
  print("BALANCE BOTH STOP BUFFER DIRECTION PASS")

  tank.prototype.fluidbox_prototypes = {{}, {}}
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[heavy].stock == 13.5 and signals[heavy].stock_max == nil and signals[heavy].activity_status == "starved")

  records[20].stops[209] = stop(209, "[item=plate]", {[301] = mixed})
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].stock == 12 and not signals[plate].stock_max, "Mixed qualities provide stock without a maximum")
  plate_input.entity.backer_name = "[item=plate] [item=gear]"
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[plate].activity_status == "starved", "An ambiguous buffer cannot identify an input shortage")
  plate_input.entity.backer_name = "[item=plate]"
  finished_output.buffers[309] = {valid = false}
  signals = by_key(Balance.cell_rows(1, true, 60), true)
  assert(signals[finished].stock == 17 and not signals[finished].stock_max and signals[finished].activity_status == "starved")

  local full_gear = stop(210, "[item=gear]", {
    [310] = chest(310, {{name = "gear", count = 10}}, 0, "gear", "normal"),
  })
  local empty_gear = stop(211, "[item=gear]", {[311] = chest(311, {}, 10, "gear", "normal")})
  empty_gear.role = "import"
  records[11].stops, records[20].stops = {[210] = full_gear}, {[211] = empty_gear}
  signals = by_key(Balance.cell_rows(1, false, 60), true)
  assert(signals[gear].stock == 10 and signals[gear].stock_max == 20)
  assert(signals[gear].activity_status == "starved", "Conflicting low-activity evidence must remain generic")
  Sampler.rate_sources, Sampler.cell_rates = saved_sources, saved_rates

  shared.crafting_speed = 5.004
  assert(by_key(Balance.cell_rows(1))[plate].status == "ok")
  shared.crafting_speed = 5.01
  assert(by_key(Balance.cell_rows(1))[plate].status == "surplus")
  records[20].ports.inputs[plate] = nil
  local edited = by_key(Balance.cell_rows(1, true))
  assert(edited[plate].cons == 0 and edited[plate].status == "surplus")
  records[30].ports = {inputs = {}, outputs = {}}
  assert(#Balance.cell_rows(2, true) == 0 and #Balance.cell_rows(2) == 1)

  burner.surface_index = 3
  records[40] = {surface_index = 3, members = {[burner.unit_number] = burner},
    ports = {inputs = {[ore] = true, [fuel] = true}, outputs = {[plate] = true}}}
  storage.cell_burner_prototypes.burner.effectivity = 0.5
  for _, ports_only in ipairs({false, true}) do
    local fueled = by_key(Balance.cell_rows(3, ports_only))
    near(fueled[fuel].cons, 2)
  end
  burner.burner = {currently_burning = {name = prototypes.item.fuel2, quality = "normal"}}
  near(by_key(Balance.cell_rows(3))[fuel2].cons, 4)
  assert(not by_key(Balance.cell_rows(3, true))[fuel2])
  burner.burner = nil
  local second_burner = machine(110, "smelt", 2)
  second_burner.surface_index, second_burner.name, second_burner.quality = 3, burner.name, burner.quality
  second_burner.prototype, second_burner.consumption_bonus = burner.prototype, burner.consumption_bonus
  records[41] = {surface_index = 3, members = {[110] = second_burner},
    ports = {inputs = {[ore] = true, [fuel2] = true}, outputs = {[plate] = true}}}
  for _, ports_only in ipairs({false, true}) do
    local fueled = by_key(Balance.cell_rows(3, ports_only))
    near(fueled[fuel].cons, 2)
    near(fueled[fuel2].cons, 4)
  end
  Sampler.rate_sources = function() return {}, 0 end
  Sampler.cell_rates = function() return {smelt = {normal_cps = 1, cps = 1}}, 60 end
  for _, ports_only in ipairs({false, true}) do
    local sampled_burner = by_key(Balance.cell_rows(3, ports_only, 60, true), true)
    near(sampled_burner[plate].prod, 2)
    assert(not sampled_burner[fuel] and not sampled_burner[fuel2], "Measured crafts do not estimate fuel consumption")
  end
  Sampler.rate_sources, Sampler.cell_rates = saved_sources, saved_rates

  recipe("tiny-residual", {[heavy] = 1}, {[heavy] = 1 + 1e-7})
  local tiny = machine(111, "tiny-residual", 1)
  tiny.surface_index = 4
  records[42] = {surface_index = 4, members = {[111] = tiny}, ports = {inputs = {}, outputs = {[heavy] = true}}}
  assert(#Balance.cell_rows(4) == 1 and #Balance.cell_rows(4, true) == 0)
  print("BALANCE CELL CAPACITY PASS")
end

do
  local Balance, Sampler = require("scripts.balance"), require("scripts.sampler")
  recipe("ore-line", {[ore]=100}, {[plate]=1, [scrap]=0.5})
  recipe("coal-line", {[fuel]=1}, {[plate]=1})
  local records = {}
  for id = 1, 5 do
    local ore_machine, coal_machine = machine(200 + id * 2, "ore-line", 1), machine(201 + id * 2, "coal-line", 1)
    local surface = id == 5 and 2 or 1
    ore_machine.surface_index, coal_machine.surface_index = surface, surface
    records[id] = {id=id, surface_index=surface, name="Smelter", since=id * 10,
      members={[ore_machine.unit_number]=ore_machine, [coal_machine.unit_number]=coal_machine},
      ports={inputs={[ore]=true, [fuel]=true}, outputs={[plate]=true}}}
  end
  records[1].ports.outputs[scrap] = true
  records[1].ports.inputs[missing] = true
  records[6] = {id=6, parent_id=1, surface_index=1, name="Child smelter", members={},
    ports={inputs={}, outputs={[plate]=true}}}
  storage.production_cells = {records=records}

  local function linked_plate(id, count)
    local surface = {index=1}
    local stop = {valid=true, unit_number=300 + id, force=force, type="train-stop", surface=surface, backer_name="[item=plate]"}
    local chest = {valid=true, unit_number=400 + id, force=force, type="container", surface=surface,
      get_inventory=function()
        return {get_contents=function() return {{name="plate", quality="normal", count=count}} end,
          get_insertable_count=function() return 50 - count end}
      end}
    records[id].stops = {[stop.unit_number]={entity=stop, role="export", buffers={[chest.unit_number]=chest}}}
  end
  linked_plate(1, 18)
  linked_plate(4, 33)
  linked_plate(6, 5)
  local saved_sources, saved_rates = Sampler.rate_sources, Sampler.cell_rates
  local calls = 0
  Sampler.rate_sources = function(sidx, period)
    assert(sidx == 1 and period == 60)
    calls = calls + 1
    return {}, 0
  end
  Sampler.cell_rates = function(id, sidx, period, since, exclusive)
    assert(id <= 4 and sidx == 1 and period == 60 and since == records[id].since and exclusive)
    if id == 2 then return {}, 60 end
    if id == 3 then return {}, 0 end
    return {["ore-line"]={normal_cps=0.8, cps=0.8}, ["coal-line"]={normal_cps=0.6, cps=0.6}}, 60
  end

  local measured = Balance.cell_entries(1, 60, true)
  local full = Balance.cell_entries(1, 60, false)
  assert(calls == 2 and #measured == 5 and #full == 5, "Each repeated smelter and each configured output has its own entry")
  assert(measured[1].cell_id == 1 and measured[1].key == plate and measured[2].cell_id == 1 and measured[2].key == scrap)
  assert(measured[3].cell_id == 2 and measured[4].cell_id == 3 and measured[5].cell_id == 4)
  near(measured[1].prod, 1.4)
  near(measured[2].prod, 0.4)
  near(full[1].prod, 2)
  near(full[2].prod, 0.5)
  near(measured[1].cu, 0.7)
  near(measured[2].cu, 0.7)
  near(full[1].cu, 0.7)
  assert(measured[1].input_count == 3 and measured[1].input_avg == nil and measured[1].net == nil,
    "Average normalized utilization only, excluding the unavailable input")
  assert(measured[3].prod == 0 and measured[3].pu == 0 and measured[3].cu == 0)
  assert(measured[4].prod == nil and measured[4].pu == nil and measured[4].cu == nil and full[4].prod == 2)
  assert(measured[1].stock == 23 and measured[1].stock_max == 100 and measured[5].stock == 33
    and measured[5].stock_max == 50 and measured[2].stock == nil, "Buffers belong to their cell and output only")
  Sampler.rate_sources, Sampler.cell_rates = saved_sources, saved_rates
  print("BALANCE CELL ENTRIES PASS: repeated cells, separate outputs, normalized inputs, scope, idle and linked stock")
end
