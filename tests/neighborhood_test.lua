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

local function check_folded_gui(source, us, rows, totals, width)
  local c = player.gui.screen.add{ type = "flow", name = "neighborhood_test" }
  SK.fill(player, c, us, width or 950, 780, true, false, source)
  local checked_nodes, checked_rates, checked_ribbons = {}, {}, {}
  local mixed_note = "This total combines item and fluid rates."
  local function check_targets(e)
    local tags = e.tags
    local key = tags.ssk_sk == "inspector_folded" and tags.key or tags.ssk_label
    local row = rows[key]
    if row then
      local tooltip = LOC(e.tooltip)
      assert(tooltip:find("[img=utility/expand_dots]", 1, true) and tooltip:find("Members:", 1, true))
      assert(tooltip:find("\n" .. row.rate .. "\n", 1, true), tooltip)
      assert((tooltip:find(mixed_note, 1, true) ~= nil) == (row.mixed == true), tooltip)
      assert(tooltip:find("The highest-rate connections are shown individually.", 1, true), tooltip)
      if row.member then assert(tooltip:find(row.member, 1, true), tooltip) end
      if tags.ssk_sk == "inspector_folded" then
        assert(not tags.ssk_card_material)
        if e.type == "sprite-button" then
          assert(e.spec.style == "slot_button" and e.sprite == "utility/expand_dots")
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
  for _, path in ipairs(storage.sk_render[player.index .. ":focus"].paths) do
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
    transport.transport = { direction = "exports", material = focus, evidence = {} }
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
    for i, member in ipairs(folded.folded_members) do
      assert(member.key == again.folded_members[i].key and member.graph_key == again.folded_members[i].graph_key)
    end
    local prefix = ci == 1 and "ore" or ci == 2 and "part" or "use"
    local top_folded = "item/" .. prefix .. "-05"
    assert(folded.folded_members[1].key == top_folded and folded.folded_members[1].rate == (ci == 4 and 8 or 4))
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

