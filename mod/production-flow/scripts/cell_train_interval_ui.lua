local Cells = require("scripts.cells")
local Flow = require("scripts.cell_flow")
local Intervals = require("scripts.cell_train_intervals")
local History = require("scripts.cell_rail_history")
local Rail = require("scripts.cell_rail")
local Handoff = require("scripts.cell_train_handoff")
local Loc = require("scripts.locale")
local Sampler = require("scripts.sampler")
local Layout = require("scripts.transfer_history_layout")
local Tips = require("scripts.cell_train_rate_tips")
local compact = require("scripts.compact_number")

local UI = {}
local function number(value)
  return compact(value, 4)
end

local function interval_caption(interval)
  if interval == 0 then return Loc("cells-interval-none") end
  return number(interval)
end

local function show_observed(label, observed, required, width, partial)
  label.style = not partial and observed and required and required > 0
    and (observed <= required and "green_label" or "red_label") or "label"
  label.style.maximal_width, label.style.single_line = width, false
end

local function measured_rate(net, key, side)
  local value = net and net[key]
  return net and value ~= false and math.max(0, (value or 0) * (side == "inputs" and -1 or 1)) or nil
end

local function show_measured(label, measured, required, width)
  label.caption = number(measured and measured * 60)
  label.style = measured and required and required > 0
    and (measured >= required and "green_label" or "red_label") or "label"
  label.style.maximal_width, label.style.single_line = width, false
end

local handoff_labels = {
  unknown = Loc("transfers-unknown"), idle = "—", slow = Loc("cells-handoff-slow"),
  fits = Loc("cells-handoff-fits"), short = Loc("cells-handoff-short"), dwell = Loc("cells-handoff-check-dwell"),
  occupied = Loc("cells-handoff-occupied"),
}

function UI.show_handoff(label, h, rail_rate, width, shared)
  local status = Handoff.status(h, rail_rate)
  if shared then
    status = h and h.seconds and h.dwell and h.seconds > h.dwell and "short" or "unknown"
  end
  label.caption = handoff_labels[status]
  label.style = (status == "slow" or status == "short" or status == "occupied") and "red_label"
    or status == "unknown" and "grey_label" or "label"
  label.style.maximal_width, label.style.single_line = width, false
  label.tooltip = Tips.handoff(h, rail_rate, shared)
end

function UI.unavailable_tip(row, meta)
  return Flow.capacity_warning(meta)
    or (row.unresolved and Loc("cells-rate-fuel-unknown"))
    or (row.directional_unknown and Loc("cells-interval-directional-unknown"))
    or nil
end

local function update_transport(card, row, other)
  local comparison, metrics = card.comparison, card.metrics
  local tags = metrics.other.tags
  local rail_rate, h = Intervals.rail_rate(row.rate, other), row.handoff
  local required = Intervals.required(rail_rate, row.payload)
  comparison.required.caption = interval_caption(required)
  comparison.required.tooltip = Tips.required_interval(row, other, rail_rate)
  if row.partial and not row.unavailable_tip then
    comparison.required.tooltip = Loc.join(Loc("rail-shared-rate-tip"), "\n\n", comparison.required.tooltip)
  end
  comparison.observed.caption = number(row.observed)
  comparison.observed.tooltip = Tips.observed_interval(row, required, row.partial)
  show_observed(comparison.observed, row.observed, required, tags.compare_width, row.partial)

  local rates, cadence = tags.units, Loc("cells-interval-per-train")
  local required_title, measured_title = Loc("cells-interval-required"), Loc("cells-interval-measured")
  local observed_title = Loc("rail-observed")
  comparison.required_header.tooltip = Tips.summary(rates, comparison.required_rate.tooltip, cadence, comparison.required.tooltip)
  comparison.measured_header.tooltip = Tips.summary(rates, comparison.measured_rate.tooltip, cadence, comparison.observed.tooltip)
  comparison.rate_header.tooltip = Tips.summary(required_title, comparison.required_rate.tooltip, measured_title, comparison.measured_rate.tooltip)
  comparison.cadence_header.tooltip = Tips.summary(required_title, comparison.required.tooltip, observed_title, comparison.observed.tooltip)

  Tips.set(metrics, "other", Tips.other(tags.side, row.rate, other, rail_rate))
  card.heading.edit_other.tooltip = metrics.other.tooltip
  Tips.set(metrics, "buffer", Tips.buffer(h, rail_rate, row.partial))
  UI.show_handoff(metrics.handoff, h, rail_rate, tags.value_width, row.partial)
  metrics.handoff_label.tooltip = metrics.handoff.tooltip
