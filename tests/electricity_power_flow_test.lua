local Cells = TREQ("scripts.cells")
local Flow = TREQ("scripts.cell_flow")
local Power = TREQ("scripts.cell_power_flow")
local SK = TREQ("scripts.sankey_ui")
local UI = TREQ("scripts.ui")
local View = TREQ("scripts.view")

local player, surface = game.get_player(1), game.surfaces[1]
local old_cells, old_ui = storage.production_cells, storage.ui
local old_items, old_fluids = prototypes.item, prototypes.fluid
local items, fluids = {}, {}
for key, proto in pairs(old_items) do items[key] = proto end
for key, proto in pairs(old_fluids) do fluids[key] = proto end
prototypes.item, prototypes.fluid = items, fluids
storage.ui = {}

local function fluid(name, capacity, temperature, fuel)
  local proto = {name = name, localised_name = name, heat_capacity = capacity,
    default_temperature = temperature, fuel_value = fuel or 0}
  fluids[name] = proto
  return proto
end

local function fuel(name, category, joules, burnt)
  local proto = {name = name, localised_name = name, fuel_categories = {category},
    fuel_value = joules, burnt_result = burnt}
  items[name] = proto
  return proto
end

local function fluidbox(direction, filter) return {production_type = direction, filter = filter} end
local function per_tick(per_second)
  return function(quality)
    assert(quality.name == "normal", "quality must be passed to the prototype")
    return per_second / 60
  end
end

local unit = 750000
local function entity(kind, name, prototype)
  unit = unit + 1
  prototype.name, prototype.localised_name = name, name
  return {valid = true, type = kind, name = name, prototype = prototype, quality = {name = "normal"},
    unit_number = unit, surface = surface, force = player.force, position = {x = unit - 750000, y = 0}}
end

local function members(...)
  local result = {}
  for _, entity in ipairs({...}) do result[entity.unit_number] = entity end
  return result
end

local function close_to(actual, expected)
  assert(math.abs(actual - expected) <= math.max(1e-9, math.abs(expected) * 1e-9),
    string.format("expected %.9g, got %.9g", expected, actual))
end

local function link(graph, from, to, amount, megawatts)
  local edge = assert(graph.links[from .. ">" .. to], from .. " → " .. to)
  close_to(edge.amount, amount)
  close_to(edge.rate, megawatts)
  assert(edge.tooltip and LOC(edge.tooltip) ~= "")
  return edge
end

local function graph(mode, equipment)
  local result = {mode = mode, nodes = {}, links = {}}
  Power.add_graph(result, equipment)
  return result
end

local water, steam = fluid("water", 200, 15), fluid("steam", 200, 15)
local cold, hot = fluid("fluoroketone-cold", 1, -150), fluid("fluoroketone-hot", 1, 180)
local plasma = fluid("fusion-plasma", 25, 1000000)
local gas = fluid("test-fuel-gas", 1, 25, 2e6)
items["depleted-uranium-fuel-cell"] = {name = "depleted-uranium-fuel-cell", localised_name = "spent cell"}
fuel("uranium-fuel-cell", "test-nuclear", 8e9, items["depleted-uranium-fuel-cell"])
local coal = fuel("coal", "test-chemical", 4e6)
local wood = fuel("test-wood", "test-chemical", 2e6)
fuel("fusion-power-cell", "test-fusion", 40e9)

local reactor = entity("reactor", "test-reactor", {get_max_energy_usage = per_tick(40e6),
  burner_prototype = {effectivity = 1.25, fuel_categories = {["test-nuclear"] = true}}})
reactor.neighbour_bonus = 1
local exchanger = entity("boiler", "test-exchanger", {get_max_energy_usage = per_tick(9.7e6),
  heat_energy_source_prototype = {}, target_temperature = 500,
  fluidbox_prototypes = {fluidbox("input", water), fluidbox("output", steam)}})
local turbine = entity("generator", "test-turbine", {get_max_energy_production = per_tick(5.82e6),
  get_fluid_usage_per_tick = per_tick(60), maximum_temperature = 500, effectivity = 1,
  fluidbox_prototypes = {fluidbox("input", steam)}, items_to_place_this = {{name = "test-turbine-item"}}})
turbine.energy_generated_last_tick = 2.91e6 / 60
turbine.get_fluid = function() return {name = "steam", temperature = 500} end
items["test-turbine-item"] = {name = "test-turbine-item", localised_name = "Turbine item"}
local boiler = entity("boiler", "test-boiler", {get_max_energy_usage = per_tick(1.8e6), target_temperature = 165,
  burner_prototype = {effectivity = 0.5, fuel_categories = {["test-chemical"] = true}},
  fluidbox_prototypes = {fluidbox("input", water), fluidbox("output", steam)}})
boiler.burner = {inventory = {{valid_for_read = false}, {valid_for_read = true, prototype = coal}}}
local condenser = entity("generator", "test-condenser", {get_max_energy_production = per_tick(5.82e6),
  get_fluid_usage_per_tick = per_tick(60), maximum_temperature = 500, spent_fluid = {name = "water", amount = 0.75},
  fluidbox_prototypes = {fluidbox("input-output", steam), fluidbox("output")}})
condenser.energy_generated_last_tick = 2.91e6 / 60
condenser.get_fluid = function() return {name = "steam", temperature = 500} end
local gas_generator = entity("generator", "test-gas-generator", {get_max_energy_production = per_tick(4e6),
  get_fluid_usage_per_tick = per_tick(20), burns_fluid = true, effectivity = 0.5,
  fluidbox_prototypes = {fluidbox("input")}})
gas_generator.get_fluid = function() return {name = gas.name, temperature = 25} end
gas_generator.energy_generated_last_tick = 1e6 / 60
local fusion_reactor = entity("fusion-reactor", "test-fusion-reactor", {get_max_energy_usage = per_tick(10e6),
  get_fluid_usage_per_tick = per_tick(4), burner_prototype = {effectivity = 1, fuel_categories = {["test-fusion"] = true}},
  electric_energy_source_prototype = { drain = 0 },
  fluidbox_prototypes = {fluidbox("input", cold), fluidbox("output", plasma)}})
local fusion_generator = entity("fusion-generator", "test-fusion-generator", {
  get_max_energy_production = per_tick(50e6), get_fluid_usage_per_tick = per_tick(2),
  fluidbox_prototypes = {fluidbox("input", plasma), fluidbox("output", hot)}})
fusion_generator.get_fluid_box_pipe_connections = function(index)
  assert(index == 1)
  return {{target = fusion_reactor, target_fluidbox_index = 2, flow_direction = "input"}}
end
local solar = entity("solar-panel", "test-solar", {get_max_energy_production = per_tick(60000)})
local burner_generator = entity("burner-generator", "test-burner", {get_max_energy_production = per_tick(4e6),
  burner_prototype = {effectivity = 1, fuel_categories = {["test-chemical"] = true}}})
burner_generator.burner = {currently_burning = {name = coal, quality = {name = "normal"}},
  inventory = {{valid_for_read = true, prototype = wood}}}

do
  local fluid_reactor = entity("reactor", "fluid-reactor", {
    get_max_energy_usage = per_tick(1e6),
    fluid_energy_source_prototype = { burns_fluid = true, effectivity = 0.8, fluid_box = { filter = gas } },
  })
  local chart = graph("capacity", members(fluid_reactor))
  link(chart, "fluid/test-fuel-gas#power-flow", "recipe/fluid-reactor#power-stage", 0.625, 1)
  link(chart, "recipe/fluid-reactor#power-stage", "electricity/heat#power-output", 1e6, 1)
  fluid_reactor.prototype.fluid_energy_source_prototype.fluid_box.filter = nil
  chart = graph("capacity", members(fluid_reactor))
  assert(LOC(chart.nodes["recipe/fluid-reactor#power-stage"].tooltip):find("Fuel could not be determined", 1, true))
end

