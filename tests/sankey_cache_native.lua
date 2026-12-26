-- Injected into a private mod copy by sankey_cache_native.py. No OS input.
-- Each phase runs in its own Factorio process against the previous phase's save.
local T = {}
local SK = require("scripts.sankey_ui")
local Sampler = require("scripts.sampler")
local mode = require("scripts.sankey_cache_mode")
local STORES = { "ui_hidden", "ui_disposing", "sk_parked", "sk_retired" }

local function say(text) log("CACHE NATIVE " .. text) end
local function handler(name, event) script.get_event_handler(defines.events[name])(event) end

local function find(e, predicate)
  if predicate(e) then return e end
  for _, child in ipairs(e.children) do
    local found = find(child, predicate)
    if found then return found end
  end
end
local function frame(p) return p.gui.screen.ssk_main end
local function open(p) local f = frame(p); return f ~= nil and f.visible end
local function panel(p) return frame(p).ssk_inner.ssk_tabs.content_sankey.ssk_chart end
local function canvas(p) return SK.scroll_pane(panel(p)).ssk_canvas end
local function loading(p)
  local c = panel(p)
  return not c.ssk_body.visible or (c.ssk_chart_drawing ~= nil and c.ssk_chart_drawing.visible)
end
local function widgets(e)
  local count = 1
  for _, child in ipairs(e.children) do count = count + widgets(child) end
  return count
end
local function objects() return #rendering.get_all_objects("production-flow") end
local function switch(p, id)
  local tabs = frame(p).ssk_inner.ssk_tabs
  for i, tab in ipairs(tabs.tags.ssk_tab_ids) do if tab == id then tabs.selected_tab_index = i end end
  handler("on_gui_selected_tab_changed", { element = tabs, player_index = p.index, name = 0, tick = game.tick })
  assert(storage.ui[p.index].tab_id == id)
end
local function toggle(p)
  handler("on_gui_click", { element = assert(find(p.gui.top, function(e) return e.name == "ssk_toggle" end)),
    player_index = p.index, name = 0, tick = game.tick })
end
local function shot(p, name)
  game.take_screenshot{ player = p, path = "sankey-cache/" .. mode.renderer .. "-" .. name .. ".png",
    resolution = { 1920, 1080 }, show_gui = true, force_render = true }
end
local function timed(name, fn)
  local timer = helpers.create_profiler()
  fn()
  timer.stop()
  log({ "", "CACHE TIMING ", name, " ", timer })
end
T.timed = timed

