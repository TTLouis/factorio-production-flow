local Loc = require("scripts.locale")
-- Balance presentation only. The Sankey renderers continue to use view.lua.
local Balance = require("scripts.balance")
local Electricity = require("scripts.electricity")
local PowerFlow = require("scripts.cell_power_flow")
local ElectricityBalance = require("scripts.electricity_balance")
local ForceScope = require("scripts.force_scope")
local Graph = require("scripts.graph")
local Groups = require("scripts.groups")
local Watch = require("scripts.watch")

local BU = {}
BU.FILTERS = { "problems", "all", "shortages", "surpluses", "capacity" }
BU.SORTS = { "priority", "groups", "deficit", "empty" }
BU.CELL_FILTERS = { "all", "deficit", "surpluses", "ok", "starved", "overbuilt", "limited" }
BU.CELL_SORTS = { "priority", "groups", "deficit" }
BU.ENTRY_FILTERS = { "all", "starved", "overbuilt", "limited" }
BU.ENTRY_SORTS = { "cell_name", "groups", "output" }
local FILTER_NAMES = { Loc("balance-problems-only"), Loc("balance-everything"), Loc("balance-supply-activity"), Loc("balance-surpluses"), Loc("balance-spare-capacity") }
local SORT_NAMES = { Loc("balance-priority"), Loc("balance-item-groups"), Loc("balance-biggest-deficit"), Loc("balance-soonest-empty") }
local CELL_FILTER_NAMES = { FILTER_NAMES[2], Loc("balance-deficit"), FILTER_NAMES[4], Loc("balance-balanced-rates"),
  Loc("balance-low-activity"), Loc("balance-spare-capacity"), Loc("balance-possible-supply-limit") }
local CELL_ACTIVITY_STATUS_HELP = {
  limited = Loc("balance-cell-supply-limit-help"),
  overbuilt = Loc("balance-cell-spare-capacity-help"),
  starved = Loc("balance-cell-low-activity-help"),
}
local CELL_SORT_NAMES = { SORT_NAMES[1], SORT_NAMES[2], SORT_NAMES[3] }
local ENTRY_FILTER_NAMES = { CELL_FILTER_NAMES[1], CELL_FILTER_NAMES[5], CELL_FILTER_NAMES[6], CELL_FILTER_NAMES[7] }
local ENTRY_SORT_NAMES = { Loc("cells-name"), SORT_NAMES[2], Loc("balance-cell-entry-largest-output") }
local SHORTAGE = { deficit = true, limited = true, starved = true }
local LIMIT = 200
local CELL_RATES = {
  measured = {
    key = "cell_measured",
    title = Loc("balance-cell-recorded"),
    ports_title = Loc("balance-cell-recorded-boundaries"),
    summary = Loc("cells-mode-measured"),
    help = Loc("balance-cell-machines-only-help"),
    produced = Loc("balance-cell-recorded-produced-help"),
    consumed = Loc("balance-cell-recorded-consumed-help"),
    statuses = {
      deficit = Loc("balance-cell-recorded-deficit-help"),
      ok = Loc("balance-cell-recorded-balanced-help"),
      surplus = Loc("balance-cell-recorded-surplus-help"),
    },
    empty = Loc("balance-cell-no-recorded-rates"),
    ports_empty = Loc("balance-cell-no-recorded-ports"),
    entries_title = Loc("balance-cell-entries-measured"),
    output = Loc("balance-cell-entry-recorded-output-help"),
  },
  full_speed = {
    key = "cell_capacity",
    title = Loc("balance-cell-capacity"),
    ports_title = Loc("balance-cell-boundaries"),
    summary = Loc("cells-mode-capacity"),
    help = Loc("balance-cell-capacity-help"),
    produced = Loc("balance-cell-produced-help"),
    consumed = Loc("balance-cell-consumed-help"),
    statuses = {
      deficit = Loc("balance-cell-deficit-help"),
      ok = Loc("balance-cell-balanced-help"),
      surplus = Loc("balance-cell-surplus-help"),
    },
    empty = Loc("balance-cell-no-capacity"),
    ports_empty = Loc("balance-cell-no-ports"),
    entries_title = Loc("balance-cell-entries-capacity"),
    output = Loc("balance-cell-entry-capacity-output-help"),
  },
}
local CELL_ACTIVITY_HELP = Loc("balance-cell-activity-help")
local CELL_STOCK_HELP = Loc("balance-cell-linked-stock-help")
local ENTRY_HELP = Loc("balance-cell-entries-help")
local INPUT_ACTIVITY_HELP = Loc("balance-cell-entry-input-activity-help")
-- The Balance column is one deep panel, bal_width + 24 wide, laid out like the
-- chart panels: a toolbar strip across the top (12 px at the sides, 8 px above
-- and below, a 40 px row), then the summary, then the column heading and rows
-- in their own bordered box inset 12 px (bal_width wide), as in Transfers.
-- A list that scrolls keeps a 12 px scrollbar lane with an 8 px gutter before
-- it. A list that clearly fits gives both to the item column, so its rows meet
-- the box's right edge as they meet its left one. Headers and rows share widths.
local SCROLLBAR = 12
local PAD_X, PAD_Y, ROW_H, GAP = 12, 8, 40, 8
local LIST_GUTTER = 8
local ELECTRICITY_BADGE = "[img=tooltip-category-electricity] "
local DEFICIT_COLOR, SURPLUS_COLOR = "1,0.45,0.4", "0.5,0.9,0.5"

local function preference(us, field, ids)
  local value = us[field]
  for i, id in ipairs(ids) do if id == value then return i end end
  if value ~= nil then us[field] = ids[1] end
  return 1
end

local function list_preferences(us, cell_capacity, cell_entries)
  local prefix = cell_entries and "bal_entries_" or cell_capacity and "bal_cell_" or "bal_"
  local filters = cell_entries and BU.ENTRY_FILTERS or cell_capacity and BU.CELL_FILTERS or BU.FILTERS
  local sorts = cell_entries and BU.ENTRY_SORTS or cell_capacity and BU.CELL_SORTS or BU.SORTS
  local filter_names = cell_entries and ENTRY_FILTER_NAMES or cell_capacity and CELL_FILTER_NAMES or FILTER_NAMES
  local sort_names = cell_entries and ENTRY_SORT_NAMES or cell_capacity and CELL_SORT_NAMES or SORT_NAMES
  local fi = preference(us, prefix .. "filter", filters)
  local si = preference(us, prefix .. "sort", sorts)
  local filter, order = filters[fi], sorts[si]
  if not cell_entries then
    local third_name, third_order
    if filter == "surpluses" then
      third_name, third_order = Loc("balance-largest-surplus"), "surplus"
    elseif (cell_capacity and filter == "ok") or (not cell_capacity and filter == "capacity") then
      third_name, third_order = Loc("balance-most-made"), "made"
    end
    if third_name then
      sort_names = { sort_names[1], sort_names[2], third_name, sort_names[4] }
      if si == 3 then order = third_order end
    end
  end
  return { prefix = prefix, filter = filter, order = order, fi = fi, si = si,
    filter_names = filter_names, sort_names = sort_names, group_id = us[prefix .. "group"],
    limit = us[prefix .. "limit"] or LIMIT }
end

local function list_width(width, lane)
  lane = lane or SCROLLBAR
  return (width or 900) - lane - (lane > 0 and LIST_GUTTER or 0)
end
-- Conservative heights at 100% scale: group headings and one-line rows.
-- Two- and three-line rows (Details, narrow columns) use generous estimates.
local SECTION_H, ROW_EST, NOTE_H = 36, 35, 28
-- Everything above the rows: the tallest toolbar strip, summary, column header
-- and the margins between them, plus the list box's 12 px bottom margin.
local function list_space(height, details, cell_capacity)
  return (height or 600) - (2 * PAD_Y + ROW_H + GAP + 28) - (details and 52 or 32) - 100 - PAD_X
    - (cell_capacity and 58 or 0)
end
local function rows_height(display, nfav, empty, details, width, note)
  local row_h = (width or 900) < 550 and 68 or ((details or (width or 900) < 680) and 52 or ROW_EST)
  local h, last = 0, nil
  for i, d in ipairs(display) do
    if i == 1 or d.section ~= last then
      if i > 1 then h = h + GAP end
      if d.section ~= "all" or nfav > 0 or #empty > 0 then h = h + SECTION_H end
      last = d.section
    end
    h = h + row_h
  end
  h = h + #empty * (GAP + SECTION_H + NOTE_H)
  if note then h = h + GAP + NOTE_H end
  return h
end

-- Favourites stay at the top of the list whatever the filters; saved per player.
function BU.favourites(us)
  us.bal_favs = us.bal_favs or {}
  us.bal_favs.items = us.bal_favs.items or {}
  us.bal_favs.groups = us.bal_favs.groups or {}
  return us.bal_favs
end

local function text(parent, caption, tooltip, style)
  return parent.add { type = "label", caption = caption, tooltip = tooltip, style = style }
end

local function fmt(x)
  local a = math.abs(x)
  if a >= 1000000 then return Loc("balance-m", string.format("%.2f", x / 1000000)) end
  if a >= 10000 then return Loc("balance-k", string.format("%.1f", x / 1000)) end
  if a >= 100 then return string.format("%.0f", x) end
  if a >= 10 then return string.format("%.1f", x) end
  if a >= 1 then return string.format("%.2f", x) end
  if a > 0 and a < 0.001 then return "<0.001" end
  return string.format("%.3f", x)
end

local function linked_quantity(amount, items)
  if amount == nil then return "—" end
  if items and amount < 10000 and amount == math.floor(amount) then return string.format("%.0f", amount) end
  return fmt(amount)
end

local function linked_amounts(row)
  if row.key == PowerFlow.electricity then
    return Electricity.joules(row.stock), row.stock_max and Electricity.joules(row.stock_max)
  end
  local items = row.key:sub(1, 5) == "item/"
  local max = row.stock_max ~= nil and linked_quantity(row.stock_max, items) or nil
  return linked_quantity(row.stock, items), max
