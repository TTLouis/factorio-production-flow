local Cells = require("scripts.cells")
local Flow = require("scripts.cell_flow")
local Linear = require("scripts.cell_rate_linear")
local MachineRate = require("scripts.cell_rate_machine")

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
