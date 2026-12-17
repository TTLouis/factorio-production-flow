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
local old_tick, old_pins = game.tick, storage.mining_pins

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
local active, finds, dry_drills, drill_force = true, 0, 0, force
surface.find_entities_filtered = function(filter)
  if filter.type ~= "mining-drill" then return old_find(filter) end
  finds = finds + 1
  if not active or filter.force ~= drill_force then return {} end
  local drills = {
    {name="electric-mining-drill", mining_target={valid=true, type="resource", name="deposit"}},
    {name="electric-mining-drill", mining_target={valid=true, type="resource", name="deposit"}},
    {name="pumpjack", mining_target={valid=true, type="resource", name="oilfield"}},
  }
  for _ = 1, dry_drills do
    drills[#drills+1] = {name="electric-mining-drill", mining_target={valid=true, type="resource", name="dry"}}
  end
  return drills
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
-- Test both the displayed paths and the persisted contrast preferences.
for _, mode in ipairs({"material", "contrast"}) do
  for _, options in ipairs({
    {view="focus", focus=plate}, {view="detail"}, {view="detail", layout="lanes"},
    {view="overview"}, {tier_mode="tech"}, {split_raw=true},
  }) do
    options.color_mode = mode
    local us = chart(options)
    local L = View.build(player, us, 1400, 900)
    local count = 0
    for _, link in ipairs(L.links) do
      if link.mining then
        assert(link.a.color == link.b.color, mode .. " miner colour must match " .. link.to)
        if link.first_seg then assert(link.first_seg.color == link.b.color) end
        assert(not us.colors or us.colors[link.from] == nil, "Saved miner palette preference")
        count = count + 1
      end
    end
    assert(count > 0)
  end
end

do
  local function node(key, y)
    return {key=key, y=y, ins={}, outs={}}
  end
  local rare = "item/copper-ore@rare"
  local a, b = node(rare.."#1", 10), node(rare.."#2", 20)
  a.base, b.base = rare, rare
  local recipe = node("recipe/fixture-mining-expansion", 10)
  recipe.kind = "recipe"
  local miner = node("mining/"..a.key, 15)
  miner.kind, miner.mining_target = "mining", a.key
  miner.outs = {{a=miner, b=b, mining=true}, {a=miner, b=a, mining=true}}
  a.ins = {{a=recipe, b=a}, miner.outs[2]}
  b.ins = {miner.outs[1]}
  local L = {nodes={[a.key]=a, [b.key]=b, [recipe.key]=recipe}, cols={{recipe}, {a,b}}}
  local baseline = {color_mode="contrast", colors={[rare]=4, [recipe.key]=4, unrelated=9}}
  View.assign_colors(L, baseline)
  local expected = {a.color, b.color, recipe.color}
  assert(expected[1] ~= expected[2])
  a.color, b.color, recipe.color = nil, nil, nil
  L.nodes[miner.key], L.cols[1][2] = miner, miner
  L.extra_pairs = {{miner, recipe}}
  local us = {color_mode="contrast", colors={[rare]=4, [recipe.key]=4, unrelated=9, [miner.key]=4}}
  View.assign_colors(L, us)
  assert(a.color == expected[1] and b.color == expected[2] and recipe.color == expected[3],
    "Miner links must not constrain contrast colouring")
  assert(miner.color == a.color, "Miner must prefer its attached quality copy")
  assert(us.colors[miner.key] == nil, "Obsolete miner preference must be discarded")
  for key, color in pairs(baseline.colors) do assert(us.colors[key] == color, key) end
  for key, color in pairs(us.colors) do assert(baseline.colors[key] == color, key) end
  miner.mining_target = nil
  View.assign_colors(L, us)
  assert(miner.color == a.color, "Ambiguous miner must choose a stable target by key")
  miner.outs[1], miner.outs[2] = miner.outs[2], miner.outs[1]
  View.assign_colors(L, us)
  assert(miner.color == a.color, "Miner colour must ignore outgoing iteration order")
end
local full = build()
local copper = source(full, ore, 6)
conservation(copper, 4, 6)
near(copper.sin, 6)
near(copper.sin + copper.loops[1].rate, 10) -- The recipe supply now arrives as a return.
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
    local returned = 0
    for _, loop in ipairs(n.loops) do if loop.back and not loop.out then returned = returned + loop.rate end end
    conservation(n, n.sin-mined+returned, mined)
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
totals[ore].prod = 6
for _, layout in ipairs({"lanes", "clean"}) do
  local options = {layout=layout, split_raw=true}
  local us = chart(options)
  local first = View.build(player, us, 1400, 900)
  check_placement(first, 2, 1)
  check_placement(View.build(player, us, 1400, 900), 2, 1)
  check_placement(build({layout=layout, view="overview"}), 2, 1)
  check_placement(build({layout=layout, collapsed={[copper_group]=true}}), 2, 1)
end
totals[ore].prod = 10
-- The legacy raw split places every copy immediately before its own lane's
-- earliest consumer, even when the original material has a recipe feed.
-- Include measured catalyst use so a raw residual would overstate the copy.
totals[ore].prod, totals[ore].cons = 7, 9.5
edges[#edges+1] = {from=ore,to="recipe/fixture-ore-catalyst",rate=0.5}
edges[#edges+1] = {from="recipe/fixture-ore-catalyst",to=ore,rate=0.5}
edges[#edges+1] = {from=plate,to="recipe/fixture-plate-circuit",rate=1}
edges[#edges+1] = {from="recipe/fixture-plate-circuit",to=circuit,rate=1}
local unpinned = build({split_raw=true})
local raw_copies, consumption, has_input, moved = 0, 0, false, false
for _, n in pairs(unpinned.nodes) do
  if n.base == ore then
    raw_copies = raw_copies + 1
    assert(not n.mined_pin and #n.outs == 1)
    assert(n.ci == n.outs[1].b.ci - 1, "Unpinned raw copy must keep its legacy column")
    near(n.cons, n.sout + n.stub_out)
    consumption = consumption + n.cons
    has_input = has_input or #n.ins > 1 -- Includes the mining source.
    moved = moved or n.outs[1].b.tier > n.tier + 1
  end
end
assert(raw_copies == 2 and has_input and moved, "Expected two copies, a recipe feed, and a later consumer")
near(consumption, 9)
for _ = 1, 4 do edges[#edges] = nil end
totals[ore].prod, totals[ore].cons = 10, 8

-- Water feeds a pinned ore through a return and a plate through a forward
-- ribbon. The split copy includes its own return and the unchanged stub.
edges[#edges+1] = {from=water,to="recipe/fixture-water-plate",rate=1}
edges[#edges+1] = {from="recipe/fixture-water-plate",to=plate,rate=1}
totals[water].cons = 6
local feedback_water = build({split_raw=true}).nodes[water]
assert(feedback_water.base == water)
near(feedback_water.stub_out, 1)
near(feedback_water.cons, 6)
edges[#edges], edges[#edges-1] = nil, nil
totals[water].cons = 4
local raw_lane = build({layout="lanes"})
check_placement(raw_lane, 3)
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
  local rows = {string.format("%.17g %.17g %.17g", L.scale, L.content_w, L.content_h)}
  for _, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      assert(not n.mining)
      rows[#rows + 1] = string.format("%s %.17g %.17g %.17g %.17g", n.key, n.x, n.top, n.y, n.h)
    end
  end
  assert(#L.links > 0, "The unmined layout fixture needs a ribbon")
  for _, link in ipairs(L.segments or L.links) do
    rows[#rows + 1] = string.format("%s %s %s %.17g %.17g %.17g %.17g %.17g", link.from, link.to,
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
do
  local original_prototypes = prototypes
  local original_info, original_groups = Groups.info, Groups.of
  local group_key = "group/"..copper_group
  Groups.of = function(pi, key)
    if key == ore or key == iron then return copper_group end
    return original_groups(pi, key)
  end
  prototypes = setmetatable({}, {
    __index = function(_, key)
      assert(key ~= "group", "LuaPrototypes does not contain key group")
      return original_prototypes[key]
    end,
  })
  local ok, failure = pcall(function()
    local function check_tooltips(options, key, name)
      SK.fill(player,canvas,chart(options),1400,900,true)
      local node = "mining/"..key
      local bar = assert(find(canvas,function(tags) return tags.mining_node == node and tags.part == "bar" end))
      local ribbon = assert(find(canvas,function(tags) return tags.mining_node == node and tags.ssk_sk == "ribbon" end))
      for _, element in ipairs({bar, ribbon}) do
        local tip = LOC(element.tooltip)
        assert(tip:find(name,1,true), "Missing mining group name: "..tip)
      end
    end
    local localised_name = {"", "Localised mining group"}
    Groups.info = function(pi, id)
      local info = original_info(pi, id)
      if id == copper_group then
        info.name = "Plain mining group"
        info.localised_name = localised_name
      end
      return info
    end
    check_tooltips({collapsed={[copper_group]=true}}, group_key, "Localised mining group")
    localised_name = nil
    check_tooltips({collapsed={[copper_group]=true}}, group_key, "Plain mining group")
    local ore_group = original_groups(player.index, ore)
    Groups.of = original_groups
    Groups.info = original_info
    local split = {collapsed={[ore_group]=true}, split_raw=true}
    local ore_group_key = "group/"..ore_group
    local split_target = assert(build(split).nodes[ore_group_key])
    assert(split_target.group:match("^inputs@"), "Raw mining group must move to an Inputs lane")
    local ore_info = original_info(player.index, ore_group)
    check_tooltips(split, ore_group_key, LOC(ore_info.localised_name or ore_info.name))
  end)
  prototypes, Groups.info, Groups.of = original_prototypes, original_info, original_groups
  assert(ok, failure)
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
-- Dirty-water recycling: both 0.10 ore outputs should return from the
-- recycler even though washing creates a much heavier loop through dirty water.
local acid, recycle = "fluid/sulfuric-acid", "recipe/fixture-dirty-recycle"
local dirty = "fluid/fixture-dirty-water"
local Graph = TREQ("scripts.graph")
local graph = Graph.get()
local old_acid = graph.nodes[acid]
graph.nodes[acid] = {depth=2, era=4}
totals = {
  [ore]={prod=0.10/0.07, cons=1.2}, [iron]={prod=0.10/0.07, cons=0},
  [dirty]={prod=100, cons=100}, [plate]={prod=1, cons=0}, [acid]={prod=1, cons=1},
}
edges = {
  {from=ore,to="recipe/fixture-smelt",rate=1},
  {from="recipe/fixture-smelt",to=plate,rate=1},
  {from=ore,to="recipe/fixture-wash",rate=0.2},
  {from="recipe/fixture-wash",to=dirty,rate=100},
  {from=dirty,to=recycle,rate=100},
  {from=recycle,to=ore,rate=0.10},
  {from=recycle,to=iron,rate=0.10},
}
Mining.invalidate()
local function forward(L)
  for _, l in ipairs(L.links) do
    assert(l.a.ci < l.b.ci, l.from .. " does not precede " .. l.to)
  end
end
local function returned(L, from, to, rate)
  for _, route in ipairs(L.returns) do
    for _, target in ipairs(route.targets) do
      if route.sources[1].key == from and target.node.key == to then
        near(target.rate, rate)
        return
      end
    end
  end
  error("Missing return " .. from .. " -> " .. to)
end
local k2 = build()
assert(k2.nodes[ore].tier == 0 and k2.nodes[iron].tier == 0)
assert(k2.nodes[plate].tier == 1 and k2.nodes[dirty].tier == 1 and k2.nodes[recycle].tier == 2)
returned(k2, recycle, ore, 0.10)
returned(k2, recycle, iron, 0.10)
near(k2.nodes[recycle].loop_out, 0.20)
near(k2.nodes[ore].recipe_rows.made[1].rate, 0.10)
forward(k2)
local split_k2 = build({split_raw=true})
local split_count = 0
for key, n in pairs(split_k2.nodes) do
  if n.base == ore then
    assert(n.tier == 0 and n.ci == k2.nodes[ore].ci)
    source(split_k2, key, (totals[ore].prod - 0.10) * n.share)
    split_count = split_count + 1
  end
end
assert(split_count == 2)
forward(split_k2)
local focused_k2 = build({view="focus",focus=ore,focus_steps=2})
assert(focused_k2.nodes[ore].tier == 0 and focused_k2.nodes[plate].tier == 1)
returned(focused_k2, recycle, ore, 0.10)

Groups.of = function(pi, key)
  if key == ore or key == iron then return copper_group end
  if key == plate then return iron_group end
  return old_groups(pi, key)
end
local group_key = "group/"..copper_group
local grouped_k2 = build({collapsed={[copper_group]=true}})
assert(grouped_k2.nodes[group_key].tier == 0)
returned(grouped_k2, recycle, group_key, 0.20)
local overview_k2 = build({view="overview"})
local overview_key = "group/@"..Groups.info(player.index, copper_group).super
assert(overview_k2.nodes[overview_key].tier == 0)
returned(overview_k2, recycle, overview_key, 0.20)
-- A group with a majority of mining still keeps the primary external
-- production of a non-mined member forward.
local external = "item/fixture-external-feed"
Groups.of = function(pi, key)
  if key == ore or key == iron or key == plate then return copper_group end
  return old_groups(pi, key)
end
edges[#edges+1] = {from=external,to="recipe/fixture-external-plate",rate=0.25}
edges[#edges+1] = {from="recipe/fixture-external-plate",to=plate,rate=0.25}
totals[external] = {prod=0.25,cons=0.25}
totals[plate].prod = 1.25
local mixed_group = build({collapsed={[copper_group]=true}})
assert(not mixed_group.nodes[group_key].mined_pin)
forward(mixed_group)
local primary_preserved
for _, l in ipairs(mixed_group.links) do
  if l.from == external and l.to == group_key then primary_preserved = true end
end
assert(primary_preserved)
edges[#edges], edges[#edges-1] = nil, nil
totals[external] = nil
totals[plate].prod = 1
Groups.of = old_groups

-- Below half enters unpinned, half enters pinned, 45% retains the pin,
-- and 39% releases it. The alternative producer may be core fragments.
local function share(value) totals[ore].prod = 0.10 / (1 - value) end
local us = chart()
local function refresh(automatic)
  local L = View.build(player, us, 1400, 900, nil, automatic)
  forward(L)
  return L, us.layout_snapshot.signature
end
Mining.invalidate()
share(0.49)
local low, low_sig = refresh()
assert(not low.nodes[ore].mined_pin)
share(0.50)
us.render_fingerprint = low.render_fingerprint
local half, half_sig = refresh(true)
assert(half.nodes[ore].mined_pin and low_sig ~= half_sig)
share(0.45)
assert(refresh().nodes[ore].mined_pin)
assert(not build({period=60}).nodes[ore].mined_pin)
local second_player = setmetatable({index=player.index+1}, {__index=player})
assert(View.build(second_player, chart(), 1400, 900).nodes[ore].mined_pin)
local second_force = {index=88,name="second-mining-force",valid=true}
drill_force = second_force
second_player.force = second_force
game.tick = game.tick + 300
assert(not View.build(second_player, chart(), 1400, 900).nodes[ore].mined_pin)
drill_force = force
game.tick = game.tick + 300
assert(refresh().nodes[ore].mined_pin)
share(0.39)
assert(not refresh().nodes[ore].mined_pin)
local core = "item/fixture-core-fragment"
edges[#edges+1] = {from=core,to="recipe/fixture-core-processing",rate=1}
edges[#edges+1] = {from="recipe/fixture-core-processing",to=ore,rate=1}
totals[core] = {prod=1,cons=1}
totals[ore].prod = 1.2
local core_majority = refresh()
assert(not core_majority.nodes[ore].mined_pin and core_majority.nodes[ore].tier > core_majority.nodes[core].tier)
edges[#edges], edges[#edges-1] = nil, nil
totals[core] = nil
share(0.93)
assert(refresh().nodes[ore].mined_pin)
Mining.invalidate(surface.index, true)
share(0.45)
assert(not refresh().nodes[ore].mined_pin)
share(0.93)
assert(refresh().nodes[ore].mined_pin)
Mining.invalidate(nil, nil, second_force.index, force.index or force.name or 0)
share(0.45)
assert(not refresh().nodes[ore].mined_pin)

-- Acid is on the chart via an independent use. It orders the ore
-- without a link of its own. Tech mode keeps the lifted processing chain.
share(0.93)
edges[#edges+1] = {from=acid,to="recipe/fixture-use-acid",rate=1}
edges[#edges+1] = {from="recipe/fixture-use-acid",to=circuit,rate=1}
totals[circuit] = {prod=1, cons=0}
local wet = build()
assert(wet.nodes[ore].tier == wet.nodes[acid].tier + 1)
source(wet, ore, totals[ore].prod-0.10)
for _, l in ipairs(wet.links) do assert(l.from ~= acid or l.to ~= ore) end
local function check_fluid_columns(L, fluid_copies)
  local acids, ores, rightmost_fluid, leftmost_ore = 0, 0, 0, math.huge
  for key, n in pairs(L.nodes) do
    if (n.base or key) == acid then
      acids = acids + 1
      assert((n.base ~= nil) == (fluid_copies > 1))
      rightmost_fluid = math.max(rightmost_fluid, n.ci)
    elseif (n.base or key) == ore then
      ores = ores + 1
      assert(n.base == ore and n.mined_pin)
      leftmost_ore = math.min(leftmost_ore, n.ci)
    end
  end
  assert(acids == fluid_copies and ores == 2 and rightmost_fluid < leftmost_ore)
end
Groups.of = function(pi, key)
  if key == circuit or key == acid then return iron_group end
  return old_groups(pi, key)
end
local acid_feed = "item/fixture-acid-feed"
totals[acid_feed] = {prod=1,cons=1}
edges[#edges+1] = {from=acid_feed,to="recipe/fixture-produce-acid",rate=1}
edges[#edges+1] = {from="recipe/fixture-produce-acid",to=acid,rate=1}
check_fluid_columns(build({split_raw=true}), 1)
edges[#edges], edges[#edges-1] = nil, nil
totals[acid_feed] = nil
-- A later consumer would pull one fluid copy to the ore's column under
-- the ordinary raw split rule.
edges[#edges+1] = {from=acid,to="recipe/fixture-acid-plate",rate=1}
edges[#edges+1] = {from="recipe/fixture-acid-plate",to=plate,rate=1}
check_fluid_columns(build({split_raw=true}), 2)
edges[#edges], edges[#edges-1] = nil, nil
Groups.of = old_groups
local wet_tech = build({tier_mode="tech"})
assert(wet_tech.nodes[ore].era == 4 and wet_tech.nodes[acid].tier < wet_tech.nodes[ore].tier)
assert(wet_tech.nodes[plate].tier > wet_tech.nodes[ore].tier)
assert(wet_tech.nodes[recycle].tier > wet_tech.nodes[ore].tier)
forward(wet_tech)
assert(build({hidden={[acid]=true}}).nodes[ore].tier == 0)
edges[#edges+1] = {from=acid,to="recipe/fixture-ore-from-acid",rate=0.05}
edges[#edges+1] = {from="recipe/fixture-ore-from-acid",to=ore,rate=0.05}
local lower = build()
local lower_feed
for _, l in ipairs(lower.links) do
  if l.from == acid and l.to == ore then near(l.rate, 0.05); lower_feed = true end
end
assert(lower_feed, "A recipe feed from a strictly lower tier should stay forward")
returned(lower, recycle, ore, 0.10)
forward(lower)
edges[#edges], edges[#edges-1] = nil, nil
edges[#edges+1] = {from=plate,to="recipe/fixture-acid-from-ore",rate=1}
edges[#edges+1] = {from="recipe/fixture-acid-from-ore",to=acid,rate=1}
assert(build().nodes[ore].tier == 0, "A transitive dependency must cancel placement")
edges[#edges], edges[#edges-1] = nil, nil

resources.dry = {name="dry", mineable_properties={minable=true, products={product(ore)}}}
dry_drills = 1
local old_force_index = force.index
force.index = force.index or 87
Mining.invalidate()
local uncached = build()
assert(uncached.nodes[ore].tier > 0, "Two wet drills should beat one dry drill")
-- A complete fresh patch sample would favour the dry source by rate.
-- Its presence and expiration must leave the drill-count choice unchanged.
local census = storage.mining_cache[surface.index .. ":" .. tostring(force.index)]
local function patch(name, output)
  return {census=census.targets[name], tick=game.tick, output=output, productivity=0}
end
local before_cache = storage.resource_patch_cache
local old_deposit, old_dry = prototypes.entity.deposit, prototypes.entity.dry
prototypes.entity.deposit, prototypes.entity.dry = resources.deposit, resources.dry
resources.deposit.mineable_properties.products[1].amount = 1
resources.dry.mineable_properties.products[1].amount = 1
storage.resource_patch_cache = {[surface.index]={[force.index]={
  deposit=patch("deposit", 1), dry=patch("dry", 100),
}}}
local fresh = build()
assert(fresh.nodes[ore].mining_fluid == acid and fresh.nodes[ore].ci > fresh.nodes[acid].ci)
assert(fresh.nodes[ore].ci == uncached.nodes[ore].ci)
game.tick = game.tick + 60
local expired = build()
assert(expired.nodes[ore].mining_fluid == acid and expired.nodes[ore].ci == fresh.nodes[ore].ci)
storage.resource_patch_cache = before_cache
prototypes.entity.deposit, prototypes.entity.dry = old_deposit, old_dry
dry_drills = 2
game.tick = game.tick + 300
assert(build().nodes[ore].tier == 0, "An equal dry source wins")
dry_drills = 3
game.tick = game.tick + 300
assert(build().nodes[ore].tier == 0, "The largest dry source wins")
force.index = old_force_index
-- Two ores need fluids made from one another. The first ore by key
-- keeps its constraint; adding the second would create a placement cycle.
dry_drills = 0
resources.deposit.mineable_properties.products = {product(ore)}
resources.iron_deposit = {name="iron_deposit", mineable_properties={
  minable=true, products={product(iron)}, required_fluid="water", fluid_amount=1}}
local previous_drills = surface.find_entities_filtered
surface.find_entities_filtered = function(filter)
  local drills = previous_drills(filter)
  if filter.type == "mining-drill" and filter.force == force then
    drills[#drills+1] = {name="electric-mining-drill",
      mining_target={valid=true, type="resource", name="iron_deposit"}}
  end
  return drills
end
edges[#edges+1] = {from=ore,to="recipe/fixture-ore-water",rate=1}
edges[#edges+1] = {from="recipe/fixture-ore-water",to=water,rate=1}
edges[#edges+1] = {from=iron,to="recipe/fixture-iron-acid",rate=1}
edges[#edges+1] = {from="recipe/fixture-iron-acid",to=acid,rate=1}
totals[water] = {prod=1,cons=0}
Mining.invalidate()
local mutual = build()
assert(mutual.nodes[iron].tier == 0)
assert(mutual.nodes[ore].tier == mutual.nodes[acid].tier + 1)
forward(mutual)

-- A single-output recycling recipe previously collapsed to a ribbon
-- measured in dirty-water units still returns exactly 0.10 ore/s.
table.remove(edges, 7)
local single_us = chart({color_mode="contrast"})
local single = View.build(player, single_us, 1400, 900)
assert(single.nodes[recycle].kind == "recipe" and single.nodes[recycle].color == single_us.colors[recycle])
returned(single, recycle, ore, 0.10)
near(single.nodes[recycle].loop_out, 0.10)
forward(single)
graph.nodes[acid] = old_acid
print("MINING TIERS PASS: dirty water, hysteresis, force and period scope, groups, Focus, fluid constraints and tech")
Mining.invalidate()
storage.mining_cache, storage.resource_patch_cache, storage.mining_pins = old_mining, old_patches, old_pins
game.tick = old_tick
Model.build, Transport.query, prototypes.get_entity_filtered = old_build, old_query, old_filter
surface.find_entities_filtered = old_find
print("MINING GRAPH PASS: measured residuals, source attachment, filters, split lanes, force and cache scope, pumpjacks and GUI interaction")