end

local function measured_stock(row)
  local amount = row.stock
  if amount == nil then return "—" end
  if row.key:sub(1, 6) == "fluid/" and amount < 10000 then
    if amount == math.floor(amount) then return string.format("%.0f", amount) end
    if amount >= 1 then return string.format("%.2f", amount) end
  end
  return fmt(amount)
end

local function signed_value(x, value)
  local color = x < 0 and DEFICIT_COLOR or SURPLUS_COLOR
  return Loc("balance-formatted", color, Loc.join(x < 0 and "−" or "+", value))
end

local function signed(x, percent)
  local magnitude = math.abs(x)
  local value = percent and string.format("%.0f%%", magnitude * 100) or fmt(magnitude)
  if x == 0 or (percent and value == "0%") then return percent and "0%" or "0" end
  return signed_value(x, value)
end

local function time(sec)
  if not sec then return "—" end
  if sec >= 3600 then return Loc("balance-h", string.format("%.1f", sec / 3600)) end
  if sec >= 60 then return Loc("balance-min", string.format("%.0f", sec / 60)) end
  return Loc("balance-s", string.format("%.0f", sec))
end

local function pct(x) return x and string.format("%.0f%%", x * 100) or "—" end

local function item_name(key)
  local port = PowerFlow.port(key)
  if port then return Loc.join("[img=" .. port.sprite .. "] ", port.localised_name) end
  local kind, name = string.match(key, "^(%a+)/(.+)$")
  local proto = kind == "item" and prototypes.item[name] or kind == "fluid" and prototypes.fluid[name]
  return { "", Graph.rt(key), " ", proto and proto.localised_name or name or key }
end

local function group_name(g)
  if g.id == "production-flow-electricity" then return g.localised_name end
  return { "", g.super_localised_name and { "?", g.super_localised_name, g.super_name } or g.super_name,
    " › ", g.localised_name and { "?", g.localised_name, g.name } or g.name }
end

local function item_tooltip(key, group, warning)
  local tooltip = { "", item_name(key), "\n", group_name(group), "\n", key, Loc("balance-click-to-inspect-this-material") }
  if warning then return { "", tooltip, "\n\n", warning } end
  return tooltip
end

function BU.matches(r, filter)
  if filter == "all" then return true end
  if r.grid and filter == "problems" then return r.status == "deficit" end
  if filter == "deficit" or filter == "ok" then return r.status == filter end
  if filter == "shortages" then return SHORTAGE[r.status] == true end
  if filter == "surpluses" then return r.status == "surplus" end
  if filter == "capacity" then return r.status == "overbuilt" end
  if CELL_ACTIVITY_STATUS_HELP[filter] then return r.activity_status == filter end
  return r.status ~= "ok" and r.status ~= "source" and r.status ~= "stored"
end

-- A single column definition controls both headers and cells, including all
-- group sections. Details stack beneath the matching rate, never add columns.
local COLUMNS = {
  { id = "focus", name = "", width = 24 },
  { id = "item", name = Loc("balance-item-fluid"), width = 220 },
  { id = "status", name = Loc("balance-status"), width = 145 },
  { id = "prod", name = Loc("balance-produced"), width = 80, numeric = true,
    help = Loc("balance-measured-production-per-second-on-the-selected") },
  { id = "cons", name = Loc("balance-consumed"), width = 80, numeric = true,
    help = Loc("balance-measured-consumption-per-second-on-the-selected") },
  { id = "net", name = Loc("balance-net-s"), width = 80, numeric = true,
    help = Loc("balance-production-minus-consumption-per-second-positive-surplus") },
  { id = "pu", name = Loc("balance-producers"), width = 90, numeric = true, detail = true,
    help = Loc("balance-estimated-producer-utilisation-measured-crafts-current-crafting") },
  { id = "cu", name = Loc("balance-consumers"), width = 90, numeric = true, detail = true,
    help = Loc("balance-estimated-consumer-utilisation-measured-crafts-current-crafting") },
  { id = "stock", name = Loc("balance-stock"), width = 85, numeric = true,
    help = Loc("balance-physical-contents-of-ordinary-and-logistic-chests") },
  { id = "eta", name = Loc("balance-empty-in"), width = 90, numeric = true,
    help = Loc("balance-estimated-time-until-chest-stock-is-empty") },
  { id = "netp", name = Loc("balance-net"), width = 70, numeric = true, detail = true,
    help = Loc("balance-net-rate-divided-by-the-larger-of") },
  { id = "trend", name = Loc("balance-stock-min"), width = 90, numeric = true, detail = true,
    help = Loc("balance-recent-change-in-chest-stock-per-minute") },
}

local ELECTRICITY_GROUP = { id = "production-flow-electricity", super = "", super_order = math.huge,
  order = 0, localised_name = Loc("elec-bal-electricity") }

function BU.grid_preferences(us, create)
  local force = ForceScope.force()
  local key = tostring(force.index) .. ":" .. tostring(us.sidx)
  local preferences = us.bal_grid_preferences
  if create then
    preferences = preferences or {}
    us.bal_grid_preferences = preferences
    preferences[key] = preferences[key] or { favourites = {} }
  end
  return preferences and preferences[key]
end

function BU.clear_grid_selection(us)
  local preferences = BU.grid_preferences(us)
  if preferences then preferences.selected = nil end
  us.bal_electricity_selected = nil
end

local function grid_values(r)
  local status, help
  local neutral = Balance.STATUS.source.color
  if r.shared then
    status, help = Loc("balance-formatted", neutral, Loc("elec-bal-shared")), Loc("elec-bal-shared-detail")
  elseif r.requested_w == nil then
    status = Loc("balance-formatted", neutral, Loc("elec-bal-unavailable"))
  elseif r.satisfaction == nil then
    status = Loc("balance-formatted", neutral, Loc("elec-bal-idle"))
  elseif r.status == "deficit" then
    local deficit = (1 - r.satisfaction) * 100
    status = Loc("balance-formatted", Balance.STATUS.deficit.color,
      Loc("elec-bal-deficit", deficit < 1 and "<1%" or string.format("%.0f%%", deficit)))
  else
    status = Loc("balance-formatted", Balance.STATUS.ok.color, Loc("elec-bal-satisfied", "100%"))
  end
  local generated, requested = Electricity.watts(r.generated_w), Electricity.watts(r.requested_w)
  local stored = Electricity.joules(r.stored_j)
  local tips = {}
  if r.requested_w ~= nil then
    help = Loc.join(status, "\n", Loc("elec-bal-satisfaction",
      r.satisfaction and string.format("%.0f%%", r.satisfaction * 100) or Loc("elec-bal-idle")),
      "\n", Loc("elec-bal-tertiary", Electricity.watts(r.tertiary_in_w), Electricity.watts(r.tertiary_out_w)))
    tips.prod = Loc("elec-bal-generation", generated)
    tips.cons = Loc("elec-bal-request-help", Electricity.watts(r.delivered_w), requested)
    tips.net = Loc("elec-bal-net-help")
    tips.stock = Loc("elec-bal-stock-help", stored, Electricity.joules(r.storage_capacity_j))
  end
  tips.status = help or status
  tips.item = Loc.join(r.caption, "\n", tips.status, "\n", Loc("elec-bal-tick"))
  if tips.cons then
    tips.item = Loc.join(tips.item, "\n", tips.prod, "\n", tips.cons, "\n", tips.stock)
  end
  local net = r.net_w
  return { item = Loc.join(ELECTRICITY_BADGE, r.row_caption), status = status, prod = generated, cons = requested,
    net = net and net ~= 0 and signed_value(net, Electricity.watts(math.abs(net))) or Electricity.watts(net),
    stock = stored, eta = "—", netp = "—", pu = "—", cu = "—", trend = "—", grid = true, tips = tips }
end

