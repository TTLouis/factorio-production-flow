local History = require("scripts.cell_rail_history")
local IntervalsUI = require("scripts.cell_train_interval_ui")
local Loc = require("scripts.locale")
local Tips = require("scripts.cell_train_rate_tips")
local compact = require("scripts.compact_number")

local Card = {}
local GAP = 4

local function grid(parent, name, columns)
  local table_rows = parent.add {type = "table", name = name, column_count = columns}
  table_rows.style.horizontal_spacing, table_rows.style.vertical_spacing, table_rows.style.cell_padding = GAP, 0, 0
  return table_rows
end

local function label(parent, name, caption, width, style, tip)
  local element = parent.add {type = "label", name = name, caption = caption, style = style or "label", tooltip = tip}
  element.style.width, element.style.single_line = width, false
  return element
end

local function pair(table_rows, title, name, key_width, value_width, show_icon)
  label(table_rows, name .. "_label", Tips.header(title, show_icon), key_width)
  label(table_rows, name, "", value_width)
end

function Card.create(card, inner)
  local wide = inner >= 282
  label(card, "material", "", inner, "caption_label")
  local comparison = grid(card, "comparison", wide and 3 or 2)
  local col = wide and math.floor((inner - 2 * GAP) / 3) or math.floor((inner - GAP) * 0.44)
  local key_width = inner - col - GAP
  if wide then
    label(comparison, nil, "", col)
    label(comparison, "units", "", col, "caption_label")
    label(comparison, "cadence", Tips.header(Loc("cells-interval-per-train")), col, "caption_label")
    for _, row in ipairs({{Loc("rail-observed"), "moved", "observed"}, {Loc("cells-interval-required"), "target", "required"}}) do
      label(comparison, row[2] .. "_label", Tips.header(row[1]), col)
      label(comparison, row[2], "", col)
      label(comparison, row[3], "", col)
    end
  else
    pair(comparison, Loc("rail-moved-rate"), "moved", key_width, col)
    pair(comparison, Loc("rail-target-rate"), "target", key_width, col)
    pair(comparison, Loc("rail-observed-cadence"), "observed", key_width, col)
    pair(comparison, Loc("rail-required-cadence"), "required", key_width, col)
  end

  local metrics = grid(card, "metrics", wide and 4 or 2)
  local span = wide and math.floor((inner - GAP) / 2) or inner
  local key = math.floor((span - GAP) * 0.70)
  local value = span - GAP - key
  pair(metrics, Loc("cells-interval-load"), "load", key, value)
  pair(metrics, Loc("cells-handoff-rate"), "buffer", key, value)
  pair(metrics, Loc("cells-handoff-seconds"), "transfer", key, value, key >= 128)
  pair(metrics, Loc("cells-handoff-dwell"), "dwell", key, value)
  local status = grid(card, "status", 2)
  pair(status, Loc("cells-handoff-heading"), "handoff", key, inner - GAP - key)
  card.tags = {col = col, status_width = inner - GAP - key}
end

local function observed_style(value, target, meets, shared)
  if shared or not value or not target or target <= 0 then return "label" end
  return meets and "green_label" or "red_label"
end

function Card.update(card, row)
  local kind, name = row.key:match("^([^/]+)/(.+)$")
  card.material.caption = Loc(row.side == "inputs" and "cells-rate-input" or "cells-rate-output",
    History.material_name({kind = kind, name = name}))
  local comparison, metrics, handoff = card.comparison, card.metrics, row.handoff
  local units = Loc(kind == "fluid" and "cells-interval-fluid-minute" or "cells-interval-items-minute")
  local cadence = Loc("cells-interval-per-train")
  local cell_rate = not row.shared and row.measured ~= nil
  local observed_rate = cell_rate and row.measured or row.per_minute
  local rail_target = row.rail_rate and 60 * row.rail_rate
  local target = cell_rate and row.rate and 60 * row.rate or rail_target
  comparison.moved.caption, comparison.observed.caption = compact(observed_rate, 4), compact(row.observed, 4)
  Tips.set(comparison, "moved", cell_rate and Tips.measured_rate(row.measured / 60, row.rate, row.measured_seconds, row.period)
    or Tips.moved(row))
  Tips.set(comparison, "observed", Tips.observed_interval(row, row.required, row.shared))
  comparison.moved.style = observed_style(observed_rate, target, observed_rate and target and observed_rate >= target, row.shared)
  comparison.observed.style = observed_style(row.observed, row.required, row.observed and row.required and row.observed <= row.required, row.shared)
  for _, field in ipairs({comparison.moved, comparison.observed}) do field.style.width, field.style.single_line = card.tags.col, false end
  local shared = not row.unavailable_tip and row.shared and Loc("rail-shared-rate")
  comparison.target.caption = shared or compact(rail_target, 4)
  Tips.set(comparison, "target", Tips.required_rate(row, true))
  comparison.required.caption = shared or row.required == 0 and Loc("rail-no-rate-needed") or compact(row.required, 4)
  Tips.set(comparison, "required", Tips.required_interval(row, row.other, row.rail_rate, row.shared))
  if comparison.units then
    local observed, required = Loc("rail-observed"), Loc("cells-interval-required")
    comparison.units.caption = Tips.header(units)
    comparison.units.tooltip = Tips.summary(observed, comparison.moved.tooltip, required, comparison.target.tooltip)
    comparison.cadence.tooltip = Tips.summary(observed, comparison.observed.tooltip, required, comparison.required.tooltip)
    comparison.moved_label.tooltip = Tips.summary(units, comparison.moved.tooltip, cadence, comparison.observed.tooltip)
    comparison.target_label.tooltip = Tips.summary(units, comparison.target.tooltip, cadence, comparison.required.tooltip)
  end
  metrics.load.caption, metrics.buffer.caption = compact(row.payload, 4), compact(handoff and handoff.rate and handoff.rate * 60, 4)
  metrics.transfer.caption, metrics.dwell.caption = compact(handoff and handoff.seconds, 4), compact(handoff and handoff.dwell, 4)
  Tips.set(metrics, "load", Tips.payload(row.payload, kind))
  Tips.set(metrics, "buffer", Tips.buffer(handoff, row.rail_rate, row.shared))
  Tips.set(metrics, "transfer", Tips.transfer(handoff))
  Tips.set(metrics, "dwell", Tips.dwell(handoff))
  IntervalsUI.show_handoff(card.status.handoff, handoff, row.rail_rate, card.tags.status_width, row.shared)
  card.status.handoff_label.tooltip = card.status.handoff.tooltip
end

return Card
