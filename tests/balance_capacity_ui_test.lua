local Balance = TREQ("scripts.balance")
local CellsUI = TREQ("scripts.cells_ui")
local Groups = TREQ("scripts.groups")
local History = TREQ("scripts.history")
local UI = TREQ("scripts.ui")
local SK = TREQ("scripts.sankey_ui")
local Watch = TREQ("scripts.watch")
local player = game.players[1]
local index = player.index
local other_index = index + 1
local measured, internal, boundary = "item/iron-gear-wheel", "item/copper-cable", "item/electronic-circuit"
local feed, second_feed = "item/iron-plate", "item/copper-plate"
local surface = {name = "balance-capacity-empty", index = 907, valid = true}
local saved_state = storage.ui[index]
local saved_other_state = storage.ui[other_index]
local group_state = Groups.state(index)
local saved_groups = group_state.assign
local saved_rows, saved_cell_rows, saved_evaluate, saved_history = Balance.rows, Balance.cell_rows, Watch.evaluate, History.build
local saved_entry_rows = Balance.cell_entries
local us = {tab_id = "balance", bal_filter = "surpluses", bal_group = "mechanical", bal_sort = "empty",
  bal_favs = {items = {[measured] = true}, groups = {}}}

local function row(key, prod, cons, status)
  return {key = key, prod = prod, cons = cons, net = prod - cons, netp = 1, status = status}
end

local capacity_rows = {row(feed, 0, 3, "deficit"), row(second_feed, 0, 6, "deficit"),
  row(internal, 8, 4, "surplus"), row(boundary, 2, 0, "surplus")}
capacity_rows[1].cu, capacity_rows[1].stock, capacity_rows[1].stock_max = 0, 0, 200
capacity_rows[1].activity_status = "limited"
capacity_rows[3].pu, capacity_rows[3].cu = 0.63, 0.97
capacity_rows[3].stock, capacity_rows[3].stock_max, capacity_rows[3].activity_status = 200, 200, "overbuilt"
capacity_rows[4].pu, capacity_rows[4].stock, capacity_rows[4].activity_status = 0.45, 120, "starved"
local port_rows = {capacity_rows[1], capacity_rows[4]}
local full_speed_output = row(boundary, 12, 0, "surplus")
local full_speed_rows = {capacity_rows[1], capacity_rows[2], capacity_rows[3], full_speed_output}
local cell_calls, watch_calls = 0, 0
local watch_warning
local last_recorded
local measured_stock, measured_nodes = {[measured] = 5}, {[measured] = {prod = 1, cons = 3}}
local measured_rows = {row(measured, 1, 3, "deficit")}
Balance.rows = function() return measured_rows, 60, measured_stock, true, measured_nodes end
Balance.cell_rows = function(sidx, ports_only, period, use_recorded)
  cell_calls = cell_calls + 1
  assert(type(use_recorded) == "boolean", "Balance must explicitly request one cell rate source")
  last_recorded = use_recorded
  assert(period == us.period, "Cells activity must use the selected period")
  if sidx == surface.index then return {} end
  assert(sidx == player.surface.index, "Cells capacity must receive the viewed surface")
  if not use_recorded then return ports_only and {capacity_rows[1], full_speed_output} or full_speed_rows end
  return ports_only and port_rows or capacity_rows
end
Watch.evaluate = function(p, state, seconds, stock, stock_known, nodes)
  assert(p == player and state == us and seconds == 60)
  assert(stock == measured_stock and stock_known and nodes == measured_nodes, "Watch must receive measured inputs in either mode")
  watch_calls = watch_calls + 1
  return watch_warning and {[watch_warning] = "measured watch"} or {}
end
local history_scope, history_key
History.build = function(sidx, period, key, ...)
  history_scope, history_key = sidx, key
  return saved_history(sidx, period, key, ...)
end

local function main() return player.gui.screen.ssk_main end
local function tabs() return main().ssk_inner.ssk_tabs end
local function split() return tabs().content_balance.ssk_balance_split end
local function root() return split().ssk_balance_table.ssk_bal_root end
local function controls() return root().ssk_bal_strip.ssk_bal_controls end
local function flyout() return root().ssk_bal_settings_flyout end
local function inspector() return split().ssk_balance_focus.ssk_balance_inspector_tabs end
local function find(element, pred)
  if pred(element) then return element end
  for _, child in ipairs(element.children) do
    local result = find(child, pred)
    if result then return result end
  end
end

local function action(element, name)
  return find(element, function(e) return e.tags.ssk_ui == name end)
end

local function click(element)
  assert(UI.on_click{player_index = index, element = assert(element)})
end

local settings_order = {"bal_cell_capacity", "bal_cell_ports", "bal_cell_entries", "bal_cell_full_speed", "bal_details"}

