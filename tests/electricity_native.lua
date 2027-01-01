-- Private native fixture. Dispatches registered handlers with native GUI and entities.
local Test = {}
local Selection = require("shared.cell_selection")
local Balance = require("scripts.balance")
local CellFlow = require("scripts.cell_flow")

local function find(element, matches)
  if not (element and element.valid and element.visible) then return end
  if matches(element) then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, matches)
    if found then return found end
  end
end

local function event(player, name, element)
  assert(element and element.valid, "Missing GUI element for " .. name)
  script.get_event_handler(defines.events[name]){player_index = player.index, element = element}
end

local function click(player, root, tag, value, id)
  local element = find(root, function(el)
    return el.tags[tag] == value and (not id or el.tags.id == id)
  end)
  assert(element, "Missing " .. value .. (id and " for " .. id or ""))
  event(player, "on_gui_click", element)
end

local function switch_right(player, root, name)
  local element = assert(find(root, function(el) return el.name == name end), "Missing " .. name)
  element.switch_state = "right"
  event(player, "on_gui_switch_state_changed", element)
end

local function select_tab(player, tabs, ids, wanted)
  for index, id in ipairs(ids) do
    if id == wanted then
      if tabs.selected_tab_index ~= index then
        tabs.selected_tab_index = index
        event(player, "on_gui_selected_tab_changed", tabs)
      end
      return
    end
  end
  error("Missing tab " .. wanted)
end

local function main_tab(player, id)
  local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
  select_tab(player, tabs, tabs.tags.ssk_tab_ids, id)
  return assert(player.gui.screen.ssk_main.ssk_inner.ssk_tabs["content_" .. id])
end

local function cells_tab(player, view)
  local root = main_tab(player, "cells").ssk_cell_split
  local views = root.ssk_cell_views
  select_tab(player, views, views.tags.view_ids, view)
  return main_tab(player, "cells").ssk_cell_split
end

local function select_cell(player, UI, id, view)
  UI.open(player)
  local root = cells_tab(player, "flow")
  local rows = root.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
  local state = storage.ui[player.index].cells
  for index, row in ipairs(state.nav_rows) do
    if row.id == id and not row.ancestor then
      rows.selected_index = index
      event(player, "on_gui_selection_state_changed", rows)
      assert(state.selected == id)
      return cells_tab(player, view)
    end
  end
  error("Missing saved cell " .. id)
end

local function draft_cell(player, entities, name)
  click(player, main_tab(player, "cells"), "ssk_ui", "cell_new")
  assert(player.cursor_stack.valid_for_read and player.cursor_stack.name == Selection.tool)
  script.get_event_handler(defines.events.on_player_selected_area){
    player_index = player.index, item = Selection.tool, surface = player.surface, entities = entities,
  }
  local editor = assert(player.gui.screen.ssk_cells, "The cell selection did not open the editor")
  local field = editor.ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name
  field.text = name
  return assert(storage.production_cells.drafts[player.index])
end

local function save_cell(player, name)
  click(player, player.gui.screen.ssk_cells, "ssk_cell", "save")
  for id, record in pairs(storage.production_cells.records) do
    if record.name == name then return id, record end
  end
  error("Failed to save " .. name)
end

local function capture(player, name)
  game.take_screenshot{player = player, path = "electricity/" .. name .. ".png",
    resolution = {1920, 1080}, show_gui = true, force_render = true}
  log("ELECTRICITY NATIVE captured " .. name)
end

