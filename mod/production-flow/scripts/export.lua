local Themes = require("shared.export_themes")
-- Exports of the open view: the whole chart as a PNG or a SankeyMATIC diagram,
-- and its data as CSV or JSON.
--
-- Everything here runs identically on every peer. Only the exporting player's
-- machine writes a file: take_screenshot and write_file both name that player,
-- and a headless server neither renders nor receives one.
--
-- An image is drawn with rendering objects on the hidden chart surface, far
-- below the live charts and visible only to the exporting player. The engine
-- draws them without generating or charting any chunks there, so exporting never
-- grows the save. A job in storage carries the work across ticks:
--   layout -> collect -> translate -> finish -> paint -> capture -> hold
local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")
local View = require("scripts.view")
local CellsUI = require("scripts.cells_ui")
local Canvas = require("scripts.canvas")
local Geometry = require("scripts.ribbon_geometry")
local RecipeDetails = require("scripts.recipe_details")
local Scene = require("scripts.export_scene")
local Csv = require("scripts.export_csv")
local Json = require("scripts.export_json")
local Matic = require("scripts.export_sankeymatic")
local Su = require("scripts.surfaces")
local Sampler = require("scripts.sampler")
local Transfers = require("scripts.transfers")
local SERockets = require("scripts.se_rockets")

local Export = {}

Export.FOLDER = "production-flow/"
-- Bound the amount of text Factorio has to lay out and select in one widget.
Export.COPY_LIMIT = 200000
-- A player can have one unfinished export of each format.
local FORMATS = { "png", "sankeymatic", "csv", "json" }
local EXTENSIONS = { png = "png", sankeymatic = "txt", csv = "csv", json = "json" }
local ENCODERS = { sankeymatic = Matic.encode, csv = Csv.encode, json = Json.encode }
local PICTURE, TABLE = { "png", "sankeymatic" }, { "csv", "json" }
-- What a chart's PNG shows beside the flows. A player's choice; nil is the first.
Export.STYLES = { "compact", "cards", "tier_legend" }
local PX = 1 / 32
-- Live cameras use y = 0 and y = 8192, with redraw buffers above each band.
-- PNGs start at y = 65536 and extend downward, at x = 0.
Export.ORIGIN_Y = 65536
local PAINT_PER_TICK, DESTROY_PER_TICK = 150, 150
-- A client on a server returns its names in one batch, seconds later for a long
-- table. A player who leaves ends the job, so this limit is only a safeguard.
local TRANSLATION_TICKS = 1800
-- A client that is catching up takes its screenshot late, so the drawing stays
-- for a second. Leave enough lifetime for the paint, hold and cleanup batches.
local HOLD_TICKS, LIFETIME_TICKS = 60, 3600
local ZOOM, MIN_ZOOM = 2, 1
local COLLECT_PER_TICK, TRANSLATE_PER_TICK, FINISH_PER_TICK = 48, 256, 48
-- Engine limits: 16384 px per side, or 8192 px with antialiasing. Antialiased
-- images render at twice their size, so large ones use the plain mode.
local SMOOTH_SIDE, MAX_SIDE, MAX_PIXELS = 4096, 16384, 2 ^ 26

---------------------------------------------------------------------------
-- what the open view can export
---------------------------------------------------------------------------
local LAYOUT_FIELDS = { "colors", "pos", "gpos", "lpos", "hidden", "collapsed", "overview_open" }
local HEAVY_FIELDS = { "fx", "bal_fx", "cells", "transfers", "se_logistics", "transport_history", "chart_viewport" }

-- Building a layout records its order and colours, so exports use a copy.
local function chart_copy(us)
  local copy = {}
  for key, value in pairs(us) do copy[key] = value end
  for _, key in ipairs(HEAVY_FIELDS) do copy[key] = nil end
  for _, key in ipairs(LAYOUT_FIELDS) do
    if type(us[key]) == "table" then
      copy[key] = {}
      for k, v in pairs(us[key]) do copy[key][k] = v end
    end
  end
  return copy
end

