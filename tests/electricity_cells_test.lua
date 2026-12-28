local handlers, event_filters = ...
local Cells = TREQ("scripts.cells")
local Electricity = TREQ("scripts.electricity")
local ElectricityBalance = TREQ("scripts.electricity_balance")
local CellsUI = TREQ("scripts.cells_ui")
local Outlines = TREQ("scripts.cell_outlines")
local Sampler = TREQ("scripts.sampler")
local Layout = TREQ("scripts.transfer_history_layout")
local Selection = TREQ("shared.cell_selection")
local UI = TREQ("scripts.ui")

local player, surface = game.get_player(1), game.surfaces[1]
local old_cells, old_units, old_shared = storage.production_cells, storage.cell_units, storage.cell_shared_units
local old_rail, old_ui, old_tick = storage.cell_rail, storage.ui, game.tick
local old_cursor, old_clear, old_translate, old_print = player.cursor_stack, player.clear_cursor, player.request_translation, player.print
storage.production_cells, storage.cell_units, storage.cell_shared_units, storage.cell_rail, storage.ui = nil, nil, nil, nil, {}
player.cursor_stack = { valid_for_read = true, clear = function() player.cursor_stack.name = nil end }
player.cursor_stack.set_stack = function(stack) player.cursor_stack.name = stack.name; return true end
player.clear_cursor = function() player.cursor_stack.clear(); return true end
player.request_translation = function() return 1 end
player.print = function() end

local unit = 776000
local function entity(kind, x, site)
  unit = unit + 1
  return { valid = true, type = kind, name = kind, unit_number = unit, surface = site or surface, force = player.force,
    position = { x = x, y = 0.5 }, tile_width = 2, tile_height = 2,
    prototype = { name = kind, localised_name = kind, get_max_energy_production = function() return 1000 end } }
end

local function click(action, id)
  assert(Cells.on_click(player, { tags = { ssk_cell = action, cell_id = id } }))
end

local function drag(entities, tool)
  player.cursor_stack.name = tool or Selection.tool
  handlers.on_player_selected_area { player_index = player.index, item = player.cursor_stack.name,
    surface = player.surface, entities = entities }
  return storage.production_cells.drafts[player.index]
end

local function cell_name_column()
  return player.gui.screen[Cells.NAME].ssk_cell_panel.ssk_cell_form.ssk_cell_name_column
end

local function save(name)
  local draft = storage.production_cells.drafts[player.index]
  local id = draft.id or storage.production_cells.next_id
  cell_name_column().ssk_cell_name.text = name
  click("save")
  return assert(storage.production_cells.records[id])
end

local function views()
  return player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split.ssk_cell_views
end

local function power_body()
  return views().ssk_cell_power.ssk_cell_power_body
end

local function power_cards_parent(body)
  return body.ssk_cell_power_cards or body.ssk_cell_power_stack
end

local function power_preview(body)
  return body.ssk_cell_power_preview or body.ssk_cell_power_stack.ssk_cell_power_preview
end

local function power_controls(preview)
  return preview.ssk_cell_power_preview_bar.ssk_cell_power_preview_controls
end

local function check_section_divider(content, section, visible)
  local divider = content[section .. "_divider"]
  assert(divider.type == "line" and divider.direction == "horizontal" and divider.style.height == 8
    and divider.style.horizontally_stretchable and divider.visible == visible, section)
  assert(divider.get_index_in_parent() + 1 == content[section].get_index_in_parent(), section)
end

local function select_view(id)
  for index, view in ipairs(views().tags.view_ids) do
    if view == id then
      views().selected_tab_index = index
      handlers.on_gui_selected_tab_changed { player_index = player.index, element = views() }
      return
    end
  end
  error("Missing Cells view " .. id)
end

local function view_is(id)
  assert(views().tags.view_ids[views().selected_tab_index] == id)
end

local solar = entity("solar-panel", 5.5)
local accumulator = entity("accumulator", 9.5)
accumulator.energy, accumulator.electric_buffer_size = 2000, 5000
local tank = entity("storage-tank", 12.5)
local foreign = entity("burner-generator", 15.5)
foreign.force = { name = "other" }
assert(not drag {tank, foreign}, "A loose tank and foreign generator must not create a cell")
local draft = assert(drag {solar, accumulator, tank})
assert(not next(draft.members) and draft.power_members[solar.unit_number] == solar
  and draft.power_members[accumulator.unit_number] == accumulator and not draft.power_members[tank.unit_number])
assert(Sampler.current_recipe(solar) == nil, "Solar entities must never enter recipe lookup")
assert(LOC(cell_name_column().ssk_cell_type_preview.caption):find("1 generator", 1, true))
local panel = player.gui.screen[Cells.NAME].ssk_cell_panel
local editor_equipment = assert(panel.ssk_cell_power_equipment)
local editor_equipment_list = editor_equipment.children[2]
assert(editor_equipment.type == "flow" and editor_equipment.style.vertical_spacing == 0
  and editor_equipment.children[1].style.name == "subheader_frame")
assert(editor_equipment_list.style.padding == 8 and editor_equipment_list.children[1].style.maximal_width == 348
  and LOC(editor_equipment_list.children[1].caption) == "Generators: 1 (60 kW rated)")
local name_fields = cell_name_column()
assert(name_fields.children[3].style.top_margin == 4 and name_fields.ssk_cell_type.style.horizontally_stretchable)
assert(name_fields.ssk_cell_name.style.horizontally_stretchable and name_fields.ssk_cell_name.style.maximal_width == 0,
  "Cell name and Type must both stretch across the name column")
assert(panel.ssk_cell_form.ssk_cell_item_column.ssk_cell_display_item.sprite == "tooltip-category-electricity")
assert(draft.ports.outputs["electricity/power"] and draft.display_item == "electricity/power")
local plant = save("Solar plant")
assert(plant.generator_count == 1 and Cells.power_type(plant) == "electricity" and not plant.type_override)
assert(not storage.cell_units and not next(plant.ports.inputs) and plant.ports.outputs["electricity/power"])
local center = CellsUI.area(plant)
assert(center and center.x == 7.5, "The map must include the selected power entities")

