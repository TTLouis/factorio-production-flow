local ForceScope = require("scripts.force_scope")
local Cells = require("scripts.cells")
local Outlines = require("scripts.cell_outlines")
local Flow = require("scripts.cell_flow")
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")
local Sampler = require("scripts.sampler")
local Su = require("scripts.surfaces")
local RateUI = require("scripts.cell_rate_ui")
local RailUI = require("scripts.cell_rail_ui")

local UI = {}
UI.SHOW_RATE_CALCULATOR = false
-- Vanilla tab strip and its top content padding, as on the Balance tab.
local TAB_HEADER = 48
local VIEW_PADDING = 8
local MAP_BAR = 40
local SIDEBAR_WIDTH, ACTION_SIZE, SPLIT_GAP = 260, 28, 8
local WIDE_SIDEBAR_MIN_CONTENT = 820
UI.ZOOM_MIN, UI.ZOOM_MAX = 0.05, 2

-- Centre and size (tiles) of the area the cells' machines cover.
function UI.area(...)
  local x1, y1, x2, y2
  for _, record in ipairs({ ... }) do
    for unit, p in pairs(record.positions or {}) do
      local entity = record.members[unit]
      if entity and entity.valid then p = entity.position end
      x1, y1 = math.min(x1 or p.x, p.x), math.min(y1 or p.y, p.y)
      x2, y2 = math.max(x2 or p.x, p.x), math.max(y2 or p.y, p.y)
    end
  end
  if not x1 then return end
  return { x = (x1 + x2) / 2, y = (y1 + y2) / 2 }, x2 - x1 + 6, y2 - y1 + 6
end

-- Fitting never zooms in past normal map scale; the slider goes further.
UI.FIT_MAX = 1
-- The fitted view leaves some room around the machines.
UI.FIT_MARGIN = 0.8
-- Each move button shifts the view by this share of the visible map.
UI.PAN_STEP = 1 / 8

local function clamp_zoom(zoom) return math.max(UI.ZOOM_MIN, math.min(UI.ZOOM_MAX, zoom)) end

