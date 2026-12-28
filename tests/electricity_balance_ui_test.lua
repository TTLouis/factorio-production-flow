local Balance = TREQ("scripts.balance")
local ElectricityBalance = TREQ("scripts.electricity_balance")
local BalanceUI = TREQ("scripts.balance_ui")
local UI = TREQ("scripts.ui")
local player = game.get_player(1)
local surface, force = player.surface, player.force
local old_valid, old_index, old_find = surface.valid, force.index, surface.find_entities_filtered
local old_rows, old_ui, old_poles = Balance.rows, storage.ui, storage.balance_electricity_poles
local old_precision = defines.flow_precision_index
defines.flow_precision_index = defines.flow_precision_index or {}
local material_key, scans, empty_scans, generator_scans = "item/iron-plate", 0, 0, 0
local generators = {}
local empty_surface = {index = 900, name = "electricity-test-empty", valid = true}
empty_surface.find_entities_filtered = function()
  empty_scans = empty_scans + 1
  return {}
end
local flow = {
  primary_demand = 10, primary_demand_usage = 0.75,
  secondary_demand = 0, secondary_demand_usage = 0,
  primary_output = 10, primary_output_usage = 0.75,
  accumulator_energy = 250, accumulator_capacity = 1000,
  tertiary_demand = 0, tertiary_demand_usage = 0, tertiary_output = 0, tertiary_output_usage = 0,
}
local grid = { valid = true, flow_last_tick = flow }
local other_grid = { valid = true, flow_last_tick = {
  primary_demand = 10, primary_demand_usage = 1, secondary_demand = 0, secondary_demand_usage = 0,
  primary_output = 10, primary_output_usage = 1,
  tertiary_demand = 0, tertiary_demand_usage = 0, tertiary_output = 0, tertiary_output_usage = 0,
} }
local sub = { valid = true, id = 8, parent_network = grid }
grid.sub_networks = { sub }
local other_sub = { valid = true, id = 12, parent_network = other_grid }
other_grid.sub_networks = { other_sub }
local pole = { valid = true, unit_number = 80, force = force, surface = surface, electric_network = sub,
  position = { x = -239.5, y = 118.5 }, localised_name = "Substation" }
local other_pole = { valid = true, unit_number = 120, force = force, surface = surface, electric_network = other_sub }
surface.find_entities_filtered = function(filter)
  if type(filter.type) == "table" then
    assert(filter.force == force)
    generator_scans = generator_scans + 1
    return generators
  end
  if filter.type ~= "electric-pole" then return old_find(filter) end
  scans = scans + 1
  return { pole, other_pole }
end
surface.valid, force.index = true, 1
game.surfaces[empty_surface.index] = empty_surface
UI.close(player, true)
storage.ui, storage.balance_electricity_poles = {}, nil
Balance.rows = function(sidx)
  if sidx == empty_surface.index then return {}, 0, {}, false, {} end
  return {{ key = material_key, status = "deficit", prod = 2, cons = 3, net = -1, netp = -1 / 3 }}, 60, {}, false, {}
end