local function chart_source(us)
  if us.tab_id == "sankey" then return us end
  if us.tab_id == "focus" then return SK.focus_state(us) end
  if us.tab_id == "balance" and not (us.bal_electricity_selected or us.bal_cell_power_selected) and (us.bal_mode or "flow") == "flow" then
    return SK.balance_state(us)
  end
  if us.tab_id == "cells" and us.cells and us.cells.chart and (us.cells.view or "flow") == "flow" then return us.cells.chart end
end

-- A table skips the layout, which is what normally colours the nodes.
local function color_nodes(L, chart)
  local shown = chart.color_mode == "contrast" and chart.colors or {}
  if chart.color_mode == "contrast" then chart.color_mode = nil end
  View.assign_colors(L, chart)
  for _, n in pairs(L.nodes) do n.color = shown[n.base or n.key] or n.color end
  for _, link in ipairs(L.links) do
    if link.mining and link.a.mining_target == link.b.key then link.a.color = link.b.color end
  end
end

local function build_chart(player, us, options)
  local source = chart_source(us)
  if not source then return end
  if source.view == "focus" and not source.focus then return end
  local chart, graph = chart_copy(source), nil
  chart.sidx, chart.period, chart.basis = us.sidx, us.period, "measured"
  SK.defaults(chart)
  if us.tab_id == "cells" then
    us.cells.period, us.cells.sidx = us.period, us.sidx
    chart.split_raw, chart.is_cell_chart = false, true
    graph = CellsUI.graph(us.cells)
    if CellsUI.mode(us.cells) == "capacity" then chart.basis = "full_speed" end
  end
  if chart.basis == "measured" then
    local period = us.period or Sampler.DEFAULT_PERIOD
    if graph then chart.recorded_seconds = graph.seconds
    else chart.recorded_seconds = math.min(period, Sampler.coverage(us.sidx, period)) end
  else
    chart.recorded_seconds = nil
  end
  -- A table holds every material once, without the image's size limit.
  if options.table then chart.split_raw, chart.every_node = false, true end
  local L = View.build(player, chart, source.export_width or 1600, source.export_height or 800, graph, false, options.defer)
  if L and options.defer and options.defer.request and options.table then color_nodes(L, chart) end
  return L and next(L.nodes) and L or nil, chart
end

local function material_label(key)
  return key and SK.chart.name({ key = key }) or nil
end

-- The parts of a file name: the view, then the material or cell it shows.
local function view_name(us)
  if us.tab_id == "sankey" then return "full_sankey" end
  if us.tab_id == "focus" then return "focus", us.fx and us.fx.focus end
  if us.tab_id == "balance" then
    return "balance", not us.bal_electricity_selected and us.bal_fx and us.bal_fx.focus or nil
  end
  if us.tab_id == "cells" then return "cells", us.cells and us.cells.selected and tostring(us.cells.selected) or nil end
  return "transfers"
end

local function show_title(us)
  if us.tab_id == "sankey" then return Loc("ui-full-sankey") end
  if us.tab_id == "cells" then
    local record = us.cells.selected and ForceScope.data().production_cells.records[us.cells.selected]
    return Loc.join(Loc("cells-tab"), " · ", record and record.name or Loc("cells-all"))
  end
  local state = us.tab_id == "focus" and us.fx or us.bal_fx
  return Loc.join(us.tab_id == "focus" and Loc("ui-focus") or Loc("ui-balance"), " · ", material_label(state.focus))
end

