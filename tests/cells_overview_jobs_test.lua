local function same(actual, expected, path)
  if type(expected) ~= "table" then
    assert(actual == expected, path .. " differs")
    return
  end
  assert(type(actual) == "table", path .. " is missing")
  for key, value in pairs(expected) do same(actual[key], value, path .. "." .. tostring(key)) end
  for key in pairs(actual) do assert(expected[key] ~= nil, path .. " has unexpected " .. tostring(key)) end
end

return function(handlers)
  local UI, CellUI, SK = TREQ("scripts.ui"), TREQ("scripts.cells_ui"), TREQ("scripts.sankey_ui")
  local Cells, Flow = TREQ("scripts.cells"), TREQ("scripts.cell_flow")
  local Power = TREQ("scripts.cell_power_flow")
  local p, surface = game.get_player(1), game.surfaces[1]
  local index, screen = p.index, p.gui.screen
  local old = { cells = storage.production_cells, units = storage.cell_units, shared = storage.cell_shared_units,
    us = storage.ui[index], tick = game.tick, paused = game.tick_paused, surface = p.surface,
    surface2 = game.surfaces[2], fill = SK.fill, measured = Flow.measured_rates, members = Cells.step_members }
  UI.close(p, true)
  local records = {}
  local reads, visits, power_reads, generation_reads, unit = 0, 0, 0, 0, 700000
  local ports = { inputs = { ["item/copper-plate"] = true }, outputs = { ["item/copper-cable"] = true } }
  local function machine(surface_index)
    unit = unit + 1
    return { valid = true, unit_number = unit, surface_index = surface_index, force = p.force, position = {x=unit, y=0},
      type = "assembling-machine", name = "assembling-machine-1", crafting_speed = 1, productivity_bonus = 0,
      get_recipe = function() reads = reads + 1; return { name = "copper-cable" } end }
  end
  local function record(id, count, surface_index, parent)
    local cell = { id = id, name = "Work cell " .. id, surface_index = surface_index, parent_id = parent,
      since = 60, members = {}, display_item = "copper-cable", ports = ports }
    for _ = 1, count do
      local entity = machine(surface_index)
      cell.members[entity.unit_number] = entity
    end
    records[id] = cell
    return cell
  end
  local function power_member(kind, prototype, ...)
    unit = unit + 1
    local entity = { valid = true, unit_number = unit, surface_index = 1, force = p.force, position = {x=unit, y=0},
      type = kind, name = "test-" .. kind, prototype = prototype }
    for _, cell in ipairs({...}) do
      cell.power_members = cell.power_members or {}
      cell.power_members[unit] = entity
    end
    return entity
  end
  local function solar(watts, ...)
    return power_member("solar-panel", {get_max_energy_production = function()
      generation_reads = generation_reads + 1
      return watts / 60
    end}, ...)
  end
  local function power_ports(cell, inputs, outputs)
    cell.ports = { inputs = { ["item/copper-plate"] = true }, outputs = { ["item/copper-cable"] = true } }
    for _, key in ipairs(inputs) do cell.ports.inputs[key] = true end
    for _, key in ipairs(outputs) do cell.ports.outputs[key] = true end
  end
  for id = 1, 44 do record(id, id == 44 and 750 or 18, 1) end
  records[44].display_item, records[44].ports = nil, nil -- legacy save
  local shared_unit, shared = next(records[1].members)
  records[2].members[shared_unit] = shared
  local parent = record(45, 7, 1)
  local _, consumer = next(parent.members)
  consumer.prototype = { electric_energy_source_prototype = {},
    get_max_energy_usage = function() power_reads = power_reads + 1; return 1000 end }
  for id = 46, 53 do
    for key, entity in pairs(record(id, 55, 1, parent.id).members) do parent.members[key] = entity end
  end
  power_member("accumulator", {}, parent)
  parent.type_override = "electricity"
  solar(3e6, parent)
  solar(2e6, parent, records[46])
  solar(1e6, parent, records[46], records[47])
  for _, cell in ipairs({parent, records[46], records[47], records[3]}) do power_ports(cell, {}, {Power.electricity}) end
  solar(4e6, records[3])
  solar(1e6, records[3], records[4])
  records[4].ports = nil
  for _ = 1, 325 do solar(1000, records[4]) end

  local fuel, spent = "item/test-nuclear-fuel", "item/test-spent-fuel"
  local water, steam = {name = "water", heat_capacity = 200, default_temperature = 15},
    {name = "steam", heat_capacity = 200, default_temperature = 15}
  local function fluidbox(kind, filter) return {production_type = kind, filter = filter} end
  local reactor = power_member("reactor", {get_max_energy_usage = function() return 9.7e6 / 60 end,
    burner_prototype = {effectivity = 1}}, records[5])
  reactor.burner = {currently_burning = {name = {name = "test-nuclear-fuel", fuel_value = 9.7e6,
    burnt_result = {name = "test-spent-fuel"}}}}
  power_member("boiler", {get_max_energy_usage = function() return 9.7e6 / 60 end,
    heat_energy_source_prototype = {}, target_temperature = 500,
    fluidbox_prototypes = {fluidbox("input", water), fluidbox("output", steam)}}, records[6])
  local turbine = power_member("generator", {get_max_energy_production = function() return 1.94e6 / 60 end,
    get_fluid_usage_per_tick = function() return 20 / 60 end, maximum_temperature = 500,
    fluidbox_prototypes = {fluidbox("input", steam)}}, records[7])
  turbine.energy_generated_last_tick = 0.97e6 / 60
  power_ports(records[5], {fuel}, {Power.heat, spent})
  power_ports(records[6], {Power.heat, "fluid/water"}, {"fluid/steam"})
  power_ports(records[7], {"fluid/steam"}, {Power.electricity})
  game.surfaces[2] = { index = 2, name = "Other surface" }
  record(54, 2, 2)
  storage.production_cells = { records = records, drafts = {}, deletions = {}, next_id = 55 }
  Cells.reindex()
  local throughput = 0.5
  Flow.measured_rates = function(cell, period, exclusive)
    local count = 0
    for key in pairs(cell.members) do
      if not (exclusive and (cell.id == 1 or cell.id == 2) and key == shared_unit) then count = count + 1 end
    end
    return { ["copper-cable"] = { normal = count * throughput, bonus = 0 } }, period, period
  end
  Cells.step_members = function(cell, scan, limit, visit)
    local remaining, done = old.members(cell, scan, limit, visit)
    visits = visits + limit - remaining
    return remaining, done
  end
  local expected
  SK.fill = function(player, c, chart, w, h, full, only_auto, graph, ...)
    if graph and graph.overview and expected then
      same(graph.nodes, expected.nodes, "Nodes")
      same(graph.links, expected.links, "Links")
      same(graph.columns, expected.columns, "Columns")
      same(graph.cell_returns, expected.cell_returns, "Returns")
      same(graph.ratio, expected.ratio, "Ratio")
      assert(graph.overlap == expected.overlap and graph.seconds == expected.seconds)
      expected = nil
    end
    return old.fill(player, c, chart, w, h, full, only_auto, graph, ...)
  end

  storage.ui[index] = { tab_id = "balance", period = 60, period_default_10m = true }
  p.surface, game.tick_paused = surface, false
  game.tick = math.floor(game.tick / 60) * 60
  UI.open(p)
  local function frame() return screen.ssk_main end
  local function tabs() return frame().ssk_inner.ssk_tabs end
  local function cell_content() return tabs().content_cells end
  local function plot() return CellUI.plot(cell_content()) end
  local function canvas() return plot() and plot().ssk_sp and plot().ssk_sp.ssk_canvas end
  local function sidebar() return cell_content().ssk_cell_split.ssk_cell_sidebar end
  local function rows()
    return sidebar().ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
  end
  local function data_job()
    return storage.cell_overviews and storage.cell_overviews.jobs[index]
  end
  local function draw_job()
    return storage.sk_draws and storage.sk_draws.jobs[index]
  end
  local function switch(id)
    local pane = tabs()
    for i, tab in ipairs(pane.tags.ssk_tab_ids) do if tab == id then pane.selected_tab_index = i end end
    handlers.on_gui_selected_tab_changed{ player_index = index, element = pane }
    assert(storage.ui[index].tab_id == id)
  end
  local function tick()
    reads, visits, generation_reads = 0, 0, 0
    game.tick = game.tick + 1
    UI.step_chart_draws(game.tick)
    assert(reads + visits + generation_reads <= Flow.MEMBER_BUDGET,
      "Crafting and power validation/rate reads must share the per-tick limit")
  end
  local function until_idle()
    local steps = 0
    while data_job() or draw_job() or SK.retiring(index) do
      tick()
      steps = steps + 1
      assert(steps < 700, "Cells overview failed to settle")
    end
    return steps
  end
  local function wait_for_paint()
    for _ = 1, 500 do
      tick()
      local job = draw_job()
      if job and job.plot.progress and job.plot.progress > 0 then return job end
    end
    error("Cells never yielded during paint")
  end
  local function select_cell(id)
    local state = storage.ui[index].cells
    for i, entry in ipairs(state.nav_rows) do
      if entry.id == id then
        local list = rows()
        list.selected_index = i
        handlers.on_gui_selection_state_changed{ player_index = index, element = list }
        return
      end
    end
    error("Cell missing from immediate sidebar")
  end
  local function mode(which)
    local title = plot().parent.parent.ssk_cell_toolbar.ssk_cell_title
    local element = title.ssk_cell_mode
    element.switch_state = which
    handlers.on_gui_switch_state_changed{ player_index = index, element = element }
  end
  local function period(value)
    local picker = frame().ssk_window_bar.ssk_period_picker
    for i, seconds in ipairs(TREQ("scripts.sampler").PERIODS) do
      if seconds == value then picker.selected_index = i end
    end
    handlers.on_gui_selection_state_changed{ player_index = index, element = picker }
  end

  local function material(key, side) return key .. "#surface-1-" .. side end
  local function cell(id) return "recipe/cell-" .. id end
  local function rate(graph, from, to, amount)
    local link = assert(graph.links[from .. ">" .. to], from .. " → " .. to)
    assert(math.abs(link.rate - amount) < 1e-9, from .. " → " .. to .. " has rate " .. link.rate)
  end
  local function electricity(id)
    local output = material(Power.electricity, "output")
    return id and output .. "-cell:" .. id .. ":prod" or output
  end
  local function no_electric_export(graph, id, message)
    for _, link in pairs(graph.links) do
      assert(link.from ~= cell(id) or graph.nodes[link.to].group_key ~= Power.electricity, message)
    end
  end
  local heat, steam_output = material(Power.heat, "output"), material("fluid/steam", "output")
  local function check_root(graph, mode)
    rate(graph, cell(3), electricity(3), 4)
    rate(graph, cell(4), electricity(4), 0.325)
    rate(graph, cell(5), heat, 9.7)
    rate(graph, heat, cell(6), 9.7)
    rate(graph, material(fuel, "input"), cell(5), 1)
    rate(graph, cell(5), material(spent, "output"), 1)
    rate(graph, material("fluid/water", "input"), cell(6), 100)
    rate(graph, cell(6), steam_output, 100)
    rate(graph, steam_output, cell(7), mode == "capacity" and 20 or 10)
    rate(graph, cell(7), electricity(7), mode == "capacity" and 1.94 or 0.97)
    for _, id in ipairs({3, 4, 7}) do
      local output = graph.nodes[electricity(id)]
      assert(output.sprite == "tooltip-category-electricity" and output.cons == 0)
    end
  end
  local capacity_scope = { mode = "capacity", period = 60, surface = 1 }
  local capacity_graph = Flow.build(nil, capacity_scope)
  check_root(capacity_graph, "capacity")
  local build, staged_graph = Flow.start_overview(nil, capacity_scope)
  for _ = 1, 500 do
    reads, visits, generation_reads = 0, 0, 0
    staged_graph = Flow.step_overview(build, 72)
    assert(reads + visits + generation_reads <= 72)
    if staged_graph then break end
  end
  assert(staged_graph)
  same(staged_graph.links, capacity_graph.links, "Staged capacity power links")
  records[7].ports.outputs[Power.electricity] = nil
  no_electric_export(Flow.build(nil, capacity_scope), 7, "Overview honors saved power ports")
  records[7].ports.outputs[Power.electricity] = true

  do
    local transferred = record(55, 0, 1)
    power_ports(transferred, {}, {Power.electricity})
    local other_force = {index = 2, name = "Other force", valid = true}
    local function add_machine()
      local member = machine(1)
      transferred.members[member.unit_number] = member
      return member
    end
    local retained = add_machine()
    local craft_force, craft_surface = add_machine(), add_machine()
    local solar_force, solar_surface = solar(2e6, transferred), solar(3e6, transferred)
    solar(1e6, transferred)
    local work = Flow.start_overview(nil, capacity_scope, {transferred.id})
    assert(not Flow.step_overview(work, 54) and work.phase == "members" and work.at == 2)
    local scanned = assert(work.rows[transferred.id])
    assert(scanned.members[craft_force.unit_number] and scanned.members[craft_surface.unit_number]
      and scanned.power_members[solar_force.unit_number] and scanned.power_members[solar_surface.unit_number])

    game.tick = game.tick + 1
    craft_force.force, solar_force.force = other_force, other_force
    craft_surface.surface_index, solar_surface.surface_index = 2, 2
    reads, generation_reads = 0, 0
    local graph
    for _ = 1, 5 do
      graph = Flow.step_overview(work, Flow.MEMBER_BUDGET)
      if graph then break end
      game.tick = game.tick + 1
    end
    assert(graph, "The overview must finish after the ownership changes")
    assert(reads == 1 and generation_reads == 1, "The deferred rate phase must only read equipment still in scope")
    local craft_rate = retained.crafting_speed * 2 / storage.graph.recipes["copper-cable"].energy
    rate(graph, cell(transferred.id), material("item/copper-cable", "output"), craft_rate)
    rate(graph, cell(transferred.id), electricity(), 1)
    records[transferred.id] = nil
  end

  expected = Flow.build(nil, { mode = "measured", period = 60, surface = 1 })
  check_root(expected, "measured")
  local expected_size = 0
  for _ in pairs(expected.nodes) do expected_size = expected_size + 1 end
  assert(expected_size >= 44 and expected.overlap)
  reads, visits = 0, 0
  switch("cells")
  assert(reads == 0 and visits == 0 and data_job() and #rows().items == 46,
    "Click must show the full sidebar before the first member or recipe read")
  local draw = wait_for_paint()
  assert(not expected and draw.cell_overview and draw.progress.valid and not draw.pane.visible,
    "The draw must yield with the sidebar in place and the partial plot hidden")
  assert(until_idle() > 1 and canvas() and #canvas().children > 100)

  local saved = canvas()
  switch("balance")
  reads, visits = 0, 0
  switch("cells")
  assert(canvas() == saved and not data_job() and not draw_job() and reads == 0 and visits == 0,
    "A fresh overview must return without rebuilding")
  switch("balance")
  game.tick = game.tick + 310
  throughput = 0.75
  switch("cells")
  assert(data_job() and data_job().only_auto and canvas() == saved and saved.visible ~= false,
    "An aged overview should refresh behind the visible cached chart")
  local buffered = wait_for_paint()
  assert(buffered.buffered and canvas() == saved, "Auto refresh must hide only the replacement while painting")
  switch("balance")
  assert(not data_job() and not draw_job() and not buffered.canvas.visible)
  until_idle()
  assert(not buffered.canvas.valid and saved.valid)
  switch("cells")
  until_idle()

  -- Modify a cell while the overview is parked, then delete it while the next
  -- revision's data is in flight. The retired plot must never be republished.
  saved = canvas()
  switch("balance")
  records[1].name = "Renamed work cell"
  Cells.reindex()
  switch("cells")
  assert(data_job() and canvas() ~= saved and not saved.visible)
  local obsolete = data_job()
  records[1] = nil
  Cells.reindex()
  until_idle()
  assert(not obsolete.progress.valid and not saved.valid and not canvas())
  UI.auto_refresh()
  assert(data_job() and #rows().items == 45)
  local building = data_job()
  select_cell(2)
  assert(not data_job() and not draw_job() and not building.progress.valid and #canvas().children > 0,
    "Selecting a small cell must cancel the overview immediately")

  select_cell(nil)
  draw = wait_for_paint()
  select_cell(2)
  assert(not draw_job() and not draw.progress.valid and not draw.canvas.visible)
  until_idle()
  assert(not draw.canvas.valid and canvas().valid)
  select_cell(nil)
  building = assert(data_job())
  mode("right")
  assert(data_job() and data_job() ~= building and not building.progress.valid)
  assert(data_job().scope.mode == "capacity")
  draw = wait_for_paint()
  mode("left")
  assert(not draw_job() and not draw.progress.valid and data_job().scope.mode == "measured")
  draw = wait_for_paint()
  period(600)
  assert(not draw_job() and not draw.progress.valid and data_job().scope.period == 600)

  local active = assert(data_job())
  p.surface = game.surfaces[2]
  UI.on_surface_changed(p)
  assert(not data_job() and not active.progress.valid and canvas() and #rows().items == 2)
  p.surface = surface
  UI.on_surface_changed(p)
  assert(data_job())
  draw = wait_for_paint()
  UI.close(p)
  assert(not data_job() and not draw_job() and not draw.progress.valid and not frame().visible)
  until_idle()
  assert(not draw.canvas.valid)
  UI.open(p)
  assert(data_job(), "Opening a canceled overview must start a fresh job")
  local closing = data_job()
  UI.close(p)
  assert(not data_job() and not closing.progress.valid)

  game.tick_paused = true
  UI.open(p)
  assert(not data_job() and not draw_job() and canvas() and #canvas().children > 100,
    "A paused game must build and draw synchronously")
  game.tick_paused = false
  expected = Flow.build(parent.id, { mode = "measured", period = 600, surface = 1 })
  assert(expected.overlap and expected.nodes[cell(46)] and expected.nodes[cell(47)] and expected.nodes[cell(parent.id)])
  rate(expected, cell(parent.id), electricity(parent.id), 4)
  rate(expected, cell(46), electricity(46), 2)
  no_electric_export(expected, 47, "Siblings leave shared power equipment to the parent remainder")
  power_reads = 0
  select_cell(parent.id)
  assert(data_job() and data_job().build.parent == parent.id and power_reads == 0,
    "The parent overview must defer its full-speed power draw scan")
  assert(until_idle() > 1 and not expected and canvas().valid)
  local draw_label = plot().parent.parent.ssk_cell_toolbar.ssk_cell_title.ssk_cell_power_draw
  assert(power_reads == 1 and draw_label.visible and LOC(draw_label.caption):find("60 kW", 1, true))
  mode("right")
  expected = Flow.build(parent.id, { mode = "capacity", period = 600, surface = 1 })
  rate(expected, cell(parent.id), electricity(parent.id), 4)
  rate(expected, cell(46), electricity(46), 2)
  assert(until_idle() > 1 and not expected and canvas().valid)

  UI.close(p, true)
  SK.fill, Flow.measured_rates, Cells.step_members = old.fill, old.measured, old.members
  storage.production_cells, storage.cell_units, storage.cell_shared_units = old.cells, old.units, old.shared
  storage.ui[index], game.tick, game.tick_paused, p.surface, game.surfaces[2] =
    old.us, old.tick, old.paused, old.surface, old.surface2
  print("CELLS OVERVIEW OK: bounded crafting and power, saved ports, subdivision remainder, staged equivalence and lifecycle")
end
