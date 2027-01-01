local UI = TREQ("scripts.ui")
local SK = TREQ("scripts.sankey_ui")
local History = TREQ("scripts.history")
local player, us = game.players[1], storage.ui[1]
local saved_mode, saved_breakdown, saved_period, saved_filter = us.bal_mode, us.bal_usage_breakdown, us.period, us.bal_filter
local saved_zero = us.bal_history_from_zero
local previous_build = History.build
local function find(element, predicate)
  if predicate(element) then return element end
  for _, child in ipairs(element.children) do
    local hit = find(child, predicate)
    if hit then return hit end
  end
end
local function named(element, name)
  return assert(find(element, function(e) return e.name == name end), name)
end
local function event(element)
  return { element = element, player_index = player.index }
end
local tooltip_text = LOC
local function objects()
  return storage.canvas[player.index].objs
end

us.tab_id, us.bal_mode, us.bal_usage_breakdown, us.bal_filter, us.period = "balance", "flow", nil, "all", 600
us.bal_history_from_zero = nil
local fx = SK.balance_state(us)
local saved_focus = fx.focus
fx.focus = "item/iron-plate"
local request, data_state, stock_transport_incomplete, receipt_fixture, usage_fixture, fluid_stock
History.build = function(surface, period, key)
  request = { surface, period, key }
  local fluid = key:sub(1, 6) == "fluid/"
  local uses = { ["item/steel-plate"] = 6, other = 2 }
  local details = { ["item/steel-plate"] = 6, ["item/iron-gear-wheel"] = 1, other = 1 }
  if period == 3600000 then
    local last = period * 60
    return { start_tick = 0, end_tick = last, seconds = 0, points = {}, usage_keys = {}, stock_supported = true,
      stock = {
        { tick = last / 2, count = 99, measured = true },
        { tick = last - 1200, count = 111, measured = true },
        { tick = last - 600, count = 222, measured = true },
      } }
  end
  if data_state == "flat" then
    return { start_tick = 0, end_tick = 6000, seconds = 15, bucket_seconds = 15,
      points = { { start_tick = 3000, end_tick = 3900, seconds = 15, made = 40, used = 40, net = 0, uses = {} } },
      usage_keys = {}, stock = {}, stock_supported = true }
  end
  if data_state == "stock-window-edges" then
    return { start_tick = 0, end_tick = 6000, seconds = 0, points = {}, usage_keys = {}, stock_supported = true,
      import_receipts = {{tick = 0, count = 7}, {tick = 6000, count = 8}},
      stock = {
        {tick = -6000, count = 900, measured = true},
        {tick = -250, count = 10, joined = true},
        {tick = 500, count = 20, joined = true},
        {tick = 2600, count = 5},
        {tick = 3400, count = 11, measured = true},
        {tick = 6000, count = 15, measured = true},
        {tick = 6500, count = 33, measured = true},
      } }
  end
  if data_state == "stock-close-labels" then
    local last = period * 60
    return { start_tick = 0, end_tick = last, seconds = 0, points = {}, usage_keys = {}, stock_supported = true,
      stock = {
        { tick = 0, count = 23700, measured = true },
        { tick = last * 0.5, count = 3140000, measured = true },
        { tick = last * 0.52, count = 25900, measured = true },
        { tick = last - 60, count = 3210000, measured = true },
        { tick = last - 30, count = 4680000, measured = true },
      } }
  end
  if data_state then
    return { start_tick = 0, end_tick = 6000, seconds = data_state == "idle" and 100 or 0,
      bucket_seconds = 15, points = {}, usage_keys = {}, stock = {}, stock_supported = true,
      import_receipts = not fluid and receipt_fixture or nil }
  end
  return {
    start_tick = 0, end_tick = 6000, seconds = 50, bucket_seconds = 15,
    points = {
      { start_tick = 3000, end_tick = 3900, seconds = 15, made = 10, used = 8, net = 2, uses = uses, usage_detail = details },
      { start_tick = 3900, end_tick = 4800, seconds = 15, made = 2, used = 4, net = -2,
        uses = { ["item/steel-plate"] = 3, other = 1 },
        usage_detail = { ["item/steel-plate"] = 3, ["item/iron-gear-wheel"] = 0.5, other = 0.5 } },
      { start_tick = 4800, end_tick = 5100, seconds = 5, made = 10, used = 8, net = 2, uses = uses,
        usage_detail = details, partial = true },
      { start_tick = 5100, end_tick = 6000, seconds = 15, made = 2, used = 8, net = -6, uses = uses,
        usage_detail = details },
    },
    usage_keys = usage_fixture or { "item/steel-plate", History.OTHER },
    usage_totals = { ["item/steel-plate"] = 255, ["item/iron-gear-wheel"] = 42.5, other = 42.5 },
    stock_supported = true,
    stock_transport_incomplete = stock_transport_incomplete,
    import_receipts = not fluid and receipt_fixture or nil,
    stock = fluid and (fluid_stock or {}) or {
      { tick = 3000, count = 30, measured = true },
      { tick = 3900, count = 20, measured = false, joined = true },
      { tick = 4800, count = 17, measured = true, joined = true },
      { tick = 5700, count = 15, measured = true },
    },
  }
end

UI.open(player)
local root = player.gui.screen.ssk_main
local table_root = named(root, "ssk_bal_root")
local items = named(table_root, "ssk_bal_items")
local inspector_tabs = named(root, "ssk_balance_inspector_tabs")
assert(inspector_tabs.type == "tabbed-pane")
local flow_slot = named(inspector_tabs.ssk_balance_flow_panel, "ssk_material_slot")
assert(flow_slot.type == "sprite-button" and flow_slot.tags.ssk_picker == "open"
  and flow_slot.tags.current == "item/iron-plate" and flow_slot.sprite == flow_slot.tags.current)
local function select_inspector(index)
  inspector_tabs.selected_tab_index = index
  assert(UI.on_tab_changed(event(inspector_tabs)))
end
select_inspector(2)
assert(us.bal_mode == "history" and request[1] == us.sidx and request[2] == 600 and request[3] == fx.focus)
assert(named(root, "ssk_bal_root") == table_root and named(root, "ssk_bal_items") == items)
local controls = named(root, "ssk_history_controls")
local history_slot = named(controls, "ssk_material_slot")
assert(history_slot.type == flow_slot.type and history_slot.sprite == flow_slot.sprite
  and history_slot.tags.target == flow_slot.tags.target and history_slot.tags.current == flow_slot.tags.current
  and history_slot.style.width == flow_slot.style.width and history_slot.style.height == flow_slot.style.height,
  "Flow and History must use the same material heading")