-- Each row is one source of data and the formats it can be saved in:
-- {source, label, formats, enabled, reason}.
function Export.options(us)
  local rows = {}
  local function add(source, formats, label, enabled, reason)
    rows[#rows + 1] = { source = source, formats = formats, label = label, enabled = enabled ~= false, reason = reason }
  end
  local source = chart_source(us)
  local ready = source ~= nil and (source.view ~= "focus" or source.focus ~= nil)
  add("chart", PICTURE, Loc("export-chart"), ready, source and Loc("export-pick-material") or Loc("export-no-chart"))
  if us.tab_id == "balance" then
    local grid = us.bal_electricity_selected or us.bal_cell_power_selected
    if us.bal_mode == "history" then
      local power_only = us.bal_history_power_only
      local available = not grid and not power_only and us.bal_fx ~= nil and us.bal_fx.focus ~= nil
      local reason = power_only and Loc("balance-cell-history-power-unavailable")
        or grid and Loc("export-no-data") or Loc("export-pick-material")
      add("history", TABLE, Loc("export-history-data"), available, reason)
    else
      add("graph", TABLE, Loc("export-graph-data"), ready, grid and Loc("export-no-data") or Loc("export-pick-material"))
    end
    add("balance", TABLE, Loc("export-balance-table"))
  elseif us.tab_id == "transfers" then
    add("transfers", TABLE, Loc("export-transfer-data"))
  elseif us.tab_id == "cells" and us.cells and us.cells.view == "history" then
    add("history", TABLE, Loc("export-history-data"), CellsUI.selected_history_material(us.cells) ~= nil, Loc("export-no-data"))
  elseif us.tab_id == "cells" and CellsUI.rail_view(us.cells or {}) then
    add("trains", TABLE, Loc("export-train-data"))
  else
    add("graph", TABLE, Loc("export-graph-data"), ready, source and Loc("export-pick-material") or Loc("export-no-data"))
  end
  return rows
end

Export.THEMES = Themes.IDS

function Export.png_theme(index)
  return Themes.resolve(storage.export_png_themes and storage.export_png_themes[index]).id
end

function Export.set_png_theme(index, id)
  local themes = storage.export_png_themes or {}
  local selected = Themes.resolve(id).id
  themes[index] = selected ~= Themes.DEFAULT and selected or nil
  storage.export_png_themes = next(themes) and themes or nil
end

function Export.png_style(index)
  return storage.export_png_styles and storage.export_png_styles[index] or Export.STYLES[1]
end

function Export.set_png_style(index, style)
  local styles = storage.export_png_styles or {}
  styles[index] = style ~= Export.STYLES[1] and style or nil
  storage.export_png_styles = next(styles) and styles or nil
end

function Export.watermark(index)
  local saved = storage.export_watermarks and storage.export_watermarks[index]
  if saved then return saved.enabled, saved.text end
  return true, ""
end

local function clean_watermark(text)
  -- Match UTF-8 characters so the limit never cuts a character in half.
  text = text:gsub("\194[\128-\160]", " "):gsub("\226\128[\168\169]", " ")
    :gsub("[%c%s]+", " "):gsub("^ ", ""):gsub(" $", "")
  local count = 0
  for start in text:gmatch("()[^\128-\191][\128-\191]*") do
    if count == 120 then return (text:sub(1, start - 1):gsub(" $", "")) end
    count = count + 1
  end
  return text
end

function Export.set_watermark(index, enabled, text)
  text = clean_watermark(text)
  local watermarks = storage.export_watermarks or {}
  if enabled and text == "" then watermarks[index] = nil
  else watermarks[index] = { enabled = enabled, text = text } end
  storage.export_watermarks = next(watermarks) and watermarks or nil
end

local function watermark_caption(text)
  if text == nil then return nil end
  local credit = Loc("export-watermark-credit")
  return text == "" and credit or Loc("export-watermark-note", credit, text)
end

---------------------------------------------------------------------------
-- files
---------------------------------------------------------------------------
-- Keep names portable: ASCII letters, digits, "-" and "_" only, so a surface or
-- platform name can never add a folder, a reserved character or "..".
function Export.sanitize(name)
  name = name:gsub("[^a-zA-Z0-9%-_]+", "-"):gsub("%-+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  return name:sub(1, 48)
end

function Export.suggested_name(us, save_label, content)
  local view, subject = view_name(us)
  if content == "table" then
    subject = nil -- It lists every material.
  elseif view == "cells" and subject then
    local cells = ForceScope.data().production_cells
    local record = cells and cells.records[us.cells.selected]
    local name = Export.sanitize(record and record.name or "")
    subject = name ~= "" and (name .. "-" .. subject) or subject
  elseif subject then
    subject = Export.sanitize((subject:gsub("^%a+/", "")))
  end
  local surface = game.surfaces[us.sidx]
  local parts = {}
  local label = Export.sanitize(save_label or "")
  if label ~= "" then parts[#parts + 1] = label end
  parts[#parts + 1] = view
  if content then parts[#parts + 1] = content end
  if subject and subject ~= "" then parts[#parts + 1] = subject end
  local place = surface and Export.sanitize(Su.label(surface)) or ""
  parts[#parts + 1] = place ~= "" and place or "surface-" .. tostring(us.sidx)
  parts[#parts + 1] = string.format("%.0f", (us.period or Sampler.DEFAULT_PERIOD) / 60) .. "min"
  return table.concat(parts, "_")
end

local DEVICES = { CON = true, PRN = true, AUX = true, NUL = true }

function Export.path(us, content, extension, names)
  local custom = Export.sanitize(names and names.custom or "")
  local base
  if custom == "" then
    base = Export.suggested_name(us, names and names.label, content) .. "_t" .. string.format("%.0f", game.tick)
  else
    base = custom
    -- Balance can export two different CSVs or JSONs from the same panel.
    if content and us.tab_id == "balance" and (extension == "csv" or extension == "json") then base = base .. "_" .. content end
    local upper = base:upper()
    if DEVICES[upper] or upper:match("^COM[1-9]$") or upper:match("^LPT[1-9]$") then base = "_" .. base end
  end
  return Export.FOLDER .. base .. "." .. extension
end

local function message(player, caption)
  player.print(caption)
  if Export.on_message then Export.on_message(player, caption) end
end

local function report(player, path)
  message(player, Loc("export-saved", Loc.join("script-output/", path)))
end

---------------------------------------------------------------------------
-- jobs
---------------------------------------------------------------------------
local function retire(index, objects)
  if not objects or #objects == 0 then return end
  local retired = storage.export_retired
  if not retired then
    storage.export_retired = { [index] = objects }
    return
  end
  local list = retired[index]
  if list then
    for _, object in ipairs(objects) do list[#list + 1] = object end
  else
    retired[index] = objects
  end
end

local function destroy_drawing(id)
  -- Configuration changes may retire handles saved by the previous release.
  local object = id
  if type(id) == "number" then object = rendering.get_object_by_id(id) end
  if object and object.valid then object.destroy() end
end

local function drain_player_retired(index, limit)
  local retired = storage.export_retired
  local list = retired and retired[index]
  if not list then return 0 end
  local last = #list
  local stop = limit >= last and 1 or last - limit + 1
  for i = last, stop, -1 do
    destroy_drawing(list[i])
    list[i] = nil
  end
  local removed = last - stop + 1
  if #list == 0 then
    retired[index] = nil
    if not next(retired) then storage.export_retired = nil end
  end
  return removed
end

local function drain_retired(limit)
  local retired = storage.export_retired
  if not retired then return end
  local indices = {}
  for index in pairs(retired) do indices[#indices + 1] = index end
  table.sort(indices)
  local remaining = limit
  for _, index in ipairs(indices) do
    if remaining <= 0 then break end
    remaining = remaining - drain_player_retired(index, remaining)
  end
end

local function remove(index, format)
  local jobs = storage.exports and storage.exports[index]
  if not jobs or not jobs[format] then return end
  retire(index, jobs[format].objects)
  jobs[format] = nil
  if not next(jobs) then storage.exports[index] = nil end
  if not next(storage.exports) then storage.exports = nil end
end

-- Drops every unfinished export of a player and schedules its drawings for cleanup.
function Export.cancel(index)
  for _, format in ipairs(FORMATS) do remove(index, format) end
end

function Export.cancel_copy(index)
  for _, format in ipairs(FORMATS) do
    local jobs = storage.exports and storage.exports[index]
    if jobs and jobs[format] and jobs[format].copy then remove(index, format) end
  end
end

function Export.cancel_all()
  for _, jobs in pairs(storage.exports or {}) do
    for _, job in pairs(jobs) do
      for _, id in ipairs(job.objects or {}) do destroy_drawing(id) end
    end
  end
  storage.exports = nil
  drain_retired(math.huge)
end

local function cancel_matching(matches)
  for index, jobs in pairs(storage.exports or {}) do
    for format, job in pairs(jobs) do
      if matches(job) then remove(index, format) end
    end
  end
end

function Export.on_forces_merged(source_index, destination_index)
  cancel_matching(function(job) return job.force_index == source_index or job.force_index == destination_index end)
end

function Export.on_surface_deleted(surface_index)
  local surface = game.surfaces[surface_index]
  if surface and surface.name == Canvas.SURFACE then Export.cancel_all(); return end
  cancel_matching(function(job) return job.source_surface == surface_index end)
end

local function translate(job, strings)
  job.phase, job.strings, job.submit = "translate", strings, 1
  job.translated, job.pending, job.waiting = {}, {}, 0
end

local function submit_translations(player, job)
  local batch = {}
  local last = math.min(#job.strings, job.submit + (game.tick_paused and #job.strings or TRANSLATE_PER_TICK) - 1)
  for i = job.submit, last do batch[#batch + 1] = job.strings[i] end
  if #batch > 0 then
    for i, id in pairs(player.request_translations(batch) or {}) do
      job.pending[id] = job.submit + i - 1
      job.waiting = job.waiting + 1
    end
  end
  job.submit = last + 1
  if last == #job.strings then job.deadline = game.tick + TRANSLATION_TICKS end
end

-- Fit the whole chart into one image. Zoom only drops below 2 for charts that
-- would exceed the engine's screenshot size.
function Export.resolution(w, h)
  local zoom = math.min(ZOOM, MAX_SIDE / w, MAX_SIDE / h, math.sqrt(MAX_PIXELS / (w * h)))
  local width, height = math.floor(w * zoom + 0.001), math.floor(h * zoom + 0.001)
  return { math.max(1, width), math.max(1, height) }, zoom, width <= SMOOTH_SIDE and height <= SMOOTH_SIDE
end

-- Tiles are row-major and share exact edges at one output pixel per layout pixel.
function Export.tiles(w, h)
  if w * MIN_ZOOM <= MAX_SIDE and h * MIN_ZOOM <= MAX_SIDE and w * h * MIN_ZOOM ^ 2 <= MAX_PIXELS then
    local resolution, zoom, anti_alias = Export.resolution(w, h)
    return { { x = 0, y = 0, w = w, h = h, resolution = resolution, zoom = zoom, anti_alias = anti_alias } }
  end
  local tiles = {}
  local tile_w = math.min(MAX_SIDE, w)
  local tile_h = math.min(MAX_SIDE, math.floor(MAX_PIXELS / (tile_w * MIN_ZOOM ^ 2)))
  for y = 0, h - 1, tile_h do
    for x = 0, w - 1, tile_w do
      local width, height = math.min(tile_w, w - x), math.min(tile_h, h - y)
      tiles[#tiles + 1] = { x = x, y = y, w = width, h = height, resolution = { width * MIN_ZOOM, height * MIN_ZOOM },
        zoom = MIN_ZOOM, anti_alias = width <= SMOOTH_SIDE and height <= SMOOTH_SIDE }
    end
  end
  return tiles
end

-- Shapes lie on the ground layer, so icons and then text draw above them.
local function paint(player, job, limit)
  local scene, surface = job.scene, Canvas.surface()
  local players = { player.index }
  local shapes, sprites, texts = scene.shapes, scene.sprites, scene.texts
  local count = #shapes + #sprites + #texts
  job.tiles = job.tiles or Export.tiles(scene.w, scene.h)
  job.ttl = job.ttl or math.max(LIFETIME_TICKS,
    math.ceil(count / PAINT_PER_TICK) + #job.tiles + HOLD_TICKS + math.ceil(count / DESTROY_PER_TICK) + 1)
  local function at(x, y) return { (x - scene.x) * PX, Export.ORIGIN_Y + (y - scene.y) * PX } end
  local function keep(object) if object then job.objects[#job.objects + 1] = object.id end end
  local last = math.min(job.next + limit - 1, count)
  for i = job.next, last do
    local shape, sprite = shapes[i], sprites[i - #shapes]
    if shape and shape.pieces then
      local vertices = {}
      for j, point in ipairs(Geometry.mesh(shape.pieces)) do vertices[j] = at(point[1], point[2]) end
      if #vertices >= 3 then
        keep(rendering.draw_polygon { surface = surface, players = players, vertices = vertices, color = shape.color,
          draw_on_ground = true, time_to_live = job.ttl })
      end
    elseif shape then
      keep(rendering.draw_rectangle { surface = surface, players = players, filled = true, color = shape.color,
        left_top = at(shape.x, shape.y), right_bottom = at(shape.x + shape.w, shape.y + shape.h),
        draw_on_ground = true, time_to_live = job.ttl })
    elseif sprite then
      keep(rendering.draw_sprite { surface = surface, players = players, sprite = sprite.sprite, target = at(sprite.x, sprite.y),
        sprite_width = sprite.size * PX, sprite_height = sprite.size * PX, time_to_live = job.ttl })
    else
      local text = texts[i - #shapes - #sprites]
      keep(rendering.draw_text { surface = surface, players = players, text = text.text, target = at(text.x, text.y),
        color = text.color, font = text.font, scale = text.size / Scene.FONTS[text.font], alignment = text.align or "left",
        vertical_alignment = "middle", use_rich_text = not text.literal, time_to_live = job.ttl })
    end
  end
  job.next = last + 1
  return job.next > count
end

local function capture(player, job)
  local i = job.tile or 1
  local tile, total = job.tiles[i], #job.tiles
  local base = job.path:sub(1, -5)
  local path = total == 1 and job.path or base .. "_part" .. i .. ".png"
  game.take_screenshot { by_player = player, surface = Canvas.surface(), resolution = tile.resolution, zoom = tile.zoom,
    position = { (tile.x + tile.w / 2) * PX, Export.ORIGIN_Y + (tile.y + tile.h / 2) * PX }, path = path,
    show_gui = false, show_entity_info = false, show_cursor_building_preview = false, hide_clouds = true, hide_fog = true,
    anti_alias = tile.anti_alias, daytime = 0, force_render = true }
  if i < total then
    job.tile = i + 1
  else
    job.tiles, job.phase, job.release = nil, "hold", game.tick + HOLD_TICKS
    if total == 1 then report(player, path)
    else message(player, Loc("export-saved-parts", total, "script-output/" .. base .. "_part1.png", "script-output/" .. path)) end
  end
end

local function begin_scene(player, job)
  local setting = player.mod_settings["ssk-return-direction-markers"]
  local scene = Scene.build(job.layout, job.chart, job.title, job.subtitle, setting and setting.value, job.style,
    watermark_caption(job.watermark), job.theme, not game.tick_paused)
  job.layout, job.chart, job.request, job.watermark = nil, nil, nil, nil
  if not scene then return false end
  job.scene = scene
  if scene.collection then job.phase = "collect"
  else translate(job, Scene.strings(scene)) end
  return true
end

local function waiting_for_canvas(index, job)
  -- Each player's drawings are visible only to that player. A new PNG waits
  -- only until that player's own retired drawings have cleared the origin.
  return job.phase == "paint" and job.next == 1 and storage.export_retired ~= nil and storage.export_retired[index] ~= nil
end

-- One bounded step. Returns true when the job is finished.
local function step(player, job)
  if job.phase == "layout" then
    if View.step_layout(job.layout, job.chart, job.request) then return not begin_scene(player, job) end
  elseif job.phase == "collect" then
    if Scene.collect_step(job.scene, COLLECT_PER_TICK) then translate(job, Scene.strings(job.scene)) end
  elseif job.phase == "translate" then
    if not job.deadline then
      submit_translations(player, job)
      return false
    end
    if job.waiting > 0 and game.tick < job.deadline then return false end
    if job.data then
      local notes, first = {}, job.first_note or 0
      for i = 1, job.notes or 0 do notes[i] = job.translated[first + i] or false end
      local text = ENCODERS[job.format](job.data, job.translated, notes)
      if job.copy then
        if #text > Export.COPY_LIMIT then message(player, Loc("export-copy-too-large"))
        elseif Export.on_copy then Export.on_copy(player, job.format, text) end
      else
        helpers.write_file(job.path, text, false, player.index)
        report(player, job.path)
      end
      return true
    end
    job.finish = Scene.begin_finish(job.scene, job.translated, job.strings)
    job.scene, job.pending, job.translated, job.strings = nil, nil, nil, nil
    job.phase = "finish"
  elseif job.phase == "finish" then
    job.scene = Scene.finish_step(job.finish, FINISH_PER_TICK)
    if job.scene then
      job.finish = nil
      job.phase, job.next, job.objects = "paint", 1, {}
    end
  elseif job.phase == "paint" then
    if not waiting_for_canvas(player.index, job) and paint(player, job, PAINT_PER_TICK) then
      job.scene, job.phase = nil, "capture"
      capture(player, job)
    end
  elseif job.phase == "capture" then
    capture(player, job)
  elseif job.phase == "hold" then
    return game.tick >= job.release
  end
  return false
end

local function job_force(player, job)
  if not player or player.connected == false then return end
  local force = ForceScope.view(player)
  if force and force.valid ~= false and force.index == job.force_index then return force end
end

local function advance(index, format)
  local jobs = storage.exports and storage.exports[index]
  local job = jobs and jobs[format]
  if not job then return end
  local player = game.get_player(index)
  local force = job_force(player, job)
  if not force or ForceScope.run(force, step, player, job) ~= false then remove(index, format) end
end

function Export.on_tick()
  if not storage.exports and not storage.export_retired then return end
  drain_retired(DESTROY_PER_TICK)
  if not storage.exports then return end
  local indices = {}
  for index in pairs(storage.exports) do indices[#indices + 1] = index end
  table.sort(indices)
  for _, index in ipairs(indices) do
    for _, format in ipairs(FORMATS) do
      if storage.exports and storage.exports[index] and storage.exports[index][format] then advance(index, format) end
    end
  end
end

-- No ticks run while a scenario or command holds the game paused. Clear this
-- player's retired drawings first so a paused export never stalls or overlaps.
local function finish_paused(index, format)
  while game.tick_paused do
    local jobs = storage.exports and storage.exports[index]
    local job = jobs and jobs[format]
    if not job or job.phase == "hold" or (job.phase == "translate" and job.deadline and job.waiting > 0) then return end
    if waiting_for_canvas(index, job) then drain_player_retired(index, math.huge) end
    advance(index, format)
  end
end

function Export.on_string_translated(e)
  local jobs = storage.exports and storage.exports[e.player_index]
  if not jobs then return end
  for _, format in ipairs(FORMATS) do
    local job = jobs[format]
    local i = job and job.pending and job.pending[e.id]
    if i then
      if not job_force(game.get_player(e.player_index), job) then
        remove(e.player_index, format)
        return true
      end
      job.pending[e.id] = nil
      job.waiting = job.waiting - 1
      if e.translated then job.translated[i] = e.result end
      finish_paused(e.player_index, format)
      return true
    end
  end
end

local function start(player, format, job)
  storage.exports = storage.exports or {}
  storage.exports[player.index] = storage.exports[player.index] or {}
  storage.exports[player.index][format] = job
  finish_paused(player.index, format)
end

-- Files still to be written; a held drawing already has its image.
function Export.pending(index)
  for _, job in pairs(storage.exports and storage.exports[index] or {}) do
    if job.phase ~= "hold" then return true end
  end
  return false
end

local function table_data(player, us, source)
  if source == "balance" then return Csv.balance(player, us) end
  if source == "history" then
    if us.tab_id == "cells" and us.cells and us.cells.view == "history" then
      local key = CellsUI.selected_history_material(us.cells)
      local cells = ForceScope.data().production_cells
      local record = key and cells and cells.records[us.cells.selected]
      return record and Csv.history(us, key, record, { exclusive = false })
    end
    local id = us.bal_cell_entries and us.bal_history_cell_id
    local cells = id and ForceScope.data().production_cells
    local record = cells and cells.records[id] or nil
    return Csv.history(us, us.bal_fx.focus, record)
  end
  if source == "trains" then return Csv.trains(us) end
  if source == "transfers" then
    if us.transport_history then return Csv.transport_history(player, us) end
    if SERockets.available() and not Transfers.available() then return Csv.se_transfers(player, us) end
    return Csv.platform(player, us)
  end
  -- Skipping the layout keeps a large factory's table quick to build.
  local L, chart = build_chart(player, us, { table = true, defer = us.tab_id == "sankey" and { nodes = 0, links = 0 } or nil })
  return L and Csv.graph(L, chart) or nil
end

-- The surface, and the period the rates cover.
local function show_subtitle(us, basis, recorded_seconds)
  local period = us.period or Sampler.DEFAULT_PERIOD
  local rates = basis == "full_speed" and Loc("cells-mode-capacity")
    or Loc("ui-recorded", Sampler.duration(recorded_seconds or 0), Sampler.duration(period))
  return Loc.join(Su.rich(game.surfaces[us.sidx]), " · ", rates)
end

local function run_table(player, us, source, format, job, names)
  local data = table_data(player, us, source)
  if not data or #data.rows == 0 or format == "sankeymatic" and not Matic.drawable(data) then return false end
  local content = format == "sankeymatic" and "sankeymatic" or source == "balance" and "table"
    or source == "graph" and us.tab_id == "balance" and "flow" or (source == "history" or source == "trains") and source or nil
  job.data, job.format, job.source_surface = data, format, data.surface
  if not job.copy then job.path = Export.path(us, content, EXTENSIONS[format], names) end
  data.view, data.subject, data.tick = view_name(us), content ~= "table" and select(2, view_name(us)) or nil, game.tick
  local strings = Csv.strings(data)
  if format == "sankeymatic" then
    local notes = Matic.notes(show_title(us), show_subtitle(us, data.basis, data.recorded_seconds), watermark_caption(job.watermark))
    job.first_note, job.notes = #strings, #notes
    for _, note in ipairs(notes) do strings[#strings + 1] = note end
  end
  if format == "json" or format == "sankeymatic" then data.watermark = job.watermark end
  job.watermark = nil
  translate(job, strings)
  return true
end

local function run_image(player, us, job, names)
  local defer = not game.tick_paused and { nodes = 60, links = 120 } or nil
  local L, chart = build_chart(player, us, { defer = defer })
  if not L then return false end
  job.layout, job.chart, job.path = L, chart, Export.path(us, nil, "png", names)
  job.source_surface = us.sidx
  job.style = Export.png_style(player.index)
  job.theme = Export.png_theme(player.index)
  if L.details then
    if job.style ~= "compact" then
      RecipeDetails.snapshot_machines(L.details)
      L.details.members = nil
    else
      L.details = nil
    end
  end
  job.title, job.subtitle = show_title(us), show_subtitle(us, chart.basis, chart.recorded_seconds)
  if defer and defer.request then
    job.phase, job.request = "layout", defer.request
    return true
  end
  return begin_scene(player, job)
end

-- Starts one export of the open view, with an optional clipboard destination.
function Export.run(player, us, source, format, names, copy)
  if copy and not ENCODERS[format] then return false end
  local allowed = false
  for _, row in ipairs(Export.options(us)) do
    for _, candidate in ipairs(row.formats) do
      allowed = allowed or row.enabled and row.source == source and candidate == format
    end
  end
  if not allowed then return false end
  if storage.exports and storage.exports[player.index] and storage.exports[player.index][format] then
    message(player, Loc("export-busy"))
    return false
  end
  local enabled, text = Export.watermark(player.index)
  local job = { tick = game.tick, copy = copy or nil, watermark = enabled and text or nil, force_index = ForceScope.view(player).index }
  local started
  if format == "png" then started = run_image(player, us, job, names)
  else started = run_table(player, us, source, format, job, names) end
  if not started then message(player, Loc("export-empty")); return false end
  if copy then Export.cancel_copy(player.index) end
  start(player, format, job)
  return true
end

return Export
