-- Injected into the private reporter-save mod copy only. Uses the factory's
-- actual sampler/history; it never substitutes production rates or recipes.
local T = {}
local Util = require("util")
local SK = require("scripts.sankey_ui")
local Mining = require("scripts.mining_details")
local Model = require("scripts.model")
local View = require("scripts.view")
local ForceScope = require("scripts.force_scope")
local Check = require("scripts.gui_interaction_checks")
local Canvas = require("scripts.canvas")
local Config = require("scripts.modded_gui_config")
local Palette = require("shared.palette")
local RibbonCheck = Config.overview_toolbar and require("scripts.gui_ribbon_checks")
-- Native profiler values only ever go to the log. Timing must never affect scheduling.
if Config.draw_profile then
  local function sample(tag, p, phase)
    p.stop()
    log({"", "PF DRAW ", game.tick, " ", tag, " ", p, phase and (" " .. phase) or ""})
  end
  local build, fill, step = View.build, SK.fill, SK.step_draws
  View.build = function(player, us, w, h, source, ...)
    if source or us.view == "focus" or us.neighborhood then return build(player, us, w, h, source, ...) end
    local p = helpers.create_profiler()
    local layout, model, prior = build(player, us, w, h, source, ...)
    sample("layout", p)
    return layout, model, prior
  end
  SK.fill = function(player, parent, us, w, h, full, auto, source, ...)
    if source or us.view == "focus" or us.neighborhood then
      return fill(player, parent, us, w, h, full, auto, source, ...)
    end
    local p = helpers.create_profiler()
    fill(player, parent, us, w, h, full, auto, source, ...)
    sample("fill-" .. (us.renderer or "sprites"), p)
  end
  if step then
    SK.step_draws = function(tick)
      local player = game.connected_players[1]
      if not player then return step(tick) end
      local job = storage.sk_draws and storage.sk_draws.jobs[player.index]
      local retired = storage.sk_retired and storage.sk_retired[player.index]
      if not (job or retired) then return step(tick) end
      local phase = job and job.layout_request and "geometry" or retired and "retirement"
        or not job.prepared and "prepare" or not job.plot_done and "plot"
        or not job.paint_done and "overview" or "inspector"
      local p = helpers.create_profiler()
      step(tick)
      sample(job and "step" or "retire", p, phase)
    end
  end
end

