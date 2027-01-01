local Loc = require("scripts.locale")
-- Balance's single-material time series. The cameras share one plot width and
-- clock; the surrounding controls and legends remain ordinary Factorio GUI.
local Canvas = require("scripts.canvas")
local Cells = require("scripts.cells")
local ForceScope = require("scripts.force_scope")
local GuiPlot = require("scripts.gui_plot")
local Graph = require("scripts.graph")
local History = require("scripts.history")
local Geometry = require("scripts.ribbon_geometry")
local MaterialPicker = require("scripts.material_picker")
local Sampler = require("scripts.sampler")
local Rail = require("scripts.cell_rail")
local Tooltip = require("scripts.tooltip")

local H = {}
local MADE = { 112, 224, 164 }
local USED = { 255, 79, 89 }
local NET_POSITIVE = { 100, 245, 114 }
local USES = { { 202, 131, 84 }, { 191, 160, 90 }, { 157, 92, 89 }, { 99, 112, 130 } }
local MEASURED = { 181, 203, 222 }
local ESTIMATED = { 67, 106, 126 }
local GRID = { 0.25, 0.25, 0.26, 1 }
local BASELINE = { 0.56, 0.54, 0.52, 1 }
local TICK_TEXT = { 0.78, 0.75, 0.71, 1 }
local HOVER_BAND = { 0.15, 0.12, 0.06, 0.24 }
local PLOT_GAP = 64
local PLOT_LEFT, PLOT_RIGHT = 52, 24
local PLOT_TOP, PLOT_BOTTOM = 12, 21
local STOCK_MARKER_HALF = 3
local SCROLL_INSET, SCROLLBAR_WIDTH, BODY_MARGIN_Y = 8, 12, 4
local USAGE_COLUMNS, USAGE_GAP = 4, 8
local LAB_NOTE = Loc("history-lab-use-is-estimated-from-measured-science")

local function color(rgb)
  return { rgb[1] / 255, rgb[2] / 255, rgb[3] / 255, 1 }
end

local function swatch(rgb)
  return string.format("[color=#%02x%02x%02x]■[/color]", rgb[1], rgb[2], rgb[3])
end

local function number(n)
  local a = math.abs(n)
  if a >= 1000000000 then return Loc("history-g", string.format("%.3g", n / 1000000000)) end
  if a >= 1000000 then return Loc("balance-m", string.format("%.3g", n / 1000000)) end
  if a >= 1000 then return Loc("balance-k", string.format("%.3g", n / 1000)) end
  if a > 0 and a < 0.001 then return string.format("%.1g", n) end
  return string.format("%.3g", n)
end

local function material(key)
  if not key then return Loc("history-no-material-selected") end
  if key == History.LABS then return Loc("history-labs-estimated") end
  local kind, name = key:match("^([^/]+)/(.+)$")
  local proto = kind and prototypes[kind] and prototypes[kind][name]
  return proto and { "", Graph.rt(key), " ", proto.localised_name } or name or key
end