end

local function update_card(card, row, measured, seconds, period, other)
  local comparison, metrics = card.comparison, card.metrics
  local tags = metrics.other.tags
  local h = row.handoff
  tags.rate, tags.payload, tags.observed, tags.handoff = row.rate, row.payload, row.observed, h
  tags.visits, tags.first, tags.last = row.visits, row.first, row.last
  tags.partial, tags.unavailable_tip = row.partial, row.unavailable_tip
  metrics.other.tags = tags
  comparison.required_rate.caption = number(row.rate and row.rate * 60)
  comparison.required_rate.tooltip = Tips.required_rate(row)
  local measured_value, measured_tip
  if row.directional_unknown then
    measured_tip = Loc("cells-interval-directional-unknown")
  else
    measured_value = measured_rate(measured, row.key, tags.side)
    measured_tip = Tips.measured_rate(measured_value, row.rate, seconds, period, measured and measured[row.key] == false)
  end
  comparison.measured_rate.tooltip = measured_tip
  show_measured(comparison.measured_rate, measured_value, row.rate, tags.compare_width)
  metrics.payload.caption = number(row.payload)
  Tips.set(metrics, "payload", Tips.payload(row.payload, row.key and row.key:match("^([^/]+)")))
  metrics.buffer.caption = number(h and h.rate and 60 * h.rate)
  metrics.transfer.caption = number(h and h.seconds)
  Tips.set(metrics, "transfer", Tips.transfer(h))
  metrics.dwell.caption = number(h and h.dwell)
  Tips.set(metrics, "dwell", Tips.dwell(h))
  update_transport(card, row, other)
end