local function find(el, predicate)
  if predicate(el) then return el end
  for _, child in ipairs(el.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end

local function click(el)
  assert(el and UI.on_click{player_index = player.index, element = el})
end

local function select_tab(tabs, index)
  tabs.selected_tab_index = index
  assert(UI.on_tab_changed{player_index = player.index, element = tabs})
end

UI.open(player, {width = 1320, height = 820})
local window = player.gui.screen.ssk_main
-- Factorio reports fixed style dimensions as the minimum dimensions.
window.style.minimal_width, window.style.minimal_height = window.style.width, window.style.height
local balance = window.ssk_inner.ssk_tabs.content_balance
local split = balance.ssk_balance_split
local right = split.ssk_balance_focus
local left = split.ssk_balance_table
local root = left.ssk_bal_root
local list = root.ssk_bal_list
local state = storage.ui[player.index]
local tabs = right.ssk_balance_inspector_tabs
local export_button = window.ssk_window_bar.ssk_export_button
local function export_file(source, format)
  return assert(find(assert(window.ssk_export), function(el)
    local tags = el.tags
    return tags.ssk_ui == "export_file" and tags.source == source and tags.format == format
  end))
end
local function current_list()
  return left.ssk_bal_root.ssk_bal_list.ssk_bal_items
end
local function action(kind, id, name)
  return find(current_list(), function(el)
    return el.tags.ssk_electricity == kind and el.tags.id == id and (not name or el.name == name)
  end)
end
local function grid_name(id)
  return assert(find(current_list(), function(el)
    return el.type == "label" and el.tags.ssk_electricity == "inspect" and el.tags.id == id
  end))
end
local function has_caption(pane, value)
  return find(pane, function(el) return el.type == "label" and LOC(el.caption) == value end)
end
local function drop_down(tag, index)
  local picker = assert(find(left.ssk_bal_root, function(el) return el.tags.ssk_ui == tag end))
  picker.selected_index = index
  assert(UI.on_selection{player_index = player.index, element = picker})
end
local items = current_list()
assert(state.bal_filter == nil or state.bal_filter == "problems")
assert(not list.ssk_electricity_row and not find(balance, function(el) return el.type == "switch" end))
assert(action("inspect", 8, "ssk_bal_inspect") and not action("inspect", 12))
assert(action("favorite", 8).sprite == "ssk-star-off", "Grids are never automatically favourited")
local grid_label = grid_name(8)
for _, access in ipairs({
  function() return grid_label.toggled end,
  function() grid_label.toggled = true end,
}) do
  local ok, err = pcall(access)
  assert(not ok and err:find("Only callable on button.", 1, true))
end
assert(LOC(grid_label.caption):find("Grid 8 (-240, 118)", 1, true) and not LOC(grid_label.caption):find("Substation", 1, true))
assert(LOC(grid_label.tooltip):find("Grid 8 · Substation (-240, 118)", 1, true) == 1)
assert(has_caption(items, "450 W") and has_caption(items, "600 W"))
assert(find(items, function(el) return el.type == "label" and LOC(el.caption):find("−150 W", 1, true) end))
assert(find(items, function(el) return el.type == "label" and LOC(el.caption):find("250 J", 1, true) end))
assert(find(items, function(el) return el.type == "label" and LOC(el.tooltip):find("Delivered 450 W / Requested 600 W", 1, true) end))
local function coloured_status(key, colour)
  local function matches(caption)
    if type(caption) ~= "table" then return false end
    if caption[1] == "production-flow.balance-formatted" then
      return caption[2] == colour and type(caption[3]) == "table" and caption[3][1] == "production-flow." .. key
    end
    for _, part in ipairs(caption) do
      if matches(part) then return true end
    end
    return false
  end
  return find(current_list(), function(el)
    return el.type == "label" and matches(el.caption)
  end)
end
assert(coloured_status("elec-bal-deficit", Balance.STATUS.deficit.color))
assert(scans == 1)

select_tab(tabs, 2)
local inspect = action("inspect", 8, "ssk_bal_inspect")
assert(inspect.type == "sprite-button" and not inspect.toggled)
click(grid_label)
assert(inspect.toggled and BalanceUI.grid_preferences(state).selected == grid_label.tags.anchor)
assert(tabs.selected_tab_index == 2 and #tabs.tabs == 2 and not tabs.ssk_electricity_cells)
assert(LOC(tabs.tabs[1].tab.caption) == "Flow" and LOC(tabs.tabs[2].tab.caption) == "History")
local function history_header()
  return tabs.ssk_history_panel.ssk_history_toolbar.ssk_history_controls.ssk_history_header
end
local grid_header = history_header()
assert(grid_header.ssk_history_electricity_heading.visible and not grid_header.ssk_material_heading.visible and current_list() == items)
assert(grid_header.ssk_history_electricity_heading.ssk_history_electricity_name.style.name == "caption_label"
  and grid_header.style.horizontal_spacing == 8 and grid_header.ssk_history_header_spacer.style.minimal_width == 16)
local function check_jump(button, anchor, sidx)
  assert(button and button.valid and button.visible ~= false and button.enabled)
  assert(button.type == "sprite-button" and button.sprite == "utility/map" and button.spec.style == "tool_button")
  assert(button.tags.ssk_electricity == "jump_grid" and button.tags.anchor == anchor
    and button.tags.surface == sidx and button.tags.force == force.index)
  return button
end
local function history_jump()
  return history_header().ssk_history_electricity_jump
end
assert(history_jump().get_index_in_parent() + 1 == grid_header.ssk_history_from_zero.get_index_in_parent())
assert(LOC(check_jump(history_jump(), "80", surface.index).tooltip):find("(-240, 118)", 1, true))
grid_header.ssk_history_from_zero.state = true
assert(UI.on_checked{player_index = player.index, element = grid_header.ssk_history_from_zero})
grid_header.ssk_history_usage.state = false
assert(UI.on_checked{player_index = player.index, element = grid_header.ssk_history_usage})
click(export_button)
assert(not export_file("chart", "png").enabled and not export_file("history", "csv").enabled)
assert(export_file("balance", "csv").enabled)
select_tab(tabs, 1)
assert(not export_file("chart", "png").enabled and not export_file("graph", "json").enabled)
click(export_button)
local flow_panel = tabs.ssk_balance_flow_panel
local actions = flow_panel.ssk_electricity_toolbar.ssk_electricity_actions
assert(actions.ssk_electricity_heading.style.name == "caption_label"
  and not actions.ssk_electricity_heading.style.horizontally_squashable
  and actions.ssk_electricity_live.style.horizontally_squashable and actions.ssk_electricity_live.style.maximal_width <= 360
  and actions.ssk_electricity_spacer.style.minimal_width == 16)
local flow_jump = check_jump(actions.ssk_electricity_jump, "80", surface.index)
for index, child in ipairs(actions.children) do
  if child == flow_jump then
    assert(actions.children[index + 1].tags.ssk_sk == "zoom_out", "Jump belongs before zoom controls")
  end
end
click(actions.ssk_chart_settings)
assert(actions.ssk_chart_settings.toggled and flow_panel.ssk_electricity_plot.ssk_settings)
actions.ssk_show_labels.state = false
assert(UI.on_checked{player_index = player.index, element = actions.ssk_show_labels})
assert(state.bal_elec_fx.show_labels == false and state.bal_fx.show_labels == true)
select_tab(tabs, 2)
assert(not state.bal_elec_fx.settings_open and not flow_panel.ssk_electricity_toolbar)
assert(window.ssk_window_bar.ssk_period_picker.enabled and window.ssk_window_bar.ssk_export_button.enabled ~= false)
click(grid_name(8))
click(inspect)
assert(tabs.selected_tab_index == 2 and #tabs.tabs == 2, "Reselecting a grid keeps its History open")
local material = assert(find(items, function(el) return el.tags.ssk_ui == "bal_material" end))
click(material)
assert(tabs.selected_tab_index == 2 and not tabs.ssk_electricity_cells and not history_header().ssk_history_electricity_heading)
assert(history_header().ssk_material_heading.visible and history_header().ssk_history_from_zero.state
  and not history_header().ssk_history_usage.state)
assert(state.bal_fx.focus == material_key and current_list() == items)

flow.primary_demand_usage = 1
UI.refresh(player, true)
assert(not action("inspect", 8) and scans == 1, "Problems updates when the grid recovers")
drop_down("bal_filter", 2)
assert(action("inspect", 8) and action("inspect", 12), "Everything lists both live grids")
other_grid.flow_last_tick.primary_demand = 0
UI.refresh(player, true)
assert(coloured_status("elec-bal-idle", Balance.STATUS.source.color))
other_grid.flow_last_tick.primary_demand = 10
UI.refresh(player, true)
click(action("favorite", 12))
click(action("favorite", 8))
assert(not action("inspect", 12, "ssk_bal_inspect").toggled)
click(action("inspect", 12, "ssk_bal_inspect"))
assert(action("inspect", 12, "ssk_bal_inspect").toggled)
assert(action("favorite", 12).sprite == "ssk-star")
other_sub.parent_network = grid
grid.sub_networks = { sub, other_sub }
UI.refresh(player, true)
assert(action("inspect", 8, "ssk_bal_inspect").toggled and not action("inspect", 12))
assert(action("favorite", 8).sprite == "ssk-star")
assert(grid_name(8).tags.anchor == tostring(pole.unit_number))
click(grid_name(8))
click(action("inspect", 8, "ssk_bal_inspect"))
assert(BalanceUI.grid_preferences(state).selected == tostring(other_pole.unit_number),
  "Clicking either target on a selected merged grid must keep the saved pole")
other_sub.parent_network = other_grid
grid.sub_networks = { sub }
UI.refresh(player, true)
assert(action("inspect", 12, "ssk_bal_inspect").toggled and not action("inspect", 8, "ssk_bal_inspect").toggled)
assert(action("favorite", 12).sprite == "ssk-star" and action("favorite", 8).sprite == "ssk-star",
  "Both favourites come back when the switch opens")
other_sub.parent_network, grid.sub_networks = grid, { sub, other_sub }
UI.refresh(player, true)
click(action("favorite", 8))
assert(action("favorite", 8).sprite == "ssk-star-off")
other_sub.parent_network, grid.sub_networks = other_grid, { sub }
UI.refresh(player, true)
assert(action("favorite", 12).sprite == "ssk-star-off" and action("favorite", 8).sprite == "ssk-star-off",
  "Unstarring the merged grid clears both anchors")
assert(scans == 1, "Switch changes use cached poles")

player.surface = empty_surface
UI.refresh(player, true)
assert(not tabs.ssk_electricity_cells and not state.bal_electricity_selected and empty_scans == 1)
player.surface = surface
UI.refresh(player, true)
assert(action("inspect", 12, "ssk_bal_inspect").toggled and scans == 1)
click(export_button)
assert(not export_file("history", "csv").enabled and not window.ssk_export.tags.suggested:find("iron-plate", 1, true))
other_pole.valid = false
UI.refresh(player, true)
assert(not state.bal_electricity_selected and not action("inspect", 12), "A missing anchor cannot select a different grid")
assert(export_file("history", "csv").enabled and window.ssk_export.tags.suggested:find("iron-plate", 1, true),
  "Losing the grid must restore material exports in the same refresh")

local old_controllers, old_controller, old_center = defines.controllers, player.set_controller, player.centered_on
defines.controllers = {remote = 9}
local target
player.set_controller = function(options)
  assert(not player.gui.screen.ssk_main or not player.gui.screen.ssk_main.visible)
  target = options
end
click(grid_name(8))
local jump = check_jump(history_jump(), "80", surface.index)
local old_position = pole.position
pole.position = {x = 12.5, y = 7.5}
UI.refresh(player, true)
assert(history_jump() == jump and LOC(jump.tooltip):find("(12, 7)", 1, true))
local tags = jump.tags
jump.tags = {ssk_electricity = "jump_grid", force = force.index, surface = surface.index, anchor = "stale"}
click(jump)
assert(not target and player.gui.screen.ssk_main.visible ~= false, "A stale anchor must leave the window open")
assert(generator_scans == 0, "No periodic refresh or stale click scans for generators")
jump.tags = tags
click(jump)
assert(target.type == defines.controllers.remote and target.surface == surface and target.position == pole.position)
assert(player.centered_on == pole and generator_scans == 1 and not state.bal_jump)
pole.position = old_position

target, player.centered_on = nil, nil
empty_surface.platform = {valid = true, name = "Test platform", force = force}
empty_surface.global_electric_network, empty_surface.has_global_electric_network = sub, true
player.surface = empty_surface
UI.open(player, {width = 1320, height = 820})
window = player.gui.screen.ssk_main
window.style.minimal_width, window.style.minimal_height = window.style.width, window.style.height
split = window.ssk_inner.ssk_tabs.content_balance.ssk_balance_split
left, right = split.ssk_balance_table, split.ssk_balance_focus
tabs = right.ssk_balance_inspector_tabs
click(grid_name(8))
select_tab(tabs, 1)
local platform_actions = tabs.ssk_balance_flow_panel.ssk_electricity_toolbar.ssk_electricity_actions
jump = check_jump(platform_actions.ssk_electricity_jump, "platform", empty_surface.index)
click(jump)
assert(target and target.type == defines.controllers.remote and target.surface == empty_surface
  and target.position[1] == 0 and target.position[2] == 0 and not player.centered_on)
empty_surface.platform.valid = false
assert(not ElectricityBalance.jump_state({anchor = "platform"}, empty_surface.index, force).enabled)
player.surface = surface

local generator = { valid = true, unit_number = 46, name = "solar-panel", localised_name = "Solar panel",
  force = force, surface = surface, electric_networks = {sub}, position = {x = -145.5, y = 118.5} }
local function reopen_grid(index)
  target, player.centered_on = nil, nil
  UI.open(player, {width = 1320, height = 820})
  window = player.gui.screen.ssk_main
  window.style.minimal_width, window.style.minimal_height = window.style.width, window.style.height
  split = window.ssk_inner.ssk_tabs.content_balance.ssk_balance_split
  left, right = split.ssk_balance_table, split.ssk_balance_focus
  tabs = right.ssk_balance_inspector_tabs
  click(grid_name(8))
  if tabs.selected_tab_index ~= index then select_tab(tabs, index) end
  if index == 2 then return history_jump() end
  flow_panel = tabs.ssk_balance_flow_panel
  actions = flow_panel.ssk_electricity_toolbar.ssk_electricity_actions
  return actions.ssk_electricity_jump
end

jump = reopen_grid(1)
click(jump)
assert(target.position == pole.position and player.centered_on == pole and not state.bal_jump,
  "Flow jumps in one click when the grid has only a landmark")
generators = {generator}

local function open_locator(button)
  assert(not button.toggled)
  local before = generator_scans
  click(button)
  assert(button.toggled and generator_scans == before + 1)
  local frame = assert(state.bal_jump.frame)
  assert(frame.name == "ssk_electricity_jump_flyout" and frame.style.bottom_padding == 16
    and frame.style.top_margin + frame.style.height + frame.style.bottom_margin == 0)
  assert(frame.children[1].children[1].spec.style == "frame_title")
  local row = state.bal_jump.list.children[2]
  assert(row.tags.ssk_electricity == "jump_target" and row.tags.index == 2 and row.tags.anchor == "80"
    and row.tags.surface == surface.index and row.tags.force == force.index
    and row.spec.style == "list_box_item" and row.style.height == 28)
  assert(LOC(row.caption):find("[entity=solar-panel] Solar panel", 1, true))
  return frame, row
end

local function assert_closed(frame, button)
  assert(not frame.valid and (not button.valid or not button.toggled) and not state.bal_jump)
end

jump = reopen_grid(1)
local frame = open_locator(jump)
local before = generator_scans
click(jump)
assert_closed(frame, jump)
assert(generator_scans == before, "Toggling closed does not scan")
frame = open_locator(jump)
click(state.bal_jump.close)
assert_closed(frame, jump)

local chart_settings = actions.ssk_chart_settings
frame = open_locator(jump)
click(chart_settings)
assert_closed(frame, jump)
assert(chart_settings.toggled and flow_panel.ssk_electricity_plot.ssk_settings)
frame = open_locator(jump)
assert(not chart_settings.toggled and not flow_panel.ssk_electricity_plot.ssk_settings)
local balance_settings = left.ssk_bal_root.ssk_bal_strip.ssk_bal_controls.ssk_bal_settings
click(balance_settings)
assert_closed(frame, jump)
assert(balance_settings.toggled and left.ssk_bal_root.ssk_bal_settings_flyout)
frame = open_locator(jump)
assert(not balance_settings.toggled and not left.ssk_bal_root.ssk_bal_settings_flyout)
export_button = window.ssk_window_bar.ssk_export_button
click(export_button)
assert_closed(frame, jump)
assert(window.ssk_export)
frame = open_locator(jump)
assert(not window.ssk_export)
assert(UI.on_closed{player_index = player.index, element = window})
assert_closed(frame, jump)
assert(UI.is_open(player) and player.opened == window, "Escape closes the locator before the window")

frame = open_locator(jump)
select_tab(tabs, 2)
assert_closed(frame, jump)
jump = history_jump()
frame = open_locator(jump)
player.surface = empty_surface
UI.refresh(player, true)
assert_closed(frame, jump)
player.surface = surface
UI.refresh(player, true)

jump = history_jump()
frame = open_locator(jump)
local main_tabs = window.ssk_inner.ssk_tabs
for index, id in ipairs(main_tabs.tags.ssk_tab_ids) do
  if id == "focus" then select_tab(main_tabs, index) end
end
assert_closed(frame, jump)
for index, id in ipairs(main_tabs.tags.ssk_tab_ids) do
  if id == "balance" then select_tab(main_tabs, index) end
end

jump = history_jump()
frame = open_locator(jump)
other_pole.valid, other_pole.position = true, {x = 48.5, y = 74.5}
ElectricityBalance.refresh(surface, force)
UI.refresh(player, true)
click(grid_name(12))
assert_closed(frame, jump)

for index = 1, 2 do
  jump = reopen_grid(index)
  local row
  frame, row = open_locator(jump)
  before = generator_scans
  for _ = 1, 4 do UI.refresh(player, true) end
  assert(frame.valid and row.valid and jump.toggled and generator_scans == before, "Live updates preserve the open locator")
  click(row)
  assert_closed(frame, jump)
  assert(target.type == defines.controllers.remote and target.surface == surface
    and target.position == generator.position and player.centered_on == generator)
end

jump = reopen_grid(1)
for i = 1, 25 do
  generators[#generators + 1] = { valid = true, unit_number = 200 + i, name = generator.name,
    localised_name = generator.localised_name, force = force, surface = surface,
    electric_networks = {sub}, position = {x = i * 80, y = 0} }
end
frame = open_locator(jump)
local list = state.bal_jump.list
assert(list.parent.horizontal_scroll_policy == "never" and list.parent.vertical_scroll_policy == "auto"
  and list.parent.style.height <= 8 * 28 and #list.children == 26
  and LOC(list.children[26].caption) == "Other generator locations: 2")
click(jump)
assert_closed(frame, jump)
generators = {generator}

jump = reopen_grid(1)
local row
frame, row = open_locator(jump)
generator.valid = false
click(row)
assert_closed(frame, jump)
assert(target.position.x == -145.5 and target.position.y == 118.5 and not player.centered_on,
  "A removed generator falls back to its saved coordinates")

do
  local scale = player.display_scale
  for _, size in ipairs({{1500, 1, 68, 68, 72}, {1120, 1.5, 58, 58, 64}}) do
    player.display_scale = size[2]
    UI.open(player, {width = size[1], height = 820})
    split = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_balance.ssk_balance_split
    left = split.ssk_balance_table
    local header = left.ssk_bal_root.ssk_bal_list.ssk_bal_header.ssk_bal_columns.children
    local inspect = assert(action("inspect", 8, "ssk_bal_inspect"))
    local row = inspect.parent.get_index_in_parent()
    local cells = inspect.parent.parent.children
    for i = 3, 5 do
      assert(header[i].style.width == size[i] and cells[row + i - 1].style.width == size[i],
        "Electricity rate columns must reserve room for units in both header and body")
    end
  end
  player.display_scale = scale
end

defines.controllers, player.set_controller, player.centered_on = old_controllers, old_controller, old_center

UI.close(player, true)
Balance.rows, storage.ui, storage.balance_electricity_poles = old_rows, old_ui, old_poles
surface.valid, force.index, surface.find_entities_filtered = old_valid, old_index, old_find
game.surfaces[empty_surface.index] = nil
defines.flow_precision_index = old_precision
print("ELECTRICITY BALANCE UI OK: ordinary rows, live filters, inspector tabs and topology-safe preferences")
