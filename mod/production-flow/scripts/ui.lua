local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
local Cells = require("scripts.cells")
local CellsUI = require("scripts.cells_ui")
local CellIntervalUI = require("scripts.cell_train_interval_ui")
local RailUI = require("scripts.cell_rail_ui")
local CellOutlines = require("scripts.cell_outlines")
-- Toolbar button (top left, shortcut bar, both or none) + main window.
-- Tabs: Balance · Focus · Cells · Full Sankey · Transfers.

local mod_gui = require("mod-gui")
local SHORTCUT = require("shared.window_shortcut")
local Sampler = require("scripts.sampler")
local SK = require("scripts.sankey_ui")
local BalanceUI = require("scripts.balance_ui")
local Balance = require("scripts.balance")
local CellFlow = require("scripts.cell_flow")
local PowerFlow = require("scripts.cell_power_flow")
local ElectricityCharts = require("scripts.electricity_charts")
local ElectricityBalance = require("scripts.electricity_balance")
local Su = require("scripts.surfaces")
local Help = require("scripts.help_ui")
local MaterialPicker = require("scripts.material_picker")
local MachineStatus = require("scripts.machine_status_ui")
local Watch = require("scripts.watch")
local Canvas = require("scripts.canvas")
local HistoryUI = require("scripts.history_ui")
local RateCard = require("scripts.rate_card_ui")
local TransfersUI = require("scripts.transfers_ui")
local Transfers = require("scripts.transfers")
local SERockets = require("scripts.se_rockets")
local SELogisticsUI = require("scripts.se_logistics_ui")
local TransportHistoryUI = require("scripts.transport_history_ui")
local TransferPanels = require("scripts.se_transfer_panels")
local Export = require("scripts.export")
local ExportUI = require("scripts.export_ui")

local UI = {}
local TAB_CAPTIONS = { balance = Loc("ui-balance"), focus = Loc("ui-focus"), cells = Loc("cells-tab"), sankey = Loc("ui-full-sankey"), transfers = Loc("help-transfers") }
local WIN = "ssk_main"
-- A closed window stays hidden this long, so reopening it needs no new chart.
local HIDDEN_TICKS = 60 * 60
local DISPLAY_RESIZE_DEBOUNCE_TICKS = 10
local THUMBS = {x="ssk_scroll_thumb_x", y="ssk_scroll_thumb_y"}
local sync_scroll_thumbs

-- The open window. A closed one can still exist, hidden, until it expires.
local function window(player)
  local f = player.gui.screen[WIN]
  if f and f.valid and f.visible ~= false then return f end
end

local function clear_scroll_thumbs(player)
  for _,name in pairs(THUMBS) do
    local thumb = player.gui.screen[name]
    if thumb then thumb.destroy() end
  end
end
-- The native window uses 12 px per side around the tab pane, and each tab keeps
-- 12 px between its panels and the pane's border on every side (TAB_PAD_X here,
-- TAB_PAD_Y above and below), so lists and charts never touch the outer border.
local TAB_PAD_X = 12
local WINDOW_SIDE_CHROME = 24 + 2 * TAB_PAD_X
-- At 16:9 this leaves room for the fixed headers and shipment table columns.
local MIN_WINDOW_WIDTH = 880
-- Compact Transfers can scroll, but still needs room for its tabs and viewport.
local MIN_SAFE_WINDOW_WIDTH = 396

