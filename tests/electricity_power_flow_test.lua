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
  burner_prototype = {effectivity = 1, fuel_categories = {["test-chemical"] = true}},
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
  fluidbox_prototypes = {fluidbox("input", cold), fluidbox("output", plasma)}})
local fusion_generator = entity("fusion-generator", "test-fusion-generator", {
  get_max_energy_production = per_tick(50e6), get_fluid_usage_per_tick = per_tick(2),
  fluidbox_prototypes = {fluidbox("input", plasma), fluidbox("output", hot)}})
local solar = entity("solar-panel", "test-solar", {get_max_energy_production = per_tick(60000)})
local burner_generator = entity("burner-generator", "test-burner", {get_max_energy_production = per_tick(4e6),
  burner_prototype = {effectivity = 1, fuel_categories = {["test-chemical"] = true}}})
burner_generator.burner = {currently_burning = {name = coal, quality = {name = "normal"}},
  inventory = {{valid_for_read = true, prototype = wood}}}

local heat, steam_flow, power = "electricity/heat#power-flow", "fluid/steam#power-flow", "electricity/power#power-output"
local rx, hx, tu = "recipe/test-reactor#power-stage", "recipe/test-exchanger#power-stage", "recipe/test-turbine#power-stage"
local fuel_in, spent = "item/uranium-fuel-cell#power-flow", "item/depleted-uranium-fuel-cell#power-output"
local equipment = members(reactor, exchanger, turbine)
local capacity = graph("capacity", equipment)
link(capacity, fuel_in, rx, 0.004, 40)
local heat_link = link(capacity, rx, heat, 100e6, 100)
local spent_link = link(capacity, rx, spent, 0.004, 4.8)
assert(spent_link.rate < heat_link.rate, "The spent cells must have a lighter ribbon than Heat")
link(capacity, heat, hx, 9.7e6, 9.7)
link(capacity, "fluid/water#power-flow", hx, 100, 9.7)
link(capacity, hx, steam_flow, 100, 9.7)
link(capacity, steam_flow, tu, 60, 5.82)
link(capacity, tu, power, 5.82e6, 5.82)
assert(LOC(capacity.nodes[heat].rate_line) == "100 MW")
assert(LOC(capacity.nodes[steam_flow].rate_line) == "100/s")
assert(LOC(capacity.nodes[steam_flow].tooltip):find("Produced 100/s · Consumed 60/s", 1, true))

local measured = graph("measured", equipment)
link(measured, rx, heat, 2.91e6, 2.91)
link(measured, fuel_in, rx, 0.0001164, 1.164)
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
  link(other, "item/coal#power-flow", bl, full and 0.45 or 0.225, full and 1.8 or 0.9)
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
items["copper-cable"] = copper_cable
storage.production_cells.records[1] = hybrid
local measured_rates = Flow.measured_rates
Flow.measured_rates = function() return {["copper-cable"] = {normal = 0.5, bonus = 0}}, 60, 60 end
chart = Flow.build(1, {mode = "measured", period = 60})
Flow.measured_rates = measured_rates
assert(chart.nodes["recipe/copper-cable"] and chart.nodes[rx] and chart.nodes[power])

Cells.cancel(player)
UI.close(player, true)
storage.production_cells, storage.ui = old_cells, old_ui
prototypes.item, prototypes.fluid = old_items, old_fluids
print("ELECTRICITY POWER FLOW OK: saved boundaries, unfiltered condenser, nuclear, boiler, fusion, solar, fluid fuel and hybrid")