local function add_material(list, record, state, side, row, measured, seconds, period, width, names)
  local card = list.add {type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical",
    tags = {ssk_interval_card = row.key, side = side}}
  card.style.minimal_width, card.style.horizontally_stretchable = width, true
  card.style.padding = {4, 8}
  local metrics_width = width - 24
  local key_width = math.min(124, math.floor(metrics_width * 0.55))
  local value_width = metrics_width - key_width
  local kind, name = row.key:match("^([^/]+)/(.+)$")
  local prototype = prototypes[kind] and prototypes[kind][name]
  local material = prototype and Loc.join("[img=", row.key, "] ", prototype.localised_name) or name
  local heading = card.add {type = "flow", name = "heading", direction = "horizontal"}
  heading.style.horizontally_stretchable, heading.style.vertical_align = true, "center"
  local title = heading.add {type = "label", style = "caption_label",
    caption = Loc(side == "inputs" and "cells-rate-input" or "cells-rate-output", material)}
  title.style.single_line, title.style.maximal_width = false, width - 56
  heading.add {type = "empty-widget"}.style.horizontally_stretchable = true
  local adjustments = state.other_transport and state.other_transport[record.id] or {}
  local other = adjustments[side .. "/" .. row.key]
  heading.add {type = "sprite-button", name = "edit_other", style = "tool_button", sprite = "utility/rename_icon",
    tags = {ssk_interval_edit = row.key}}
  local stations = {}
  for _, stop in ipairs(row.stations) do stations[#stations + 1] = names[stop.unit] end
  local station_names = card.add {type = "label", name = "stations", caption = Loc.join_list(stations, ", ")}
  station_names.style.single_line, station_names.style.maximal_width = false, width - 16
  local comparison = card.add {type = "table", name = "comparison", column_count = 3}
  comparison.style.horizontal_spacing, comparison.style.cell_padding = 4, 0
  local unit_width = math.max(84, math.floor((width - 24) * 0.40))
  local compare_width = math.floor((width - 24 - unit_width) / 2)
  local header_width = math.max(compare_width, math.floor(metrics_width * 0.35))
  local function cell(caption, name, column_width)
    local entry = comparison.add {type = "label", name = name, caption = caption}
    entry.style.maximal_width, entry.style.single_line = column_width or compare_width, false
    return entry
  end
  local units = Loc(kind == "fluid" and "cells-interval-fluid-minute" or "cells-interval-items-minute")
  cell("")
  cell(Tips.header(Loc("cells-interval-required")), "required_header", header_width)
  cell(Tips.header(Loc("cells-interval-measured")), "measured_header", header_width)
  cell(Tips.header(units), "rate_header", unit_width)
  cell("", "required_rate")
  cell("", "measured_rate")
  cell(Tips.header(Loc("cells-interval-per-train")), "cadence_header", unit_width)
  cell("", "required")
  cell("", "observed")
  local grid = card.add {type = "table", name = "metrics", column_count = 2}
  grid.style.horizontal_spacing, grid.style.cell_padding = 8, 0
  local function metric(label, id, show_icon)
    local key = grid.add {type = "label", name = id .. "_label", caption = Tips.header(label, show_icon)}
    key.style.maximal_width, key.style.single_line = key_width, false
    local entry = grid.add {type = "label", name = id}
    entry.style.maximal_width, entry.style.single_line = value_width, false
    return entry
  end
  local tags = {ssk_interval_other = row.key, cell = record.id, side = side, units = units,
    value_width = value_width, compare_width = compare_width}
  local other_label = grid.add {type = "label", name = "other_label",
    caption = Tips.header(Loc(side == "inputs" and "cells-interval-supply" or "cells-interval-removal"))}
  other_label.style.single_line, other_label.style.maximal_width = false, key_width
  local field = grid.add {type = "textfield", name = "other", text = other and tostring(other) or "", numeric = true,
    allow_decimal = true, allow_negative = false, tags = tags}
  field.style.width = 62
  field.visible, other_label.visible = other ~= nil, other ~= nil
  metric(Loc("cells-interval-load"), "payload")
  metric(Loc("cells-handoff-rate"), "buffer")
  metric(Loc("cells-handoff-seconds"), "transfer", key_width >= 124)
  metric(Loc("cells-handoff-dwell"), "dwell")
  metric(Loc("cells-handoff-heading"), "handoff")
  update_card(card, row, measured, seconds, period, other)
end

local function render(section, record, state, ports, rows, measured, seconds, period)
  local width = section.tags.width
  local list = section.ssk_rail_rate_list
  if not list then
    section.clear()
    local strip = Layout.strip(section, "ssk_rail_header")
    strip.add {type = "label", style = "subheader_caption_label", caption = Loc("cells-train-intervals")}
    strip.add {type = "empty-widget"}.style.horizontally_stretchable = true
    strip.add {type = "sprite-button", style = "tool_button", sprite = "utility/refresh",
      tooltip = Loc("ui-refresh"), tags = {ssk_ui = "cell_interval_refresh"}}
    list = section.add {type = "scroll-pane", name = "ssk_rail_rate_list", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never"}
    list.style.horizontally_stretchable, list.style.vertically_stretchable, list.style.padding = true, true, 4
  end
  list.clear()
  if not next(ports.inputs) and not next(ports.outputs) then
    local empty = list.add {type = "label", caption = Loc("cells-interval-no-ports")}
    empty.style.single_line, empty.style.maximal_width = false, width - 16
    return
  end
  local names = History.stop_captions(record.stops)
  local count = width >= 440 and 2 or 1
  local card_width = math.floor((width - 16 - Layout.SCROLL_GUTTER - (count - 1) * Layout.GAP) / count)
  -- Give each column the same minimum, then let Factorio distribute the
  -- actual scroll viewport, including any width reclaimed from its scrollbar.
  local grid = list.add {type = "table", name = "ssk_train_columns", column_count = count}
  grid.style.horizontally_stretchable = true
  grid.style.cell_padding = 0
  grid.vertical_centering = false
  grid.style.horizontal_spacing, grid.style.vertical_spacing = Layout.GAP, Layout.GAP
  local separate = count == 2 and next(ports.inputs) and next(ports.outputs)
  for _, side in ipairs(Cells.SIDES) do
    local column = grid
    if separate then
      column = grid.add {type = "flow", name = side, direction = "vertical"}
      column.style.horizontally_stretchable = true
      column.style.vertical_spacing = Layout.GAP
    end
    for _, row in ipairs(rows[side]) do
      add_material(column, record, state, side, row, measured, seconds, period, card_width, names)
    end
  end
end

-- Keep the edit control and its text while updating the estimate it uses.
local function refresh(section, rows, measured, seconds, period)
  local function update(element)
    local key, side = element.tags.ssk_interval_card, element.tags.side
    if not key or not side then
      for _, child in ipairs(element.children) do update(child) end
      return
    end
    local row = rows[side][key] or {key = key, unavailable_tip = Loc("cells-interval-no-ports")}
    update_card(element, row, measured, seconds, period, tonumber(element.metrics.other.text))
  end
  update(section)
end

local function has_open_edit(element)
  if element.tags.ssk_interval_card then
    local field = element.metrics.other
    return field.visible and field.tags and field.tags.editing == true
  end
  for _, child in ipairs(element.children) do
    if has_open_edit(child) then return true end
  end
  return false
end

-- Defer automatic rebuilds for cargo changes while an adjustment is open.
-- Manual refresh always rebuilds the cards.
function UI.render(section, record, state, only_auto)
  local period = state.period or Sampler.DEFAULT_PERIOD
  local from = math.max(record.since or 0, game.tick - 60 * period)
  local filter = state.rail.filter
  local visits, truncated = Rail.read_history(record.stops, from, filter ~= 0 and filter or nil)
  local boundary = Cells.boundary(record)
  local capacity, meta = Flow.boundary_rates(record, "capacity", period, boundary)
  local catalog = Intervals.station_materials(record, from, nil, capacity, visits)
  local ports = Intervals.for_stop(catalog, filter)
  ports.boundary = boundary
  local measured, seconds = Flow.boundary_rates(record, "measured", period, ports)
  local parts = {}
  for unit, cargo in pairs(ports.by_stop) do
    for _, side in ipairs(Cells.SIDES) do
      for key in pairs(cargo[side]) do
        local partial = ports.partial and ports.partial[side][key]
        parts[#parts + 1] = unit .. "/" .. side .. "/" .. key .. "/" .. tostring(partial or false) .. "/" .. Rail.name(record.stops[unit])
      end
    end
  end
  table.sort(parts)
  local signature = table.concat(parts, "\n")
  local rows, by_key, capacity_parts = {}, {}, {}
  local lookup = Rail.scheduled_lookup()
  for _, side in ipairs(Cells.SIDES) do
    rows[side] = Intervals.rows(record, ports, side, capacity, from, visits, truncated, lookup)
    by_key[side] = {}
    for _, row in ipairs(rows[side]) do
      row.partial = ports.partial and ports.partial[side][row.key]
      row.unavailable_tip = UI.unavailable_tip(row, meta)
      by_key[side][row.key] = row
      capacity_parts[#capacity_parts + 1] = side .. "/" .. row.key .. "/"
        .. string.format("%.17g/%.17g", row.rate or -1, row.payload or -1)
        .. "/" .. tostring(row.directional_unknown) .. "/" .. tostring(row.unresolved)
    end
  end
  local capacity_signature = tostring(meta and meta.status) .. "/" .. tostring(meta and meta.reason)
    .. "\n" .. table.concat(capacity_parts, "\n")
  local tags = section.tags
  if only_auto and section.ssk_rail_rate_list
    and (has_open_edit(section) or (tags.cargo == signature and tags.capacity == capacity_signature)) then
    refresh(section, by_key, measured, seconds, period)
  else
    render(section, record, state, ports, rows, measured, seconds, period)
    local current_filter = filter or 0
    if tags.filter ~= nil and tags.filter ~= current_filter then section.ssk_rail_rate_list.scroll_to_top() end
    tags.filter = current_filter
    tags.cargo, tags.capacity = signature, capacity_signature
    section.tags = tags
  end
end

local function set_editing(field, editing)
  local grid = field.parent
  local visible = editing or (tonumber(field.text) or 0) > 0
  field.visible, grid.other_label.visible = visible, visible
  local tags = field.tags
  tags.editing = editing
  field.tags = tags
  grid.parent.heading.edit_other.toggled = editing
end

function UI.edit_other(button)
  local field = button.parent.parent.metrics.other
  local editing = field.tags.editing ~= true
  set_editing(field, editing)
  if editing then
    field.focus()
    field.select_all()
  end
end

function UI.confirm_other(field)
  if not field.valid or not field.tags.ssk_interval_other then return false end
  set_editing(field, false)
  return true
end

function UI.change_other(field, state)
  local tags = field.tags
  local key = tags.ssk_interval_other
  if not key or not state or tags.cell ~= state.selected or state.view ~= "train_history" then return false end
  local other = tonumber(field.text)
  if other and (other <= 0 or other == math.huge) then other = nil end
  if not Cells.save_transport_adjustment(state, tags.cell, tags.side .. "/" .. key, other) then return false end
  set_editing(field, true)
  update_transport(field.parent.parent, tags, other)
  return true
end

return UI
