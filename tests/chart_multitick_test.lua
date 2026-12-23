local function fixture(prefix, outputs, rate)
  local model = { seconds = 60, edges = {}, residuals = {}, used = {}, rates = { recipes = {} } }
  local function edge(from, to, value, reversing)
    model.edges[#model.edges + 1] = { from = from, to = to, rate = value, reversing = reversing }
  end
  for output = 1, outputs do
    local recipe = "recipe/" .. prefix .. "-make-" .. output
    for input = 1, 4 do
      edge("item/" .. prefix .. "-input-" .. input, recipe, rate * input)
    end
    edge(recipe, "item/" .. prefix .. "-output-" .. output, rate * 4)
  end
  local recycle = "recipe/" .. prefix .. "-recycle"
  edge("item/" .. prefix .. "-output-1", recycle, rate, true)
  edge(recycle, "item/" .. prefix .. "-input-1", rate / 2, true)
  return model
end

local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end

local function is_visible(element)
  if not element then return false end
  repeat
    if not element.valid or element.visible == false then return false end
    element = element.parent
  until not element
  return true
end

local function gui_snapshot(element)
  local children = {}
  for i, child in ipairs(element.children) do children[i] = gui_snapshot(child) end
  return {
    type = element.type, name = element.name, sprite = element.sprite, style = element.style,
    tooltip = element.tooltip, caption = element.caption, tags = element.tags,
    visible = element.visible ~= false, ignored = element.ignored_by_interaction,
    hover = element.raise_hover_events, children = children,
  }
end

local function assert_same(actual, expected, path)
  if type(expected) == "table" then
    assert(type(actual) == "table", "Missing " .. path)
    for key, value in pairs(expected) do
      assert_same(actual[key], value, path .. "." .. tostring(key))
    end
    for key in pairs(actual) do assert(expected[key] ~= nil, "Unexpected field in " .. path .. "." .. tostring(key)) end
  else
    assert(actual == expected, path .. " differs: " .. tostring(actual) .. " vs " .. tostring(expected))
  end
end

return function(handlers, new_root)
  local UI = TREQ("scripts.ui")
  local SK = TREQ("scripts.sankey_ui")
  local Model = TREQ("scripts.model")
  local Geometry = TREQ("scripts.ribbon_geometry")
  local Canvas = TREQ("scripts.canvas")
  local View = TREQ("scripts.view")
  local player = game.players[1]
  local second = {
    index = 2, valid = true, connected = true, print = player.print,
    force = player.force, surface = player.surface,
    mod_settings = {}, gui = { screen = new_root(), top = new_root(), left = new_root() },
    display_resolution = player.display_resolution, display_scale = player.display_scale,
  }
  local ribbon_setting, map_setting = "ssk-detailed-sankey-ribbons", "ssk-live-sankey-overview"
  local startup = settings.startup["ssk-chart-renderer"]
  local old_build, old_route, old_fill = Model.build, Geometry.route, SK.fill
  local old_focus_layout, old_lane_layout = View.layout_focus, View.layout
  local layout_focus, layout_lanes, layout_observation = old_focus_layout, old_lane_layout, nil
  local old_get_player, old_roster, old_tick = game.get_player, game.connected_players, game.tick
  local old_second, old_second_state = game.players[second.index], storage.ui[second.index]
  local old_ribbons, old_map = player.mod_settings[ribbon_setting], player.mod_settings[map_setting]
  local old_renderer, old_state = startup.value, storage.ui[player.index]
  local old_connected, old_valid = player.connected, player.valid
  local model, model_reads, routes = fixture("draw-batch", 44, 1), 0, 0
  local window_size = { width = 1600, height = 860 }
  for key, setting in pairs(player.mod_settings) do second.mod_settings[key] = setting end
  player.mod_settings[ribbon_setting], second.mod_settings[ribbon_setting] = { value = true }, { value = true }
  player.mod_settings[map_setting], second.mod_settings[map_setting] = { value = true }, { value = true }
  player.valid, player.connected = true, true
  game.players[second.index] = second
  game.get_player = function(index) return game.players[index] end
  game.connected_players = { player, second }
  Model.build = function()
    model_reads = model_reads + 1
    return model
  end
  Geometry.route = function(...)
    routes = routes + 1
    return old_route(...)
  end
  local function observe_layout(workspace, step, ...)
    local before = workspace and (workspace.progress or 0)
    local finished = step(...)
    if layout_observation then
      local observation = layout_observation
      observation.calls = observation.calls + 1
      if workspace then
        observation.workspace = workspace
        observation.finished = finished
        assert(workspace.progress >= before and workspace.progress <= 1, "Layout progress must move forward")
        if workspace.progress > before then observation.progress_ticks[game.tick] = true end
      end
    end
    return finished
  end
  View.layout_focus = function(layout, state, w, h, wide, workspace)
    if not wide then return layout_focus(layout, state, w, h, wide, workspace) end
    return observe_layout(workspace, layout_focus, layout, state, w, h, wide, workspace)
  end
  View.layout = function(layout, state, w, h, workspace)
    return observe_layout(workspace, layout_lanes, layout, state, w, h, workspace)
  end

  local function open(p, prefix, layout)
    local state = {
      tab_id = "sankey", view = "detail", lines = "metro", layout = layout or "clean",
      preset = "all", live = true, show_labels = true, split_raw = false, period = 60,
      readability_defaults = true, plain_names_default = true, period_default_10m = true,
      sel = "item/" .. prefix .. "-output-1", center_pending = true,
    }
    storage.ui[p.index] = state
    UI.open(p, window_size)
    return state
  end

  local function panel(p)
    return p.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_sankey.ssk_chart
  end
  local function plot(p)
    return SK.scroll_pane(panel(p)).ssk_canvas
  end
  local function overview(p)
    local body = panel(p).ssk_body
    local side = body and body.ssk_sidebar
    local map = side and side.ssk_overview
    return map and map.ssk_overview_map
  end
  local function details(p)
    local chart = panel(p)
    local side = chart.ssk_body.ssk_sidebar or chart
    return assert(side.ssk_selected_material).ssk_selected_scroll
  end
  local function objects(p)
    return storage.canvas[p.index] and storage.canvas[p.index].objs or {}
  end
  local function snapshot(p)
    local render = storage.sk_render[p.index]
    local shapes = {}
    for i, object in ipairs(objects(p)) do
      assert(object.valid)
      local args = {}
      for key, value in pairs(object.a) do
        if key ~= "surface" then args[key] = value end
      end
      shapes[i] = { kind = object.k, args = args, color = object.color }
    end
    return {
      plot = gui_snapshot(plot(p)), map = gui_snapshot(assert(overview(p))),
      paths = render.paths, selected = render.selected, viewport = render.viewport, shapes = shapes,
    }
  end
  local function work(p)
    local map = overview(p)
    return #plot(p).children + #objects(p) + (map and #map.ssk_overview_paths.children or 0)
  end
  local function draw_progress(p)
    local progress = panel(p).ssk_chart_drawing
    return progress and progress.ssk_draw_bar.value or 1
  end
  local function tick(step)
    game.tick = game.tick + 1
    if step then step(game.tick) else handlers.on_tick{ tick = game.tick } end
  end
  local function assert_serializable(value, seen, path)
    local kind = type(value)
    assert(kind == "number" or kind == "string" or kind == "boolean" or kind == "table",
      "Pending chart retained an unsavable " .. kind .. " at " .. path)
    if kind ~= "table" or seen[value] then return end
    -- The mock engine represents persisted LuaObjects with tables containing methods.
    if getmetatable(value) == getmetatable(player.gui.screen) or
      value == player or value == second or value == player.surface or
      value == game.get_surface(Canvas.SURFACE) or (value.k and value.a and value.destroy) then return end
    seen[value] = true
    for key, field in pairs(value) do
      assert_serializable(key, seen, path .. " (key)")
      assert_serializable(field, seen, path .. "." .. tostring(key))
    end
  end
  local function drain(p, step, while_pending)
    local route_ticks, paint_ticks = 0, 0
    local indicator = panel(p).ssk_chart_drawing
    local progress = indicator and indicator.ssk_draw_bar
    for _ = 1, 600 do
      local old_work, old_routes, old_progress = work(p), routes, progress and progress.value
      tick(step)
      local route_count = routes - old_routes
      assert(route_count <= 24, "A tick painted too many forward paths: " .. route_count)
      if route_count > 0 then route_ticks = route_ticks + 1 end
      if work(p) > old_work then paint_ticks = paint_ticks + 1 end
      if not SK.draw_pending(p.index) then
        assert(not is_visible(panel(p).ssk_chart_drawing), "Completion must remove drawing progress")
        return route_ticks, paint_ticks
      end
      if progress then
        assert(progress.valid and progress.value >= old_progress and progress.value <= 1,
          "Displayed paint progress must stay valid and move forward")
      end
      if while_pending then while_pending() end
    end
    error("Large Full Sankey did not finish painting (progress " .. tostring(progress and progress.value) .. ")")
  end
  local function check_background_refresh(p, renderer)
    local previous_plot, previous_map, previous_objects = plot(p), overview(p), {}
    local previous_child = assert(previous_plot.children[1])
    local pane = SK.scroll_pane(panel(p))
    local details_pane = details(p)
    local previous_card = details_pane.ssk_rate_card_body
    for i, object in ipairs(objects(p)) do previous_objects[i] = object end
    assert((renderer == "camera") == (#previous_objects > 0))
    local function check_retained()
      assert(plot(p) == previous_plot and is_visible(previous_child) and overview(p) == previous_map
        and (not previous_map or is_visible(previous_map)),
        "An unfinished refresh changed the visible chart or its overview")
      assert(details(p) == details_pane and details_pane.ssk_rate_card_body == previous_card and is_visible(previous_card),
        "An unfinished refresh must keep the published details visible and scrollable")
      assert(not is_visible(panel(p).ssk_chart_drawing), "A background chart must not show drawing progress")
      for _, object in ipairs(previous_objects) do
        assert(object.valid and object.visible ~= false, "A background chart hid the displayed camera object")
      end
    end

    model = fixture("draw-changed", 44, 2)
    UI.refresh(p, true)
    assert(SK.draw_pending(p.index), "Changed automatic refresh should queue a new paint")
    check_retained()
    local target = assert(find(previous_plot, function(e) return e.tags.ssk_sk == "node" end))
    assert(UI.on_hover({element=target, player_index=p.index}, true))
    assert(storage.sk_hover[p.index] == target, "The published chart must still accept hover while refreshing")
    assert(UI.on_hover({element=target, player_index=p.index}, false))
    assert(SK.pan_to(p, panel(p), storage.ui[p.index], 8, 8), "A background draw must not block panning")
    local prior_routes = routes
    local next_card
    for _ = 1, 300 do
      tick()
      check_retained()
      next_card = details_pane.ssk_next_rate_card_body
      if next_card then break end
    end
    assert(SK.draw_pending(p.index) and routes > prior_routes and next_card and not is_visible(next_card),
      "Cancellation fixture must interrupt real painting inside the retained details pane")
    local reads = model_reads
    UI.refresh(p, true)
    assert(model_reads == reads, "Automatic refresh restarted layout while a chart was painting")
    SK.cancel_draw(p.index)
    assert(not SK.draw_pending(p.index))
    check_retained()
    assert(not details_pane.ssk_next_rate_card_body and not is_visible(next_card))
    tick()
    check_retained()

    model = fixture("draw-replacement", 44, 3)
    UI.refresh(p)
    assert(SK.draw_pending(p.index))
    check_retained()
    local replacement_ticks = drain(p, nil, check_retained)
    assert(replacement_ticks > 1 and SK.scroll_pane(panel(p)) == pane, "Refreshing should keep the pane and stream new paint")
    assert(plot(p) ~= previous_plot and is_visible(plot(p)) and not is_visible(previous_plot) and not is_visible(previous_map),
      "Publishing must exchange the old and new chart together")
    assert(details(p) == details_pane and is_visible(details_pane.ssk_rate_card_body)
      and details_pane.ssk_rate_card_body ~= previous_card and not is_visible(previous_card),
      "Publishing must replace the details content inside the same pane")
    assert(not details_pane.last_scroll_target, "Refreshing details must not issue a scroll command")
    assert(find(plot(p), function(e) return e.tags.key == "item/draw-replacement-output-1" end))
    assert(not find(plot(p), function(e) return e.tags.key == "item/draw-changed-output-1" end),
      "The canceled chart attached a stale node")
    local function retired()
      if previous_plot.valid or previous_card.valid or next_card.valid then return false end
      for _, object in ipairs(previous_objects) do if object.valid then return false end end
      return true
    end
    for _ = 1, 300 do
      if retired() then break end
      tick()
    end
    assert(retired(), "Retirement must eventually release the old plot and camera objects")
    game.tick = game.tick + 300
    local current_card = details_pane.ssk_rate_card_body
    model = fixture("draw-replacement", 44, 4)
    UI.refresh(p, true)
    assert(SK.draw_pending(p.index), "Changing rates must queue an automatic replacement")
    drain(p, nil, function()
      assert(details(p) == details_pane and details_pane.ssk_rate_card_body == current_card and is_visible(current_card))
    end)
    assert(details(p) == details_pane and details_pane.ssk_rate_card_body ~= current_card and not is_visible(current_card),
      "Automatic publication must replace the content inside the existing pane")
  end

  local variants = {
    { renderer = "gui", layout = "clean" }, { renderer = "camera", layout = "clean" },
    { renderer = "gui", layout = "lanes" }, { renderer = "camera", layout = "lanes" },
  }
  for _, variant in ipairs(variants) do
    local renderer, layout = variant.renderer, variant.layout
    startup.value = renderer
    model = fixture("draw-batch", 44, 1)
    -- Exercise the same window/layout in the synchronous renderer entry point.
    SK.fill = function(p, chart, state, w, h, full, automatic, source, refresh_graph, balance_left)
      return old_fill(p, chart, state, w, h, full, automatic, source, refresh_graph, balance_left)
    end
    local expected_state = open(player, "draw-batch", layout)
    assert(not SK.draw_pending(player.index))
    local expected = snapshot(player)
    assert(#expected.paths >= 176 and (renderer == "camera") == (#expected.shapes > 0))
    assert(expected.selected == "item/draw-batch-output-1")
    assert(find(plot(player), function(e) return e.tags.ssk_loop_return end), "Fixture must paint a return")
    assert(#expected.map.children > 0 and #overview(player).ssk_overview_paths.children > 0,
      "Fixture must paint overview bands")
    SK.fill = old_fill

    local before_open = routes
    local observation = { calls = 0, progress_ticks = {} }
    layout_observation = observation
    local state = open(player, "draw-batch", layout)
    assert(SK.draw_pending(player.index) and routes - before_open <= 24,
      "A large Full Sankey must defer its forward ribbon work")
    assert(observation.calls == 0, "Opening Full Sankey must defer the geometry pass")
    assert(panel(player).ssk_body.visible == false, "A partially painted chart must stay hidden")
    assert_serializable(assert(storage.sk_draws), {}, "sk_draws")
    local initial_work = work(player)
    SK.step_draws(game.tick)
    assert(work(player) == initial_work and observation.calls == 0, "Do not spend a slice on the request tick")
    tick()
    assert(observation.workspace and not observation.finished and observation.progress_ticks[game.tick],
      "A large " .. layout .. " layout must start and remain in progress after one layout tick")
    assert(work(player) == initial_work and routes == before_open,
      "Layout progress must precede actual chart painting")
    assert(not next(state.auto_rank or {}), "An incomplete layout must not publish ranks")
    assert_serializable(observation.workspace, {}, "layout workspace")

    -- A reload can resume the saved job using a fresh set of module locals.
    local saved_require = require
    require = TREQ
    local reloaded = dofile("scripts/sankey_ui.lua")
    local reloaded_view = dofile("scripts/view.lua")
    require = saved_require
    layout_focus, layout_lanes = reloaded_view.layout_focus, reloaded_view.layout
    tick(reloaded.step_draws)
    assert(reloaded.draw_pending(player.index), "Reloaded scheduler lost the unfinished chart")
    local pending = storage.sk_draws.jobs[player.index]
    local reads_before_join = model_reads
    handlers.on_player_joined_game{player_index=player.index}
    assert(SK.draw_pending(player.index) and storage.sk_draws.jobs[player.index] == pending
        and model_reads == reads_before_join, "Joining the saved game must resume the existing draw")
    assert_serializable(assert(storage.sk_draws), {}, "sk_draws during paint")
    local route_ticks, paint_ticks = drain(player)
    layout_focus, layout_lanes, layout_observation = old_focus_layout, old_lane_layout, nil
    local layout_ticks = 0
    for _ in pairs(observation.progress_ticks) do layout_ticks = layout_ticks + 1 end
    assert(observation.finished and layout_ticks > 1, layout .. " geometry must advance across distinct ticks")
    assert(next(expected_state.auto_rank), "Synchronous fixture must produce ranks")
    assert_same(state.auto_rank, expected_state.auto_rank, layout .. " layout ranks")
    assert(route_ticks > 2 and paint_ticks > 2, "Paint real paths and native objects across several ticks")
    assert(panel(player).ssk_body.visible ~= false, "Finished chart must become visible")
    assert_same(snapshot(player), expected, renderer .. " " .. layout)
    assert_serializable(assert(storage.sk_render[player.index]), {}, "sk_render")
    local inspector = assert(find(panel(player), function(e) return e.name == "ssk_selected_material" end))
    assert(inspector.tags.key == state.sel and inspector.ssk_selected_scroll.ssk_rate_card_body,
      "Completed chart must show the selected material's rate card")

    local node = assert(find(plot(player), function(e) return e.tags.ssk_sk == "node" and e.tags.key == state.sel end))
    local ribbon = assert(find(plot(player), function(e) return e.tags.ssk_sk == "ribbon" end))
    assert(node.raise_hover_events and ribbon.raise_hover_events and type(ribbon.tooltip) == "table")
    assert(UI.on_hover({ element = node, player_index = player.index }, true))
    assert(storage.sk_hover[player.index] == node, "Completed chart must expose node hover")
    UI.refresh(player, true)
    assert(node.valid and not SK.draw_pending(player.index), "Auto refresh must keep hovered nodes")
    assert(UI.on_hover({ element = node, player_index = player.index }, false))
    -- Advance past the post-draw hold for expensive charts before testing fingerprints.
    game.tick = game.tick + 300
    local before_auto, before_model = routes, model_reads
    local selected_scroll = details(player)
    UI.refresh(player, true)
    assert(model_reads > before_model and node.valid and routes == before_auto and not SK.draw_pending(player.index),
      "Unchanged automatic refresh must keep the completed chart and its hit targets")
    assert(details(player) == selected_scroll and not selected_scroll.last_scroll_target,
      "A history-only update must retain the selected details pane without scrolling it")
    if layout == "clean" then check_background_refresh(player, renderer) end
  end

  do
    local compact = player.mod_settings["ssk-allow-small-window"]
    local wide = window_size
    player.mod_settings["ssk-allow-small-window"] = {value = true}
    window_size = {width = 620, height = 860}
    model = fixture("draw-batch", 44, 1)
    local state = open(player, "draw-batch")
    drain(player)
    assert(not overview(player) and panel(player).ssk_selected_material, "Fixture must use the narrow drawer")
    game.tick = game.tick + 300
    check_background_refresh(player, startup.value)
    local previous = details(player)
    state.sel = "item/draw-replacement-output-1"
    UI.refresh(player)
    drain(player)
    assert(not is_visible(previous) and details(player) ~= previous and panel(player).ssk_selected_material.tags.key == state.sel,
      "Changing selection must replace the old drawer's scroll pane")
    window_size = wide
    player.mod_settings["ssk-allow-small-window"] = compact
  end

  model = fixture("draw-replacement", 47, 3)
  UI.refresh(player)
  assert(SK.draw_pending(player.index))
  local interrupted = { calls = 0, progress_ticks = {} }
  layout_observation = interrupted
  tick()
  assert(interrupted.workspace and not interrupted.finished, "Tab change fixture must interrupt an incomplete layout")
  local layout_calls = interrupted.calls
  local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
  local focus = SK.focus_state(storage.ui[player.index])
  focus.focus = "item/draw-replacement-output-1"
  for i, id in ipairs(tabs.tags.ssk_tab_ids) do
    if id == "focus" then
      tabs.selected_tab_index = i
      break
    end
  end
  assert(UI.on_tab_changed{ element = tabs, player_index = player.index })
  assert(not SK.draw_pending(player.index), "Leaving Full Sankey must cancel its incomplete paint")
  assert(find(tabs.content_focus, function(e) return e.tags.ssk_sk == "node" end),
    "Focus must finish in its initiating event")
  tick()
  assert(interrupted.calls == layout_calls, "A canceled geometry pass must never resume")
  layout_observation = nil

  startup.value = "gui"
  open(player, "draw-replacement")
  local original_scale = player.display_scale
  local before_resize = storage.sk_draws.jobs[player.index]
  player.display_scale = original_scale * 1.25
  handlers.on_player_joined_game{player_index=player.index}
  assert(SK.draw_pending(player.index) and storage.sk_draws.jobs[player.index] ~= before_resize,
    "Joining on a different display scale must replace the saved draw")
  player.display_scale = original_scale
  open(player, "draw-replacement")
  open(second, "draw-replacement")
  assert(SK.draw_pending(player.index) and SK.draw_pending(second.index))
  local first_ticks, second_ticks = 0, 0
  for _ = 1, 300 do
    local first_before, second_before = work(player), work(second)
    local first_progress, second_progress = draw_progress(player), draw_progress(second)
    tick()
    local first_after, second_after = work(player), work(second)
    local first_progress_after, second_progress_after = draw_progress(player), draw_progress(second)
    local first_advanced, second_advanced = first_after > first_before, second_after > second_before
    assert(not ((first_advanced or first_progress_after > first_progress) and
      (second_advanced or second_progress_after > second_progress)), "A single tick must share one chart slice across players")
    SK.step_draws(game.tick)
    assert(work(player) == first_after and work(second) == second_after and
      draw_progress(player) == first_progress_after and draw_progress(second) == second_progress_after,
      "Repeated processing must spend one slice per tick")
    if first_advanced then first_ticks = first_ticks + 1 end
    if second_advanced then second_ticks = second_ticks + 1 end
    if first_ticks > 0 and second_ticks > 0 then break end
  end
  assert(first_ticks > 0 and second_ticks > 0, "Both pending players must get turns")
  UI.close(player)
  assert(not SK.draw_pending(player.index) and SK.draw_pending(second.index),
    "Closing one window must cancel only that player's work")
  second.connected = false
  game.connected_players = { player }
  handlers.on_player_left_game{ player_index = second.index }
  assert(not SK.draw_pending(second.index), "Disconnected players must release pending paint")

  local size_setting = "ssk-bypass-sankey-size-limit"
  local previous_limit = settings.global[size_setting]
  player.mod_settings[ribbon_setting] = { value = false }
  model = fixture("draw-oversized", 78, 1)
  for _, bypass in ipairs({ false, true }) do
    settings.global[size_setting] = { value = bypass }
    local state = open(player, "draw-oversized")
    assert(state.oversized and SK.draw_pending(player.index))
    drain(player)
    local paths = #storage.sk_render[player.index].paths
    assert((paths > 300) == bypass, "Staged drawing must retain the chart-size cap and its manual bypass")
    local before = model_reads
    UI.refresh(player, true)
    assert(model_reads == before and not SK.draw_pending(player.index), "Oversized charts stay manual")
  end
  settings.global[size_setting] = previous_limit

  do
    local RecipeDetails = TREQ("scripts.recipe_details")
    local original_recipe, original_machines = RecipeDetails.recipe, storage.machines
    local prefix, recipe_count = "draw-census-recipe-", 24
    local recipes = storage.graph.recipes
    local template = assert(recipes["advanced-oil-processing"])
    local census, tooltip_ticks = 0, {}
    local machines = setmetatable({}, { __pairs = function(records)
      census = census + 1
      return next, records, nil
    end })
    local recipe_model = fixture("draw-census", 16, 1)
    recipe_model.capacity = {}
    for i = 1, recipe_count do
      local name = prefix .. i
      local key = "recipe/" .. name
      recipes[name] = template
      recipe_model.rates.recipes[name] = { cps = 1, normal_cps = 1 }
      for _, edge in ipairs({
        { from = "item/draw-census-input-1", to = key, rate = 2 },
        { from = key, to = "item/draw-census-output-1", rate = 1 },
        { from = key, to = "item/draw-census-output-2", rate = 1 },
      }) do
        recipe_model.edges[#recipe_model.edges + 1] = edge
      end
      machines[i] = { r = name, s = player.surface.index, spd = 0.75, n = "draw-census-before", q = "normal",
        e = { valid = true, force = player.force } }
    end
    local function check_machine_tooltips(machine_name)
      for i = 1, recipe_count do
        local key = "recipe/" .. prefix .. i
        local bar = assert(find(plot(player), function(e) return e.tags.key == key and e.tags.part == "bar" end),
          "Missing staged " .. key)
        assert(LOC(bar.tooltip):find("[entity=" .. machine_name .. "]", 1, true),
          key .. " must show the machine census from the request tick")
      end
    end

    -- Open the window before counting registry reads, since it also populates the surface picker.
    model = fixture("draw-census", 1, 1)
    open(player, "draw-census")
    model, storage.machines = recipe_model, machines
    RecipeDetails.recipe = function(context, name, fmt)
      if name:sub(1, #prefix) == prefix then tooltip_ticks[game.tick] = true end
      return original_recipe(context, name, fmt)
    end
    game.tick = game.tick + 1
    UI.refresh(player)
    assert(SK.draw_pending(player.index), "Machine-census fixture must queue a staged chart")
    assert(census == 1, "Enqueue must use the initial fingerprint's machine census, scans: " .. census)
    for _, rec in ipairs(machines) do rec.n = "draw-census-after" end
    -- The fixture supplies sampler records without live machines, so step only the chart scheduler.
    drain(player, UI.step_chart_draws)
    local slices = 0
    for _ in pairs(tooltip_ticks) do slices = slices + 1 end
    assert(slices > 1, "Fixture must build recipe tooltips on several ticks")
    assert(census == 1, "Painting recipe tooltips must reuse the initial machine census")
    check_machine_tooltips("draw-census-before")

    UI.refresh(player)
    assert(SK.draw_pending(player.index) and census == 2, "A new paint must read changed machines")
    drain(player, UI.step_chart_draws)
    assert(census == 2, "The replacement paint must reuse its own machine census")
    check_machine_tooltips("draw-census-after")
    RecipeDetails.recipe, storage.machines = original_recipe, original_machines
    for i = 1, recipe_count do recipes[prefix .. i] = nil end
  end

  model = fixture("draw-small", 1, 1)
  open(player, "draw-small")
  assert(not SK.draw_pending(player.index) and
    find(plot(player), function(e) return e.tags.key == "item/draw-small-output-1" end),
    "A small Full Sankey must finish in its initiating event")
  UI.close(player)
  UI.close(second)
  UI.on_player_removed(second.index)
  Model.build, Geometry.route = old_build, old_route
  View.layout_focus, View.layout = old_focus_layout, old_lane_layout
  startup.value, storage.ui[player.index] = old_renderer, old_state
  player.connected, player.valid = old_connected, old_valid
  player.mod_settings[ribbon_setting], player.mod_settings[map_setting] = old_ribbons, old_map
  game.players[second.index], storage.ui[second.index] = old_second, old_second_state
  game.get_player, game.connected_players, game.tick = old_get_player, old_roster, old_tick
  print("MULTI-TICK SANKEY PASS: layout and paint budgets, renderer equivalence, saved jobs, refresh and cancellation")
end
