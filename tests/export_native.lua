-- Injected into a private mod copy by export_native.py. Clicks the real Export
-- controls through their handlers and records what the engine did with them.
-- Rates are the save's own recorded production; nothing is substituted.
local T = {}
local SK = require("scripts.sankey_ui")
local Sampler = require("scripts.sampler")
local Cells = require("scripts.cells")
local Config = require("scripts.export_native_config")
local loaded, Export = pcall(require, "scripts.export")
local ExportUI
if loaded then ExportUI = require("scripts.export_ui") -- It installs the message hook wrapped below.
else Export = nil end -- The build before this feature, for the Before images.
local clipboard = ExportUI and ExportUI.COPY_NAME and not Config.baseline

local printed, copied = {}, nil
if Export then
  local on_message = Export.on_message
  Export.on_message = function(player, caption)
    printed[#printed + 1] = caption
    if on_message then on_message(player, caption) end
  end
  if clipboard then
    local on_copy = Export.on_copy
    Export.on_copy = function(player, format, text)
      copied = text
      on_copy(player, format, text)
    end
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
  game.take_screenshot { player = player, path = "export-native/" .. name .. ".png", resolution = { Config.width, Config.height }, show_gui = true, force_render = true }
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

-- A cell of working assemblers, so its chart has several recipes.
local function make_cell(player, surface)
  local members, positions, count = {}, {}, 0
  for _, machine in ipairs(surface.find_entities_filtered {type = "assembling-machine", force = player.force, limit = 512}) do
    if machine.get_recipe() and count < (Config.baseline and 1 or 24) then
      local unit = machine.unit_number
      members[unit], positions[unit], count = machine, machine.position, count + 1
    end
  end
  assert(count > 0, "No working assembler was found for the selected-cell fixture")
  local cells = storage.production_cells
  local id = cells.next_id
  cells.records[id] = {id = id, name = "Circuit Line / #A", surface_index = surface.index, members = members, positions = positions}
  cells.next_id = id + 1
  Cells.reindex()
  return id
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
  if case.tab == "cells" then
    if Export and case.name == "cells" and not state.results.cell_id then
      state.results.cell_id = make_cell(player, game.get_surface(state.results.sidx))
    end
    us.cells = { mode = state.results.cell_id and case.name == "cells" and "capacity" or "measured",
      view = case.view, selected = case.name == "cells" and state.results.cell_id or nil }
  end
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
      if Config.flyouts_only and not Config.baseline and Config.width < 1000 then
        list[#list + 1] = { "flyout_bottom", case }
      end
      if not Config.baseline and not Config.flyouts_only then
        if clipboard and case.name == "sankey" then
          list[#list + 1] = { "copy", case, "chart:sankeymatic" }
          list[#list + 1] = { "copy_shot", case }
          list[#list + 1] = { "close_copy", case }
          list[#list + 1] = { "limit", case }
          list[#list + 1] = { "close_copy", case }
        elseif clipboard and case.name == "balance" then
          for _, id in ipairs({"graph:csv", "graph:json"}) do
            list[#list + 1] = { "copy", case, id }
            list[#list + 1] = { "close_copy", case }
          end
          list[#list + 1] = { "custom", case }
        end
        for _, id in ipairs(case.exports) do
          list[#list + 1] = { "export", case, id }
          list[#list + 1] = { "wait", case, id }
        end
        list[#list + 1] = { "saved", case }
        -- Last, so the factory runs as little as possible between the text formats.
        if case.exports[1] == "chart:png" then
          for _, style in ipairs(Config.styles) do
            list[#list + 1] = { "style", case, style }
            list[#list + 1] = { "wait", case, "chart:png" }
          end
          list[#list + 1] = { "default_style", case }
        end
        if Config.watermark_variants and case.name == "focus" then
          for _, variant in ipairs({ "custom", "off" }) do
            list[#list + 1] = { "watermark", case, variant }
            list[#list + 1] = { "watermark_shot", case, variant }
            for _, id in ipairs({ "chart:png", "chart:sankeymatic", "graph:json" }) do
              local request = { id = id, variant = variant }
              list[#list + 1] = { "watermark_export", case, request }
              list[#list + 1] = { "wait", case, id }
            end
          end
          list[#list + 1] = { "watermark", case, "default" }
        end
      end
    end
  end
  if Export and not Config.baseline and not Config.flyouts_only then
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
    if clipboard and not Config.flyouts_only and case == Config.cases[1] then
      local names = window(player).ssk_export.inner.names
      local edit = names.save_label.field
      edit.text = "BobAngel / ?"
      assert(UI.on_text_changed { player_index = player.index, element = edit })
      assert(names.file_name.field.text:find("^BobAngel_"), names.file_name.field.text)
    end
    return false
  end
  if clipboard and not Config.flyouts_only and case.name == "balance" then
    assert(window(player).ssk_export.inner.names.save_label.field.text == "BobAngel / ?", "Save label did not persist")
  end
  shoot(player, "flyout-" .. case.name)
  state.results.flyouts = true
  return true
end
function actions.flyout_bottom(_, player, state, case)
  local scroll = window(player).ssk_export.inner
  assert(scroll.type == "scroll-pane" and scroll.horizontal_scroll_policy == "never")
  if not state.flyout_scrolled then
    scroll.scroll_to_bottom()
    state.flyout_scrolled = true
    return false
  end
  shoot(player, "flyout-bottom-" .. case.name)
  state.flyout_scrolled = nil
  return true
end
-- An export is written as "source:format".
local function parts(id) return id:match("^(%w+):(%w+)$") end
local function option(player, source, format, action)
  return assert(find(window(player).ssk_export, function(e)
    return e.tags.ssk_ui == action and e.tags.source == source and e.tags.format == format
  end), "Missing " .. action .. " option " .. source .. ":" .. format)
end

local function copy_dialog(player)
  local dialog = assert(player.gui.screen[ExportUI.COPY_NAME], "Copy dialog did not open")
  local box = dialog.inner.contents
  assert(player.opened == dialog and box.read_only and not box.word_wrap, "Copy dialog does not own Escape or has wrong widget settings")
  assert(window(player).ssk_export, "Opening Copy closed the flyout")
  assert(box.text == copied, "Factorio changed the encoded text")
  return dialog
end

function actions.copy(UI, player, state, _, id)
  if not state.copy_tick then
    local source, format = parts(id)
    copied, printed, state.copy_tick = nil, {}, game.tick
    click(UI, player, option(player, source, format, "export_copy"))
    return false
  end
  assert(game.tick - state.copy_tick < 2400 and #printed == 0, "Copy failed: " .. serpent.line(printed))
  if storage.exports then return false end
  copy_dialog(player)
  local copies = state.results.copies or {}
  copies[id], state.results.copies = #copied, copies
  state.copy_tick = nil
  return true
end
function actions.copy_shot(_, player, _, case)
  copy_dialog(player)
  shoot(player, "copy-" .. case.name)
  return true
end
function actions.close_copy(UI, player)
  assert(UI.on_closed { player_index = player.index, element = copy_dialog(player) })
  assert(player.opened == window(player) and not player.gui.screen[ExportUI.COPY_NAME], "Escape did not restore the main window")
  return true
end
function actions.limit(_, player, state)
  local text = string.rep(string.rep("x", 99) .. "\n", Export.COPY_LIMIT / 100)
  Export.on_copy(player, "csv", text)
  copy_dialog(player)
  state.results.copy_limit_bytes = #text
  return true
end
function actions.custom(UI, player)
  local panel = window(player).ssk_export
  local file = panel.inner.names.file_name.field
  local suggested = file.text
  file.text = "temporary"
  click(UI, player, find(panel, function(e) return e.tags.ssk_ui == "export_reset" end))
  assert(file.text == suggested, "Reset did not restore the suggested name")
  file.text = "../Factory: Review?"
  return true
end

local function begin(player, state, case, id)
  state.export = { case = case.name, id = id, tick = game.tick, before = objects(), peak = 0 }
  printed = {}
end
local function choose_style(UI, player, style)
  local panel = window(player).ssk_export
  local picker = assert(find(panel, function(e) return e.tags.ssk_ui == "export_png_style" end), "No PNG style control")
  assert(picker.enabled, "The PNG style control is disabled")
  for i, name in ipairs(ExportUI.STYLES) do if name == style then picker.selected_index = i end end
  assert(UI.on_selection { player_index = player.index, element = picker })
  assert(Export.png_style(player.index) == style, "The PNG style was not saved")
end
-- Every style of a chart, through the real control and with its own file name.
function actions.style(UI, player, state, case, style)
  choose_style(UI, player, style)
  window(player).ssk_export.inner.names.file_name.field.text = "style-" .. case.name .. "-" .. style
  begin(player, state, case, "chart:png")
  state.export.style = style
  click(UI, player, option(player, "chart", "png", "export_file"))
  assert(storage.exports, "The export did not start")
  if style ~= "compact" and not state.saved_style then
    state.saved_style = true
    if not game.is_multiplayer() then game.auto_save("export-style-midway") end
  end
  return true
end
function actions.default_style(UI, player)
  choose_style(UI, player, "compact")
  click(UI, player, find(window(player).ssk_export, function(e) return e.tags.ssk_ui == "export_reset" end))
  return true
end

function actions.watermark(UI, player, _state, _case, variant)
  local names = window(player).ssk_export.inner.names
  local toggle, field = names.watermark_toggle, names.watermark_text
  toggle.state = variant ~= "off"
  assert(UI.on_checked { player_index = player.index, element = toggle } and field.enabled == toggle.state)
  if field.enabled then
    field.text = variant == "custom" and ('  ' .. Config.watermark_note .. '  ') or ""
    assert(UI.on_text_changed { player_index = player.index, element = field })
  end
  local enabled, text = Export.watermark(player.index)
  assert(enabled == toggle.state and text == (variant == "default" and "" or Config.watermark_note))
  return true
end

function actions.watermark_shot(_ui, player, _state, _case, variant)
  shoot(player, "watermark-" .. variant)
  return true
end

function actions.watermark_export(UI, player, state, case, request)
  local names = window(player).ssk_export.inner.names
  local source, format = parts(request.id)
  names.file_name.field.text = "watermark-" .. request.variant
  begin(player, state, case, request.id)
  state.export.watermark_variant = request.variant
  click(UI, player, option(player, source, format, "export_file"))
  assert(storage.exports, "The watermark export did not start")
  return true
end

function actions.export(UI, player, state, case, id)
  local source, format = parts(id)
  local button = option(player, source, format, "export_file")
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
  if storage.export_retired then
    run.cleanup_ticks = (run.cleanup_ticks or 0) + 1
    return false
  end
  if storage.exports then return false end
  run.after, run.ticks = objects(), game.tick - run.tick
  assert(run.after == run.before, "Temporary drawings were left behind: " .. run.before .. " -> " .. run.after)
  assert(format ~= "png" or run.peak > run.before, "The image drew nothing")
  assert(#printed == 1, "One confirmation per export")
  local message = printed[1]
  run.path = message[2]
  assert(message[1] == "production-flow.export-saved" and run.path, "Export failed: " .. serpent.line(message))
  if run.watermark_variant then
    assert(run.path:find("/watermark-" .. run.watermark_variant .. ".", 1, true), run.path)
  elseif run.style then
    assert(run.path:find("/style-", 1, true), run.path)
  elseif clipboard and run.case == "sankey" then
    assert(run.path:find("/BobAngel_full_sankey", 1, true) and run.path:match("_t%d+%."), run.path)
  elseif clipboard and run.case == "balance" then
    local source = parts(run.id)
    local suffix = (format == "csv" or format == "json") and (source == "balance" and "_table" or "_flow") or ""
    local extension = format == "sankeymatic" and "txt" or format
    assert(run.path == "script-output/production-flow/Factory-Review" .. suffix .. "." .. extension, run.path)
  elseif clipboard and run.case == "cells" then
    assert(run.path:find("_Circuit-Line-A-" .. state.results.cell_id .. "_", 1, true), run.path)
  end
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
    if Config.width < 1280 then player.mod_settings["ssk-allow-small-window"] = { value = true } end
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
    state.results.locale = player.locale
    state.results.multiplayer = game.is_multiplayer()
    helpers.write_file("export-native/results.json", helpers.table_to_json(state.results), false, player.index)
    log("EXPORT NATIVE PASS")
    T.finished, state.next_tick = true, math.huge
    return
  end
  if actions[step[1]](UI, player, state, step[2], step[3]) then
    local argument = type(step[3]) == "table" and step[3].id or step[3]
    log("EXPORT NATIVE STEP " .. state.step .. "/" .. #plan .. " " .. step[1] .. " " .. step[2].name .. " " .. (argument or ""))
    state.step, state.next_tick = state.step + 1, game.tick + ((step[1] == "export" or step[1] == "style") and 1 or 45)
  end
end

return T