local function settings_geometry()
  local panel = assert(flyout(), "Balance settings must stay open")
  local options = assert(action(panel, settings_order[1])).parent
  assert(#options.children == #settings_order, "Balance settings must retain all five checkbox rows")
  local style = panel.style
  local geometry = {style.width, style.height, style.left_margin, style.top_margin, style.bottom_margin,
    options.style.vertical_spacing}
  for i, name in ipairs(settings_order) do
    local box = options.children[i]
    assert(box.type == "checkbox" and box.tags.ssk_ui == name and box.visible ~= false,
      "Balance settings must keep " .. name .. " in the same visible row")
    geometry[#geometry + 1] = box.style.height
    geometry[#geometry + 1] = box.style.left_margin or 0
  end
  return table.concat(geometry, ",")
end

local function checked(name, checked_state)
  local before = settings_geometry()
  local box = assert(action(flyout(), name))
  assert(box.enabled ~= false)
  box.state = checked_state
  assert(UI.on_checked{player_index = index, element = box})
  assert(settings_geometry() == before, "Balance settings must not move or resize after selecting " .. name)
end

local function expect_details(state, disabled)
  assert(not action(root().ssk_bal_strip, "bal_details"), "Details must be absent from the table toolbar")
  local box = assert(action(flyout(), "bal_details"), "Measured Details must be in the settings flyout")
  assert(box.name == "ssk_bal_details" and box.enabled == (not disabled) and box.state == state)
  if disabled then return end
  local gear = controls().ssk_bal_settings
  assert(gear.tooltip[1] == "production-flow.balance-table-settings-with-details")
  local util_caption = LOC({"production-flow.balance-util"})
  local header = root().ssk_bal_list.ssk_bal_header.ssk_bal_columns
  local util_heading = find(header, function(e)
    return e.caption and LOC(e.caption):find(util_caption, 1, true)
  end)
  assert((util_heading ~= nil) == state, "The Details setting must update the measured headings")
end

local function select_tab(element, position)
  element.selected_tab_index = position
  assert(UI.on_tab_changed{player_index = index, element = element})
end

local function select_option(name, position)
  local element = assert(action(root(), name), name)
  assert(element.type == "drop-down" and element.items[position], name)
  element.selected_index = position
  assert(UI.on_selection{player_index = index, element = element})
end

local function expect_rows(...)
  local function canonical(keys)
    local sorted = {}
    for i, key in ipairs(keys) do sorted[i] = key end
    table.sort(sorted)
    return table.concat(sorted, ",")
  end
  assert(canonical(root().tags.visible_keys) == canonical({...}), "unexpected Balance rows")
end

local function inspect_button(key)
  return assert(find(root(), function(e) return e.tags.ssk_ui == "focus_item" and e.tags.key == key end), key)
end

local function cell_caption(key, column)
  local header = root().ssk_bal_list.ssk_bal_header.ssk_bal_columns
  local header_cell = assert(find(header, function(e)
    return type(e.caption) == "table" and e.caption[1] == "production-flow." .. column
  end), column)
  local inspect = inspect_button(key)
  local offset = inspect.parent.get_index_in_parent() - 1
  return LOC(inspect.parent.parent.children[offset + header_cell.get_index_in_parent()].caption)
end

local function entry_action(name, id, key, element_name)
  return assert(find(root(), function(e)
    return e.tags.ssk_ui == name and e.tags.cell_id == id and e.tags.key == key
      and (not element_name or e.name == element_name)
  end), key)
end

local function row_has_status(key, status)
  local inspect = inspect_button(key)
  local grid = inspect.parent.parent
  local start = inspect.parent.get_index_in_parent()
  local label = LOC(Balance.STATUS[status].label)
  for offset = 0, grid.column_count - 1 do
    local caption = grid.children[start + offset].caption
    if caption and LOC(caption):find(label, 1, true) then return true end
  end
  return false
end

UI.close(player)
storage.ui[index] = us
storage.ui[other_index] = {bal_cell_full_speed = false}
group_state.assign = {[measured] = "mechanical", [feed] = "plates", [second_feed] = "plates",
  [internal] = "electronics", [boundary] = "electronics"}
game.surfaces[surface.name], game.surfaces[surface.index] = surface, surface
UI.open(player, {width = 1800, height = 1000})
assert(us.bal_width >= 700, "The first Details check must use a wide table")
expect_rows(measured)
click(inspect_button(measured))
local measured_state = SK.balance_state(us)
assert(measured_state.focus == measured and cell_calls == 0)
assert(controls().ssk_bal_refresh.get_index_in_parent() + 1 == controls().ssk_bal_settings.get_index_in_parent())
click(controls().ssk_bal_settings)
assert(action(flyout(), "bal_cell_ports").enabled == false and not action(flyout(), "bal_cell_capacity").state)
local speed_box = action(flyout(), "bal_cell_full_speed")
assert(speed_box and not speed_box.enabled and not speed_box.state, "Full speed must start disabled and off")
expect_details(false)
checked("bal_details", true)
expect_details(true)
local watch_before = watch_calls
checked("bal_cell_capacity", true)
assert(us.bal_cell_capacity and action(flyout(), "bal_cell_ports").enabled)
speed_box = action(flyout(), "bal_cell_full_speed")
assert(speed_box.enabled and not speed_box.state and last_recorded, "Entering cell scope must start with recorded rates")
expect_details(false, true)
assert(us.bal_details, "Cell machines only must remember the measured Details setting")
assert(watch_calls == watch_before and action(root(), "bal_fav"), "Cell scope should show stars without starting a watch")
for _, name in ipairs({"bal_filter", "bal_group", "bal_sort"}) do
  assert(action(root(), name).selected_index == 1, "Capacity should start with its own dropdown selection for " .. name)
end
assert(inspector().ssk_balance_flow_tab.caption[1] == "production-flow.balance-measured-flow"
  and inspector().ssk_balance_history_tab.caption[1] == "production-flow.balance-measured-history")
expect_rows(feed, second_feed, internal, boundary)
assert(inspect_button(feed).parent.direction == "horizontal" and inspect_button(feed).parent.style.width == 52,
  "Wide cell rows fit both standard left actions")
assert(cell_caption(boundary, "balance-made-s") == "2.00")
assert(cell_caption(internal, "balance-cell-producer-activity") == "63%")
assert(cell_caption(internal, "balance-cell-consumer-activity") == "97%")
assert(cell_caption(feed, "balance-cell-consumer-activity") == "0%")
assert(cell_caption(second_feed, "balance-cell-consumer-activity") == "—")
assert(cell_caption(feed, "balance-cell-linked-stock") == "0 /\n200")
assert(cell_caption(internal, "balance-cell-linked-stock") == "200 /\n200")
assert(cell_caption(boundary, "balance-cell-linked-stock") == "120")
assert(cell_caption(second_feed, "balance-cell-linked-stock") == "—")
local compact_stock = capacity_rows[4]
local stock_root = root()
compact_stock.stock, compact_stock.stock_max = 41900, 100000
UI.refresh(player, true)
assert(root() == stock_root and cell_caption(boundary, "balance-cell-linked-stock") == "41.9k /\n100.0k",
  "An activity-preserving refresh must stack long linked quantities")
compact_stock.stock, compact_stock.stock_max = 120, nil
UI.refresh(player, true)
assert(row_has_status(feed, "deficit") and row_has_status(feed, "limited"))
assert(row_has_status(internal, "surplus") and row_has_status(internal, "overbuilt"))
assert(row_has_status(boundary, "surplus") and row_has_status(boundary, "starved"))
local summary = root().ssk_bal_summary
local rates_heading = summary.ssk_bal_rates_heading
local activity_heading = summary.ssk_bal_activity_heading
assert(rates_heading.caption[1] == "production-flow.cells-mode-measured")
assert(activity_heading.caption[1] == "production-flow.balance-cell-summary-activity"
  and activity_heading.get_index_in_parent() == rates_heading.get_index_in_parent() + summary.column_count)
for _, status in ipairs({"limited", "overbuilt", "starved"}) do
  assert(not row_has_status(second_feed, status), "Unknown activity should have no classification")
  assert(find(summary, function(e)
    return e.caption and LOC(e.caption):find(LOC(Balance.STATUS[status].label), 1, true)
  end), "Capacity summary must show " .. status)
end
checked("bal_cell_full_speed", true)
assert(us.bal_cell_full_speed and not last_recorded and not storage.ui[other_index].bal_cell_full_speed)
assert(root().ssk_bal_summary.ssk_bal_rates_heading.caption[1] == "production-flow.cells-mode-capacity")
assert(cell_caption(boundary, "balance-made-s") == "12.0")
local full_speed_root = root()
UI.refresh(player, true)
assert(root() == full_speed_root and not last_recorded and action(flyout(), "bal_cell_full_speed").state)
click(controls().ssk_bal_refresh)
assert(not last_recorded and action(flyout(), "bal_cell_full_speed").state)
checked("bal_cell_capacity", false)
assert(not action(flyout(), "bal_cell_full_speed").enabled and not action(flyout(), "bal_cell_full_speed").state
  and us.bal_cell_full_speed, "Disabled full speed should look unchecked and remember its preference")
checked("bal_cell_capacity", true)
assert(not last_recorded and action(flyout(), "bal_cell_full_speed").state, "Cell scope must remember explicit opt-in")
checked("bal_cell_full_speed", false)
assert(last_recorded and cell_caption(boundary, "balance-made-s") == "2.00")
select_option("bal_filter", 5)
expect_rows(boundary)
select_option("bal_filter", 6)
expect_rows(internal)
select_option("bal_filter", 7)
expect_rows(feed)
select_option("bal_filter", 1)
local watch_before_refresh = watch_calls
us.bal_watches = {[player.surface.index] = {[measured] = {}}}
UI.refresh(player, true)
assert(watch_calls == watch_before_refresh + 1, "An active measured watch stopped running in cell scope")
us.bal_watches = nil
select_option("bal_sort", 2)
local sections = root().ssk_bal_list.ssk_bal_items.children
local group_headings = 0
for _, section in ipairs(sections) do
  if section.ssk_bal_group_header then group_headings = group_headings + 1 end
end
assert(group_headings == 2, "Item groups should add a heading for each capacity group, got " .. group_headings)
assert(action(root(), "bal_fav_group").sprite == "ssk-star-off", "Cell group headings must show a group star")
local capacity_root = root()
click(inspect_button(boundary))
assert(inspect_button(boundary).toggled and not inspect_button(internal).toggled, "Capacity selection highlight did not follow the inspected row")
click(inspect_button(internal))
assert(root() == capacity_root, "Inspector selection rebuilt the capacity list")
select_tab(inspector(), 2)
assert(not flyout() and history_scope == player.surface.index and history_key == internal,
  "Capacity row selection must reach measured History on the same surface")
select_tab(inspector(), 1)

local plates_index
for position, id in pairs(us.bal_cell_group_ids) do
  if id == "plates" then plates_index = position end
end
select_option("bal_group", assert(plates_index))
expect_rows(feed, second_feed)
select_option("bal_sort", 3)
assert(root().tags.visible_keys[1] == second_feed, "Biggest deficit must order the remaining capacity rows by deficit")
select_option("bal_group", 1)
select_option("bal_filter", 2)
expect_rows(feed, second_feed)
click(controls().ssk_bal_settings)
checked("bal_cell_ports", true)
assert(us.bal_cell_ports and flyout())
assert(action(root(), "bal_filter").selected_index == 2 and action(root(), "bal_sort").selected_index == 3)
expect_rows(feed)
select_option("bal_filter", 5)
expect_rows(boundary)
select_option("bal_filter", 6)
expect_rows()
select_option("bal_filter", 7)
expect_rows(feed)
assert(cell_caption(feed, "balance-cell-linked-stock") == "0 /\n200")
select_option("bal_filter", 1)
expect_rows(feed, boundary)
if not flyout() then click(controls().ssk_bal_settings) end
local list_before, settings_before = root(), flyout()
local port_settings_geometry = settings_geometry()
UI.refresh(player, true)
assert(root() == list_before and flyout() == settings_before, "Live refresh replaced the capacity controls")
port_rows = {row("item/iron-plate", 0, 7, "deficit")}
UI.refresh(player, true)
expect_rows("item/iron-plate")
assert(flyout() and not list_before.valid, "A membership change must replace expired capacity rows and keep the settings open")
assert(settings_geometry() == port_settings_geometry, "Changing data must not move or resize Balance settings")
port_rows = {row("item/copper-plate", 0, 6, "deficit")}
click(controls().ssk_bal_refresh)
assert(flyout(), "Manual Refresh closed the Balance settings")
assert(settings_geometry() == port_settings_geometry, "Manual Refresh must not move or resize Balance settings")
expect_rows("item/copper-plate")

us.surface_names = {surface.name}
assert(UI.on_selection{player_index = index, element = {tags = {ssk_ui = "surface"}, selected_index = 1}})
expect_rows()
assert(us.sidx == surface.index and not flyout() and cell_calls > 0)
assert(find(root(), function(e)
  return type(e.caption) == "table" and e.caption[1] == "production-flow.balance-cell-no-recorded-ports"
end), "The empty ports-only list needs a relevant empty state")
click(controls().ssk_bal_settings)
assert(UI.on_closed{player_index = index, element = main()} and main() and not flyout(), "Esc should close the flyout first")

us.surface_names = {}
assert(UI.on_selection{player_index = index, element = {tags = {ssk_ui = "surface"}, selected_index = 1}})
expect_rows("item/copper-plate")
click(controls().ssk_bal_settings)
checked("bal_cell_capacity", false)
assert(not us.bal_cell_capacity and action(flyout(), "bal_cell_ports").enabled == false)
expect_details(true)
assert(not action(flyout(), "bal_cell_ports").state and us.bal_cell_ports,
  "Disabled ports should look unchecked and remember its preference")
expect_rows(measured)
assert(action(root(), "bal_filter") and action(root(), "bal_fav") and watch_calls > watch_before)
assert(us.bal_filter == "surpluses" and us.bal_group == "mechanical" and us.bal_sort == "empty" and us.bal_favs.items[measured])
assert(action(root(), "bal_filter").selected_index == 4 and action(root(), "bal_sort").selected_index == 4)
assert(action(root(), "bal_group").selected_index > 1 and us.bal_cell_sort == "deficit")
assert(measured_state.focus == measured and SK.balance_state(us).focus == measured)
click(controls().ssk_bal_settings)
assert(not flyout())
click(controls().ssk_bal_settings)
click(action(flyout(), "bal_settings"))
assert(not flyout(), "The flyout close button should leave the Balance window open")
click(controls().ssk_bal_settings)
select_tab(tabs(), 2)
select_tab(tabs(), 1)
assert(not flyout(), "The Balance flyout must not reopen after switching tabs")
click(controls().ssk_bal_settings)
UI.close(player)
UI.open(player)
assert(not flyout(), "The Balance flyout must not reopen with the window")

UI.open(player, {width = 1100, height = 620})
assert(us.bal_width < 550, "The second Details check must use a narrow table")
click(controls().ssk_bal_settings)
expect_details(true)
checked("bal_details", false)
expect_details(false)
click(controls().ssk_bal_refresh)
expect_details(false)

local tank = row("fluid/crude-oil", 0, 12, "deficit")
tank.stock, tank.trend, tank.eta = 125.25, -25.5, 75
local empty_tank = row("fluid/water", 1, 1, "ok")
empty_tank.stock = 0
local unknown_tank = row("fluid/petroleum-gas", 1, 1, "ok")
measured_rows = {tank, empty_tank, unknown_tank}
us.bal_filter, us.bal_group = "all", nil
UI.open(player, {width = 1800, height = 1000})
assert(cell_caption(tank.key, "balance-stock") == "125.25")
assert(cell_caption(tank.key, "balance-empty-in") == "≈ " .. LOC({"production-flow.balance-min", "1"}))
assert(cell_caption(empty_tank.key, "balance-stock") == "0")
assert(cell_caption(unknown_tank.key, "balance-stock") == "—")
UI.open(player, {width = 1100, height = 620})
click(controls().ssk_bal_settings)
checked("bal_details", true)
local tank_label = assert(find(root(), function(e) return e.tags.ssk_ui == "bal_material" and e.tags.key == tank.key end))
local tank_caption = LOC(tank_label.caption)
assert(tank_caption:find("125.25", 1, true) and tank_caption:find("−25.5", 1, true))
assert(tank_caption:find(LOC({"production-flow.balance-min", "1"}), 1, true))
port_rows[1].stock, port_rows[1].stock_max = 41, 200
checked("bal_cell_capacity", true)
expect_rows("item/copper-plate")
local linked_label = assert(find(root(), function(e)
  return e.tags.ssk_ui == "bal_material" and e.tags.key == "item/copper-plate"
end))
assert(LOC(linked_label.caption):find("41 / 200", 1, true), "Narrow rows should keep short stock quantities together")

local function item_star(key)
  return find(root(), function(e) return e.tags.ssk_ui == "bal_fav" and e.tags.key == key end)
end
local function group_star(id)
  return find(root(), function(e) return e.tags.ssk_ui == "bal_fav_group" and e.tags.gid == id end)
end
UI.open(player, {width = 980, height = 550})
click(controls().ssk_bal_settings)
port_rows = {capacity_rows[1], capacity_rows[4]}
checked("bal_cell_ports", false)
select_option("bal_sort", 2)
assert(item_star(internal).parent == inspect_button(internal).parent, "Star and Inspect must share the left action cell")
assert(item_star(internal).parent.direction == "vertical" and item_star(internal).parent.style.width == 24,
  "Narrow cell actions must preserve the material column")
click(group_star("electronics"))
click(item_star(internal))
assert(us.bal_favs.groups.electronics and us.bal_favs.items[internal])
assert(item_star(internal).sprite == "ssk-star" and group_star("electronics").sprite == "ssk-star")
assert(root().tags.visible_keys[1] == internal and root().tags.visible_keys[2] == boundary)
assert(not item_star(measured), "A favourite from the ordinary table cannot create a cell row")
for position, id in pairs(us.bal_cell_group_ids) do
  if id == "plates" then plates_index = position end
end
select_option("bal_group", assert(plates_index))
select_option("bal_filter", 2)
expect_rows(feed, second_feed, internal, boundary)
watch_warning = boundary
us.bal_watches = {[player.surface.index] = {[boundary] = {}}}
UI.refresh(player, true)
local boundary_label = assert(find(root(), function(e)
  return e.tags.ssk_ui == "bal_material" and e.tags.key == boundary
end))
assert(not LOC(boundary_label.caption):find("warning_icon", 1, true)
  and not LOC(boundary_label.tooltip):find("measured watch", 1, true), "Surface watch warnings must stay out of cell rows")
us.bal_watches, watch_warning = nil, nil
checked("bal_cell_ports", true)
expect_rows(feed, boundary)
assert(not item_star(internal), "A starred internal material must remain hidden in ports mode")
local current_ports = port_rows
port_rows = {capacity_rows[1]}
UI.refresh(player, true)
expect_rows(feed)
assert(not group_star("electronics") and not root().ssk_bal_list.ssk_bal_items.ssk_bal_empty_1,
  "A starred group must disappear when its last scoped material is removed")
port_rows = current_ports
checked("bal_cell_full_speed", true)
expect_rows(feed, boundary)
checked("bal_cell_capacity", false)
assert(item_star(internal).sprite == "ssk-star" and group_star("electronics").sprite == "ssk-star",
  "Cell item and group stars must be shared with ordinary Balance")
click(item_star(internal))
click(group_star("electronics"))
assert(not us.bal_favs.items[internal] and not us.bal_favs.groups.electronics)

local cell_a, cell_b = 503, 504
local north, south = "North smelting works", "South smelting works"
local saved_cells, saved_favourites = storage.production_cells, storage.cell_favourites
local saved_iron_plate = rawget(prototypes.item, "iron-plate")
local iron_plate = prototypes.item["iron-plate"]
local saved_iron_plate_name = iron_plate.localised_name
iron_plate.localised_name = {"", "Iron plate"}
prototypes.item["iron-plate"] = iron_plate
storage.cell_favourites = {}
local function cell_record(id, name, outputs)
  return {id = id, name = name, surface_index = player.surface.index, members = {},
    ports = {inputs = {}, outputs = outputs}}
end
storage.production_cells = {records = {
  [cell_a] = cell_record(cell_a, north, {[feed] = true, [boundary] = true}),
  [cell_b] = cell_record(cell_b, south, {[feed] = true}),
}, drafts = {}}
local entry_rows = {
  {key = feed, cell_id = cell_a, cell_name = north, prod = 2, pu = 0.8, cu = 0.7, input_count = 2,
    stock = 41900, stock_max = 100000},
  {key = boundary, cell_id = cell_a, cell_name = north, prod = 3, cu = 0.7, input_count = 2,
    stock = 0, stock_max = 50},
  {key = feed, cell_id = cell_b, cell_name = south, prod = 5, activity_status = "starved", input_count = 1,
    stock = 500, stock_max = 500},
}
local entry_calls, entry_recorded = 0, nil
Balance.cell_entries = function(sidx, period, recorded)
  assert(sidx == player.surface.index and period == us.period)
  entry_calls, entry_recorded = entry_calls + 1, recorded
  return entry_rows
end
us.bal_cell_full_speed = nil
UI.open(player, {width = 1800, height = 1000})
click(controls().ssk_bal_settings)
checked("bal_cell_entries", true)
assert(us.bal_cell_entries and not us.bal_cell_capacity and entry_recorded)
assert(not action(flyout(), "bal_cell_ports").enabled and not action(flyout(), "bal_cell_ports").state
  and us.bal_cell_ports and action(flyout(), "bal_cell_full_speed").enabled)
expect_details(false, true)
assert(us.bal_details, "Cells as entries must remember the measured Details setting")
expect_rows(feed, feed, boundary)
assert(root().tags.visible_cell_ids[1] == cell_a and root().tags.visible_cell_ids[3] == cell_b)
local first = entry_action("bal_cell_entry", cell_a, feed, "ssk_bal_inspect")
local second = entry_action("bal_cell_entry", cell_b, feed, "ssk_bal_inspect")
assert(entry_action("bal_cell_entry", cell_a, boundary, "ssk_bal_inspect").toggled)
click(first)
assert(first.toggled and not second.toggled and first.tags.force_scope == CellsUI.favourite_scope())
local entry_grid = first.parent.parent
local entry_start = first.parent.get_index_in_parent()
local headers = root().ssk_bal_list.ssk_bal_header.ssk_bal_columns.children
assert(LOC(headers[2].caption) == "Cell / output" and LOC(headers[3].caption) == "Activity"
  and LOC(headers[4].caption) == "Output /s", "Activity belongs immediately after Cell / output")
for column = 2, 4 do
  assert(headers[column].style.width == entry_grid.children[entry_start + column - 1].style.width)
end
local second_start = second.parent.get_index_in_parent()
local activity = second.parent.parent.children[second_start + 2].caption
local activity_status = Balance.STATUS.starved
assert(type(activity) == "table" and activity[1] == "production-flow.balance-formatted" and activity[2] == activity_status.color
  and LOC(activity[3]) == LOC(activity_status.label), "The dedicated column must carry the colored activity category")
assert(not LOC(second.parent.parent.children[second_start + 1].caption):find(LOC(activity_status.label), 1, true),
  "The output-name column must not repeat the activity category")
assert(LOC(entry_grid.children[entry_start + 2].caption) == "", "Unclassified activity should leave the column blank")
assert(LOC(entry_grid.children[entry_start + 3].caption) == "2.00")
assert(LOC(entry_grid.children[entry_start + 4].caption) == "80%")
assert(LOC(entry_grid.children[entry_start + 5].caption) == "70%", "Input activity must show the average utilisation")

local function entry_column(id, key, column)
  local inspect = entry_action("bal_cell_entry", id, key, "ssk_bal_inspect")
  return inspect.parent.parent.children[inspect.parent.get_index_in_parent() + column - 1]
end

for _, entry in ipairs({
  {id = cell_a, key = feed, output = "[item=iron-plate] Iron plate", cell = north},
  {id = cell_a, key = boundary, output = "[item=electronic-circuit] electronic-circuit", cell = north},
  {id = cell_b, key = feed, output = "[item=iron-plate] Iron plate", cell = south},
}) do
  local title = entry_column(entry.id, entry.key, 2)
  local suffix = " #" .. entry.id
  assert(LOC(title.caption) == entry.output .. suffix, "Every output title should show the output icon, name and cell ID")
  assert(LOC(title.tooltip):find(entry.cell .. suffix, 1, true) == 1, "The title tooltip should identify the full cell name and ID")
end

assert(LOC(headers[#headers].caption) == "Linked stock")
local linked_cell = entry_column(cell_a, feed, #headers)
assert(LOC(linked_cell.caption) == "42%" and LOC(linked_cell.tooltip):find("41.9k / 100.0k", 1, true))
assert(LOC(entry_column(cell_a, boundary, #headers).caption) == "0%")
assert(LOC(entry_column(cell_b, feed, #headers).caption) == "100%")
local stock_root = root()
for _, sample in ipairs({
  {amount = 64900, max = 100000, caption = "65%", tooltip = "64.9k / 100.0k"},
  {amount = 1, max = 100000, caption = "<1%"},
  {amount = 99999, max = 100000, caption = ">99%"},
  {amount = 120, caption = "120"},
  {amount = 120, max = 0, caption = "120"},
  {amount = 120, max = -1, caption = "120"},
  {max = 100000, caption = "—"},
  {amount = 41900, max = 100000, caption = "42%", tooltip = "41.9k / 100.0k"},
}) do
  entry_rows[1].stock, entry_rows[1].stock_max = sample.amount, sample.max
  UI.refresh(player, true)
  assert(root() == stock_root and linked_cell.valid and LOC(linked_cell.caption) == sample.caption,
    "Stock changes should update the existing cell without rebuilding the list")
  if sample.tooltip then assert(LOC(linked_cell.tooltip):find(sample.tooltip, 1, true)) end
end

local root_before, entry_calls_before = root(), entry_calls
click(second)
assert(root() == root_before and entry_calls == entry_calls_before and second.toggled and not first.toggled,
  "Choosing a duplicate output must update the cell selection without resampling")
select_option("bal_sort", 3)
assert(root().tags.visible_cell_ids[1] == cell_b, "Largest output sorts cell rows by their own rates")
click(entry_action("bal_cell_entry_fav", cell_a, feed))
assert(CellsUI.favourites(player)[cell_a] and entry_action("bal_cell_entry_fav", cell_a, boundary).sprite == "ssk-star")
select_option("bal_filter", 2)
expect_rows(feed, feed, boundary)
assert(root().tags.visible_cell_ids[1] == cell_a, "A starred cell keeps each of its configured outputs visible")
click(entry_action("bal_cell_entry_fav", cell_a, boundary))
expect_rows(feed)
assert(root().tags.visible_cell_ids[1] == cell_b and not CellsUI.favourites(player)[cell_a])
checked("bal_cell_full_speed", true)
assert(not entry_recorded and root().tags.visible_cell_ids[1] == cell_b)
select_option("bal_filter", 1)
UI.open(player, {width = 1100, height = 620})
headers = root().ssk_bal_list.ssk_bal_header.ssk_bal_columns.children
for _, heading in ipairs(headers) do assert(LOC(heading.caption) ~= "Linked stock") end
local narrow = entry_column(cell_a, feed, 2)
assert(LOC(narrow.caption) == "[item=iron-plate] Iron plate #503\nLinked stock  42%")
assert(LOC(narrow.tooltip):find("41.9k / 100.0k", 1, true))
assert(LOC(entry_column(cell_a, boundary, 2).caption):find("\nLinked stock  0%", 1, true))
assert(LOC(entry_column(cell_b, feed, 2).caption):find("\nLinked stock  100%", 1, true))
click(controls().ssk_bal_settings)
expect_details(false, true)
checked("bal_cell_entries", false)
expect_details(true)
checked("bal_cell_capacity", true)
expect_details(false, true)
checked("bal_cell_ports", false)
checked("bal_cell_ports", true)
checked("bal_cell_entries", true)
expect_details(false, true)
checked("bal_cell_full_speed", false)
checked("bal_cell_full_speed", true)
UI.open(player, {width = 1800, height = 1000})
click(controls().ssk_bal_settings)
checked("bal_cell_capacity", true)
assert(us.bal_cell_capacity and not us.bal_cell_entries and not root().tags.visible_cell_ids)
assert(action(flyout(), "bal_cell_ports").enabled and action(flyout(), "bal_cell_ports").state,
  "Returning to aggregate cell scope must restore the saved ports preference")
checked("bal_cell_capacity", false)
expect_details(true)

local function check_settings_matrix()
  UI.close(player)
  local state = {tab_id = "balance", bal_mode = "history", surface = player.surface.name}
  storage.ui[index] = state
  storage.cell_favourites = {}
  local steel, advanced, processor, brick = "item/steel-plate", "item/advanced-circuit", "item/processing-unit", "item/stone-brick"
  local stock_only = "item/solid-fuel"
  local groups = {[feed] = "plates", [second_feed] = "plates", [steel] = "plates", [measured] = "plates", [brick] = "plates", [stock_only] = "electronics",
    [internal] = "electronics", [boundary] = "electronics", [advanced] = "electronics", [processor] = "electronics"}
  group_state.assign = groups
  storage.production_cells = {records = {
    [cell_a] = cell_record(cell_a, north, {[feed] = true, [boundary] = true}),
    [cell_b] = cell_record(cell_b, south, {[feed] = true, [advanced] = true}),
  }, drafts = {}}

  local surface_rows = {
    row(feed, 0, 5, "deficit"), row(steel, 0, 15, "deficit"), row(boundary, 5, 5, "limited"),
    row(measured, 2, 2, "starved"), row(internal, 10, 5, "surplus"), row(processor, 12, 3, "surplus"),
    row(advanced, 3, 3, "overbuilt"), row(brick, 7, 7, "overbuilt"), row(second_feed, 4, 4, "ok"),
    row(stock_only, 0, 0, "stored"),
  }
  surface_rows[1].eta, surface_rows[2].eta, surface_rows[3].eta = 900, 300, 30
  local aggregate_rows = {
    row(feed, 0, 4, "deficit"), row(steel, 0, 12, "deficit"), row(internal, 8, 2, "surplus"),
    row(boundary, 4, 0, "surplus"), row(processor, 11, 0, "surplus"), row(advanced, 4, 4, "ok"),
    row(second_feed, 7, 7, "ok"),
  }
  aggregate_rows[1].activity_status, aggregate_rows[3].activity_status = "limited", "overbuilt"
  aggregate_rows[4].activity_status, aggregate_rows[6].activity_status = "starved", "limited"
  local configured_outputs = {
    {key = boundary, cell_id = cell_a, cell_name = north, prod = 1, activity_status = "starved", input_count = 1},
    {key = feed, cell_id = cell_a, cell_name = north, prod = 4, activity_status = "limited", input_count = 1},
    {key = advanced, cell_id = cell_b, cell_name = south, input_count = 2},
    {key = feed, cell_id = cell_b, cell_name = south, prod = 6, activity_status = "overbuilt", input_count = 2},
  }
  local full_speed_aggregate, full_speed_entries = {}, {}
  for i, r in ipairs(aggregate_rows) do
    local copy = row(r.key, i == 4 and 18 or i == 6 and 20 or r.prod, i == 2 and 2 or i == 6 and 20 or r.cons, r.status)
    copy.activity_status = r.activity_status
    full_speed_aggregate[i] = copy
  end
  for i, r in ipairs(configured_outputs) do
    full_speed_entries[i] = {key = r.key, cell_id = r.cell_id, cell_name = r.cell_name,
      prod = ({9, 8, 11, 7})[i], activity_status = r.activity_status, input_count = r.input_count}
  end
  local ports_rows = {1, 4, 5, 6, 7}
  local port_members = {[1] = true, [4] = true, [5] = true, [6] = true, [7] = true}
  local last_request
  Balance.rows = function() return surface_rows, 60, {}, true, {} end
  Balance.cell_rows = function(sidx, ports, period, recorded)
    assert(sidx == player.surface.index and period == state.period and type(ports) == "boolean" and type(recorded) == "boolean")
    last_request = {scope = "combined", ports = ports, recorded = recorded}
    local rows = recorded and aggregate_rows or full_speed_aggregate
    if not ports then return rows end
    local selected = {}
    for _, i in ipairs(ports_rows) do selected[#selected + 1] = rows[i] end
    return selected
  end
  Balance.cell_entries = function(sidx, period, recorded)
    assert(sidx == player.surface.index and period == state.period and type(recorded) == "boolean")
    last_request = {scope = "entries", recorded = recorded}
    return recorded and configured_outputs or full_speed_entries
  end
  Watch.evaluate = function() return {} end
  History.build = function() return nil end

  -- Expected orders use fixture row positions, independently of Balance's sort and filter helpers.
  local surface = {prefix = "bal_", rows = surface_rows,
    filters = {{"problems", {1, 2, 3, 4, 5, 6, 7, 8}}, {"all"}, {"shortages", {1, 2, 3, 4}},
      {"surpluses", {5, 6}}, {"capacity", {7, 8}}},
    sorts = {{"priority", {1, 2, 3, 4, 5, 6, 7, 8, 9, 10}}, {"groups", {1, 2, 4, 8, 9, 3, 5, 6, 7, 10}},
      {"deficit", {2, 1, 3, 4, 5, 6, 7, 8, 9, 10}}, {"empty", {3, 2, 1, 4, 5, 6, 7, 8, 9, 10}}},
    surplus = {6, 5}, made = {8, 7},
  }
  local combined = {prefix = "bal_cell_", rows = aggregate_rows,
    filters = {{"all"}, {"deficit", {1, 2}}, {"surpluses", {3, 4, 5}}, {"ok", {6, 7}},
      {"starved", {4}}, {"overbuilt", {3}}, {"limited", {1, 6}}},
    sorts = {{"priority", {1, 2, 3, 4, 5, 6, 7}}, {"groups", {1, 2, 7, 3, 4, 5, 6}},
      {"deficit", {2, 1, 3, 4, 5, 6, 7}, {1, 2, 3, 4, 5, 6, 7}}},
    surplus = {5, 3, 4}, surplus_full_speed = {4, 5, 3},
    made = {7, 6}, made_full_speed = {6, 7},
  }
  local entries = {prefix = "bal_entries_", rows = configured_outputs,
    filters = {{"all"}, {"starved", {1}}, {"overbuilt", {4}}, {"limited", {2}}},
    sorts = {{"cell_name", {1, 2, 3, 4}}, {"groups", {2, 4, 1, 3}}, {"output", {4, 2, 1, 3}, {3, 1, 2, 4}}},
  }

  local function option_state(name, enabled, checked_state)
    local box = assert(action(flyout(), name))
    assert(box.enabled == enabled and box.state == checked_state, "Unexpected checkbox state for " .. name)
    if not enabled then
      box.state = true
      assert(not UI.on_checked{player_index = index, element = box}, "Disabled settings must ignore selection")
      box.state = false
    end
  end
  local function selected_menus()
    return table.concat({action(root(), "bal_filter").selected_index, action(root(), "bal_group").selected_index,
      action(root(), "bal_sort").selected_index}, ",")
  end
  local function key_for(key, cell_id)
    return cell_id and cell_id .. ":" .. key or key
  end
  local combinations, empty = 0, 0
  local function exercise(fixture, details, ports, full_speed)
    local aggregate, per_cell = fixture == combined, fixture == entries
    option_state("bal_cell_capacity", true, aggregate)
    option_state("bal_cell_entries", true, per_cell)
    option_state("bal_details", not (aggregate or per_cell), details)
    option_state("bal_cell_ports", aggregate, ports)
    option_state("bal_cell_full_speed", aggregate or per_cell, full_speed)
    local prefix = fixture.prefix
    assert(#action(root(), "bal_filter").items == #fixture.filters and #action(root(), "bal_sort").items == #fixture.sorts)
    assert(#action(root(), "bal_group").items == 3)
    if aggregate then assert(LOC(action(root(), "bal_filter").items[4]) == "Balanced rates") end
    if per_cell then assert(LOC(action(root(), "bal_group").tooltip):find("Output material group", 1, true)) end
    local group_ids = state[prefix .. "group_ids"]
    for index, group in ipairs({false, "plates", "electronics"}) do
      assert(group_ids[index] == (group or nil))
      select_option("bal_group", index)
      for filter_index, filter in ipairs(fixture.filters) do
        local previous_sort = action(root(), "bal_sort").selected_index
        select_option("bal_filter", filter_index)
        assert(action(root(), "bal_sort").selected_index == previous_sort, "Changing Show must retain the selected Order")
        for sort_index, sort in ipairs(fixture.sorts) do
          select_option("bal_sort", sort_index)
          local context = table.concat({prefix, group or "all groups", filter[1], sort[1],
            tostring(details), tostring(ports), tostring(full_speed)}, "/")
          assert(state[prefix .. "group"] == (group or nil) and state[prefix .. "filter"] == filter[1]
            and state[prefix .. "sort"] == sort[1], "Dropdown mode drift in " .. context)
          assert(selected_menus() == table.concat({filter_index, index, sort_index}, ","), "Dropdown selections drifted in " .. context)
          if aggregate or per_cell then
            assert(last_request.scope == (aggregate and "combined" or "entries")
              and (not aggregate or last_request.ports == ports) and last_request.recorded == not full_speed,
              "Incorrect data source in " .. context)
          end
          local order = full_speed and sort[3] or sort[2]
          if not per_cell and sort[1] == "deficit" then
            local label = LOC(action(root(), "bal_sort").items[sort_index])
            if filter[1] == "surpluses" then
              assert(label == "Largest surplus", "Surplus rows need a surplus order")
              order = (full_speed and fixture.surplus_full_speed) or fixture.surplus
            elseif filter[1] == "ok" or filter[1] == "capacity" then
              assert(label == "Most made", "Balanced rates and spare capacity rows need a production order")
              order = (full_speed and fixture.made_full_speed) or fixture.made
            else
              assert(label == "Biggest deficit", "Other Show choices keep the deficit order")
            end
          end
          local allowed = {}
          for _, position in ipairs(filter[2] or {}) do allowed[position] = true end
          local expected, actual = {}, {}
          for _, position in ipairs(order) do
            local r = fixture.rows[position]
            if (not filter[2] or allowed[position]) and (not ports or port_members[position])
              and (not group or groups[r.key] == group) then
              expected[#expected + 1] = key_for(r.key, r.cell_id)
            end
          end
          local tags = root().tags
          assert((tags.visible_cell_ids ~= nil) == per_cell, "Row identity belongs only to Cells as entries")
          for i, key in ipairs(tags.visible_keys) do actual[i] = key_for(key, tags.visible_cell_ids and tags.visible_cell_ids[i]) end
          local wanted, shown = table.concat(expected, ","), table.concat(actual, ",")
          assert(shown == wanted, "Unexpected rows in " .. context .. " (expected " .. wanted .. ", got " .. shown .. ")")
          combinations = combinations + 1
          if #expected == 0 then
            assert(find(root().ssk_bal_list.ssk_bal_items, function(e)
              return type(e.caption) == "table" and e.caption[1] == "production-flow.balance-no-items-match-this-view-try-everything"
            end), "Missing empty state in " .. context)
            empty = empty + 1
          end
        end
      end
    end
    return selected_menus()
  end

  UI.open(player, {width = 1400, height = 780})
  click(controls().ssk_bal_settings)
  exercise(surface, false, false, false)
  checked("bal_details", true)
  local surface_menus = exercise(surface, true, false, false)
  checked("bal_cell_capacity", true)
  exercise(combined, false, false, false)
  checked("bal_cell_full_speed", true)
  exercise(combined, false, false, true)
  checked("bal_cell_ports", true)
  exercise(combined, false, true, true)
  checked("bal_cell_full_speed", false)
  local combined_menus = exercise(combined, false, true, false)
  checked("bal_cell_entries", true)
  exercise(entries, false, false, false)
  checked("bal_cell_full_speed", true)
  local entries_menus = exercise(entries, false, false, true)
  checked("bal_cell_capacity", true)
  assert(selected_menus() == combined_menus and state.bal_cell_ports and state.bal_cell_full_speed)
  option_state("bal_cell_ports", true, true)
  checked("bal_cell_capacity", false)
  assert(selected_menus() == surface_menus and state.bal_details)
  option_state("bal_details", true, true)
  checked("bal_cell_entries", true)
  assert(selected_menus() == entries_menus and state.bal_cell_full_speed)
  option_state("bal_cell_ports", false, false)

  select_option("bal_group", 1)
  select_option("bal_filter", 1)
  select_option("bal_sort", 3)
  click(entry_action("bal_cell_entry", cell_a, feed, "ssk_bal_inspect"))
  local function expect_entry_order(order)
    local tags = root().tags
    assert(#tags.visible_keys == #order)
    for i, r in ipairs(order) do
      assert(tags.visible_cell_ids[i] == r.cell_id and tags.visible_keys[i] == r.key, "Cell output order changed unexpectedly")
    end
  end
  local first_output, selected_output, third_output, duplicate_output = table.unpack(full_speed_entries)
  expect_entry_order({third_output, first_output, selected_output, duplicate_output})
  selected_output.prod, duplicate_output.prod = 30, 50
  UI.refresh(player, true)
  expect_entry_order({third_output, first_output, selected_output, duplicate_output})
  assert(LOC(entry_column(cell_a, feed, 4).caption):find("30.0", 1, true))
  assert(LOC(entry_column(cell_b, feed, 4).caption):find("50.0", 1, true))
  assert(state.bal_entry_cell_id == cell_a and entry_action("bal_cell_entry", cell_a, feed, "ssk_bal_inspect").toggled)
  click(controls().ssk_bal_refresh)
  expect_entry_order({duplicate_output, selected_output, third_output, first_output})
  assert(state.bal_entry_cell_id == cell_a and entry_action("bal_cell_entry", cell_a, feed, "ssk_bal_inspect").toggled)
  table.remove(full_speed_entries, 2)
  storage.production_cells.records[cell_a].ports.outputs[feed] = nil
  UI.refresh(player, true)
  expect_entry_order({duplicate_output, third_output, first_output})
  assert(state.bal_entry_cell_id ~= cell_a,
    "A removed output must clear its selection even when another cell still makes the same material")

  checked("bal_cell_entries", false)
  local severe, mild = row(steel, 0, 10, "deficit"), row(feed, 6, 10, "deficit")
  severe.netp, mild.netp = -1, -0.4
  surface_rows = {severe, mild}
  select_option("bal_group", 1)
  select_option("bal_filter", 2)
  select_option("bal_sort", 1)
  assert(table.concat(root().tags.visible_keys, ",") == steel .. "," .. feed)
  select_option("bal_group", 2)
  click(group_star("plates"))
  assert(table.concat(root().tags.visible_keys, ",") == steel .. "," .. feed,
    "Starring a group must preserve its Priority order by deficit severity")
  assert(combinations == 444 and empty > 0)
  print("BALANCE SETTINGS MATRIX OK: " .. combinations .. " combinations, " .. empty .. " empty results")
end

check_settings_matrix()
UI.close(player)
iron_plate.localised_name = saved_iron_plate_name
prototypes.item["iron-plate"] = saved_iron_plate
storage.production_cells, storage.cell_favourites = saved_cells, saved_favourites
game.surfaces[surface.name], game.surfaces[surface.index] = nil, nil
Balance.rows, Balance.cell_rows, Watch.evaluate, History.build = saved_rows, saved_cell_rows, saved_evaluate, saved_history
Balance.cell_entries = saved_entry_rows
storage.ui[index] = saved_state
storage.ui[other_index] = saved_other_state
group_state.assign = saved_groups
UI.open(player)
print("BALANCE CELLS CAPACITY UI OK")
