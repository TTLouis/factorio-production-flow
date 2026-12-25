-- Injected into a private mod copy by export_native.py. Clicks the real Export
-- controls through their handlers and records what the engine did with them.
-- Rates are the save's own recorded production; nothing is substituted.
local T = {}
local SK = require("scripts.sankey_ui")
local Sampler = require("scripts.sampler")
local Config = require("scripts.export_native_config")
local loaded, Export = pcall(require, "scripts.export")
if loaded then require("scripts.export_ui") -- It installs the message hook wrapped below.
else Export = nil end -- The build before this feature, for the Before images.

local printed = {}
if Export then
  local on_message = Export.on_message
  Export.on_message = function(player, caption)
    printed[#printed + 1] = caption
    if on_message then on_message(player, caption) end
  end
end

local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local hit = find(child, predicate)
    if hit then return hit end
  end
end
local function window(player) return player.gui.screen.ssk_main end
local function click(UI, player, element)
  assert(UI.on_click { element = assert(element, "Missing control"), player_index = player.index, button = defines.mouse_button_type.left,
    shift = false, control = false, alt = false } ~= nil or true)
end
local function shoot(player, name)
  game.take_screenshot { player = player, path = "export-native/" .. name .. ".png", resolution = { 1920, 1080 }, show_gui = true, force_render = true }
end
local function objects() return #rendering.get_all_objects(script.mod_name) end
local function busiest(sidx, period)
  local best, name = 0, nil
  for key, node in pairs(Sampler.rates(sidx, period).nodes) do
    local both = math.min(node.prod, node.cons)
    if key:find("^item/") and both > best then best, name = both, key end
  end
  return name
end

local function open(UI, player, state, case)
  UI.open(player)
  local us = storage.ui[player.index]
  us.tab_id, us.live, us.period = case.tab, false, Config.period
  us.view, us.preset, us.sel, us.hidden, us.layout_snapshot = "detail", "all", nil, {}, nil
  us.layout, us.bal_filter, us.bal_mode = case.layout or "clean", "all", case.mode
  if state.focus then
    SK.focus_state(us).focus = state.focus
    SK.balance_state(us).focus = state.focus
  end
  if case.tab == "cells" then us.cells = { mode = "measured", view = case.view } end
  if state.surface then us.surface = state.surface end
  UI.open(player)
end

-- A step returns true when it is finished; the next starts a second later, so
-- each screenshot shows a settled window.
local function steps()
  local list = {}
  for _, case in ipairs(Config.cases) do
    list[#list + 1] = { "open", case }
    list[#list + 1] = { "window", case }
    if Export then
      list[#list + 1] = { "flyout", case }
      for _, id in ipairs(case.exports) do
        list[#list + 1] = { "export", case, id }
        list[#list + 1] = { "wait", case, id }
      end
      list[#list + 1] = { "saved", case }
    end
  end
  if Export then
    local chart
    for _, case in ipairs(Config.cases) do if not chart and case.exports[1] == "chart:png" then chart = case end end
    if chart then
      list[#list + 1] = { "open", chart }
      list[#list + 1] = { "paused", chart }
      list[#list + 1] = { "wait", chart, "chart:png" }
    end
  end
  return list
end

local actions = {}
function actions.open(UI, player, state, case)
  if not state.opened then
    state.opened = true
    open(UI, player, state, case)
  end
  if SK.draw_pending and SK.draw_pending(player.index) then return false end
  state.opened = nil
  return true
end
function actions.window(_, player, _, case) shoot(player, "window-" .. case.name); return true end
function actions.flyout(UI, player, state, case)
  if not window(player).ssk_export then
    click(UI, player, window(player).ssk_window_bar.ssk_export_button)
    assert(window(player).ssk_export, "The flyout did not open")
    return false
  end
  shoot(player, "flyout-" .. case.name)
  return true
end
-- An export is written as "source:format".
local function parts(id) return id:match("^(%w+):(%w+)$") end
local function begin(player, state, case, id)
  state.export = { case = case.name, id = id, tick = game.tick, before = objects(), peak = 0 }
  printed = {}
end
function actions.export(UI, player, state, case, id)
  local source, format = parts(id)
  local button = assert(find(window(player).ssk_export, function(e) return e.tags.source == source and e.tags.format == format end),
    "Missing option " .. id)
  assert(button.enabled, "Disabled option " .. id .. " in " .. case.name)
  begin(player, state, case, id)
  click(UI, player, button)
  assert(storage.exports, "The export did not start")
  -- Saving while a job is unfinished proves its state can be stored.
  if format == "png" and not state.saved_midway then
    state.saved_midway = true
    if not game.is_multiplayer() then game.auto_save("export-midway") end
  end
  return true
end
function actions.wait(_, player, state)
  local run = state.export
  run.peak = math.max(run.peak, objects())
  local job = storage.exports and storage.exports[player.index]
  local _, format = parts(run.id)
  local phase = job and job[format] and job[format].phase
  if phase then run[phase .. "_ticks"] = (run[phase .. "_ticks"] or 0) + 1 end
  assert(game.tick - run.tick < 2400, "The export did not finish")
  if storage.exports then return false end
  run.after, run.ticks = objects(), game.tick - run.tick
  assert(run.after == run.before, "Temporary drawings were left behind: " .. run.before .. " -> " .. run.after)
  assert(format ~= "png" or run.peak > run.before, "The image drew nothing")
  assert(#printed == 1, "One confirmation per export")
  local message = printed[1]
  run.path = message[2]
  assert(message[1] == "production-flow.export-saved" and run.path, "Export failed: " .. serpent.line(message))
  run.canvas_chunks = 0
  local canvas = game.get_surface("ssk-canvas")
  if canvas then for _ in canvas.get_chunks() do run.canvas_chunks = run.canvas_chunks + 1 end end
  state.results.exports[#state.results.exports + 1] = run
  return true
end
function actions.saved(_, player, _, case) shoot(player, "saved-" .. case.name); return true end
function actions.paused(UI, player, state, case)
  begin(player, state, { name = "paused" }, "chart:png")
  game.tick_paused = true
  Export.run(player, storage.ui[player.index], "chart", "png")
  state.results.paused_objects = objects() - state.export.before
  -- No tick runs now, so count translated strings instead and then resume.
  state.resume = 60
  player.request_translation { "gui.ok" }
  return true
end

function T.translated(e)
  local state = storage.export_native
  if not state or not state.resume then return end
  local player = game.get_player(e.player_index)
  state.resume = state.resume - 1
  state.results.paused_objects = math.max(state.results.paused_objects, objects() - state.export.before)
  if state.resume > 0 then player.request_translation { "gui.ok" }
  else state.resume, game.tick_paused = nil, false end
end

function T.init() end
function T.unpause() end
function T.tick(UI)
  local player = game.connected_players[1]
  if not player or T.finished then return end
  local state = storage.export_native
  if not state then
    state = { step = 1, next_tick = game.tick + 180, results = { exports = {} } }
    storage.export_native = state
    if player.cheat_mode ~= nil and player.opened then player.opened = nil end
    if game.tick_paused then game.tick_paused = false end
  end
  if game.tick < state.next_tick then return end
  if not state.focus then
    local best = -1
    for _, surface in pairs(game.surfaces) do
      local count = 0
      if surface.name ~= "ssk-canvas" then
        for _ in pairs(Sampler.rates(surface.index, Config.period).nodes) do count = count + 1 end
      end
      if count > best then best, state.surface, state.results.sidx = count, surface.name, surface.index end
    end
    state.focus = Config.focus or busiest(state.results.sidx, Config.period)
    local _, seconds = Sampler.rates(state.results.sidx, Config.period)
    state.results.surface, state.results.focus, state.results.materials = state.surface, state.focus, best
    state.results.recorded_seconds = Sampler.coverage and Sampler.coverage(state.results.sidx, Config.period) or seconds
  end
  local plan = steps()
  local step = plan[state.step]
  if not step then
    state.results.player, state.results.scale = player.name, player.display_scale
    state.results.multiplayer = game.is_multiplayer()
    helpers.write_file("export-native/results.json", helpers.table_to_json(state.results), false, player.index)
    log("EXPORT NATIVE PASS")
    T.finished, state.next_tick = true, math.huge
    return
  end
  if actions[step[1]](UI, player, state, step[2], step[3]) then
    log("EXPORT NATIVE STEP " .. state.step .. "/" .. #plan .. " " .. step[1] .. " " .. step[2].name .. " " .. (step[3] or ""))
    state.step, state.next_tick = state.step + 1, game.tick + (step[1] == "export" and 1 or 45)
  end
end

return T
