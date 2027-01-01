local Electricity = require("scripts.electricity")
local ElectricityBalance = require("scripts.electricity_balance")
local History = require("scripts.history")
local HistoryUI = require("scripts.history_ui")
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")

local Charts = {}
local PRECISION = {
  [60] = "one_minute", [600] = "ten_minutes", [3600] = "one_hour",
  [36000] = "ten_hours", [180000] = "fifty_hours", [900000] = "two_hundred_fifty_hours",
  [3600000] = "one_thousand_hours",
}
local COARSER_PERIOD = {
  [60] = 600, [600] = 3600, [3600] = 36000, [36000] = 180000, [180000] = 900000, [900000] = 3600000,
}
local SAMPLE_COUNT = 300
local TICKS_PER_SECOND = 60
local HISTORY_READ_TARGET = 1900
local HISTORY_REFRESH_TICKS = 180
local LIVE_REFRESH_TICKS = 300
local ICON = "tooltip-category-electricity"
local CATEGORIES = { "output", "input", "storage" }

function Charts.close_jump(us)
  local jump = us.bal_jump
  if not jump then return false end
  us.bal_jump = nil
  if jump.button.valid then jump.button.toggled = false end
  if jump.frame.valid then jump.frame.destroy() end
  return true
end

function Charts.open_jump(panel, us, button, targets, omitted, view_h)
  local width = math.min(340, us.bal_chart_w - 24)
  local max_list_h = math.max(84, math.min(8 * 28, view_h - 104))
  local rows_h = (#targets + (omitted > 0 and 1 or 0)) * 28
  local list_h = math.min(max_list_h, rows_h)
  local scrolls = rows_h > list_h
  -- Keep the overlay beside the plot so a live redraw can replace its contents.
  local frame = panel.add { type = "frame", name = "ssk_electricity_jump_flyout", style = "frame",
    direction = "vertical" }
  local title = frame.add { type = "flow", direction = "horizontal" }
  title.style.vertical_align, title.style.height, title.style.bottom_margin = "center", 24, 8
  title.add { type = "label", style = "frame_title", caption = Loc("elec-grid-jump-flyout-title"),
    ignored_by_interaction = true }
  title.add { type = "empty-widget", ignored_by_interaction = true }.style.horizontally_stretchable = true
  local close = title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = Loc("help-close"), tags = { ssk_electricity = "close_jump_flyout" } }
  local inner = frame.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  local deep = inner.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  deep.style.padding, deep.style.horizontally_stretchable = 0, true
  local scroll = deep.add { type = "scroll-pane", name = "ssk_electricity_jump_scroll", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = scrolls and "auto" or "dont-show-but-allow-scrolling" }
  scroll.style.height, scroll.style.horizontally_stretchable = list_h, true
  local list = scroll.add { type = "flow", direction = "vertical" }
  -- The outer frame has 8 px side insets, the shallow frame has 12 px padding.
  local row_w = width - 2 * (8 + 12) - (scrolls and 12 or 0)
  list.style.vertical_spacing, list.style.horizontally_stretchable, list.style.width = 0, true, row_w
  local tags = button.tags
  for i, target in ipairs(targets) do
    local caption, tooltip
    if target.kind == "landmark" then
      local icon_tag = target.entity and target.entity.valid and target.entity.name
        and ("[entity=" .. target.entity.name .. "] ") or ("[img=" .. ICON .. "] ")
      caption = Loc.join(icon_tag, target.caption)
      tooltip = target.entity and Loc("elec-grid-jump-flyout-landmark-tip", target.caption)
        or Loc("elec-grid-jump")
    else
      local name = Loc.join("[entity=", target.entity_name, "] ", target.caption)
      local x, y = math.floor(target.x), math.floor(target.y)
      caption = target.count == 1 and Loc("elec-grid-jump-flyout-generator", name, x, y)
        or Loc("elec-grid-jump-flyout-cluster", name, target.count, x, y)
      tooltip = Loc("elec-grid-jump-flyout-generator-tip", target.caption, target.count, target.x, target.y)
    end
    local row = list.add { type = "button", style = "list_box_item", caption = caption, tooltip = tooltip,
      tags = { ssk_electricity = "jump_target", index = i, surface = tags.surface, force = tags.force, anchor = tags.anchor } }
    row.style.width, row.style.height, row.style.horizontally_stretchable = row_w, 28, true
  end
  if omitted > 0 then
    local note = list.add { type = "label", style = "grey_label", caption = Loc("elec-grid-jump-flyout-omitted", omitted) }
    note.style.height, note.style.maximal_width, note.style.single_line = 28, row_w, true
  end
  local height = 4 + 24 + 8 + 4 + 24 + list_h + 16
  local top = -view_h + 8
  frame.style.width, frame.style.height, frame.style.bottom_padding = width, height, 16
  frame.style.left_margin = math.max(0, us.bal_chart_w - width - 24)
  frame.style.top_margin, frame.style.bottom_margin = top, -(top + height)
  button.toggled = true
  us.bal_jump = { frame = frame, button = button, close = close, list = list, targets = targets }
