-- Private native fixture. Dispatches registered handlers using real GUI and entities.
local T = {}
local Handoff = require("scripts.cell_train_handoff")
local RateTips = require("scripts.cell_train_rate_tips")
local RecipeDetails = require("scripts.recipe_details")
local Selection = require("shared.cell_selection")
local Sprites = require("shared.sprites")
local Palette = require("shared.palette")
local Flow = require("scripts.cell_flow")
local Scope = require("scripts.force_scope")
local MachineRate = require("scripts.cell_rate_machine")
local Cells = require("scripts.cells")
local Outlines = require("scripts.cell_outlines")
local Sampler = require("scripts.sampler")
local CellsUI = require("scripts.cells_ui")
local Rail = require("scripts.cell_rail")
local RailUI = require("scripts.cell_rail_ui")
local compact_number = require("scripts.compact_number")
local Model = require("scripts.model")
local View = require("scripts.view")
local Sankey = require("scripts.sankey_ui")
local Balance = require("scripts.balance")
local BalanceUI = require("scripts.balance_ui")
local History = require("scripts.history")
local ChestStock = require("scripts.chest_stock")
local HelpUI = require("scripts.help_ui")
local NativeLocale = require("scripts.test_locale_native")
local expected_names, name_requests = {}, {}
-- The construction checks assert full-speed rates; measured rates are checked
-- separately once the machines have run on real ingredients.
local CAPACITY = {mode = "capacity"}

function T.on_translated(event)
  NativeLocale.on_translated(event)
  local key = name_requests[event.id]
  if key then
    assert(event.translated, "Missing native prototype translation: " .. key)
    expected_names[key] = event.result
  end
end

local function find(parent, key, value, part, material)
  if parent.tags[key] == value and (not part or parent.tags.part == part)
    and (not material or parent.tags.key == material) then return parent end
  for _, element in ipairs(parent.children) do
    local found = find(element, key, value, part, material)
    if found then return found end
  end
end

local function click(player, parent, key, value)
  local element = assert(find(parent, key, value), value)
  script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = element}
end

-- Adds a boundary item through the editor's + button and the material picker.
local function ports(player, side)
  return player.gui.screen.ssk_cells.ssk_cell_panel.ssk_cell_ports[side]
end

local function add_port(player, side, key)
  local grid = ports(player, side).slots.scroll.materials
  assert(grid.children[#grid.children] == grid.add_material, "The picker opens from the first free slot")
  click(player, grid.add_material, "side", side)
  local popup = assert(player.gui.screen.ssk_material_picker, "+ opens the material picker")
  local kind, name = key:match("^(%a+)/(.+)$")
  local group = prototypes[kind][name].group.name
  local function group_tab(element)
    if element.tags.ssk_picker == "group" and element.tags.group == group then return element end
    for _, child in ipairs(element.children) do
      local found = group_tab(child)
      if found then return found end
    end
  end
  local tab = group_tab(popup)
  if tab then script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = tab} end
  click(player, player.gui.screen.ssk_material_picker, "key", key)
  assert(not player.gui.screen.ssk_material_picker and find(ports(player, side), "key", key).toggled,
    "The picked item joins the boundary")
end

local function select_area(player, entities)
  script.get_event_handler(defines.events.on_player_selected_area){
    player_index = player.index, item = Selection.tool, surface = player.surface, entities = entities,
  }
end

local function screenshot(player, name)
  game.take_screenshot{player = player, path = "cells/" .. name .. ".png",
    resolution = {1920, 1080}, show_gui = true, force_render = true}
end

local function tooltip_preview(player, fields, separate)
  local preview = player.gui.screen.add {type = "flow", name = "ssk_audit_tooltip_preview",
    direction = separate and "horizontal" or "vertical"}
  preview.location = {180, 145}
  local column = preview
  if not separate then column = preview.add {type = "frame", direction = "vertical"} end
  for _, field in ipairs(fields) do
    if separate then column = preview.add {type = "frame", direction = "vertical"} end
    local label = column.add {type = "label", caption = field}
    label.style.single_line, label.style.maximal_width, label.style.bottom_margin = false, separate and 360 or 440, 8
  end
end

local function check_directional_history(panel)
  local checked = {}
  local reason = "production-flow.cells-interval-directional-unknown"
  local function check(element)
    local tags = element.tags
    if tags.ssk_interval_card == "item/iron-gear-wheel" then
      for _, field in ipairs({"required_rate", "required", "measured_rate"}) do
        local metric = element.comparison[field]
        assert(metric.caption == "—" and metric.tooltip[1] == reason, field)
      end
      checked[tags.side] = true
    end
    for _, child in ipairs(element.children) do check(child) end
  end
  check(panel)
  assert(checked.inputs and checked.outputs, "Both directional history cards must be shown")
end

local function dense_chart()
  local graph = { nodes = {}, links = {}, columns = { "Inputs", "Outputs" }, chart_zoom = true, mode = "measured" }
  for i = 1, 152 do
    local key = "item/copper-plate#" .. i
    graph.nodes[key] = { key = key, kind = "item", prod = 2, cons = 0, tier = 2, loops = {} }
  end
  for i = 1, 2 do
    local key = "item/iron-plate#" .. i
    graph.nodes[key] = { key = key, kind = "item", prod = 0, cons = 152, tier = 1, loops = {} }
    for j = 1, 152 do
      local output = "item/copper-plate#" .. j
      graph.links[key .. ">" .. output] = { from = key, to = output, rate = 1, details = {} }
    end
  end
  return graph
end

local function outlines(player, slot)
  local mine = storage.cell_outlines and storage.cell_outlines[player.index]
  return mine and mine[slot or "map"]
end

local function cells_tab(player)
  local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
  for i, id in ipairs(tabs.tags.ssk_tab_ids) do
    if id == "cells" then
      if tabs.selected_tab_index ~= i then
        tabs.selected_tab_index = i
        script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = tabs}
      end
      return player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split
    end
  end
  error("Cells tab missing")
end

local function chart_canvas(chart)
  return assert(Sankey.scroll_pane(chart).ssk_canvas, "Missing active chart canvas")
end

local function cells_flow_canvas(player)
  local chart = cells_tab(player).ssk_cell_views.ssk_cell_chart
  return chart_canvas(chart.ssk_cell_body.ssk_cell_plot)
end

-- The tab lists cells in production order, so look rows up by cell id.
local function row_of(player, id)
  for i, cell_id in ipairs(storage.ui[player.index].cells.ids) do
    if cell_id == id then return i + 1 end
  end
end

local function has_caption(element, key)
  local caption = element.caption
  if type(caption) == "table" and caption[1] == key then return true end
  for _, child in ipairs(element.children) do if has_caption(child, key) then return true end end
  return false
end