local heat, steam_flow, power = "electricity/heat#power-flow", "fluid/steam#power-flow", "electricity/power#power-output"
local rx, hx, tu = "recipe/test-reactor#power-stage", "recipe/test-exchanger#power-stage", "recipe/test-turbine#power-stage"
local fuel_in, spent = "item/uranium-fuel-cell#power-flow", "item/depleted-uranium-fuel-cell#power-output"
local equipment = members(reactor, exchanger, turbine)
local capacity = graph("capacity", equipment)
link(capacity, fuel_in, rx, 0.004, 40)
local heat_link = link(capacity, rx, heat, 80e6, 80)
local spent_link = link(capacity, rx, spent, 0.004, 4.8)
assert(spent_link.rate < heat_link.rate, "The spent cells must have a lighter ribbon than Heat")
link(capacity, heat, hx, 9.7e6, 9.7)
link(capacity, "fluid/water#power-flow", hx, 100, 9.7)
link(capacity, hx, steam_flow, 100, 9.7)
link(capacity, steam_flow, tu, 60, 5.82)
link(capacity, tu, power, 5.82e6, 5.82)
assert(LOC(capacity.nodes[heat].rate_line) == "80 MW")
assert(LOC(capacity.nodes[steam_flow].rate_line) == "100/s")
assert(LOC(capacity.nodes[steam_flow].tooltip):find("Produced 100/s · Consumed 60/s", 1, true))

local measured = graph("measured", equipment)
link(measured, rx, heat, 2.91e6, 2.91)
link(measured, fuel_in, rx, 0.0001455, 1.455)
link(measured, hx, steam_flow, 30, 2.91)
link(measured, steam_flow, tu, 30, 2.91)
local live = link(measured, tu, power, 2.91e6, 2.91)
assert(LOC(live.tooltip):find("Live electrical output", 1, true))
assert(LOC(measured.nodes[heat].tooltip):find("Inferred from live downstream output", 1, true))
turbine.get_fluid = function() return {name = "steam", temperature = 257.5} end
link(graph("measured", equipment), steam_flow, tu, 60, 2.91)
turbine.get_fluid = function() return {name = "steam", temperature = 500} end
turbine.energy_generated_last_tick = 0
assert(not next(graph("measured", equipment).links), "A zero reading must not be treated as unavailable")
turbine.energy_generated_last_tick = 2.91e6 / 60

for _, mode in ipairs({"capacity", "measured"}) do
  local other = graph(mode, members(boiler, condenser, gas_generator, fusion_reactor, fusion_generator, solar, burner_generator))
  local full = mode == "capacity"
  local co, bg, bl = "recipe/test-condenser#power-stage", "recipe/test-burner#power-stage", "recipe/test-boiler#power-stage"
  local fg, fr = "recipe/test-fusion-generator#power-stage", "recipe/test-fusion-reactor#power-stage"
  local plasma_flow = "fluid/fusion-plasma#power-flow"
  link(other, "item/coal#power-flow", bg, 1, 4)
  link(other, "item/coal#power-flow", bl, full and 0.9 or 0.45, full and 1.8 or 0.9)
  link(other, co, "fluid/water#power-output", full and 45 or 22.5, full and 5.82 or 2.91)
  link(other, "fluid/test-fuel-gas#power-flow", "recipe/test-gas-generator#power-stage", full and 4 or 1, full and 8 or 2)
  link(other, "item/fusion-power-cell#power-flow", fr, full and 0.0025 or 0.00125, full and 100 or 50)
  link(other, "fluid/fluoroketone-cold#power-flow", fr, full and 4 or 2, full and 100 or 50)
  link(other, fr, plasma_flow, full and 4 or 2, full and 100 or 50)
  link(other, plasma_flow, fg, 2, 50)
  link(other, fg, "fluid/fluoroketone-hot#power-output", 2, 50)
  link(other, fg, power, 50e6, 50)
  local sunlight = link(other, "recipe/test-solar#power-stage", power, 60000, 0.06)
  if not full then assert(LOC(sunlight.tooltip):find("Estimated using rated", 1, true)) end
end

do
  local neighbor_prototype = {}
  for key, value in pairs(fusion_reactor.prototype) do neighbor_prototype[key] = value end
  local neighbor = entity("fusion-reactor", "second-fusion-reactor", neighbor_prototype)
  fusion_reactor.prototype.neighbour_bonus = 1
  fusion_reactor.neighbour_connectable_connections = {
    {first = true, target_real = true, target = neighbor},
    {first = false, target_real = true, target = neighbor},
    {first = true, target_real = false, target = neighbor},
  }
  local reactor, generator = "recipe/test-fusion-reactor#power-stage", "recipe/test-fusion-generator#power-stage"
  local plasma_flow = "fluid/fusion-plasma#power-flow"
  local chart = graph("capacity", members(fusion_reactor, fusion_generator))
  link(chart, plasma_flow, generator, 1, 50)
  link(chart, reactor, plasma_flow, 4, 200)
  link(chart, "electricity/power#power-flow", reactor, 10e6, 10)
  local measured = graph("measured", members(fusion_reactor, fusion_generator))
  link(measured, reactor, plasma_flow, 1, 50)
  link(measured, plasma_flow, generator, 1, 50)
  link(measured, "electricity/power#power-flow", reactor, 2.5e6, 2.5)

  chart = graph("capacity", members(neighbor, fusion_generator))
  local input = plasma_flow .. "-" .. fusion_reactor.unit_number
  local output = "fluid/fusion-plasma#power-output-" .. neighbor.unit_number
  assert(chart.nodes[input] and chart.nodes[output], "Disconnected fusion plasma must not be shown as a shared flow")
  assert(not chart.links[input .. ">" .. "recipe/second-fusion-reactor#power-stage-" .. neighbor.unit_number])

  local original_connections = fusion_generator.get_fluid_box_pipe_connections
  fusion_generator.get_fluid_box_pipe_connections = function()
    return {
      {target = fusion_reactor, target_fluidbox_index = 2, flow_direction = "input"},
      {target = neighbor, target_fluidbox_index = 2, flow_direction = "input"},
    }
  end
  chart = graph("measured", members(fusion_reactor, neighbor, fusion_generator))
  local confluence = generator .. "-" .. fusion_reactor.unit_number .. "+" .. neighbor.unit_number
  local second_input = plasma_flow .. "-" .. neighbor.unit_number
  link(chart, reactor .. "-" .. fusion_reactor.unit_number, input, 2 / 3, 100 / 3)
  link(chart, input, confluence, 2 / 3, 100 / 3)
  link(chart, second_input, confluence, 2 / 3, 50 / 3)
  fusion_generator.get_fluid_box_pipe_connections = original_connections
  fusion_reactor.neighbour_connectable_connections = nil
end