UI.show_cell(player, plant.id)
assert(table.concat(views().tags.view_ids, ",") == "flow,power,map")
assert(views().ssk_cell_power_tab.tooltip[1] == "production-flow.elec-cell-power-tab-tip")
local function sidebar_label()
  local list = views().parent.ssk_cell_sidebar.ssk_cell_list_scroll.ssk_cell_list_line.ssk_cell_list
  return list.items[list.selected_index]
end
assert(sidebar_label() == Cells.POWER_BADGE .. "Solar plant", "The default electricity icon appears once")
plant.display_item = "item/iron-plate"
UI.refresh(player, true)
assert(sidebar_label() == "[img=item/iron-plate] Solar plant", "An explicit display item takes the badge's place")
plant.display_item = "electricity/power"
UI.refresh(player, true)
view_is("power")
local power_panel = views().ssk_cell_power
local power_bar = power_panel.ssk_cell_power_bar
assert(power_panel.spec.style == "inside_deep_frame" and power_panel.style.padding == 8)
assert(views().ssk_cell_chart.style.padding == 8 and views().ssk_cell_map.style.padding == 8)
local function check_toolbar(bar, title)
  assert(bar.spec.style == "subheader_frame" and bar.direction == "horizontal" and bar.style.height == 36
    and bar.style.vertical_align == "center" and bar.style.top_padding == 0 and bar.style.bottom_padding == 0)
  assert(title.style.vertical_align == "center" and title.style.vertically_stretchable == false)
end
assert(power_bar.style.bottom_margin == 8)
local solar_title = power_bar.ssk_cell_power_title
check_toolbar(power_bar, solar_title)
assert(solar_title.direction == "horizontal" and solar_title.style.horizontal_spacing == 4
  and solar_title.ssk_cell_power_type.style.left_margin == 8
  and solar_title.style.vertical_align == "center")
assert(solar_title.ssk_cell_trail.children[1].tags.cell_id == 0)
assert(not solar_title.ssk_cell_power_jump)
assert(LOC(solar_title.ssk_cell_power_type.caption) == "Electricity production")
local wide_body = power_body()
local wide_column = assert(wide_body.ssk_cell_power_cards)
local overview = power_preview(wide_body)
local controls = power_controls(overview)
local camera = overview.ssk_cell_power_camera
local body_width, body_height = power_panel.style.width - 16, power_panel.style.height - 16 - 36 - 8
local left_w = math.floor((body_width - 8) * 0.48)
local right_w = body_width - 8 - left_w
assert(wide_body.parent == power_panel and wide_body.type == "flow" and wide_body.direction == "horizontal"
  and wide_body.style.width == body_width and wide_body.style.height == body_height
  and body_width >= 820 and wide_body.style.padding == 0 and wide_body.style.horizontal_spacing == 8)
assert(not wide_body.ssk_cell_power_cards_scroll and wide_column.type == "flow" and wide_column.direction == "vertical"
  and wide_column.style.vertical_spacing == 8
  and wide_column.style.width == left_w and wide_column.style.height == body_height and wide_column.style.padding == 0)
assert(wide_body.children[1] == wide_column and wide_body.children[2] == overview
  and overview.spec.style == "inside_deep_frame" and overview.style.padding == 0
  and overview.style.width == right_w and overview.style.height == body_height)
local function check_card_header(header)
  assert(header.spec.style == "shallow_frame" and header.direction == "horizontal"
    and header.style.height == Layout.STRIP_HEIGHT and header.style.padding[1] == 0 and header.style.padding[2] == 12
    and header.style.horizontally_stretchable and header.style.vertical_align == "center")
end
check_card_header(overview.ssk_cell_power_preview_bar)
assert(controls.direction == "horizontal" and controls.style.horizontal_spacing == 8
  and LOC(controls.children[1].caption) == "Map overview")
assert(controls.children[3].caption[1] == "production-flow.elec-power-map-zoom" and LOC(controls.children[3].caption) == "Zoom")
assert(controls.ssk_cell_power_jump.tags.ssk_ui == "cell_jump" and controls.ssk_cell_power_jump.sprite == "utility/map")
assert(camera.type == "camera" and camera.style.width == right_w - 4 and camera.style.vertically_stretchable
  and camera.style.minimal_height == 90 and camera.style.natural_height == 90
  and camera.visible and camera.surface_index == plant.surface_index and not overview.ssk_cell_power_preview_empty.visible)