end

local function prototype(name)
  return prototypes and prototypes.entity[name]
end

local function grid_name(grid)
  return grid and (grid.platform_name or Loc("elec-bal-grid", grid.id)) or Loc("elec-bal-electricity")
end

local function live_caption(grid)
  if not grid then return "", "" end
  local missing = Loc("elec-bal-unavailable")
  local satisfaction = grid.satisfaction and string.format("%.1f%%", grid.satisfaction * 100) or missing
  local charge = grid.stored_j and Electricity.joules(grid.stored_j) or missing
  local capacity = grid.storage_capacity_j and Electricity.joules(grid.storage_capacity_j) or missing
  return Loc("elec-chart-live", satisfaction, charge, capacity), Loc("elec-chart-accumulator-charge", charge, capacity)
end

local function statistics(grid, period)
  if not grid then return nil, nil, Loc("elec-bal-no-grids") end
  if grid.shared then return nil, nil, Loc("elec-bal-shared-detail") end
  local network = grid.network
  local stats = network and network.valid and network.statistics
  local precision = defines.flow_precision_index[PRECISION[period]]
  if not (precision and stats and stats.valid) then return nil, nil, Loc("elec-bal-unavailable") end
  return stats, precision
end

local function queries_by_name(stats, category)
  local queries = {}
  for quality, counts in pairs(stats[category .. "_quality_counts"] or {}) do
    for name in pairs(counts) do
      local ids = queries[name] or {}
      queries[name] = ids
      ids[#ids + 1] = { name = name, quality = quality }
    end
  end
  for _, ids in pairs(queries) do
    table.sort(ids, function(a, b) return a.quality < b.quality end)
  end
  for name in pairs(stats[category .. "_counts"]) do
    if not queries[name] then queries[name] = { name } end
  end
  return queries
end

local function specifications(stats, count)
  local storage = queries_by_name(stats, "storage")
  local specs = {}
  for slot = 1, count do
    local entries = {}
    local queries = slot == 3 and storage or queries_by_name(stats, CATEGORIES[slot])
    for name, ids in pairs(queries) do
      local entity = prototype(name)
      local is_lightning = entity and entity.type == "lightning-attractor"
      entries[#entries + 1] = {
        name = name,
        queries = ids,
        caption = entity and entity.localised_name or name,
        sprite = entity and "entity/" .. name or ICON,
        storage = not is_lightning and (storage[name] ~= nil or (entity and entity.type == "accumulator")),
      }
    end
    table.sort(entries, function(a, b) return a.name < b.name end)
    specs[slot] = entries
  end
  return specs
end

local function read(stats, category, entry, precision, index)
  local total = 0
  for _, name in ipairs(entry.queries) do
    total = total + stats.get_flow_count {
      category = category, name = name, precision_index = precision, sample_index = index,
    }
  end
  return total
end

local function icon(sprite)
  return "[img=" .. sprite .. "]"
end

local function icon_name(entry)
  return Loc.join(icon(entry.sprite), " ", entry.caption)
end

local function amount(name, formatted)
  return Loc.join(name, "  ", formatted)
end

local function read_side(stats, entries, side, precision, scale)
  local rows, stored, total = {}, 0, 0
  for _, entry in ipairs(entries) do
    local watts = read(stats, CATEGORIES[side], entry, precision) * TICKS_PER_SECOND * scale
    if watts > 0 then
      total = total + watts
      if entry.storage then
        stored = stored + watts
      else
        entry.watts = watts
        rows[#rows + 1] = entry
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.watts ~= b.watts then return a.watts > b.watts end
    return a.name < b.name
  end)
  if #rows > 9 then
    local other, lines = 0, {}
    for i = 10, #rows do
      local row = rows[i]
      other = other + row.watts
      lines[#lines + 1] = amount(icon_name(row), Electricity.watts(row.watts))
      rows[i] = nil
    end
    rows[10] = { key = side == 1 and "electricity/other-gen" or "electricity/other-cons",
      caption = Loc("material-picker-other"), sprite = ICON, watts = other, folded = Loc.join_list(lines, "\n") }
  end
  if stored > 0 then
    rows[#rows + 1] = {
      key = side == 1 and "electricity/discharge" or "electricity/charge",
      caption = Loc(side == 1 and "elec-chart-discharge" or "elec-chart-charge"),
      sprite = prototype("accumulator") and "entity/accumulator" or ICON,
      watts = stored,
    }
  end
  return rows, total
end

function Charts.flow_graph(grid, period)
  local name = grid_name(grid)
  local generation, consumption = Loc("elec-chart-generation"), Loc("elec-chart-consumption")
  local stats, precision, empty = statistics(grid, period)
  local source = { nodes = {}, links = {}, columns = { generation, name, consumption },
    chart_zoom = true, fit_if_readable = true, empty = empty or Loc("elec-chart-no-flow"),
    electricity = true }
  if not stats then return source end
  -- The engine averages over the full period even when the map is younger.
  local elapsed = game.tick / TICKS_PER_SECOND
  local scale = elapsed > 0 and elapsed < period and period / elapsed or 1
  local specs = specifications(stats, 2)
  local sources, generated = read_side(stats, specs[1], 1, precision, scale)
  local sinks, consumed = read_side(stats, specs[2], 2, precision, scale)
  local total = math.max(generated, consumed)
  if total == 0 then return source end

  local hub = {
    key = "electricity/grid/" .. grid.id, kind = "electricity", tier = 2,
    caption = name, sprite = ICON, forced_label = true, loops = {}, prod = generated, cons = consumed,
    rate_line = Electricity.watts(total),
    tooltip = Loc.join_list({ grid.caption, amount(generation, Electricity.watts(generated)),
      amount(consumption, Electricity.watts(consumed)), live_caption(grid) }, "\n"),
  }
  source.nodes[hub.key] = hub
  for side, rows in ipairs({ sources, sinks }) do
    local side_total = side == 1 and generated or consumed
    for _, row in ipairs(rows) do
      local watts = row.watts
      local key = row.key or ("electricity/" .. CATEGORIES[side] .. "/" .. row.name)
      local rate = Electricity.watts(watts)
      local tooltip = Loc.join(icon_name(row), "\n", rate, string.format("  (%.1f%%)", watts / side_total * 100))
      local node = {
        key = key, kind = "electricity", tier = side == 1 and 1 or 3,
        sprite = row.sprite, caption = row.caption, rate_line = rate, loops = {},
        prod = side == 1 and watts or 0, cons = side == 2 and watts or 0,
        tooltip = row.folded and Loc.join(tooltip, "\n\n", row.folded) or tooltip,
      }
      source.nodes[key] = node
      local from, to = node, hub
      if side == 2 then from, to = hub, node end
      source.links[from.key .. ">" .. to.key] = {
        from = from.key, to = to.key, rate = watts, details = {},
        tooltip = Loc.join(icon_name(from), " → ", icon_name(to), Loc("sankey-total-flow", rate, "")),
      }
    end
  end
  return source
end

local function read_point(stats, specs, precision, index, include_stock)
  local point = { generated = 0, consumed = 0, charged = 0, consumers = {} }
  for slot, category in ipairs(CATEGORIES) do
    for _, entry in ipairs(specs[slot]) do
      if slot == 3 then
        -- Storage is a level in joules. Input and output are energy per tick.
        if include_stock then point.charged = point.charged + read(stats, category, entry, precision, index) end
      elseif not entry.storage then
        local watts = read(stats, category, entry, precision, index) * TICKS_PER_SECOND
        if slot == 1 then
          point.generated = point.generated + watts
        else
          point.consumed = point.consumed + watts
          point.consumers[#point.consumers + 1] = watts
        end
      end
    end
  end
  return point
end

local function read_group(stats, specs, precision, index, count, newest)
  local group = { generated = newest.generated, consumed = newest.consumed, charged = newest.charged,
    consumers = {}, newest = newest }
  for i, value in ipairs(newest.consumers) do group.consumers[i] = value end
  for offset = 1, count - 1 do
    local point = read_point(stats, specs, precision, index + offset)
    group.generated = group.generated + point.generated
    group.consumed = group.consumed + point.consumed
    for i, value in ipairs(point.consumers) do group.consumers[i] = group.consumers[i] + value end
  end
  group.generated, group.consumed = group.generated / count, group.consumed / count
  for i, value in ipairs(group.consumers) do group.consumers[i] = value / count end
  return group
end

local function same_reading(a, b)
  if not a.consumers or a.generated ~= b.generated or a.consumed ~= b.consumed or a.charged ~= b.charged then
    return false
  end
  if #a.consumers ~= #b.consumers then return false end
  for i = 1, #b.consumers do
    if a.consumers[i] ~= b.consumers[i] then return false end
  end
  return true
end

-- Cache complete groups on the sample lattice. Every rate sample contributes
-- once to its group's average. Storage is a level and uses the newest sample.
local function history_points(cached, stats, specs, period, now)
  local signature_parts, rate_size, stock_size = {"groups-v2"}, 0, 0
  for slot, entries in ipairs(specs) do
    signature_parts[#signature_parts + 1] = tostring(slot)
    for _, entry in ipairs(entries) do
      signature_parts[#signature_parts + 1] = entry.name
      signature_parts[#signature_parts + 1] = entry.storage and "1" or "0"
      if slot == 3 or not entry.storage then
        if slot == 3 then stock_size = stock_size + #entry.queries
        else rate_size = rate_size + #entry.queries end
        signature_parts[#signature_parts + 1] = tostring(#entry.queries)
        for _, name in ipairs(entry.queries) do
          signature_parts[#signature_parts + 1] = type(name) == "table" and name.quality or ""
        end
      end
    end
  end
  -- Use complete engine averages at a coarser precision when the live
  -- window would otherwise advance faster than we can collect its samples.
  local chart_period = period
  local bucket_ticks = period * TICKS_PER_SECOND / SAMPLE_COUNT
  local coarser = COARSER_PERIOD[chart_period]
  while coarser do
    local new_buckets = math.ceil(LIVE_REFRESH_TICKS / bucket_ticks) + 1
    if new_buckets * rate_size + 2 * stock_size <= HISTORY_READ_TARGET / 2
      or coarser / SAMPLE_COUNT > math.min(period, now / TICKS_PER_SECOND) / 4
      or not defines.flow_precision_index[PRECISION[coarser]] then break end
    chart_period = coarser
    coarser = COARSER_PERIOD[chart_period]
    bucket_ticks = chart_period * TICKS_PER_SECOND / SAMPLE_COUNT
  end
  local precision = defines.flow_precision_index[PRECISION[chart_period]]
  signature_parts[#signature_parts + 1] = tostring(chart_period)
  local signature = table.concat(signature_parts, "\0")
  local bucket = math.floor(now / bucket_ticks)
  local visible_buckets = math.ceil(period * TICKS_PER_SECOND / bucket_ticks)
  if not cached or cached.signature ~= signature or bucket < cached.bucket then
    cached = { signature = signature, readings = {} }
  end
  local stride = chart_period == period
    and math.max(1, math.min(5, math.floor(HISTORY_READ_TARGET / math.max(1, rate_size)))) or 1
  local points, readings, checked = {}, {}, {}
  local oldest = math.max(1, bucket - visible_buckets + 1)
  local newest_group = math.ceil(bucket / stride) * stride
  local offset = now - bucket * bucket_ticks
  local budget = math.max(HISTORY_READ_TARGET, rate_size * (stride + 1) + 2 * stock_size)
  -- Recheck one overlapping group to detect replaced history, including a changed consumer mix.
  for group = newest_group, oldest, -stride do
    local previous = cached.readings[tostring(group)]
    if previous and group <= bucket and group - stride + 1 >= oldest then
      local current = read_point(stats, specs, precision, bucket - group + 1, true)
      budget = budget - rate_size - stock_size
      if not same_reading(previous.newest, current) then cached.readings = {} end
      checked[group] = current
      break
    end
  end
  local groups, missing = {}, {}
  for group = newest_group, oldest, -stride do
    local first, last = math.max(oldest, group - stride + 1), math.min(bucket, group)
    local key = tostring(group)
    local full = last == group and first == group - stride + 1
    local point = full and cached.readings[key]
    local request = {first = first, last = last, key = key, full = full, point = point, newest = checked[group]}
    groups[#groups + 1] = request
    if not point then missing[#missing + 1] = request end
  end
  local function fill(request)
    local count, index = request.last - request.first + 1, bucket - request.last + 1
    local cost = count * rate_size + stock_size - (request.newest and rate_size + stock_size or 0)
    if not request.point and budget >= cost then
      local newest = request.newest or read_point(stats, specs, precision, index, true)
      request.point = read_group(stats, specs, precision, index, count, newest)
      budget = budget - cost
    end
  end
  -- Read across the visible period even when new samples arrive faster than a
  -- dense grid can be charted. Leave gaps for groups that have not been read.
  local groups_per_refresh = math.max(1, math.floor(budget / math.max(1, stride * rate_size + stock_size)))
  local spacing = math.max(1, math.ceil(#missing / groups_per_refresh))
  for i = 1, #missing, spacing do fill(missing[i]) end
  if spacing > 1 then for _, request in ipairs(missing) do fill(request) end end
  for _, request in ipairs(groups) do
    local point = request.point
    if point then
      if request.full then readings[request.key] = point end
      points[#points + 1] = { start_tick = (request.first - 1) * bucket_ticks + offset,
        end_tick = request.last * bucket_ticks + offset, point = point }
    end
  end
  cached.readings, cached.bucket = readings, bucket
  return points, cached, bucket_ticks
end

local function summarize_usage(h, inputs)
  local keys = {}
  for _, entry in ipairs(inputs) do
    local key = "entity/" .. entry.name
    if h.usage_totals[key] then keys[#keys + 1] = key end
  end
  table.sort(keys, function(a, b)
    local x, y = h.usage_totals[a], h.usage_totals[b]
    return x == y and a < b or x > y
  end)
  local other = 0
  for i, key in ipairs(keys) do
    if i <= 3 then h.usage_keys[i] = key else other = other + h.usage_totals[key] end
  end
  if other > 0 then
    h.usage_totals[History.OTHER] = other
    h.usage_keys[4] = History.OTHER
  end
  for _, point in ipairs(h.points) do
    local remaining = 0
    for i, key in ipairs(keys) do
      local watts = point.usage_detail[key] or 0
      if i <= 3 then point.uses[key] = watts else remaining = remaining + watts end
    end
    if other > 0 then point.uses[History.OTHER] = remaining end
  end
end

local function build_history(grid, period, now, cached, stats, precision, empty)
  local bucket_ticks = period * TICKS_PER_SECOND / SAMPLE_COUNT
  local live, stock_note = live_caption(grid)
  local h = {
    electricity = true, start_tick = now - period * TICKS_PER_SECOND, end_tick = now,
    bucket_seconds = period / SAMPLE_COUNT, seconds = 0, points = {}, usage_keys = {}, usage_totals = {},
    stock = {}, stock_supported = false, heading_icon = ICON, heading_caption = grid_name(grid),
    heading_tooltip = grid and grid.caption, live_caption = live,
    format_rate = Electricity.watts, format_stock = Electricity.joules,
    made_label = Loc("elec-chart-generation"), used_label = Loc("elec-chart-consumption"),
    stock_caption = Loc("elec-chart-stored"), stock_note = stock_note,
    empty_rate = empty or Loc("elec-chart-no-flow"), stock_empty = empty or Loc("elec-chart-no-storage"),
  }
  if not stats then return h end
  local specs = specifications(stats, 3)
  h.stock_supported = #specs[3] > 0
  local readings
  readings, cached, bucket_ticks = history_points(cached, stats, specs, period, now)
  h.bucket_seconds = bucket_ticks / TICKS_PER_SECOND
  local observed_ticks = math.min(math.floor(now / bucket_ticks) * bucket_ticks, period * TICKS_PER_SECOND)
  if observed_ticks < 2 * bucket_ticks then
    h.empty_rate = Loc("elec-chart-short")
    if h.stock_supported then h.stock_empty = h.empty_rate end
    return h, cached
  end

  local period_reading = read_point(stats, specs, precision)
  local elapsed = math.min(now / TICKS_PER_SECOND, period)
  local scale = period / elapsed
  h.seconds = observed_ticks / TICKS_PER_SECOND
  h.period_average = { made = period_reading.generated * scale, used = period_reading.consumed * scale }
  local recorded, previous_end = 0
  for i = #readings, 1, -1 do
    local sample = readings[i]
    local raw, end_tick = sample.point, sample.end_tick
    local start_tick = math.max(h.start_tick, sample.start_tick)
    local seconds = (end_tick - start_tick) / TICKS_PER_SECOND
    if seconds > 0 then
      local point = { start_tick = start_tick, end_tick = end_tick, seconds = seconds,
        made = raw.generated, used = raw.consumed, net = raw.generated - raw.consumed, uses = {}, usage_detail = {} }
      local consumer = 0
      for _, entry in ipairs(specs[2]) do
        if not entry.storage then
          consumer = consumer + 1
          local watts = raw.consumers[consumer]
          if watts and watts > 0 then
            local key = "entity/" .. entry.name
            point.usage_detail[key] = watts
          end
        end
      end
      recorded = recorded + seconds
      h.points[#h.points + 1] = point
      if h.stock_supported then
        h.stock[#h.stock + 1] = { tick = end_tick, start_tick = start_tick, count = raw.charged,
          measured = true, joined = not previous_end or previous_end == start_tick }
      end
      previous_end = end_tick
    end
  end
  h.period_average.partial = recorded + 1e-6 < h.seconds
  local consumer = 0
  for _, entry in ipairs(specs[2]) do
    if not entry.storage then
      consumer = consumer + 1
      local watts = period_reading.consumers[consumer]
      if watts > 0 then h.usage_totals["entity/" .. entry.name] = watts * scale * h.seconds end
    end
  end
  summarize_usage(h, specs[2])
  return h, cached
end

function Charts.history(grid, period, now, cached)
  return build_history(grid, period, now, cached, statistics(grid, period))
end

local function scope_key(player, us, grid)
  local ids = {}
  for _, sub in ipairs(grid.network.sub_networks or {}) do
    if sub.valid then ids[#ids + 1] = sub.id end
  end
  table.sort(ids)
  local force = us.observed_force or player.force
  return table.concat({ force and force.index or 0, us.sidx or 0, grid.id, table.concat(ids, ",") }, "/")
end

function Charts.fill_history(player, panel, us, grid, width, height, toolbar_height, only_auto)
  local period = us.period or 600
  local stats, precision, empty = statistics(grid, period)
  local scope = stats and scope_key(player, us, grid)
  local jump = not us.hide_grid_jump
    and ElectricityBalance.jump_state(grid, us.sidx, us.observed_force or player.force, us.jump_landmark_only) or nil
  local old = panel.tags.ssk_electricity_history
  local now = game.tick
  local zero, usage = us.bal_history_from_zero == true, us.bal_usage_breakdown ~= false
  local same = scope and old and old.scope == scope and old.period == period
  local same_size = old and old.width == width and old.height == height and old.toolbar_height == toolbar_height
    and old.scale == player.display_scale and old.renderer == us.renderer
  if same and same_size and only_auto and old.zero == zero and old.usage == usage
    and now >= old.tick and now - old.tick < HISTORY_REFRESH_TICKS then
    local live, stock_note = live_caption(grid)
    HistoryUI.update_electricity_live(panel, grid.caption, live, stock_note, jump)
    return
  end
  if old and not same_size then
    Charts.close_jump(us)
    HistoryUI.clear_hover(player.index)
    panel.clear()
  end
  local h, cache = build_history(grid, period, now, same and old.cache, stats, precision, empty)
  h.jump = jump
  HistoryUI.fill(player, panel, us, nil, width, height, toolbar_height, { history = h })
  local tags = panel.tags
  tags.ssk_electricity_history = { scope = scope, period = period, width = width, height = height,
    toolbar_height = toolbar_height, tick = now, scale = player.display_scale, renderer = us.renderer,
    zero = zero, usage = usage, cache = cache }
  panel.tags = tags
end

function Charts.fill_flow(player, panel, us, grid, width, height, full, only_auto, refresh_graph)
  local chart = SK.electricity_state(us)
  local toolbar_height = SK.toolbar_height(chart)
  local toolbar = panel.ssk_electricity_toolbar
  local plot = panel.ssk_electricity_plot
  if not toolbar then
    Charts.close_jump(us)
    panel.clear()
    toolbar = panel.add { type = "frame", name = "ssk_electricity_toolbar",
      style = "subheader_frame", direction = "horizontal" }
    toolbar.style.left_padding, toolbar.style.right_padding = 12, 12
    toolbar.style.top_padding, toolbar.style.bottom_padding = 8, 8
    local row = toolbar.add { type = "flow", name = "ssk_electricity_actions", direction = "horizontal" }
    row.style.height, row.style.vertical_align, row.style.horizontal_spacing = 40, "center", 8
    row.style.horizontally_stretchable = true
    row.add { type = "sprite", sprite = ICON, ignored_by_interaction = true }
    row.add { type = "label", name = "ssk_electricity_heading", style = "caption_label" }.style.single_line = true
    local live = row.add { type = "label", name = "ssk_electricity_live", style = "grey_label" }
    live.style.single_line, live.style.horizontally_squashable = true, true
    local spacer = row.add { type = "empty-widget", name = "ssk_electricity_spacer" }
    spacer.style.horizontally_stretchable, spacer.style.minimal_width = true, 16
    SK.zoom_buttons(row, true, chart.render_zoom or 1)
    SK.label_toggle(row, chart)
    SK.settings_button(row, chart)
    plot = panel.add { type = "flow", name = "ssk_electricity_plot", direction = "vertical" }
    full = true
  end
  toolbar.style.width, toolbar.style.height = width, toolbar_height
  local actions = toolbar.ssk_electricity_actions
  local live = live_caption(grid)
  actions.ssk_electricity_heading.caption = grid_name(grid)
  actions.ssk_electricity_heading.tooltip = grid and Loc.join(grid.caption, "\n", live) or nil
  actions.ssk_electricity_live.caption, actions.ssk_electricity_live.tooltip = live, live
  actions.ssk_electricity_live.style.maximal_width = math.max(1, math.min(360, width - 320))
  local jump = ElectricityBalance.jump_state(grid, us.sidx, us.observed_force or player.force)
  local button = actions.ssk_electricity_jump or actions.add {
    type = "sprite-button", name = "ssk_electricity_jump", style = "tool_button", sprite = "utility/map", index = 5,
  }
  button.enabled, button.tags, button.tooltip = jump.enabled, jump.tags, jump.tooltip
  if only_auto and chart.live == false then return end

  local source = Charts.flow_graph(grid, chart.period)
  local view_h = math.max(100, height - toolbar_height)
  SK.fill(player, plot, chart, width, view_h, full, only_auto, source, refresh_graph)
  actions.ssk_zoom.caption = SK.zoom_caption(chart)
  actions.ssk_show_labels.state = chart.show_labels == true
  actions.ssk_chart_settings.toggled = chart.settings_open == true
  if plot.ssk_sp then plot.ssk_sp.style.maximal_width = width end
end

return Charts
