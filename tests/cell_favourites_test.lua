local UI = TREQ("scripts.ui")
local CellsUI = TREQ("scripts.cells_ui")
local ForceScope = TREQ("scripts.force_scope")
local player = game.players[1]
local was_open = UI.is_open(player)
local saved_ui, saved_cells = storage.ui[player.index], storage.production_cells
local saved_favourites, saved_teams = storage.cell_favourites, storage.force_production
local function record(id, parent, name)
  return {id=id, parent_id=parent, name=name, surface_index=1, members={}, positions={},
    display_item=false, ports={inputs={}, outputs={}}}
end
local records = {
  [101] = record(101, nil, "Plate supply with a long descriptive cell name"),
  [102] = record(102, nil, "Gear production"),
  [103] = record(103, nil, "Finishing line"),
  [104] = record(104, nil, "Gear production"),
  [111] = record(111, 101, "First furnace block"),
  [112] = record(112, 101, "Second furnace block"),
  [115] = record(115, 111, "Fine subdivision"),
}
records[104].surface_index = 2
storage.production_cells = {drafts={}, records=records, children={[101]={111,112}, [111]={115}}}
storage.cell_favourites = nil
storage.ui[player.index] = {tab_id="cells", cells={selected=102, mode="capacity"}}
UI.open(player, {width=1280, height=720})

local us = storage.ui[player.index]
local state = us.cells
local function sidebar()
  return player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells.ssk_cell_split.ssk_cell_sidebar
end
local function list()
  return sidebar().ssk_cell_list_scroll.ssk_cell_list_line
end
local function title()
  return sidebar().parent.ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title
end
local function action(id, kind)
  for _, row in ipairs(list().ssk_cell_list_actions.children) do
    for _, button in ipairs(row.children) do
      if button.tags.cell_id == id and button.tags.ssk_ui == kind then return button end
    end
  end
end
local function click(element)
  assert(UI.on_click{player_index=player.index, element=assert(element)})
end
local function order(...)
  local expected = {...}
  assert(#state.nav_rows == #expected)
  for i, id in ipairs(expected) do assert((state.nav_rows[i].id or 0) == id) end
end
local function check_widths(expected)
  local side = sidebar()
  local views = side.parent.ssk_cell_views
  local right = us.canvas_w - expected - side.parent.style.horizontal_spacing
  assert(side.style.width == expected and views.style.width == right, "Keep the chart beside the widened list")
  assert(views.ssk_cell_chart.style.width == right and views.ssk_cell_map.style.width == right
    and state.map_w == right - 2 * views.ssk_cell_map.style.padding, "The Cells subviews must share the remaining width")
end

order(0, 101, 102, 103)
check_widths(288)
local scroll = sidebar().ssk_cell_list_scroll
local rows = list().ssk_cell_list
assert(rows.items[3] == "Gear production" and title().ssk_cell_heading.caption == "Gear production",
  "Names repeated only on another surface must stay unchanged")
records[103].name = records[102].name
UI.refresh(player)
assert(rows.items[3] == "#102 Gear production" and rows.items[4] == "#103 Gear production"
  and title().ssk_cell_heading.caption == "#102 Gear production", "Duplicate names must show the exact cell identity")
assert(records[102].name == "Gear production" and records[103].name == "Gear production", "Use display-only IDs")
records[103].name = "Finishing line"
UI.refresh(player)
assert(title().ssk_cell_heading.caption == "Gear production", "An ID disappears when the name is unique again")
local star = assert(action(103, "cell_fav"))
assert(star.sprite == "ssk-star-off" and star.spec.style == "tool_button")
assert(LOC(star.tooltip):find(records[103].name, 1, true))
assert(rows.spec.style == "ssk_layered_cell_list_expanded" and list().ssk_cell_list_actions.style.left_margin == -84)
assert(#list().ssk_cell_list_actions.children[1].children == 0, "All must not have row actions")
scroll.scroll_to_element(star)
click(star)
order(0, 103, 101, 102)
assert(sidebar().ssk_cell_list_scroll == scroll and list().ssk_cell_list == rows and scroll.last_scroll_target == star,
  "Favouriting must keep the existing list and scroll viewport")
assert(state.selected == 102 and rows.selected_index == 4 and not next(storage.production_cells.drafts))
assert(table.concat(state.ids, ",") == "101,102,103", "The chart must keep production order")
local favourite = action(103, "cell_fav")
assert(favourite.sprite == "ssk-star" and LOC(favourite.tooltip):find("Remove", 1, true))
click(action(102, "cell_fav"))
order(0, 102, 103, 101)
assert(rows.selected_index == 2 and not CellsUI.favourites({index=999})[103], "Favourites are private and sorted by original peer order")
click(action(103, "cell_fav"))
order(0, 102, 101, 103)
assert(action(103, "cell_fav").sprite == "ssk-star-off")

records[103].name = records[101].name
UI.refresh(player)
assert(rows.items[3]:find("#101 ", 1, true) == 1 and rows.items[4]:find("#103 ", 1, true) == 1,
  "Put IDs before long names so the sidebar does not clip them")
click(action(101, "cell_drill"))
order(0, 101, 111, 112)
assert(state.selected == 101 and not action(101, "cell_fav"), "The whole-cell row is synthetic")
assert(LOC(list().ssk_cell_list.items[2]):find("#101 ", 1, true)
  and title().ssk_cell_heading.caption == "#101 " .. records[101].name)
click(action(112, "cell_fav"))
order(0, 101, 112, 111)
click(action(111, "cell_drill"))
order(0, 101, 111, 115)
assert(not action(101, "cell_fav") and not action(111, "cell_fav"), "Ancestors and whole-cell rows stay ahead of peer favourites")
local trail = title().ssk_cell_trail
assert(trail.children[3].tags.cell_id == 101 and trail.children[3].caption == "#101 " .. records[101].name,
  "A duplicate ancestor keeps its disambiguating ID in the trail")
UI.open(player, {width=1100, height=620})
check_widths(260)
UI.open(player, {width=680, height=600})
check_widths(math.floor(us.canvas_w * 0.32))
assert(CellsUI.favourites(player)[102] and CellsUI.favourites(player)[112], "Reopening retains favourite cells")
assert(list().ssk_cell_list.spec.style == "ssk_layered_cell_list" and list().ssk_cell_list_actions.style.left_margin == -56)

local team = {index=77, name="separate favouriting scope", valid=true}
storage.force_production = {}
ForceScope.register(team)
local canonical = player.force
player.force = team
ForceScope.run(team, function()
  ForceScope.data().production_cells = {records={[102]=record(102, nil, "Other force's cell")}}
  assert(not CellsUI.favourites(player)[102] and not CellsUI.toggle_favourite(player, {sidx=1}, 102, "player"))
  assert(CellsUI.toggle_favourite(player, {sidx=1}, 102, CellsUI.favourite_scope()))
  assert(CellsUI.favourites(player)[102])
end)
player.force = canonical
assert(CellsUI.favourites(player)[102] and CellsUI.favourites(player)[112])
UI.close(player)
storage.ui[player.index], storage.production_cells = saved_ui, saved_cells
storage.cell_favourites, storage.force_production = saved_favourites, saved_teams
if was_open then UI.open(player) end
print("CELL FAVOURITES PASS: stable order, hierarchy, scroll, selection, scope, private data and duplicate names")
