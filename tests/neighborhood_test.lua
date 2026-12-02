local N, V, SK = TREQ("scripts.neighborhood"), TREQ("scripts.view"), TREQ("scripts.sankey_ui")
local G, P = TREQ("scripts.ribbon_geometry"), TREQ("shared.palette")
local player, focus = game.players[1], "item/iron-plate"

local function fixture()
  local source = { nodes = {}, links = {} }
  local function node(key)
    local n = source.nodes[key]
    if not n then
      n = { key = key, kind = key:match("^(%a+)/"), prod = 0, cons = 0, loops = {}, contrib = {} }
      source.nodes[key] = n
    end
    return n
  end
  local function link(from, to, rate, recipe)
    node(from); node(to)
    local detail = { from = from, to = to, rate = rate, recipe = recipe }
    local l = { from = from, to = to, rate = rate, details = recipe and { detail } or {} }
    source.links[from .. ">" .. to] = l
    return l
  end
  return source, node, link
end

local function config(depth, selected)
  local us = { view = "focus", neighborhood = true, focus = selected or focus, input_depth = depth,
    period = 600, renderer = "poly", heights = "linear", lines = "metro", show_labels = true }
  SK.defaults(us)
  return us
end

local function test_shared_recipe_allocation()
  local source, node, link = fixture()
  local recipe, fluid, ore = "recipe/co-production", "fluid/water", "item/iron-ore"
  local ingredient = link(ore, recipe, 14, recipe)
  ingredient.details[1].rate = 10
  ingredient.details[2] = { from = ore, to = recipe, recipe = recipe, rate = 4 }
  link(fluid, recipe, 6, recipe)
  link(recipe, focus, 5, recipe)
  link(recipe, "fluid/steam", 15, recipe)
  local material = node(focus)
  material.prod, material.contrib = 7, { { rate = 5, via = { recipe } } }

  local nodes, links = N.build(source.nodes, source.links, { residuals = {} }, focus)
  local a, b = links[ore .. "#input>" .. focus], links[fluid .. "#input>" .. focus]
  assert(a.rate == 3.5 and b.rate == 1.5 and a.rate + b.rate == 5, "ingredients must follow the 5/20 output share")
  assert(a.details[1].rate == 2.5 and a.details[2].rate == 1 and b.details[1].rate == 1.5)
  assert(a.details[1] ~= ingredient.details[1] and a.details[1].recipe == recipe)
  assert(a.note[1] == "production-flow.shared-recipe-input")
  assert(ingredient.rate == 14 and ingredient.details[1].rate == 10 and ingredient.details[2].rate == 4)
  assert(material.contrib[1].via[1] == recipe and not node(ore).group_key)
  assert(nodes[focus].contrib[1].rate == 5 and #nodes[focus].contrib[1].via == 2)
  local layout = V.build(player, config(1), 950, 780, source)
  assert(layout.nodes[focus].stub_in == 2, "only the unexplained production belongs in other sources")
end

local function test_zero_output_share()
  local source, _, link = fixture()
  local recipe = "recipe/co-production"
  link("item/iron-ore", recipe, 14, recipe)
  link(recipe, focus, 0, recipe)
  local other = link(recipe, "fluid/steam", 0, recipe)
  for _, rate in ipairs({ 0, 10 }) do
    other.rate = rate
    local nodes, links = N.build(source.nodes, source.links, { residuals = {} }, focus)
    assert(nodes[focus] and next(nodes, focus) == nil and next(links) == nil, "zero output produced an ingredient")
  end
end

local function check_folded_gui(source, us, rows, totals)
  local c = player.gui.screen.add{ type = "flow", name = "neighborhood_test" }
  SK.fill(player, c, us, 950, 780, true, false, source)
  local checked_nodes, checked_rates, checked_ribbons = {}, {}, {}
  local mixed_note = "This total combines item and fluid rates."
  local function check_targets(e)
    local tags = e.tags
    local key = tags.ssk_folded and tags.key or tags.ssk_label
    local row = rows[key]
    if row then
      local tooltip = LOC(e.tooltip)
      assert(tooltip:find("[img=utility/expand_dots]", 1, true) and tooltip:find("Members:", 1, true))
      assert(tooltip:find("\n" .. row.rate .. "\n", 1, true), tooltip)
      assert((tooltip:find(mixed_note, 1, true) ~= nil) == (row.mixed == true), tooltip)
      assert(tooltip:find("The highest-rate connections are shown individually.", 1, true), tooltip)
      if row.member then assert(tooltip:find(row.member, 1, true), tooltip) end
      if tags.ssk_folded then
        assert(not tags.ssk_card_material)
        if e.type == "sprite-button" then
          assert(e.spec.style == "slot_button" and e.sprite == "utility/expand_dots")
        end
        local selected = us.focus
        for _, modifiers in ipairs({ {}, { shift = true }, { alt = true } }) do
          modifiers.element, modifiers.player_index = e, player.index
          assert(SK.on_click(modifiers, us) == "none")
          assert(us.focus == selected and not us.pinned and not us.sel)
        end
      end
      checked_nodes[key] = (checked_nodes[key] or 0) + 1
    elseif rows[tags.ssk_rate] then
      assert(LOC(e.caption) == rows[tags.ssk_rate].rate)
      checked_rates[tags.ssk_rate] = true
    elseif tags.ssk_sk == "ribbon" then
      local id = tags.from .. ">" .. tags.to
      local total = totals[id]
      if total then
        local tooltip = LOC(e.tooltip)
        local rate = tooltip:match("\nTotal flow  ([^\n]+)")
        assert(rate and rate:gsub(" +$", "") == total.rate, tooltip)
        assert((tooltip:find(mixed_note, 1, true) ~= nil) == (total.mixed == true), tooltip)
        checked_ribbons[id] = true
      end
    end
    for _, child in ipairs(e.children) do check_targets(child) end
  end
  check_targets(c)
  for key in pairs(rows) do
    assert(checked_nodes[key] == 3 and checked_rates[key], "folded row needs a label, rate, icon and bar")
  end
  for id in pairs(totals) do assert(checked_ribbons[id], "missing ribbon tooltip for " .. id) end
  for _, path in ipairs(storage.sk_render[player.index].paths) do
    assert((path.color == P.INSPECTOR_FOLDED) == (rows[path.from] ~= nil or rows[path.to] ~= nil),
      "only ribbons touching a fold should use its neutral grey")
  end
  c.destroy()
  TREQ("scripts.canvas").clear(player.index)
end

local function test_folded_columns()
  local function graph(reverse)
    local source, node, link = fixture()
    local count = N.MAX_COLUMN_NODES + 3
    local material = node(focus)
    for index = 1, count do
      local i = reverse and count - index + 1 or index
      local ore = i == 1 and "fluid/water" or ("item/ore-%02d"):format(i)
      local part, use = ("item/part-%02d"):format(i), ("item/use-%02d"):format(i)
      local rate = i <= 3 and 1 or i == 5 and 4 or i
      link(ore, part, rate)
      link(part, focus, rate)
      link(focus, use, 2 * rate)
      material.prod, material.cons = material.prod + rate, material.cons + 2 * rate
      material.contrib[#material.contrib + 1] = { rate = rate, via = { part } }
    end
    local transport = link(focus, "transport/exports/" .. focus, 0.5)
    transport.transport = { direction = "exports", material = focus }
    node(transport.to).transport = transport.transport
    return source
  end
  local source = graph(false)
  local us = config(2)
  local L = V.build(player, us, 950, 780, source)
  local reversed = V.build(player, config(2), 950, 780, graph(true))
  local upstream, materials, uses
  assert(#L.cols == 4 and #L.cols[L.center_ci] == 1 and L.nodes[focus].stub_in == 0
    and L.nodes[focus].stub_out == 0, "folding must preserve the selection and account for drawn production and uses")
  for _, ci in ipairs({ 1, 2, 4 }) do
    local col, other = L.cols[ci], reversed.cols[ci]
    assert(#col == N.MAX_COLUMN_NODES and #other == #col)
    for i, n in ipairs(col) do assert(n.key == other[i].key and n.top == other[i].top) end
    local folded, again = col[#col], other[#other]
    assert(folded.kind == "folded" and folded.caption[2] == (ci == 4 and 5 or 4))
    assert(folded.color == P.INSPECTOR_FOLDED and folded.color ~= P.GREY)
    assert(folded.folded_rate == (ci == 4 and 14.5 or 7))
    assert(table.concat(folded.members, ",") == table.concat(again.members, ","))
    local prefix = ci == 1 and "ore" or ci == 2 and "part" or "use"
    local top_folded = "item/" .. prefix .. "-05"
    assert(folded.members[1] == top_folded and folded.member_rates[top_folded].rate == (ci == 4 and 8 or 4))
    assert(L.nodes["item/" .. prefix .. "-04" .. (ci == 1 and "#input2" or ci == 2 and "#input" or "#use")],
      "equal rates must keep the first material by key")
    local edges = ci == 4 and folded.ins or folded.outs
    assert(#edges == 1 and edges[1].rate == folded.folded_rate, "merged ribbon must sum the folded flows")
    if ci == 1 then
      upstream = folded.key
      assert(edges[1].w == 6 + L.fluid_factor, "mixed input ribbons must still use the fluid drawing scale")
    elseif ci == 2 then
      materials = folded.key
    else
      uses = folded.key
    end
  end
  assert(LOC({ "production-flow.inspector-folded-count", 1 }) == "+1 other")
  assert(LOC(L.cols[2][N.MAX_COLUMN_NODES].caption) == "+4 others")
  check_folded_gui(source, us, {
    [upstream] = { rate = "7.00/s", mixed = true },
    [materials] = { rate = "7.00 items/s", member = "[item=part-05] part 05  4.00 items/s" },
    [uses] = { rate = "14.5 items/s" },
  }, {
    [upstream .. ">" .. materials] = { rate = "7/s", mixed = true },
    [materials .. ">" .. focus] = { rate = "7 items/s" },
    [focus .. ">" .. uses] = { rate = "14.5 items/s" },
  })
end

local function test_folded_fluid_rates()
  local source, _, link = fixture()
  local selected = "fluid/steam"
  for i = 1, N.MAX_COLUMN_NODES + 1 do
    link("fluid/input-" .. i, selected, i)
    link(selected, "item/use-" .. i, 2 * i)
  end
  local us = config(1, selected)
  us.renderer = "sprites"
  check_folded_gui(source, us, {
    ["folded/0"] = { rate = "3.00 fluid/s" },
    ["folded/2"] = { rate = "6.00 fluid/s" },
  }, {
    ["folded/0>" .. selected] = { rate = "3 fluid/s" },
    [selected .. ">folded/2"] = { rate = "6 fluid/s" },
  })
end

local function test_material_colors()
  for _, mode in ipairs({ "destination", "source", "contrast" }) do
    local base = { key = focus, ins = {}, y = 0 }
    V.assign_colors({ nodes = { base }, cols = { { base } } }, { color_mode = mode })
    local nodes, col = {}, {}
    for i, suffix in ipairs({ "", "#input", "#input2", "#use" }) do
      local key = focus .. suffix
      local n = { key = key, group_key = focus, ins = {}, y = i }
      nodes[key], col[i] = n, n
    end
    V.assign_colors({ nodes = nodes, cols = { col } }, { color_mode = mode, neighborhood = true })
    for _, n in ipairs(col) do assert(n.color == base.color, "alias must have the same color as the real material") end
  end
  assert(P.material(focus) == P.material(focus .. "#input"))
  assert(P.GREY == 17 and P.tint(P.GREY).a == 0.25 and table.concat(P.rgb(P.GREY), ",") == "160,160,160",
    "the existing grey index and tint must stay stable for other charts")
  assert(P.tint(P.INSPECTOR_FOLDED).a == 1 and table.concat(P.rgb(P.INSPECTOR_FOLDED), ",") == "150,150,150",
    "the folded swatch and ribbon need an opaque neutral grey")
end

local function test_inspector_routes()
  local function check_gap(target_x, count)
    local x, label = 24, 128
    local a, b, skipped = { x = x, ci = 1 }, { x = target_x, ci = 2 }, { x = target_x + 240, ci = 3 }
    local L = { col_x = { a.x, b.x, skipped.x }, label_w = { label, label, label }, links = {} }
    for i = 1, count do
      L.links[i] = { from = "item/source-" .. i, to = "item/target", a = a, b = b, y1 = i, y2 = 500, t = 6 }
    end
    local late = { from = "item/source", to = "item/skipped", a = a, b = skipped, y1 = 20, y2 = 500, t = 6 }
    L.links[count + 1] = late
    V.route(L, { lines = "metro" }, true)
    assert(late.route == "late" and late.cx0 >= b.x + label and late.cx1 == skipped.x)
    local vertical = {}
    for i = 1, count do
      local l = L.links[i]
      assert(l.route == "direct" and l.cx0 >= a.x + label and l.cx1 == target_x)
      for _, p in ipairs(G.route(l, a.x + V.NODE_W, b.x, l.y1, l.y2)) do
        if p.vertical then
          assert(p.x >= l.cx0 and p.x + p.w <= l.cx1, "a vertical track encroached on a label or node")
          vertical[#vertical + 1] = p
        end
      end
    end
    table.sort(vertical, function(a, b) return a.x < b.x end)
    for i = 2, #vertical do
      assert(vertical[i - 1].x + vertical[i - 1].w <= vertical[i].x, "vertical tracks overlap")
    end
    return vertical
  end
  local wide, compressed, crowded = check_gap(330, 4), check_gap(206, 4), check_gap(206, 10)
  assert(#wide == 4 and #compressed == 4 and #crowded >= 4 and #crowded < 10)
  assert(wide[2].x - wide[1].x > compressed[2].x - compressed[1].x,
    "tracks must spread out in a wide gap and compress uniformly in a narrow one")
  for i = 3, #compressed do
    assert(math.abs((compressed[2].x - compressed[1].x) - (compressed[i].x - compressed[i - 1].x)) <= 1)
  end
end

test_shared_recipe_allocation()
test_zero_output_share()
test_folded_columns()
test_folded_fluid_rates()
test_material_colors()
test_inspector_routes()
print("NEIGHBORHOOD PASS: shared recipe allocation, folded rates and tooltips, neutral color and gap routing")
