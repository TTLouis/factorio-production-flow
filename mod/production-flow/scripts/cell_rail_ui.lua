local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
local Rail = require("scripts.cell_rail")
local History = require("scripts.cell_rail_history")
local Cells = require("scripts.cells")
local Flow = require("scripts.cell_flow")
local Intervals = require("scripts.cell_train_intervals")
local StationCard = require("scripts.cell_station_rate_card")
local IntervalsUI = require("scripts.cell_train_interval_ui")
local Layout = require("scripts.transfer_history_layout")
local Sampler = require("scripts.sampler")

local UI = {}
local role_names = { import = Loc("rail-import"), export = Loc("rail-export"), both = Loc("rail-both") }
local STOP_ROW_CONTENT_HEIGHT = 44
local STOP_ROW_PADDING = 4
local STOP_ROW_HEIGHT = STOP_ROW_CONTENT_HEIGHT + 2 * STOP_ROW_PADDING
local DETAIL_ROW_HEIGHT = 28
local SECTION_GAP = 8

function UI.scope(records, ids, selected)
  local stops, groups, children, visited = {}, {}, {}, {}
  for id, record in pairs(records) do
    if record.parent_id then
      children[record.parent_id] = children[record.parent_id] or {}
      table.insert(children[record.parent_id], id)
    end
  end
  for _, list in pairs(children) do table.sort(list) end
  local function visit(id)
    if visited[id] then return end
    visited[id] = true
    local record = records[id]
    if record and next(record.stops or {}) then
      groups[#groups + 1] = record
      for unit, stop in pairs(record.stops) do stops[unit] = stop end
    end
    for _, child in ipairs(children[id] or {}) do visit(child) end
  end
  for _, id in ipairs(selected and {selected} or ids) do visit(id) end
  return stops, groups
end

function UI.ordered(stops)
  local units = {}
  for unit in pairs(stops) do units[#units + 1] = unit end
  table.sort(units, function(a, b)
    local x, y = Rail.name(stops[a]), Rail.name(stops[b])
    if x ~= y then return x < y end
    return a < b
  end)
  return units
end

local function title(parent, caption, name, tooltip)
  local bar = parent.add { type = "frame", name = name, style = "shallow_frame", direction = "horizontal" }
  bar.style.height, bar.style.padding = Layout.STRIP_HEIGHT, { 0, 12 }
  bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
  local label = bar.add { type = "label", style = "subheader_caption_label", caption = caption, tooltip = tooltip }
  label.style.single_line = true
  return label, bar
end

local function headed_caption(entry)
  local count = #entry.headed
  if entry.limit == nil then return tostring(count) end
  local stopped = entry.stopped and 1 or 0
  return tostring(count) .. "/" .. tostring(math.max(0, entry.limit - stopped))
end

local function stopped_caption(entry)
  local stopped = entry.stopped and 1 or 0
  if entry.limit == nil then return tostring(stopped) end
  return tostring(stopped) .. "/" .. tostring(math.min(entry.limit, 1))
end

local function wrapped_label(parent, caption, width, style)
  local label = parent.add { type = "label", style = style or "label", caption = caption }
  label.style.single_line, label.style.maximal_width = false, width
  return label
end

local function scroll(parent, name, height)
  local pane = parent.add { type = "scroll-pane", name = name, style = "naked_scroll_pane", direction = "vertical",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
  pane.style.horizontally_stretchable, pane.style.height = true, height
  return pane
end

local function frame(parent, width)
  local box = parent.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  box.style.width, box.style.padding = width, 0
  return box
end

local function section_flow(parent, name, spacing)
  local flow = parent.add { type = "flow", name = name, direction = "vertical" }
  flow.style.vertical_spacing = spacing or 0
  return flow
end

local function section_body(parent, width, caption, tooltip)
  local body = frame(parent, width)
  body.name = "ssk_rail_section_body"
  title(body, caption, "ssk_rail_section_title", tooltip)
  return body
end

local function stop_name(stop, surface, caption)
  return Rail.live_stop(stop, surface) and caption or Loc("rail-missing-stop", caption)
end

local function stock_note(snapshot)
  if snapshot.count == 0 and snapshot.missing == 0 then return Loc("rail-no-buffers") end
  if snapshot.count == 0 then return Loc("rail-missing-buffers", snapshot.missing) end
  return Loc("rail-buffer-empty")
end

local function stop_row(parent, unit, stop, entry, stock, state, width, owner)
  local row = parent.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  row.style.horizontally_stretchable, row.style.padding = true, 4
  local caption = stop_name(stop, state.sidx, stock.caption)
  local button = row.add { type = "button", style = "list_box_item", caption = caption,
    tooltip = stop_name(stop, state.sidx, stock.tooltip), tags = { ssk_rail = owner and "jump" or "stop", unit = unit, cell = owner } }
  button.style.width = math.max(70, width - 14)
  button.toggled = not owner and state.rail.stop == unit
  wrapped_label(row, Loc("rail-stop-counts", entry.scheduled, headed_caption(entry), stopped_caption(entry)), width - 16, "grey_label")
  local shown = math.min(3, #stock.items)
  if shown == 0 then wrapped_label(row, stock_note(stock), width - 16, "grey_label") end
  for i = 1, shown do wrapped_label(row, History.material(stock.items[i]), width - 16) end
  if #stock.items > shown then wrapped_label(row, Loc("rail-more-materials", #stock.items - shown), width - 16, "grey_label") end
  if stock.count > 0 and stock.missing > 0 then
    wrapped_label(row, Loc("rail-missing-buffers", stock.missing), width - 16, "grey_label")
  end
end

local function grid(parent, name, columns)
  local result = parent.add { type = "table", name = name, column_count = columns }
  result.style.horizontal_spacing, result.style.vertical_spacing, result.style.cell_padding = 0, 0, 0
  return result
end

local function column_label(parent, caption, width, align, tooltip)
  local label = parent.add { type = "label", style = "semibold_label", caption = caption, tooltip = tooltip }
  label.style.width, label.style.horizontal_align, label.style.single_line = width, align, true
  if align ~= "center" then label.style.padding = { 0, 8 } end
  return label
end

local function compact_stock(stock)
  local item = stock.items[1]
  if not item then return stock_note(stock) end
  local caption = Loc.join(History.material_name(item, true), " ", History.material_count(item))
  if #stock.items > 1 then caption = Loc.join(caption, "  +", tostring(#stock.items - 1)) end
  return caption
end

local function stop_label_style(label, palette, width, height, align)
  label.style = palette
  label.style.width, label.style.height, label.style.single_line = width, height, true
  label.style.horizontal_align, label.style.vertical_align = align, "center"
  if align == "left" then label.style.padding = { 0, 8 } end
end

local function paint_stop_row(button, entering)
  local text = button.parent.ssk_rail_stop_text
  local tags = text.tags
  local hovered = entering == true or (entering == nil and tags.hovered == true)
  local dark = hovered or button.toggled
  if tags.dark ~= dark then
    local palette = dark and "black_label" or "label"
    for _, label in ipairs(text.ssk_rail_stop_station.children) do
      stop_label_style(label, palette, tags.station_width, STOP_ROW_CONTENT_HEIGHT / 2, "left")
    end
    for i = 2, 4 do
      stop_label_style(text.children[i], palette, tags.count_width, STOP_ROW_CONTENT_HEIGHT, "center")
    end
  end
  if tags.dark ~= dark or tags.hovered ~= hovered then
    tags.dark, tags.hovered = dark, hovered
    text.tags = tags
  end
end

local function add_stop_entry(parent, unit, width, station_width, count_width)
  local row = parent.add { type = "flow", direction = "vertical" }
  row.style.vertical_spacing = 0
  local button = row.add { type = "button", name = "ssk_rail_stop_button", style = "list_box_item",
    raise_hover_events = true, tags = { ssk_rail = "stop", unit = unit } }
  button.style.width, button.style.height, button.style.margin = width, STOP_ROW_HEIGHT, 0
  -- Use one native row background and let the text pass clicks through to it.
  local text = row.add { type = "flow", name = "ssk_rail_stop_text", direction = "horizontal",
    ignored_by_interaction = true, tags = { station_width = station_width, count_width = count_width } }
  text.style.height, text.style.top_margin, text.style.horizontal_spacing = STOP_ROW_HEIGHT, -STOP_ROW_HEIGHT, 0
  text.style.top_padding, text.style.bottom_padding = STOP_ROW_PADDING, STOP_ROW_PADDING
  local station = text.add { type = "flow", name = "ssk_rail_stop_station", direction = "vertical" }
  station.style.vertical_spacing = 0
  station.add { type = "label", name = "ssk_rail_stop_name" }
  station.add { type = "label", name = "ssk_rail_stop_stock" }
  text.add { type = "label", name = "ssk_rail_stop_scheduled" }
  text.add { type = "label", name = "ssk_rail_stop_headed" }
  text.add { type = "label", name = "ssk_rail_stop_stopped" }
  paint_stop_row(button)
end

local function cell_stop_list(parent, role, stops, units, live, stocks, state, width, height)
  local listed = {}
  for _, unit in ipairs(units) do
    local stop = stops[unit]
    if stop.role == role or stop.role == "both" then
      listed[#listed + 1] = unit
    end
  end
  local rows_height = height - Layout.STRIP_HEIGHT - Layout.ROW_HEIGHT
  local overflow = #listed * STOP_ROW_HEIGHT > rows_height
  local table_width = width - 4 - (overflow and Layout.SCROLL_GUTTER or 0)
  local count_width = math.max(46, math.floor(table_width * 0.16))
  local station_width = table_width - 3 * count_width
  local signature = table.concat(listed, ",")
  local body = parent.ssk_rail_section_body
  local list = body and body.ssk_rail_stop_rows
  local tags = parent.tags
  if not list or tags.row_height ~= STOP_ROW_HEIGHT or tags.height ~= height then
    parent.clear()
    tags = {}
    body = section_body(parent, width, role_names[role])
    body.style.height = height
    local headings = Layout.columns(body, "ssk_rail_stop_headings", width - 4)
    local headers = grid(headings, nil, 4)
    column_label(headers, Loc("rail-stop"), station_width, "left")
    column_label(headers, Loc("rail-scheduled-heading"), count_width, "center", Loc("rail-scheduled-tip"))
    column_label(headers, Loc("rail-headed-heading"), count_width, "center", Loc("rail-headed-tip"))
    column_label(headers, Loc("rail-stopped-heading"), count_width, "center", Loc("rail-stopped-tip"))
    list = body.add { type = "scroll-pane", name = "ssk_rail_stop_rows", style = "naked_scroll_pane",
      direction = "vertical", horizontal_scroll_policy = "never",
      vertical_scroll_policy = overflow and "auto" or "dont-show-but-allow-scrolling" }
    list.style.horizontally_stretchable = true
    list.style.vertically_stretchable, list.style.vertically_squashable = true, true
    list.style.minimal_height = 0
  end
  local rows = list.ssk_rail_stop_entries
  if tags.units ~= signature or (#listed > 0 and not rows) then
    list.clear()
    if #listed == 0 then
      local empty = wrapped_label(list, Loc("rail-no-stops"), width - 24, "grey_label")
      empty.style.padding = { 4, 8 }
    else
      rows = list.add { type = "flow", name = "ssk_rail_stop_entries", direction = "vertical" }
      rows.style.vertical_spacing = 0
      for _, unit in ipairs(listed) do add_stop_entry(rows, unit, table_width, station_width, count_width) end
    end
    list.vertical_scroll_policy = overflow and "auto" or "dont-show-but-allow-scrolling"
    local headings = body.ssk_rail_stop_headings.children[1].children
    for i, heading in ipairs(headings) do
      heading.style.width = i == 1 and station_width or count_width
    end
    tags.units, tags.row_height, tags.height = signature, STOP_ROW_HEIGHT, height
    parent.tags = tags
  end
  if #listed == 0 then return end
  local children = rows.children
  for i, unit in ipairs(listed) do
    local entry, stock = live[unit], stocks[unit]
    local name = stop_name(stops[unit], state.sidx, stock.caption)
    local summary = {stop_name(stops[unit], state.sidx, stock.tooltip)}
    for j = 1, math.min(3, #stock.items) do summary[#summary + 1] = History.material(stock.items[j]) end
    if #stock.items == 0 then summary[#summary + 1] = stock_note(stock) end
    if #stock.items > 3 then summary[#summary + 1] = Loc("rail-more-materials", #stock.items - 3) end
    local row = children[i]
    local button, text = row.ssk_rail_stop_button, row.ssk_rail_stop_text
    local station = text.ssk_rail_stop_station
    station.ssk_rail_stop_name.caption, station.ssk_rail_stop_stock.caption = name, compact_stock(stock)
    text.ssk_rail_stop_scheduled.caption = tostring(entry.scheduled)
    text.ssk_rail_stop_headed.caption = headed_caption(entry)
    text.ssk_rail_stop_stopped.caption = stopped_caption(entry)
    button.tooltip, button.toggled = Loc.join_list(summary, "\n"), state.rail.stop == unit
    paint_stop_row(button)
  end
end

local function overview_column(parent, role, record, units, live, stocks, state, width)
  local column = frame(parent, width)
  title(column, role_names[role])
  if #units == 0 then
    local empty = wrapped_label(column, Loc("rail-no-stops"), width - 16, "grey_label")
    empty.style.padding = { 4, 8 }
  end
  for _, unit in ipairs(units) do
    stop_row(column, unit, record.stops[unit], live[unit], stocks[unit], state, width, record.id)
  end
end

local function all_view(parent, groups, live, stocks, state, width, height)
  local pane = parent.ssk_rail_all
  if not pane or pane.tags.scope ~= state.scope then
    parent.clear()
    pane = scroll(parent, "ssk_rail_all", height)
    pane.tags = {scope = state.scope}
  end
  pane.style.height = height
  pane.clear()
  local cards = pane.add { type = "flow", direction = "vertical" }
  cards.style.vertical_spacing = 12
  local group_width = width - Layout.SCROLL_GUTTER
  local content_width = group_width - 16
  local half = math.floor((content_width - 8) / 2)
  for _, record in ipairs(groups) do
    local group = cards.add { type = "frame", direction = "vertical" }
    group.style.width, group.style.padding = group_width, 8
    local body = group.add { type = "flow", direction = "vertical" }
    body.style.vertical_spacing = 8
    wrapped_label(body, record.name, content_width, "heading_2_label")
    local pair = body.add { type = "flow", direction = "horizontal" }
    pair.style.horizontal_spacing = 8
    local by_role = { import = {}, export = {}, both = {} }
    for _, unit in ipairs(UI.ordered(record.stops)) do
      local units = by_role[record.stops[unit].role]
      units[#units + 1] = unit
    end
    for _, role in ipairs({ "import", "export" }) do
      overview_column(pair, role, record, by_role[role], live, stocks, state, half)
    end
    if #by_role.both > 0 then
      overview_column(body, "both", record, by_role.both, live, stocks, state, content_width)
    end
  end
end

local function stock_row_colour(button, hovered)
  local labels = button.parent.values
  local tags = button.tags
  if hovered ~= nil then tags.hovered = hovered; button.tags = tags end
  local style = (button.toggled or tags.hovered) and "black_label" or "label"
  labels.material.style, labels.amount.style = style, style
  labels.material.style.single_line, labels.material.style.horizontally_squashable = true, true
  labels.material.style.maximal_width = labels.tags.name_width
end

local function update_buffer(pane, stock, choices, selected, unit, width)
  local missing = stock.missing > 0 or stock.count == 0
  if pane.tags.count ~= #choices or pane.tags.note ~= missing then
    pane.clear()
    pane.tags = {count = #choices, note = missing}
    local list = section_flow(pane, "ssk_stock_rows")
    list.style.horizontally_stretchable = true
    for i = 1, #choices do
      local row = section_flow(list, "row" .. i)
      row.style.horizontally_stretchable = true
      local button = row.add {type = "button", name = "ssk_rail_stock_button", style = "list_box_item", raise_hover_events = true}
      button.style.horizontally_stretchable, button.style.height, button.style.margin = true, DETAIL_ROW_HEIGHT, 0
      local values = row.add {type = "flow", name = "values", direction = "horizontal", ignored_by_interaction = true,
        tags = {name_width = math.max(32, width - Layout.SCROLL_GUTTER - 84)}}
      values.style.horizontally_stretchable, values.style.height, values.style.top_margin = true, DETAIL_ROW_HEIGHT, -DETAIL_ROW_HEIGHT
      values.style.padding, values.style.vertical_align = {0, 8}, "center"
      values.add {type = "label", name = "material"}
      values.add {type = "empty-widget"}.style.horizontally_stretchable = true
      values.add {type = "label", name = "amount"}
    end
    if missing or #choices == 0 then wrapped_label(pane, "", width - 16, "grey_label").name = "note" end
  end
  for i, choice in ipairs(choices) do
    local row = pane.ssk_stock_rows["row" .. i]
    local button = row.ssk_rail_stock_button
    local name = History.material_name(choice)
    row.values.material.caption = name
    row.values.amount.caption = stock.count > 0 and History.material_count(choice) or "—"
    if button.tags.key ~= choice.key then
      button.tags = {ssk_rail = "stock", unit = unit, key = choice.key}
    end
    local tip = {name, Loc("rail-select-material")}
    for _, item in ipairs(choice.stacks) do tip[#tip + 1] = History.material(item) end
    button.tooltip, button.toggled = Loc.join_list(tip, "\n"), choice == selected
    stock_row_colour(button)
  end
  if pane.note then
    pane.note.caption = stock.missing > 0 and Loc("rail-missing-buffers", stock.missing) or stock_note(stock)
  end
end

local function update_train_list(list, trains, stopped, selected, empty)
  local ids, items, index = {}, {}, 0
  for i, train in ipairs(trains) do
    ids[i] = train.id
    if selected == train then index = i end
    if stopped == nil then
      items[i] = Loc("rail-visit-train", train.id)
    elseif stopped == train then
      items[i] = Loc("rail-train-stopped", train.id)
    else
      items[i] = Loc("rail-train-headed", train.id)
    end
  end
  if #items == 0 then items[1] = empty end
  local signature = table.concat(ids, ",") .. ":" .. (stopped and stopped.id or "")
  if list.tags.signature ~= signature then
    list.items = items
    list.tags = { ssk_rail_select = "train", ids = ids, signature = signature }
  end
  list.enabled = #ids > 0
  if list.selected_index ~= index then list.selected_index = index end
end

function UI.station_rates(record, stops, stocks, unit, state, scheduled)
  local period = state.period or Sampler.DEFAULT_PERIOD
  local from = math.max(record.since or 0, game.tick - 60 * period, 0)
  local visits = Rail.read_history(stops, from)
  local boundary = Cells.boundary(record)
  local capacity, meta = Flow.boundary_rates(record, "capacity", period, boundary)
  local measured, measured_seconds = Flow.boundary_rates(record, "measured", period, boundary)
  local scoped = setmetatable({stops = stops}, {__index = record})
  local catalog = Intervals.station_materials(scoped, from, nil, capacity, visits, stocks)
  local ports = Intervals.for_stop(catalog, unit)
  local rail = ForceScope.data().cell_rail
  local owner = rail and rail.stops[unit]
  local history = rail and rail.history[unit]
  local since = owner and owner.since
  if not since and history then
    for _, entry in pairs(history.rows or {}) do
      local tick = entry.arrival or entry.tick
      if tick and (not since or tick < since) then since = tick end
    end
  end
  from = math.max(from, since or 0)
  local minutes = since and (game.tick - from) / 3600
  local truncated = history and history.lost_tick and history.lost_tick >= from
  local adjustments = state.other_transport and state.other_transport[record.id] or {}
  local choices, by_key = {}, {}
  for _, side in ipairs(Cells.SIDES) do
    for key in pairs(ports[side]) do
      local choice = by_key[key]
      if not choice then
        local kind, name = key:match("^([^/]+)/(.+)$")
        choice = {key = key, kind = kind, name = name, stacks = {}, count = 0}
        by_key[key], choices[#choices + 1] = choice, choice
      end
      choice[side] = true
    end
  end
  local stock = stocks[unit].items
  for _, stack in ipairs(stock) do
    local choice = by_key[stack.kind .. "/" .. stack.name]
    if choice then
      choice.count = choice.count + stack.count
      choice.stacks[#choice.stacks + 1] = stack
    end
  end
  table.sort(choices, function(a, b) return a.key < b.key end)
  local selection = state.rail
  local choice = selection.stock_unit == unit and by_key[selection.stock_key]
  local side = choice and selection.stock_side
  choice = choice or (stock[1] and by_key[stock[1].kind .. "/" .. stock[1].name]) or choices[1]
  if not choice then
    selection.stock_unit, selection.stock_key, selection.stock_side = unit, nil, nil
    return choices
  end
  if not side or not choice[side] then side = choice.inputs and "inputs" or "outputs" end
  selection.stock_unit, selection.stock_key, selection.stock_side = unit, choice.key, side
  -- Keep the stop's complete cargo catalog for wagon allocation and infer a
  -- payload and handoff only for the material being displayed.
  local selected_ports = {by_stop = ports.by_stop, boundary = boundary, bidirectional = ports.bidirectional,
    [side] = {[choice.key] = true}}
  local lookup = scheduled and function() return scheduled end
  local row = Intervals.rows(scoped, selected_ports, side, capacity, from, visits, truncated, lookup)[1]
  row.side, row.shared = side, ports.partial[side][row.key]
  row.unavailable_tip = IntervalsUI.unavailable_tip(row, meta)
  row.other = adjustments[side .. "/" .. row.key]
  row.rail_rate = Intervals.rail_rate(row.rate, row.other)
  row.required = Intervals.required(row.rail_rate, row.payload)
  row.minutes, row.period, row.measured_seconds = minutes, period, measured_seconds
  row.per_minute = row.moved and minutes and minutes > 0 and row.moved / minutes or nil
  local measured_value = measured and measured[row.key]
  row.measured_fuel = measured_value == false
  if measured and measured_value ~= false and not row.directional_unknown then
    row.measured = math.max(0, (measured_value or 0) * (side == "inputs" and -1 or 1)) * 60
  end
  return choices, choice, row
end

local function update_rates(pane, row, width)
  local usable = math.max(2, width - 16)
  if row then
    if not pane.material then pane.clear(); StationCard.create(pane, usable) end
    StationCard.update(pane, row)
  elseif not pane.empty then
    pane.clear()
    wrapped_label(pane, Loc("rail-rates-empty"), usable, "grey_label").name = "empty"
  end
end

local function stretch_list(section, list, height)
  section.style.vertically_stretchable, section.style.vertically_squashable = height == nil, true
  list.parent.style.vertically_stretchable, list.parent.style.vertically_squashable = true, true
  list.style.vertically_stretchable, list.style.vertically_squashable = true, true
  list.style.minimal_height, list.style.natural_height = height or DETAIL_ROW_HEIGHT, height or DETAIL_ROW_HEIGHT
end

local function details(parent, unit, nearby, stopped, scheduled, selected, stock, choices, choice, rate, width, height)
  local sections = parent.ssk_rail_detail_sections
  if parent.tags.stop ~= unit or parent.ssk_rail_stop_title or not sections or not sections.ssk_rail_rate_section
    or sections.ssk_rail_rate_section.ssk_rail_section_body.ssk_rail_rates.type ~= "flow" then
    parent.clear()
    parent.tags = { stop = unit }
    sections = section_flow(parent, "ssk_rail_detail_sections", SECTION_GAP)
    sections.style.height = height
    local rate_section = section_flow(sections, "ssk_rail_rate_section")
    local rate_body = section_body(rate_section, width, Loc("rail-station-rates"))
    local direction = rate_body.add {type = "switch", name = "direction_picker", switch_state = "left",
      left_label_caption = Loc("rail-import"), right_label_caption = Loc("rail-export"), tags = {ssk_rail_direction = true}}
    direction.style.left_margin = 8
    direction.style.top_margin = 4
    direction.visible = false
    local pane = section_flow(rate_body, "ssk_rail_rates")
    pane.style.horizontally_stretchable = true
    pane.style.padding = {4, 8}
    -- Leave more room for the compact rate card, which stacks its metrics.
    local list_height = math.max(DETAIL_ROW_HEIGHT, math.floor(height / (width < 298 and 6 or 4)) - Layout.STRIP_HEIGHT)
    local buffers = section_flow(sections, "ssk_rail_buffer_section")
    local buffer_body = section_body(buffers, width, Loc("rail-buffer-stock"))
    local stock_list = buffer_body.add {type = "scroll-pane", name = "ssk_rail_stock", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never", vertical_scroll_policy = "auto"}
    stock_list.style.horizontally_stretchable = true
    stretch_list(buffers, stock_list, list_height)
    local local_trains = section_flow(sections, "ssk_rail_local_section")
    local local_body = section_body(local_trains, width, Loc("rail-trains-here"))
    local_body.add { type = "list-box", name = "ssk_rail_local_trains" }.style.horizontally_stretchable = true
    stretch_list(local_trains, local_body.ssk_rail_local_trains, list_height)
    local scheduled_trains = section_flow(sections, "ssk_rail_scheduled_section")
    local scheduled_body = section_body(scheduled_trains, width, Loc("rail-scheduled-trains"), Loc("rail-scheduled-tip"))
    scheduled_body.add { type = "list-box", name = "ssk_rail_scheduled_trains" }.style.horizontally_stretchable = true
    -- Let one section take the remaining space so Factorio cannot round it down across several sections.
    stretch_list(scheduled_trains, scheduled_body.ssk_rail_scheduled_trains)
  end
  local buffer_body = sections.ssk_rail_buffer_section.ssk_rail_section_body
  local buffer_title = buffer_body.ssk_rail_section_title.children[1]
  buffer_title.caption = stock.count > 0 and Loc.join(Loc("rail-buffer-stock"), " (", tostring(stock.count), ")")
    or Loc("rail-buffer-stock")
  buffer_title.tooltip = Loc("rail-buffer-count", stock.count)
  local rate_body = sections.ssk_rail_rate_section.ssk_rail_section_body
  rate_body.direction_picker.visible = choice and choice.inputs and choice.outputs or false
  rate_body.direction_picker.switch_state = rate and rate.side == "outputs" and "right" or "left"
  local pane = rate_body.ssk_rail_rates
  update_rates(pane, rate, width)
  update_buffer(buffer_body.ssk_rail_stock, stock, choices, choice, unit, width)
  local local_trains = sections.ssk_rail_local_section.ssk_rail_section_body.ssk_rail_local_trains
  local scheduled_trains = sections.ssk_rail_scheduled_section.ssk_rail_section_body.ssk_rail_scheduled_trains
  update_train_list(local_trains, nearby, stopped or false, selected, Loc("rail-no-train"))
  update_train_list(scheduled_trains, scheduled, nil, selected, Loc("rail-no-scheduled-trains"))
end

local PREVIEW_ZOOM_MIN, PREVIEW_ZOOM_MAX = 0.05, 2

local function clamp_preview_zoom(zoom)
  return math.max(PREVIEW_ZOOM_MIN, math.min(PREVIEW_ZOOM_MAX, zoom))
end

local function preview(parent, train, has_scheduled, rail, width)
  local train_id = train and train.id or 0
  local tags = parent.tags
  if tags.train == train_id and tags.has_scheduled == has_scheduled then
    local camera = parent.ssk_rail_camera
    if camera and rail.preview_zoom then camera.zoom = clamp_preview_zoom(rail.preview_zoom) end
    return
  end
  parent.clear()
  parent.tags = { train = train_id, has_scheduled = has_scheduled }
  local _, bar = title(parent, train and Loc.join(Loc("rail-preview"), " · ", Loc("rail-visit-train", train_id)) or Loc("rail-preview"))
  if not train then
    local note = has_scheduled and Loc("rail-pick-preview-train") or Loc("rail-no-train")
    wrapped_label(parent, note, width - 18, "grey_label").style.padding = { 4, 8 }
    return
  end
  local carriages = train.carriages
  local anchor = carriages[math.ceil(#carriages / 2)]
  if not anchor or not anchor.valid then return end
  local default_zoom = math.max(0.12, math.min(0.8, (width - 20) / (#carriages * 7 * 32 + 64)))
  local zoom = clamp_preview_zoom(rail.preview_zoom or default_zoom)
  bar.add { type = "empty-widget" }.style.horizontally_stretchable = true
  bar.add { type = "label", caption = Loc("machine-status-zoom") }
  local slider = bar.add { type = "slider", name = "ssk_rail_preview_zoom", minimum_value = PREVIEW_ZOOM_MIN,
    maximum_value = PREVIEW_ZOOM_MAX, value = zoom, value_step = 0.05, tags = { ssk_ui = "rail_preview_zoom" } }
  slider.style.width = math.max(60, math.min(120, width - 310))
  slider.style.left_margin, slider.style.right_margin = 6, 6
  bar.add { type = "sprite-button", name = "ssk_rail_jump_button", style = "tool_button",
    sprite = "utility/map", tooltip = Loc("rail-jump-train"),
    tags = { ssk_ui = "rail_train_jump", train_id = train_id } }
  local camera = parent.add { type = "camera", name = "ssk_rail_camera", surface_index = anchor.surface.index,
    position = anchor.position, zoom = zoom }
  camera.entity = anchor
  camera.style.width = width - 4
  camera.style.minimal_height, camera.style.natural_height = 90, 90
  camera.style.vertically_stretchable = true
end

local function render_history(player, parent, stops, state, width, height, record, only_auto)
  local period = state.period or Sampler.DEFAULT_PERIOD
  local units = UI.ordered(stops)
  if not record or not next(stops) then
    History.render(player, parent, stops, units, state.rail, period, width, height)
    return
  end

  -- Keep mixed-supply edits in place while the live visit log refreshes.
  local divider_size = 8
  local rail_width = math.max(320, math.floor(width / 3))
  local separator_width = divider_size + 2 * Layout.GAP
  local history_width = math.max(600, width - rail_width - separator_width)
  local total_width = history_width + separator_width + rail_width
  local scrolls = total_width > width
  local row_height = scrolls and height - Layout.SCROLL_GUTTER or height
  local viewport = parent.ssk_history_scroll or parent
  local panels = viewport.ssk_history_panels
  if not panels or panels.tags.cell ~= record.id or panels.tags.width ~= width or panels.tags.height ~= height then
    parent.clear()
    viewport = parent
    if scrolls then
      viewport = parent.add {type = "scroll-pane", name = "ssk_history_scroll", style = "naked_scroll_pane",
        horizontal_scroll_policy = "always", vertical_scroll_policy = "never"}
      viewport.style.width, viewport.style.height = width, height
    end
    panels = viewport.add {type = "flow", name = "ssk_history_panels", direction = "horizontal"}
    panels.style.width, panels.style.height = total_width, row_height
    panels.style.horizontal_spacing = Layout.GAP
    panels.tags = {cell = record.id, width = width, height = height}
    local visits = panels.add {type = "flow", name = "ssk_visit_history", direction = "vertical"}
    visits.style.width, visits.style.height = history_width, row_height
    local divider = panels.add {type = "line", name = "ssk_train_divider", direction = "vertical"}
    divider.style.width, divider.style.height = divider_size, row_height
    local rates = panels.add {type = "flow", name = "ssk_cell_rail_rates", direction = "vertical"}
    rates.style.width, rates.style.height = rail_width, row_height
    rates.tags = {width = rail_width}
    only_auto = false
  end
  local visits, rates = panels.ssk_visit_history, panels.ssk_cell_rail_rates
  History.render(player, visits, stops, units, state.rail, period, history_width, row_height)
  -- The Train stops tab includes the selected cell's linked descendant stops.
  local scoped = setmetatable({stops = stops}, {__index = record})
  IntervalsUI.render(rates, scoped, state, only_auto)
end

function UI.render(player, parent, stops, groups, state, width, height, record, only_auto)
  local rail = state.rail
  if state.view == "train_history" then
    render_history(player, parent, stops, state, width, height, record, only_auto)
    return
  end
  local units = state.selected and UI.ordered(stops)
  if units and not stops[rail.stop] then rail.stop, rail.train = units[1], nil end
  local live, stocks = Rail.traffic(stops, state.sidx, ForceScope.view(player), units and rail.stop), {}
  local names = History.stop_captions(stops)
  for unit, stop in pairs(stops) do
    local items, count, missing = Rail.stock(stop, state.sidx)
    stocks[unit] = { items = items, count = count, missing = missing, caption = Rail.name(stop), tooltip = names[unit] }
  end
  if not units then
    all_view(parent, groups, live, stocks, state, width, height)
    return
  end
  local columns_width = width - 2 * SECTION_GAP
  local quarter = math.floor(columns_width / 4)
  local rest = columns_width - 2 * quarter
  local row = parent.ssk_rail_stop_view
  local tags = row and row.tags or {}
  local detail_column = row and row.ssk_rail_details
  if tags.cell ~= state.selected or tags.width ~= width or tags.height ~= height
    or not detail_column or detail_column.type ~= "flow" then
    parent.clear()
    row = parent.add { type = "flow", name = "ssk_rail_stop_view", direction = "horizontal",
      tags = { cell = state.selected, width = width, height = height } }
    row.style.horizontal_spacing = SECTION_GAP
    local left = section_flow(row, "ssk_rail_roles", SECTION_GAP)
    section_flow(left, "ssk_rail_imports")
    section_flow(left, "ssk_rail_exports")
    section_flow(row, "ssk_rail_details")
    local box = frame(row, rest)
    box.name = "ssk_rail_preview"
  end
  row.ssk_rail_preview.style.height = height
  local top = math.floor((height - SECTION_GAP) / 2)
  cell_stop_list(row.ssk_rail_roles.ssk_rail_imports, "import", stops, units, live, stocks, state, quarter, top)
  cell_stop_list(row.ssk_rail_roles.ssk_rail_exports, "export", stops, units, live, stocks, state, quarter, height - top - SECTION_GAP)
  local unit = rail.stop
  local entry, stock = live[unit], stocks[unit]
  local nearby = {}
  if entry.stopped then nearby[1] = entry.stopped end
  for _, train in ipairs(entry.headed) do nearby[#nearby + 1] = train end
  local scheduled = entry.scheduled_trains or {}
  local selected
  if rail.train then
    for _, train in ipairs(nearby) do if train.id == rail.train then selected = train; break end end
    if not selected then
      for _, train in ipairs(scheduled) do if train.id == rail.train then selected = train; break end end
    end
    if not selected then rail.train = nil end
  end
  selected = selected or nearby[1]
  local choices, choice, rate = UI.station_rates(record, stops, stocks, unit, state, scheduled)
  details(row.ssk_rail_details, unit, nearby, entry.stopped, scheduled, selected, stock, choices, choice, rate, quarter, height)
  preview(row.ssk_rail_preview, selected, #scheduled > 0, rail, rest)
end

function UI.on_click(tags, state)
  local force_data = ForceScope.data()
  if not tags.ssk_rail then return false end
  local rail = state.rail
  if tags.ssk_rail == "jump" then
    local records = force_data.production_cells and force_data.production_cells.records or {}
    local record, reverse, seen = records[tags.cell], {}, {}
    local parent = record and record.parent_id
    while parent and records[parent] and not seen[parent] do
      seen[parent] = true
      reverse[#reverse + 1] = parent
      parent = records[parent].parent_id
    end
    state.path = {}
    for i = #reverse, 1, -1 do state.path[#state.path + 1] = reverse[i] end
    state.scope = state.path[#state.path]
    state.view, state.selected, rail.stop, rail.train = "train_stops", tags.cell, tags.unit, nil
  elseif tags.ssk_rail == "stock" and state.view == "train_stops" and rail.stop == tags.unit then
    rail.stock_unit, rail.stock_key = tags.unit, tags.key
  elseif tags.ssk_rail == "stop" then
    if rail.stop ~= tags.unit then rail.stop, rail.train = tags.unit, nil end
  else
    return History.on_click(tags, rail)
  end
  return true
end

function UI.on_selection(el, state)
  local kind, ids = el.tags.ssk_rail_select, el.tags.ids
  if kind == "train" then state.rail.train = ids[el.selected_index]; return true end
  if kind == "history" then
    state.rail.filter = ids[el.selected_index]
    History.reset(state.rail)
    return true
  end
  return false
end

function UI.on_hover(element, entering)
  if not element or not element.valid then return false end
  if element.name == "ssk_rail_stock_button" then stock_row_colour(element, entering); return true end
  if element.name ~= "ssk_rail_stop_button" then return false end
  paint_stop_row(element, entering)
  return true
end

function UI.on_switch(el, state)
  if state.view == "train_stops" and el.tags.ssk_rail_direction then
    state.rail.stock_side = el.switch_state == "right" and "outputs" or "inputs"
    return true
  end
  return state.view == "train_history" and History.on_switch(el, state.rail)
end

UI.reset_history = History.reset

return UI