local function usage_tooltip(header, totals, seconds, units, skip, format_rate)
  local parts, keys = { header }, {}
  for key, amount in pairs(totals) do
    if amount > 0 and not (skip and skip[key]) and not (format_rate and key == History.OTHER) then keys[#keys + 1] = key end
  end
  if #keys == 0 then return header end
  table.sort(keys, function(a, b)
    if a == History.OTHER then return false end
    if b == History.OTHER then return true end
    if totals[a] == totals[b] then return a < b end
    return totals[a] > totals[b]
  end)
  local show_labs = totals[History.LABS] and totals[History.LABS] > 0 and not (skip and skip[History.LABS])
  parts[#parts + 1] = format_rate and Loc.join("\n\n", Loc("history-usage-breakdown")) or show_labs and Loc("history-estimated-usage-breakdown") or Loc("history-estimated-usage-by-product")
  for _, key in ipairs(keys) do
    parts[#parts + 1] = { "", "\n", key == History.OTHER and Loc("history-unattributed-use") or material(key),
      Loc.join("  ", format_rate and format_rate(totals[key] / seconds)
        or Loc("history-formatted", string.format("%.5g", totals[key] / seconds), units)) }
  end
  if show_labs then parts[#parts + 1] = Loc.join("\n\n", LAB_NOTE) end
  return Tooltip.lines(parts)
end

local function label(parent, name, caption, style, width)
  local element = parent.add { type = "label", name = name, caption = caption, style = style }
  if width then
    element.style.width = width
    element.style.single_line = true
  end
  return element
end

local function small(parent, name, caption, width)
  local element = label(parent, name, caption, nil, width)
  element.style.font = "default-small"
  return element
end

local function row(parent, name)
  local element = parent.add { type = "flow", name = name, direction = "horizontal" }
  element.style.vertical_align = "center"
  element.style.horizontally_stretchable = true
  return element
end

local function spacer(parent, name)
  local element = parent.add { type = "empty-widget", name = name }
  element.style.horizontally_stretchable = true
  return element
end

local function size_usage_columns(products, chart_width, count)
  local shown = math.max(1, math.min(USAGE_COLUMNS, count))
  local available = chart_width - (shown - 1) * USAGE_GAP
  local cell_width = math.floor(available / shown)
  local rate_width = math.min(84, math.floor(cell_width * 0.45))
  local name_width = math.max(40, cell_width - rate_width - 4)
  -- Put round-off on the left so the last rate ends at the heading's right edge.
  products.style.left_margin = available - shown * cell_width
  for i, entry in ipairs(products.children) do
    entry.visible = i <= shown
    if entry.visible then
      entry.material_name.style.width = name_width
      entry.rate.style.width = rate_width
    end
  end
  return shown
end

local function build(panel, width, chart_width, toolbar_height, scroll_height, cell_materials, hide_stock)
  local toolbar = panel.add { type = "frame", name = "ssk_history_toolbar", style = "subheader_frame", direction = "vertical" }
  toolbar.style.width, toolbar.style.height = width, toolbar_height
  toolbar.style.left_padding, toolbar.style.right_padding = 12, 12
  toolbar.style.top_padding, toolbar.style.bottom_padding = 8, 8
  toolbar.style.horizontally_stretchable = true
  local controls = toolbar.add { type = "flow", name = "ssk_history_controls", direction = "vertical" }
  controls.style.horizontally_stretchable = true
  controls.style.vertical_spacing = 8
  local header = row(controls, "ssk_history_header")
  header.style.height, header.style.horizontal_spacing = 40, 8
  if cell_materials then
    local dropdown = header.add { type = "drop-down", name = "ssk_cell_history_material",
      tooltip = Loc("cells-history-material"), tags = { ssk_ui = "cell_history_material" } }
    dropdown.style.maximal_width = math.max(120, width - 370)
  else
    MaterialPicker.add_heading(header, width)
  end
  spacer(header, "ssk_history_header_spacer").style.minimal_width = 16
  header.add { type = "checkbox", name = "ssk_history_from_zero", state = false, caption = Loc("history-start-from-0"),
    tooltip = Loc("history-fix-the-bottom-of-the-made-and"),
    tags = { ssk_ui = "history_zero" } }
  header.add { type = "checkbox", name = "ssk_history_usage", state = true, caption = Loc("history-usage-breakdown"),
    tooltip = Loc("history-show-estimated-uses-alongside-the-total-used"), tags = { ssk_ui = "history_usage" } }

  local scroll = panel.add { type = "scroll-pane", name = "ssk_history_scroll", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto-and-reserve-space" }
  scroll.style.width = width - 2 * SCROLL_INSET
  scroll.style.height = scroll_height
  scroll.style.margin = SCROLL_INSET
  local body = scroll.add { type = "flow", name = "ssk_history_body", direction = "vertical",
    tags = { ssk_history_layout = "scoped_heading_rates", cell_materials = cell_materials, hide_stock = hide_stock,
      width = width, scroll_height = scroll_height, toolbar_height = toolbar_height } }
  body.style.width = chart_width
  -- Match the reserved scrollbar width on the left so plot gutters stay even.
  body.style.left_margin = SCROLLBAR_WIDTH
  body.style.top_margin, body.style.bottom_margin = BODY_MARGIN_Y, BODY_MARGIN_Y
  body.style.vertical_spacing = 4

  local rate = row(body, "ssk_history_rate_title")
  label(rate, "ssk_history_rate_caption", Loc("history-rate-history"), "caption_label")
  spacer(rate)
  small(rate, "ssk_history_rate_legend", "")
  local scope = label(body, "ssk_history_rate_scope", "", "grey_label", chart_width)
  scope.style.single_line, scope.visible = false, false
  body.add { type = "flow", name = "ssk_history_rate_plot", direction = "vertical" }
  local rate_state = small(body, "ssk_history_rate_state", "", chart_width)
  rate_state.style.single_line = false
  local readout = row(body, "ssk_history_readout")
  small(readout, "ssk_history_coverage", "")
  spacer(readout)
  small(readout, "ssk_history_summary", "").style.horizontal_align = "right"

  local uses = body.add { type = "flow", name = "ssk_history_uses", direction = "vertical" }
  uses.style.vertical_spacing = 2
  local heading = row(uses, "ssk_history_usage_heading")
  label(heading, "ssk_history_usage_title", Loc("history-where-it-goes"), "caption_label")
  spacer(heading)
  small(heading, "ssk_history_usage_average", Loc("history-average-used"))
  local products = uses.add { type = "table", name = "ssk_history_products", column_count = USAGE_COLUMNS }
  products.style.horizontal_spacing = USAGE_GAP
  for i = 1, USAGE_COLUMNS do
    local product = row(products, Loc.join("ssk_history_use_", i))
    product.style.horizontal_spacing = 4
    label(product, "material_name", "").style.single_line = true
    local rate_label = small(product, "rate", "")
    rate_label.style.single_line = true
    rate_label.style.horizontal_align = "right"
  end
  size_usage_columns(products, chart_width, 1)

  local net = body.add { type = "flow", name = "ssk_history_net_section", direction = "vertical" }
  net.style.horizontally_stretchable = true
  net.add { type = "line", direction = "horizontal" }
  local net_title = row(net, "ssk_history_net_title")
  label(net_title, nil, Loc("history-net-rate"), "caption_label")
  spacer(net_title)
  small(net_title, "ssk_history_net_legend", "")
  net.add { type = "flow", name = "ssk_history_net_plot", direction = "vertical" }

  if hide_stock then return end
  body.add { type = "line", direction = "horizontal" }
  local stock = row(body, "ssk_history_stock_title")
  label(stock, "ssk_history_stock_caption", Loc("history-chest-stock"), "caption_label")
  spacer(stock)
  small(stock, "ssk_history_stock_legend", Loc("history-measured-estimated", swatch(MEASURED), swatch(ESTIMATED)))
  small(stock,"ssk_history_import_legend",Loc("transfer-import-marker","[color=#8bd49c]■[/color]")).visible=false
  body.add { type = "flow", name = "ssk_history_stock_plot", direction = "vertical" }
  local stock_state = small(body, "ssk_history_stock_state", "", chart_width)
  stock_state.style.single_line = false
  local note = small(body, "ssk_history_stock_note", "", chart_width)
  note.style.single_line = false
  note.tooltip = Loc("history-estimates-use-the-recorded-made-minus-used")
end

local function averages(h)
  if h.period_average then
    return h.period_average.made, h.period_average.used, h.usage_totals, h.period_average.partial
  end
  local made, used, by_product = 0, 0, {}
  local partial = false
  for _, p in ipairs(h.points) do
    partial = partial or p.partial == true
    if p.made ~= nil then
      made, used = made + p.made * p.seconds, used + p.used * p.seconds
      for key, value in pairs(p.uses) do
        by_product[key] = (by_product[key] or 0) + value * p.seconds
      end
    end
  end
  return made / h.seconds, used / h.seconds, by_product, partial
end

local function nice_step(maximum, intervals)
  if maximum <= 0 then return 1 end
  local rough = maximum / intervals
  local decade = 10 ^ math.floor(math.log(rough, 10))
  local part = rough / decade
  return decade * (part <= 1 and 1 or part <= 2 and 2 or part <= 5 and 5 or 10)
end

local function ago(seconds)
  if seconds == 0 then return Loc("history-now") end
  if seconds >= 3600 then return Loc("history-h", number(seconds / 3600)) end
  if seconds >= 60 then return Loc("history-m", number(seconds / 60)) end
  return Loc("history-s", number(seconds))
end

local function plot_left(h)
  return h and h.electricity and 78 or PLOT_LEFT
end

local function time_x(h, width, tick)
  local left = plot_left(h)
  return left + (width - left - PLOT_RIGHT) * (tick - h.start_tick) / (h.end_tick - h.start_tick)
end

-- Identical x positions in every viewport, including the period's unrecorded time.
local function axes(painter, h, width, height, top, minimum, maximum, step, format)
  local left, right = plot_left(h), width - PLOT_RIGHT
  local plot_top, bottom = top + PLOT_TOP, top + height - PLOT_BOTTOM
  local function x(tick)
    return time_x(h, width, tick)
  end
  local function y(value)
    return bottom - (bottom - plot_top) * (value - minimum) / (maximum - minimum)
  end
  local intervals = width >= 520 and 5 or 2
  for i = 0, intervals do
    local ratio = i / intervals
    local tick = h.start_tick + (h.end_tick - h.start_tick) * ratio
    local pos = x(tick)
    painter.line(pos, plot_top, pos, bottom, GRID, 1)
    local alignment = i == 0 and "left" or i == intervals and "right" or "center"
    painter.text(i == 0 and left + 4 or pos, bottom + 11, ago((h.end_tick - tick) / 60), TICK_TEXT, alignment)
  end
  local first, last = math.floor(minimum / step + 0.5), math.floor(maximum / step + 0.5)
  for i = first, last do
    local value = i * step
    local pos = y(value)
    painter.line(left, pos, right, pos, value == 0 and BASELINE or GRID, 1)
    painter.text(left - 5, pos, (format or number)(value), TICK_TEXT, "right", (i == first or i == last) and "heading-2" or nil)
  end
  return x, y, left, right, plot_top
end

local function elapsed(h, tick)
  local seconds = math.floor((h.end_tick - tick) / 60 + 0.5)
  if seconds == 0 then return Loc("history-now") end
  if seconds < 60 then return Loc("history-s-ago", string.format("%d", seconds)) end
  if seconds < 3600 then return Loc("history-m-s-ago", string.format("%d", math.floor(seconds / 60)), string.format("%02d", seconds % 60)) end
  return Loc("history-h-m-s-ago", string.format("%d", math.floor(seconds / 3600)), string.format("%02d", math.floor(seconds / 60) % 60), string.format("%02d", seconds % 60))
end

local function electricity_rates(h, made, used, net, separator)
  return Loc.join(h.made_label, "  ", h.format_rate(made), separator,
    h.used_label, "  ", h.format_rate(used), separator,
    Loc("history-net-rate"), "  ", net > 0 and "+" or "", h.format_rate(net))
end

local function rate_regions(h, width, units)
  local regions = {}
  for _, p in ipairs(h.rolling_points or h.points) do
    if p.made ~= nil and not p.partial then
      local left = Geometry.round(time_x(h, width, p.start_tick))
      local right = Geometry.round(time_x(h, width, p.end_tick))
      if right > left then
        local start_tick = p.average_start_tick or p.start_tick
        local start, finish = elapsed(h, start_tick), elapsed(h, p.end_tick)
        local tooltip = h.electricity and Loc.join(start, " – ", finish, "\n",
          electricity_rates(h, p.made, p.used, p.net, "\n"))
          or Loc("history-to-made-used-net", start, finish, string.format("%.5g", p.made), units,
            string.format("%.5g", p.used), units, string.format("%.5g", p.net), units)
        if p.average_start_tick then
          local duration = Sampler.duration((p.end_tick - start_tick) / 60)
          tooltip = Loc("history-rolling-average-over", duration, tooltip)
        end
        tooltip = usage_tooltip(tooltip, p.usage_detail or {}, 1, units, nil, h.format_rate)
        regions[#regions + 1] = { left = left, right = right, tooltip = tooltip }
      end
    end
  end
  return regions
end

-- Plot bucket averages at the midpoint and trailing averages at the end.
-- A shared easing curve keeps the Used outline on its product bands.
local function rate_paths(points, x)
  local paths, path, previous = {}, nil, nil
  local function add(tick, a, b, mix)
    path[#path + 1] = { x = x(tick), a = a, b = b, mix = mix }
  end
  local function sample_tick(point)
    return point.average_start_tick and point.end_tick or (point.start_tick + point.end_tick) / 2
  end
  for _, point in ipairs(points) do
    if point.made ~= nil and not point.partial then
      local at = sample_tick(point)
      if previous and previous.end_tick == point.start_tick then
        local from = sample_tick(previous)
        local steps = math.max(4, math.min(8, math.ceil((x(at) - x(from)) / 4)))
        for i = 1, steps - 1 do
          local t = i / steps
          add(from + (at - from) * t, previous, point, t * t * (3 - 2 * t))
        end
      else
        if previous and not previous.average_start_tick then add(previous.end_tick, previous, previous, 0) end
        path = {}
        paths[#paths + 1] = path
        add(point.start_tick, point, point, 0)
      end
      add(at, point, point, 0)
      previous = point
    end
  end
  if previous and not previous.average_start_tick then add(previous.end_tick, previous, previous, 0) end
  return paths
end

local function blend(a, b, fraction)
  return a + (b - a) * fraction
end

local function trace(painter, path, y, field, line_color, dashed, zero)
  local first, last = path[1], path[#path]
  local start_x, previous_x = first.x, first.x
  local previous_y = y(first.a[field])
  local first_y, last_y = previous_y, y(blend(last.a[field], last.b[field], last.mix))
  local offset = 0
  local negative = zero and color(USED)
  local function line(x1, y1, x2, y2)
    local join_start = x1 > first.x or y1 ~= first_y
    local join_end = x2 < last.x or y2 ~= last_y
    if zero then
      if (y1 < zero and y2 > zero) or (y1 > zero and y2 < zero) then
        local crossing = x1 + (x2 - x1) * (zero - y1) / (y2 - y1)
        painter.line(x1, y1, crossing, zero, y1 < zero and line_color or negative, 2, false, nil, join_start, true)
        painter.line(crossing, zero, x2, y2, y2 < zero and line_color or negative, 2, false, nil, true, join_end)
      else
        local tint = (y1 < zero or y2 < zero) and line_color or (y1 > zero or y2 > zero) and negative or BASELINE
        painter.line(x1, y1, x2, y2, tint, 2, false, nil, join_start, join_end)
      end
    else
      painter.line(x1, y1, x2, y2, line_color, 2, dashed, offset, join_start, join_end)
      if dashed then offset = (offset + math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)) % 8 end
    end
  end
  for i = 2, #path do
    local sample = path[i]
    local pos = y(blend(sample.a[field], sample.b[field], sample.mix))
    if pos ~= previous_y then
      if previous_x > start_x then line(start_x, previous_y, previous_x, previous_y) end
      line(previous_x, previous_y, sample.x, pos)
      start_x, previous_y = sample.x, pos
    end
    previous_x = sample.x
  end
  if previous_x > start_x then line(start_x, previous_y, previous_x, previous_y) end
end

local function rate_bounds(h, mode, intervals, from_zero)
  local net = mode == "net"
  local lowest, highest = math.huge, 0
  for _, p in ipairs(h.rolling_points or h.points) do
    if p.made ~= nil and not p.partial then
      if net then
        highest = math.max(highest, math.abs(p.net))
      else
        lowest, highest = math.min(lowest, p.made, p.used), math.max(highest, p.made, p.used)
        if mode == "breakdown" then
          local boundary = 0
          for _, key in ipairs(h.usage_keys) do
            boundary = boundary + (p.uses[key] or 0)
            if boundary > 0 then lowest = math.min(lowest, boundary) end
          end
        end
      end
    end
  end
  if net then
    local step = nice_step(highest, math.floor(intervals / 2))
    local bound = math.max(step, math.ceil(highest / step) * step)
    return -bound, bound, step
  end
  if lowest == math.huge then lowest = 0 end
  -- Give flat and tightly clustered rates a visible range as well.
  local margin = math.max((highest - lowest) * 0.05, highest * 0.02)
  local low, high = from_zero and 0 or math.max(0, lowest - margin), highest + margin
  local step = nice_step(high - low, intervals)
  low = math.floor(low / step) * step
  return low, math.max(low + step, math.ceil(high / step) * step), step
end

local function draw_rates(painter, h, width, height, mode, top, paths, from_zero)
  local net = mode == "net"
  local intervals = height < 100 and 2 or height < 140 and 3 or 4
  local min_value, max_value, step = rate_bounds(h, mode, intervals, from_zero)
  local x, y = axes(painter, h, width, height, top, min_value, max_value, step, h.format_rate)

  paths = paths or rate_paths(h.rolling_points or h.points, x)
  if mode == "breakdown" then
    for _, path in ipairs(paths) do
      local base = {}
      for i, key in ipairs(h.usage_keys) do
        local vertices, visible = {}, false
        for j, sample in ipairs(path) do
          local lower = base[j] or 0
          local amount = blend(sample.a.uses[key] or 0, sample.b.uses[key] or 0, sample.mix)
          local upper = lower + amount
          vertices[#vertices + 1] = { sample.x, y(math.max(min_value, upper)) }
          vertices[#vertices + 1] = { sample.x, y(math.max(min_value, lower)) }
          visible = visible or (amount > 0 and upper > min_value)
          base[j] = upper
        end
        if visible then painter.polygon(vertices, color(USES[key == History.OTHER and 4 or i]), y(min_value)) end
      end
    end
  end
  for _, path in ipairs(paths) do
    if net then
      trace(painter, path, y, "net", color(NET_POSITIVE), false, y(0))
    else
      trace(painter, path, y, "made", color(MADE), false)
      trace(painter, path, y, "used", color(USED), true)
    end
  end
  return paths
end

function H.draw_card_rates(parent, history, width, units, height, work)
  height = height or 108
  local paths = work and work.paths
  if not paths then
    paths = rate_paths(history.points, function(tick) return time_x(history, width, tick) end)
    label(parent, nil, Loc.join(swatch(MADE), " ", Loc("balance-made-s"), "   ", swatch(USED), " ",
      Loc("balance-used-s"), " · ", units), "caption_label")
    local rate_host = parent.add{type = "flow", name = "ssk_card_rates_plot", direction = "vertical"}
    local rates = GuiPlot.begin(rate_host, width, height)
    draw_rates(rates, history, width, height, "rates", 0, paths, true)
    if work then
      work.paths = paths
      return false
    end
  end
  label(parent, nil, Loc.join(swatch(NET_POSITIVE), " +   ", swatch(USED), " −   ",
    Loc("history-net-rate"), " · ", units), "caption_label")
  local net_host = parent.add{type = "flow", name = "ssk_card_net_plot", direction = "vertical"}
  local net = GuiPlot.begin(net_host, width, height)
  draw_rates(net, history, width, height, "net", 0, paths, true)
  if work then work.paths = nil end
  return true
end

local function draw_stock_labels(painter, bars, left, right, top)
  local half_width, spacing = 24, 56
  local placed_x, placed_left = math.huge, math.huge
  for i = #bars, 1, -1 do
    local bar = bars[i]
    local x, alignment = bar.center, "center"
    local label_left, label_right = x - half_width, x + half_width
    if x >= right - half_width then
      x, alignment = right - 2, "right"
      label_left, label_right = x - 2 * half_width, x
    elseif x <= left + half_width then
      x, alignment = left + 2, "left"
      label_left, label_right = x, x + 2 * half_width
    end
    if math.abs(x - placed_x) >= spacing and label_right + 4 <= placed_left then
      local blocked = false
      for _, other in ipairs(bars) do
        if other.y < bar.y and other.left < label_right and other.right > label_left then
          blocked = true
          break
        end
      end
      if not blocked then
        painter.text(x, math.max(top + 10, bar.y - 8), number(bar.count), TICK_TEXT, alignment)
        placed_x, placed_left = x, label_left
      end
    end
  end
end

local function draw_stock(painter, h, width, height, top, receipts, is_fluid)
  local highest = 0
  local hover_by_x = {}
  local sample_by_x,receipt_by_x={},{}
  for _, sample in ipairs(h.stock) do highest = math.max(highest, sample.count) end
  local step = nice_step(highest, height < 100 and 2 or height < 140 and 3 or 4)
  local max_value = math.max(step, math.ceil(highest / step) * step)
  local x, y, left, right, plot_top = axes(painter, h, width, height, top, 0, max_value, step, h.format_stock)
  local bottom, measured_bars = y(0), {}
  local function edge(a, b)
    return Geometry.round(x(b.boundary and b.tick or (a.tick + b.tick) / 2))
  end
  local function marker(tick)
    local center=Geometry.round(x(tick))
    return math.max(left,center-STOCK_MARKER_HALF),math.min(right,center+STOCK_MARKER_HALF)
  end
  for i, sample in ipairs(h.stock) do
    local center = x(sample.tick)
    local previous, following = h.stock[i - 1], h.stock[i + 1]
    local x1 = sample.joined and previous and edge(previous, sample)
      or math.max(left, Geometry.round(center - STOCK_MARKER_HALF))
    local x2 = following and following.joined and edge(sample, following)
      or math.min(right, Geometry.round(center + STOCK_MARKER_HALF))
    if h.electricity then
      x1, x2 = Geometry.round(x(sample.start_tick)), Geometry.round(center)
    elseif sample.measured then
      x1,x2=marker(sample.tick)
    else
      if sample.joined and previous and previous.measured then local _,finish=marker(previous.tick);x1=finish end
      if following and following.joined and following.measured then x2=marker(following.tick) end
    end
    -- Estimates can join to samples before the selected window. Clip the
    -- finished span, after computing joins, so its fill cannot cover the axes.
    x1 = math.max(left, math.min(right, x1))
    x2 = math.max(x1, math.min(right, x2))
    local visible = not sample.measured or sample.tick >= h.start_tick and sample.tick <= h.end_tick
    -- Very close scans can share a pixel on long windows. Keep measurements
    -- visible and use the same rounded edge for both bars in a joined pair.
    if visible and x1 == x2 and sample.measured and not h.electricity then
      x1 = math.min(x1, right - 1)
      x2 = x1 + 1
    end
    local y1 = math.min(bottom - 1, y(sample.count))
    if visible and x2 > x1 then
      painter.rect(x1, y1, x2 - x1, bottom - y1, color(sample.measured and MEASURED or ESTIMATED))
      local source = sample.measured and Loc("history-measured-stock") or sample.live and Loc("history-estimated-stock-since-last-scan") or Loc("history-estimated-stock")
      local tooltip = h.electricity and Loc.join(elapsed(h, sample.tick), " · ", h.stock_caption, ": ", h.format_stock(sample.count))
        or is_fluid and Loc("history-fluid", elapsed(h, sample.tick), source, string.format("%.5g", sample.count))
        or Loc("history-items", elapsed(h, sample.tick), source, string.format("%.0f", sample.count))
      if h.stock_transport_incomplete and not sample.measured then
        tooltip = Tooltip.lines({tooltip, "\n\n", Loc("transport-flow-partial")})
      end
      -- Stock markers can overlap after rounding. Match the painting order so
      -- a newer bar owns the pixels it covers in the time-only hover row.
      for pixel = x1, x2 - 1 do hover_by_x[pixel] = tooltip;sample_by_x[pixel]=sample end
      if not h.electricity and sample.measured then
        measured_bars[#measured_bars + 1] = {center = center, left = x1, right = x2, y = y1, count = sample.count}
      end
    end
  end
  draw_stock_labels(painter, measured_bars, left, right, top)
  for _,receipt in ipairs(receipts or {}) do
    if receipt.count>0 and receipt.tick>=h.start_tick and receipt.tick<=h.end_tick then
      local px=math.max(left+1,math.min(right-1,Geometry.round(x(receipt.tick))))
      painter.line(px,plot_top,px,bottom,{139/255,212/255,156/255,1},2)
      local marker_left, marker_right = math.max(left, px - 3), math.min(right, px + 3)
      painter.rect(marker_left, plot_top - 3, marker_right - marker_left, 4, {139/255,212/255,156/255,1})
      local seconds=math.floor(receipt.tick/60)
      local clock=string.format("%02d:%02d:%02d",math.floor(seconds/3600),math.floor(seconds/60)%60,seconds%60)
      local tip=Loc("transfer-import-receipt",clock,string.format("%.0f",receipt.count))
      for pixel=math.max(left,px-4),math.min(right,px+3) do hover_by_x[pixel]=tip;receipt_by_x[pixel]=receipt;sample_by_x[pixel]=nil end
    end
  end
  local regions, tooltip, start = {}, nil, left
  for pixel = left, right do
    local next_tooltip = hover_by_x[pixel]
    if next_tooltip ~= tooltip then
      if tooltip then regions[#regions + 1] = { left = start, right = pixel, tooltip = tooltip,sample=sample_by_x[start],receipt=receipt_by_x[start] } end
      tooltip, start = next_tooltip, pixel
    end
  end
  if tooltip then regions[#regions+1]={left=start,right=right+1,tooltip=tooltip,sample=sample_by_x[start],receipt=receipt_by_x[start]} end
  return regions
end

-- Native tooltip targets line up with the plotted buckets. Lay the transparent
-- row over the camera using negative margins and keep its elements on refresh.
local function plot_tooltips(parent, height, regions)
  local hover_height = height - PLOT_TOP - PLOT_BOTTOM
  local layer = parent.ssk_history_tooltips
  if not layer then
    parent.style.vertical_spacing = 0
    layer = parent.add { type = "flow", name = "ssk_history_tooltips", direction = "horizontal" }
    layer.style.horizontal_spacing = 0
    layer.style.bottom_margin = PLOT_BOTTOM
  end
  layer.style.height = hover_height
  layer.style.top_margin = PLOT_TOP - height
  local children, last, index = layer.children, 0, 0
  for _, region in ipairs(regions) do
    local left = math.max(last, region.left)
    if region.right > left then
      index = index + 1
      local target = children[index] or layer.add { type = "empty-widget" }
      target.style.width, target.style.height = region.right - left, hover_height
      target.style.left_margin = left - last
      target.tags = { ssk_history_bucket = true, left = left, right = region.right }
      if region.sample then
        target.tags={ssk_history_bucket=true,left=left,right=region.right,stock_sample=true,measured=region.sample.measured==true,live=region.sample.live==true}
      elseif region.receipt then
        target.tags={ssk_history_bucket=true,left=left,right=region.right,import_receipt=true,tick=region.receipt.tick,count=region.receipt.count}
      end
      target.raise_hover_events = true
      target.tooltip, target.visible = region.tooltip, true
      last = region.right
    end
  end
  for i = index + 1, #children do children[i].visible = false end
end

local function camera(player, parent, name, painter, width, height, top, regions, bands, left)
  local view = parent[name]
  parent.visible = not not painter
  if not painter then return end
  local spec = Canvas.camera_spec(player, painter, top, height)
  if not view then
    spec.name, spec.ignored_by_interaction, spec.index = name, true, 1
    view = parent.add(spec)
    view.style.width = width
  else
    view.position = spec.position
  end
  view.style.height = height
  plot_tooltips(parent, height, regions)
  local y, h = top + PLOT_TOP, height - PLOT_TOP - PLOT_BOTTOM
  local band = painter.rect(left, y, 1, h, HOVER_BAND)
  band.visible = false
  bands[#bands + 1] = { rect = band, top = y, height = h }
end

local GUI_PLOT = "ssk_history_gui_plot"

local function gui_plot(parent, camera_name, width, height, visible, display_scale)
  if parent[GUI_PLOT] then parent[GUI_PLOT].destroy() end
  if parent[camera_name] then parent[camera_name].destroy() end
  parent.visible = not not visible
  if visible then return GuiPlot.begin(parent, width, height, GUI_PLOT, display_scale) end
end

local function gui_targets(parent, painter, height, regions, bands, left)
  if not painter then return end
  plot_tooltips(parent, height, regions)
  local band = painter.rect(left, PLOT_TOP, 1, height - PLOT_TOP - PLOT_BOTTOM, HOVER_BAND)
  band.visible = false
  bands[#bands + 1] = { sprite = band }
end

local function highlight(view, target)
  view.target = target
  local region = target and target.tags
  for _, band in ipairs(view.bands) do
    local rect = band.rect
    local sprite = band.sprite
    if sprite and sprite.valid then
      if region then
        local width = region.right - region.left
        sprite.parent.style.left_margin, sprite.parent.style.width = region.left, width
        sprite.style.width = width
      end
      sprite.visible = region ~= nil
    elseif rect and rect.valid then
      if region then
        local x,y,w,h=Geometry.box(region.left,band.top,region.right-region.left,band.height)
        rect.left_top={view.ox+x/32,view.oy+y/32}
        rect.right_bottom={view.ox+(x+w)/32,view.oy+(y+h)/32}
      end
      rect.visible = region ~= nil
    end
  end
end

function H.on_hover(e, entering)
  local target = e.element
  if not (target.valid and target.tags.ssk_history_bucket) then return false end
  local view = storage.history_hover and storage.history_hover[e.player_index]
  if view then
    if entering then
      local container = target
      while container and container ~= view.panel do container = container.parent end
      if container then highlight(view, target) end
    elseif target == view.target then highlight(view) end
  end
  return true
end

function H.clear_hover(index)
  local view = storage.history_hover and storage.history_hover[index]
  if view then highlight(view); storage.history_hover[index] = nil end
end

function H.update_electricity_live(panel, tooltip, live, stock_note, jump)
  local header = panel.ssk_history_toolbar.ssk_history_controls.ssk_history_header
  local heading = header.ssk_history_electricity_heading
  heading.ssk_history_electricity_name.tooltip = tooltip and Loc.join(tooltip, "\n", live) or live
  heading.ssk_history_live.caption, heading.ssk_history_live.tooltip = live, live
  local old_button = heading.ssk_history_electricity_jump
  if old_button then old_button.destroy() end
  local button = header.ssk_history_electricity_jump
  if jump then
    button = button or header.add { type = "sprite-button", name = "ssk_history_electricity_jump",
      index = header.ssk_history_from_zero.get_index_in_parent(), style = "tool_button", sprite = "utility/map" }
    button.visible, button.enabled, button.tags, button.tooltip = true, jump.enabled, jump.tags, jump.tooltip
  elseif button then
    button.visible, button.toggled = false, false
  end
  local body = panel.ssk_history_scroll.ssk_history_body
  local note = body.ssk_history_stock_note
  if note and note.visible then
    note.caption, note.tooltip = stock_note, stock_note
    body.ssk_history_stock_title.ssk_history_stock_legend.tooltip = stock_note
  end
end

local function update_heading(panel, header, width, key, h)
  local electricity = h and h.electricity == true
  local heading = header.ssk_history_electricity_heading
  local picker = header.ssk_material_heading
  if picker then picker.visible = not electricity end
  if electricity then
    if not heading then
      heading = header.add { type = "flow", name = "ssk_history_electricity_heading", direction = "horizontal", index = 2 }
      heading.style.vertical_align, heading.style.horizontal_spacing = "center", 8
      heading.style.horizontally_squashable = true
      heading.add { type = "sprite", sprite = h.heading_icon, ignored_by_interaction = true }
      local name = label(heading, "ssk_history_electricity_name", "", "caption_label")
      name.style.single_line, name.style.horizontally_squashable = true, true
      local live = label(heading, "ssk_history_live", "", "grey_label")
      live.style.single_line, live.style.horizontally_squashable = true, true
    end
    heading.visible = true
    heading.ssk_history_electricity_name.caption = h.heading_caption
    heading.ssk_history_live.style.maximal_width = math.max(1, width - 400)
    H.update_electricity_live(panel, h.heading_tooltip, h.live_caption, h.stock_note, h.jump)
  else
    if heading then
      heading.visible = false
    end
    local jump = header.ssk_history_electricity_jump
    if jump then jump.visible, jump.toggled = false, false end
    if picker then MaterialPicker.update_heading(picker, key) end
  end
  header.ssk_history_from_zero.tooltip = Loc(electricity and "elec-chart-from-zero" or "history-fix-the-bottom-of-the-made-and")
  header.ssk_history_usage.tooltip = Loc(electricity and "elec-chart-usage-tip" or "history-show-estimated-uses-alongside-the-total-used")
end

local function material_signature(materials)
  if not materials then return false end
  local keys = {}
  for i, material_entry in ipairs(materials) do keys[i] = material_entry.key end
  return table.concat(keys, "\0")
end

local function sync_materials(dropdown, materials, signature, key)
  local tags = dropdown.tags
  if tags.signature ~= signature then
    local items, keys = {}, {}
    for i, entry in ipairs(materials) do items[i], keys[i] = entry.caption, entry.key end
    dropdown.items = items
    tags.signature, tags.materials = signature, keys
    dropdown.tags = tags
  end
  local index = 0
  for i, material_key in ipairs(tags.materials) do
    if material_key == key then index = i; break end
  end
  dropdown.selected_index, dropdown.enabled = index, #materials > 0
end

local function same_caption(left, right)
  if left == right then return true end
  if type(left) ~= "table" or type(right) ~= "table" or #left ~= #right then return false end
  for i, part in ipairs(left) do
    if not same_caption(part, right[i]) then return false end
  end
  return true
end

function H.sync_cell_materials(dropdown, materials, key)
  sync_materials(dropdown, materials, material_signature(materials), key)
end

local function fresh(previous, signature, last_bin_id, now)
  if not previous or not previous.bucket_seconds or now < previous.rendered_tick then return false end
  for field, value in pairs(signature) do
    if previous[field] ~= value and (field ~= "stock" or not same_caption(previous[field], value)) then return false end
  end
  if previous.last_bin_id == last_bin_id then return true end
  local bucket = previous.bucket_seconds
  return bucket >= 10 and math.floor(now / (bucket * 60)) == previous.bucket_slot
    and now - previous.rendered_tick < math.min(60, math.max(5, math.floor(bucket / 2))) * 60
end

function H.fill(player, panel, us, key, width, panel_height, toolbar_height, options)
  options = options or {}
  local cell, surface_scope = options.cell, options.surface_scope
  local is_fluid = key and key:sub(1, 6) == "fluid/"
  local materials, hide_stock = options.cell_materials, options.hide_stock == true
  local breakdown = us.bal_usage_breakdown ~= false
  local from_zero = us.bal_history_from_zero == true
  local hover = storage.history_hover and storage.history_hover[player.index]
  if hover and (hover.panel ~= panel or hover.cell_id ~= (cell and cell.id)) then H.clear_hover(player.index) end
  local chart_width = width - 2 * (SCROLL_INSET + SCROLLBAR_WIDTH)
  local scroll_height = math.max(1, panel_height - toolbar_height - 2 * SCROLL_INSET)
  local scroll = panel.ssk_history_scroll
  local body = scroll and scroll.ssk_history_body
  local cell_materials = materials ~= nil
  local layout = body and body.tags
  local rebuild = not layout or layout.ssk_history_layout ~= "scoped_heading_rates"
    or layout.cell_materials ~= cell_materials or layout.hide_stock ~= hide_stock
    or layout.scroll_height ~= scroll_height or layout.width ~= width or layout.toolbar_height ~= toolbar_height
  local now, data, force = game.tick, ForceScope.data(), ForceScope.force()
  local last_stock = data.stock and data.stock[#data.stock]
  local buffer_scope = cell and Rail.cell_buffer_scope(cell, data.production_cells)
  local has_buffers = cell and (options.stock ~= nil or buffer_scope ~= nil
    or not data.cell_buffer_scopes and data.cell_buffer_cells and data.cell_buffer_cells[cell.id]) or false
  local window = settings and settings.global and settings.global["ssk-window-seconds"]
  local signature = { key = key or false, period = us.period and us.period > 0 and us.period
      or window and window.value or Sampler.DEFAULT_PERIOD, sidx = us.sidx or false,
    cell_id = cell and cell.id or false, cell_since = cell and cell.since or false,
    rail_serial = cell and data.cell_rail and data.cell_rail.serial or false,
    cell_revision = cell and Cells.revision() or false,
    buffer_scope = buffer_scope or false,
    exclusive = options.exclusive ~= false, hide_stock = hide_stock, from_zero = from_zero,
    breakdown = breakdown, renderer = us.renderer or false, scale = player.display_scale or 1,
    width = width, panel_height = panel_height, toolbar_height = toolbar_height,
    materials_sig = material_signature(materials), force = force and force.index or false,
    surface_scope = surface_scope == true, stock = options.stock or false,
    stock_tick = last_stock and last_stock.tick or false, has_buffers = has_buffers }
  if options.only_auto == true and not rebuild and not options.history
    and fresh(layout.ssk_history_refresh, signature, data.last_bin_id, now) then return end
  local stock_caption = options.stock
  if options.stock_fn then stock_caption = options.stock_fn() end
  local live_stock = stock_caption and Loc("balance-cell-stock-now", stock_caption)
  has_buffers = has_buffers or (cell and stock_caption ~= nil)
  if rebuild then
    H.clear_hover(player.index)
    panel.clear()
    build(panel, width, chart_width, toolbar_height, scroll_height, cell_materials, hide_stock)
    body = panel.ssk_history_scroll.ssk_history_body
  end
  local controls = panel.ssk_history_toolbar.ssk_history_controls
  local header = controls.ssk_history_header
  if materials then sync_materials(header.ssk_cell_history_material, materials, signature.materials_sig, key) end
  header.ssk_history_usage.state = breakdown
  header.ssk_history_from_zero.state = from_zero
  local readout = body.ssk_history_readout
  local summary = readout.ssk_history_summary
  local h, receipts
  if cell then
    if key then h = History.cell_history(us.period, key, cell, options) end
  else
    h = options.history or key and History.build(us.sidx, us.period, key)
    receipts = options.receipts or h and h.import_receipts
  end
  local electricity = h and h.electricity
  update_heading(panel, header, width, key, h)
  local rates = h and h.seconds > 0
  local made, used, uses, partial
  if rates then made, used, uses, partial = averages(h) end
  local active = rates and (made > 0 or used > 0)
  local measured_stock = not hide_stock and h and #h.stock > 0
  local stock = not hide_stock and (measured_stock or receipts and #receipts > 0)
  summary.caption = rates and (electricity and electricity_rates(h, made, used, made - used, "   ") or Loc("history-made-s-used-s-net-s", number(made), number(used), made > used and "+" or "", number(made - used))) or ""
  summary.visible = rates == true
  local legend = body.ssk_history_rate_title.ssk_history_rate_legend
  local rate_caption = body.ssk_history_rate_title.ssk_history_rate_caption
  rate_caption.caption = not cell_materials and cell and key and Loc("balance-cell-history-heading", tostring(cell.id), material(key))
    or surface_scope and key and Loc.join(Loc("balance-surface-scope"), " · ", material(key))
    or Loc("history-rate-history")
  rate_caption.tooltip = not cell_materials and cell and Loc.join(rate_caption.caption, "\n", Loc("balance-cell-history-help"))
    or surface_scope and Loc.join(rate_caption.caption, "\n", Loc("balance-measured-inspector-help")) or ""
  rate_caption.style.single_line = true
  rate_caption.style.maximal_width = math.max(48, chart_width - 180)
  local units = is_fluid and Loc("unit-fluid-rate") or Loc("history-items-s")
  local period_tip = usage_tooltip(Loc("history-average-over-recorded-time-in-the-selected"),
    rates and (h.usage_totals or {}) or {}, rates and h.seconds or 1, units, nil, h and h.format_rate)
  summary.tooltip = period_tip
  local rolling = h and h.rolling_seconds
  local rate_prefix = rolling and Loc.join(Loc("history-rolling-avg"), "   ") or ""
  local rolling_tip = rolling and (Loc("history-trailing-average-over-up-to-the-window", Sampler.duration(rolling)))
  legend.caption = electricity and Loc.join(swatch(MADE), " ", h.made_label, "   ", swatch(USED), " ", h.used_label)
    or Loc("history-made-used", rate_prefix, swatch(MADE), swatch(USED), units)
  legend.tooltip = rolling_tip or Loc("history-rates-per-recorded-chart-bucket")
  local power_only = h and h.power_only == true
  local rate_scope = body.ssk_history_rate_scope
  rate_scope.visible = h and h.power_material == true and not power_only or false
  rate_scope.caption = rate_scope.visible and Loc("balance-cell-history-crafting-only") or ""
  legend.visible = not power_only
  local rate_state = body.ssk_history_rate_state
  rate_state.visible = not active
  rate_state.caption = power_only and Loc("balance-cell-history-power-unavailable")
    or electricity and h.empty_rate or not key and Loc("history-select-a-material-above-or-from-the")
    or not rates and Loc("history-collecting-production-history-rates-appear-once-sampling")
    or Loc("history-no-recorded-production-or-consumption-for-this")
  local coverage = readout.ssk_history_coverage
  local duration = h and (h.end_tick - h.start_tick) / 60
  local missing = rates and duration - h.seconds or 0
  coverage.visible = missing >= 1 or partial == true
  if coverage.visible then
    coverage.caption = missing >= 1 and (Loc("history-recorded-of", Sampler.duration(h.seconds), Sampler.duration(duration)))
      or Loc("history-some-buckets-have-missing-samples")
    coverage.tooltip = Loc("history-the-chart-leaves-gaps-where-a-time")
  end
  readout.visible = summary.visible or coverage.visible

  local usage = body.ssk_history_uses
  usage.visible = active and breakdown and #h.usage_keys > 0 or false
  if usage.visible then
    usage.ssk_history_usage_heading.ssk_history_usage_title.tooltip = period_tip
    usage.ssk_history_usage_heading.ssk_history_usage_average.tooltip = period_tip
    local named = {}
    for _, product in ipairs(h.usage_keys) do if product ~= History.OTHER then named[product] = true end end
    local other_header = Loc(electricity and "elec-chart-other-consumers" or "history-usage-outside-the-three-products-shown-on")
    local other_tip = usage_tooltip(other_header, h.usage_totals or {}, h.seconds, units, named, h.format_rate)
    local products = usage.ssk_history_products
    local shown = size_usage_columns(products, chart_width, #h.usage_keys)
    local entries = products.children
    for i = 1, shown do
      local entry = entries[i]
      local product = h.usage_keys[i]
      local other = product == History.OTHER
      local caption = other and Loc("history-other-uses") or material(product)
      entry.material_name.caption = { "", swatch(USES[other and 4 or i]), " ", caption }
      local average = (uses[product] or 0) / h.seconds
      entry.rate.caption = electricity and h.format_rate(average) or Loc("rate-per-second", number(average))
      local tip = other and other_tip or (electricity and Loc.join(caption, "\n", h.format_rate(average))
        or { "", caption, Loc("history-estimated-usage", string.format("%.5g", average), units) })
      if product == History.LABS then tip[#tip + 1] = Loc.join("\n", LAB_NOTE) end
      entry.material_name.tooltip, entry.rate.tooltip = tip, tip
    end
  end

  if not hide_stock then
    local stock_state = body.ssk_history_stock_state
    local stock_title = body.ssk_history_stock_title
    local stock_caption = Loc(is_fluid and "history-tank-stock" or "history-chest-stock")
    stock_title.ssk_history_stock_caption.caption = electricity and h.stock_caption or cell and Loc("balance-cell-linked-stock")
      or surface_scope and Loc.join(Loc("balance-surface-scope"), " · ", stock_caption) or stock_caption
    stock_state.visible = not measured_stock
    stock_state.caption = electricity and h.stock_empty
      or cell and (live_stock or has_buffers and Loc("balance-cell-stock-now", "—") or Loc("history-no-linked-buffers"))
      or not key and Loc("history-select-a-material-to-view-stock")
      or h and not h.stock_supported and Loc("history-stock-materials-only")
      or Loc(is_fluid and "history-no-completed-tank-stock-scan" or "history-no-completed-chest-stock-scan-in-the")
    stock_state.tooltip = cell and Loc("balance-cell-linked-stock-help") or ""
    local legend = Loc("history-measured-estimated", swatch(MEASURED), swatch(ESTIMATED))
    stock_title.ssk_history_stock_legend.caption = electricity and Loc.join(swatch(MEASURED), " ", h.stock_caption)
      or cell and live_stock and Loc.join(legend, "   ", live_stock) or legend
    stock_title.ssk_history_stock_legend.visible = stock == true
    stock_title.ssk_history_import_legend.visible = receipts ~= nil
    stock_title.ssk_history_import_legend.tooltip = Loc("transfer-import-marker-help")
    local stock_note = body.ssk_history_stock_note
    stock_note.visible = cell ~= nil or measured_stock == true
    stock_note.tooltip = electricity and h.stock_note or cell and Loc("balance-cell-linked-stock-help")
      or is_fluid and Loc("history-tank-stock-estimates-note") or h and h.stock_transport_incomplete
      and Tooltip.lines({Loc("history-estimates-use-the-recorded-made-minus-used"), "\n\n", Loc("transport-flow-partial")})
      or Loc("history-estimates-use-the-recorded-made-minus-used")
    if electricity then
      stock_note.caption = h.stock_note
    elseif cell then
      if measured_stock then
        stock_note.caption = Loc("history-linked-stock-measured-note")
        stock_note.tooltip = Tooltip.lines({stock_note.caption, "\n\n", Loc("history-linked-stock-estimates-help"),
          h.stock_transport_incomplete and Loc.join("\n\n", Loc("transport-flow-partial")) or ""})
      else
        stock_note.caption = Loc(has_buffers and "history-linked-stock-next-scan" or "history-linked-stock-link-buffers")
        stock_note.tooltip = Loc("balance-cell-stock-unrecorded")
      end
    elseif measured_stock then
      local last = h.stock[#h.stock]
      if last.live then
        stock_note.caption = Loc(is_fluid and "history-latest-estimate-fluid" or "history-latest-estimate-items-updated-from-recorded-rates",
          number(last.count), elapsed(h, last.tick))
      elseif #h.stock == 1 then
        stock_note.caption = Loc("history-stock-estimates-appear-as-rates-are-recorded")
      else
        stock_note.caption = Loc(is_fluid and "history-tank-stock-estimates-note" or "history-dark-blue-bars-estimate-stock-from-recorded")
      end
    end
    stock_title.ssk_history_stock_legend.tooltip = stock_note.tooltip
  end

  local net = body.ssk_history_net_section
  net.visible = rates == true
  local net_legend = net.ssk_history_net_title.ssk_history_net_legend
  net_legend.caption = electricity and Loc.join(swatch(NET_POSITIVE), " +   ", swatch(USED), " ", "−")
    or Loc("history-surplus-deficit", rate_prefix, swatch(NET_POSITIVE), swatch(USED), units)
  net_legend.tooltip = electricity and Loc("elec-chart-net-tip")
    or Loc("history-made-minus-used-per-second-green-shows", (rolling_tip and Loc.join(rolling_tip, "\n") or ""))
  -- Allow a third of the inspector for the stock and net sections together,
  -- including their headings, note, and divider, while keeping compact plots
  -- readable on shorter panels such as Cells History.
  local stock_heading_height, net_heading_height = 48, 36
  -- Keep space for the fixed captions, dividers, and insets. Only budget
  -- space for the coverage and usage rows when they are shown.
  local chart_space = scroll_height - (hide_stock and 84 or 132)
  if cell and not hide_stock then chart_space = chart_space - 28 end -- Reserve room for the linked stock note and its inset.
  if rate_scope.visible then chart_space = chart_space - 40 end
  if readout.visible then chart_space = chart_space - 24 end
  if usage.visible then chart_space = chart_space - 46 end
  local compact_plot_height = math.max(180, math.floor(us.bal_height / 3) - stock_heading_height - net_heading_height)
  compact_plot_height = math.min(compact_plot_height, math.max(136, math.floor(chart_space * 0.45)))
  local stock_share = math.floor(compact_plot_height / 2)
  local stock_height = stock and stock_share or 0
  local net_height = rates and (stock and (compact_plot_height - stock_share) or math.max(96, compact_plot_height - stock_share)) or 0
  if hide_stock and rates then net_height = math.max(72, math.floor(chart_space * 0.38)) end
  local rate_height = 0
  if active then
    rate_height = math.max(72, chart_space - net_height - stock_height)
  elseif rates and (not cell or hide_stock) then
    net_height = math.max(net_height, chart_space - 24 - stock_height)
  elseif stock then
    -- The rate status replaces its chart and the Net section is hidden.
    stock_height = math.max(stock_height, chart_space - 24 + net_heading_height)
  end
  local net_top = rate_height + PLOT_GAP
  local stock_top = net_top + net_height + PLOT_GAP
  local rate_plot, net_plot, stock_plot = body.ssk_history_rate_plot, net.ssk_history_net_plot, body.ssk_history_stock_plot
  local buckets = rates and rate_regions(h, chart_width, units)
  local bands, left = {}, plot_left(h)
  local painter, stock_regions
  -- Keep ordinary History plots outside the world-camera colour lookup.
  if us.renderer~="poly" then
    Canvas.clear(player.index)
    local scale = player.display_scale
    local rate_gui = gui_plot(rate_plot, "ssk_history_camera", chart_width, rate_height, active, scale)
    local net_gui = gui_plot(net_plot, "ssk_history_net_camera", chart_width, net_height, rates, scale)
    local stock_gui = stock_plot and gui_plot(stock_plot, "ssk_history_stock_camera", chart_width, stock_height, stock, electricity and scale or nil)
    local paths = rate_gui and draw_rates(rate_gui, h, chart_width, rate_height, breakdown and "breakdown" or "total", 0, nil, from_zero)
    if net_gui then draw_rates(net_gui, h, chart_width, net_height, "net", 0, paths) end
    if stock_gui then stock_regions = draw_stock(stock_gui, h, chart_width, stock_height, 0, receipts, is_fluid) end
    gui_targets(rate_plot, rate_gui, rate_height, buckets, bands, left)
    gui_targets(net_plot, net_gui, net_height, buckets, bands, left)
    if stock_plot then gui_targets(stock_plot, stock_gui, stock_height, stock_regions, bands, left) end
  else
    for _, plot in ipairs({rate_plot, net_plot, stock_plot}) do
      if plot[GUI_PLOT] then plot[GUI_PLOT].destroy() end
    end
    if rates or stock then
      painter = Canvas.begin(player, chart_width, stock and stock_top + stock_height or net_top + net_height)
      local paths
      if active then
        paths = draw_rates(painter, h, chart_width, rate_height, breakdown and "breakdown" or "total", 0, nil, from_zero)
      end
      if rates then draw_rates(painter, h, chart_width, net_height, "net", net_top, paths) end
      if stock then stock_regions = draw_stock(painter, h, chart_width, stock_height, stock_top, receipts, is_fluid) end
    else
      Canvas.clear(player.index)
    end
    camera(player, rate_plot, "ssk_history_camera", active and painter, chart_width, rate_height, 0, buckets, bands, left)
    camera(player, net_plot, "ssk_history_net_camera", rates and painter, chart_width, net_height, net_top, buckets, bands, left)
    if stock_plot then
      camera(player, stock_plot, "ssk_history_stock_camera", stock and painter, chart_width, stock_height, stock_top, stock_regions, bands, left)
    end
  end
  storage.history_hover=storage.history_hover or {}
  local previous = storage.history_hover[player.index]
  local target = previous and previous.target
  -- Save only serializable coordinates and LuaObject references, never painter
  -- closures. A joining/reloading peer can apply the same hover event immediately.
  local view = #bands > 0 and { ox=painter and painter.ox,oy=painter and painter.oy,bands=bands,key=key,period=us.period,
    surface=us.sidx,panel=panel,cell_id=cell and cell.id }
  storage.history_hover[player.index] = view
  if view and target and target.valid and target.visible and target.parent.parent.visible
    and previous.key == key and previous.period == us.period and previous.surface == us.sidx then
    highlight(view, target)
  end
  local tags = body.tags
  if not options.history then
    local bucket = h and h.bucket_seconds or math.ceil(signature.period / 60)
    signature.last_bin_id, signature.rendered_tick = data.last_bin_id, now
    signature.bucket_seconds, signature.bucket_slot = bucket, math.floor(now / (bucket * 60))
  end
  tags.ssk_history_refresh = not options.history and signature or nil
  body.tags = tags
  return h
end

return H