local PERIOD = Config.period or 600
local WARM_SECONDS = Config.warm_seconds or 600
local RESOLUTION = Config.resolution or { 2560, 1440 }
local cases = {}
if Config.inspect then
  for _, key in ipairs(Config.inspect) do
    local name = "inspect-" .. key:gsub("[^%w%-]", "-")
    cases[#cases + 1] = { tab="balance", renderer="sprites", inspect=key, name=name }
    cases[#cases + 1] = { tab="focus", renderer="sprites", inspect=key, name=name .. "-focus" }
    if Config.inspect_expanded and Config.inspect_expanded[key] then
      cases[#cases + 1] = { tab="balance", renderer="sprites", inspect=key, name=name .. "-expanded",
        expanded_inputs=true }
    end
  end
else
  for _, renderer in ipairs({ "poly", "sprites" }) do
    for _, tab in ipairs({ "balance", "focus", "sankey" }) do
      cases[#cases + 1] = { tab=tab, renderer=renderer, name=tab .. "-" .. renderer }
      if tab ~= "balance" then
        cases[#cases + 1] = { tab=tab, renderer=renderer, folded=true, name=tab .. "-" .. renderer .. "-folded" }
      end
    end
  end
end

local function write(player, name, value)
  helpers.write_file("modded-gui/" .. name .. ".json", helpers.table_to_json(value), false, player.index)
end

local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end

local function visible(element)
  if not element then return false end
  while element do
    if not element.valid or not element.visible then return false end
    element = element.parent
  end
  return true
end

local function camera_objects(player)
  local layer = storage.canvas and storage.canvas[player.index]
  return layer and layer.objs or {}, layer
end

local function refresh_open(UI, player, state, case)
  local root = player.gui.screen.ssk_main
  local chart = root.ssk_inner.ssk_tabs.content_sankey.ssk_chart
  local pane = SK.scroll_pane(chart)
  local canvas, side = pane.ssk_canvas, chart.ssk_body.ssk_sidebar
  local render = assert(storage.sk_render[player.index])
  local plot_hit = assert(find(canvas, function(e) return e.tags.ssk_sk == "node" and e.tags.part == "bar" end))
  local side_hit = assert(find(side, function(e) return e.tags.ssk_sk == "overview_jump" end))
  assert(visible(canvas) and visible(side) and visible(plot_hit) and visible(side_hit))
  local camera = find(canvas, function(e) return e.type == "camera" end)
  local objects, layer = camera_objects(player)
  local old_objects = {}
  if camera then
    for i, object in ipairs(objects) do old_objects[i] = object end
  end
  state.refresh_probe = {chart=chart, pane=pane, canvas=canvas, side=side, plot_hit=plot_hit, side_hit=side_hit,
    render=render, paths=render.paths, ribbons=render.ribbons, camera=camera, camera_y=camera and camera.position.y,
    layer=layer, objects=old_objects, tick=game.tick}
  local button = assert(find(root, function(e) return e.tags.ssk_ui == "refresh" end), "Window refresh button is missing")
  log("PF DRAW OPEN " .. game.tick .. " " .. case.name .. "-refresh")
  assert(UI.on_click{element=button, player_index=player.index, button=defines.mouse_button_type.left})
  assert(SK.draw_pending(player.index), "Large chart manual refresh did not start a draw")
  state.phase = "refresh-draw"
end

local function refresh_pending(player, state, case)
  local old = state.refresh_probe
  local elapsed = game.tick - old.tick
  assert(elapsed < 1800, "Full Sankey manual refresh did not finish")
  if elapsed < 8 or old.screenshot then return end
  local chart, pane = old.chart, SK.scroll_pane(old.chart)
  local progress = assert(chart.ssk_chart_drawing, "Pending Full Sankey refresh lost its drawing progress")
  if Config.expect_blocking_refresh then
    assert(visible(progress) and not visible(old.canvas) and not visible(old.side),
      "Previous-build refresh should show progress while its chart is hidden")
  else
    assert(pane == old.pane and pane.ssk_canvas == old.canvas and chart.ssk_body.ssk_sidebar == old.side
      and visible(old.canvas) and visible(old.side) and visible(old.plot_hit) and visible(old.side_hit)
      and not visible(progress), "Buffered refresh replaced or hid the active chart before publication")
    assert(storage.sk_render[player.index] == old.render and old.render.paths == old.paths
      and old.render.ribbons == old.ribbons, "Buffered refresh mutated the active render state before publication")
    assert(pane.ssk_next_canvas and not visible(pane.ssk_next_canvas)
      and chart.ssk_body.ssk_next_sidebar and not visible(chart.ssk_body.ssk_next_sidebar),
      "Buffered refresh did not keep its replacement canvas and sidebar hidden")
    if old.camera then
      local objects, layer = camera_objects(player)
      assert(visible(old.camera) and layer == old.layer and #objects == #old.objects,
        "Buffered refresh replaced the visible camera layer before publication")
      for i, object in ipairs(old.objects) do
        assert(objects[i] == object and object.valid and object.visible ~= false,
          "Buffered refresh retired a visible camera object too early")
      end
    end
  end
  old.screenshot = case.name .. "-refreshing.png"
  old.pending_tick = elapsed
  game.take_screenshot{player=player,path="modded-gui/" .. old.screenshot,
    resolution=RESOLUTION,show_gui=true,force_render=true}
end

local function refresh_capture(player, state, case)
  local old = state.refresh_probe
  local chart, pane = old.chart, SK.scroll_pane(old.chart)
  local canvas, side = pane.ssk_canvas, chart.ssk_body.ssk_sidebar
  local render = assert(storage.sk_render[player.index])
  assert(old.screenshot, "Manual refresh completed before the pending screenshot")
  assert(visible(canvas) and visible(side) and not chart.ssk_chart_drawing, "Completed refresh is still hidden")
  assert(render.paths ~= old.paths and render.ribbons ~= old.ribbons and #render.paths > 0 and #render.ribbons > 0,
    "Completed refresh did not publish new paths and ribbons")
  assert(not visible(old.plot_hit), "Completed refresh left a stale plot hit target visible")
  if not Config.expect_blocking_refresh then
    assert(canvas ~= old.canvas and side ~= old.side and render ~= old.render and not visible(old.canvas) and not visible(old.side),
      "Completed refresh did not retire both previous visible layers")
    assert(not visible(old.side_hit), "Completed refresh left a stale overview hit target visible")
  end
  Check.assert_clear(Check.inspect(canvas, player.display_scale), false)
  local camera = find(canvas, function(e) return e.type == "camera" end)
  local evidence = {mode=Config.expect_blocking_refresh and "blocking" or "buffered",
    pending_tick=old.pending_tick, elapsed_ticks=state.refresh_completed_tick - old.tick,
    pending_screenshot=old.screenshot, screenshot=case.name .. "-refreshed.png"}
  assert((camera ~= nil) == (old.camera ~= nil), "Refresh changed the chart renderer")
  if old.camera then
    assert(camera and camera ~= old.camera and visible(camera), "Completed refresh did not publish a new camera")
    local objects, layer = camera_objects(player)
    assert(#objects > 0, "Refreshed polygon chart has no native objects")
    for _, object in ipairs(objects) do assert(object.valid, "Refreshed camera retained an invalid object") end
    if not Config.expect_blocking_refresh then
      assert(layer ~= old.layer and camera.position.y ~= old.camera_y, "Refreshed camera did not promote its back layer")
    end
    evidence.camera_witness = case.name .. "-refreshed-camera-witness.png"
  end
  game.take_screenshot{player=player,path="modded-gui/" .. evidence.screenshot,
    resolution=RESOLUTION,show_gui=true,force_render=true}
  state.refresh_case.refresh = evidence
  write(player, case.name, state.refresh_case)
  state.refresh_probe, state.refresh_completed_tick, state.refresh_case = nil, nil, nil
  if camera then
    state.witness_camera, state.witness_filename = camera, evidence.camera_witness
    state.phase, state.next_tick = "camera-witness-prepare", game.tick + 15
  else
    state.step, state.phase, state.next_tick = state.step + 1, "open", game.tick + 30
  end
end

local function inspector_folds(element, keys, seen)
  local tags = element.tags
  if tags.ssk_sk == "inspector_folded" and not seen[tags.key] then
    keys[#keys + 1], seen[tags.key] = tags.key, true
  end
  for _, child in ipairs(element.children) do inspector_folds(child, keys, seen) end
end

local function inspector_geometry(canvas, focus, paths)
  local lanes, bars, overlaps = {}, {}, {}
  local materials, folded, center = 0, 0, nil
  local y = 0
  for _, wrapper in ipairs(canvas.children) do
    local style = wrapper.style
    local top = y + (style.top_margin or 0)
    if wrapper.tags.ssk_wrap and wrapper.visible then
      local child = wrapper.children[1]
      local tags = child and child.tags
      if tags and child.visible and child.type == "sprite" and tags.part == "bar" then
        local key = tags.mining_node or tags.key
        -- Unset native LuaStyle margins read as nil. Placed bar sizes are explicit.
        local child_style = child.style
        local x = (style.left_margin or 0) + (child_style.left_margin or 0)
        local bar = {key=key, x=x, y=top+(child_style.top_margin or 0),
          w=assert(child_style.minimal_width), h=assert(child_style.minimal_height)}
        for _, prior in ipairs(bars) do
          if x < prior.x + prior.w and prior.x < x + bar.w
            and bar.y < prior.y + prior.h and prior.y < bar.y + bar.h then
            overlaps[#overlaps + 1] = {key=key, other=prior.key}
          end
        end
        bars[#bars + 1] = bar
        if key == focus and not tags.mining_node then center = bar end
        lanes[x] = (lanes[x] or 0) + 1
        if tags.ssk_sk == "inspector_folded" then
          folded = folded + 1
        elseif not tags.mining_node and (key:match("^item/") or key:match("^fluid/")) then
          materials = materials + 1
        end
      end
    end
    y = top + (style.minimal_height or 0) + (style.bottom_margin or 0)
  end
  local columns = {}
  for x, count in pairs(lanes) do columns[#columns + 1] = {x=x, count=count} end
  table.sort(columns, function(a, b) return a.x < b.x end)
  assert(center, "Inspected material bar is missing")
  local inputs, uses = 0, 0
  for _, column in ipairs(columns) do
    if column.x < center.x then inputs = inputs + 1 end
    if column.x > center.x then uses = uses + 1 end
  end
  local ports, min_gap = {}, nil
  for _, path in ipairs(paths) do
    local p = path.pieces[#path.pieces]
    if path.to == focus and p and p.x + p.w == center.x then
      local top = p.yb or p.y
      ports[#ports + 1] = {from=path.from, top=top, bottom=top+(p.t1 or p.h)}
    end
  end
  table.sort(ports, function(a, b) return a.top < b.top end)
  for i = 2, #ports do
    local gap = ports[i].top - ports[i - 1].bottom
    min_gap = math.min(min_gap or gap, gap)
  end
  return {columns=columns, bars=bars, overlaps=overlaps, visible_materials=materials, folded_bars=folded,
    input_lanes=inputs, use_lanes=uses, incoming_ports=ports, minimum_port_gap=min_gap}
end

local function first_player()
  local result
  for _, player in pairs(game.connected_players) do
    if not result or player.index < result.index then result = player end
  end
  return result
end

local function hide_other_screen_roots(player, state)
  for _, root in ipairs(player.gui.screen.children) do
    if root.name ~= "ssk_main" and root.visible then
      state.suppressed_screen_roots[#state.suppressed_screen_roots + 1] = {
        index=root.index, name=root.name, type=root.type, tick=game.tick, previous_visible=true,
      }
      root.visible = false
    end
  end
end

local function valid_material(key)
  if type(key) ~= "string" then return false end
  local kind, name = key:match("^(%a+)/(.+)$")
  return (kind == "item" or kind == "fluid") and prototypes[kind][name] ~= nil
    and storage.graph and storage.graph.nodes[key] ~= nil
end

local function choose_material(rates)
  local connected = {}
  if Config.reuse_recorded then
    for name, rate in pairs(rates.recipes) do
      local recipe = storage.graph.recipes[name]
      if recipe and rate.cps > 0 then
        for _, part in ipairs(recipe.ingredients) do connected[part.key] = true end
        for _, part in ipairs(recipe.products) do connected[part.key] = true end
      end
    end
  end
  local best, activity = nil, -1
  for key, node in pairs(rates.nodes) do
    local total = (node.prod or 0) + (node.cons or 0)
    if valid_material(key) and total > 0 and (not Config.reuse_recorded or connected[key]) then
      if key == "item/iron-plate" then return key end
      if total > activity or (total == activity and (not best or key < best)) then
        best, activity = key, total
      end
    end
  end
  return assert(best, "Reporter factory has no active item/fluid on the connected player's surface after warmup")
end

local function recorded_factory_surface(Sampler)
  local best, best_count = nil, 0
  for _, surface in pairs(game.surfaces) do
    if surface.name ~= "ssk-canvas" then
      local rates, count = Sampler.rates(surface.index, PERIOD), 0
      for name, rate in pairs(rates.recipes) do
        if rate.cps > 0 and storage.graph.recipes[name] then count = count + 1 end
      end
      if count > best_count or (best and count == best_count and surface.index < best.index) then
        best, best_count = surface, count
      end
    end
  end
  return assert(best, "The input save has no recorded recipe flow to reuse")
end

local function reset_chart(state, renderer)
  state.live, state.renderer, state.show_labels = false, renderer, true
  state.layout, state.heights, state.lines, state.color_mode = "clean", "sqrt", "curves", "destination"
  state.sel, state.pinned, state.settings_open, state.layout_snapshot = nil, nil, nil, nil
  state.tier_lo, state.tier_hi, state.auto_rank = nil, nil, nil
  state.hidden, state.collapsed, state.pos, state.gpos, state.lpos = {}, {}, {}, {}, {}
  state.zoom, state.center_pending, state.fit_pending = 1, nil, nil
  state.chart_zoom, state.chart_fit, state.chart_viewport = nil, nil, nil
end

local function drill_targets(surface, force)
  local resources = {}
  for _, drill in ipairs(surface.find_entities_filtered{type="mining-drill", force=force}) do
    local target = drill.mining_target
    if target and target.valid and target.type=="resource" then
      local row = resources[target.name]
      if not row then row={total=0, types={}}; resources[target.name]=row end
      row.total = row.total + 1
      row.types[drill.name] = (row.types[drill.name] or 0) + 1
    end
  end
  return resources
end

local function mining_cases(surface, force)
  local most, fluid_mine
  local function survey(scope)
    for name, row in pairs(drill_targets(scope, force)) do
      local properties = prototypes.entity[name].mineable_properties
      local product = properties.products and properties.products[1]
      if product then
        local candidate = {surface=scope.name, name=name, key=product.type.."/"..product.name, total=row.total,
          fluid=properties.required_fluid}
        if scope==surface and (not most or row.total>most.total or row.total==most.total and name<most.name) then
          most=candidate
        end
        if candidate.fluid and (not fluid_mine or row.total>fluid_mine.total
          or row.total==fluid_mine.total and (scope.name..name)<(fluid_mine.surface..fluid_mine.name)) then
          fluid_mine=candidate
        end
      end
    end
  end
  survey(surface)
  if not fluid_mine then
    for _, scope in pairs(game.surfaces) do
      if scope~=surface and scope.name~="ssk-canvas" then survey(scope) end
    end
  end
  assert(most or fluid_mine, "The factory needs an observed drill")
  if not fluid_mine then
    local resource = assert(prototypes.entity["uranium-ore"])
    fluid_mine = {surface=surface.name,name=resource.name,key="item/uranium-ore",
      fluid=assert(resource.mineable_properties.required_fluid),total=0}
  end
  local cases = {}
  if most and (most.name~=fluid_mine.name or most.surface~=fluid_mine.surface) then cases[#cases+1]=most end
  cases[#cases+1]=fluid_mine
  if fluid_mine.total>0 then
    cases[#cases+1]={surface=fluid_mine.surface,name=fluid_mine.name,key="fluid/"..fluid_mine.fluid,
      fluid=fluid_mine.fluid, consuming=true, product=fluid_mine.key}
  end
  return cases
end

local function mining_step(UI, player, state)
  state.mining_cases=state.mining_cases or mining_cases(game.surfaces[state.surface], player.force)
  state.mining_cards=state.mining_cards or {}
  local index = #state.mining_cards + 1
  local case = state.mining_cases[index]
  if not case then return false end
  if not state.mining_capture then
    local us=storage.ui[player.index]
    reset_chart(us,"sprites")
    us.tab_id,us.surface,us.sel="sankey",case.surface,case.key
    UI.open(player)
    local root=player.gui.screen.ssk_main
    local inspector=assert(find(root,function(e) return e.name=="ssk_selected_material" end))
    local pane=inspector.ssk_selected_scroll
    local body=pane.ssk_rate_card_body
    local grid=assert(body[case.consuming and "ssk_rate_card_used_by" or "ssk_rate_card_made_by"])
    local expected=drill_targets(game.surfaces[case.surface],player.force)[case.name]
    assert(expected or not case.consuming)
    local resource=prototypes.entity[case.name]
    local encoded_name=helpers.table_to_json({resource.localised_name})
    local function caption(el) return helpers.table_to_json({el.caption}) end
    local found
    for i=6,#grid.children,3 do
      local recipe=grid.children[i].tooltip
      if type(recipe)=="table" and recipe[1]=="production-flow.rate-card-mining-resource"
        and helpers.table_to_json({recipe[2]})==encoded_name then
        assert(caption(grid.children[i]):find(" → ",1,true), "Mining recipe is missing its input/output arrow")
        local machines, items=grid.children[i-2],grid.children[i-1]
        if expected then
          for name, count in pairs(expected.types) do
            local link=find(machines,function(e) return e.tags.machine==name and e.tags.count==count end)
            assert(link and link.type=="label" and link.caption=="[entity="..name.."]×"..count,
              "The inline drill count must match live targets")
          end
        else assert(machines.caption=="0", "Resource with no assigned drills displayed a nonzero count") end
        if case.fluid then
          local product = case.consuming and case.product or "fluid/"..case.fluid
          assert(caption(items):find("["..product:gsub("/", "=", 1).."]",1,true), "Mining input/output did not match the resource prototype")
        end
        pane.scroll_to_element(machines,"top-third")
        found=true
        break
      end
    end
    assert(found, "The selected material card did not display the mining row")
    local patches = {}
    if expected and not case.consuming then
      local section = assert(body.ssk_rate_card_patches, "The mined material card has no resource patches section")
      local first
      local comparisons = 0
      local comparison
      for _, row in ipairs(section.children) do
        if row.tags.resource then
          local jump = assert(row.ssk_rate_card_patch_jump, "Patch row is missing its map button")
          assert(jump.type == "sprite-button" and jump.sprite == "utility/map"
            and jump.tags.surface == game.surfaces[case.surface].index, "Patch jump targets the wrong surface")
          local patch = row.tags
          assert(patch.assigned >= patch.working and patch.rate >= 0, "Patch row has invalid drill totals or rate")
          assert(patch.remaining or patch.yield, "Patch row has no remaining amount or yield")
          patches[#patches + 1] = patch
          first = first or row
        elseif row.type == "label" then
          local caption = row.caption
          if type(caption) == "table" and caption[1] == "production-flow.rate-card-patch-comparison" then
            comparisons = comparisons + 1
            assert(row == section.children[2], "The production comparison must directly follow the patch heading")
            comparison = helpers.table_to_json({caption})
          end
        end
      end
      assert(first, "The resource patches section has no patch rows")
      assert(comparisons == 1, "The resource patches section must show one material production comparison")
      pane.scroll_to_element(section, "top-third")
      state.mining_comparison = comparison
    end
    state.mining_capture={key=case.key,surface=case.surface,resource=case.name,fluid=case.fluid,
      consuming=case.consuming,drills=expected and expected.types or {},total=expected and expected.total or 0,
      patches=patches,comparison=state.mining_comparison,screenshot="mining-card-"..index..".png"}
    state.mining_comparison=nil
  elseif not state.mining_capture.shot then
    local capture=state.mining_capture
    game.take_screenshot{player=player,path="modded-gui/"..capture.screenshot,
      resolution=RESOLUTION,show_gui=true,force_render=true}
    capture.shot=true
    if capture.comparison then
      local root=player.gui.screen.ssk_main
      local inspector=assert(find(root,function(e) return e.name=="ssk_selected_material" end))
      inspector.ssk_selected_scroll.scroll_to_bottom()
    else
      state.mining_cards[index],state.mining_capture=capture,nil
    end
  elseif not state.mining_capture.bottom_screenshot then
    local capture=state.mining_capture
    capture.bottom_screenshot="mining-card-"..index.."-bottom.png"
    game.take_screenshot{player=player,path="modded-gui/"..capture.bottom_screenshot,
      resolution=RESOLUTION,show_gui=true,force_render=true}
    local root=player.gui.screen.ssk_main
    local inspector=assert(find(root,function(e) return e.name=="ssk_selected_material" end))
    if not find(inspector.ssk_selected_scroll,function(e) return e.name=="ssk_rate_card_patch_more" end) then
      state.mining_cards[index],state.mining_capture=capture,nil
    end
  else
    local capture=state.mining_capture
    local root=player.gui.screen.ssk_main
    local inspector=assert(find(root,function(e) return e.name=="ssk_selected_material" end))
    local pane=inspector.ssk_selected_scroll
    local frame=inspector.ssk_rate_card_patch_overflow
    if not frame then
      local more=assert(find(pane,function(e) return e.name=="ssk_rate_card_patch_more" end))
      assert(UI.on_click{player_index=player.index,element=more,button=defines.mouse_button_type.left})
      assert(inspector.ssk_rate_card_patch_overflow and not pane.visible, "Overflow must hide the original pane")
    elseif not capture.overflow_screenshot then
      local scroll=assert(frame.ssk_rate_card_patch_overflow_scroll)
      assert(scroll.type=="scroll-pane" and scroll.vertical_scroll_policy=="auto-and-reserve-space")
      local hidden={}
      for _, row in ipairs(scroll.children) do
        if row.tags.resource then
          local patch=row.tags
          local jump=assert(row.ssk_rate_card_patch_jump)
          assert(jump.sprite=="utility/map" and jump.tags.surface==game.surfaces[case.surface].index)
          assert(jump.tags.force==player.force.index and jump.tags.key==case.key)
          assert(patch.assigned>=patch.working and patch.rate>=0 and (patch.remaining or patch.yield))
          hidden[#hidden+1]=patch
        end
      end
      assert(#hidden>0, "Overflow must contain the remaining patch rows")
      capture.overflow_patches=hidden
      capture.overflow_screenshot="mining-card-"..index.."-overflow.png"
      game.take_screenshot{player=player,path="modded-gui/"..capture.overflow_screenshot,
        resolution=RESOLUTION,show_gui=true,force_render=true}
    else
      local close=assert(find(frame,function(e) return e.name=="ssk_rate_card_patch_overflow_close" end))
      assert(UI.on_click{player_index=player.index,element=close,button=defines.mouse_button_type.left})
      assert(pane.valid and pane.visible and inspector.ssk_selected_scroll==pane
        and not inspector.ssk_rate_card_patch_overflow, "Close must restore the original pane")
      assert(storage.ui[player.index].sel==case.key, "Close must preserve the original material selection")
      capture.overflow_closed=true
      state.mining_cards[index],state.mining_capture=capture,nil
    end
  end
  state.next_tick=game.tick+25
  return true
end


-- Samples drill status over time and compares the patch formula with the engine's flow.
local function mining_probe_step(player, state, Sampler)
  local case = state.mining_cases and state.mining_cases[1]
  if not case or case.consuming then return false end
  local probe = state.mining_probe
  if probe and probe.done then return false end
  local surface = game.surfaces[case.surface]
  if not probe then
    probe = {key=case.key, resource=case.name, samples=0, statuses={}, prototypes={}, start_tick=game.tick}
    state.mining_probe = probe
    local stats = player.force.get_item_production_statistics(surface)
    local name = case.key:match("^item/(.+)$")
    probe.start_output = stats.get_output_count(name)
    probe.start_input = stats.get_input_count(name)
    probe.progress, probe.cycles = {}, 0
  end
  if (probe.ticks_seen or 0) % 60 ~= 0 then
    probe.ticks_seen = probe.ticks_seen + 1
    for _, drill in ipairs(state.mining_probe_drills) do
      if drill.valid then
        local id, value = drill.unit_number, drill.mining_progress
        local last = probe.progress[id]
        if last and value < last then probe.cycles = probe.cycles + 1 end
        probe.progress[id] = value
      end
    end
    state.next_tick = game.tick + 1
    return true
  end
  probe.ticks_seen = (probe.ticks_seen or 0) + 1
  state.mining_probe_drills = {}
  local resource = prototypes.entity[case.name]
  local formula, working = 0, 0
  for _, drill in ipairs(surface.find_entities_filtered{type="mining-drill", force=player.force}) do
    local target = drill.mining_target
    if target and target.valid and target.name == case.name then
      state.mining_probe_drills[#state.mining_probe_drills + 1] = drill
      local status = drill.status
      local status_name = "other"
      for k, v in pairs(defines.entity_status) do if v == status then status_name = k end end
      probe.statuses[status_name] = (probe.statuses[status_name] or 0) + 1
      local proto = probe.prototypes[drill.name]
      if not proto then
        proto = {mining_speed=drill.prototype.mining_speed, count=0, speed_bonus=0, productivity_bonus=0,
          drain=drill.prototype.resource_drain_rate_percent}
        probe.prototypes[drill.name] = proto
      end
      if probe.samples == 0 then
        proto.count = proto.count + 1
        proto.speed_bonus = proto.speed_bonus + drill.speed_bonus
        proto.productivity_bonus = proto.productivity_bonus + drill.productivity_bonus
      end
      if status == defines.entity_status.working then
        working = working + 1
        formula = formula + drill.prototype.mining_speed * (1 + drill.speed_bonus)
          / resource.mineable_properties.mining_time * (1 + drill.productivity_bonus)
      end
    end
  end
  probe.samples = probe.samples + 1
  probe.formula_sum = (probe.formula_sum or 0) + formula
  probe.working_sum = (probe.working_sum or 0) + working
  if probe.samples >= 30 then
    local name = case.key:match("^item/(.+)$")
    local stats = player.force.get_item_production_statistics(surface)
    local ticks = game.tick - probe.start_tick
    probe.measured_rate = (stats.get_output_count(name) - probe.start_output) / (ticks / 60)
    probe.input_rate = (stats.get_input_count(name) - probe.start_input) / (ticks / 60)
    probe.cycles_per_second = probe.cycles / (ticks / 60)
    local function flow(index)
      return stats.get_flow_count{name=name, category="input", precision_index=index, count=false}
    end
    local fpi = defines.flow_precision_index
    probe.engine_flow = {one_minute=flow(fpi.one_minute), ten_minutes=flow(fpi.ten_minutes), one_hour=flow(fpi.one_hour)}
    probe.sampler = {}
    for _, seconds in ipairs({60, 600, 3600}) do
      local node = Sampler.rates(surface.index, seconds).nodes[case.key]
      probe.sampler[tostring(seconds)] = node and {prod=node.prod, cons=node.cons} or false
    end
    probe.progress, state.mining_probe_drills = nil, nil
    probe.formula_avg = probe.formula_sum / probe.samples
    probe.working_avg = probe.working_sum / probe.samples
    probe.mining_time = resource.mineable_properties.mining_time
    probe.ticks, probe.done = ticks, true
    for _, proto in pairs(probe.prototypes) do
      if proto.count > 0 then
        proto.speed_bonus = proto.speed_bonus / proto.count
        proto.productivity_bonus = proto.productivity_bonus / proto.count
      end
    end
    log("MODDED GUI MINING PROBE " .. helpers.table_to_json(probe))
    return false
  end
  state.next_tick = game.tick + 1
  return true
end

local function open_case(UI, player, state, case)
  if Config.draw_profile then log("PF DRAW OPEN " .. game.tick .. " " .. (case.name or case.tab)) end
  hide_other_screen_roots(player, state)
  if not storage.ui[player.index] then UI.open(player) end
  local us = storage.ui[player.index]
  local surface = case.inspect and state.inspect_surfaces[case.inspect] or state.surface
  local focus_key = case.inspect or state.focus
  us.tab_id, us.surface, us.period = case.tab, surface, PERIOD
  us.view, us.preset, us.tier_mode = "detail", "all", "depth"
  us.bal_filter, us.bal_group, us.bal_sort = "all", nil, "priority"
  us.bal_mode, us.bal_details = "flow", false
  reset_chart(us, case.renderer)
  us.view, us.layout = case.view or us.view, case.layout or us.layout
  local balance, focus = SK.balance_state(us), SK.focus_state(us)
  for _, chart in ipairs({ balance, focus }) do
    reset_chart(chart, case.renderer)
    chart.view, chart.focus, chart.focus_steps, chart.input_depth = "focus", focus_key, 2, 1
    chart.focus_hist, chart.focus_forward = {}, {}
  end
  balance.neighborhood, focus.neighborhood = true, nil
  us.sidebar_folded, focus.sidebar_folded = nil, nil
  if case.tab == "sankey" and case.name then us.sel = focus_key end
  local profiler=helpers.create_profiler()
  UI.open(player)
  profiler.stop()
  state.open_profile=tostring(profiler)
  if case.folded then
    local button = assert(find(player.gui.screen.ssk_main, function(e) return e.name == "ssk_sidebar_toggle" end))
    assert(button.toggled and UI.on_click{element=button, player_index=player.index, button=defines.mouse_button_type.left})
  end
  if case.inspect and case.tab == "balance" then
    -- Select the material the way a Balance row's inspect button does.
    local root = player.gui.screen.ssk_main
    local button = find(root, function(e)
      return e.tags and e.tags.ssk_ui == "focus_item" and e.tags.key == case.inspect end)
    if button then
      assert(UI.on_click{element=button, player_index=player.index, button=defines.mouse_button_type.left})
    else
      SK.select_focus(SK.balance_state(us), case.inspect)
      UI.refresh(player, false, true)
    end
    assert(SK.balance_state(us).focus == case.inspect, "Balance inspector did not select " .. case.inspect)
    if case.expanded_inputs then
      local panel = assert(find(root, function(e) return e.name == "ssk_balance_flow_panel" end))
      local function action(tag)
        local tool = assert(find(panel, function(e) return e.tags.ssk_sk == tag end))
        assert(UI.on_click{element=tool, player_index=player.index, button=defines.mouse_button_type.left})
      end
      action("chart_settings")
      action("inputs_more")
      if balance.settings_open then action("chart_settings") end
      assert(balance.input_depth == 2, "Expand inputs did not add an upstream level")
    end
  end
  player.gui.screen.ssk_main.bring_to_front()
end

local mining_chart_cases = {
  {view="detail", screenshot="sankey-mining.png"},
  {view="overview", screenshot="sankey-mining-overview.png"},
}

local function mining_chart_step(UI, player, state)
  state.mining_charts = state.mining_charts or {}
  local index = #state.mining_charts + 1
  local case = mining_chart_cases[index]
  local pi = player.index
  local player_settings = settings.get_player_settings(player)
  local overview_setting = "ssk-live-sankey-overview"
  if not case then
    if not state.mining_chart_original then return false end
    storage.ui[pi], state.mining_chart_original = state.mining_chart_original, nil
    player_settings[overview_setting] = {value=state.mining_chart_overview_setting}
    state.mining_chart_overview_setting = nil
    UI.open(player)
    state.next_tick = game.tick + 25
    return true
  end
  if state.mining_chart_capture then
    local bounds = state.mining_chart_capture.viewport
    if bounds and bounds.left then
      local panel = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_sankey.ssk_chart
      local us = storage.ui[pi]
      local v = assert(us.chart_viewport)
      local left, right = bounds.left * v.zoom, bounds.right * v.zoom
      local top, bottom = bounds.top * v.zoom, bounds.bottom * v.zoom
      assert(SK.pan_to(player,panel,us,(left + right - v.w) / 2,(top + bottom - v.h) / 2))
      assert(left >= v.x - 1 and right <= v.x + v.w + 1
        and top >= v.y - 1 and bottom <= v.y + v.h + 1, "Mining pair is outside the capture viewport")
      state.mining_chart_capture.viewport = {x=v.x,y=v.y,w=v.w,h=v.h,zoom=v.zoom}
      state.next_tick = game.tick + 5
      return true
    end
    game.take_screenshot{player=player,path="modded-gui/"..case.screenshot,
      resolution=RESOLUTION,show_gui=true,force_render=true}
    state.mining_charts[index] = state.mining_chart_capture
    state.mining_chart_capture = nil
    state.next_tick = game.tick + 25
    return true
  end
  if index == 1 then
    state.mining_chart_original = storage.ui[pi]
    storage.ui[pi] = Util.table.deepcopy(storage.ui[pi])
    state.mining_chart_overview_setting = player_settings[overview_setting].value
    player_settings[overview_setting] = {value=true}
  end
  local us = storage.ui[pi]
  us.overview_open = {}
  local layout
  local build = View.build
  View.build = function(...)
    local L, model, skipped = build(...)
    layout = L
    return L, model, skipped
  end
  local ok, err = pcall(open_case, UI, player, state,
    {tab="sankey", renderer="sprites", layout="lanes", view=case.view})
  View.build = build
  assert(ok, err)
  assert(layout, "Missing rendered mining chart layout")
  local bars, distances, chosen, best = {}, {}, nil, nil
  for ci, col in ipairs(layout.cols) do
    local previous_y, previous_target_y = -math.huge, -math.huge
    for _, bar in ipairs(col) do
      if bar.mining then
        local target = layout.nodes[bar.mining_target]
        for _, other in ipairs(col) do
          assert(bar == other or math.min(bar.top + bar.slot, other.top + other.slot)
            <= math.max(bar.top, other.top) + 1e-6, "Mining slot overlaps " .. other.key)
        end
        local y, target_y = bar.y + bar.h / 2, target.y + target.h / 2
        assert(y > previous_y and target_y > previous_target_y,
          "Mining ribbons cross in column " .. ci .. " at " .. bar.key)
        previous_y, previous_target_y = y, target_y
        local distance = math.abs(y - target_y)
        assert(distance <= 40, ("%s is %.1f chart pixels from its target"):format(bar.key, distance))
        bars[#bars + 1] = {key=bar.key,target=target.key,rate=bar.mining_rate,column=ci,
          bar_y_centre=y,target_y_centre=target_y,distance=distance}
        distances[#distances + 1] = distance
        local copper = case.view == "detail" and bar.mining_material == "item/copper-ore"
        if not best or (copper and not best.copper) or (copper == best.copper and
          (bar.mining_rate > best.rate or bar.mining_rate == best.rate and bar.key < chosen.key)) then
          chosen, best = bar, {rate=bar.mining_rate,copper=copper}
        end
      end
    end
  end
  assert(chosen or case.view == "overview", "Full Sankey has no measured mining bar to capture")
  local median, maximum, viewport
  if chosen then
    table.sort(distances)
    local mid = math.floor((#distances + 1) / 2)
    median = (distances[mid] + distances[math.ceil((#distances + 1) / 2)]) / 2
    maximum = distances[#distances]
    local target = layout.nodes[chosen.mining_target]
    viewport = {left=chosen.x, right=target.x + View.NODE_W,
      top=math.min(chosen.top, target.top), bottom=math.max(chosen.y + chosen.h, target.y + target.h)}
  end
  state.mining_chart_capture = {view=case.view,screenshot=case.screenshot,bars=bars,
    median_distance=median,max_distance=maximum,selected=chosen and chosen.key,viewport=viewport}
  state.next_tick = game.tick + 25
  return true
end

local function overview_paths(panel)
  return panel.ssk_body.ssk_sidebar.ssk_overview.ssk_overview_map.ssk_overview_paths
end

local function dominant_band_color(paths)
  local area, color, largest = {}, nil, 0
  for _, band in ipairs(paths.children) do
    local index = band.type == "sprite" and tonumber(band.sprite:match("-c(%d+)$"))
    if index and index > Palette.DIM and index <= Palette.RIBBON then
      local style = band.style
      area[index] = (area[index] or 0) + style.minimal_width * style.minimal_height
      if area[index] > largest then color, largest = index, area[index] end
    end
  end
  assert(color, "The overview needs a visible material band")
  return color
end

local function overview_toolbar_step(UI, player, state)
  local result=state.hidden_toolbar
  if result and result.captured then return false end
  if result then
    game.take_screenshot{player=player,path="modded-gui/"..result.screenshot,
      resolution=RESOLUTION,show_gui=true,force_render=true}
    result.captured=true
  else
    if not state.toolbar_action then
      open_case(UI, player, state, {tab="sankey", renderer="sprites"})
      state.toolbar_action = 1
      return true
    end
    local root=player.gui.screen.ssk_main
    local panel=root.ssk_inner.ssk_tabs.content_sankey.ssk_chart
    state.toolbar_height = state.toolbar_height or SK.scroll_pane(panel).style.minimal_height
    local height = state.toolbar_height
    local function click(action,key)
      local control=assert(find(panel,function(e)
        return e.tags.ssk_sk==action and (not key or e.tags.key==key)
      end),"Missing Full Sankey action "..action)
      assert(UI.on_click{element=control,player_index=player.index})
    end
    local action = ({"overview_jump", "selection_actions", "hide"})[state.toolbar_action]
    if action then
      click(action, action == "overview_jump" and state.focus or nil)
      state.toolbar_action = state.toolbar_action + 1
      return true
    end
    Check.assert_show_hidden_position(panel)
    assert(SK.scroll_pane(panel).style.minimal_height==height,"Show hidden changed the chart height")
    local paths=overview_paths(panel)
    assert(#paths.children>0,"K2SE overview did not draw the remaining bands")
    state.hidden_toolbar={screenshot="sankey-hidden-toolbar.png",hidden=state.focus,band_sprites=#paths.children/2,
      canvas_height=height,overview_witness=RibbonCheck.overview_witness(paths,{dominant_band_color(paths)})}
  end
  state.next_tick=game.tick+25
  return true
end

function T.init()
  if remote.interfaces.freeplay and remote.interfaces.freeplay.set_skip_intro then
    remote.call("freeplay", "set_skip_intro", true)
  end
  game.tick_paused = false
end

function T.unpause()
  local state=storage.modded_gui_test
  if state and not state.done then game.tick_paused=false end
end

local viewport_steps = {"initial", "pan", "zoom", "edge", "fit"}
local function viewport_step(UI, player, state)
  local index = #state.viewport + 1
  local name = viewport_steps[index]
  if not name then return false end
  local us = storage.ui[player.index]
  if name == "initial" and not state.viewport_prepared then
    settings.get_player_settings(player)["ssk-live-sankey-overview"] = {value=true}
    open_case(UI, player, state, {tab="sankey", renderer="sprites"})
    us = storage.ui[player.index]
    us.chart_fit, us.chart_zoom, us.chart_viewport = false, 1.5, nil
    UI.refresh(player, false, false, true, true)
    state.viewport_prepared, state.next_tick = true, game.tick + 20
    return true
  end
  local root = assert(player.gui.screen.ssk_main)
  local overview = assert(find(root,function(e) return e.name=="ssk_overview" end))
  local canvas = assert(find(root,function(e) return e.name=="ssk_canvas" end))
  local pane = canvas.parent
  local chart = pane.parent.parent.parent.parent
  local function click(action)
    local e = assert(find(root,function(el) return el.tags.ssk_sk==action end))
    assert(UI.on_click{player_index=player.index,element=e})
  end
  local v = assert(us.chart_viewport)
  if not state.viewport_positioned then
    if name == "pan" then
      local x, y = math.floor(v.max_x * .35), math.floor(v.max_y * .35)
      assert(x>0 and y>0,"Real factory must overflow both viewport axes")
      assert(SK.pan_to(player,chart,us,x,y))
      UI.on_chart_wheel({player_index=player.index,element=pane},48,48)
      assert(v.x==x+48 and v.y==y+48)
    elseif name == "zoom" then
      if not state.before_zoom then
        state.before_zoom = {(v.x + v.w/2)/v.zoom, (v.y + v.h/2)/v.zoom, v.zoom}
        for _=1,3 do click("zoom_in") end
        return true
      end
      local x, y, zoom = table.unpack(state.before_zoom)
      assert(v.zoom>zoom)
      assert(math.abs((v.x+v.w/2)/v.zoom-x)<2 and math.abs((v.y+v.h/2)/v.zoom-y)<2,
        "Zoom should preserve the panned center")
    elseif name == "edge" then
      local visual
      for _, candidate in pairs(storage.sk_render[player.index].node_visuals) do
        local b=candidate.icon_bounds
        if b and b[1]>8 and b[1]<v.max_x and b[2]>8 and b[2]<v.max_y then visual=candidate; break end
      end
      assert(visual,"Fixture needs an icon that can cross the viewport edge")
      local b = visual.icon_bounds
      local y = math.max(0, math.floor(b[2] - v.h/4))
      assert(SK.pan_to(player,chart,us,b[1]-8,y))
      assert(visual.icon.visible, "Unclipped icon should remain available")
      assert(SK.pan_to(player,chart,us,math.floor((b[1]+b[3])/2),y))
      assert(not visual.icon.visible and visual.icon.parent.ignored_by_interaction,
        "Clipped icon chrome must be hidden and click-through")
    elseif name == "fit" then
      if not state.fit_requested then click("zoom_fit"); state.fit_requested=true; return true end
      assert(v.x==0 and v.y==0 and v.max_x==0 and v.max_y==0,"Fit should display the entire chart")
    end
    state.viewport_positioned, state.next_tick = true, game.tick + 20
    return true
  end
  assert(canvas.style.left_margin==-v.x and canvas.style.top_margin==-v.y,"Native chart pan and viewport state diverged")
  local outline = overview.ssk_overview_map.ssk_viewport_outline
  local s = outline.children[1].style
  assert(outline.visible and outline.ignored_by_interaction)
  local previous = state.viewport[index-1]
  if name == "pan" then assert(s.left_margin>previous.outline_x and s.top_margin>previous.outline_y) end
  if name == "zoom" then assert(s.minimal_width<previous.outline_width,"Viewport outline should shrink on zoom") end
  state.viewport[index] = {name=name,x=v.x,y=v.y,zoom=v.zoom,
    outline_x=s.left_margin,outline_y=s.top_margin,outline_width=s.minimal_width}
  game.take_screenshot{player=player,path="modded-gui/viewport-"..name..".png",
    resolution=RESOLUTION,show_gui=true,force_render=true}
  state.viewport_positioned, state.next_tick = false, game.tick + 20
  return true
end

function T.tick(UI, Sampler)
  local player = first_player()
  if not player then return end
  local state = storage.modded_gui_test
  if not state then
    UI.close(player)
    state = { start_tick=game.tick, player_index=player.index, phase="warm", step=1, cases={},
      previous_speed=game.speed, suppressed_screen_roots={}, failures={} }
    storage.modded_gui_test = state
    state.opened_gui_type_at_start=player.opened_gui_type
    state.controller_at_start=player.controller_type
    local saved_surface = Config.reuse_recorded and recorded_factory_surface(Sampler) or player.surface
    state.saved_surface = Config.reuse_recorded and saved_surface.index or nil
    state.saved_coverage=Sampler.coverage(saved_surface.index,PERIOD)
    if Config.reuse_recorded then assert(state.saved_coverage>0,"The input save has no recorded history to reuse") end
    player.opened=nil
    if Config.mining_cards or Config.overview_toolbar then player.game_view_settings.show_quickbar=false end
    hide_other_screen_roots(player,state)
    game.tick_paused, game.speed = false, Config.warm_speed or 64
    write(player,"warmup-start",{tick=game.tick,opened_gui_type=state.opened_gui_type_at_start,
      suppressed_screen_roots=state.suppressed_screen_roots})
    log("MODDED GUI WARMUP START " .. helpers.table_to_json({ tick=game.tick, seconds=WARM_SECONDS, speed=game.speed }))
  end
  if state.done or player.index ~= state.player_index then return end
  if state.phase == "warm" then
    game.tick_paused,game.speed=false,Config.warm_speed or 64
    local elapsed=game.tick-state.start_tick
    if elapsed>=(state.next_progress or 3600) then
      state.next_progress=elapsed+3600
      hide_other_screen_roots(player,state)
      log("MODDED GUI HISTORY "..helpers.table_to_json({elapsed_ticks=elapsed,
        coverage=Sampler.coverage(state.saved_surface or player.surface.index,PERIOD),controller_type=player.controller_type}))
    end
    if game.tick - state.start_tick < (WARM_SECONDS + 5) * 60 then return end
    game.speed = 1
    state.warm_ticks = game.tick - state.start_tick
    local surface = state.saved_surface and assert(game.surfaces[state.saved_surface]) or player.surface
    state.surface, state.surface_index = surface.name, surface.index
    state.coverage = Sampler.coverage(state.surface_index, PERIOD)
    assert(state.coverage >= PERIOD,
      "Reporter factory did not acquire the required real production-history coverage")
    local rates, recorded = Sampler.rates(state.surface_index, PERIOD)
    state.focus, state.recorded_seconds = choose_material(rates), recorded
    state.focus_rates_at_warmup = rates.nodes[state.focus]
    state.phase, state.next_tick = "open", game.tick + 1
    if Config.inspect then
      state.inspect_surfaces, state.inspect_rates, state.inspect_mined = {}, {}, {}
      for _, key in ipairs(Config.inspect) do
        local best, activity, mined = state.surface, -1, false
        for _, candidate in pairs(game.surfaces) do
          if candidate.name ~= "ssk-canvas" then
            local node = Sampler.rates(candidate.index, PERIOD).nodes[key]
            local total = node and ((node.prod or 0) + (node.cons or 0)) or 0
            local active = false
            if node and node.prod > 0 and Mining.active_sources(candidate, key, ForceScope.view(player)) then
              local residual = Model.build(candidate.index, PERIOD).residuals[key]
              active = (residual and residual.other_src or node.prod) > 1e-4
            end
            if (active and not mined) or (active == mined and total > activity) then
              best, activity, mined = candidate.name, total, active
            end
          end
        end
        state.inspect_surfaces[key], state.inspect_rates[key], state.inspect_mined[key] = best, activity, mined
      end
      log("MODDED GUI INSPECT SURFACES " .. helpers.table_to_json({ surfaces=state.inspect_surfaces,
        activity=state.inspect_rates }))
    end
    if Config.persist_warmed~=false then
      state.warmed_save="_autosave-production-flow-modded-warmed.zip"
      game.auto_save("production-flow-modded-warmed")
    end
    log("MODDED GUI WARMUP PASS " .. helpers.table_to_json({ warm_ticks=state.warm_ticks, coverage=state.coverage,
      focus=state.focus, surface=state.surface, focus_rates=state.focus_rates_at_warmup }))
    write(player, "warmup", { warm_ticks=state.warm_ticks, coverage=state.coverage, focus=state.focus,
      surface=state.surface, surface_index=state.surface_index, recorded_seconds=recorded,
      focus_rates=state.focus_rates_at_warmup, rate_source="actual Sampler.rates; no fixture override" })
    return
  end
  local case = cases[state.step]
  if state.phase == "refresh-draw" then
    if SK.draw_pending(player.index) then
      refresh_pending(player, state, case)
      return
    end
    state.refresh_completed_tick = game.tick
    state.phase, state.next_tick = "refresh-capture", game.tick + 2
    return
  end
  -- Let the real on_tick scheduler advance. Never drive it from the fixture.
  if SK.draw_pending(player.index) then
    state.draw_started = state.draw_started or game.tick
    local elapsed = game.tick - state.draw_started
    assert(elapsed < 1800, "Full Sankey did not finish drawing")
    if case and case.tab == "sankey" and Config.draw_profile then
      if elapsed == 4 then
        local shot = case.name .. "-drawing.png"
        game.take_screenshot{player=player,path="modded-gui/" .. shot,
          resolution=RESOLUTION,show_gui=true,force_render=true}
        state.drawing_screenshot = shot
      elseif elapsed == 8 and Config.draw_checkpoint and not state.draw_checkpoint then
        -- Keep the native autosave dialog out of the progress screenshot.
        state.draw_checkpoint = "_autosave-production-flow-drawing.zip"
        game.auto_save("production-flow-drawing")
      end
    end
    return
  elseif state.draw_started then
    state.draw_ticks = game.tick - state.draw_started
    state.draw_started = nil
    state.next_tick = math.max(state.next_tick, game.tick + 2)
  end
  if game.tick < state.next_tick then return end
  if state.phase == "refresh-open" then
    refresh_open(UI, player, state, case)
    return
  elseif state.phase == "refresh-capture" then
    refresh_capture(player, state, case)
    return
  elseif state.inspector_case then
    local result = state.inspector_case
    local overflow = result.inspector_overflow
    local split = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_balance.ssk_balance_split
    local left = assert(split.ssk_balance_table)
    local balance_root = assert(left.ssk_bal_root)
    local parent = assert(split.ssk_balance_focus.ssk_balance_inspector_tabs.ssk_balance_flow_panel)
    local pane = SK.scroll_pane(parent)
    local chart = SK.balance_state(storage.ui[player.index])
    local function assert_full_chart()
      assert(pane.valid and pane.visible and SK.scroll_pane(parent) == pane,
        "Opening the left list replaced or hid the chart")
      assert(pane.style.minimal_height == overflow.chart_height
        and parent.style.minimal_width == overflow.chart_width
        and pane.ssk_canvas.style.minimal_width == overflow.canvas_width
        and pane.ssk_canvas.style.minimal_height == overflow.canvas_height,
        "Opening the left list resized the chart")
    end
    local function click(element)
      assert(UI.on_click{element=assert(element),player_index=player.index,button=defines.mouse_button_type.left})
    end
    local function close()
      local panel = assert(left.ssk_inspector_recipe or left.ssk_inspector_overflow)
      click(find(panel, function(e) return e.tags.ssk_sk == "inspector_close" end))
      assert(left.ssk_bal_root == balance_root and balance_root.visible
        and not left.ssk_inspector_overflow and not left.ssk_inspector_recipe,
        "Closing the left list did not restore Balance materials")
      assert(chart.focus == case.inspect, "Closing Inspector overflow changed focus")
      assert_full_chart()
    end
    local function open(key)
      click(find(parent, function(e) return e.tags.ssk_sk == "inspector_folded" and e.tags.key == key end))
      local panel = assert(left.ssk_inspector_overflow, "Other connections did not open on the left")
      assert(panel.visible and not left.ssk_bal_root.visible and panel.tags.key == key and chart.focus == case.inspect)
      assert(not parent.ssk_inspector_overflow and not parent.ssk_inspector_recipe)
      assert_full_chart()
      local list = assert(panel.ssk_inspector_members)
      local rows = #assert(list.ssk_inspector_rows).children
      assert(list.vertical_scroll_policy ~= "never" and rows >= 2, "Other connections list has no hidden rows")
      overflow.member_rows[key] = rows
      return list
    end
    local function shot(name)
      game.take_screenshot{player=player,path="modded-gui/"..name,resolution=RESOLUTION,show_gui=true,force_render=true}
    end
    if state.phase == "inspector-overflow-open" then
      open(overflow.buckets[1])
      state.phase, state.next_tick = "inspector-overflow-capture", game.tick + 15
      return
    elseif state.phase == "inspector-overflow-capture" then
      overflow.screenshot = case.name .. "-overflow.png"
      assert_full_chart()
      overflow.full_chart_with_list = true
      shot(overflow.screenshot)
      state.phase, state.next_tick = "inspector-overflow-recipe", game.tick + 15
      return
    elseif state.phase == "inspector-overflow-recipe" then
      close()
      overflow.close_preserved_focus = true
      for _, key in ipairs(overflow.buckets) do
        local list = open(key)
        local recipe = find(list, function(e) return e.tags.kind == "recipe" end)
        if recipe then
          overflow.recipe_key = recipe.tags.key
          click(recipe)
          local detail = assert(left.ssk_inspector_recipe, "Hidden recipe details did not open on the left")
          assert(detail.visible and not list.parent.visible and not left.ssk_bal_root.visible
            and detail.tags.key == overflow.recipe_key and chart.focus == case.inspect)
          assert_full_chart()
          state.inspector_recipe_list = list
          state.phase, state.next_tick = "inspector-overflow-recipe-capture", game.tick + 15
          return
        end
        close()
      end
      state.phase = "inspector-overflow-navigate"
    elseif state.phase == "inspector-overflow-recipe-capture" then
      overflow.recipe_screenshot = case.name .. "-overflow-recipe.png"
      shot(overflow.recipe_screenshot)
      state.phase, state.next_tick = "inspector-overflow-navigate", game.tick + 15
      return
    end
    if left.ssk_inspector_recipe then
      local list = state.inspector_recipe_list
      click(find(left.ssk_inspector_recipe, function(e) return e.tags.ssk_sk == "inspector_back" end))
      assert(list.valid and left.ssk_inspector_overflow.visible
        and left.ssk_inspector_overflow.ssk_inspector_members == list
        and not left.ssk_inspector_recipe and chart.focus == case.inspect,
        "Recipe Back did not restore the original connections list")
      assert_full_chart()
      overflow.recipe_back_preserved_list = true
      state.inspector_recipe_list = nil
      close()
    end
    for _, kind in ipairs({"material", "mining"}) do
      for _, key in ipairs(overflow.buckets) do
        local list = open(key)
        local target = find(list, function(e)
          local tags = e.tags
          return tags.ssk_sk == "inspector_member" and tags.key ~= case.inspect
            and (kind == "mining" and tags.kind == "mining" or kind == "material" and (tags.kind == "item" or tags.kind == "fluid"))
        end)
        if target then
          local target_key = target.tags.key
          list.scroll_to_element(target,"in-view")
          click(target)
          assert(chart.focus == target_key and chart.focus_hist[#chart.focus_hist] == case.inspect)
          assert(left.ssk_bal_root.visible and not left.ssk_inspector_overflow and not left.ssk_inspector_recipe,
            "Selecting a hidden material did not restore Balance materials")
          if kind == "mining" then
            assert(find(parent, function(e) return e.tags.mining_node == "mining/" .. target_key end),
              "Hidden mining entry did not restore its mining bar")
          end
          click(find(parent, function(e) return e.tags.ssk_sk == "f_back" end))
          assert(chart.focus == case.inspect)
          overflow[kind .. "_key"] = target_key
          break
        end
        close()
      end
    end
    write(player, case.name, result)
    state.cases[#state.cases + 1] = result
    state.inspector_case = nil
    state.step, state.phase, state.next_tick = state.step + 1, "open", game.tick + 30
    return
  elseif state.phase == 'camera-witness-prepare' then
    local camera = state.witness_camera
    local position = camera.position
    -- Folding the sidebar can center a material far from the canvas origin.
    -- Repeat the camera-only proof across a scrollable canvas after capturing
    -- the unmodified chart. Native scroll offsets are not exposed to scripts.
    local w, h = camera.style.minimal_width, camera.style.minimal_height
    state.witnesses = {}
    for x=100,w,512 do
      for y=60,h,384 do
        local cx, cy = position.x-w/64+x/32, position.y-h/64+y/32
        state.witnesses[#state.witnesses+1] = rendering.draw_rectangle{
          surface=camera.surface_index,players={player.index},filled=true,color={r=1,g=0,b=1,a=1},
          left_top={cx-.5,cy-.5},right_bottom={cx+.5,cy+.5}}
      end
    end
    state.phase,state.next_tick='camera-witness-capture',game.tick+15
    return
  elseif state.phase == 'camera-witness-capture' then
    local filename = state.witness_filename or case.name .. '-camera-witness.png'
    game.take_screenshot{player=player,path='modded-gui/' .. filename,
      resolution=RESOLUTION,show_gui=true,force_render=true}
    state.phase,state.next_tick='camera-witness-cleanup',game.tick+15
    return
  elseif state.phase == 'camera-witness-cleanup' then
    for _, witness in ipairs(state.witnesses) do if witness.valid then witness.destroy() end end
    state.witnesses, state.witness_camera, state.witness_filename = nil, nil, nil
    if state.refresh_case then
      state.phase, state.next_tick = "refresh-open", game.tick + 15
    else
      state.step, state.phase, state.next_tick = state.step + 1, "open", game.tick + 15
    end
    return
  end
  if not case then
    if Config.viewport then
      state.viewport = state.viewport or {}
      if viewport_step(UI, player, state) then return end
    end
    if Config.mining_cards and mining_chart_step(UI,player,state) then return end
    if Config.mining_cards and mining_step(UI,player,state) then return end
    if Config.mining_cards and mining_probe_step(player,state,Sampler) then return end
    if Config.overview_toolbar and overview_toolbar_step(UI,player,state) then return end
    if not state.rate_card and not Config.inspect then
      if not state.card_opened then
        open_case(UI, player, state, {tab="sankey", renderer="sprites"})
        state.card_opened = true
        return
      end
      local root = player.gui.screen.ssk_main
      -- Buffered refresh retires the previous, hidden sidebar over several
      -- ticks. Exercise only the controls published in the active sidebar.
      local side = root.ssk_inner.ssk_tabs.content_sankey.ssk_chart.ssk_body.ssk_sidebar
      assert(visible(side), "The published Full Sankey sidebar must be visible")
      if not state.card_target then
        local function material_bar(element, key)
          local tags = element.tags
          return tags.ssk_sk == "overview_jump" and (not key or tags.key == key) and valid_material(tags.key)
        end
        local target = find(side, function(e) return material_bar(e, state.focus) end)
          or assert(find(side, material_bar), "The factory must have a material bar to pin")
        assert(visible(target), "The material bar must belong to the visible overview")
        state.card_target = target.tags.key
        assert(UI.on_click{element=target, player_index=player.index})
        return
      end
      local key = state.card_target
      local panel = assert(side.ssk_selected_material)
      assert(visible(panel) and panel.tags.key == key and panel.ssk_selected_scroll,
        "The published sidebar did not pin the selected material")
      local card = panel.ssk_selected_scroll.ssk_rate_card_body
      assert(panel.tags.key == key and card.ssk_card_rates_plot and card.ssk_card_net_plot,
        "The pinned material must have both plots from recorded factory history")
      if Config.mining_cards then
        local used = assert(card.ssk_rate_card_used_by, "The factory card needs a consuming recipe")
        local recipe = used.children[math.min(15,#used.children)]
        assert(helpers.table_to_json({recipe.caption}):find(" → ",1,true), "The recipe column must show the full flow")
        panel.ssk_selected_scroll.scroll_to_element(recipe,"in-view")
      end
      state.rate_card = {key=key, screenshot="sankey-rate-card.png"}
      if RibbonCheck then
        local paths = overview_paths(root.ssk_inner.ssk_tabs.content_sankey.ssk_chart)
        state.rate_card.overview_witness = RibbonCheck.overview_witness(paths, {Palette.OVERVIEW_DIM})
      end
      state.next_tick = game.tick + 20
      return
    end
    if state.rate_card then
      game.take_screenshot{player=player,path="modded-gui/" .. state.rate_card.screenshot,
        resolution=RESOLUTION,show_gui=true,force_render=true}
    end
    local actual_mods = {}
    for name, version in pairs(script.active_mods) do actual_mods[name] = version end
    local result = { cases=state.cases, coverage=state.coverage, saved_coverage=state.saved_coverage, warm_ticks=state.warm_ticks,
      focus=state.focus, surface=state.surface, surface_index=state.surface_index,
      actual_mods=actual_mods, display_scale=player.display_scale, display_resolution=player.display_resolution,
      resolution=RESOLUTION, engine_mouse_input=false, rate_source="actual Sampler.rates; no fixture override",
      focus_rates_at_warmup=state.focus_rates_at_warmup, suppressed_screen_roots=state.suppressed_screen_roots,
      speed_changes={ original=state.previous_speed, warmup=Config.warm_speed or 64, capture=1 }, failures=state.failures }
    result.forced_unpause=true
    result.controller_at_start=state.controller_at_start
    result.warmed_save=state.warmed_save
    result.draw_checkpoint=state.draw_checkpoint
    result.viewport=state.viewport
    result.rate_card=state.rate_card
    result.mining_cards=state.mining_cards
    result.mining_charts=state.mining_charts
    result.mining_probe=state.mining_probe
    result.hidden_toolbar=state.hidden_toolbar
    result.inspect_surfaces, result.inspect_rates = state.inspect_surfaces, state.inspect_rates
    write(player, "results", result)
    state.done = true
    assert(#state.failures == 0, "Reporter native GUI checks failed; see modded-gui/results.json")
    log("MODDED GUI NATIVE PASS " .. helpers.table_to_json({ cases=#state.cases, coverage=state.coverage,
      surface=state.surface, focus=state.focus, scale=player.display_scale }))
    return
  end
  if state.phase == "open" then
    state.draw_ticks, state.drawing_screenshot = nil, nil
    open_case(UI, player, state, case)
    state.phase, state.next_tick = "capture", game.tick + 20
    return
  end
  hide_other_screen_roots(player, state)
  local root = assert(player.gui.screen.ssk_main, "Production Flow closed before native capture")
  root.bring_to_front()
  local tab = root.ssk_inner.ssk_tabs["content_" .. case.tab]
  local chart = tab.ssk_chart
  local canvas = assert(chart and SK.scroll_pane(chart).ssk_canvas
    or find(tab, function(e) return e.name == "ssk_canvas" end), "Native chart canvas is missing")
  if chart then
    local fold = assert(find(chart.ssk_bar, function(e) return e.name == "ssk_sidebar_toggle" end))
    assert(fold.toggled == not case.folded, "Unexpected sidebar fold state")
    local details = find(chart, function(e) return e.name == "ssk_selected_material" end)
    assert((details ~= nil) == not case.folded, "Unexpected details pane visibility")
  end
  local profiler=helpers.create_profiler()
  local result = Check.inspect(canvas, player.display_scale)
  profiler.stop()
  local mining_nodes = {}
  local function count_mining(element)
    local tags = element.tags
    if tags and tags.mining_node and tags.part == "bar" then mining_nodes[tags.mining_node] = true end
    for _, child in ipairs(element.children) do count_mining(child) end
  end
  count_mining(canvas)
  result.mining_nodes = 0
  for _ in pairs(mining_nodes) do result.mining_nodes = result.mining_nodes + 1 end
  if case.inspect then
    result.mining_expected = state.inspect_mined[case.inspect]
    result.selected_mining_node = mining_nodes["mining/" .. case.inspect] == true
  end
  if case.tab == "sankey" and not Config.viewport and result.mining_nodes == 0
    or result.mining_expected and not result.selected_mining_node then
    state.failures[#state.failures + 1] = { name=case.name, error="Expected a visible mining source bar" }
  end
  result.draw_ticks, result.drawing_screenshot = state.draw_ticks, state.drawing_screenshot
  if Config.draw_profile and case.tab == "sankey" and result.bars >= 40 then
    assert(result.draw_ticks and result.draw_ticks > 1, "Large Full Sankey was drawn synchronously")
    assert(not chart.ssk_chart_drawing and chart.ssk_body.visible, "Completed chart is still hidden")
  end
  result.inspect_profile=tostring(profiler)
  result.open_profile=state.open_profile
  local function check_geometry(sample)
    if not Config.viewport then return Check.assert_clear(sample, case.tab ~= "sankey") end
    -- The save's current surface can have a single isolated node or a chart
    -- zoom below the icon threshold. Check every target that is actually drawn.
    assert(sample.oversized_wrappers==0 and #sample.obstructions==0,"Chart interaction geometry is obstructed")
    assert(sample.ribbons==sample.hover_enabled,"Ribbon hover/leave events are not enabled")
    assert(#sample.label_alignment_errors==0,"Material label is displaced from its icon")
  end
  local ok, error_message = pcall(check_geometry, result)
  result.name, result.tab, result.renderer, result.passed = case.name, case.tab, case.renderer, ok
  result.tick, result.focus, result.surface = game.tick, case.inspect or state.focus,
    case.inspect and state.inspect_surfaces[case.inspect] or state.surface
  result.coverage, result.engine_mouse_input = Sampler.coverage(state.surface_index, PERIOD), false
  result.display_scale, result.display_resolution = player.display_scale, player.display_resolution
  result.controller_type,result.render_mode=player.controller_type,player.render_mode
  local camera=find(canvas,function(e)return e.type=="camera" end)
  result.actual_renderer=camera and "poly" or "sprites"
  if camera then
    result.camera={surface_index=camera.surface_index,position=camera.position,zoom=camera.zoom,
      width=camera.style.minimal_width,height=camera.style.minimal_height,
      witness_layout_position={x=100,y=60},witness_spacing={x=512,y=384}}
    local objects=storage.canvas and storage.canvas[player.index] and storage.canvas[player.index].objs or {}
    local valid=0
    for _,object in ipairs(objects) do if object.valid then valid=valid+1 end end
    result.render_objects={count=#objects,valid=valid}
    assert(valid>0 and valid==#objects,'Polygon chart lost its native rendering objects')
    local surface=game.get_surface(Canvas.SURFACE)
    if surface then
      result.canvas_surface={index=surface.index,hidden=player.force.get_surface_hidden(surface),chunks={}}
      local p,w,h=camera.position,camera.style.minimal_width,camera.style.minimal_height
      for x=math.floor((p.x-w/64)/32),math.floor((p.x+w/64)/32) do
        for y=math.floor((p.y-h/64)/32),math.floor((p.y+h/64)/32) do
          local chunk={x=x,y=y}
          result.canvas_surface.chunks[#result.canvas_surface.chunks+1]={x=x,y=y,
            generated=surface.is_chunk_generated(chunk),charted=player.force.is_chunk_charted(surface,chunk)}
        end
      end
    end
  end
  if not ok then
    result.error = tostring(error_message)
    state.failures[#state.failures + 1] = { name=case.name, error=result.error }
  end
  game.take_screenshot { player=player, path="modded-gui/" .. case.name .. ".png",
    resolution=RESOLUTION, show_gui=true, force_render=true }
  log("MODDED GUI CASE " .. helpers.table_to_json({ name=case.name, passed=ok, icons=result.icons,
    obstructions=#result.obstructions, coverage=result.coverage }))
  if case.inspect and case.tab == "balance" then
    local parent = assert(find(tab, function(e) return e.name == "ssk_balance_flow_panel" end))
    local pane = SK.scroll_pane(parent)
    local render = storage.sk_render[player.index .. ":focus"]
    result.inspector_geometry = inspector_geometry(canvas, case.inspect, render.paths)
    local chart_height = pane.style.minimal_height
    assert(chart_height == parent.style.minimal_height - parent.ssk_bar.style.minimal_height,
      "Inspector chart does not fill the space beneath the toolbar")
    assert(#result.inspector_geometry.overlaps == 0, "Inspector bars overlap")
    assert((result.inspector_geometry.minimum_port_gap or 0) >= 0, "Incoming Inspector ports overlap")
    result.expanded_inputs = case.expanded_inputs or nil
    local buckets = {}
    inspector_folds(canvas, buckets, {})
    assert(not case.expanded_inputs or #buckets > 0, "Expanded Inspector fixture must fold a connection bucket")
    result.inspector_overflow = {buckets=buckets, member_rows={}, chart_height=chart_height,
      chart_width=parent.style.minimal_width, canvas_width=canvas.style.minimal_width,
      canvas_height=canvas.style.minimal_height}
    if #buckets > 0 then
      state.inspector_case = result
      state.phase, state.next_tick = "inspector-overflow-open", game.tick + 15
      return
    end
  end
  write(player, case.name, result)
  state.cases[#state.cases + 1] = result
  if Config.draw_profile and case.tab == "sankey" and not case.folded and result.bars >= 40 then
    state.refresh_case = result
  end
  if camera then
    state.witness_camera=camera
    state.phase,state.next_tick='camera-witness-prepare',game.tick+15
  elseif state.refresh_case then
    state.phase, state.next_tick = "refresh-open", game.tick + 15
  else
    state.step, state.phase, state.next_tick = state.step + 1, "open", game.tick + 30
  end
end

return T