function BU.toggle_grid_favourite(us, anchor)
  local _, _, by_anchor = ElectricityBalance.networks(game.surfaces[us.sidx], ForceScope.force())
  local row = by_anchor[anchor]
  if not row then return end
  local preferences = BU.grid_preferences(us, true)
  local kept, starred = {}, false
  for _, favourite in ipairs(preferences.favourites) do
    if by_anchor[favourite] == row then
      starred = true
    else
      kept[#kept + 1] = favourite
    end
  end
  if not starred then kept[#kept + 1] = anchor end
  preferences.favourites = kept
end

local function read_grids(us)
  local force = ForceScope.force()
  local grids, _, by_anchor = ElectricityBalance.networks(game.surfaces[us.sidx], force)
  local preferences = BU.grid_preferences(us)
  local favourite_rows = {}
  for _, anchor in ipairs(preferences and preferences.favourites or {}) do
    local row = by_anchor[anchor]
    if row then favourite_rows[row] = true end
  end
  local selected = preferences and by_anchor[preferences.selected]
  local signature = {}
  for i, row in ipairs(grids) do
    row.key = "electricity/" .. row.id
    row.grid = true
    row.force = force.index
    row.surface = us.sidx
    row.status = row.satisfaction and row.satisfaction < 1 - 1e-9 and "deficit"
      or row.satisfaction and "ok" or row.requested_w == 0 and "source" or "stored"
    row.prod, row.cons = row.generated_w, row.requested_w
    if row.cons ~= nil then
      local net = row.prod - row.cons
      row.net_w = math.abs(net) <= 1e-12 * math.max(1, row.prod, row.cons) and 0 or net
    end
    row.net = row.net_w or 0
    row.netp = row.status == "deficit" and row.satisfaction - 1 or 0
    row.favourite = favourite_rows[row] ~= nil
    signature[i] = row.key .. ":" .. row.status .. ":" .. tostring(row.favourite)
  end
  table.sort(signature)
  return grids, selected, table.concat(signature, "|")
end

local function power_tips(key)
  if not PowerFlow.port(key) then return end
  local rates = Loc("elec-bal-cell-watts")
  local stock = Loc(key == PowerFlow.electricity and "elec-bal-cell-joules" or "elec-bal-heat-no-storage")
  return { prod = rates, cons = rates, net = rates, stock = stock }
end

local function values(r, cell_capacity)
  if r.grid then return grid_values(r) end
  local st = Balance.STATUS[r.status]
  local status = r.inactive and Loc("balance-inactive") or Loc("balance-formatted", st.color, st.label)
  local activity = r.activity_status and Balance.STATUS[r.activity_status]
  local stock = not cell_capacity and measured_stock(r)
  local linked_stock, linked_stock_max
  if cell_capacity then
    linked_stock, linked_stock_max = linked_amounts(r)
  end
  local watts = PowerFlow.port(r.key)
  local rate = watts and Electricity.watts or fmt
  local net = watts and (r.net == 0 and rate(0) or signed_value(r.net, rate(math.abs(r.net)))) or signed(r.net)
  return {
    tips = power_tips(r.key), stock_name = watts and Loc("balance-stock") or nil,
    item = item_name(r.key), status = status,
    activity = activity and Loc("balance-formatted", activity.color, activity.label),
    prod = rate(r.prod), cons = rate(r.cons), net = net,
    stock = stock, eta = r.eta and Loc.join("≈ ", time(r.eta)) or "—",
    linked_stock = linked_stock, linked_stock_max = linked_stock_max,
    netp = signed(r.netp, true), pu = pct(r.pu), cu = pct(r.cu),
    trend = r.trend and signed(r.trend) or "—",
  }
end

local function entry_stock(row, amount)
  if row.stock == nil or not row.stock_max or row.stock_max <= 0 then return amount end
  local fill = row.stock / row.stock_max
  if fill > 0 and fill < 0.01 then return "<1%" end
  if fill > 0.99 and fill < 1 then return ">99%" end
  return pct(fill)
end

local function entry_values(row)
  local linked_stock, linked_stock_max = linked_amounts(row)
  if row.stock_max and row.stock_max <= 0 then linked_stock_max = nil end
  local activity = row.activity_status and Balance.STATUS[row.activity_status]
  local rate = PowerFlow.port(row.key) and Electricity.watts or fmt
  return { tips = power_tips(row.key), stock_name = PowerFlow.port(row.key) and Loc("balance-stock") or nil,
    item = Loc.join(item_name(row.key), " #", tostring(row.cell_id)),
    activity = activity and Loc("balance-formatted", activity.color, activity.label) or "",
    prod = row.prod == nil and "—" or rate(row.prod), pu = pct(row.pu), cu = pct(row.cu),
    linked_stock = linked_stock, linked_stock_max = linked_stock_max, entry_stock = entry_stock(row, linked_stock) }
end

function BU.hover_details(prod, cons, units, row)
  local net = prod - cons
  local lines = {
    Loc("sankey-produced-consumed", fmt(prod), units, fmt(cons), units),
    Loc.join(Loc("balance-net-s"), "  ", signed(net)),
  }
  if row then
    local v = values(row)
    lines[2] = Loc.join(lines[2], " (", v.netp, ") · ", v.status)
    if row.pu or row.cu then
      lines[#lines + 1] = Loc.join(Loc("balance-producers"), "  ", v.pu, " · ", Loc("balance-consumers"), "  ", v.cu)
    end
    if row.key:sub(1, 5) == "item/" then
      lines[#lines + 1] = Loc.join(Loc("balance-stock"), "  ", v.stock, " · ", Loc("balance-empty-in"), "  ", v.eta)
      if row.trend then lines[#lines + 1] = Loc.join(Loc("balance-stock-min"), "  ", v.trend) end
    end
  end
  return Loc.join_list(lines, "\n")
end

function BU.card_totals(parent, prod, cons, row)
  local table_element = parent.add{type = "table", column_count = 3, style = "ssk_striped_rows"}
  table_element.style.horizontally_stretchable = true
  table_element.style.horizontal_spacing = 8
  table_element.style.vertical_spacing = 0
  table_element.style.top_cell_padding, table_element.style.bottom_cell_padding = 2, 2
  local function add(caption, value, detail, help)
    local label = table_element.add{type = "label", caption = caption}
    label.style.horizontally_stretchable = true
    for _, text in ipairs({value, detail or ""}) do
      local number = table_element.add{type = "label", caption = text, tooltip = help}
      number.style.minimal_width, number.style.horizontal_align = 64, "right"
    end
  end
  local v = row and values(row)
  local reference = math.max(prod, cons)
  add(Loc("balance-made-s"), fmt(prod), row and row.pu and Loc("rate-card-utilisation", v.pu),
    Loc("balance-estimated-producer-utilisation-measured-crafts-current-crafting"))
  add(Loc("balance-used-s"), fmt(cons), row and row.cu and Loc("rate-card-utilisation", v.cu),
    Loc("balance-estimated-consumer-utilisation-measured-crafts-current-crafting"))
  add(Loc("balance-net-s"), signed(prod - cons), signed(reference > 0 and (prod - cons) / reference or 0, true),
    Loc("balance-net-rate-divided-by-the-larger-of"))
  if v then
    if row.key:sub(1, 5) == "item/" then
      add(Loc("balance-stock"), v.stock)
      if row.trend then add(Loc("balance-stock-min"), v.trend) end
      if row.eta then add(Loc("balance-empty-in"), v.eta) end
    end
    parent.add{type = "label", caption = v.status}
  end
end

BU.format_rate = fmt

local function columns(details, width, lane, cell_rates, has_power)
  local out = {}
  local cell_capacity = cell_rates ~= nil
  width = width or 900
  local compact = { focus=52, status=146, prod=60, cons=60, net=62, pu=74, cu=74, stock=65, eta=66 }
  local watt_widths = width < 550 and {prod = 58, cons = 58, net = 64}
    or has_power and {prod = 68, cons = 68, net = 72} or {}
  local detail = { prod="pu", cons="cu", net="netp", stock="trend" }
  local subhead = { prod=Loc("balance-util"), cons=Loc("balance-util"), net=Loc("balance-net"), stock=Loc("balance-min-2") }
  local stacked_status = width < (cell_capacity and 830 or 680)
  local stacked_stock = width < 550
  local stacked_activity = cell_capacity and width < 700
  local total = 0
  for _, col in ipairs(COLUMNS) do
    local activity_column = cell_capacity and not stacked_activity and (col.id == "pu" or col.id == "cu")
    if (activity_column or not col.detail)
      and not (col.id == "status" and stacked_status)
      and not (col.id == "stock" and stacked_stock)
      and not (col.id == "eta" and (cell_capacity or stacked_stock)) then
      local copy = {}
      for k,v in pairs(col) do copy[k]=v end
      copy.width = compact[col.id] or 0
      if width<550 and col.numeric then copy.width=52 end
      copy.width = watt_widths[col.id] or copy.width
      if col.id=="prod" then copy.name=Loc("balance-made-s") end
      if col.id=="cons" then copy.name=Loc("balance-used-s") end
      if cell_capacity then
        if has_power then
          if col.id == "prod" then copy.name = Loc("elec-bal-cell-made") end
          if col.id == "cons" then copy.name = Loc("elec-bal-cell-used") end
          if col.id == "net" then copy.name = Loc("elec-bal-cell-net") end
        end
        if col.id == "focus" and width < 400 then
          copy.width, copy.stack_actions = 24, true
        end
        if col.id == "prod" then copy.help = cell_rates.produced end
        if col.id == "cons" then copy.help = cell_rates.consumed end
        if col.id == "stock" then
          copy.name, copy.width, copy.help = Loc("balance-cell-linked-stock"), 88, CELL_STOCK_HELP
        end
        if activity_column then
          copy.name = Loc(col.id == "pu" and "balance-cell-producer-activity" or "balance-cell-consumer-activity")
          copy.help = CELL_ACTIVITY_HELP
        end
      end
      if stacked_activity and (col.id == "prod" or col.id == "cons") then
        copy.sub = detail[col.id]
        copy.name = Loc.join(copy.name, "\n", subhead[col.id])
        copy.help = Loc.join(copy.help, "\n\n", CELL_ACTIVITY_HELP)
      elseif details and detail[col.id] then
        copy.sub=detail[col.id]
        copy.name=Loc.join(copy.name, "\n", subhead[col.id])
        for _,extra in ipairs(COLUMNS) do
          if extra.id==copy.sub then copy.help=Loc.join(copy.help, "\n\n", extra.help) end
        end
      end
      out[#out+1]=copy
      total=total+copy.width
    end
  end
  for _,col in ipairs(out) do
    -- every cell adds 3 + 3 px padding; the item column takes the rest of the pane
    if col.id=="item" then col.width=math.max(24,list_width(width, lane)-total-#out*6) end
    col.narrow=stacked_status
    col.stock_in_item=stacked_stock
    col.details=details
    col.cell_capacity = cell_capacity
  end
  return out
end

local function entry_columns(width, lane, cell_rates, has_power)
  width = width or 900
  local stacked_actions, stacked_activity, stacked_stock = width < 400, width < 620, width < 550
  local out = {
    { id = "focus", name = "", width = stacked_actions and 24 or 52, stack_actions = stacked_actions },
    { id = "item", name = Loc("balance-cell-entry-cell-output"), width = 0, narrow = true, stock_in_item = stacked_stock },
    { id = "activity", name = Loc("balance-cell-summary-activity"), width = 0 },
    { id = "prod", name = Loc(has_power and "elec-bal-cell-output" or "balance-cell-entry-output-rate"), width = 68, numeric = true, help = cell_rates.output },
  }
  if stacked_activity then
    local output = out[4]
    output.name = Loc.join(output.name, "\n", Loc("balance-util"))
    output.sub = "pu"
    output.help = Loc.join(output.help, "\n\n", CELL_ACTIVITY_HELP)
  else
    out[#out + 1] = { id = "pu", name = Loc("balance-cell-entry-output-activity"), width = 74,
      numeric = true, help = CELL_ACTIVITY_HELP }
  end
  out[#out + 1] = { id = "cu", name = Loc("balance-cell-entry-input-activity"), width = stacked_stock and 78 or 96,
    numeric = true, help = INPUT_ACTIVITY_HELP }
  if not stacked_stock then
    out[#out + 1] = { id = "stock", name = Loc("balance-cell-linked-stock"), width = 88, numeric = true, help = CELL_STOCK_HELP }
  end
  local used = #out * 6
  for _, col in ipairs(out) do
    used = used + col.width
    col.cell_capacity, col.cell_entry = true, true
  end
  local name_and_activity = list_width(width, lane) - used
  out[3].width = math.max(32, math.min(144, math.floor(name_and_activity * 0.45)))
  out[2].width = math.max(24, name_and_activity - out[3].width)
  return out
end

local function linked_stock_caption(v, inline)
  if not v.linked_stock_max then return v.linked_stock end
  return Loc(inline and "balance-cell-stock-inline-with-max" or "balance-cell-stock-with-max",
    v.linked_stock, v.linked_stock_max)
end

local function caption(v, col)
  if col.cell_entry and col.id == "item" then
    if not col.stock_in_item then return v.item end
    return Loc.join(v.item, "\n", v.stock_name or Loc("balance-cell-linked-stock"), "  ", v.entry_stock)
  end
  if col.cell_entry and col.id == "stock" then return v.entry_stock end
  if col.id=="item" and col.narrow then
    local out={"",v.item,"\n",v.status}
    if v.activity then
      out[#out + 1] = " · "
      out[#out + 1] = v.activity
    end
    if col.stock_in_item then
      if v.grid then
        out[#out + 1] = Loc.join("\n", Loc("balance-stock"), "  ", v.stock)
      elseif col.cell_capacity then
        out[#out + 1] = Loc.join("\n", v.stock_name or Loc("balance-cell-linked-stock"), "  ", linked_stock_caption(v, true))
      else
        out[#out+1]=Loc("balance-stock-empty", v.stock, v.eta)
        if col.details then out[#out+1]=Loc("balance-stock-min-2", v.trend) end
      end
    end
    return out
  end
  if col.id == "status" and v.activity then return Loc.join(v.status, "\n", v.activity) end
  if col.cell_capacity and col.id == "stock" then return linked_stock_caption(v, false) end
  if col.sub == "netp" or col.sub == "trend" then return Loc.join(v[col.id], "\n", v[col.sub]) end
  if col.sub then return Loc.join(v[col.id], "\n[color=0.65,0.65,0.65]", v[col.sub], "[/color]") end
  return v[col.id]
end

local function grid(parent, name, cols, style)
  -- Factorio's horizontal grid lines can drift a pixel per row. Use row
  -- backgrounds for the body so the shading follows the cell layout.
  local t = parent.add { type = "table", name = name, style = style or "ssk_balance_grid",
    column_count = #cols, draw_horizontal_lines = false, draw_vertical_lines = true }
  t.style.horizontal_spacing = 0
  t.style.left_cell_padding, t.style.right_cell_padding = 3, 3
  t.style.vertical_spacing = 0
  return t
end

-- The column header stays above the scroller, so it remains visible while the
-- rows scroll. It uses the same widths as the row tables beneath it.
local function make_header(parent, cols)
  local header = parent.add { type = "frame", name = "ssk_bal_header", style = "ssk_balance_header", direction = "vertical" }
  -- The strip spans the whole box; the columns keep the rows' widths.
  header.style.width = cols.box_width
  -- Keep one heading row with room for stacked labels where used.
  header.style.height = (cols[1].details or cols[1].cell_capacity) and 52 or 32
  header.style.bottom_padding = 4
  local t = grid(header, "ssk_bal_columns", cols)
  t.style.top_cell_padding, t.style.bottom_cell_padding = 2, 2
  for _, col in ipairs(cols) do
    local l = text(t, col.name, col.help, "bold_label")
    l.style.width = col.width
    l.style.single_line = false
    l.style.horizontal_align = col.numeric and "right" or "left"
  end
  local line = header.add { type = "line", direction = "horizontal" }
  line.style.width = cols.box_width
  return header
end

local function star_button(parent, set, tags, what)
  local b = parent.add { type = "sprite-button", name = "ssk_bal_fav", style = "tool_button",
    sprite = set and "ssk-star" or "ssk-star-off", tags = tags,
    tooltip = set and Loc("balance-remove-from-favourites", what)
      or Loc("balance-add-to-favourites-always-listed-at-the", what) }
  b.style.width, b.style.height = 24, 24
  return b
end

local function status_tooltip(row, cell_rates)
  if not cell_rates then
    return row.inactive and Loc("balance-no-measured-activity-in-the-current-window") or Balance.STATUS[row.status].help
  end
  local rates = cell_rates.statuses[row.status]
  local activity = row.activity_status and CELL_ACTIVITY_STATUS_HELP[row.activity_status]
  return activity and Loc.join(rates, "\n\n", activity) or rates
end

local function add_row(parent, r, g, cols, fav, cell_rates, force_scope)
  local cells = {}
  local entry = cols[1].cell_entry
  local v = entry and entry_values(r) or values(r, cols[1].cell_capacity)
  local inspect_tags = { ssk_ui = "focus_item", key = r.key }
  local item_tags = { ssk_ui = "bal_material", key = r.key }
  local star_tags, star_name = { ssk_ui = "bal_fav", key = r.key }, Loc("balance-this-item")
  if r.grid then
    inspect_tags = { ssk_electricity = "inspect", id = r.id, anchor = r.anchor, force = r.force, surface = r.surface }
    item_tags = inspect_tags
    star_tags = { ssk_electricity = "favorite", id = r.id, anchor = r.anchor,
      force = r.force, surface = r.surface }
    star_name = r.caption
  elseif entry then
    inspect_tags = { ssk_ui = "bal_cell_entry", key = r.key, cell_id = r.cell_id, force_scope = force_scope }
    item_tags = inspect_tags
    star_tags = { ssk_ui = "bal_cell_entry_fav", key = r.key, cell_id = r.cell_id, force_scope = force_scope }
    star_name = Loc("balance-cell-entry-this-cell")
  end
  for _, col in ipairs(cols) do
    local el
    if col.id == "focus" then
      el = parent.add { type = "flow", direction = col.stack_actions and "vertical" or "horizontal" }
      if col.stack_actions then el.style.vertical_spacing = 4 else el.style.horizontal_spacing = 4 end
      star_button(el, fav, star_tags, star_name)
      local spec = { type = "sprite-button", name = "ssk_bal_inspect", style = "tool_button", sprite = "utility/search",
        tooltip = r.grid and Loc("elec-bal-grid-inspect") or Loc("balance-inspect-this-material-on-the-right"), tags = inspect_tags }
      local inspect = el.add(spec)
      inspect.style.width, inspect.style.height = 24, 24
    else
      local tooltip = r.grid and (v.tips[col.id] or v.tips.status) or col.id == "item" and item_tooltip(r.key, g)
        or col.id == "status" and status_tooltip(r, cell_rates) or v.tips and v.tips[col.id] or col.help
      el = text(parent, caption(v,col), tooltip)
      el.style.horizontal_align = col.numeric and "right" or "left"
      if col.id == "item" then
        el.tags = item_tags
        el.style.font_color = {1, 1, 1}
      end
      if col.id == "item" or col.id == "status" or col.id == "activity" then el.style.font = "default-bold" end
      -- Long modded names truncate consistently; the tooltip keeps the full name.
      local wrap_capacity = col.cell_capacity and (col.id == "status" or col.id == "stock" or col.id == "activity")
      el.style.single_line = not col.sub and not wrap_capacity and not (col.id == "item" and col.narrow)
    end
    el.style.width = col.width
    cells[col.id] = el
  end
  return cells
end

-- A full-width title bar opens each section: favourites, a group, or the rest.
local function section_header(section, width, caption, star)
  local header=section.add {type="frame",name="ssk_bal_group_header",
    style="repeated_subheader_frame",direction="horizontal"}
  header.style.width=width
  header.style.left_padding,header.style.right_padding=8,8
  header.style.vertical_align="center"
  if star then star_button(header, star.set, star.tags, Loc("balance-this-group")) end
  local h=header.add{type="label",caption=caption,tooltip=caption,style="caption_label"}
  if star then h.style.left_margin=8 end
  h.style.width=width-16-(star and 32 or 0)
  h.style.single_line=true
  return header
end

-- Display order: favourite items, favourite groups (whole), then the filtered
-- list. Favourites ignore Show / Group and do not count towards the row limit.
-- Cell scope keeps only members of the current rate and boundary selection.
local function sort_rows(rows, order)
  if order == "groups" then return end
  local grids, materials
  for _, row in ipairs(rows) do
    if row.grid then
      grids = grids or {}
      grids[#grids + 1] = row
    end
  end
  if not grids then
    Balance.sort(rows, order)
    return
  end
  materials = {}
  for _, row in ipairs(rows) do
    if not row.grid then materials[#materials + 1] = row end
  end
  if order == "priority" then
    table.sort(grids, Balance.row_before)
    local index, next_grid = 1, 1
    for _, material in ipairs(materials) do
      while grids[next_grid] and Balance.row_before(grids[next_grid], material) do
        rows[index] = grids[next_grid]
        index, next_grid = index + 1, next_grid + 1
      end
      rows[index], index = material, index + 1
    end
    for i = next_grid, #grids do
      rows[index], index = grids[i], index + 1
    end
    return
  end
  -- Raw sort values have different dimensions. Compare rows within each kind.
  Balance.sort(materials, order)
  Balance.sort(grids, order)
  for i, row in ipairs(materials) do rows[i] = row end
  for i, row in ipairs(grids) do rows[#materials + i] = row end
end

local function arrange(favs, rows, filtered, by_key, info, order, include_inactive)
  local display, used = {}, {}
  local function push(r, section)
    used[r.key] = true
    display[#display + 1] = { row = r, section = section }
  end
  local present, present_groups, fav_items = {}, {}, {}
  for _, r in ipairs(rows) do
    present[r.key] = true
    present_groups[by_key[r.key].id] = true
    if r.favourite or favs.items[r.key] then fav_items[#fav_items + 1] = r end
  end
  if include_inactive then
    local missing = {}
    for key in pairs(favs.items) do if not present[key] then missing[#missing + 1] = key end end
    table.sort(missing)
    for _, key in ipairs(missing) do
      fav_items[#fav_items + 1] = { key = key, prod = 0, cons = 0, net = 0, netp = 0, status = "ok", inactive = true }
    end
  end
  sort_rows(fav_items, order)
  for _, r in ipairs(fav_items) do push(r, "fav") end
  local fav_groups = {}
  for gid in pairs(favs.groups) do
    if include_inactive or present_groups[gid] then fav_groups[#fav_groups + 1] = info(gid) end
  end
  table.sort(fav_groups, Groups.less)
  local empty = {}
  for _, g in ipairs(fav_groups) do
    local members = {}
    for _, r in ipairs(rows) do
      if by_key[r.key].id == g.id and not used[r.key] then members[#members + 1] = r end
    end
    if order == "groups" then
      table.sort(members, function(a, b)
        local oa, ob = Balance.STATUS[a.status].order, Balance.STATUS[b.status].order
        if oa ~= ob then return oa < ob end
        return a.key < b.key
      end)
    end
    sort_rows(members, order)
    for _, r in ipairs(members) do push(r, Loc.join("fg:", g.id)) end
    if include_inactive and #members == 0 then empty[#empty + 1] = { group = g, before = #display + 1 } end
  end
  local nfav = #display
  local normal = {}
  for _, r in ipairs(filtered) do
    if not used[r.key] and not favs.groups[by_key[r.key].id] then normal[#normal + 1] = r end
  end
  sort_rows(normal, order)
  return display, normal, nfav, empty
end

local function arrange_entries(rows, filtered, favourites, by_key, order)
  local function before(a, b)
    if order == "groups" then
      local ga, gb = by_key[a.key], by_key[b.key]
      if ga.id ~= gb.id then return Groups.less(ga, gb) end
    elseif order == "output" then
      local ap, bp = a.prod or -math.huge, b.prod or -math.huge
      if ap ~= bp then return ap > bp end
    end
    if a.cell_name ~= b.cell_name then return a.cell_name < b.cell_name end
    if a.cell_id ~= b.cell_id then return a.cell_id < b.cell_id end
    return a.key < b.key
  end
  local pinned, normal = {}, {}
  for _, r in ipairs(rows) do if favourites[r.cell_id] then pinned[#pinned + 1] = r end end
  for _, r in ipairs(filtered) do if not favourites[r.cell_id] then normal[#normal + 1] = r end end
  table.sort(pinned, before)
  table.sort(normal, before)
  local display = {}
  for _, r in ipairs(pinned) do display[#display + 1] = { row = r, section = "fav" } end
  return display, normal, #pinned
end

-- Themes group the existing indicators; their individual meanings and help stay visible.
local SUMMARY_GROUPS = {
  { id = "under", label = Loc("balance-underproducing"), color = "1,0.45,0.4", ids = { "deficit", "limited", "starved" },
    help = Loc("balance-deficits-and-activity-warnings-a-supply-warning") },
  { id = "ok", label = Loc("balance-ok"), color = "0.5,0.9,0.5", ids = { "ok", "source", "stored" },
    help = Loc("balance-no-detected-rate-or-utilisation-warning-source") },
  { id = "over", label = Loc("balance-overproducing"), color = "1,0.85,0.35", ids = { "surplus", "overbuilt" },
    help = Loc("balance-measured-surplus-or-spare-producer-capacity-spare") },
}

local CELL_SUMMARY_ROWS = {
  { id = "rates", ids = { "deficit", "ok", "surplus" } },
  { id = "activity", title = Loc("balance-cell-summary-activity"), ids = { "limited", "overbuilt", "starved" },
    help = CELL_ACTIVITY_STATUS_HELP },
}

local function add_cell_summary(root, width, cell_rates, cell_entries)
  local summary = root.add { type = "table", name = "ssk_bal_summary", column_count = 4 }
  local spacing = width < 320 and 4 or GAP
  local title_width = math.min(84, math.floor(width / 4))
  local count_width = math.floor((width - title_width - 3 * spacing) / 3)
  summary.style.horizontal_spacing, summary.style.vertical_spacing = spacing, 2
  summary.style.left_margin, summary.style.right_margin = PAD_X, PAD_X
  summary.style.top_margin = PAD_Y
  summary.vertical_centering = false
  for i = cell_entries and 2 or 1, #CELL_SUMMARY_ROWS do
    local row = CELL_SUMMARY_ROWS[i]
    local title = summary.add { type = "label", name = Loc.join("ssk_bal_", row.id, "_heading"),
      caption = row.title or cell_rates.summary, style = "bold_label" }
    title.style.width, title.style.single_line = title_width, false
    local help = row.help or cell_rates.statuses
    for _, id in ipairs(row.ids) do
      local count = summary.add { type = "label", name = Loc.join("ssk_bal_", id), tooltip = help[id] }
      count.style.width, count.style.single_line = count_width, false
    end
  end
end

local function fill_cell_summary(summary, rate_counts, activity_counts, cell_entries)
  for i = cell_entries and 2 or 1, #CELL_SUMMARY_ROWS do
    local row = CELL_SUMMARY_ROWS[i]
    local counts = row.id == "rates" and rate_counts or activity_counts
    for _, id in ipairs(row.ids) do
      local state = Balance.STATUS[id]
      summary[Loc.join("ssk_bal_", id)].caption =
        Loc("balance-formatted-2", state.color, state.label, string.format("%d", counts[id] or 0))
    end
  end
end

function BU.settings(c, us)
  local root = c and c.ssk_bal_root
  if not root then return end
  local strip = root.ssk_bal_strip
  local gear = strip.ssk_bal_controls.ssk_bal_settings
  if not gear then return end
  gear.toggled = us.bal_settings_open == true
  local panel = root.ssk_bal_settings_flyout
  if panel then panel.destroy() end
  if not us.bal_settings_open then return end

  panel = root.add { type = "frame", name = "ssk_bal_settings_flyout", direction = "vertical" }
  local title = panel.add { type = "flow", direction = "horizontal" }
  title.style.vertical_align, title.style.height, title.style.bottom_margin = "center", 24, 8
  title.add { type = "label", caption = Loc("balance-table-settings"), style = "frame_title", ignored_by_interaction = true }
  title.add { type = "empty-widget", ignored_by_interaction = true }.style.horizontally_stretchable = true
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = Loc("help-close"), tags = { ssk_ui = "bal_settings" } }
  local inner = panel.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  local options = inner.add { type = "flow", direction = "vertical" }
  options.style.vertical_spacing = GAP
  local entries = us.bal_cell_entries == true
  local cell_scope = us.bal_cell_capacity == true and not entries
  local function option(name, action, caption, help, state, enabled)
    local el = options.add { type = "checkbox", name = name, caption = caption, tooltip = help,
      state = enabled and state == true, enabled = enabled, tags = { ssk_ui = action } }
    el.style.height = 28
    return el
  end
  option("ssk_bal_cell_capacity", "bal_cell_capacity", Loc("balance-cell-machines-only"),
    Loc("balance-cell-machines-only-help"), cell_scope, true)
  option("ssk_bal_cell_ports", "bal_cell_ports", Loc("balance-cell-ports"),
    Loc("balance-cell-ports-help"), us.bal_cell_ports, cell_scope).style.left_margin = 20
  option("ssk_bal_cell_entries", "bal_cell_entries", Loc("balance-cell-entries"), ENTRY_HELP, entries, true)
  option("ssk_bal_cell_full_speed", "bal_cell_full_speed", Loc("balance-cell-full-speed"),
    Loc("balance-cell-capacity-help"), us.bal_cell_full_speed, cell_scope or entries)
  option("ssk_bal_details", "bal_details", Loc("balance-details"),
    Loc("balance-show-net-percentage-producer-consumer-utilisation-and"), us.bal_details, not (cell_scope or entries))

  -- Anchor below the gear's row, which precedes any secondary controls or caption.
  local rows = 5
  local width = math.min(320, us.bal_width or 900)
  local height = 4 + 24 + 8 + 4 + 24 + rows * 28 + (rows - 1) * GAP + 16
  local top = -(us.bal_height or 600) + 2 * PAD_Y + ROW_H + 4
  panel.style.width, panel.style.height, panel.style.bottom_padding = width, height, 16
  panel.style.left_margin = math.max(0, (us.bal_width or 900) + PAD_X - width)
  panel.style.top_margin, panel.style.bottom_margin = top, -(top + height)
end

local function controls(root, us, panel_width, groups, favs, cell_rates, cell_ports, cell_entries, prefs)
  local cell_capacity = cell_rates ~= nil
  local strip = root.add { type = "frame", name = "ssk_bal_strip", style = "subheader_frame", direction = "vertical" }
  strip.style.horizontally_stretchable = true
  strip.style.left_padding, strip.style.right_padding = PAD_X, PAD_X
  strip.style.top_padding, strip.style.bottom_padding = PAD_Y, PAD_Y
  local toolbar_width = panel_width - 2 * PAD_X
  local compact = toolbar_width < 540
  local spacing = compact and 4 or GAP
  local toolbar = strip.add { type = "flow", name = "ssk_bal_controls", direction = "horizontal" }
  toolbar.style.vertical_align, toolbar.style.horizontal_spacing = "center", spacing
  toolbar.style.width, toolbar.style.height = toolbar_width, ROW_H
  local strip_height = 2 * PAD_Y + ROW_H

  local mode_caption, mode_help
  if cell_capacity then
    mode_caption = cell_entries and cell_rates.entries_title or cell_ports and cell_rates.ports_title or cell_rates.title
    mode_help = cell_entries and ENTRY_HELP or cell_ports and Loc("balance-cell-ports-help") or cell_rates.help
  elseif compact then
    mode_caption = Loc.join(Loc("balance-surface-scope"), " · ", Loc("cells-mode-measured"))
    mode_help = Loc("balance-measured-inspector-help")
  end

  local group_id = prefs.group_id
  local group_star = not cell_entries and group_id and favs
  local row, picker_budget = toolbar, toolbar_width - 8 - 2 * 28 - 5 * spacing
  if compact then
    local mode = text(toolbar, mode_caption, mode_help, "subheader_caption_label")
    mode.style.single_line, mode.style.maximal_width = true, math.max(24, toolbar_width - 8 - 2 * 28 - 3 * spacing)
    row = strip.add { type = "flow", name = "ssk_bal_pickers", direction = "horizontal" }
    row.style.vertical_align, row.style.horizontal_spacing = "center", spacing
    row.style.width, row.style.height = toolbar_width, 28
    strip_height = strip_height + 28 + GAP
    row.style.top_margin = GAP
    picker_budget = toolbar_width - 2 * spacing
  end
  if group_star then picker_budget = picker_budget - 24 - spacing end
  local show_w, group_w, sort_w = 38, 44, 40
  local labels_width = show_w + group_w + sort_w + 3 * spacing
  local show_target, group_target, sort_target = 172, 110, 144
  local show_labels = not compact and picker_budget >= show_target + group_target + sort_target + labels_width
  if show_labels then picker_budget = picker_budget - labels_width end
  local group_min = math.min(group_target, math.floor(picker_budget * 0.27))
  local available = picker_budget - group_min
  local sort_width = math.min(sort_target, math.ceil(available / 2))
  local filter_width = math.min(show_target, available - sort_width)
  if show_labels then text(row, Loc("balance-show")).style.width = show_w end
  local filter_tip = Loc("balance-show-2", prefs.filter_names[prefs.fi])
  local filter_help = cell_capacity and CELL_ACTIVITY_STATUS_HELP[prefs.filter]
  if not filter_help and cell_capacity and not cell_entries then
    filter_help = cell_rates.statuses[prefs.filter == "surpluses" and "surplus" or prefs.filter]
  end
  if filter_help then filter_tip = Loc.join(filter_tip, "\n", filter_help) end
  row.add { type = "drop-down", items = prefs.filter_names, selected_index = prefs.fi,
    tags = { ssk_ui = "bal_filter" }, tooltip = filter_tip }.style.width = filter_width

  if show_labels then text(row, Loc("balance-group")).style.width = group_w end
  local names, ids, gi = { Loc("balance-all-groups") }, {}, 1
  for i, g in ipairs(groups) do
    names[i + 1], ids[i + 1] = group_name(g), g.id
    if g.id == group_id then gi = i + 1 end
  end
  us[prefs.prefix .. "group_ids"] = ids
  local group_tip = cell_entries and Loc.join(Loc("balance-output-group"), "\n", names[gi])
    or Loc.join(Loc("balance-material-group"), names[gi])
  local picker = row.add { type = "drop-down", items = names, selected_index = gi,
    tags = { ssk_ui = "bal_group" }, tooltip = group_tip }
  picker.style.width = math.min(240, picker_budget - filter_width - sort_width)
  if group_star then
    star_button(row, favs.groups[group_id], { ssk_ui = "bal_fav_group", gid = group_id }, Loc("balance-this-group"))
  end

  if show_labels then text(row, Loc("balance-order")).style.width = sort_w end
  local sort_tip = Loc("balance-sort-by", prefs.sort_names[prefs.si])
  if cell_entries and prefs.order == "cell_name" then sort_tip = Loc.join(sort_tip, "\n", Loc("balance-cell-name-order-help")) end
  row.add { type = "drop-down", items = prefs.sort_names, selected_index = prefs.si,
    tags = { ssk_ui = "bal_sort" }, tooltip = sort_tip }.style.width = sort_width

  local spacer = toolbar.add { type = "empty-widget" }
  spacer.style.horizontally_stretchable, spacer.style.minimal_width = true, 8
  local refresh = toolbar.add { type = "sprite-button", name = "ssk_bal_refresh", style = "tool_button", sprite = "utility/refresh",
    tags = { ssk_ui = "bal_update" }, tooltip = Loc("balance-refresh-table") }
  local gear = toolbar.add { type = "sprite-button", name = "ssk_bal_settings", style = "tool_button", sprite = "ssk-gear",
    tags = { ssk_ui = "bal_settings" },
    tooltip = Loc(cell_capacity and "balance-table-settings" or "balance-table-settings-with-details") }
  refresh.style.width, refresh.style.height, gear.style.width, gear.style.height = 28, 28, 28, 28
  if cell_capacity and not compact then
    local mode = text(strip, mode_caption, mode_help, "subheader_caption_label")
    mode.style.single_line, mode.style.maximal_width, mode.style.height = true, toolbar_width, 24
    strip_height = strip_height + 24 + 4
  end
  strip.style.height = strip_height
end

local function visit_rows(root, visit)
  local i = 1
  for _, section in ipairs(root.ssk_bal_list.ssk_bal_items.children) do
    local t = section.ssk_bal_table
    if t then
      -- Reading children copies the array through the Factorio API.
      local children, stride = t.children, t.column_count
      for offset = 0, #children - 1, stride do
        visit(i, children, offset)
        i = i + 1
      end
    end
  end
end

local function selected_entry(us, keys, ids)
  local key, id = us.bal_fx and us.bal_fx.focus, us.bal_entry_cell_id
  if not key and not id then return ids[1] and 1 end
  if not (key and id) then return end
  for i, material in ipairs(keys) do
    if material == key and ids[i] == id then return i end
  end
end

local function history_stock(row)
  if not row or row.stock == nil then return end
  local amount, maximum = linked_amounts(row)
  if row.stock_max and row.stock_max > 0 then return Loc("balance-cell-stock-inline-with-max", amount, maximum) end
  return amount
end

function BU.cell_history_stock(record, key)
  local amount, maximum = Balance.cell_linked_stock(record, key)
  return history_stock({key = key, stock = amount, stock_max = maximum})
end

local function entry_history_stock(readings, index)
  return history_stock(index and readings and readings[tostring(index)])
end

local function row_identity(key, cell_id)
  return cell_id and Loc.join(tostring(cell_id), ":", key) or key
end

local function source_part(value)
  if type(value) ~= "string" then return "-:" end
  return tostring(#value) .. ":" .. value
end

local function cell_source_signature(rows, by_key, groups, cell_entries)
  local identities = {}
  for i, row in ipairs(rows) do
    local key = row_identity(row.key, cell_entries and row.cell_id)
    local group = by_key[row.key]
    identities[i] = source_part(key) .. source_part(group and group.id) .. source_part(cell_entries and row.cell_name)
  end
  table.sort(identities)
  for _, group in ipairs(groups) do
    identities[#identities + 1] = source_part(group.id) .. source_part(group.name) .. source_part(group.super_name)
  end
  -- Include the row count to separate the sorted identities from the ordered groups.
  table.insert(identities, 1, Loc.join(tostring(#rows), ":"))
  return table.concat(identities)
end

local function favourite_keys(favs, cell_favourites)
  local keys = {}
  if cell_favourites then
    for id in pairs(cell_favourites) do keys[#keys + 1] = tostring(id) end
  else
    for key in pairs(favs.items) do keys[#keys + 1] = Loc.join("*", key) end
    for gid in pairs(favs.groups) do keys[#keys + 1] = Loc.join("#", gid) end
  end
  table.sort(keys)
  return keys
end

function BU.fill(player, c, us, scope, only_auto, keep_cell_rows, cell_favourites, force_scope)
  local cell_entries = us.bal_cell_entries == true
  local cell_capacity = cell_entries or us.bal_cell_capacity == true
  local use_recorded = us.bal_cell_full_speed ~= true
  local cell_rates = cell_capacity and (use_recorded and CELL_RATES.measured or CELL_RATES.full_speed) or nil
  local cell_ports = cell_capacity and not cell_entries and us.bal_cell_ports == true
  local details = not cell_capacity and us.bal_details
  local prefs = list_preferences(us, cell_capacity, cell_entries)
  local group_id, order, filter = prefs.group_id, prefs.order, prefs.filter
  local mode = cell_rates and Loc.join(cell_rates.key, cell_entries and "_entries" or cell_ports and "_ports" or "") or "measured"
  local rows, warnings
  if not cell_capacity or (us.bal_watches and us.bal_watches[us.sidx]) then
    local secs, stock, stock_known, totals
    rows, secs, stock, stock_known, totals = Balance.rows(us.sidx, us.period)
    warnings = Watch.evaluate(player, us, secs, stock, stock_known, totals)
  end
  local previous = c.ssk_bal_root
  local previous_tags = previous and previous.tags
  if cell_capacity and keep_cell_rows and previous_tags and previous_tags.mode == mode
    and previous_tags.surface == us.sidx and previous_tags.period == us.period then
    local keys, ids = previous_tags.visible_keys, previous_tags.visible_cell_ids
    local selected = us.bal_fx and us.bal_fx.focus or keys[1]
    local entry_index = ids and selected_entry(us, keys, ids)
    visit_rows(previous, function(i, children, offset)
      children[offset + 1].ssk_bal_inspect.toggled = ids and entry_index == i or not ids and selected == keys[i]
    end)
    return keys[1], ids and ids[1], entry_index and ids[entry_index],
      entry_history_stock(previous_tags.visible_cell_stock, entry_index)
  end
  if cell_entries then
    rows = Balance.cell_entries(us.sidx, us.period, use_recorded)
    cell_favourites = cell_favourites or {}
  elseif cell_capacity then
    rows = Balance.cell_rows(us.sidx, cell_ports, us.period, use_recorded)
  end
  local grids, selected_grid, grid_source
  if not cell_capacity then
    grids, selected_grid, grid_source = read_grids(us)
    if #grids > 0 then
      local measured = rows
      rows = {}
      for _, row in ipairs(measured) do rows[#rows + 1] = row end
      for _, row in ipairs(grids) do rows[#rows + 1] = row end
    end
  end
  local first_material
  local favs = not cell_entries and BU.favourites(us)
  local live_surface = not cell_capacity and only_auto and previous_tags and previous_tags.mode == mode
    and previous_tags.surface == us.sidx and previous_tags.visible_keys and previous_tags.grid_source == grid_source
  local groups, seen, by_key, counts, activity_counts = {}, {}, {}, {}, {}
  local function info(id)
    seen[id] = seen[id] or (id == ELECTRICITY_GROUP.id and ELECTRICITY_GROUP or Groups.info(player.index, id))
    return seen[id]
  end
  local function group_of(key)
    by_key[key] = by_key[key] or info(key:sub(1, 12) == "electricity/" and ELECTRICITY_GROUP.id or Groups.of(player.index, key))
    return by_key[key]
  end
  if not live_surface then
    for _, r in ipairs(rows) do
      if not by_key[r.key] then
        local id = (r.grid or PowerFlow.port(r.key)) and ELECTRICITY_GROUP.id or Groups.of(player.index, r.key)
        if not seen[id] then groups[#groups + 1] = info(id) end
        by_key[r.key] = seen[id]
      end
    end
    table.sort(groups, Groups.less)
    -- A saved filter survives temporary inactivity; it can still be cleared.
    if group_id and not seen[group_id] then
      groups[#groups + 1] = info(group_id)
      table.sort(groups, Groups.less)
    end
  end
  local controls_key, source_key
  if not live_surface then
    local fav_keys = favourite_keys(favs, cell_favourites)
    controls_key = Loc.join_list({ mode, cell_capacity and tostring(us.sidx) or "", cell_capacity and tostring(us.period) or "",
      tostring(us.bal_height), tostring(us.bal_width), tostring(details), order, filter, group_id or "",
      tostring(prefs.limit), tostring(force_scope or ""), Loc.join_list(fav_keys, "|") }, "|")
    if cell_capacity then source_key = cell_source_signature(rows, by_key, groups, cell_entries) end
  end
  local same_cell_source = cell_capacity and previous_tags and previous_tags.cell_source == source_key
    and previous_tags.cell_controls == controls_key
  -- Sample fresh values without reordering the visible list unless its source changed.
  local live_reuse = live_surface or (only_auto and same_cell_source and previous_tags.visible_keys)
  local filtered = {}
  local scoped_count = 0
  local nfav, empty, display, normal, limit, matching_count = 0, {}, nil, {}, 0, 0
  if live_reuse then
    local current = {}
    for _, r in ipairs(rows) do
      current[row_identity(r.key, cell_entries and r.cell_id)] = r
      if not group_id or group_of(r.key).id == group_id then
        if r.status then counts[r.status] = (counts[r.status] or 0) + 1 end
        local activity = r.activity_status
        if activity then activity_counts[activity] = (activity_counts[activity] or 0) + 1 end
      end
    end
    display = {}
    local ids = previous_tags.visible_cell_ids
    for i, key in ipairs(previous_tags.visible_keys) do
      local row = current[row_identity(key, ids and ids[i])]
      display[#display + 1] = { row = row or { key = key, prod = 0, cons = 0, net = 0, netp = 0, status = "ok", inactive = true } }
    end
  else
    for _, r in ipairs(rows) do
      if not group_id or by_key[r.key].id == group_id then
        scoped_count = scoped_count + 1
        if r.status then counts[r.status] = (counts[r.status] or 0) + 1 end
        local activity = r.activity_status
        if activity then activity_counts[activity] = (activity_counts[activity] or 0) + 1 end
        if BU.matches(r, filter) then filtered[#filtered + 1] = r end
      end
    end
    if order == "groups" and not cell_entries then
      table.sort(filtered, function(a, b)
        local ga, gb = by_key[a.key], by_key[b.key]
        if ga.id ~= gb.id then return Groups.less(ga, gb) end
        local oa, ob = Balance.STATUS[a.status].order, Balance.STATUS[b.status].order
        if oa ~= ob then return oa < ob end
        return a.key < b.key
      end)
    end
    if cell_entries then
      display, normal, nfav = arrange_entries(rows, filtered, cell_favourites, by_key, order)
    else
      display, normal, nfav, empty = arrange(favs, rows, filtered, by_key, info, order, not cell_capacity)
    end
    matching_count = nfav + #normal
    limit = math.min(#normal, prefs.limit)
    for i = 1, limit do
      local r = normal[i]
      display[#display + 1] = { row = r, section = order == "groups" and Loc.join("g:", by_key[r.key].id) or "all" }
    end
  end
  local shown = #display
  local empty_note = #normal == 0 and (not cell_capacity or shown == 0)
  local empty_reason = empty_note and (#rows == 0 and "none" or cell_capacity and scoped_count == 0 and "group" or "filter")
  local list = {}
  for i, d in ipairs(display) do
    list[i] = d.row
    if not first_material and not d.row.grid then first_material = d.row.key end
  end
  if not selected_grid and grids and #rows == #grids and list[1] and list[1].grid then
    local preferences = BU.grid_preferences(us, true)
    if not preferences.selected then
      selected_grid, preferences.selected = list[1], list[1].anchor
    end
  end
  local signature
  if not live_reuse then
    signature = { controls_key, tostring(shown), tostring(matching_count), empty_reason or "" }
    for _, g in ipairs(groups) do signature[#signature + 1] = g.id end
    for _, e in ipairs(empty) do signature[#signature + 1] = Loc.join("empty:", e.group.id) end
    for i = 1, shown do
      local r = list[i]
      signature[#signature + 1] = cell_entries and Loc.join(r.key, ":", tostring(r.cell_id), ":", display[i].section)
        or Loc.join(r.key, ":", r.status, ":", (display[i].section or ""))
    end
    signature = Loc.join_list(signature, "|")
  end

  -- Reuse existing cells while the visible rows stay the same. Live sampling
  -- updates values without destroying the table, dropdowns or scroll position.
  local same = live_reuse or (previous_tags and previous_tags.surface == us.sidx
    and (not cell_capacity or same_cell_source) and previous_tags.signature == signature)
  local root, summaries, summary_heads, cells
  -- Hide the scrollbar lane only with a full row to spare. The pane still scrolls
  -- with the mouse wheel, so a low estimate can never clip a row. Live updates
  -- reuse the built table, so they keep the lane it was built with.
  local lane = SCROLLBAR
  if same then
    lane = c.ssk_bal_root.tags.lane or SCROLLBAR
  elseif limit >= #normal then
    local multiline = details or cell_capacity
    local height = rows_height(display, nfav, empty, multiline, us.bal_width, empty_note)
    if height + ROW_EST <= list_space(us.bal_height, details or cell_capacity, cell_capacity) then lane = 0 end
  end
  local has_power = seen[ELECTRICITY_GROUP.id] or (grids and #grids > 0)
  local cols = cell_entries and entry_columns(us.bal_width, lane, cell_rates, has_power)
    or columns(details, us.bal_width, lane, cell_rates, has_power)
  local list_w = list_width(us.bal_width, lane)
  cols.list_width = list_w
  cols.box_width = us.bal_width or 900
  local gutter = lane > 0 and LIST_GUTTER or 0
  if same then
    root = c.ssk_bal_root
    summaries, summary_heads, cells = {}, {}, {}
    if not cell_capacity then
      for _, group in ipairs(SUMMARY_GROUPS) do
        local column = root.ssk_bal_summary[Loc.join("ssk_bal_", group.id)]
        summary_heads[group.id] = column.ssk_bal_theme
        for _, id in ipairs(group.ids) do summaries[id] = column[Loc.join("ssk_bal_", id)] end
      end
    end
    visit_rows(root, function(i, children, offset)
      cells[i] = {}
      for k, col in ipairs(cols) do cells[i][col.id] = children[offset + k] end
    end)
  else
    c.clear()
    local visible_keys, visible_cell_ids = {}, cell_entries and {} or nil
    for i, r in ipairs(list) do
      visible_keys[i] = r.key
      if visible_cell_ids then visible_cell_ids[i] = r.cell_id end
    end
    root = c.add { type = "frame", name = "ssk_bal_root", style = "inside_deep_frame", direction = "vertical" }
    local panel_width = (us.bal_width or 900) + 24
    root.style.width = panel_width
    root.style.height = us.bal_height or 600
    root.style.padding = 0
    controls(root, us, panel_width, groups, favs, cell_rates, cell_ports, cell_entries, prefs)
    root.tags = { signature = signature, visible_keys = visible_keys, lane = lane, mode = mode,
      grid_source = grid_source, cell_source = source_key, cell_controls = cell_capacity and controls_key or nil,
      visible_cell_ids = visible_cell_ids, surface = us.sidx, period = us.period }
    summaries, summary_heads = {}, {}
    if cell_capacity then
      add_cell_summary(root, panel_width - 2 * PAD_X, cell_rates, cell_entries)
    else
      local summary = root.add { type = "table", name = "ssk_bal_summary", column_count = 3 }
      summary.style.horizontal_spacing = GAP
      summary.style.left_margin, summary.style.right_margin = PAD_X, PAD_X
      summary.style.top_margin = PAD_Y
      summary.vertical_centering = false
      local width = math.floor((panel_width - 2 * PAD_X - 2 * GAP) / 3)
      for _, group in ipairs(SUMMARY_GROUPS) do
        local column = summary.add { type = "flow", name = Loc.join("ssk_bal_", group.id), direction = "vertical" }
        column.style.width = width
        column.style.vertical_spacing = 0
        local heading = column.add { type = "label", name = "ssk_bal_theme", tooltip = group.help }
        heading.style.font = "default-bold"
        heading.style.width = width
        heading.style.single_line = true
        summary_heads[group.id] = heading
        for _, id in ipairs(group.ids) do
          local label = column.add { type = "label", name = Loc.join("ssk_bal_", id), tooltip = Balance.STATUS[id].help }
          label.style.width = width
          label.style.font = "default-small"
          label.style.single_line = true
          summaries[id] = label
        end
      end
    end
    -- Only the item list scrolls; filters, summary, column header and pagination
    -- stay visible. A deep frame bounds the list and a raised header clearly
    -- separates fixed headings from the independently scrolling rows.
    -- The heading row and rows share one bordered box inset 12 px, like the
    -- Transfers Items and History entity lists. It stretches to the panel's foot.
    local list_flow = root.add { type = "frame", name = "ssk_bal_list", style = "inside_deep_frame", direction = "vertical" }
    list_flow.style.width = cols.box_width
    list_flow.style.padding = 0
    list_flow.style.left_margin, list_flow.style.top_margin = PAD_X, PAD_Y
    list_flow.style.bottom_margin = limit < #normal and PAD_Y or PAD_X
    list_flow.style.vertically_stretchable = true
    if shown > 0 then make_header(list_flow, cols) end
    local items = list_flow.add { type = "scroll-pane", name = "ssk_bal_items", style = "naked_scroll_pane",
      horizontal_scroll_policy = "never",
      vertical_scroll_policy = lane > 0 and "auto-and-reserve-space" or "dont-show-but-allow-scrolling" }
    items.style.width = cols.box_width
    items.style.vertically_stretchable = true
    items.style.minimal_height = 0
    cells = {}
    local t, last
    local e = 1
    local function empty_groups(before)
      while empty[e] and empty[e].before <= before do
        local g = empty[e].group
        local section = items.add { type = "flow", name = Loc.join("ssk_bal_empty_", e), direction = "vertical" }
        section.style.vertical_spacing = 0
        section.style.right_padding = gutter
        section.style.top_margin = #items.children > 1 and 8 or 0
        section_header(section, list_w, group_name(g), { set = true, tags = { ssk_ui = "bal_fav_group", gid = g.id } })
        local note = text(section, Loc("balance-no-items-in-this-group-right-now"))
        note.style.font_color = { 0.65, 0.65, 0.65 }
        note.style.left_margin, note.style.top_margin, note.style.bottom_margin = 8, 4, 4
        e = e + 1
      end
    end
    for i = 1, shown do
      empty_groups(i)
      local r, d = list[i], display[i]
      local g = group_of(r.key)
      if not t or last ~= d.section then
        local section = items.add { type = "flow", name = Loc.join("ssk_bal_section_", i), direction = "vertical" }
        section.style.vertical_spacing = 0
        section.style.right_padding = gutter
        section.style.top_margin = #items.children > 1 and 8 or 0
        if d.section == "fav" then
          section_header(section, list_w, Loc("balance-favourites"))
        elseif d.section:sub(1, 3) == "fg:" then
          section_header(section, list_w, group_name(g), { set = true, tags = { ssk_ui = "bal_fav_group", gid = g.id } })
        elseif d.section:sub(1, 2) == "g:" then
          section_header(section, list_w, group_name(g),
            not cell_entries and { set = false, tags = { ssk_ui = "bal_fav_group", gid = g.id } })
        elseif nfav > 0 or #empty > 0 then
          section_header(section, list_w, Loc("balance-all-other-items"))
        end
        t = grid(section, "ssk_bal_table", cols, "ssk_striped_rows")
      end
      local favourite = cell_entries and cell_favourites[r.cell_id] == true or not cell_entries and (r.favourite or favs.items[r.key] == true)
      cells[i] = add_row(t, r, g, cols, favourite, cell_rates, force_scope)
      last = d.section
    end
    empty_groups(math.huge)
    if empty_note then
      local caption = Loc("balance-no-items-match-this-view-try-everything")
      if empty_reason == "none" then
        caption = cell_entries and Loc("balance-cell-entry-empty")
          or cell_rates and (cell_ports and cell_rates.ports_empty or cell_rates.empty)
          or Loc("balance-no-measured-activity-or-chest-stock-yet")
      elseif empty_reason == "group" then
        caption = Loc("balance-no-items-in-this-group-right-now")
      end
      local note = text(items, caption)
      if shown > 0 then note.style.top_margin = 8 end
      if cell_capacity then
        note.style.single_line = false
        note.style.maximal_width = list_w - 2 * PAD_X
        note.style.left_margin, note.style.top_margin = PAD_X, PAD_Y
      end
    end
    if limit < #normal then
      -- the one text button: a long-form command centred under the list, as vanilla does
      local more = root.add { type = "flow", direction = "horizontal" }
      more.style.horizontal_align = "center"
      more.style.horizontally_stretchable = true
      more.style.bottom_margin = PAD_X
      more.add { type = "button", caption = Loc("balance-show-200-more"), tags = { ssk_ui = "bal_more" },
        tooltip = Loc("balance-add-the-next-200-matching-rows-to") }
    end
    BU.settings(c, us)
  end
  if cell_capacity then
    fill_cell_summary(root.ssk_bal_summary, counts, activity_counts, cell_entries)
  else
    for _, group in ipairs(SUMMARY_GROUPS) do
      local total = 0
      for _, id in ipairs(group.ids) do total = total + (counts[id] or 0) end
      summary_heads[group.id].caption = Loc("balance-formatted-2", group.color, group.label, string.format("%d", total))
    end
    for id, el in pairs(summaries) do
      local st = Balance.STATUS[id]
      el.caption = Loc("balance-formatted-2", st.color, st.label, string.format("%d", counts[id] or 0))
    end
  end
  local tags = cell_entries and root.tags
  local entry_index = tags and selected_entry(us, tags.visible_keys, tags.visible_cell_ids)
  local readings = tags and (tags.visible_cell_stock or {})
  local readings_changed = false
  for i = 1, shown do
    local r = list[i]
    local v = cell_entries and entry_values(r) or values(r, cell_capacity)
    if not cell_capacity and not r.grid then
      local group = group_of(r.key)
      if favs.items[r.key] or favs.groups[group.id] then
        local warning = warnings and warnings[r.key]
        if warning then v.item = { "", "[img=utility/warning_icon] ", v.item } end
        cells[i].item.tooltip = item_tooltip(r.key, group, warning)
      end
    end
    local selected = cell_entries and entry_index == i
      or r.grid and r == selected_grid
      or not r.grid and not cell_entries and not selected_grid and (us.bal_fx and us.bal_fx.focus or first_material) == r.key
    for _,col in ipairs(cols) do
      if col.id~="focus" then cells[i][col.id].caption=caption(v,col) end
    end
    if cell_entries then
      local index = tostring(i)
      local previous_reading = readings[index]
      if r.stock ~= nil then
        if not previous_reading or previous_reading.stock ~= r.stock or previous_reading.stock_max ~= r.stock_max then
          readings[index] = { key = r.key, stock = r.stock, stock_max = r.stock_max }
          readings_changed = true
        end
      elseif previous_reading then
        readings[index], readings_changed = nil, true
      end
      local help = Loc.join(r.cell_name, " #", tostring(r.cell_id), "\n", item_tooltip(r.key, group_of(r.key)))
      local stock_tip = v.tips and v.tips.stock or CELL_STOCK_HELP
      local stock_help = Loc.join(v.stock_name or Loc("balance-cell-linked-stock"), "  ", linked_stock_caption(v, true), "\n\n", stock_tip)
      if cells[i].stock then
        cells[i].item.tooltip = help
        cells[i].stock.tooltip = stock_help
      else
        cells[i].item.tooltip = Loc.join(help, "\n\n", stock_help)
      end
      local activity = r.activity_status and Balance.STATUS[r.activity_status]
      cells[i].activity.tooltip = activity and Loc.join(activity.label, "\n\n", CELL_ACTIVITY_STATUS_HELP[r.activity_status]) or ""
    elseif r.grid then
      for _, col in ipairs(cols) do
        if col.id ~= "focus" then cells[i][col.id].tooltip = v.tips[col.id] or v.tips.status end
      end
      local actions = cells[i].focus
      -- Keep both click targets selected when their grid resolves from a different pole after a merge.
      local inspect = { ssk_electricity = "inspect", id = r.id, anchor = r.anchor, force = r.force, surface = r.surface,
        selected = selected }
      cells[i].item.tags, actions.ssk_bal_inspect.tags = inspect, inspect
      actions.ssk_bal_fav.tags = { ssk_electricity = "favorite", id = r.id, anchor = r.anchor,
        force = r.force, surface = r.surface }
    elseif cells[i].status then
      cells[i].status.tooltip = status_tooltip(r, cell_rates)
    elseif cell_capacity then
      local help = Loc.join(item_tooltip(r.key, group_of(r.key)), "\n\n", status_tooltip(r, cell_rates))
      local stock_tip = v.tips and v.tips.stock or CELL_STOCK_HELP
      cells[i].item.tooltip = cells[i].stock and help or Loc.join(help, "\n\n", stock_tip)
    end
    cells[i].focus.ssk_bal_inspect.toggled = selected
  end
  if readings_changed then
    tags.visible_cell_stock = readings
    root.tags = tags
  end
  return first_material, tags and tags.visible_cell_ids[1], entry_index and tags.visible_cell_ids[entry_index],
    entry_history_stock(readings, entry_index), selected_grid
end

function BU.refresh_electricity(us)
  local surface = game.surfaces[us.sidx]
  if surface and surface.valid then ElectricityBalance.refresh(surface) end
end

return BU
