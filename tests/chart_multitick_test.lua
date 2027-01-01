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
  local old_zoom, old_limits, old_set_limits = player.zoom, player.zoom_limits, player.set_zoom_limits
  local normal_limits = {closest={zoom=3}, furthest={zoom=0.2}, furthest_game_view=0.5}
  player.zoom, player.zoom_limits = 1, normal_limits
  player.set_zoom_limits = function(_, limits) player.zoom_limits = limits end
  local wheel_in = assert(handlers["ssk-sankey-zoom-in"])
  local wheel_out = assert(handlers["ssk-sankey-zoom-out"])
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

  local function open(p, prefix, layout, chart_zoom)
    local state = {
      tab_id = "sankey", view = "detail", lines = "metro", layout = layout or "clean",
      preset = "all", live = true, show_labels = true, split_raw = false, period = 60,
      readability_defaults = true, plain_names_default = true, period_default_10m = true,
      sel = "item/" .. prefix .. "-output-1", center_pending = true, chart_zoom = chart_zoom,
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
  local function wheel(element, direction, accepted)
    local handler = direction > 0 and wheel_in or wheel_out
    handler{element=element, player_index=player.index}
    if accepted then
      assert(storage.chart_wheel_zoom[player.index].tick == game.tick, "Chart zoom must guard world zoom")
      assert(player.zoom_limits.closest.zoom == 1 and player.zoom_limits.furthest.zoom == 1)
    else
      assert(not storage.chart_wheel_zoom and player.zoom_limits == normal_limits, "Other targets must release world zoom")
    end
  end
  local function check_wheel_targets(container, pane, chart, finish)
    local plus = assert(find(container, function(e) return e.tags.ssk_sk == "zoom_in" end))
    local minus = assert(find(container, function(e) return e.tags.ssk_sk == "zoom_out" end))
    local fit = assert(find(container, function(e) return e.tags.ssk_sk == "zoom_fit" end))
    local caption = assert(plus.parent.ssk_zoom)
    assert_same(caption.tooltip, {"production-flow.sankey-zoom-wheel-tip"}, "Zoom hint")
    local field = chart.view == "focus" and "zoom" or "render_zoom"
    local reads = model_reads
    for _, pair in ipairs({{caption, plus}, {minus, fit}, {pane, pane}}) do
      local previous = chart[field]
      wheel(pair[1] == pane and pane.ssk_canvas or pair[1], 1, true)
      assert(chart[field] > previous, "Wheel up must zoom in")
      if finish then finish() end
      previous = chart[field]
      wheel(pair[2], -1, true)
      assert(chart[field] < previous, "Wheel down must zoom out")
      if finish then finish() end
      assert_same(caption.caption, SK.zoom_caption(chart), "Wheel zoom caption")
    end
    assert(model_reads == reads, "Wheel zoom must use the existing chart model")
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

  for _, renderer in ipairs({ "gui", "camera", "camera-original-tint" }) do
    local camera = renderer ~= "gui"
    startup.value = renderer
    model = fixture("draw-zoom", 44, 1)
    local state = open(player, "draw-zoom")
    drain(player)
    local canvas, pane, map, detail = plot(player), SK.scroll_pane(panel(player)), overview(player), details(player)
    local card, outline = detail.ssk_rate_card_body, map.ssk_viewport_outline
    local dot, band = map.ssk_overview_nodes.children[1], map.ssk_overview_paths.children[1]
    local st = storage.sk_render[player.index]
    local original_paths, ribbons = st.paths, st.ribbons
    local layer = storage.canvas[player.index]
    local original_objects = {table.unpack(objects(player))}
    local selected_visual = assert(st.node_visuals[state.sel])
    local shapes, icon, bar = selected_visual.shapes, selected_visual.icon, selected_visual.sprites[1]
    local ribbon = ribbons[1]
    local original_width = ribbon.elem and ribbon.elem.style.width
    local hover_first = st.hover_targets[1].hits[1].elem
    local function visible_hover_count()
      local count = 0
      for _, target in ipairs(st.hover_targets) do
        for _, hit in ipairs(target.hits) do
          if is_visible(hit.elem) then count = count + 1 end
          assert(hit.elem.parent.visible == hit.reset.visible)
        end
      end
      return count
    end
    local hover_count = visible_hover_count()
    local drawn = 0
    local render_api = {}
    for _, method in ipairs({"draw_rectangle", "draw_polygon"}) do
      local draw = rendering[method]
      render_api[method] = draw
      rendering[method] = function(...)
        drawn = drawn + 1
        return draw(...)
      end
    end
    local observation = { calls = 0, progress_ticks = {} }
    layout_observation = observation
    local model_before, routes_before = model_reads, routes
    local function click_zoom(action, wheel_target)
      local control = assert(find(panel(player), function(e) return e.tags.ssk_sk == action end))
      local caption = control.parent.ssk_zoom
      if wheel_target then
        wheel(wheel_target, action == "zoom_in" and 1 or -1, true)
      else
        assert(UI.on_click{element=control, player_index=player.index})
      end
      local job = storage.sk_draws and storage.sk_draws.jobs[player.index]
      assert_same(caption.caption, SK.zoom_caption(state, job ~= nil), "Zoom caption")
      if job then
        assert(job.zoom_only and job.rescale and job.canvas == canvas and not SK.draw_blocks_input(player.index))
        assert_serializable(job, {}, "pending zoom")
      end
      return job, caption
    end
    local function retained()
      assert(overview(player) == map and map.ssk_viewport_outline == outline and dot.valid and band.valid)
      assert(details(player) == detail and detail.ssk_rate_card_body == card and card.valid)
      assert(plot(player) == canvas and canvas.valid and SK.scroll_pane(panel(player)) == pane)
      assert(st.ribbons == ribbons and st.paths == original_paths and selected_visual.shapes == shapes)
      assert(storage.canvas[player.index] == layer and #objects(player) == #original_objects)
      for i, object in ipairs(original_objects) do assert(object.valid and objects(player)[i] == object) end
      assert(not SK.retiring(player.index), "Retained zoom should not retire layers or widgets in the background")
      assert(drawn == 0, "Retained zoom created LuaRendering objects")
    end
    local function completed(caption)
      assert(st.completed_canvas == canvas and st.display_zoom == state.render_zoom and st.viewport.zoom == state.render_zoom)
      assert_same(caption.caption, SK.zoom_caption(state), "Completed zoom caption")
      if camera then
        local cam, info, zoom = st.camera_elem, st.camera_info, st.display_zoom
        local w, h = math.ceil(info.content_w * zoom), math.ceil(info.content_h * zoom)
        assert(cam.zoom == player.display_scale * zoom and cam.style.width == w and cam.style.height == h)
        assert(cam.position[1] == info.ox + w / zoom / 64 and cam.position[2] == info.oy + h / zoom / 64)
        assert(st.bg_elem.style.width == canvas.style.width and st.bg_elem.style.height == canvas.style.height)
      else
        local q = Geometry.scaled_piece(ribbon.piece, st.display_zoom)
        local w, h = Geometry.sprite_size(q, player.display_scale)
        assert(ribbon.elem.valid and ribbon.elem.style.width == w and ribbon.elem.style.height == h)
        assert(ribbon.elem.style.top_margin == 0 and ribbon.elem.parent.style.height == h)
        assert(ribbon.elem.parent.style.top_margin == q.y and ribbon.reset.style.top_margin == -q.y)
        assert(bar.element.valid)
      end
      retained()
    end
    local job, caption = click_zoom("zoom_in")
    assert(state.render_zoom == 1.1 and job and SK.draw_pending(player.index),
      "A large detailed chart must queue its retained rescale")
    if camera then assert(st.camera_elem.zoom == player.display_scale, "Camera zoom must wait for the rescale to publish") end
    local saved_require = require
    require = TREQ
    local reloaded = dofile("scripts/sankey_ui.lua")
    require = saved_require
    tick(reloaded.step_draws)
    assert(job.work.progress > 0 and plot(player) == canvas, "A fresh module must resume rescaling")
    drain(player, nil, retained)
    completed(caption)
    assert(selected_visual.icon == icon and (camera or ribbon.elem.style.width ~= original_width))

    job, caption = click_zoom("zoom_out")
    if job then drain(player, nil, retained) end
    completed(caption)
    assert(st.display_zoom == 1)

    job, caption = click_zoom("zoom_fit")
    if job then drain(player, nil, retained) end
    completed(caption)
    assert(st.display_zoom < 0.8 and st.viewport.x == 0 and st.viewport.y == 0)
    assert(not icon.valid and not selected_visual.icon and selected_visual.selected_label.valid)
    assert(visible_hover_count() < hover_count and hover_first.valid,
      "Zoomed-out curves should use fewer visible hover targets and keep the existing pool")
    local hit_geometry = dofile("../../tests/development/gui_interaction_checks.lua").inspect(canvas, player.display_scale)
    assert(hit_geometry.oversized_wrappers == 0 and hit_geometry.ribbons == hit_geometry.hover_enabled)

    if camera then
      local zoom = assert(find(panel(player), function(e) return e.tags.ssk_sk == "zoom_in" end))
      SK.on_click({element=zoom, player_index=player.index}, state)
      assert(reloaded.zoom_chart(player, state, caption), "Saved camera geometry must be independently zoomable")
      local superseded = assert(storage.sk_draws.jobs[player.index])
      tick(reloaded.step_draws)
      zoom = assert(find(panel(player), function(e) return e.tags.ssk_sk == "zoom_out" end))
      SK.on_click({element=zoom, player_index=player.index}, state)
      assert(reloaded.zoom_chart(player, state, caption) and storage.sk_draws.jobs[player.index] ~= superseded,
        "A second zoom must replace the pending Camera rescale after reload")
      drain(player, reloaded.step_draws, retained)
      completed(caption)
    else
      local superseded = assert(click_zoom("zoom_in", pane))
      tick()
      local latest, latest_caption = click_zoom("zoom_in", caption)
      assert(latest and latest ~= superseded and latest.layout == superseded.layout)
      assert(math.abs(latest.zoom - superseded.zoom - 0.1) < 1e-9, "Rapid notches must build on the pending zoom")
      drain(player, nil, retained)
      completed(latest_caption)
      assert_same(latest_caption.caption, SK.zoom_caption(state), "Superseded zoom caption")
      local interrupted, interrupted_caption = click_zoom("zoom_in")
      assert(interrupted)
      SK.cancel_draw(player.index)
      assert(st.redraw and not SK.draw_pending(player.index) and not SK.retiring(player.index))
      assert_same(interrupted_caption.caption, SK.zoom_caption(state, false, st.display_zoom), "Canceled zoom caption")
    end
    assert(model_reads == model_before and routes == routes_before and observation.calls == 0,
      "Zoom must skip model reads, layout, and routing")
    assert_serializable(st, {}, "completed zoom")
    for method, draw in pairs(render_api) do rendering[method] = draw end
    layout_observation = nil
    if renderer == "camera" then
      local index = player.index
      local resolution, paused = player.display_resolution, game.tick_paused
      local old_frame = player.gui.screen.ssk_main
      local published = storage.canvas[index]
      local parked = Canvas.back_layer()
      local painter = Canvas.begin(player, 100, 100, parked)
      for i = 1, 144 do painter.rect(i % 100, 0, 1, 1, {r=1, g=1, b=1, a=1}) end

      local function partially_paint_refresh(rate)
        model = fixture("draw-zoom", 44, rate)
        UI.refresh(player, false, false, nil, true)
        local job = assert(storage.sk_draws.jobs[index])
        assert(job.buffered and not job.zoom_only and job.plot.camera)
        for _ = 1, 150 do
          if #job.plot.camera.objs > 72 then break end
          tick(UI.step_chart_draws)
          assert(SK.draw_pending(index), "Fixture needs more than 72 camera objects before refresh completes")
        end
        assert(#job.plot.camera.objs > 72)
        return job
      end
      local first_refresh = partially_paint_refresh(2)
      local interrupted = partially_paint_refresh(3)
      storage.sk_parked = {[index]={render=storage.sk_render[index], camera=parked}}
      game.tick_paused = false
      UI.on_display_changed(player)
      for _ = 1, 9 do tick(UI.step_chart_draws) end
      assert(player.gui.screen.ssk_main == old_frame and storage.ui_resize_pending[index] == game.tick + 1)
      assert(storage.sk_draws.jobs[index] == interrupted and storage.sk_parked[index].camera == parked)

      local retired_layers = {published, parked, first_refresh.plot.camera, interrupted.plot.camera}
      local retired_slots, old_objects = {}, {}
      local destroyed, visible_writes = 0, 0
      for _, layer in ipairs(retired_layers) do
        retired_slots[layer] = layer.slot
        for _, object in ipairs(layer.objs) do
          old_objects[#old_objects + 1] = object
          local destroy = object.destroy
          object.destroy = function()
            destroyed = destroyed + 1
            destroy()
          end
          local visible = object.visible
          object.visible = nil
          setmetatable(object, {
            __index = function(_, field) if field == "visible" then return visible end end,
            __newindex = function(target, field, value)
              if field == "visible" then visible_writes = visible_writes + 1; visible = value
              else rawset(target, field, value) end
            end,
          })
        end
      end

      local function resize_tick(at)
        destroyed = 0
        UI.step_chart_draws(at)
        assert(destroyed <= 72 and visible_writes == 0, "Resize must respect camera retirement per tick")
        local active = storage.canvas[index]
        for _, layer in ipairs(retired_layers) do
          if #layer.objs > 0 then
            assert(storage.canvas_slots[index][retired_slots[layer]], "A retiring layer must reserve its slot")
            if active.slot ~= nil then
              assert(active.slot ~= layer.slot and active.oy ~= layer.oy, "New chart overlaps a retiring layer")
            end
          end
        end
      end

      -- Keep the old display dimensions until the deadline tick so the draw stays live.
      player.display_resolution = {width=1800, height=1000}
      tick(resize_tick)
      assert(not old_frame.valid and not storage.ui_resize_pending and not storage.sk_parked
        and storage.sk_draws.jobs[index] ~= interrupted)
      for _ = 1, 600 do
        if not SK.draw_pending(index) and not SK.retiring(index) then break end
        tick(resize_tick)
      end
      assert(not SK.draw_pending(index) and not SK.retiring(index))
      assert(storage.sk_render[index].completed_canvas == plot(player) and #objects(player) > 0)
      for _, object in ipairs(old_objects) do assert(not object.valid, "Resize leaked a camera object") end
      for _, layer in ipairs(retired_layers) do assert(layer.slot == nil, "Resize leaked a camera slot") end
      for slot in pairs(storage.canvas_slots[index]) do
        assert(slot == storage.canvas[index].slot, "Only the replacement camera slot should remain")
      end
      player.display_resolution, game.tick_paused = resolution, paused
      UI.close(player, true)
    end
    print("LARGE CHART ZOOM " .. renderer .. ": retained plot, paths, selection and render objects")
  end

  do
    -- Open below the detail threshold so both kinds of widgets must be created at 80%.
    startup.value = "gui"
    model = fixture("draw-zoom-create", 44, 1)
    local state = open(player, "draw-zoom-create", nil, 0.7)
    drain(player)
    local canvas = plot(player)
    local add = canvas.add
    local wraps, hover_wraps, overlay_wraps = 0, 0, 0
    canvas.add = function(spec)
      if spec.tags and spec.tags.ssk_wrap then
        wraps = wraps + 1
        if spec.index then hover_wraps = hover_wraps + 1 else overlay_wraps = overlay_wraps + 1 end
      end
      return add(spec)
    end
    local function check_creation_budget()
      assert(wraps * 3 <= 480, "Rescale must budget all three widget additions per wrapper")
      wraps = 0
    end
    local button = assert(find(panel(player), function(e) return e.tags.ssk_sk == "zoom_in" end))
    assert(UI.on_click{element=button, player_index=player.index} and SK.zoom_draw_pending(player.index))
    check_creation_budget()
    drain(player, function(at)
      UI.step_chart_draws(at)
      check_creation_budget()
    end)
    canvas.add = add
    assert(plot(player) == canvas and state.render_zoom == 0.8)
    assert(overlay_wraps > 160 and hover_wraps > 160, "The threshold crossing must create both kinds of wrappers")
    UI.close(player, true)
  end

  do
    startup.value = "camera"
    player.mod_settings[ribbon_setting] = {value = false}
    model = fixture("draw-zoom-default-camera", 44, 1)
    local state = open(player, "draw-zoom-default-camera")
    drain(player)
    local st = storage.sk_render[player.index]
    local button = assert(find(panel(player), function(e) return e.tags.ssk_sk == "zoom_in" end))
    assert(#st.hover_targets == 0 and UI.on_click{element=button, player_index=player.index})
    assert(not SK.draw_pending(player.index) and st.display_zoom == 1.1 and st.camera_elem.zoom == player.display_scale * 1.1)
    assert_same(button.parent.ssk_zoom.caption, SK.zoom_caption(state), "Default Camera completes on the click tick")
    local chart, before = panel(player), model_reads
    check_wheel_targets(chart, SK.scroll_pane(chart), state)
    wheel(button.parent, 1, true)
    local thumb = assert(player.gui.screen.ssk_scroll_thumb_y or player.gui.screen.ssk_scroll_thumb_x)
    wheel(thumb.grip, -1, true)
    wheel(details(player), 1, false)
    local dropdown = assert(find(chart, function(e) return e.type == "drop-down" end))
    wheel(button, 1, true)
    wheel(dropdown, -1, false)
    wheel(button, -1, true)
    local export = player.gui.screen.ssk_main.add{type="frame", name="ssk_export"}
    wheel(SK.scroll_pane(chart), 1, false)
    export.destroy()
    wheel(button, 1, true)
    wheel(nil, -1, false)
    wheel(button, -1, true)
    tick()
    assert(not storage.chart_wheel_zoom and player.zoom_limits == normal_limits)
    assert(model_reads == before)
    UI.close(player, true)
    player.mod_settings[ribbon_setting] = {value = true}
  end

  do
    model = fixture("wheel-limits", 1, 1)
    for _, limit in ipairs({{2.5, 1}, {0.02, -1}}) do
      local state = open(player, "wheel-limits", nil, limit[1])
      local before = model_reads
      local zoom_chart = SK.zoom_chart
      SK.zoom_chart = function() error("A clamped notch must not request a redraw") end
      wheel(plot(player), limit[2], true)
      SK.zoom_chart = zoom_chart
      assert(state.render_zoom == limit[1] and not state.zoom_pending and not SK.draw_pending(player.index))
      assert(model_reads == before)
      UI.close(player, true)
    end
  end

  do
    local multiplayer = game.is_multiplayer
    startup.value = "gui"
    model = fixture("draw-zoom-multiplayer", 44, 1)
    open(player, "draw-zoom-multiplayer")
    drain(player)
    game.is_multiplayer = function() return true end
    local button = assert(find(panel(player), function(e) return e.tags.ssk_sk == "zoom_in" end))
    local before = model_reads
    assert(UI.on_click{element=button, player_index=player.index})
    assert(model_reads > before and not storage.sk_draws.jobs[player.index].zoom_only,
      "Multiplayer must use the same schedule regardless of module cache availability")
    drain(player)
    game.is_multiplayer = multiplayer
  end

  do
    local function focus_zoom(tab, renderer)
      startup.value = renderer
      model = fixture("focus-zoom", 4, 1)
      local state = open(player, "focus-zoom")
      local neighborhood = tab == "balance"
      local fx = neighborhood and SK.balance_state(state) or SK.focus_state(state)
      fx.focus = "item/focus-zoom-output-1"
      local tabs = player.gui.screen.ssk_main.ssk_inner.ssk_tabs
      for i, id in ipairs(tabs.tags.ssk_tab_ids) do if id == tab then tabs.selected_tab_index = i end end
      assert(UI.on_tab_changed{element=tabs, player_index=player.index})
      local flow = tabs["content_" .. tab]
      local function click(action)
        local button = assert(find(flow, function(e) return e.tags.ssk_sk == action end))
        assert(UI.on_click{element=button, player_index=player.index})
        assert_same(button.parent.ssk_zoom.caption, SK.zoom_caption(fx), "Focus zoom caption")
      end
      local key = player.index .. ":focus"
      local initial = assert(storage.sk_render[key])
      local scale, before = fx.layout_snapshot.scale, model_reads
      local old_build = View.build
      local calls = 0
      View.build = function(...) calls = calls + 1; return old_build(...) end
      click("zoom_in")
      local zoomed = storage.sk_render[key]
      assert(zoomed ~= initial and model_reads == before and calls == 0 and fx.zoom == 1.25)
      assert(fx.layout_snapshot.scale > scale and not SK.draw_pending(player.index))
      assert_serializable(zoomed, {}, "Focus render")
      click("zoom_out")
      assert(model_reads == before and calls == 0 and fx.zoom == 1)
      click("zoom_fit")
      assert(model_reads == before and calls == 0 and fx.zoom == 1)
      local chart = neighborhood and assert(find(flow, function(e) return e.name == "ssk_balance_flow_panel" end))
        or flow.ssk_chart
      local pane = SK.scroll_pane(chart)
      check_wheel_targets(chart, pane, fx)
      assert(calls == 0)
      for _, limit in ipairs({{8, 1}, {0.25, -1}}) do
        local zoom, zoom_chart = fx.zoom, SK.zoom_chart
        fx.zoom = limit[1]
        SK.zoom_chart = function() error("A clamped Focus notch must not request a redraw") end
        wheel(pane, limit[2], true)
        SK.zoom_chart, fx.zoom = zoom_chart, zoom
      end
      if neighborhood then
        wheel(flow.ssk_balance_split.ssk_balance_table, 1, false)
        wheel(pane, 1, true)
        wheel(chart.parent.ssk_balance_history_tab, 1, false)
        wheel(pane, -1, true)
        state.bal_mode = "history"
        wheel(pane, 1, false)
        state.bal_mode = "flow"
      end

      -- An in-place scope change must force the next gesture to read new data.
      if neighborhood then fx.input_depth = 2
      else fx.earlier_focus_materials = {["item/focus-zoom-input-1"]=true} end
      wheel(pane, 1, true)
      assert(model_reads > before and calls > 0)
      View.build = old_build

      before = model_reads
      SK.select_focus(fx, "item/focus-zoom-output-2")
      click("zoom_in")
      assert(model_reads > before and storage.sk_render[key].node_visuals[fx.focus])

      local multiplayer = game.is_multiplayer
      game.is_multiplayer = function() return true end
      before = model_reads
      click("zoom_out")
      assert(model_reads > before, "Multiplayer must not rely on the local Focus cache")
      game.is_multiplayer = multiplayer
      UI.close(player, true)
    end

    for _, renderer in ipairs({"gui", "camera"}) do
      focus_zoom("focus", renderer)
      focus_zoom("balance", renderer)
    end
    print("FOCUS ZOOM PASS: layout-only Full Focus and Balance zoom, scope invalidation and multiplayer fallback")
  end

  do
    local Cells, CellUI, Flow = TREQ("scripts.cells"), TREQ("scripts.cells_ui"), TREQ("scripts.cell_flow")
    local previous_cells, units, shared = storage.production_cells, storage.cell_units, storage.cell_shared_units
    local measured, build, start = Flow.measured_rates, Flow.build, Flow.start_overview
    local graph_builds = 0
    Flow.build = function(...)
      graph_builds = graph_builds + 1
      return build(...)
    end
    Flow.start_overview = function(...)
      graph_builds = graph_builds + 1
      return start(...)
    end
    Flow.measured_rates = function(_, period)
      return { ["copper-cable"] = { normal=1, bonus=0 } }, period, period
    end
    local records = {}
    for id = 1, 44 do
      local unit = 900000 + id
      local machine = {valid=true, unit_number=unit, surface_index=player.surface.index, force=player.force,
        position={x=id,y=0}, type="assembling-machine", name="assembling-machine-1", crafting_speed=1,
        get_recipe=function() return {name="copper-cable"} end}
      records[id] = {id=id, name="Zoom cell " .. id, surface_index=player.surface.index, since=0,
        display_item="copper-cable", members={[unit]=machine},
        ports={inputs={["item/copper-plate"]=true}, outputs={["item/copper-cable"]=true}}}
    end
    storage.production_cells = {records=records, drafts={}, deletions={}, next_id=45}
    Cells.reindex()
    local state = {tab_id="cells", period=60, period_default_10m=true}
    local paused = game.tick_paused
    game.tick_paused = false
    UI.close(player, true)
    storage.ui[player.index] = state
    UI.open(player, window_size)
    local cell_content = player.gui.screen.ssk_main.ssk_inner.ssk_tabs.content_cells
    local function finish_cells()
      for _ = 1, 600 do
        local preparing = storage.cell_overviews and storage.cell_overviews.jobs[player.index]
        if not preparing and not SK.draw_pending(player.index) then return end
        tick(UI.step_chart_draws)
      end
      error("Cells chart did not finish")
    end
    finish_cells()
    for _, overview_mode in ipairs({true, false}) do
      if not overview_mode then
        state.cells.selected, state.cells.chart = 1, {}
        UI.refresh(player)
        finish_cells()
      end
      local pane = SK.scroll_pane(CellUI.plot(cell_content))
      local visible = assert(pane.ssk_canvas)
      local count = graph_builds
      local button = assert(find(cell_content, function(e) return e.tags.ssk_sk == "zoom_in" end))
      local zoom = state.cells.chart.render_zoom
      assert(UI.on_click{element=button, player_index=player.index})
      assert(state.cells.chart.render_zoom > zoom and graph_builds == count, "Cells zoom must reuse the published graph")
      if SK.draw_pending(player.index) then
        local zoom_job = storage.sk_draws.jobs[player.index]
        UI.refresh(player, true)
        assert(storage.sk_draws.jobs[player.index] == zoom_job, "Automatic Cells refresh must let interactive zoom finish")
      end
      finish_cells()
      assert(pane.ssk_canvas == visible and is_visible(visible))
      check_wheel_targets(cell_content, pane, state.cells.chart, finish_cells)
      assert(graph_builds == count)
      wheel(cell_content.ssk_cell_split.ssk_cell_sidebar.ssk_cell_list_scroll, -1, false)
    end
    UI.close(player, true)
    game.tick_paused = paused
    Flow.measured_rates, Flow.build, Flow.start_overview = measured, build, start
    storage.production_cells, storage.cell_units, storage.cell_shared_units = previous_cells, units, shared
  end

  do
    local Charts = TREQ("scripts.electricity_charts")
    local precision = defines.flow_precision_index
    defines.flow_precision_index = {one_minute=1}
    local state = {tab_id="balance", period=60, period_default_10m=true}
    storage.ui[player.index] = state
    UI.open(player, window_size)
    local frame = player.gui.screen.ssk_main
    local flow = assert(find(frame, function(e) return e.name == "ssk_balance_flow_panel" end))
    local reads = 0
    local stats = {valid=true, input_counts={["assembling-machine-1"]=1}, output_counts={["steam-engine"]=1}, storage_counts={},
      get_flow_count=function() reads = reads + 1; return 100 end}
    local grid = {id=42, caption="Grid zoom fixture", network={valid=true, statistics=stats}}
    state.bal_electricity_selected = true
    Charts.fill_flow(player, flow, state, grid, 920, 480, true)
    local plot = assert(flow.ssk_electricity_plot)
    local before = SK.scroll_pane(plot).ssk_canvas
    local count, route_count = reads, routes
    local action = assert(find(flow, function(e) return e.tags.ssk_sk == "zoom_in" end))
    assert(UI.on_click{element=action, player_index=player.index})
    local st = assert(storage.sk_render[player.index .. ":electricity"])
    assert(reads == count and count > 0 and routes == route_count and st.completed_canvas == before,
      "Electricity Flow zoom must reuse the measured grid and unscaled routes")
    assert_same(action.parent.ssk_zoom.caption, SK.zoom_caption(state.bal_elec_fx), "Electricity zoom caption")
    check_wheel_targets(flow, SK.scroll_pane(plot), state.bal_elec_fx)
    assert(reads == count and routes == route_count)
    assert_serializable(st, {}, "electricity zoom")
    defines.flow_precision_index = precision
    UI.close(player, true)
  end

  do
    local resolution, scale, paused = player.display_resolution, player.display_scale, game.tick_paused
    model = fixture("draw-resize", 1, 1)
    open(player, "draw-resize")
    local frame = player.gui.screen.ssk_main
    game.tick_paused = false
    player.display_resolution = {width=1800, height=1000}
    UI.on_display_changed(player)
    for _ = 1, 7 do tick(UI.step_chart_draws) end
    player.display_resolution, player.display_scale = {width=1720, height=960}, 1.25
    UI.on_display_changed(player)
    for _ = 1, 9 do
      tick(UI.step_chart_draws)
      assert(frame == player.gui.screen.ssk_main, "Resize must wait for the last event's deadline")
    end
    tick(UI.step_chart_draws)
    local resized = assert(player.gui.screen.ssk_main)
    assert(resized ~= frame and resized.style.width == UI.dimensions(player.display_resolution, player.display_scale))
    assert(not storage.ui_resize_pending)
    tick(UI.step_chart_draws)
    assert(player.gui.screen.ssk_main == resized, "One resize burst must produce one window rebuild")

    game.tick_paused = true
    player.display_resolution, player.display_scale = resolution, scale
    UI.on_display_changed(player)
    assert(UI.is_open(player) and player.gui.screen.ssk_main ~= resized and not storage.ui_resize_pending,
      "A paused resize must rebuild immediately")
    game.tick_paused = false
    UI.on_display_changed(player)
    UI.close(player)
    assert(not storage.ui_resize_pending, "Closing must cancel the queued resize")
    UI.on_display_changed(player)
    assert(not player.gui.screen.ssk_main, "A closed window must be discarded immediately on resize")
    game.tick_paused = paused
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
  player.zoom, player.zoom_limits, player.set_zoom_limits = old_zoom, old_limits, old_set_limits
  player.mod_settings[ribbon_setting], player.mod_settings[map_setting] = old_ribbons, old_map
  game.players[second.index], storage.ui[second.index] = old_second, old_second_state
  game.get_player, game.connected_players, game.tick = old_get_player, old_roster, old_tick
  print("MULTI-TICK SANKEY PASS: layout and paint budgets, renderer equivalence, saved jobs, refresh and cancellation")
end