assert(not find(controls, function(e) return e.type == "radiobutton" end), "all three charts are always shown")
local saved_renderer=us.renderer
assert(named(root,"ssk_history_gui_plot"),"Ordinary History must render in the GUI")
us.renderer="poly"
UI.refresh(player,true)
local camera, stock_camera = named(root, "ssk_history_camera"), named(root, "ssk_history_stock_camera")
local net_camera = named(root, "ssk_history_net_camera")
local history_panel = inspector_tabs.ssk_history_panel
local history_scroll = history_panel.ssk_history_scroll
local flow_panel = inspector_tabs.ssk_balance_flow_panel
local flow_header, history_header = flow_panel.ssk_bar, history_panel.ssk_history_toolbar
assert(history_panel.style.height == flow_panel.style.height and flow_panel.style.padding == 0
  and history_panel.style.padding == 0 and history_header.style.width == flow_header.style.width
  and history_header.style.height == flow_header.style.height,
  "both headers must use the original full-width Flow position and height")
assert(history_scroll.style.width + 2 * history_scroll.style.margin == history_panel.style.width
  and history_scroll.style.height + history_header.style.height + 2 * history_scroll.style.margin
    == history_panel.style.height, "History must inset the charts below its full-width header")
assert(camera.style.width + 2 * history_scroll.ssk_history_body.style.left_margin == history_scroll.style.width,
  "History plots must leave equal gutters on both sides")
assert(camera.style.width == stock_camera.style.width and camera.style.width == net_camera.style.width
  and camera.position[1] == stock_camera.position[1] and camera.position[1] == net_camera.position[1],
  "rate, stock and net charts must align")
