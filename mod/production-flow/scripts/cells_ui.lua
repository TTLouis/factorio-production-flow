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
local Electricity = require("scripts.electricity")
local ElectricityBalance = require("scripts.electricity_balance")
local ElectricityCharts = require("scripts.electricity_charts")
local HistoryUI = require("scripts.history_ui")
local BalanceUI = require("scripts.balance_ui")
local PowerFlow = require("scripts.cell_power_flow")
local Layout = require("scripts.transfer_history_layout")

local UI = {}
UI.SHOW_RATE_CALCULATOR = false
-- Vanilla tab strip and its top content padding, as on the Balance tab.
local TAB_HEADER = 48
local VIEW_PADDING = 8
local POWER_COLUMN_GAP, POWER_STACK_GAP, POWER_WIDE_MIN = 8, 8, 820
local POWER_STACK_PADDING = 4
local MAP_BAR = 40
local FLOW_TITLE_HEIGHT = 36
local HISTORY_TOOLBAR_HEIGHT = 56
local SIDEBAR_WIDTH, ACTION_SIZE, SPLIT_GAP = 260, 28, 8
local WIDE_SIDEBAR_MIN_CONTENT = 820
UI.ZOOM_MIN, UI.ZOOM_MAX = 0.05, 2

-- Centre and size (tiles) of the area the cells' machines cover.
function UI.area(...)
  local x1, y1, x2, y2
  for _, record in ipairs({ ... }) do
    for unit, p in pairs(record.positions or {}) do
      local entity = record.members[unit] or (record.power_members and record.power_members[unit])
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

function UI.power_map_view(state, record, cam_w, cam_h)
  local center, w, h = UI.area(record)
  if not center then return end
  local zoom = state.power_maps and state.power_maps[record.id]
  return { x = center.x, y = center.y, surface = record.surface_index,
    zoom = zoom or clamp_zoom(UI.FIT_MARGIN * math.min(UI.FIT_MAX, cam_w / (w * 32), cam_h / (h * 32))) }
end

function UI.power_zoom(state, zoom)
  if not state.selected then return end
  zoom = clamp_zoom(zoom)
  state.power_maps = state.power_maps or {}
  state.power_maps[state.selected] = zoom
  return zoom
end

function UI.power_fit(state)
  if state.selected and state.power_maps then state.power_maps[state.selected] = nil end
end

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

-- Ensures a jump target and cell outlines exist even when jumping from the Flow sub-tab.
function UI.jump_target(player, state)
  local records = Flow.records()
  if state.view == "power" then
    local record = state.selected and records[state.selected]
    local center = record and UI.area(record)
    if not center then return end
    Outlines.show(player, records, { state.selected })
    return { x = center.x, y = center.y, surface = record.surface_index }
  end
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

local function build_power_preview(parent, height)
  local preview = parent.add { type = "frame", name = "ssk_cell_power_preview", style = "inside_deep_frame",
    direction = "vertical" }
  preview.style.height, preview.style.padding = height, 0
  local bar = preview.add { type = "frame", name = "ssk_cell_power_preview_bar", style = "shallow_frame",
    direction = "horizontal" }
  bar.style.height, bar.style.padding = Layout.STRIP_HEIGHT, { 0, 12 }
  bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
  local controls = bar.add { type = "flow", name = "ssk_cell_power_preview_controls", direction = "horizontal" }
  controls.style.vertical_align, controls.style.horizontal_spacing = "center", 8
  controls.style.horizontally_stretchable = true
  local caption = controls.add { type = "label", style = "subheader_caption_label", caption = Loc("elec-power-map-overview") }
  caption.style.single_line, caption.style.horizontally_squashable = true, true
  controls.add { type = "empty-widget" }.style.horizontally_stretchable = true
  controls.add { type = "label", caption = Loc("elec-power-map-zoom") }
  controls.add { type = "slider", name = "ssk_cell_power_zoom", minimum_value = UI.ZOOM_MIN,
    maximum_value = UI.ZOOM_MAX, value = 0.5, value_step = 0.05, tags = { ssk_ui = "cell_power_zoom" } }
  map_button(controls, "utility/center", Loc("cells-map-fit"), { ssk_ui = "cell_power_fit" }).name = "ssk_cell_power_fit"
  map_button(controls, "utility/map", Loc("cells-jump"), { ssk_ui = "cell_jump" }).name = "ssk_cell_power_jump"
  local camera = preview.add { type = "camera", name = "ssk_cell_power_camera", position = { 0, 0 },
    surface_index = 1, zoom = 0.5 }
  camera.style.minimal_height, camera.style.natural_height = 90, 90
  camera.style.vertically_stretchable = true
  local empty = preview.add { type = "label", name = "ssk_cell_power_preview_empty", style = "grey_label",
    caption = Loc("elec-power-map-empty"), visible = false }
  empty.style.padding = { 4, 8 }
  empty.style.single_line = false
end