-- The Map tab's view of the selected cell, or of every listed cell for All.
-- It is fitted to the machines' current positions on each refresh; once the
-- player zooms or moves, their view is kept until Fit or a surface change.
function UI.map_view(state, records, ids)
  local key = state.selected or (state.scope and ("scope-" .. state.scope) or "all")
  local chosen = {}
  if state.selected then chosen[1] = records[state.selected]
  else for _, id in ipairs(ids) do chosen[#chosen + 1] = records[id] end end
  local center, w, h = UI.area(table.unpack(chosen))
  if not center then state.fitted = nil; return end
  local cam_w, cam_h = state.map_w or 600, state.map_h or 400
  local fitted = { key = key, x = center.x, y = center.y, surface = chosen[1].surface_index,
    zoom = clamp_zoom(UI.FIT_MARGIN * math.min(UI.FIT_MAX, cam_w / (w * 32), cam_h / (h * 32))) }
  state.fitted = fitted
  local own = state.maps and state.maps[key]
  if own and own.surface == fitted.surface then return own end
  if own then state.maps[key] = nil end
  return fitted
end

-- The player's own view of the shown cell, started from the fitted one.
function UI.own_view(state)
  local key = state.selected or (state.scope and ("scope-" .. state.scope) or "all")
  state.maps = state.maps or {}
  local fitted = state.fitted
  if not state.maps[key] and fitted and fitted.key == key then
    state.maps[key] = { x = fitted.x, y = fitted.y, surface = fitted.surface, zoom = fitted.zoom }
  end
  return state.maps[key]
end

-- Where the Map tab is looking now.
function UI.current_view(state)
  local key = state.selected or (state.scope and ("scope-" .. state.scope) or "all")
  local fitted = state.fitted
  return state.maps and state.maps[key] or (fitted and fitted.key == key and fitted or nil)
end

-- Ensures a map view and cell outlines exist even when jumping from the Flow sub-tab.
function UI.jump_target(player, state)
  local records = Flow.records()
  local ids
  if state.ids then
    ids = {}
    for _, id in ipairs(state.ids) do
      if records[id] then ids[#ids + 1] = id end
    end
  else
    ids = Flow.ids(state.sidx, state.scope)
  end
  local view = UI.map_view(state, records, ids)
  local shown = state.selected and records[state.selected] and { state.selected } or ids
  if view and #shown > 0 then
    Outlines.show(player, records, shown)
  end
  return view
end

-- Moves the view a small step of the visible map in a direction.
function UI.pan(state, dx, dy)
  local view = UI.own_view(state)
  if not view then return end
  view.x = view.x + dx * (state.map_w or 600) / (32 * view.zoom) * UI.PAN_STEP
  view.y = view.y + dy * (state.map_h or 400) / (32 * view.zoom) * UI.PAN_STEP
end

function UI.zoom(state, zoom)
  local view = UI.own_view(state)
  if view then view.zoom = clamp_zoom(zoom) end
  return view
end

function UI.fit(state)
  if state.maps then state.maps[state.selected or (state.scope and ("scope-" .. state.scope) or "all")] = nil end
end

local function map_button(bar, sprite, tooltip, tags)
  return bar.add { type = "sprite-button", style = "tool_button", sprite = sprite, tooltip = tooltip, tags = tags }
end

-- The selected cell's subdivision and Delete actions in the Flow and Map toolbars.
local function cell_actions(bar, edit_name, delete_name)
  bar.add { type = "sprite-button", name = edit_name .. "_subdivide", style = "tool_button",
    sprite = "utility/add", tooltip = Loc("cells-add-subdivision"), tags = { ssk_ui = "cell_subdivide" } }
  bar.add { type = "sprite-button", name = delete_name, style = "tool_button_red",
    sprite = "utility/trash", tooltip = Loc("cells-delete"), tags = { ssk_ui = "cell_delete" } }
end

local function build_map(map, width, height)
  local bar = map.add { type = "frame", name = "ssk_cell_map_bar", style = "subheader_frame", direction = "horizontal" }
  bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
  bar.add { type = "label", name = "ssk_cell_map_heading", style = "subheader_caption_label" }
  bar.add { type = "empty-widget" }.style.horizontally_stretchable = true
  bar.add { type = "label", caption = Loc("machine-status-zoom") }
  local slider = bar.add { type = "slider", name = "ssk_cell_map_zoom", minimum_value = UI.ZOOM_MIN,
    maximum_value = UI.ZOOM_MAX, value = 0.5, value_step = 0.05, tags = { ssk_ui = "cell_map_zoom" } }
  slider.style.width = math.max(80, math.min(160, width - 460))
  for _, move in ipairs({ { "left", -1, 0 }, { "up", 0, -1 }, { "down", 0, 1 }, { "right", 1, 0 } }) do
    map_button(bar, "utility/hint_arrow_" .. move[1], Loc("cells-map-move"),
      { ssk_ui = "cell_map_pan", dx = move[2], dy = move[3] })
  end
  map_button(bar, "utility/center", Loc("cells-map-fit"), { ssk_ui = "cell_map_fit" })
  map_button(bar, "utility/map", Loc("cells-jump"), { ssk_ui = "cell_jump" }).name = "ssk_cell_jump_button"
  cell_actions(bar, "ssk_cell_map_edit", "ssk_cell_map_delete")
  local camera = map.add { type = "camera", name = "ssk_cell_camera", position = { 0, 0 }, surface_index = 1, zoom = 0.5 }
  camera.style.width, camera.style.height = width, height - MAP_BAR
end

-- The compact grid reserves space for the limiting icon, material and machine adjustment.
UI.RATIO_MIN = 328
local RATIO_NUMBER_W, RATIO_CHANGE_W, RATIO_GAP, RATIO_LANE = 52, 84, 4, 12
local RATIO_TOTAL_W = 72
-- The Balance table's rate format and status colours, so values read the same.
local SURPLUS, DEFICIT = "0.5,0.9,0.5", "1,0.45,0.4"

local function ratio_fmt(x)
  local a = math.abs(x)
  if a >= 1000000 then return Loc("balance-m", string.format("%.2f", a / 1000000)) end
  if a >= 10000 then return Loc("balance-k", string.format("%.1f", a / 1000)) end
  if a >= 100 then return string.format("%.0f", a) end
  if a >= 10 then return string.format("%.1f", a) end
  if a >= 1 then return string.format("%.2f", a) end
  if a > 0 and a < 0.001 then return "<0.001" end
  return string.format("%.3f", a)
end

local function ratio_signed(x, exact)
  local value = exact and string.format("%.3f", math.abs(x)) or ratio_fmt(x)
  if x == 0 then return value end
  return Loc("balance-formatted", x < 0 and DEFICIT or SURPLUS, Loc.join(x < 0 and "−" or "+", value))
end

local function material_name(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  local prototype = kind and prototypes[kind] and prototypes[kind][name]
  return Loc.join("[" .. kind .. "=" .. name .. "] ", prototype and prototype.localised_name or name)
end

local function prototype_name(kind, name)
  local prototype = name and prototypes[kind][name]
  local icon = name and "[" .. kind .. "=" .. name .. "]" or ""
  return Loc.join(icon, " ", prototype and prototype.localised_name or name or "")
end

local function ratio_label(parent, caption, width, tooltip, style)
  local label = parent.add { type = "label", caption = caption, tooltip = tooltip, style = style }
  if width then
    label.style.width = width
    label.style.horizontal_align = "right"
  end
  return label
end

-- What the line's adjustment says, and the tooltip that explains it.
local function ratio_change(line)
  local exact = line.per_machine and string.format("%.3f", line.per_machine)
  local machine, recipe = prototype_name("entity", line.entity), prototype_name("recipe", line.recipe)
  local icons = (line.entity and "[entity=" .. line.entity .. "]" or "") .. (line.recipe and "[recipe=" .. line.recipe .. "]" or "")
  if line.status == "balanced" then
    return Loc("cells-ratio-balanced"), Loc("cells-ratio-balanced-tip")
  elseif not line.change then
    return "—", Loc("cells-ratio-no-maker-tip")
  elseif line.change > 0 then
    return Loc.join("+", tostring(line.change), " ", icons), Loc("cells-ratio-add-tip", line.change, machine, recipe, exact)
  elseif line.change < 0 then
    return Loc.join("−", tostring(-line.change), " ", icons), Loc("cells-ratio-remove-tip", -line.change, machine, recipe, exact)
  end
  return Loc("cells-ratio-under-one"), Loc("cells-ratio-under-one-tip", machine, recipe, exact)
end

-- Identifies what the list shows, so refreshes that change nothing keep its scroll.
local function ratio_signature(ratio, width)
  local parts = { tostring(width), tostring(ratio.limiting and ratio.limiting.key), tostring(ratio.limiting_fraction) }
  for _, line in ipairs(ratio.lines) do
    for _, field in ipairs({ "key", "made", "used", "net", "status", "entity", "recipe", "per_machine", "change", "limiting" }) do
      parts[#parts + 1] = tostring(line[field])
    end
  end
  for _, list in ipairs({ ratio.outputs, ratio.inputs }) do
    parts[#parts + 1] = "|"
    for _, entry in ipairs(list) do
      parts[#parts + 1] = table.concat({ entry.key, tostring(entry.rate), tostring(entry.intermediate) }, ":")
    end
  end
  return table.concat(parts, ",")
end

local function ratio_section(content, caption)
  local heading = content.add { type = "label", style = "caption_label", caption = caption }
  heading.style.top_margin = 4
  return heading
end

-- The cell's net imports or exports at full speed.
local function ratio_totals(content, entries, inner, output)
  if #entries == 0 then
    content.add { type = "label", style = "grey_label", caption = Loc("cells-ratio-none") }
    return
  end
  local grid = content.add { type = "table", column_count = 2, style = "table" }
  grid.style.horizontal_spacing, grid.style.vertical_spacing = RATIO_GAP, 2
  for _, entry in ipairs(entries) do
    local caption, tooltip = material_name(entry.key), nil
    if entry.intermediate then
      tooltip = Loc(output and "cells-ratio-surplus-export" or "cells-ratio-shortfall-import")
      if not output then caption = Loc.join("[img=utility/warning_icon] ", caption) end
    end
    -- Rates line up under the intermediates' Net column.
    local name = grid.add { type = "label", caption = caption, tooltip = tooltip }
    name.style.width = math.max(80, inner - RATIO_CHANGE_W - RATIO_TOTAL_W - 2 * RATIO_GAP)
    ratio_label(grid, Loc("rate-per-second", ratio_fmt(entry.rate)), RATIO_TOTAL_W,
      Loc("rate-per-second", string.format("%.3f", entry.rate)))
  end
end

function UI.render_ratio(body, ratio, width, height, state)
  local signature = ratio_signature(ratio, width)
  local panel = body.ssk_cell_ratio
  if panel and state.ratio_signature == signature then
    panel.style.height = height
    return panel
  end
  if not panel then
    panel = body.add { type = "frame", name = "ssk_cell_ratio", style = "inside_shallow_frame", direction = "vertical" }
    local bar = panel.add { type = "frame", name = "ssk_cell_ratio_bar", style = "subheader_frame", direction = "horizontal" }
    bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
    bar.add { type = "label", style = "subheader_caption_label", caption = Loc("cells-ratio-title"),
      tooltip = Loc("cells-ratio-title-tip") }
    bar.add { type = "empty-widget" }.style.horizontally_stretchable = true
    bar.add { type = "sprite-button", name = "ssk_cell_ratio_help", style = "tool_button", sprite = "utility/questionmark",
      tooltip = Loc("cells-ratio-help"), tags = { ssk_ui = "cell_create_help", section = "ratio" } }
    local scroll = panel.add { type = "scroll-pane", name = "ssk_cell_ratio_scroll", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
    scroll.style.horizontally_stretchable, scroll.style.vertically_stretchable = true, true
    local content = scroll.add { type = "flow", name = "ssk_cell_ratio_content", direction = "vertical" }
    -- The right edge keeps room for the scrollbar lane when the list scrolls.
    content.style.padding = { 4, 8, 8, 8 }
    content.style.vertical_spacing = 4
  end
  panel.style.width, panel.style.height = width, height
  local scroll = panel.ssk_cell_ratio_scroll
  scroll.horizontal_scroll_policy = width < UI.RATIO_MIN and "auto" or "never"
  local content = scroll.ssk_cell_ratio_content
  content.clear()
  state.ratio_signature = signature
  local inner = width - 16 - RATIO_LANE

  if ratio.limiting then
    local line = ratio.limiting
    local note = content.add { type = "label", name = "ssk_cell_ratio_limiting",
      caption = Loc("cells-ratio-limiting", material_name(line.key), Flow.percent(ratio.limiting_fraction)),
      tooltip = Loc("cells-ratio-limiting-tip") }
    note.style.single_line, note.style.maximal_width = false, inner
  end

  ratio_section(content, Loc("cells-ratio-intermediates"))
  if #ratio.lines == 0 then
    local none = content.add { type = "label", style = "grey_label", caption = Loc("cells-ratio-no-intermediates") }
    none.style.single_line, none.style.maximal_width = false, inner
  else
    local name_w = inner - 3 * RATIO_NUMBER_W - RATIO_CHANGE_W - 4 * RATIO_GAP
    local names = name_w >= 76
    name_w = math.max(name_w, 44)
    local grid = content.add { type = "table", name = "ssk_cell_ratio_lines", column_count = 5, style = "table" }
    grid.style.horizontal_spacing, grid.style.vertical_spacing = RATIO_GAP, 2
    ratio_label(grid, "", nil, nil, "grey_label").style.width = name_w
    ratio_label(grid, Loc("balance-made-s"), RATIO_NUMBER_W, nil, "grey_label")
    ratio_label(grid, Loc("balance-used-s"), RATIO_NUMBER_W, nil, "grey_label")
    ratio_label(grid, Loc("balance-net-s"), RATIO_NUMBER_W, nil, "grey_label")
    ratio_label(grid, Loc("cells-ratio-change"), RATIO_CHANGE_W, Loc("cells-ratio-change-tip"), "grey_label")
    for _, line in ipairs(ratio.lines) do
      local kind, item = line.key:match("^(%a+)/(.+)$")
      local tip = Loc("cells-ratio-line-tip", material_name(line.key), string.format("%.3f", line.made),
        string.format("%.3f", line.used), ratio_signed(line.net, true))
      local caption = names and material_name(line.key) or "[" .. kind .. "=" .. item .. "]"
      if line.limiting then caption = Loc.join("[img=utility/warning_icon] ", caption) end
      local name = grid.add { type = "label", caption = caption, tooltip = tip,
        tags = { ssk_cell_ratio = line.key } }
      name.style.width = name_w
      name.style.single_line = not names
      ratio_label(grid, ratio_fmt(line.made), RATIO_NUMBER_W, tip)
      ratio_label(grid, ratio_fmt(line.used), RATIO_NUMBER_W, tip)
      ratio_label(grid, line.status == "balanced" and "0" or ratio_signed(line.net), RATIO_NUMBER_W, tip)
      local change, change_tip = ratio_change(line)
      ratio_label(grid, change, RATIO_CHANGE_W, change_tip, line.status == "balanced" and "grey_label" or nil)
    end
  end
  ratio_section(content, Loc("cells-ratio-outputs"))
  ratio_totals(content, ratio.outputs, inner, true)
  ratio_section(content, Loc("cells-ratio-inputs"))
  ratio_totals(content, ratio.inputs, inner, false)
  return panel
end

-- Measured (default) shows what the cell's machines actually crafted over the
-- selected period; Capacity shows every member running at full speed.
function UI.mode(state) return state.mode == "capacity" and "capacity" or "measured" end

-- The Flow chart's graph, for the window and for exports.
function UI.graph(state)
  local graph = Flow.build(state.selected, { mode = UI.mode(state), period = state.period, surface = state.sidx, scope = state.scope })
  graph.chart_zoom = true
  state.chart.split_raw, state.chart.is_cell_chart = false, true
  return graph
end

-- Shows a cell from anywhere in the tree. A cell with subdivisions is entered
-- and shown whole; any other cell is shown inside its parent. nil shows All.
function UI.navigate(state, id)
  local force_data = ForceScope.data()
  local records = Flow.records()
  local record = id and records[id]
  local path = {}
  if record then
    local children = (force_data.production_cells and force_data.production_cells.children) or {}
    local at = (children[id] and #children[id] > 0) and id or record.parent_id
    while at and records[at] do
      table.insert(path, 1, at)
      at = records[at].parent_id
    end
  end
  state.path, state.scope, state.selected = path, path[#path], record and id or nil
  state.chart = {}
  state.rail = { axis = state.rail and state.rail.axis }
end

-- Label duplicate names on each surface. Prefix the ID so it remains visible
-- when Factorio truncates a long name in the sidebar.
local function cell_names(records, sidx)
  local counts = {}
  for _, record in pairs(records) do
    local surface, name = record.surface_index, record.name
    if name and (not sidx or surface == sidx) then
      local names = counts[surface] or {}
      counts[surface] = names
      names[name] = (names[name] or 0) + 1
    end
  end
  return function(id)
    local record = records[id]
    local names, name = counts[record.surface_index], record.name or ""
    if names and (names[name] or 0) > 1 then return "#" .. id .. " " .. name end
    return name
  end
end

-- The heading's trail: All cells, then each enclosing cell, all clickable.
local function fill_trail(trail, state, cell_name)
  local ids = {}
  if state.selected then
    ids[1] = 0
    for _, id in ipairs(state.path) do
      if id ~= state.selected then ids[#ids + 1] = id end
    end
  end
  local signature = table.concat(ids, ",")
  for _, id in ipairs(ids) do signature = signature .. ":" .. (id > 0 and cell_name(id) or "") end
  if trail.tags.signature == signature then return end
  trail.clear()
  trail.tags = { signature = signature }
  for _, id in ipairs(ids) do
    local name = id > 0 and cell_name(id) or Loc("cells-all-cells")
    trail.add { type = "label", style = "clickable_label", caption = name,
      tooltip = Loc("cells-trail-tip", name), tags = { ssk_ui = "cell_trail", cell_id = id } }
    local separator = trail.add { type = "label", style = "subheader_caption_label", caption = "›", ignored_by_interaction = true }
    separator.style.left_padding, separator.style.right_padding = 0, 0
  end
  trail.visible = #ids > 0
end

function UI.rail_view(state)
  return state and (state.view == "train_stops" or state.view == "train_history")
end

function UI.sanitize_view(state)
  if not state then return end
  local view = state.view
  if view == "inputs" or view == "outputs" then
    state.view = "train_history"
  elseif view ~= "map" and not UI.rail_view(state) and not (UI.SHOW_RATE_CALCULATOR and view == "rate") then
    state.view = nil
  end
end

function UI.stale_views(container)
  local split = container.ssk_cell_split
  return split and split.tags.ssk_cell_rate_enabled ~= UI.SHOW_RATE_CALCULATOR
end

function UI.view_ids(has_rail)
  local ids = UI.SHOW_RATE_CALCULATOR and {"flow", "rate", "map"} or {"flow", "map"}
  if has_rail then
    ids[#ids + 1] = "train_stops"
    ids[#ids + 1] = "train_history"
  end
  return ids
end

local function favourite_scope(force)
  return force == game.forces.player and "player" or force.index
end

local function favourites(player, force)
  local by_force = storage.cell_favourites and storage.cell_favourites[player.index]
  local entry = by_force and by_force[favourite_scope(force)]
  return entry and entry.force == force and entry.ids or nil
end

function UI.favourite_scope()
  return favourite_scope(ForceScope.force())
end

function UI.favourites(player)
  return favourites(player, ForceScope.force()) or {}
end

function UI.toggle_favourite(player, state, id, scope)
  local force = ForceScope.force()
  if not state or force ~= ForceScope.view(player) or scope ~= favourite_scope(force) then return end
  local record = Flow.records()[id]
  if not record or record.parent_id ~= state.scope or (state.sidx and record.surface_index ~= state.sidx) then return end
  local saved = favourites(player, force)
  if not saved then
    storage.cell_favourites = storage.cell_favourites or {}
    local by_force = storage.cell_favourites[player.index] or {}
    storage.cell_favourites[player.index] = by_force
    saved = {}
    by_force[scope] = {force = force, ids = saved}
  end
  saved[id] = not saved[id] or nil
  return true
end

local function favourite_order(ids, saved)
  if not saved or not next(saved) then return ids end
  local ordered = {}
  for _, id in ipairs(ids) do if saved[id] then ordered[#ordered + 1] = id end end
  for _, id in ipairs(ids) do if not saved[id] then ordered[#ordered + 1] = id end end
  return ordered
end

function UI.fill(player, container, state, width, height, full, only_auto)
  local force_data = ForceScope.data()
  -- Like the other tabs, Cells shows the surface chosen in the window header.
  local records = Flow.records()
  local cell_name = cell_names(records, state.sidx)
  -- A path may become stale when another player edits or deletes a cell.
  local path, parent = {}, nil
  for _, id in ipairs(state.path or {}) do
    local entry = records[id]
    if not entry or entry.parent_id ~= parent or (state.sidx and entry.surface_index ~= state.sidx) then break end
    path[#path + 1], parent = id, id
  end
  state.path, state.scope = path, parent
  local ids = Flow.ids(state.sidx, state.scope)
  local record = state.selected and records[state.selected]
  if not record or (state.sidx and record.surface_index ~= state.sidx)
    or (record.parent_id ~= state.scope and record.id ~= state.scope) then state.selected = nil end
  -- Inside a cell, nothing selected (older saves, a deleted subdivision) shows the cell whole.
  if state.scope and not state.selected then state.selected = state.scope end
  local stops, rail_groups = RailUI.scope(records, ids, state.selected)
  local has_rail = next(stops) ~= nil
  UI.sanitize_view(state)
  if not has_rail and UI.rail_view(state) then state.view = nil end
  -- Give the list the extra action width only when the Flow toolbar has room.
  local available = width - SPLIT_GAP - 2 * VIEW_PADDING - WIDE_SIDEBAR_MIN_CONTENT
  local sidebar_width = math.max(SIDEBAR_WIDTH, math.min(SIDEBAR_WIDTH + ACTION_SIZE, available))
  local side = math.min(sidebar_width, math.floor(width * 0.32))
  local view_width, view_height = width - side - SPLIT_GAP, height - TAB_HEADER
  local content_width, content_height = view_width - 2 * VIEW_PADDING, view_height - 2 * VIEW_PADDING
  local split = container.ssk_cell_split
  if full or not split or UI.stale_views(container) or split.tags.ssk_cells_view_padding ~= VIEW_PADDING
    or split.tags.ssk_cells_sidebar_width ~= side
    or not split.ssk_cell_views.tags.view_ids or state.had_rail ~= has_rail then
    state.had_rail, state.listed = has_rail, nil
    container.clear()
    split = container.add { type = "flow", name = "ssk_cell_split", direction = "horizontal",
      tags = { ssk_cells_view_padding = VIEW_PADDING, ssk_cells_sidebar_width = side,
        ssk_cell_rate_enabled = UI.SHOW_RATE_CALCULATOR } }
    split.style.horizontal_spacing = SPLIT_GAP
    local list = split.add { type = "frame", name = "ssk_cell_sidebar", style = "inside_shallow_frame", direction = "vertical" }
    list.style.width = side
    list.style.height = height
    local bar = list.add { type = "frame", name = "ssk_cell_list_bar", style = "subheader_frame" }
    bar.style.horizontally_stretchable = true
    bar.add { type = "label", style = "subheader_caption_label", caption = Loc("cells-tab") }
    local gap = bar.add { type = "empty-widget" }
    gap.style.horizontally_stretchable = true
    bar.add { type = "sprite-button", name = "ssk_cell_create_help", style = "tool_button",
      sprite = "utility/questionmark", tooltip = Loc("cells-create-help"), tags = { ssk_ui = "cell_create_help" } }
    bar.add { type = "sprite-button", name = "ssk_cell_new_button", style = "tool_button",
      sprite = "utility/add", tooltip = Loc.join(Loc("cells-tool-description"), "\n", Loc("cells-tips-link")),
      tags = { ssk_ui = "cell_new" } }
    local views = split.add { type = "tabbed-pane", name = "ssk_cell_views", style = "tabbed_pane_with_no_side_padding",
      tags = { ssk_ui = "cell_views", view_ids = UI.view_ids(has_rail) } }
    views.style.top_margin = 0
    -- A fixed width keeps wide cells inside the window; the chart scrolls instead.
    views.style.width = view_width
    local flow_tab = views.add { type = "tab", caption = Loc("help-flow"), tooltip = Loc("cells-flow-tab") }
    local right = views.add { type = "frame", name = "ssk_cell_chart", style = "inside_deep_frame", direction = "vertical" }
    views.add_tab(flow_tab, right)
    local panels = {right}
    if UI.SHOW_RATE_CALCULATOR then
      local rate_tab = views.add { type = "tab", caption = Loc("cells-rate-tab") }
      local rates = views.add { type = "frame", name = "ssk_cell_rate", style = "inside_deep_frame", direction = "vertical" }
      views.add_tab(rate_tab, rates)
      panels[#panels + 1] = rates
    end
    local map_tab = views.add { type = "tab", name = "ssk_cell_map_tab", caption = Loc("cells-map"), tooltip = Loc("cells-map-tab") }
    local map = views.add { type = "frame", name = "ssk_cell_map", style = "inside_deep_frame", direction = "vertical" }
    views.add_tab(map_tab, map)
    panels[#panels + 1] = map
    if has_rail then
      for _, spec in ipairs({
        { "ssk_cell_train_stops", Loc("rail-stops") },
        { "ssk_cell_train_history", Loc("rail-history") },
      }) do
        local tab = views.add { type = "tab", caption = spec[2] }
        local panel = views.add { type = "frame", name = spec[1], style = "inside_deep_frame", direction = "vertical" }
        views.add_tab(tab, panel)
        panels[#panels + 1] = panel
      end
    end
    for _, panel in ipairs(panels) do
      panel.style.width, panel.style.height = view_width, view_height
      panel.style.padding = VIEW_PADDING
    end
    state.map_w, state.map_h = content_width, content_height - MAP_BAR
    build_map(map, content_width, content_height)
    local toolbar = right.add { type = "frame", name = "ssk_cell_toolbar", style = "subheader_frame", direction = "vertical" }
    toolbar.style.horizontally_stretchable = true
    local title = toolbar.add { type = "flow", name = "ssk_cell_title", direction = "horizontal" }
    title.style.vertical_align = "center"
    local trail = title.add { type = "flow", name = "ssk_cell_trail", direction = "horizontal", tags = {} }
    trail.style.vertical_align, trail.style.horizontal_spacing = "center", 6
    trail.style.left_padding = 8
    title.add { type = "label", name = "ssk_cell_heading", style = "subheader_caption_label" }
    title.add { type = "empty-widget" }.style.horizontally_stretchable = true
    title.add { type = "switch", name = "ssk_cell_mode", allow_none_state = false,
      left_label_caption = Loc("cells-mode-measured"), right_label_caption = Loc("cells-mode-capacity"),
      left_label_tooltip = Loc("cells-mode-measured-tip"), right_label_tooltip = Loc("cells-mode-capacity-tip"),
      tags = { ssk_ui = "cell_mode" } }
    title.add { type = "empty-widget" }.style.width = 8
    map_button(title, "utility/map", Loc("cells-jump"), { ssk_ui = "cell_jump" }).name = "ssk_cell_flow_jump"
    SK.zoom_buttons(title, true, state.chart.render_zoom or 1)
    title.add { type = "empty-widget" }.style.width = 6
    SK.label_toggle(title, state.chart)
    SK.settings_button(title, state.chart)
    title.add { type = "empty-widget" }.style.width = 8
    cell_actions(title, "ssk_cell_edit_button", "ssk_cell_delete_button")
    -- Capacity adds the ratio list to the right of the chart.
    local body = right.add { type = "flow", name = "ssk_cell_body", direction = "horizontal" }
    body.style.horizontal_spacing = 8
    body.add { type = "flow", name = "ssk_cell_plot", direction = "vertical" }.style.horizontally_stretchable = true
  end
  local editable = not ForceScope.spectator(player)
  local sidebar = split.ssk_cell_sidebar
  sidebar.ssk_cell_list_bar.ssk_cell_new_button.enabled = editable
  local actions = split.ssk_cell_views.ssk_cell_chart.ssk_cell_toolbar.ssk_cell_title
  actions.ssk_cell_edit_button_subdivide.enabled = editable and state.selected ~= nil
  actions.ssk_cell_delete_button.enabled = state.selected ~= nil
  local children = (force_data.production_cells and force_data.production_cells.children) or {}
  local force = ForceScope.force()
  local favs = favourites(player, force) or {}
  local items, nav, signature, expanded = { (#path > 0 and Loc("cells-return-all") or Loc("cells-all")) }, { { depth = 0, ancestor = #path > 0 } }, {}, false
  local function add_cell_name(id, missing, has_children, favourite)
    local record = records[id]
    local icon = Cells.display_item(record, record.display_item == nil and Cells.members(record) or nil)
    local name = (missing and "[img=utility/warning_icon] " or "")
      .. (icon and "[img=" .. icon .. "] " or "") .. cell_name(id)
    items[#items + 1] = name
    signature[#signature + 1] = id .. (has_children and "+" or "") .. (favourite and "*" or "-") .. name
  end
  for i = 1, #path - 1 do
    add_cell_name(path[i])
    nav[#nav + 1] = { id = path[i], depth = i, ancestor = true }
  end
  -- Under the returns, the cell being shown stays selectable as a whole.
  if state.scope then
    local name = cell_name(state.scope)
    items[#items + 1] = Loc("cells-whole-named", name)
    nav[#nav + 1] = { id = state.scope, whole = true }
    signature[#signature + 1] = "whole" .. name
  end
  for _, id in ipairs(favourite_order(ids, favs)) do
    local has_children = children[id] and #children[id] > 0
    add_cell_name(id, Cells.missing(records[id]) > 0, has_children, favs[id])
    nav[#nav + 1] = { id = id, expandable = has_children }
    expanded = expanded or has_children
  end
  local scope = table.concat(path, ",") .. ":" .. tostring(state.sidx)
  local listed = table.concat(signature, ",") .. ":" .. scope
  local overlay_w = (expanded and 3 or 2) * ACTION_SIZE
  local scroll = sidebar.ssk_cell_list_scroll
  if not scroll or scroll.tags.scope ~= scope or scroll.tags.actions_width ~= overlay_w then
    if scroll then scroll.destroy() end
    scroll = sidebar.add { type = "scroll-pane", name = "ssk_cell_list_scroll", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never", vertical_scroll_policy = "auto", tags = {scope = scope, actions_width = overlay_w} }
    scroll.style.horizontally_stretchable, scroll.style.height = true, height - 40
    local line = scroll.add { type = "flow", name = "ssk_cell_list_line", direction = "horizontal" }
    line.style.horizontal_spacing = 0
    line.style.horizontally_stretchable = true
    local rows = line.add { type = "list-box", name = "ssk_cell_list",
      style = expanded and "ssk_layered_cell_list_expanded" or "ssk_layered_cell_list", items = items, tags = { ssk_ui = "cell_list" } }
    rows.style.horizontally_stretchable = true
    local badges = line.add { type = "flow", name = "ssk_cell_list_actions", direction = "vertical" }
    badges.style.vertical_spacing = 0
    badges.style.left_margin = -overlay_w
    state.listed = nil
  end
  local line = scroll.ssk_cell_list_line
  local rows, badges = line.ssk_cell_list, line.ssk_cell_list_actions
  if state.listed ~= listed then
    rows.items = items
    rows.style.height = math.max(height - 40, #items * ACTION_SIZE + 4)
    badges.clear()
    for _, entry in ipairs(nav) do
      if entry.id and not entry.ancestor and not entry.whole then
        local row_flow = badges.add { type = "flow", direction = "horizontal" }
        row_flow.style.horizontal_spacing, row_flow.style.vertical_align = 0, "center"
        row_flow.style.width, row_flow.style.height = overlay_w, ACTION_SIZE
        if expanded then
          if entry.expandable then
            local badge = row_flow.add { type = "sprite-button", style = "tool_button", sprite = "utility/right_arrow",
              tooltip = Loc("cells-drill"), tags = { ssk_ui = "cell_drill", cell_id = entry.id } }
            badge.style.width, badge.style.height = ACTION_SIZE, ACTION_SIZE
          else
            local spacer = row_flow.add { type = "empty-widget", ignored_by_interaction = true }
            spacer.style.width, spacer.style.height = ACTION_SIZE, ACTION_SIZE
          end
        end
        local edit_btn = row_flow.add { type = "sprite-button", style = "tool_button", sprite = "utility/rename_icon",
          tooltip = Loc("cells-edit"), tags = { ssk_ui = "cell_edit", cell_id = entry.id } }
        edit_btn.enabled = editable
        edit_btn.style.width, edit_btn.style.height = ACTION_SIZE, ACTION_SIZE
        local set, name = favs[entry.id], cell_name(entry.id)
        local star = row_flow.add { type = "sprite-button", style = "tool_button", sprite = set and "ssk-star" or "ssk-star-off",
          tooltip = Loc(set and "balance-remove-from-favourites" or "balance-add-to-favourites-always-listed-at-the", name),
          tags = { ssk_ui = "cell_fav", cell_id = entry.id, force_scope = favourite_scope(force) } }
        star.style.width, star.style.height = ACTION_SIZE, ACTION_SIZE
      else
        local spacer = badges.add { type = "empty-widget", ignored_by_interaction = true }
        spacer.style.width, spacer.style.height = overlay_w, ACTION_SIZE
      end
    end
    state.listed = listed
  end
  local selected_index = 0
  for i, entry in ipairs(nav) do
    if not entry.ancestor and entry.id == state.selected then selected_index = i; break end
  end
  rows.selected_index = selected_index
  state.nav_rows = nav
  state.ids = ids
  local views = split.ssk_cell_views
  local view
  if state.view == "map" then
    view = UI.map_view(state, records, ids)
    views.ssk_cell_map_tab.enabled = view ~= nil
    if not view then state.view = nil end
  else
    views.ssk_cell_map_tab.enabled = #ids > 0
  end
  if view and state.view == "map" then
    Outlines.show(player, records, state.selected and { state.selected } or ids)
  else
    Outlines.clear(player.index, "map")
  end
  for index, id in ipairs(views.tags.view_ids) do
    if id == (state.view or "flow") then views.selected_tab_index = index; break end
  end
  if view then
    local map = views.ssk_cell_map
    local bar = map.ssk_cell_map_bar
    bar.ssk_cell_map_heading.caption = state.selected and cell_name(state.selected) or Loc("cells-all")
    bar.ssk_cell_map_zoom.slider_value = view.zoom
    bar.ssk_cell_map_edit_subdivide.enabled = editable and state.selected ~= nil
    bar.ssk_cell_map_delete.enabled = editable and state.selected ~= nil
    local camera = map.ssk_cell_camera
    camera.surface_index, camera.position, camera.zoom = view.surface, { view.x, view.y }, view.zoom
  end
  -- The chart is rebuilt when Flow is shown again.
  if UI.rail_view(state) then
    local panel = state.view == "train_stops" and views.ssk_cell_train_stops or views.ssk_cell_train_history
    state.rail = state.rail or {}
    RailUI.render(player, panel, stops, rail_groups, state, content_width, content_height,
      state.selected and records[state.selected], only_auto)
    state.rendered_selection = false
    return
  end
  if state.view == "map" then state.rendered_selection = false; return end
  if state.view == "rate" then
    local panel, selected = views.ssk_cell_rate, state.selected and records[state.selected]
    RateUI.render(panel, selected, state.period, content_width, only_auto)
    state.rendered_selection = false
    return
  end
  local mode = UI.mode(state)
  local graph = UI.graph(state)
  local right = views.ssk_cell_chart
  local bar = right.ssk_cell_toolbar
  bar.ssk_cell_title.ssk_cell_heading.caption = state.selected and cell_name(state.selected) or Loc("cells-all")
  local trail = bar.ssk_cell_title.ssk_cell_trail
  if trail then
    if state.tutorial_preview then trail.visible = false else fill_trail(trail, state, cell_name) end
    -- After the trail's last separator the heading keeps the trail's spacing.
    bar.ssk_cell_title.ssk_cell_heading.style.left_padding = trail.visible and 0 or 8
  end
  bar.ssk_cell_title.ssk_cell_mode.switch_state = mode == "capacity" and "right" or "left"
  graph.empty = #ids == 0 and Loc("cells-empty-surface", Su.rich(state.sidx and game.surfaces[state.sidx] or player.surface))
    or graph.choose_outputs and Loc("cells-choose-outputs")
    or mode == "measured" and Loc("cells-flow-no-crafts", Sampler.duration(graph.requested or state.period or Sampler.DEFAULT_PERIOD))
    or Loc("cells-flow-empty")
  local chart = state.chart
  if chart.show_labels == nil then chart.show_labels = true end
  local changed = state.rendered_selection ~= state.selected
  state.rendered_selection = state.selected
  local body = right.ssk_cell_body
  local plot = body.ssk_cell_plot
  local view_h = math.max(100, content_height - 40)
  -- The ratio panel uses a quarter of the Flow area, with room for its columns on smaller windows.
  -- The subdivision lesson uses the whole Tips and tricks pane for its chart.
  local ratio = not state.tutorial_preview and mode == "capacity" and graph.ratio
  if ratio and #ratio.lines + #ratio.outputs + #ratio.inputs == 0 then ratio = nil end
  local plot_width = content_width
  if ratio then
    graph.fit_if_readable = true
    local ratio_width = math.min(math.floor(content_width / 2), math.max(UI.RATIO_MIN, math.floor(content_width / 4)))
    plot_width = content_width - ratio_width - 8
    plot.style.horizontally_stretchable = false
    plot.style.width = plot_width
    UI.render_ratio(body, ratio, ratio_width, view_h, state)
  elseif body.ssk_cell_ratio then
    body.ssk_cell_ratio.destroy()
    plot.style.minimal_width, plot.style.maximal_width = 0, content_width
    plot.style.horizontally_stretchable = true
  end
  SK.fill(player, plot, chart, plot_width, view_h, full or changed, only_auto, graph)
  bar.ssk_cell_title.ssk_zoom.caption = SK.zoom_caption(chart)
  bar.ssk_cell_title.ssk_show_labels.state = chart.show_labels == true
  bar.ssk_cell_title.ssk_chart_settings.toggled = chart.settings_open == true
  bar.ssk_cell_title.ssk_cell_flow_jump.enabled = state.selected ~= nil
  -- Cap the viewport to the frame so content wider than the chart scrolls.
  if plot.ssk_sp then plot.ssk_sp.style.maximal_width = plot_width end
end

return UI