-- One engine-driven bench per recipe: infinity chest, inserter, assembler, inserter, void chest.
local function build(p, limit)
  local surface, force = p.surface, p.force
  force.research_all_technologies()
  surface.always_day = true
  local names = {}
  local categories = prototypes.entity["assembling-machine-3"].crafting_categories
  for name, recipe in pairs(prototypes.recipe) do
    local usable = not recipe.hidden and not recipe.parameter and #recipe.ingredients > 0 and force.recipes[name].enabled
    for _, list in ipairs({ recipe.ingredients, recipe.products }) do
      for _, material in pairs(list) do usable = usable and material.type == "item" end
    end
    local fits = false
    for category in pairs(categories) do
      local ok, has = pcall(function() return recipe.has_category(category) end)
      if not ok then has = recipe.category == category end
      fits = fits or has
    end
    if usable and fits then names[#names + 1] = name end
  end
  table.sort(names)
  while #names > limit do names[#names] = nil end
  local columns = 8
  local tiles = {}
  local rows = math.ceil(#names / columns)
  surface.request_to_generate_chunks({ 0, 0 }, 4)
  surface.force_generate_chunk_requests()
  for x = -45, 45 do for y = -45, rows * 3 - 30 do tiles[#tiles + 1] = { name = "refined-concrete", position = { x, y } } end end
  for _, e in ipairs(surface.find_entities_filtered{ area = { { -46, -46 }, { 46, rows * 3 - 29 } } }) do
    if e.type ~= "character" then e.destroy() end
  end
  surface.set_tiles(tiles)
  local function make(name, x, y, extra)
    local spec = { name = name, position = { x, y }, force = force, raise_built = true }
    for key, value in pairs(extra or {}) do spec[key] = value end
    return assert(surface.create_entity(spec), name .. " could not be placed")
  end
  for index, name in ipairs(names) do
    local x = -40 + ((index - 1) % columns) * 9 + 0.5
    local y = -40 + math.floor((index - 1) / columns) * 3 + 0.5
    local source = make("infinity-chest", x, y)
    for i, item in pairs(prototypes.recipe[name].ingredients) do
      source.set_infinity_container_filter(i, { index = i, name = item.name, count = 400, mode = "at-least" })
    end
    local machine = make("assembling-machine-3", x + 3, y)
    machine.set_recipe(name)
    local sink = make("infinity-chest", x + 6, y)
    sink.remove_unfiltered_items = true
    make("bulk-inserter", x + 1, y, { direction = defines.direction.west })
    make("bulk-inserter", x + 5, y, { direction = defines.direction.west })
  end
  for column = 0, columns do
    for row = 0, math.ceil(rows * 3 / 16) do make("substation", -41 + column * 9, -40 + row * 16) end
  end
  make("electric-energy-interface", -44, -43).electric_buffer_size = 1e12
  local power = surface.find_entities_filtered{ name = "electric-energy-interface" }[1]
  power.power_production, power.energy = 1e10, 1e12
  make("substation", -41, -44)
  say("BUILT recipes=" .. #names)
end

local function check_clean(p, why)
  assert(not frame(p), why .. ": the window still exists")
  for _, field in ipairs(STORES) do assert(storage[field] == nil, why .. ": leaked storage." .. field) end
  assert(objects() == 0, why .. ": leaked rendering objects")
  for _, child in ipairs(p.gui.screen.children) do
    assert(not child.name:find("^ssk_"), why .. ": leaked " .. child.name)
  end
end

local function describe(p, name)
  local us = storage.ui[p.index]
  local st = storage.sk_render[p.index]
  say(name .. " canvas=" .. #canvas(p).children .. " window=" .. widgets(frame(p)) .. " objects=" .. objects()
    .. " paths=" .. #st.paths .. " oversized=" .. tostring(us.oversized))
end

local steps = {}
-- A step returns true to run again next tick, or the delay before the next step.
steps.first = {
  function(p) build(p, mode.recipes); game.speed = 20; return 3600 end,
  function(p, s, UI)
    game.speed = 1
    settings.get_player_settings(p)["ssk-live-sankey-overview"] = { value = true }
    if mode.bypass then settings.global["ssk-bypass-sankey-size-limit"] = { value = true } end
    toggle(p)
    assert(open(p))
    local us = storage.ui[p.index]
    us.period, us.chart_zoom, us.show_labels = 60, 1.5, true
    frame(p).ssk_window_bar.ssk_period_picker.selected_index = 1
    timed("first open", function() switch(p, "sankey") end)
    assert(SK.draw_pending(p.index) and loading(p), "The factory must be large enough for the loading bar")
    s.started = game.tick
    return 2
  end,
  function(p, s) shot(p, "01-first-drawing"); return 1 end,
  function(p, s)
    if SK.draw_pending(p.index) or SK.retiring and SK.retiring(p.index) then return true end
    say("FIRST DRAWING ticks=" .. game.tick - s.started)
    describe(p, "CHART")
    local us, best = storage.ui[p.index], nil
    for key, visual in pairs(storage.sk_render[p.index].node_visuals) do
      if key:find("^item/") and visual.icon and (not best or key < best) then best = key end
    end
    us.sel = best
    SK.focus_state(us).focus, SK.balance_state(us).focus = best, best
    local v = us.chart_viewport
    assert(SK.pan_to(p, panel(p), us, v.max_x * 0.4, v.max_y * 0.5))
    script.get_event_handler("ssk-sankey-page-right"){ player_index = p.index, element = nil }
    return 30
  end,
  function(p, s, UI)
    -- Redraw once with the selection, so every later comparison has one stable chart.
    UI.refresh(p, false, false, true, true)
    return 1
  end,
  function(p, s, UI)
    if SK.draw_pending(p.index) then return true end
    shot(p, "02-finished")
    s.canvas, s.view = canvas(p), storage.ui[p.index].chart_viewport
    s.x, s.y = s.view and s.view.x, s.view and s.view.y
    return 10
  end,
  function(p, s) timed("leave to Balance", function() switch(p, "balance") end); return 10 end,
  function(p, s) shot(p, "03-balance"); return 5 end,
  function(p, s)
    timed("return to Full Sankey", function() switch(p, "sankey") end)
    s.returned = game.tick
    if not mode.before then
      assert(not loading(p) and canvas(p) == s.canvas and not SK.draw_pending(p.index), "Returning redrew the chart")
    else say("BEFORE RETURN loading=" .. tostring(loading(p))) end
    return 1
  end,
  function(p, s) shot(p, "04-returned"); return 5 end,
  function(p, s)
    if SK.draw_pending(p.index) then return true end
    say("RETURN SETTLED ticks=" .. (mode.before and game.tick - s.returned or 0))
    if mode.before then
      toggle(p)
      s.phase_after = "before-close"
    end
    return 5
  end,
  function(p, s)
    if not mode.before then return 0 end
    timed("reopen", function() toggle(p) end)
    s.returned = game.tick
    say("BEFORE REOPEN loading=" .. tostring(loading(p)))
    return 1
  end,
  function(p, s)
    if not mode.before then return 0 end
    shot(p, "07-reopened")
    return 1
  end,
  function(p, s)
    if not mode.before then return 0 end
    if SK.draw_pending(p.index) then return true end
    say("REOPEN SETTLED ticks=" .. game.tick - s.returned)
    game.auto_save("cache-old-open")
    s.stop = true
    return 5
  end,
  -- Rapid clicking: one tab change every two ticks, watched on every tick.
  function(p, s)
    s.clicks = (s.clicks or 0) + 1
    s.watch = true
    local order = { "balance", "sankey", "focus", "sankey", "cells", "sankey", "balance", "focus", "cells", "sankey" }
    switch(p, order[(s.clicks - 1) % #order + 1])
    assert(s.canvas.valid)
    if s.clicks < 40 then return -2 end
    s.watch = nil
    assert(storage.ui[p.index].tab_id == "sankey" and canvas(p) == s.canvas and not loading(p))
    assert(s.view.x == s.x and s.view.y == s.y and storage.ui[p.index].chart_viewport == s.view, "Scroll position lost")
    say("RAPID CLICKS PASS " .. s.clicks)
    return 2
  end,
  function(p, s) shot(p, "05-after-rapid-clicks"); return 5 end,
  -- An outdated chart updates behind the visible one.
  function(p, s) switch(p, "balance"); return 420 end,
  function(p, s)
    -- Stop a tenth of the factory so its measured rates really change.
    local machines = p.surface.find_entities_filtered{ name = "assembling-machine-3" }
    for i = 1, #machines, 10 do machines[i].disabled_by_script = true end
    return 400
  end,
  function(p, s)
    timed("return with outdated chart", function() switch(p, "sankey") end)
    assert(not loading(p) and canvas(p) == s.canvas)
    -- An oversized chart keeps its documented manual refresh.
    assert(SK.draw_pending(p.index) == not storage.ui[p.index].oversized, "The outdated chart must update in the background")
    s.watch, s.returned = true, game.tick
    return 2
  end,
  function(p, s) shot(p, "06-updating-behind"); return 1 end,
  function(p, s)
    if SK.draw_pending(p.index) then return true end
    s.watch = nil
    say("BACKGROUND UPDATE ticks=" .. game.tick - s.returned .. " replaced=" .. tostring(canvas(p) ~= s.canvas))
    s.thumbs = {}
    for _, name in ipairs({ "ssk_scroll_thumb_x", "ssk_scroll_thumb_y" }) do
      local thumb = p.gui.screen[name]
      s.thumbs[name] = thumb and { thumb.location.x, thumb.location.y }
    end
    s.location = frame(p).location
    return 1
  end,
  -- Save with the kept chart behind another tab.
  function(p, s) if SK.retiring(p.index) then return true end; s.canvas = canvas(p); s.objects = objects(); switch(p, "balance"); return 5 end,
  function(p, s) game.auto_save("cache-parked"); return 60 end,
  function(p, s) switch(p, "sankey"); assert(canvas(p) == s.canvas and not loading(p)); return 5 end,
  -- The same event as Esc: the engine closes the opened window.
  function(p, s)
    assert(p.opened == frame(p))
    frame(p).location = { 40, 30 }
    timed("hide", function() p.opened = nil end)
    assert(not open(p) and frame(p) and p.opened == nil and storage.ui_hidden[p.index])
    assert(not p.gui.screen.ssk_scroll_thumb_x and not p.gui.screen.ssk_scroll_thumb_y)
    s.reads = 0
    return 30
  end,
  function(p, s) shot(p, "07-closed"); return 5 end,
  function(p, s)
    timed("reopen", function() toggle(p) end)
    assert(open(p) and p.opened == frame(p) and canvas(p) == s.canvas and not loading(p), "Reopening redrew the chart")
    return 1
  end,
  function(p, s) shot(p, "08-reopened"); return 8 end,
  function(p, s)
    local now = frame(p).location
    assert(math.abs(now.x - s.location.x) <= 1 and math.abs(now.y - s.location.y) <= 1,
      "Reopening must center the window: " .. serpent.line(now) .. serpent.line(s.location))
    for name, place in pairs(s.thumbs) do
      local thumb = assert(p.gui.screen[name])
      assert(math.abs(thumb.location.x - place[1]) <= 1 and math.abs(thumb.location.y - place[2]) <= 1, "Misplaced " .. name)
    end
    toggle(p)
    assert(not open(p) and frame(p))
    return 5
  end,
  function(p, s) s.stop = true; game.auto_save("cache-hidden"); return 5 end,
}

steps.reload = {
  function(p, s)
    -- Already past deserialization and on_load: check what came back.
    assert(not open(p) and frame(p) and frame(p).valid and storage.ui_hidden[p.index].us == storage.ui[p.index])
    assert(storage.ui_hidden[p.index].expires > game.tick and s.canvas.valid and canvas(p) == s.canvas)
    assert(objects() == s.objects, "Saved rendering objects changed")
    say("LOADED HIDDEN ticks left=" .. storage.ui_hidden[p.index].expires - game.tick)
    timed("reopen after load", function() toggle(p) end)
    assert(open(p) and canvas(p) == s.canvas and not loading(p), "The loaded save redrew the chart")
    s.watch = true
    return 2
  end,
  function(p, s) shot(p, "09-reopened-after-load"); return 1 end,
  function(p, s)
    if SK.draw_pending(p.index) or SK.retiring(p.index) then return true end
    s.watch = nil
    describe(p, "AFTER LOAD")
    local us = storage.ui[p.index]
    local key
    for k, visual in pairs(storage.sk_render[p.index].node_visuals) do
      if visual.icon and visual.icon.visible and k ~= us.sel and (not key or k < key) then key = k end
    end
    handler("on_gui_click", { element = storage.sk_render[p.index].node_visuals[key].icon, player_index = p.index,
      name = 0, tick = game.tick, button = defines.mouse_button_type.left, alt = false, control = false, shift = false })
    assert(us.sel == key, "The loaded chart must still respond to clicks")
    local render = storage.sk_render[p.index]
    assert(canvas(p) == s.canvas and not SK.draw_pending(p.index) and render.selected == key
      and render.node_visuals[key].icon.toggled, "Selection after load must update the saved chart in place")
    return 5
  end,
  function(p, s) if SK.draw_pending(p.index) or SK.retiring(p.index) then return true end; return 5 end,
  function(p, s)
    toggle(p)
    s.expires = storage.ui_hidden[p.index].expires
    game.speed = 20
    return s.expires - game.tick - 5
  end,
  function(p, s)
    assert(frame(p) and storage.ui_hidden[p.index], "The window expired early")
    game.speed = 1
    return 1
  end,
  function(p, s)
    if storage.ui_hidden then
      assert(game.tick < s.expires + 600, "The housekeeping event missed the expiry")
      return true
    end
    s.expired = game.tick
    -- Save halfway through the bounded cleanup as well.
    if frame(p) then game.auto_save("cache-disposing") end
    return 1
  end,
  function(p, s)
    if frame(p) then return true end
    say("EXPIRY after=" .. s.expired - s.expires .. " disposal ticks=" .. game.tick - s.expired)
    check_clean(p, "Expiry")
    return 5
  end,
  function(p, s) shot(p, "10-expired"); s.stop = true; game.auto_save("cache-expired"); return 5 end,
}

steps.expired = {
  function(p, s) check_clean(p, "Reloaded after expiry"); toggle(p); assert(open(p)); return 1 end,
  function(p, s) if SK.draw_pending(p.index) then return true end; return 20 end,
  function(p, s) shot(p, "11-opened-after-expiry"); return 5 end,
  function(p, s) toggle(p); return 5 end,
  function(p, s)
    assert(frame(p) and not open(p))
    handler("on_player_left_game", { player_index = p.index, name = 0, tick = game.tick })
    check_clean(p, "Player left")
    game.auto_save("cache-left")
    s.stop = true
    return 5
  end,
}

-- A save made halfway through the cleanup finishes it after loading.
steps.disposing = {
  function(p, s) assert(not open(p)); s.count = 0; return 1 end,
  function(p, s)
    if frame(p) then s.count = s.count + 1; assert(s.count < 600); return true end
    check_clean(p, "Interrupted cleanup")
    s.stop = true
    return 5
  end,
}

steps.parked = {
  function(p, s)
    assert(open(p) and storage.ui[p.index].tab_id == "balance" and storage.sk_parked[p.index] and s.canvas.valid)
    switch(p, "sankey")
    assert(canvas(p) == s.canvas and not loading(p) and not storage.sk_parked)
    return 3
  end,
  function(p, s) shot(p, "12-returned-after-load"); s.stop = true; return 10 end,
}

-- on_configuration_changed ran before the first tick.
steps.upgrade = {
  function(p, s)
    if mode.from_open then assert(open(p)) else check_clean(p, "Configuration change"); toggle(p) end
    assert(open(p))
    return 1
  end,
  function(p, s)
    if SK.draw_pending(p.index) then return true end
    shot(p, "13-" .. mode.label)
    return 5
  end,
  function(p, s)
    toggle(p)
    assert(frame(p) and not open(p))
    s.stop = true
    game.auto_save("cache-" .. mode.label)
    return 10
  end,
}
-- The released code loading a save with a hidden window.
steps.downgrade = {
  function(p, s) assert(frame(p) and frame(p).visible, "The released version rebuilds its window"); return 1 end,
  function(p, s)
    if SK.draw_pending(p.index) then return true end
    switch(p, "balance"); switch(p, "sankey"); toggle(p)
    assert(not frame(p))
    toggle(p)
    assert(frame(p))
    s.stop = true
    game.auto_save("cache-downgrade")
    return 10
  end,
}

-- Benchmarks have no connected player. The same save runs with its hidden window
-- kept, destroyed at the start, or destroyed in a single step when it would expire.
local perf = {}
local function measure(UI)
  local p = game.get_player(1)
  if perf.done then return end
  if not perf.started then
    perf.started = game.tick
    assert(frame(p) and not open(p) and storage.ui_hidden, "The benchmark needs a hidden window")
    say("PERF WINDOW widgets=" .. widgets(frame(p)) .. " objects=" .. objects() .. " left="
      .. storage.ui_hidden[p.index].expires - game.tick)
    if mode.perf == "destroyed" then UI.discard_all_hidden(); check_clean(p, "Benchmark"); perf.done = true end
  elseif mode.perf == "oneshot" and game.tick == perf.started + 3000 then
    say("PERF EXPIRED offset=" .. game.tick - perf.started)
    UI.discard_all_hidden()
    say("PERF CLEAN offset=" .. game.tick - perf.started)
    perf.done = true
  elseif not storage.ui_hidden then
    if not perf.expired then
      perf.expired = game.tick
      say("PERF EXPIRED offset=" .. game.tick - perf.started)
    end
    if not frame(p) then
      check_clean(p, "Benchmark expiry")
      say("PERF CLEAN offset=" .. game.tick - perf.started)
      perf.done = true
    end
  end
end

function T.tick(UI)
  if mode.perf then return measure(UI) end
  local p = game.get_player(1)
  if not (p and p.connected) then return end
  if p.controller_type == defines.controllers.cutscene then p.exit_cutscene(); return end
  local s = storage.sankey_cache_native
  if not s or s.run ~= mode.run then
    s = s or {}
    s.run, s.step, s.next, s.stop, s.watch = mode.run, 1, game.tick + 5, nil, nil
    storage.sankey_cache_native = s
    return
  end
  if s.watch and open(p) and storage.ui[p.index].tab_id == "sankey" then
    assert(not loading(p), "The loading bar appeared")
    assert(#canvas(p).children > 0, "An empty chart was shown")
  end
  if game.tick < s.next then return end
  local list = steps[mode.phase]
  if s.stop then
    if not s.done then s.done = true; say("PASS " .. mode.phase) end
    return
  end
  local wait = list[s.step](p, s, UI)
  if wait == true then s.next = game.tick + 1; return end
  if wait < 0 then s.next = game.tick - wait; return end
  s.step, s.next, s.done = s.step + 1, game.tick + wait, nil
end

function T.init()
  if remote.interfaces.freeplay then
    remote.call("freeplay", "set_skip_intro", true)
    remote.call("freeplay", "set_disable_crashsite", true)
  end
end
return T