local function build_power_body(panel, width, height, left_w, preview_h)
  local tags = { width = width, height = height }
  local body
  if left_w then
    body = panel.add { type = "flow", name = "ssk_cell_power_body", direction = "horizontal", tags = tags }
    body.style.horizontal_spacing = POWER_COLUMN_GAP
    local cards = body.add { type = "flow", name = "ssk_cell_power_cards", direction = "vertical" }
    cards.style.vertical_spacing = POWER_STACK_GAP
    cards.style.width, cards.style.height, cards.style.padding = left_w, height, 0
    build_power_preview(body, preview_h)
  else
    body = panel.add { type = "scroll-pane", name = "ssk_cell_power_body", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never", vertical_scroll_policy = "auto", tags = tags }
    local stack = body.add { type = "flow", name = "ssk_cell_power_stack", direction = "vertical" }
    stack.style.vertical_spacing = POWER_STACK_GAP
    build_power_preview(stack, preview_h)
  end
  body.style.width, body.style.height, body.style.padding = width, height, left_w and 0 or POWER_STACK_PADDING
  return body
end

local function build_power(panel)
  local bar = panel.add { type = "frame", name = "ssk_cell_power_bar", style = "subheader_frame", direction = "horizontal" }
  bar.style.height, bar.style.bottom_margin = FLOW_TITLE_HEIGHT, POWER_STACK_GAP
  bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
  bar.style.top_padding, bar.style.bottom_padding = 0, 0
  local title = bar.add { type = "flow", name = "ssk_cell_power_title", direction = "horizontal" }
  title.style.vertical_align, title.style.horizontal_spacing = "center", 4
  title.style.horizontally_stretchable, title.style.vertically_stretchable = true, false
  local trail = title.add { type = "flow", name = "ssk_cell_trail", direction = "horizontal", tags = {} }
  trail.style.vertical_align, trail.style.horizontal_spacing = "center", 6
  trail.style.left_padding = 8
  local heading = title.add { type = "label", name = "ssk_cell_heading", style = "subheader_caption_label" }
  heading.style.single_line, heading.style.horizontally_squashable = true, true
  local badge = title.add { type = "label", name = "ssk_cell_power_type", style = "grey_label" }
  badge.style.single_line, badge.style.horizontally_squashable = true, true
  badge.style.left_margin = 8
  title.add { type = "empty-widget" }.style.horizontally_stretchable = true
  cell_actions(title, "ssk_cell_power_edit", "ssk_cell_power_delete")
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

local function build_history(panel)
  local bar = panel.add { type = "frame", name = "ssk_cell_history_bar", style = "subheader_frame", direction = "horizontal" }
  bar.style.height, bar.style.bottom_margin = FLOW_TITLE_HEIGHT, 4
  bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
  bar.style.top_padding, bar.style.bottom_padding = 0, 0
  local trail = bar.add { type = "flow", name = "ssk_cell_trail", direction = "horizontal" }
  trail.style.vertical_align, trail.style.horizontal_spacing = "center", 6
  trail.style.left_padding = 8
  local heading = bar.add { type = "label", name = "ssk_cell_heading", style = "subheader_caption_label" }
  heading.style.single_line, heading.style.horizontally_squashable = true, true
  bar.add { type = "empty-widget" }.style.horizontally_stretchable = true
  map_button(bar, "utility/map", Loc("cells-jump"), { ssk_ui = "cell_jump" })
  cell_actions(bar, "ssk_cell_history_edit", "ssk_cell_history_delete")
  panel.add { type = "flow", name = "ssk_cell_history_body", direction = "vertical" }
end

function UI.is_history_material(key)
  if type(key) ~= "string" then return false end
  local kind, name = key:match("^(%a+)/(.+)$")
  return (kind == "item" or kind == "fluid") and prototypes[kind] and prototypes[kind][name] ~= nil
end

local function history_materials(record)
  local keys, seen = {}, {}
  local function append(group)
    local sorted = {}
    for key in pairs(group or {}) do
      if not seen[key] and UI.is_history_material(key) then
        seen[key], sorted[#sorted + 1] = true, key
      end
    end
    table.sort(sorted)
    for _, key in ipairs(sorted) do keys[#keys + 1] = key end
  end
  local ports = record.ports or {}
  append(ports.outputs)
  append(ports.inputs)
  local recipes, active, materials = storage.graph and storage.graph.recipes or {}, {}, {}
  for _, member in pairs(record.members or {}) do
    local name = Sampler.current_recipe(member)
    local recipe = name and recipes[name]
    if recipe and not active[name] then
      active[name] = true
      for _, ingredient in ipairs(recipe.ingredients or {}) do materials[ingredient.key] = true end
      for _, product in ipairs(recipe.products or {}) do materials[product.key] = true end
    end
  end
  append(materials)
  return keys, seen
end

function UI.selected_history_material(state)
  local history = state and state.history
  if not (history and history.available and state.view == "history" and state.selected
      and state.selected == history.cell_id) then return end
  local key = history.materials[state.selected]
  if key and history.available[key] and UI.is_history_material(key) and Flow.records()[state.selected] then return key end
end

local function fill_history(player, panel, state, record, cell_name, editable, width, height, only_auto)
  local bar = panel.ssk_cell_history_bar
  fill_trail(bar.ssk_cell_trail, state, cell_name)
  bar.ssk_cell_heading.caption = cell_name(record.id)
  bar.ssk_cell_heading.style.left_padding = bar.ssk_cell_trail.visible and 0 or 8
  bar.ssk_cell_history_edit_subdivide.enabled, bar.ssk_cell_history_delete.enabled = editable, editable

  local body = panel.ssk_cell_history_body
  local history = state.history or {}
  history.materials = history.materials or {}
  state.history = history
  local keys, available = history_materials(record)
  local surface, force = game.surfaces[record.surface_index], ForceScope.force()
  local grid, count
  if surface then grid, count = ElectricityBalance.primary_cell_grid(record, surface, force) end
  local ports = record.ports or {}
  local function has_port(key) return (ports.outputs or {})[key] or (ports.inputs or {})[key] end
  if grid or has_port(PowerFlow.electricity) then
    keys[#keys + 1], available[PowerFlow.electricity] = PowerFlow.electricity, true
  end
  if has_port(PowerFlow.heat) then keys[#keys + 1], available[PowerFlow.heat] = PowerFlow.heat, true end
  local selected = history.materials[record.id]
  if not available[selected] then selected = available[record.display_item] and record.display_item or keys[1] end
  local changed = history.cell_id ~= record.id
  history.cell_id, history.available, history.materials[record.id] = record.id, available, selected
  local material_selected = UI.is_history_material(selected)
  if changed or body.tags.material ~= material_selected then
    HistoryUI.clear_hover(player.index)
    body.clear()
    body.tags = { material = material_selected }
  end
  local scope = { sidx = record.surface_index, period = state.period, renderer = state.renderer, bal_height = height,
    bal_usage_breakdown = state.bal_usage_breakdown, bal_history_from_zero = state.bal_history_from_zero }
  local entries = {}
  for i, key in ipairs(keys) do
    local caption = key == PowerFlow.electricity and Loc("elec-flow-electricity")
      or key == PowerFlow.heat and Loc("elec-flow-heat") or material_name(key)
    entries[i] = { key = key, caption = caption }
  end
  if material_selected then
    HistoryUI.fill(player, body, scope, selected, width, height, HISTORY_TOOLBAR_HEIGHT,
      { cell = record, exclusive = false, stock_fn = function() return BalanceUI.cell_history_stock(record, selected) end,
        cell_materials = entries, only_auto = only_auto })
    return
  end

  local picker = body.ssk_cell_history_power_picker
  if #entries > 1 then
    picker = picker or body.add { type = "drop-down", name = "ssk_cell_history_power_picker", index = 1,
      tooltip = Loc("cells-history-material"), tags = { ssk_ui = "cell_history_material" } }
    picker.style.width = math.min(width, 300)
    HistoryUI.sync_cell_materials(picker, entries, selected)
  elseif picker then
    picker.destroy()
    picker = nil
  end
  local info = body.ssk_cell_history_info
    or body.add { type = "label", name = "ssk_cell_history_info", style = "info_label" }
  info.style.single_line, info.style.maximal_width, info.style.padding = false, width, { 4, 12 }
  local plot = body.ssk_cell_grid_history
  if grid and selected ~= PowerFlow.heat then
    info.caption = count > 1 and Loc("elec-bal-cell-primary-grid", grid.row_caption, count) or Loc("elec-bal-cell-grid-history")
    plot = plot or body.add { type = "flow", name = "ssk_cell_grid_history", direction = "vertical" }
    scope.bal_height = height - (picker and 64 or 32)
    scope.observed_force, scope.hide_grid_jump = force, true
    ElectricityCharts.fill_history(player, plot, scope, grid, width, scope.bal_height, HISTORY_TOOLBAR_HEIGHT, only_auto)
  else
    if plot then HistoryUI.clear_hover(player.index); plot.destroy() end
    info.caption = Loc(selected == PowerFlow.heat and "elec-bal-heat-no-history"
      or Cells.has_power_tab(record) and "elec-bal-cell-disconnected" or "cells-history-empty")
  end
end

local function fill_power(panel, state, record, cell_name, editable, width, height, grids, internal_only)
  local title = panel.ssk_cell_power_bar.ssk_cell_power_title
  local trail, heading = title.ssk_cell_trail, title.ssk_cell_heading
  fill_trail(trail, state, cell_name)
  heading.caption = cell_name(record.id)
  heading.style.left_padding = trail.visible and 0 or 8
  title.ssk_cell_power_edit_subdivide.enabled = editable
  title.ssk_cell_power_delete.enabled = editable

  local body = panel.ssk_cell_power_body
  local body_height = math.max(100, height - FLOW_TITLE_HEIGHT - POWER_STACK_GAP)
  local left_w = width >= POWER_WIDE_MIN and math.floor((width - POWER_COLUMN_GAP) * 0.48)
  local preview_h = left_w and body_height or math.max(220, math.floor(body_height * 0.48))
  local tags = body and body.tags or {}
  if tags.width ~= width or tags.height ~= body_height then
    if body then body.destroy() end
    body = build_power_body(panel, width, body_height, left_w, preview_h)
  end
  local cards_parent = left_w and body.ssk_cell_power_cards or body.ssk_cell_power_stack
  local preview = left_w and body.ssk_cell_power_preview or cards_parent.ssk_cell_power_preview
  local stacked_height = not left_w and preview_h + POWER_STACK_GAP or nil
  local stack_inset = left_w and 0 or 2 * POWER_STACK_PADDING
  local metrics, cards_width = Electricity.render_cell(cards_parent, record, left_w or width - stack_inset, grids,
    body_height - stack_inset, stacked_height, internal_only)
  local kind = Cells.power_type(record, nil, internal_only)
  if metrics.generator_count > 0 then
    kind = (record.electric_count or 0) > 0 and "hybrid" or "electricity"
  end
  title.ssk_cell_power_type.caption = Loc(kind == "hybrid" and "elec-power-hybrid"
    or kind == "electricity" and "elec-cell-type-electricity"
    or kind == "storage" and "elec-cell-type-storage" or "elec-cell-type-production")
  local preview_w = left_w and width - POWER_COLUMN_GAP - left_w or cards_width
  local body_tags = body.tags
  if body_tags.cell ~= record.id then
    body_tags.cell = record.id
    body.tags = body_tags
    local cards = cards_parent.ssk_power_cards
    cards.ssk_power_generation.ssk_power_card_scroll.scroll_to_top()
    cards.ssk_power_storage.ssk_power_card_scroll.scroll_to_top()
    if not left_w then body.scroll_to_top() end
  end

  local camera = preview.ssk_cell_power_camera
  local controls = preview.ssk_cell_power_preview_bar.ssk_cell_power_preview_controls
  local slider = controls.ssk_cell_power_zoom
  local empty = preview.ssk_cell_power_preview_empty
  preview.style.width = preview_w
  camera.style.width = preview_w - 4
  slider.style.width = math.max(60, math.min(120, preview_w - 290))
  empty.style.maximal_width = preview_w - 16
  local view = UI.power_map_view(state, record, preview_w - 4, math.max(90, preview_h - Layout.STRIP_HEIGHT - 4))
  local has_area = view ~= nil
  camera.visible, empty.visible = has_area, not has_area
  slider.enabled, controls.ssk_cell_power_fit.enabled, controls.ssk_cell_power_jump.enabled = has_area, has_area, has_area
  if view then
    camera.surface_index, camera.position, camera.zoom = view.surface, { view.x, view.y }, view.zoom
    slider.slider_value = view.zoom
  end
end

function UI.rail_view(state)
  return state and (state.view == "train_stops" or state.view == "train_history")
end

function UI.sanitize_view(state)
  if not state then return end
  local view = state.view
  if view == "inputs" or view == "outputs" then
    state.view = "train_history"
  elseif view ~= "map" and view ~= "power" and view ~= "history"
    and not UI.rail_view(state) and not (UI.SHOW_RATE_CALCULATOR and view == "rate") then
    state.view = nil
  end
end

function UI.stale_views(container)
  local split = container.ssk_cell_split
  if not split then return end
  local views = split.ssk_cell_views
  if split.tags.ssk_cell_rate_enabled ~= UI.SHOW_RATE_CALCULATOR or not views or not views.ssk_cell_history_tab then return true end
  local power = views.ssk_cell_power
  local power_bar = power and power.ssk_cell_power_bar
  local power_title = power_bar and power_bar.ssk_cell_power_title
  local power_body = power and power.ssk_cell_power_body
  if power_body then
    local column = power_body.ssk_cell_power_cards or power_body.ssk_cell_power_stack
    local cards = column and column.ssk_power_cards
    if power_body.ssk_cell_power_cards_scroll or (power_body.type == "flow" and not power_body.ssk_cell_power_cards)
      or not cards or not cards.ssk_power_generation or not cards.ssk_power_generation.ssk_power_card_scroll
      or not cards.ssk_power_storage or not cards.ssk_power_storage.ssk_power_card_scroll then return true end
  end
  local toolbar = views.ssk_cell_chart.ssk_cell_toolbar
  return (power and (not power_title or power_title.ssk_cell_power_jump ~= nil
    or power_bar.direction ~= "horizontal" or power_bar.style.bottom_margin ~= POWER_STACK_GAP))
    or toolbar.direction ~= "horizontal" or not toolbar.ssk_cell_title.ssk_cell_power_draw_divider
end

function UI.view_ids(has_rail, has_power)
  local ids = {"flow", "history"}
  if has_power then ids[#ids + 1] = "power" end
  if UI.SHOW_RATE_CALCULATOR then ids[#ids + 1] = "rate" end
  ids[#ids + 1] = "map"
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

function UI.plot(container)
  local split = container and container.ssk_cell_split
  local views = split and split.ssk_cell_views
  local chart = views and views.ssk_cell_chart
  local body = chart and chart.ssk_cell_body
  return body and body.ssk_cell_plot
end

function UI.close_flyouts(container)
  local plot = UI.plot(container)
  if plot and plot.ssk_settings then plot.ssk_settings.destroy() end
  if plot then plot.parent.parent.ssk_cell_toolbar.ssk_cell_title.ssk_chart_settings.toggled = false end
end

local function overview_job(index)
  local queue = storage.cell_overviews
  return queue and queue.jobs[index]
end

function UI.cancel_overview(index)
  local job = overview_job(index)
  if not job then return end
  if job.progress and job.progress.valid then job.progress.destroy() end
  if job.pane and job.pane.valid then job.pane.visible = true end
  local queue = storage.cell_overviews
  queue.jobs[index] = nil
  if not next(queue.jobs) then storage.cell_overviews = nil end
end

local function large_overview(ids, records, parent)
  if #ids > 6 then return true end
  local count = 0
  local function count_members(record)
    for _ in pairs(record.members) do
      count = count + 1
      if count > 300 then return true end
    end
    for _ in pairs(record.power_members or {}) do
      count = count + 1
      if count > 300 then return true end
    end
  end
  if parent and count_members(parent) then return true end
  for _, id in ipairs(ids) do if count_members(records[id]) then return true end end
  return false
end

local function overview_scope(player, state, width, height)
  return { force = ForceScope.force().index, surface = state.sidx, selected = state.selected,
    scope = state.scope, mode = UI.mode(state), period = state.period, revision = Cells.revision(),
    width = width, height = height, scale = player.display_scale }
end

local function same_scope(a, b)
  if not (a and b) then return false end
  for _, key in ipairs({"force", "surface", "selected", "scope", "mode", "period", "revision", "width", "height", "scale"}) do
    if a[key] ~= b[key] then return false end
  end
  return true
end

function UI.overview_needs_refresh(player, container, state)
  local scope = state.overview
  return scope and (scope.revision ~= Cells.revision() or scope.surface ~= state.sidx or scope.period ~= state.period
    or (not overview_job(player.index) and not SK.draw_pending(player.index)
      and SK.cell_chart_due(player, UI.plot(container), scope, state.chart) == "redraw"))
end

local function finish_overview(player, job)
  if Cells.revision() ~= job.scope.revision then UI.cancel_overview(player.index); return end
  local graph = Flow.step_overview(job.build)
  if not graph then return end
  UI.cancel_overview(player.index)
  local rows = {}
  for id, row in pairs(job.build.rows) do rows[id] = { missing = row.missing, sprite = row.sprite, power = row.power } end
  job.state.overview_rows = rows
  if not job.build.parent or job.build.parent == job.state.scope then job.state.overview_order = job.build.ids end
  graph.overview, graph.data_tick = job.scope, job.tick
  UI.fill(player, job.container, job.state, job.scope.width, job.scope.height, false, job.only_auto, graph)
end

function UI.step_overviews(tick)
  local queue = storage.cell_overviews
  if not queue or queue.last_tick == tick then return end
  local first, after
  for index, job in pairs(queue.jobs) do
    if tick > job.tick then
      if not first or index < first then first = index end
      if index > queue.last and (not after or index < after) then after = index end
    end
  end
  local index = after or first
  if not index then return end
  queue.last, queue.last_tick = index, tick
  local job, player = queue.jobs[index], game.get_player(index)
  local us = storage.ui and storage.ui[index]
  local frame = player and player.valid ~= false and player.gui.screen.ssk_main
  local force = frame and ForceScope.view(player)
  if not (frame and frame.valid and frame.visible ~= false and player.connected ~= false
    and us and us.tab_id == "cells" and us.cells == job.state and us.cells.overview == job.scope
    and not us.cells.view and us.sidx == job.scope.surface and us.period == job.scope.period
    and us.cells.selected == job.scope.selected and us.cells.scope == job.scope.scope
    and UI.mode(us.cells) == job.scope.mode and player.display_scale == job.scope.scale
    and force and force.index == job.scope.force and job.container.valid) then
    UI.cancel_overview(index)
  else
    ForceScope.run(force, finish_overview, player, job)
  end
  return true
end

function UI.fill(player, container, state, width, height, full, only_auto, ready)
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
  local record = state.selected and records[state.selected]
  if not record or (state.sidx and record.surface_index ~= state.sidx)
    or (record.parent_id ~= state.scope and record.id ~= state.scope) then state.selected = nil end
  -- Inside a cell, nothing selected (older saves, a deleted subdivision) shows the cell whole.
  if state.scope and not state.selected then state.selected = state.scope end
  record = state.selected and records[state.selected]
  local ids = Flow.scope_ids(state.sidx, state.scope)
  local child_ids = record and Flow.scope_ids(state.sidx, record.id)
  local parent = child_ids and #child_ids > 0 and record or nil
  local grid_cache, selected_grids, selected_internal = {}
  local function selected_connections()
    if not selected_grids then
      selected_grids, selected_internal = ElectricityBalance.cell_connections(record, grid_cache)
    end
    return selected_grids, selected_internal
  end
  local has_power = not state.tutorial_preview and Cells.has_power_tab(record)
  UI.sanitize_view(state)
  if state.view ~= "power" then state.defaulted_power = nil end
  local selection = state.selected or false
  if state.power_selection ~= selection then
    if not state.view or state.defaulted_power then
      local start_power
      if has_power and not parent then
        local internal
        if (record.generator_count or 0) > 0 and next(record.members) then
          local _
          _, internal = selected_connections()
        end
        start_power = not next(record.members) or Cells.power_type(record, grid_cache, internal) ~= "production"
      end
      state.view = start_power and "power" or nil
      state.defaulted_power = start_power or nil
    end
    state.power_selection = selection
  end
  if not has_power and state.view == "power" then state.view, state.defaulted_power = nil, nil end
  if state.view == "history" and not record then state.view = nil end
  local showing_history = state.view == "history"
  if not showing_history then HistoryUI.clear_hover(player.index) end
  if UI.rail_view(state) and not next((RailUI.scope(records, ids, state.selected))) then state.view = nil end
  local overview_ids = not record and ids or parent and child_ids
  local scope = overview_ids and not state.view and not state.tutorial_preview and overview_scope(player, state, width, height)
  local plot = UI.plot(container)
  local matches = same_scope(state.overview, scope)
  local show = full == "show"
  if show then full = false end
  if scope and matches and not state.view and not UI.stale_views(container) then
    scope = state.overview
    if not ready and (only_auto or show) and (overview_job(player.index) or SK.draw_pending(player.index)) then return end
    if show then
      local due = SK.cell_chart_due(player, plot, scope, state.chart)
      if not due then return end
      only_auto = due == "refresh"
    end
  end
  if not ready then
    UI.cancel_overview(player.index)
    SK.cancel_draw(player.index)
  end
  if not matches or full or not (only_auto or show or ready) then
    if state.overview or scope then SK.retire_cell_chart(player.index, plot) end
    state.overview, state.overview_rows, state.overview_order = scope, nil, nil
  else
    scope = state.overview
  end
  local staged = scope and not game.tick_paused and large_overview(overview_ids, records, parent)
  local stage
  if staged or ready or showing_history then
    -- Saved boundaries suffice for the immediate list. Legacy boundaries and
    -- missing-member badges are resolved with the overview's machine batches.
    local ports = {}
    for _, id in ipairs(ids) do ports[id] = records[id].ports or { inputs = {}, outputs = {} } end
    stage = Flow.stages(ids, records, ports)
    if ready and state.overview_order then
      ids = state.overview_order
    else
      Flow.order_ids(ids, stage)
    end
  else
    ids = Flow.ids(state.sidx, state.scope)
  end
  local stops, rail_groups = RailUI.scope(records, ids, state.selected)
  local has_rail = next(stops) ~= nil
  if state.view then
    if state.overview then SK.retire_cell_chart(player.index, plot) end
    state.overview, state.overview_rows, state.overview_order = nil, nil, nil
  end
  -- Give the list the extra action width only when the Flow toolbar has room.
  local available = width - SPLIT_GAP - 2 * VIEW_PADDING - WIDE_SIDEBAR_MIN_CONTENT
  local sidebar_width = math.max(SIDEBAR_WIDTH, math.min(SIDEBAR_WIDTH + ACTION_SIZE, available))
  local side = math.min(sidebar_width, math.floor(width * 0.32))
  local view_width, view_height = width - side - SPLIT_GAP, height - TAB_HEADER
  local content_width, content_height = view_width - 2 * VIEW_PADDING, view_height - 2 * VIEW_PADDING
  local split = container.ssk_cell_split
  if full or not split or UI.stale_views(container) or split.tags.ssk_cells_view_padding ~= VIEW_PADDING
    or split.tags.ssk_cells_sidebar_width ~= side
    or not split.ssk_cell_views.tags.view_ids or state.had_rail ~= has_rail or state.had_power ~= has_power then
    state.had_rail, state.had_power, state.listed = has_rail, has_power, nil
    if split and not state.tutorial_preview then
      SK.retire_cell_chart(player.index, plot)
      SK.retire_cell_layout(player.index, split)
    else
      container.clear()
    end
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
      sprite = "utility/add", tooltip = Loc.join(Loc("elec-cell-tool-description"), "\n", Loc("cells-tips-link")),
      tags = { ssk_ui = "cell_new" } }
    local views = split.add { type = "tabbed-pane", name = "ssk_cell_views", style = "tabbed_pane_with_no_side_padding",
      tags = { ssk_ui = "cell_views", view_ids = UI.view_ids(has_rail, has_power) } }
    views.style.top_margin = 0
    -- A fixed width keeps wide cells inside the window; the chart scrolls instead.
    views.style.width = view_width
    local flow_tab = views.add { type = "tab", caption = Loc("help-flow"), tooltip = Loc("cells-flow-tab") }
    local right = views.add { type = "frame", name = "ssk_cell_chart", style = "inside_deep_frame", direction = "vertical" }
    views.add_tab(flow_tab, right)
    local panels = {right}
    local history_tab = views.add { type = "tab", name = "ssk_cell_history_tab", caption = Loc("help-history"),
      tooltip = Loc("cells-history-tab") }
    local history_panel = views.add { type = "frame", name = "ssk_cell_history", style = "inside_deep_frame", direction = "vertical" }
    views.add_tab(history_tab, history_panel)
    panels[#panels + 1] = history_panel
    build_history(history_panel)
    if has_power then
      local power_tab = views.add { type = "tab", name = "ssk_cell_power_tab", caption = Loc("elec-cell-power-tab"),
        tooltip = Loc("elec-cell-power-tab-tip") }
      local power = views.add { type = "frame", name = "ssk_cell_power", style = "inside_deep_frame", direction = "vertical" }
      views.add_tab(power_tab, power)
      panels[#panels + 1] = power
      build_power(power)
    end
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
    local toolbar = right.add { type = "frame", name = "ssk_cell_toolbar", style = "subheader_frame", direction = "horizontal" }
    toolbar.style.horizontally_stretchable, toolbar.style.vertical_align = true, "center"
    toolbar.style.top_padding, toolbar.style.bottom_padding = 0, 0
    local title = toolbar.add { type = "flow", name = "ssk_cell_title", direction = "horizontal" }
    title.style.vertical_align = "center"
    title.style.horizontally_stretchable, title.style.vertically_stretchable = true, false
    local trail = title.add { type = "flow", name = "ssk_cell_trail", direction = "horizontal", tags = {} }
    trail.style.vertical_align, trail.style.horizontal_spacing = "center", 6
    trail.style.left_padding = 8
    local heading = title.add { type = "label", name = "ssk_cell_heading", style = "subheader_caption_label" }
    heading.style.single_line, heading.style.horizontally_squashable = true, true
    title.add { type = "empty-widget" }.style.horizontally_stretchable = true
    local draw = title.add { type = "label", name = "ssk_cell_power_draw", style = "subheader_semibold_label",
      tooltip = Loc("elec-cell-full-speed-draw-tip") }
    draw.style.single_line, draw.style.right_padding = true, 8
    draw.visible = false
    local divider = title.add { type = "line", name = "ssk_cell_power_draw_divider", direction = "vertical" }
    divider.style.height, divider.style.right_margin = 20, 8
    divider.visible = false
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
    toolbar.style.height = FLOW_TITLE_HEIGHT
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
  local function sidebar_icon(record)
    local row = state.overview_rows and state.overview_rows[record.id]
    local icon
    if row then icon = row.sprite
    elseif record.display_item or (not staged and (not showing_history or record.display_item ~= nil)) then
      icon = Cells.display_item(record, record.display_item == nil and Cells.members(record) or nil)
    end
    if icon then return "[img=" .. icon .. "] " end
    return Cells.power_type(record, grid_cache) == "electricity" and Cells.POWER_BADGE or ""
  end
  local function add_cell_name(id, missing, has_children, favourite)
    local name = (missing and "[img=utility/warning_icon] " or "") .. sidebar_icon(records[id]) .. cell_name(id)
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
    local record = records[state.scope]
    if Cells.power_type(record, grid_cache) == "electricity" then name = sidebar_icon(record) .. name end
    items[#items + 1] = Loc("cells-whole-named", name)
    nav[#nav + 1] = { id = state.scope, whole = true }
    signature[#signature + 1] = "whole" .. name
  end
  for _, id in ipairs(favourite_order(ids, favs)) do
    local has_children = children[id] and #children[id] > 0
    -- Scan power slots only when inspecting their cell. A solar farm can have
    -- thousands of members, even when its row is incidental to this view.
    local row = state.overview_rows and state.overview_rows[id]
    local missing = row and row.missing or not staged and Cells.missing(records[id], id ~= state.selected) or 0
    add_cell_name(id, missing > 0, has_children, favs[id])
    nav[#nav + 1] = { id = id, expandable = has_children }
    expanded = expanded or has_children
  end
  local list_scope = table.concat(path, ",") .. ":" .. tostring(state.sidx)
  local listed = table.concat(signature, ",") .. ":" .. list_scope
  local overlay_w = (expanded and 3 or 2) * ACTION_SIZE
  local scroll = sidebar.ssk_cell_list_scroll
  if not scroll or scroll.tags.scope ~= list_scope or scroll.tags.actions_width ~= overlay_w then
    if scroll then scroll.destroy() end
    scroll = sidebar.add { type = "scroll-pane", name = "ssk_cell_list_scroll", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never", vertical_scroll_policy = "auto", tags = {scope = list_scope, actions_width = overlay_w} }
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
  views.ssk_cell_history_tab.enabled = record ~= nil
  views.ssk_cell_history_tab.tooltip = Loc(record ~= nil and "cells-history-tab" or "cells-history-select-cell")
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
  elseif state.view == "power" and record then
    Outlines.show(player, records, { state.selected })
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
  if showing_history then
    local panel = views.ssk_cell_history
    panel.style.width, panel.style.height = view_width, view_height
    fill_history(player, panel, state, record, cell_name, editable, content_width,
      math.max(100, content_height - FLOW_TITLE_HEIGHT - 4), only_auto)
    state.rendered_selection = false
    return
  end
  if UI.rail_view(state) then
    local panel = state.view == "train_stops" and views.ssk_cell_train_stops or views.ssk_cell_train_history
    state.rail = state.rail or {}
    RailUI.render(player, panel, stops, rail_groups, state, content_width, content_height,
      state.selected and records[state.selected], only_auto)
    state.rendered_selection = false
    return
  end
  if state.view == "map" then state.rendered_selection = false; return end
  if state.view == "power" then
    local power = views.ssk_cell_power
    power.style.width, power.style.height = view_width, view_height
    fill_power(power, state, record, cell_name, editable, content_width, content_height, selected_connections())
    state.rendered_selection = false
    return
  end
  if state.view == "rate" then
    local panel, selected = views.ssk_cell_rate, state.selected and records[state.selected]
    RateUI.render(panel, selected, state.period, content_width, only_auto)
    state.rendered_selection = false
    return
  end
  local mode = UI.mode(state)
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
  local draw = bar.ssk_cell_title.ssk_cell_power_draw
  local has_consumers = not state.tutorial_preview and record and (record.electric_count or 0) > 0
  local power
  if has_consumers then
    if staged or ready then
      local row = state.overview_rows and state.overview_rows[record.id]
      power = row and row.power
    else
      power = Electricity.consumer_draw(record)
    end
  end
  draw.visible = power and power.consumer_count > 0 or false
  bar.ssk_cell_title.ssk_cell_power_draw_divider.visible = draw.visible
  if draw.visible then
    draw.caption = Loc("elec-cell-full-speed-draw", Electricity.watts(power.draw_w))
  end
  local chart = state.chart
  if chart.show_labels == nil then chart.show_labels = true end
  chart.sidx, chart.period = state.sidx, state.period
  chart.cell_panel = not state.tutorial_preview or nil
  chart.split_raw, chart.is_cell_chart = false, true
  local controls = bar.ssk_cell_title
  controls.ssk_show_labels.state = chart.show_labels == true
  controls.ssk_chart_settings.toggled = chart.settings_open == true
  controls.ssk_cell_flow_jump.enabled = state.selected ~= nil
  local changed = state.rendered_selection ~= state.selected
  state.rendered_selection = state.selected
  local body = right.ssk_cell_body
  local plot = body.ssk_cell_plot
  local view_h = math.max(100, content_height - FLOW_TITLE_HEIGHT - 4)
  if staged and not ready then
    local sidebar_stage = (not parent or parent.id == state.scope) and stage
    local build_ids = {}
    for i, id in ipairs(overview_ids) do
      build_ids[i] = id
      if not records[id].ports then sidebar_stage = nil end
    end
    local job = { container = container, state = state, scope = scope, only_auto = only_auto, tick = game.tick,
      build = Flow.start_overview(parent and parent.id, { mode = mode, period = state.period, surface = state.sidx,
        scope = state.scope, consumer_draw = has_consumers }, build_ids, sidebar_stage) }
    local pane = plot.ssk_sp
    if not pane or not pane.ssk_canvas then
      if pane then pane.visible = false end
      if body.ssk_cell_ratio then
        body.ssk_cell_ratio.destroy()
        plot.style.minimal_width, plot.style.maximal_width = 0, content_width
        plot.style.horizontally_stretchable = true
      end
      local progress = plot.add { type = "flow", direction = "vertical", name = "ssk_cell_collecting" }
      progress.style.width, progress.style.height = content_width, view_h
      progress.style.horizontal_align, progress.style.vertical_align = "center", "center"
      progress.add { type = "label", caption = Loc("sankey-drawing-chart") }
      job.progress, job.pane = progress, pane
    end
    if chart.settings_open or plot.ssk_settings then
      SK.cell_settings(plot, chart, content_width, view_h, mode == "measured")
    end
    local queue = storage.cell_overviews or { jobs = {}, last = 0 }
    queue.jobs[player.index], storage.cell_overviews = job, queue
    return
  end
  local graph = ready or UI.graph(state)
  graph.chart_zoom, graph.overview = true, scope
  graph.empty = #ids == 0 and Loc("cells-empty-surface", Su.rich(state.sidx and game.surfaces[state.sidx] or player.surface))
    or graph.choose_outputs and Loc("cells-choose-outputs")
    or graph.power_flow and Loc(mode == "measured" and "elec-flow-idle" or "elec-flow-no-capacity")
    or mode == "measured" and Loc("cells-flow-no-crafts", Sampler.duration(graph.requested or state.period or Sampler.DEFAULT_PERIOD))
    or Loc("cells-flow-empty")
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
  SK.fill(player, plot, chart, plot_width, view_h, full or changed, only_auto, graph, nil, nil,
    scope and controls.ssk_zoom)
  controls.ssk_zoom.caption = SK.zoom_caption(chart)
  -- Cap the viewport to the frame so content wider than the chart scrolls.
  if plot.ssk_sp then plot.ssk_sp.style.maximal_width = plot_width end
end

return UI
