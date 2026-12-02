local View = TREQ("scripts.view")
local Geometry = TREQ("scripts.ribbon_geometry")
local Model = TREQ("scripts.model")
local Mining = TREQ("scripts.mining_details")
local Transport = TREQ("scripts.transport_flows")
local Budget = TREQ("scripts.chart_budget")
local Groups = TREQ("scripts.groups")
local SK = TREQ("scripts.sankey_ui")
local UI = TREQ("scripts.ui")
local RateCard = TREQ("scripts.rate_card_ui")
local player = game.players[1]
local surface, force = player.surface, player.force
local old_build, old_query, old_filter = Model.build, Transport.query, prototypes.get_entity_filtered
local old_find, old_groups = surface.find_entities_filtered, Groups.of
local old_mining, old_patches = storage.mining_cache, storage.resource_patch_cache
local old_tick = game.tick

local ore, iron, oil = "item/copper-ore", "item/iron-ore", "fluid/crude-oil"
local water, plate, circuit = "fluid/water", "item/copper-plate", "item/electronic-circuit"
local function product(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  return { type=kind, name=name }
end
local resources = {
  deposit = { name="deposit", mineable_properties={ minable=true,
    products={product(ore), product(iron)}, required_fluid="sulfuric-acid", fluid_amount=1 } },
  oilfield = { name="oilfield", mineable_properties={ minable=true, products={product(oil)} } },
}
prototypes.get_entity_filtered = function(filters)
  if filters[1].type == "resource" then return resources end
  return old_filter(filters)
end
local active, finds = true, 0
surface.find_entities_filtered = function(filter)
  if filter.type ~= "mining-drill" then return old_find(filter) end
  finds = finds + 1
  if not active or filter.force ~= force then return {} end
  return {
    {name="electric-mining-drill", mining_target={valid=true, type="resource", name="deposit"}},
    {name="electric-mining-drill", mining_target={valid=true, type="resource", name="deposit"}},
    {name="pumpjack", mining_target={valid=true, type="resource", name="oilfield"}},
  }
end
Mining.invalidate()
local totals = {
  [water]={prod=4, cons=4}, [ore]={prod=10, cons=8, meas_in=4, other_src=6},
  [iron]={prod=3, cons=0, other_src=3}, [oil]={prod=80, cons=0, other_src=80},
  [plate]={prod=5, cons=0}, [circuit]={prod=3, cons=0},
}
local edges = {
  {from=water,to="recipe/fixture-recover",rate=4},
  {from="recipe/fixture-recover",to=ore,rate=4},
  {from=ore,to="recipe/fixture-smelt",rate=5},
  {from="recipe/fixture-smelt",to=plate,rate=5},
  {from=ore,to="recipe/fixture-circuit",rate=3},
  {from="recipe/fixture-circuit",to=circuit,rate=3},
}
Model.build = function()
  return { seconds=600, residuals=totals, edges=edges, used={}, rates={nodes=totals, recipes={}} }
end
local imports, excluded = 0, false
Transport.query = function()
  return {receipt_stats_excluded=excluded, materials=imports > 0 and {
    [ore]={imports={received_rate=imports, activity=true}},
  } or {}}
end
local function chart(options)
  local us = { view="detail", split_raw=false, period=600, heights="linear", tier_mode="depth" }
  for key, value in pairs(options or {}) do us[key] = value end
  SK.defaults(us)
  return us
end
local function build(options)
  return View.build(player, chart(options), 1400, 900)
end
local function near(actual, expected)
  assert(actual and math.abs(actual-expected) < 1e-8, tostring(actual) .. " ~= " .. tostring(expected))
end
local function source(L, key, rate)
  local bar = assert(L.nodes["mining/"..key], "Missing mining source for "..key)
  local target, link = L.nodes[key], bar.outs[1]
  assert(bar.kind == "mining" and bar.ci + 1 == target.ci and link.b == target and link.mining and not link.transport)
  near(link.rate, rate)
  near(bar.sout, rate)
  assert(target.sin >= rate and target.wvalue >= link.w)
  return target, bar
end
local function conservation(n, recipes, mining)
  near(n.prod, recipes + mining + n.stub_in)
end
local full = build()
local copper = source(full, ore, 6)
conservation(copper, 4, 6)
near(copper.sin, 10)
source(full, iron, 3)
local _, pump = source(full, oil, 80)
near(pump.outs[1].w, 80 * player.mod_settings["ssk-fluid-scale"].value)
assert(pump.mining.resources.oilfield.drills.pumpjack == 1)
assert(finds == 1, "Every material and chart must share the census")
local masked = source(build({hidden={[water]=true}}), ore, 6)
conservation(masked, 0, 6)
near(masked.stub_in, 4)
imports = 2
local imported = source(build(), ore, 4)
near(imported.stub_in, 2)
excluded = true
source(build(), ore, 6)
imports, excluded = 0, false

-- Circulating recipe product and a reversing recipe are both measured
-- recipe production, even when their recipes and returns are masked.
local circulating = {
  {from=water,to="recipe/fixture-cycle",rate=1},
  {from=ore,to="recipe/fixture-cycle",rate=3},
  {from="recipe/fixture-cycle",to=ore,rate=5},
  {from=water,to="recipe/fixture-reverse",rate=1,reversing=true},
  {from="recipe/fixture-reverse",to=ore,rate=1,reversing=true},
}
totals[ore].prod = 16
for _, edge in ipairs(circulating) do edges[#edges + 1] = edge end
local cycled = source(build(), ore, 6)
conservation(cycled, 4 + 2 + 3 + 1, 6)
local masked_cycle = source(build({hidden={[water]=true}}), ore, 6)
conservation(masked_cycle, 3, 6)
for _ = 1, #circulating do edges[#edges] = nil end
totals[ore].prod = 10

local selected, selected_bar = source(build({view="focus",focus=ore,focus_steps=0}), ore, 6)
near(selected.y + selected.h / 2, selected_bar.y + selected_bar.h / 2)
local preset = build({preset="roots:"..plate})
source(preset, ore, 6)
assert(not preset.nodes["mining/"..iron])
local neighborhood = build({view="focus",focus=ore,neighborhood=true,input_depth=4})
local neighbor, neighbor_bar = source(neighborhood, ore, 6)
near(neighbor.y + neighbor.h / 2, neighbor_bar.y + neighbor_bar.h / 2)
for _, col in ipairs(neighborhood.cols) do assert(#col > 0, "Empty mining neighborhood column") end
source(build({view="focus",focus=plate,neighborhood=true,input_depth=1}), ore.."#input", 6)
assert(not build({view="focus",focus=plate,neighborhood=true,hidden={[ore]=true}}).nodes["mining/"..ore.."#input"])
assert(not build({hidden={[ore]=true}}).nodes["mining/"..ore])
local tech = build({tier_mode="tech"})
source(tech, ore, 6)
local tier = tech.nodes[ore].tier
source(build({tier_mode="tech",tier_lo=tier,tier_hi=tier}), ore, 6)

local copper_group = old_groups(player.index, plate)
local iron_group = old_groups(player.index, "item/iron-gear-wheel")
Groups.of = function(pi, key)
  if key == ore or key == iron then return copper_group end
  if key == circuit then return iron_group end
  return old_groups(pi, key)
end
local grouped = source(build({collapsed={[copper_group]=true}}), "group/"..copper_group, 9)
assert(grouped.kind == "group")
near(grouped.stub_in, 0) -- Smelting inside the group accounts for all five plates.
local super = Groups.info(player.index, copper_group).super
local overview = source(build({view="overview"}), "group/@"..super, 9)
near(overview.stub_in, 0)
imports = 2
near(source(build({collapsed={[copper_group]=true}}), "group/"..copper_group, 7).stub_in, 2)
near(source(build({view="overview"}), "group/@"..super, 7).stub_in, 2)
imports = 0
totals[plate].prod = 3 -- The aggregate production sample caps the available residual.
near(source(build({collapsed={[copper_group]=true}}), "group/"..copper_group, 7).stub_in, 0)
near(source(build({view="overview"}), "group/@"..super, 7).stub_in, 0)
totals[plate].prod = 5
assert(not build({collapsed={[copper_group]=true},hidden={["group/"..copper_group]=true}}).nodes["mining/group/"..copper_group])
Groups.of = function(pi, key)
  if key == circuit then return iron_group end
  return old_groups(pi, key)
end
local split = build({split_raw=true})
local split_total, prod_total, copies = 0, 0, 0
for key, n in pairs(split.nodes) do
  if n.base == ore then
    local mined = 6 * n.share
    source(split, key, mined)
    conservation(n, n.sin-mined, mined)
    split_total, prod_total, copies = split_total + mined, prod_total + n.prod, copies + 1
  end
end
assert(copies == 2, "Raw supply was not split across two consuming lanes")
near(split_total, 6)
near(prod_total, 10)

local function check_placement(L, require_leading, require_interior)
  local leading, interior = 0, 0
  for _, col in ipairs(L.cols) do
    local bottom, last_target = -math.huge, -math.huge
    for _, n in ipairs(col) do
      assert(n.top >= bottom - 1e-6, "Label or bar slot overlaps at " .. n.key)
      bottom = n.top + n.slot
      if n.mining then
        local target = L.nodes[n.mining_target]
        local target_y = target.y + target.h / 2
        assert(target_y > last_target, "Mining ribbons cross at " .. n.key)
        last_target = target_y
        near(n.y + n.h / 2, target_y)
      end
    end
  end
  for _, bar in pairs(L.nodes) do
    if bar.mining then
      local target = L.nodes[bar.mining_target]
      local distance = math.abs(bar.y + bar.h / 2 - target.y - target.h / 2)
      for _, other in ipairs(L.cols[bar.ci]) do
        assert(bar == other or math.min(bar.top + bar.slot, other.top + other.slot)
          <= math.max(bar.top, other.top) + 1e-6, "Mining slot overlaps " .. other.key)
      end
      if bar.sub then
        assert(bar.sub == target.sub and bar.top >= bar.sub.y0 - 1e-6
          and bar.top + bar.slot <= bar.sub.y1 + 1e-6, "Mining escaped its lane band")
      end
      if bar.ci == 1 then near(distance, 0); leading = leading + 1
      else interior = interior + 1 end
    end
  end
  assert(not require_leading or leading >= require_leading, "Missing leading mining fixture")
  assert(not require_interior or interior >= require_interior, "Missing interior mining fixture")
end
for _, layout in ipairs({"lanes", "clean"}) do
  local options = {layout=layout, split_raw=true}
  local us = chart(options)
  local first = View.build(player, us, 1400, 900)
  check_placement(first, 2, 1)
  check_placement(View.build(player, us, 1400, 900), 2, 1)
  check_placement(build({layout=layout, view="overview"}), 2, 1)
  check_placement(build({layout=layout, collapsed={[copper_group]=true}}), 2, 1)
end
local raw_lane = build({layout="lanes"})
check_placement(raw_lane, 2, 1)
assert(raw_lane.nodes["mining/"..ore].sub == raw_lane.nodes["mining/"..iron].sub,
  "Fixture must place multiple mining bars in the same sub-lane")
Groups.of = old_groups

-- Model the captured geometry directly so the regression is independent of
-- the modded recipe catalog, graph budgets, and automatic ordering heuristics.
local function check_stacked_ores(view, layout)
  local L = {nodes={}, cols={{},{},{},{}}, links={}, has_mining=true, min_t=6}
  local pos = {}
  local function node(key, ci, weight, group, order)
    local n = {key=key,ci=ci,kind="item",lane="resources",group=group,
      ginfo={order=order,super_order=1},ins={},outs={},wvalue=weight,w_stub_in=0,w_stub_out=0}
    local col = L.cols[ci]
    pos[key] = #col + 1
    col[#col + 1], L.nodes[key] = n, n
    return n
  end
  local function link(from, to, weight, mining)
    local edge = {a=from,b=to,from=from.key,to=to.key,mining=mining,w=weight}
    L.links[#L.links + 1] = edge
    from.outs[#from.outs + 1], to.ins[#to.ins + 1] = edge, edge
    return edge
  end
  local group = view == "overview" and "inputs@resources" or "resources"
  local stone_key = "item/stone#tab:resources"
  local lead = node("mining/" .. stone_key, 1, 31, group, 1)
  local dirty = node("recipe/dirty-water", 2, 35, group, 1)
  local first, second = ore, iron
  if view == "overview" then first, second = iron, ore end
  local bar1 = node("mining/" .. first, 2, 120, group, 1)
  local bar2 = node("mining/" .. second, 2, 85, group, 1)
  local stone = node(stone_key, 2, 32, group, 1)
  local copper = node(ore, 3, 162, group, 1)
  local ferrous = node(iron, 3, 115, group, 1)
  local sink = node("group/processed", 4, 60, view == "overview" and "processed" or group, 2)
  local function attach(bar, target)
    bar.kind, bar.mining, bar.mining_target, target.has_mining = "mining", {}, target.key, true
    link(bar, target, bar.wvalue, true)
  end
  attach(lead, stone)
  attach(bar1, L.nodes[first])
  attach(bar2, L.nodes[second])
  local dirty_link = link(dirty, copper, 35)
  local through = link(stone, sink, 30)
  local us = {view=view, pos=pos, layout_snapshot={lanes={},subs={},scale=2,tops={},col_x={}},
    keep_layout=true, zoom=1, lines="metro"}
  if layout == "lanes" then View.layout(L, us, 1400, 900)
  else
    us.auto_rank = pos
    for _, col in ipairs(L.cols) do
      for _, n in ipairs(col) do us.layout_snapshot.tops[n.key] = View.PAD_TOP end
    end
    local via_key = through.from .. ">" .. through.to .. "@3"
    us.auto_rank[via_key] = 3
    us.layout_snapshot.tops[via_key] = View.PAD_TOP
    View.layout_focus(L, us, 1400, 900, true)
  end
  check_placement(L, 1, 2)
  assert(dirty.y < stone.y, "Ordinary order changed")
  assert(copper.y < ferrous.y, "Target order changed")
  local mine = copper.ins[1].mining and copper.ins[1] or copper.ins[2]
  if L.segments then mine, dirty_link = mine.first_seg, dirty_link.first_seg end
  assert((mine.a.y + mine.a.h / 2 < dirty.y + dirty.h / 2) == (mine.y2 < dirty_link.y2),
    "Incoming ports do not follow source centres")
  if layout == "clean" then
    local via = through.first_seg.b
    assert(via.kind == "via" and via.ci == copper.ci)
    for _, n in ipairs(L.cols[via.ci]) do
      assert(via.top + via.slot <= n.top + 1e-6 or n.top + n.slot <= via.top + 1e-6,
        "Through-ribbon slot overlaps " .. n.key)
    end
  end
  print(("MINING PACK %s/%s: copper %.6f px, iron %.6f px, Stone %.6f px"):format(
    view, layout, math.abs((mine.a.y + mine.a.h / 2) - (copper.y + copper.h / 2)),
    math.abs(ferrous.ins[1].a.y + ferrous.ins[1].a.h / 2 - ferrous.y - ferrous.h / 2),
    math.abs(lead.y + lead.h / 2 - stone.y - stone.h / 2)))
end
for _, view in ipairs({"detail", "overview"}) do
  for _, layout in ipairs({"lanes", "clean"}) do check_stacked_ores(view, layout) end
end

-- Both normal long-link runs hit a mining slot. The fallback crosses the
-- middle column below its labels and bars, then enters the original port.
do
  local from, to = {ci=1,x=0}, {ci=3,x=400}
  local miner = {mining={},top=90,slot=200}
  local link = {a=from,b=to,t=24,y1=150,y2=200}
  local L = {H=300,has_mining=true,cols={{from},{miner},{to}},col_x={0,200,400},links={link}}
  View.route(L, {lines="metro"})
  assert(link.route == "channel" and link.channel_y > miner.top + miner.slot)
  assert(View.PAD_TOP + L.H >= link.channel_y + link.t)
  local pieces = Geometry.route(link, View.NODE_W, to.x, link.y1, link.y2)
  local covered = false
  for _, piece in ipairs(pieces) do
    if piece.x <= 200 and piece.x + piece.w >= 200 + View.NODE_W then
      covered = piece.kind == "bar" and piece.y >= miner.top + miner.slot
    end
  end
  assert(covered, "Rendered through run must clear the full mining slot")
end

local top = build({top_n=1})
source(top, ore, 6)
assert(top.nodes[plate] and not top.nodes["mining/"..oil])
local node_limit, link_limit = Budget.nodes, Budget.links
Budget.nodes, Budget.links = 2, 1
local limited = build({sel=ore})
assert(limited.budget.oversized)
source(limited, ore, 6)
assert(limited.nodes[plate] and not limited.nodes[circuit])
Budget.nodes, Budget.links = node_limit, link_limit

assert(finds == 1, "Chart filters bypassed the drill cache")
edges[#edges + 1] = {from=plate,to="recipe/fixture-unmined",rate=1}
edges[#edges + 1] = {from="recipe/fixture-unmined",to=circuit,rate=1}
local function unmined_bytes(layout)
  local L = build({layout=layout,hidden={[ore]=true,[iron]=true,[oil]=true}})
  local rows = {string.format("%a %a %a", L.scale, L.content_w, L.content_h)}
  for _, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      assert(not n.mining)
      rows[#rows + 1] = string.format("%s %a %a %a %a", n.key, n.x, n.top, n.y, n.h)
    end
  end
  assert(#L.links > 0, "The unmined layout fixture needs a ribbon")
  for _, link in ipairs(L.segments or L.links) do
    rows[#rows + 1] = string.format("%s %s %s %a %a %a %a %a", link.from, link.to,
      link.route, link.y1, link.y2, link.t, link.cx0, link.cx1)
  end
  return table.concat(rows, "\n")
end
local no_mining_lanes, no_mining_clean = unmined_bytes("lanes"), unmined_bytes("clean")
active = false
game.tick = game.tick + 300
local bare = build()
assert(not bare.nodes["mining/"..ore])
near(bare.nodes[ore].stub_in, 6)
assert(unmined_bytes("lanes") == no_mining_lanes and unmined_bytes("clean") == no_mining_clean)
edges[#edges], edges[#edges - 1] = nil, nil
active = true
player.force = {index=(force.index or 1)+10,name="mining-test-other-team",valid=true}
assert(not build().nodes["mining/"..ore], "Other force's drills qualified")
player.force = force
game.tick = game.tick + 300
local cell_nodes = {[ore]={key=ore,kind="item",prod=10,cons=0,loops={}}}
local cell = View.build(player, chart({is_cell_chart=true}), 1400, 900, {nodes=cell_nodes,links={}})
assert(not cell.nodes["mining/"..ore] and not cell.nodes["transport/exports/"..ore])

local canvas = player.gui.screen.add{type="flow",name="ssk_mining_graph_fixture",direction="vertical"}
local function find(element, predicate)
  if predicate(element.tags or {}) then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end
for _, renderer in ipairs({"poly","sprites"}) do
  for _, layout in ipairs({"lanes", "clean"}) do
    SK.fill(player,canvas,chart({layout=layout,renderer=renderer}),1400,900,true)
    assert(find(canvas,function(tags) return tags.mining_node == "mining/"..oil and tags.part == "bar" end))
    assert(find(canvas,function(tags) return tags.mining_node == "mining/"..oil and tags.ssk_sk == "ribbon" end))
  end
  local us = chart({view="focus",focus=plate,renderer=renderer})
  SK.fill(player,canvas,us,1400,900,true)
  local side = assert(canvas.ssk_body.ssk_sidebar)
  assert(side.ssk_selected_material.tags.key == plate)
  assert(find(side, function(tags) return tags.ssk_sk == "overview_jump" and tags.map_key == "mining/"..ore end))
  local bar = assert(find(canvas,function(tags) return tags.mining_node == "mining/"..ore and tags.part=="bar" end))
  local ribbon = assert(find(canvas,function(tags) return tags.mining_node == "mining/"..ore and tags.ssk_sk=="ribbon" end))
  local tip = LOC(bar.tooltip)
  for _, expected in ipairs({"Mining", "Measured", "electric-mining-drill", "2", "sulfuric-acid", "Click to select"}) do
    assert(tip:find(expected,1,true), "Missing mining tooltip text: "..expected)
  end
  assert(not bar.tags.ssk_ui and bar.tags.ssk_card_material == ore)
  assert(SK.on_hover({element=ribbon,player_index=player.index},true))
  assert(SK.on_hover({element=ribbon,player_index=player.index},false))
  local toggle = RateCard.toggle
  RateCard.toggle = function(_, _, key) assert(key == ore); return true end
  assert(UI.on_click({element=bar,player_index=player.index,alt=true}))
  RateCard.toggle = toggle
  SK.on_click({element=bar,player_index=player.index},us)
  assert(us.focus == ore, "Mining bar did not follow material navigation")
  us.focus = plate
  SK.on_click({element=ribbon,player_index=player.index},us)
  assert(us.focus == ore, "Mining ribbon did not follow material navigation")
  SK.on_click({element=assert(find(canvas, function(tags) return tags.ssk_sk == "sidebar_toggle" end)),
    player_index=player.index},us)
  SK.fill(player,canvas,us,1400,900,false)
  assert(not canvas.ssk_body.ssk_sidebar)
  assert(find(canvas,function(tags) return tags.mining_node == "mining/"..ore and tags.part=="bar" end))
end
canvas.destroy()
Mining.invalidate()
storage.mining_cache, storage.resource_patch_cache = old_mining, old_patches
game.tick = old_tick
Model.build, Transport.query, prototypes.get_entity_filtered = old_build, old_query, old_filter
surface.find_entities_filtered = old_find
print("MINING GRAPH PASS: measured residuals, source attachment, filters, split lanes, force and cache scope, pumpjacks and GUI interaction")
