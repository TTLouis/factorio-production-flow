local Patches = TREQ("scripts.resource_patches")
local Math = TREQ("scripts.resource_patch_math")

return function(handlers, gui_root)
  local prev_cache, prev_mining_cache, prev_status = storage.resource_patch_cache, storage.mining_cache, defines.entity_status
  local prev_pins = storage.mining_pins
  local prev_tick = game.tick
  local prev_ore, prev_oil = rawget(prototypes.entity, "test-patch-ore"), rawget(prototypes.entity, "test-patch-oil")
  local ore, oil = "test-patch-ore", "test-patch-oil"
  prototypes.entity[ore] = {
    mineable_properties={minable=true, mining_time=2, required_fluid="sulfuric-acid", fluid_amount=10,
      products={{type="item", name=ore, amount_min=2, amount_max=4, independent_probability=0.5},
        {type="item", name=ore, amount=4, shared_probability={min=0, max=0.25}},
        {type="item", name="other", amount=99}}}
  }
  prototypes.entity[oil] = {infinite_resource=true, normal_resource_amount=100, minimum_resource_amount=20,
    mineable_properties={mining_time=1, products={{type="fluid", name=oil, amount=10}}}}
  defines.entity_status = {working=1}
  storage.resource_patch_cache, storage.mining_cache, game.tick = nil, nil, 1000

  local sort = table.sort
  table.sort = function(rows, compare)
    if compare then
      for _, row in ipairs(rows) do assert(compare(row, row) == false, "A sort must reject self-comparison") end
    end
    return sort(rows, compare)
  end

  local surface, force = {index=71}, {index=82}
  local tiles, queries = {}, 0
  surface.find_entities_filtered = function(q)
    queries = queries + 1
    assert(q.type == "resource" and q.area)
    local result = {}
    for _, tile in ipairs(tiles) do
      if tile.valid and tile.name == q.name then result[#result + 1] = tile end
    end
    return result
  end
  local function tile(name, x, y, amount)
    local resource = {valid=true, name=name, type="resource", surface_index=surface.index, position={x=x,y=y}, amount=amount}
    tiles[#tiles + 1] = resource
    return resource
  end
  local function drill(id, x, y, target, working)
    return {valid=true, unit_number=id, position={x=x,y=y}, force=force, surface=surface, mining_target=target,
      name="test-drill", status=working and 1 or 2, speed_bonus=0.5, productivity_bonus=0.2,
      prototype={get_mining_drill_radius=function() return 2 end, mining_speed=4, resource_drain_rate_percent=50}}
  end
  local function near(actual, expected)
    assert(math.abs(actual - expected) < 1e-8, tostring(actual) .. " != " .. tostring(expected))
  end
  local first = tile(ore, 0, 0, 100)
  local shared = tile(ore, 2, 0, 200)
  local far = tile(ore, 20, 0, 50)
  tile(ore, 9, 0, 80)
  tile(ore, 6, 0, 900) -- Sits in the gap and must not be counted.
  tile(ore, 0, 0, 700) -- Duplicate positions still count once.
  local a, b = drill(1, 0, 0, first, true), drill(2, 3, 0, shared, false)
  local c, d = drill(3, 9, 0, tiles[4], false), drill(4, 20, 0, far, true)
  local census = {d, c, b, a}
  local data, partial = Patches.read(surface, force, ore, census)
  assert(#data == 2 and not partial and queries == 4)
  assert(data[1].id == 1 and data[1].x == 4.5 and data[1].assigned == 3 and data[1].working == 1)
  assert(data[1].drills["test-drill"] == 3 and data[1].remaining == 380 and data[2].remaining == 50)
  near(data[1].depletion, 380 / 1.5)
  near(data[1].fluid_rate, 3)
  local expected, eligible = Math.product(prototypes.entity[ore].mineable_properties, "item/" .. ore)
  near(expected, 2.5)
  near(data[1].output * expected + data[1].productivity * eligible, 9)
  near(data[1].drain, 1.5)

  game.tick = game.tick + 59
  first.amount, a.status = 90, 2
  assert(Patches.read(surface, force, ore, census) == data)
  game.tick = game.tick + 1
  data = Patches.read(surface, force, ore, {a, b, c, d})
  assert(data[1].remaining == 370 and data[1].working == 0 and data[1].depletion == nil and queries == 4)
  assert(data[1].output == 0 and data[1].fluid_rate == 0)
  local later = tile(ore, 1, 0, 10)
  handlers.on_resource_depleted{entity=shared}
  shared.valid = false
  game.tick = game.tick + 60
  data = Patches.read(surface, force, ore, census)
  assert(queries == 8 and data[1].remaining == 180 and later.valid, "Depletion must invalidate patch geometry")
  game.tick = game.tick + 60
  c.valid = false
  data = Patches.read(surface, force, ore, {a, b, d})
  assert(data[1].assigned == 1 and data[1].x == 1.5, "Census changes must rebuild drill geometry")

  local oil_tile = tile(oil, -20, 0, 10)
  local oil_patch = Patches.read(surface, force, oil, {drill(5, -20, 0, oil_tile, true)})[1]
  near(oil_patch.yield, 0.2)
  near(oil_patch.output, 1.2)
  near(oil_patch.productivity, 0.24)
  assert(oil_patch.remaining == nil and oil_patch.depletion == nil)
  near(Math.yield(250, 100, 20), 2.5)

  local cap = Patches.DRILL_LIMIT
  Patches.DRILL_LIMIT = 2
  game.tick = game.tick + 60
  local other_force = {index=83}
  local p, q, r = drill(21, 20, 0, far, false), drill(22, 20, 0, far, false), drill(20, 0, 0, first, false)
  p.force, q.force, r.force = other_force, other_force, other_force
  data, partial = Patches.read(surface, other_force, ore, {q, p, r})
  assert(partial and #data == 2 and data[1].id == 20 and data[2].id == 21, "Cap must use position and unit order")
  Patches.DRILL_LIMIT = cap

  local first_idless, second_idless = drill(nil, 20, 0, far, false), drill(nil, 20, 0, far, false)
  first_idless.force, second_idless.force = other_force, other_force
  game.tick = game.tick + 60
  data = Patches.read(surface, other_force, ore, {first_idless, second_idless})
  assert(#data == 1 and data[1].assigned == 2 and data[1].remaining == 50)
  first_idless.valid = false
  local replacement = drill(nil, 20, 0, far, true)
  replacement.force = other_force
  game.tick = game.tick + 60
  data = Patches.read(surface, other_force, ore, {replacement, second_idless})
  assert(data[1].assigned == 2 and data[1].working == 1, "A replaced drill without a unit number must refresh geometry")

  local ranked = {{id=1,rate=3,x=2,y=3}, {id=2,rate=3,x=1,y=1}, {id=3,rate=4,x=3,y=3}, {id=4,rate=3,x=1,y=0}}
  table.sort(ranked, Patches.by_rate)
  assert(ranked[1].rate == 4 and ranked[2].y == 0 and ranked[3].y == 1 and ranked[4].x == 2)
  local missing = {{}, {rate=3}, {rate=3,x=1}, {rate=3,x=1,y=2}, {rate=3,x=1,y=2,resource=ore},
    {rate=3,x=1,y=2,resource=ore,id=1}, {rate=3,x=1,y=2,resource=ore,id=1}, {}}
  table.sort(missing, Patches.by_rate)
  assert(missing[1].resource == nil and missing[2].id == 1 and missing[3].id == 1)
  assert(missing[4].resource == ore and missing[5].x == 1 and missing[6].rate == 3 and missing[7].rate == nil)
  handlers.on_surface_cleared{surface_index=surface.index}
  assert(storage.resource_patch_cache[surface.index] == nil)

  local RateCard = TREQ("scripts.rate_card_ui")
  local Mining = TREQ("scripts.mining_details")
  local History = TREQ("scripts.history")
  local old_mining, old_history = Mining.sources_and_uses, History.card_rates
  local old_controllers = defines.controllers
  local scope = game.surfaces[1]
  local function patch(i, rate)
    return {id=i, resource=ore, x=i, y=0, rate=rate, remaining=100,
      depletion=100, assigned=1, working=1, drills={["test-drill"]=1}, fluid_rate=0}
  end
  local visible = {patch(1, 9), patch(2, 8), patch(3, 0), patch(4, 1)}
  visible[1].id, visible[2].id = nil, visible[3].id
  visible[1].x, visible[1].y = 1.5, -2.5
  visible[1].assigned, visible[1].drills["test-drill"] = 2, 2
  visible[1].depletion, visible[1].fluid, visible[1].fluid_rate = 86400 + 3 * 3600, "sulfuric-acid", 3
  visible[1].remaining = 3490000
  visible[2].x, visible[2].y = -2239, -2416
  visible[2].remaining, visible[2].depletion = 700900, 21 * 3600 + 18 * 60
  visible[3].depletion, visible[3].working, visible[3].fluid = nil, 0, "sulfuric-acid"
  visible[3].remaining = 7030000
  visible[4].depletion = nil
  local mines = {{resource={name=ore, caption=ore, products={["item/" .. ore]=true}},
    estimated=18, partial=true, patches=visible}}
  Mining.sources_and_uses = function() return mines, {} end
  History.card_rates = function() return {seconds=0} end
  defines.controllers = {remote=2}
  local closed, destination
  local player = {force=force, force_index=force.index, set_controller=function(options)
    assert(closed, "Close the Production Flow UI before switching controller")
    destination = options
  end}
  local options = {
    model={}, recipe_rates={}, player=player, recipe_tables=true,
    read_balance=function()
      return {key="item/" .. ore, prod=62, cons=1, net=61, netp=61 / 62, status="surplus"}
    end
  }
  local card = gui_root.add{type="frame", name="ssk_rate_card_pinned:fixture"}
  local pane = card.add{type="scroll-pane", name="ssk_rate_card_scroll"}
  local body = pane.add{type="flow", name="ssk_rate_card_body"}
  RateCard.render_body(body, scope.index, "item/" .. ore, 600, 290, options)
  local section = assert(body.ssk_rate_card_patches)
  assert(section.children[#section.children].caption[1] == "production-flow.rate-card-patch-partial")
  local format_rate = TREQ("scripts.balance_ui").format_rate
  local function check_comparison(expected_total, expected_period, expected_subtotals)
    local comparisons, subtotals = 0, {}
    for _, child in ipairs(section.children) do
      local caption = child.caption
      if type(caption) == "table" and caption[1] == "production-flow.rate-card-patch-comparison" then
        comparisons = comparisons + 1
        assert(child == section.children[2] and LOC(section.children[1].caption) == "Resource patches")
        assert(LOC(caption):gsub("\\n", "\n") == "Now, from patches: " .. format_rate(expected_total)
          .. " items/s\n" .. expected_period .. " average, measured: " .. format_rate(62) .. " items/s")
        assert(LOC(child.tooltip) == "Patch estimate uses drills working right now. Measured production is the average over the selected period.")
      elseif type(caption) == "table" and caption[1] == "production-flow.rate-card-patch-subtotal" then
        assert(caption[3] == nil)
        subtotals[#subtotals + 1] = caption[2][2]
      end
    end
    assert(comparisons == 1 and #subtotals == #expected_subtotals)
    for i, subtotal in ipairs(expected_subtotals) do assert(subtotals[i] == format_rate(subtotal)) end
  end
  check_comparison(18, "10 min", {})
  local function patch_details(index, count)
    local details = section["ssk_rate_card_patch_" .. index].children[2].children
    assert(#details == count, "Unexpected number of labels in patch row " .. index)
    assert(details[2].spec.style == "grey_label" and details[2].style.single_line == false)
    assert(details[2].style.maximal_width == 260 and details[2].style.font == "default-small")
    return details
  end
  local active = patch_details(1, 3)
  assert(active[1].spec.style == nil and LOC(active[1].caption):find("1/2 working", 1, true))
  assert(LOC(active[2].caption) == "(1, -3) · 3.49M · 1 d 3 h left")
  assert(LOC(active[2].tooltip) == "3.49M remaining\nDepletion in 1 d 3 h")
  assert(LOC(active[3].caption):match("^Uses .+ 3%.00 fluid/s$"))
  local compact = patch_details(2, 2)[2]
  assert(LOC(compact.caption) == "(-2239, -2416) · 700.9k · 21 h 18 min left")
  assert(LOC(compact.tooltip) == "700.9k remaining\nDepletion in 21 h 18 min")
  local no_estimate = patch_details(3, 2)[2]
  assert(LOC(no_estimate.caption) == "(4, 0) · 100")
  assert(LOC(no_estimate.tooltip) == "100 remaining\nNo depletion estimate")
  local idle = patch_details(4, 2)
  assert(idle[1].spec.style == "grey_label" and LOC(idle[1].caption) == "[entity=test-drill]×1 · 0/1 working · Idle")
  assert(LOC(idle[2].caption) == "(3, 0) · 7.03M")
  assert(LOC(idle[2].tooltip) == "7.03M remaining")
  local button = section.ssk_rate_card_patch_1.ssk_rate_card_patch_jump
  assert(LOC(button.tooltip) == "View patch at (1, -3) in remote view")
  local old_valid = scope.valid
  scope.valid = true
  assert(RateCard.on_click(player, button, nil, function() closed = true end))
  assert(destination.type == 2 and destination.surface == scope and destination.position[1] == 1.5
    and destination.position[2] == -2.5)
  for i = 4, 10 do visible[i] = patch(i, 11 - i) end
  visible[9].depletion = nil
  mines[1].estimated = 45
  mines[2] = {resource={name=oil, caption=oil, products={["item/" .. ore]=true}}, estimated=2.5,
    patches={{resource=oil, x=-20, y=0, rate=2.5, yield=1.25, assigned=1, working=1,
      drills={["test-drill"]=1}, fluid_rate=0}}}
  RateCard.render_body(body, scope.index, "item/" .. ore, 0, 290, options)
  section = assert(body.ssk_rate_card_patches)
  assert(section.ssk_rate_card_patch_8 and not section.ssk_rate_card_patch_9)
  check_comparison(47.5, "1 min", {45, 2.5})
  local infinite = patch_details(8, 2)[2]
  assert(LOC(infinite.caption) == "(-20, 0) · Average yield 125%")
  assert(infinite.tooltip == nil)
  local more_row = section.children[#section.children]
  local more = assert(more_row.ssk_rate_card_patch_more)
  assert(more.type == "sprite-button" and more.spec.style == "tool_button")
  assert(LOC(more_row.children[2].caption) == "+3 more patches")
  assert(LOC(more.tooltip) == "Show the remaining patches. Combined estimated rate: " .. format_rate(3) .. " items/s")
  local function open_overflow()
    pane.scroll_to_element(more)
    assert(RateCard.on_click(player, more, nil))
    assert(pane.visible == false)
    return assert(card.ssk_rate_card_patch_overflow)
  end
  local overflow = open_overflow()
  local scroll = assert(overflow.ssk_rate_card_patch_overflow_scroll)
  assert(scroll.type == "scroll-pane" and scroll.vertical_scroll_policy == "auto-and-reserve-space")
  local first_hidden = assert(scroll.ssk_rate_card_patch_1)
  local second_hidden = assert(scroll.ssk_rate_card_patch_2)
  local third_hidden = assert(scroll.ssk_rate_card_patch_3)
  assert(not scroll.ssk_rate_card_patch_4)
  local jump = assert(first_hidden.ssk_rate_card_patch_jump)
  assert(jump.tags.x == 9 and first_hidden.tags.rate == 2 and second_hidden.tags.rate == 1)
  assert(LOC(first_hidden.children[2].children[2].caption) == "(9, 0) · 100 · No depletion estimate")
  assert(LOC(third_hidden.children[2].children[1].caption) == "[entity=test-drill]×1 · 0/1 working · Idle")
  assert(third_hidden.children[2].children[1].spec.style == nil and third_hidden.children[2].children[2].spec.style == nil,
    "Idle overflow rows need normal label contrast on the lighter frame")
  assert(scroll.children[#scroll.children].caption[1] == "production-flow.rate-card-patch-partial")
  assert(RateCard.render_body(body, scope.index, "item/" .. ore, 0, 290, options) == false)
  assert(overflow.valid and more.valid and pane.last_scroll_target == more)
  assert(RateCard.on_click(player, overflow.children[1].ssk_rate_card_patch_overflow_close, nil))
  assert(pane.visible and pane.last_scroll_target == more and section.valid and card.valid and not overflow.valid)
  assert(not RateCard.on_click(player, jump, nil), "A destroyed patch jump must be ignored")

  overflow = open_overflow()
  jump = overflow.ssk_rate_card_patch_overflow_scroll.ssk_rate_card_patch_1.ssk_rate_card_patch_jump
  closed, destination = false, nil
  local function close_all() closed = true end
  player.force_index = player.force_index + 1
  assert(RateCard.on_click(player, jump, nil, close_all))
  player.force_index = force.index
  assert(not closed and not destination, "A jump from another force must be ignored")
  scope.valid = false
  assert(RateCard.on_click(player, jump, nil, close_all))
  scope.valid = true
  assert(not closed and not destination, "A jump to a deleted surface must be ignored")
  local stale = visible[9]
  visible[9] = patch(21, 2)
  assert(RateCard.on_click(player, jump, nil, close_all))
  assert(not closed and not destination, "A patch no longer found in the live census must be ignored")
  visible[9] = stale
  assert(RateCard.on_click(player, jump, nil, close_all))
  assert(destination.surface == scope and destination.position[1] == 9 and destination.position[2] == 0)
  assert(card.valid and pane.visible and not overflow.valid, "Jump restores the pinned card's original pane")
  scope.valid = old_valid

  local SK = TREQ("scripts.sankey_ui")
  local focus_player = game.players[1]
  local chart = gui_root.add{type="flow", direction="vertical"}
  local focus = {view="focus", focus="item/iron-ore", period=600, renderer="sprites"}
  SK.fill(focus_player, chart, focus, 1000, 600, true)
  local detail = chart.ssk_body.ssk_sidebar.ssk_selected_material
  assert(detail.ssk_selected_scroll.ssk_rate_card_body.ssk_rate_card_patches,
    "Focus details must render Resource patches through the shared rate card")
  chart.destroy()

  -- Exercise the card, drill census and patch cache together. Removing a whole
  -- patch leaves other drills on the same resource, so the old cached row still
  -- exists even after the drill census itself has refreshed.
  Mining.sources_and_uses = old_mining
  Mining.invalidate()
  local old_filter, old_surface = prototypes.get_entity_filtered, game.surfaces[surface.index]
  prototypes.get_entity_filtered = function(filters)
    if filters[1].type == "resource" then return {[ore]=prototypes.entity[ore]} end
    return old_filter(filters)
  end
  surface.name, surface.valid = "patch-fixture", true
  game.surfaces[surface.index] = surface
  local find = surface.find_entities_filtered
  surface.find_entities_filtered = function(query)
    if query.type ~= "mining-drill" then return find(query) end
    assert(query.force == force)
    return a.valid and {a, d} or {d}
  end
  RateCard.render_body(body, surface.index, "item/" .. ore, 600, 290, options)
  local live_section = assert(body.ssk_rate_card_patches)
  local first_jump = live_section.ssk_rate_card_patch_1.ssk_rate_card_patch_jump
  local second_jump = live_section.ssk_rate_card_patch_2.ssk_rate_card_patch_jump
  local gone = first_jump.tags.id == a.unit_number and first_jump or second_jump
  local kept = gone == first_jump and second_jump or first_jump
  a.valid = false
  game.tick = game.tick + 1
  local ordinary = Mining.sources_and_uses(surface.index, "item/" .. ore, force, true, true)
  assert(#ordinary[1].patches == 2, "Ordinary card samples must retain the 60-tick cache gate")
  closed, destination = false, nil
  assert(RateCard.on_click(player, gone, nil, close_all))
  assert(not closed and not destination, "A cached patch removed within one sample interval must not be a jump target")
  assert(RateCard.on_click(player, kept, nil, close_all))
  assert(closed and destination.surface == surface and destination.position[1] == d.position.x)
  card.destroy()
  Mining.invalidate()
  prototypes.get_entity_filtered, game.surfaces[surface.index] = old_filter, old_surface

  table.sort = sort
  defines.controllers = old_controllers
  History.card_rates, Mining.sources_and_uses = old_history, old_mining

  game.tick, defines.entity_status = prev_tick, prev_status
  storage.resource_patch_cache, storage.mining_cache = prev_cache, prev_mining_cache
  storage.mining_pins = prev_pins
  rawset(prototypes.entity, ore, prev_ore)
  rawset(prototypes.entity, oil, prev_oil)
  print("resource patches OK")
end
