-- Capacity ratio check: the pure rules in scripts/cell_ratio.lua, then the
-- capacity graph and the split Flow layout in mock2's world.
local Ratio = TREQ("scripts.cell_ratio")

local function near(value, expected, what)
  assert(value and math.abs(value - expected) < 1e-9, string.format("%s: expected %.6f, got %s", what, expected, tostring(value)))
end
local function recipe(ingredients, products)
  local r = { ingredients = {}, products = {} }
  for key, amount in pairs(ingredients) do r.ingredients[#r.ingredients + 1] = { key = key, amount = amount } end
  for key, amount in pairs(products) do r.products[#r.products + 1] = { key = key, amount = amount, prod = amount } end
  table.sort(r.ingredients, function(a, b) return a.key < b.key end)
  table.sort(r.products, function(a, b) return a.key < b.key end)
  return r
end
local function rate(normal, machines, entity, bonus)
  return { normal = normal, bonus = bonus or 0, machines = machines, entities = { [entity or "assembling-machine-2"] = machines } }
end
local function line_of(result, key)
  for _, line in ipairs(result.lines) do if line.key == key then return line end end
end
local function entry_of(list, key)
  for _, entry in ipairs(list) do if entry.key == key then return entry end end
end

-- Balanced chain: plates feed gears exactly.
local chain = {
  plate = recipe({ ["item/ore"] = 1 }, { ["item/plate"] = 2 }),
  gear = recipe({ ["item/plate"] = 2 }, { ["item/gear"] = 1 }),
}
local balanced = Ratio.compute({ plate = rate(1, 1), gear = rate(1, 2) }, chain)
assert(#balanced.lines == 1 and balanced.lines[1].key == "item/plate", "Only the plate is an intermediate")
local plate = balanced.lines[1]
assert(plate.status == "balanced" and not plate.change and plate.relative == 0, "Matching plates are balanced")
near(plate.made, 2, "plate made"); near(plate.used, 2, "plate used")
assert(not balanced.limiting, "A balanced chain has no limiting intermediate")
assert(#balanced.outputs == 1 and balanced.outputs[1].key == "item/gear" and not balanced.outputs[1].intermediate)
near(balanced.outputs[1].rate, 1, "gear export")
assert(#balanced.inputs == 1 and balanced.inputs[1].key == "item/ore")
near(balanced.inputs[1].rate, 1, "ore import")
-- Within the 0.1% tolerance still reads as balanced.
local close = Ratio.compute({ plate = rate(1.0005, 1), gear = rate(1, 2) }, chain)
assert(line_of(close, "item/plate").status == "balanced" and not entry_of(close.outputs, "item/plate"),
  "A near-zero difference is balanced and not exported")

-- Deficit: one cable machine (3/s) for three circuit machines (13.5/s).
local circuits = {
  cable = recipe({ ["item/copper"] = 1 }, { ["item/cable"] = 2 }),
  circuit = recipe({ ["item/iron"] = 1, ["item/cable"] = 3 }, { ["item/circuit"] = 1 }),
}
local short = Ratio.compute({ cable = rate(1.5, 1), circuit = rate(4.5, 3) }, circuits)
local cable = assert(line_of(short, "item/cable"))
assert(cable.status == "deficit" and cable.recipe == "cable" and cable.entity == "assembling-machine-2")
near(cable.net, -10.5, "cable net"); near(cable.per_machine, 3, "cable per machine")
assert(cable.change == 4, "10.5/s short at 3/s each needs 4 more machines, got " .. tostring(cable.change))
assert(short.limiting == cable and cable.limiting, "The cable shortfall limits the cell")
near(short.limiting_fraction, 3 / 13.5, "limiting fraction")
local import = assert(entry_of(short.inputs, "item/cable"))
assert(import.intermediate, "The shortfall is imported and flagged as an intermediate")
near(import.rate, 10.5, "cable import")
assert(short.inputs[1].key == "item/cable" and short.inputs[2].key == "item/iron" and short.inputs[3].key == "item/copper",
  "Inputs sort by rate")
near(entry_of(short.outputs, "item/circuit").rate, 4.5, "circuit export")
-- An exact multiple needs exactly that many machines, not one more.
local exact = Ratio.compute({ cable = rate(1, 1), circuit = rate(2, 2) }, circuits)
assert(line_of(exact, "item/cable").change == 2, "4/s short at 2/s each needs exactly 2")

-- Surplus: removals round down so they never cause a shortfall.
local gears = {
  gear = recipe({ ["item/plate"] = 2 }, { ["item/gear"] = 1 }),
  belt = recipe({ ["item/gear"] = 1, ["item/plate"] = 1 }, { ["item/belt"] = 2 }),
}
local spare = Ratio.compute({ gear = rate(3, 3), belt = rate(1.2, 1) }, gears)
local gear = line_of(spare, "item/gear")
assert(gear.status == "surplus" and gear.change == -1, "1.8/s spare at 1/s each removes 1 machine")
assert(entry_of(spare.outputs, "item/gear").intermediate, "The spare intermediate is exported")
assert(not spare.limiting, "A surplus never limits the cell")
local slight = Ratio.compute({ gear = rate(1.5, 3), belt = rate(1.2, 1) }, gears)
assert(line_of(slight, "item/gear").status == "surplus" and line_of(slight, "item/gear").change == 0,
  "A surplus below one machine removes nothing")

-- Loop: barrels are filled and emptied inside the cell.
local barrels = {
  fill = recipe({ ["fluid/water"] = 50, ["item/barrel"] = 1 }, { ["item/water-barrel"] = 1 }),
  empty = recipe({ ["item/water-barrel"] = 1 }, { ["fluid/water"] = 50, ["item/barrel"] = 1 }),
}
local even = Ratio.compute({ fill = rate(1, 1), empty = rate(1, 1) }, barrels)
assert(#even.lines == 3 and #even.outputs == 0 and #even.inputs == 0, "A closed loop is balanced with no net flow")
for _, line in ipairs(even.lines) do assert(line.status == "balanced", line.key .. " should be balanced") end
local loop = Ratio.compute({ fill = rate(2, 2), empty = rate(1, 1) }, barrels)
assert(line_of(loop, "item/barrel").recipe == "empty" and line_of(loop, "item/barrel").change == 1,
  "Returned barrels come from emptying")
assert(line_of(loop, "item/water-barrel").recipe == "fill" and line_of(loop, "item/water-barrel").change == -1)
assert(line_of(loop, "fluid/water").change == 1 and line_of(loop, "fluid/water").status == "deficit")
assert(loop.limiting.key == "fluid/water" or loop.limiting.key == "item/barrel")
near(loop.limiting_fraction, 0.5, "loop limiting fraction")
assert(loop.limiting.key == "fluid/water", "Equal shortfalls tie-break by key")
-- A recipe that uses more than it makes of a material is not a maker for it.
local sink = Ratio.compute({ waste = rate(1, 1) }, { waste = recipe({ ["item/slag"] = 2 }, { ["item/slag"] = 1, ["item/stone"] = 1 }) })
assert(line_of(sink, "item/slag").status == "deficit" and not line_of(sink, "item/slag").change,
  "No recipe makes the material net, so no machine change is offered")

-- Multiple makers: the recipe with the most machines, ties by name.
local makers = {
  ["gear-a"] = recipe({ ["item/plate"] = 2 }, { ["item/gear"] = 1 }),
  ["gear-b"] = recipe({ ["item/plate"] = 2 }, { ["item/gear"] = 1 }),
  belt = recipe({ ["item/gear"] = 1, ["item/plate"] = 1 }, { ["item/belt"] = 2 }),
}
local most = Ratio.compute({ ["gear-a"] = rate(2, 2, "assembling-machine-1"), ["gear-b"] = rate(3, 3),
  belt = rate(8, 4) }, makers)
local attributed = line_of(most, "item/gear")
assert(attributed.recipe == "gear-b" and attributed.machines == 3 and attributed.change == 3,
  "3/s short goes to the recipe with three machines: " .. tostring(attributed.recipe) .. " " .. tostring(attributed.change))
local tie = Ratio.compute({ ["gear-b"] = rate(2, 2), ["gear-a"] = rate(2, 2, "assembling-machine-1"), belt = rate(8, 4) }, makers)
assert(line_of(tie, "item/gear").recipe == "gear-a" and line_of(tie, "item/gear").entity == "assembling-machine-1",
  "Equal machine counts pick the first recipe name")
-- Mixed machines on one recipe: the most common entity names the change.
local mixed = rate(3, 3)
mixed.entities = { ["assembling-machine-3"] = 1, ["assembling-machine-2"] = 2 }
assert(Ratio.compute({ gear = mixed, belt = rate(8, 4) }, gears).lines[1].entity == "assembling-machine-2")

-- Burner fuel counts as use.
local fuel = Ratio.compute({ nutrients = rate(1, 1, "biochamber"), mash = rate(1, 3, "biochamber") },
  { nutrients = recipe({ ["item/spoilage"] = 10 }, { ["item/nutrients"] = 1 }),
    mash = recipe({ ["item/fruit"] = 1 }, { ["item/mash"] = 3 }) },
  { ["item/nutrients"] = { mash = 1.5 } })
local nutrients = line_of(fuel, "item/nutrients")
assert(nutrients and nutrients.status == "deficit" and nutrients.change == 1, "Burned fuel counts toward use")

-- Sorting: largest relative imbalance first, balanced last, ties by key.
local order = Ratio.compute({ cable = rate(1.5, 1), circuit = rate(4.5, 3), plate = rate(1, 1), gear = rate(1, 2) },
  { cable = circuits.cable, circuit = circuits.circuit, plate = chain.plate, gear = chain.gear })
assert(order.lines[1].key == "item/cable" and order.lines[2].key == "item/plate", "Imbalanced lines come first")
-- Determinism: insertion order of the inputs does not matter.
local again = Ratio.compute({ circuit = rate(4.5, 3), cable = rate(1.5, 1) }, circuits)
assert(again.lines[1].change == short.lines[1].change and #again.inputs == #short.inputs)
for i, entry in ipairs(again.inputs) do assert(entry.key == short.inputs[i].key) end

-- In the mod: Capacity rates carry machine counts, the selected cell's
-- capacity graph carries the ratio, and the Flow area splits three quarters / one quarter.
local Cells = TREQ("scripts.cells")
local Flow = TREQ("scripts.cell_flow")
local CellsUI = TREQ("scripts.cells_ui")
local Capacity = TREQ("scripts.cell_capacity")
local saved_cells, saved_units, saved_shared = storage.production_cells, storage.cell_units, storage.cell_shared_units
local nauvis, next_unit, machines = game.surfaces[1], 995000, {}
local function machine(x, name)
  next_unit = next_unit + 1
  local e = { valid = true, type = "assembling-machine", name = "assembling-machine-2", unit_number = next_unit,
    surface = nauvis, force = game.forces.player, position = { x = x, y = 60.5 }, crafting_speed = 1, productivity_bonus = 0,
    products_finished = 0, crafting_progress = 0, bonus_progress = 0 }
  e.get_recipe = function() return { name = name } end
  machines[e.unit_number] = e
  return e
end
machine(0.5, "copper-cable")
machine(4.5, "electronic-circuit")
machine(8.5, "electronic-circuit")
local positions = {}
for unit, e in pairs(machines) do positions[unit] = e.position end
storage.production_cells = { next_id = 2, drafts = {}, deletions = {}, records = {
  [1] = { id = 1, name = "Ratio cell", surface_index = 1, members = machines, positions = positions,
    since = game.tick, display_item = false } } }
Cells.reindex()
local capacity = Capacity.rates(machines)
assert(capacity["electronic-circuit"].machines == 2 and capacity["copper-cable"].machines == 1
  and capacity["electronic-circuit"].entities["assembling-machine-2"] == 2, "Capacity counts machines per recipe")
local graph = Flow.build(1, { mode = "capacity" })
local ratio = assert(graph.ratio, "The capacity graph carries the ratio check")
local wire = assert(line_of(ratio, "item/copper-cable"))
assert(wire.change and wire.change > 0 and ratio.limiting == wire, "Two circuit machines outrun one cable machine")
assert(not Flow.build(1, { mode = "measured", period = 60 }).ratio, "Measured has no ratio check")
assert(not Flow.build(nil, { mode = "capacity" }).ratio, "The All view has no ratio check")

local player = game.players[1]
local holder = player.gui.screen.add { type = "flow", name = "ssk_ratio_test_holder" }
local state = { selected = 1, mode = "capacity", chart = {}, sidx = 1, period = 60 }
CellsUI.fill(player, holder, state, 1800, 900, true)
local body = holder.ssk_cell_split.ssk_cell_views.ssk_cell_chart.ssk_cell_body
local panel = assert(body.ssk_cell_ratio, "Capacity shows the ratio list")
local content_width = 1800 - holder.ssk_cell_split.ssk_cell_sidebar.style.width - 8 - 16
assert(panel.style.width == math.floor(content_width / 4), "The ratio list takes a quarter")
assert(body.ssk_cell_plot.style.width == content_width - panel.style.width - 8, "The chart keeps the rest")
assert(body.children[1] == body.ssk_cell_plot and body.children[2] == panel, "Chart left, ratio right")
local content = panel.ssk_cell_ratio_scroll.ssk_cell_ratio_content
assert(content.ssk_cell_ratio_limiting, "The limiting intermediate is called out")
local found = false
for _, child in ipairs(content.ssk_cell_ratio_lines.children) do
  if child.tags.ssk_cell_ratio == "item/copper-cable" then found = true end
end
assert(found, "The cable line is listed")
assert(panel.ssk_cell_ratio_bar.ssk_cell_ratio_help.tags.ssk_ui == "cell_create_help", "The help button opens Cells help")
-- An unchanged refresh keeps the list (and its scroll position).
CellsUI.fill(player, holder, state, 1800, 900, false)
assert(body.ssk_cell_ratio == panel and panel.valid, "An unchanged refresh keeps the ratio list")
-- Keep totals and adjustment fixed while the recommended machine and its tooltip change.
local scroll = panel.ssk_cell_ratio_scroll
local function recommendation()
  local children = content.ssk_cell_ratio_lines.children
  for i, child in ipairs(children) do
    if child.tags.ssk_cell_ratio == wire.key then return children[i + 4] end
  end
end
wire.entity, wire.recipe, wire.per_machine = "assembling-machine-1", "copper-cable", 1.234
CellsUI.render_ratio(body, ratio, panel.style.width, panel.style.height, state)
local row = assert(recommendation())
assert(row.caption:find("assembling-machine-1", 1, true) and row.tooltip[#row.tooltip] == "1.234",
  "Recommendation and tooltip update when the totals stay constant")
assert(scroll.valid and panel.ssk_cell_ratio_scroll == scroll, "Recommendation changes preserve the scroll pane")
-- Measured uses the whole width again.
state.mode = "measured"
CellsUI.fill(player, holder, state, 1800, 900, false)
assert(not body.ssk_cell_ratio and body.ssk_cell_plot.style.horizontally_stretchable
  and body.ssk_cell_plot.style.maximal_width == content_width, "Measured removes the ratio list")
holder.destroy()

storage.production_cells, storage.cell_units, storage.cell_shared_units = saved_cells, saved_units, saved_shared
print("CELL RATIO OK")