local function level_area(surface, left, top, right, bottom)
  for _, entity in ipairs(surface.find_entities_filtered{
    area = {{left, top}, {right, bottom}}, type = {"tree", "simple-entity", "cliff"},
  }) do
    entity.destroy()
  end
  local tiles = {}
  for x = left, right - 1 do
    for y = top, bottom - 1 do tiles[#tiles + 1] = {name = "refined-concrete", position = {x, y}} end
  end
  surface.set_tiles(tiles)
end

local function spawn(player, name, x, y)
  return assert(player.surface.create_entity{name = name, position = {x, y}, force = player.force,
    raise_built = true}, "Failed to place " .. name)
end

local function feed_assembler(assembler)
  assembler.set_recipe("iron-gear-wheel")
  assert(assembler.get_recipe().name == "iron-gear-wheel")
  assert(assembler.insert{name = "iron-plate", count = 100} > 0)
end

local function build(player)
  local surface = player.surface
  if not player.character then
    player.set_controller{type = defines.controllers.god}
    assert(player.create_character())
  end
  assert(player.teleport({0, -12}))
  surface.request_to_generate_chunks({0, 0}, 1)
  surface.force_generate_chunk_requests()
  level_area(surface, -14, -10, 14, 11)
  local fixture = {
    reactor = spawn(player, "nuclear-reactor", -7.5, 4.5),
    pipe = spawn(player, "heat-pipe", -4.5, 4.5),
    exchanger = spawn(player, "heat-exchanger", -1.5, 3),
    tank = spawn(player, "storage-tank", -1.5, -3.5),
    turbine = spawn(player, "steam-turbine", 4.5, -1.5),
    accumulator = spawn(player, "accumulator", 7, 2),
    pole = spawn(player, "substation", 5, 3),
    idle_pole = spawn(player, "small-electric-pole", -13.5, -8.5),
    assembler = spawn(player, "assembling-machine-1", 4.5, 6.5),
  }
  fixture.reactor.temperature, fixture.pipe.temperature, fixture.exchanger.temperature = 650, 625, 600
  assert(fixture.tank.insert_fluid{name = "steam", amount = 20000, temperature = 500} > 0)
  assert(fixture.turbine.insert_fluid{name = "steam", amount = 200, temperature = 500} > 0)
  fixture.accumulator.energy = fixture.accumulator.electric_buffer_size / 3
  player.force.recipes["iron-gear-wheel"].enabled = true
  feed_assembler(fixture.assembler)
  return fixture
end

local function build_matrix(player, fixture)
  local surface = player.surface
  level_area(surface, -30, -24, 31, 31)
  surface.daytime, surface.freeze_daytime = 0, true
  -- This substation is beyond the healthy grid's wire reach. Daylight alone
  -- supplies the new grid, and the radars keep drawing after recipes finish.
  local pole = spawn(player, "substation", 23, -15)
  -- Both original grids extend beyond the hybrid footprint. Keep them
  -- external even though the cell includes equipment on both grids.
  spawn(player, "substation", 30, -23)
  spawn(player, "substation", 6, 19)
  spawn(player, "substation", 6, 30)
  local solar = spawn(player, "solar-panel", 17.5, -20.5)
  local assembler_two = spawn(player, "assembling-machine-2", 17.5, -10.5)
  local assembler_three = spawn(player, "assembling-machine-3", 17.5, -15.5)
  local furnace = spawn(player, "electric-furnace", 22.5, -10.5)
  feed_assembler(assembler_two)
  feed_assembler(assembler_three)
  assert(furnace.insert{name = "iron-ore", count = 100} > 0)
  for _, position in ipairs({{22.5, -20.5}, {27.5, -20.5}, {27.5, -15.5}, {27.5, -10.5}}) do
    spawn(player, "radar", position[1], position[2])
  end
  local steam_engine = spawn(player, "steam-engine", 24.5, -6)

  local equipment = {fixture.assembler, fixture.reactor, fixture.pipe, fixture.exchanger,
    fixture.tank, fixture.turbine, fixture.accumulator, solar, assembler_two, assembler_three, furnace}
  -- Extra distinct equipment makes the Power cards exceed the available height.
  for _, spec in ipairs({
    {"steam-engine", 12.5, 9}, {"boiler", 10, 16},
    {"chemical-plant", 4.5, 16.5}, {"centrifuge", -0.5, 16.5}, {"oil-refinery", -7.5, 16.5},
    {"foundry", -15.5, 16.5}, {"electromagnetic-plant", -23.5, 16.5}, {"cryogenic-plant", 17.5, 16.5},
    {"crusher", 23.5, 16.5}, {"recycler", 28.5, 16.5}, {"rocket-silo", -20.5, 26.5},
    {"fusion-reactor", -7.5, 26.5}, {"fusion-generator", 1.5, 26.5},
  }) do
    equipment[#equipment + 1] = spawn(player, spec[1], spec[2], spec[3])
  end
  return {pole = pole, solar = solar, steam_engine = steam_engine, equipment = equipment, start = game.tick}
end

local function near(actual, expected, label)
  assert(type(actual) == "number" and math.abs(actual - expected) <= math.max(1e-5, expected * 1e-6),
    label .. ": expected " .. expected .. ", got " .. tostring(actual))
end

local function check_metrics(Electricity, fixture, plant, ordinary)
  local metrics, load = Electricity.cell(plant), Electricity.cell(ordinary)
  local steam = assert(fixture.tank.get_fluid(1))
  assert(steam.name == "steam" and steam.temperature == 500 and steam.amount > 0)
  local prototype = prototypes.fluid.steam
  near(metrics.steam_j, steam.amount * prototype.heat_capacity * (steam.temperature - prototype.default_temperature),
    "Steam energy")
  local heat, threshold = 0, fixture.exchanger.prototype.heat_energy_source_prototype.min_working_temperature
  for _, entity in ipairs({fixture.reactor, fixture.pipe, fixture.exchanger}) do
    assert(entity.temperature > 500, entity.name .. " must be above 500 C")
    local buffer = entity.prototype.heat_buffer_prototype or entity.prototype.heat_energy_source_prototype
    heat = heat + (entity.temperature - threshold) * buffer.specific_heat
  end
  near(metrics.heat_j, heat, "Heat above the exchanger threshold")
  assert(metrics.generator_count == 1 and metrics.consumer_count == 0 and metrics.draw_w == 0)
  near(metrics.capacity_w, fixture.turbine.prototype.get_max_energy_production(fixture.turbine.quality) * 60,
    "Turbine capacity")
  assert(metrics.capacity_w > 0 and fixture.turbine.energy_generated_last_tick > 0)
  near(metrics.generated_w, fixture.turbine.energy_generated_last_tick * 60, "Native turbine generation")
  assert(metrics.stored_j > 0 and metrics.storage_capacity_j > 0)
  near(metrics.stored_j, fixture.accumulator.energy, "Accumulator charge")
  near(metrics.storage_capacity_j, fixture.accumulator.electric_buffer_size, "Accumulator capacity")
  assert(load.generator_count == 0 and load.consumer_count == 1 and load.draw_w > 0)
  assert(load.capacity_w == 0 and load.stored_j == 0 and load.storage_capacity_j == 0
    and load.steam_j == 0 and load.heat_j == 0)
  assert(not metrics.partial and not load.partial, "The vanilla entities should provide complete metrics")
  log("ELECTRICITY NATIVE metrics " .. serpent.line{plant = metrics, ordinary = load})
end

local function balance_list(balance)
  local split = assert(balance.ssk_balance_split)
  assert(split.visible, "The regular Balance split must stay visible")
  return split.ssk_balance_table.ssk_bal_root.ssk_bal_list
end

local function named(root, name)
  return find(root, function(el) return el.name == name end)
end

local function contains(value, expected)
  if type(value) ~= "table" then return false end
  if value[1] == "production-flow." .. expected[1] and value[2] == expected[2]
    and value[3] == expected[3] then return true end
  for _, part in ipairs(value) do
    if contains(part, expected) then return true end
  end
  return false
end

local function grid_button(balance, action, id, optional)
  local items = balance_list(balance).ssk_bal_items
  local name = action == "inspect" and "ssk_bal_inspect" or "ssk_bal_fav"
  local matches = 0
  local button
  find(items, function(el)
    if el.name == name and el.tags.ssk_electricity == action and el.tags.id == id then
      matches, button = matches + 1, el
    end
  end)
  assert(matches <= 1, "Duplicate grid row " .. id)
  assert(button or optional, "Missing grid " .. action .. " for " .. id)
  return button
end

local function grid_name(balance, id)
  return assert(find(balance_list(balance).ssk_bal_items, function(el)
    return el.type == "label" and el.tags.ssk_electricity == "inspect" and el.tags.id == id
  end), "Missing grid name for " .. id)
end

local function balance_option(player, balance, option, index)
  local picker = assert(find(balance, function(el) return el.tags.ssk_ui == option end), "Missing " .. option)
  picker.selected_index = index
  event(player, "on_gui_selection_state_changed", picker)
end

local function electricity_group(player, balance, prefix)
  local ids = storage.ui[player.index][(prefix or "bal_") .. "group_ids"]
  for index, group in pairs(ids or {}) do
    if group == "production-flow-electricity" then
      balance_option(player, balance, "bal_group", index)
      return
    end
  end
  error("Electricity must appear in the Group picker")
end

local function material_entry(items)
  return assert(find(items, function(el) return el.tags.ssk_ui == "bal_material" end), "Missing ordinary material rows")
end

local function balance_inspector(balance)
  return balance.ssk_balance_split.ssk_balance_focus
end

local function connected_subnets(entity, network_subnets)
  local ids, connected = {}, false
  for _, subnet in ipairs(entity.electric_networks or {}) do
    if subnet.valid then
      ids[#ids + 1] = subnet.id
      if network_subnets[subnet.id] then connected = true end
    end
  end
  return connected, ids
end

local function network_view(player, UI, Electricity, ElectricityBalance, fixture)
  UI.open(player)
  local balance = main_tab(player, "balance")
  assert(not named(balance, "ssk_balance_view") and not named(balance, "ssk_electricity_scope"))
  assert(not named(balance, "ssk_electricity_row"), "Electricity must use grid rows inside the Balance scroller")
  local sub = assert(fixture.pole.electric_network, "The fixture pole must have an electric subnetwork")
  local network = assert(sub.parent_network, "The fixture pole must have a parent electric network")
  local flow = assert(network.flow_last_tick, "The fixture grid must have live network readings")
  local network_subnets = {}
  for _, member in ipairs(network.sub_networks) do
    if member.valid then network_subnets[member.id] = true end
  end
  local turbine_connected, turbine_subnets = connected_subnets(fixture.turbine, network_subnets)
  local assembler_connected, assembler_subnets = connected_subnets(fixture.assembler, network_subnets)
  local requested = flow.primary_demand + flow.secondary_demand
  local delivered = flow.primary_demand * flow.primary_demand_usage + flow.secondary_demand * flow.secondary_demand_usage
  local generated = flow.primary_output * flow.primary_output_usage
    + flow.secondary_output * flow.secondary_output_usage + flow.solar_output * flow.solar_output_usage
  local turbine_generated = fixture.turbine.energy_generated_last_tick
  local stats = network.statistics
  local readings = serpent.line{pole_subnet = sub.id, grid_subnets = network_subnets, turbine_subnets = turbine_subnets,
    assembler_subnets = assembler_subnets, requested_j_per_tick = requested, delivered_j_per_tick = delivered,
    generated_j_per_tick = generated, turbine_j_per_tick = turbine_generated,
    turbine_output_count = stats and stats.output_counts["steam-turbine"],
    assembler_input_count = stats and stats.input_counts["assembling-machine-1"]}
  log("ELECTRICITY NATIVE grid diagnostics " .. readings)
  assert(turbine_connected and assembler_connected, "Turbine and assembler must share the fixture grid: " .. readings)
  assert(generated > 0 and turbine_generated and turbine_generated > 0,
    "The turbine and the network must report live generation: " .. readings)
  assert(requested > 0 and delivered > 0, "The real grid must have nonzero demand and delivery: " .. readings)
  local rows, by_subnet = ElectricityBalance.networks(player.surface, player.force)
  local row = assert(by_subnet[sub.id], "The fixture grid must be listed: " .. readings)
  local idle_sub = assert(fixture.idle_pole.electric_network, "Missing idle subnetwork")
  local idle = assert(by_subnet[idle_sub.id], "Missing idle fixture grid")
  assert(#rows == 2 and row.pole == fixture.pole and not row.shared and idle.requested_w == 0,
    "Expected separate live and idle grids, got " .. #rows .. " rows: " .. readings)
  near(row.requested_w, requested * 60, "Live grid demand")
  near(row.delivered_w, delivered * 60, "Live grid delivery")
  near(row.generated_w, generated * 60, "Live grid generation")
  near(row.satisfaction, delivered / requested, "Live grid satisfaction")
  near(row.stored_j, flow.accumulator_energy, "Live grid accumulator charge")
  near(row.storage_capacity_j, flow.accumulator_capacity, "Live grid accumulator capacity")
  log("ELECTRICITY NATIVE live grid " .. serpent.line{requested_w = row.requested_w,
    delivered_w = row.delivered_w, generated_w = generated * 60})
  assert(row.satisfaction >= 1 - 1e-9, "Expected a healthy grid for the default-filter test: " .. readings)
  assert(not grid_button(balance, "inspect", row.id, true), "Problems must hide the healthy fixture grid")
  assert(not grid_button(balance, "inspect", idle.id, true), "Problems must hide the idle fixture grid")
  balance_option(player, balance, "bal_filter", 2)
  grid_button(balance, "inspect", idle.id)
  fixture.grid_id = row.id
  local star = grid_button(balance, "favorite", row.id)
  assert(star.sprite == "ssk-star-off", "The grid should start unstarred")
  event(player, "on_gui_click", star)
  assert(grid_button(balance, "favorite", row.id).sprite == "ssk-star", "The grid star did not toggle")
  balance_option(player, balance, "bal_filter", 1)
  assert(grid_button(balance, "favorite", row.id).sprite == "ssk-star", "A starred grid must survive Problems")
end

local function check_flow_controls(player, right)
  local chart = storage.ui[player.index].bal_elec_fx
  local function flow_control(action)
    return assert(find(right, function(el) return el.tags.ssk_sk == action end), "Missing Flow " .. action)
  end
  local function flow_click(action)
    event(player, "on_gui_click", flow_control(action))
  end
  local function flow_check(action, value)
    local checkbox = flow_control(action)
    checkbox.state = value
    event(player, "on_gui_checked_state_changed", checkbox)
  end

  local key = "electricity/input/assembling-machine-1"
  for _, kind in ipairs({"sprite", "sprite-button", "label"}) do
    local function node()
      return assert(find(right, function(el)
        return el.type == kind and el.tags.ssk_sk == "node" and el.tags.electricity and el.tags.key == key
      end), "Missing Flow node target " .. kind)
    end
    local target = node()
    event(player, "on_gui_hover", target)
    assert(storage.sk_hover[player.index] == target)
    event(player, "on_gui_leave", target)
    event(player, "on_gui_click", target)
    assert(chart.sel == key, kind .. " did not select the Flow node")
    event(player, "on_gui_click", node())
    assert(not chart.sel, kind .. " did not clear the Flow node selection")
  end
  local ribbon = flow_control("ribbon")
  event(player, "on_gui_hover", ribbon)
  event(player, "on_gui_click", ribbon)
  assert(not chart.sel)
  event(player, "on_gui_leave", ribbon)

  local zoom = chart.render_zoom
  flow_click("zoom_in")
  assert(chart.render_zoom > zoom)
  local enlarged = chart.render_zoom
  flow_click("zoom_out")
  assert(chart.render_zoom < enlarged)
  flow_click("zoom_fit")
  assert(chart.chart_fit)
  local show_labels = chart.show_labels
  flow_check("show_labels", not show_labels)
  assert(chart.show_labels ~= show_labels)
  flow_check("show_labels", show_labels)

  flow_click("chart_settings")
  local plot = assert(named(right, "ssk_electricity_plot"))
  assert(flow_control("chart_settings").toggled and plot.ssk_settings.visible)
  for _, option in ipairs({
    {"f_heights", {"linear", "sqrt"}, "heights"},
    {"balance_colors", {"destination", "source"}, "color_mode"},
    {"f_lines", {"curves", "metro"}, "lines"},
  }) do
    local picker = flow_control(option[1])
    local initial = picker.selected_index
    local changed = 3 - initial
    picker.selected_index = changed
    event(player, "on_gui_selection_state_changed", picker)
    assert(chart[option[3]] == option[2][changed], "Flow setting did not change: " .. option[1])
    picker = flow_control(option[1])
    picker.selected_index = initial
    event(player, "on_gui_selection_state_changed", picker)
  end
  local live = chart.live
  flow_check("live", not live)
  assert(chart.live ~= live)
  flow_check("live", live)
  flow_click("center_selection")
  local reflow = chart.reflow or 0
  flow_click("reflow")
  assert(chart.reflow == reflow + 1)
  local bar = assert(find(right, function(el) return el.tags.part == "bar" and el.tags.key == key end))
  event(player, "on_gui_click", bar)
  assert(chart.sel == key)
  flow_click("unpin")
  assert(not chart.sel)
  flow_click("chart_settings")
  assert(not flow_control("chart_settings").toggled and not plot.ssk_settings)
  log("ELECTRICITY NATIVE Flow controls passed")
end

local function check_flow_selection(player, Electricity, fixture)
  local balance = main_tab(player, "balance")
  local right = balance_inspector(balance)
  local function tabs() return assert(right.ssk_balance_inspector_tabs) end
  local id = fixture.grid_id
  event(player, "on_gui_click", grid_button(balance, "favorite", id))
  assert(not grid_button(balance, "inspect", id, true), "Unstarring must restore Problems filtering")
  balance_option(player, balance, "bal_filter", 2)
  assert(grid_button(balance, "favorite", id).sprite == "ssk-star-off", "Grid remained starred after removing the favorite")
  electricity_group(player, balance)
  grid_button(balance, "inspect", id)
  balance_option(player, balance, "bal_group", 1)
  local period = player.gui.screen.ssk_main.ssk_window_bar.ssk_period_picker
  period.selected_index = 1
  event(player, "on_gui_selection_state_changed", period)
  event(player, "on_gui_click", material_entry(balance_list(balance).ssk_bal_items))
  select_tab(player, tabs(), {"flow", "history"}, "history")
  assert(not grid_button(balance, "inspect", id).toggled, "The grid must start unselected")
  event(player, "on_gui_click", grid_name(balance, id))
  assert(grid_button(balance, "inspect", id).toggled, "The grid name did not select its row")
  event(player, "on_gui_click", grid_name(balance, id))
  assert(grid_button(balance, "inspect", id).toggled, "Clicking the selected grid name must keep it selected")
  local function history_header()
    local toolbar = assert(named(tabs().ssk_history_panel, "ssk_history_toolbar"))
    return toolbar.ssk_history_controls.ssk_history_header
  end
  assert(tabs().selected_tab_index == 2 and history_header().ssk_history_electricity_heading.visible
    and not history_header().ssk_material_heading.visible, "Grid inspection must keep the shared History panel")
  assert(history_header().style.horizontal_spacing == 8
    and history_header().ssk_history_header_spacer.style.minimal_width == 16
    and history_header().ssk_history_electricity_heading.ssk_history_electricity_name.style.name == "caption_label")
  local zero = assert(history_header().ssk_history_from_zero)
  local usage = assert(history_header().ssk_history_usage)
  local was_zero, was_usage = zero.state, usage.state
  zero.state = not was_zero
  event(player, "on_gui_checked_state_changed", zero)
  usage = assert(history_header().ssk_history_usage)
  usage.state = not was_usage
  event(player, "on_gui_checked_state_changed", usage)
  assert(history_header().ssk_history_from_zero.state ~= was_zero and history_header().ssk_history_usage.state ~= was_usage)
  event(player, "on_gui_click", material_entry(balance_list(balance).ssk_bal_items))
  local material_header = history_header()
  assert(tabs().selected_tab_index == 2 and material_header.ssk_material_heading.visible
    and not named(material_header, "ssk_history_electricity_heading"), "Material History must return")
  assert(material_header.ssk_history_from_zero.state ~= was_zero and material_header.ssk_history_usage.state ~= was_usage,
    "Grid and material History must share the same controls")
  material_header.ssk_history_from_zero.state = was_zero
  event(player, "on_gui_checked_state_changed", material_header.ssk_history_from_zero)
  material_header = history_header()
  material_header.ssk_history_usage.state = was_usage
  event(player, "on_gui_checked_state_changed", material_header.ssk_history_usage)
  event(player, "on_gui_click", grid_button(balance, "inspect", id))
  select_tab(player, tabs(), {"flow", "history"}, "flow")
  local toolbar = assert(named(right, "ssk_electricity_toolbar"), "Missing Electricity Flow toolbar")
  local actions = toolbar.ssk_electricity_actions
  assert(actions.ssk_electricity_heading.style.name == "caption_label"
    and actions.ssk_electricity_spacer.style.minimal_width == 16)
  local plot = assert(named(right, "ssk_electricity_plot"), "Missing Electricity Flow plot")
  assert(actions.ssk_zoom and actions.ssk_show_labels and actions.ssk_chart_settings)
  local jump = assert(actions.ssk_electricity_jump)
  assert(jump.enabled and jump.sprite == "utility/map" and jump.tags.ssk_electricity == "jump_grid"
    and jump.tags.surface == player.surface.index and jump.tags.force == player.force.index
    and jump.tags.anchor == tostring(fixture.pole.unit_number))
  local panel = assert(named(plot, "ssk_canvas"), "Grid Flow must draw in the shared Sankey canvas")
  assert(panel.visible and grid_button(balance, "inspect", id).toggled,
    "The current grid inspect control must be highlighted")
  local sub = fixture.pole.electric_network
  local flow = sub.parent_network.flow_last_tick
  local inspect = grid_button(balance, "inspect", id)
  local row = inspect.parent.parent
  local requested = (flow.primary_demand + flow.secondary_demand) * 60
  local delivered = (flow.primary_demand * flow.primary_demand_usage
    + flow.secondary_demand * flow.secondary_demand_usage) * 60
  local generated = (flow.primary_output * flow.primary_output_usage
    + flow.secondary_output * flow.secondary_output_usage + flow.solar_output * flow.solar_output_usage) * 60
  for _, expected in ipairs({
    {"elec-bal-generation", Electricity.watts(generated)},
    {"elec-bal-request-help", Electricity.watts(delivered), Electricity.watts(requested)},
    {"elec-bal-stock-help", Electricity.joules(flow.accumulator_energy), Electricity.joules(flow.accumulator_capacity)},
  }) do
    assert(find(row, function(el)
      return contains(el.tooltip, expected)
    end), "Missing or incorrect native grid row reading: " .. serpent.line(expected))
  end
  assert(find(row, function(el)
    return el.type == "label" and contains(el.caption, {"elec-bal-satisfied", "100%"})
  end), "A healthy grid row must show 100% satisfaction")
  assert(find(panel, function(el) return el.type == "sprite" end), "No grid Flow rendered for the one-minute fixture")
  local stats = assert(sub.parent_network.statistics)
  local elapsed = game.tick / 60
  local scale = elapsed > 0 and elapsed < 60 and 60 / elapsed or 1
  for _, reading in ipairs({{"output", "steam-turbine"}, {"input", "assembling-machine-1"}}) do
    local category, name = reading[1], reading[2]
    local watts = stats.get_flow_count{category = category, name = name,
      precision_index = defines.flow_precision_index.one_minute} * 60 * scale
    log("ELECTRICITY NATIVE chart power " .. serpent.line{category = category, name = name, watts = watts})
    local expected_name = serpent.line(prototypes.entity[name].localised_name)
    local function has_name(caption)
      if serpent.line(caption) == expected_name then return true end
      if type(caption) ~= "table" then return false end
      for _, part in ipairs(caption) do
        if has_name(part) then return true end
      end
      return false
    end
    local entity_label = find(panel, function(el)
      return el.type == "label" and has_name(el.caption)
    end)
    local watts_label = find(panel, function(el)
      return el.type == "label" and el.caption == Electricity.watts(watts)
    end)
    local entity_icon = find(panel, function(el)
      return el.type == "sprite-button" and el.sprite == "entity/" .. name and el.tags.electricity
    end)
    assert(watts > 0 and entity_icon and entity_label and watts_label, "Missing or incorrect grid Flow node for " .. name)
  end
  check_flow_controls(player, right)
end

local function check_power_header(header)
  local style = header.style
  assert(style.name == "shallow_frame" and style.minimal_height == 38 and style.maximal_height == 38
    and style.top_padding == 0 and style.right_padding == 12 and style.bottom_padding == 0 and style.left_padding == 12
    and style.horizontally_stretchable and style.vertical_align == "center")
end

local function check_equipment_header(section)
  if not section.visible then return end
  local header, rows = section.ssk_power_columns, section.ssk_power_rows
  assert(header.style.name == "ssk_balance_grid" and rows.style.name == "ssk_striped_rows")
  assert(header.style.left_cell_padding == rows.style.left_cell_padding
    and header.style.right_cell_padding == rows.style.right_cell_padding)
  for column = 2, header.column_count do
    assert(header.children[column].style.minimal_width == rows.children[column].style.minimal_width)
  end
end

local function check_cells_toolbar(toolbar, title)
  local style = toolbar.style
  assert(style.name == "subheader_frame" and toolbar.direction == "horizontal"
    and style.minimal_height == 36 and style.maximal_height == 36
    and style.vertical_align == "center" and style.top_padding == 0 and style.bottom_padding == 0)
  assert(title.style.vertical_align == "center" and title.style.vertically_stretchable == false)
end

local function check_power_divider(content, section, visible)
  local divider = content[section .. "_divider"]
  assert(divider.type == "line" and divider.direction == "horizontal" and divider.visible == visible, section)
  assert(divider.get_index_in_parent() + 1 == content[section].get_index_in_parent(), section)
end

local function check_power_slot(card, min_height, max_height, stretch, stretch_scroll, scrolls)
  local style, scroll = card.style, card.ssk_power_card_scroll
  assert(style.minimal_height == min_height and style.maximal_height == max_height
    and style.vertically_stretchable == stretch and style.vertically_squashable == stretch, card.name)
  assert(scroll.style.minimal_height == 0 and scroll.style.vertically_stretchable == stretch_scroll
    and scroll.style.vertically_squashable == stretch_scroll, card.name)
  assert(scroll.vertical_scroll_policy == (scrolls and "auto" or "dont-show-but-allow-scrolling"), card.name)
end

local function check_power_slots(cards, height, stacked)
  local generation, storage = cards.ssk_power_generation, cards.ssk_power_storage
  local generation_scrolls = generation.ssk_power_card_scroll.vertical_scroll_policy == "auto"
  local storage_scrolls = storage.ssk_power_card_scroll.vertical_scroll_policy == "auto"
  local available = height - 8
  local half = math.floor(available / 2)
  if stacked then
    check_power_slot(generation, 0, 0, false, false, false)
    check_power_slot(storage, 0, 0, false, false, false)
  elseif generation.visible ~= storage.visible then
    local visible = generation.visible and generation or storage
    local hidden = generation.visible and storage or generation
    check_power_slot(visible, height, height, false, true, visible.ssk_power_card_scroll.vertical_scroll_policy == "auto")
    check_power_slot(hidden, 0, 0, false, false, false)
  elseif generation_scrolls and storage_scrolls then
    check_power_slot(generation, half, half, false, true, true)
    check_power_slot(storage, available - half, available - half, false, true, true)
  elseif generation_scrolls then
    check_power_slot(generation, 0, 0, true, true, true)
    check_power_slot(storage, 0, half, false, false, false)
  else
    check_power_slot(generation, 0, storage_scrolls and half or 0, false, false, false)
    check_power_slot(storage, 0, 0, true, true, storage_scrolls)
  end
end

local function check_power_overview(player)
  local power = main_tab(player, "cells").ssk_cell_split.ssk_cell_views.ssk_cell_power
  local toolbar = power.ssk_cell_power_bar
  local body = assert(power.ssk_cell_power_body)
  assert(power.style.name == "inside_deep_frame" and power.style.top_padding == 8 and power.style.right_padding == 8
    and power.style.bottom_padding == 8 and power.style.left_padding == 8)
  check_cells_toolbar(toolbar, toolbar.ssk_cell_power_title)
  assert(toolbar.style.bottom_margin == 8)
  assert(toolbar.ssk_cell_power_title.style.horizontal_spacing == 4
    and toolbar.ssk_cell_power_title.ssk_cell_power_type.style.left_margin == 8)
  local stack = body.ssk_cell_power_stack
  local body_padding = stack and 4 or 0
  assert(body.style.top_padding == body_padding and body.style.right_padding == body_padding
    and body.style.bottom_padding == body_padding and body.style.left_padding == body_padding
    and body.style.minimal_width == power.style.minimal_width - 16
    and body.style.minimal_height == math.max(100, power.style.minimal_height - 16 - 36 - 8))
  local preview = assert(body.ssk_cell_power_preview or (stack and stack.ssk_cell_power_preview))
  assert(preview.style.name == "inside_deep_frame" and preview.style.top_padding == 0 and preview.style.right_padding == 0
    and preview.style.bottom_padding == 0 and preview.style.left_padding == 0)
  check_power_header(preview.ssk_cell_power_preview_bar)
  assert(preview.ssk_cell_power_preview_bar.ssk_cell_power_preview_controls.style.horizontal_spacing == 8
    and not preview.ssk_cell_power_preview_empty.style.single_line
    and preview.ssk_cell_power_preview_empty.style.maximal_width == preview.style.minimal_width - 16)
  local camera = assert(preview.ssk_cell_power_camera, "Power map overview must have a live camera")
  local surface = game.surfaces[camera.surface_index]
  assert(camera.type == "camera" and camera.visible and surface and surface.valid and camera.zoom > 0,
    "Power camera must be visible on a valid surface at positive zoom")
  assert(camera.style.minimal_width == preview.style.minimal_width - 4 and camera.style.vertically_stretchable
    and camera.style.minimal_height == 90 and camera.style.natural_height == 90)
  local jump = assert(preview.ssk_cell_power_preview_bar.ssk_cell_power_preview_controls.ssk_cell_power_jump)
  assert(jump.sprite == "utility/map" and jump.tags.ssk_ui == "cell_jump")
  assert(not toolbar.ssk_cell_power_title.ssk_cell_power_jump)
  local column = body.ssk_cell_power_cards
  local cards = assert((column or stack).ssk_power_cards)
  local cards_width, body_height = cards.style.minimal_width, body.style.minimal_height
  assert(not body.ssk_cell_power_cards_scroll)
  if column then
    local left_width = math.floor((body.style.minimal_width - 8) * 0.48)
    assert(body.type == "flow" and body.style.horizontal_spacing == 8 and column.type == "flow"
      and column.direction == "vertical" and column.style.vertical_spacing == 8 and column.style.minimal_width == left_width
      and column.style.minimal_height == body_height and preview.style.minimal_height == body_height
      and preview.style.minimal_width == body.style.minimal_width - 8 - left_width)
    assert(cards_width == left_width and cards.style.minimal_height == body_height and cards.style.maximal_height == body_height)
  else
    assert(body.type == "scroll-pane" and body.style.name == "naked_scroll_pane" and body.horizontal_scroll_policy == "never")
    local gutter = body.vertical_scroll_policy == "auto" and 20 or 0
    assert(cards_width == body.style.minimal_width - 8 - gutter and preview.style.minimal_width == cards_width)
    assert(cards.style.minimal_height == 0 and cards.style.maximal_height == 0)
  end
  check_power_slots(cards, body_height, stack ~= nil)
  assert(cards.style.vertical_spacing == 8)
  for _, card in ipairs(cards.children) do
    local scroll = card.ssk_power_card_scroll
    local style, content = card.style, scroll.ssk_power_card_content.style
    assert(style.name == "inside_deep_frame" and style.minimal_width == cards_width and style.top_padding == 0
      and style.right_padding == 0 and style.bottom_padding == 0 and style.left_padding == 0)
    check_power_header(card.ssk_power_card_header)
    assert(scroll.type == "scroll-pane" and scroll.style.name == "naked_scroll_pane" and scroll.parent == card
      and card.ssk_power_card_header.get_index_in_parent() == 1 and scroll.get_index_in_parent() == 2
      and scroll.horizontal_scroll_policy == "never" and scroll.style.horizontally_stretchable
      and scroll.style.top_padding == 0 and scroll.style.right_padding == 0
      and scroll.style.bottom_padding == 0 and scroll.style.left_padding == 0)
    assert(content.minimal_width == cards_width - (scroll.vertical_scroll_policy == "auto" and 12 or 0))
    assert(content.top_padding == 8 and content.right_padding == 12 and content.bottom_padding == 8
      and content.left_padding == 12 and content.vertical_spacing == 8 and content.horizontally_stretchable)
  end
  local generation = cards.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content
  local top = generation.ssk_power_summary.visible or generation.ssk_power_generation_load.visible
  local grids = generation.ssk_power_grids.visible
  local generators = generation.ssk_power_generators.visible
  check_power_divider(generation, "ssk_power_grids", grids and top)
  check_power_divider(generation, "ssk_power_generators", generators and (top or grids))
  check_power_divider(generation, "ssk_power_consumers", generation.ssk_power_consumers.visible and (top or grids or generators))
  local energy = cards.ssk_power_storage.ssk_power_card_scroll.ssk_power_card_content
  check_power_divider(energy, "ssk_power_thermal", energy.ssk_power_thermal.visible
    and (energy.ssk_power_accumulators.visible or energy.ssk_power_charge.visible or energy.ssk_power_thermal_reserve.visible))
  check_equipment_header(generation.ssk_power_generators)
  check_equipment_header(generation.ssk_power_consumers)
  return body, preview, cards
end

local function check_power_view(player)
  local body, _, cards = check_power_overview(player)
  assert(cards.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content.ssk_power_generation_load.visible)
  assert(cards.ssk_power_storage.ssk_power_card_scroll.ssk_power_card_content.ssk_power_charge.visible)
  for _, key in ipairs({"elec-metric-capacity", "elec-metric-steam", "elec-metric-heat-above"}) do
    assert(find(body, function(el) return el.type == "label" and type(el.caption) == "table"
      and el.caption[1] == "production-flow." .. key end), "Missing Power detail " .. key)
  end
  return body
end

local function open_linked_grid(player, fixture)
  click(player, check_power_view(player), "ssk_electricity", "open_grid")
  local balance = main_tab(player, "balance")
  local tabs = balance_inspector(balance).ssk_balance_inspector_tabs
  assert(storage.ui[player.index].tab_id == "balance" and grid_button(balance, "inspect", fixture.grid_id).toggled)
  assert(#tabs.tabs == 2 and tabs.tabs[1].tab.name == "ssk_balance_flow_tab"
    and tabs.tabs[2].tab.name == "ssk_balance_history_tab" and not tabs.ssk_electricity_cells,
    "The Balance grid inspector must have exactly Flow and History")
end

local function ordinary_draw(player, Electricity, id)
  local views = main_tab(player, "cells").ssk_cell_split.ssk_cell_views
  assert(table.concat(views.tags.view_ids, ",") == "flow,history,power,map", "Gear assembly must offer Flow, History, Power and Map")
  assert(views.tags.view_ids[views.selected_tab_index] == "flow")
  local toolbar = views.ssk_cell_chart.ssk_cell_toolbar
  check_cells_toolbar(toolbar, toolbar.ssk_cell_title)
  local draw = assert(toolbar.ssk_cell_title.ssk_cell_power_draw, "Missing estimated draw in the ordinary cell title")
  local expected = Electricity.consumer_draw(storage.production_cells.records[id])
  assert(draw.visible and draw.caption[2] == Electricity.watts(expected.draw_w), "Incorrect ordinary cell draw")
end

local function check_ordinary_power(player, Electricity, id)
  local body, _, cards = check_power_overview(player)
  local column = body.ssk_cell_power_cards
  local demand = cards.ssk_power_generation
  assert(demand.visible and not cards.ssk_power_storage.visible and body.tags.cell == id)
  if column then
    local height = column.style.minimal_height
    check_power_slot(demand, height, height, false, true, false)
  end
  assert(demand.ssk_power_card_header.ssk_power_card_title.caption[1] == "production-flow.elec-power-demand")
  local content = demand.ssk_power_card_scroll.ssk_power_card_content
  local summary = content.ssk_power_summary.children
  local draw = Electricity.consumer_draw(storage.production_cells.records[id]).draw_w
  assert(#summary == 2 and summary[1].caption[1] == "production-flow.elec-metric-draw"
    and draw > 0 and summary[2].caption == Electricity.watts(draw),
    "Demand must show full-speed draw without generation readings")
  local consumers = content.ssk_power_consumers
  assert(consumers.ssk_power_columns.children[3].style.name == "semibold_label"
    and consumers.ssk_power_columns_divider.type == "line" and consumers.ssk_power_rows.style.vertical_spacing == 0
    and consumers.ssk_power_rows.children[3].style.single_line)
  assert(find(consumers, function(el)
    return el.type == "label" and type(el.caption) == "table" and el.caption[1] == "production-flow.elec-power-consumers"
  end), "Missing Consumers heading")
  assert(find(consumers.ssk_power_rows, function(el)
    return el.type == "label" and type(el.caption) == "table"
      and el.caption[2] == "[entity=" and el.caption[3] == "assembling-machine-1"
  end), "Missing assembling-machine-1 consumer")
  assert(find(content.ssk_power_grids, function(el)
    return el.tags.ssk_electricity == "open_grid" and el.tags.cell == id
  end), "Missing connected grid action for Gear assembly")
end

local function deficit_grid(player, ElectricityBalance, fixture)
  local _, by_subnet = ElectricityBalance.networks(player.surface, player.force)
  local deficit = assert(by_subnet[fixture.matrix.pole.electric_network.id])
  local healthy = assert(by_subnet[fixture.pole.electric_network.id])
  assert(deficit.id ~= healthy.id and deficit.generated_w > 0
    and deficit.satisfaction > 0 and deficit.satisfaction < 0.5,
    "Expected a separate grid with live solar generation and substantial unmet demand")
  return deficit, healthy
end

local function has_deficit_status(value, color, deficit)
  if type(value) ~= "table" then return false end
  if value[1] == "production-flow.balance-formatted" and value[2] == color
    and contains(value[3], {"elec-bal-deficit", deficit}) then return true end
  for _, part in ipairs(value) do
    if has_deficit_status(part, color, deficit) then return true end
  end
  return false
end

local function check_deficit_balance(player, balance, grid)
  local inspect = grid_button(balance, "inspect", grid.id)
  local deficit = string.format("%.0f%%", (1 - grid.satisfaction) * 100)
  assert(inspect.toggled and find(inspect.parent.parent, function(el)
    return el.type == "label" and has_deficit_status(el.caption, Balance.STATUS.deficit.color, deficit)
  end), "The selected deficit grid must show its red deficit percentage")
end

local function open_grid_locator(player, panel, button_name, name)
  local button = assert(named(panel, button_name))
  event(player, "on_gui_click", button)
  local flyout = assert(named(panel, "ssk_electricity_jump_flyout"))
  assert(button.toggled and find(flyout, function(el) return el.tags.ssk_electricity == "close_jump_flyout" end))
  assert(find(flyout, function(el) return el.tags.ssk_electricity == "jump_target" and el.tags.index == 3 end),
    "The locator must list the landmark and the two generator locations")
  capture(player, name)
end

local function jump_to_matrix_generator(player, UI, panel, generator, index)
  local flyout = assert(named(panel, "ssk_electricity_jump_flyout"))
  local row = assert(find(flyout, function(el)
    return el.tags.ssk_electricity == "jump_target" and el.tags.index == index
  end))
  local controller, character, position = player.controller_type, player.character, generator.position
  UI.refresh(player, true)
  assert(flyout.valid and row.valid, "A live refresh should preserve the native locator row")
  event(player, "on_gui_click", row)
  assert(not UI.is_open(player) and not flyout.valid and player.controller_type == defines.controllers.remote
    and player.surface == generator.surface and player.centered_on == generator
    and player.position.x == position.x and player.position.y == position.y,
    "The locator must close the window and center remote view on the exact generator")
  player.set_controller{type = controller, character = character}
  UI.open(player)
end

local function check_overflow_power(player, ElectricityBalance, fixture)
  local matrix = fixture.matrix
  local record = storage.production_cells.records[matrix.cell]
  local deficit, healthy = deficit_grid(player, ElectricityBalance, fixture)
  local grids = ElectricityBalance.cell_grids(record, player.surface, player.force)
  local anchors = {}
  for _, row in ipairs(grids) do
    assert(not row.internal, "The hybrid fixture's grids must remain external")
    anchors[row.anchor] = true
  end
  assert(#grids == 2 and anchors[deficit.anchor] and anchors[healthy.anchor],
    "The hybrid cell must belong to the healthy and deficit grids")
  local body, _, cards = check_power_overview(player)
  local scroll = body.ssk_cell_power_cards and cards.ssk_power_generation.ssk_power_card_scroll or body
  assert(scroll.vertical_scroll_policy == "auto" and cards.ssk_power_storage.visible and body.tags.cell == matrix.cell,
    "The live equipment rows must require vertical scrolling")
  local generation = cards.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content
  local generators, consumers = generation.ssk_power_generators, generation.ssk_power_consumers
  assert(generators.visible and consumers.visible
    and #generators.ssk_power_rows.children / 3 + #consumers.ssk_power_rows.children / 3 >= 12,
    "The overflow must have distinct live generator and consumer rows")
  local rows = generation.ssk_power_grids.ssk_power_rows.children
  assert(#rows == 6)
  local satisfaction = string.format("%.0f%%", deficit.satisfaction * 100)
  assert((rows[3].tags.anchor == deficit.anchor and contains(rows[2].caption, {"elec-bal-satisfaction", satisfaction}))
    or (rows[6].tags.anchor == deficit.anchor and contains(rows[5].caption, {"elec-bal-satisfaction", satisfaction})),
    "The Power rows must show the deficit grid's actual satisfaction")
  scroll.scroll_to_top()
  log("ELECTRICITY NATIVE matrix " .. serpent.line{grid = deficit.id, satisfaction = deficit.satisfaction,
    requested_w = deficit.requested_w, delivered_w = deficit.delivered_w, body_height = body.style.minimal_height,
    equipment = #matrix.equipment, card_width = cards.ssk_power_generation.style.minimal_width,
    storage_scroll_policy = cards.ssk_power_storage.ssk_power_card_scroll.vertical_scroll_policy})
end

local function add_bootstrap_grid(player, UI, fixture)
  local pole = spawn(player, "small-electric-pole", -22.5, -2.5)
  local left = spawn(player, "solar-panel", -25.5, -2.5)
  local right = spawn(player, "solar-panel", -19.5, -2.5)
  local pump = spawn(player, "pump", -22.5, -4.5)
  fixture.bootstrap = { pole = pole, generators = {left, right}, pump = pump }
  local cell = select_cell(player, UI, fixture.plant, "flow")
  local edit = assert(find(cell.ssk_cell_sidebar, function(el)
    return el.tags.ssk_ui == "cell_edit" and el.tags.cell_id == fixture.plant
  end), "Missing edit button for plant cell")
  event(player, "on_gui_click", edit)
  click(player, player.gui.screen.ssk_cells, "ssk_cell", "add")
  script.get_event_handler(defines.events.on_player_selected_area) {
    player_index = player.index, item = Selection.tool, surface = player.surface, entities = {left, right},
  }
  assert(save_cell(player, "Steam power plant") == fixture.plant)
end

local function check_internal_plant(player, Electricity, ElectricityBalance, fixture)
  local plant, setup = storage.production_cells.records[fixture.plant], fixture.bootstrap
  local sub = assert(setup.pole.electric_network)
  assert(sub.id ~= fixture.pole.electric_network.id, "The pump grid must be isolated")
  assert(setup.pump.electric_network and setup.pump.electric_network.id == sub.id)
  local grids, excluded = ElectricityBalance.cell_grids(plant, player.surface, player.force)
  local internal, external
  for _, row in ipairs(grids) do
    if row.internal then internal = row else external = row end
  end
  assert(#grids == 2 and internal and internal.id == sub.id and external,
    "The pump grid must be internal: sub=" .. tostring(sub.id) .. " grids=" .. serpent.line(grids))
  for _, generator in ipairs(setup.generators) do
    assert(plant.power_members[generator.unit_number] == generator and excluded[generator.unit_number])
  end
  local metrics = Electricity.cell(plant)
  assert(metrics.internal_generator_count == 2 and metrics.generator_count == 1 and metrics.unmeasured_generators == 0)
  near(metrics.generated_w, fixture.turbine.energy_generated_last_tick * 60, "Bootstrap plant external generation")
  near(metrics.capacity_w, fixture.turbine.prototype.get_max_energy_production(fixture.turbine.quality) * 60,
    "Bootstrap plant external capacity")
  local body = check_power_view(player)
  local badge = find(body, function(el) return el.type == "label" and contains(el.caption, {"elec-power-grid-internal"}) end)
  assert(badge and badge.tooltip[1] == "production-flow.elec-power-grid-internal-tip")
  assert(find(body, function(el)
    return el.tags.ssk_electricity == "open_grid" and el.tags.anchor == internal.anchor
  end), "Internal grids still link to Balance")
end

local function choose_cell_balance(player, option, prefix, cell)
  local balance = main_tab(player, "balance")
  click(player, balance, "ssk_ui", "bal_settings")
  local checkbox = assert(find(balance, function(el) return el.type == "checkbox" and el.tags.ssk_ui == option end))
  checkbox.state = true
  event(player, "on_gui_checked_state_changed", checkbox)
  local full = assert(find(balance, function(el) return el.type == "checkbox" and el.tags.ssk_ui == "bal_cell_full_speed" end))
  if full.state then
    full.state = false
    event(player, "on_gui_checked_state_changed", full)
  end
  click(player, balance, "ssk_ui", "bal_settings")
  electricity_group(player, balance, prefix)
  local button = assert(find(balance_list(balance), function(el)
    return el.name == "ssk_bal_inspect" and el.tags.key == "electricity/power" and (not cell or el.tags.cell_id == cell)
  end))
  event(player, "on_gui_click", button)
  local tabs = balance_inspector(balance).ssk_balance_inspector_tabs
  assert(#tabs.tabs == 2 and tabs.tabs[1].tab.caption[1] == "production-flow.help-flow"
    and tabs.tabs[2].tab.caption[1] == "production-flow.help-history")
  select_tab(player, tabs, {"flow", "history"}, "flow")
  return tabs
end

local function check_power_inspector(tabs, cell)
  local panel = tabs.ssk_balance_flow_panel
  local plot = assert(panel.ssk_cell_power_plot)
  assert(named(plot, "ssk_canvas") and named(panel.ssk_cell_power_header, "ssk_zoom"))
  local jump = panel.ssk_cell_power_header.ssk_material_heading.ssk_jump_to_cells
  if cell then assert(jump and jump.enabled and jump.tags.cell_id == cell) end
end

function Test.tick(UI, Electricity, ElectricityBalance, options)
  local baseline = Electricity == nil
  local player = game.connected_players[1]
  if not player or game.tick < 30 or not script.active_mods["space-age"] then return end
  local fixture = storage.electricity_native
  if not fixture then
    local resolution = player.display_resolution
    assert(resolution.width == 1920 and resolution.height == 1080,
      "Expected 1920x1080, got " .. serpent.line(resolution))
    near(player.display_scale, options.scale, "Native UI scale")
    assert(player.locale == options.locale, "Expected locale " .. options.locale .. ", got " .. player.locale)
    player.mod_settings["ssk-allow-small-window"] = {value = true}
    fixture = build(player)
    fixture.phase, fixture.start = "warm", game.tick
    storage.electricity_native = fixture
    return
  end
  if fixture.phase == "done" then return end
  if game.tick % 60 == 0 then
    fixture.turbine.insert_fluid{name = "steam", amount = 200, temperature = 500}
  end
  local phase = fixture.phase
  if phase == "warm" then
    if game.tick < fixture.start + 360 then return end
    assert(fixture.assembler.products_finished > 0, "The fixture must craft on real electricity")
    UI.open(player)
    main_tab(player, "balance")
    if not baseline then
      assert(not storage.ui[player.index].bal_filter or storage.ui[player.index].bal_filter == "problems")
    end
    fixture.phase = "balance"
  elseif phase == "balance" then
    capture(player, "balance")
    fixture.phase = "create-ordinary"
  elseif phase == "create-ordinary" then
    draft_cell(player, {fixture.assembler}, "Gear assembly")
    local id, record = save_cell(player, "Gear assembly")
    assert(record.members[fixture.assembler.unit_number] == fixture.assembler)
    fixture.ordinary = id
    switch_right(player, select_cell(player, UI, id, "flow"), "ssk_cell_mode")
    fixture.phase = "ordinary-flow"
  elseif phase == "ordinary-flow" then
    if not baseline then ordinary_draw(player, Electricity, fixture.ordinary) end
    capture(player, "ordinary-cell-flow")
    fixture.phase = baseline and "edit-ordinary" or "show-ordinary-power"
  elseif phase == "show-ordinary-power" then
    cells_tab(player, "power")
    fixture.phase = "ordinary-power"
  elseif phase == "ordinary-power" then
    check_ordinary_power(player, Electricity, fixture.ordinary)
    capture(player, "ordinary-cell-power")
    fixture.phase = "edit-ordinary"
  elseif phase == "edit-ordinary" then
    click(player, cells_tab(player, "flow").ssk_cell_sidebar, "ssk_ui", "cell_edit")
    assert(player.gui.screen.ssk_cells)
    fixture.phase = "ordinary-editor"
  elseif phase == "ordinary-editor" then
    capture(player, "ordinary-cell-editor")
    fixture.phase = baseline and "finish" or "create-plant"
  elseif phase == "create-plant" then
    click(player, player.gui.screen.ssk_cells, "ssk_cell", "close")
    UI.open(player)
    local equipment = {fixture.reactor, fixture.pipe, fixture.exchanger, fixture.tank,
      fixture.turbine, fixture.accumulator}
    local draft = draft_cell(player, equipment, "Steam power plant")
    assert(not next(draft.members) and table_size(draft.power_members) == #equipment)
    for _, entity in ipairs(equipment) do assert(draft.power_members[entity.unit_number] == entity) end
    fixture.phase = "plant-editor"
  elseif phase == "plant-editor" then
    local editor = player.gui.screen.ssk_cells.ssk_cell_panel
    local fields = editor.ssk_cell_form.ssk_cell_name_column
    assert(fields.ssk_cell_name.style.horizontally_stretchable and fields.ssk_cell_name.style.maximal_width == 0
      and fields.ssk_cell_type.style.horizontally_stretchable)
    local equipment = assert(editor.ssk_cell_power_equipment)
    assert(equipment.visible and equipment.type == "flow" and equipment.style.vertical_spacing == 0
      and equipment.children[1].style.name == "subheader_frame"
      and equipment.children[2].style.left_padding == 8 and equipment.children[2].children[1].style.maximal_width == 348)
    local display = editor.ssk_cell_form.ssk_cell_item_column.ssk_cell_display_item
    assert(display.sprite == "item/steam-turbine", "Display item defaults to the generating machine")
    local ports = storage.production_cells.drafts[player.index].ports
    assert(ports.inputs["item/uranium-fuel-cell"] and ports.inputs["fluid/water"]
      and ports.outputs["electricity/power"] and ports.outputs["item/depleted-uranium-fuel-cell"])
    for _, key in ipairs({"electricity/heat", "fluid/steam"}) do
      assert(not ports.inputs[key] and not ports.outputs[key], "Intermediate selected by default: " .. key)
      for _, side in ipairs({"inputs", "outputs"}) do
        local slot = assert(find(editor.ssk_cell_ports[side], function(el) return el.tags.key == key end))
        assert(not slot.toggled)
      end
    end
    capture(player, "plant-editor")
    fixture.phase = "save-plant"
  elseif phase == "save-plant" then
    local id, plant = save_cell(player, "Steam power plant")
    assert(not next(plant.members) and table_size(plant.power_members) == 6)
    fixture.plant = id
    check_metrics(Electricity, fixture, plant, storage.production_cells.records[fixture.ordinary])
    select_cell(player, UI, id, "power")
    fixture.phase = "plant-power"
  elseif phase == "plant-power" then
    check_power_view(player)
    local root = cells_tab(player, "power")
    local list = assert(named(root.ssk_cell_sidebar, "ssk_cell_list"))
    assert(list.items[list.selected_index] == "[img=item/steam-turbine] " .. storage.production_cells.records[fixture.plant].name)
    capture(player, "generator-only-power")
    fixture.phase = "show-plant-flow"
  elseif phase == "show-plant-flow" then
    local root = cells_tab(player, "flow")
    switch_right(player, root, "ssk_cell_mode")
    local graph = CellFlow.build(fixture.plant, {mode = "capacity"})
    assert(graph.power_flow and graph.nodes["electricity/heat#power-flow"]
      and graph.nodes["fluid/steam#power-flow"] and graph.nodes["electricity/power#power-output"])
    fixture.phase = "plant-flow"
  elseif phase == "plant-flow" then
    local flow = cells_tab(player, "flow").ssk_cell_views.ssk_cell_chart
    local chart = assert(named(flow, "ssk_canvas"))
    for _, key in ipairs({"electricity/heat#power-flow", "fluid/steam#power-flow", "electricity/power#power-output"}) do
      assert(find(chart, function(el) return el.tags.ssk_rate == key end), "Missing native rate label: " .. key)
    end
    capture(player, "generator-only-flow")
    fixture.phase = "show-network"
  elseif phase == "show-network" then
    network_view(player, UI, Electricity, ElectricityBalance, fixture)
    fixture.phase = "starred"
  elseif phase == "starred" then
    capture(player, "balance-electricity-starred-problems")
    fixture.phase = "grid-flow"
  elseif phase == "grid-flow" then
    check_flow_selection(player, Electricity, fixture)
    fixture.phase = "network"
  elseif phase == "network" then
    capture(player, "balance-electricity-network")
    fixture.phase = "show-history"
  elseif phase == "show-history" then
    local right = balance_inspector(main_tab(player, "balance"))
    select_tab(player, right.ssk_balance_inspector_tabs, {"flow", "history"}, "history")
    fixture.phase = "history"
  elseif phase == "history" then
    local right = balance_inspector(main_tab(player, "balance"))
    local panel = assert(named(right, "ssk_history_panel"), "Missing shared grid History panel")
    local toolbar = assert(named(panel, "ssk_history_toolbar"))
    assert(named(toolbar, "ssk_history_electricity_heading") and named(toolbar, "ssk_history_from_zero")
      and named(toolbar, "ssk_history_usage"))
    local stock_note = assert(named(panel, "ssk_history_stock_note"))
    assert(stock_note.visible and stock_note.caption[1] == "production-flow.elec-chart-accumulator-charge")
    local jump = assert(named(toolbar, "ssk_history_electricity_jump"))
    assert(jump.enabled and jump.sprite == "utility/map" and jump.tags.ssk_electricity == "jump_grid"
      and jump.tags.surface == player.surface.index and jump.tags.force == player.force.index
      and jump.tags.anchor == tostring(fixture.pole.unit_number))
    for _, name in ipairs({"ssk_history_rate_plot", "ssk_history_net_plot", "ssk_history_stock_plot"}) do
      local chart = assert(named(panel, name), "Missing " .. name)
      local target = assert(find(chart, function(el) return el.tags.ssk_history_bucket end), "Missing History hover targets in " .. name)
      event(player, "on_gui_hover", target)
      assert(storage.history_hover[player.index].target == target)
      event(player, "on_gui_leave", target)
      assert(not storage.history_hover[player.index].target)
    end
    assert(storage.ui[player.index].period == 60, "Grid History must use the selected Balance period")
    capture(player, "balance-electricity-history-1m")
    assert(#right.ssk_balance_inspector_tabs.tabs == 2 and not right.ssk_balance_inspector_tabs.ssk_electricity_cells)
    fixture.phase = "select-linked-cell"
  elseif phase == "select-linked-cell" then
    select_cell(player, UI, fixture.plant, "power")
    fixture.phase = "open-linked-grid"
  elseif phase == "open-linked-grid" then
    open_linked_grid(player, fixture)
    fixture.phase = options.scenario == "matrix" and "matrix-build" or "finish"
  elseif phase == "matrix-build" then
    fixture.matrix = build_matrix(player, fixture)
    fixture.phase = "matrix-warm"
  elseif phase == "matrix-warm" then
    if game.tick < fixture.matrix.start + 360 then return end
    local grid = deficit_grid(player, ElectricityBalance, fixture)
    UI.refresh(player, false)
    local balance = main_tab(player, "balance")
    balance_option(player, balance, "bal_filter", 1)
    electricity_group(player, balance)
    event(player, "on_gui_click", grid_button(balance, "inspect", grid.id))
    local tabs = balance_inspector(balance).ssk_balance_inspector_tabs
    select_tab(player, tabs, {"flow", "history"}, "flow")
    fixture.phase = "matrix-flow"
  elseif phase == "matrix-flow" then
    local balance = main_tab(player, "balance")
    check_deficit_balance(player, balance, deficit_grid(player, ElectricityBalance, fixture))
    local plot = assert(named(balance_inspector(balance), "ssk_electricity_plot"))
    assert(find(plot, function(el)
      return el.type == "sprite-button" and el.sprite == "entity/solar-panel" and el.tags.electricity
    end), "The deficit Flow must show the solar panel supplying the load")
    capture(player, "balance-deficit")
    fixture.phase = "matrix-flow-locator"
  elseif phase == "matrix-flow-locator" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    open_grid_locator(player, tabs.ssk_balance_flow_panel, "ssk_electricity_jump", "balance-electricity-jump-flyout")
    fixture.phase = "matrix-flow-jump"
  elseif phase == "matrix-flow-jump" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    jump_to_matrix_generator(player, UI, tabs.ssk_balance_flow_panel, fixture.matrix.solar, 2)
    fixture.phase = "matrix-show-history"
  elseif phase == "matrix-show-history" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    select_tab(player, tabs, {"flow", "history"}, "history")
    fixture.phase = "matrix-history"
  elseif phase == "matrix-history" then
    local balance = main_tab(player, "balance")
    check_deficit_balance(player, balance, deficit_grid(player, ElectricityBalance, fixture))
    local panel = assert(named(balance_inspector(balance), "ssk_history_panel"))
    for _, name in ipairs({"ssk_history_rate_plot", "ssk_history_net_plot"}) do
      assert(find(named(panel, name), function(el) return el.tags.ssk_history_bucket end),
        "Missing sampled deficit History in " .. name)
    end
    capture(player, "balance-deficit-history")
    fixture.phase = "matrix-history-locator"
  elseif phase == "matrix-history-locator" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    open_grid_locator(player, tabs.ssk_history_panel, "ssk_history_electricity_jump", "balance-electricity-history-jump-flyout")
    fixture.phase = "matrix-history-jump"
  elseif phase == "matrix-history-jump" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    jump_to_matrix_generator(player, UI, tabs.ssk_history_panel, fixture.matrix.steam_engine, 3)
    fixture.phase = "matrix-cell"
  elseif phase == "matrix-cell" then
    local matrix = fixture.matrix
    local name = "Hybrid power and assembly"
    draft_cell(player, matrix.equipment, name)
    local id, record = save_cell(player, name)
    for _, entity in ipairs(matrix.equipment) do
      assert(record.members[entity.unit_number] == entity or record.power_members[entity.unit_number] == entity,
        "The hybrid cell did not save " .. entity.name)
    end
    matrix.cell = id
    select_cell(player, UI, id, "power")
    fixture.phase = "matrix-power"
  elseif phase == "matrix-power" then
    check_overflow_power(player, ElectricityBalance, fixture)
    capture(player, "power-deficit-overflow")
    fixture.phase = "build-bootstrap"
  elseif phase == "build-bootstrap" then
    add_bootstrap_grid(player, UI, fixture)
    fixture.start = game.tick
    fixture.phase = "show-bootstrap-power"
  elseif phase == "show-bootstrap-power" then
    if game.tick < fixture.start + 120 then return end
    select_cell(player, UI, fixture.plant, "power")
    fixture.phase = "bootstrap-power"
  elseif phase == "bootstrap-power" then
    check_internal_plant(player, Electricity, ElectricityBalance, fixture)
    capture(player, "power-internal-grid")
    fixture.phase = "show-bootstrap-flow"
  elseif phase == "show-bootstrap-flow" then
    cells_tab(player, "flow")
    fixture.phase = "bootstrap-flow"
  elseif phase == "bootstrap-flow" then
    local root = cells_tab(player, "flow")
    local chart = assert(named(root.ssk_cell_views.ssk_cell_chart, "ssk_canvas"))
    assert(find(chart, function(el) return el.tags.ssk_rate == "electricity/power#power-output" end))
    assert(not find(chart, function(el) return el.type == "sprite-button" and el.sprite == "entity/solar-panel" end))
    capture(player, "flow-internal-grid")
    fixture.phase = "show-cell-machines"
  elseif phase == "show-cell-machines" then
    choose_cell_balance(player, "bal_cell_capacity", "bal_cell_")
    fixture.phase = "cell-machines"
  elseif phase == "cell-machines" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    check_power_inspector(tabs)
    capture(player, "balance-cell-machines-electricity")
    fixture.phase = "cell-machines-history"
  elseif phase == "cell-machines-history" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    select_tab(player, tabs, {"flow", "history"}, "history")
    assert(tabs.ssk_history_panel.ssk_cell_power_history.ssk_history_toolbar)
    fixture.phase = "show-cell-entries"
  elseif phase == "show-cell-entries" then
    choose_cell_balance(player, "bal_cell_entries", "bal_entries_", fixture.plant)
    fixture.phase = "cell-entries"
  elseif phase == "cell-entries" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    check_power_inspector(tabs, fixture.plant)
    capture(player, "balance-cell-entries-electricity")
    fixture.phase = "cell-entry-history"
  elseif phase == "cell-entry-history" then
    local tabs = balance_inspector(main_tab(player, "balance")).ssk_balance_inspector_tabs
    select_tab(player, tabs, {"flow", "history"}, "history")
    local legacy_tab = tabs.add {type = "tab", name = "ssk_balance_cell_history_tab"}
    local legacy_panel = tabs.add {type = "frame", name = "ssk_balance_cell_history_panel"}
    tabs.add_tab(legacy_tab, legacy_panel)
    tabs.selected_tab_index, storage.ui[player.index].bal_mode = 3, "cell_history"
    UI.refresh(player)
    assert(storage.ui[player.index].bal_mode == "history" and tabs.selected_tab_index == 2)
    assert(#tabs.tabs == 2 and not legacy_tab.valid and not legacy_panel.valid)
    assert(tabs.ssk_balance_history_tab.tooltip[1] == "production-flow.balance-cell-history-help")
    local panel = tabs.ssk_history_panel
    assert(panel.ssk_cell_power_history.ssk_history_toolbar)
    local jump = panel.ssk_cell_power_header.ssk_material_heading.ssk_jump_to_cells
    assert(jump.enabled and jump.tags.cell_id == fixture.plant)
    event(player, "on_gui_click", jump)
    assert(storage.ui[player.index].tab_id == "cells" and storage.ui[player.index].cells.selected == fixture.plant)
    fixture.phase = "finish"
  elseif phase == "finish" then
    log("ELECTRICITY NATIVE PASS " .. (baseline and "baseline" or "final"))
    fixture.phase = "done"
  end
end

return Test
