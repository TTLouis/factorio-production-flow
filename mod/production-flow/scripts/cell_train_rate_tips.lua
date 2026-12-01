local Intervals = require("scripts.cell_train_intervals")
local Loc = require("scripts.locale")
local Sampler = require("scripts.sampler")
local compact = require("scripts.compact_number")

local Tips = {}

local function number(value)
  return compact(value, 4)
end

local function per_minute(rate)
  return rate and rate * 60
end

local function explain(meaning, ...)
  return Loc.join(meaning, "\n\n", Loc("train-rate-calculation"), "\n", Loc.join_list({...}, "\n"))
end

function Tips.header(caption, show_icon)
  return show_icon == false and caption or Loc.join(caption, " [img=info]")
end

function Tips.summary(first, first_tip, second, second_tip)
  return Loc.join("[font=default-semibold]", first, "[/font]\n", first_tip,
    "\n\n[font=default-semibold]", second, "[/font]\n", second_tip)
end

function Tips.set(grid, field, tip)
  grid[field].tooltip = tip
  local label = grid[field .. "_label"]
  if label then label.tooltip = tip end
end

local function rail_share(rate, other, rail_rate)
  return Loc("train-rate-rail-calc", number(per_minute(rate)), number(other or 0), number(per_minute(rail_rate)))
end

function Tips.required_rate(row, rail_target)
  if row.unavailable_tip then return row.unavailable_tip end
  if rail_target and row.shared then return Loc("rail-shared-rate-tip") end
  if not row.rate then return Loc("train-rate-target-unknown") end
  local calc = Loc("train-rate-required-calc", number(row.rate), number(per_minute(row.rate)))
  if rail_target then
    return explain(Loc("train-rate-target-tip"), calc, rail_share(row.rate, row.other, row.rail_rate))
  end
  return explain(Loc("cells-interval-required-rate-tip"), calc)
end

function Tips.measured_rate(value, required, seconds, period, fuel)
  if fuel then return Loc("train-rate-fuel-unmeasured") end
  if not value then return Loc("train-rate-measured-unknown") end
  local meaning = Loc("cells-interval-measured-rate-tip", Sampler.duration(period))
  if required and required > 0 then
    meaning = Loc.join(meaning, " ", Loc("train-rate-measured-colour", number(per_minute(required))))
  end
  return explain(meaning, Loc("train-rate-measured-calc", number(seconds), number(value), number(per_minute(value))))
end

function Tips.moved(row)
  local meaning = Loc(row.shared and "train-rate-moved-shared" or "rail-moved-tip")
  if row.measured_fuel and not row.shared then
    meaning = Loc.join(meaning, " ", Loc("train-rate-fuel-unmeasured"))
  end
  if not row.shared and row.rail_rate and row.rail_rate > 0 then
    meaning = Loc.join(meaning, " ", Loc("train-rate-moved-colour"))
  end
  local calc = row.per_minute and Loc("train-rate-moved-calc", number(row.moved), number(row.minutes), number(row.per_minute))
    or Loc("train-rate-moved-unknown")
  return explain(meaning, calc)
end

function Tips.required_interval(row, other, rail_rate, shared)
  if row.unavailable_tip then return row.unavailable_tip end
  if shared then return Loc("rail-shared-rate-tip") end
  if not rail_rate then return Loc("train-rate-target-unknown") end
  local interval = Intervals.required(rail_rate, row.payload)
  local calc = interval == 0 and Loc("train-rate-no-train")
    or interval and Loc("train-rate-required-interval-calc", number(row.payload), number(per_minute(rail_rate)), number(interval))
    or Loc("train-rate-load-unknown")
  return explain(Loc("cells-interval-assumption"), calc, rail_share(row.rate, other, rail_rate))
end

function Tips.observed_interval(row, required, partial)
  local meaning = Loc("cells-interval-observed-tip")
  if partial then
    meaning = Loc.join(meaning, " ", Loc("cells-interval-filtered-tip"))
  elseif required and required > 0 then
    meaning = Loc.join(meaning, " ", Loc("train-rate-observed-colour"))
  end
  local calc = row.observed and Loc("train-rate-observed-calc", number((row.last - row.first) / 3600),
    number(row.visits - 1), number(row.observed)) or Loc("train-rate-observed-unknown")
  return explain(meaning, calc)
end

function Tips.payload(load, kind)
  local calc = load and Loc(kind == "fluid" and "train-rate-fluid-load-calc" or "train-rate-item-load-calc", number(load))
    or Loc("train-rate-load-unknown")
  return explain(Loc("cells-interval-payload"), calc)
end

local function handoff_unknown(h)
  return Loc(h and h.unavailable or "cells-handoff-unknown")
end

function Tips.buffer(h, rail_rate, shared)
  if not h or h.rate == nil then
    local reason = handoff_unknown(h)
    return shared and Loc.join(reason, "\n\n", Loc("rail-shared-rate-tip")) or reason
  end
  local meaning = Loc("train-rate-buffer-tip")
  if shared then
    meaning = Loc.join(meaning, " ", Loc("rail-shared-rate-tip"))
  elseif rail_rate then
    meaning = Loc.join(meaning, " ", Loc("train-rate-buffer-target", number(per_minute(rail_rate))))
  end
  local calc = h.seconds and Loc("train-rate-buffer-calc", number(h.payload), number(h.seconds), number(per_minute(h.rate)))
    or Loc("train-rate-buffer-zero")
  return explain(meaning, calc)
end

function Tips.transfer(h)
  if not h or h.rate == nil then return handoff_unknown(h) end
  local calc = h.seconds and Loc("train-rate-transfer-calc", number(h.slowest_load), number(h.slowest_rate), number(h.seconds))
    or Loc("train-rate-transfer-blocked")
  return explain(Loc("train-rate-transfer-tip"), calc)
end

function Tips.dwell(h)
  local calc = h and h.dwell and Loc("train-rate-dwell-calc", number(h.dwell * 60), number(h.dwell))
    or Loc("train-rate-dwell-unknown")
  return explain(Loc("train-rate-dwell-tip"), calc)
end

function Tips.handoff(h, rail_rate, shared)
  local detail = h and h.rate and Loc("cells-handoff-detail", h.station, h.train, number(per_minute(h.rate)), number(h.seconds), number(h.dwell))
    or handoff_unknown(h)
  local legend = Loc("train-rate-handoff-legend", Loc("cells-handoff-fits"), Loc("cells-handoff-slow"),
    Loc("cells-handoff-short"), Loc("cells-handoff-occupied"), Loc("cells-handoff-check-dwell"), Loc("transfers-unknown"))
  local calc = shared and Loc("rail-shared-rate-tip") or h and h.payload and rail_rate and rail_rate > 0
    and Loc("train-rate-handoff-calc", number(h.payload), number(per_minute(rail_rate)), number(h.payload / rail_rate))
  if calc then return explain(legend, detail, calc) end
  return explain(legend, detail)
end

function Tips.other(side, rate, other, rail_rate)
  local meaning = Loc(side == "inputs" and "cells-interval-supply-tip" or "cells-interval-removal-tip")
  return explain(meaning, rail_rate and rail_share(rate, other, rail_rate) or Loc("train-rate-target-unknown"))
end

return Tips