local function test_folded_navigation()
  local source, node, link = fixture()
  local ore = "item/iron-ore"
  local retained_ore = "item/copper-ore"
  local recipe = "recipe/co-production"
  for i = 1, 8 do
    link("item/source-" .. i, focus, i + 2)
    link(focus, "item/sink-" .. i, i + 2)
  end
  for i = 9, 28 do link("item/source-" .. i, focus, i + 2) end
  node(retained_ore).prod, node(retained_ore).mining_source = 40, { rate = 40, resources = {} }
  link(retained_ore, focus, 40)
  node(ore).prod, node(ore).mining_source = 1, { rate = 1, resources = {} }
  link(ore, focus, 1)
  link(focus, recipe, 1)
  link(recipe, "item/gear", 1)
  link(recipe, "fluid/steam", 1)

  local function find(element, action, key, kind)
    local tags = element.tags
    if tags.ssk_sk == action and (not key or key == tags.key) and (not kind or kind == tags.kind) then return element end
    for _, child in ipairs(element.children) do
      local found = find(child, action, key, kind)
      if found then return found end
    end
  end
  for _, renderer in ipairs({"poly", "sprites"}) do
    local split = player.gui.screen.add{ type = "flow", name = "neighborhood_navigation", direction = "horizontal" }
    local left = split.add{ type = "flow", name = "ssk_balance_table", direction = "vertical" }
    left.style.minimal_width, left.style.minimal_height = 340, 460
    local balance = left.add{ type = "frame", name = "ssk_bal_root" }
    local table_scroll = balance.add{ type = "scroll-pane", name = "table_scroll" }
    local c = split.add{ type = "flow", name = "ssk_balance_flow_panel", direction = "vertical" }
    local us = config(1)
    us.renderer = renderer
    local function fill(full, auto)
      SK.fill(player, c, us, 950, 780, full, auto, source, nil, left)
    end
    fill(true, false)
    local chart_pane = c.ssk_sp
    local chart_width = chart_pane.ssk_canvas.style.width
    local function click(action, key, kind)
      local scope = action == "inspector_folded" and c or left.ssk_inspector_recipe or left.ssk_inspector_overflow
      local element = assert(find(assert(scope), action, key, kind), action .. " " .. (key or ""))
      return SK.on_click({element = element, player_index = player.index}, us)
    end
    local mined_bar = assert(find(c, "node", retained_ore .. "#input"))
    assert(mined_bar.tags.mining_node == "mining/" .. retained_ore .. "#input")
    assert(click("inspector_folded", "folded/0") == "none")
    local overflow = assert(left.ssk_inspector_overflow)
    local list = assert(overflow.ssk_inspector_members)
    assert(overflow.style.width == left.style.minimal_width and overflow.style.height == left.style.minimal_height)
    assert(not balance.visible and balance.table_scroll == table_scroll, "Overflow displaced the Balance table")
    assert(c.ssk_sp == chart_pane and chart_pane.style.height == 780 and chart_pane.ssk_canvas.style.width == chart_width,
      "Opening overflow changed chart geometry")
    assert(list.vertical_scroll_policy == "auto-and-reserve-space")
    assert(#list.ssk_inspector_rows.children > 18)
    assert(find(list, "inspector_member", ore, "item") and find(list, "inspector_member", ore, "mining"))
    local fingerprint = us.render_fingerprint
    local rate_change = source.links["item/source-1>" .. focus]
    rate_change.rate = rate_change.rate + 0.125
    fill(false, true)
    assert(left.ssk_inspector_overflow.ssk_inspector_members == list and us.render_fingerprint == fingerprint)
    assert(click("inspector_close") == "none" and not left.ssk_inspector_overflow and us.focus == focus)
    assert(balance.visible and left.ssk_bal_root == balance and table_scroll.valid)
    assert(c.ssk_sp == chart_pane and chart_pane.style.height == 780)
    fill(false, true)
    assert(us.render_fingerprint ~= fingerprint, "Closing overflow must resume graph updates")
    click("inspector_folded", "folded/2")
    overflow = assert(left.ssk_inspector_overflow)
    list = assert(overflow.ssk_inspector_members)
    assert(list.vertical_scroll_policy == "dont-show-but-allow-scrolling")
    assert(click("inspector_member", recipe, "recipe") == "none")
    local detail = assert(left.ssk_inspector_recipe)
    assert(detail.tags.key == recipe and not overflow.visible and us.focus == focus and not balance.visible)
    rate_change.rate = rate_change.rate + 0.125
    fill(false, true)
    assert(left.ssk_inspector_recipe == detail)
    assert(click("inspector_back") == "none" and not detail.valid and overflow.visible)
    assert(overflow.ssk_inspector_members == list and not balance.visible, "Back rebuilt the scrolled list")
    assert(click("inspector_member", recipe, "recipe") == "none")
    us.period = 3600
    fill(false, true)
    assert(not left.ssk_inspector_recipe and not left.ssk_inspector_overflow and balance.visible,
      "Changing scope must dismiss open recipe details")
    click("inspector_folded", "folded/0")
    local stale_member = assert(find(left, "inspector_member", ore, "item"))
    us.focus = retained_ore
    assert(SK.on_click({element = stale_member, player_index = player.index}, us) == "none" and us.focus == retained_ore)
    fill(false, true)
    assert(not left.ssk_inspector_overflow and not stale_member.valid and balance.visible)
    us.focus = focus
    fill(true, false)
    click("inspector_folded", "folded/0")
    assert(click("inspector_member", ore, "mining") == "rebuild")
    assert(us.focus == ore and us.focus_hist[#us.focus_hist] == focus and not left.ssk_inspector_overflow and balance.visible)
    fill(false, false)
    assert(find(c, "node", ore).tags.mining_node == "mining/" .. ore)
    assert(us.folded_visit and us.folded_visit.from == focus and us.folded_visit.to == ore)
    assert(SK.step_history(us, -1) and us.focus == focus and not us.folded_visit)
    fill(false, false)
    click("inspector_folded", "folded/0")
    assert(click("inspector_member", "item/source-1", "item") == "rebuild" and us.focus == "item/source-1")
    split.destroy()
    TREQ("scripts.canvas").clear(player.index)
  end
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
  }, 820)
end

local function test_staggered_fans()
  local function curved_config()
    local us = config(1)
    us.lines = "curves"
    return us
  end
  local function graph(count, stub, expanded)
    local source, node, link = fixture()
    if stub then node(focus).prod = 4 end
    for i = 1, count do
      local input, use = ("item/input-%02d"):format(i), ("item/use-%02d"):format(i)
      if stub then
        node(input).prod, node(input).cons = 2 * i, 3 * i
        node(use).prod, node(use).cons = 3 * i, 4 * i
      end
      link(input, focus, i)
      link(focus, use, 2 * i)
      if expanded then link(("item/raw-%02d"):format(i), input, i) end
    end
    return source
  end
  local function test_fan(L, col, incoming)
    local fan = L.inspector_fan[incoming and L.center_ci - 1 or L.center_ci]
    local left, right = fan.left, fan.right
    assert(right - left >= 48 - V.STUB)
    local previous
    for _, n in ipairs(col) do
      local l = incoming and n.outs[1] or n.ins[1]
      assert(not l.ortho and l.cx0 == left and l.cx1 == right)
      if previous then
        assert(l.y1 - previous.y1 - previous.t >= 3.99 and l.y2 - previous.y2 - previous.t >= 3.99,
          "A fan needs distinct ports at both ends. Shared bend intervals then preserve their order throughout.")
      end
      previous = l
      for _, p in ipairs(G.route(l, l.a.x + V.NODE_W, l.b.x, l.y1, l.y2)) do
        for _, neighbor in ipairs(col) do
          if neighbor ~= n then
            assert(p.x + p.w <= neighbor.x - V.STUB or p.x >= neighbor.x + V.node_label_width(L, neighbor)
              or p.y + p.h <= neighbor.top or p.y >= neighbor.y + neighbor.h,
              ("Ribbon %s > %s collided with neighboring %s"):format(l.from, l.to, neighbor.key))
          end
        end
      end
    end
  end
  local source = graph(16, true)
  local us = curved_config()
  local L = V.build(player, us, 950, 780, source)
  assert(L.content_h <= 780 and L.content_w == 950 and L.center_ci == 2 and L.nodes[focus].x == 459)
  assert(#L.cols[1] == 16 and #L.cols[3] == 16 and not L.nodes["folded/0"] and not L.nodes["folded/2"])
  for _, ci in ipairs({ 1, 3 }) do
    local col = L.cols[ci]
    for i, n in ipairs(col) do
      local expected = i % 2 == 1 and L.staggered_x[ci] or L.col_x[ci]
      assert(n.x == expected and (i == 1 or n.top > col[i - 1].top), "The logical order must follow the visible zigzag")
      assert(n.key:find(("%02d"):format(i), 1, true))
    end
    test_fan(L, col, ci == 1)
  end
  local again = V.build(player, us, 950, 780, source)
  for key, n in pairs(L.nodes) do
    assert(n.top == again.nodes[key].top and n.x == again.nodes[key].x, "Live layout refresh moved a node")
  end
  local crowded = V.build(player, curved_config(), 950, 780, graph(19))
  assert(crowded.nodes["folded/0"].folded_rate == 10 and crowded.nodes["folded/2"].folded_rate == 20)
  assert(LOC(crowded.nodes["folded/0"].caption) == "+4 others")
  local narrow = V.build(player, curved_config(), 800, 780, source)
  local short = V.build(player, curved_config(), 950, 445, source)
  for _, layout in ipairs({ narrow, short }) do
    assert(not next(layout.staggered_x) and #layout.cols[1] == N.MAX_COLUMN_NODES)
    assert(layout.nodes["folded/0"].folded_rate == 45)
    test_fan(layout, layout.cols[1], true)
    test_fan(layout, layout.cols[3], false)
  end
  local compact = V.build(player, curved_config(), 340, 780, source)
  for _, layout in ipairs({ L, narrow, compact }) do
    local center = layout.nodes[focus]
    local last = center.ins[#center.ins]
    assert(last.cx1 == center.x - V.STUB and center.stub_in_y - last.y2 - last.t >= 3.99,
      "The incoming bends must finish before the center's residual stub")
  end
  test_fan(compact, compact.cols[1], true)
  test_fan(compact, compact.cols[3], false)
  local sparse = V.build(player, curved_config(), 950, 780, graph(4))
  assert(not next(sparse.staggered_x) and sparse.nodes[focus].x == L.nodes[focus].x)
  test_fan(sparse, sparse.cols[1], true)
  test_fan(sparse, sparse.cols[3], false)
  local deep_config = curved_config()
  deep_config.input_depth = 2
  local deep_source = graph(12, true, true)
  for _, connection in ipairs({
    { "item/raw-11", "item/input-01", 2 },
    { "item/raw-12", "item/input-02", 3 },
    { "item/raw-12", "item/input-10", 4 },
  }) do
    local from, to, rate = table.unpack(connection)
    deep_source.links[from .. ">" .. to] = { from = from, to = to, rate = rate, details = {} }
  end
  local expanded = V.build(player, deep_config, 950, 780, deep_source)
  assert(expanded.center_ci == 3 and #expanded.cols[2] == N.MAX_COLUMN_NODES
    and not next(expanded.staggered_x) and expanded.content_h <= 780)
  test_fan(expanded, expanded.cols[2], true)
  test_fan(expanded, expanded.cols[4], false)
  local upstream = assert(expanded.inspector_fan[1])
  assert(upstream.right == expanded.col_x[2] - V.STUB and upstream.right - upstream.left >= 48)
  local function check_ports(links, field)
    assert(#links >= 3)
    for i, l in ipairs(links) do
      assert(l.cx0 == upstream.left and l.cx1 == upstream.right and not l.ortho)
      if i > 1 then
        local previous = links[i - 1]
        assert(l[field] - previous[field] - previous.t >= 3.99)
      end
    end
  end
  check_ports(expanded.nodes["folded/1"].ins, "y2")
  check_ports(expanded.nodes["item/raw-12#input2"].outs, "y1")
  deep_config.lines = "metro"
  local metro = V.build(player, deep_config, 950, 780, deep_source)
  local from_11 = metro.nodes["item/raw-11#input2"].outs[1]
  local from_12 = metro.nodes["item/raw-12#input2"].outs[1]
  assert(from_11.y1 < from_12.y1 and from_11.y2 > from_12.y2, "The upstream fixture must cross")
  for _, l in ipairs(metro.links) do
    if l.a.ci == 1 then assert(not l.ortho, "A crossing upstream fan must use one common bend shape") end
  end
end

local function test_fan_right_angles()
  local a, b = { x = 24, ci = 1 }, { x = 500, ci = 2 }
  local L = { col_x = { a.x, b.x }, label_w = { 168, 148 }, links = {},
    inspector_fan = { [1] = { left = 200, right = 500 } } }
  for i, source_y in ipairs({ 20, 100, 440, 500 }) do
    L.links[i] = { a = a, b = b, y1 = source_y, y2 = 290 + 10 * i, t = 6 }
  end
  V.route(L, { lines = "metro" }, true)
  for _, l in ipairs(L.links) do assert(l.ortho, "Right angles fit with space between full bends") end
  local function clear(a, b)
    assert(a.ortho.xv + a.t + a.ortho.R + 4 <= b.ortho.xv - b.ortho.R + 1e-6)
  end
  clear(L.links[2], L.links[1])
  clear(L.links[3], L.links[4])
  L.inspector_fan[1].left = 480
  V.route(L, { lines = "metro" }, true)
  for _, l in ipairs(L.links) do assert(not l.ortho, "Insufficient space must fall back together with no colliding tracks") end
end

local function test_return_clearance_with_dense_neighbors()
  local source, node, link = fixture()
  local catalyst = "item/input-11"
  for i = 1, 16 do link(("item/input-%02d"):format(i), focus, i) end
  node(catalyst).catalyst = 1
  local L = V.build(player, config(1), 950, 780, source)
  V.route_returns(L)
  local route = assert(L.returns[1])
  local endpoint = route.sources[1]
  assert(endpoint.group_key == catalyst and route.rate == 1)
  local leg = route.source_legs[1]
  local x = leg and leg.x or endpoint.x + V.NODE_W + route.offset
  for _, n in ipairs(L.cols[1]) do
    if n.top > endpoint.top then
      assert(x >= n.x + V.node_label_width(L, n) or x + 2 <= n.x,
        ("Return from %s crosses the header of %s"):format(endpoint.key, n.key))
    end
  end
  assert(not next(L.staggered_x) and #L.cols[1] == N.MAX_COLUMN_NODES)
  assert(L.nodes["folded/0"].folded_rate == 45)
  assert(L.inspector_fan[1], "A return must not remove the separated center ports")

  node(catalyst).catalyst = nil
  node(focus).catalyst = 1
  local centered = V.build(player, config(1), 950, 780, source)
  assert(#centered.returns == 1 and #centered.cols[1] == 16 and centered.staggered_x[1],
    "A return entirely within the selected column does not need wider gaps")
  node(focus).catalyst = nil
  source.fuel_returns = { { key = focus, consumers = { { key = catalyst, rate = 1 } } } }
  local fuel = V.build(player, config(1), 950, 780, source)
  assert(#fuel.returns == 1 and fuel.returns[1].fuel and not next(fuel.staggered_x))
end

local function test_staggered_bend_room()
  local function build(w, inputs, uses)
    local source, node, link = fixture()
    node(focus).prod = 2
    for i = 1, inputs do link(("item/input-%02d"):format(i), focus, i) end
    for i = 1, uses do link(focus, ("item/use-%02d"):format(i), i) end
    local L = V.build(player, config(1), w, 780, source)
    assert(L.content_w == w and L.label_w[1] == 168 and L.label_w[3] == 148 and L.label_w[2] >= 90)
    for _, fan in pairs(L.inspector_fan) do assert(fan.right - fan.left >= 48) end
    return L
  end
  local both = build(950, 16, 16)
  local function check(w, inputs, uses, shift, fan, extra)
    local L = build(w, inputs, uses)
    assert(L.nodes[focus].x == math.floor((w - V.NODE_W) / 2) + shift)
    if fan then
      local old, new = both.inspector_fan[fan], L.inspector_fan[fan]
      assert(new.right - new.left >= old.right - old.left + extra)
    end
  end
  check(950, 16, 2, 90, 1, 90)
  check(950, 2, 16, -90, 2, 90)
  check(950, 16, 0, 175, 1, 175)
  check(950, 0, 16, -175, 2, 175)
  check(950, 2, 2, 0)
  check(920, 16, 2, 78)
  check(920, 2, 16, -90)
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
    for i, n in ipairs(col) do
      if mode == "contrast" then
        assert(i == 1 or n.color ~= col[i - 1].color, "Adjacent nodes must use distinct contrast colours")
      else
        assert(n.color == base.color, "alias must have the same color as the real material")
      end
    end
  end
  assert(P.material(focus) == P.material(focus .. "#input"))
  assert(P.GREY == P.NCAT + 1 and P.tint(P.GREY).a == 0.25 and table.concat(P.rgb(P.GREY), ",") == "160,160,160",
    "The grey swatch follows the categorical palette and retains its tint")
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
test_staggered_fans()
test_fan_right_angles()
test_return_clearance_with_dense_neighbors()
test_staggered_bend_room()
test_folded_navigation()
test_material_colors()
test_inspector_routes()
print("NEIGHBORHOOD PASS: shared recipe allocation, folded rates and tooltips, neutral color and gap routing")
