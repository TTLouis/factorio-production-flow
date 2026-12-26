local SK = require("scripts.sankey_ui")
local T = {}
local cases = {"full-item", "full-recipe", "focus-recipe"}
local profiling
if COMPONENTS then
  local function measure(module, key)
    local fn = module[key]
    module[key] = function(...)
      if not profiling then return fn(...) end
      local profile = helpers.create_profiler()
      local values = table.pack(fn(...))
      profile.stop()
      log({"", "SANKEY SELECTION COMPONENT ", key, " ", profile})
      return table.unpack(values, 1, values.n)
    end
  end
  measure(require("scripts.history"), "card_rates")
  measure(require("scripts.history_ui"), "draw_card_rates")
  measure(require("scripts.mining_details"), "sources_and_uses")
  measure(require("scripts.rate_card_ui"), "render_body")
  measure(require("scripts.sampler"), "rates")
end

local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end

local function node_button(canvas, key)
  return find(canvas, function(element)
    local tags = element.tags
    return tags.ssk_sk == "node" and tags.key == key and tags.part == "bar" and not tags.mining_node
  end)
end

local function click(UI, player, element)
  assert(UI.on_click{element=element, player_index=player.index, button=defines.mouse_button_type.left})
end

local function choose_recipe(render, focus)
  local choices = {}
  for key in pairs(render.node_visuals or {}) do
    local name = key:match("^recipe/([^#]+)")
    local recipe = name and storage.graph.recipes[name]
    if recipe and #recipe.ingredients > 0 and #recipe.products > 0 then
      local root = recipe.products[1].key
      for _, part in ipairs(recipe.products) do if part.key == focus then root = focus end end
      choices[#choices + 1] = {key=key, root=root, preferred=root == focus}
    end
  end
  table.sort(choices, function(a, b)
    if a.preferred ~= b.preferred then return a.preferred end
    return a.key < b.key
  end)
  return assert(choices[1], "Expected a visible recipe with ingredients and products")
end

function T.step(UI, player, state, open_case)
  local result = state.selection
  if not result then
    assert(player.display_resolution.width == 1920 and player.display_resolution.height == 1080
      and player.display_scale == 1, "Expected a 1920x1080 client with 100% UI scale")
    player.game_view_settings.show_quickbar = false
    state.selection = {cases={}, display_scale=player.display_scale, resolution=player.display_resolution}
    open_case(UI, player, state, {tab="sankey", renderer="poly"})
    return
  end
  local case = cases[state.step]
  if not case then
    if game.tick < state.next_tick then return end
    helpers.write_file("sankey-selection/results.json", helpers.table_to_json(result), false, player.index)
    state.done = true
    log("SANKEY SELECTION NATIVE PASS")
    return
  end
  if SK.draw_pending(player.index) or game.tick < state.next_tick then return end
  if state.selection_focus_pending then
    state.selection_focus_pending = nil
    state.focus = state.selection_recipe.root
    open_case(UI, player, state, {tab="focus", renderer="poly"})
    state.next_tick = game.tick + 2
    return
  end
  local root = assert(player.gui.screen.ssk_main)
  local us = storage.ui[player.index]
  local focus = case == "focus-recipe"
  local chart_state = focus and SK.focus_state(us) or us
  local chart = assert(find(root, function(e) return e.name == "ssk_chart" and e.parent.name == "content_" .. us.tab_id end))
  local canvas = SK.scroll_pane(chart).ssk_canvas
  local render = storage.sk_render[focus and (player.index .. ":focus") or player.index]
  local phase = state.selection_click
  if not phase then
    if not state.selection_settled then
      state.selection_settled, state.next_tick = true, game.tick + 60
      return
    end
    local key = state.focus
    if case ~= "full-item" then
      local recipe = state.selection_recipe
      if not recipe or not node_button(canvas, recipe.key) then recipe = choose_recipe(render, state.focus) end
      state.selection_recipe = recipe
      key = recipe.key
    end
    local button = assert(node_button(canvas, key), "Could not find chart hit target for " .. key)
    local visual = render.node_visuals[key]
    local bounds, viewport = visual.icon_bounds, render.viewport
    if bounds and viewport then
      SK.pan_to(player, chart, chart_state, bounds[1] - viewport.w * 0.45, bounds[2] - viewport.h * 0.4)
    end
    local witness = canvas.children[1]
    local tick = game.tick
    local profile = helpers.create_profiler()
    profiling = COMPONENTS
    click(UI, player, button)
    profile.stop()
    profiling = nil
    log({"", "SANKEY SELECTION PROFILE ", case, " ", profile})
    phase = {name=case, key=key, tick=tick,
      staged=SK.draw_pending(player.index), started_same_tick=chart_state.sel == key,
      focus_root=chart_state.focus, canvas=canvas, witness=witness}
    state.selection_click = phase
    if not BASELINE then
      assert(chart_state.sel == key and render.selected == key and not phase.staged,
        "Node selection did not publish in place in the click handler")
      if case == "full-item" then
        assert(storage.sk_inspections and storage.sk_inspections[player.index],
          "Click must publish material totals and queue only the sidebar history")
      end
    end
  end
  if not phase.ready_tick and not SK.draw_pending(player.index) then
    local detail = find(chart, function(e) return e.name == "ssk_selected_material" end)
    phase.ready_tick = game.tick
    phase.inspected = detail and detail.tags.key == phase.key or false
    phase.redrawn = not (phase.canvas == canvas and phase.witness and phase.witness.valid)
    if not BASELINE then
      assert(phase.inspected and not phase.redrawn and phase.ready_tick == phase.tick)
      if focus then assert(chart_state.focus == phase.focus_root and chart_state.focus ~= phase.key) end
      if case ~= "full-item" then
        assert(find(detail, function(e) return e.tags.ssk_sk == "recipe_material" end), "Recipe materials missing")
        assert(find(detail, function(e) return e.tags.ssk_ui == "machine_status" end), "Recipe Machines action missing")
      end
    end
    state.next_tick = game.tick + 15
    return
  end
  if not phase.ready_tick then return end
  if not BASELINE and case == "full-item" then
    local inspections = storage.sk_inspections
    if inspections and inspections[player.index] then return end
    assert(find(chart, function(e) return e.name == "ssk_card_net_plot" end), "Material history was not populated")
  end
  game.take_screenshot{player=player, path="sankey-selection/"..case..".png",
    resolution={1920,1080}, show_gui=true, show_entity_info=false}
  phase.elapsed_ticks = phase.ready_tick - phase.tick
  phase.canvas, phase.witness = nil, nil
  result.cases[#result.cases + 1] = phase
  log("SANKEY SELECTION " .. helpers.table_to_json(phase))
  state.selection_click, state.selection_settled = nil, nil
  state.step, state.next_tick = state.step + 1, game.tick + 15
  if case == "full-recipe" then state.selection_focus_pending = true end
end

return T