do
  local Fusion = TREQ("scripts.fusion_power")
  local sample_calls, census_calls = 0, 0
  local output_w = 30e6
  local stats = { valid = true, get_flow_count = function(query)
    sample_calls = sample_calls + 1
    assert(query.sample_index == 1 and query.name.quality == "normal")
    return (query.category == "output" and output_w or 5e6) / 60
  end }
  local sub = { id = 150, valid = true }
  sub.parent_network = { valid = true, sub_networks = {sub}, statistics = stats }
  local sample_surface = { valid = true, index = 950 }
  local sample_force = {index = 1}
  local pole = { valid = true, force = sample_force, surface = sample_surface, electric_network = sub, unit_number = 940 }
  local reactor_prototype, generator_prototype = {}, {}
  for key, value in pairs(fusion_reactor.prototype) do reactor_prototype[key] = value end
  for key, value in pairs(fusion_generator.prototype) do generator_prototype[key] = value end
  local reactor = entity("fusion-reactor", "sample-fusion-reactor", reactor_prototype)
  local first = entity("fusion-generator", "sample-fusion-generator", generator_prototype)
  local second = entity("fusion-generator", "sample-fusion-generator", generator_prototype)
  local census = {reactor, first, second}
  for _, equipment in ipairs(census) do
    equipment.surface, equipment.force, equipment.electric_networks = sample_surface, sample_force, {sub}
    equipment.get_fluid_box_pipe_connections = function()
      return {{target = reactor, target_fluidbox_index = 2, flow_direction = "input"}}
    end
  end
  sample_surface.find_entities_filtered = function(filter)
    if filter.type == "electric-pole" then return {pole} end
    census_calls = census_calls + 1
    return {table.unpack(census)}
  end
  local original_precision = defines.flow_precision_index
  defines.flow_precision_index = {one_minute = 1}
  local cache = {}
  local grids = {[reactor.unit_number] = 150, [first.unit_number] = 150, [second.unit_number] = 150}
  local function measured(equipment)
    local _, rates, stages = Power.step_rates(
      Power.start_rates(equipment, true, nil, nil, nil, nil, nil, grids, cache), math.huge)
    return rates, stages
  end
  local rates = measured(members(reactor, first, second))
  close_to(rates.generated_w, 30e6)
  close_to(rates.consumed[Power.electricity], 5e6)
  close_to(Power.electric_boundary(rates), 25e6)
  assert(rates.unmeasured == 0 and sample_calls == 2 and census_calls == 1)
  rates = measured(members(first))
  assert(rates.unmeasured == 1 and rates.generated_w == 0 and sample_calls == 2 and census_calls == 1,
    "A partial selection must not receive a network's group measurement")
  local foreign = entity("fusion-generator", "sample-fusion-generator", generator_prototype)
  foreign.force, foreign.surface, foreign.electric_networks = {index = 2}, sample_surface, {sub}
  census[#census + 1], cache = foreign, {}
  rates = measured(members(first, second))
  assert(rates.unmeasured == 2 and rates.generated_w == 0 and sample_calls == 3,
    "Foreign equipment on the same grid must block aggregate attribution")

  local network = sub.parent_network
  local switched_sub = {id = 151, valid = true, parent_network = network}
  network.sub_networks[2] = switched_sub
  local row = {network = network}
  local by_subnet = {[sub.id] = row, [switched_sub.id] = row}
  local joined = entity("fusion-generator", "sample-fusion-generator", generator_prototype)
  joined.surface, joined.force, joined.electric_networks = sample_surface, sample_force, {}
  local tick = game.tick
  game.surfaces[sample_surface.index] = sample_surface
  local function staged_rates()
    local _, result = Power.step_rates(Power.start_rates(members(first, second), true, nil, nil, nil,
      sample_force, sample_surface.index, grids, cache, by_subnet), math.huge)
    return result
  end

  census, cache, output_w = {first, second}, {}, 30e6
  local work = Fusion.start_census(sample_surface, sample_force, cache, true, by_subnet)
  local remaining, done = Fusion.step_census(work, 2)
  assert(remaining == 0 and not done, "The census must still have staged work after capture")
  census[3], joined.electric_networks, output_w = joined, {switched_sub}, 40e6
  game.tick = tick + 12
  local captured_calls = census_calls
  close_to(staged_rates().generated_w, 30e6)
  assert(census_calls == captured_calls, "Resuming a snapshot must not rescan the surface")

  census, cache, joined.electric_networks, output_w = {first, second, joined}, {}, {}, 30e6
  close_to(staged_rates().generated_w, 30e6)
  captured_calls = census_calls
  joined.electric_networks, output_w, game.tick = {switched_sub}, 40e6, tick + 24
  close_to(staged_rates().generated_w, 30e6)
  assert(census_calls == captured_calls, "Another staged job must reuse the same census and sample")
  cache = {}
  local fresh = staged_rates()
  assert(fresh.unmeasured == 2 and fresh.generated_w == 0,
    "A fresh snapshot must reject the now shared aggregate")

  cache = {}
  work = Fusion.start_census(sample_surface, sample_force, cache, true, by_subnet)
  remaining, done = Fusion.step_census(work, 2)
  assert(remaining == 0 and not done)
  joined.valid, joined.electric_networks, game.tick = false, {}, tick + 36
  local after_removal = staged_rates()
  assert(after_removal.unmeasured == 2 and after_removal.generated_w == 0,
    "A destroyed contributor's share must not be assigned to surviving generators")
  game.tick, game.surfaces[sample_surface.index] = tick, nil
  defines.flow_precision_index = original_precision
  TREQ("scripts.electricity_balance").on_surface_deleted(sample_surface.index)
end

do
  local empty = entity("generator", "empty-gas-generator", gas_generator.prototype)
  local selected = {["fluid/test-fuel-gas"] = true, ["fluid/water"] = true}
  local chart = {mode = "capacity", nodes = {}, links = {}}
  Power.add_graph(chart, members(empty), selected)
  link(chart, "fluid/test-fuel-gas#power-flow", "recipe/empty-gas-generator#power-stage", 4, 8)

  local other = fluid("other-fuel-gas", 1, 25, 1e6)
  selected["fluid/" .. other.name] = true
  local rates = Power.ports(members(empty), selected)
  assert(rates.fuel_unresolved and not rates.inputs["fluid/test-fuel-gas"])
end

do
  local prototype = {}
  for key, value in pairs(fusion_reactor.prototype) do prototype[key] = value end
  local returning = entity("fusion-reactor", "returning", prototype)
  local vanishing = entity("fusion-reactor", "vanishing", prototype)
  returning.force = {index = 2}
  local work = Power.start_rates(members(fusion_reactor, returning, vanishing), false, nil, nil, nil,
    player.force, surface.index)
  Power.step_rates(work, 1)
  Power.step_rates(work, 1)
  Power.step_rates(work, 1)
  returning.force = player.force
  vanishing.valid = false
  local _, rates = Power.step_rates(work, math.huge)
  close_to(rates.produced["fluid/fusion-plasma"], 8)
  assert(rates.factors[returning.unit_number] and not rates.factors[vanishing.unit_number])
end

do
  local chain, reads, upstream = {}, 0, fusion_reactor
  for i = 1, 256 do
    local generator = entity("fusion-generator", "staged-fusion", fusion_generator.prototype)
    local previous = upstream
    generator.get_fluid_box_pipe_connections = function()
      reads = reads + 1
      return {{target = previous, target_fluidbox_index = previous == fusion_reactor and 2 or 1,
        flow_direction = "input"}}
    end
    chain[generator.unit_number], upstream = generator, generator
  end
  local function reload(value, memo)
    if type(value) ~= "table" or value.valid ~= nil or value == player.force or value == surface then return value end
    if memo[value] then return memo[value] end
    local copy = {}
    memo[value] = copy
    for key, item in pairs(value) do copy[reload(key, memo)] = reload(item, memo) end
    return copy
  end
  local work, rates = Power.start_rates(chain, false)
  for step = 1, 4000 do
    local before = reads
    local _
    _, rates = Power.step_rates(work, 1)
    assert(reads - before <= 1, "One budget unit must not read several fusion boxes")
    if step == 500 then work = reload(work, {}) end
    if rates then break end
  end
  assert(rates and reads == 256, "The staged chain must reuse every upstream query")
  close_to(rates.plasma["fluid/fusion-plasma@" .. fusion_reactor.unit_number].cons, 512)
end

do
  local grids = {[fusion_reactor.unit_number] = 1, [fusion_generator.unit_number] = 1}
  local chart = {mode = "capacity", nodes = {}, links = {}}
  local rates = Power.add_graph(chart, members(fusion_reactor, fusion_generator), nil, false, nil, nil, grids)
  local exported, imported = Power.electric_boundary(rates)
  close_to(exported, 40e6)
  close_to(imported, 0)
  close_to(chart.nodes[power].used, 10e6)
  assert(not chart.nodes["electricity/power#power-flow"])
  local route = assert(chart.cell_returns[1])
  assert(route.key == power and route.consumers[1].key == "recipe/test-fusion-reactor#power-stage")
  close_to(route.consumers[1].rate, 10)
end

local function record(power_members, crafting)
  return {id = 1, name = "Power flow test", surface_index = surface.index, since = game.tick,
    members = crafting or {}, power_members = power_members}
end

local nuclear = record(equipment)
local selected = Cells.boundary(nuclear)
assert(selected.inputs["item/uranium-fuel-cell"] and selected.inputs["fluid/water"])
assert(selected.outputs["electricity/power"] and selected.outputs["item/depleted-uranium-fuel-cell"])
assert(not selected.inputs[Power.heat] and not selected.outputs[Power.heat])
assert(not selected.inputs["fluid/steam"] and not selected.outputs["fluid/steam"])
assert(Cells.boundary(record(members(reactor))).outputs[Power.heat])
assert(Cells.boundary(record(members(turbine))).inputs["fluid/steam"])
assert(Cells.boundary(record(members(exchanger))).outputs["fluid/steam"])
assert(not Cells.boundary(record(members(fusion_reactor, fusion_generator))).inputs["fluid/fusion-plasma"])
assert(Cells.boundary(record(members(gas_generator))).inputs["fluid/test-fuel-gas"])
local condensing = record(members(condenser))
assert(Cells.boundary(condensing).outputs["fluid/water"], "The spent fluid supplies an unfiltered condenser port")
local output_box = condenser.prototype.fluidbox_prototypes[2]
output_box.filter = hot
assert(Cells.boundary(condensing).outputs["fluid/fluoroketone-hot"], "The fluidbox filter takes precedence")
output_box.filter = nil
condenser.prototype.spent_fluid.name = "missing-fluid"
assert(not Cells.boundary(condensing).outputs["fluid/water"])
condenser.prototype.spent_fluid.name = "water"
condenser.prototype.fluidbox_prototypes[2] = nil
assert(not Cells.boundary(condensing).outputs["fluid/water"], "Spent fluid requires an output fluidbox")
condenser.prototype.fluidbox_prototypes[2] = output_box
assert(Cells.display_item(nuclear, {}) == "item/test-turbine-item")
assert(Cells.display_item(record(members(solar)), {}) == "tooltip-category-electricity")

storage.production_cells = {records = {[1] = nuclear}, drafts = {}, next_id = 2}
for _, mode in ipairs({"capacity", "measured"}) do
  local automatic = Flow.build(1, {mode = mode, period = 60})
  assert(automatic.links[tu .. ">" .. power] and automatic.links[steam_flow .. ">" .. tu],
    "Automatic ports keep the Electricity export and the stages that feed it")
  storage.production_cells.records[1] = condensing
  local chart = Flow.build(1, {mode = mode, period = 60})
  link(chart, "recipe/test-condenser#power-stage", "fluid/water#power-output",
    mode == "capacity" and 45 or 22.5, mode == "capacity" and 5.82 or 2.91)
  storage.production_cells.records[1] = nuclear
end
local function panel()
  return player.gui.screen[Cells.NAME].ssk_cell_panel
end
local function port(side, key)
  local grid = panel().ssk_cell_ports[side].slots.scroll.materials
  for _, button in ipairs(grid.children) do if button.tags.key == key then return button end end
  error("Missing editor port " .. key)
end
assert(Cells.on_click(player, {tags = {ssk_cell = "edit", cell_id = 1}}))
assert(panel().ssk_cell_power_equipment)
local steam_output = port("outputs", "fluid/steam")
assert(not steam_output.toggled and steam_output.sprite == "fluid/steam")
assert(not port("inputs", Power.heat).toggled and port("inputs", Power.heat).sprite == "entity/heat-pipe")
assert(port("outputs", Power.electricity).toggled)
assert(Cells.on_click(player, steam_output))
assert(Cells.on_click(player, port("outputs", Power.electricity)))
local name_column = panel().ssk_cell_form.ssk_cell_name_column
name_column.ssk_cell_name.text = "Edited power flow test"
name_column.ssk_cell_type.selected_index = 3
Cells.on_type(player, name_column.ssk_cell_type)
assert(panel().ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text == "Edited power flow test")
assert(port("outputs", "fluid/steam").toggled and not port("outputs", Power.electricity).toggled)
assert(Cells.on_click(player, {tags = {ssk_cell = "save"}}))
nuclear = storage.production_cells.records[1]
assert(nuclear.ports.outputs["fluid/steam"] and not nuclear.ports.outputs[Power.electricity])
local chart = Flow.build(1, {mode = "capacity", period = 60})
assert(chart.power_flow and not chart.choose_outputs and next(chart.links))
for _, mode in ipairs({"capacity", "measured"}) do
  local steam_chart = Flow.build(1, {mode = mode, period = 60})
  assert(not steam_chart.nodes[power] and not steam_chart.nodes[tu] and not steam_chart.links[tu .. ">" .. power],
    "Deselecting Electricity must also prune its disconnected turbine")
  assert(steam_chart.links[rx .. ">" .. heat] and steam_chart.links[heat .. ">" .. hx]
    and steam_chart.links[hx .. ">" .. steam_flow], "Selecting Steam keeps the upstream heat chain")
  assert((steam_chart.links[steam_flow .. ">fluid/steam#power-boundary"] ~= nil) == (mode == "capacity"),
    "A selected power intermediate exposes only its surplus")
end
local reactor_fuel = "item/uranium-fuel-cell"
nuclear.ports.inputs[reactor_fuel] = nil
assert(not Flow.build(1, {mode = "capacity", period = 60}).links[fuel_in .. ">" .. rx],
  "A deselected external power fuel must disappear")
nuclear.ports.inputs[reactor_fuel] = true
local outputs = nuclear.ports.outputs
nuclear.ports.outputs = {}
local empty = Flow.build(1, {mode = "capacity", period = 60})
assert(empty.choose_outputs and not next(empty.links), "An empty saved boundary leaves no power ribbons")
nuclear.ports.outputs = outputs
assert(nuclear.display_auto and nuclear.display_item == "test-turbine-item")
nuclear.ports.outputs[Power.electricity], nuclear.ports.inputs[Power.heat] = true, true
assert(next(Flow.build(nil, {mode = "capacity", period = 60}).nodes), "All cells accepts virtual ports")
chart = Flow.build(1, {mode = "capacity", period = 60})
local state = {is_cell_chart = true, show_labels = true, heights = "linear"}
SK.defaults(state)
local layout = assert(View.build(player, state, 1320, 770, chart))
for _, edge in ipairs(layout.links) do
  assert(edge.rate == edge.w and edge.t > 1, "Power ribbons use MW even for fluids")
end
assert(layout.nodes[heat].tier < layout.nodes[steam_flow].tier and layout.nodes[steam_flow].tier < layout.nodes[power].tier)
assert(layout.nodes[spent].stub_in == 0 and layout.nodes[steam_flow].stub_in == 0,
  "The connected power links already account for the material production")
View.assign_colors(layout, { color_mode = "contrast", colors = { [heat] = 5, [spent] = 5, [rx] = 5 } })
assert(layout.nodes[rx].color ~= layout.nodes[heat].color and layout.nodes[rx].color ~= layout.nodes[spent].color
  and layout.nodes[heat].color ~= layout.nodes[spent].color, "Reactor and sibling outputs need distinct contrast hues")

local machine = entity("assembling-machine", "test-assembly", {})
machine.get_recipe = function() return {name = "copper-cable"} end
machine.crafting_speed, machine.productivity_bonus = 1, 0
local hybrid = record(equipment, members(machine))
hybrid.ports = Cells.boundary(hybrid)
storage.production_cells.records[1] = hybrid
chart = Flow.build(1, {mode = "capacity", period = 60})
assert(chart.nodes["recipe/copper-cable"] and chart.nodes[rx] and chart.nodes[power])

local copper_cable = items["copper-cable"]
burner_generator.burner = {currently_burning = fuel("copper-cable", "test-chemical", 4e6)}
local crafted_fuel = record(members(burner_generator), members(machine))
crafted_fuel.ports = {inputs = {["item/copper-plate"] = true}, outputs = {[Power.electricity] = true}}
storage.production_cells.records[1] = crafted_fuel
chart = Flow.build(1, {mode = "capacity", period = 60})
assert(chart.links["recipe/copper-cable>item/copper-cable"]
  and chart.links["item/copper-cable>item/copper-cable#power-flow"]
  and chart.links["item/copper-cable#power-flow>recipe/test-burner#power-stage"],
  "A hybrid cell retains crafting that supplies its selected electricity output")
link(chart, "item/copper-cable", "item/copper-cable#power-flow", 1, 4)
items["copper-cable"] = copper_cable
storage.production_cells.records[1] = hybrid
local measured_rates = Flow.measured_rates
Flow.measured_rates = function() return {["copper-cable"] = {normal = 0.5, bonus = 0}}, 60, 60 end
chart = Flow.build(1, {mode = "measured", period = 60})
Flow.measured_rates = measured_rates
assert(chart.nodes["recipe/copper-cable"] and chart.nodes[rx] and chart.nodes[power])

local Electricity = TREQ("scripts.electricity")
local Grids = TREQ("scripts.electricity_balance")
local Balance = TREQ("scripts.balance")
local Csv = TREQ("scripts.export_csv")
local Sampler = TREQ("scripts.sampler")
local History = TREQ("scripts.history")
local Export = TREQ("scripts.export")
local old_find, old_surface_valid, old_force_index = surface.find_entities_filtered, surface.valid, player.force.index
local old_poles, old_rates, old_precision = storage.balance_electricity_poles, Sampler.cell_rates, defines.flow_precision_index
local old_balance_rows = Balance.rows
surface.valid, player.force.index = true, 1
storage.balance_electricity_poles, defines.flow_precision_index = nil, { one_minute = 1, ten_minutes = 2 }

local function grid(id)
  local network = { valid = true, flow_last_tick = { primary_demand = 0, secondary_demand = 0,
    primary_demand_usage = 0, secondary_demand_usage = 0, tertiary_demand = 0, tertiary_output = 0,
    tertiary_demand_usage = 0, tertiary_output_usage = 0,
    secondary_output = 100, secondary_output_usage = id == 0 and 1 or 0 } }
  local sub = { valid = true, id = id, parent_network = network }
  network.sub_networks = { sub }
  return sub
end

local main_sub, internal_sub, other_sub = grid(0), grid(14), grid(20)
local history_reads = 0
main_sub.parent_network.statistics = {
  valid = true, input_counts = {["test-assembly"] = 1}, output_counts = {["test-turbine"] = 1}, storage_counts = {},
  get_flow_count = function(query)
    history_reads = history_reads + 1
    return query.category == "output" and 48500 or 1000
  end,
}
local function pole(x, sub)
  local e = entity("electric-pole", "pole", { get_supply_area_distance = function(q)
    assert(q.name == "normal")
    return 2
  end })
  e.position, e.electric_network = { x = x, y = 0 }, sub
  return e
end

local main_pole, local_pole, far_pole = pole(-45, main_sub), pole(5, internal_sub), pole(-75, main_sub)
local other_pole = pole(70, other_sub)
local wind = entity("solar-panel", "test-wind", { get_max_energy_production = per_tick(80e3) })
local pump = entity("pump", "test-pump", {})
solar.position, wind.position, pump.position = {x = 4, y = 0}, {x = 7, y = 0}, {x = 5, y = 1}
turbine.position, reactor.position, exchanger.position = {x = 0, y = 0}, {x = -4, y = 0}, {x = -1, y = 0}
turbine.electric_networks, solar.electric_networks = {main_sub}, {internal_sub}
wind.electric_networks, pump.electric_networks = {internal_sub}, {internal_sub}
local accumulator = entity("accumulator", "test-store", {})
accumulator.energy, accumulator.electric_buffer_size = 2e6, 5e6
accumulator.position, accumulator.electric_networks = {x = 1, y = 0}, {main_sub}
local area_scans, pole_scans = 0, 0
local edge_entity
surface.find_entities_filtered = function(filter)
  if filter.type == "electric-pole" then
    pole_scans = pole_scans + 1
    return {main_pole, local_pole, far_pole, other_pole}
  end
  if filter.area and filter.force == player.force and not filter.type and not filter.name then
    area_scans = area_scans + 1
    assert(filter.area[1][1] == 3 and filter.area[2][1] == 7, "Only the bootstrap bounds may be probed")
    return edge_entity and {local_pole, pump, edge_entity} or {local_pole, pump}
  end
  return old_find(filter)
end

local fuel_key, spent_key, steam_key = reactor_fuel, "item/depleted-uranium-fuel-cell", "fluid/steam"
reactor.temperature, reactor.prototype.heat_buffer_prototype = 650, {specific_heat = 1}
exchanger.temperature = 600
exchanger.prototype.heat_energy_source_prototype = {min_working_temperature = 500, specific_heat = 1}
local plant = record(members(reactor, exchanger, turbine, solar, wind, accumulator))
plant.name, plant.generator_count = "Bootstrap nuclear", 3
plant.ports = { inputs = {[fuel_key] = true, ["fluid/water"] = true},
  outputs = {[Power.electricity] = true, [Power.heat] = true, [spent_key] = true, [steam_key] = true} }
local grids, internal = Grids.cell_connections(plant)
assert(#grids == 2 and grids[1].id == 0 and not grids[1].internal and grids[2].id == 14 and grids[2].internal)
assert(internal[solar.unit_number] and internal[wind.unit_number] and not internal[turbine.unit_number])
assert(pole_scans == 1 and area_scans == 1)
local bounds = storage.balance_electricity_poles[surface.index].bounds[0][player.force.index]
assert(bounds.pole_count == 2 and bounds.min_x == -77 and bounds.max_x == -43)
local metrics = Electricity.cell(plant)
close_to(metrics.capacity_w, 5.82e6)
close_to(metrics.generated_w, 2.91e6)
close_to(metrics.internal_capacity_w, 140e3)
assert(metrics.internal_generator_count == 2 and metrics.unmeasured_generators == 0 and not metrics.partial)
local parent = player.gui.screen.add {type = "flow", name = "bootstrap_power_test"}
Electricity.render_cell(parent, plant, 720, grids, nil, nil, internal)
local generation = parent.ssk_power_cards.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content
assert(generation.ssk_power_generation_load.visible and generation.ssk_power_generation_load.value == 0.5)
local summary = generation.ssk_power_summary.children
assert(LOC(summary[5].caption) == "Internal generation (rated)" and summary[6].style.name == "grey_label")
assert(LOC(generation.ssk_power_grids.ssk_power_rows.children[4].caption):find("Internal", 1, true))
assert(generation.ssk_power_grids.ssk_power_rows.children[6].tags.ssk_electricity == "open_grid")
parent.destroy()

edge_entity = entity("assembling-machine", "test-large-load", {})
edge_entity.electric_networks = {internal_sub}
edge_entity.bounding_box = {left_top = {x = 6, y = 0}, right_bottom = {x = 14, y = 1}}
local external, no_internal = Grids.cell_connections(plant)
assert(not external[1].internal and not external[2].internal and not next(no_internal),
  "Equipment outside the cell makes even a compact grid external")
edge_entity = nil
local standalone = record(members(solar, wind))
standalone.generator_count = 2
standalone.members[999] = {valid = false}
local island, excluded = Grids.cell_connections(standalone)
assert(island[1].internal and not next(excluded) and Cells.power_type(standalone) == "electricity",
  "A stale reference to the last removed crafter cannot hide an isolated plant's output")
close_to(Electricity.cell(standalone).capacity_w, 140e3)
local standalone_nuclear = record(members(reactor, exchanger, turbine))
standalone_nuclear.generator_count = 1
turbine.electric_networks = {}
assert(Cells.power_type(standalone_nuclear) == "electricity")
close_to(Electricity.cell(standalone_nuclear).capacity_w, 5.82e6)
turbine.electric_networks = {main_sub}

do
  fusion_reactor.position, fusion_reactor.electric_networks = {x = 5, y = 0}, {internal_sub}
  fusion_reactor.prototype.electric_energy_source_prototype = {}
  fusion_generator.electric_networks = {main_sub}
  local fusion = record(members(fusion_reactor, fusion_generator, solar))
  local _, internal = Grids.cell_connections(fusion)
  assert(internal[fusion_reactor.unit_number] and internal[solar.unit_number])
  fusion.ports = Cells.boundary(fusion)
  local fuel_cell, plasma_flow = "item/fusion-power-cell", "fluid/fusion-plasma#power-flow"
  assert(fusion.ports.inputs[fuel_cell] and not fusion.ports.inputs["fluid/fusion-plasma"])
  storage.production_cells.records = {[1] = fusion}
  for _, mode in ipairs({"capacity", "measured"}) do
    local full = mode == "capacity"
    local flow = Flow.build(1, {mode = mode, period = 60})
    local fr, fg = "recipe/test-fusion-reactor#power-stage", "recipe/test-fusion-generator#power-stage"
    link(flow, fuel_cell .. "#power-flow", fr, full and 0.0025 or 0.00125, full and 100 or 50)
    link(flow, fr, plasma_flow, full and 4 or 2, full and 100 or 50)
    link(flow, plasma_flow, fg, 2, 50)
    assert(not flow.nodes["recipe/test-solar#power-stage"])
    for _, row in ipairs(Balance.cell_rows(surface.index, true, 60, not full)) do
      if row.key == Power.electricity then
        close_to(row.prod, 50e6)
        close_to(row.cons, 0)
      end
    end
  end
end

machine.position = {x = 2, y = 0}
machine.prototype.get_max_energy_usage = per_tick(120e3)
machine.prototype.electric_energy_source_prototype = {drain = 10e3 / 60}
machine.electric_networks = {internal_sub}
local production = record(members(solar), members(machine))
production.id, production.name, production.generator_count = 2, "Cable assembly", 1
production.ports = {inputs = {}, outputs = {["item/copper-cable"] = true}}
assert(Cells.power_type(production) == "production")
machine.electric_networks = {main_sub}
assert(Cells.power_type(production) == "production")
solar.electric_networks = {internal_sub, main_sub}
assert(Cells.power_type(production) == "electricity", "A generator connected to an external grid contributes output")
solar.electric_networks = {internal_sub}
production.power_members, production.generator_count = {}, 0
storage.production_cells.records = {[1] = plant, [2] = production}

local ask_rates = 0
Sampler.cell_rates = function(id)
  ask_rates = ask_rates + 1
  if id == production.id or (id == plant.id and plant.members[machine.unit_number]) then
    local half_speed = machine.crafting_speed / storage.graph.recipes["copper-cable"].energy * 0.5
    return {["copper-cable"] = {normal_cps = half_speed, cps = half_speed}}, 60, 60
  end
  return {}, 0, 60
end
for _, mode in ipairs({"capacity", "measured"}) do
  local full = mode == "capacity"
  local expected = full and 5.82e6 or 2.91e6
  local cell = Flow.build(1, {mode = mode, period = 60})
  link(cell, tu, power, expected, expected / 1e6)
  assert(not cell.nodes["recipe/test-solar#power-stage"] and not cell.nodes["recipe/test-wind#power-stage"] and not cell.partial)
  local overview = Flow.build(nil, {mode = mode, period = 60})
  close_to(overview.links["recipe/cell-1>electricity/power#surface-" .. surface.index .. "-output"].rate, expected / 1e6)
end

local child = record(members(solar, wind))
child.id, child.parent_id, child.name = 3, plant.id, "Pump bootstrap"
child.ports = {inputs = {}, outputs = {[Power.electricity] = true}}
storage.production_cells.records[child.id] = child
local subdivisions = Flow.build(1, {mode = "capacity", period = 60})
assert(not subdivisions.links["recipe/cell-3>electricity/power#surface-" .. surface.index .. "-output"])
close_to(subdivisions.links["recipe/cell-1>electricity/power#surface-" .. surface.index .. "-output"].rate, 5.82)
storage.production_cells.records[child.id] = nil

local function balance_row(rows, key, id)
  for _, row in ipairs(rows) do if row.key == key and (not id or row.cell_id == id) then return row end end
  error("Missing Balance row " .. key)
end
do
  local previous = storage.production_cells.records
  local prototype = {}
  for key, value in pairs(fusion_reactor.prototype) do prototype[key] = value end
  local unlinked = entity("fusion-reactor", "disconnected-reactor", prototype)
  prototype.get_fluid_usage_per_tick = per_tick(2)
  unlinked.position, unlinked.electric_networks = {x = 0, y = 0}, {main_sub}
  local disconnected = record(members(unlinked, fusion_generator))
  local previous_network, previous_position = fusion_generator.electric_networks, fusion_generator.position
  fusion_generator.electric_networks, fusion_generator.position = {other_sub}, {x = 2, y = 0}
  storage.production_cells.records = {[1] = disconnected}
  disconnected.ports = Cells.boundary(disconnected)
  local key = "fluid/fusion-plasma"
  assert(disconnected.ports.outputs[key] and disconnected.ports.inputs[key])
  local rows = Balance.cell_rows(surface.index, true, 60, false)
  local plasma_row = balance_row(rows, key)
  close_to(plasma_row.prod, 2)
  close_to(plasma_row.cons, 2)
  local overview = Flow.build(nil, {mode = "capacity", surface = surface.index})
  assert(not overview.cell_returns)
  local inputs, outputs = {}, {}
  for _, edge in pairs(overview.links) do
    local from, to = overview.nodes[edge.from], overview.nodes[edge.to]
    if not from.is_cell then inputs[from.group_key] = from.key end
    if not to.is_cell then outputs[to.group_key] = to.key end
  end
  assert(inputs[key] and outputs[key] and inputs[key] ~= outputs[key])
  assert(inputs[Power.electricity] and outputs[Power.electricity]
    and inputs[Power.electricity] ~= outputs[Power.electricity])
  fusion_generator.electric_networks, fusion_generator.position = previous_network, previous_position
  storage.production_cells.records = previous
end

for _, measured_mode in ipairs({false, true}) do
  for _, ports_only in ipairs({false, true}) do
    local rows = Balance.cell_rows(surface.index, ports_only, 60, measured_mode)
    local row = balance_row(rows, Power.electricity)
    close_to(row.prod, measured_mode and 2.91e6 or 5.82e6)
    close_to(row.cons, measured_mode and 70e3 or 130e3)
    assert(row.pu == (measured_mode and 0.5 or nil) and row.cu == (measured_mode and 70 / 130 or nil))
    close_to(row.stock, 2e6)
    close_to(row.stock_max, 5e6)
    if not ports_only then
      close_to(balance_row(rows, steam_key).cons, measured_mode and 30 or 60)
      close_to(balance_row(rows, Power.heat).prod, measured_mode and 2.91e6 or 80e6)
    end
    close_to(balance_row(rows, fuel_key).cons, measured_mode and 0.0001455 or 0.004)
    close_to(balance_row(rows, spent_key).prod, measured_mode and 0.0001455 or 0.004)
  end
  local entries = Balance.cell_entries(surface.index, 60, measured_mode)
  local entry = balance_row(entries, Power.electricity, plant.id)
  close_to(entry.prod, measured_mode and 2.91e6 or 5.82e6)
  assert(entry.pu == 0.5 and entry.stock == 2e6 and entry.stock_max == 5e6 and not entry.activity_status)
  close_to(balance_row(entries, steam_key, plant.id).prod, measured_mode and 0 or 40)
  local csv = Csv.cell_entries {sidx = surface.index, period = 60, bal_cell_full_speed = not measured_mode}
  local rates_csv = Csv.balance(player, {sidx = surface.index, period = 60, bal_cell_capacity = true,
    bal_cell_full_speed = not measured_mode})
  for _, data in ipairs({csv, rates_csv}) do
    local translated = {}
    for i, value in ipairs(Csv.strings(data)) do translated[i] = LOC(value) end
    local encoded = Csv.encode(data, translated)
    assert(encoded:find("Electricity", 1, true) and not encoded:find("table:", 1, true))
    local seen = {}
    for _, row in ipairs(data.rows) do
      if row.kind == "electricity" then
        assert(row.unit == "W" and row.name)
        seen[row.id] = true
      end
    end
    assert(seen.power and seen.heat)
  end
end
assert(ask_rates > 0 and pole_scans == 1, "The balance and overview must reuse pole discovery")

do
  local generator, consumer = "recipe/cell-1#production", "recipe/cell-2#consumption"
  for _, networks in ipairs({{main_sub}, {other_sub}, {internal_sub}, {}, {main_sub, other_sub}}) do
    machine.electric_networks = networks
    local connected = #networks == 1 and networks[1] == main_sub
    for _, measured_mode in ipairs({false, true}) do
      for _, ports_only in ipairs({false, true}) do
        local graph = Balance.cell_power_graph(surface.index, ports_only, 60, measured_mode, Power.electricity)
        local output_grid, input_grid
        for _, edge in pairs(graph.links) do
          if edge.from == generator then output_grid = edge.to end
          if edge.to == consumer then input_grid = edge.from end
        end
        assert(output_grid and input_grid, "Both the producer and the crafting-only consumer must appear")
        assert((output_grid == input_grid) == connected,
          "The crafting-only consumer and the producer must share a chart node only on the same resolved grid")
        link(graph, input_grid, consumer, measured_mode and 70e3 or 130e3, measured_mode and 0.07 or 0.13)
      end
    end
  end
  machine.electric_networks = {main_sub}
end

local shared_output = record(members(turbine, accumulator))
shared_output.id, shared_output.ports = 4, plant.ports
storage.production_cells.records[4] = shared_output
local owned_row = balance_row(Balance.cell_rows(surface.index, false, 60, true), Power.electricity)
close_to(owned_row.prod, 2.91e6)
close_to(owned_row.stock, 2e6)
close_to(balance_row(Balance.cell_entries(surface.index, 60, false), Power.electricity, 4).prod, 0)
storage.production_cells.records[4] = nil

plant.members = members(machine)
storage.production_cells.records[production.id] = nil
local netted = balance_row(Balance.cell_rows(surface.index, true, 60, false), Power.electricity)
close_to(netted.prod, 5.82e6 - 130e3)
close_to(netted.cons, 0)
close_to(balance_row(Balance.cell_entries(surface.index, 60, false), Power.electricity, plant.id).prod, netted.prod)
do
  for _, networks in ipairs({{other_sub}, {grid(98)}, {}, {main_sub, other_sub}}) do
    machine.electric_networks = networks
    for _, measured_mode in ipairs({false, true}) do
      local separate = balance_row(Balance.cell_rows(surface.index, true, 60, measured_mode), Power.electricity)
      close_to(separate.prod, measured_mode and 2.91e6 or 5.82e6)
      close_to(separate.cons, measured_mode and 70e3 or 130e3)
    end
  end
  machine.electric_networks = {main_sub}
end
plant.members = {}
storage.production_cells.records[production.id] = production

standalone.id, standalone.ports = 5, {inputs = {}, outputs = {[Power.electricity] = true}}
standalone.power_members = members(entity("solar-panel", "test-disconnected-solar", {
  get_max_energy_production = per_tick(140e3),
}))
storage.production_cells.records[5] = standalone
local unknown = balance_row(Balance.cell_entries(surface.index, 60, true), Power.electricity, 5)
assert(unknown.prod == 140e3 and not unknown.pu and not unknown.activity_status)
assert(not balance_row(Balance.cell_rows(surface.index, false, 60, true), Power.electricity).pu)
storage.production_cells.records[5] = nil

local condenser_cell = record(members(condenser))
condenser_cell.id, condenser_cell.ports = 6, {inputs = {[steam_key] = true}, outputs = {["fluid/water"] = true}}
condenser.prototype.fluidbox_prototypes[2] = fluidbox("output")
storage.production_cells.records[6] = condenser_cell
close_to(balance_row(Balance.cell_entries(surface.index, 60, true), "fluid/water", 6).prod, 22.5)
storage.production_cells.records[6] = nil

local function find(root, matches)
  if not root then return end
  if matches(root) then return root end
  for _, child in ipairs(root.children) do
    local hit = find(child, matches)
    if hit then return hit end
  end
end
local function click(button)
  assert(button and UI.on_click {player_index = player.index, element = button})
end
local function history(tabs, index)
  tabs.selected_tab_index = index
  assert(UI.on_tab_changed {player_index = player.index, element = tabs})
end

Cells.cancel(player)
UI.close(player, true)
storage.ui = {}
local pre_inspector_tick = game.tick
game.tick = 36000
Balance.rows = function() return {}, 0, {}, false, {} end
UI.open(player, {width = 1320, height = 820})
local state = storage.ui[player.index]
local balance_ui = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_balance
local function inspector() return balance_ui.ssk_balance_split.ssk_balance_focus.ssk_balance_inspector_tabs end
local function expect_two_tabs(tabs)
  assert(#tabs.tabs == 2 and tabs.tabs[1].tab == tabs.ssk_balance_flow_tab and tabs.tabs[2].tab == tabs.ssk_balance_history_tab)
  assert(tabs.tabs[1].tab.caption[1] == "production-flow.help-flow" and tabs.tabs[2].tab.caption[1] == "production-flow.help-history")
  assert(not tabs.ssk_balance_cell_history_tab and not tabs.ssk_balance_cell_history_panel)
end
local function select_power(action, key, cell_id)
  click(find(balance_ui.ssk_balance_split.ssk_balance_table, function(el)
    return el.name == "ssk_bal_inspect" and el.tags.ssk_ui == action and el.tags.key == key
      and (not cell_id or el.tags.cell_id == cell_id)
  end))
end
state.bal_cell_capacity, state.bal_cell_full_speed = true, true
UI.refresh(player)
select_power("focus_item", Power.electricity)
local tabs = inspector()
expect_two_tabs(tabs)
local plot = assert(tabs.ssk_balance_flow_panel.ssk_cell_power_plot)
assert(plot.ssk_sp and state.bal_cell_power_selected)
local generation_node, consumption_node = "recipe/cell-1#production", "recipe/cell-2#consumption"
assert(find(plot, function(el) return el.tags.key == generation_node end))
assert(find(plot, function(el) return el.tags.key == consumption_node end))
local zoom = find(tabs.ssk_balance_flow_panel, function(el) return el.tags.ssk_sk == "zoom_in" end)
click(zoom)
assert(state.bal_cell_power_fx.chart_zoom)
do
  local old_zoom, old_limits, old_set_limits = player.zoom, player.zoom_limits, player.set_zoom_limits
  local limits = {closest={zoom=3}, furthest={zoom=0.2}, furthest_game_view=0.5}
  player.zoom, player.zoom_limits = 1, limits
  player.set_zoom_limits = function(_, restored) player.zoom_limits = restored end
  local chart, original_graph = state.bal_cell_power_fx, Balance.cell_power_graph
  local starting_zoom = chart.render_zoom
  Balance.cell_power_graph = function() error("Cell Power wheel zoom must retain its graph") end
  UI.on_chart_zoom_wheel({player_index=player.index, element=zoom.parent.ssk_zoom}, 1)
  assert(chart.render_zoom > starting_zoom and storage.chart_wheel_zoom[player.index])
  UI.on_chart_zoom_wheel({player_index=player.index, element=plot.ssk_sp.ssk_canvas}, -1)
  assert(chart.render_zoom == starting_zoom)
  Balance.cell_power_graph = original_graph
  UI.release_chart_zoom(game.tick + 1)
  assert(player.zoom_limits == limits)
  player.zoom, player.zoom_limits, player.set_zoom_limits = old_zoom, old_limits, old_set_limits
end
history(tabs, 2)
assert(tabs.ssk_history_panel.ssk_cell_power_history.ssk_history_toolbar and history_reads > 0)
do
  local panel = tabs.ssk_history_panel
  local main_stats = main_sub.parent_network.statistics
  local internal_flow, other_flow = internal_sub.parent_network.flow_last_tick, other_sub.parent_network.flow_last_tick
  internal_flow.secondary_output, internal_flow.secondary_output_usage = 9000, 1
  other_flow.secondary_output, other_flow.secondary_output_usage = 10000, 1
  internal_sub.parent_network.statistics, other_sub.parent_network.statistics = main_stats, main_stats
  local function selected_grid(id)
    local info = assert(panel.ssk_cell_power_history).tags.ssk_electricity_history
    assert(info.scope:find("/" .. id .. "/" .. id, 1, true), "Aggregate History selected the wrong grid")
  end
  UI.refresh(player)
  selected_grid(0)
  assert(panel.ssk_cell_power_info.caption[3] == 2, "Count each connected grid only once")

  machine.electric_networks = {other_sub}
  other_flow.secondary_output = main_sub.parent_network.flow_last_tick.secondary_output
  UI.refresh(player)
  selected_grid(0) -- Both external grids produce the same amount.
  other_flow.secondary_output = 10000
  UI.refresh(player)
  selected_grid(20)

  turbine.electric_networks, accumulator.electric_networks, machine.electric_networks = {}, {}, {}
  UI.refresh(player)
  selected_grid(14) -- The bootstrap grid is the only connection left.
  solar.electric_networks, wind.electric_networks = {}, {}
  child.power_members = members(condenser)
  condenser.electric_networks = {other_sub}
  storage.production_cells.records[child.id] = child
  UI.refresh(player)
  assert(not panel.ssk_cell_power_history and panel.ssk_cell_power_info.visible
    and panel.ssk_cell_power_info.caption[1] == "production-flow.elec-bal-cells-disconnected",
    "A subdivision's connection must not stand in for disconnected top-level cells")
  storage.production_cells.records[child.id] = nil
  condenser.electric_networks = nil
  turbine.electric_networks, accumulator.electric_networks, machine.electric_networks = {main_sub}, {main_sub}, {main_sub}
  solar.electric_networks, wind.electric_networks = {internal_sub}, {internal_sub}
  internal_flow.secondary_output, internal_flow.secondary_output_usage = 100, 0
  other_flow.secondary_output, other_flow.secondary_output_usage = 100, 0
  internal_sub.parent_network.statistics, other_sub.parent_network.statistics = nil, nil
end
history(tabs, 1)
select_power("focus_item", Power.heat)
history(tabs, 2)
assert(LOC(tabs.ssk_history_panel.ssk_cell_power_info.caption):find("Heat history", 1, true))
assert(not tabs.ssk_history_panel.ssk_cell_power_history)

state.bal_cell_capacity, state.bal_cell_entries = false, true
state.bal_fx.focus, state.bal_mode = nil, "flow"
UI.refresh(player)
select_power("bal_cell_entry", Power.electricity)
tabs = inspector()
expect_two_tabs(tabs)
assert(tabs.ssk_balance_flow_panel.ssk_cell_power_plot)
do
  storage.production_cells.records[shared_output.id] = shared_output
  for _, full_speed in ipairs({true, false}) do
    state.bal_cell_full_speed = full_speed
    UI.refresh(player)
    local exported = Csv.cell_entries {sidx = surface.index, period = 60, bal_cell_full_speed = full_speed}
    local duplicate
    for _, row in ipairs(exported.rows) do
      if row.cell_id == shared_output.id and row.kind == "electricity" and row.id == "power" then duplicate = row end
    end
    assert(duplicate and duplicate.produced == 0 and duplicate.stock == nil)
    select_power("bal_cell_entry", Power.electricity, plant.id)
    assert(find(tabs.ssk_balance_flow_panel.ssk_cell_power_plot, function(el) return el.tags.key == tu end))
    select_power("bal_cell_entry", Power.electricity, shared_output.id)
    assert(state.bal_entry_cell_id == shared_output.id)
    assert(not find(tabs.ssk_balance_flow_panel.ssk_cell_power_plot, function(el) return el.tags.key == tu end),
      "The duplicate entry's inspector must agree with its zero output in Balance and CSV")
  end
  storage.production_cells.records[shared_output.id] = nil
  state.bal_cell_full_speed = true
  UI.refresh(player)
  select_power("bal_cell_entry", Power.electricity, plant.id)
end
do
  local key = "fluid/water"
  local old_tick, old_bins, old_rings = game.tick, storage.bins, storage.rings
  local old_get_recipe = machine.get_recipe
  local recipe = "empty-water-barrel"
  game.tick, storage.rings = 60, {}
  storage.bins = { [0] = { id = 0, stat = { [surface.index] = {} }, rec = {} } }
  condenser_cell.since = 0
  storage.production_cells.records[condenser_cell.id] = condenser_cell
  UI.refresh(player)
  select_power("bal_cell_entry", key, condenser_cell.id)
  history(tabs, 2)
  local function body() return tabs.ssk_history_panel.ssk_history_scroll.ssk_history_body end
  local function history_option()
    for _, option in ipairs(Export.options(state)) do
      if option.source == "history" then return option end
    end
  end
  local unavailable = History.cell_history(state.period, key, condenser_cell)
  assert(unavailable.power_only and unavailable.seconds == 0 and #unavailable.points == 0,
    "Measured surface coverage must not create zero-rate buckets for a condenser")
  assert(body().ssk_history_rate_state.visible
    and body().ssk_history_rate_state.caption[1] == "production-flow.balance-cell-history-power-unavailable")
  assert(not body().ssk_history_net_section.visible and not history_option().enabled)
  UI.refresh(player, true)
  assert(state.bal_history_power_only and not history_option().enabled,
    "Skipped auto refresh must preserve the power-only export guard")
  assert(not Csv.history(state, key, condenser_cell) and not Export.run(player, state, "history", "csv"))

  local function expect_crafting_history(produced)
    UI.refresh(player)
    local hybrid_history = History.cell_history(state.period, key, condenser_cell)
    assert(hybrid_history.power_material and not hybrid_history.power_only and hybrid_history.seconds == 1,
      "A current recipe or recorded crafts must keep Hybrid History available")
    close_to(hybrid_history.points[#hybrid_history.points].made, produced)
    assert(body().ssk_history_rate_scope.visible
      and body().ssk_history_rate_scope.caption[1] == "production-flow.balance-cell-history-crafting-only")
    assert(body().ssk_history_net_section.visible and history_option().enabled)
    local data = Csv.history(state, key, condenser_cell)
    local rate_rows = 0
    for _, row in ipairs(data.rows) do
      assert(row.rate_scope == "crafting_machines")
      if row.record == "rate" then
        rate_rows = rate_rows + 1
        close_to(row.produced, produced)
        close_to(row.consumed, 0)
      end
    end
    assert(rate_rows == 1, "Hybrid CSV must report only the covered crafting rate bucket")
  end

  machine.get_recipe = function() return { name = recipe } end
  condenser_cell.members = members(machine)
  expect_crafting_history(0)
  storage.bins[0].cell = { [condenser_cell.id] = { [recipe] = { c = 2, n = 2 } } }
  expect_crafting_history(100)

  machine.get_recipe = function() return nil end
  expect_crafting_history(100)
  game.tick = (state.period + 1) * 60
  assert(History.cell_history(state.period, key, condenser_cell).power_only,
    "Recorded crafts outside the selected window must leave power equipment History unavailable")

  machine.get_recipe, condenser_cell.members = old_get_recipe, {}
  storage.production_cells.records[condenser_cell.id] = nil
  game.tick, storage.bins, storage.rings = old_tick, old_bins, old_rings
  history(tabs, 1)
end
local group_picker = find(balance_ui, function(el) return el.tags.ssk_ui == "bal_group" end)
local group_index
for index, id in pairs(state.bal_entries_group_ids) do
  if id == "production-flow-electricity" then group_index = index end
end
group_picker.selected_index = assert(group_index)
assert(UI.on_selection {player_index = player.index, element = group_picker})
select_power("bal_cell_entry", Power.electricity)
assert(not find(balance_ui, function(el) return el.tags.ssk_ui == "bal_cell_entry" and el.tags.key == steam_key end))

history(tabs, 2)
expect_two_tabs(tabs)
assert(state.bal_mode == "history" and tabs.selected_tab_index == 2)
assert(tabs.ssk_balance_history_tab.tooltip[1] == "production-flow.balance-cell-history-help")
local cell_history = tabs.ssk_history_panel
assert(cell_history.ssk_cell_power_history.ssk_history_toolbar)
assert(cell_history.ssk_cell_power_history.tags.ssk_electricity_history.scope:find("/0/0", 1, true),
  "Cell History must select the external grid")
select_power("bal_cell_entry", Power.heat)
assert(LOC(cell_history.ssk_cell_power_info.caption):find("Heat history", 1, true)
  and not cell_history.ssk_cell_power_history)
select_power("bal_cell_entry", Power.electricity)
local jump = cell_history.ssk_cell_power_header.ssk_material_heading.ssk_jump_to_cells
assert(jump.tags.cell_id == 1 and jump.enabled)
click(jump)
assert(state.tab_id == "cells" and state.cells.selected == 1 and state.cells.view == "history")
local function cell_history_body()
  local panel = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split.ssk_cell_views.ssk_cell_history
  return panel.ssk_cell_history_body
end
assert(cell_history_body().ssk_cell_grid_history.tags.ssk_electricity_history.scope:find("/0/0", 1, true),
  "Jumping from Balance Electricity History must open the external grid")
local function choose_history(picker, key)
  for index, choice in ipairs(picker.tags.materials) do
    if choice == key then
      picker.selected_index = index
      assert(UI.on_selection {player_index = player.index, element = picker})
      return
    end
  end
  error("Missing History selection " .. key)
end
choose_history(cell_history_body().ssk_cell_history_power_picker, steam_key)
assert(not cell_history_body().ssk_cell_grid_history)
local picker = cell_history_body().ssk_history_toolbar.ssk_history_controls.ssk_history_header.ssk_cell_history_material
choose_history(picker, Power.electricity)
assert(cell_history_body().ssk_cell_grid_history)
local power_only = record(members(turbine, solar, wind, accumulator))
power_only.id, power_only.ports = 7, {inputs = {}, outputs = {[Power.electricity] = true}}
storage.production_cells.records[7] = power_only
UI.show_cell(player, power_only.id)
local grid_history = assert(cell_history_body().ssk_cell_grid_history)
assert(grid_history.tags.ssk_electricity_history.scope:find("/0/0", 1, true), "Cells History must select the external grid")
assert(cell_history_body().ssk_cell_history_info.caption[1] == "production-flow.elec-bal-cell-primary-grid")
local thermal = record(members(reactor))
thermal.id, thermal.ports = 8, {inputs = {}, outputs = {[Power.heat] = true}}
storage.production_cells.records[8] = thermal
UI.show_cell(player, thermal.id)
assert(not cell_history_body().ssk_cell_grid_history
  and cell_history_body().ssk_cell_history_info.caption[1] == "production-flow.elec-bal-heat-no-history")
storage.production_cells.records[standalone.id] = standalone
UI.show_cell(player, standalone.id)
assert(not cell_history_body().ssk_cell_grid_history
  and cell_history_body().ssk_cell_history_info.caption[1] == "production-flow.elec-bal-cell-disconnected")
production.power_members = members(solar)
production.generator_count, production.electric_count = 1, 1
machine.electric_networks = {internal_sub}
UI.show_cell(player, production.id, {width = 1320, height = 820})
state.cells.view = "power"
UI.refresh(player)
local cells_tab = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells
local power_title = cells_tab.ssk_cell_split.ssk_cell_views.ssk_cell_power.ssk_cell_power_bar.ssk_cell_power_title
assert(LOC(power_title.ssk_cell_power_type.caption) == "Production")
UI.close(player, true)
game.tick = pre_inspector_tick
surface.find_entities_filtered, surface.valid, player.force.index = old_find, old_surface_valid, old_force_index
storage.balance_electricity_poles, Sampler.cell_rates, defines.flow_precision_index = old_poles, old_rates, old_precision
Balance.rows = old_balance_rows
storage.production_cells, storage.ui = old_cells, old_ui
prototypes.item, prototypes.fluid = old_items, old_fluids
print("ELECTRICITY POWER FLOW OK: internal grids, saved boundaries, measured/full-speed Balance, CSV and inspector navigation")
