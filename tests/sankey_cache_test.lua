-- Full Sankey must survive tab changes and a short close without redrawing, and
-- a closed window must never outlive its minute, its player or its mod version.
local function fixture(prefix, outputs, rate)
  local model = { seconds = 60, edges = {}, residuals = {}, used = {}, rates = { recipes = {} } }
  for output = 1, outputs do
    local recipe = "recipe/" .. prefix .. "-make-" .. output
    for input = 1, 4 do
      model.edges[#model.edges + 1] = { from = "item/" .. prefix .. "-input-" .. input, to = recipe, rate = rate * input }
    end
    model.edges[#model.edges + 1] = { from = recipe, to = "item/" .. prefix .. "-output-" .. output, rate = rate * 4 }
  end
  return model
end

local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end

return function(handlers, nth, new_root)
  local UI, SK = TREQ("scripts.ui"), TREQ("scripts.sankey_ui")
  local Model, Canvas = TREQ("scripts.model"), TREQ("scripts.canvas")
  local p = game.players[1]
  local index, screen = p.index, p.gui.screen
  local startup, map_setting = settings.startup["ssk-chart-renderer"], "ssk-live-sankey-overview"
  local old = { build = Model.build, renderer = startup.value, ui = storage.ui[index], tick = game.tick,
    map = p.mod_settings[map_setting], ribbons = p.mod_settings["ssk-detailed-sankey-ribbons"],
    connected = p.connected, resolution = p.display_resolution, get_player = game.get_player }
  local model, reads = fixture("cache", 30, 1), 0
  p.mod_settings[map_setting] = { value = true }
  p.mod_settings["ssk-detailed-sankey-ribbons"] = { value = true }
  Model.build = function(...)
    reads = reads + 1
    return model
  end

  local function panel() return screen.ssk_main.ssk_inner.ssk_tabs.content_sankey.ssk_chart end
  local function plot() return SK.scroll_pane(panel()).ssk_canvas end
  local function select_output(api, output)
    local key = "item/cache-output-" .. output
    local canvas = plot()
    local target = assert(find(canvas, function(e) return e.tags.ssk_sk == "node" and e.tags.key == key end))
    local job = storage.sk_draws and storage.sk_draws.jobs[index]
    assert(api.on_click{element=target, player_index=index})
    assert(storage.ui[index].sel == key and storage.sk_render[index].selected == key)
    assert(plot() == canvas and target.valid and (storage.sk_draws and storage.sk_draws.jobs[index]) == job)
  end
  local function live_objects(layer)
    local count = 0
    for _, object in ipairs(layer and layer.objs or {}) do if object.valid then count = count + 1 end end
    return count
  end
  local function active() return live_objects(storage.canvas and storage.canvas[index]) end
  local function loading()
    local chart = panel()
    return chart.ssk_body.visible == false or (chart.ssk_chart_drawing ~= nil and chart.ssk_chart_drawing.visible ~= false)
  end
  local function step(count)
    for _ = 1, count or 1 do
      game.tick = game.tick + 1
      UI.step_chart_draws(game.tick)
    end
  end
  local function finish()
    for _ = 1, 600 do
      if not SK.draw_pending(index) and not SK.retiring(index) then return end
      step()
    end
    error("The chart did not finish")
  end
  local function switch(id)
    local tabs = screen.ssk_main.ssk_inner.ssk_tabs
    for i, tab in ipairs(tabs.tags.ssk_tab_ids) do if tab == id then tabs.selected_tab_index = i end end
    handlers.on_gui_selected_tab_changed{ element = tabs, player_index = index }
    assert(storage.ui[index].tab_id == id)
  end
  -- Leave Full Sankey and return. Counts the models built for the return alone.
  local function return_from(id)
    switch(id)
    local before = reads
    switch("sankey")
    return reads - before
  end
  -- Open a window with a finished chart that is large enough for staged drawing.
  local function start(renderer, fields)
    startup.value = renderer
    model = fixture("cache", 30, 1)
    local us = { tab_id = "sankey", view = "detail", preset = "all", live = true, show_labels = true, split_raw = false,
      period = 60, chart_zoom = 1.5, sel = "item/cache-output-1", readability_defaults = true,
      plain_names_default = true, period_default_10m = true }
    for key, value in pairs(fields or {}) do us[key] = value end
    storage.ui[index] = us
    UI.open(p)
    assert(SK.draw_pending(index) and loading(), "The fixture must need the loading bar on its first drawing")
    finish()
    assert(not loading() and #plot().children > 0)
    SK.focus_state(us).focus = "item/cache-output-1"
    SK.balance_state(us).focus = "item/cache-output-1"
    return us
  end
  local function serializable(value, seen, path)
    local kind = type(value)
    assert(kind == "number" or kind == "string" or kind == "boolean" or kind == "table", "Unsavable " .. kind .. " at " .. path)
    if kind ~= "table" or seen[value] then return end
    if getmetatable(value) == getmetatable(screen) or value == p or value == p.force or value == p.surface
      or value == game.get_surface(Canvas.SURFACE) or (value.k and value.a and value.destroy) then return end
    assert(getmetatable(value) == nil, "Metatable at " .. path)
    seen[value] = true
    for key, field in pairs(value) do
      serializable(key, seen, path .. " (key)")
      serializable(field, seen, path .. "." .. tostring(key))
    end
  end
  local function check_storage()
    for _, field in ipairs({ "ui", "ui_hidden", "ui_disposing", "sk_parked", "sk_render", "sk_retired", "sk_draws", "sk_inspections", "canvas" }) do
      if storage[field] then serializable(storage[field], {}, field) end
    end
  end
  local function assert_gone(message)
    assert(not screen.ssk_main and not UI.is_open(p), message .. ": the window survived")
    for _, field in ipairs({ "ui_hidden", "ui_disposing", "sk_parked", "sk_retired" }) do
      assert(not (storage[field] and next(storage[field])), message .. ": leaked storage." .. field)
    end
    -- The scheduler drops its own empty record on its next turn.
    assert(not (storage.sk_draws and next(storage.sk_draws.jobs)), message .. ": leaked a drawing")
    local focus_key = index .. ":focus"
    for _, field in ipairs({ "sk_render", "sk_inspections" }) do
      local states = storage[field]
      assert(not states or (not states[index] and not states[focus_key]), message .. ": leaked storage." .. field)
    end
    assert(active() == 0, message .. ": leaked camera objects")
    for _, name in ipairs({ "ssk_scroll_thumb_x", "ssk_scroll_thumb_y" }) do assert(not screen[name], message) end
  end

  for _, renderer in ipairs({ "gui", "camera" }) do
    local camera = renderer == "camera"
    ---------------------------------------------------------------- tab changes
    local us = start(renderer)
    local canvas, first = plot(), plot().children[1]
    local render, objects = storage.sk_render[index], active()
    assert((objects > 0) == camera)
    local layer = storage.canvas and storage.canvas[index]
    assert(SK.pan_to(p, panel(), us, 24, 16))
    local viewport = us.chart_viewport
    local x, y = viewport.x, viewport.y
    assert(x > 0 and y > 0, "The fixture must be able to scroll")
    assert(screen.ssk_scroll_thumb_x or screen.ssk_scroll_thumb_y)
    local hovered = assert(find(canvas, function(e) return e.tags.ssk_sk == "node" and e.tags.key ~= us.sel end))
    UI.on_hover({ element = hovered, player_index = index }, true)

    local clear, clears = Canvas.clear, 0
    Canvas.clear = function(pi, limit, target)
      local layer_hit = target or (storage.canvas and storage.canvas[pi])
      if layer_hit and #layer_hit.objs > 0 then clears = clears + 1 end
      return clear(pi, limit, target)
    end
    for _, route in ipairs({ { "balance" }, { "focus" }, { "cells" }, { "balance", "focus", "cells" }, { "transfers" } }) do
      for _, tab in ipairs(route) do
        switch(tab)
        assert(canvas.valid and first.valid, "Visiting " .. tab .. " destroyed the finished Full Sankey")
        assert(not storage.sk_hover[index] and not screen.ssk_scroll_thumb_x and not screen.ssk_scroll_thumb_y)
        if camera then
          assert(live_objects(layer) == objects, tab .. " drew over the kept camera chart")
          local other = storage.canvas[index]
          assert(other ~= layer and (#other.objs == 0 or math.abs(other.oy - layer.oy) > 4096),
            "Another tab must draw in its own part of the canvas")
        end
        step()
        check_storage()
      end
      local before = reads
      switch("sankey")
      assert(not loading() and not SK.draw_pending(index) and reads == before, "Returning to a fresh chart must not rebuild it")
      assert(plot() == canvas and first.valid and storage.sk_render[index] == render and not storage.sk_parked)
      assert(us.chart_viewport == viewport and viewport.x == x and viewport.y == y, "Returning must keep the scroll position")
      assert(screen.ssk_scroll_thumb_x or screen.ssk_scroll_thumb_y, "Returning must restore the scrollbar grips")
      if camera then assert(storage.canvas[index] == layer and active() == objects) end
    end
    if not camera then assert(clears == 0, "The default renderer must not touch the canvas surface") end
    Canvas.clear = clear
    assert(UI.on_hover({ element = hovered, player_index = index }, true) and storage.sk_hover[index] == hovered)
    UI.on_hover({ element = hovered, player_index = index }, false)
    select_output(UI, 2)
    select_output(UI, 1)

    -- An old chart with unchanged rates is checked once and kept.
    switch("balance")
    game.tick = game.tick + 400
    local before = reads
    switch("sankey")
    assert(reads == before + 1 and plot() == canvas and not SK.draw_pending(index) and not loading())
    assert(return_from("balance") == 0, "The check must count as a fresh chart")

    -- Changed rates: the old chart stays visible until its replacement is ready.
    switch("focus")
    game.tick = game.tick + 400
    model = fixture("cache", 30, 5)
    switch("sankey")
    assert(SK.draw_pending(index) and not SK.draw_blocks_input(index) and not loading() and plot() == canvas,
      "An outdated chart must update in the background")
    local selected_during_draw
    while SK.draw_pending(index) do
      assert(not loading() and first.valid)
      local job = storage.sk_draws.jobs[index]
      if job.card and job.card.phase and not selected_during_draw then
        select_output(UI, 2)
        local summary = panel().ssk_body.ssk_sidebar.ssk_selected_material
        assert(summary.tags.key == us.sel, "The visible inspector must update before the replacement publishes")
        selected_during_draw = true
      end
      step()
    end
    assert(selected_during_draw and storage.sk_render[index].selected == "item/cache-output-2")
    assert(panel().ssk_body.ssk_sidebar.ssk_selected_material.tags.key == us.sel)
    assert(plot() ~= canvas and #plot().children > 0 and us.chart_viewport.x == x and us.chart_viewport.y == y)
    finish()
    assert(not canvas.valid and not first.valid, "The replaced chart must be released")

    -- Leaving during a background drawing keeps the published chart.
    canvas, first = plot(), plot().children[1]
    objects = active()
    game.tick = game.tick + 400
    model = fixture("cache", 30, 7)
    UI.refresh(p, true)
    step(6)
    assert(SK.draw_pending(index))
    switch("cells")
    assert(not SK.draw_pending(index) and canvas.valid and first.valid)
    finish()
    switch("sankey")
    assert(not loading() and plot() == canvas and SK.draw_pending(index), "The canceled update must start again on return")
    finish()
    -- A canceled user change is redone even when the chart is fresh and live is off.
    us.live = false
    canvas = plot()
    local zoom = assert(find(panel(), function(e) return e.tags.ssk_sk == "zoom_in" end))
    handlers.on_gui_click{ element = zoom, player_index = index }
    step(2)
    assert(SK.zoom_draw_pending(index), "The detailed chart fixture must need more than one zoom slice")
    switch("balance"); switch("sankey")
    assert(not loading() and plot() == canvas and SK.draw_pending(index), "A canceled zoom must not be lost")
    finish()
    assert(storage.sk_render[index].viewport.zoom == us.chart_zoom)

    -- Live off or an oversized chart is never refreshed by returning.
    canvas = plot()
    model = fixture("cache", 30, 9)
    game.tick = game.tick + 5000
    assert(return_from("balance") == 0 and plot() == canvas and not SK.draw_pending(index), "Live updates are off")
    us.live, us.oversized = true, true
    assert(return_from("balance") == 0 and plot() == canvas, "Oversized charts are refreshed by hand")
    us.oversized = false
    -- A chart setting changed on another tab redraws even a fresh chart.
    UI.refresh(p, false, false, false, true)
    finish()
    canvas = plot()
    assert(return_from("balance") == 0 and plot() == canvas and not SK.draw_pending(index), "The chart must be fresh here")
    switch("balance")
    p.mod_settings["ssk-detailed-sankey-ribbons"] = { value = false }
    handlers.on_runtime_mod_setting_changed{ setting = "ssk-detailed-sankey-ribbons", player_index = index }
    switch("sankey")
    assert(SK.draw_pending(index) and not loading() and plot() == canvas, "Changed settings must redraw in the background")
    finish()
    p.mod_settings["ssk-detailed-sankey-ribbons"] = { value = true }
    -- Another period does not match, so the chart is built again.
    switch("balance")
    us.period = 600
    UI.refresh(p)
    switch("sankey")
    assert(SK.draw_pending(index) and loading() and not storage.sk_parked, "A chart of another period must not be shown")
    -- Leaving a first drawing leaves nothing half painted.
    step(4)
    switch("balance")
    assert(not SK.draw_pending(index) and not storage.sk_parked)
    switch("sankey")
    assert(SK.draw_pending(index) and loading())
    finish()

    -- Floating controls close with the tab instead of waiting on the kept chart.
    local gear = assert(find(panel(), function(e) return e.name == "ssk_chart_settings" end))
    handlers.on_gui_click{ element = gear, player_index = index }
    finish()
    assert(us.settings_open and panel().ssk_settings)
    canvas = plot()
    switch("balance"); switch("sankey")
    assert(plot() == canvas and not us.settings_open and not panel().ssk_settings)
    gear = assert(find(panel(), function(e) return e.name == "ssk_chart_settings" end))
    assert(not gear.toggled)

    -- Links from the selected material change tab without discarding the chart.
    local link = assert(find(panel(), function(e) return e.tags.ssk_ui == "sankey_material_tab" and e.tags.target == "balance" end))
    local frame = screen.ssk_main
    handlers.on_gui_click{ element = link, player_index = index }
    assert(us.tab_id == "balance" and screen.ssk_main == frame and frame.ssk_inner.ssk_tabs.selected_tab_index == 1
      and SK.balance_state(us).focus == us.sel and canvas.valid)
    switch("sankey")
    assert(plot() == canvas and not loading())

    ---------------------------------------------------------------- close and reopen
    us = start(renderer)
    frame, canvas, objects = screen.ssk_main, plot(), active()
    assert(SK.pan_to(p, panel(), us, 24, 16))
    viewport = us.chart_viewport
    local toggle = p.gui.top.ssk_toggle
    p.opened = frame
    hovered = assert(find(canvas, function(e) return e.tags.ssk_sk == "node" end))
    UI.on_hover({ element = hovered, player_index = index }, true)
    handlers.on_gui_click{ element = toggle, player_index = index }
    assert(frame.valid and frame.visible == false and not UI.is_open(p) and p.opened == nil)
    assert(not storage.sk_hover[index] and not screen.ssk_scroll_thumb_x and not screen.ssk_scroll_thumb_y)
    assert(storage.ui_hidden[index].expires == game.tick + 3600 and active() == objects)
    check_storage()
    local expires = storage.ui_hidden[index].expires
    game.tick = game.tick + 5
    handlers.on_gui_closed{ element = frame, player_index = index }
    UI.close(p)
    assert(storage.ui_hidden[index].expires == expires, "Closing again must not extend the minute")
    before = reads
    local refresh, refreshes = UI.refresh, 0
    UI.refresh = function(...) refreshes = refreshes + 1; return refresh(...) end
    for _ = 1, 50 do
      game.tick = game.tick + 6
      nth[6]{ tick = game.tick }
    end
    UI.refresh = refresh
    assert(refreshes == 0 and reads == before and not storage.sk_draws, "A hidden window must not refresh")
    handlers.on_gui_click{ element = toggle, player_index = index }
    -- 305 ticks passed, so the chart is checked against the unchanged rates once.
    assert(UI.is_open(p) and screen.ssk_main == frame and p.opened == frame and not storage.ui_hidden)
    assert(plot() == canvas and not loading() and not SK.draw_pending(index) and us.chart_viewport == viewport and viewport.x > 0)
    assert((screen.ssk_scroll_thumb_x or screen.ssk_scroll_thumb_y) and active() == objects)
    handlers.on_gui_click{ element = toggle, player_index = index }
    before = reads
    handlers.on_gui_click{ element = toggle, player_index = index }
    assert(reads == before and plot() == canvas, "A quick reopen needs no model")

    -- Close from another tab, change scope while closed, and reopen on Full Sankey.
    switch("balance")
    UI.close(p)
    assert(canvas.valid and storage.sk_parked[index])
    if camera then assert(active() == 0 and live_objects(storage.sk_parked[index].camera) == objects) end
    us.tab_id = "sankey"
    UI.open(p)
    assert(screen.ssk_main == frame and frame.ssk_inner.ssk_tabs.selected_tab_index == 4 and plot() == canvas and not loading())
    UI.close(p)
    us.period = 3600
    UI.open(p)
    local selected = frame.ssk_window_bar.ssk_period_picker.selected_index
    assert(screen.ssk_main == frame and TREQ("scripts.sampler").PERIODS[selected] == 3600, "Reopening must update the header")
    assert(loading(), "A changed period needs a new chart")
    finish()

    ---------------------------------------------------------------- save, load and expiry
    canvas = plot()
    UI.close(p)
    local function reload()
      local saved = require
      require = TREQ
      local names, kept = { "scripts/canvas.lua", "scripts/sankey_ui.lua", "scripts/ui.lua" }, {}
      for _, path in ipairs(names) do
        local name = path:gsub("%.lua$", ""):gsub("/", ".")
        kept[name] = package.loaded[name]
        package.loaded[name] = nil
        package.loaded[name] = dofile(path)
      end
      local fresh = package.loaded["scripts.ui"]
      for name, module in pairs(kept) do package.loaded[name] = module end
      require = saved
      return fresh
    end
    local Fresh = reload()
    assert(Fresh ~= UI and not Fresh.is_open(p))
    Fresh.open(p)
    assert(Fresh.is_open(p) and plot() == canvas and not loading(), "A loaded save must reopen the hidden chart")
    select_output(Fresh, 2)
    Fresh.close(p)
    local layer = storage.canvas and storage.canvas[index]
    local objects = live_objects(layer)
    assert((objects > 72) == camera, "The camera fixture needs more than one retirement batch")
    local focus_key = index .. ":focus"
    storage.sk_render[focus_key] = { selection = { canvas = canvas } }
    storage.sk_inspections = storage.sk_inspections or {}
    storage.sk_inspections[focus_key] = { player = index, canvas = canvas, body = canvas }
    Fresh = reload()
    local due = storage.ui_hidden[index].expires
    Fresh.expire_hidden(due - 1)
    assert(canvas.valid and storage.ui_hidden[index], "The window must last its full minute")
    game.tick = due
    Fresh.expire_hidden(due)
    assert(not storage.ui_hidden and storage.ui_disposing[index] and SK.retiring(index) and not Fresh.is_open(p))
    assert(live_objects(layer) == objects, "Expiry must enqueue the active camera without destroying its objects")
    check_storage()
    -- Expired charts go in batches, also across a save in the middle.
    Fresh = reload()
    local slices, camera_batches = 0, 0
    while screen.ssk_main do
      game.tick = game.tick + 1
      Fresh.step_chart_draws(game.tick)
      slices = slices + 1
      local remaining = live_objects(layer)
      if remaining < objects then
        assert(objects - remaining <= 72 and (screen.ssk_main or remaining == 0), "Expiry must respect the camera retirement budget")
        camera_batches = camera_batches + 1
      end
      objects = remaining
      assert(slices < 400)
    end
    assert(slices > 1 and not canvas.valid and objects == 0 and (camera_batches > 1) == camera)
    assert_gone("Expiry")

    -- The registered housekeeping event expires windows, and reopening during cleanup starts over.
    us = start(renderer)
    switch("focus")
    UI.close(p)
    canvas = plot()
    game.tick = storage.ui_hidden[index].expires
    nth[600]{ tick = game.tick }
    assert(storage.ui_disposing[index])
    UI.close(p)
    assert(storage.ui_disposing[index] and SK.retiring(index), "Closing again must not end the bounded cleanup")
    frame = screen.ssk_main
    us.tab_id = "sankey"
    UI.open(p)
    assert(screen.ssk_main ~= frame and not frame.valid and UI.is_open(p) and not storage.ui_disposing and loading())
    finish()

    ---------------------------------------------------------------- hard removal
    local triggers = {
      ["player left"] = function() handlers.on_player_left_game{ player_index = index } end,
      ["configuration changed"] = function() handlers.cc() end,
      ["force changed"] = function() handlers.on_player_changed_force{ player_index = index, force = p.force } end,
      ["resolution changed"] = function()
        p.display_resolution = { width = 1920, height = 1080 }
        handlers.on_player_display_resolution_changed{ player_index = index }
      end,
      ["scale changed"] = function() handlers.on_player_display_scale_changed{ player_index = index } end,
      ["small windows allowed"] = function()
        handlers.on_runtime_mod_setting_changed{ setting = "ssk-allow-small-window", player_index = index }
      end,
      ["surface deleted"] = function() handlers.on_pre_surface_deleted{ surface_index = storage.ui[index].sidx } end,
      ["observed force"] = function() UI.change_observed_force(p, nil) end,
      ["explicit"] = function() UI.close(p, true) end,
      ["joined"] = function() UI.on_player_joined(p) end,
    }
    local names = {}
    for name in pairs(triggers) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
      for _, tab in ipairs({ "sankey", "balance" }) do
        us = start(renderer)
        if tab ~= "sankey" then switch(tab) end
        UI.close(p)
        assert(screen.ssk_main and storage.ui_hidden[index])
        local kept = plot()
        triggers[name]()
        assert(not kept.valid)
        assert_gone(name .. " from " .. tab)
        p.display_resolution = old.resolution
      end
    end
    for _, rebuild in ipairs({
      function() startup.value = camera and "gui" or "camera"; UI.open(p) end,
      function() p.display_scale = 1.25; UI.open(p); p.display_scale = 1 end,
      function() game.tick = storage.ui_hidden[index].expires; UI.open(p) end,
      function() UI.open(p, { width = 1600, height = 860 }) end,
      function() local copy = {}; for k, v in pairs(storage.ui[index]) do copy[k] = v end; storage.ui[index] = copy; UI.open(p) end,
    }) do
      start(renderer)
      UI.close(p)
      frame = screen.ssk_main
      rebuild()
      assert(not frame.valid and UI.is_open(p) and screen.ssk_main ~= frame and not storage.ui_hidden)
      finish()
    end
    -- Fixed-size previews are removed at once.
    storage.ui[index].tab_id = "sankey"
    UI.open(p, { width = 1600, height = 860 })
    UI.close(p)
    assert_gone("Preview")
    -- Deleting the canvas surface or the kept chart's surface while another tab is open.
    us = start(renderer)
    switch("balance")
    canvas = plot()
    handlers.on_pre_surface_deleted{ surface_index = us.sidx }
    assert(UI.is_open(p) and not storage.sk_parked)
    switch("sankey")
    assert(loading() and plot() ~= canvas)
    finish()
    -- Removing the player drops every reference, although the engine already took the GUI.
    switch("balance")
    UI.close(p)
    frame = screen.ssk_main
    frame.destroy()
    handlers.on_player_removed{ player_index = index }
    assert_gone("player removed")
    assert(not storage.ui[index] and not storage.sk_render[index] and not (storage.canvas and storage.canvas[index]))
  end

  local previous_valid, previous_connected = p.valid, p.connected
  p.valid, p.connected = true, true
  for _, renderer in ipairs({"gui", "camera"}) do
    local scale, paused = p.display_scale, game.tick_paused
    p.display_resolution, p.display_scale, game.tick_paused = {width=1920, height=1080}, 1, false
    local us = start(renderer)
    local frame, canvas, render = screen.ssk_main, plot(), storage.sk_render[index]
    local side = panel().ssk_body.ssk_sidebar
    local map = side.ssk_overview.ssk_overview_map
    local band, outline = map.ssk_overview_paths.children[1], map.ssk_viewport_outline
    local layer, old_zoom = storage.canvas[index], render.display_zoom
    local function zoom(action)
      local button = assert(find(panel(), function(e) return e.tags.ssk_sk == action end))
      local before = reads
      assert(UI.on_click{element=button, player_index=index})
      finish()
      assert(reads == before and plot() == canvas and storage.sk_render[index] == render)
    end
    local function resize(w, h, new_scale)
      local before = reads
      p.display_resolution, p.display_scale = {width=w, height=h}, new_scale
      UI.on_display_changed(p)
      step(10)
      finish()
      return reads - before
    end

    assert(resize(2200, 1250, 1.25) == 0)
    assert(screen.ssk_main == frame and plot() == canvas and storage.sk_render[index] == render)
    assert(render.scale == 1.25 and render.display_zoom == old_zoom)
    assert(side.ssk_overview.ssk_overview_map == map and map.ssk_viewport_outline == outline and band.valid)
    if render.camera_elem then
      assert(storage.canvas[index] == layer and render.camera_elem.zoom == 1.25 * old_zoom)
    end
    assert(resize(2700, 1500, 1.5) == 0 and render.scale == 1.5 and plot() == canvas)
    zoom("zoom_in")
    zoom("zoom_fit")
    old_zoom = render.display_zoom
    assert(resize(1400, 814, 1) == 0 and screen.ssk_main == frame and plot() == canvas)
    assert(us.chart_fit and render.display_zoom ~= old_zoom and not us.fit_pending)

    switch("balance")
    local parked = assert(storage.sk_parked[index])
    assert(parked.render == render)
    old_zoom = render.display_zoom
    resize(1480, 850, 1)
    assert(screen.ssk_main == frame and storage.sk_parked[index] == parked and canvas.valid)
    assert(us.fit_pending and render.display_zoom == old_zoom and not SK.draw_pending(index),
      "A parked chart with detailed ribbons must defer its Fit rescale")
    local before = reads
    switch("sankey")
    assert(SK.zoom_draw_pending(index), "Returning to Full Sankey must queue the pending Fit rescale")
    finish()
    assert(plot() == canvas and reads == before and storage.sk_render[index] == render)
    assert(render.display_zoom ~= old_zoom and render.viewport.zoom == render.display_zoom and not us.fit_pending)
    zoom("zoom_in")

    UI.close(p)
    UI.open(p)
    assert(screen.ssk_main == frame and plot() == canvas)
    zoom("zoom_out")
    switch("focus")
    local fx = SK.focus_state(us)
    local focus = assert(storage.sk_render[index .. ":focus"])
    local focus_canvas, zoom_before_resize = focus.completed_canvas, fx.zoom
    assert(resize(1460, 830, 1) == 0 and screen.ssk_main == frame)
    assert(focus.completed_canvas == focus_canvas and focus_canvas.valid and fx.zoom == zoom_before_resize)
    assert(storage.sk_parked[index].render == render)
    switch("sankey")
    assert(resize(1200, 780, 1) > 0)
    assert(not frame.valid and plot() ~= canvas, "Crossing the compact toolbar breakpoint must rebuild")
    UI.close(p, true)
    p.display_resolution, p.display_scale, game.tick_paused = old.resolution, scale, paused
  end

  p.valid, p.connected = previous_valid, previous_connected

  -- An expired window is not special to its player: a second one keeps its own minute.
  local second = { index = 2, valid = true, connected = true, print = p.print, force = p.force, surface = p.surface,
    mod_settings = p.mod_settings, gui = { screen = new_root(), top = new_root(), left = new_root() },
    display_resolution = p.display_resolution, display_scale = 1 }
  game.players[2] = second
  game.get_player = function(i) return game.players[i] end
  start("gui")
  storage.ui[2] = nil
  UI.open(second)
  UI.close(p)
  game.tick = game.tick + 60
  UI.close(second)
  local expires = storage.ui_hidden[index].expires
  UI.expire_hidden(expires)
  assert(storage.ui_disposing[index] and storage.ui_hidden[2] and second.gui.screen.ssk_main)
  finish()
  step()
  assert(not screen.ssk_main and second.gui.screen.ssk_main and not storage.ui_disposing)
  UI.expire_hidden(expires + 60)
  step(3)
  assert(not second.gui.screen.ssk_main)
  assert_gone("Two players")
  UI.on_player_removed(2)
  game.players[2] = nil

  UI.close(p, true)
  Model.build, startup.value, game.get_player = old.build, old.renderer, old.get_player
  p.mod_settings[map_setting], p.mod_settings["ssk-detailed-sankey-ribbons"] = old.map, old.ribbons
  p.connected, p.display_resolution = old.connected, old.resolution
  storage.ui[index], game.tick = old.ui, old.tick
  print("SANKEY CACHE PASS: tab changes, background updates, hidden windows, reload, expiry and removal in both renderers")
end