local function assert_tooltips(grid)
  for _, entry in ipairs(grid.children) do
    if entry.caption ~= "" or entry.type == "textfield" then
      assert(type(entry.tooltip) == "table" and #entry.tooltip > 0, "Missing tooltip for " .. entry.name)
    end
  end
end

local function current_view(pane)
  return pane.tags.view_ids[pane.selected_tab_index]
end

local function select_view(pane, view)
  for index, id in ipairs(pane.tags.view_ids) do
    if id == view then
      pane.selected_tab_index = index
      return
    end
  end
  error("Missing Cells view " .. view)
end

local REFINERY_OUTPUTS = { ["heavy-oil"] = 5, ["light-oil"] = 60, ["petroleum-gas"] = 55 }

local function edit_refinery(player, UI)
  local surface = game.create_surface("cells-refinery-test")
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  local tiles = {}
  for x = -18, 18 do
    for y = -6, 6 do tiles[#tiles + 1] = {name = "lab-dark-1", position = {x, y}} end
  end
  surface.set_tiles(tiles)
  local cells = storage.production_cells
  local record = { id = cells.next_id, name = "Oil refinery", display_item = "fluid/petroleum-gas",
    surface_index = surface.index, since = game.tick, members = {}, positions = {},
    ports = { inputs = { ["fluid/crude-oil"] = true, ["fluid/water"] = true }, outputs = {} } }
  for i = 1, 6 do
    local refinery = i <= 5
    local recipe = refinery and "advanced-oil-processing" or "heavy-oil-cracking"
    player.force.recipes[recipe].enabled = true
    local machine = assert(surface.create_entity { name = refinery and "oil-refinery" or "chemical-plant",
      position = { i * 5 - 18, 0 }, force = player.force, raise_built = true })
    assert(machine.set_recipe(recipe))
    record.members[machine.unit_number] = machine
    record.positions[machine.unit_number] = machine.position
  end
  cells.records[record.id], cells.next_id = record, record.id + 1
  storage.cell_test_refinery = record.id
  local us = storage.ui[player.index]
  us.tab_id, us.surface = "cells", surface.name
  us.cells.selected, us.cells.view, us.cells.mode, us.cells.chart = record.id, "flow", "capacity", {}
  UI.open(player)
  click(player, cells_tab(player), "ssk_ui", "cell_edit")
  for _, material in ipairs({"heavy-oil", "light-oil", "petroleum-gas"}) do
    local key = "fluid/" .. material
    local outputs = ports(player, "outputs")
    assert(not find(outputs, "key", key).toggled)
    click(player, outputs, "key", key)
    assert(find(ports(player, "outputs"), "key", key).toggled)
  end
  click(player, ports(player, "outputs"), "key", "fluid/heavy-oil")
  local outputs = ports(player, "outputs")
  assert(not find(outputs, "key", "fluid/heavy-oil").toggled
    and find(outputs, "key", "fluid/light-oil").toggled and find(outputs, "key", "fluid/petroleum-gas").toggled,
    "Each refinery output toggles independently")
  click(player, outputs, "key", "fluid/heavy-oil")
end

local function check_refinery_overview(player, record)
  local graph = Flow.build(nil, {mode = "capacity", surface = record.surface_index})
  local key = "recipe/cell-" .. record.id
  for material, rate in pairs(REFINERY_OUTPUTS) do
    assert(record.ports.outputs["fluid/" .. material])
    local link = graph.links[key .. ">fluid/" .. material .. "#surface-" .. record.surface_index .. "-output"]
    assert(math.abs(assert(link).rate - rate) < 1e-7, "Wrong net output for " .. material)
  end
  for material, rate in pairs({ ["crude-oil"] = 100, water = 65 }) do
    local link = graph.links["fluid/" .. material .. "#surface-" .. record.surface_index .. "-input>" .. key]
    assert(math.abs(assert(link).rate - rate) < 1e-7, "Wrong input for " .. material)
  end
  local chart = cells_flow_canvas(player)
  local state = {split_raw = false}
  Sankey.defaults(state)
  local layout = View.build(player, state, 1050, 715, graph)
  local bar = layout.nodes[key]
  assert(bar.width == 96 and #bar.fins == 2 and #bar.fouts == 3)
  local ribbons = storage.sk_render[player.index .. ":cells"].ribbons
  local function close(a, b) return math.abs(a - b) < 1e-6 end
  local function check_stack(segments, input)
    local y, ratio = bar.y, nil
    for _, segment in ipairs(segments) do
      local edge = input and segment.y2 or segment.y1
      local height = segment.cell_band_h
      assert(height >= 28 and height + 1e-6 >= segment.t and close(edge + segment.t / 2, y + height / 2),
        "Ribbon center must follow its band and bands must touch")
      if height > 28.000001 then
        ratio = ratio or height / segment.rate
        assert(close(height / segment.rate, ratio), "Bands above the floor are proportional to their rates")
      end
      local endpoint = input and segment.link.a or segment.link.b
      local material = endpoint.group_key
      local hit = assert(find(chart, "cell_material", material, "bar"))
      assert(hit.tags.key == key and hit.tags.side == (input and "inputs" or "outputs"))
      local icon = assert(find(chart, "cell_material", material, "icon"))
      assert(icon.sprite == material and icon.style.minimal_width == 22 and icon.style.minimal_height == 22)
      assert(hit.sprite == Sprites.bar(endpoint.color), "Bands use the full material colour")
      local shaded = false
      for _, ribbon in ipairs(ribbons) do
        if ribbon.kind == "bar" and ribbon.from == segment.from and ribbon.to == segment.to then
          assert(ribbon.elem.sprite == Sprites.bar(Palette.muted(endpoint.color)), "Flow ribbons use the shaded material colour")
          shaded = true
        end
      end
      assert(shaded, "Expected a straight ribbon section for " .. material)
      y = y + height
      if material == "fluid/heavy-oil" then assert(close(height, 28), "Small heavy-oil output needs the icon floor") end
    end
    assert(close(y, bar.y + bar.h), "Both stacks fill the bar")
  end
  check_stack(bar.fins, true)
  check_stack(bar.fouts, false)
  assert(find(chart, "ssk_label", key).caption == "[img=utility/right_arrow] " .. record.name)
  log("CELL REFINERY BANDS PASS: two inputs and three independently selected net outputs")
end

local function show_bioflux_fuel(player, UI)
  local surface, cells = game.surfaces.nauvis, storage.production_cells
  assert(storage.cell_burner_prototypes.biochamber, "The startup index includes biochambers")
  local record = { id = cells.next_id, name = "Bioflux", display_item = "bioflux",
    surface_index = surface.index, since = game.tick, members = {}, positions = {},
    ports = { inputs = { ["item/jelly"] = true, ["item/yumako-mash"] = true },
      outputs = { ["item/bioflux"] = true } } }
  for i, name in ipairs({ "bioflux", "bioflux", "bioflux", "nutrients-from-bioflux" }) do
    player.force.recipes[name].enabled = true
    local machine = assert(surface.create_entity {
      name = "biochamber", position = { i * 4, -12 }, force = player.force, raise_built = true,
    })
    assert(machine.set_recipe(name))
    if i == 1 then machine.burner.currently_burning = { name = "nutrients" } end
    record.members[machine.unit_number] = machine
    record.positions[machine.unit_number] = machine.position
  end
  cells.records[record.id] = record
  local graph = Flow.build(record.id, CAPACITY)
  local port = assert(graph.links["item/bioflux>item/bioflux#cell-output"])
  assert(math.abs(port.rate - 1) < 1e-6, port.rate)
  local loop = assert(graph.fuel_returns[1])
  assert(loop.key == "item/nutrients" and #loop.consumers == 2)
  assert(math.abs(loop.consumers[1].rate - 0.75) < 1e-6, loop.consumers[1].rate)
  assert(math.abs(loop.consumers[2].rate - 0.25) < 1e-6, loop.consumers[2].rate)
  assert(not graph.nodes["item/nutrients#cell-fuel-input"], "A cold start is separate from running demand")
  local us = storage.ui[player.index]
  us.tab_id, us.surface = "cells", surface.name
  us.cells.selected, us.cells.view, us.cells.mode, us.cells.chart = record.id, "flow", "capacity", {}
  UI.open(player)
  local chart = cells_flow_canvas(player)
  assert(find(chart, "key", "item/bioflux#cell-output"))
  assert(find(chart, "ssk_cell_fuel", "item/nutrients"), "The capacity chart draws a nutrient return")
  assert(not find(chart, "key", "item/nutrients#cell-output"))
  assert(not find(chart, "ssk_return_direction", "left"), "Inline markers are off by default")
  local machine_rates = MachineRate.calculate(record)
  assert(machine_rates.status == "ok", tostring(machine_rates.status))
  assert(math.abs(machine_rates.net["item/nutrients"] or 0) < 1e-6, "Undeclared nutrients must balance to zero")
  -- The nutrient recipe supplies 0.75 nutrients/s after its own fuel use.
  local expected_bioflux = 6 - 5 * (0.75 / 59.75)
  local bioflux = machine_rates.net["item/bioflux"]
  assert(bioflux and math.abs(bioflux - expected_bioflux) < 1e-5,
    "Steady-state bioflux export was " .. tostring(bioflux) .. "/s, expected " .. expected_bioflux .. "/s")
  local demand = 0
  for _, group in ipairs(machine_rates.recipes) do
    for _, input in ipairs(group.inputs) do
      if input.key == "item/nutrients" then demand = demand + input.raw end
    end
  end
  assert(math.abs(demand - 1) < 1e-6, "Burning and idle biochambers both contribute running fuel")
  log(string.format("CELL BIOFLUX FUEL PASS: %.6f Bioflux/s at steady state, 1 nutrient/s raw fuel demand", bioflux))
end

local function show_recipe_returns(player, UI)
  -- Feed known rates from native recipes into the regular Full Sankey entry
  -- point so this test does not depend on waiting for matching machine cycles.
  local model = { seconds = 60, edges = {}, residuals = {}, used = {}, rates = { recipes = {} } }
  for _, name in ipairs({ "water-barrel", "empty-water-barrel", "kovarex-enrichment-process" }) do
    local recipe = assert(storage.graph.recipes[name])
    local rate = name == "kovarex-enrichment-process" and 0.05 or 1
    model.used[#model.used + 1] = name
    model.rates.recipes[name] = { normal_cps = rate, cps = rate }
    for _, part in ipairs(recipe.ingredients) do
      local amount = part.amount * rate
      local residual = model.residuals[part.key] or { prod = 0, cons = 0 }
      residual.cons = residual.cons + amount
      model.residuals[part.key] = residual
      model.edges[#model.edges + 1] = { from = part.key, to = "recipe/" .. name, rate = amount, reversing = recipe.reversing }
    end
    for _, part in ipairs(recipe.products) do
      local amount = part.amount * rate
      local residual = model.residuals[part.key] or { prod = 0, cons = 0 }
      residual.prod = residual.prod + amount
      model.residuals[part.key] = residual
      model.edges[#model.edges + 1] = { from = "recipe/" .. name, to = part.key, rate = amount, reversing = recipe.reversing }
    end
  end
  local original = Model.build
  Model.build = function() return model end
  local us = storage.ui[player.index]
  us.tab_id, us.view, us.live = "sankey", "detail", false
  UI.open(player)
  Model.build = original
  local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
  local canvas = chart_canvas(tabs.content_sankey.ssk_chart)
  assert(find(canvas, "ssk_loop_return", "recipe/empty-water-barrel"), "The empty-barrel recipe needs a thin return")
  assert(find(canvas, "ssk_loop_return", "item/uranium-235"), "The returned Kovarex catalyst needs a thin return")
  log("RECIPE RETURNS NATIVE PASS")
  return canvas
end

-- Capacity ratio check: one cable machine for three circuit machines feeding
-- two inserter machines, with gears exactly matched. Cable runs short, circuits
-- have spare output.
local function show_ratio(player, UI)
  local surface = game.create_surface("cells-ratio-test")
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  local tiles = {}
  for x = -24, 24 do
    for y = -6, 6 do tiles[#tiles + 1] = {name = "lab-dark-1", position = {x, y}} end
  end
  surface.set_tiles(tiles)
  local cells = storage.production_cells
  local record = { id = cells.next_id, name = "Inserter assembly", display_item = "inserter",
    surface_index = surface.index, since = game.tick, members = {}, positions = {},
    ports = { inputs = { ["item/copper-plate"] = true, ["item/iron-plate"] = true },
      outputs = { ["item/inserter"] = true } } }
  local plan = { "copper-cable", "electronic-circuit", "electronic-circuit", "electronic-circuit",
    "iron-gear-wheel", "iron-gear-wheel", "inserter", "inserter" }
  local speed
  for i, recipe in ipairs(plan) do
    player.force.recipes[recipe].enabled = true
    local machine = assert(surface.create_entity { name = "assembling-machine-2",
      position = { i * 4 - 18, 0 }, force = player.force, raise_built = true })
    assert(machine.set_recipe(recipe))
    speed = machine.crafting_speed
    record.members[machine.unit_number] = machine
    record.positions[machine.unit_number] = machine.position
  end
  cells.records[record.id], cells.next_id = record, record.id + 1
  Cells.reindex()
  storage.cell_test_ratio = record.id
  local graph = Flow.build(record.id, CAPACITY)
  local ratio = assert(graph.ratio, "Capacity carries the ratio check")
  local lines = {}
  for _, line in ipairs(ratio.lines) do lines[line.key] = line end
  -- Every recipe here takes 0.5 s: one machine crafts 2 * speed per second.
  local crafts = 2 * speed
  local cable, circuit, gear = lines["item/copper-cable"], lines["item/electronic-circuit"], lines["item/iron-gear-wheel"]
  assert(cable and math.abs(cable.made - 2 * crafts) < 1e-9 and math.abs(cable.used - 9 * crafts) < 1e-9)
  assert(cable.status == "deficit" and cable.recipe == "copper-cable" and cable.entity == "assembling-machine-2"
    and cable.change == 4, "Cable needs 4 more machines: " .. serpent.line(cable))
  assert(circuit and circuit.status == "surplus" and circuit.change == -1, "One circuit machine is spare: " .. serpent.line(circuit))
  assert(gear and gear.status == "balanced", "Gears match their users")
  assert(ratio.limiting == cable and math.abs(ratio.limiting_fraction - 2 / 9) < 1e-9)
  assert(ratio.lines[1] == cable and ratio.lines[#ratio.lines] == gear, "Largest imbalance first, balanced last")
  assert(ratio.outputs[1].key == "item/inserter" and ratio.outputs[2].key == "item/electronic-circuit")
  local us = storage.ui[player.index]
  us.tab_id, us.surface = "cells", surface.name
  us.cells.selected, us.cells.view, us.cells.mode, us.cells.chart = record.id, "flow", "capacity", {}
  UI.open(player)
  local body = cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_body
  local panel = assert(body.ssk_cell_ratio, "Capacity splits the Flow area")
  local plot = body.ssk_cell_plot
  assert(body.children[1] == plot and body.children[2] == panel)
  local total = plot.style.maximal_width + 8 + panel.style.maximal_width
  assert(math.abs(panel.style.maximal_width - math.max(CellsUI.RATIO_MIN, math.floor(total / 4))) <= 1,
    "The ratio list takes a quarter: " .. panel.style.maximal_width .. " of " .. total)
  assert(plot.ssk_sp.style.maximal_width == plot.style.maximal_width, "The chart stays inside its allotted width")
  assert(find(plot, "key", "recipe/inserter"), "The chart draws the cell")
  local content = panel.ssk_cell_ratio_scroll.ssk_cell_ratio_content
  assert(content.ssk_cell_ratio_limiting and find(content, "ssk_cell_ratio", "item/copper-cable"))
  log(string.format("CELL RATIO NATIVE PASS: cable %+.2f/s needs +%d machines, circuits %+.2f/s spare %d, limiting %.0f%%; panel %d of %d px",
    cable.net, cable.change, circuit.net, -circuit.change, ratio.limiting_fraction * 100, panel.style.maximal_width, total))
end

-- One real client changes teams on the same surface. Both forces get local id 1.
local function exercise_team(player, UI, index)
  local machines = storage.team_machines
  local other = index == 1 and 2 or 1
  assert(not Scope.spectator(player))
  local label = index == 1 and "Copper team" or "Gear team"
  assert(not player.gui.screen.ssk_main, "Previous team's window survived a force change")
  UI.open(player)
  click(player, player.gui.screen.ssk_main, "ssk_ui", "cells")
  local function editor() return assert(player.gui.screen.ssk_cells) end
  click(player, editor(), "ssk_cell", "select")
  select_area(player, machines)
  local data = assert(Scope.team(player.force))
  local draft = data.production_cells.drafts[player.index]
  assert(draft.members[machines[index].unit_number] and not draft.members[machines[other].unit_number])
  editor().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = label
  click(player, editor(), "ssk_cell", "save")
  assert(data.production_cells.records[1].name == label and table_size(data.production_cells.records) == 1)
  assert(data.machines[machines[index].unit_number] and not data.machines[machines[other].unit_number])
  UI.open(player)
  cells_tab(player)
  assert(not player.gui.screen.ssk_main.ssk_window_bar.ssk_force_picker)
  assert(#storage.ui[player.index].cells.ids == 1, "The tree must show only the current team's cell")
end

local function watch_team(player, index)
  local membership = player.force
  local force = storage.team_machines[index].force
  local picker = assert(player.gui.screen.ssk_main.ssk_window_bar.ssk_force_picker)
  for i, name in ipairs(picker.items) do if name == force.name then picker.selected_index = i end end
  script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = picker}
  assert(Scope.spectator(player) and player.force == membership and Scope.view(player) == force)
  local root = player.gui.screen.ssk_main
  assert(root.ssk_window_bar.ssk_force_picker.get_index_in_parent() + 1 == root.ssk_window_bar.ssk_surface_label.get_index_in_parent())
  local tab = cells_tab(player)
  local rows = tab.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
  local label = index == 1 and "[img=item/copper-cable] Copper team" or "[img=item/iron-gear-wheel] Gear team"
  assert(#rows.items == 2 and rows.items[2] == label, "The list shows the observed team with its display icon")
  assert(not tab.ssk_cell_sidebar.ssk_cell_list_bar.ssk_cell_new_button.enabled)
  local edit = assert(find(tab, "ssk_ui", "cell_edit"))
  assert(not edit.enabled)
  script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = edit}
  assert(not player.gui.screen.ssk_cells and not next(Scope.team(force).production_cells.drafts))
end

local function interval_fixture(player)
  local surface = game.create_surface("cell-interval-witness")
  surface.request_to_generate_chunks({0, 0}, 4)
  surface.force_generate_chunk_requests()
  player.force.chart(surface, {{-32, -96}, {32, 96}})
  for _, entity in pairs(surface.find_entities_filtered {
    area = {{-12, -90}, {12, 90}}, type = {"tree", "simple-entity", "cliff"},
  }) do entity.destroy() end
  local function spawn(name, x, y)
    return assert(surface.create_entity {
      name = name, position = {x, y}, direction = defines.direction.north, force = player.force,
    })
  end
  for y = -80, 80, 2 do spawn("straight-rail", 0, y) end
  local input, output = spawn("train-stop", 2, 0), spawn("train-stop", 2, -48)
  input.backer_name, output.backer_name = "[item=iron-plate]", "[item=iron-gear-wheel]"
  assert(input.connected_rail and output.connected_rail)
  local loco = spawn("locomotive", 0, 50)
  local wagon = spawn("cargo-wagon", 0, 57)
  local fluid = spawn("fluid-wagon", 0, 64)
  assert(loco.train == wagon.train and fluid.train == loco.train)
  fluid.insert_fluid {name = "water", amount = 20000}
  loco.get_fuel_inventory().insert {name = "coal", count = 20}
  loco.train.schedule = {current = 1, records = {{station = input.backer_name,
    wait_conditions = {{type = "time", ticks = 7200, compare_type = "and"}}}, {station = output.backer_name,
    wait_conditions = {{type = "time", ticks = 600, compare_type = "and"}}}}}
  loco.train.manual_mode = false
  local machine = spawn("assembling-machine-2", 7, 6)
  assert(machine.set_recipe("iron-gear-wheel"))
  local supply = spawn("steel-chest", 4.5, 6.5)
  supply.get_inventory(defines.inventory.chest).insert {name = "iron-plate", count = 50}
  local feeder = spawn("inserter", 5.5, 6.5)
  feeder.direction = defines.direction.west
  local cells = storage.production_cells
  local id = cells.next_id
  -- The seeded visits below belong to a cell observed since the start of the map.
  local record = {id = id, name = "Train interval witness", surface_index = surface.index, since = 0,
    members = {[machine.unit_number] = machine}, positions = {[machine.unit_number] = machine.position},
    ports = {inputs = {["item/iron-plate"] = true}, outputs = {["item/iron-gear-wheel"] = true}},
    stops = {
      [input.unit_number] = {entity = input, role = "import", buffers = {}},
      [output.unit_number] = {entity = output, role = "export", buffers = {}},
    },
  }
  cells.records[id], cells.next_id = record, id + 1
  Cells.reindex()
  assert(storage.cell_rail.stops[input.unit_number].since == game.tick
    and storage.cell_rail.stops[output.unit_number].since == game.tick)
  storage.train_rate_witness = {stop = input, output = output, wagon = wagon, fluid = fluid, id = record.id}
  return record, surface
end

local function other_surface_train(player, station)
  local surface = game.create_surface("cell-scheduled-train-witness")
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  local tiles = {}
  for x = -4, 4 do
    for y = -12, 12 do tiles[#tiles + 1] = {name = "lab-dark-1", position = {x, y}} end
  end
  surface.set_tiles(tiles)
  local function spawn(name, x, y)
    return assert(surface.create_entity {
      name = name, position = {x, y}, direction = defines.direction.north, force = player.force,
    })
  end
  for y = -8, 8, 2 do spawn("straight-rail", 0, y) end
  local stop = spawn("train-stop", 2, 0)
  stop.backer_name = station
  local train = spawn("locomotive", 0, 4).train
  train.schedule = {current = 1, records = {{station = station,
    wait_conditions = {{type = "time", ticks = 600, compare_type = "and"}}}}}
  return train.id
end

local function dock_buffers(player, witness, exporting)
  local stop = exporting and witness.output or witness.stop
  local wagon, fluid = witness.wagon, witness.fluid
  local surface = stop.surface
  local function spawn(name, x, y, dir)
    return assert(surface.create_entity {name = name, position = {x, y}, direction = dir, force = player.force})
  end
  local y = math.floor(wagon.position.y) + 0.5
  local chest = spawn("steel-chest", 2.5, y)
  spawn(exporting and "fast-inserter" or "inserter", 1.5, y, exporting and defines.direction.east or defines.direction.west)
  local fy = math.floor(fluid.position.y) + 0.5
  local pump = spawn("pump", 2, fy, exporting and defines.direction.west or defines.direction.east)
  local pipe = spawn("pipe", 3.5, fy)
  local tank = spawn("storage-tank", 5.5, fy + 1, defines.direction.north)
  local buffers = storage.production_cells.records[witness.id].stops[stop.unit_number].buffers
  buffers[chest.unit_number], buffers[tank.unit_number] = chest, tank
  if not exporting then witness.input_chest = chest end
  witness.tank, witness.pump, witness.pipe = tank, pump, pipe
  pump.energy = pump.electric_buffer_size
end

-- Exercise actual loader/container targets rather than a mocked adjacency.
-- The middle belt keeps the two loaders from sharing a tile or a container.
local function check_wagon_loaders(player, witness)
  local surface, wagon = witness.stop.surface, witness.wagon
  local y = math.floor(wagon.position.y) + 2.5
  local function spawn(name, x, direction)
    return assert(surface.create_entity {name = name, position = {x, y},
      direction = direction, force = player.force})
  end
  local chest = spawn("steel-chest", 5.5, defines.direction.north)
  for _, incoming in ipairs({true, false}) do
    local direction = incoming and defines.direction.east or defines.direction.west
    assert(surface.can_place_entity {name = "ssk-train-test-loader", position = {2.5, y},
      direction = direction, force = player.force}, "Wagon loader must fit beside the wagon")
    local rail_loader = spawn("ssk-train-test-loader", 2.5, direction)
    local belt = spawn("transport-belt", 3.5, direction)
    local chest_loader = spawn("ssk-train-test-loader", 4.5, direction)
    rail_loader.loader_type = incoming and "output" or "input"
    chest_loader.loader_type = incoming and "input" or "output"
    -- Changing loader_type flips its direction; restore the belt flow direction.
    rail_loader.direction, chest_loader.direction = direction, direction
    rail_loader.update_connections()
    chest_loader.update_connections()
    assert(rail_loader.loader_container == wagon and chest_loader.loader_container == chest,
      "Native loader endpoints: " .. serpent.line({incoming = incoming, rail = rail_loader.loader_container,
        chest_target = chest_loader.loader_container, rail_direction = rail_loader.direction,
        chest_direction = chest_loader.direction, rail_type = rail_loader.loader_type,
        chest_type = chest_loader.loader_type, chest_position = chest.position, wagon_position = wagon.position}))
    local stop = {buffers = {[chest.unit_number] = chest}}
    local result = Handoff.inspect(witness.stop, stop, "item", "iron-plate", true, incoming)
    local expected = rail_loader.prototype.belt_speed * 480
    assert(result.rate and math.abs(result.rate - expected) < 1e-7,
      "Native loader throughput: " .. serpent.line({incoming, expected, result}))
    assert(math.abs(result.seconds - 4000 / expected) < 1e-7)
    rail_loader.destroy(); belt.destroy(); chest_loader.destroy()
  end
  chest.destroy()
  log("TRAIN LOADER NATIVE PASS")
end

local function start_stacked_transfer(player, witness, incoming)
  local force, surface, wagon = player.force, witness.stop.surface, witness.wagon
  local y = math.floor(wagon.position.y) + 1.5
  local probe = {started = game.tick, old_bonus = force.belt_stack_size_bonus,
    old_bulk_bonus = force.bulk_inserter_capacity_bonus, station = witness.stop, incoming = incoming,
    last_hand = 0, pickup_step = 0, belt_stack = 0}
  force.belt_stack_size_bonus = 3
  force.bulk_inserter_capacity_bonus = 11
  local sign = incoming and -1 or 1
  local function spawn(name, x, direction)
    return assert(surface.create_entity {name = name, position = {wagon.position.x + x * sign, y},
      direction = direction, force = force})
  end
  local chest = spawn("steel-chest", 6.5, defines.direction.north)
  local wagon_arm = spawn("stack-inserter", 1.5, defines.direction.east)
  local buffer_arm = spawn("stack-inserter", 5.5, defines.direction.east)
  assert(wagon_arm.inserter_target_pickup_count == 16 and buffer_arm.inserter_target_pickup_count == 16)
  probe.chest, probe.arms = chest, {wagon_arm, buffer_arm}
  probe.entities = {chest, wagon_arm, buffer_arm}
  for x = 2.5, 4.5 do probe.entities[#probe.entities + 1] = spawn("express-transport-belt", x, defines.direction.west) end
  probe.belt = probe.entities[5]
  probe.source, probe.target = incoming and wagon or chest, incoming and chest or wagon
  probe.pickup = incoming and buffer_arm or wagon_arm
  assert(probe.source.insert {name = "iron-plate", count = 1800} == 1800)
  storage.stacked_transfer = probe
end

local function tick_stacked_transfer(player, witness)
  local probe = storage.stacked_transfer
  local elapsed = game.tick - probe.started
  for _, arm in ipairs(probe.arms) do arm.energy = arm.electric_buffer_size end
  local hand = probe.pickup.held_stack
  local count = hand.valid_for_read and hand.count or 0
  probe.pickup_step = math.max(probe.pickup_step, count - probe.last_hand)
  probe.last_hand = count
  if probe.belt_stack < 4 then
    for lane = 1, 2 do
      for _, item in ipairs(probe.belt.get_transport_line(lane).get_detailed_contents()) do
        probe.belt_stack = math.max(probe.belt_stack, item.stack.count)
      end
    end
  end
  if elapsed == 180 then
    local result = Handoff.inspect(probe.station, {buffers = {[probe.chest.unit_number] = probe.chest}},
      "item", "iron-plate", true, probe.incoming)
    probe.predicted = result.rate and result.rate * 60
    probe.baseline = probe.target.get_item_count("iron-plate")
  end
  if elapsed < 1980 then return false end
  local actual = 2 * (probe.target.get_item_count("iron-plate") - probe.baseline)
  local tolerance = 0.10
  log(string.format("STACKED TRANSFER %s predicted=%s/min actual=%d/min belt_stack=%d pickup_per_tick=%d tolerance=%.0f%%",
    probe.incoming and "wagon-to-buffer" or "buffer-to-wagon", tostring(probe.predicted), actual,
    probe.belt_stack, probe.pickup_step, 100 * tolerance))
  assert(probe.belt_stack == 4 and probe.pickup_step == 4, "The pickup must take an entire four-item belt stack in one tick")
  assert(probe.predicted and probe.predicted > 0 and math.abs(actual - probe.predicted) <= probe.predicted * tolerance,
    "Stacked transfer estimate must be within 10% of the native result")
  for _, container in ipairs({probe.source, probe.target}) do
    local remaining = container.get_item_count("iron-plate")
    if remaining > 0 then container.remove_item {name = "iron-plate", count = remaining} end
  end
  for _, entity in ipairs(probe.entities) do entity.destroy() end
  player.force.belt_stack_size_bonus = probe.old_bonus
  player.force.bulk_inserter_capacity_bonus = probe.old_bulk_bonus
  storage.stacked_transfer = nil
  if probe.incoming then
    start_stacked_transfer(player, witness, false)
    return false
  end
  log("STACKED TRANSFER NATIVE PASS")
  return true
end

local function show_train_rates(player, side, key, full_rate, other)
  local views = cells_tab(player).ssk_cell_views
  local ids = views.tags.view_ids
  assert(table.concat(ids, ",") == "flow,history,power,map,train_stops,train_history")
  assert(#views.tabs == #ids and not views.ssk_cell_inputs and not views.ssk_cell_outputs)
  assert(storage.ui[player.index].cells.view == "train_history" and views.tags.view_ids[views.selected_tab_index] == "train_history")
  local panel = views.ssk_cell_train_history
  click(player, panel, "ssk_ui", "cell_interval_refresh")
  local field = assert(find(panel, "ssk_interval_other", key))
  local pencil = assert(find(panel, "ssk_interval_edit", key))
  assert(field.tags.side == side and not field.visible and not pencil.toggled)
  local result = field.parent.parent.comparison.required
  assert(result.caption == string.format("%.4g", 4000 / full_rate))
  if other then
    click(player, panel, "ssk_interval_edit", key)
    assert(field.visible and pencil.toggled)
    field.text = tostring(other)
    script.get_event_handler(defines.events.on_gui_text_changed){player_index = player.index, element = field}
    assert(result.caption == string.format("%.4g", 4000 / (full_rate - other)))
    script.get_event_handler(defines.events.on_gui_confirmed){player_index = player.index, element = field}
    assert(field.visible and not field.tags.editing and not pencil.toggled)
    click(player, panel, "ssk_ui", "cell_interval_refresh")
    field = assert(find(panel, "ssk_interval_other", key))
    assert(field.visible and tonumber(field.text) == other and not find(panel, "ssk_interval_edit", key).toggled)
  end
end

local function balance_review(player)
  local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
  local split = tabs.content_balance.ssk_balance_split
  return split.ssk_balance_table.ssk_bal_root, split.ssk_balance_focus.ssk_balance_inspector_tabs
end

local function balance_review_rows(root, expected)
  local keys = root.tags.visible_keys
  assert(#keys == #expected + 1, serpent.line(keys))
  local actual = {}
  for _, key in ipairs(keys) do actual[key] = true end
  assert(actual["electricity/power"], "Cell machines draw electricity in this fixture")
  for _, key in ipairs(expected) do assert(actual["item/" .. key], key) end
end

local function balance_review_toggle(player, box, enabled)
  assert(box and box.enabled)
  box.state = enabled
  script.get_event_handler(defines.events.on_gui_checked_state_changed){player_index = player.index, element = box}
end

local function balance_review_check(player, name, enabled)
  local root = balance_review(player)
  local box = assert(find(root.ssk_bal_settings_flyout, "ssk_ui", name), name)
  balance_review_toggle(player, box, enabled)
end

local function balance_review_select(player, name, index)
  local picker = assert(find(balance_review(player), "ssk_ui", name), name)
  assert(picker.type == "drop-down" and picker.items[index], name)
  picker.selected_index = index
  script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = picker}
end

local function balance_review_caption(root, key, column)
  local headings = root.ssk_bal_list.ssk_bal_header.ssk_bal_columns.children
  local button = assert(find(root, "ssk_ui", "focus_item", nil, key))
  for index, heading in ipairs(headings) do
    if type(heading.caption) == "table" and heading.caption[1] == "production-flow." .. column then
      return button.parent.parent.children[button.parent.get_index_in_parent() + index - 1].caption
    end
  end
  error("Missing Balance heading " .. column)
end

local function balance_review_data(us, ports_only, measured)
  local rows = {}
  for _, row in ipairs(Balance.cell_rows(us.sidx, ports_only, us.period, measured)) do rows[row.key] = row end
  return rows
end

local function check_balance_review_recorded(root, us, ports_only)
  local fixture = storage.balance_review_fixture
  local record = storage.production_cells.records[fixture.cell]
  local net, seconds = Flow.boundary_rates(record, "measured", us.period, record.ports)
  local circuit, cable = "item/electronic-circuit", "item/copper-cable"
  assert(seconds > 0 and net[circuit] > 0 and net[cable] < 0)
  local rows = balance_review_data(us, ports_only, true)
  assert(math.abs(rows[circuit].prod - net[circuit]) < 1e-7, "Cells default must match recorded production")
  assert(rows["electricity/power"].cons > 0 and find(root, "ssk_ui", "bal_material", nil, "electricity/power"))
  assert(balance_review_caption(root, circuit, "elec-bal-cell-made") == BalanceUI.format_rate(net[circuit]))
  if ports_only then
    assert(not rows[cable] and not find(root, "ssk_ui", "bal_material", nil, cable), "Ports must hide the internal cable")
  else
    assert(rows[cable].prod == 0 and math.abs(rows[cable].cons + net[cable]) < 1e-7)
    assert(tonumber(balance_review_caption(root, cable, "elec-bal-cell-made")) == 0, "Idle cable producer must show zero recorded output")
  end
end

local HISTORY_REVIEW = {
  {renderer = "sprites", breakdown = true, capture = "review-balance-history-usage"},
  {renderer = "sprites", breakdown = false, capture = "review-balance-history-totals"},
  {renderer = "poly", breakdown = true, capture = "review-balance-history-poly-usage"},
  {renderer = "poly", breakdown = false, capture = "review-balance-history-poly-totals"},
}

local function balance_review_details(root)
  local inline = find(root.ssk_bal_strip.ssk_bal_controls, "ssk_ui", "bal_details")
  return inline or root.ssk_bal_settings_flyout and find(root.ssk_bal_settings_flyout, "ssk_ui", "bal_details")
end

local function check_history_review(inspector, view)
  local history = inspector.ssk_history_panel
  local usage = assert(find(history, "ssk_ui", "history_usage"))
  local body = history.ssk_history_scroll.ssk_history_body
  assert(usage.state == view.breakdown and body.ssk_history_uses.visible == view.breakdown)
  assert(not body.ssk_history_rate_state.visible and body.ssk_history_readout.ssk_history_summary.visible)
  local rate = body.ssk_history_rate_plot
  local net = body.ssk_history_net_section.ssk_history_net_plot
  if view.renderer == "poly" then
    assert(rate.ssk_history_camera.visible and net.ssk_history_net_camera.visible)
  else
    assert(rate.ssk_history_gui_plot.visible and net.ssk_history_gui_plot.visible)
  end
end

local function balance_review_fullness()
  local input = storage.train_rate_witness.input_chest.get_inventory(defines.inventory.chest)
  local output = storage.rich_train_fixture.gear_buffer.get_inventory(defines.inventory.chest)
  local circuit = storage.production_cells.records[storage.balance_review_fixture.cell]
  local saved = {buffers = {}, iron_input = assert(circuit.ports.inputs["item/iron-plate"])}
  -- Isolate the gear cell's iron input. The circuit cell has no linked buffer for it.
  circuit.ports.inputs["item/iron-plate"] = nil
  for _, inventory in ipairs({input, output}) do
    saved.buffers[#saved.buffers + 1] = {inventory = inventory, bar = inventory.get_bar(), contents = inventory.get_contents()}
    inventory.clear()
    inventory.set_bar(2)
  end
  local limit = prototypes.item["iron-gear-wheel"].stack_size
  assert(output.insert {name = "iron-gear-wheel", count = limit} == limit)
  storage.balance_review_buffer_contents = saved
end

local function balance_review_restore_buffers()
  local snapshot = storage.balance_review_buffer_contents
  local circuit = storage.production_cells.records[storage.balance_review_fixture.cell]
  circuit.ports.inputs["item/iron-plate"] = snapshot.iron_input
  for _, saved in ipairs(snapshot.buffers) do
    local inventory = saved.inventory
    inventory.clear()
    inventory.set_bar(saved.bar <= #inventory and saved.bar or nil)
    for _, stack in ipairs(saved.contents) do assert(inventory.insert(stack) == stack.count) end
  end
  storage.balance_review_buffer_contents = nil
end

local function check_balance_review_tank(player, us)
  local record = storage.production_cells.records[storage.balance_review_fixture.cell]
  local surface = game.surfaces[record.surface_index]
  local function spawn(name, position)
    return assert(surface.create_entity {name = name, position = position, direction = defines.direction.north, force = player.force})
  end
  local stop = spawn("train-stop", {2, 36})
  local tank = spawn("storage-tank", {8, 36})
  local machine = spawn("assembling-machine-2", {-8, 36})
  -- Other cells in this fixture already have linked water tanks.
  local fluid = "sulfuric-acid"
  local recipe = assert(player.force.recipes[fluid .. "-barrel"])
  local enabled = recipe.enabled
  recipe.enabled = true
  assert(machine.set_recipe(recipe.name))
  stop.backer_name = "Balance tank [fluid=" .. fluid .. "]"
  assert(tank.insert_fluid {name = fluid, amount = 1234} == 1234)
  local key = "fluid/" .. fluid
  local member, station = machine.unit_number, stop.unit_number
  record.members[member], record.ports.inputs[key] = machine, true
  record.stops = {[station] = {entity = stop, role = "import", buffers = {[tank.unit_number] = tank}}}
  local row = assert(balance_review_data(us, true)[key], "Fluid port must be represented in full-speed Cells")
  assert(row.stock == 1234 and row.stock_max == tank.get_fluid_capacity(1), serpent.line(row))
  record.members[member], record.ports.inputs[key], record.stops = nil, nil, nil
  machine.destroy(); tank.destroy(); stop.destroy()
  recipe.enabled = enabled
  log("BALANCE LINKED TANK NATIVE PASS")
end

local function start_balance_review_tank_stock()
  local force = game.create_force("balance-tank-stock-test")
  local surface = game.create_surface("balance-tank-stock-test")
  surface.generate_with_lab_tiles = true
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  local function spawn(name, x, y)
    return assert(surface.create_entity {name = name, position = {x, y}, direction = defines.direction.north, force = force})
  end
  for y = -8, 8, 2 do spawn("straight-rail", 0, y) end
  local tank, pipe, wagon = spawn("storage-tank", 10, 0), spawn("pipe", 16, 0), spawn("fluid-wagon", 0, 1)
  local fluid = "sulfuric-acid"
  assert(tank.insert_fluid {name = fluid, amount = 1234} == 1234)
  assert(pipe.insert_fluid {name = fluid, amount = 32} == 32)
  assert(wagon.insert_fluid {name = fluid, amount = 3456} == 3456)
  assert(Scope.register(force))
  Scope.run(force, function()
    Sampler.init()
    Sampler.rescan()
    Sampler.on_stock(game.tick)
  end)
  storage.balance_tank_stock = {force = force, surface = surface, tank = tank, pipe = pipe, wagon = wagon, started = game.tick}
end

local function finish_balance_review_tank_stock()
  local probe = storage.balance_tank_stock
  local sidx = probe.surface.index
  assert(game.tick - probe.started <= 180, "Tank stock scan did not finish in the isolated force")
  if not Scope.run(probe.force, Sampler.stock_known, sidx, "fluid") then return false end
  local key = "fluid/sulfuric-acid"
  local stock = Scope.run(probe.force, Sampler.stock, sidx, "fluid")
  assert(stock[key] and stock[key].count == 1234, serpent.line(stock))
  assert(probe.tank.get_fluid_count("sulfuric-acid") == 1234 and probe.pipe.get_fluid_count("sulfuric-acid") == 32
    and probe.wagon.get_fluid_count("sulfuric-acid") == 3456)
  local row
  for _, value in ipairs(Scope.run(probe.force, Balance.rows, sidx, Sampler.PERIODS[1])) do
    if value.key == key then row = value; break end
  end
  assert(row and row.stock == 1234 and row.status == "stored", serpent.line(row))
  storage.force_production[probe.force.index] = nil
  game.delete_surface(probe.surface)
  game.merge_forces(probe.force, game.forces.neutral)
  storage.balance_tank_stock = nil
  log("BALANCE STORAGE TANK STOCK NATIVE PASS")
  return true
end

local function add_balance_review_cell(player)
  local witness = storage.train_rate_witness
  local surface = witness.stop.surface
  local cells = storage.production_cells
  local record = {id = cells.next_id, name = "Circuit production", display_item = "item/electronic-circuit",
    surface_index = surface.index, members = {}, positions = {},
    ports = {inputs = {["item/copper-plate"] = true, ["item/iron-plate"] = true},
      outputs = {["item/electronic-circuit"] = true}}}
  local machines = {}
  for i, recipe in ipairs({"copper-cable", "electronic-circuit", "transport-belt"}) do
    local machine = assert(surface.create_entity {name = "assembling-machine-2", position = {-8, 62 + i * 5},
      force = player.force, raise_built = true})
    assert(machine.set_recipe(recipe))
    if i <= 2 then record.members[machine.unit_number], record.positions[machine.unit_number] = machine, machine.position end
    machines[i] = machine
  end
  local pole = assert(surface.create_entity {name = "substation", position = {-4, 70}, force = player.force})
  local power = assert(surface.create_entity {name = "electric-energy-interface", position = {-4, 74}, force = player.force})
  power.electric_buffer_size, power.power_production = 1e9, 1e7
  assert(machines[2].insert {name = "copper-cable", count = 150} == 150)
  assert(machines[2].insert {name = "iron-plate", count = 50} == 50)
  local chest = assert(witness.input_chest).get_inventory(defines.inventory.chest)
  assert(chest.insert {name = "iron-plate", count = 120} == 120)
  local linked_iron_plates = 0
  for _, stop in pairs(cells.records[witness.id].stops) do
    for _, buffer in pairs(stop.buffers) do
      if buffer.valid and (buffer.type == "container" or buffer.type == "logistic-container") then
        linked_iron_plates = linked_iron_plates + buffer.get_inventory(defines.inventory.chest).get_item_count("iron-plate")
      end
    end
  end
  cells.records[record.id], cells.next_id = record, record.id + 1
  Cells.reindex()
  storage.balance_review_fixture = {cell = record.id, machines = machines, pole = pole, power = power,
    start_tick = game.tick, stock = linked_iron_plates}
end

local function tick_balance_review(player, UI, phase)
  local root, inspector = balance_review(player)
  local controls = root.ssk_bal_strip.ssk_bal_controls
  local us = storage.ui[player.index]
  if phase == "balance-review-open" then
    local gear = assert(controls.ssk_bal_settings)
    assert(gear.get_index_in_parent() == controls.ssk_bal_refresh.get_index_in_parent() + 1)
    click(player, gear, "ssk_ui", "bal_settings")
    root = balance_review(player)
    local options = assert(root.ssk_bal_settings_flyout)
    assert(not find(options, "ssk_ui", "bal_cell_capacity").state and not find(options, "ssk_ui", "bal_cell_ports").enabled)
    storage.cell_interval_phase = "balance-review-settings"
  elseif phase == "balance-review-settings" then
    screenshot(player, "review-balance-settings")
    storage.cell_interval_phase = "balance-review-enable"
  elseif phase == "balance-review-enable" then
    add_balance_review_cell(player)
    storage.cell_interval_phase = "balance-review-warm"
  elseif phase == "balance-review-warm" then
    local fixture = storage.balance_review_fixture
    local elapsed = game.tick - fixture.start_tick
    assert(elapsed <= 900, "Circuit cell produced no measurable activity within 15 seconds")
    if elapsed % 60 ~= 0 then return end
    local measured = balance_review_data(us, false)["item/electronic-circuit"]
    if not measured or not measured.pu or measured.pu <= 0 then return end
    assert(fixture.machines[2].products_finished > 0, "The circuit assembler must complete real crafts")
    local measured_view = Sankey.balance_state(us)
    Sankey.select_focus(measured_view, measured.key)
    storage.balance_review_measured_focus = assert(measured_view.focus)
    balance_review_check(player, "bal_cell_capacity", true)
    root = balance_review(player)
    local speed = assert(find(root.ssk_bal_settings_flyout, "ssk_ui", "bal_cell_full_speed"))
    assert(speed.enabled and not speed.state and not us.bal_cell_full_speed, "Cell machines must default to recorded rates")
    check_balance_review_recorded(root, us, false)
    storage.cell_interval_phase = "balance-review-recorded-settings"
  elseif phase == "balance-review-recorded-settings" then
    screenshot(player, "review-balance-cell-recorded-settings")
    storage.cell_interval_phase = "balance-review-recorded-close"
  elseif phase == "balance-review-recorded-close" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    storage.cell_interval_phase = "balance-review-recorded"
  elseif phase == "balance-review-recorded" then
    screenshot(player, "review-balance-cell-recorded")
    storage.cell_interval_phase = "balance-review-recorded-ports-open"
  elseif phase == "balance-review-recorded-ports-open" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    balance_review_check(player, "bal_cell_ports", true)
    root = balance_review(player)
    check_balance_review_recorded(root, us, true)
    click(player, root.ssk_bal_strip.ssk_bal_controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    storage.cell_interval_phase = "balance-review-recorded-ports"
  elseif phase == "balance-review-recorded-ports" then
    screenshot(player, "review-balance-cell-recorded-ports")
    storage.cell_interval_phase = "balance-review-full-speed"
  elseif phase == "balance-review-full-speed" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    balance_review_check(player, "bal_cell_full_speed", true)
    root = balance_review(player)
    balance_review_rows(root, {"iron-plate", "iron-gear-wheel", "copper-plate", "electronic-circuit"})
    assert(us.bal_cell_full_speed and us.bal_cell_ports, "Changing rate source must retain the ports setting")
    balance_review_check(player, "bal_cell_ports", false)
    root = balance_review(player)
    local maximum = balance_review_data(us, false)
    local recorded = balance_review_data(us, false, true)
    local measured = recorded["item/electronic-circuit"]
    local cable = "item/copper-cable"
    assert(maximum[cable].prod > recorded[cable].prod)
    assert(balance_review_caption(root, cable, "elec-bal-cell-made") == BalanceUI.format_rate(maximum[cable].prod))
    balance_review_rows(root, {"iron-plate", "iron-gear-wheel", "copper-plate", "copper-cable", "electronic-circuit"})
    assert(balance_review_caption(root, "item/electronic-circuit", "balance-cell-producer-activity")
      == string.format("%.0f%%", measured.pu * 100))
    assert(balance_review_caption(root, "item/electronic-circuit", "balance-cell-consumer-activity") == "—")
    assert(balance_review_caption(root, "item/copper-cable", "balance-cell-producer-activity") == "0%")
    local fixture = storage.balance_review_fixture
    local stock = balance_review_caption(root, "item/iron-plate", "balance-cell-linked-stock")
    if type(stock) == "table" then
      assert(stock[1] == "production-flow.balance-cell-stock-with-max" and tonumber(stock[2]) == fixture.stock)
    else
      assert(stock == tostring(fixture.stock))
    end
    check_balance_review_tank(player, us)
    storage.cell_interval_phase = "balance-review-capacity-settings"
  elseif phase == "balance-review-capacity-settings" then
    assert(root.ssk_bal_settings_flyout)
    screenshot(player, "review-balance-capacity-settings")
    storage.cell_interval_phase = "balance-review-capacity-settings-close"
  elseif phase == "balance-review-capacity-settings-close" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    storage.cell_interval_phase = "balance-review-capacity"
  elseif phase == "balance-review-capacity" then
    screenshot(player, "review-balance-capacity")
    storage.cell_interval_phase = "balance-review-ports-enable"
  elseif phase == "balance-review-ports-enable" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    balance_review_check(player, "bal_cell_ports", true)
    root = balance_review(player)
    balance_review_rows(root, {"iron-plate", "iron-gear-wheel", "copper-plate", "electronic-circuit"})
    storage.cell_interval_phase = "balance-review-ports-settings"
  elseif phase == "balance-review-ports-settings" then
    assert(root.ssk_bal_settings_flyout)
    screenshot(player, "review-balance-ports-settings")
    storage.cell_interval_phase = "balance-review-ports-settings-close"
  elseif phase == "balance-review-ports-settings-close" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    root = balance_review(player)
    local button = assert(find(root, "ssk_ui", "focus_item", nil, "item/iron-gear-wheel"))
    click(player, button, "ssk_ui", "focus_item")
    storage.cell_interval_phase = "balance-review-ports"
  elseif phase == "balance-review-ports" then
    screenshot(player, "review-balance-ports")
    storage.cell_interval_phase = "balance-review-filter"
  elseif phase == "balance-review-filter" then
    assert(find(root, "ssk_ui", "bal_group"), "The Group dropdown must be available for Cells ports")
    balance_review_select(player, "bal_filter", 2)
    balance_review_select(player, "bal_sort", 3)
    assert(us.bal_cell_filter == "deficit" and us.bal_cell_sort == "deficit")
    balance_review_rows(balance_review(player), {"iron-plate", "copper-plate"})
    storage.cell_interval_phase = "balance-review-filter-capture"
  elseif phase == "balance-review-filter-capture" then
    screenshot(player, "review-balance-ports-deficits")
    storage.cell_interval_phase = "balance-review-filter-clear"
  elseif phase == "balance-review-filter-clear" then
    balance_review_select(player, "bal_filter", 1)
    balance_review_select(player, "bal_sort", 1)
    balance_review_rows(balance_review(player), {"iron-plate", "iron-gear-wheel", "copper-plate", "electronic-circuit"})
    storage.cell_interval_phase = "balance-review-buffer-status-open"
  elseif phase == "balance-review-buffer-status-open" then
    balance_review_fullness()
    click(player, controls.ssk_bal_refresh, "ssk_ui", "bal_update")
    root = balance_review(player)
    local rows = balance_review_data(us, true)
    local cases = {
      {key = "item/iron-plate", stock = 0, status = "limited", label = "balance-possible-supply-limit"},
      {key = "item/iron-gear-wheel", stock = prototypes.item["iron-gear-wheel"].stack_size,
        status = "overbuilt", label = "balance-spare-capacity"},
    }
    for _, case in ipairs(cases) do
      local row = assert(rows[case.key])
      local max = prototypes.item[case.key:sub(6)].stack_size
      assert(row.stock == case.stock and row.stock_max == max and row.activity_status == case.status, serpent.line(row))
      local stock_caption = balance_review_caption(root, case.key, "balance-cell-linked-stock")
      assert(type(stock_caption) == "table" and stock_caption[1] == "production-flow.balance-cell-stock-with-max"
        and tonumber(stock_caption[2]) == case.stock and tonumber(stock_caption[3]) == max)
      local item = assert(find(root, "ssk_ui", "bal_material", nil, case.key))
      assert(serpent.line(item.caption):find("production-flow." .. case.label, 1, true), case.label)
    end
    storage.cell_interval_phase = "balance-review-buffer-status-capture"
  elseif phase == "balance-review-buffer-status-capture" then
    screenshot(player, "review-balance-buffer-status")
    storage.cell_interval_phase = "balance-review-both-buffer-open"
  elseif phase == "balance-review-both-buffer-open" then
    local witness = storage.train_rate_witness
    local stop = storage.production_cells.records[witness.id].stops[witness.stop.unit_number]
    assert(stop.role == "import")
    stop.role = "both"
    click(player, controls.ssk_bal_refresh, "ssk_ui", "bal_update")
    root = balance_review(player)
    local key = "item/iron-plate"
    local row = assert(balance_review_data(us, true)[key])
    assert(row.stock == 0 and row.stock_max == prototypes.item["iron-plate"].stack_size, serpent.line(row))
    local labels = {limited = "balance-possible-supply-limit", starved = "balance-low-activity"}
    local item = assert(find(root, "ssk_ui", "bal_material", nil, key))
    local label = assert(labels[row.activity_status], serpent.line(row))
    assert(serpent.line(item.caption):find("production-flow." .. label, 1, true), label)
    assert(player.display_scale == 1)
    log("BALANCE BOTH INPUT BUFFER NATIVE PASS status=" .. row.activity_status)
    storage.cell_interval_phase = "balance-review-both-buffer-capture"
  elseif phase == "balance-review-both-buffer-capture" then
    screenshot(player, "review-balance-both-input-buffer")
    storage.cell_interval_phase = "balance-review-buffer-status-restore"
  elseif phase == "balance-review-buffer-status-restore" then
    local witness = storage.train_rate_witness
    storage.production_cells.records[witness.id].stops[witness.stop.unit_number].role = "import"
    balance_review_restore_buffers()
    click(player, controls.ssk_bal_refresh, "ssk_ui", "bal_update")
    storage.cell_interval_phase = "balance-review-history-open"
  elseif phase == "balance-review-history-open" then
    inspector.selected_tab_index = 2
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = inspector}
    root, inspector = balance_review(player)
    assert(us.bal_mode == "history" and inspector.ssk_history_panel.ssk_history_toolbar)
    balance_review_rows(root, {"iron-plate", "iron-gear-wheel", "copper-plate", "electronic-circuit"})
    storage.cell_interval_phase = "balance-review-history"
  elseif phase == "balance-review-history" then
    screenshot(player, "review-balance-capacity-history")
    storage.cell_interval_phase = "balance-review-narrow-capacity-open"
  elseif phase == "balance-review-narrow-capacity-open" then
    us.bal_mode = nil
    UI.open(player, {width = 1100, height = 620})
    root = balance_review(player)
    balance_review_rows(root, {"iron-plate", "iron-gear-wheel", "copper-plate", "electronic-circuit"})
    local item = assert(find(root, "ssk_ui", "bal_material", nil, "item/iron-plate"))
    assert(serpent.line(item.caption):find("balance-cell-linked-stock", 1, true), "Narrow capacity should stack stock with the material")
    local stacked_rates = 0
    for _, heading in ipairs(root.ssk_bal_list.ssk_bal_header.ssk_bal_columns.children) do
      if serpent.line(heading.caption):find("production-flow.balance-util", 1, true) then stacked_rates = stacked_rates + 1 end
    end
    assert(stacked_rates == 2, "Narrow capacity should stack activity below both rates")
    storage.cell_interval_phase = "balance-review-narrow-capacity"
  elseif phase == "balance-review-narrow-capacity" then
    screenshot(player, "review-balance-narrow-capacity")
    storage.cell_interval_phase = "balance-review-finish"
  elseif phase == "balance-review-finish" then
    click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    balance_review_check(player, "bal_cell_capacity", false)
    assert(Sankey.balance_state(us).focus == storage.balance_review_measured_focus)
    storage.balance_review_layout = {started = game.tick, renderer = us.renderer, details = us.bal_details,
      filter = us.bal_filter, period = us.period, breakdown = us.bal_usage_breakdown, view = 1}
    us.bal_details, us.bal_filter, us.period = false, "all", Sampler.PERIODS[1]
    assert(storage.balance_review_fixture.machines[1].insert {name = "copper-plate", count = 100} == 100)
    UI.open(player)
    storage.cell_interval_phase = "balance-review-layout-warm"
  elseif phase == "balance-review-layout-warm" then
    local elapsed = game.tick - storage.balance_review_layout.started
    if elapsed < 600 or elapsed % 60 ~= 0 then return end
    local history = History.build(us.sidx, us.period, "item/copper-cable")
    local populated = 0
    for _, point in ipairs(history.points) do
      if (point.made or 0) > 0 and (point.used or 0) > 0 then populated = populated + 1 end
    end
    if populated < 3 or not (history.usage_totals and (history.usage_totals["item/electronic-circuit"] or 0) > 0) then
      assert(elapsed < 900, "Expected populated copper cable rate and usage history from the native circuit fixture")
      return
    end
    if not balance_review_details(root) then click(player, controls.ssk_bal_settings, "ssk_ui", "bal_settings") end
    balance_review_toggle(player, balance_review_details(balance_review(player)), true)
    root = balance_review(player)
    click(player, root.ssk_bal_strip.ssk_bal_controls.ssk_bal_refresh, "ssk_ui", "bal_update")
    root = balance_review(player)
    local details = assert(balance_review_details(root))
    assert(details.state and us.bal_details, "Details must remain checked after refreshing Balance")
    local headings = root.ssk_bal_list.ssk_bal_header.ssk_bal_columns.children
    local utilisation = 0
    for _, heading in ipairs(headings) do
      if serpent.line(heading.caption):find("production-flow.balance-util", 1, true) then utilisation = utilisation + 1 end
    end
    assert(utilisation == 2, "Measured Details must add producer and consumer utilisation to the rate columns")
    storage.cell_interval_phase = "balance-review-layout-details"
  elseif phase == "balance-review-layout-details" then
    screenshot(player, "review-balance-measured-details")
    storage.cell_interval_phase = "balance-review-layout-history-open"
  elseif phase == "balance-review-layout-history-open" then
    local button = assert(find(root, "ssk_ui", "focus_item", nil, "item/copper-cable"))
    click(player, button, "ssk_ui", "focus_item")
    inspector.selected_tab_index = 2
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = inspector}
    assert(us.bal_mode == "history")
    storage.cell_interval_phase = "balance-review-layout-history-render"
  elseif phase == "balance-review-layout-history-render" then
    local view = HISTORY_REVIEW[storage.balance_review_layout.view]
    us.renderer = view.renderer
    balance_review_toggle(player, assert(find(inspector.ssk_history_panel, "ssk_ui", "history_usage")), view.breakdown)
    local _, current = balance_review(player)
    check_history_review(current, view)
    storage.cell_interval_phase = "balance-review-layout-history-capture"
  elseif phase == "balance-review-layout-history-capture" then
    local layout = storage.balance_review_layout
    screenshot(player, HISTORY_REVIEW[layout.view].capture)
    layout.view = layout.view + 1
    storage.cell_interval_phase = HISTORY_REVIEW[layout.view] and "balance-review-layout-history-render" or "balance-review-layout-finish"
  elseif phase == "balance-review-layout-finish" then
    local layout = storage.balance_review_layout
    us.renderer, us.bal_details, us.bal_filter = layout.renderer, layout.details, layout.filter
    us.bal_usage_breakdown, us.period = layout.breakdown, layout.period
    Sankey.select_focus(Sankey.balance_state(us), storage.balance_review_measured_focus)
    storage.balance_review_layout = nil
    local fixture = storage.balance_review_fixture
    storage.production_cells.records[fixture.cell] = nil
    for _, machine in ipairs(fixture.machines) do machine.destroy{raise_destroy = true} end
    fixture.pole.destroy()
    fixture.power.destroy()
    local chest = storage.train_rate_witness.input_chest.get_inventory(defines.inventory.chest)
    assert(chest.remove {name = "iron-plate", count = 120} == 120)
    Cells.reindex()
    us.bal_cell_full_speed, us.bal_cell_ports, us.bal_mode = nil, nil, nil
    storage.balance_review_fixture, storage.balance_review_measured_focus = nil, nil
    UI.open(player, {width = 1100, height = 620})
    root = balance_review(player)
    click(player, root.ssk_bal_strip.ssk_bal_controls.ssk_bal_settings, "ssk_ui", "bal_settings")
    root = balance_review(player)
    assert(find(assert(root.ssk_bal_settings_flyout), "ssk_ui", "bal_details"), "Details must stay accessible in narrow Balance")
    storage.cell_interval_phase = "balance-review-narrow-settings"
  elseif phase == "balance-review-narrow-settings" then
    screenshot(player, "review-balance-narrow-settings")
    storage.cell_interval_phase = "balance-review-tank-stock-start"
  elseif phase == "balance-review-tank-stock-start" then
    start_balance_review_tank_stock()
    storage.cell_interval_phase = "balance-review-tank-stock-finish"
  elseif phase == "balance-review-tank-stock-finish" then
    if not finish_balance_review_tank_stock() then return end
    storage.review_index, storage.cell_interval_phase = storage.review_index + 1, "review-open"
    log("BALANCE CELLS CAPACITY NATIVE PASS")
  end
end

local function tick_train_rates(player, UI)
  if not storage.cell_interval_phase then
    -- Allow a full minute of history before dispatching the train. Both
    -- checks need to run while its ten-second pickup is still in progress.
    if game.tick < 4000 then
      if not storage.interval_test_speed then storage.interval_test_speed = game.speed; game.speed = 8 end
      return
    end
    if storage.interval_test_speed then game.speed = storage.interval_test_speed end
    local record, surface = interval_fixture(player)
    local us = storage.ui[player.index]
    us.surface, us.cells.path, us.cells.mode = surface.name, {}, "capacity"
    us.tab_id, us.cells.view, us.cells.selected = "cells", "train_history", record.id
    UI.open(player)
    storage.cell_interval_phase = "dock"
  elseif storage.cell_interval_phase == "dock" then
    local witness = storage.train_rate_witness
    if not witness.stop.get_stopped_train() then return end
    dock_buffers(player, witness)
    witness.unload_pump, witness.unload_pipe, witness.unload_tank = witness.pump, witness.pipe, witness.tank
    storage.cell_interval_phase = "check-buffer"
  elseif storage.cell_interval_phase == "check-buffer" then
    local witness = storage.train_rate_witness
    local stop = storage.production_cells.records[witness.id].stops[witness.stop.unit_number]
    local cargo = Handoff.inspect(witness.stop, stop, "item", "iron-plate", true, true)
    assert(cargo.rate and cargo.rate > 0 and Handoff.status(cargo, 3) == "slow", serpent.line(cargo))
    check_wagon_loaders(player, witness)
    local fluid = Handoff.inspect(witness.stop, stop, "fluid", "water", true, true)
    assert(fluid.rate == witness.pump.prototype.get_pumping_speed(witness.pump.quality) * 60,
      "Fluid handoff fixture: " .. serpent.line({fluid, witness.fluid.position, witness.pump.position, witness.tank.position,
        witness.pump.pump_input_rail_targets, witness.pump.get_fluid_box_pipe_connections(1),
        witness.pipe.get_fluid_box_pipe_connections(1), witness.tank.get_fluid_box_pipe_connections(1)}))
    assert(Handoff.status(fluid, 50) == "fits")
    show_train_rates(player, "inputs", "item/iron-plate", 180)
    if script.active_mods["space-age"] then
      start_stacked_transfer(player, witness, true)
      storage.interval_test_speed = game.speed
      game.speed = 8
      storage.cell_interval_phase = "stacked-transfer"
    else
      storage.cell_interval_phase = "capture-input"
    end
  elseif storage.cell_interval_phase == "stacked-transfer" then
    local pump = storage.train_rate_witness.unload_pump
    pump.energy = pump.electric_buffer_size
    if not tick_stacked_transfer(player, storage.train_rate_witness) then return end
    game.speed = storage.interval_test_speed
    storage.cell_interval_phase = "capture-input"
  elseif storage.cell_interval_phase == "capture-input" then
    screenshot(player, "train-rate-inputs")
    storage.cell_interval_phase = "depart"
  elseif storage.cell_interval_phase == "depart" then
    local witness = storage.train_rate_witness
    if witness.fluid.get_fluid_count("water") > 0.0001 then
      witness.unload_pump.energy = witness.unload_pump.electric_buffer_size
      return
    end
    storage.train_rate_witness.wagon.train.go_to_station(2)
    storage.cell_interval_phase = "dock-output"
  elseif storage.cell_interval_phase == "dock-output" then
    local witness = storage.train_rate_witness
    if not witness.output.get_stopped_train() then return end
    dock_buffers(player, witness, true)
    storage.cell_interval_phase = "open-output"
  elseif storage.cell_interval_phase == "open-output" then
    local witness = storage.train_rate_witness
    local stops = storage.production_cells.records[witness.id].stops
    local train = witness.wagon.train
    local away = Handoff.inspect(witness.stop, stops[witness.stop.unit_number], "item", "iron-plate", true, true, {train})
    assert(away.rate and away.rate > 0 and away.rate < 3, serpent.line(away))
    local input = stops[witness.stop.unit_number]
    local unloaded = Rail.read_history({[witness.stop.unit_number] = true}, 0)
    local water = 0
    for _, visit in ipairs(unloaded) do
      for _, cargo in ipairs(visit.unloaded or {}) do
        if cargo.kind == "fluid" and cargo.name == "water" then water = water + cargo.count end
      end
    end
    local pumped = Handoff.inspect(witness.stop, input, "fluid", "water", true, true, {train})
    local tank_water = witness.unload_tank.get_fluid_count("water")
    local buffered_water = tank_water + witness.unload_pump.get_fluid_count("water") + witness.unload_pipe.get_fluid_count("water")
    assert(math.abs(water - 20000) < 0.01 and tank_water > 0 and math.abs(buffered_water - water) < 1,
      "Automatic fluid unload totals: " .. serpent.line({water = water, tank = tank_water, buffered = buffered_water}))
    assert(pumped.rate == witness.unload_pump.prototype.get_pumping_speed(witness.unload_pump.quality) * 60,
      "Undocked fluid handoff: " .. serpent.line(pumped))
    log("FLUID ARRIVAL UNLOAD DEPARTURE NATIVE PASS")
    local fluid = Handoff.inspect(witness.output, stops[witness.output.unit_number], "fluid", "water", true, false)
    assert(fluid.rate == 1200 and Handoff.status(fluid, 50) == "short", serpent.line(fluid))
    show_train_rates(player, "outputs", "item/iron-gear-wheel", 90, 45)
    storage.cell_interval_phase = "capture-output"
  elseif storage.cell_interval_phase == "capture-output" then
    screenshot(player, "train-rate-outputs")
    storage.cell_interval_phase = "open-combined"
  elseif storage.cell_interval_phase == "open-combined" then
    local witness = storage.train_rate_witness
    local stop = witness.output.unit_number
    local cargo = {{kind = "item", name = "iron-gear-wheel", count = 1}}
    storage.cell_rail.history[stop] = {next = 3, rows = {
      {id = 900001, stop = stop, train = witness.wagon.train.id, arrival = game.tick - 3700,
        tick = game.tick - 3700, loaded = cargo, unloaded = {}},
      {id = 900002, stop = stop, train = witness.wagon.train.id, arrival = game.tick - 100,
        tick = game.tick - 100, loaded = cargo, unloaded = {}},
    }}
    local views = cells_tab(player).ssk_cell_views
    for i, id in ipairs(views.tags.view_ids) do if id == "train_history" then views.selected_tab_index = i end end
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    local history = views.ssk_cell_train_history
    local input = assert(find(history, "ssk_interval_other", "item/iron-plate"))
    local output = assert(find(history, "ssk_interval_other", "item/iron-gear-wheel"))
    for _, field in ipairs({input, output}) do
      assert_tooltips(field.parent)
      assert_tooltips(field.parent.parent.comparison)
    end
    assert(not input.visible and output.text == "45")
    local panels = assert(history.ssk_history_panels)
    local visit, train = assert(panels.ssk_visit_history), assert(panels.ssk_cell_rail_rates)
    assert(panels.direction == "horizontal" and train.style.minimal_width > 0
      and math.abs(visit.style.minimal_width - 2 * train.style.minimal_width) <= 18)
    local divider = assert(panels.ssk_train_divider)
    assert(train.type == "flow" and divider.type == "line" and divider.direction == "vertical")
    assert(panels.children[2] == divider and panels.children[3] == train)
    local compact = player.gui.screen.add {type = "flow", direction = "vertical"}
    local record = storage.production_cells.records[witness.id]
    RailUI.render(player, compact, record.stops, {record}, storage.ui[player.index].cells, 700, 500, record)
    local narrow = assert(compact.ssk_history_scroll.ssk_history_panels)
    assert(narrow.direction == "horizontal" and narrow.ssk_train_divider.direction == "vertical")
    assert(narrow.children[1] == narrow.ssk_visit_history and narrow.children[3] == narrow.ssk_cell_rail_rates)
    compact.destroy()
    local header = assert(train.ssk_rail_header)
    assert(header.style.minimal_height == 38)
    local refresh = assert(find(header, "ssk_ui", "cell_interval_refresh"))
    assert(refresh.parent == header and not find(header, "ssk_ui", "cell_rail_mode"),
      "Train rates have refresh without a mode switch")
    assert(not find(history, "ssk_ui", "cell_rail_period"), "Train history uses the root period")
    local imports, exports = input.parent.parent.parent, output.parent.parent.parent
    assert(imports.name == "inputs" and exports.name == "outputs" and imports.parent == exports.parent)
    local transfer = input.parent.transfer.caption
    assert(type(transfer) == "table" and transfer[1] == "production-flow.balance-k"
      and tonumber(transfer[2]) > 0, "Transfer time should use a positive compact value")
    assert(tonumber(output.parent.dwell.caption) == 10)
    local period = player.gui.screen.ssk_main.ssk_window_bar.ssk_period_picker
    period.selected_index = 2
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = period}
    assert(storage.ui[player.index].period == Sampler.PERIODS[2])
    views = cells_tab(player).ssk_cell_views
    output = assert(find(views.ssk_cell_train_history, "ssk_interval_other", "item/iron-gear-wheel"))
    assert(output.parent.parent.comparison.observed.caption == "1", "Ten-minute period includes both visits")
    period = player.gui.screen.ssk_main.ssk_window_bar.ssk_period_picker
    period.selected_index = 1
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = period}
    assert(storage.ui[player.index].period == Sampler.PERIODS[1])
    views = cells_tab(player).ssk_cell_views
    output = assert(find(views.ssk_cell_train_history, "ssk_interval_other", "item/iron-gear-wheel"))
    assert(output.parent.parent.comparison.observed.caption == "—", "One-minute period excludes the earlier visit")
    output.text = ""
    script.get_event_handler(defines.events.on_gui_text_changed){player_index = player.index, element = output}
    assert(output.parent.parent.comparison.required.caption == string.format("%.4g", 4000 / 90))
    local input_key = "item/iron-plate"
    record.ports.inputs[input_key] = nil
    UI.refresh(player, true)
    assert(output.valid and output.tags.editing and output.tags.rate == 0 and output.text == "",
      "Changed capacity updates the open field without recreating it")
    local updated = output.parent.parent.comparison
    assert(updated.required_rate.caption == "0" and updated.required.caption[1] == "production-flow.cells-interval-none")
    local pencil = assert(find(views.ssk_cell_train_history, "ssk_interval_edit", "item/iron-gear-wheel"))
    click(player, pencil.parent, "ssk_interval_edit", "item/iron-gear-wheel")
    assert(not output.visible and not output.tags.editing)
    UI.refresh(player, true)
    assert(not output.valid, "Changed capacity rebuilds Train History after the adjustment closes")
    record.ports.inputs[input_key] = true
    UI.refresh(player, true)
    local rebuilt = assert(find(views.ssk_cell_train_history, "ssk_interval_other", "item/iron-gear-wheel"))
    assert(math.abs(rebuilt.tags.rate - 1.5) < 1e-7
      and rebuilt.parent.parent.comparison.required.caption == string.format("%.4g", 4000 / 90))
    log("TRAIN HISTORY AUTO CAPACITY PASS")
    storage.cell_interval_phase = "rich-train-open"
  elseif storage.cell_interval_phase == "rich-train-open" then
    local witness = storage.train_rate_witness
    local record = storage.production_cells.records[witness.id]
    for _, entity in pairs(witness.output.surface.find_entities_filtered {
      area = {{13, 4}, {62, 35}}, type = {"tree", "simple-entity", "cliff"},
    }) do entity.destroy() end
    local plant = assert(witness.output.surface.create_entity {name = "chemical-plant", position = {15, 6},
      force = player.force, direction = defines.direction.north})
    assert(plant.set_recipe("heavy-oil-cracking"))
    record.members[plant.unit_number], record.positions[plant.unit_number] = plant, plant.position
    local extra_machines = {}
    for i = 1, 49 do
      local machine = assert(witness.output.surface.create_entity {name = "assembling-machine-2",
        position = {20 + (i % 10) * 4, 10 + math.floor(i / 10) * 4}, force = player.force})
      assert(machine.set_recipe("iron-gear-wheel"))
      record.members[machine.unit_number], record.positions[machine.unit_number] = machine, machine.position
      extra_machines[#extra_machines + 1] = machine
    end
    for i, fixture in ipairs({{"chemical-plant", "plastic-bar"}, {"assembling-machine-2", "copper-cable"},
      {"assembling-machine-2", "steel-chest"}, {"assembling-machine-2", "stone-wall"}}) do
      local machine = assert(witness.output.surface.create_entity {name = fixture[1],
        position = {12 + i * 4, 30}, force = player.force})
      assert(machine.set_recipe(fixture[2]))
      record.members[machine.unit_number], record.positions[machine.unit_number] = machine, machine.position
      extra_machines[#extra_machines + 1] = machine
    end
    record.ports.inputs["fluid/heavy-oil"], record.ports.inputs["fluid/water"] = true, true
    -- Seven input cards exceed the full-height viewport even with compact rows.
    for _, key in ipairs({"item/coal", "item/copper-plate", "item/steel-plate", "item/stone-brick"}) do
      record.ports.inputs[key] = true
    end
    record.ports.outputs["fluid/light-oil"] = true
    local train = witness.wagon.train
    local old_name, old_input_name, schedule = witness.output.backer_name, witness.stop.backer_name, train.schedule
    witness.stop.backer_name = "Main [item=iron-plate] [fluid=heavy-oil] [fluid=water] [item=coal] "
      .. "[item=copper-plate] [item=steel-plate] [item=stone-brick] [item=electronic-circuit]"
    schedule.records[1].station = witness.stop.backer_name
    witness.output.backer_name = old_name .. " [fluid=light-oil]"
    schedule.records[2].station = witness.output.backer_name
    train.schedule = schedule
    local second_stop = assert(witness.output.surface.create_entity {name = "train-stop", position = {2, -72},
      direction = defines.direction.north, force = player.force})
    second_stop.backer_name = "Aux [item=iron-plate]"
    record.stops[second_stop.unit_number] = {entity = second_stop, role = "import", buffers = {}}
    Cells.reindex()
    local history = storage.cell_rail.history[witness.output.unit_number]
    local cargo = {{kind = "fluid", name = "light-oil", count = 1}}
    history.rows[3] = {id = 900003, stop = witness.output.unit_number, train = train.id,
      arrival = game.tick - 1900, tick = game.tick - 1900, loaded = cargo, unloaded = {}}
    history.rows[4] = {id = 900004, stop = witness.output.unit_number, train = train.id,
      arrival = game.tick - 100, tick = game.tick - 100, loaded = cargo, unloaded = {}}
    history.next = 5
    storage.rich_train_fixture = {plant = plant, machines = extra_machines, old_name = old_name,
      old_input_name = old_input_name, second_stop = second_stop}
    local us = storage.ui[player.index]
    us.period, us.tab_id, us.cells.view = Sampler.PERIODS[2], "cells", "train_history"
    UI.open(player)
    local panel = cells_tab(player).ssk_cell_views.ssk_cell_train_history
    local station_only = assert(find(panel, "ssk_interval_other", "item/electronic-circuit"),
      "Station-only material must have a card")
    assert(station_only.parent.parent.comparison.required_rate.caption == "0", "Station-only demand is zero")
    assert(not find(panel, "ssk_interval_other", "fluid/petroleum-gas"),
      "Recipe-only material without station evidence must not have a card")
    local iron = assert(find(panel, "ssk_interval_card", "item/iron-plate"))
    storage.rich_train_fixture.iron_rate = iron.metrics.other.tags.rate
    local stations = serpent.line(assert(iron.stations).caption)
    assert(stations:find("Main", 1, true) and stations:find("Aux", 1, true),
      "One grouped iron card must name both matching stops: " .. stations)
    local function cards(element, key)
      local total = element.tags.ssk_interval_card == key and 1 or 0
      for _, child in pairs(element.children) do total = total + cards(child, key) end
      return total
    end
    assert(cards(panel, "item/iron-plate") == 1, "Matching stops must share one material card")
    local stop_view = player.gui.screen.add {type = "frame", direction = "vertical"}
    RailUI.render(player, stop_view, record.stops, {record}, {selected = record.id, rail = {stop = second_stop.unit_number},
      sidx = record.surface_index, view = "train_stops", period = us.period}, 1450, 800, record)
    local station_pane = stop_view.ssk_rail_stop_view.ssk_rail_details.ssk_rail_detail_sections.ssk_rail_rate_section.ssk_rail_section_body.ssk_rail_rates
    local shared = station_pane
    assert(shared.comparison.target.caption[1] == "production-flow.rail-shared-rate" and shared.comparison.moved.style.name == "label")
    assert(shared.comparison.required.caption[1] == "production-flow.rail-shared-rate" and shared.metrics.buffer.caption == "—")
    stop_view.destroy()
    local oil = assert(find(panel, "ssk_interval_other", "fluid/light-oil"))
    local gear = assert(find(panel, "ssk_interval_other", "item/iron-gear-wheel"))
    local oil_comparison, gear_comparison = oil.parent.parent.comparison, gear.parent.parent.comparison
    assert(oil_comparison.required.style.name == "label" and gear_comparison.required.style.name == "label",
      "Required intervals stay white")
    assert(oil_comparison.observed.caption == "0.5" and oil_comparison.observed.style.name == "green_label",
      "Oil pickup should meet its required interval")
    assert(gear_comparison.observed.caption == "1" and gear_comparison.observed.style.name == "red_label",
      "Gear pickup should miss its required interval")
    storage.cell_interval_phase = "rich-train-capture"
  elseif storage.cell_interval_phase == "rich-train-capture" then
    screenshot(player, "train-rate-overflow")
    storage.cell_interval_phase = "rich-buffer-open"
  elseif storage.cell_interval_phase == "rich-buffer-open" then
    local witness, us = storage.train_rate_witness, storage.ui[player.index]
    local stop = storage.production_cells.records[witness.id].stops[witness.output.unit_number]
    for _, buffer in pairs(stop.buffers) do
      if buffer.type == "container" then
        local inventory = buffer.get_inventory(defines.inventory.chest)
        assert(inventory.insert {name = "iron-gear-wheel", count = 48} == 48)
        storage.rich_train_fixture.gear_buffer = buffer
        break
      end
    end
    us.cells.view, us.cells.rail.stop = "train_stops", witness.output.unit_number
    UI.open(player)
    local detail = cells_tab(player).ssk_cell_views.ssk_cell_train_stops.ssk_rail_stop_view.ssk_rail_details
    local sections = detail.ssk_rail_detail_sections
    local rates = sections.ssk_rail_rate_section.ssk_rail_section_body.ssk_rail_rates
    local stock = sections.ssk_rail_buffer_section.ssk_rail_section_body.ssk_rail_stock
    local function choose(key)
      local button = assert(find(stock, "key", key))
      script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = button, button = defines.mouse_button_type.left}
      assert(button.valid and button.toggled and us.cells.rail.stock_key == key)
      assert(rates.type == "flow" and serpent.line(rates.material.caption):find(key, 1, true))
      return button
    end
    local oil = choose("fluid/light-oil")
    assert(oil.parent.values.amount.caption == "0", "Known oil remains selectable while its buffer is empty")
    local gear = choose("item/iron-gear-wheel")
    assert(not oil.toggled and tonumber(gear.parent.values.amount.caption) == 48)
    UI.refresh(player, true)
    assert(gear.valid and gear.toggled and us.cells.rail.stock_key == "item/iron-gear-wheel")
    storage.cell_interval_phase = "rich-buffer-capture"
  elseif storage.cell_interval_phase == "rich-buffer-capture" then
    screenshot(player, "station-buffer-selector")
    storage.cell_interval_phase = "bidirectional-open"
  elseif storage.cell_interval_phase == "bidirectional-open" then
    local witness, us = storage.train_rate_witness, storage.ui[player.index]
    local unit = witness.output.unit_number
    local stop = storage.production_cells.records[witness.id].stops[unit]
    local history = storage.cell_rail.history[unit]
    stop.role = "both"
    history.rows[5] = {id = 900005, stop = unit, train = witness.wagon.train.id, arrival = game.tick - 30,
      tick = game.tick - 1, unloaded = {{kind = "item", name = "iron-gear-wheel", count = 1}}, loaded = {}}
    UI.refresh(player)
    local detail = cells_tab(player).ssk_cell_views.ssk_cell_train_stops.ssk_rail_stop_view.ssk_rail_details
    local body = detail.ssk_rail_detail_sections.ssk_rail_rate_section.ssk_rail_section_body
    local picker = body.direction_picker
    assert(picker.visible and picker.switch_state == "right")
    picker.switch_state = "left"
    script.get_event_handler(defines.events.on_gui_switch_state_changed){player_index = player.index, element = picker}
    assert(us.cells.rail.stock_side == "inputs" and body.ssk_rail_rates.material.caption[1] == "production-flow.cells-rate-input")
    assert(picker.visible and picker.switch_state == "left", "Import is selected for bidirectional cargo")
    local function unknown(comparison, rate, cadence)
      assert(comparison[rate].caption == "—" and comparison[cadence].caption == "—")
      assert(comparison[rate].tooltip[1] == "production-flow.cells-interval-directional-unknown"
        and comparison[cadence].tooltip[1] == "production-flow.cells-interval-directional-unknown")
    end
    unknown(body.ssk_rail_rates.comparison, "target", "required")
    picker.switch_state = "right"
    script.get_event_handler(defines.events.on_gui_switch_state_changed){player_index = player.index, element = picker}
    assert(picker.visible and picker.switch_state == "right" and us.cells.rail.stock_side == "outputs"
      and body.ssk_rail_rates.material.caption[1] == "production-flow.cells-rate-output",
      "Switching to Export updates the selected side and the Station rates heading")
    unknown(body.ssk_rail_rates.comparison, "target", "required")
    local views = cells_tab(player).ssk_cell_views
    for i, id in ipairs(views.tags.view_ids) do if id == "train_history" then views.selected_tab_index = i end end
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    check_directional_history(views.ssk_cell_train_history)
    storage.cell_interval_phase = "bidirectional-history-all-capture"
  elseif storage.cell_interval_phase == "bidirectional-history-all-capture" then
    screenshot(player, "history-bidirectional-all")
    storage.cell_interval_phase = "bidirectional-history-filter"
  elseif storage.cell_interval_phase == "bidirectional-history-filter" then
    local unit = storage.train_rate_witness.output.unit_number
    local views = cells_tab(player).ssk_cell_views
    local filter = assert(find(views.ssk_cell_train_history, "ssk_rail_select", "history"))
    for i, id in ipairs(filter.tags.ids) do if id == unit then filter.selected_index = i end end
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = filter}
    check_directional_history(views.ssk_cell_train_history)
    storage.cell_interval_phase = "bidirectional-history-capture"
  elseif storage.cell_interval_phase == "bidirectional-history-capture" then
    screenshot(player, "history-bidirectional-filtered")
    storage.cell_interval_phase = "bidirectional-stops-return"
  elseif storage.cell_interval_phase == "bidirectional-stops-return" then
    local views = cells_tab(player).ssk_cell_views
    storage.ui[player.index].cells.rail.filter = nil
    for i, id in ipairs(views.tags.view_ids) do if id == "train_stops" then views.selected_tab_index = i end end
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    log("TRAIN DIRECTIONAL TARGET NATIVE PASS")
    storage.cell_interval_phase = "bidirectional-capture"
  elseif storage.cell_interval_phase == "bidirectional-capture" then
    screenshot(player, "station-bidirectional-switch")
    storage.cell_interval_phase = "rich-buffer-return"
  elseif storage.cell_interval_phase == "rich-buffer-return" then
    local witness = storage.train_rate_witness
    local unit = witness.output.unit_number
    local stop = storage.production_cells.records[witness.id].stops[unit]
    local history = storage.cell_rail.history[unit]
    history.rows[5], stop.role = nil, "export"
    storage.rich_train_fixture.gear_buffer.get_inventory(defines.inventory.chest).remove {name = "iron-gear-wheel", count = 48}
    storage.ui[player.index].cells.view = "train_history"
    UI.open(player)
    storage.cell_interval_phase = "rich-train-filter"
  elseif storage.cell_interval_phase == "rich-train-filter" then
    local witness, fixture = storage.train_rate_witness, storage.rich_train_fixture
    local record = storage.production_cells.records[witness.id]
    local panel = cells_tab(player).ssk_cell_views.ssk_cell_train_history
    local filter = assert(find(panel, "ssk_rail_select", "history"))
    local selected
    for i, unit in ipairs(filter.tags.ids) do if unit == fixture.second_stop.unit_number then selected = i end end
    assert(selected, "Second station must be in the history filter")
    filter.selected_index = selected
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = filter}
    panel = cells_tab(player).ssk_cell_views.ssk_cell_train_history
    local iron = assert(find(panel, "ssk_interval_card", "item/iron-plate"))
    assert(iron.metrics.other.tags.rate == fixture.iron_rate,
      "Filtering stations must retain the cellwide required rate")
    local stations = serpent.line(assert(iron.stations).caption)
    assert(stations:find("Aux", 1, true) and not stations:find("Main", 1, true),
      "Filtered card must name only the selected station: " .. stations)
    assert(not find(panel, "ssk_interval_other", "item/electronic-circuit"), "Station filter must scope cards")
    assert(not find(panel, "ssk_interval_other", "item/iron-gear-wheel"), "Station filter must exclude other stops")
    storage.ui[player.index].cells.rail.filter = nil
    record.members[fixture.plant.unit_number], record.positions[fixture.plant.unit_number] = nil, nil
    fixture.plant.destroy()
    for _, machine in ipairs(fixture.machines) do
      record.members[machine.unit_number], record.positions[machine.unit_number] = nil, nil
      machine.destroy()
    end
    record.ports.inputs["fluid/heavy-oil"], record.ports.inputs["fluid/water"] = nil, nil
    for _, key in ipairs({"item/coal", "item/copper-plate", "item/steel-plate", "item/stone-brick"}) do
      record.ports.inputs[key] = nil
    end
    record.ports.outputs["fluid/light-oil"] = nil
    local schedule = witness.wagon.train.schedule
    witness.stop.backer_name = fixture.old_input_name
    witness.output.backer_name = fixture.old_name
    schedule.records[1].station = fixture.old_input_name
    schedule.records[2].station = fixture.old_name
    witness.wagon.train.schedule = schedule
    record.stops[fixture.second_stop.unit_number] = nil
    fixture.second_stop.destroy()
    Cells.reindex()
    local history = storage.cell_rail.history[witness.output.unit_number]
    history.rows[3], history.rows[4], history.next = nil, nil, 3
    storage.ui[player.index].period = Sampler.PERIODS[1]
    storage.cell_interval_phase = "audit-shared-open"
  elseif storage.cell_interval_phase == "audit-shared-open" then
    local witness, us = storage.train_rate_witness, storage.ui[player.index]
    local record = storage.production_cells.records[witness.id]
    local second = assert(witness.stop.surface.create_entity {name = "train-stop", position = {2, -72},
      direction = defines.direction.north, force = player.force})
    second.backer_name = "Aux [item=iron-plate]"
    record.stops[second.unit_number] = {entity = second, role = "import", buffers = {}}
    Cells.reindex()
    local train = witness.wagon.train
    local schedule = train.schedule
    schedule.records[1].wait_conditions[1].ticks = 600000
    train.schedule = schedule
    us.cells.rail.filter = witness.stop.unit_number
    UI.refresh(player)
    local panel = cells_tab(player).ssk_cell_views.ssk_cell_train_history
    local iron = assert(find(panel, "ssk_interval_card", "item/iron-plate"))
    local water = assert(find(panel, "ssk_interval_card", "fluid/water"))
    assert(iron.metrics.other.tags.partial and iron.comparison.required_rate.caption ~= "—"
      and iron.metrics.buffer.caption ~= "—" and iron.metrics.handoff.caption[1] == "production-flow.transfers-unknown")
    assert(water.metrics.buffer.caption ~= "—", "Remember the water pump on the away Train History card")
    storage.audit_second_stop = second
    storage.cell_interval_phase = "audit-shared-capture"
  elseif storage.cell_interval_phase == "audit-shared-capture" then
    screenshot(player, "history-shared-berth")
    storage.cell_interval_phase = "audit-tips-open"
  elseif storage.cell_interval_phase == "audit-tips-open" then
    local panel = cells_tab(player).ssk_cell_views.ssk_cell_train_history
    local iron = assert(find(panel, "ssk_interval_card", "item/iron-plate"))
    tooltip_preview(player, {iron.comparison.required.tooltip, iron.metrics.buffer.tooltip, iron.metrics.handoff.tooltip}, true)
    storage.cell_interval_phase = "audit-tips-capture"
  elseif storage.cell_interval_phase == "audit-tips-capture" then
    screenshot(player, "history-shared-tooltips")
    storage.cell_interval_phase = "audit-unknown-tips-open"
  elseif storage.cell_interval_phase == "audit-unknown-tips-open" then
    player.gui.screen.ssk_audit_tooltip_preview.destroy()
    local fields = {}
    for _, suffix in ipairs({"pump-link-unknown", "partial-stack", "belt-shared", "script-disabled", "material-removed"}) do
      fields[#fields + 1] = RateTips.buffer({unavailable = "cells-handoff-" .. suffix})
    end
    tooltip_preview(player, fields)
    storage.cell_interval_phase = "audit-unknown-tips-capture"
  elseif storage.cell_interval_phase == "audit-unknown-tips-capture" then
    screenshot(player, "history-unknown-tooltips")
    storage.cell_interval_phase = "audit-shared-finish"
  elseif storage.cell_interval_phase == "audit-shared-finish" then
    player.gui.screen.ssk_audit_tooltip_preview.destroy()
    local witness, us = storage.train_rate_witness, storage.ui[player.index]
    local train = witness.wagon.train
    local schedule = train.schedule
    schedule.records[1].wait_conditions[1].ticks = 7200
    train.schedule = schedule
    UI.refresh(player)
    local panel = cells_tab(player).ssk_cell_views.ssk_cell_train_history
    local iron = assert(find(panel, "ssk_interval_card", "item/iron-plate"))
    assert(iron.metrics.handoff.caption[1] == "production-flow.cells-handoff-short", "A shared stop can still miss its dwell")
    storage.cell_interval_phase = "audit-dwell-capture"
  elseif storage.cell_interval_phase == "audit-dwell-capture" then
    screenshot(player, "history-shared-dwell")
    storage.cell_interval_phase = "audit-shared-cleanup"
  elseif storage.cell_interval_phase == "audit-shared-cleanup" then
    local witness, us = storage.train_rate_witness, storage.ui[player.index]
    local second = storage.audit_second_stop
    storage.production_cells.records[witness.id].stops[second.unit_number] = nil
    second.destroy()
    Cells.reindex()
    us.cells.rail.filter = nil
    storage.cell_interval_phase, storage.review_index = "review-open", 1
    log("TRAIN HISTORY SHARED HANDOFF NATIVE PASS")
  elseif storage.cell_interval_phase == "review-open" then
    local views = {"train_stops", "train_history", "cells_flow", "balance", "focus", "sankey"}
    if script.active_mods["space-age"] then views[#views + 1] = "transfers" end
    local view = views[storage.review_index]
    if not view then
      storage.cell_interval_phase, storage.cell_test_phase = "done", "team-start"
      log("TRAIN RATES NATIVE PASS")
      return
    end
    local us = storage.ui[player.index]
    local expected_moved, expected_observed, same_surface_train_id, other_surface_train_id
    if view == "train_stops" then
      local witness = storage.train_rate_witness
      local unit = witness.output.unit_number
      same_surface_train_id = witness.wagon.train.id
      other_surface_train_id = other_surface_train(player, witness.output.backer_name)
      local owner = storage.cell_rail.stops[unit]
      local since = math.max(assert(owner.since), storage.production_cells.records[us.cells.selected].since or 0,
        game.tick - us.period * 60)
      local span = math.floor((game.tick - since) / 3)
      assert(span > 0)
      local cargo = {{kind = "item", name = "iron-gear-wheel", count = 60}}
      local rows = storage.cell_rail.history[unit].rows
      for i = 1, 2 do
        local tick = since + i * span
        rows[i] = {id = 900000 + i, stop = unit, train = storage.train_rate_witness.wagon.train.id,
          arrival = tick, tick = tick, loaded = cargo, unloaded = {}}
      end
      expected_moved = 2 * cargo[1].count * 3600 / (game.tick - since)
      expected_observed = span / 3600
      us.cells.rail.stop = unit
    end
    if view == "cells_flow" then us.tab_id, us.cells.view = "cells", "rate"
    elseif view == "train_stops" or view == "train_history" then us.tab_id, us.cells.view = "cells", view
    else us.tab_id = view end
    UI.open(player)
    if view == "train_stops" then
      local detail = cells_tab(player).ssk_cell_views.ssk_cell_train_stops.ssk_rail_stop_view.ssk_rail_details
      local sections = detail.ssk_rail_detail_sections.children
      assert(#sections == 4 and sections[1].name == "ssk_rail_rate_section" and sections[2].name == "ssk_rail_buffer_section")
      local output = storage.train_rate_witness.output
      local raw = output.get_train_stop_trains()
      local raw_ids = {}
      for _, train in ipairs(raw) do raw_ids[train.id] = true end
      assert(raw_ids[same_surface_train_id] and raw_ids[other_surface_train_id],
        "The engine station-name query must include both fixture trains")
      local list = detail.ssk_rail_detail_sections.ssk_rail_scheduled_section.ssk_rail_section_body.ssk_rail_scheduled_trains
      local ids = list.tags.ids
      log(("SCHEDULED TRAINS NATIVE raw=%d displayed=%d"):format(#raw, #ids))
      assert(#ids == 1 and ids[1] == same_surface_train_id and #list.items == 1,
        "Only the same-surface train should be listed for this station")
      log("SCHEDULED TRAIN SURFACE NATIVE PASS")
      local pane = sections[1].ssk_rail_section_body.ssk_rail_rates
      assert(#detail.children == 1 and detail.children[1] == detail.ssk_rail_detail_sections)
      assert(pane.style.horizontally_stretchable and pane.material.parent == pane)
      local comparison, metrics = pane.comparison, pane.metrics
      assert(comparison.column_count == 3 and metrics.column_count == 4)
      local record = storage.production_cells.records[us.cells.selected]
      local measured = assert(Flow.boundary_rates(record, "measured", us.period, Cells.boundary(record)))
      local expected_measured = 60 * math.max(0, measured["item/iron-gear-wheel"] or 0)
      assert(serpent.line(comparison.moved.caption) == serpent.line(compact_number(expected_measured, 4)),
        "Observed per minute prefers the cell's measured output for an unshared material")
      assert(serpent.line(comparison.moved.tooltip):find("train-rate-measured-calc", 1, true))
      assert_tooltips(comparison)
      assert_tooltips(metrics)
      assert_tooltips(pane.status)
      assert(comparison.observed.caption == compact_number(expected_observed, 4),
        "Observed interval equals the gap between the two seeded visits")
      assert(tonumber(comparison.target.caption) > 0 and tonumber(comparison.required.caption) > 0)
      assert(comparison.observed.style.name == "green_label" and comparison.required.style.name == "label")
      assert(metrics.load.caption ~= "—" and metrics.buffer.caption ~= "—" and metrics.transfer.caption ~= "—")
      assert(tonumber(metrics.dwell.caption) == 10 and pane.status.handoff.style.name == "red_label")
      local compact = player.gui.screen.add {type = "frame", direction = "vertical"}
      local boundary_rates = Flow.boundary_rates
      Flow.boundary_rates = function(record, mode, ...)
        if mode == "measured" then return nil, 0 end
        return boundary_rates(record, mode, ...)
      end
      RailUI.render(player, compact, record.stops, {record}, us.cells, 700, 500, record)
      Flow.boundary_rates = boundary_rates
      local narrow = compact.ssk_rail_stop_view.ssk_rail_details.ssk_rail_detail_sections.ssk_rail_rate_section.ssk_rail_section_body.ssk_rail_rates
      assert(narrow.type == "flow" and narrow.metrics.column_count == 2)
      assert(narrow.comparison.required.caption == comparison.required.caption)
      assert_tooltips(narrow.comparison)
      assert(serpent.line(narrow.comparison.moved.caption) == serpent.line(compact_number(expected_moved, 4)),
        "With no cell measurement, observed rate is both seeded loads divided by the tracked minutes")
      assert(serpent.line(narrow.comparison.moved.tooltip):find("train-rate-moved-calc", 1, true))
      assert(serpent.line(narrow.metrics.transfer.caption) == serpent.line(metrics.transfer.caption),
        "Both layouts show the same localized transfer time")
      compact.destroy()
      log("STATION RATES NATIVE PASS")
    elseif view == "cells_flow" then
      local pane = cells_tab(player).ssk_cell_views
      assert(#pane.tabs == 6 and table.concat(pane.tags.view_ids, ",") == "flow,history,power,map,train_stops,train_history")
      assert(us.cells.view == nil and pane.selected_tab_index == 1 and not pane.ssk_cell_rate)
      log("CELLS SUBTAB FALLBACK NATIVE PASS")
    end
    storage.review_name, storage.cell_interval_phase = view, "review-capture"
  elseif storage.cell_interval_phase == "review-capture" then
    screenshot(player, "review-" .. storage.review_name)
    if storage.review_name == "train_stops" then
      storage.cell_interval_phase = "review-tooltip-open"
      return
    end
    if storage.review_name == "balance" then
      storage.cell_interval_phase = "balance-review-open"
      return
    end
    storage.review_index, storage.cell_interval_phase = storage.review_index + 1, "review-open"
  elseif storage.cell_interval_phase:find("^balance%-review%-") then
    tick_balance_review(player, UI, storage.cell_interval_phase)
  elseif storage.cell_interval_phase == "review-tooltip-open" then
    local detail = cells_tab(player).ssk_cell_views.ssk_cell_train_stops.ssk_rail_stop_view.ssk_rail_details
    local metrics = detail.ssk_rail_detail_sections.ssk_rail_rate_section.ssk_rail_section_body.ssk_rail_rates.metrics
    local preview = player.gui.screen.add {type = "frame", name = "ssk_native_tooltip_preview", direction = "vertical"}
    preview.location = {160, 220}
    for _, metric in ipairs({"buffer", "transfer"}) do
      preview.add {type = "label", style = "caption_label", caption = metrics[metric .. "_label"].caption}
      local label = preview.add {type = "label", caption = metrics[metric].tooltip}
      label.style.single_line, label.style.maximal_width = false, 420
    end
    storage.cell_interval_phase = "review-tooltip-capture"
  elseif storage.cell_interval_phase == "review-tooltip-capture" then
    screenshot(player, "review-train-tooltips")
    storage.cell_interval_phase = "review-tooltip-close"
  elseif storage.cell_interval_phase == "review-tooltip-close" then
    player.gui.screen.ssk_native_tooltip_preview.destroy()
    game.delete_surface("cell-scheduled-train-witness")
    storage.review_index, storage.cell_interval_phase = storage.review_index + 1, "review-open"
  end
end

function T.tick(UI, history_only)
  local player = game.connected_players[1]
  if not player or game.tick < 30 then return end
  NativeLocale.start(player)
  if not next(name_requests) then
    for _, key in ipairs({"electronic-circuit", "iron-gear-wheel"}) do
      local id = assert(player.request_translation(prototypes.item[key].localised_name))
      name_requests[id] = key
    end
  end
  if not NativeLocale.ready() or not expected_names["electronic-circuit"] or not expected_names["iron-gear-wheel"] then return end
  local stage = storage.cell_test_phase
  local function window() return assert(player.gui.screen.ssk_cells) end
  local stock_history = ChestStock.refresh_cell_buffers ~= nil
  local circuits, water = "item/electronic-circuit", "fluid/water"
  local function history_plots()
    return cells_tab(player).ssk_cell_views.ssk_cell_history.ssk_cell_history_body.ssk_history_scroll.ssk_history_body
  end
  if stage == nil then
    local surface = player.surface
    local function spawn(name, x, force)
      return assert(surface.create_entity{name = name, position = {x, 8}, force = force, raise_built = true})
    end
    -- Power for measured crafts: one substation covers every test machine.
    assert(surface.create_entity{name = "substation", position = {3, 12}, force = "player"})
    local power = assert(surface.create_entity{name = "electric-energy-interface", position = {3, 15}, force = "player"})
    power.electric_buffer_size = 1e9
    power.power_production = 1e7
    if not player.character then
      player.set_controller{type = defines.controllers.god}
      assert(player.create_character())
    end
    player.teleport({0, 3})
    storage.cell_test_machines = {
      spawn("assembling-machine-1", -4, "player"),
      spawn("assembling-machine-1", 0, "player"),
      spawn("wooden-chest", 3, "player"),
      spawn("assembling-machine-1", 6, "enemy"),
      spawn("assembling-machine-1", 10, "player"),
    }
    local machines = storage.cell_test_machines
    player.force.recipes["copper-cable"].enabled = true
    player.force.recipes["electronic-circuit"].enabled = true
    machines[1].set_recipe("copper-cable")
    machines[2].set_recipe("electronic-circuit")
    machines[5].set_recipe("iron-gear-wheel")
    player.mod_settings["ssk-allow-small-window"] = {value = true}
    UI.open(player)
    click(player, assert(player.gui.screen.ssk_main, serpent.line(player.display_resolution) .. " scale=" .. player.display_scale .. " force=" .. player.force.name), "ssk_ui", "cells")
    click(player, window(), "ssk_cell", "select")
    assert(player.cursor_stack and player.cursor_stack.valid_for_read and player.cursor_stack.name == Selection.tool
      and not player.gui.screen.ssk_cells, "tool not equipped or window still open")
    local e = storage.cell_test_machines
    select_area(player, {e[3], e[4]})
    assert(player.cursor_stack and player.cursor_stack.valid_for_read and player.cursor_stack.name == Selection.tool
      and not player.gui.screen.ssk_cells, "tool not equipped or window still open")
    select_area(player, {e[1], e[2], e[3], e[4], e[1]})
    assert(not player.cursor_stack.valid_for_read)
    local drafted = assert(outlines(player, "draft"), "The draft's machines must be outlined")
    local game_boxes, chart_boxes = 0, 0
    for _, object in ipairs(drafted.objects) do
      if object.type == "rectangle" and not object.filled then
        if object.render_mode == "chart" then chart_boxes = chart_boxes + 1 else game_boxes = game_boxes + 1 end
      end
    end
    local expected = table_size(storage.production_cells.drafts[player.index].members)
    assert(game_boxes == expected and chart_boxes == expected,
      "Every selected machine gets one game outline and one chart outline")
    log("CELL DRAFT OUTLINES: " .. #drafted.objects .. " objects")
    assert(not next(storage.production_cells.records))
    assert(window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text == "Electronic circuit",
      "Faster copper cable output is consumed inside the cell")
    assert(find(ports(player, "inputs"), "key", "item/copper-plate").toggled)
    assert(find(ports(player, "outputs"), "key", "item/electronic-circuit").toggled)
    local inputs = ports(player, "inputs").slots.scroll.materials.children
    assert(inputs[1].sprite == "item/copper-plate" and inputs[2].sprite == "item/iron-plate"
      and inputs[3].sprite == "item/copper-cable")
    storage.cell_test_phase = "capture-suggestions"
  elseif stage == "capture-suggestions" then
    local draft = storage.production_cells.drafts[player.index]
    if draft.translation then return end
    assert(draft.name == expected_names["electronic-circuit"], "The suggested name follows the client's language")
    local rendered_names = 0
    for _, object in ipairs(outlines(player, "draft").objects) do
      if object.type == "text" then
        assert(object.text == draft.name, "The translated draft name must also update the outlines")
        rendered_names = rendered_names + 1
      end
    end
    assert(rendered_names > 0, "Missing draft name on the map")
    screenshot(player, "suggestions")
    storage.cell_test_phase = "accept-suggestions"
  elseif stage == "accept-suggestions" then
    assert(not find(ports(player, "inputs"), "key", "item/copper-cable").toggled,
      "Internal copper-cable intermediate starts excluded by default")
    click(player, ports(player, "inputs"), "key", "item/copper-cable")
    assert(find(ports(player, "inputs"), "key", "item/copper-cable").toggled)
    click(player, ports(player, "inputs"), "key", "item/copper-cable")
    assert(not find(ports(player, "inputs"), "key", "item/copper-cable").toggled)
    add_port(player, "outputs", "fluid/water")
    click(player, ports(player, "outputs"), "key", "fluid/water")
    assert(not find(ports(player, "outputs"), "key", "fluid/water").toggled)
    storage.cell_test_phase = "capture-draft"
  elseif stage == "capture-draft" then
    screenshot(player, "draft")
    storage.cell_test_phase = "save"
  elseif stage == "save" then
    window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = "Circuit assembly"
    click(player, window(), "ssk_cell", "save")
    local record = assert(storage.production_cells.records[1])
    local e = storage.cell_test_machines
    assert(record.name == "Circuit assembly" and record.surface_index == player.surface.index)
    assert(record.display_item == "electronic-circuit")
    assert(record.members[e[1].unit_number] == e[1] and record.members[e[2].unit_number] == e[2])
    assert(table_size(record.members) == 2)
    assert(record.ports.inputs["item/copper-plate"] and record.ports.outputs["item/electronic-circuit"]
      and not record.ports.inputs["item/copper-cable"] and not record.ports.outputs["fluid/water"],
      "Saving keeps only the selected slots")
    assert(not outlines(player, "draft"), "Saving clears the draft's outlines")
    storage.cell_test_phase = "capture-list"
  elseif stage == "capture-list" then
    screenshot(player, "saved")
    storage.cell_test_phase = "show"
  elseif stage == "show" then
    click(player, window(), "ssk_cell", "show")
    assert(not player.gui.screen.ssk_cells, "Show must close the saved-cells list")
    local split = cells_tab(player)
    assert(storage.ui[player.index].tab_id == "cells" and storage.ui[player.index].cells.selected == 1
      and split.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.selected_index == row_of(player, 1),
      "Show must open the Cells tab on the chosen cell")
    assert(player.gui.screen.ssk_main.ssk_window_bar.ssk_surface_picker.selected_index == 1,
      "A cell on the player's surface keeps Where I am")
    click(player, player.gui.screen.ssk_main, "ssk_ui", "cells")
    storage.cell_test_phase = "edit"
  elseif stage == "edit" then
    click(player, window(), "ssk_cell", "edit")
    window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = "Canceled edit"
    click(player, window(), "ssk_cell", "add")
    local machines = storage.cell_test_machines
    select_area(player, {machines[5], machines[1], machines[5]})
    local cells = storage.production_cells
    assert(table_size(cells.drafts[player.index].members) == 3, "Addition must preserve and deduplicate existing machines")
    assert(table_size(cells.records[1].members) == 2, "Changes must remain in the draft until Save")
    click(player, window(), "ssk_cell", "select")
    select_area(player, {machines[5]})
    assert(table_size(cells.drafts[player.index].members) == 1, "Replace must still reset the whole draft")
    assert(outlines(player, "draft"), "Editing outlines the cell's machines")
    click(player, window(), "ssk_cell", "list")
    assert(not outlines(player, "draft"), "Cancelling an edit clears its outlines")
    assert(storage.production_cells.records[1].name == "Circuit assembly")
    click(player, window(), "ssk_cell", "edit")
    window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = "Circuit assembler"
    click(player, window(), "ssk_cell", "remove")
    select_area(player, {machines[5]})
    assert(not player.gui.screen.ssk_cells and player.cursor_stack.name == Selection.tool,
      "Dragging only over a nonmember must keep the removal tool active")
    select_area(player, {machines[1], machines[1], machines[5]})
    assert(table_size(cells.drafts[player.index].members) == 1)
    assert(table_size(cells.records[1].members) == 2 and machines[1].valid and machines[5].valid,
      "Removal must only update draft membership and leave factory entities intact")
    assert(window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text == "Circuit assembler")
    add_port(player, "inputs", "item/copper-cable")
    click(player, window(), "ssk_cell", "save")
    assert(cells.records[1].ports.inputs["item/copper-cable"] and cells.records[1].ports.outputs["item/electronic-circuit"])
    assert(table_size(cells.records) == 1 and cells.records[1].name == "Circuit assembler")
    assert(table_size(cells.records[1].members) == 1 and cells.records[1].members[storage.cell_test_machines[2].unit_number])
    assert(not next(cells.drafts))
    click(player, window(), "ssk_cell", "select")
    select_area(player, {machines[1]})
    click(player, window(), "ssk_cell", "add")
    select_area(player, {machines[5], machines[1], machines[3]})
    local picker = window().ssk_cell_panel.ssk_cell_form.ssk_cell_item_column.ssk_cell_display_item
    assert(picker.type == "sprite-button" and picker.sprite == "item/copper-cable")
    click(player, window(), "target", "cell")
    local popup = assert(player.gui.screen.ssk_material_picker)
    assert(not popup.tags.allowed and find(popup, "key", "item/electronic-circuit"),
      "Any item or fluid can represent a cell")
    local item = assert(find(popup, "key", "item/iron-gear-wheel"))
    script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = item}
    assert(picker.sprite == "item/iron-gear-wheel")
    assert(not player.gui.screen.ssk_material_picker)
    add_port(player, "outputs", "item/copper-cable")
    add_port(player, "outputs", "item/iron-gear-wheel")
    add_port(player, "inputs", "item/copper-plate")
    click(player, window(), "ssk_cell", "save")
    click(player, window(), "ssk_cell", "close")

    local all = Flow.build(nil, CAPACITY)
    local copper = "item/copper-cable#surface-" .. player.surface.index
    assert(all.links["recipe/cell-2>" .. copper .. "-output"].rate == 2)
    -- The cable cell feeds the circuit cell, so the circuits come one stage later.
    assert(all.links[copper .. "-output>recipe/cell-1"].rate == 3, "Cable made by cell 2 must feed cell 1")
    assert(all.nodes["recipe/cell-2"].tier == 2 and all.nodes["recipe/cell-1"].tier == 4)
    assert(Flow.ids()[1] == 2, "The supplying cell is listed first")
    assert(cells.records[2].display_item == "iron-gear-wheel")
    assert(all.nodes["recipe/cell-2"].sprite == "item/iron-gear-wheel")
    assert(all.nodes["recipe/cell-1"].caption[1] == "production-flow.cells-node-name")
    local inside = Flow.build(1, CAPACITY)
    assert(inside.links["item/copper-cable>recipe/electronic-circuit"].rate == 3)
    -- Recipe bar details read real entities: the cell's members, and the sampler's
    -- registry for the surface view (whose name and quality are then kept).
    local cell_detail = serpent.line(RecipeDetails.recipe({ rates = inside.recipe_rates, members = inside.members,
      capacity = true, sidx = player.surface.index }, "electronic-circuit", tostring))
    assert(cell_detail:find("recipe-details-capacity", 1, true) and cell_detail:find("recipe-details-machine\"", 1, true)
      and cell_detail:find("[entity=assembling-machine-1]", 1, true), cell_detail)
    local surface_detail = serpent.line(RecipeDetails.recipe({ rates = {}, sidx = player.surface.index }, "copper-cable", tostring))
    assert(surface_detail:find("[entity=assembling-machine-1]", 1, true) and not surface_detail:find("recipe-details-measured", 1, true),
      surface_detail)
    log("CELL RECIPE DETAILS: " .. cell_detail .. " | " .. surface_detail)
    assert(inside.links["recipe/electronic-circuit>item/electronic-circuit"].rate == 1)
    local cable = storage.cell_test_machines[1]
    cells.records[1].members[cable.unit_number] = cable
    assert(Flow.build(nil, CAPACITY).overlap and not Flow.build(nil, CAPACITY).links["recipe/cell-2>" .. copper .. "-output"])
    cells.records[1].members[cable.unit_number] = nil
    storage.cell_test_phase = "replace"
  elseif stage == "replace" then
    -- Real engine replacements of cell 2's members: an upgrade (fast-replace, raised as
    -- script_raised_built) and a destroyed machine that is later rebuilt from its ghost.
    local cells, machines, surface = storage.production_cells, storage.cell_test_machines, player.surface
    local gear, cable = machines[5], machines[1]
    local gear_unit, cable_unit, cable_position = gear.unit_number, cable.unit_number, cable.position
    local upgraded = assert(surface.create_entity{name = "assembling-machine-2", position = gear.position,
      force = "player", fast_replace = true, spill = false, raise_built = true})
    assert(not gear.valid and upgraded.valid, "Fast-replace must replace the old machine")
    if not upgraded.get_recipe() then upgraded.set_recipe("iron-gear-wheel") end
    local record = cells.records[2]
    assert(record.members[upgraded.unit_number] == upgraded and not record.members[gear_unit],
      "An upgraded member must stay in its cell")
    assert(Cells.missing(record) == 0)
    machines[5] = upgraded

    UI.open(player)
    click(player, assert(player.gui.screen.ssk_main), "ssk_ui", "cells")
    local function edit_cell()
      local edit
      local function find_edit(element)
        if element.tags.ssk_cell == "edit" and element.tags.cell_id == 2 then edit = element end
        for _, child in ipairs(element.children) do find_edit(child) end
      end
      find_edit(window())
      script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = assert(edit)}
    end
    edit_cell()
    assert(not window().ssk_cell_panel.children[1].ssk_cell_missing)
    assert(cable.die())
    local ghost = surface.find_entity("entity-ghost", cable_position)
    storage.cell_test_death_ghost = ghost ~= nil
    ghost = ghost or assert(surface.create_entity{name = "entity-ghost", inner_name = "assembling-machine-1",
      position = cable_position, force = "player"})
    storage.cell_test_ghost = ghost
    click(player, window(), "ssk_cell", "save")
    record = cells.records[2]
    assert(Cells.missing(record) == 1 and record.members[cable_unit], "Save must keep a slot that became vacant in the editor")
    assert(Flow.build(2, CAPACITY).links["recipe/copper-cable>item/copper-cable"] == nil, "A missing member must not be charted")

    edit_cell()
    assert(window().ssk_cell_panel.children[1].ssk_cell_missing, "The editor must report the missing machine")
    assert(find(window(), "ssk_cell", "forget"), "The editor must offer to forget missing machines")
    storage.cell_test_phase = "capture-missing"
  elseif stage == "capture-missing" then
    screenshot(player, "missing")
    storage.cell_test_phase = "rebuild"
  elseif stage == "rebuild" then
    local cells, machines = storage.production_cells, storage.cell_test_machines
    click(player, window(), "ssk_cell", "list")
    assert(cells.records[2] and Cells.missing(cells.records[2]) == 1, "Leaving the editor must not change the cell")
    click(player, window(), "ssk_cell", "close")
    UI.open(player)
    local listed = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.items
    assert(listed[row_of(player, 1)] == "[img=item/electronic-circuit] " .. cells.records[1].name,
      "The circuit cell's list row must show its display icon before its name: " .. serpent.line(listed))
    assert(listed[row_of(player, 2)] == "[img=utility/warning_icon] [img=item/iron-gear-wheel] " .. cells.records[2].name,
      "The cell with missing machines must show the warning before its display icon and name: " .. serpent.line(listed))
    UI.close(player)
    local _, revived = storage.cell_test_ghost.revive{raise_revive = true}
    assert(revived and revived.valid, "Ghost revival failed")
    if not revived.get_recipe() then revived.set_recipe("copper-cable") end
    local record = cells.records[2]
    assert(record.members[revived.unit_number] == revived and Cells.missing(record) == 0,
      "A member rebuilt from its ghost must rejoin the cell")
    machines[1] = revived
    log("CELL REPLACEMENT PASS: fast-replace upgrade and ghost revival re-attached; death ghost created by engine: "
      .. tostring(storage.cell_test_death_ghost))
    local copper = "item/copper-cable#surface-" .. player.surface.index
    assert(Flow.build(nil, CAPACITY).links["recipe/cell-2>" .. copper .. "-output"].rate == 2, "Rebuilt member must be charted again")

    -- Feed every member so the sampler measures real engine crafts.
    assert(machines[1].insert{name = "copper-plate", count = 100} > 0)
    assert(machines[2].insert{name = "iron-plate", count = 100} > 0)
    assert(machines[2].insert{name = "copper-cable", count = 200} > 0)
    assert(machines[5].insert{name = "iron-plate", count = 100} > 0)
    storage.cell_test_feed_tick = game.tick
    storage.cell_test_phase = "measure"
  elseif stage == "measure" then
    if game.tick < storage.cell_test_feed_tick + 20 * 60 then return end
    local cells, machines, sidx = storage.production_cells, storage.cell_test_machines, player.surface.index
    local cable = machines[1]
    assert(cable.products_finished > 5 and machines[2].products_finished > 5 and machines[5].products_finished > 5,
      "Fed machines must have crafted: " .. cable.products_finished .. "/" .. machines[2].products_finished
      .. "/" .. machines[5].products_finished)
    -- The revived cable machine joined after the cell was created, so every craft it
    -- finished belongs to cell 2. The sampler may lag by the bin still filling.
    local rates, seconds = Sampler.cell_rates(2, sidx, 600, cells.records[2].since)
    local measured = rates["copper-cable"] and rates["copper-cable"].cps * seconds or 0
    assert(math.abs(measured - cable.products_finished) <= 3,
      "Measured cable crafts " .. measured .. " must match the engine's " .. cable.products_finished)
    assert(rates["iron-gear-wheel"] and not rates["electronic-circuit"], "Cell 2 measured another cell's recipe")
    local circuits = Sampler.cell_rates(1, sidx, 600, cells.records[1].since)
    assert(circuits["electronic-circuit"] and not circuits["copper-cable"], "Cell 1 must measure only its circuit machine")
    local inside = Flow.build(2, {mode = "measured", period = 600})
    assert(inside.partial and inside.utilisation and inside.utilisation > 0.2 and inside.utilisation <= 1.05,
      "Measured utilisation out of range: " .. tostring(inside.utilisation))
    assert(inside.nodes["recipe/copper-cable"].rate_line, "Measured recipe nodes need a utilisation line")
    local overview = Flow.build(nil, {mode = "measured", period = 600})
    assert(overview.nodes["recipe/cell-1"].rate_line and overview.nodes["recipe/cell-2"].note,
      "Measured cell nodes need utilisation and a partial-window note")
    assert(overview.newest and overview.newest < 600, "The All view must report how much data the newest cell has")
    log(string.format("CELL MEASURED PASS: cable crafts engine=%d measured=%.1f over %.0f s; cell 2 utilisation %.2f",
      cable.products_finished, measured, seconds, inside.utilisation))

    UI.open(player)
    local main = player.gui.screen.ssk_main
    main.auto_center = false
    main.location = {20, 32}
    local tabs = main.ssk_inner.ssk_tabs
    for i, id in ipairs(tabs.tags.ssk_tab_ids) do
      if id == "cells" then tabs.selected_tab_index = i; break end
    end
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = tabs}
    local split = tabs.content_cells.ssk_cell_split
    local all_rows = split.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    if all_rows.selected_index ~= 1 then
      all_rows.selected_index = 1
      script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = all_rows}
      split = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split
    end
    local rows = split.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    assert(rows.selected_index == 1)
    local listed = rows.items
    assert(listed[row_of(player, 2)] == "[img=item/iron-gear-wheel] " .. cells.records[2].name,
      "The rebuilt cell's list row must keep its display icon and clear its warning: " .. serpent.line(listed))
    local titlebar = split.ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar
    assert(not titlebar.ssk_cell_scope and titlebar.ssk_cell_title.ssk_zoom, "Flow header has zoom and no explanatory subtitle")
    assert(find(split.ssk_cell_views.ssk_cell_chart, "key", "recipe/cell-2"), "Overview must render a single cell node")
    assert(split.ssk_cell_views.ssk_cell_map_tab.enabled, "All shows every cell on the map")
    if history_only then assert(not split.ssk_cell_views.ssk_cell_history_tab.enabled) end
    assert(find(split.ssk_cell_views.ssk_cell_chart, "side", "inputs") and find(split.ssk_cell_views.ssk_cell_chart, "side", "outputs"),
      "The cell renderer must draw both bar halves")
    storage.cell_test_phase = "capture-overview"
  elseif stage == "capture-overview" then
    screenshot(player, "overview")
    storage.cell_test_phase = "flow-settings"
  elseif stage == "flow-settings" then
    local main = player.gui.screen.ssk_main
    local us = storage.ui[player.index]
    local state = us.cells.chart
    local chart = cells_tab(player).ssk_cell_views.ssk_cell_chart
    local toolbar, plot = chart.ssk_cell_toolbar.ssk_cell_title, chart.ssk_cell_body.ssk_cell_plot
    click(player, toolbar, "ssk_sk", "chart_settings")
    local panel = assert(plot.ssk_settings, "The All Flow gear must open its settings panel")
    assert(state.settings_open and toolbar.ssk_chart_settings.toggled and not us.settings_open,
      "The gear changes only the active Cells chart")
    UI.refresh(player, true)
    assert(panel.valid and plot.ssk_settings == panel, "Measured refresh must preserve the open controls")
    for _, option in ipairs({
      { "f_heights", 1, "heights", "linear" },
      { "balance_colors", 2, "color_mode", "source" },
      { "f_lines", 2, "lines", "metro" },
    }) do
      local dropdown = assert(find(plot.ssk_settings, "ssk_sk", option[1]))
      dropdown.selected_index = option[2]
      script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = dropdown}
      assert(state[option[3]] == option[4], "The dropdown must update the Cells chart")
    end
    local live = assert(find(plot.ssk_settings, "ssk_sk", "live"))
    live.state = false
    script.get_event_handler(defines.events.on_gui_checked_state_changed){player_index = player.index, element = live}
    local node = assert(find(plot, "key", "recipe/cell-2"))
    UI.refresh(player, true)
    assert(state.live == false and node.valid, "Turning off Auto-update must pause the measured chart")
    click(player, plot.ssk_settings, "ssk_sk", "chart_settings")
    assert(not plot.ssk_settings and not toolbar.ssk_chart_settings.toggled, "Close must dismiss the settings panel")
    local labels = toolbar.ssk_show_labels
    labels.state = false
    script.get_event_handler(defines.events.on_gui_checked_state_changed){player_index = player.index, element = labels}
    assert(state.show_labels == false and not labels.state, "The label checkbox must update the Cells chart")
    click(player, toolbar, "ssk_sk", "chart_settings")
    script.get_event_handler(defines.events.on_gui_closed){player_index = player.index, element = main}
    assert(main.valid and player.opened == main and not plot.ssk_settings and not state.settings_open,
      "Esc must dismiss the settings before it closes the Cells window")
    storage.cell_test_phase = "open-inside"
  elseif stage == "open-inside" then
    local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
    local rows = tabs.content_cells.ssk_cell_split.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    rows.selected_index = row_of(player, 1)
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = rows}
    local split = tabs.content_cells.ssk_cell_split
    assert(find(split.ssk_cell_views.ssk_cell_chart, "key", "recipe/electronic-circuit"), "Individual cell must render its recipe")
    assert(not find(split.ssk_cell_views.ssk_cell_chart, "key", "recipe/copper-cable"), "Another cell's recipe leaked into the view")
    storage.cell_test_phase = "capture-inside"
  elseif stage == "capture-inside" then
    screenshot(player, "inside")
    storage.cell_test_phase = history_only and "open-cell-history" or "wide"
  elseif stage == "open-cell-history" then
    local views = cells_tab(player).ssk_cell_views
    assert(views.ssk_cell_history_tab.enabled)
    assert(player.display_scale == 1)
    select_view(views, "history")
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    local period = player.gui.screen.ssk_main.ssk_window_bar.ssk_period_picker
    assert(period.enabled)
    period.selected_index = 1
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = period}
    assert(storage.ui[player.index].period == 60 and period.selected_index == 1)
    local body = views.ssk_cell_history.ssk_cell_history_body
    local header = body.ssk_history_toolbar.ssk_history_controls.ssk_history_header
    local selector = header.ssk_cell_history_material
    for index, key in ipairs(selector.tags.materials) do
      if key == "item/electronic-circuit" then selector.selected_index = index; break end
    end
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = selector}
    assert(CellsUI.selected_history_material(storage.ui[player.index].cells) == circuits)
    local plots = body.ssk_history_scroll.ssk_history_body
    assert(plots.ssk_history_rate_plot.visible and plots.ssk_history_net_section.visible)
    if stock_history then
      assert(plots.ssk_history_stock_state.caption[1] == "production-flow.history-no-linked-buffers"
        and not plots.ssk_history_stock_plot.visible)
    end
    local rate = assert(plots.ssk_history_rate_plot.ssk_history_gui_plot)
    UI.refresh(player, true)
    assert(rate.valid and plots.ssk_history_rate_plot.ssk_history_gui_plot == rate)
    storage.cell_test_phase = "capture-cell-history"
  elseif stage == "capture-cell-history" then
    screenshot(player, "cell-history")
    storage.cell_test_phase = "link-cell-history-buffer"
  elseif stage == "link-cell-history-buffer" then
    local surface, force = player.surface, player.force
    local stop = assert(surface.create_entity{name="train-stop", position={13, 8}, force=force})
    local chest = assert(surface.create_entity{name="steel-chest", position={12, 11}, force=force, raise_built=true})
    local tank = assert(surface.create_entity{name="storage-tank", position={16, 12}, force=force, raise_built=true})
    assert(chest.insert{name="electronic-circuit", count=400} == 400)
    assert(tank.insert_fluid{name="water", amount=4300.5} == 4300.5)
    local record = storage.production_cells.records[1]
    record.stops = {[stop.unit_number] = {entity=stop, name="Circuit buffers", role="export",
      buffers={[chest.unit_number]=chest, [tank.unit_number]=tank}}}
    Cells.reindex()
    storage.cell_history_fixture = {chest=chest}
    UI.refresh(player, true)
    if stock_history then
      local plots = history_plots()
      assert(plots.ssk_history_stock_state.caption[1] == "production-flow.balance-cell-stock-now")
      assert(plots.ssk_history_stock_note.caption[1] == "production-flow.history-linked-stock-next-scan")
      assert(not plots.ssk_history_stock_plot.visible, "Live linked stock should show before the first linked scan")
    end
    storage.cell_test_phase = "capture-linked-cell-history"
  elseif stage == "capture-linked-cell-history" then
    screenshot(player, "cell-history-linked")
    storage.chest_stock.next_tick = game.tick + 1
    storage.cell_test_phase = "measure-cell-history"
  elseif stage == "measure-cell-history" then
    local scan = storage.stock[#storage.stock]
    local fixture = storage.cell_history_fixture
    if not scan or not scan.tanks[player.surface.index] or not scan.tanks[player.surface.index][water] then return end
    if stock_history then
      assert(scan.cells[1][circuits] == 400 and scan.cells[1][water] == 4300.5)
      UI.refresh(player, true)
      assert(history_plots().ssk_history_stock_plot.visible, "The completed stock scan should invalidate Cells History")
    end
    assert(fixture.chest.insert{name="electronic-circuit", count=200} == 200)
    storage.chest_stock.next_tick = game.tick + 240
    fixture.first_scan = scan.tick
    storage.cell_test_phase = "measure-cell-history-again"
  elseif stage == "measure-cell-history-again" then
    local scan = storage.stock[#storage.stock]
    if scan.tick <= storage.cell_history_fixture.first_scan then return end
    if stock_history then
      assert(scan.cells[1][circuits] == 600 and scan.cells[1][water] == 4300.5)
      UI.refresh(player, true)
      assert(history_plots().ssk_history_stock_plot.visible and not history_plots().ssk_history_stock_state.visible)
    end
    storage.cell_test_phase = "capture-measured-cell-history"
  elseif stage == "capture-measured-cell-history" then
    screenshot(player, "cell-history-measured")
    storage.cell_test_phase = "open-balance-cell-history"
  elseif stage == "open-balance-cell-history" then
    local us = storage.ui[player.index]
    us.tab_id, us.bal_mode, us.bal_cell_entries, us.bal_entries_filter = "balance", "history", true, "all"
    us.bal_entry_cell_id, us.bal_entry_material = 1, circuits
    Sankey.balance_state(us).focus = circuits
    UI.open(player)
    local _, inspector = balance_review(player)
    local plots = inspector.ssk_history_panel.ssk_history_scroll.ssk_history_body
    assert(us.bal_history_cell_id == 1)
    assert(plots.ssk_history_stock_title.ssk_history_stock_caption.caption[1] == "production-flow.balance-cell-linked-stock")
    assert(plots.ssk_history_stock_plot.visible == stock_history)
    storage.cell_test_phase = "capture-balance-cell-history"
  elseif stage == "capture-balance-cell-history" then
    screenshot(player, "balance-cell-history-measured")
    storage.cell_test_phase = "open-balance-tank-history"
  elseif stage == "open-balance-tank-history" then
    local us = storage.ui[player.index]
    us.bal_cell_entries, us.bal_filter = false, "all"
    Sankey.balance_state(us).focus = water
    UI.open(player)
    local _, inspector = balance_review(player)
    local plots = inspector.ssk_history_panel.ssk_history_scroll.ssk_history_body
    assert(plots.ssk_history_stock_plot.visible == stock_history)
    if stock_history then
      assert(plots.ssk_history_stock_title.ssk_history_stock_caption.caption[1] == "production-flow.history-tank-stock")
      local targets = plots.ssk_history_stock_plot.ssk_history_tooltips
      local checked
      for _, target in ipairs(targets.children) do
        if target.tags.measured then
          assert(target.tooltip[1] == "production-flow.history-fluid")
          checked = true
        end
      end
      assert(checked, "Native tank stock must have fluid tooltips")
    end
    storage.cell_test_phase = "capture-balance-tank-history"
  elseif stage == "capture-balance-tank-history" then
    screenshot(player, "balance-tank-history")
    storage.cell_test_phase = "open-balance-chest-history"
  elseif stage == "open-balance-chest-history" then
    local us = storage.ui[player.index]
    Sankey.balance_state(us).focus = circuits
    UI.refresh(player)
    local _, inspector = balance_review(player)
    local plots = inspector.ssk_history_panel.ssk_history_scroll.ssk_history_body
    assert(plots.ssk_history_stock_plot.visible)
    assert(plots.ssk_history_stock_title.ssk_history_stock_caption.caption[1] ==
      (stock_history and "production-flow.history-chest-stock" or "production-flow.help-chest-stock"))
    storage.cell_test_phase = "capture-balance-chest-history"
  elseif stage == "capture-balance-chest-history" then
    screenshot(player, "balance-chest-history")
    storage.cell_test_phase = "open-stock-history-help"
  elseif stage == "open-stock-history-help" then
    local tabs = HelpUI.open(player).ssk_help_inner.ssk_help_tabs
    tabs.selected_tab_index = 2
    local scroll = tabs.tabs[2].content
    scroll.scroll_to_element(scroll.children[1].children[#scroll.children[1].children])
    storage.cell_test_phase = "capture-stock-history-help"
  elseif stage == "capture-stock-history-help" then
    screenshot(player, "stock-history-help")
    storage.cell_test_phase = "close-stock-history-help"
  elseif stage == "close-stock-history-help" then
    HelpUI.close(player)
    storage.ui[player.index].cells.view = "history"
    storage.cell_test_phase = "open-grid-history"
  elseif stage == "open-grid-history" then
    local solar = assert(player.surface.create_entity{name = "solar-panel", position = {7, 12},
      force = player.force, raise_built = true})
    local id = storage.production_cells.next_id
    storage.production_cells.records[id] = { id = id, name = "Solar array", surface_index = player.surface.index,
      generator_count = 1, members = {}, power_members = { [solar.unit_number] = solar },
      ports = { inputs = {}, outputs = { ["electricity/power"] = true } } }
    storage.production_cells.next_id = id + 1
    UI.show_cell(player, id)
    local views = cells_tab(player).ssk_cell_views
    local body = views.ssk_cell_history.ssk_cell_history_body
    assert(current_view(views) == "history" and body.ssk_cell_grid_history)
    assert(body.ssk_cell_history_info.caption[1] == "production-flow.elec-bal-cell-grid-history")
    storage.cell_test_phase = "capture-grid-history"
  elseif stage == "capture-grid-history" then
    screenshot(player, "cell-history-grid")
    storage.cell_test_phase = "open-heat-history"
  elseif stage == "open-heat-history" then
    local id = storage.production_cells.next_id
    storage.production_cells.records[id] = { id = id, name = "Heat plant", surface_index = player.surface.index,
      members = {}, ports = { inputs = {}, outputs = { ["electricity/heat"] = true } } }
    storage.production_cells.next_id = id + 1
    UI.show_cell(player, id)
    local body = cells_tab(player).ssk_cell_views.ssk_cell_history.ssk_cell_history_body
    assert(not body.ssk_cell_grid_history and body.ssk_cell_history_info.caption[1] == "production-flow.elec-bal-heat-no-history")
    storage.cell_test_phase = "capture-heat-history"
  elseif stage == "capture-heat-history" then
    screenshot(player, "cell-history-heat")
    log("CELL STOCK HISTORY NATIVE PASS feature=" .. tostring(stock_history) .. " scale=" .. player.display_scale)
    log("CELL HISTORY NATIVE PASS")
    storage.cell_test_phase = "done"
  elseif stage == "wide" then
    -- A chart wider than its tab must scroll inside the frame, not push it out of the window.
    local content = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells
    CellsUI.fill(player, content, storage.ui[player.index].cells, 600, 520, true)
    local chart = content.ssk_cell_split.ssk_cell_views.ssk_cell_chart
    local sp = chart.ssk_cell_body.ssk_cell_plot.ssk_sp
    log("CELL WIDE: canvas " .. tostring(sp.ssk_canvas.style.minimal_width) .. " viewport max " .. tostring(sp.style.maximal_width))
    assert(sp.horizontal_scroll_policy == "auto", "A wide cell chart must scroll horizontally")
    assert(sp.style.maximal_width == 600 - math.min(236, math.floor(600 * 0.32)) - 8 - 2 * 8, "The chart viewport must stay inside its frame")
    storage.cell_test_phase = "capture-wide"
  elseif stage == "capture-wide" then
    screenshot(player, "inside-wide")
    storage.cell_test_phase = "map"
  elseif stage == "map" then
    UI.open(player)
    local views = cells_tab(player).ssk_cell_views
    assert(views.ssk_cell_map_tab.enabled)
    select_view(views, "map")
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    local state = storage.ui[player.index].cells
    views = cells_tab(player).ssk_cell_views
    assert(state.view == "map" and current_view(views) == "map", "The Map tab must stay selected")
    local map = views.ssk_cell_map
    local camera = map.ssk_cell_camera
    local center = CellsUI.area(storage.production_cells.records[state.selected])
    assert(camera.surface_index == player.surface.index and math.abs(camera.position.x - center.x) < 0.01
      and math.abs(camera.position.y - center.y) < 0.01, "The map must centre on the cell")
    local bar = map.ssk_cell_map_bar
    assert(bar.ssk_cell_jump_button.sprite == "utility/map" and find(cells_tab(player), "ssk_ui", "cell_edit")
      and bar.ssk_cell_map_delete.enabled, "Shared Edit and Map Delete are enabled")
    local last = bar.children[#bar.children]
    assert(last.name == "ssk_cell_map_delete", "Delete sits at the right of the Map heading")
    local record, members = storage.production_cells.records[state.selected], 0
    for _ in pairs(record.positions) do members = members + 1 end
    local shown = assert(outlines(player), "The map must outline the cell's machines")
    assert(#shown.objects >= members + 1 and shown.objects[1].valid, "Every member needs an outline and the cell a label")
    local filter = shown.objects[2].players
    assert(#filter == 1 and filter[1].index == player.index, "Only the viewing player sees the outlines")
    log("CELL OUTLINES: " .. #shown.objects .. " objects for " .. members .. " members")
    local slider = bar.ssk_cell_map_zoom
    slider.slider_value = 1
    script.get_event_handler(defines.events.on_gui_value_changed){player_index = player.index, element = slider}
    assert(math.abs(camera.zoom - 1) < 0.001, "Zoom must apply to the map")
    local before = camera.position.x
    click(player, map, "dx", 1)
    camera = cells_tab(player).ssk_cell_views.ssk_cell_map.ssk_cell_camera
    assert(camera.position.x > before and math.abs(camera.zoom - 1) < 0.001, "Moving the view keeps the zoom")
    storage.cell_test_phase = "capture-map"
  elseif stage == "capture-map" then
    screenshot(player, "map")
    storage.cell_test_phase = "fit"
  elseif stage == "fit" then
    local state = storage.ui[player.index].cells
    click(player, cells_tab(player).ssk_cell_views.ssk_cell_map, "ssk_ui", "cell_map_fit")
    local camera = cells_tab(player).ssk_cell_views.ssk_cell_map.ssk_cell_camera
    local center = CellsUI.area(storage.production_cells.records[state.selected])
    assert(math.abs(camera.position.x - center.x) < 0.01 and math.abs(camera.zoom - state.fitted.zoom) < 0.001
      and not state.maps[state.selected], "Fit must return to the machines")
    log("CELL MAP: fitted zoom " .. state.fitted.zoom .. " at " .. serpent.line({ state.fitted.x, state.fitted.y }))
    storage.cell_test_phase = "capture-fit"
  elseif stage == "capture-fit" then
    screenshot(player, "map-fit")
    storage.cell_test_phase = "map-all"
  elseif stage == "map-all" then
    local rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    rows.selected_index = 1
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = rows}
    local state = storage.ui[player.index].cells
    assert(not state.selected and state.view == "map", "All keeps the Map tab")
    local game_labels, chart_labels = 0, 0
    for _, object in ipairs(outlines(player).objects) do
      if object.type == "text" then
        if object.render_mode == "chart" then chart_labels = chart_labels + 1 else game_labels = game_labels + 1 end
      end
    end
    assert(game_labels == #state.ids and chart_labels == #state.ids, "All labels every listed cell on the map")
    storage.cell_test_phase = "capture-map-all"
  elseif stage == "capture-map-all" then
    screenshot(player, "map-all")
    local rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    rows.selected_index = row_of(player, 1)
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = rows}
    storage.cell_test_phase = "jump"
  elseif stage == "jump" then
    cells_tab(player)
    click(player, player.gui.screen.ssk_main, "ssk_ui", "cell_jump")
    assert(not UI.is_open(player), "Jump must close the window")
    assert(outlines(player) and outlines(player).remote and outlines(player).objects[1].valid,
      "Outlines stay visible in remote view after a jump")
    assert(player.controller_type == defines.controllers.remote and player.surface.index == storage.production_cells.records[storage.ui[player.index].cells.selected].surface_index,
      "Jump must open remote view on the cell's surface")
    storage.cell_test_phase = "capture-jump"
  elseif stage == "capture-jump" then
    -- Screenshots render at the end of the tick, so return to the character next tick.
    screenshot(player, "jump")
    storage.cell_test_phase = "return"
  elseif stage == "return" then
    player.exit_remote_view()
    assert(player.controller_type == defines.controllers.character, "Leaving remote view returns to the character")
    storage.cell_test_phase = "returned"
  elseif stage == "returned" then
    -- The controller-changed event arrives after exit_remote_view returns.
    assert(not outlines(player), "Leaving remote view clears the jump's outlines")
    UI.open(player)
    assert(outlines(player) and not outlines(player).remote, "Reopening on the Map tab outlines the cell again")
    local split = cells_tab(player)
    assert(split.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.selected_index == row_of(player, 1), "Reopening keeps the selected cell")
    assert(current_view(split.ssk_cell_views) == "map", "Reopening keeps the Map tab")
    split.ssk_cell_views.selected_tab_index = 1
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = split.ssk_cell_views}
    assert(not storage.ui[player.index].cells.view and find(cells_tab(player).ssk_cell_views.ssk_cell_chart, "key", "recipe/electronic-circuit"),
      "Flow must chart the cell again")
    assert(not outlines(player), "Leaving the Map tab clears the outlines")
    storage.cell_test_phase = "capacity"
  elseif stage == "capacity" then
    local main = player.gui.screen.ssk_main
    local switch = assert(find(main, "ssk_ui", "cell_mode"))
    assert(switch.switch_state == "left" and main.ssk_window_bar.ssk_period_picker.visible,
      "Measured must be the default and use the selected period")
    local period_index = main.ssk_window_bar.ssk_period_picker.selected_index
    switch.switch_state = "right"
    script.get_event_handler(defines.events.on_gui_switch_state_changed){player_index = player.index, element = switch}
    main = player.gui.screen.ssk_main
    assert(main.ssk_window_bar.ssk_period_picker.visible and main.ssk_window_bar.ssk_period_picker.selected_index == period_index,
      "Capacity keeps the period picker and its selection")
    local chart = main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split.ssk_cell_views.ssk_cell_chart
    assert(find(chart, "key", "recipe/electronic-circuit"), "Capacity must chart the configured recipe")
    assert(chart.ssk_cell_body.ssk_cell_ratio, "Capacity for a selected cell shows the ratio list")
    storage.cell_test_phase = "capture-capacity"
  elseif stage == "capture-capacity" then
    screenshot(player, "inside-capacity")
    storage.cell_test_phase = "capacity-settings"
  elseif stage == "capacity-settings" then
    local views = cells_tab(player).ssk_cell_views
    local chart = views.ssk_cell_chart
    click(player, chart.ssk_cell_toolbar, "ssk_sk", "chart_settings")
    local panel = assert(chart.ssk_cell_body.ssk_cell_plot.ssk_settings, "The selected cell's Capacity gear must open")
    assert(find(panel, "ssk_sk", "f_heights") and not find(panel, "ssk_sk", "live"),
      "Capacity supports chart options and refreshes on demand")
    storage.cell_test_phase = "capture-capacity-settings"
  elseif stage == "capture-capacity-settings" then
    screenshot(player, "flow-settings")
    storage.cell_test_phase = "leave-capacity-settings"
  elseif stage == "leave-capacity-settings" then
    local views = cells_tab(player).ssk_cell_views
    select_view(views, "map")
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    assert(not storage.ui[player.index].cells.chart.settings_open, "Leaving Flow must close chart settings")
    views.selected_tab_index = 1
    script.get_event_handler(defines.events.on_gui_selected_tab_changed){player_index = player.index, element = views}
    assert(not views.ssk_cell_chart.ssk_cell_body.ssk_cell_plot.ssk_settings, "Returning to Flow must keep the panel closed")
    storage.cell_test_phase = "measured-again"
  elseif stage == "measured-again" then
    local main = player.gui.screen.ssk_main
    local switch = assert(find(main, "ssk_ui", "cell_mode"))
    switch.switch_state = "left"
    script.get_event_handler(defines.events.on_gui_switch_state_changed){player_index = player.index, element = switch}
    assert(player.gui.screen.ssk_main.ssk_window_bar.ssk_period_picker.visible)
    local split = cells_tab(player)
    local bar = split.ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title
    assert(find(split, "ssk_ui", "cell_edit") and bar.ssk_cell_delete_button.enabled)
    assert(bar.children[#bar.children].name == "ssk_cell_delete_button", "Delete sits at the right of the Flow heading")
    assert(not split.ssk_cell_sidebar.ssk_cell_list_bar.ssk_cell_edit_button, "The cell list keeps only New")
    click(player, player.gui.screen.ssk_main, "cell_id", 1)
    local draft = storage.production_cells.drafts[player.index]
    assert(not UI.is_open(player) and draft and draft.id == 1 and window(), "Edit must open the cell's editor")
    click(player, window(), "ssk_cell", "list")
    click(player, window(), "ssk_cell", "close")
    UI.open(player)
    assert(cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.selected_index == row_of(player, 1), "Reopening keeps the selected cell")
    click(player, player.gui.screen.ssk_main, "ssk_ui", "cell_new")
    assert(not UI.is_open(player) and player.cursor_stack.valid_for_read
      and player.cursor_stack.name == Selection.tool, "New must hand over the selection tool")
    player.cursor_stack.clear()
    UI.open(player)
    cells_tab(player)
    storage.cell_test_phase = "prompt-delete"
  elseif stage == "prompt-delete" then
    local main = player.gui.screen.ssk_main
    click(player, main, "ssk_ui", "cell_delete")
    assert(player.gui.screen.ssk_cell_delete and storage.production_cells.records[1],
      "Opening confirmation must leave the cell intact")
    storage.cell_test_phase = "capture-delete"
  elseif stage == "capture-delete" then
    screenshot(player, "delete")
    storage.cell_test_phase = "finish-delete"
  elseif stage == "finish-delete" then
    local function confirmation() return assert(player.gui.screen.ssk_cell_delete) end
    click(player, confirmation(), "ssk_cell_delete_answer", "cancel")
    local cells, machines = storage.production_cells, storage.cell_test_machines
    local main = assert(player.gui.screen.ssk_main)
    local function sidebar()
      return player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split.ssk_cell_sidebar
    end
    assert(cells.records[1] and sidebar().ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.selected_index == row_of(player, 1), "Cancel must restore the selected cell")
    click(player, main, "ssk_ui", "cell_delete")
    click(player, confirmation(), "ssk_cell_delete_answer", "delete")
    assert(not cells.records[1] and cells.records[2] and machines[2].valid)
    local side = sidebar()
    assert(side.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.selected_index == 1 and #side.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.items == 2)
    local title = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split.ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title
    assert(not title.ssk_cell_delete_button.enabled, "All cannot be deleted")
    local main_after = player.gui.screen.ssk_main
    click(player, main_after, "ssk_ui", "cells")
    click(player, window(), "ssk_cell_delete_request", 2)
    script.get_event_handler(defines.events.on_gui_closed){player_index = player.index, element = confirmation()}
    assert(window() and cells.records[2], "Closing the dialog must cancel deletion")
    click(player, window(), "ssk_cell_delete_request", 2)
    click(player, confirmation(), "ssk_cell_delete_answer", "delete")
    assert(window() and not next(cells.records) and machines[1].valid and machines[5].valid)
    assert(not next(cells.deletions))
    storage.cell_test_phase = "clone"
  elseif stage == "clone" then
    -- Engine cloning to another surface, as Space Exploration moves a spaceship.
    local machines = storage.cell_test_machines
    player.cursor_stack.set_stack{name = Selection.tool}
    select_area(player, {machines[1], machines[2], machines[5]})
    window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = "Ship"
    click(player, window(), "ssk_cell", "save")
    local id, record = next(storage.production_cells.records)
    assert(record and record.name == "Ship" and table_size(record.members) == 3)
    local vacant = { unit = machines[5].unit_number, position = machines[5].position, name = machines[5].name }
    machines[5].destroy()
    local ship = game.create_surface("cells-clone-test")
    ship.request_to_generate_chunks({0, 0}, 2)
    ship.force_generate_chunk_requests()
    local tiles = {}
    for x = -12, 16 do for y = 0, 16 do tiles[#tiles + 1] = {name = "lab-dark-1", position = {x, y}} end end
    ship.set_tiles(tiles)
    local dy = 5
    local probe = machines[1]
    local source, unit, position = probe.surface, probe.unit_number, probe.position
    local ok, teleported = pcall(probe.teleport, {position.x, position.y + dy}, ship)
    assert(not ok or teleported == false, "A crafting machine teleported across surfaces")
    assert(probe.valid and probe.unit_number == unit and probe.surface == source
      and probe.position.x == position.x and probe.position.y == position.y,
      "The cross-surface teleport attempt changed the registered source machine")
    log("CELL CRAFTING TELEPORT REJECTED: " .. tostring(teleported))
    local stop = assert(source.create_entity{name = "train-stop", position = {2, 36}, force = player.force})
    local buffer = assert(source.create_entity{name = "steel-chest", position = {8, 36}, force = player.force})
    record.stops = {[stop.unit_number] = {entity = stop, name = stop.backer_name, role = "import",
      buffers = {[buffer.unit_number] = buffer}}}
    Cells.reindex()
    -- clone_entities returns nothing; the copies are found on the destination.
    player.surface.clone_entities{entities = {machines[1], machines[2]},
      destination_offset = {0, dy}, destination_surface = ship}
    local copies = {}
    for i = 1, 2 do
      local position = machines[i].position
      copies[i] = ship.find_entity(machines[i].name, {position.x, position.y + dy})
    end
    assert(copies[1] and copies[2] and copies[1] ~= copies[2], "Engine clone failed")
    assert(storage.production_cells.clones and storage.production_cells.clones[id], "Clone events must be recorded")
    storage.cell_test_clone = {id = id, surface = ship.index, copies = copies, vacant = vacant, dy = dy,
      stop = stop, buffer = buffer}
    storage.cell_test_clone_tick = game.tick
    machines[1].destroy()
    machines[2].destroy()
    storage.cell_test_phase = "clone-check"
  elseif stage == "clone-check" then
    -- This hook runs before the mod resolves clones within a tick.
    if storage.production_cells.clones and game.tick < storage.cell_test_clone_tick + 5 then return end
    local clone = storage.cell_test_clone
    local record = storage.production_cells.records[clone.id]
    local a, b = clone.copies[1], clone.copies[2]
    assert(record.surface_index == clone.surface and record.members[a.unit_number] == a
      and record.members[b.unit_number] == b and Cells.missing(record) == 1,
      "A cell must follow machines moved to another surface")
    local vacant = clone.vacant
    local position = assert(record.positions[vacant.unit])
    assert(position.x == vacant.position.x and position.y == vacant.position.y + clone.dy,
      "The vacant slot must follow the live machines' translation")
    local ship = game.surfaces[clone.surface]
    local unrelated = assert(ship.create_entity{name = vacant.name, position = vacant.position, force = "player", raise_built = true})
    assert(not record.members[unrelated.unit_number], "A machine at the old position must stay outside the cell")
    local rebuilt = assert(ship.create_entity{name = vacant.name, position = {position.x, position.y}, force = "player", raise_built = true})
    assert(record.members[rebuilt.unit_number] == rebuilt and Cells.missing(record) == 0,
      "A machine built at the translated position must fill the slot")
    rebuilt.set_recipe("iron-gear-wheel")
    assert(not storage.production_cells.clones, "Resolved clones must be cleared")
    assert(Flow.build(nil, CAPACITY).nodes["recipe/cell-" .. clone.id].context == "cells-clone-test",
      "The All view must place a moved cell on its new surface")
    assert(clone.stop.valid and clone.buffer.valid and clone.stop.surface ~= ship
      and record.stops[-clone.stop.unit_number].detached, "The original station must stay live on the source surface")
    local function check_outlines(shown)
      local rectangles = 0
      for _, object in ipairs(shown.objects) do
        if object.type == "rectangle" then
          assert(object.surface == ship, "Cell outlines must stay on the destination surface")
          rectangles = rectangles + 1
        end
      end
      assert(rectangles == 4 * table_size(record.members), "The detached station or buffer got a cell outline")
    end
    check_outlines(Outlines.show(player, storage.production_cells.records, {clone.id}))
    check_outlines(Outlines.show_draft(player, record, clone.id))
    Outlines.clear(player.index, "map")
    Outlines.clear(player.index, "draft")
    log("CELL CLONE OUTLINES PASS: detached live station omitted from Map and draft")
    log("CELL CLONE PASS: engine clone preserved the translated slot and reattached the correct replacement")
    storage.cell_test_phase = "show-moved"
  elseif stage == "show-moved" then
    -- Show switches the header to the cell's surface, as choosing it from the picker would.
    if player.gui.screen.ssk_main then UI.close(player) end
    if not player.gui.screen.ssk_cells then Cells.open(player) end
    click(player, window(), "ssk_cell", "show")
    local clone = storage.cell_test_clone
    local us = storage.ui[player.index]
    local picker = player.gui.screen.ssk_main.ssk_window_bar.ssk_surface_picker
    assert(us.surface == "cells-clone-test" and picker.selected_index > 1
      and us.surface_names[picker.selected_index] == "cells-clone-test", "Show must select the cell's surface")
    assert(cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.selected_index == 2)
    assert(Flow.ids(clone.surface)[1] == clone.id and #Flow.ids(player.surface.index) == 0)
    storage.cell_test_phase = "capture-moved"
  elseif stage == "capture-moved" then
    screenshot(player, "moved")
    storage.cell_test_phase = "empty-surface"
  elseif stage == "empty-surface" then
    local main = player.gui.screen.ssk_main
    local picker = main.ssk_window_bar.ssk_surface_picker
    picker.selected_index = 1
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = picker}
    local split = cells_tab(player)
    assert(#split.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list.items == 1, "Only All is listed on a surface without cells")
    assert(has_caption(split.ssk_cell_views.ssk_cell_chart, "production-flow.cells-empty-surface"), "Empty surfaces need their own message")
    storage.cell_test_phase = "capture-empty"
  elseif stage == "capture-empty" then
    screenshot(player, "empty-surface")
    storage.cell_test_phase = "help"
  elseif stage == "help" then
    local main = player.gui.screen.ssk_main
    click(player, main, "ssk_ui", "help")
    local general = player.gui.screen.ssk_help.ssk_help_inner.ssk_help_tabs
    assert(general.selected_tab_index == 1, "General help must open on Start here")
    local bar = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_bar
    local buttons = bar.children
    assert(buttons[#buttons - 1] == bar.ssk_cell_create_help and buttons[#buttons] == bar.ssk_cell_new_button,
      "Create help must sit beside the add button")
    assert(bar.ssk_cell_create_help.tooltip[1] == "production-flow.cells-create-help")
    assert(bar.ssk_cell_new_button.tooltip[2][1] == "production-flow.elec-cell-tool-description"
      and bar.ssk_cell_new_button.tooltip[4][1] == "production-flow.cells-tips-link")
    click(player, bar, "ssk_ui", "cell_create_help")
    local tabs = player.gui.screen.ssk_help.ssk_help_inner.ssk_help_tabs
    local topic = tabs.tabs[tabs.selected_tab_index]
    local body = topic.content.children[1]
    assert(topic.tab.caption[1] == "production-flow.cells-tab", "Create help must open the Cells topic")
    assert(body.children[1].caption[1] == "production-flow.help-cells-create",
      "Create and edit must be the first section")
    assert(has_caption(body, "production-flow.cells-tips-link") and has_caption(body, "production-flow.cells-first-drag-tip")
      and has_caption(body, "production-flow.help-cells-create-rail"), "Creation help must explain both rail selection paths")
    assert(has_caption(body, "production-flow.help-cells-split-text"), "Creation help must explain Shift-drag")
    assert(player.opened == main, "Opening help must keep the Cells window active")
    storage.cell_test_phase = "capture-help"
  elseif stage == "capture-help" then
    screenshot(player, "help-cells")
    storage.cell_test_phase = "close-help"
  elseif stage == "close-help" then
    click(player, player.gui.screen.ssk_help, "ssk_ui", "help_close")
    assert(not player.gui.screen.ssk_help and player.opened == player.gui.screen.ssk_main)
    storage.cell_test_phase = "split"
  elseif stage == "split" then
    -- Shift-drag over two separated blocks proposes one subdivision for each.
    if player.gui.screen.ssk_main then UI.close(player) end
    local surface = player.surface
    local tiles = {}
    for x = -30, 30 do for y = 18, 27 do tiles[#tiles + 1] = {name = "grass-1", position = {x, y}} end end
    surface.set_tiles(tiles)
    local function spawn(x, recipe)
      local entity = assert(surface.create_entity{name = "assembling-machine-1", position = {x, 22}, force = "player", raise_built = true})
      entity.set_recipe(recipe)
      return entity
    end
    local block = {spawn(-24, "copper-cable"), spawn(-20, "copper-cable"), spawn(-16, "electronic-circuit"),
      spawn(16, "iron-gear-wheel"), spawn(20, "iron-gear-wheel")}
    storage.cell_test_split = block
    player.teleport({0, 27})
    assert(player.cursor_stack.set_stack{name = Selection.tool})
    script.get_event_handler(defines.events.on_player_alt_selected_area){
      player_index = player.index, item = Selection.tool, surface = surface, entities = block,
      area = {left_top = {x = -28, y = 18}, right_bottom = {x = 24, y = 26}},
    }
    local draft = assert(storage.production_cells.drafts[player.index], "Shift-drag opens a draft")
    local session = assert(draft.session, "Shift-drag starts a draft session")
    assert(session.split_mode == "flow" and #session.staged == 2 and session.active == 0,
      "Two separate processes give two proposals")
    assert(table_size(session.staged[1].members) == 3 and table_size(session.staged[2].members) == 2)
    assert(session.staged[1].members[block[3].unit_number] and session.staged[2].members[block[4].unit_number])
    local drafts = window().ssk_cell_panel.ssk_cell_drafts
    assert(drafts.split.mode.selected_index == 1 and drafts.nav.list.ssk_cell_draft_2, "The editor lists both proposals")
    storage.cell_test_phase = "capture-split"
  elseif stage == "capture-split" then
    local session = storage.production_cells.drafts[player.index].session
    if session.staged[1].translation or session.staged[2].translation then return end
    assert(session.staged[1].name == expected_names["electronic-circuit"]
      and session.staged[2].name == expected_names["iron-gear-wheel"],
      "Proposals take their translated product names")
    screenshot(player, "split-layout")
    storage.cell_test_phase = "split-product"
  elseif stage == "split-product" then
    local mode = window().ssk_cell_panel.ssk_cell_drafts.split.mode
    mode.selected_index = 3
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = mode}
    local session = storage.production_cells.drafts[player.index].session
    assert(session.split_mode == "product" and #session.staged == 2, "Final product grouping regenerates the proposals")
    click(player, window().ssk_cell_panel.ssk_cell_drafts.nav.list, "draft_index", 2)
    assert(storage.production_cells.drafts[player.index] == session.staged[2] and window().ssk_cell_panel.ssk_cell_drafts.actions.discard,
      "A shown subdivision can be discarded")
    storage.cell_test_phase = "capture-split-product"
  elseif stage == "capture-split-product" then
    screenshot(player, "split-subdivision")
    storage.cell_test_phase = "split-discard"
  elseif stage == "split-discard" then
    click(player, window(), "ssk_cell", "draft_discard")
    assert(tostring(window().ssk_cell_panel.ssk_cell_drafts.split.result.caption[2]) == "1")
    storage.cell_test_phase = "capture-split-discard"
  elseif stage == "capture-split-discard" then
    screenshot(player, "split-discard")
    storage.cell_test_phase = "split-restore"
  elseif stage == "split-restore" then
    local mode = window().ssk_cell_panel.ssk_cell_drafts.split.mode
    mode.selected_index = 2
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = mode}
    storage.cell_test_phase = "split-apply"
  elseif stage == "split-apply" then
    click(player, window().ssk_cell_panel.ssk_cell_drafts.nav.list, "draft_index", 0)
    window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = "Split block"
    local first = storage.production_cells.next_id
    click(player, window(), "ssk_cell", "save")
    local records = storage.production_cells.records
    assert(records[first].name == "Split block" and records[first + 1].parent_id == first
      and records[first + 2].parent_id == first, "Apply saves the whole cell and both subdivisions")
    assert(table_size(records[first].members) == 5, "The whole cell keeps every selected machine")
    storage.cell_test_split_first = first
    storage.cell_test_phase = "capture-split-saved"
  elseif stage == "capture-split-saved" then
    assert(window().ssk_cell_panel, "Apply returns to the saved-cells list")
    screenshot(player, "split-saved")
    storage.cell_test_phase = "split-enter"
  elseif stage == "split-enter" then
    -- Inside a cell, the cell itself stays listed under the returns.
    local first = storage.cell_test_split_first
    if player.gui.screen.ssk_cells then Cells.close(player) end
    UI.open(player)
    cells_tab(player)
    -- New cells have no measured history yet, so the bands are checked at full speed.
    storage.ui[player.index].cells.mode = "capacity"
    local function drill(element)
      if element.tags.ssk_ui == "cell_drill" and element.tags.cell_id == first then return element end
      for _, child in ipairs(element.children) do
        local found = drill(child)
        if found then return found end
      end
    end
    local badge = assert(drill(cells_tab(player)), "The split block can be entered")
    script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = badge}
    local state = storage.ui[player.index].cells
    assert(state.scope == first and state.selected == first, "Entering a cell shows it whole")
    local rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    assert(rows.items[1][1] == "production-flow.cells-return-all", "Return stays first")
    assert(rows.items[2][1] == "production-flow.cells-whole-named" and rows.items[2][2] == "Split block",
      "The entered cell is listed under Return")
    assert(rows.selected_index == 2 and state.nav_rows[2].id == first and state.nav_rows[2].whole)
    assert(cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_heading.caption == "Split block")
    storage.cell_test_phase = "capture-split-inside"
  elseif stage == "capture-split-inside" then
    screenshot(player, "split-inside-whole")
    storage.cell_test_phase = "split-step"
  elseif stage == "split-step" then
    local first = storage.cell_test_split_first
    local state = storage.ui[player.index].cells
    local index
    for i, row in ipairs(state.nav_rows) do if row.id == first + 1 and not row.whole then index = i end end
    local rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    rows.selected_index = assert(index, "Subdivision row")
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = rows}
    assert(state.selected == first + 1 and state.scope == first, "A subdivision opens inside its parent")
    rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    assert(rows.items[2][1] == "production-flow.cells-whole-named" and rows.selected_index == index)
    storage.cell_test_phase = "capture-split-step"
  elseif stage == "capture-split-step" then
    screenshot(player, "split-inside-step")
    storage.cell_test_phase = "split-whole-again"
  elseif stage == "split-whole-again" then
    local first = storage.cell_test_split_first
    local state = storage.ui[player.index].cells
    local rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    rows.selected_index = 2
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = rows}
    assert(state.selected == first and state.scope == first and #state.path == 1, "The whole cell is one click away")
    assert(cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_heading.caption == "Split block")
    assert(find(cells_tab(player).ssk_cell_views.ssk_cell_chart, "key", "recipe/cell-" .. (first + 2)),
      "The whole cell shows its subdivision bands again")
    storage.cell_test_phase = "capture-split-whole-again"
  elseif stage == "capture-split-whole-again" then
    screenshot(player, "split-inside-whole-again")
    storage.cell_test_phase = "split-chart-open"
  elseif stage == "split-chart-open" then
    -- A subdivision's name in the chart opens it; the heading trail leads back up.
    local first = storage.cell_test_split_first
    local state = storage.ui[player.index].cells
    local chart = cells_tab(player).ssk_cell_views.ssk_cell_chart
    local function tagged(element, ui, id)
      if element.tags.ssk_ui == ui and element.tags.cell_id == id then return element end
      for _, child in ipairs(element.children) do
        local found = tagged(child, ui, id)
        if found then return found end
      end
    end
    local name = assert(tagged(chart, "cell_open", first + 1), "Subdivision names in the chart are clickable")
    assert(name.style.name == "clickable_label")
    -- The chart fills its plot: no strip is left on the right without a scrollbar.
    local pane = chart.ssk_cell_body.ssk_cell_plot.ssk_sp
    assert(pane.vertical_scroll_policy == "auto", "The cell chart reserves no scrollbar space")
    assert(pane.ssk_canvas.style.minimal_width == pane.style.maximal_width,
      "The chart canvas spans the plot: " .. pane.ssk_canvas.style.minimal_width .. " of " .. pane.style.maximal_width)
    script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = name}
    assert(state.selected == first + 1 and state.scope == first and #state.path == 1, "The chart name opens the subdivision")
    chart = cells_tab(player).ssk_cell_views.ssk_cell_chart
    local title = chart.ssk_cell_toolbar.ssk_cell_title
    local trail = title.ssk_cell_trail
    assert(trail.visible and #trail.children == 4, "The trail lists All cells and the parent")
    assert(trail.children[1].caption[1] == "production-flow.cells-all-cells" and trail.children[1].tags.cell_id == 0)
    assert(trail.children[3].caption == "Split block" and trail.children[3].tags.cell_id == first)
    assert(title.ssk_cell_heading.caption ~= "Split block", "The heading names the opened subdivision")
    storage.cell_test_phase = "capture-split-chart-open"
  elseif stage == "capture-split-chart-open" then
    screenshot(player, "split-chart-open")
    storage.cell_test_phase = "split-trail-parent"
  elseif stage == "split-trail-parent" then
    local first = storage.cell_test_split_first
    local state = storage.ui[player.index].cells
    local trail = cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_trail
    script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = trail.children[3]}
    assert(state.selected == first and state.scope == first, "The trail's parent shows it whole")
    trail = cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_trail
    assert(#trail.children == 2 and trail.children[1].tags.cell_id == 0, "A top-level cell's trail is All cells")
    script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = trail.children[1]}
    assert(#state.path == 0 and state.scope == nil and state.selected == nil, "All cells leaves every cell")
    assert(not cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_trail.visible)
    storage.cell_test_phase = "capture-split-trail-all"
  elseif stage == "capture-split-trail-all" then
    screenshot(player, "split-trail-all")
    storage.cell_test_phase = "split-chart-enter"
  elseif stage == "split-chart-enter" then
    -- From All, a cell with subdivisions is entered from its chart name.
    local first = storage.cell_test_split_first
    local state = storage.ui[player.index].cells
    local name = assert(find(cells_tab(player).ssk_cell_views.ssk_cell_chart, "ssk_ui", "cell_open"), "Top-level chart name")
    assert(name.tags.cell_id == first, "All charts the top-level cell")
    script.get_event_handler(defines.events.on_gui_click){player_index = player.index, element = name}
    assert(state.scope == first and state.selected == first and #state.path == 1, "The chart name enters the cell whole")
    UI.close(player)
    log("CELL NESTED NAVIGATION NATIVE PASS: entered cell listed under Return, subdivision, whole cell again, chart names open cells, heading trail returns")
    storage.cell_test_phase = "split-cleanup"
  elseif stage == "split-cleanup" then
    -- Later phases expect no cells on this surface.
    local first = storage.cell_test_split_first
    for id = first, first + 2 do
      storage.production_cells.records[id] = nil
      Sampler.purge_cell(id)
    end
    Cells.reindex()
    Cells.cancel(player)
    for _, entity in ipairs(storage.cell_test_split) do entity.destroy() end
    player.teleport({0, 3})
    log("CELL SPLIT NATIVE PASS: Shift-drag process-step and final-product proposals, translated names, discard control and Apply")
    storage.cell_test_phase = "refinery-editor"
  elseif stage == "refinery-editor" then
    edit_refinery(player, UI)
    storage.cell_test_phase = "capture-refinery-editor"
  elseif stage == "capture-refinery-editor" then
    screenshot(player, "refinery-editor")
    storage.cell_test_phase = "refinery-inside"
  elseif stage == "refinery-inside" then
    click(player, window(), "ssk_cell", "save")
    local id = storage.cell_test_refinery
    local graph = Flow.build(id, CAPACITY)
    local recipe = "recipe/advanced-oil-processing"
    assert(graph.links["fluid/crude-oil>" .. recipe].rate == 100)
    assert(graph.links["fluid/water>" .. recipe].rate == 50)
    assert(graph.links["fluid/heavy-oil>recipe/heavy-oil-cracking"].rate == 20)
    assert(graph.links["fluid/heavy-oil>fluid/heavy-oil#cell-output"].rate == 5)
    for material, rate in pairs(REFINERY_OUTPUTS) do
      local key = "fluid/" .. material
      local node = graph.nodes[material == "heavy-oil" and key .. "#cell-output" or key]
      assert(node.cell_output and math.abs(node.prod - rate) < 1e-7)
    end
    UI.open(player)
    assert(find(cells_tab(player).ssk_cell_views.ssk_cell_chart, "key", recipe))
    storage.cell_test_phase = "capture-refinery-inside"
  elseif stage == "capture-refinery-inside" then
    screenshot(player, "refinery-inside")
    storage.cell_test_phase = "refinery-overview"
  elseif stage == "refinery-overview" then
    local rows = cells_tab(player).ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
    rows.selected_index = 1
    script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index = player.index, element = rows}
    storage.cell_test_overview_started = game.tick
    storage.cell_test_phase = "wait-refinery-overview"
  elseif stage == "wait-refinery-overview" then
    assert(game.tick - storage.cell_test_overview_started <= 180, "Refinery overview did not finish drawing")
    local jobs = storage.cell_overviews and storage.cell_overviews.jobs
    local render = storage.sk_render and storage.sk_render[player.index .. ":cells"]
    if (jobs and jobs[player.index]) or Sankey.draw_pending(player.index) or not (render and render.ribbons) then return end
    storage.cell_test_overview_started = nil
    check_refinery_overview(player, storage.production_cells.records[storage.cell_test_refinery])
    storage.cell_test_phase = "capture-refinery-overview"
  elseif stage == "capture-refinery-overview" then
    screenshot(player, "refinery-overview")
    storage.cell_test_phase = "ratio"
  elseif stage == "ratio" then
    show_ratio(player, UI)
    storage.cell_test_phase = "capture-ratio"
  elseif stage == "capture-ratio" then
    screenshot(player, "capacity-ratio")
    storage.cell_test_phase = "ratio-refresh"
  elseif stage == "ratio-refresh" then
    local state = storage.ui[player.index].cells
    local ratio = Flow.build(state.selected, CAPACITY).ratio
    local cable = ratio.limiting
    assert(cable.key == "item/copper-cable" and cable.change == 4)
    cable.entity, cable.per_machine = "assembling-machine-3", 1.234
    local body = cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_body
    local panel = body.ssk_cell_ratio
    local scroll = panel.ssk_cell_ratio_scroll
    CellsUI.render_ratio(body, ratio, panel.style.maximal_width, panel.style.maximal_height, state)
    local grid = scroll.ssk_cell_ratio_content.ssk_cell_ratio_lines
    local change = grid.children[10]
    assert(change.caption:find("assembling-machine-3", 1, true) and change.tooltip[5] == "1.234")
    assert(scroll.valid and panel.ssk_cell_ratio_scroll == scroll)
    storage.cell_test_phase = "capture-ratio-refresh"
  elseif stage == "capture-ratio-refresh" then
    screenshot(player, "ratio-refresh")
    storage.cell_test_phase = "ratio-help"
  elseif stage == "ratio-help" then
    local main = player.gui.screen.ssk_main
    assert(not main.ssk_window_bar.ssk_period_picker.enabled)
    assert(storage.ui[player.index].cells.chart.render_zoom == 0.8, "The wider chart fits this cell at 80%")
    local body = cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_body
    click(player, body.ssk_cell_ratio, "ssk_ui", "cell_create_help")
    local tabs = player.gui.screen.ssk_help.ssk_help_inner.ssk_help_tabs
    assert(tabs.tabs[tabs.selected_tab_index].content.children[1].children[1].caption[1] == "production-flow.help-cells-ratio")
    storage.cell_test_phase = "capture-ratio-help"
  elseif stage == "capture-ratio-help" then
    screenshot(player, "ratio-help")
    storage.cell_test_phase = "close-ratio-help"
  elseif stage == "close-ratio-help" then
    click(player, player.gui.screen.ssk_help, "ssk_ui", "help_close")
    storage.cell_test_phase = script.active_mods["space-age"] and "bioflux" or "recipe-returns"
  elseif stage == "bioflux" then
    show_bioflux_fuel(player, UI)
    storage.cell_test_phase = "capture-bioflux"
  elseif stage == "capture-bioflux" then
    screenshot(player, "bioflux-fuel")
    storage.cell_test_phase = "enable-bioflux-markers"
  elseif stage == "enable-bioflux-markers" then
    player.mod_settings["ssk-return-direction-markers"] = { value = true }
    script.get_event_handler(defines.events.on_runtime_mod_setting_changed) {
      player_index = player.index, setting = "ssk-return-direction-markers",
    }
    local chart = cells_flow_canvas(player)
    assert(find(chart, "ssk_return_direction", "left"), "The setting refreshes the Bioflux chart with leftward markers")
    assert(not find(chart, "ssk_return_direction", "right"))
    storage.cell_test_phase = "capture-bioflux-markers"
  elseif stage == "capture-bioflux-markers" then
    screenshot(player, "bioflux-fuel-markers")
    storage.cell_test_phase = "open-bioflux-editor"
  elseif stage == "open-bioflux-editor" then
    click(player, cells_tab(player), "ssk_ui", "cell_edit")
    local items = ports(player, "outputs").slots.scroll.materials.children
    assert(items[1].sprite == "item/bioflux" and items[1].toggled)
    assert(items[#items - 1].sprite == "item/nutrients" and not items[#items - 1].toggled)
    assert(items[#items].tags.ssk_cell == "port_add")
    storage.cell_test_phase = "capture-bioflux-editor"
  elseif stage == "capture-bioflux-editor" then
    screenshot(player, "bioflux-editor")
    storage.cell_test_phase = "add-bioflux-fuel-input"
  elseif stage == "add-bioflux-fuel-input" then
    add_port(player, "inputs", "item/nutrients")
    local items = ports(player, "inputs").slots.scroll.materials.children
    assert(items[1].sprite == "item/nutrients" and items[1].toggled, "A selected fuel input ranks first")
    storage.cell_test_phase = "capture-bioflux-inputs"
  elseif stage == "capture-bioflux-inputs" then
    screenshot(player, "bioflux-inputs")
    storage.cell_test_phase = "recipe-returns"
  elseif stage == "recipe-returns" then
    player.mod_settings["ssk-return-direction-markers"] = { value = false }
    local canvas = show_recipe_returns(player, UI)
    assert(not find(canvas, "ssk_return_direction", "left"))
    storage.cell_test_phase = "capture-recipe-returns"
  elseif stage == "capture-recipe-returns" then
    screenshot(player, "recipe-returns")
    storage.cell_test_phase = "enable-recipe-markers"
  elseif stage == "enable-recipe-markers" then
    player.mod_settings["ssk-return-direction-markers"] = { value = true }
    local canvas = show_recipe_returns(player, UI)
    assert(find(canvas, "ssk_return_direction", "left"), "The barrel return shows the marker")
    assert(not find(canvas, "ssk_return_direction", "right"))
    storage.cell_test_phase = "capture-recipe-markers"
  elseif stage == "capture-recipe-markers" then
    screenshot(player, "recipe-returns-markers")
    storage.cell_test_phase = "open-dense-chart"
  elseif stage == "open-dense-chart" then
    local ui_state = storage.ui[player.index]
    -- All keeps the full-width chart (no ratio list) for the synthetic graph.
    ui_state.tab_id, ui_state.cells.view, ui_state.cells.selected = "cells", nil, nil
    UI.open(player)
    CellsUI.cancel_overview(player.index)
    local chart = cells_tab(player).ssk_cell_views.ssk_cell_chart
    chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_heading.caption = "Synthetic dense Flow"
    local plot = chart.ssk_cell_body.ssk_cell_plot
    local state = storage.ui[player.index].cells.chart
    state.chart_fit, state.show_labels, state.split_raw = true, false, false
    Sankey.fill(player, plot, state, 1260, 730, true, false, dense_chart())
    local notice = assert(plot.ssk_size_notice)
    assert(notice.visible and notice.caption[1] == "production-flow.sankey-size-limited")
    assert(tonumber(notice.tooltip[2]) == 150 and tonumber(notice.tooltip[3]) == 296,
      "Native graph should retain both feed nodes and their links: " .. serpent.line(notice.tooltip))
    local first = plot.ssk_sp.ssk_canvas.children[1]
    Sankey.fill(player, plot, state, 1260, 730, false, true, dense_chart())
    assert(first.valid, "Automatic refresh must leave the oversized chart intact")
    storage.cell_test_phase = "capture-dense-chart"
  elseif stage == "capture-dense-chart" then
    screenshot(player, "budget-limited")
    storage.cell_test_phase = "dense-bypass"
  elseif stage == "dense-bypass" then
    settings.global["ssk-bypass-sankey-size-limit"] = { value = true }
    local plot = cells_tab(player).ssk_cell_views.ssk_cell_chart.ssk_cell_body.ssk_cell_plot
    local state = storage.ui[player.index].cells.chart
    Sankey.fill(player, plot, state, 1260, 730, false, false, dense_chart())
    assert(plot.ssk_size_notice.caption[1] == "production-flow.sankey-size-unlimited")
    assert(tonumber(plot.ssk_size_notice.tooltip[2]) == 154 and tonumber(plot.ssk_size_notice.tooltip[3]) == 304)
    settings.global["ssk-bypass-sankey-size-limit"] = { value = false }
    storage.cell_test_phase = "capture-dense-bypass"
  elseif stage == "capture-dense-bypass" then
    screenshot(player, "budget-bypassed")
    log("CHART BUDGET NATIVE PASS")
    storage.cell_test_phase = "finish"
  elseif stage == "finish" then
    tick_train_rates(player, UI)
  elseif stage == "team-start" then
    local surface = player.surface
    storage.team_machines = {}
    for i, spec in ipairs({{"copper-cable", "copper-plate"}, {"iron-gear-wheel", "iron-plate"}}) do
      local force = game.create_force("cells-test-team-" .. i)
      local loc = assert(surface.find_non_colliding_position("assembling-machine-1", {i * 10, 23}, 64, 1))
      local machine = assert(surface.create_entity{name = "assembling-machine-1", position = loc, force = force, raise_built = true})
      machine.set_recipe(spec[1])
      storage.team_machines[i] = machine
      local chest_loc = assert(surface.find_non_colliding_position("steel-chest", loc, 16, 1))
      local chest = assert(surface.create_entity{name = "steel-chest", position = chest_loc, force = force, raise_built = true})
      assert(chest.insert{name = spec[2], count = 10 * i} == 10 * i)
    end
    player.force = storage.team_machines[1].force
    storage.cell_test_phase = "team-a"
  elseif stage == "team-a" then
    exercise_team(player, UI, 1)
    storage.cell_test_phase = "capture-team-a"
  elseif stage == "capture-team-a" then
    screenshot(player, "team-a")
    storage.cell_test_phase = "switch-team-b"
  elseif stage == "switch-team-b" then
    player.force = storage.team_machines[2].force
    storage.cell_test_phase = "team-b"
  elseif stage == "team-b" then
    exercise_team(player, UI, 2)
    storage.cell_test_phase = "capture-team-b"
  elseif stage == "capture-team-b" then
    screenshot(player, "team-b")
    storage.cell_test_phase = "team-stock"
  elseif stage == "team-stock" then
    for _, machine in ipairs(storage.team_machines) do
      if not Scope.run(machine.force, Sampler.stock_known, player.surface.index) then return end
    end
    for i, machine in ipairs(storage.team_machines) do
      local stock = Scope.run(machine.force, Sampler.stock, player.surface.index)
      local own = i == 1 and "item/copper-plate" or "item/iron-plate"
      local other = i == 1 and "item/iron-plate" or "item/copper-plate"
      assert(stock[own].count == 10 * i and not stock[other], "Teams must have independent chest totals")
    end
    assert(not game.forces.spectator)
    player.set_controller{type = defines.controllers.spectator}
    storage.cell_test_phase = "native-spectator"
  elseif stage == "native-spectator" then
    assert(player.force == storage.team_machines[2].force)
    UI.open(player)
    cells_tab(player)
    watch_team(player, 1)
    screenshot(player, "native-spectator")
    storage.cell_test_phase = "native-spectator-exit"
  elseif stage == "native-spectator-exit" then
    player.set_controller{type = defines.controllers.god}
    assert(Scope.view(player) == player.force)
    storage.cell_test_phase = "native-spectator-revoked"
  elseif stage == "native-spectator-revoked" then
    assert(not player.gui.screen.ssk_main.ssk_window_bar.ssk_force_picker, "Controller change must remove the picker")
    player.set_controller{type = defines.controllers.spectator}
    storage.cell_test_phase = "create-observer-force"
  elseif stage == "create-observer-force" then
    assert(player.gui.screen.ssk_main.ssk_window_bar.ssk_force_picker)
    game.create_force("spectator")
    storage.cell_test_phase = "scenario-observer-policy"
  elseif stage == "scenario-observer-policy" then
    assert(not Scope.spectator(player) and not player.gui.screen.ssk_main.ssk_window_bar.ssk_force_picker)
    player.set_controller{type = defines.controllers.god}
    player.force = game.forces.spectator
    storage.cell_test_phase = "spectator-a"
  elseif stage == "spectator-a" then
    UI.open(player)
    cells_tab(player)
    watch_team(player, 1)
    storage.cell_test_phase = "spectator-a-shot"
  elseif stage == "spectator-a-shot" then
    screenshot(player, "spectator-a")
    storage.cell_test_phase = "spectator-b"
  elseif stage == "spectator-b" then
    watch_team(player, 2)
    UI.refresh(player, true)
    assert(Scope.view(player) == storage.team_machines[2].force)
    storage.cell_test_phase = "spectator-b-shot"
  elseif stage == "spectator-b-shot" then
    screenshot(player, "spectator-b")
    storage.cell_test_phase = "observer-help"
  elseif stage == "observer-help" then
    click(player, player.gui.screen.ssk_main, "ssk_ui", "help")
    local tabs = player.gui.screen.ssk_help.ssk_help_inner.ssk_help_tabs
    local page = tabs.tabs[tabs.selected_tab_index].content
    assert(has_caption(page, "production-flow.help-observer-question") and has_caption(page, "production-flow.help-observer-access")
      and has_caption(page, "production-flow.help-observer-choose"))
    storage.cell_test_phase = "capture-observer-help"
  elseif stage == "capture-observer-help" then
    screenshot(player, "observer-help")
    log("SPECTATOR HELP PASS")
    storage.cell_test_phase = "spectator-exit"
  elseif stage == "spectator-exit" then
    player.force = storage.team_machines[1].force
    storage.cell_test_phase = "team-return"
  elseif stage == "team-return" then
    UI.open(player)
    assert(Scope.view(player) == player.force and not player.gui.screen.ssk_main.ssk_window_bar.ssk_force_picker)
    log("SPECTATOR FORCE PICKER PASS")
    local source = player.force
    assert(Scope.team(source).production_cells.records[1].name == "Copper team")
    storage.team_source_index = source.index
    player.force = game.forces.spectator
    storage.cell_test_phase = "observe-merge"
  elseif stage == "observe-merge" then
    UI.open(player)
    cells_tab(player)
    watch_team(player, 1)
    game.merge_forces(storage.team_machines[1].force, storage.team_machines[2].force)
    storage.cell_test_phase = "team-merged"
  elseif stage == "team-merged" then
    if game.forces["cells-test-team-1"] then return end
    assert(player.force == game.forces.spectator and Scope.view(player) == storage.team_machines[2].force)
    local records = Scope.team(Scope.view(player)).production_cells.records
    assert(not storage.force_production[storage.team_source_index])
    assert(records[1].name == "Gear team" and records[2].name == "Copper team")
    log("TEAM CELLS NATIVE PASS")
    storage.cell_test_phase = "done"
    log("PRODUCTION CELLS NATIVE PASS")
  end
end

return T