local outlines = assert(Outlines.current(player.index, "map"))
assert(#outlines.objects > 0 and outlines.objects[1].a.players[1] == player)
local solar_cards = wide_column.ssk_power_cards
local generation_card, storage_card = solar_cards.ssk_power_generation, solar_cards.ssk_power_storage
local solar_generation = generation_card.ssk_power_card_scroll.ssk_power_card_content
local solar_storage = storage_card.ssk_power_card_scroll.ssk_power_card_content
assert(LOC(generation_card.ssk_power_card_header.ssk_power_card_title.caption) == "Generation")
assert(solar_cards.direction == "vertical" and solar_cards.style.vertical_spacing == 8)
for _, card in ipairs(solar_cards.children) do
  assert(card.spec.style == "inside_deep_frame" and card.style.padding == 0)
  check_card_header(card.ssk_power_card_header)
  local scroll = card.ssk_power_card_scroll
  assert(scroll.type == "scroll-pane" and scroll.style.name == "naked_scroll_pane" and scroll.parent == card
    and card.children[1] == card.ssk_power_card_header and card.children[2] == scroll
    and scroll.horizontal_scroll_policy == "never" and scroll.style.padding == 0 and scroll.style.horizontally_stretchable)
  local content = scroll.ssk_power_card_content.style
  assert(content.padding[1] == 8 and content.padding[2] == 12 and #content.padding == 2
    and content.vertical_spacing == 8 and content.horizontally_stretchable)
end
local full_width = left_w
local function check_card_size(card, width, min_height, max_height, stretch, stretch_scroll, scrolls)
  local style, scroll = card.style, card.ssk_power_card_scroll
  assert(style.width == width and style.minimal_height == min_height and style.maximal_height == max_height
    and style.vertically_stretchable == stretch and style.vertically_squashable == stretch, card.name)
  assert(scroll.style.minimal_height == 0 and scroll.style.vertically_stretchable == stretch_scroll
    and scroll.style.vertically_squashable == stretch_scroll, card.name)
  assert(scroll.vertical_scroll_policy == (scrolls and "auto" or "dont-show-but-allow-scrolling")
    and scroll.ssk_power_card_content.style.width == width - (scrolls and 12 or 0), card.name)
end
assert(storage_card.visible and not solar_generation.ssk_power_empty.visible)
assert(solar_cards.style.width == full_width and solar_cards.style.minimal_height == body_height
  and solar_cards.style.maximal_height == body_height)
check_card_size(generation_card, full_width, 0, 0, false, false, false)
check_card_size(storage_card, full_width, 0, 0, true, true, false)
assert(solar_generation.ssk_power_summary.children[4].caption[1] == "production-flow.elec-bal-unavailable")
assert(not solar_generation.ssk_power_generation_load.visible)
check_section_divider(solar_generation, "ssk_power_grids", false)
check_section_divider(solar_generation, "ssk_power_generators", true)
check_section_divider(solar_generation, "ssk_power_consumers", false)
check_section_divider(solar_storage, "ssk_power_thermal", false)
local generators = solar_generation.ssk_power_generators
local equipment = generators.ssk_power_rows.children
assert(generators.ssk_power_columns.style.name == "ssk_balance_grid"
  and generators.ssk_power_rows.style.name == "ssk_striped_rows"
  and generators.ssk_power_columns.children[3].style.name == "semibold_label"
  and LOC(generators.ssk_power_columns.children[3].caption) == "Rated power"
  and generators.ssk_power_columns_divider.type == "line")
assert(generators.ssk_power_rows.style.vertical_spacing == 0 and #equipment == 3
  and LOC(equipment[1].caption) == "[entity=solar-panel] solar-panel" and equipment[3].caption == "60 kW"
  and equipment[3].style.single_line and equipment[3].style.width == generators.ssk_power_columns.children[3].style.width
  and equipment[2].style.width == generators.ssk_power_columns.children[2].style.width)
assert(solar_storage.ssk_power_charge.value == 0.4)
assert(LOC(solar_storage.ssk_power_accumulators.children[2].caption) == "2 kJ / 5 kJ (40%)")
accumulator.energy = 3500
UI.refresh(player, true)
assert(power_body() == wide_body and wide_column.ssk_power_cards == solar_cards and solar_storage.ssk_power_charge.value == 0.7)
accumulator.valid = false
UI.refresh(player, true)
assert(wide_column.ssk_power_cards == solar_cards and not storage_card.visible and camera.visible)
assert(not solar_generation.ssk_power_empty.visible)
check_card_size(generation_card, full_width, body_height, body_height, false, true, false)
assert(LOC(generation_card.ssk_power_card_header.ssk_power_card_title.caption) == "Generation")
accumulator.valid, solar.valid = true, false
UI.refresh(player, true)
assert(not generation_card.visible and storage_card.visible)
check_card_size(storage_card, full_width, body_height, body_height, false, true, false)
assert(not solar_generation.ssk_power_empty.visible)
local members = { members = {}, power_members = {}, surface_index = plant.surface_index, type_override = "electricity" }
Electricity.render_cell(wide_column, members, full_width, {})
assert(not solar_cards.ssk_power_storage.visible and solar_generation.ssk_power_empty.visible)
assert(LOC(solar_cards.ssk_power_generation.ssk_power_card_header.ssk_power_card_title.caption) == "Power")
solar.valid = true

do
  -- Include the divider and its extra 8 px flow gap at the exact scrollbar threshold.
  local generator = { surface_index = plant.surface_index, power_members = { [solar.unit_number] = solar } }
  local summary, divider, equipment, partial_note = 48, 8, 24 + 33 + 24, 40
  local height = Layout.STRIP_HEIGHT + 16 + 3 * 8 + summary + divider + equipment + partial_note + 8
  Electricity.render_cell(wide_column, generator, full_width, {}, height)
  check_card_size(generation_card, full_width, height, height, false, true, false)
  Electricity.render_cell(wide_column, generator, full_width, {}, height - 1)
  check_card_size(generation_card, full_width, height - 1, height - 1, false, true, true)
  Electricity.render_cell(wide_column, members, full_width, {{ row_caption = "Grid only" }})
  assert(solar_generation.ssk_power_grids.visible)
  check_section_divider(solar_generation, "ssk_power_grids", false)
  check_section_divider(solar_generation, "ssk_power_generators", false)
  check_section_divider(solar_generation, "ssk_power_consumers", false)
end

do
  local many_grids = {}
  for i = 1, 40 do many_grids[i] = { row_caption = "Grid " .. i, generated_w = 1000, satisfaction = 0.5 } end
  Electricity.render_cell(wide_column, plant, full_width, many_grids, body_height)
  check_card_size(generation_card, full_width, 0, 0, true, true, true)
  check_card_size(storage_card, full_width, 0, math.floor((body_height - 8) / 2), false, false, false)
  assert(storage_card.visible and wide_column.style.width == left_w and overview.style.width == right_w)

  local tall_storage = { surface_index = plant.surface_index, power_members = {} }
  for i = 1, 30 do
    local pipe = entity("heat-pipe", i)
    pipe.name = "heat-pipe-" .. i
    tall_storage.power_members[pipe.unit_number] = pipe
  end
  Electricity.render_cell(wide_column, tall_storage, full_width, {{ row_caption = "Grid only" }}, body_height)
  check_card_size(generation_card, full_width, 0, math.floor((body_height - 8) / 2), false, false, false)
  check_card_size(storage_card, full_width, 0, 0, true, true, true)

  Electricity.render_cell(wide_column, plant, full_width, many_grids, 201)
  check_card_size(generation_card, full_width, 96, 96, false, true, true)
  check_card_size(storage_card, full_width, 97, 97, false, true, true)

  UI.refresh(player, true)
  assert(wide_column.ssk_power_cards == solar_cards)
  check_card_size(generation_card, full_width, 0, 0, false, false, false)
  check_card_size(storage_card, full_width, 0, 0, true, true, false)
end

local positions = plant.positions
plant.positions = {}
UI.refresh(player, true)
assert(not camera.visible and overview.ssk_cell_power_preview_empty.visible and not controls.ssk_cell_power_zoom.enabled
  and not controls.ssk_cell_power_fit.enabled and not controls.ssk_cell_power_jump.enabled)
assert(not overview.ssk_cell_power_preview_empty.style.single_line
  and overview.ssk_cell_power_preview_empty.style.maximal_width == right_w - 16)
plant.positions = positions
local x = solar.position.x
solar.position.x = x - 80
UI.refresh(player, true)
local fitted_center, tiles_w, tiles_h = CellsUI.area(plant)
local fit = math.max(CellsUI.ZOOM_MIN, CellsUI.FIT_MARGIN * math.min(CellsUI.FIT_MAX,
  camera.style.width / (tiles_w * 32), (body_height - Layout.STRIP_HEIGHT - 4) / (tiles_h * 32)))
assert(camera.visible and not overview.ssk_cell_power_preview_empty.visible and controls.ssk_cell_power_zoom.enabled
  and controls.ssk_cell_power_fit.enabled and controls.ssk_cell_power_jump.enabled)
assert(camera.position[1] == fitted_center.x and camera.position[2] == fitted_center.y and camera.zoom == fit)

select_view("map")
local map = views().ssk_cell_map
local map_slider = map.ssk_cell_map_bar.ssk_cell_map_zoom
map_slider.slider_value = 0.75
handlers.on_gui_value_changed { player_index = player.index, element = map_slider }
local us = storage.ui[player.index]
local state = us.cells
local map_w, map_h = state.map_w, state.map_h
local map_view = state.maps[plant.id]
map_view.x = map_view.x + 20
select_view("power")
local slider = controls.ssk_cell_power_zoom
slider.slider_value = 1.25
handlers.on_gui_value_changed { player_index = player.index, element = slider }
assert(camera == power_preview(power_body()).ssk_cell_power_camera and camera.zoom == 1.25
  and state.power_maps[plant.id] == 1.25)
assert(state.maps[plant.id] == map_view and map_view.zoom == 0.75 and state.map_w == map_w and state.map_h == map_h)
local jump = assert(CellsUI.jump_target(player, state))
assert(jump.x == fitted_center.x and jump.y == fitted_center.y and jump.surface == plant.surface_index)
UI.refresh(player, true)
assert(camera.zoom == 1.25 and slider.slider_value == 1.25)
handlers.on_gui_click { player_index = player.index, element = controls.ssk_cell_power_fit }
assert(camera.zoom == fit and slider.slider_value == fit and not state.power_maps[plant.id] and state.maps[plant.id] == map_view)
select_view("map")
assert(map.ssk_cell_camera.zoom == 0.75 and map.ssk_cell_camera.position[1] == map_view.x)
select_view("power")
solar.position.x = x

-- Resizing the body preserves the map override and refreshes the fitted geometry.
slider.slider_value = 1.1
handlers.on_gui_value_changed { player_index = player.index, element = slider }
us.canvas_h = us.canvas_h - 40
UI.refresh(player, true)
assert(not wide_body.valid and power_body().style.height == body_height - 40
  and power_preview(power_body()).ssk_cell_power_camera.zoom == 1.1)
us.canvas_h = us.canvas_h + 40
local old_body = power_body()
old_body.destroy()
local old_panel = views().ssk_cell_power
old_panel.add { type = "scroll-pane", name = "ssk_cell_power_body", style = "naked_scroll_pane" }
old_panel.ssk_cell_power_bar.direction = "vertical"
UI.refresh(player, true)
assert(not old_panel.valid and power_body().type == "flow"
  and power_preview(power_body()).ssk_cell_power_camera.zoom == 1.1)
do
  local function check_rebuild(body)
    local container = body.parent.parent.parent.parent
    assert(CellsUI.stale_views(container))
    UI.refresh(player, true)
    local updated = power_body()
    assert(not body.valid and not CellsUI.stale_views(container) and not updated.ssk_cell_power_cards_scroll)
    return updated
  end
  local legacy = power_body()
  legacy.add { type = "scroll-pane", name = "ssk_cell_power_cards_scroll", style = "naked_scroll_pane" }
  local updated = check_rebuild(legacy)
  updated.ssk_cell_power_cards.ssk_power_cards.ssk_power_generation.ssk_power_card_scroll.destroy()
  updated = check_rebuild(updated)
  updated.ssk_cell_power_cards.destroy()
  check_rebuild(updated)
end
outlines = assert(Outlines.current(player.index, "map"))
select_view("flow")
view_is("flow")
assert(not Outlines.current(player.index, "map") and not outlines.objects[1].valid)
local old_flow_toolbar = views().ssk_cell_chart.ssk_cell_toolbar
old_flow_toolbar.direction = "vertical"
UI.refresh(player, true)
local solar_toolbar = views().ssk_cell_chart.ssk_cell_toolbar
assert(solar_toolbar ~= old_flow_toolbar, "An existing Flow toolbar must rebuild on refresh")
check_toolbar(solar_toolbar, solar_toolbar.ssk_cell_title)
assert(not solar_toolbar.ssk_cell_title.ssk_cell_power_draw.visible)
assert(not solar_toolbar.ssk_cell_title.ssk_cell_power_draw_divider.visible)

-- Register a grid through the real event wiring for the Power views.
local old_find, old_valid, old_force_index = surface.find_entities_filtered, surface.valid, player.force.index
local old_poles, old_precision = storage.balance_electricity_poles, defines.flow_precision_index
surface.valid, player.force.index = true, 1
storage.balance_electricity_poles, defines.flow_precision_index = nil, {}
local power_grid = { valid = true, flow_last_tick = {
  primary_demand = 10, primary_demand_usage = 0.75, primary_output = 10, primary_output_usage = 0.75,
  secondary_demand = 0, secondary_demand_usage = 0,
  tertiary_demand = 0, tertiary_demand_usage = 0, tertiary_output = 0, tertiary_output_usage = 0,
} }
local subnet = { valid = true, id = 99, parent_network = power_grid }
power_grid.sub_networks = { subnet }
local pole, poles = entity("electric-pole", 105.5), {}
pole.electric_network, pole.localised_name = subnet, "Substation"
surface.find_entities_filtered = function(filter)
  if filter.type == "electric-pole" then return poles end
  return old_find(filter)
end
assert(#ElectricityBalance.networks(surface, player.force) == 0)
for _, event in ipairs({ "on_built_entity", "on_robot_built_entity", "script_raised_built", "script_raised_revive",
    "on_space_platform_built_entity", "on_entity_cloned", "on_player_mined_entity", "on_robot_mined_entity",
    "on_entity_died", "script_raised_destroy", "on_space_platform_mined_entity" }) do
  local has_pole
  for _, filter in ipairs(event_filters[event]) do has_pole = has_pole or filter.type == pole.type end
  assert(has_pole, event .. " must receive pole events")
end
poles[1] = pole
handlers.on_space_platform_built_entity { entity = pole }
assert(#ElectricityBalance.networks(surface, player.force) == 1)

local machine = entity("assembling-machine", 20.5)
machine.electric_networks = { subnet }
machine.name, machine.prototype.localised_name = "assembling-machine-1", "Assembling machine 1"
machine.get_recipe = function() return nil end
machine.crafting_speed = 1
machine.prototype.electric_energy_source_prototype = { drain = 0 }
machine.prototype.get_max_energy_usage = function() return 2200 end
assert(drag {machine})
local production = save("Wires")
UI.show_cell(player, production.id)
view_is("flow")
local toolbar = views().ssk_cell_chart.ssk_cell_toolbar
local draw = toolbar.ssk_cell_title.ssk_cell_power_draw
local divider = toolbar.ssk_cell_title.ssk_cell_power_draw_divider
assert(production.electric_count == 1 and production.generator_count == 0 and production.reserve_count == 0)
assert(table.concat(views().tags.view_ids, ",") == "flow,power,map" and Cells.has_power_tab(production))
assert(toolbar.style.height == 36, "Estimated draw must fit on the existing Flow toolbar row")
assert(draw.visible and draw.tooltip and LOC(draw.caption):find("132 kW", 1, true))
assert(divider.visible and divider.direction == "vertical" and divider.type == "line")
assert(divider.get_index_in_parent() == draw.get_index_in_parent() + 1
  and toolbar.ssk_cell_title.ssk_cell_mode.get_index_in_parent() == divider.get_index_in_parent() + 1)
select_view("power")
local demand_body = power_body()
local demand_cards = power_cards_parent(demand_body).ssk_power_cards
local demand_card = demand_cards.ssk_power_generation
local demand = demand_card.ssk_power_card_scroll.ssk_power_card_content
assert(LOC(demand_card.ssk_power_card_header.ssk_power_card_title.caption) == "Demand")
assert(demand_card.visible and not demand_cards.ssk_power_storage.visible and not demand.ssk_power_generators.visible)
check_card_size(demand_card, power_cards_parent(demand_body).style.width, demand_body.style.height,
  demand_body.style.height, false, true, false)
assert(power_preview(demand_body).ssk_cell_power_camera.visible)
local demand_summary = demand.ssk_power_summary.children
assert(#demand_summary == 2 and LOC(demand_summary[1].caption) == "Estimated full-speed draw"
  and demand_summary[2].caption == "132 kW")
local consumers = demand.ssk_power_consumers
assert(consumers.visible and LOC(consumers.children[1].caption) == "Consumers")
assert(LOC(consumers.ssk_power_rows.children[1].caption) == "[entity=assembling-machine-1] Assembling machine 1")
assert(consumers.ssk_power_rows.children[3].caption == "132 kW")
local connected = demand.ssk_power_grids
local connected_rows = connected.ssk_power_rows.children
assert(connected.visible and LOC(connected.children[1].caption) == "Connected grids" and #connected_rows == 3)
check_section_divider(demand, "ssk_power_grids", true)
check_section_divider(demand, "ssk_power_generators", false)
check_section_divider(demand, "ssk_power_consumers", true)
assert(LOC(connected_rows[1].caption):find("Grid 99", 1, true) and connected_rows[3].tags.cell == production.id)
select_view("flow")
machine.get_recipe = function() return { name = "copper-cable" } end

local turbine = entity("generator", 24.5)
turbine.energy_generated_last_tick = 375
local heat = { entity("reactor", 28.5), entity("heat-pipe", 32.5), entity("boiler", 36.5) }
click("edit", production.id)
click("add")
draft = assert(drag {turbine, tank, heat[1], heat[2], heat[3]})
for _, equipment in ipairs({turbine, tank, heat[1], heat[2], heat[3]}) do
  assert(draft.power_members[equipment.unit_number] == equipment and not draft.members[equipment.unit_number])
end
local dropdown = cell_name_column().ssk_cell_type
dropdown.selected_index = 2
handlers.on_gui_selection_state_changed { player_index = player.index, element = dropdown }
assert(cell_name_column().ssk_cell_type ~= dropdown and cell_name_column().ssk_cell_type.selected_index == 2)
assert(player.gui.screen[Cells.NAME].ssk_cell_panel.ssk_cell_power_equipment)
production = save("Wires and steam")
assert(production.type_override == "production" and production.generator_count == 1 and Cells.has_power(production))
assert(storage.cell_units[machine.unit_number][1] == production.id and not storage.cell_units[turbine.unit_number])

-- Explicitly linking the same tank as a rail buffer takes precedence.
local stop = entity("train-stop", 40.5)
stop.backer_name = "Steam rail buffer"
stop.get_stopped_train = function() return nil end
click("edit", production.id)
click("pick_stops")
drag({stop}, Selection.stop_tool)
click("pick_buffers", stop.unit_number)
drag({tank}, Selection.buffer_tool)
production = save("Wires and steam")
assert(production.stops[stop.unit_number].buffers[tank.unit_number] == tank and not production.power_members[tank.unit_number])
UI.show_cell(player, production.id)
assert(table.concat(views().tags.view_ids, ",") == "flow,power,map,train_stops,train_history")
assert(views().ssk_cell_train_stops.style.padding == 8 and views().ssk_cell_train_history.style.padding == 8)
view_is("flow")
views().selected_tab_index = 2
handlers.on_gui_selected_tab_changed { player_index = player.index, element = views() }
local hybrid_card = assert(power_cards_parent(power_body()).ssk_power_cards).ssk_power_generation
local hybrid = hybrid_card.ssk_power_card_scroll.ssk_power_card_content
assert(LOC(views().ssk_cell_power.ssk_cell_power_bar.ssk_cell_power_title.ssk_cell_power_type.caption) == "Hybrid")
assert(LOC(hybrid_card.ssk_power_card_header.ssk_power_card_title.caption) == "Generation and demand")
assert(hybrid.ssk_power_generation_load.value == 0.375)
assert(LOC(hybrid.ssk_power_summary.children[6].caption) == "132 kW")
assert(hybrid.ssk_power_consumers.ssk_power_rows.children[3].caption == "132 kW")

-- Parent and overlapping cells all follow a rebuilt generator, without sampler entries.
local records = storage.production_cells.records
records[10] = { id = 10, parent_id = plant.id, name = "Solar branch", surface_index = 1,
  members = {}, power_members = { [solar.unit_number] = solar } }
records[11] = { id = 11, name = "Solar overlap", surface_index = 1,
  members = {}, power_members = { [solar.unit_number] = solar } }
Cells.reindex()
assert(not Cells.valid_hierarchy(records, {id = plant.id, surface_index = 1, members = {}}))
solar.valid = false
assert(Cells.missing(plant) == 1 and Cells.power_type(plant) == "electricity")
local burner = entity("burner-generator", solar.position.x)
local allowed = false
for _, filter in ipairs(event_filters.on_built_entity) do allowed = allowed or filter.type == burner.type end
assert(allowed, "The build event filter must deliver burner generator replacements")
handlers.on_built_entity { entity = burner }
for _, record in ipairs({plant, records[10], records[11]}) do
  assert(record.power_members[burner.unit_number] == burner and Cells.missing(record) == 0)
end

local new_surface = { index = 70, name = "Moved plant" }
local moved_burner, moved_accumulator = entity("burner-generator", 55.5, new_surface), entity("accumulator", 59.5, new_surface)
handlers.on_entity_cloned { source = burner, destination = moved_burner }
handlers.on_entity_cloned { source = accumulator, destination = moved_accumulator }
burner.valid, accumulator.valid = false, false
game.tick = game.tick + 1
Cells.resolve_clones()
assert(plant.surface_index == new_surface.index and plant.power_members[moved_accumulator.unit_number] == moved_accumulator)
assert(records[10].surface_index == new_surface.index and records[10].power_members[moved_burner.unit_number] == moved_burner)
assert(records[11].surface_index == new_surface.index and records[11].positions[moved_burner.unit_number].power_kind == "burner-generator")

local spare_panel, spare_accumulator = entity("solar-panel", 80.5), entity("accumulator", 84.5)
spare_accumulator.energy, spare_accumulator.electric_buffer_size = 0, 5000
assert(drag {spare_panel, spare_accumulator})
local reserve = save("Spare power")
click("edit", reserve.id)
click("remove")
assert(drag {spare_panel})
assert(LOC(cell_name_column().ssk_cell_type_preview.caption) == "Storage only")
reserve = save("Reserve battery")
assert(Cells.power_type(reserve) == "storage" and reserve.generator_count == 0 and Cells.has_power(reserve))
UI.show_cell(player, reserve.id)
view_is("power")

local steam_tank = entity("storage-tank", 90.5)
steam_tank.fluids_count = 1
steam_tank.get_fluid = function() return { name = "steam", amount = 20, temperature = 500 } end
local heat_pipe = entity("heat-pipe", 94.5)
local old_steam, old_exchanger = prototypes.fluid.steam, prototypes.entity["heat-exchanger"]
prototypes.fluid.steam = { heat_capacity = 200, default_temperature = 15 }
prototypes.entity["heat-exchanger"] = { heat_energy_source_prototype = { min_working_temperature = 500 } }
heat_pipe.prototype.heat_buffer_prototype, heat_pipe.temperature = { specific_heat = 1000000 }, 525
assert(drag {steam_tank, heat_pipe})
local thermal = save("Thermal reserve")
assert(thermal.generator_count == 0 and Cells.power_type(thermal) == "storage" and Cells.has_power_tab(thermal))
assert(thermal.power_members[steam_tank.unit_number] == steam_tank)
UI.show_cell(player, thermal.id)
view_is("power")
local thermal_cards = power_cards_parent(power_body()).ssk_power_cards
assert(not thermal_cards.ssk_power_generation.visible and thermal_cards.ssk_power_storage.visible)
assert(#thermal_cards.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content.ssk_power_summary.children == 0)
local thermal_storage = thermal_cards.ssk_power_storage.ssk_power_card_scroll.ssk_power_card_content
check_section_divider(thermal_storage, "ssk_power_thermal", true)
assert(thermal_storage.ssk_power_thermal_reserve.children[2].caption == "1.94 MJ")
assert(LOC(thermal_storage.ssk_power_thermal_reserve.children[4].caption) == "20 @ 500.0 °C")
assert(LOC(thermal_storage.ssk_power_thermal_reserve.children[7].caption) == "Heat above 500 °C")
assert(thermal_storage.ssk_power_thermal_reserve.children[8].caption == "25 MJ")
assert(LOC(thermal_storage.ssk_power_thermal.ssk_power_rows.children[1].caption) == "[entity=heat-pipe] heat-pipe")
prototypes.fluid.steam, prototypes.entity["heat-exchanger"] = old_steam, old_exchanger
-- Power explicitly selected followed by a burner-only cell or All must fall back to Flow.
local burner_furnace = entity("furnace", 97.5)
burner_furnace.get_recipe = function() return nil end
assert(drag {burner_furnace})
local burner_cell = save("Burner furnace")
assert(burner_cell.electric_count == 0 and burner_cell.generator_count == 0 and burner_cell.reserve_count == 0)
assert(not Cells.has_power_tab(burner_cell) and not Cells.has_power_tab(nil))
UI.show_cell(player, thermal.id)
views().selected_tab_index = 2
handlers.on_gui_selected_tab_changed { player_index = player.index, element = views() }
UI.show_cell(player, burner_cell.id)
view_is("flow")
assert(table.concat(views().tags.view_ids, ",") == "flow,map")
assert(not views().ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_power_draw.visible)
UI.show_cell(player, production.id)
views().selected_tab_index = 2
handlers.on_gui_selected_tab_changed { player_index = player.index, element = views() }
view_is("power")
handlers.on_gui_click { player_index = player.index,
  element = { valid = true, tags = { ssk_ui = "cell_open", cell_id = 0 } } }
view_is("flow")
assert(table.concat(views().tags.view_ids, ",") == "flow,map,train_stops,train_history")
assert(not views().ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_power_draw.visible)
assert(not views().ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title.ssk_cell_power_draw_divider.visible)

local fusion = entity("fusion-generator", 100.5)
fusion.prototype.get_max_energy_production = function() return 500000 end
setmetatable(fusion, { __index = function(_, key)
  assert(key ~= "energy_generated_last_tick", "A fusion generator has no per-entity last-tick reading")
end })
local fusion_reactor = entity("fusion-reactor", 104.5)
fusion_reactor.prototype.electric_energy_source_prototype = { drain = 0 }
fusion_reactor.prototype.get_max_energy_usage = function() return 40000 end
local allowed_types = {}
for _, kind in ipairs(Selection.initial_types) do allowed_types[kind] = true end
assert(allowed_types[fusion.type] and allowed_types[fusion_reactor.type] and allowed_types["heat-interface"])
assert(not Selection.power_equipment["lightning-attractor"] and not allowed_types["lightning-attractor"])
draft = assert(drag {fusion, fusion_reactor})
assert(draft.power_members[fusion.unit_number] == fusion and draft.power_members[fusion_reactor.unit_number] == fusion_reactor
  and not next(draft.members))
local fusion_cell = save("Fusion plant")
local fusion_metrics = Electricity.cell(fusion_cell)
assert(Cells.power_type(fusion_cell) == "electricity" and fusion_metrics.capacity_w == 30000000)
assert(fusion_cell.generator_count == 1 and fusion_cell.reserve_count == 1)
assert(fusion_metrics.consumer_count == 1 and fusion_metrics.draw_w == 2400000)
assert(fusion_metrics.generated_w == nil and fusion_metrics.partial)
Cells.reindex()
assert(storage.production_cells.power_units[fusion_reactor.unit_number][1] == fusion_cell.id)
local replacement_reactor = entity("fusion-reactor", fusion_reactor.position.x)
replacement_reactor.prototype = fusion_reactor.prototype
fusion_reactor.valid = false
handlers.on_built_entity { entity = replacement_reactor }
assert(fusion_cell.power_members[replacement_reactor.unit_number] == replacement_reactor and Cells.missing(fusion_cell) == 0)
UI.show_cell(player, fusion_cell.id)
view_is("power")

do
  local modded_reactor = entity("fusion-reactor", 108.5)
  local record = { surface_index = fusion_cell.surface_index, power_members = { [modded_reactor.unit_number] = modded_reactor } }
  local cards = power_cards_parent(power_body())
  local metrics = Electricity.render_cell(cards, record, cards.ssk_power_cards.style.width, {})
  local storage_content = cards.ssk_power_cards.ssk_power_storage.ssk_power_card_scroll.ssk_power_card_content
  local thermal_equipment = storage_content.ssk_power_thermal
  assert(metrics.draw_w == 0 and metrics.consumer_count == 0 and not metrics.partial)
  assert(cards.ssk_power_cards.ssk_power_storage.visible and not cards.ssk_power_cards.ssk_power_generation.visible)
  assert(thermal_equipment.visible and LOC(thermal_equipment.ssk_power_rows.children[1].caption) == "[entity=fusion-reactor] fusion-reactor")
  check_section_divider(storage_content, "ssk_power_thermal", false)
end

fusion.electric_networks = { subnet }
UI.show_cell(player, fusion_cell.id, { width = 900, height = 700 })
select_view("power")
local narrow_body = power_body()
local stack = assert(narrow_body.ssk_cell_power_stack)
local narrow = stack.ssk_power_cards
local narrow_preview = power_preview(narrow_body)
local narrow_camera = narrow_preview.ssk_cell_power_camera
assert(narrow_body.type == "scroll-pane" and narrow_body.style.width < 820 and narrow_body.style.padding == 4
  and narrow_body.horizontal_scroll_policy == "never" and narrow_body.vertical_scroll_policy == "auto")
assert(stack.direction == "vertical" and stack.style.vertical_spacing == 8
  and stack.children[1] == narrow and stack.children[2] == narrow_preview)
local narrow_width = narrow_body.style.width - 8 - Layout.SCROLL_GUTTER
assert(narrow_preview.style.width == narrow_width
  and narrow_preview.style.height == math.max(220, math.floor(narrow_body.style.height * 0.48)))
assert(narrow_camera.visible and narrow_camera.style.width == narrow_width - 4 and narrow_camera.style.vertically_stretchable)
assert(LOC(power_controls(narrow_preview).children[1].caption) == "Map overview")
assert(narrow.direction == "vertical" and narrow.style.vertical_spacing == 8 and not narrow.ssk_power_storage.visible)
local narrow_generation = narrow.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content
check_card_size(narrow.ssk_power_generation, narrow_width, 0, 0, false, false, false)
check_card_size(narrow.ssk_power_storage, narrow_width, 0, 0, false, false, false)
assert(not narrow_generation.ssk_power_empty.visible and narrow.style.minimal_height == 0 and narrow.style.maximal_height == 0)
assert(LOC(narrow.ssk_power_generation.ssk_power_card_header.ssk_power_card_title.caption) == "Generation and demand")
local fusion_consumers = narrow_generation.ssk_power_consumers.ssk_power_rows.children
assert(LOC(fusion_consumers[1].caption) == "[entity=fusion-reactor] fusion-reactor" and fusion_consumers[3].caption == "2.4 MW")
do
  local inset_width = narrow_body.style.width - 8
  local _, fit_width = Electricity.render_cell(stack, plant, inset_width, {}, 800, 300)
  assert(narrow_body.vertical_scroll_policy == "dont-show-but-allow-scrolling" and fit_width == inset_width)
  assert(narrow.ssk_power_generation.visible and narrow.ssk_power_storage.visible)
  check_card_size(narrow.ssk_power_generation, fit_width, 0, 0, false, false, false)
  check_card_size(narrow.ssk_power_storage, fit_width, 0, 0, false, false, false)
end
local test_plant = { id = fusion_cell.id, surface_index = fusion_cell.surface_index,
  power_members = { [turbine.unit_number] = turbine } }
local previous_output = turbine.energy_generated_last_tick
turbine.energy_generated_last_tick = 1000
Electricity.render_cell(stack, test_plant, narrow_width, {})
local load_bar = narrow_generation.ssk_power_generation_load
local summary = narrow_generation.ssk_power_summary
assert(load_bar.visible and load_bar.type == "progressbar" and load_bar.value == 1
  and load_bar.style.horizontally_stretchable and #load_bar.children == 0)
assert(#summary.children == 6 and LOC(summary.children[5].caption) == "Output load" and summary.children[6].caption == "100%")
test_plant.power_members[fusion.unit_number] = fusion
local mixed_metrics = Electricity.render_cell(stack, test_plant, narrow_width, {})
assert(mixed_metrics.unmeasured_generators == 1 and mixed_metrics.generated_w == 60000)
assert(narrow_generation.ssk_power_partial.visible and LOC(summary.children[4].caption) == "60 kW")
assert(LOC(summary.children[4].tooltip):find("every selected generator", 1, true))
assert(not load_bar.visible and #summary.children == 4, "Mixed turbine and fusion output must not show a load percentage")
turbine.energy_generated_last_tick = previous_output
local function check_scroll_reset(body)
  local cards = power_cards_parent(body).ssk_power_cards
  local generation_scroll = cards.ssk_power_generation.ssk_power_card_scroll
  local storage_scroll = cards.ssk_power_storage.ssk_power_card_scroll
  local scroll_panes = { generation_scroll, storage_scroll }
  if body.type == "scroll-pane" then scroll_panes[#scroll_panes + 1] = body end
  for _, pane in ipairs(scroll_panes) do pane.scroll_to_element(pane.children[1]) end
  UI.refresh(player, true)
  for _, pane in ipairs(scroll_panes) do assert(pane.last_scroll_target == pane.children[1]) end
  handlers.on_gui_click { player_index = player.index,
    element = { valid = true, tags = { ssk_ui = "cell_select", cell_id = thermal.id } } }
  assert(power_body() == body and body.tags.cell == thermal.id)
  for _, pane in ipairs(scroll_panes) do assert(pane.last_scroll_target == "top") end
  handlers.on_gui_click { player_index = player.index,
    element = { valid = true, tags = { ssk_ui = "cell_select", cell_id = fusion_cell.id } } }
end
check_scroll_reset(narrow_body)
UI.show_cell(player, fusion_cell.id, { width = 1500, height = 860 })
select_view("power")
check_scroll_reset(power_body())
local grid_column = assert(power_body().ssk_cell_power_cards)
local grid_rows = grid_column.ssk_power_cards.ssk_power_generation.ssk_power_card_scroll.ssk_power_card_content.ssk_power_grids.ssk_power_rows
grid_rows.children[3].destroy()
grid_rows.children[2].destroy()
local wrong_readings = grid_rows.add { type = "sprite-button" }
local wrong_action = grid_rows.add { type = "label" }
UI.refresh(player, true)
assert(not wrong_readings.valid and not wrong_action.valid and #grid_rows.children == 3)
local label, readings, open_grid = table.unpack(grid_rows.children)
assert(readings.type == "label" and open_grid.type == "sprite-button")
assert(LOC(label.caption):find("Grid 99 (105, 0)", 1, true))
assert(readings.style.name == "label" and LOC(readings.caption) == "Satisfaction 75%\nGrid generation: 450 W")
assert(open_grid.style and open_grid.sprite == "utility/go_to_arrow" and LOC(open_grid.tooltip) == "Open grid in Balance")
Electricity.render_cell(grid_column, fusion_cell, grid_column.style.width, {{ row_caption = "Unavailable grid" }})
assert(grid_rows.children[2] == readings and readings.style.name == "grey_label"
  and readings.style.single_line and readings.style.horizontal_align == "right")
UI.refresh(player, true)
assert(grid_rows.children[1] == label and grid_rows.children[2] == readings and grid_rows.children[3] == open_grid,
  "Live refresh should retain the grid row and its action")
assert(readings.style.name == "label" and not readings.style.single_line and readings.style.horizontal_align == "right")
local links = open_grid.tags
open_grid.tags = { ssk_electricity = "open_grid", force = 2, surface = 1, cell = links.cell, anchor = links.anchor }
handlers.on_gui_click { player_index = player.index, element = open_grid }
assert(storage.ui[player.index].tab_id == "cells")
open_grid.tags = links
handlers.on_gui_click { player_index = player.index, element = open_grid }
local ui = storage.ui[player.index]
local balance = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_balance
local inspector = balance.ssk_balance_split.ssk_balance_focus.ssk_balance_inspector_tabs
assert(ui.tab_id == "balance" and ui.bal_electricity_selected and #inspector.tabs == 2)
assert(ui.bal_grid_preferences["1:1"].selected == tostring(pole.unit_number))
handlers.on_space_platform_mined_entity { entity = pole }
pole.valid, poles[1] = false, nil
assert(#ElectricityBalance.networks(surface, player.force) == 0)
handlers.on_surface_deleted { surface_index = surface.index }
assert(not storage.balance_electricity_poles[surface.index])
surface.find_entities_filtered, surface.valid, player.force.index = old_find, old_valid, old_force_index
storage.balance_electricity_poles, defines.flow_precision_index = old_poles, old_precision

Cells.cancel(player)
UI.close(player)
storage.production_cells, storage.cell_units, storage.cell_shared_units = old_cells, old_units, old_shared
storage.cell_rail, storage.ui, game.tick = old_rail, old_ui, old_tick
player.cursor_stack, player.clear_cursor, player.request_translation, player.print = old_cursor, old_clear, old_translate, old_print
print("ELECTRICITY CELLS PASS: Power map layout, fitting, zoom, outlines, card retention and Balance navigation")
