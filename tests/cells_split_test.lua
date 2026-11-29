-- Shift-drag auto-split: the pure grouping rules, then the editor handlers in
-- mock2's world (proposals, names, regrouping, discard and Apply).
local Split = TREQ("scripts.cell_split")
local Cells = TREQ("scripts.cells")
local Selection = TREQ("shared.cell_selection")

local function box(x, y, size)
  size = size or 3
  return { x - size / 2, y - size / 2, x + size / 2, y + size / 2 }
end
local function same(groups, expected, message)
  assert(#groups == #expected, message .. ": expected " .. #expected .. " groups, got " .. #groups)
  for i, group in ipairs(expected) do
    assert(#groups[i] == #group, message .. ": group " .. i .. " size")
    for k, unit in ipairs(group) do assert(groups[i][k] == unit, message .. ": group " .. i .. " member " .. k) end
  end
end

-- Layout: two blocks far apart, each a row of touching machines.
local entries = {}
for i = 1, 4 do entries[#entries + 1] = { unit = 10 + i, box = box(i * 3, 0) } end
for i = 1, 3 do entries[#entries + 1] = { unit = 20 + i, box = box(100 + i * 3, 0) } end
same(Split.by_layout(entries), { { 11, 12, 13, 14 }, { 21, 22, 23 } }, "Separated blocks")
-- Input order must not change the result.
local reversed = {}
for i = #entries, 1, -1 do reversed[#reversed + 1] = entries[i] end
same(Split.by_layout(reversed), { { 11, 12, 13, 14 }, { 21, 22, 23 } }, "Reversed input")
-- A gap of exactly GAP tiles still joins; one more splits.
same(Split.by_layout({ { unit = 1, box = box(0, 0) }, { unit = 2, box = box(3 + Split.GAP, 0) },
  { unit = 3, box = box(50, 0) }, { unit = 4, box = box(53, 0) } }),
  { { 1, 2 }, { 3, 4 } }, "Gap boundary")
assert(#Split.by_layout({ { unit = 1, box = box(0, 0) }, { unit = 2, box = box(4 + Split.GAP, 0) } }) == 1,
  "A lone machine merges into its nearest group")
-- Lone machines merge into the nearest group, not a far one.
local lone = {}
for i = 1, 3 do lone[#lone + 1] = { unit = i, box = box(i * 3, 0) } end
for i = 1, 3 do lone[#lone + 1] = { unit = 10 + i, box = box(200 + i * 3, 0) } end
lone[#lone + 1] = { unit = 99, box = box(190, 0) }
same(Split.by_layout(lone), { { 11, 12, 13, 99 }, { 1, 2, 3 } }, "Lone machine joins its neighbour")
-- Groups beyond the cap merge until the cap holds.
local many = {}
for block = 1, 15 do
  for i = 1, 2 do many[#many + 1] = { unit = block * 10 + i, box = box(block * 40 + i * 3, 0) } end
end
local capped = Split.by_layout(many)
assert(#capped == Split.MAX_GROUPS, "Layout groups are capped at " .. Split.MAX_GROUPS)
local total = 0
for _, group in ipairs(capped) do total = total + #group end
assert(total == #many, "Capping keeps every machine in a group")
-- Large machines reach neighbours across bucket edges.
same(Split.by_layout({ { unit = 1, box = box(14, 0, 9) }, { unit = 2, box = box(24, 0, 9) },
  { unit = 3, box = box(500, 0) }, { unit = 4, box = box(503, 0) } }), { { 1, 2 }, { 3, 4 } }, "Wide machines")
assert(#Split.groups("layout", { { unit = 1, box = box(0, 0) }, { unit = 2, box = box(3, 0) } }) == 0,
  "One group is no split")

-- Final product: cable feeds circuits only, gears are final, plates feed both.
local recipes = {
  cable = { products = { { key = "item/cable" } }, ingredients = { { key = "item/copper" } } },
  circuit = { products = { { key = "item/circuit" } }, ingredients = { { key = "item/cable" }, { key = "item/iron" } } },
  gear = { products = { { key = "item/gear" } }, ingredients = { { key = "item/iron" } } },
  iron = { products = { { key = "item/iron" } }, ingredients = { { key = "item/ore" } } },
}
local made = {
  { unit = 1, box = box(0, 0), recipe = "cable" }, { unit = 2, box = box(3, 0), recipe = "cable" },
  { unit = 3, box = box(6, 0), recipe = "circuit" }, { unit = 4, box = box(9, 0), recipe = "gear" },
  { unit = 5, box = box(12, 0), recipe = "gear" }, { unit = 6, box = box(15, 0), recipe = "iron" },
  { unit = 7, box = box(18, 0) },
}
same(Split.by_product(made, recipes), { { 1, 2, 3 }, { 4, 5 } }, "Final products")
same(Split.groups("product", made, recipes), { { 1, 2, 3 }, { 4, 5 } }, "Product mode")
-- Co-produced finals share one group; loops settle.
local loop = {
  split = { products = { { key = "fluid/a" }, { key = "fluid/b" } }, ingredients = { { key = "fluid/c" } } },
  back = { products = { { key = "fluid/c" } }, ingredients = { { key = "fluid/d" } } },
  cycle1 = { products = { { key = "item/x" } }, ingredients = { { key = "item/y" } } },
  cycle2 = { products = { { key = "item/y" }, { key = "item/z" } }, ingredients = { { key = "item/x" } } },
}
same(Split.by_product({ { unit = 1, box = box(0, 0), recipe = "split" }, { unit = 2, box = box(3, 0), recipe = "back" },
  { unit = 3, box = box(6, 0), recipe = "cycle1" }, { unit = 4, box = box(9, 0), recipe = "cycle2" } }, loop),
  { { 1, 2 }, { 3, 4 } }, "Co-products and loops")
assert(#Split.groups("product", { { unit = 1, box = box(0, 0), recipe = "gear" } }, recipes) == 0,
  "A single product is no split")

-- Process steps: three separate chains, each smelting a plate into two parts
-- that make one product. Each chain is a coarse step, finer steps sit inside it.
local chain_recipes, chain_entries = {}, {}
for c = 1, 3 do
  local function item(name) return "item/" .. name .. c end
  chain_recipes["smelt" .. c] = { energy = 3.2, products = { { key = item("plate"), amount = 1 } },
    ingredients = { { key = item("ore"), amount = 1 } } }
  chain_recipes["a" .. c] = { energy = 0.5, products = { { key = item("a"), amount = 1 } },
    ingredients = { { key = item("plate"), amount = 2 } } }
  chain_recipes["b" .. c] = { energy = 0.5, products = { { key = item("b"), amount = 2 } },
    ingredients = { { key = item("plate"), amount = 1 } } }
  chain_recipes["final" .. c] = { energy = 5, products = { { key = item("final"), amount = 1 } },
    ingredients = { { key = item("a"), amount = 1 }, { key = item("b"), amount = 2 } } }
  for r, name in ipairs({ "smelt", "a", "b", "final" }) do
    for m = 1, 3 do
      chain_entries[#chain_entries + 1] = { unit = c * 100 + r * 10 + m, recipe = name .. c,
        box = box(c * 300 + (r * 3 + m) * 3, 0), speed = 0.75 }
    end
  end
end
local nested = Split.by_flow(chain_entries, chain_recipes)
local top, inner = 0, 0
for index, group in ipairs(nested) do
  if group.parent == 0 then
    top = top + 1
    assert(#group == 12, "A coarse step holds its whole chain")
    for _, unit in ipairs(group) do assert(math.floor(unit / 100) == math.floor(group[1] / 100), "One chain per coarse step") end
  else
    inner = inner + 1
    assert(group.parent < index, "A parent is listed before its subdivisions")
    local outer = {}
    for _, unit in ipairs(nested[group.parent]) do outer[unit] = true end
    for _, unit in ipairs(group) do assert(outer[unit], "A subdivision stays inside its parent") end
  end
end
assert(top == 3 and inner >= 2, "Three coarse steps with finer steps inside, got " .. top .. " and " .. inner)
for _, group in ipairs(nested) do
  if group.parent == 0 then
    local chain = math.floor(group[1] / 100)
    assert(Split.main_product(group, chain_entries, chain_recipes) == "item/final" .. chain, "A step is named after its product")
  end
end
local flipped = {}
for i = #chain_entries, 1, -1 do flipped[#flipped + 1] = chain_entries[i] end
local again = Split.groups("flow", flipped, chain_recipes)
assert(#again == #nested, "Process steps do not depend on input order")
for index, group in ipairs(nested) do
  assert(again[index].parent == group.parent, "Same nesting for reversed input")
  same({ again[index] }, { group }, "Same members for reversed input")
end
-- A few recipes are not split one by one: cable feeds circuits, gears stand apart.
local small = Split.groups("flow", {
  { unit = 1, box = box(0, 0), recipe = "cable" }, { unit = 2, box = box(3, 0), recipe = "cable" },
  { unit = 3, box = box(6, 0), recipe = "circuit" },
  { unit = 4, box = box(50, 0), recipe = "gear" }, { unit = 5, box = box(53, 0), recipe = "gear" } }, recipes)
same(small, { { 1, 2, 3 }, { 4, 5 } }, "Small process split")
assert(small[1].parent == 0 and small[2].parent == 0, "Small splits stay one level deep")
assert(#Split.groups("flow", { { unit = 1, box = box(0, 0), recipe = "gear" }, { unit = 2, box = box(3, 0), recipe = "gear" } },
  recipes) == 0, "One recipe is no process split")
print("CELL SPLIT RULES PASS: layout gaps, merge, cap, order, final products, co-products, loops, nested process steps")

-- Editor handlers.
local player, nauvis, FORCE = game.players[1], game.surfaces[1], game.forces.player
local saved_storage, saved_cursor = storage.production_cells, player.cursor_stack
local saved_translate, saved_clear_cursor, saved_print = player.request_translation, player.clear_cursor, player.print
storage.production_cells = nil
player.cursor_stack = { valid_for_read = true, name = Selection.tool, clear = function() end }
player.cursor_stack.set_stack = function(stack) player.cursor_stack.name = stack.name; return true end
player.clear_cursor = function() return true end
local translation_id = 500
player.request_translation = function() translation_id = translation_id + 1; return translation_id end
local printed
player.print = function(message) printed = message end

local next_unit = 980000
local function machine(x, y, recipe)
  next_unit = next_unit + 1
  local e = { valid = true, type = "assembling-machine", name = "assembling-machine-1",
    unit_number = next_unit, surface = nauvis, force = FORCE, position = { x = x, y = y },
    bounding_box = { left_top = { x = x - 1.4, y = y - 1.4 }, right_bottom = { x = x + 1.4, y = y + 1.4 } },
    crafting_speed = 1, products_finished = 0, crafting_progress = 0, bonus_progress = 0, _r = recipe }
  e.get_recipe = function() return { name = e._r } end
  return e
end
local function window() return player.gui.screen[Cells.NAME] end
local function click(tag, extra)
  local tags = { ssk_cell = tag }
  for k, v in pairs(extra or {}) do tags[k] = v end
  assert(Cells.on_click(player, { valid = true, tags = tags }))
end
local function shift_drag(entities)
  player.cursor_stack.name = Selection.tool
  Cells.on_alt_selected { item = Selection.tool, player_index = player.index, surface = nauvis, entities = entities,
    area = { left_top = { x = -10, y = -10 }, right_bottom = { x = 200, y = 10 } } }
end
local function draft() return storage.production_cells.drafts[player.index] end

-- Two separated blocks: copper cable on the left, gears on the right.
local left = { machine(0.5, 0.5, "copper-cable"), machine(3.5, 0.5, "copper-cable"), machine(6.5, 0.5, "copper-cable") }
local right = { machine(100.5, 0.5, "iron-gear-wheel"), machine(103.5, 0.5, "iron-gear-wheel") }
local all = { left[1], left[2], left[3], right[1], right[2] }
shift_drag(all)
local root = draft()
local session = root and root.session
assert(session and session.root == root and session.split_mode == "flow" and #session.staged == 2,
  "Shift-drag proposes one subdivision per separate process")
assert(session.active == 0, "The whole cell is shown first")
local cable, gears = session.staged[1], session.staged[2]
assert(cable.members[left[1].unit_number] and not cable.members[right[1].unit_number] and gears.members[right[2].unit_number],
  "Each subdivision holds its own block")
assert(cable.parent_draft == 0 and cable.proposed, "Subdivisions are nested in the whole cell")
assert(root.ports and not cable.ports and not gears.ports, "Proposals get their boundary when opened or applied")
assert(cable.name ~= "" and cable.name == cable.suggested_name, "Subdivisions are named after their product")
assert(not cable.stops and next(root.members) and #root.staged == 2, "Stops stay on the whole cell")
local panel = window().ssk_cell_panel
assert(panel.ssk_cell_drafts.split.mode.enabled ~= false, "Grouping can change before edits")
assert(panel.ssk_cell_drafts.nav.list.ssk_cell_draft_2, "Every proposal is listed")
local whole = panel.ssk_cell_drafts.nav.list.ssk_cell_draft_0.caption
assert(type(whole) == "table" and whole[1] == "production-flow.cells-whole-named" and whole[2] == root.name,
  "The whole cell's button says it is the whole cell")

-- A translated name reaches a subdivision that is not shown.
Cells.on_string_translated { player_index = player.index, id = gears.translation, translated = true, result = "Gears" }
assert(gears.name == "Gears" and window().ssk_cell_panel.ssk_cell_drafts.nav.list.ssk_cell_draft_2.caption == "Gears",
  "A background translation renames the proposal and its button")

-- Regrouping by final product replaces the proposals.
local function choose(index)
  Cells.on_split_mode(player, { valid = true, selected_index = index, tags = { ssk_cell_split_mode = true } })
end
choose(2)
assert(draft().session.split_mode == "layout" and #draft().session.staged == 2, "Layout grouping is the second choice")
choose(3)
session = draft().session
assert(session.split_mode == "product" and #session.staged == 2 and session.staged[1] ~= cable,
  "Changing the grouping regenerates the proposals")

-- An edited proposal locks the grouping.
click("draft_switch", { draft_index = 1 })
local first = session.staged[1]
assert(draft() == first, "Switch shows the subdivision")
assert(first.ports and (next(first.ports.inputs) or next(first.ports.outputs)), "Opening a proposal suggests its boundary")
local key = next(first.ports.inputs) or next(first.ports.outputs)
local side = first.ports.inputs[key] and "inputs" or "outputs"
click("port", { side = side, key = key })
assert(first.touched, "Toggling a slot marks the proposal edited")
choose(1)
assert(draft().session.split_mode == "product" and session.staged[1] == first, "Edited proposals keep their grouping")
assert(window().ssk_cell_panel.ssk_cell_drafts.split.mode.enabled == false, "The drop-down is locked after an edit")

-- Discard removes the shown subdivision and returns to its parent.
click("draft_discard")
assert(#session.staged == 1 and draft() == session.root and session.active == 0, "Discard returns to the parent")
assert(window().ssk_cell_panel.ssk_cell_drafts.split.mode.enabled ~= false, "Grouping unlocks once the edit is discarded")

assert(window().ssk_cell_panel.ssk_cell_drafts.split.result.caption[2] == 1, "Discard updates the visible count")

-- Nested subdivisions move up when their parent is discarded.
local nested = { name = "Nested", surface_index = 1, members = {}, parent_draft = 1, session = session }
session.staged[2] = nested
session.active = 1
storage.production_cells.drafts[player.index] = session.staged[1]
click("draft_discard")
assert(#session.staged == 1 and session.staged[1] == nested and nested.parent_draft == 0, "Nested drafts move up a level")
table.remove(session.staged, 1)

-- Apply saves the whole cell and the remaining proposals together.
choose(1)
session = draft().session
assert(#session.staged == 2, "Regroup restores proposals after the discard")
assert(not session.staged[1].ports and not session.staged[2].ports, "Regrouped proposals are not scanned yet")
local before = storage.production_cells.next_id
window().ssk_cell_panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name.text = "Block"
click("save")
local records = storage.production_cells.records
local whole = records[before]
assert(whole and whole.name == "Block" and records[before + 1] and records[before + 2], "Apply saves all three cells")
assert(records[before + 1].parent_id == before and records[before + 2].parent_id == before, "Subdivisions keep their parent")
for offset = 1, 2 do
  local ports = records[before + offset].ports
  assert(next(ports.inputs) and next(ports.outputs), "Apply suggests the boundary of proposals never opened")
end
assert(not draft(), "Apply closes the draft")

-- Shift-drag never replaces an edit in progress.
click("edit", { cell_id = before })
printed = nil
shift_drag(all)
assert(printed and draft().id == before and not draft().session, "Shift-drag while editing is refused")
Cells.cancel(player)

-- Too few groups: the drag still creates a normal draft.
shift_drag({ left[1], left[2] })
assert(draft() and draft().session and #draft().session.staged == 0,
  "One group leaves only the whole cell")
assert(window().ssk_cell_panel.ssk_cell_drafts.split.result, "The editor says no groups were found")
Cells.cancel(player)

for _, record in pairs(records) do if record.id >= before then records[record.id] = nil end end
storage.production_cells, player.cursor_stack = saved_storage, saved_cursor
player.request_translation, player.clear_cursor, player.print = saved_translate, saved_clear_cursor, saved_print
print("CELL SPLIT EDITOR PASS: Shift-drag proposals, background names, regroup, edit lock, discard, nested, apply, guards")