local function visible_tabs()
  local list = { "balance", "focus", "cells", "sankey" }
  if Transfers.available() or SERockets.available() then list[#list + 1] = "transfers" end
  return list
end

local function release_chart_zoom(player)
  local guards = storage.chart_wheel_zoom
  local guard = guards and guards[player.index]
  if not guard then return end
  player.set_zoom_limits(guard.controller, guard.limits)
  guards[player.index] = nil
  if not next(guards) then storage.chart_wheel_zoom = nil end
end

local function hold_chart_zoom(player)
  -- Non-consuming custom wheel inputs arrive before the game's zoom action.
  -- Hold the current zoom until that action has passed, without blocking wheel
  -- bindings elsewhere or changing the chart's clipping and drag surfaces.
  local index, controller = player.index, player.controller_type
  local guards = storage.chart_wheel_zoom
  local guard = guards and guards[index]
  if guard and guard.controller ~= controller then
    release_chart_zoom(player)
    guard = nil
  end
  if not guard then
    local zoom, limits = player.zoom, player.zoom_limits
    guard = {controller=controller, limits=limits}
    storage.chart_wheel_zoom = storage.chart_wheel_zoom or {}
    storage.chart_wheel_zoom[index] = guard
    player.zoom_limits = {closest={zoom=zoom}, furthest={zoom=zoom}, furthest_game_view=limits.furthest_game_view}
  end
  guard.tick = game.tick
end

function UI.release_chart_zoom(tick)
  local guards = storage.chart_wheel_zoom
  if not guards then return end
  for index, guard in pairs(guards) do
    if guard.tick < tick then
      local player = game.get_player(index)
      if player then release_chart_zoom(player) else guards[index] = nil end
    end
  end
  if not next(guards) then storage.chart_wheel_zoom = nil end
end

local function normalize_balance_mode(us)
  us.bal_mode = (us.bal_mode == "history" or us.bal_mode == "cell_history") and "history" or "flow"
end

local function ustate(pi)
  storage.ui = storage.ui or {}
  local s = storage.ui[pi]
  if not s then
    s = { tab_id = "balance" }
    storage.ui[pi] = s
  end
  if not s.tab_id then s.tab_id = "balance" end
  normalize_balance_mode(s)
  if not s.readability_defaults then
    s.view, s.tier_mode = "detail", "depth"
    s.lines, s.layout, s.sel = "curves", "clean", nil
    s.tier_lo, s.tier_hi = nil, nil
    s.readability_defaults = true
  end
  -- Startup selection supersedes chart renderer preferences saved by earlier versions.
  local renderer = settings.startup["ssk-chart-renderer"].value == "gui" and "sprites" or "poly"
  if s.startup_renderer ~= renderer then
    s.renderer, s.startup_renderer = renderer, renderer
    if s.fx then s.fx.renderer = renderer end
    if s.bal_fx then s.bal_fx.renderer = renderer end
    if s.bal_elec_fx then s.bal_elec_fx.renderer = renderer end
  end
  -- Existing saves may already have applied the startup renderer to the other charts.
  if s.bal_cell_power_fx then s.bal_cell_power_fx.renderer = renderer end
  -- Replace the unpublished grouped default once. Later explicit grouping
  -- choices survive reopening the window and loading the save.
  if not s.plain_names_default then
    s.view, s.collapsed, s.overview_open = "detail", {}, {}
    s.layout_snapshot, s.auto_rank, s.sel = nil, nil, nil
    s.plain_names_default = true
  end
  -- Preserve established periods and map an explicit legacy Recent selection
  -- to the new shortest period. New windows still default to 10 minutes.
  if not s.period_default_10m then
    if not s.period or s.period == 0 then s.period = Sampler.DEFAULT_PERIOD end
    s.period_default_10m = true
  end
  if s.period == 0 then s.period = Sampler.PERIODS[1] end
  if s.period == nil then s.period = Sampler.DEFAULT_PERIOD end
  return s
end

---------------------------------------------------------------------------
-- toolbar button
---------------------------------------------------------------------------
-- mod_gui.get_button_flow creates its frame when missing, so look it up directly.
-- Other mods share that frame: drop it only when our button was the last one.
local function remove_top_button(player)
  local top = player.gui.top
  local frame = top.mod_gui_top_frame
  local flow = top.mod_gui_button_flow or (frame and frame.mod_gui_inner_frame)
  local button = flow and flow.ssk_toggle
  if not button then return end
  button.destroy()
  if frame and flow.parent == frame and #flow.children == 0 and #frame.children == 1 then frame.destroy() end
end

local function sync_shortcut(player)
  if player.set_shortcut_toggled then player.set_shortcut_toggled(SHORTCUT, UI.is_open(player)) end
end

function UI.ensure_button(player)
  local setting = player.mod_settings["ssk-button-placement"]
  local placement = setting and setting.value or "top-left"
  if placement == "top-left" or placement == "both" then
    local flow = mod_gui.get_button_flow(player)
    local old = flow.ssk_toggle
    local index = old and old.get_index_in_parent()
    if old then old.destroy() end
    flow.add { type = "sprite-button", name = "ssk_toggle", sprite = "ssk-icon", enabled = true, index = index,
               style = mod_gui.button_style, tooltip = Loc("ui-production-flow") }
  else
    remove_top_button(player)
  end
  if not player.set_shortcut_available then return end
  local in_bar = placement == "shortcut-bar" or placement == "both"
  if in_bar then
    -- Unlocking docks the shortcut. Availability is per player, so teammates who
    -- did not choose it can only see it greyed out.
    local unlock = player.force.technologies[SHORTCUT]
    if unlock and not unlock.researched then unlock.researched = true end
  end
  player.set_shortcut_available(SHORTCUT, in_bar)
  sync_shortcut(player)
end

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------
-- single-line by default; wrap = true for long free text (needs a maximal_width to wrap at)
local function label(parent, caption, style, wrap)
  local hint = style == "info_label"
  if hint then style = nil end
  local l = parent.add { type = "label", caption = caption, style = style }
  -- same small grey hint text as the Balance and chart toolbars
  if hint then
    l.style.font = "default-small"
    l.style.font_color = { 0.65, 0.65, 0.65 }
  end
  if wrap then
    l.style.single_line = false
    l.style.maximal_width = 1400
  end
  return l
end

-- one surface at a time, never combined: the chosen one, else where the player stands
local function sidx_for(player, us)
  local sf = us.surface and game.surfaces[us.surface]
  return sf and sf.index or player.surface.index
end

local function scope_caption(player, us)
  return Su.rich(game.surfaces[sidx_for(player, us)])
end

-- Surfaces with crafting activity or measured chest stock, busiest machines first.
local function surface_choices(selected, force)
  local force_data = ForceScope.data()
  local n = {}
  for _, rec in pairs(force_data.machines or {}) do
    if rec.e.valid and rec.e.force == force then n[rec.s] = (n[rec.s] or 0) + 1 end
  end
  for index in pairs(Sampler.stock_surfaces()) do n[index]=n[index] or 0 end
  if SERockets.available() then
    for index in pairs(SERockets.surfaces(force)) do n[index]=n[index] or 0 end
  end
  local chosen=selected and game.surfaces[selected]
  if chosen and chosen.valid and chosen.name~="ssk-canvas" then n[chosen.index]=n[chosen.index] or 0 end
  local list = {}
  for si, c in pairs(n) do
    local sf = game.surfaces[si]
    if sf and sf.name ~= "ssk-canvas" then list[#list + 1] = { name = sf.name, label = Su.rich(sf), n = c } end
  end
  table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
  return list
end

---------------------------------------------------------------------------
-- tab fillers
---------------------------------------------------------------------------
local fill = {}
local BALANCE_TAB_HEADER_HEIGHT = 48 -- Vanilla tab strip and its top content padding.
-- Every tab fills the same box: 12 px of tab padding on all four sides, so each
-- tab leaves the same margin inside the window's border.
local TAB_PAD_Y = 12
local function tab_pane_height(us) return us.canvas_h + 100 end

local function balance_heading(modes, mode)
  if not modes then return end
  local panel = mode == "history" and modes.ssk_history_panel or modes.ssk_balance_flow_panel
  local power = panel and panel.ssk_cell_power_header
  if power then return power.ssk_material_heading end
  if mode == "history" then
    local toolbar = panel and panel.ssk_history_toolbar
    local controls = toolbar and toolbar.ssk_history_controls
    local header = controls and controls.ssk_history_header
    return header and header.ssk_material_heading
  end
  local bar = panel and panel.ssk_bar
  local strip = bar and bar.ssk_toolbar_strip
  local main = strip and strip.ssk_toolbar_rows.ssk_toolbar_main
  return main and main.ssk_material_heading
end

local function clear_balance_entry(us)
  us.bal_entry_cell_id, us.bal_entry_material, us.bal_history_cell_id = nil, nil, nil
end

local function balance_entry_record(sidx, id, key)
  if type(id) ~= "number" or type(key) ~= "string" then return end
  local kind, name = key:match("^(%a+)/(.+)$")
  if not PowerFlow.port(key) and ((kind ~= "item" and kind ~= "fluid") or not prototypes[kind][name]) then return end
  local cells = ForceScope.data().production_cells
  local record = cells and cells.records[id]
  local outputs = record and record.ports and record.ports.outputs
  if record and not record.parent_id and (not sidx or record.surface_index == sidx) and outputs and outputs[key] then return record end
end

local function balance_filter_prefix(us)
  return us.bal_cell_entries and "bal_entries_" or us.bal_cell_capacity and "bal_cell_" or "bal_"
end

local function remove_legacy_cell_history(player, modes, index)
  local tab, panel = modes.ssk_balance_cell_history_tab, modes.ssk_balance_cell_history_panel
  if tab or panel then HistoryUI.clear_hover(player.index) end
  if tab then
    if modes.selected_tab_index == 3 then modes.selected_tab_index = index end
    modes.remove_tab(tab)
    tab.destroy()
  end
  if panel then panel.destroy() end
end

local function clear_grid_inspector(player, modes)
  HistoryUI.clear_hover(player.index)
  SK.end_hover(player.index)
  Canvas.clear(player.index)
  for _, panel in ipairs({ modes.ssk_balance_flow_panel, modes.ssk_history_panel }) do
    panel.clear()
    local tags = panel.tags
    tags.ssk_electricity_history = nil
    panel.tags = tags
  end
end

local function sync_grid_inspector(player, modes, us, grid, cell_source)
  local tags = modes.tags
  local source = grid and table.concat({ grid.force, grid.surface, grid.id, grid.anchor, tostring(grid.shared) }, ":") or nil
  if tags.grid_source == source and tags.cell_power_source == cell_source then return false end
  ElectricityCharts.close_jump(us)
  clear_grid_inspector(player, modes)
  for _, chart in pairs({ us.bal_elec_fx, us.bal_cell_power_fx }) do
    chart.sel, chart.pinned, chart.settings_open = nil, nil, nil
  end
  tags.grid_source, tags.cell_power_source = source, cell_source
  modes.tags = tags
  return true
end

local function cell_power_heading(panel, width, key, entry, height, flow)
  local bar = panel.ssk_cell_power_header
  local fresh = bar == nil
  if fresh then
    bar = panel.add { type = "frame", name = "ssk_cell_power_header", style = "subheader_frame", direction = "horizontal" }
    bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
    bar.style.left_padding, bar.style.right_padding = 8, 8
    local heading = MaterialPicker.add_heading(bar, width)
    local slot = heading.ssk_material_slot
    slot.sprite, slot.tags, slot.tooltip = PowerFlow.port(key).sprite, {}, PowerFlow.port(key).localised_name
    slot.ignored_by_interaction = true
    MaterialPicker.update_balance_jump(heading, key, entry and entry.id, entry and entry.name, false, true)
    if not entry then
      heading.ssk_material_prompt.caption = flow and Loc("elec-bal-cell-flow", PowerFlow.port(key).localised_name)
        or PowerFlow.port(key).localised_name
      heading.ssk_material_prompt.style.single_line = true
      heading.ssk_material_prompt.style.horizontally_squashable = true
      heading.style.horizontally_squashable = true
      if heading.ssk_material_name then heading.ssk_material_name.visible = false end
    end
  end
  bar.style.height = height
  return bar, fresh
end

local function primary_grid(surface, entry)
  if entry then
    local grids = ElectricityBalance.cell_grids(entry, surface, ForceScope.force())
    for _, grid in ipairs(grids) do
      if not grid.internal then return grid, #grids end
    end
    return grids[1], #grids
  end
  local force, records = ForceScope.force(), CellFlow.records()
  local cache, seen, count = {}, {}, 0
  local external, internal
  local function preferred(grid, best)
    local generation = grid.generated_w or -1
    local best_generation = best and (best.generated_w or -1)
    return not best or generation > best_generation or (generation == best_generation and grid.id < best.id)
  end
  for _, id in ipairs(CellFlow.scope_ids(surface.index)) do
    for _, grid in ipairs(ElectricityBalance.cell_grids(records[id], surface, force, cache)) do
      if not seen[grid.id] then seen[grid.id], count = true, count + 1 end
      if grid.internal then
        if preferred(grid, internal) then internal = grid end
      elseif preferred(grid, external) then
        external = grid
      end
    end
  end
  return external or internal, count
end

local function fill_cell_power_history(player, panel, us, key, entry, height, only_auto)
  local heading_height = 48
  cell_power_heading(panel, us.bal_chart_w, key, entry, heading_height)
  local surface = game.surfaces[entry and entry.surface_index or us.sidx or 0]
  local grid, count, message
  if key == PowerFlow.heat then message = Loc("elec-bal-heat-no-history")
  elseif not surface then message = Loc("elec-bal-cell-select-surface")
  else
    grid, count = primary_grid(surface, entry)
    if not grid then
      message = Loc(entry and "elec-bal-cell-disconnected" or "elec-bal-cells-disconnected")
    elseif count > 1 then
      message = Loc("elec-bal-cell-primary-grid", grid.row_caption, count)
    else
      message = Loc("elec-bal-cell-grid-history")
    end
  end
  local info = panel.ssk_cell_power_info
  if not info then
    info = panel.add { type = "label", name = "ssk_cell_power_info", style = "info_label" }
    info.style.single_line, info.style.left_padding, info.style.right_padding = false, 12, 12
    info.style.maximal_width = us.bal_chart_w
  end
  info.visible, info.caption = message ~= nil, message or ""
  local plot = panel.ssk_cell_power_history
  if grid then
    plot = plot or panel.add { type = "flow", name = "ssk_cell_power_history", direction = "vertical" }
    local history_height = height - heading_height - (message and 44 or 0)
    local scope = { sidx = surface.index, period = us.period, renderer = us.renderer, observed_force = us.observed_force,
      bal_height = history_height, bal_history_from_zero = us.bal_history_from_zero,
      bal_usage_breakdown = us.bal_usage_breakdown, jump_landmark_only = true }
    ElectricityCharts.fill_history(player, plot, scope, grid, us.bal_chart_w, history_height, SK.toolbar_height(), only_auto)
  elseif plot then
    HistoryUI.clear_hover(player.index)
    plot.destroy()
  end
end

local function fill_cell_power_flow(player, panel, us, key, entry, height, only_auto, refresh_graph)
  local chart = SK.electricity_state(us, true)
  local heading_height = SK.toolbar_height(chart)
  local bar, fresh = cell_power_heading(panel, us.bal_chart_w, key, entry, heading_height, true)
  local controls = bar.ssk_cell_power_actions
  if not controls then
    local spacer = bar.add { type = "empty-widget" }
    spacer.style.horizontally_stretchable = true
    controls = bar.add { type = "flow", name = "ssk_cell_power_actions", direction = "horizontal" }
    controls.style.vertical_align = "center"
    controls.add { type = "label", name = "ssk_cell_power_mode", style = "grey_label" }.style.single_line = true
    SK.zoom_buttons(controls, true, chart.render_zoom or 1)
    SK.label_toggle(controls, chart)
  end
  local measured = us.bal_cell_full_speed ~= true
  controls.ssk_cell_power_mode.caption = Loc(measured and "cells-mode-measured" or "cells-mode-capacity")
  local plot = panel.ssk_cell_power_plot or panel.add { type = "flow", name = "ssk_cell_power_plot", direction = "vertical" }
  local source
  if entry then
    source = CellFlow.build(entry.id, { surface = entry.surface_index, period = us.period,
      mode = measured and "measured" or "capacity", excluded = Balance.cell_entry_excluded(us.sidx, entry.id) })
    source.chart_zoom = true
  else
    source = Balance.cell_power_graph(us.sidx, us.bal_cell_ports == true, us.period, measured, key)
  end
  SK.fill(player, plot, chart, us.bal_chart_w, math.max(100, height - heading_height), fresh, only_auto, source, refresh_graph)
  controls.ssk_zoom.caption = SK.zoom_caption(chart)
  controls.ssk_show_labels.state = chart.show_labels == true
  if plot.ssk_sp then plot.ssk_sp.style.maximal_width = us.bal_chart_w end
end

function fill.balance(player, c, us, only_auto, keep_balance_rows, refresh_graph)
  local pane_height = tab_pane_height(us)
  local inspector_height = pane_height - BALANCE_TAB_HEADER_HEIGHT
  local showing_history = us.bal_mode == "history"
  local index = showing_history and 2 or 1
  local split = c.ssk_balance_split
  local modes = split and split.ssk_balance_focus.ssk_balance_inspector_tabs
  if modes and modes.ssk_balance_flow_tab and modes.ssk_balance_history_tab then
    remove_legacy_cell_history(player, modes, index)
  end
  if not modes or not modes.ssk_balance_flow_tab or not modes.ssk_balance_history_tab or #modes.tabs ~= 2 then
    ElectricityCharts.close_jump(us)
    if split then split.destroy() end
    split = c.add { type = "flow", name = "ssk_balance_split", direction = "horizontal" }
    split.style.horizontal_spacing = 12
    split.style.width = us.canvas_w
    local left = split.add { type = "flow", name = "ssk_balance_table", direction = "vertical" }
    local left_w = math.floor(us.canvas_w * 0.44)
    left.style.width, left.style.height = left_w, pane_height
    us.bal_width = left_w - 24
    us.bal_height = pane_height
    local right = split.add { type = "flow", name = "ssk_balance_focus", direction = "vertical" }
    local right_w = us.canvas_w - left_w - 12
    us.bal_chart_w = right_w
    right.style.width, right.style.height = right_w, pane_height
    modes = right.add { type = "tabbed-pane", name = "ssk_balance_inspector_tabs",
      style = "tabbed_pane_with_no_side_padding", tags = { ssk_balance_material_header = "flush" } }
    modes.style.top_margin = 0
    modes.style.horizontally_stretchable = true
    local flow = modes.add { type = "tab", name = "ssk_balance_flow_tab", caption = Loc("help-flow"),
      tooltip = Loc("ui-show-the-selected-material-s-inputs-and") }
    local flow_panel = modes.add { type = "frame", name = "ssk_balance_flow_panel", style = "inside_deep_frame", direction = "vertical" }
    modes.add_tab(flow, flow_panel)
    local history = modes.add { type = "tab", name = "ssk_balance_history_tab", caption = Loc("help-history"),
      tooltip = Loc("ui-show-the-selected-material-s-rates-and") }
    local history_panel = modes.add { type = "frame", name = "ssk_history_panel", style = "inside_deep_frame", direction = "vertical" }
    modes.add_tab(history, history_panel)
    for _, panel in ipairs({ flow_panel, history_panel }) do
      panel.style.width, panel.style.height = us.bal_chart_w, inspector_height
      panel.style.padding = 0
    end
  end
  if modes.selected_tab_index ~= index then modes.selected_tab_index = index end
  local left = split.ssk_balance_table
  if showing_history then SK.close_balance_overflow(player) end
  local keep_rows = keep_balance_rows or refresh_graph
  local fx = SK.balance_state(us)
  local entries = us.bal_cell_entries == true
  fx.balance_cell_entries = entries and not showing_history or nil
  if entries and (us.bal_entry_material ~= fx.focus or not balance_entry_record(us.sidx, us.bal_entry_cell_id, fx.focus)) then
    clear_balance_entry(us)
  end
  local first, first_cell, selected_cell, linked_stock, grid = BalanceUI.fill(player, left, us, scope_caption(player, us),
    only_auto or keep_rows, keep_rows and not only_auto,
    entries and CellsUI.favourites(player), entries and CellsUI.favourite_scope())
  us.bal_electricity_selected = grid ~= nil or nil
  if not fx.focus then
    fx.focus = first
    if entries and first_cell then us.bal_entry_cell_id, us.bal_entry_material = first_cell, first end
  end
  fx.sel = fx.focus
  local entry = entries and selected_cell == us.bal_entry_cell_id
    and balance_entry_record(us.sidx, selected_cell, fx.focus) or nil
  -- Export follows the rendered entry even when a filter hides the saved selection.
  us.bal_history_cell_id = showing_history and entry and entry.id or nil
  if not (showing_history and entry and not grid and not PowerFlow.port(fx.focus)) then
    us.bal_history_power_only = nil
  end
  local cell_scope = entries or us.bal_cell_capacity == true
  local tooltip_scope = grid and "grid" or entry and "entry" or cell_scope and "cells" or "surface"
  local tags = modes.tags
  if tags.tooltip_scope ~= tooltip_scope then
    local grid_tip = grid and Loc("elec-bal-grid-inspect")
    local scope_tip = cell_scope and Loc("balance-measured-inspector-help")
    modes.ssk_balance_flow_tab.caption, modes.ssk_balance_history_tab.caption = Loc("help-flow"), Loc("help-history")
    modes.ssk_balance_flow_tab.tooltip = grid_tip or scope_tip or Loc("ui-show-the-selected-material-s-inputs-and")
    modes.ssk_balance_history_tab.tooltip = grid_tip or (entry and Loc("balance-cell-history-help"))
      or scope_tip or Loc("ui-show-the-selected-material-s-rates-and")
    tags.tooltip_scope = tooltip_scope
    modes.tags = tags
  end
  local cell_power = not grid and PowerFlow.port(fx.focus) and (entry or us.bal_cell_capacity)
  us.bal_cell_power_selected = cell_power and true or nil
  local source = cell_power and table.concat({ fx.focus, entry and entry.id or 0, us.sidx or 0 }, ":") or nil
  local grid_changed = sync_grid_inspector(player, modes, us, grid, source)
  if grid then
    if showing_history then
      ElectricityCharts.fill_history(player, modes.ssk_history_panel, us, grid,
        us.bal_chart_w, inspector_height, SK.toolbar_height(fx), only_auto)
    else
      ElectricityCharts.fill_flow(player, modes.ssk_balance_flow_panel, us, grid,
        us.bal_chart_w, inspector_height, grid_changed, only_auto, refresh_graph)
    end
    return
  end
  local jump, name = entry and selected_cell, entry and entry.name
  if cell_power then
    if showing_history then
      fill_cell_power_history(player, modes.ssk_history_panel, us, fx.focus, entry, inspector_height, only_auto)
    else
      fill_cell_power_flow(player, modes.ssk_balance_flow_panel, us, fx.focus, entry, inspector_height,
        only_auto and not grid_changed, refresh_graph)
    end
    return
  end
  if PowerFlow.port(fx.focus) then fx.focus, fx.sel = nil, nil end
  if showing_history then
    local options = { cell = entry, stock = linked_stock, surface_scope = entries and not entry, only_auto = entry and only_auto }
    local history = HistoryUI.fill(player, modes.ssk_history_panel, us, fx.focus, us.bal_chart_w, inspector_height,
      SK.toolbar_height(fx), options)
    if history then us.bal_history_power_only = history.power_only or nil end
    MaterialPicker.update_balance_jump(balance_heading(modes, "history"), fx.focus, jump, name, true)
    return
  end
  local flow = modes.ssk_balance_flow_panel
  fx.canvas_w = us.bal_chart_w
  fx.canvas_h = inspector_height - SK.toolbar_height(fx)
  if grid_changed then only_auto = false end
  if not only_auto or fx.live ~= false then
    SK.fill(player, flow, fx, fx.canvas_w, fx.canvas_h, false, only_auto, nil, refresh_graph, left)
  end
  local separate_actions = SK.update_balance_actions(flow, us, fx, player.index)
  MaterialPicker.update_balance_jump(balance_heading(modes, "flow"), fx.focus, jump, name, false, separate_actions, entries)
end

function fill.transfers(player, c, us)
  -- Transfers uses the same tab padding as Balance, so its nested tabs line up
  -- with Balance's Flow / History tabs and it leaves the same bottom strip.
  c.style.top_padding, c.style.bottom_padding = TAB_PAD_Y, TAB_PAD_Y
  local _, window_height = UI.dimensions(player.display_resolution, player.display_scale)
  local height = math.min(tab_pane_height(us), window_height - 96)
  if us.transport_history then
    TransportHistoryUI.render(c,player,us,us.canvas_w,height)
    return
  end
  if SERockets.available() and not Transfers.available() then
    us.se_logistics=us.se_logistics or {}
    SELogisticsUI.render(c,player,game.surfaces[us.sidx],us.period,us.se_logistics,us.canvas_w,height)
    return
  end
  us.transfers = us.transfers or {}
  local parent, width, platform_height = c, us.canvas_w, tab_pane_height(us)
  if width < 850 then
    if not c.viewport then
      c.clear()
      TransferPanels.viewport(c, width, height, "platforms")
    end
    parent = c.viewport.body
    local size = parent.tags
    width, platform_height = size.width, size.height
  end
  local seconds = TransfersUI.render(parent, player, us.period, us.transfers, width, platform_height)
  if seconds and seconds < us.period then
    local label = window(player).ssk_window_bar.ssk_history
    label.visible = true
    label.caption = Loc("ui-recorded", Sampler.duration(seconds), Sampler.duration(us.period))
    label.tooltip = Loc("ui-this-period-includes-time-before-cargo-recording")
  end
end

---------------------------------------------------------------------------
-- window
---------------------------------------------------------------------------
local function content(player, id)
  local f = window(player)
  local inner = f and f.ssk_inner
  local tabs = inner and inner.ssk_tabs
  return tabs and tabs[Loc.join("content_", id)]
end

local function balance_left(player)
  local c = content(player, "balance")
  local split = c and c.ssk_balance_split
  return split and split.ssk_balance_table
end

local function close_balance_settings(player, us)
  if not us.bal_settings_open then return false end
  us.bal_settings_open = nil
  BalanceUI.settings(balance_left(player), us)
  return true
end

local BALANCE_SELECTION_FIELDS = { "focus", "sel", "pinned", "folded_visit", "focus_hist", "focus_forward",
  "earlier_focus_materials", "focus_trail_prefix" }

local function swap_balance_selection(us, field_name)
  field_name = field_name or "bal_other_selection"
  local fx = SK.balance_state(us)
  local saved, current = us[field_name] or {}, {}
  for _, field in ipairs(BALANCE_SELECTION_FIELDS) do
    current[field], fx[field] = fx[field], saved[field]
  end
  us[field_name] = current
end

local function update_header(player,us)
  local frame=window(player)
  local bar=frame and frame.ssk_window_bar
  if not bar then return end
  local scoped = us.tab_id ~= "transfers" or us.transport_history~=nil or (SERockets.available() and not Transfers.available())
  local rail_view = us.tab_id == "cells" and CellsUI.rail_view(us.cells)
  local cell_history = us.tab_id == "cells" and us.cells and us.cells.view == "history"
  local periodic = us.tab_id ~= "cells" or rail_view or cell_history or CellsUI.mode(us.cells or {}) == "measured"
  bar.ssk_period_label.visible = true
  bar.ssk_period_picker.visible = true
  bar.ssk_period_picker.enabled = periodic
  bar.ssk_period_picker.tooltip = Loc(periodic and "ui-how-far-back-rates-and-transfers-are" or "cells-capacity-no-period")
  bar.ssk_period_label.tooltip = bar.ssk_period_picker.tooltip
  bar.ssk_surface_label.visible = scoped
  bar.ssk_surface_picker.visible = scoped
  local label=bar.ssk_history
  if not scoped then label.visible = false; return end
  if us.tab_id=="transfers" or rail_view or not periodic then label.visible=false;return end
  local cells = cell_history and ForceScope.data().production_cells
  local record = cells and cells.records[us.cells.selected]
  local seconds=Sampler.coverage(record and record.surface_index or us.sidx,us.period)
  local target=us.period
  label.visible=seconds<target
  label.caption=Loc("ui-recorded", Sampler.duration(seconds), Sampler.duration(target))
  label.tooltip=Loc("ui-the-selected-period-is-still-filling-rates")
end

-- Focus and Full Sankey draw into one vanilla panel: toolbar strip on top, chart below.
local function chart_panel(c)
  return c.ssk_chart or c.add { type = "frame", name = "ssk_chart", style = "inside_deep_frame", direction = "vertical" }
end

local function close_inspectors(player)
  Watch.close(player)
  MachineStatus.close(player)
end

local function switch_balance_cell_scope(player, us, option, enabled)
  if (us[option] == true) == enabled then return end
  close_inspectors(player)
  SK.close_balance_overflow(player)
  if us.bal_cell_entries then swap_balance_selection(us, "bal_entry_other_selection")
  elseif us.bal_cell_capacity then swap_balance_selection(us) end
  us.bal_cell_entries = enabled and option == "bal_cell_entries"
  us.bal_cell_capacity = enabled and option == "bal_cell_capacity"
  if enabled then us.bal_electricity_selected = nil end
  if us.bal_cell_entries then swap_balance_selection(us, "bal_entry_other_selection")
  elseif us.bal_cell_capacity then swap_balance_selection(us) end
end

local function chart_settings_open(us)
  for _, s in pairs({ us, us.fx, us.bal_fx, us.bal_elec_fx, us.bal_cell_power_fx, us.cells and us.cells.chart }) do
    if s.settings_open then return true end
  end
  return us.bal_settings_open == true
end

local function sync_export(player, us)
  local frame = window(player)
  if us.bal_jump or chart_settings_open(us) then ExportUI.close(frame, player)
  else ExportUI.sync(frame, us, player) end
end

-- full = rebuild the Sankey tab from scratch (otherwise its scroll position is kept)
-- full = "show" is for arriving at a tab: a finished Full Sankey that still
-- matches is shown at once, and updates behind it when it is out of date.
function UI.refresh(player, only_auto, full, keep_balance_rows, refresh_graph)
  if only_auto and not full and SK.zoom_draw_pending(player.index) then return end
  if ForceScope.view(player) ~= ForceScope.force() then
    return ForceScope.run(ForceScope.view(player), UI.refresh, player, only_auto, full, keep_balance_rows, refresh_graph)
  end
  local us = ustate(player.index)
  local id = us.tab_id
  if id ~= "cells" then CellsUI.cancel_overview(player.index) end
  if id ~= "sankey" and id ~= "cells" then SK.cancel_draw(player.index) end
  if id ~= "sankey" and id ~= "focus" then clear_scroll_thumbs(player) end
  if id ~= "cells" then CellOutlines.clear(player.index, "map") end
  local c = content(player, id)
  if not c then CellsUI.cancel_overview(player.index); SK.cancel_draw(player.index); return end
  if us.window_tab ~= id then
    ElectricityCharts.close_jump(us)
    if us.window_tab == "sankey" then SK.park_chart(player.index, content(player, "sankey").ssk_chart) end
    Canvas.clear(player.index)
    us.window_tab = id
  end
  local surface = sidx_for(player, us)
  if us.sidx ~= surface then
    ElectricityCharts.close_jump(us)
    if us.bal_cell_entries and us.bal_entry_cell_id then SK.balance_state(us).focus = nil end
    clear_balance_entry(us)
    us.selection_actions = nil
    close_inspectors(player)
    close_balance_settings(player, us)
    SK.close_balance_overflow(player)
  end
  us.sidx = surface
  if id ~= "cells" and us.cells and us.cells.overview
    and (us.cells.overview.surface ~= surface or us.cells.overview.period ~= us.period) then
    SK.retire_cell_chart(player.index, CellsUI.plot(content(player, "cells")))
    us.cells.overview, us.cells.overview_rows, us.cells.overview_order = nil, nil, nil
  end
  local due
  if id == "sankey" then SK.restore_chart(player.index) end
  if full == "show" and id ~= "cells" then
    full = not (id == "sankey" and SK.chart_matches(player, c.ssk_chart, us))
    if not full then
      due = SK.chart_due(player, us)
      if not due and us.fit_pending then
        due = SK.zoom_chart(player, us, SK.zoom_label(c.ssk_chart)) and "current" or "redraw"
      end
      due = due or "current"
    end
  end
  if id ~= "cells" then update_header(player, us) end
  RateCard.refresh(player, us, full or due ~= nil, not only_auto)
  -- Balance resolves its visible grid or material before the flyout reads it.
  if id == "balance" then
    fill.balance(player, c, us, only_auto, keep_balance_rows, refresh_graph)
  end
  -- Chart settings use the same corner of the window.
  if id ~= "cells" then sync_export(player, us) end
  if id == "balance" then return end
  if id == "cells" then
    us.cells = us.cells or {}
    us.cells.chart = us.cells.chart or {}
    local previous_view = us.cells.view
    CellsUI.sanitize_view(us.cells)
    us.cells.period, us.cells.sidx = us.period, us.sidx
    us.cells.renderer = us.renderer
    us.cells.bal_usage_breakdown, us.cells.bal_history_from_zero = us.bal_usage_breakdown, us.bal_history_from_zero
    local stale_overview = only_auto and CellsUI.overview_needs_refresh(player, c, us.cells)
    local skip = not stale_overview and only_auto and previous_view == us.cells.view and not CellsUI.stale_views(c)
      and us.cells.view ~= "rate" and us.cells.view ~= "power" and us.cells.view ~= "history" and not CellsUI.rail_view(us.cells)
      and (CellsUI.mode(us.cells) ~= "measured" or (us.cells.view ~= "map"
        and (us.cells.chart.live == false or us.cells.chart.oversized)))
    if not skip then CellsUI.fill(player, c, us.cells, us.canvas_w, tab_pane_height(us), full, only_auto and not stale_overview) end
    update_header(player, us)
    sync_export(player, us)
    return
  end
  if id == "focus" then
    local fx = SK.focus_state(us)
    fx.sidx = us.sidx
    SK.defaults(fx)
    if only_auto and not fx.live then return end
    SK.fill(player, chart_panel(c), fx, us.canvas_w, math.max(100, tab_pane_height(us) - SK.toolbar_height(fx)), full, only_auto, nil, refresh_graph)
    sync_scroll_thumbs(player)
    return
  end
  if id == "sankey" then
    SK.defaults(us)
    if due == "redraw" then refresh_graph = true
    elseif due == "refresh" then only_auto = true
    elseif due then sync_scroll_thumbs(player); return end
    if only_auto and not us.live then return end
    SK.fill(player, chart_panel(c), us, us.canvas_w, math.max(100, tab_pane_height(us) - SK.toolbar_height(us)),
      full, only_auto, nil, refresh_graph, nil, true)
    sync_scroll_thumbs(player)
    return
  end
  fill[id](player, c, us, only_auto, keep_balance_rows, refresh_graph)
end

-- Chart settings float over the chart; Esc, tab changes and reopening close them.
local function close_chart_settings(us)
  local open = us.selection_actions ~= nil
  us.selection_actions = nil
  for _, s in pairs({ us, us.fx, us.bal_fx, us.bal_elec_fx, us.bal_cell_power_fx, us.cells and us.cells.chart }) do
    if s.settings_open then s.settings_open, open = nil, true end
  end
  return open
end

local function forget_hidden(index)
  for _, field in ipairs({"ui_hidden", "ui_disposing"}) do
    if storage[field] then
      storage[field][index] = nil
      if not next(storage[field]) then storage[field] = nil end
    end
  end
end

local function clear_display_resize(index)
  local pending = storage.ui_resize_pending
  if not pending then return end
  pending[index] = nil
  if not next(pending) then storage.ui_resize_pending = nil end
end

local function destroy_window(player, retire_cameras)
  local index = player.index
  local us, f = storage.ui and storage.ui[index], player.gui.screen[WIN]
  SK.cancel_draw(index)
  CellsUI.cancel_overview(index)
  if retire_cameras then
    SK.retire_window_cameras(index)
  else
    SK.discard_retired(index)
    SK.drop_parked(index)
    Canvas.clear(index)
  end
  SK.clear_window_state(index)
  forget_hidden(index)
  if us then
    us.window_key, us.window_tab = nil, nil
    if us.cells then us.cells.overview, us.cells.overview_rows, us.cells.overview_order = nil, nil, nil end
  end
  if f then f.destroy() end
end

-- Everything built into the window that a later opening has to match.
local function window_key(player)
  local res, compact = player.display_resolution, player.mod_settings["ssk-allow-small-window"]
  return table.concat({res.width, res.height, player.display_scale, tostring(compact and compact.value),
    player.force.index or 0, ForceScope.view(player).index or 0, tostring(ForceScope.spectator(player)),
    settings.startup["ssk-chart-renderer"].value, table.concat(visible_tabs(), ",")}, "|")
end

-- A normal close hides the window for a minute. destroy = true removes it now.
function UI.close(player, destroy, retire_cameras)
  clear_display_resize(player.index)
  local f = player.gui.screen[WIN]
  local open = window(player)
  local us = storage.ui and storage.ui[player.index]
  local keep = f and not destroy and (not open or (us and us.window_key ~= nil and player.connected ~= false))
  if us then ElectricityCharts.close_jump(us) end
  Export.cancel_copy(player.index)
  ExportUI.close_copy(player)
  SK.cancel_draw(player.index)
  CellsUI.cancel_overview(player.index)
  if open and keep then
    -- Dismiss everything that floats over the tabs while its controls are reachable.
    ExportUI.close(open, player)
    close_balance_settings(player, us)
    close_chart_settings(us)
    SK.close_flyouts(content(player, "sankey").ssk_chart)
    CellsUI.close_flyouts(content(player, "cells"))
    SK.end_hover(player.index)
  end
  release_chart_zoom(player)
  clear_scroll_thumbs(player)
  CellOutlines.on_window_closed(player.index)
  close_inspectors(player)
  if us then us.bal_settings_open = nil end
  SK.close_balance_overflow(player)
  RateCard.close(player)
  MaterialPicker.close(player)
  Help.close(player)
  HistoryUI.clear_hover(player.index)
  SK.clear_hover(player.index)
  if not keep then
    destroy_window(player, retire_cameras)
  elseif open then
    -- Keep the Full Sankey camera. Cells retains its sprite plot in the tab.
    if us.window_tab ~= "sankey" then Canvas.clear(player.index) end
    storage.ui_hidden = storage.ui_hidden or {}
    storage.ui_hidden[player.index] = {us = us, expires = game.tick + HIDDEN_TICKS}
    f.visible = false
    -- Raises on_gui_closed, which ignores a window that is already hidden.
    if player.opened == f then player.opened = nil end
  end
  sync_shortcut(player)
end

-- Remove a closed window that is still hidden, leaving an open one alone.
function UI.discard_hidden(player)
  if player.gui.screen[WIN] and not window(player) then destroy_window(player) end
end

function UI.discard_all_hidden()
  for _, player in pairs(game.players) do UI.discard_hidden(player) end
end

-- Expired windows first lose their chart in bounded batches (step_chart_draws),
-- because destroying a large chart at once takes a noticeable part of a tick.
function UI.expire_hidden(tick)
  local hidden = storage.ui_hidden
  if not hidden then return end
  for index, entry in pairs(hidden) do
    if tick >= entry.expires then
      local player = game.get_player(index)
      local f = player and player.gui.screen[WIN]
      hidden[index] = nil
      if f and f.visible == false then
        local tabs = f.ssk_inner.ssk_tabs
        SK.retire_cell_chart(index, CellsUI.plot(tabs.content_cells))
        SK.retire_window(index, tabs.content_sankey.ssk_chart)
        storage.ui_disposing = storage.ui_disposing or {}
        storage.ui_disposing[index] = true
      end
    end
  end
  if not next(hidden) then storage.ui_hidden = nil end
end

function UI.sanitize_saved_states()
  storage.ui_resize_pending = nil
  for index in pairs(storage.cell_overviews and storage.cell_overviews.jobs or {}) do CellsUI.cancel_overview(index) end
  SK.cancel_draws()
  for _,us in pairs(storage.ui or {}) do
    normalize_balance_mode(us)
    if us.bal_cell_entries then us.bal_cell_capacity = nil end
    CellsUI.sanitize_view(us.cells)
    MaterialPicker.sanitize_state(us)
    for _,field in ipairs({"fx","bal_fx"}) do
      if type(us[field])=="table" then MaterialPicker.sanitize_state(us[field]) end
    end
  end
end

local function clear_view(index)
  clear_display_resize(index)
  SK.cancel_draw(index)
  CellsUI.cancel_overview(index)
  SK.discard_retired(index)
  MachineStatus.on_player_removed(index)
  if storage.chart_wheel_zoom then storage.chart_wheel_zoom[index] = nil end
  CellOutlines.clear(index)
  HistoryUI.clear_hover(index)
  SK.clear_hover(index)
  SK.drop_parked(index)
  forget_hidden(index)
  Canvas.clear(index)
  for _,field in ipairs({"ui","canvas","material_picker"}) do
    if storage[field] then storage[field][index]=nil end
  end
  SK.clear_window_state(index)
end

function UI.on_player_removed(index)
  ExportUI.on_player_removed(index)
  clear_view(index)
  if storage.pgroups then storage.pgroups[index] = nil end
  if storage.cell_favourites then storage.cell_favourites[index] = nil end
end

function UI.on_player_left(index)
  clear_display_resize(index)
  -- An offline player's hidden window would only add to the save.
  local player = game.get_player(index)
  if player then
    ExportUI.close_copy(player, window(player))
    UI.discard_hidden(player)
  end
  SK.cancel_draw(index)
  CellsUI.cancel_overview(index)
  SK.discard_retired(index)
  local layer = storage.canvas and storage.canvas[index]
  local parked = storage.sk_parked and storage.sk_parked[index]
  if layer and #layer.objs > 0 or parked and parked.camera then
    Canvas.clear(index)
    SK.drop_parked(index)
    SK.clear_window_state(index)
  end
end

local function sync_surface_picker(player, us, picker)
  local items, selected = { Loc("ui-where-i-am", Su.rich(player.surface)) }, 1
  us.surface_names = {}
  for i, x in ipairs(surface_choices(us.surface,ForceScope.view(player))) do
    items[#items + 1] = x.label
    us.surface_names[i + 1] = x.name
    if us.surface == x.name then selected = i + 1 end
  end
  picker.items = items -- Before the index, which must exist in the list.
  picker.selected_index = selected
end

local function sync_period_picker(us, picker)
  local selected = 2
  for i, v in ipairs(Sampler.PERIODS) do if us.period == v then selected = i end end
  picker.selected_index = selected
end

-- Show a window closed less than a minute ago, if nothing it was built for changed.
local function reopen_hidden(player)
  local entry = storage.ui_hidden and storage.ui_hidden[player.index]
  local f = player.gui.screen[WIN]
  if not (entry and f and game.tick < entry.expires) then return false end
  local us = ustate(player.index)
  if entry.us ~= us or us.window_key ~= window_key(player) then return false end
  local tabs = f.ssk_inner.ssk_tabs
  local selected = 1
  for i, id in ipairs(tabs.tags.ssk_tab_ids) do if id == us.tab_id then selected = i end end
  us.tab_id = tabs.tags.ssk_tab_ids[selected]
  if tabs.selected_tab_index ~= selected then tabs.selected_tab_index = selected end
  sync_surface_picker(player, us, f.ssk_window_bar.ssk_surface_picker)
  sync_period_picker(us, f.ssk_window_bar.ssk_period_picker)
  forget_hidden(player.index)
  f.visible = true
  f.force_auto_center()
  f.bring_to_front()
  player.opened = f
  sync_shortcut(player)
  UI.refresh(player, false, "show")
  return true
end

function UI.open(player, size, retire_cameras)
  clear_display_resize(player.index)
  if ForceScope.view(player) ~= ForceScope.force() then return ForceScope.run(ForceScope.view(player), UI.open, player, size, retire_cameras) end
  Cells.cancel(player)
  if not size and reopen_hidden(player) then return end
  UI.close(player, true, retire_cameras)
  local res, sc = player.display_resolution, player.display_scale
  local W, H = UI.dimensions(res, sc)
  local compact_window = player.mod_settings["ssk-allow-small-window"]
  if size then
    -- The test player reports the client resolution in the embedded tip.
    W, H = size.width, size.height
  elseif W < MIN_SAFE_WINDOW_WIDTH or (W < MIN_WINDOW_WIDTH and not (compact_window and compact_window.value)) then
    player.print(Loc("ui-window-too-small"))
    return
  end

  local us = ustate(player.index)
  us.spectator_access = ForceScope.spectator(player)
  close_chart_settings(us)
  local f = player.gui.screen.add { type = "frame", name = WIN, direction = "vertical" }
  f.style.width, f.style.height = W, H
  us.canvas_w = W - WINDOW_SIDE_CHROME
  us.canvas_h = math.max(100, H - (size and 224 or 240))

  local tb = f.add { type = "flow", name="ssk_window_bar", direction = "horizontal" }
  tb.drag_target = f
  tb.add { type = "label", caption = Loc("ui-production-flow"), style = "frame_title", ignored_by_interaction = true }
  local drag = tb.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  local function action_button(sprite, tooltip, tag, name)
    tb.add { type = "sprite-button", name = name, style = "frame_action_button", enabled = tag ~= "cells" or not ForceScope.spectator(player), sprite = sprite,
      tooltip = tooltip, tags = { ssk_ui = tag } }
  end
  tb.style.vertical_align = "center"
  -- Vanilla title bars (frame_header_flow) space their controls 8 px apart.
  tb.style.horizontal_spacing = 8
  if ForceScope.spectator(player) then
    local names, selected = ForceScope.choices(), 1
    for i, name in ipairs(names) do if name == ForceScope.force().name then selected = i end end
    tb.add { type = "label", caption = Loc("ui-observed-force") }
    local picker = tb.add { type = "drop-down", name = "ssk_force_picker", items = names,
      selected_index = selected, tags = { ssk_ui = "observed_force" }, tooltip = Loc("ui-observed-force-help") }
    picker.style.width = math.min(150, math.floor(W * 0.13))
  end
  tb.add { type = "label", name = "ssk_surface_label", caption = Loc("ui-surface") }
  local surface_picker = tb.add { type = "drop-down", name = "ssk_surface_picker", tags = { ssk_ui = "surface" }, tooltip = SERockets.available() and Loc("se-surface-help") or Loc("ui-surface-for-balance-focus-cells-and-full-sankey") }
  sync_surface_picker(player, us, surface_picker)
  surface_picker.style.width = math.min(240, math.floor(W * 0.22))
  local pl = tb.add { type = "label", name = "ssk_period_label", caption = Loc("ui-period") }
  -- 16 px between each label + drop-down pair and the next group.
  pl.style.left_margin = 8
  local period_picker = tb.add { type = "drop-down", name = "ssk_period_picker", items = Sampler.PERIOD_CAPTIONS, tags = { ssk_ui = "period" },
           tooltip = Loc("ui-how-far-back-rates-and-transfers-are") }
  sync_period_picker(us, period_picker)
  local history=tb.add{type="label",name="ssk_history"}
  history.style.font="default-small-bold";history.style.font_color={1,0.82,0.35}
  history.style.maximal_width=190
  history.style.single_line=true
  history.style.horizontally_squashable=true
  history.style.left_margin,history.style.right_margin=8,8
  action_button("utility/list_view", Loc("cells-title"), "cells")
  action_button("utility/questionmark", Loc("ui-help-controls-calculations-stock-alerts-and-chart"), "help")
  action_button("utility/export", Loc("export-button-help"), "export", "ssk_export_button")
  action_button("utility/refresh", Loc("ui-refresh"), "refresh")
  action_button("utility/close", Loc("help-close"), "close")

  local inner = f.add { type = "frame", name = "ssk_inner", style = "inside_deep_frame", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  inner.style.vertically_stretchable = true
  local list = visible_tabs()
  local tabs = inner.add { type = "tabbed-pane", name = "ssk_tabs", style = "tabbed_pane_with_no_side_padding",
    tags = { ssk_tab_ids = list } }
  tabs.style.horizontally_stretchable = true
  tabs.style.vertically_stretchable = true
  local sel = 1
  for i, id in ipairs(list) do if id == us.tab_id then sel = i end end
  us.tab_id = list[sel]
  for _, id in ipairs(list) do
    local tab = tabs.add { type = "tab", caption = TAB_CAPTIONS[id] }
    local c = tabs.add { type = "flow", name = Loc.join("content_", id), direction = "vertical" }
    c.style.horizontally_stretchable = true
    c.style.vertically_stretchable = true
    c.style.padding = 0
    c.style.top_padding, c.style.bottom_padding = 12, 12
    c.style.left_padding, c.style.right_padding = TAB_PAD_X, TAB_PAD_X
    c.style.maximal_width = us.canvas_w + 2 * TAB_PAD_X
    tabs.add_tab(tab, c)
  end
  tabs.selected_tab_index = sel

  if size then f.location = { 8, 8 } else f.auto_center = true end
  -- Fixed-size previews never reopen from the hidden window.
  us.window_key = not size and window_key(player) or nil
  player.opened = f
  sync_shortcut(player)
  UI.refresh(player, false, true)
end

function UI.dimensions(res, scale)
  local width, height = math.floor(res.width / scale) - 40, math.floor(res.height / scale) - 64
  local W = math.min(SK.MAX_WINDOW_WIDTH, width, math.floor(height * 16 / 9))
  return W, math.min(height, math.ceil(W * 9 / 16))
end

local function chart_state(us)
  if us.tab_id == "balance" then
    if us.bal_cell_power_selected then return SK.electricity_state(us, true) end
    return us.bal_electricity_selected and SK.electricity_state(us) or SK.balance_state(us)
  end
  if us.tab_id == "cells" then return us.cells and us.cells.chart or us end
  return us.tab_id == "focus" and SK.focus_state(us) or us
end

local function refresh_material(player, state, previous, full, refresh_graph)
  if state.view == "focus" and state.focus ~= previous then close_inspectors(player) end
  UI.refresh(player, false, full, true, refresh_graph)
end

function UI.toggle(player)
  if UI.is_open(player) then UI.close(player) else UI.open(player) end
end

function UI.is_open(player) return window(player) ~= nil end

function UI.on_player_joined(player)
  UI.discard_hidden(player)
  UI.ensure_button(player)
  if not UI.is_open(player) then return end
  local tab = content(player, "sankey")
  local us = storage.ui and storage.ui[player.index]
  if not (us and us.sidx == sidx_for(player, us) and tab and SK.can_resume_draw(player, tab.ssk_chart)) then
    UI.open(player)
  end
end

function UI.on_sankey_viewport_setting_changed(player)
  if not UI.is_open(player) then return end
  local tab = ustate(player.index).tab_id
  if tab == "sankey" or tab == "focus" then UI.refresh(player, false, true) end
end

function UI.on_sankey_ribbon_setting_changed(player)
  if not UI.is_open(player) then return end
  local tab = ustate(player.index).tab_id
  if tab == "sankey" or tab == "cells" then
    UI.refresh(player, false, false, true, true)
  end
end

function UI.on_sankey_overview_bands_changed(player)
  if UI.is_open(player) and ustate(player.index).tab_id == "focus" then
    UI.refresh(player, false, false, true, true)
  else
    UI.on_sankey_ribbon_setting_changed(player)
  end
end

local function scroll_chart(player)
  if not (player and UI.is_open(player)) or SK.draw_blocks_input(player.index) then return end
  local us = ustate(player.index)
  local tab = (us.tab_id == "sankey" or us.tab_id == "focus") and content(player, us.tab_id)
  local state = us.tab_id == "focus" and us.fx or us
  local chart = tab and tab.ssk_chart
  local viewport = chart and chart.ssk_body and chart.ssk_body.ssk_viewport
  if viewport and state.chart_viewport then return chart, state, state.chart_viewport end
end

sync_scroll_thumbs = function(player)
  local chart, us, viewport = scroll_chart(player)
  if not chart then
    clear_scroll_thumbs(player)
    return
  end
  local frame = window(player)
  -- These invisible grips sit above the window and would take the flyout's clicks.
  if ExportUI.is_open(frame) then
    clear_scroll_thumbs(player)
    return
  end
  local scale = player.display_scale
  local function px(size) return math.floor(size * scale) end
  local location = frame.location
  if not location then
    local res = player.display_resolution
    local w,h = UI.dimensions(res,scale)
    location = {x=math.floor((res.width-px(w))/2), y=math.floor((res.height-px(h))/2)}
  end
  -- Match the chart panel inside the window and tab chrome.
  local left = (location.x or location[1]) + px(WINDOW_SIDE_CHROME / 2)
  local top = (location.y or location[2]) + px(112) + px(chart.ssk_bar.style.minimal_height or SK.toolbar_height(us))
  local legacy_notice = chart.ssk_size_notice
  if legacy_notice and legacy_notice.visible then top = top + px(legacy_notice.style.minimal_height + 4) end
  for axis,name in pairs(THUMBS) do
    local horizontal = axis == "x"
    local travel = horizontal and viewport.travel_x or viewport.travel_y
    local maximum = horizontal and viewport.max_x or viewport.max_y
    local thumb = player.gui.screen[name]
    if travel > 0 and maximum > 0 then
      if not thumb then
        -- Factorio moves its drag target immediately. Give each scrollbar a
        -- transparent screen frame so it can never move the Production Flow window.
        thumb = player.gui.screen.add{type="frame", name=name, style="invisible_frame"}
        local grip = thumb.add{type="label", name="grip", tags={ssk_scroll_thumb=axis}}
        grip.drag_target = thumb
      end
      local grip = thumb.grip.style
      grip.width, grip.height = horizontal and viewport.thumb_w or 12, horizontal and 12 or viewport.thumb_h
      local x = left + px(horizontal and viewport.thumb_x or viewport.w)
      local y = top + px(horizontal and viewport.h or viewport.thumb_y)
      thumb.tags = {ssk_scroll_thumb=axis, x=x, y=y}
      thumb.location = {x=x,y=y}
      if player.opened == frame then thumb.bring_to_front() end
    elseif thumb then
      thumb.destroy()
    end
  end
end

local function pan_chart(player, chart, us, x, y)
  if not SK.pan_to(player, chart, us, x, y) then return false end
  sync_scroll_thumbs(player)
  return true
end

function UI.on_chart_location_changed(e)
  local element = e.element
  if not (element and element.valid) then return end
  local player = game.get_player(e.player_index)
  if element.name == WIN then
    sync_scroll_thumbs(player)
    return
  end
  local origin = element.tags
  local axis = origin.ssk_scroll_thumb
  if not axis or element.name ~= THUMBS[axis] or not element.location then return end
  local chart, us, viewport = scroll_chart(player)
  if not chart then return end
  local movement = element.location[axis] - origin[axis]
  local horizontal = axis == "x"
  local travel = horizontal and viewport.travel_x or viewport.travel_y
  local maximum = horizontal and viewport.max_x or viewport.max_y
  local delta = travel > 0 and movement * maximum / (travel * player.display_scale) or 0
  pan_chart(player, chart, us, viewport.x + (horizontal and delta or 0), viewport.y + (horizontal and 0 or delta))
end

function UI.on_chart_wheel(e, dx, dy)
  local player = game.get_player(e.player_index)
  local chart, us, viewport = scroll_chart(player)
  if not player then return end
  local target = chart and chart.ssk_body.ssk_viewport
  local ancestor = target and e.element
  while ancestor and ancestor.valid and ancestor ~= target and not ancestor.tags.ssk_scroll_thumb do
    ancestor = ancestor.parent
  end
  if not (ancestor and ancestor.valid) then
    release_chart_zoom(player)
    return
  end

  hold_chart_zoom(player)
  pan_chart(player, chart, us, viewport.x + dx, viewport.y + dy)
end

local function chart_zoom_target(player, us, element)
  if not (element and element.valid and element.visible ~= false) then return end
  local tab = us.tab_id
  local full = tab == "sankey" or tab == "focus"
  local c = content(player, tab)
  if not c then return end
  local plot, caption, controls
  if full then
    if tab == "focus" and not (us.fx and us.fx.focus) then return end
    plot = c.ssk_chart
  elseif tab == "balance" and us.bal_mode ~= "history" then
    local split = c.ssk_balance_split
    local modes = split and split.ssk_balance_focus.ssk_balance_inspector_tabs
    local panel = modes and modes.ssk_balance_flow_panel
    if not panel then return end
    if us.bal_cell_power_selected then
      plot = panel.ssk_cell_power_plot
      controls = panel.ssk_cell_power_header and panel.ssk_cell_power_header.ssk_cell_power_actions
    elseif us.bal_electricity_selected then
      plot = panel.ssk_electricity_plot
      controls = panel.ssk_electricity_toolbar and panel.ssk_electricity_toolbar.ssk_electricity_actions
    elseif us.bal_fx and us.bal_fx.focus then
      plot = panel
    end
  elseif tab == "cells" and not (us.cells and us.cells.view) then
    plot = CellsUI.plot(c)
    controls = plot and plot.parent.parent.ssk_cell_toolbar.ssk_cell_title
  end
  if not plot then return end
  caption = controls and controls.ssk_zoom or SK.zoom_label(plot)
  if not caption then return end
  local sizing = caption.parent
  if element == caption or (full and element == sizing) then return caption end
  if element.parent == sizing then
    local action = element.tags.ssk_sk
    if action == "zoom_in" or action == "zoom_out" or action == "zoom_fit" then return caption end
  end

  local pane = SK.scroll_pane(plot)
  local viewport = full and plot.ssk_body and plot.ssk_body.ssk_viewport
  local thumb_x = viewport and player.gui.screen[THUMBS.x]
  local thumb_y = viewport and player.gui.screen[THUMBS.y]
  while element and element.valid and element.visible ~= false do
    local kind = element.type
    if kind == "drop-down" or kind == "textfield" or kind == "text-box" or element.name == "ssk_settings" then return end
    if element == pane or element == viewport or element == thumb_x or element == thumb_y
      or (controls and element == plot) then return caption end
    element = element.parent
  end
end

function UI.on_chart_zoom_wheel(e, direction)
  local player = game.get_player(e.player_index)
  if not player then return end
  if not UI.is_open(player) or SK.draw_blocks_input(player.index) or ExportUI.is_open(window(player)) then
    release_chart_zoom(player)
    return
  end
  local us = ustate(player.index)
  local caption = chart_zoom_target(player, us, e.element)
  if not caption then
    release_chart_zoom(player)
    return
  end
  hold_chart_zoom(player)
  local chart = chart_state(us)
  if not SK.step_zoom(chart, direction, true) then return end
  if SK.zoom_chart(player, chart, caption) then
    sync_scroll_thumbs(player)
  else
    refresh_material(player, chart, chart.focus, false, true)
  end
end

function UI.on_chart_page(e, direction)
  local player = game.get_player(e.player_index)
  local chart, us, viewport = scroll_chart(player)
  if not chart or player.opened ~= window(player) then return end
  local el = e.element
  if el and el.valid and (el.type == "textfield" or el.type == "text-box") then return end
  pan_chart(player, chart, us, viewport.x + direction*viewport.w, viewport.y)
end

---------------------------------------------------------------------------
-- event handlers (return true when handled)
---------------------------------------------------------------------------
local function finish_cell_delete(player, confirm)
  local pending = Cells.finish_delete(player, confirm)
  if not pending then return end
  if pending.from_tab then UI.open(player) else Cells.open(player) end
end

-- Opens the Cells tab on a saved cell, switching the header's surface to the
-- cell's surface the way choosing it from the surface picker would.
function UI.show_cell(player, id, size)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local record = cells and cells.records[id]
  local surface = record and game.surfaces[record.surface_index]
  if not surface or ForceScope.view(player) ~= ForceScope.force() then return end
  local us = ustate(player.index)
  if sidx_for(player, us) ~= surface.index then
    us.surface = surface ~= player.surface and surface.name or nil
  end
  us.tab_id = "cells"
  us.cells = us.cells or {}
  CellsUI.navigate(us.cells, id)
  us.cells.tutorial_preview = size and size.tutorial_preview
  if size then
    us.cells.view = "flow"
    us.cells.chart.chart_fit, us.cells.chart.keep_cell_labels = size.chart_fit, size.chart_fit
  end
  if size and size.mode then us.cells.mode = size.mode end
  Cells.close(player)
  UI.open(player, size)
end

-- Closes the window and opens remote view where the Map tab is looking.
local function jump_to_map(player, state)
  local force_data = ForceScope.data()
  if player.force ~= ForceScope.force() then return end
  local view = CellsUI.jump_target(player, state)
  if not view then return end
  -- The map's outlines stay visible in remote view until the player leaves it.
  CellOutlines.hold(player.index)
  UI.close(player)
  local ok = pcall(player.set_controller, { type = defines.controllers.remote,
    surface = view.surface, position = { view.x, view.y } })
  if ok then return end
  CellOutlines.clear(player.index, "map")
  local record = state.selected and force_data.production_cells.records[state.selected]
  local best_unit, best_entity
  for unit, entity in pairs(record and record.members or {}) do
    if entity.valid and (not best_unit or unit < best_unit) then best_unit, best_entity = unit, entity end
  end
  if best_entity then player.centered_on = best_entity end
end

local function jump_to_balance_cell(player, us, button)
  if us.tab_id ~= "balance" or not us.bal_cell_entries or ForceScope.view(player) ~= ForceScope.force()
    or not button.enabled or not button.visible then return end
  local panel = content(player, "balance")
  local split = panel and panel.ssk_balance_split
  local modes = split and split.ssk_balance_focus.ssk_balance_inspector_tabs
  local heading = balance_heading(modes, us.bal_mode)
  local id, key = button.tags.cell_id, button.tags.key
  if not heading or heading.ssk_jump_to_cells ~= button or id ~= us.bal_entry_cell_id
    or key ~= us.bal_entry_material or key ~= SK.balance_state(us).focus then return end
  if not balance_entry_record(sidx_for(player, us), id, key) then
    clear_balance_entry(us)
    UI.refresh(player, false, false, true)
    return
  end
  local tabs = window(player).ssk_inner.ssk_tabs
  for index, tab in ipairs(tabs.tags.ssk_tab_ids) do
    if tab == "cells" then
      us.cells = us.cells or {}
      CellsUI.navigate(us.cells, id)
      us.cells.view = us.bal_mode == "history" and "history" or nil
      us.cells.defaulted_power = nil
      us.cells.power_selection = id
      if us.cells.view and (CellsUI.is_history_material(key) or PowerFlow.port(key)) then
        local history = us.cells.history or {}
        history.materials = history.materials or {}
        history.materials[id] = key
        us.cells.history = history
      end
      tabs.selected_tab_index = index
      UI.on_tab_changed{element = tabs, player_index = player.index}
      local cell_tab = content(player, "cells")
      local scroll = cell_tab.ssk_cell_split.ssk_cell_sidebar.ssk_cell_list_scroll
      local line = scroll.ssk_cell_list_line
      local selected = line.ssk_cell_list.selected_index
      local target = line.ssk_cell_list_actions.children[selected]
      if target then scroll.scroll_to_element(target, "in-view") end
      return
    end
  end
end

local function switch_tab(player, us, id)
  HistoryUI.clear_hover(player.index)
  SK.close_balance_overflow(player)
  close_balance_settings(player, us)
  SK.cancel_draw(player.index)
  CellsUI.cancel_overview(player.index)
  MaterialPicker.close(player)
  close_inspectors(player)
  ExportUI.close_copy(player, window(player))
  ExportUI.close(window(player), player)
  if close_chart_settings(us) and us.tab_id == "sankey" then
    SK.close_flyouts(content(player, "sankey").ssk_chart)
  end
  if us.tab_id == "cells" then CellsUI.close_flyouts(content(player, "cells")) end
  SK.end_hover(player.index)
  us.tab_id = id
  UI.refresh(player, false, "show")
end

-- Follow a link to another tab of the open window. Rebuilding the window instead
-- would throw away the chart the player came from.
local function show_tab(player, us, id)
  local f = window(player)
  local tabs = f and f.ssk_inner.ssk_tabs
  for index, tab in ipairs(tabs and tabs.tags.ssk_tab_ids or {}) do
    if tab == id then
      RateCard.close(player)
      Help.close(player)
      tabs.selected_tab_index = index
      switch_tab(player, us, id)
      return
    end
  end
  us.tab_id = id
  UI.open(player)
end

local function jump_to_grid_location(player, target, force)
  local surface = target.surface
  if not surface.valid then return end
  local entity = target.entity
  if entity and not (entity.valid and entity.unit_number == target.unit_number
    and entity.surface == surface and entity.force == force) then entity = nil end
  local position = entity and entity.position or target.position
  UI.close(player)
  player.set_controller { type = defines.controllers.remote, surface = surface, position = position }
  if entity and entity.valid then player.centered_on = entity end
end

local function electricity_click(player, us, el)
  local tags, force = el.tags, ForceScope.force()
  local action, parent = tags.ssk_electricity, el.parent
  if action == "close_jump_flyout" then
    if us.bal_jump and us.bal_jump.close == el then ElectricityCharts.close_jump(us) end
    return
  end
  if ForceScope.view(player) ~= force or tags.force ~= force.index or tags.surface ~= sidx_for(player, us) then return end
  if action == "open_grid" then
    local state = us.tab_id == "cells" and us.cells
    local pane = state and content(player, "cells")
    local split = pane and pane.ssk_cell_split
    local power = split and split.ssk_cell_views.ssk_cell_power
    local body = power and power.ssk_cell_power_body
    while parent and parent ~= body do parent = parent.parent end
    if not parent or not state or state.view ~= "power" or state.selected ~= tags.cell then return end
    local cells = ForceScope.data().production_cells
    local record = cells and cells.records[state.selected]
    if not record then return end
    for _, grid in ipairs(ElectricityBalance.cell_grids(record, game.surfaces[tags.surface], force)) do
      if grid.anchor == tags.anchor then
        if us.bal_cell_entries then switch_balance_cell_scope(player, us, "bal_cell_entries", false) end
        if us.bal_cell_capacity then switch_balance_cell_scope(player, us, "bal_cell_capacity", false) end
        BalanceUI.grid_preferences(us, true).selected = grid.anchor
        us.bal_mode = "flow"
        show_tab(player, us, "balance")
        return
      end
    end
    return
  end
  if us.tab_id ~= "balance" then return end
  if action == "jump_target" then
    local jump = us.bal_jump
    local target = jump and parent == jump.list and jump.targets[tags.index]
    if target then jump_to_grid_location(player, target, force) end
    return
  end
  if action == "jump_grid" then
    if not el.enabled or not (us.bal_electricity_selected or us.bal_cell_power_selected) then return end
    local pane = content(player, "balance")
    local modes = pane and pane.ssk_balance_split.ssk_balance_focus.ssk_balance_inspector_tabs
    if not modes then return end
    local surface = game.surfaces[tags.surface]
    if us.bal_cell_power_selected then
      if us.bal_mode ~= "history" then return end
      local history = modes.ssk_history_panel.ssk_cell_power_history
      while parent and parent ~= history do parent = parent.parent end
      if not (history and parent) then return end
      local _, _, anchors = ElectricityBalance.networks(surface, force)
      local target, position, pole = ElectricityBalance.jump_target(anchors[tags.anchor], surface)
      if target then
        jump_to_grid_location(player, { surface = target, position = position,
          entity = pole, unit_number = pole and pole.unit_number }, force)
      end
      return
    end
    local history = us.bal_mode == "history"
    local panel = history and modes.ssk_history_panel or modes.ssk_balance_flow_panel
    local toolbar = history and panel.ssk_history_toolbar or panel.ssk_electricity_toolbar
    if not toolbar then return end
    local actions = history and toolbar.ssk_history_controls.ssk_history_header or toolbar.ssk_electricity_actions
    if el ~= (history and actions.ssk_history_electricity_jump or actions.ssk_electricity_jump) then return end
    if ElectricityCharts.close_jump(us) then return end
    local _, _, anchors = ElectricityBalance.networks(surface, force)
    local targets, omitted = ElectricityBalance.jump_targets(anchors[tags.anchor], surface, force)
    if #targets == 1 then
      jump_to_grid_location(player, targets[1], force)
    elseif #targets > 1 then
      close_balance_settings(player, us)
      ExportUI.close(window(player), player)
      if close_chart_settings(us) then UI.refresh(player, false, false, true) end
      if not el.valid then return end
      local chart = history and SK.balance_state(us) or SK.electricity_state(us)
      local view_h = tab_pane_height(us) - BALANCE_TAB_HEADER_HEIGHT - SK.toolbar_height(chart)
      ElectricityCharts.open_jump(panel, us, el, targets, omitted, view_h)
    end
    return
  end
  if us.bal_cell_capacity or us.bal_cell_entries or (action ~= "inspect" and action ~= "favorite") then return end
  local pane = content(player, "balance")
  local split = pane and pane.ssk_balance_split
  local root = split and split.ssk_balance_table.ssk_bal_root
  local list = root and root.ssk_bal_list.ssk_bal_items
  while parent and parent ~= list do parent = parent.parent end
  if not parent then return end
  if action == "favorite" then
    BalanceUI.toggle_grid_favourite(us, tags.anchor)
    UI.refresh(player)
    return
  end
  local preferences = BalanceUI.grid_preferences(us, true)
  if us.bal_electricity_selected and (preferences.selected == tags.anchor or tags.selected) then return end
  HistoryUI.clear_hover(player.index)
  SK.end_hover(player.index)
  SK.close_balance_overflow(player)
  MaterialPicker.close(player)
  close_inspectors(player)
  close_balance_settings(player, us)
  close_chart_settings(us)
  ExportUI.close(window(player), player)
  preferences.selected = tags.anchor
  UI.refresh(player, false, false, true)
end

function UI.on_click(e)
  local el = e.element
  if not el or el.valid == false then return false end
  local tags = el.tags
  if el.name ~= "ssk_toggle" and (not tags or next(tags) == nil) then return false end
  local player = game.get_player(e.player_index)
  local page = tags and tags.ssk_scroll_page
  if page then
    local chart, us, viewport = scroll_chart(player)
    if not chart then return end
    local axis = tags.ssk_scroll_axis
    return pan_chart(player, chart, us, viewport.x + (axis=="x" and page*viewport.w or 0),
      viewport.y + (axis=="y" and page*viewport.h or 0))
  end
  if tags and tags.ssk_picker == "open" and tags.target == "cell" then
    Cells.open_display_picker(player)
    return true
  elseif tags and tags.ssk_picker == "open" and (tags.target == "focus" or tags.target == "balance") then
    close_inspectors(player)
    MaterialPicker.open(player, tags.target, tags.current)
    return true
  elseif tags and tags.ssk_picker == "group" then
    MaterialPicker.on_group(e)
    return true
  elseif tags and tags.ssk_picker == "pick" then
    return UI.on_selection(e)
  elseif tags and tags.ssk_picker == "close" then
    MaterialPicker.close(player)
    return true
  elseif tags and tags.ssk_picker == "search" then
    MaterialPicker.toggle_search(player)
    return true
  end
  if el.name == "ssk_toggle" then UI.toggle(player); return true end
  if tags.ssk_cell_delete_answer then
    finish_cell_delete(player, tags.ssk_cell_delete_answer == "delete")
    return true
  elseif tags.ssk_cell_delete_request then
    Cells.prompt_delete(player, tags.ssk_cell_delete_request, false, Cells.close)
    return true
  end
  if tags.ssk_cell == "show" then UI.show_cell(player, tags.cell_id); return true end
  if Cells.on_click(player, el) then return true end
  if MachineStatus.on_click(player, el, UI.close) then return true end
  local us = ustate(e.player_index)
  if tags.ssk_electricity then electricity_click(player, us, el); return true end
  if RateCard.on_click(player, el, us, UI.close) then return true end
  if e.alt and tags.ssk_card_material then
    return RateCard.toggle(player, us, tags.ssk_card_material)
  end
  if us.tab_id == "cells" and tags.ssk_interval_edit then
    CellIntervalUI.edit_other(el)
    return true
  end
  if us.tab_id == "cells" and (tags.ssk_ui == "cell_interval_refresh"
    or (CellsUI.SHOW_RATE_CALCULATOR and tags.ssk_rate == "refresh")) then
    UI.refresh(player)
    return true
  end
  if us.tab_id == "cells" and CellsUI.rail_view(us.cells) and RailUI.on_click(tags, us.cells) then
    UI.refresh(player)
    return true
  end
  if tags and tags.ssk_ui=="transport_history" then
    if TransportHistoryUI.open(player,us,tags) then UI.open(player) end
    return true
  end
  if us.tab_id=="transfers" and us.transport_history then
    local handled=TransportHistoryUI.on_click(e,us,UI.close)
    if handled then
      if handled=="reopen" then UI.open(player)
      elseif UI.is_open(player) then UI.refresh(player) end
      return true
    end
  end
  if us.tab_id=="transfers" and SERockets.available() and SELogisticsUI.on_click(e,us.se_logistics or {},UI.close) then
    if UI.is_open(player) then UI.refresh(player) end
    return true
  end
  if us.tab_id == "transfers" and TransfersUI.on_click(e, us.transfers, UI.close) then
    UI.refresh(player)
    return true
  end
  local chart = chart_state(us)
  local previous = chart.focus
  local r = SK.on_click(e, chart)
  if r and r ~= "focus_material" then
    if r == "pan" then
      sync_scroll_thumbs(player)
    elseif r ~= "none" then
      local action = tags.ssk_sk
      if action == "chart_settings" and chart.settings_open then ElectricityCharts.close_jump(us) end
      local zoom = action == "zoom_in" or action == "zoom_out" or action == "zoom_fit"
      if zoom and SK.zoom_chart(player, chart, el.parent and el.parent.ssk_zoom) then
        sync_scroll_thumbs(player)
        return true
      end
      local graph_only = zoom or action == "center_selection" or action == "reflow"
      refresh_material(player, chart, previous, false, graph_only)
    end
    return true
  end
  local a = r == "focus_material" and "sankey_material_tab" or tags.ssk_ui
  if ForceScope.spectator(player) and (a == "cells" or a == "cell_new" or a == "cell_edit"
    or a == "cell_subdivide" or a == "cell_delete") then return true end
  if not a then return false end
  if a == "close" then UI.close(player)
  elseif a == "rate_card" then RateCard.toggle(player, us, chart.focus)
  elseif a == "rate_card_close" then RateCard.close(player)
  elseif a == "cells" then UI.close(player); Cells.open(player)
  elseif a == "balance_jump_cells" then jump_to_balance_cell(player, us, el)
  elseif a == "cell_new" and us.tab_id == "cells" then
    UI.close(player)
    Cells.on_click(player, { tags = { ssk_cell = "select" } })
  elseif a == "cell_select" and us.tab_id == "cells" then
    local state = us.cells
    local id = el.tags.cell_id ~= 0 and el.tags.cell_id or nil
    if el.tags.ancestor then
      while #state.path > el.tags.depth do table.remove(state.path) end
      state.scope = state.path[#state.path]
    end
    state.selected, state.chart = id, {}
    state.rail = { axis = state.rail and state.rail.axis }
    UI.refresh(player)
  elseif a == "cell_drill" and us.tab_id == "cells" then
    local state = us.cells
    state.path = state.path or {}
    state.path[#state.path + 1] = el.tags.cell_id
    -- Entering a cell shows it whole; its row stays under the returns.
    state.scope, state.selected, state.chart = el.tags.cell_id, el.tags.cell_id, {}
    state.rail = { axis = state.rail and state.rail.axis }
    UI.refresh(player)
  elseif (a == "cell_open" or a == "cell_trail") and us.tab_id == "cells" then
    -- A cell's name in the chart, or a cell in the heading's trail.
    CellsUI.navigate(us.cells, el.tags.cell_id ~= 0 and el.tags.cell_id or nil)
    UI.refresh(player)
  elseif a == "cell_subdivide" and us.tab_id == "cells" and us.cells.selected then
    local id = us.cells.selected
    UI.close(player)
    Cells.start_child(player, id)
  elseif a == "cell_edit" and us.tab_id == "cells" and (el.tags.cell_id or us.cells.selected) then
    local id = el.tags.cell_id or us.cells.selected
    UI.close(player)
    Cells.on_click(player, { tags = { ssk_cell = "edit", cell_id = id } })
  elseif a == "cell_fav" and us.tab_id == "cells" then
    if CellsUI.toggle_favourite(player, us.cells, el.tags.cell_id, el.tags.force_scope) then UI.refresh(player) end
  elseif a == "cell_jump" and us.tab_id == "cells" then
    jump_to_map(player, us.cells)
  elseif a == "rail_train_jump" and us.tab_id == "cells" then
    local train = el.tags.train_id and game.train_manager and game.train_manager.get_train_by_id(el.tags.train_id)
    local carriages = train and train.valid and train.carriages
    local anchor = carriages and carriages[math.ceil(#carriages / 2)]
    if anchor and anchor.valid and anchor.surface then
      UI.close(player)
      player.set_controller { type = defines.controllers.remote, position = anchor.position, surface = anchor.surface }
      player.centered_on = anchor
    end
  elseif a == "cell_map_pan" and us.tab_id == "cells" then
    CellsUI.pan(us.cells, el.tags.dx, el.tags.dy)
    UI.refresh(player)
  elseif a == "cell_map_fit" and us.tab_id == "cells" then
    CellsUI.fit(us.cells)
    UI.refresh(player)
  elseif a == "cell_power_fit" and us.tab_id == "cells" and us.cells.view == "power" then
    CellsUI.power_fit(us.cells)
    UI.refresh(player)
  elseif a == "cell_delete" and us.tab_id == "cells" and us.cells.selected then
    Cells.prompt_delete(player, us.cells.selected, true, UI.close)
  elseif a == "help" or a == "transfer_help" or (a == "cell_create_help" and us.tab_id == "cells") then
    close_inspectors(player)
    Help.open(player, a == "cell_create_help" and "cells" or us.tab_id == "transfers" and "transfers" or nil, el.tags.section)
  elseif a == "export" then
    local frame = window(player)
    ExportUI.close_copy(player, frame)
    if frame and not ExportUI.close(frame, player) then
      MaterialPicker.close(player)
      ElectricityCharts.close_jump(us)
      close_balance_settings(player, us)
      if close_chart_settings(us) then UI.refresh(player, false, false, true) end
      ExportUI.open(frame, us, player)
    end
    sync_scroll_thumbs(player)
  elseif a == "export_file" or a == "export_copy" then
    local copy = a == "export_copy"
    local names = ExportUI.names(window(player), player.index)
    if Export.run(player, us, el.tags.source, el.tags.format, names, copy) then ExportUI.working(player, copy) end
  elseif a == "export_reset" then
    ExportUI.reset(window(player))
  elseif a == "export_copy_close" then
    ExportUI.close_copy(player, window(player))
  elseif a == "help_close" then Help.close(player);player.opened=window(player)
  elseif a == "watch" or a == "machine_status" then
    local material = chart.focus
    if a == "machine_status" and (us.tab_id == "sankey" or us.tab_id == "focus") then
      material = el.tags.key or chart.focus
    elseif us.tab_id ~= "balance" and not (us.tab_id == "focus" and a == "machine_status") then
      return true
    end
    if not material then return true end
    local surface = sidx_for(player, us)
    MaterialPicker.close(player)
    Help.close(player)
    if a == "watch" then
      MachineStatus.close(player)
      if not Watch.close(player) then Watch.open(player, us, surface, material) end
    else
      Watch.close(player)
      MachineStatus.open(player, surface, material)
    end
  elseif a == "watch_close" then Watch.close(player)
  elseif a == "watch_apply" or a == "watch_remove" then
    if us.tab_id == "balance" and Watch.apply(player, us, sidx_for(player, us), chart.focus, a == "watch_remove") then
      UI.refresh(player, true)
    end
  elseif a == "bal_settings" and us.tab_id == "balance" then
    local left = balance_left(player)
    if left and left.ssk_bal_root then
      if not close_balance_settings(player, us) then
        ElectricityCharts.close_jump(us)
        SK.close_balance_overflow(player)
        us.bal_settings_open = true
        BalanceUI.settings(left, us)
      end
    end
  elseif a == "bal_update" and us.tab_id == "balance" then
    if not us.bal_cell_capacity and not us.bal_cell_entries then BalanceUI.refresh_electricity(us) end
    UI.refresh(player)
  elseif a == "refresh" then
    if us.tab_id=="transfers" and us.se_logistics then us.se_logistics.rescan_endpoints=true end
    if us.tab_id == "balance" and not us.bal_cell_capacity and not us.bal_cell_entries then BalanceUI.refresh_electricity(us) end
    UI.refresh(player, false, false, false, true)
  elseif a == "bal_more" and us.tab_id == "balance" then
    local limit_field = balance_filter_prefix(us) .. "limit"
    us[limit_field] = (us[limit_field] or 200) + 200
    UI.refresh(player)
  elseif a == "bal_fav" or a == "bal_fav_group" then
    local favs = BalanceUI.favourites(us)
    local set, id = a == "bal_fav" and favs.items or favs.groups, el.tags.key or el.tags.gid
    set[id] = not set[id] or nil
    if not set[id] then
      Watch.pause_unstarred(player.index, us)
      if chart.focus and not Watch.available(player.index, us, chart.focus) then Watch.close(player) end
    end
    UI.refresh(player)
  elseif a == "bal_cell_entry" and us.tab_id == "balance" and us.bal_cell_entries then
    local id, key = el.tags.cell_id, el.tags.key
    if el.tags.force_scope ~= CellsUI.favourite_scope() or ForceScope.view(player) ~= ForceScope.force()
      or not balance_entry_record(sidx_for(player, us), id, key) then return true end
    local fx = SK.balance_state(us)
    local previous = fx.focus
    us.bal_entry_cell_id, us.bal_entry_material = id, key
    SK.select_focus(fx, key)
    refresh_material(player, fx, previous, false)
  elseif a == "bal_cell_entry_fav" and us.tab_id == "balance" and us.bal_cell_entries then
    local sidx, id = sidx_for(player, us), el.tags.cell_id
    if balance_entry_record(sidx, id, el.tags.key)
      and CellsUI.toggle_favourite(player, {sidx = sidx}, id, el.tags.force_scope) then UI.refresh(player) end
  elseif a == "sankey_material_tab" and (us.tab_id == "sankey" or us.tab_id == "focus") then
    local key, target = tags.key, r == "focus_material" and "focus" or tags.target
    if type(key) ~= "string" then return true end
    local kind, name = key:match("^(%a+)/(.+)$")
    if (kind ~= "item" and kind ~= "fluid") or not prototypes[kind][name] then return true end
    if target ~= "focus" and target ~= "balance" then return true end
    local fx = target == "balance" and SK.balance_state(us) or SK.focus_state(us)
    if us.tab_id == target then
      local previous = fx.focus
      if SK.select_focus(fx, key) then refresh_material(player, fx, previous, false)
      elseif r == "focus_material" and fx.sel then fx.sel = nil; refresh_material(player, fx, previous, false) end
      return true
    end
    if target == "balance" and us.bal_cell_entries then clear_balance_entry(us) end
    if SK.select_focus(fx, key) then fx.pinned = nil
    elseif r == "focus_material" then fx.sel = nil end
    if target == "balance" then
      BalanceUI.clear_grid_selection(us)
      us.bal_mode = "flow"
    end
    show_tab(player, us, target)
  elseif a == "focus_item" or a == "bal_material" then
    if us.tab_id == "balance" then BalanceUI.clear_grid_selection(us) end
    if us.tab_id == "balance" and us.bal_cell_entries then clear_balance_entry(us) end
    local fx = us.tab_id == "balance" and SK.balance_state(us) or SK.focus_state(us)
    local previous = fx.focus
    SK.select_focus(fx, el.tags.key)
    if us.tab_id == "balance" then refresh_material(player, fx, previous, false)
    else show_tab(player, us, "focus") end
  else
    return false
  end
  return true
end

function UI.change_observed_force(player, force)
  Export.cancel(player.index)
  local open = UI.is_open(player)
  local old = ustate(player.index)
  local tab, period, surface = old.tab_id, old.period, old.surface
  UI.close(player, true)
  RateCard.close_scoped(player)
  clear_view(player.index)
  local us = ustate(player.index)
  us.observed_force, us.tab_id, us.period = force, tab, period
  us.bal_grid_preferences = old.bal_grid_preferences
  us.spectator_access = ForceScope.spectator(player)
  if surface then
    for _, choice in ipairs(ForceScope.run(force or player.force, surface_choices, nil, force or player.force)) do
      if choice.name == surface then us.surface = surface; break end
    end
  end
  if open then UI.open(player) end
end

function UI.sync_spectator_access(player)
  local us = storage.ui and storage.ui[player.index]
  local allowed = ForceScope.spectator(player)
  if allowed == (us and us.spectator_access == true or false) then return false end
  ForceScope.run(player.force, Cells.cancel, player)
  UI.change_observed_force(player, allowed and game.forces.player or nil)
  return true
end

-- Rebuild an open spectator header when the set of tracked teams changes.
function UI.on_teams_changed(destination)
  for _, player in pairs(game.players) do
    if not UI.sync_spectator_access(player) and ForceScope.spectator(player) then
      local us = storage.ui and storage.ui[player.index]
      if us and us.observed_force and not ForceScope.selectable(us.observed_force) then
        UI.change_observed_force(player, ForceScope.selectable(destination) and destination or game.forces.player)
      elseif UI.is_open(player) then
        UI.open(player)
      else
        UI.discard_hidden(player)
      end
    end
  end
end

function UI.on_selection(e)
  local el = e.element
  if not el or el.valid == false then return false end
  local tags = el.tags
  if not tags or next(tags) == nil then return false end
  if tags.ssk_ui == "export_png_style" or tags.ssk_ui == "export_png_theme" then
    return ExportUI.on_selection(game.get_player(e.player_index), el)
  end
  if tags.ssk_ui == "observed_force" then
    local player = game.get_player(e.player_index)
    if not ForceScope.spectator(player) then return true end
    local name = el.items[el.selected_index]
    local force = name and game.forces[name]
    if not ForceScope.selectable(force) then
      UI.open(player)
      return true
    end
    if force ~= ForceScope.view(player) then
      UI.change_observed_force(player, force)
    end
    return true
  end
  if tags.ssk_cell_list_surface then
    Cells.on_list_surface(game.get_player(e.player_index), el)
    return true
  end
  if tags.ssk_rail_role then
    Cells.on_rail_role(game.get_player(e.player_index), el)
    return true
  end
  if tags.ssk_cell_split_mode then
    Cells.on_split_mode(game.get_player(e.player_index), el)
    return true
  end
  if tags.ssk_cell_type then
    Cells.on_type(game.get_player(e.player_index), el)
    return true
  end
  local handled, key, target = MaterialPicker.selection(e)
  if handled then
    if key then
      local player = game.get_player(e.player_index)
      local us = ustate(e.player_index)
      if target == "cell" then
        Cells.pick_display_item(player, key)
      elseif target == "cell-inputs" or target == "cell-outputs" then
        Cells.pick_port(player, target:sub(6), key)
      elseif target == us.tab_id and (target == "focus" or target == "balance") then
        local chart = chart_state(us)
        local previous = chart.focus
        if target == "focus" then
          chart.focus, chart.sel, chart.pinned = key, nil, nil
          chart.focus_hist, chart.focus_forward, chart.earlier_focus_materials = {}, {}, nil
          chart.focus_trail_prefix = nil
        else
          BalanceUI.clear_grid_selection(us)
          if us.bal_cell_entries then clear_balance_entry(us) end
          SK.select_focus(chart, key)
        end
        refresh_material(player, chart, previous, false)
      end
    end
    return true
  end
  local us = ustate(e.player_index)
  if tags.ssk_ui == "cell_history_material" and us.tab_id == "cells" then
    local state = us.cells
    local history = state and state.history
    local key = tags.materials and tags.materials[el.selected_index]
    if state and state.view == "history" and state.selected and history and history.cell_id == state.selected
      and key and history.available[key] then
      history.materials[state.selected] = key
      UI.refresh(game.get_player(e.player_index))
    end
    return true
  end
  if us.tab_id=="transfers" and us.transport_history then
    local handled=TransportHistoryUI.on_selection(e,us)
    if handled then
      local player=game.get_player(e.player_index)
      if handled=="reopen" then UI.open(player) else UI.refresh(player) end
      return true
    end
  end
  if us.tab_id=="transfers" and SERockets.available() and SELogisticsUI.on_selection(e,us.se_logistics or {}) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if us.tab_id == "transfers" and TransfersUI.on_selection(e, us.transfers) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if tags and tags.ssk_ui == "cell_list" and us.tab_id == "cells" then
    local state = us.cells
    local entry = state.nav_rows and state.nav_rows[e.element.selected_index]
    if not entry then return true end
    if entry.ancestor then
      while #state.path > entry.depth do table.remove(state.path) end
      state.scope = state.path[#state.path]
    end
    state.selected = entry.id
    us.cells.chart = {}
    us.cells.rail = { axis = us.cells.rail and us.cells.rail.axis }
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if tags and tags.ssk_rail_select and us.tab_id == "cells" and CellsUI.rail_view(us.cells)
    and RailUI.on_selection(e.element, us.cells) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if tags and tags.ssk_ui == "period" then
    local period = Sampler.PERIODS[e.element.selected_index] or Sampler.DEFAULT_PERIOD
    if us.period ~= period then
      Watch.reset_pending(us)
      if us.cells and us.cells.rail then RailUI.reset_history(us.cells.rail) end
    end
    us.period = period
    UI.refresh(game.get_player(e.player_index), false, true)
    return true
  end
  if tags and tags.ssk_ui == "surface" then
    local us = ustate(e.player_index)
    us.surface = (us.surface_names or {})[e.element.selected_index]
    UI.refresh(game.get_player(e.player_index), false, true)
    return true
  end
  local balance_option = tags and tags.ssk_ui
  if balance_option == "bal_filter" or balance_option == "bal_group" or balance_option == "bal_sort" then
    if us.tab_id ~= "balance" then return false end
    local capacity = us.bal_cell_capacity == true
    local entries = us.bal_cell_entries == true
    local prefix = balance_filter_prefix(us)
    local index = e.element.selected_index
    if balance_option == "bal_filter" then
      local filters = entries and BalanceUI.ENTRY_FILTERS or capacity and BalanceUI.CELL_FILTERS or BalanceUI.FILTERS
      us[prefix .. "filter"] = filters[index] or filters[1]
    elseif balance_option == "bal_group" then
      us[prefix .. "group"] = (us[prefix .. "group_ids"] or {})[index]
    else
      local sorts = entries and BalanceUI.ENTRY_SORTS or capacity and BalanceUI.CELL_SORTS or BalanceUI.SORTS
      us[prefix .. "sort"] = sorts[index] or sorts[1]
    end
    us[prefix .. "limit"] = nil
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  local us = ustate(e.player_index)
  local chart = chart_state(us)
  local previous = chart.focus
  local r = SK.on_selection(e, chart)
  if not r then return false end
  refresh_material(game.get_player(e.player_index), chart, previous, false)
  return true
end

function UI.on_hover(e, entering)
  local element = e.element
  if not element or element.valid == false then return false end
  local tags = element.tags
  if element.name ~= "ssk_rail_stop_button" and (not tags or next(tags) == nil) then return false end
  local axis = tags and tags.ssk_scroll_visual
  if axis then
    -- Clicking the main window can cover sibling frames. Expose the grip when
    -- the pointer next reaches the visible thumb, even without a title-bar drag.
    if entering then
      local player = game.get_player(e.player_index)
      local thumb = player.gui.screen[THUMBS[axis]]
      if thumb and player.opened == window(player) then thumb.bring_to_front() end
    end
    return true
  end
  return RailUI.on_hover(element, entering) or HistoryUI.on_hover(e, entering) or SK.on_hover(e, entering)
end

function UI.on_checked(e)
  if ExportUI.on_checked(game.get_player(e.player_index), e.element) then return true end
  local u0 = ustate(e.player_index)
  if u0.tab_id=="transfers" and SERockets.available() and SELogisticsUI.on_checked(e,u0.se_logistics or {}) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if u0.tab_id == "transfers" and TransfersUI.on_checked(e, u0.transfers) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  local tags = e.element.tags
  local history_option = tags and tags.ssk_ui
  if ((u0.tab_id == "balance" and u0.bal_mode == "history")
      or (u0.tab_id == "cells" and u0.cells and u0.cells.view == "history"))
    and (history_option == "history_usage" or history_option == "history_zero") then
    if history_option == "history_usage" then u0.bal_usage_breakdown = e.element.state
    else u0.bal_history_from_zero = e.element.state end
    UI.refresh(game.get_player(e.player_index), false, false, true)
    return true
  end
  if u0.tab_id == "balance" and (history_option == "bal_details" or history_option == "bal_cell_capacity"
    or history_option == "bal_cell_entries" or history_option == "bal_cell_ports" or history_option == "bal_cell_full_speed") then
    if e.element.valid == false or e.element.enabled == false then return false end
    local player = game.get_player(e.player_index)
    if history_option == "bal_cell_capacity" or history_option == "bal_cell_entries" then
      switch_balance_cell_scope(player, u0, history_option, e.element.state)
    elseif not u0.bal_cell_capacity and not u0.bal_cell_entries and history_option == "bal_details" then
      u0.bal_details = e.element.state
    elseif u0.bal_cell_capacity and history_option == "bal_cell_ports" then
      u0.bal_cell_ports = e.element.state
    elseif (u0.bal_cell_capacity or u0.bal_cell_entries) and history_option == "bal_cell_full_speed" then
      u0.bal_cell_full_speed = e.element.state
    else
      return false
    end
    UI.refresh(player)
    return true
  end
  local r = SK.on_checked(e, chart_state(u0))
  if r then
    if r == "rebuild" then UI.refresh(game.get_player(e.player_index), false, false, true) end
    return true
  end
  return false
end

function UI.on_switch(e)
  local us=ustate(e.player_index)
  local el=e.element
  if us.tab_id == "cells" and el and el.valid and CellsUI.rail_view(us.cells) and RailUI.on_switch(el, us.cells) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if us.tab_id=="cells" and el and el.valid and el.tags and el.tags.ssk_ui=="cell_mode" then
    us.cells=us.cells or {}
    us.cells.mode=el.switch_state=="right" and "capacity" or "measured"
    us.cells.chart={}
    UI.refresh(game.get_player(e.player_index),false,true)
    return true
  end
  if us.tab_id~="transfers" then return false end
  local handled
  if us.transport_history then
    handled=TransferPanels.on_switch(e,us.transport_history)
  elseif SERockets.available() and not Transfers.available() then
    local state=us.se_logistics
    handled=state and state.view=="history" and TransferPanels.on_switch(e,state)
  else
    handled=TransfersUI.on_switch(e,us.transfers)
  end
  if handled then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  if us.tab_id=="transfers" and SERockets.available() and SELogisticsUI.on_switch(e,us.se_logistics or {}) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  return false
end

function UI.on_elem_changed(e)
  local u0 = ustate(e.player_index)
  if u0.tab_id == "focus" then
    local chart = chart_state(u0)
    local previous = chart.focus
    local r = SK.on_elem_changed(e, chart)
    if r then
      if r ~= "none" then refresh_material(game.get_player(e.player_index), chart, previous, true) end
      return true
    end
  end

  return false
end

function UI.on_tab_changed(e)
  local f = e.element
  if not f.valid then return false end
  local us = ustate(e.player_index)
  local player = game.get_player(e.player_index)
  if us.tab_id=="transfers" and us.transport_history then
    local handled=TransportHistoryUI.on_selection(e,us)
    if handled then
      if handled=="reopen" then UI.open(player) else UI.refresh(player) end
      return true
    end
  end
  if us.tab_id=="transfers" and SERockets.available() and SELogisticsUI.on_selection(e,us.se_logistics or {}) then
    UI.refresh(player)
    return true
  end
  if f.name == "ssk_cell_views" and us.tab_id == "cells" then
    local view_id = (f.tags.view_ids or {})[f.selected_tab_index]
    close_chart_settings(us)
    HistoryUI.clear_hover(e.player_index)
    us.cells.view = view_id ~= "flow" and view_id or nil
    UI.refresh(player)
    return true
  end
  if f.name == "ssk_balance_inspector_tabs" then
    local c = content(player, "balance")
    local split = c and c.ssk_balance_split
    if us.tab_id ~= "balance" or not split or f ~= split.ssk_balance_focus.ssk_balance_inspector_tabs then return false end
    ElectricityCharts.close_jump(us)
    local index = f.selected_tab_index
    us.bal_mode = (index == 2 or (index == 3 and f.ssk_balance_cell_history_tab)) and "history" or "flow"
    if us.bal_electricity_selected then
      close_chart_settings(us)
      clear_grid_inspector(player, f)
      UI.refresh(player, false, false, true)
      return true
    end
    HistoryUI.clear_hover(e.player_index)
    MaterialPicker.close(player)
    close_inspectors(player)
    close_balance_settings(player, us)
    close_chart_settings(us)
    UI.refresh(player, false, false, true)
    return true
  end
  if us.tab_id == "transfers" and TransfersUI.on_selection(e, us.transfers) then
    UI.refresh(player)
    return true
  end
  if not (f.name == "ssk_tabs" and f.parent and f.parent.parent and f.parent.parent.name == WIN) then return false end
  local ids = f.tags.ssk_tab_ids or {}
  switch_tab(player, us, ids[f.selected_tab_index] or "balance")
  return true
end

function UI.on_closed(e)
  if MaterialPicker.on_closed(e) then return true end
  local player = game.get_player(e.player_index)
  if e.element and e.element.valid and e.element.name == ExportUI.COPY_NAME then
    ExportUI.close_copy(player, window(player))
    return true
  end
  -- Assigning player.opened to the copy window raises a close event for main.
  if e.element and e.element.valid and e.element.name == WIN and player.gui.screen[ExportUI.COPY_NAME] then return true end
  if e.element and e.element.valid and e.element.name == Cells.DELETE_NAME then
    finish_cell_delete(player, false)
    return true
  end
  if e.element and e.element.valid and e.element.name == Cells.NAME then
    if player.gui.screen.ssk_material_picker then
      MaterialPicker.close(player)
      player.opened = e.element
    else
      Cells.cancel(player)
    end
    return true
  end
  if MachineStatus.on_closed(player, e.element) then return true end
  if e.element and e.element.valid and (e.element.name == Watch.NAME or e.element.name == WIN) and Watch.close(player) then
    player.opened = window(player)
    return true
  end
  if e.element and e.element.valid and e.element.name=="ssk_help" then
    Help.close(player);player.opened=window(player)
    return true
  end
  if e.element and e.element.valid and e.element.name == WIN then
    if e.element.visible == false then return true end
    if RateCard.close(player) then
      player.opened = e.element
      return true
    end
    if player.gui.screen.ssk_material_picker then
      MaterialPicker.close(player)
      return true
    end
    if player.gui.screen.ssk_help then
      Help.close(player);player.opened=window(player)
      return true
    end
    if ExportUI.close(e.element, player) then
      player.opened = e.element
      sync_scroll_thumbs(player)
      return true
    end
    local us = ustate(player.index)
    if ElectricityCharts.close_jump(us) or close_balance_settings(player, us) then
      player.opened = e.element
      return true
    end
    if close_chart_settings(us) then
      player.opened = window(player)
      UI.refresh(player, false, false, true)
      return true
    end
    if SK.close_balance_overflow(player) then
      player.opened = e.element
      return true
    end
    UI.close(player)
    return true
  end
  return false
end

function UI.on_value_changed(e)
  local el = e.element
  if not (el and el.valid) then return end
  local player = game.get_player(e.player_index)
  if el.tags.ssk_ui == "cell_map_zoom" then
    local state = ustate(e.player_index).cells
    local view = state and CellsUI.zoom(state, el.slider_value)
    if view then
      el.parent.parent.ssk_cell_camera.zoom = view.zoom
    end
    return true
  elseif el.tags.ssk_ui == "cell_power_zoom" then
    local us = ustate(e.player_index)
    local state = us.cells
    local camera = el.parent.parent.parent.ssk_cell_power_camera
    if us.tab_id == "cells" and state and state.view == "power" and camera and camera.visible then
      local zoom = CellsUI.power_zoom(state, el.slider_value)
      if zoom then camera.zoom = zoom end
    end
    return true
  elseif el.tags.ssk_ui == "rail_preview_zoom" then
    local state = ustate(e.player_index).cells
    if state and state.rail then
      local zoom = math.max(0.05, math.min(2, el.slider_value))
      state.rail.preview_zoom = zoom
      local camera = el.parent.parent.ssk_rail_camera
      if camera and camera.valid then camera.zoom = zoom end
    end
    return true
  end
  return MachineStatus.on_value_changed(player, el)
end

function UI.on_confirmed(e)
  local us = ustate(e.player_index)
  if us.tab_id == "cells" then return CellIntervalUI.confirm_other(e.element) end
end

function UI.on_text_changed(e)
  local us=ustate(e.player_index)
  local player = game.get_player(e.player_index)
  if ExportUI.on_text_changed(window(player), us, player, e.element) then return true end
  if us.tab_id == "cells" and CellIntervalUI.change_other(e.element, us.cells) then return true end
  if us.tab_id=="transfers" and TransportHistoryUI.on_text_changed(e,us) then
    UI.refresh(game.get_player(e.player_index));return true
  end
  if us.tab_id=="transfers" and SERockets.available() and SELogisticsUI.on_text_changed(e,us.se_logistics or {}) then
    UI.refresh(game.get_player(e.player_index))
    return true
  end
  return MaterialPicker.on_text_changed(e)
end
function UI.on_string_translated(e)
  MaterialPicker.on_translated(e)
  local us=ustate(e.player_index)
  if TransportHistoryUI.on_translated(e,us) and us.tab_id=="transfers" then
    UI.refresh(game.get_player(e.player_index));return
  end
  if us.se_logistics and SELogisticsUI.on_translated(e,us.se_logistics) and us.tab_id=="transfers" and (us.se_logistics.view=="items" or us.se_logistics.view=="history") then
    UI.refresh(game.get_player(e.player_index))
  end
end

function UI.auto_refresh(phase, slots)
  for _, p in pairs(game.connected_players) do
    if (not phase or p.index % slots == phase % slots) and UI.is_open(p) then UI.refresh(p, true) end
  end
end

local function resize_window(player)
  local force = ForceScope.view(player)
  if force ~= ForceScope.force() then return ForceScope.run(force, resize_window, player) end
  local f = window(player)
  if not f then return false end
  local index = player.index
  local us = ustate(index)
  local key = window_key(player)
  local display_prefix = "^[^|]+|[^|]+|[^|]+|"
  if not us.window_key or us.window_key:gsub(display_prefix, "") ~= key:gsub(display_prefix, "")
    or SK.draw_pending(index) and not SK.zoom_draw_pending(index) then return false end
  local W, H = UI.dimensions(player.display_resolution, player.display_scale)
  local compact = player.mod_settings["ssk-allow-small-window"]
  if W < MIN_SAFE_WINDOW_WIDTH or (W < MIN_WINDOW_WIDTH and not (compact and compact.value)) then return false end
  local old_w, width = us.canvas_w, W - WINDOW_SIDE_CHROME
  local id = us.tab_id
  local state = id == "focus" and SK.focus_state(us) or us
  if (id == "sankey" or id == "focus") and SK.resize_crosses_breakpoint(state, old_w, width) then return false end

  -- Restart an interactive pass against the new viewport, including any sprites
  -- already rescaled by that pass. Full draws still go through window retirement.
  if SK.zoom_draw_pending(index) then SK.cancel_draw(index, nil, true) end
  ExportUI.close(f, player)
  ElectricityCharts.close_jump(us)
  close_balance_settings(player, us)
  SK.close_balance_overflow(player)
  close_chart_settings(us)
  SK.end_hover(index)

  f.style.width, f.style.height = W, H
  f.force_auto_center()
  local bar = f.ssk_window_bar
  if bar.ssk_force_picker then bar.ssk_force_picker.style.width = math.min(150, math.floor(W * 0.13)) end
  bar.ssk_surface_picker.style.width = math.min(240, math.floor(W * 0.22))
  us.canvas_w, us.canvas_h, us.window_key = width, math.max(100, H - 240), key
  local tabs = f.ssk_inner.ssk_tabs
  if id ~= "cells" then
    local cells = content(player, "cells")
    CellsUI.cancel_overview(index)
    SK.retire_cell_chart(index, CellsUI.plot(cells))
  end
  for _, tab in ipairs(tabs.tags.ssk_tab_ids) do
    local flow = content(player, tab)
    flow.style.maximal_width = width + 2 * TAB_PAD_X
    if tab ~= id and tab ~= "sankey" then flow.clear() end
  end
  local parked = storage.sk_parked and storage.sk_parked[index]
  if parked then
    local flow = content(player, "sankey")
    SK.close_flyouts(flow.ssk_chart)
    if SK.resize_crosses_breakpoint(us, old_w, width)
      or not SK.resize_chart(player, flow.ssk_chart, us, width, math.max(100, tab_pane_height(us) - SK.toolbar_height(us)), parked) then
      SK.drop_parked(index, true)
      flow.clear()
    end
  end
  if id == "sankey" or id == "focus" then
    local chart = content(player, id).ssk_chart
    SK.close_flyouts(chart)
    state = id == "focus" and SK.focus_state(us) or us
    if not chart or not SK.resize_chart(player, chart, state, width,
      math.max(100, tab_pane_height(us) - SK.toolbar_height(state))) then
      UI.refresh(player, false, true)
    end
  else
    local flow = content(player, id)
    if id == "cells" then
      CellsUI.cancel_overview(index)
      SK.retire_cell_chart(index, CellsUI.plot(flow))
    end
    flow.clear()
    UI.refresh(player, false, true)
  end
  ExportUI.close(f, player)
  sync_scroll_thumbs(player)
  return true
end

function UI.step_chart_draws(tick)
  for index, deadline in pairs(storage.ui_resize_pending or {}) do
    if tick >= deadline then
      clear_display_resize(index)
      local player = game.get_player(index)
      if player and player.valid and player.connected and UI.is_open(player) and not resize_window(player) then
        UI.open(player, nil, true)
      end
    end
  end
  -- Share the draw budget with data preparation while both queues have work.
  local drawing = storage.sk_draws or storage.sk_retired
  if (drawing and tick % 2 == 0) or not CellsUI.step_overviews(tick) then
    local player = SK.step_draws(tick)
    if player then sync_scroll_thumbs(player) end
  end
  SK.step_inspections(tick)
  for index in pairs(storage.ui_disposing or {}) do
    if not SK.retiring(index) then
      local owner = game.get_player(index)
      if owner then destroy_window(owner) else forget_hidden(index) end
    end
  end
end

function UI.on_display_changed(player)
  if not UI.is_open(player) then
    clear_display_resize(player.index)
    UI.discard_hidden(player)
  elseif game.tick_paused == false then
    storage.ui_resize_pending = storage.ui_resize_pending or {}
    storage.ui_resize_pending[player.index] = game.tick + DISPLAY_RESIZE_DEBOUNCE_TICKS
  elseif not resize_window(player) then
    UI.open(player, nil, true)
  end
end

function UI.on_surface_changed(player)
  if not UI.is_open(player) then return end
  local us = ustate(player.index)
  if us.sidx ~= sidx_for(player, us) then UI.refresh(player, false, true) end
end

function UI.on_force_changed(player)
  UI.ensure_button(player)
  UI.close(player, true)
  RateCard.close_scoped(player)
  local old = storage.ui and storage.ui[player.index]
  clear_view(player.index)
  if old and old.bal_grid_preferences then ustate(player.index).bal_grid_preferences = old.bal_grid_preferences end
end

function UI.on_chart_surface_deleted(index)
  local surface = game.surfaces[index]
  local canvas_deleted = surface and surface.name == Canvas.SURFACE
  for _, player in pairs(game.players) do
    local us = storage.ui and storage.ui[player.index]
    local parked = storage.sk_parked and storage.sk_parked[player.index]
    if parked and (parked.render.surface == index or canvas_deleted and parked.camera) then SK.drop_parked(player.index) end
    if us and (us.sidx == index or canvas_deleted) then UI.discard_hidden(player) end
    if us and (us.sidx == index or canvas_deleted and us.renderer == "poly") then
      SK.cancel_draw(player.index)
      CellsUI.cancel_overview(player.index)
      us.render_fingerprint = nil
      local render = storage.sk_render and storage.sk_render[player.index]
      if render then render.completed_canvas = nil end
    end
    RateCard.close_scoped(player, index)
    MachineStatus.on_surface_deleted(player, index)
  end
end

return UI
