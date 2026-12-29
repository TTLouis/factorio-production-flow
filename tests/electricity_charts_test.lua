local Charts = TREQ("scripts.electricity_charts")
local History = TREQ("scripts.history")
local HistoryUI = TREQ("scripts.history_ui")
local SK = TREQ("scripts.sankey_ui")
local View = TREQ("scripts.view")

local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local match = find(child, predicate)
    if match then return match end
  end
end

local function includes(value, text)
  return value ~= nil and LOC(value):find(text, 1, true) ~= nil
end

local function has_caption(element, text)
  return find(element, function(child) return includes(child.caption, text) end)
end

local function has_tooltip(element, text)
  return find(element, function(child) return includes(child.tooltip, text) end)
end

local function action(element, name)
  return assert(find(element, function(child) return child.tags.ssk_sk == name end), name)
end

local player = game.get_player(1)
local old_tick, old_scale, old_precision = game.tick, player.display_scale, defines.flow_precision_index
local periods = { 60, 600, 3600, 36000, 180000, 900000, 3600000 }
defines.flow_precision_index = {
  one_minute = 1, ten_minutes = 2, one_hour = 3, ten_hours = 4,
  fifty_hours = 5, two_hundred_fifty_hours = 6, one_thousand_hours = 7,
}
game.tick, player.display_scale = 3600, 1.25
local names = { "electricity-test-assembler", "electricity-test-turbine", "electricity-test-storage" }
prototypes.entity[names[1]] = { type = "assembling-machine", localised_name = "Test assembler" }
prototypes.entity[names[2]] = { type = "generator", localised_name = "Test turbine" }
prototypes.entity[names[3]] = { type = "accumulator", localised_name = "Test accumulator" }