local sections = camera.parent.parent.children
assert(sections[1].name == "ssk_history_rate_title" and sections[#sections].name == "ssk_history_stock_note"
  and camera.position[2] < net_camera.position[2] and net_camera.position[2] < stock_camera.position[2],
  "History must show Rate history, Net rate, then Chest stock")
assert(LOC(named(history_panel, "ssk_history_stock_caption").caption) == "Chest stock")
local compact_fraction = (stock_camera.style.height + net_camera.style.height + 84) / us.bal_height
assert(math.abs(compact_fraction - 1 / 3) < 0.02, "stock and net should share a third of the inspector")
local function check_usage_layout(shown)
  local products = named(root, "ssk_history_products")
  assert(products.column_count == 4 and products.style.horizontal_spacing == 8,
    "Consumption entries must fit on one row")
  local available = camera.style.width - (shown - 1) * 8
  local cell_width = math.floor(available / shown)
  local rate_width = math.min(84, math.floor(cell_width * 0.45))
  for i, entry in ipairs(products.children) do
    assert(entry.visible == (i <= shown), "Only current usage slots should appear")
    if entry.visible then
      assert(entry.material_name.style.width == math.max(40, cell_width - rate_width - 4)
        and entry.rate.style.width == rate_width and entry.rate.style.horizontal_align == "right")
    end
  end
  assert(products.style.left_margin + cell_width * shown + (shown - 1) * 8 == camera.style.width,
    "The last usage rate must align with Average used")
end
check_usage_layout(2)
local usage_keys = {"item/steel-plate", "item/iron-gear-wheel", "item/iron-plate", History.OTHER}
for _, count in ipairs({1, 3, 4}) do
  usage_fixture = {table.unpack(usage_keys, 1, count)}
  UI.refresh(player, true)
  check_usage_layout(count)
end
usage_fixture = nil
UI.refresh(player, true)
check_usage_layout(2)
local rate_targets = camera.parent.ssk_history_tooltips.children
local net_targets = net_camera.parent.ssk_history_tooltips.children
local stock_targets = stock_camera.parent.ssk_history_tooltips.children
assert(#rate_targets == 3 and #net_targets == 3, "partial or unrecorded rates have no tooltip")
assert(rate_targets[1].raise_hover_events and net_targets[1].raise_hover_events and stock_targets[1].raise_hover_events,
  "time targets must request Factorio hover events")
local first_tooltip = tooltip_text(rate_targets[1].tooltip)
assert(first_tooltip:find("50s ago to 35s ago\nMade  10 items/s\nUsed  8 items/s\nNet  2 items/s", 1, true))
assert(first_tooltip:find("iron-gear-wheel", 1, true) and first_tooltip:find("Unattributed use  1 items/s", 1, true))
local net_tooltip = tooltip_text(net_targets[2].tooltip)
assert(net_tooltip == tooltip_text(rate_targets[2].tooltip) and net_tooltip:find("Net  -2 items/s", 1, true))
local other_tooltip = tooltip_text(named(root, "ssk_history_use_2").rate.tooltip)
assert(other_tooltip:find("iron-gear-wheel", 1, true) and other_tooltip:find("0.85 items/s", 1, true)
  and not other_tooltip:find("steel-plate", 1, true), "Other must list hidden product uses and rates")
assert(LOC(stock_targets[1].tooltip) == "50s ago\nMeasured stock  30 items"
  and LOC(stock_targets[2].tooltip) == "35s ago\nEstimated stock  20 items")
stock_transport_incomplete = true
UI.refresh(player, true)
stock_targets = stock_camera.parent.ssk_history_tooltips.children
assert(LOC(stock_targets[1].tooltip) == "50s ago\nMeasured stock  30 items")
assert(LOC(stock_targets[2].tooltip):find("items\n\nObserved quantities only; coverage is incomplete", 1, true)
  and LOC(named(root, "ssk_history_stock_note").tooltip):find("coverage is incomplete", 1, true)
  and LOC(named(root, "ssk_history_stock_legend").tooltip):find("coverage is incomplete", 1, true),
  "Incomplete transport accounting must be disclosed on estimates and their legend/note")
stock_transport_incomplete = nil
UI.refresh(player, true)
stock_targets = stock_camera.parent.ssk_history_tooltips.children
assert(not LOC(named(root, "ssk_history_stock_note").tooltip):find("coverage is incomplete", 1, true),
  "Complete stock history retained an old incomplete-accounting warning")
local function hover_bands()
  local bands = {}
  for _, object in ipairs(objects()) do
    if object.k == "rect" and object.a.color[4] == 0.24 and object.visible then bands[#bands + 1] = object end
  end
  return bands
end
assert(#hover_bands() == 0 and UI.on_hover(event(rate_targets[1]), true))
local highlighted = hover_bands()
assert(#highlighted == 3 and highlighted[1].left_top[1] == highlighted[2].left_top[1]
  and highlighted[1].left_top[1] == highlighted[3].left_top[1], "hover must align all three charts")
UI.refresh(player, true)
assert(#hover_bands() == 3, "live refresh must preserve the current hover")
assert(UI.on_hover(event(rate_targets[1]), false) and #hover_bands() == 0)
local polygons, rising_or_falling, positive, negative = 0, 0, 0, 0
local zero = net_camera.position[2] - 4.5 / 32
local stock = {}
for _, o in ipairs(objects()) do
  if o.k == "poly" then polygons = polygons + 1 end
  if o.k == "line" and o.a.gap_length > 0 then
    local dx = o.a.to[1] - o.a.from[1]
    assert(dx > 0, "rate traces must not use vertical steps")
    assert(o.a.color[1] == 1 and o.a.color[2] == 79 / 255, "Used must be bright red")
    if o.a.to[2] ~= o.a.from[2] then rising_or_falling = rising_or_falling + 1 end
  elseif o.k == "line" and o.a.color[1] == 100 / 255 then
    assert(math.max(o.a.from[2], o.a.to[2]) <= zero + 1e-6, "green net segments must stop at zero")
    positive = positive + 1
  elseif o.k == "line" and o.a.color[1] == 1 and o.a.color[2] == 79 / 255 then
    assert(math.min(o.a.from[2], o.a.to[2]) >= zero - 1e-6, "red net segments must stop at zero")
    negative = negative + 1
  end
  if o.k == "rect" and (o.a.color[1] == 181 / 255 or o.a.color[1] == 67 / 255) then stock[#stock + 1] = o.a end
end
assert(polygons == 4 and rising_or_falling >= 4, "Used needs separate filled paths across gaps and smoothed transitions")
assert(positive > 0 and negative > 0, "Net must show green surplus and red deficit")
assert(#stock == 4 and stock[1].right_bottom[1] == stock[2].left_top[1]
  and stock[2].right_bottom[1] == stock[3].left_top[1]
  and stock[3].right_bottom[1] < stock[4].left_top[1], "stock bars share edges only where a rate estimate is available")
for _,bar in ipairs(stock) do if bar.color[1]==181/255 then
  assert(math.abs((bar.right_bottom[1]-bar.left_top[1])*32-6)<1e-6,"Joined measurements must keep the same six-pixel width as isolated scans")
end end
assert(LOC(named(root, "ssk_history_use_1").rate.caption) == "5.1/s" and LOC(named(root, "ssk_history_use_2").rate.caption) == "1.7/s")
local old = objects()
UI.refresh(player, true)
assert(named(root, "ssk_history_controls") == controls and named(root, "ssk_history_camera") == camera)
assert(camera.parent.ssk_history_tooltips.children[1] == rate_targets[1], "refresh must retain hover targets")
assert(named(root, "ssk_bal_items") == items and not old[1].valid, "replace render objects while retaining GUI and scroll state")

local period_picker = assert(find(root, function(e) return e.tags.ssk_ui == "period" end))
period_picker.selected_index = 7
assert(UI.on_selection(event(period_picker)))
assert(LOC(stock_targets[1].tooltip):find("99 items", 1, true) and LOC(stock_targets[2].tooltip):find("222 items", 1, true)
  and not stock_targets[3].visible, "overlapping stock markers must show the newest measurement on their shared pixels")
period_picker.selected_index = 2
assert(UI.on_selection(event(period_picker)))

-- The ordinary Balance History path (without Items options) shows observed
-- imports on stock, including before a stock scan, and reuses aligned hover.
receipt_fixture={{tick=4200,count=37}}
UI.refresh(player,true)
local receipt_target
for _,t in ipairs(stock_camera.parent.ssk_history_tooltips.children) do
  if t.visible and t.tags.import_receipt then assert(not receipt_target);receipt_target=t end
end
assert(receipt_target and receipt_target.tags.count==37 and receipt_target.tags.tick==4200)
assert(LOC(receipt_target.tooltip):find("37",1,true) and LOC(receipt_target.tooltip):find("00:01:10",1,true))
assert(named(root,"ssk_history_import_legend").visible and UI.on_hover(event(receipt_target),true))
assert(#hover_bands()==3,"import hover must align all three Balance plots")
UI.on_hover(event(receipt_target),false)
receipt_fixture={{tick=6000,count=19}}
UI.refresh(player,true)
local at_right
for _,t in ipairs(stock_camera.parent.ssk_history_tooltips.children) do
  if t.visible and t.tags.import_receipt then at_right=t end
end
assert(at_right and at_right.tags.count==19,"a receipt at Now lost its right-edge tooltip")
data_state="receipt-only"
UI.refresh(player,true)
assert(stock_camera.parent.visible and not camera.parent.visible and named(root,"ssk_history_stock_state").visible,
  "a receipt needs a marker even when no stock scan or rate history exists")
receipt_fixture=nil;data_state=nil
UI.refresh(player,true)
assert(not named(root,"ssk_history_import_legend").visible)
for _,t in ipairs(stock_camera.parent.ssk_history_tooltips.children) do
  assert(not t.visible or not t.tags.import_receipt,"refresh retained an old import marker")
end

local all_height = camera.style.height
local checkbox = named(root, "ssk_history_usage")
checkbox.state = false
assert(UI.on_checked(event(checkbox)))
assert(us.bal_usage_breakdown == false and not checkbox.state and net_camera.parent.visible and stock_camera.parent.visible)
assert(not named(root, "ssk_history_uses").visible and named(root, "ssk_history_controls") == controls)
assert(camera.style.height == all_height + 46 and rate_targets[1].style.height == camera.style.height - 33,
  "hiding the usage legend should free room for the rate chart and resize its hover targets")
local used_total = false
for _, o in ipairs(objects()) do
  assert(o.k ~= "poly", "totals must omit product bands")
  used_total = used_total or o.k == "line" and o.a.gap_length > 0
end
assert(used_total, "totals must keep the Used line")
local material_cell = assert(find(table_root, function(e)
  return e.tags.ssk_ui == "bal_material" and e.tags.key ~= fx.focus
end))
assert(UI.on_click(event(material_cell)))
assert(fx.focus == material_cell.tags.key and request[3] == fx.focus and material_cell.valid)
assert(named(root, "ssk_history_controls") == controls and named(root, "ssk_bal_items") == items)

data_state = "flat"
UI.refresh(player, true)
local function rate_limits()
  local bounds = {}
  for _, o in ipairs(objects()) do
    if o.k == "text" and o.a.font == "heading-2" and o.a.target[2] < camera.position[2] + camera.style.height / 64 then
      bounds[#bounds + 1] = tonumber(o.a.text)
    end
  end
  return bounds
end
local y_bounds = rate_limits()
assert(#y_bounds == 2 and y_bounds[1] > 0 and y_bounds[1] < 40 and y_bounds[2] > 40,
  "flat nonzero rates need a fitted Y axis and prominent labels on both bounds")
local start_zero = named(root, "ssk_history_from_zero")
assert(not start_zero.state)
start_zero.state = true
assert(UI.on_checked(event(start_zero)) and us.bal_history_from_zero and rate_limits()[1] == 0)
assert(named(root, "ssk_bal_items") == items and start_zero.valid)

data_state = "warmup"
UI.refresh(player, true)
local rate_state = named(root, "ssk_history_rate_state")
assert(rate_state.visible and LOC(rate_state.caption):find("Collecting", 1, true) and not camera.parent.visible)
data_state = "idle"
UI.refresh(player, true)
assert(rate_state.visible and LOC(rate_state.caption):find("No recorded", 1, true))
data_state = nil

assert(UI.on_click(event({ tags = { ssk_ui = "focus_item", key = "fluid/water" } })))
local fluid_stock_state = named(root, "ssk_history_stock_state")
assert(not stock_camera.parent.visible and fluid_stock_state.visible
  and fluid_stock_state.caption[1] == "production-flow.history-no-completed-tank-stock-scan")
assert(LOC(named(root, "ssk_history_stock_caption").caption) == "Tank stock")
fluid_stock = {{tick=3000, count=75.5, measured=true}, {tick=4200, count=80.75, live=true}}
UI.refresh(player, true)
assert(stock_camera.parent.visible and not fluid_stock_state.visible)
assert(LOC(named(root, "ssk_history_stock_legend").caption):find("Estimated", 1, true))
local fluid_target = assert(find(stock_camera.parent, function(e) return e.tags.stock_sample and e.tags.measured and e.visible end))
local fluid_tip = LOC(fluid_target.tooltip)
assert(fluid_tip:find("75.5 fluid", 1, true) and not fluid_tip:find("items", 1, true))
assert(LOC(named(root, "ssk_history_stock_note").caption):find("80.8 fluid", 1, true))
fluid_stock = nil
select_inspector(1)
assert(us.bal_mode == "flow" and named(inspector_tabs, "ssk_balance_flow_panel").ssk_sp)
assert(fx.focus == "fluid/water" and named(root, "ssk_bal_items") == items)
select_inspector(2)
assert(named(root, "ssk_history_controls") == controls and not checkbox.state and start_zero.state)
old = objects()
local tabs = root.ssk_inner.ssk_tabs
for i, id in ipairs(tabs.tags.ssk_tab_ids) do
  if id == "transfers" then tabs.selected_tab_index = i; break end
end
assert(UI.on_tab_changed(event(tabs)))
assert(us.tab_id == "transfers" and not root.ssk_window_bar.ssk_surface_picker.visible)
assert(not old[1].valid and #objects() == 0, "leaving History clears its render objects")
tabs.selected_tab_index = 1
assert(UI.on_tab_changed(event(tabs)))
assert(us.tab_id == "balance" and root.ssk_window_bar.ssk_surface_picker.visible)
assert(named(root, "ssk_bal_items") == items and named(root, "ssk_history_controls") == controls)
assert(UI.on_click(event({ tags = { ssk_ui = "focus_item", key = "item/iron-plate" } })))
us.renderer="sprites"
UI.refresh(player, true)
local gui_plot = assert(named(root, "ssk_history_gui_plot"))
local target = gui_plot.parent.ssk_history_tooltips.children[1]
local hover = storage.history_hover[player.index]
assert(not gui_plot.parent.ssk_history_camera and #objects() == 0)
assert(UI.on_hover(event(target), true) and hover.bands[1].sprite.visible)
UI.refresh(player, true)
assert(not gui_plot.valid and target.valid and storage.history_hover[player.index].bands[1].sprite.visible,
  "A GUI plot refresh must preserve the active tooltip target and redraw its highlight")
local rate_host, net_host = target.parent.parent, named(root, "ssk_history_net_plot")
local saved_scale = player.display_scale
for _, scale in ipairs({1, 1.25, 1.5}) do
  player.display_scale = scale
  UI.refresh(player, true)
  local function px(x) return math.floor(x * scale) end
  local function check_stroke(host, colors)
    local plot = host.ssk_history_gui_plot
    local targets = host.ssk_history_tooltips.children
    local covered = {}
    for _, wrapper in ipairs(plot.children) do
      local sprite = wrapper.children[1]
      if sprite and colors[sprite.sprite] then
        local left = px(wrapper.style.left_margin)
        for x = left, left + px(sprite.style.width) - 1 do covered[x] = true end
      end
    end
    local first, second, after_gap = targets[1].tags, targets[2].tags, targets[3].tags
    for x = px(first.left), px(second.right) - 2 do
      assert(covered[x], "Recorded buckets have a device-pixel break at scale " .. scale)
    end
    assert(not covered[px((second.right + after_gap.left) / 2)], "The partial bucket must remain a real gap")
  end
  check_stroke(rate_host, {["ssk-plot-history_made"] = true})
  check_stroke(net_host, {["ssk-plot-history_surplus"] = true, ["ssk-plot-history_used"] = true})
end
player.display_scale = saved_scale
local active_mods=script.active_mods
script.active_mods={["space-exploration"]="0.7.64"}
us.renderer="poly"
UI.refresh(player, true)
camera = assert(named(root, "ssk_history_camera"))
assert(camera.parent.children[1] == camera and target.valid,
  "The selected renderer must install a camera beneath retained targets even in Space Exploration")
script.active_mods=active_mods
assert(UI.on_hover(event(target), false) and not storage.history_hover[player.index].bands[1].rect.visible)

local function check_stock_window_edges()
  local host = named(root, "ssk_history_stock_plot")
  local function check(width, bars)
    local left, right = 52, width - 24
    local estimates, measurements, receipts, leading, at_now = 0, 0, 0, false, false
    local gap = left + (right - left) * 0.75
    for _, bar in ipairs(bars) do
      assert(bar.first >= left and bar.last <= right, "Stock paint must stay inside the time axis")
      if bar.kind == "estimated" then
        estimates = estimates + 1
        leading = leading or bar.first == left
        assert(bar.last <= gap or bar.first > gap, "Clipping must preserve the gap between unjoined samples")
      elseif bar.kind == "measured" then
        measurements = measurements + 1
        at_now = at_now or bar.last == right
      else
        receipts = receipts + 1
      end
    end
    assert(estimates == 3 and leading and measurements == 2 and at_now and receipts == 2,
      "Keep the visible portion of a joined estimate and skip out-of-window measurements")
    local hovered_measurements = 0
    for _, target in ipairs(host.ssk_history_tooltips.children) do
      if target.visible and target.tags.measured then hovered_measurements = hovered_measurements + 1 end
    end
    assert(hovered_measurements == 1, "Invisible stock measurements must have no tooltip")
  end

  data_state = "stock-window-edges"
  us.renderer = "sprites"
  UI.refresh(player, true)
  local plot, bars = host.ssk_history_gui_plot, {}
  local kinds = { ["ssk-plot-estimated"] = "estimated", ["ssk-plot-measured"] = "measured", ["ssk-plot-receipt"] = "receipt" }
  for _, wrapper in ipairs(plot.children) do
    local sprite = wrapper.children[1]
    local kind = sprite and kinds[sprite.sprite]
    if kind and (kind ~= "receipt" or sprite.style.height == 4) then
      local first = wrapper.style.left_margin
      bars[#bars + 1] = {kind = kind, first = first, last = first + sprite.style.width}
    end
  end
  check(plot.style.width, bars)

  us.renderer = "poly"
  UI.refresh(player, true)
  local view = host.ssk_history_stock_camera
  local origin = view.position[1] - view.style.width / 64
  bars = {}
  for _, object in ipairs(objects()) do
    local rgb = object.a.color
    local kind = rgb and ({[67/255] = "estimated", [181/255] = "measured", [139/255] = "receipt"})[rgb[1]]
    if object.k == "rect" and kind then
      bars[#bars + 1] = {kind = kind, first = (object.a.left_top[1] - origin) * 32,
        last = (object.a.right_bottom[1] - origin) * 32}
    end
  end
  check(view.style.width, bars)
  data_state = nil
  UI.refresh(player, true)
end

check_stock_window_edges()

local function check_close_stock_labels()
  local saved = us.period
  data_state = "stock-close-labels"
  for _, period in ipairs({60, 600}) do
    us.period = period
    UI.refresh(player, true)
    local view = named(root, "ssk_history_stock_camera")
    local origin_x = view.position[1] - view.style.width / 64
    local origin_y = view.position[2] - view.style.height / 64
    local labels, order = {}, {}
    for _, object in ipairs(objects()) do
      if object.k == "text" then
        local x, y = (object.a.target[1] - origin_x) * 32, (object.a.target[2] - origin_y) * 32
        if x >= 52 and y >= 0 and y < view.style.height - 21 then
          local caption = LOC(object.a.text)
          labels[caption] = {x = x, y = y, alignment = object.a.alignment}
          order[#order + 1] = caption
        end
      end
    end
    assert(table.concat(order, ", ") == "4.68M, 3.14M, 23.7k",
      "Prioritize the newest label and keep labels off nearby taller bars for the " .. period .. "s window")
    assert(labels["4.68M"].x == view.style.width - 26 and labels["4.68M"].alignment == "right"
      and labels["4.68M"].y >= 10)
    assert(labels["23.7k"].x == 54 and labels["23.7k"].alignment == "left")
  end
  us.period, data_state = saved, nil
  UI.refresh(player, true)
end

check_close_stock_labels()
old = objects()
UI.close(player)
assert(not old[1].valid and #objects() == 0, "closing History clears its render objects")

local function check_cell_entry_jump()
  local Balance = TREQ("scripts.balance")
  local CellsUI = TREQ("scripts.cells_ui")
  local Flow = TREQ("scripts.cell_flow")
  local Capacity = TREQ("scripts.cell_capacity")
  local key, first, second = "item/iron-plate", 901, 902
  local saved_plate = rawget(prototypes.item, "iron-plate")
  local material_name = "Iron plate"
  prototypes.item["iron-plate"] = setmetatable({localised_name = {"", material_name}},
    {__index = prototypes.item["iron-plate"]})
  local surface = player.surface
  local saved_rail = storage.cell_rail
  local saved_entries, saved_cells, saved_favourites = Balance.cell_entries, storage.production_cells, storage.cell_favourites
  local saved_cell_history, saved_fill, saved_flow, saved_capacity = History.cell_history, SK.fill, Flow.build, Capacity.rates
  local saved_tick, saved_bin, saved_graph = game.tick, storage.last_bin_id, storage.graph
  local saved_stock, saved_buffer_cells, saved_linked_stock = storage.stock, storage.cell_buffer_cells, Balance.cell_linked_stock
  storage.stock, storage.cell_buffer_cells = {}, {[first]=true}
  local state = {tab_id = "balance", bal_mode = "history", bal_filter = "all", surface = surface.name, period = 600,
    renderer = "gui"}
  storage.ui[player.index], storage.cell_favourites = state, nil
  local function record(id, name)
    return {id = id, name = name, surface_index = surface.index, display_item = key, members = {}, positions = {},
      ports = {inputs = {}, outputs = {[key] = true}}}
  end
  local records = {[first] = record(first, "First smelter"), [second] = record(second, "Second smelter")}
  local input, intermediate, additional, child = "item/iron-ore", "item/iron-gear-wheel", "fluid/water", 903
  records[second].ports.inputs[input], records[second].ports.inputs[key] = true, true
  records[second].ports.outputs[additional] = true
  records[second].display_item = additional
  records[second].members[10] = {valid = true, type = "assembling-machine", get_recipe = function() return {name = "history-fixture"} end}
  records[child] = record(child, "Subdivision")
  records[child].parent_id, records[child].display_item = first, nil
  storage.graph.recipes["history-fixture"] = { ingredients = {{key = key}}, products = {{key = intermediate}} }
  local second_stock, live_reads = 55, 0
  local cell_stock = {}
  Balance.cell_linked_stock = function(record, material)
    live_reads = live_reads + 1
    if record.id == second and material == key then return second_stock end
  end
  storage.production_cells = {records = records, drafts = {}, next_id = child + 1, children = {[first] = {child}}}
  Balance.cell_entries = function(sidx, period, measured)
    assert(sidx == surface.index and period == 600 and measured == (not state.bal_cell_full_speed))
    return {
      {key = key, cell_id = first, cell_name = "First smelter", prod = 2, input_count = 1, activity_status = "limited",
        stock = 0, stock_max = 120},
      {key = key, cell_id = second, cell_name = "Second smelter", prod = 3, input_count = 1, stock = second_stock},
    }
  end
  local cell_calls, cell_request, flow_request, cell_material, exclusive = 0
  History.cell_history = function(period, material, record, options)
    assert(period == 600 and records[record.id] == record and record.surface_index == surface.index)
    cell_calls, cell_request, cell_material, exclusive = cell_calls + 1, record, material, options and options.exclusive
    local made = record.id == first and 17 or 29
    return { start_tick = 0, end_tick = 6000, seconds = 15, bucket_seconds = 15, usage_keys = {}, usage_totals = {},
      points = {{start_tick = 3000, end_tick = 3900, seconds = 15, made = made, used = 1, net = made - 1, uses = {}}},
      stock = cell_stock[record.id] or {}, stock_supported = storage.cell_buffer_cells[record.id] == true }
  end
  SK.fill = function(p, panel, chart, width, height, full, auto, source, ...)
    if panel.name == "ssk_balance_flow_panel" then flow_request = {chart.sidx, chart.period, chart.focus, source} end
    return saved_fill(p, panel, chart, width, height, full, auto, source, ...)
  end

  UI.open(player, {width = 1800, height = 1000})
  local window = player.gui.screen.ssk_main
  local function action(name, id)
    return find(window, function(e) return e.tags.ssk_ui == name and (not id or e.tags.cell_id == id) end)
  end
  local function set_option(name, value)
    local option = assert(action(name))
    option.state = value
    assert(UI.on_checked(event(option)))
  end
  local function inspector_tabs()
    return named(window, "ssk_balance_inspector_tabs")
  end
  local function inspector_panel()
    local tabs = inspector_tabs()
    return state.bal_mode == "history" and tabs.ssk_history_panel or tabs.ssk_balance_flow_panel
  end
  local function heading()
    return named(inspector_panel(), "ssk_material_heading")
  end
  local function jump_button()
    local jump = heading().ssk_jump_to_cells
    return jump and jump.visible and jump
  end
  local function expect_entry_jump(id)
    local material = heading()
    local slot, jump = material.ssk_material_slot, assert(jump_button())
    assert(slot.sprite == key and jump.tags.cell_id == id and jump.tags.key == key)
    assert(LOC(jump.tooltip):find(records[id].name .. " #" .. id, 1, true))
    local title = assert(material.ssk_material_name)
    local expected = records[id].name .. " #" .. id
    assert(LOC(title.caption) == "Cell: " .. expected, "The inspector must identify the selected cell")
    local tooltip = LOC(title.tooltip)
    assert(tooltip:find(expected, 1, true) and tooltip:find(material_name, 1, true))
    local i = title.get_index_in_parent()
    assert(material.children[i - 1] == slot and material.children[i + 1] == jump,
      "The cell name and ID belong between the output icon and the Jump to Cells button")
    return material, jump
  end
  local function expect_two_tabs()
    local tabs = inspector_tabs()
    assert(#tabs.tabs == 2 and tabs.tabs[1].tab == tabs.ssk_balance_flow_tab and tabs.tabs[2].tab == tabs.ssk_balance_history_tab)
    assert(LOC(tabs.ssk_balance_flow_tab.caption) == "Flow" and LOC(tabs.ssk_balance_history_tab.caption) == "History")
    assert(not tabs.ssk_balance_cell_history_tab and not tabs.ssk_balance_cell_history_panel)
    return tabs
  end
  local function expect_surface_flow(id)
    local material, jump = expect_entry_jump(id)
    local tabs = expect_two_tabs()
    assert(state.bal_mode == "flow" and tabs.selected_tab_index == 1)
    assert(LOC(tabs.ssk_balance_flow_tab.tooltip):find("entire selected surface", 1, true))
    assert(jump.type == "sprite-button" and jump.spec.style == "tool_button" and jump.style.width == 28 and jump.style.height == 28)
    local prompt = material.ssk_material_prompt
    assert(prompt.visible and LOC(prompt.caption) == "Surface · " .. material_name)
    assert(flow_request[1] == surface.index and flow_request[2] == 600 and flow_request[3] == key and not flow_request[4])
  end
  local function expect_linked_storage(panel, id, amount)
    local measured = cell_stock[id] ~= nil
    local linked = storage.cell_buffer_cells[id] or amount ~= nil
    local legend = named(panel, "ssk_history_stock_legend")
    assert(legend.visible == measured and not named(panel, "ssk_history_import_legend").visible)
    assert(LOC(named(panel, "ssk_history_stock_caption").caption) == "Linked stock")
    local stock, plot = named(panel, "ssk_history_stock_state"), named(panel, "ssk_history_stock_plot")
    local note = named(panel, "ssk_history_stock_note")
    assert(note.visible and stock.visible == not measured and plot.visible == measured)
    if measured then
      local legend_text = LOC(legend.caption)
      assert(legend_text:find("[color=#b5cbde]■[/color] Measured", 1, true)
        and legend_text:find("[color=#436a7e]■[/color] Estimated", 1, true))
      local _, now_count = legend_text:gsub("Now:", "")
      assert(now_count == (amount and 1 or 0) and (not amount or legend_text:find("Now: " .. amount, 1, true)))
      assert(note.caption[1] == "production-flow.history-linked-stock-measured-note"
        and LOC(note.caption):find("recorded cell rates and linked train visits", 1, true))
      assert(not LOC(note.caption):find("Now:", 1, true))
      local tip = LOC(note.tooltip)
      assert(tip:find("Belt, bot, and pipe transfers outside linked train stops", 1, true)
        and tip:find("Each scan resets the baseline", 1, true) and LOC(legend.tooltip) == tip)
    else
      assert(LOC(stock.caption) == (linked and "Now: " .. (amount or "—") or "No linked buffers"))
      assert(note.caption[1] == "production-flow.history-linked-stock-" .. (linked and "next-scan" or "link-buffers"))
    end
    assert(note.parent == stock.parent and note.get_index_in_parent() == stock.get_index_in_parent() + 1)
  end
  local function expect_cell_history(id)
    local tabs = expect_two_tabs()
    assert(state.bal_mode == "history" and tabs.selected_tab_index == 2)
    assert(tabs.ssk_balance_history_tab.tooltip[1] == "production-flow.balance-cell-history-help")
    assert(cell_request == records[id] and not request and not flow_request, "Cell history must query only the selected cell")
    expect_entry_jump(id)
    local panel = inspector_panel()
    local caption = named(panel, "ssk_history_rate_caption")
    local expected = "Cell #" .. id .. " · [item=iron-plate] " .. material_name
    assert(LOC(caption.caption) == expected and LOC(caption.tooltip):find(expected, 1, true) == 1,
      "The Cell history chart must identify the selected cell and output")
    local made = id == first and 17 or 29
    assert(LOC(named(panel, "ssk_history_summary").caption) == LOC({"production-flow.history-made-s-used-s-net-s",
      tostring(made), "1", "+", tostring(made - 1)}))
    expect_linked_storage(panel, id, id == first and "0 / 120" or second_stock and tostring(second_stock))
  end
  local function expect_surface_history()
    local tabs = expect_two_tabs()
    assert(state.bal_mode == "history" and tabs.selected_tab_index == 2)
    assert(tabs.ssk_balance_history_tab.tooltip[1] ~= "production-flow.balance-cell-history-help")
    local rate_caption = named(tabs.ssk_history_panel, "ssk_history_rate_caption")
    assert(rate_caption.caption[1] ~= "production-flow.balance-cell-history-heading")
  end
  local function change_inspector(index)
    local tabs = inspector_tabs()
    tabs.selected_tab_index = index
    assert(UI.on_tab_changed(event(tabs)))
  end
  local function expect_flow_controls(split)
    local panel = inspector_tabs().ssk_balance_flow_panel
    local main = heading().parent
    local actions = named(panel.ssk_bar, "ssk_toolbar_actions")
    local action_row = actions.parent
    if split then
      assert(action_row.parent == main.parent and action_row.get_index_in_parent() > main.get_index_in_parent(),
        "Narrow Flow Entries must put the actions below the cell name")
      assert(heading().ssk_material_name.style.maximal_width >= 180, "The cell name and ID must have room in narrow Flow")
      assert(panel.ssk_bar.style.height >= main.style.height + action_row.style.height,
        "The chart must reserve space for both toolbar rows")
    else
      assert(action_row == main, "Wide or ordinary Flow must keep the actions alongside the heading")
    end
    if state.bal_cell_entries then assert(actions.ssk_machine_action.enabled and actions.ssk_rate_card_action.enabled) end
    return assert(actions.ssk_chart_settings)
  end

  assert(not jump_button(), "Regular Balance has no cell identity to jump to")
  expect_surface_history()
  assert(UI.on_click(event(named(window, "ssk_bal_settings"))))
  set_option("bal_cell_capacity", true)
  SK.balance_state(state).focus, request = key, nil
  UI.refresh(player)
  assert(not jump_button(), "Aggregate Cells Balance has no cell identity to jump to")
  expect_surface_history()
  assert(request and request[1] == surface.index and request[2] == 600 and request[3] == key)
  change_inspector(1)
  request, flow_request = nil, nil
  assert(UI.on_click(event(named(window, "ssk_bal_settings"))))
  set_option("bal_cell_entries", true)
  assert(state.bal_cell_entries and not state.bal_cell_capacity and not action("bal_cell_ports").enabled)
  assert(action("bal_cell_full_speed").enabled and not action("bal_cell_full_speed").state)
  assert(jump_button().tags.cell_id == first and state.bal_entry_cell_id == first)
  expect_surface_flow(first)
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  assert(state.bal_entry_cell_id == second)
  expect_surface_flow(second)
  expect_flow_controls(false)
  assert(UI.on_click(event(action("bal_cell_entry", first))))
  expect_surface_flow(first)
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  assert(cell_calls == 0 and not request, "Flow must not query Balance History")

  assert(UI.on_click(event(action("bal_cell_entry_fav", first))))
  assert(CellsUI.favourites(player)[first] and state.bal_entry_cell_id == second and jump_button().tags.cell_id == second,
    "Starring one smelter must preserve selection of another smelter with the same output")
  request, flow_request = nil, nil
  change_inspector(2)
  expect_cell_history(second)

  local function expect_auto_refresh(reason)
    local before = cell_calls
    UI.refresh(player, true)
    assert(cell_calls == before + 1, reason)
    UI.refresh(player, true)
    assert(cell_calls == before + 1, "An unchanged auto refresh must skip rebuilding")
  end
  storage.cell_rail = {serial = 1}
  expect_auto_refresh("A completed train visit must refresh Balance Cell History")
  storage.production_cells.revision = 1
  expect_auto_refresh("A cell edit must refresh Balance Cell History")

  local legacy_tabs = inspector_tabs()
  local legacy_tab = legacy_tabs.add {type = "tab", name = "ssk_balance_cell_history_tab"}
  local legacy_panel = legacy_tabs.add {type = "frame", name = "ssk_balance_cell_history_panel"}
  legacy_tabs.add_tab(legacy_tab, legacy_panel)
  legacy_tabs.selected_tab_index, state.bal_mode = 3, "cell_history"
  UI.refresh(player)
  assert(inspector_tabs() == legacy_tabs and not legacy_tab.valid and not legacy_panel.valid)
  expect_cell_history(second)

  assert(UI.on_click(event(action("bal_cell_entry", first))))
  expect_cell_history(first)
  assert(UI.on_click(event(named(window, "ssk_bal_settings"))))
  set_option("bal_cell_full_speed", true)
  expect_cell_history(first)
  set_option("bal_cell_full_speed", false)
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  expect_cell_history(second)
  second_stock = nil
  UI.refresh(player, true)
  expect_cell_history(second)
  second_stock = 55
  UI.refresh(player, true)
  expect_cell_history(second)
  local balance_calls = cell_calls
  cell_stock[second] = {{tick=3600, count=25, measured=true, boundary=true},
    {tick=6000, count=31, live=true, joined=true}}
  storage.stock[1] = {tick=game.tick, s={}}
  UI.refresh(player, true)
  assert(cell_calls == balance_calls + 1, "A new stock scan must invalidate the Balance inspector")
  expect_cell_history(second)
  local filter = action("bal_filter")
  filter.selected_index = 4
  local calls_before = cell_calls
  assert(UI.on_selection(event(filter)) and not jump_button() and state.bal_entry_cell_id == second)
  expect_surface_history()
  assert(cell_calls == calls_before)
  local rate_caption = named(inspector_panel(), "ssk_history_rate_caption")
  assert(request and request[1] == surface.index and request[2] == 600 and request[3] == key
    and LOC(rate_caption.caption):find("Surface", 1, true))
  assert(named(inspector_panel(), "ssk_history_stock_legend").visible)
  request = nil
  filter = action("bal_filter")
  filter.selected_index = 1
  assert(UI.on_selection(event(filter)) and jump_button().tags.cell_id == second)
  UI.refresh(player, true)
  assert(jump_button().tags.cell_id == second, "An automatic refresh must retain the selected cell ID")

  records[second].surface_index = surface.index + 1
  assert(UI.on_click(event(jump_button())))
  assert(state.tab_id == "balance" and not state.bal_entry_cell_id and not jump_button(), "A stale row must not jump to another cell")
  records[second].surface_index = surface.index
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  request, flow_request = nil, nil
  expect_cell_history(second)
  Flow.build = function() error("Opening Cells History must not build Flow") end
  Capacity.rates = function() error("Opening Cells History must not calculate capacity") end
  game.tick, storage.last_bin_id = 1200, 19
  assert(UI.on_click(event(jump_button())))
  local tabs = window.ssk_inner.ssk_tabs
  assert(state.tab_id == "cells" and tabs.tags.ssk_tab_ids[tabs.selected_tab_index] == "cells")
  assert(state.cells.selected == second and state.cells.view == "history" and not player.gui.screen.ssk_cells)
  assert(state.surface == surface.name and state.sidx == surface.index)
  local cell_views = named(tabs.content_cells, "ssk_cell_views")
  local panel = cell_views.ssk_cell_history
  local function dropdown() return named(panel, "ssk_cell_history_material") end
  local function rate_plot() return named(panel, "ssk_history_rate_plot").ssk_history_gui_plot end
  assert(cell_views.ssk_cell_history_tab.enabled and cell_views.tags.view_ids[cell_views.selected_tab_index] == "history")
  assert(cell_request == records[second] and cell_material == key and exclusive == false)
  assert(CellsUI.selected_history_material(state.cells) == key)
  assert(table.concat(dropdown().tags.materials, ",") == table.concat({additional, key, input, intermediate}, ","))
  assert(dropdown().type == "drop-down" and dropdown().selected_index == 2)
  expect_linked_storage(panel, second, "55")
  storage.cell_rail.serial = 2
  expect_auto_refresh("A completed train visit must refresh Cells History")
  storage.production_cells.revision = 2
  expect_auto_refresh("A cell edit must refresh Cells History")
  local reads_before = live_reads
  second_stock = 56
  for _ = 1, 3 do UI.refresh(player, true) end
  assert(live_reads == reads_before, "Fresh Cells History must skip live inventory reads")
  expect_linked_storage(panel, second, "55")
  storage.cell_rail.serial = storage.cell_rail.serial + 1
  UI.refresh(player, true)
  assert(live_reads == reads_before + 1, "A completed train visit must read live stock once")
  expect_linked_storage(panel, second, "56")
  cell_stock[second], second_stock = nil, nil
  UI.refresh(player, false)
  expect_linked_storage(panel, second)
  second_stock = 56
  cell_stock[second] = {{tick=3600, count=24, measured=true, boundary=true}}
  storage.stock[2] = {tick=game.tick + 1, s={}}
  UI.refresh(player, true)
  expect_linked_storage(panel, second, "56")
  cell_stock[second] = nil
  assert(not find(panel, function(e) return e.name == "ssk_material_slot" end))
  state.cells.mode, state.cells.chart.live = "capacity", false
  assert(window.ssk_window_bar.ssk_period_picker.enabled and window.ssk_window_bar.ssk_history.visible)
  dropdown().selected_index = 4
  assert(UI.on_selection(event(dropdown())) and cell_material == intermediate)
  assert(state.cells.history.materials[second] == intermediate)
  local plot = assert(rate_plot())
  calls_before = cell_calls
  UI.refresh(player, true)
  assert(cell_calls == calls_before and rate_plot() == plot)
  game.tick, storage.last_bin_id = 1260, 20
  UI.refresh(player, true)
  assert(cell_calls == calls_before and rate_plot() == plot, "An early fine bin must not redraw a coarse chart")
  game.tick, storage.last_bin_id = 1620, 26
  UI.refresh(player, true)
  assert(cell_calls == calls_before + 1 and not plot.valid, "Throttle expiry must redraw even within one bucket")
  plot, calls_before = rate_plot(), cell_calls
  game.tick, storage.last_bin_id = 1800, 29
  UI.refresh(player, true)
  assert(cell_calls == calls_before + 1 and not plot.valid, "A new bucket must redraw before the throttle expires")
  calls_before = cell_calls
  UI.refresh(player)
  assert(cell_calls == calls_before + 1, "An explicit refresh must redraw an unchanged chart")
  local function check_history_option(name, field)
    local option = named(panel, name)
    option.state = not option.state
    local expected = option.state
    assert(UI.on_checked(event(option)) and state[field] == expected)
  end
  check_history_option("ssk_history_usage", "bal_usage_breakdown")
  check_history_option("ssk_history_from_zero", "bal_history_from_zero")
  local scroll = named(tabs.content_cells, "ssk_cell_list_scroll")
  local selected = scroll.ssk_cell_list_line.ssk_cell_list.selected_index
  assert(state.cells.nav_rows[selected].id == second and scroll.last_scroll_target == scroll.ssk_cell_list_line.ssk_cell_list_actions.children[selected])
  CellsUI.navigate(state.cells, child)
  UI.refresh(player)
  assert(cell_views.ssk_cell_history_tab.enabled and cell_request == records[child] and cell_material == key)
  assert(panel.ssk_cell_history_bar.ssk_cell_trail.children[3].tags.cell_id == first)
  CellsUI.navigate(state.cells, second)
  UI.refresh(player)
  assert(cell_material == intermediate and state.cells.history.materials[child] == key)
  records[second].members[10].get_recipe = function() return nil end
  UI.refresh(player, true)
  assert(cell_material == additional and CellsUI.selected_history_material(state.cells) == additional,
    "Removing the active recipe must select the cell's configured display material")
  Flow.build, Capacity.rates = saved_flow, saved_capacity
  CellsUI.navigate(state.cells, nil)
  calls_before = cell_calls
  UI.refresh(player)
  assert(not cell_views.ssk_cell_history_tab.enabled and not state.cells.view and cell_views.selected_tab_index == 1)
  assert(cell_calls == calls_before and not CellsUI.selected_history_material(state.cells) and not storage.history_hover[player.index])
  tabs.selected_tab_index = 1
  assert(UI.on_tab_changed(event(tabs)) and jump_button().tags.cell_id == second)
  expect_cell_history(second)

  calls_before = cell_calls
  player.gui.screen.add {type = "frame", name = "ssk_material_picker", tags = {target = "balance"}}
  assert(UI.on_selection(event({tags = {ssk_picker = "pick", key = key}})))
  assert(SK.balance_state(state).focus == key and not state.bal_entry_cell_id and not jump_button(),
    "Free material selection must clear cell identity even when the material did not change")
  expect_surface_history()
  assert(cell_calls == calls_before)
  assert(LOC(heading().ssk_material_name.caption) == material_name)
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  state.bal_mode = "flow"
  UI.open(player, {width = 1100, height = 620})
  window = player.gui.screen.ssk_main
  expect_surface_flow(second)
  local settings = expect_flow_controls(true)
  assert(UI.on_click(event(settings)) and inspector_tabs().ssk_balance_flow_panel.ssk_settings,
    "The Chart settings button must work from the lower row")
  assert(UI.on_click(event(expect_flow_controls(true))) and not inspector_tabs().ssk_balance_flow_panel.ssk_settings)
  request, flow_request = nil, nil
  change_inspector(2)
  expect_cell_history(second)
  records[second].ports.outputs[key] = nil
  calls_before = cell_calls
  UI.refresh(player, true)
  expect_surface_history()
  assert(cell_calls == calls_before, "Removing the configured output must invalidate Cell history")
  records[second].ports.outputs[key] = true
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  request, flow_request = nil, nil
  expect_cell_history(second)
  assert(UI.on_click(event(named(window, "ssk_bal_settings"))))
  set_option("bal_cell_capacity", true)
  expect_surface_history()
  assert(not jump_button(), "The cell identity must clear when switching to aggregate Cells Balance")
  set_option("bal_cell_capacity", false)
  change_inspector(1)
  expect_flow_controls(false)
  UI.open(player, {width = 1800, height = 1000})
  window = player.gui.screen.ssk_main
  local title = heading().ssk_material_name
  assert(not jump_button() and title and not LOC(title.caption):find("smelter #", 1, true),
    "The cell identity must not carry over to the regular Balance heading")
  state.bal_cell_entries = true
  SK.balance_state(state).focus = key
  UI.refresh(player)
  assert(UI.on_click(event(action("bal_cell_entry", second))))
  assert(UI.on_click(event(assert(jump_button()))))
  assert(state.tab_id == "cells" and state.cells.selected == second and state.cells.view == nil)
  UI.close(player)
  prototypes.item["iron-plate"] = saved_plate
  storage.cell_rail = saved_rail
  storage.ui[player.index], storage.production_cells, storage.cell_favourites = us, saved_cells, saved_favourites
  Balance.cell_entries = saved_entries
  game.tick, storage.last_bin_id = saved_tick, saved_bin
  saved_graph.recipes["history-fixture"] = nil
  History.cell_history, SK.fill = saved_cell_history, saved_fill
  storage.stock, storage.cell_buffer_cells, Balance.cell_linked_stock = saved_stock, saved_buffer_cells, saved_linked_stock
end

check_cell_entry_jump()
History.build = previous_build
us.bal_mode, us.bal_usage_breakdown, us.period, us.bal_filter, fx.focus =
  saved_mode, saved_breakdown, saved_period, saved_filter, saved_focus
us.bal_history_from_zero = saved_zero
us.renderer=saved_renderer
UI.open(player)
print("BALANCE HISTORY UI OK: retained list, controls, aligned axes, measured and estimated rendering, and cleanup")