local calls, off, swap_consumers = {}, false, false
local stats = {
  valid = true,
  input_counts = { [names[1]] = 1, [names[3]] = 1, sink_a = 1, sink_b = 1, sink_c = 1, sink_d = 1 },
  output_counts = { [names[2]] = 1, [names[3]] = 1 },
  storage_counts = { [names[3]] = 999999999 },
}
local sink = { sink_a = 500, sink_b = 300, sink_c = 200, sink_d = 100 }
stats.get_flow_count = function(query)
  assert(query.sample_index == nil or (query.sample_index >= 1 and query.sample_index <= 300))
  calls[#calls + 1] = query
  if off then return 0 end
  if query.category == "storage" then return 1500000 end
  if query.name == names[3] then return 10 end
  if query.name == names[2] then return 2200 end
  if query.name == names[1] then return 1000 end
  if swap_consumers then
    if query.name == "sink_a" then return sink.sink_b end
    if query.name == "sink_b" then return sink.sink_a end
  end
  return sink[query.name] or 1
end

local grid = {
  id = 42, caption = "Grid fixture", satisfaction = .85, stored_j = 1500000, storage_capacity_j = 2000000,
  network = { valid = true, statistics = stats, sub_networks = { {valid = true, id = 42} } },
}
local us = { sidx = player.surface.index, period = 60, renderer = "sprites", bal_height = 560 }
local panel = player.gui.screen.add { type = "flow", name = "electricity_charts_test", direction = "vertical" }
local chart = SK.electricity_state(us)
assert(chart ~= us.bal_fx and chart.live and chart.show_labels and chart.is_electricity_chart)
SK.defaults(chart)

for precision, period in ipairs(periods) do
  calls = {}
  local source = Charts.flow_graph(grid, period)
  assert(source.nodes["electricity/grid/42"].forced_label)
  assert(#calls == 8)
  for _, query in ipairs(calls) do
    assert(query.precision_index == precision and not query.sample_index and query.category ~= "storage")
    assert(type(query.name) == "string", "Missing quality counts use a plain prototype name")
  end
end

local source = Charts.flow_graph(grid, 60)
local hub = source.nodes["electricity/grid/42"]
assert(hub.prod == 132600 and hub.cons == 126600 and hub.rate_line == "133 kW")
assert(includes(hub.tooltip, "Generation  133 kW") and includes(hub.tooltip, "Consumption  127 kW"))
for _, fixture in ipairs({ { tick = 0, scale = 1 }, { tick = 360, scale = 10 }, { tick = 7200, scale = 1 } }) do
  game.tick = fixture.tick
  local graph = Charts.flow_graph(grid, 60)
  local totals = graph.nodes["electricity/grid/42"]
  assert(totals.prod == 132600 * fixture.scale and totals.cons == 126600 * fixture.scale,
    "Flow rates must use the recorded map age when it is shorter than the period")
end
game.tick = 3600
local layout = View.build(player, chart, 720, 504, source)
assert(#layout.cols == 3 and #layout.links == 8)
assert(layout.nodes["electricity/grid/42"].ci == 2 and layout.nodes["electricity/grid/42"].color)
assert(layout.render_fingerprint and not source.nodes["electricity/grid/42"].x)
local link = source.links["electricity/grid/42>electricity/input/" .. names[1]]
assert(not link.a and includes(link.tooltip, "Total flow") and includes(link.tooltip, "60 kW"))
local output_counts = stats.output_counts
stats.output_counts = {}
local one_sided = View.build(player, chart, 720, 504, Charts.flow_graph(grid, 60))
assert(#one_sided.cols == 3 and #one_sided.cols[1] == 0 and one_sided.nodes["electricity/grid/42"].ci == 2)
stats.output_counts = output_counts

do
  local collector, accumulator = "lightning-collector", names[3]
  local old_collector = prototypes.entity[collector]
  prototypes.entity[collector] = { type = "lightning-attractor", localised_name = "Lightning collector" }
  local readings = {
    output = { [collector] = 2000, [accumulator] = 100 },
    input = { [names[1]] = 1500 },
    storage = { [collector] = 100000, [accumulator] = 500000 },
  }
  local fulgora = { id = 44, network = { valid = true, statistics = {
    valid = true, output_counts = readings.output, input_counts = readings.input, storage_counts = readings.storage,
    get_flow_count = function(query) return assert(readings[query.category][query.name]) end,
  } } }
  local graph = Charts.flow_graph(fulgora, 60)
  local generation = assert(graph.nodes["electricity/output/" .. collector], "Lightning generation must have its own node")
  assert(generation.tier == 1 and generation.prod == 120000)
  assert(graph.links[generation.key .. ">electricity/grid/44"].rate == generation.prod)
  assert(graph.nodes["electricity/discharge"].prod == 6000 and not graph.nodes["electricity/output/" .. accumulator])
  local history = Charts.history(fulgora, 60, game.tick)
  assert(LOC(history.made_label) == "Generation" and #history.points > 1)
  for _, point in ipairs(history.points) do
    assert(point.made == generation.prod and point.used == 90000 and point.net == 30000)
  end
  prototypes.entity[collector] = old_collector
end

for i = 1, 12 do stats.output_counts["producer-" .. i] = 1 end
for i = 1, 12 do stats.input_counts["consumer-" .. i] = 1 end
source = Charts.flow_graph(grid, 60)
for _, row in ipairs({ { "electricity/other-gen", "240 W" }, { "electricity/other-cons", "480 W" } }) do
  local other = assert(source.nodes[row[1]])
  assert(other.sprite == "tooltip-category-electricity" and includes(other.tooltip, row[2]))
end
assert(source.nodes["electricity/output/producer-9"] == nil, "Equal power ranks by prototype key")
for i = 1, 12 do
  stats.output_counts["producer-" .. i], stats.input_counts["consumer-" .. i] = nil, nil
end

do
  local assembler, turbine, buffer = names[1], names[2], "quality-only-buffer"
  local quality_counts = {
    output = { normal = { [turbine] = 900 }, uncommon = { [turbine] = 350 },
      epic = { [turbine] = 750 }, rare = { [buffer] = 30 } },
    input = { normal = { [assembler] = 1200 }, rare = { [assembler] = 400, [buffer] = 30 },
      epic = { [assembler] = 300 } },
    storage = { rare = { [buffer] = 1250000 }, epic = { [buffer] = 750000 } },
  }
  local queries = {}
  local quality_stats = {
    valid = true, output_counts = { [turbine] = 900 }, input_counts = { [assembler] = 1200, sink_a = 100 },
    storage_counts = {}, output_quality_counts = quality_counts.output, input_quality_counts = quality_counts.input,
    storage_quality_counts = quality_counts.storage,
    get_flow_count = function(query)
      queries[#queries + 1] = query
      local name = query.name
      if type(name) == "string" then
        assert(query.category == "input" and name == "sink_a", "Use a plain name only for the prototype absent from quality counts")
        return 100
      end
      local value = assert(quality_counts[query.category][name.quality][name.name])
      if name.quality == "legendary" and query.sample_index and query.sample_index <= 10 then return 0 end
      return value
    end,
  }
  local quality_grid = { id = 43, caption = "Mixed-quality grid", network = { valid = true, statistics = quality_stats } }
  local graph = Charts.flow_graph(quality_grid, 60)
  local quality_hub = graph.nodes["electricity/grid/43"]
  assert(quality_hub.prod == 121800 and quality_hub.cons == 121800)
  assert(graph.nodes["electricity/output/" .. turbine].prod == 120000)
  assert(graph.nodes["electricity/input/" .. assembler].cons == 114000)
  assert(graph.nodes["electricity/discharge"].prod == 1800 and graph.nodes["electricity/charge"].cons == 1800)
  assert(not graph.nodes["electricity/input/" .. buffer] and not graph.nodes["electricity/output/" .. buffer])
  local turbine_qualities = {}
  for _, query in ipairs(queries) do
    if type(query.name) == "table" and query.name.name == turbine then
      turbine_qualities[#turbine_qualities + 1] = query.name.quality
    end
  end
  assert(table.concat(turbine_qualities, ",") == "epic,normal,uncommon")

  local mixed, cache = Charts.history(quality_grid, 60, game.tick)
  assert(mixed.stock_supported and #mixed.points > 1 and #mixed.points == #mixed.stock)
  for i, point in ipairs(mixed.points) do
    assert(point.made == 120000 and point.used == 120000 and point.net == 0)
    assert(point.usage_detail["entity/" .. assembler] == 114000 and not point.usage_detail["entity/" .. buffer])
    assert(mixed.stock[i].count == 2000000)
  end

  -- Change an old sample while leaving recent readings and prototype names unchanged.
  quality_counts.storage.legendary = { [buffer] = 500000 }
  local updated, updated_cache = Charts.history(quality_grid, 60, game.tick, cache)
  assert(updated_cache.signature ~= cache.signature and updated.stock[1].count == 2500000)
  assert(updated.stock[#updated.stock].count == 2000000)

  -- Multiple qualities contribute to the read budget even for a small prototype list.
  for i = 1, 25 do
    local name = "quality-consumer-" .. i
    quality_counts.input.normal[name], quality_counts.input.rare[name] = 1, 1
  end
  queries = {}
  local wider = Charts.history(quality_grid, 60, game.tick)
  local reads_per_point = 60
  assert(wider.points[1].used == 123000 and wider.period_average.used == 123000)
  assert(#queries <= 1900 + reads_per_point, "History budgets reads for each individual quality")
end

local function flow(only_auto)
  Charts.fill_flow(player, panel, us, grid, 720, 560, false, only_auto)
end
flow()
local toolbar = assert(panel.ssk_electricity_toolbar)
assert(toolbar.style.height == 56 and toolbar.ssk_electricity_actions.style.height == 40)
local actions = toolbar.ssk_electricity_actions
local plot = panel.ssk_electricity_plot
local canvas = plot.ssk_sp.ssk_canvas
assert(plot.ssk_sp.style.maximal_width == 720)
assert(has_caption(canvas, "Generation") and has_caption(canvas, "Consumption"))
assert(has_caption(canvas, "120 kW") == nil and has_caption(canvas, "132 kW") and has_caption(canvas, "60 kW"))
assert(has_caption(canvas, "Storage charging") and has_caption(canvas, "Storage discharge"))
local icon = assert(find(canvas, function(el) return el.sprite == "entity/" .. names[1] end))
assert(icon.tags.electricity and not icon.tags.ssk_card_material and includes(icon.tooltip, "Test assembler"))
assert(has_tooltip(canvas, "Total flow") and has_tooltip(canvas, "85.0%") and has_caption(toolbar, "1.5 MJ"))
flow(true)
assert(icon.valid, "Unchanged graph should keep the last Sankey draw")
assert(SK.on_hover({ element = icon, player_index = player.index }, true))
assert(storage.sk_hover[player.index] == icon)
SK.end_hover(player.index)

local function click(element)
  return SK.on_click({ element = element, player_index = player.index }, chart)
end
local function check(element)
  return SK.on_checked({ element = element, player_index = player.index }, chart)
end
local key = icon.tags.key
local bar = assert(find(canvas, function(el) return el.type == "sprite" and el.tags.part == "bar" and el.tags.key == key end))
local label = assert(find(canvas, function(el) return el.type == "label" and el.tags.ssk_label == key end))
local ribbon = action(canvas, "ribbon")
for _, target in ipairs({ bar, icon, label }) do
  assert(SK.on_hover({ element = target, player_index = player.index }, true))
  assert(storage.sk_hover[player.index] == target)
  assert(SK.on_hover({ element = target, player_index = player.index }, false))
  assert(click(target) == "rebuild" and chart.sel == key and not chart.focus)
  assert(click(target) == "rebuild" and not chart.sel)
end
assert(SK.on_hover({ element = ribbon, player_index = player.index }, true))
assert(not click(ribbon) and not chart.sel, "Flow ribbon targets support hover without changing node selection")
assert(SK.on_hover({ element = ribbon, player_index = player.index }, false))
assert(click(icon) == "rebuild" and chart.sel == key)
assert(click(action(toolbar, "zoom_in")) == "rebuild")
flow()
assert(chart.chart_zoom and actions.ssk_zoom.caption[2] > 0)
local zoom = chart.render_zoom
assert(click(action(toolbar, "zoom_out")) == "rebuild" and chart.chart_zoom < zoom)
assert(click(action(toolbar, "zoom_fit")) == "rebuild" and chart.chart_fit)
assert(click(actions.ssk_chart_settings) == "rebuild")
flow()
assert(plot.ssk_settings and actions.ssk_chart_settings.toggled)
for _, option in ipairs({
  { "f_heights", 1, "heights", "linear" },
  { "balance_colors", 2, "color_mode", "source" },
  { "f_lines", 2, "lines", "metro" },
}) do
  local dropdown = action(plot.ssk_settings, option[1])
  dropdown.selected_index = option[2]
  assert(SK.on_selection({ element = dropdown, player_index = player.index }, chart) and chart[option[3]] == option[4])
end
local center = action(plot.ssk_settings, "center_selection")
assert(center.tooltip[1] == "production-flow.elec-chart-center-tip")
assert(click(center) == "rebuild" and chart.center_pending)
assert(click(action(plot.ssk_settings, "reflow")) == "rebuild" and chart.reflow == 1)
assert(click(action(plot.ssk_settings, "unpin")) == "rebuild" and not chart.sel)
actions.ssk_show_labels.state = false
assert(check(actions.ssk_show_labels) == "rebuild")
flow()
assert(not chart.show_labels and not actions.ssk_show_labels.state)
local hub_label = assert(find(canvas, function(el) return el.tags.ssk_label == "electricity/grid/42" end))
assert(hub_label.visible ~= false)
local live = action(plot.ssk_settings, "live")
live.state = false
check(live)
assert(chart.live == false)
calls, grid.satisfaction = {}, .75
flow(true)
assert(#calls == 0 and has_caption(toolbar, "75.0%") and has_tooltip(toolbar, "75.0%"))

panel.clear()
local function history(only_auto)
  Charts.fill_history(player, panel, us, grid, 720, 560, SK.toolbar_height(SK.balance_state(us)), only_auto)
  local header = panel.ssk_history_toolbar.ssk_history_controls.ssk_history_header
  return header, panel.ssk_history_scroll.ssk_history_body
end
calls = {}
local h, cache = Charts.history(grid, 60, game.tick)
assert(h.seconds >= 58 and #h.points == #h.stock and #h.usage_keys == 4)
assert(h.usage_keys[1] == "entity/" .. names[1] and h.usage_keys[2] == "entity/sink_a")
assert(h.usage_keys[3] == "entity/sink_b" and h.usage_keys[4] == History.OTHER)
assert(h.usage_totals["entity/sink_c"] == 12000 * h.seconds)
assert(h.usage_totals[History.OTHER] == 18000 * h.seconds)
for i, point in ipairs(h.points) do
  assert(point.start_tick < point.end_tick and (i == 1 or h.points[i - 1].end_tick == point.start_tick))
  assert(point.made == 132000 and point.used == 126000 and point.net == 6000)
  assert(point.usage_detail["entity/sink_d"] == 6000 and not point.usage_detail["entity/" .. names[3]])
  assert(point.uses[History.OTHER] == 18000 and h.stock[i].count == 1500000 and h.stock[i].measured and h.stock[i].joined)
end
local reads = {}
for _, query in ipairs(calls) do
  assert(type(query.name) == "string")
  local index = query.sample_index or "period"
  reads[index] = (reads[index] or 0) + 1
end
assert(reads.period == 6 and #calls == 1866)
for index = 1, 300 do
  assert(reads[index] == ((index - 1) % 5 == 0 and 7 or 6), "No rate samples are skipped and one storage level is read per group")
end
for key, reading in pairs(cache.readings) do
  assert(type(key) == "string" and #reading.consumers == 5)
  for i = 1, 5 do assert(type(reading.consumers[i]) == "number") end
end
panel.tags = { sparse = { [4] = "cat" }, dense = { 1, 2 }, history = cache }
assert(panel.tags.sparse["4"] == "cat" and panel.tags.sparse[4] == nil and panel.tags.dense[2] == 2)
for key, reading in pairs(panel.tags.history.readings) do
  assert(type(key) == "string" and #reading.consumers == 5)
end
panel.tags = {}

calls = {}
local header, body = history()
assert(header.style.height == 40 and panel.ssk_history_toolbar.style.height == 56)
assert(not header.ssk_material_heading.visible and header.ssk_history_electricity_heading.visible)
assert(header.ssk_history_from_zero.tags.ssk_ui == "history_zero" and not header.ssk_history_from_zero.state)
assert(header.ssk_history_usage.tags.ssk_ui == "history_usage" and header.ssk_history_usage.state)
assert(body.ssk_history_uses.visible and has_caption(body.ssk_history_uses, "18 kW"))
assert(has_caption(body.ssk_history_readout, "132 kW") and not has_caption(body, "items/s"))
local rate_plot = assert(body.ssk_history_rate_plot)
local net_plot = assert(body.ssk_history_net_section.ssk_history_net_plot)
local stock_plot = assert(body.ssk_history_stock_plot)
local gui_plot = assert(rate_plot.ssk_history_gui_plot)
assert(net_plot.ssk_history_gui_plot and stock_plot.ssk_history_gui_plot)
for _, plot in ipairs({ gui_plot, net_plot.ssk_history_gui_plot, stock_plot.ssk_history_gui_plot }) do
  local first = assert(find(plot, function(el) return LOC(el.caption) == "-1m" end))
  local last = assert(find(plot, function(el) return LOC(el.caption) == "Now" end))
  assert(first.style.horizontal_align == "left" and last.style.horizontal_align == "right")
  assert(first.parent.style.left_margin == 82, "Give the first time label 4 px clearance from the axis")
end
assert(LOC(body.ssk_history_stock_note.caption) == "Accumulators: 1.5 MJ / 2 MJ")
local rate_target = rate_plot.ssk_history_tooltips.children[1]
local net_target = net_plot.ssk_history_tooltips.children[1]
assert(rate_target.tags.left >= 78 and net_target.tags.left == rate_target.tags.left)
local stock_target = assert(find(stock_plot, function(el) return el.tags.stock_sample and el.visible end))
assert(stock_target.tags.left >= 78 and stock_target.style.width > 1)
assert(has_tooltip(stock_plot, "Stored energy") and has_tooltip(stock_plot, "1.5 MJ"))
assert(has_tooltip(rate_plot, "Test assembler") and has_tooltip(rate_plot, "132 kW"))
for _, band in ipairs(storage.history_hover[player.index].bands) do
  assert(band.sprite.parent.style.left_margin == 78)
end
for _, target in ipairs({ rate_target, net_target, stock_target }) do
  assert(HistoryUI.on_hover({ element = target, player_index = player.index }, true))
  for _, band in ipairs(storage.history_hover[player.index].bands) do
    assert(band.sprite.visible and band.sprite.parent.style.left_margin == target.tags.left)
  end
  assert(HistoryUI.on_hover({ element = target, player_index = player.index }, false))
end

calls, grid.satisfaction = {}, .65
grid.stored_j = 1750000
game.tick = game.tick + 60
history(true)
assert(rate_plot.ssk_history_gui_plot == gui_plot and #calls == 0 and has_caption(header, "65.0%"))
assert(LOC(body.ssk_history_stock_note.caption) == "Accumulators: 1.75 MJ / 2 MJ")
game.tick = game.tick + 120
history(true)
assert(not gui_plot.valid and #calls <= 109, "Refresh should reuse the completed sample groups")
calls, swap_consumers = {}, true
game.tick = game.tick + 180
history(true)
assert(#calls > 100, "Changed consumer mix invalidates the cache even if total use is the same")
swap_consumers = false

us.bal_history_from_zero, us.bal_usage_breakdown = true, false
local before = rate_plot.ssk_history_gui_plot
history(true)
assert(not before.valid and header.ssk_history_from_zero.state and not body.ssk_history_uses.visible)
assert(has_caption(rate_plot, "0 W"))
local precision_test_tick = game.tick
for precision, period in ipairs(periods) do
  game.tick = math.max(precision_test_tick, 2 * period * 60 / 300)
  us.period, calls = period, {}
  history()
  assert(#calls > 0)
  for _, query in ipairs(calls) do assert(query.precision_index == precision) end
end
game.tick = precision_test_tick

us.period, us.renderer = 60, "poly"
local _, camera_body = history(true)
local camera_stock = camera_body.ssk_history_stock_plot
assert(camera_stock.ssk_history_stock_camera and camera_stock.ssk_history_stock_camera.visible ~= false)
local camera_target = assert(find(camera_stock, function(el) return el.tags.stock_sample and el.visible end))
assert(camera_target.tags.left >= 78 and includes(camera_target.tooltip, "1.5 MJ"))
local camera_hover = storage.history_hover[player.index]
for _, band in ipairs(camera_hover.bands) do
  assert(band.rect.a.left_top[1] == camera_hover.ox + 78 / 32)
end
assert(HistoryUI.on_hover({ element = camera_target, player_index = player.index }, true))
for _, band in ipairs(camera_hover.bands) do
  assert(band.rect.visible and band.rect.left_top[1] == camera_hover.ox + camera_target.tags.left / 32)
end
us.renderer = "sprites"
local storage_counts = stats.storage_counts
stats.storage_counts = {}
local without_stock = Charts.history(grid, us.period, game.tick)
assert(not without_stock.stock_supported and #without_stock.stock == 0)
local _, without_stock_body = history(true)
assert(not without_stock_body.ssk_history_stock_plot.visible and has_caption(without_stock_body, "No accumulator storage recorded"))
stats.storage_counts = storage_counts

-- The History window keeps up with the clock on a dense grid by reading
-- two-second engine averages and keeping the exact one-minute period totals.
for i = 1, 170 do stats.input_counts["extra-" .. i] = 1 end
local dense_cache
for refresh = 0, 49 do
  calls = {}
  local now = 3600 + 300 * refresh
  local dense_history
  dense_history, dense_cache = Charts.history(grid, 60, now, dense_cache)
  assert(dense_history.period_average.used == 136200 and dense_history.bucket_seconds == 2)
  assert(dense_history.points[1].start_tick <= now - 1800, "Dense History continues to sample older periods")
  assert(#calls <= 1900 + 177)
  for _, query in ipairs(calls) do assert(query.precision_index == (query.sample_index and 2 or 1)) end
  if refresh >= 6 then
    assert(not dense_history.period_average.partial and #dense_history.points == 30)
    for i, point in ipairs(dense_history.points) do
      assert(point.start_tick == now - 3600 + (i - 1) * 120 and point.seconds == 2)
    end
  end
end
local warm = Charts.history(grid, 60, 60)
assert(warm.bucket_seconds == 0.2 and warm.seconds == 1 and #warm.points > 0,
  "Dense History retains fine precision when coarser buckets are unavailable during warm-up")
for i = 1, 170 do stats.input_counts["extra-" .. i] = nil end

-- A pulse retains its total energy and full-period average in every sample phase.
for _, sample in ipairs({ 1, 4, 6, 298, 300 }) do
  local pulse = { valid = true, input_counts = { sink_a = 1 }, output_counts = { [names[2]] = 1 }, storage_counts = {} }
  pulse.get_flow_count = function(query)
    if not query.sample_index then return 1e6 / 300 end
    return query.sample_index == sample and 1e6 or 0
  end
  local pulse_grid = { id = 44, network = { valid = true, statistics = pulse } }
  local reading = Charts.history(pulse_grid, 60, 3607)
  local generated, consumed = 0, 0
  for _, point in ipairs(reading.points) do
    generated = generated + point.made * point.seconds
    consumed = consumed + point.used * point.seconds
  end
  assert(generated == 12e6 and consumed == 12e6, "The chart must preserve a 0.2-second, 60 MW pulse")
  assert(reading.period_average.made == 200000 and reading.period_average.used == 200000)
  assert(reading.usage_totals["entity/sink_a"] == 12e6 and not reading.period_average.partial)
end

game.tick, calls, us.period = 1, {}, 60
history()
assert(has_caption(panel, "Waiting for a completed"))
assert(#calls == 0, "Do not query statistics before the first complete sample")
calls, grid.shared = {}, true
history(true)
assert(#calls == 0 and has_caption(panel, "outside the selected force or surface"))
assert(includes(Charts.flow_graph(grid, 60).empty, "outside the selected force or surface"))
grid.shared, grid.network.valid = false, false
history(true)
assert(#calls == 0 and has_caption(panel, "Unavailable"))
assert(includes(Charts.flow_graph(grid, 60).empty, "Unavailable"))
assert(includes(Charts.flow_graph(nil, 60).empty, "No grids"))
assert(includes(Charts.history(nil, 60, game.tick).empty_rate, "No grids"))
off, grid.network.valid = true, true
assert(not next(Charts.flow_graph(grid, 60).nodes))
game.tick = 3600
history()
assert(has_caption(panel, "No power transfer recorded"))
HistoryUI.clear_hover(player.index)

panel.destroy()
SK.clear_window_state(player.index)
game.tick, player.display_scale, defines.flow_precision_index = old_tick, old_scale, old_precision
for _, name in ipairs(names) do prototypes.entity[name] = nil end
print("ELECTRICITY CHARTS OK: shared Sankey and History, seven periods, quality totals, storage, hover and bounded refresh")
