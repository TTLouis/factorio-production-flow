local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
-- M4–M7 Sankey tab: toolbar (presets, scope, tiers, zoom, live), selection toolbar
-- (▲/▼, hide, group/collapse), and the canvas drawn with stretched ribbon sprites.

local S = require("shared.sprites")
local palette = require("shared.palette")
local Balance = require("scripts.balance")
local BalanceUI = require("scripts.balance_ui")
local View = require("scripts.view")
local Graph = require("scripts.graph")
local Sampler = require("scripts.sampler")
local Gr = require("scripts.groups")
local Canvas = require("scripts.canvas")
local Geometry = require("scripts.ribbon_geometry")
local MaterialPicker = require("scripts.material_picker")
local Watch = require("scripts.watch")
local Tooltip = require("scripts.tooltip")
local RecipeDetails = require("scripts.recipe_details")
local RateCard = require("scripts.rate_card_ui")

local SK = {}
local ZOOM_STEP = 1.25
local SIDEBAR_MIN_W = 690
local INSPECTOR_W = 328
local OVERVIEW_CHAIN_LIMIT = 80
local EMPTY_LIST = {}
local retire_layers
local zoom_charts = {}

local function round(v) return math.floor(v + 0.5) end

-- Last visits keeps six navigation entries. Older materials still anchor the Focus graph.
local HISTORY_LIMIT = 6
SK.MAX_WINDOW_WIDTH = 1840
local VISIT_WIDTH = 56
-- Even an otherwise empty toolbar cannot show more visits than this. Keep
-- the root and the newest drawable icons when traversing a very long chain.
local PREFIX_LIMIT = math.ceil(SK.MAX_WINDOW_WIDTH / VISIT_WIDTH)

local function trim_history(list, chart)
  while list and #list > HISTORY_LIMIT do
    local key = table.remove(list, 1)
    if chart and chart.view == "focus" and not chart.neighborhood then
      chart.focus_trail_prefix = chart.focus_trail_prefix or {}
      table.insert(chart.focus_trail_prefix, key)
      if #chart.focus_trail_prefix > PREFIX_LIMIT then table.remove(chart.focus_trail_prefix, 2) end
      chart.earlier_focus_materials = chart.earlier_focus_materials or {}
      chart.earlier_focus_materials[key] = true
    end
  end
end

function SK.defaults(us)
  us.view = us.view or "detail"
  us.tier_mode = us.tier_mode or "depth"
  us.input_depth = math.max(1, math.min(View.MAX_INPUT_DEPTH, us.input_depth or 1))
  us.preset = us.preset or "all"
  if us.view ~= "focus" then
    us.layout = us.layout or "clean"
    us.heights = us.heights or "sqrt"
    us.lines = us.lines or "curves"
  end
  us.zoom = us.zoom or 1
  if us.live == nil then us.live = true end
  if us.show_labels == nil then us.show_labels = false end
  us.hidden = us.hidden or {}
  us.collapsed = us.collapsed or {}
  us.pos = us.pos or {}
  us.last_order = us.last_order or {}
  trim_history(us.focus_hist, us)
  trim_history(us.focus_forward)
end

-- Same rate formatting as the Balance table, so a value reads identically in both.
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

local function rt(key)
  local t, n = string.match(key, "^(%a+)/(.+)$")
  if t == "group" then return "▣" end
  if not t or t == "utility" then return Loc.join("[img=", key, "]") end
  return Loc.join("[", t, "=", n, "]")
end

local function base_key(key) return (string.gsub(key, "#.*$", "")) end

local function material_key(n)
  local key = base_key(n.mining_material or (n.transport and n.transport.material) or n.key)
  local kind = key:match("^(%a+)/")
  return (kind == "item" or kind == "fluid") and key or nil
end

local function transport_caption(transport)
  local kind,name=transport.material:match("^(%a+)/(.+)$")
  local prototype=prototypes[kind] and prototypes[kind][name]
  return Loc(transport.direction=="imports" and "transport-flow-import-material" or "transport-flow-export-material",
    prototype and prototype.localised_name or name)
end
local function transport_tags(transport,node,us)
  local tags={ssk_ui="transport_history",ssk_sk=node and "node" or "ribbon",key=node and node.key,fx=us and us.view=="focus"}
  for key,value in pairs(transport.history or {}) do tags[key]=value end
  return tags
end
local function method_name(method)
  if method=="cargo-pod" then return Loc("transport-history-cargo-pods") end
  return Loc(method=="cannon" and "se-ui-cannon" or "se-ui-rocket")
end
local function transport_tooltip(transport,clickable)
  local evidence=transport.evidence
  local parts={transport_caption(transport),"\n",
    Loc("transport-flow-sent",evidence.sent~=nil and string.format("%.0f",evidence.sent) or "—"),"\n",
    Loc("transport-flow-received",evidence.received~=nil and string.format("%.0f",evidence.received) or "—"),"\n",
    transport.rate~=nil and Loc("transport-flow-boundary-rate",fmt(transport.rate)) or Loc("transport-flow-unknown")}
  for i,route in ipairs(evidence.routes or {}) do
    if i>8 then parts[#parts+1]=Loc.join("\n",Loc("transport-flow-more-routes",#evidence.routes-8));break end
    parts[#parts+1]=Loc.join("\n",method_name(route.method)," · ",route.remote_name or Loc("se-ui-unknown-surface"))
  end
  if evidence.sent_partial or evidence.received_partial then parts[#parts+1]=Loc.join("\n",Loc("transport-flow-partial")) end
  if clickable then parts[#parts+1]=Loc.join("\n",Loc("transport-flow-open-history")) end
  return Tooltip.lines(parts)
end
local function external_supply(n)
  if not n.external_imports then return nil end
  local parts={Loc("transport-flow-external-supply")}
  for _,entry in ipairs(n.external_imports) do
    parts[#parts+1]="\n"
    parts[#parts+1]=transport_tooltip({direction="imports",material=entry.material,evidence=entry.evidence,rate=entry.evidence.received_rate})
  end
  return Tooltip.lines(parts)
end

local function mining_caption(n)
  local kind, name = n.mining_material:match("^(%a+)/(.+)$")
  if kind == "group" and n.ginfo then
    return Loc("mining-flow-caption", n.mining_group_name or n.ginfo.localised_name or n.ginfo.name or name)
  end
  local proto = (kind == "item" or kind == "fluid") and prototypes[kind][name]
  return Loc("mining-flow-caption", proto and proto.localised_name or name)
end

local function display_name(n)
  if n.mining then return mining_caption(n) end
  if n.transport then return transport_caption(n.transport) end
  if n.caption then return n.caption end
  if n.kind == "group" then return Loc(n.flow_kind == "fluid" and "group-fluid-count" or "group-item-count", n.ginfo.localised_name or n.ginfo.name, #n.members) end
  local kind, name = base_key(n.key):match("^(%a+)/(.+)$")
  local proto = prototypes[kind] and prototypes[kind][name]
  return proto and proto.localised_name or (name or n.key):gsub("%-", " ")
end

local function units(n)
  return (n.kind == "fluid" or n.flow_kind == "fluid") and Loc("unit-fluid-rate")
    or n.kind == "recipe" and Loc("sankey-crafts-s") or Loc("history-items-s")
end

local function folded_member_rate(member)
  return Loc("history-formatted", fmt(member.rate), units({kind = member.flow_kind}))
end

local function sprite_for(n)
  if n.mining then return n.mining_sprite or n.mining_material end
  if n.transport then return n.transport.material end
  if n.sprite then return n.sprite end
  if n.kind == "group" then
    local t, name = string.match(n.members[1], "^(%a+)/(.+)$")
    return Loc.join(t, "/", name)
  end
  return base_key(n.key)
end

local function localised_name(n)
  if n.mining then return mining_caption(n) end
  if n.transport then return transport_caption(n.transport) end
  if n.caption then return n.caption end
  if n.kind == "group" then return n.ginfo.localised_name or n.ginfo.name end
  local kind, name = base_key(n.key):match("^(%a+)/(.+)$")
  local proto = prototypes[kind] and prototypes[kind][name]
  return proto and proto.localised_name or (name or n.key):gsub("%-", " ")
end

local function recipe_name(key)
  return localised_name({key=key})
end

local function observed_recipe_icons(player, us)
  local observations = Sampler.machine_status(us.sidx or player.surface.index, ForceScope.view_index(player)) or {}
  local icons = {}
  return function(key)
    if not key then return end
    if icons[key] == nil then
      local row = observations[key:sub(8)]
      local machines = {}
      for name in pairs(row and row.entities or {}) do machines[#machines + 1] = name end
      table.sort(machines)
      for i, name in ipairs(machines) do machines[i] = rt("entity/" .. name) end
      icons[key] = #machines > 0 and Loc.join_list(machines, " ") or false
    end
    return icons[key] or nil
  end
end

local function mining_tooltip(n, seconds)
  local parts = { mining_caption(n), "\n", Loc("mining-flow-measured",
    Loc("history-formatted", fmt(n.mining_rate), units(n)), Sampler.duration(seconds)) }
  local names = {}
  for name in pairs(n.mining.resources) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    local row = n.mining.resources[name]
    local resource = prototypes.entity[name]
    parts[#parts + 1] = Loc.join("\n", resource and resource.localised_name or name)
    local drills = {}
    for drill in pairs(row.drills) do drills[#drills + 1] = drill end
    table.sort(drills)
    for _, drill in ipairs(drills) do
      local proto = prototypes.entity[drill]
      parts[#parts + 1] = Loc.join("\n", Loc("mining-flow-drills", rt("entity/" .. drill),
        proto and proto.localised_name or drill, row.drills[drill]))
    end
    if row.input then
      parts[#parts + 1] = Loc.join("\n", Loc("mining-flow-required-fluid", rt(row.input),
        localised_name({ key = row.input })))
    end
  end
  parts[#parts + 1] = Loc.join("\n", Loc("mining-flow-select"))
  return Tooltip.lines(parts)
end

local function ribbon_tooltip(link, recipe_icons)
  if link.tooltip then return link.tooltip end
  if link.transport then return transport_tooltip(link.transport,true) end
  local function name(node)
    return { "", rt(sprite_for(node)), " ", localised_name(node) }
  end
  local material = link.a.kind == "recipe" and link.b or link.a
  -- A ribbon can carry only part of the folded node's total.
  local rate_units
  if link.fluid_rate == link.rate then
    rate_units = Loc("unit-fluid-rate")
  elseif link.fluid_rate == 0 then
    rate_units = Loc("history-items-s")
  elseif not link.fluid_rate then
    rate_units = units(material)
  end
  local rate = string.format("%.5g", link.rate)
  local parts = { name(link.a), " → ", name(link.b),
    Loc("sankey-total-flow", rate_units and rate or Loc("rate-per-second", rate), rate_units or "") }
  if not rate_units then parts[#parts + 1] = Loc.join("\n", Loc("inspector-folded-mixed-rate")) end
  local details = link.details or {}
  if #details > 0 then parts[#parts + 1] = Loc("sankey-flow-by-recipe") end
  table.sort(details, function(a, b)
    if a.rate ~= b.rate then return a.rate > b.rate end
    if a.from ~= b.from then return a.from < b.from end
    if a.to ~= b.to then return a.to < b.to end
    return a.recipe < b.recipe
  end)
  for _, detail in ipairs(details) do
    local from = { key = detail.from, kind = detail.from:match("^(%a+)/") }
    local to = { key = detail.to, kind = detail.to:match("^(%a+)/") }
    local icons = recipe_icons and recipe_icons(detail.recipe)
    local row = { "", icons and Loc.join("\n", icons, " ") or "\n", name(from), " → ", name(to),
      Loc.join("  ", Loc("history-formatted", string.format("%.5g", detail.rate), units(from.kind == "recipe" and to or from))) }
    if detail.recipe ~= detail.from and detail.recipe ~= detail.to then
      row[#row + 1] = Loc.join(" ", Loc("flow-via-recipe", recipe_name(detail.recipe)))
    end
    parts[#parts + 1] = row
  end
  if link.note then parts[#parts + 1] = Loc.join("\n", link.note) end
  return Tooltip.lines(parts)
end

local function recipe_lines(node, rows, limit, recipe_icons)
  local lines = {}
  limit = limit or #rows
  for i = 1, math.min(#rows, limit) do
    local row = rows[i]
    local icons = recipe_icons and recipe_icons(row.recipe)
    local caption = recipe_name(row.recipe)
    if icons then caption = Loc.join(icons, " ", caption) end
    lines[#lines + 1] = Loc("sankey-recipe-rate", caption, fmt(row.rate), units(node))
  end
  if #rows > limit then
    local rate = 0
    for i = limit + 1, #rows do rate = rate + rows[i].rate end
    lines[#lines + 1] = Loc("sankey-more-recipe-rates", #rows - limit, fmt(rate), units(node))
  end
  return lines
end

local function recipe_summary(node, limit, recipe_icons, masked_only)
  local r, lines = node.recipe_rows, {}
  if not r then return lines end
  local function add(title, rows)
    if #rows == 0 then return end
    lines[#lines + 1] = title
    for _, line in ipairs(recipe_lines(node, rows, limit, recipe_icons)) do lines[#lines + 1] = line end
  end
  if not masked_only then
    add(Loc("sankey-made-by"), r.made)
    add(Loc("sankey-used-by"), r.used)
  end
  if #r.masked_made + #r.masked_used > 0 then
    lines[#lines + 1] = Loc("sankey-masked-recipes")
    add(Loc("sankey-made-by"), r.masked_made)
    add(Loc("sankey-used-by"), r.masked_used)
  end
  return lines
end

local function label_toggle(row, us)
  return row.add { type = "checkbox", name = "ssk_show_labels", caption = Loc("sankey-show-labels"),
    state = us.show_labels == true, tags = { ssk_sk = "show_labels" },
    tooltip = Loc("sankey-keep-all-names-and-rates-visible-otherwise") }
end
SK.label_toggle = label_toggle

local function live_toggle(row, us)
  return row.add { type = "checkbox", caption = Loc("sankey-auto-update-chart"), state = us.live, tags = { ssk_sk = "live" },
    tooltip = Loc("sankey-redraw-this-chart-every-5-seconds-sampling") }
end

---------------------------------------------------------------------------
-- placement (negative-margin absolute positioning, verified in M0)
---------------------------------------------------------------------------
-- Keep wrappers tight around their children: empty space in a tall flow catches
-- clicks meant for earlier rows. Cancel height and Y in separate equal lengths,
-- so fractional GUI scaling cannot accumulate rounding drift between overlays.
local function place_raw(e, x, y, w, h, reset)
  local s = e.style
  s.width, s.height = w, h
  s.left_margin, s.right_margin = x, 0
  s.top_margin, s.bottom_margin = y, -(y + h)
  if e.type == "flow" then
    s.bottom_margin = -h
    reset = reset or e.parent.add { type = "empty-widget", ignored_by_interaction = true,
      tags = { ssk_position_reset = true } }
    reset.style.width, reset.style.height = 0, 0
    reset.style.left_margin, reset.style.bottom_margin = 0, 0
    reset.style.top_margin = -y
    return reset
  end
end

-- Round the edges together in layout coordinates. The ribbon sprite path
-- also accounts for Factorio truncating each scaled widget size separately.
local function place(e, x, y, w, h, reset)
  local x2, y2 = round(x + w), round(y + h)
  x, y = round(x), round(y)
  w, h = math.max(1, x2 - x), math.max(1, y2 - y)
  local p = e.parent
  if p and p.tags and p.tags.ssk_wrap then
    reset = place_raw(p, x, y, w, h, reset)
    e.style.width, e.style.height = w, h
    e.style.top_margin = 0
  else
    reset = place_raw(e, x, y, w, h, reset)
  end
  return reset
end

local function add_sprite(parent, sprite, tooltip, direction)
  local f = parent.add { type = "flow", direction = direction or "horizontal", tags = { ssk_wrap = true } }
  f.style.padding = 0
  if direction == "vertical" then f.style.vertical_spacing = 0 else f.style.horizontal_spacing = 0 end
  local e = f.add { type = "sprite", sprite = sprite, tooltip = tooltip, resize_to_sprite = false }
  e.style.stretch_image_to_widget_size = true
  return e
end

---------------------------------------------------------------------------
-- toolbar
---------------------------------------------------------------------------
local ACTION_SPRITES = {
  f_back = "left_arrow", f_forward = "right_arrow", center_selection = "center",
  reflow = "refresh", chart_settings = "ssk-gear", reset_layout = "reset",
  unpin = "track_button", inputs_more = "add", overview_reset = "collapse",
  up = "indication_arrow", down = "down_arrow", hide = "filter_blacklist", expand = "expand", collapse = "collapse",
  new_group = "add", ungroup = "reset", deselect = "close", unhide_all = "grid_view",
}
local function button(parent, caption, action, tooltip, extra)
  local tags = { ssk_sk = action }
  if extra then for k, v in pairs(extra) do tags[k] = v end end
  local sprite = ACTION_SPRITES[action]
  if sprite then
    return parent.add { type = "sprite-button", style = action == "reset_layout" and "tool_button_red" or "tool_button",
      sprite = sprite:find("^ssk%-") and sprite or Loc.join("utility/", sprite), tooltip = tooltip or caption, tags = tags }
  end
  -- Vanilla has no zoom or fit utility sprite. Its square tool button keeps
  -- the game graphics, hover state, dimensions and click sound for these captions.
  assert(action == "zoom_in" or action == "zoom_out" or action == "zoom_fit" or action == "inputs_less", Loc("sankey-missing-toolbar-sprite", action))
  local b = parent.add { type = "button", style = "tool_button", caption = caption, tooltip = tooltip or caption, tags = tags }
  if action ~= "zoom_fit" then b.style.width = 28 end
  return b
end

local function small(parent, caption)
  return parent.add { type = "label", caption = caption }
end

-- secondary guidance text: small and grey in every toolbar
local function hint(parent, caption, width)
  local l = parent.add { type = "label", caption = caption }
  l.style.font = "default-small"
  l.style.font_color = { 0.65, 0.65, 0.65 }
  l.style.single_line = false
  l.style.maximal_width = width
  return l
end

-- Controls shared by the Balance chart, Focus and Full Sankey toolbars. Each one
-- has the same caption, order, width and tooltip wherever it appears.
-- Toolbar strip spacing, the same on every chart: 12 px at the sides, 8 px above,
-- below and between rows. The first row is slot height (the material slot);
-- later rows are tool-button height.
local STRIP_PAD_X, STRIP_PAD_Y, FIRST_ROW_H, ROW_H = 12, 8, 40, 28
local COMPACT_TOOLBAR_W = 1280
local CELL_ENTRY_TOOLBAR_W = 720

local function option_row(bar, name)
  local row = bar.add { type = "flow", name = name, direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 8
  row.style.height = ROW_H
  return row
end

local function right_group(row, us, has_middle)
  row.style.width = math.max(240, (us.toolbar_width or us.canvas_w or 900) - 2 * STRIP_PAD_X)
  if not has_middle then
    local spacer = row.add { type = "empty-widget", tags = { ssk_toolbar_spacer = true } }
    spacer.style.horizontally_stretchable = true
    spacer.style.minimal_width = 16
    spacer.style.height = 1
  end
  local right = option_row(row, "ssk_toolbar_actions")
  right.tags = { ssk_toolbar_side = "right" }
  return right
end

local function dropdown(row, caption, items, index, action, tooltip)
  small(row, caption)
  local d = row.add { type = "drop-down", items = items, selected_index = index, tags = { ssk_sk = action }, tooltip = tooltip }
  d.style.width = 150
  return d
end

local function widths_picker(row, us)
  return dropdown(row, Loc("sankey-widths"), { Loc("sankey-proportional"), Loc("sankey-compressed") }, us.heights == "linear" and 1 or 2, "f_heights",
    Loc("sankey-proportional-linear-rate-widths-compressed-square-root"))
end

local function colors_picker(row, us)
  return dropdown(row, Loc("sankey-colors"), { Loc("sankey-destination"), Loc("sankey-source") }, us.color_mode == "source" and 2 or 1, "balance_colors",
    Loc("sankey-destination-ribbons-feeding-the-same-node-share"))
end

local function lines_picker(row, us)
  return dropdown(row, Loc("sankey-lines"), { Loc("sankey-curves"), Loc("sankey-right-angles") }, us.lines == "metro" and 2 or 1, "f_lines",
    Loc("sankey-right-angles-steep-ribbons-run-vertically-and"))
end

local function zoom_buttons(row, compact, zoom)
  button(row, "−", "zoom_out", Loc("sankey-zoom-out"))
  if zoom then
    local value = row.add{type="label", name="ssk_zoom", caption=Loc("sankey-chart-zoom", round(zoom * 100)),
      tooltip=Loc("sankey-zoom-wheel-tip")}
    value.style.width = 56
    value.style.horizontal_align = "center"
    button(row, "+", "zoom_in", Loc("sankey-zoom-in"))
    button(row, Loc("sankey-fit"), "zoom_fit", Loc("sankey-fit-entire-chart"))
  else
    button(row, Loc("sankey-fit"), "zoom_fit", Loc("sankey-fit-the-chart-to-the-window-while"))
    button(row, "+", "zoom_in", Loc("sankey-zoom-in"))
  end
  if not compact then button(row, Loc("sankey-center"), "center_selection", Loc("sankey-center-the-selected-item-or-the-whole")) end
end

SK.zoom_buttons = zoom_buttons
function SK.zoom_caption(us, pending, zoom)
  zoom = zoom or (us.view == "focus" and us.zoom or us.render_zoom) or 1
  return Loc(pending and "sankey-chart-zoom-pending" or "sankey-chart-zoom", round(zoom * 100))
end

function SK.step_zoom(us, direction, skip_clamped)
  if us.view == "focus" or us.neighborhood then
    local zoom = us.zoom or 1
    local step = direction > 0 and ZOOM_STEP or 1 / ZOOM_STEP
    local target = math.max(0.25, math.min(8, zoom * step))
    if skip_clamped and target == zoom then return false end
    us.zoom, us.zoom_pending = target, true
  else
    local zoom = us.render_zoom or 1
    local tenth = round(zoom * 100) / 10
    local next_step = direction > 0 and math.floor(tenth) + 1 or math.ceil(tenth) - 1
    local target = math.max(math.min(0.02, zoom), math.min(2.5, next_step / 10))
    if skip_clamped and target == zoom then return false end
    us.chart_zoom = target
    us.chart_fit, us.center_pending, us.zoom_pending, us.fit_pending = false, true, true, nil
  end
  return true
end

local function reflow_button(row)
  button(row, Loc("sankey-reflow"), "reflow", Loc("sankey-recalculate-node-order-and-spacing-auto-update"))
end

local function settings_button(row, us)
  local b = button(row, Loc("sankey-chart-settings"), "chart_settings",
    Loc("sankey-chart-settings-widths-colors-lines-layout-and"))
  b.name = "ssk_chart_settings"
  b.toggled = us.settings_open == true
  return b
end
SK.settings_button = settings_button

-- Chart settings float over the chart's top-right corner, so opening them never
-- moves or resizes the chart. Every row is a 28 px control, so the frame height
-- is known and the panel takes no layout height of its own.
local function settings_panel(c, us, L, W, viewH, allow_auto_update)
  if c.ssk_settings then c.ssk_settings.destroy() end
  if not us.settings_open then return end
  local cell_chart = us.is_cell_chart == true
  local full = us.view ~= "focus" and not cell_chart
  local panel = c.add { type = "frame", name = "ssk_settings", style = "frame", direction = "vertical" }
  -- The inner frame draws 8 px outside its bounds. Leave another 8 px visible
  -- below that graphic, matching the outer frame's side inset.
  panel.style.bottom_padding = 16
  local title = panel.add { type = "flow", direction = "horizontal" }
  title.style.vertical_align = "center"
  title.style.height = 24
  title.style.bottom_margin = 8
  title.add { type = "label", caption = Loc("sankey-chart-settings"), style = "frame_title", ignored_by_interaction = true }
  title.add { type = "empty-widget", ignored_by_interaction = true }.style.horizontally_stretchable = true
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = Loc("sankey-close-chart-settings-esc"), tags = { ssk_sk = "chart_settings" } }
  local inner = panel.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  local grid = inner.add { type = "table", column_count = 2 }
  grid.style.vertical_spacing = 8
  grid.style.horizontal_spacing = 12
  local rows = 0
  local function line(caption)
    rows = rows + 1
    local name = grid.add { type = "flow", direction = "horizontal" }
    name.style.vertical_align = "center"
    name.style.height = 28
    small(name, caption)
    local cell = grid.add { type = "flow", direction = "horizontal" }
    cell.style.vertical_align = "center"
    cell.style.horizontal_spacing = 8
    cell.style.height = 28
    return cell
  end
  local function picker(caption, items, index, action, tooltip)
    local d = line(caption).add { type = "drop-down", items = items, selected_index = index, tags = { ssk_sk = action }, tooltip = tooltip }
    d.style.width = 180
    return d
  end
  picker(Loc("sankey-widths"), { Loc("sankey-proportional"), Loc("sankey-compressed") }, us.heights == "linear" and 1 or 2, "f_heights",
    Loc("sankey-proportional-linear-rate-widths-compressed-square-root"))
  picker(Loc("sankey-colors"), { Loc("sankey-destination"), Loc("sankey-source") }, us.color_mode == "source" and 2 or 1, "balance_colors",
    Loc("sankey-destination-ribbons-feeding-the-same-node-share"))
  picker(Loc("sankey-lines"), { Loc("sankey-curves"), Loc("sankey-right-angles") }, us.lines == "metro" and 2 or 1, "f_lines",
    Loc("sankey-right-angles-steep-ribbons-run-vertically-and"))
  if us.neighborhood then
    local cell = line(Loc("sankey-inputs"))
    local fewer = button(cell, "−", "inputs_less", Loc("sankey-hide-the-furthest-upstream-step"))
    fewer.enabled = (us.input_depth or 1) > 1
    local more = button(cell, Loc("sankey-expand-inputs"), "inputs_more", Loc("sankey-reveal-another-upstream-production-step-up-to"))
    more.enabled = (us.input_depth or 1) < View.MAX_INPUT_DEPTH
    small(cell, Loc("input-step-count", us.input_depth or 1))
  elseif cell_chart then
    -- Cells Flow shares Widths, Colors, Lines, Auto-update and layout actions.
  elseif not full then
    picker(Loc("sankey-steps"), { "1", "2", "3" }, us.focus_steps or 2, "f_steps", Loc("sankey-item-steps-to-include-upstream-and-downstream"))
  else
    picker(Loc("sankey-layout"), { Loc("sankey-routed-columns"), Loc("sankey-swimlanes") }, (us.layout == "lanes") and 2 or 1, "layout",
      Loc("sankey-routed-columns-reserve-item-headers-and-long"))
    local tiers = picker(Loc("sankey-tiers-by"), { Loc("sankey-tech-era-depth"), Loc("sankey-production-depth") },
      (us.view == "overview" or us.tier_mode == "depth") and 2 or 1, "tier_mode",
      Loc("sankey-overview-uses-production-depth-because-groups-span"))
    tiers.enabled = us.view ~= "overview"
    local titems, lo_i, hi_i = {}, 1, 1
    us.tier_vals = {}
    for i, t in ipairs(L and L.all_tiers or {}) do
      titems[i] = View.tier_label(t)
      us.tier_vals[i] = t
      if us.tier_lo and t <= us.tier_lo + 1e-9 then lo_i = i end
      if not us.tier_hi or t <= us.tier_hi + 1e-9 then hi_i = i end
    end
    if #titems == 0 then titems = { Loc("sankey-t0") } end
    local range = line(Loc("sankey-range"))
    range.add { type = "drop-down", items = titems, selected_index = lo_i, tags = { ssk_sk = "tier_lo" } }.style.width = 86
    small(range, Loc("sankey-to"))
    range.add { type = "drop-down", items = titems, selected_index = math.max(lo_i, hi_i), tags = { ssk_sk = "tier_hi" } }.style.width = 86
    line("").add { type = "checkbox", caption = Loc("sankey-split-raw-inputs"), state = us.split_raw ~= false, tags = { ssk_sk = "split_raw" },
      tooltip = Loc("sankey-ores-oil-water-get-one-copy-per") }
  end
  if allow_auto_update ~= false then
    local live = live_toggle(line(""), us)
    if us.oversized then
      live.enabled, live.state = false, false
      live.tooltip = Loc("sankey-size-unlimited")
    end
  end
  local actions = line("")
  if not full then
    button(actions, Loc("sankey-center"), "center_selection",
      Loc(us.is_electricity_chart and "elec-chart-center-tip" or "sankey-center-the-selected-material"))
  end
  reflow_button(actions)
  button(actions, Loc("sankey-unpin"), "unpin", full and Loc("sankey-clear-the-pinned-highlight-click-a-node") or Loc("sankey-clear-the-pinned-chain-highlight"))
  if full then button(actions, Loc("sankey-reset-layout"), "reset_layout", Loc("sankey-forget-manual-ordering-hidden-items-and-collapsed")) end
  -- Include the native 4 px gap between the title and content, so the inner
  -- frame and last controls stay inside the outer frame's bottom padding.
  local width, height = full and 360 or 330, 4 + 24 + 8 + 4 + 24 + rows * 28 + (rows - 1) * 8 + 16
  local top = -viewH + 8
  panel.style.width, panel.style.height = width, height
  panel.style.left_margin = math.max(0, W - width - 24)
  panel.style.top_margin, panel.style.bottom_margin = top, -(top + height)
end

function SK.cell_settings(c, chart, width, height, measured)
  settings_panel(c, chart, nil, width, height, measured)
end

local function material_caption(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  local proto = prototypes[kind] and prototypes[kind][name]
  return { "", Loc.join("[", kind, "=", name, "] "), proto and proto.localised_name or name:gsub("%-", " ") }
end

-- History after the item picker on the same line: Back/Forward, the Last visits
-- list, the visited icons leading to the current material, and Clear.
local function separate_trail_row(us)
  return us and us.view == "focus" and not us.neighborhood and (us.canvas_w or 900) < 1000
end

local function separate_focus_actions(us)
  if us and us.view == "focus" and us.neighborhood and us.balance_cell_entries then
    return (us.canvas_w or 900) < CELL_ENTRY_TOOLBAR_W
  end
  return separate_trail_row(us) and (us.canvas_w or 900) < SIDEBAR_MIN_W
end

local function history_controls(row, us, trail_row)
  local divider = row.add { type = "line", direction = "vertical" }
  divider.style.height = ROW_H
  local back, forward = us.focus_hist or {}, us.focus_forward or {}
  local caption = material_caption
  local previous = button(row, "◀", "f_back", #back > 0 and Loc("sankey-back-to", caption(back[#back])) or Loc("sankey-no-previous-material"))
  previous.enabled = #back > 0
  local next_ = button(row, "▶", "f_forward", #forward > 0 and Loc("sankey-forward-to", caption(forward[#forward])) or Loc("sankey-no-next-material"))
  next_.enabled = #forward > 0
  local items, steps = { Loc("sankey-last-visits") }, {}
  for i = #(us.focus_hist or {}), 1, -1 do
    steps[#steps + 1] = -(#back - i + 1)
    items[#items + 1] = { "", "◀ ", caption(back[i]) }
  end
  for i = #forward, 1, -1 do
    steps[#steps + 1] = #forward - i + 1
    items[#items + 1] = { "", "▶ ", caption(forward[i]) }
  end
  local recent = row.add { type = "drop-down", items = items, selected_index = 1,
    tags = { ssk_sk = "f_history", steps = steps }, tooltip = Loc("sankey-jump-to-a-material-you-viewed-earlier") }
  local width = us.toolbar_width or us.canvas_w or 900
  recent.style.width = width < 1200 and 104 or 160
  recent.enabled = #items > 1
  -- Pin both ends. Only the middle of the trail yields space to toolbar actions.
  local prefix = us.focus_trail_prefix or {}
  local available = width - (trail_row and 248 or width < 1200 and 944 or 1000)
  row = trail_row or row
  local past_count = #prefix + #back
  local first_recent = 2
  if past_count * VISIT_WIDTH > available then
    local recent_slots = math.max(0, math.floor((available - 24) / VISIT_WIDTH) - 1)
    first_recent = math.max(2, past_count - recent_slots + 1)
  end
  local function visit(i)
    local key = prefix[i] or back[i - #prefix]
    local icon
    if i <= #prefix then
      icon = row.add { type = "sprite", sprite = key, tooltip = caption(key), resize_to_sprite = false }
    else
      icon = row.add { type = "sprite-button", style = "slot_button", sprite = key,
        tooltip = Loc("sankey-return-to", caption(key)), tags = { ssk_sk = "f_trail", steps = i - past_count - 1 } }
    end
    icon.style.size = 28
  end
  local function arrow()
    local label = row.add { type = "label", caption = "→", ignored_by_interaction = true }
    label.style.font, label.style.font_color = "default-bold", {1, 1, 1}
  end
  if past_count > 0 then
    visit(1)
    if first_recent > 2 then small(row, "…") end
    if first_recent <= past_count or us.focus then arrow() end
  end
  for i = first_recent, past_count do
    visit(i)
    if i < past_count or us.focus then
      arrow()
    end
  end
  if past_count > 0 and us.focus then
    local current = row.add { type = "sprite", name = "ssk_trail_current", sprite = us.focus,
      tooltip = caption(us.focus), resize_to_sprite = false }
    current.style.size = 28
  end
  local clear = row.add { type = "button", style = "red_button", caption = Loc("focus-clear-selection-history"),
    tags = { ssk_sk = "f_clear_history" },
    tooltip = Loc("sankey-clear-selected-material-and-last-visits") }
  clear.enabled = us.focus ~= nil or #back + #forward > 0
end

-- Every toolbar row sits in one subheader strip across the top of the chart panel,
-- as vanilla panels put their controls.
local function toolbar_strip(bar, us)
  bar.clear()
  local strip = bar.add { type = "frame", name = "ssk_toolbar_strip", style = "subheader_frame",
    direction = "vertical", tags = { ssk_primary_controls = true } }
  strip.style.height = SK.toolbar_height(us)
  strip.style.horizontally_stretchable = true
  strip.style.left_padding, strip.style.right_padding = STRIP_PAD_X, STRIP_PAD_X
  strip.style.top_padding, strip.style.bottom_padding = STRIP_PAD_Y, STRIP_PAD_Y
  local rows = strip.add { type = "flow", name = "ssk_toolbar_rows", direction = "vertical" }
  local first = option_row(rows, "ssk_toolbar_main")
  first.style.height = FIRST_ROW_H
  return first
end

local function machine_action(parent, key, recipe)
  return parent.add { type = "sprite-button", name = "ssk_machine_action", style = "tool_button", sprite = "utility/map",
    tags = { ssk_ui = "machine_status", key = key }, tooltip = Loc(recipe and "recipe-inspector-machines-tip"
      or "sankey-inspect-machines-that-make-or-use-this") }
end

local function sidebar_button(row, us)
  local expanded = not us.sidebar_folded
  local button = row.add{type="sprite-button", name="ssk_sidebar_toggle", style="tool_button",
    sprite=expanded and "utility/forward_arrow_black" or "utility/backward_arrow_black",
    tooltip=expanded and Loc("sankey-hide-overview-details") or Loc("sankey-show-overview-details"),
    tags={ssk_sk="sidebar_toggle"}}
  button.toggled = expanded
  button.enabled = us.view ~= "focus" or us.focus ~= nil
end

local function folded_back(heading, us, key)
  local back = heading.ssk_folded_back
  local history = us.focus_hist
  local visit = us.folded_visit
  if visit and visit.to == key and history and visit.from == history[#history] then
    local tip = Loc("sankey-back-to", material_caption(visit.from))
    if not back then
      back = heading.add { type = "sprite-button", name = "ssk_folded_back", index = 1, style = "tool_button",
        sprite = "utility/left_arrow", tags = { ssk_sk = "f_back" } }
    end
    back.tooltip = tip
  elseif back then
    back.destroy()
    back = nil
  end
  local name = heading.ssk_material_name
  if name then name.style.maximal_width = back and 124 or 160 end
end

local function focus_toolbar(bar, us, player)
  local main = toolbar_strip(bar, us)
  if us.neighborhood then
    local heading = MaterialPicker.add_heading(main, us.toolbar_width)
    MaterialPicker.update_heading(heading, us.focus)
    folded_back(heading, us, us.focus)
  else
    small(main, Loc("material-picker-item-fluid"))
    MaterialPicker.button(main, us.focus, "focus")
    local trail_row = separate_trail_row(us) and option_row(main.parent, "ssk_trail_row") or nil
    history_controls(main, us, trail_row)
  end
  local action_row = separate_focus_actions(us) and option_row(main.parent, "ssk_focus_actions") or main
  local actions = right_group(action_row, us)
  if us.neighborhood then
    actions.add { type = "sprite-button", name = "ssk_watch_action", style = "tool_button", sprite = "utility/warning",
      tags = { ssk_ui = "watch" }, tooltip = Loc("sankey-configure-this-material-s-watch") }
  end
  machine_action(actions).enabled = us.focus ~= nil
  actions.add{type = "sprite-button", name = "ssk_rate_card_action", style = "tool_button", sprite = "utility/clock",
    enabled = us.focus ~= nil, tags = {ssk_ui = "rate_card"}, tooltip = Loc("rate-card-open")}
  zoom_buttons(actions, true, us.zoom or 1)
  label_toggle(actions, us)
  if not us.neighborhood then sidebar_button(actions, us) end
  settings_button(actions, us)
end

function SK.update_balance_actions(panel, us, chart, player_index)
  local key = chart.focus
  local bar = panel.ssk_bar
  local strip = bar and bar.ssk_toolbar_strip
  local rows = strip and strip.ssk_toolbar_rows
  local main = rows and rows.ssk_toolbar_main
  local separate = rows and rows.ssk_focus_actions
  local action_row = separate or main
  local actions = action_row and action_row.ssk_toolbar_actions
  if not actions then return end
  if main.ssk_material_heading then folded_back(main.ssk_material_heading, chart, key) end
  local watch, machines = actions.ssk_watch_action, actions.ssk_machine_action
  watch.enabled = Watch.available(player_index, us, key)
  watch.toggled = watch.enabled and Watch.get(us, us.sidx, key) ~= nil
  watch.tooltip = watch.enabled and Loc("sankey-configure-this-material-s-watch-on-the")
    or Loc("sankey-star-this-material-or-its-group-to")
  machines.enabled = key ~= nil
  if actions.ssk_rate_card_action then actions.ssk_rate_card_action.enabled = key ~= nil end
  return separate ~= nil
end

local function selection_links(row, key, focus_key)
  local function pair(name)
    local flow = row.add{type="flow", name=name, direction="horizontal"}
    flow.style.horizontal_spacing, flow.style.vertical_align = 4, "center"
    return flow
  end
  if key ~= focus_key then
    local focus = pair("ssk_selection_focus")
    focus.add{type="sprite-button", style="tool_button", sprite="utility/right_arrow",
      tooltip=Loc("sankey-open-material-in-focus"), tags={ssk_ui="sankey_material_tab", target="focus", key=key}}
    small(focus, Loc("ui-focus")).style.font = "default-small"
  end
  local balance = pair("ssk_selection_balance")
  balance.add{type="sprite-button", style="tool_button", sprite="utility/list_view",
    tooltip=Loc("sankey-open-material-in-balance"), tags={ssk_ui="sankey_material_tab", target="balance", key=key}}
  small(balance, Loc("ui-balance")).style.font = "default-small"
  local machines = pair("ssk_selection_machines")
  machine_action(machines, key)
  small(machines, Loc("sankey-selection-machines")).style.font = "default-small"
end

local function selection_controls(parent, n, us, player, width)
  local function section(name, caption)
    local flow = parent.add{type="flow", name=name, direction="vertical"}
    flow.style.vertical_spacing = 4
    flow.add{type="label", style="caption_label", caption=caption}
    return flow
  end
  local layout = section("ssk_selection_layout", Loc("sankey-selection-layout"))
  local row = option_row(layout)
  if us.layout == "lanes" then
    button(row, "▲", "up", Loc("sankey-move-up-shift-to-top-at-the"))
    button(row, "▼", "down", Loc("sankey-move-down-shift-to-bottom-at-the"))
  end
  button(row, Loc("sankey-hide"), "hide", Loc("sankey-hide-this-node-its-flow-becomes-stubs"))
  if n.kind == "group" then
    button(row, Loc("sankey-expand-group"), "expand", Loc("sankey-show-this-group-s-members-and-their"), { gid = n.group })
  elseif not n.base then
    button(row, Loc("sankey-collapse-group"), "collapse", Loc("sankey-merge-all-visible-members-of-this-group"), { gid = n.group })
  end
  if n.base then
    hint(layout, Loc("sankey-raw-input-split-per-lane-untick-split"), width)
  elseif n.kind ~= "group" then
    local divider = parent.add{type="line", name="ssk_selection_group_divider"}
    divider.style.width, divider.style.top_margin, divider.style.bottom_margin = width, 2, 2
    local grouping = section("ssk_selection_grouping", Loc("sankey-selection-grouping"))
    row = option_row(grouping)
    local gitems, gsel = {}, 1
    us.group_ids = {}
    for i, g in ipairs(Gr.list(player.index)) do
      gitems[i] = Loc.join(g.super_name, " › ", g.name)
      us.group_ids[i] = g.id
      if g.id == n.group then gsel = i end
    end
    local picker = row.add{type="drop-down", items=gitems, selected_index=gsel, tags={ssk_sk="move_group"},
      tooltip=Loc("sankey-move-to")}
    picker.style.width = width
    row = option_row(grouping)
    local tf = row.add{type="textfield", name="ssk_newgroup", tooltip=Loc("sankey-new-group-name")}
    tf.style.width = width - 72
    button(row, Loc("sankey-new-group"), "new_group", Loc("sankey-create-a-group-with-this-name-and"))
    button(row, Loc("sankey-default-group"), "ungroup", Loc("sankey-remove-your-override-for-this-item"))
  end
end

local function build_toolbar(bar, us, player)
  if us.view == "focus" then return focus_toolbar(bar, us, player) end
  local r1 = toolbar_strip(bar)
  local compact = us.toolbar_width < COMPACT_TOOLBAR_W
  local controls = r1
  if compact then
    r1.parent.style.vertical_spacing = 0
    controls = option_row(r1.parent, "ssk_toolbar_compact")
  end

  small(r1, Loc("sankey-view"))
  local view_picker = r1.add { type = "drop-down", items = { Loc("sankey-grouped-unfinished"), Loc("sankey-item-fluid-names") },
    selected_index = us.view == "overview" and 1 or 2, tags = { ssk_sk = "view" },
    tooltip = Loc("sankey-individual-item-and-fluid-names-are-the") }
  view_picker.style.width = 176
  local presets = View.presets()
  local items, sel = {}, 1
  for i, p in ipairs(presets) do
    items[i] = p.name
    if p.id == us.preset then sel = i end
  end
  us.preset_ids = {}
  for i, p in ipairs(presets) do us.preset_ids[i] = p.id end
  small(r1, Loc("sankey-preset"))
  local preset_picker = r1.add { type = "drop-down", items = items, selected_index = sel,
    tooltip = items[sel], tags = { ssk_sk = "preset" } }
  preset_picker.style.width = compact and 125 or 190

  local middle = controls.add { type = "flow", name = "ssk_toolbar_middle", direction = "horizontal" }
  middle.style.minimal_width = 16
  middle.style.horizontal_align = "center"
  middle.style.horizontally_stretchable = true
  middle.style.horizontally_squashable = true
  local notice = middle.add { type = "label", name = "ssk_size_notice", visible = false }
  notice.style.single_line = true
  notice.style.horizontally_squashable = true

  local actions = right_group(controls, us, true)
  if compact then actions.style.horizontal_spacing = 6 end
  if us.view == "overview" then button(actions, Loc("sankey-collapse-overview"), "overview_reset", Loc("sankey-unfinished-grouping-return-expanded-groups-to-the")) end
  local nh = 0
  for _ in pairs(us.hidden) do nh = nh + 1 end
  if nh > 0 then button(actions, Loc("sankey-show-hidden", nh), "unhide_all") end
  zoom_buttons(actions, false, us.render_zoom or 1)
  label_toggle(actions, us)
  sidebar_button(actions, us)
  settings_button(actions, us)
  return controls
end

local function update_size_notice(notice, budget)
  notice.visible = budget ~= nil
  if not budget then return end
  notice.caption = Loc(budget.bypass and "sankey-size-unlimited" or "sankey-size-limited")
  notice.tooltip = Loc("sankey-size-summary", budget.nodes, budget.links)
end

---------------------------------------------------------------------------
-- canvas
---------------------------------------------------------------------------
-- Labels and buttons can end up a few px taller/shorter than asked, which would shift every
-- element placed after them. So they are drawn LAST, each inside a fixed-size wrapper flow.
local function wrapped(canvas, x, y, w, h, spec, index)
  local f = canvas.add { type = "flow", direction = "horizontal", tags = { ssk_wrap = true }, index=index }
  local reset
  if index then
    reset = canvas.add { type="empty-widget", index=index + 1, ignored_by_interaction=true, tags={ssk_position_reset=true} }
  end
  reset = place(f, x, y, w, h, reset)
  f.style.padding = 0
  local e = f.add(spec)
  e.style.top_margin = 0
  e.style.maximal_width = w
  return e, reset
end

local function ribbon_sprite(r, color)
  if r.kind == "bar" then return S.bar(color) end
  if r.kind == "elbow" then return S.elbow_name(r.corner, r.k, color) end
  return S.pick(r.dir, r.k, color, r.box_h)
end

local function selected_chain(paths, key)
  local incoming, outgoing = {}, {}
  for _, path in ipairs(paths or {}) do
    local from, to = path.from, path.to
    if not incoming[to] then incoming[to] = {} end
    if not outgoing[from] then outgoing[from] = {} end
    incoming[to][from], outgoing[from][to] = true, true
  end
  local function walk(neighbors)
    local seen, stack = {[key]=true}, {key}
    while #stack > 0 do
      for next_key in pairs(neighbors[table.remove(stack)] or EMPTY_LIST) do
        if not seen[next_key] then
          seen[next_key] = true
          stack[#stack + 1] = next_key
        end
      end
    end
    return seen
  end
  return {upstream=walk(incoming), downstream=walk(outgoing)}
end

local function chain_contains(chain, key)
  return chain.upstream[key] or chain.downstream[key]
end

local function chain_contains_link(chain, from, to)
  return (chain.upstream[from] and chain.upstream[to]
    or chain.downstream[from] and chain.downstream[to]) == true
end

local function highlight_ribbon(r, chain)
  local dim = chain ~= nil and not chain_contains_link(chain, r.from, r.to)
  if r._dimmed == dim then return end
  r._dimmed = dim
  -- Keep the darker flow shade at joins so highlighted material bars stay distinct.
  local c = dim and palette.DIM or palette.muted(r.color)
  if r.ro then
    if r.ro.valid then r.ro.color = Canvas.col(c) end
  elseif r.elem and r.elem.valid then r.elem.sprite = ribbon_sprite(r, c) end
end

local function highlight_node(node, node_key, chain)
  local dim = chain ~= nil and not chain_contains(chain, node_key)
  if node.dimmed == dim then return end
  node.dimmed = dim
  for _, sprite in ipairs(node.sprites) do
    if sprite.element.valid then sprite.element.sprite = dim and (sprite.dim or S.bar(palette.DIM)) or sprite.original end
  end
  for _, shape in ipairs(node.shapes) do
    if shape.object.valid then
      shape.object.color = dim and Canvas.col(palette.DIM, shape.alpha * palette.dim.alpha)
        or Canvas.col(shape.color, shape.alpha)
    end
  end
  if node.icon and node.icon.valid then node.icon.style.draw_grayscale_picture = dim or node.grayscale end
  for _, label in ipairs(node.labels) do
    if label.element.valid then label.element.style.font_color = dim and {0.4, 0.4, 0.4} or label.original end
  end
end

local function highlight(st, key, mining_hover)
  -- Balance keeps the neighborhood visible during ordinary selection and
  -- hover. Hovering a mining source traces its ribbon into the material.
  if not st.dim_nodes and not mining_hover then key = nil end
  local chain
  if key then
    st.chains = st.chains or {}
    chain = st.chains[key]
    if not chain then
      chain = selected_chain(st.paths, key)
      st.chains = {[key]=chain}
    end
  end
  for _, r in ipairs(st.ribbons) do highlight_ribbon(r, chain) end
  for node_key, node in pairs(st.node_visuals or {}) do highlight_node(node, node_key, chain) end
  return chain
end

-- Colour, rate and heading rules shared by the window's chart and its PNG export.
local function ribbon_color(us, link)
  local src, dst = link.a, link.b
  if src.kind == "folded" then return src.color end
  if dst.kind == "folded" then return dst.color end
  local endpoint
  if link.mining then
    endpoint = dst
  elseif src.is_cell or dst.is_cell then
    endpoint = src.is_cell and dst or src
  else
    endpoint = us.color_mode ~= "source" and dst or src
  end
  return endpoint.color or endpoint.ginfo.color
end

local function selected_usage(us, n)
  return not n.transport and us.neighborhood and n.selected_usage or nil
end

local function node_rate(L, us, n)
  if n.transport then return Loc.join(fmt(n.transport.rate), " ", Loc("history-items-s")) end
  if n.mining then return Loc.join(fmt(n.mining_rate), " ", units(n)) end
  local usage = selected_usage(us, n)
  if usage then return Loc.join(fmt(usage), " ", units(L.nodes[us.focus])) end
  if n.folded_rate then
    return n.flow_kind == "mixed" and Loc("rate-per-second", fmt(n.folded_rate))
      or Loc("history-formatted", fmt(n.folded_rate), units(n))
  end
  return n.rate_line or n.caption and n.context or n.kind == "recipe" and Loc("machine-status-recipe")
    or Loc.join(fmt((n.prod > 0) and n.prod or n.cons), " ", units(n))
end

local function column_heading(L, us, t, ci)
  if t == L.mining_column then return Loc("mining-flow-heading") end
  if us.neighborhood then
    local center = L.center_ci or 2
    local material = us.focus and localised_name({key=us.focus,kind=us.focus:match("^(%a+)/")}) or Loc("sankey-selected-material")
    return ci == center and Loc("sankey-selected-material-2") or ci > center and Loc("uses-material-heading", material)
      or ci == center - 1 and Loc("sankey-materials") or Loc("sankey-inputs-2", (center - ci))
  end
  return L.column_labels and L.column_labels[t] or View.tier_label(t)
end

local function cell_inputs(n)
  if not n.return_fins then return n.fins end
  local segments = {}
  for _, sg in ipairs(n.fins) do segments[#segments + 1] = sg end
  for _, sg in ipairs(n.return_fins) do segments[#segments + 1] = sg end
  return segments
end

local RETURN_MARKER_SIZE = 12
local RETURN_MARKER_SPACING = RETURN_MARKER_SIZE * 5
local RETURN_ARROW_SIZE = 14

local function draw_return_markers(y, stops, zoom, draw_sprite)
  local positions, sources_right, targets_right = {}, 0, 0
  for x, stop in pairs(stops) do
    positions[#positions + 1] = x
    if stop.source then sources_right = sources_right + 1 end
    if stop.target then targets_right = targets_right + 1 end
  end
  table.sort(positions)
  local sources_left, targets_left = 0, 0
  for i = 1, #positions - 1 do
    local x = positions[i]
    local stop = stops[x]
    if stop.source then sources_left, sources_right = sources_left + 1, sources_right - 1 end
    if stop.target then targets_left, targets_right = targets_left + 1, targets_right - 1 end
    local left = sources_right > 0 and targets_left > 0
    local right = sources_left > 0 and targets_right > 0
    local length = positions[i + 1] - x
    -- Shared segments with traffic in both directions keep a plain line.
    if left ~= right and length >= 2 * RETURN_MARKER_SPACING then
      local count = math.floor(length / RETURN_MARKER_SPACING)
      local first = x + (length - (count - 1) * RETURN_MARKER_SPACING) / 2
      local sprite = left and "utility/backward_arrow" or "utility/forward_arrow"
      for j = 1, count do
        local center = first + (j - 1) * RETURN_MARKER_SPACING
        draw_sprite(sprite, (center - RETURN_MARKER_SIZE / 2) * zoom, (y + 1 - RETURN_MARKER_SIZE / 2) * zoom,
          RETURN_MARKER_SIZE * zoom, RETURN_MARKER_SIZE * zoom, nil, { ssk_return_direction = left and "left" or "right" })
      end
    end
  end
end

local function return_caption(route)
  local origin = route.sources[1]
  local recipe = route.recipe and localised_name({ key = route.recipe, kind = "recipe" })
  return route.fuel and Loc("cells-fuel-return", localised_name(origin), fmt(route.rate))
    or recipe and Loc("sankey-return-recipe", recipe)
    or route.catalyst and Loc("sankey-return-catalyst", localised_name(origin))
    or Loc("sankey-return-flow", localised_name(origin), localised_name(route.targets[1].node))
end

local function draw_return(L, late, width, show_markers, zoom, overview_returns, i, route, draw_sprite)
    local y = L.return_y + (i - 1) * 28
    local origin = route.sources[1]
    local color = origin.color or origin.ginfo.color
    local sprite = S.return_line(color)
    local function line(x, top, w, h)
      if overview_returns then
        overview_returns[#overview_returns + 1] = {kind="bar", x=x, y=top, w=w, h=h, color=color}
      end
      draw_sprite(sprite, x * zoom, top * zoom, w * zoom, h * zoom)
    end
    local offset = route.offset or (10 + 4 * ((i - 1) % 5))
    local first, last = math.huge, 0
    local stops = show_markers and {}
    local function stop_at(x, kind)
      if not stops then return end
      x = round(x)
      stops[x] = stops[x] or {}
      stops[x][kind] = true
    end
    for j, n in ipairs(route.sources) do
      local source_x, source_y = n.x + View.NODE_W, n.y + n.h / 2
      local leg = route.source_legs and route.source_legs[j]
      local from = leg and leg.from or (source_x + offset)
      line(source_x, source_y, from - source_x, 2)
      if leg and leg.y then
        line(from, source_y, 2, leg.y - source_y + 2)
        line(from, leg.y, leg.x - from + 2, 2)
        from, source_y = leg.x, leg.y
      end
      line(from, source_y, 2, y - source_y + 2)
      stop_at(from, "source")
      first, last = math.min(first, from), math.max(last, from)
    end
    local caption = return_caption(route)
    for _, user in ipairs(route.targets) do
      local consumer = user.node
      local x, target_y = user.route_x or (consumer.x - offset), user.target_y or (consumer.y + consumer.h / 2)
      line(x, target_y, 2, y - target_y + 2)
      line(x, target_y, consumer.x - x, 2)
      local material = (route.recipe or origin.kind == "recipe") and consumer or origin
      local tooltip = route.fuel and Loc("cells-fuel-return", localised_name(origin), fmt(user.rate))
        or Loc.join(caption, "\n", Loc("sankey-return-rate", localised_name(material), fmt(user.rate), units(material)))
      -- The vanilla sprite's point ends before its transparent right edge.
      -- Align the visible point with the bar, which is drawn over the padding.
      draw_sprite("utility/forward_arrow", (consumer.x - 9) * zoom, (target_y + 1 - RETURN_ARROW_SIZE / 2) * zoom,
        RETURN_ARROW_SIZE * zoom, RETURN_ARROW_SIZE * zoom, tooltip)
      stop_at(x, "target")
      first, last = math.min(first, x), math.max(last, x)
    end
    line(first, y, last - first + 2, 2)
    if stops then draw_return_markers(y, stops, zoom, draw_sprite) end
    late[#late + 1] = { first + 2, y + 5, math.min(360, width / zoom - first - 4), 18,
      { type = "label", caption = caption, tooltip = route.fuel and Loc("cells-fuel-cold-start") or caption,
        tags = route.fuel and { ssk_cell_fuel = origin.key }
          or { ssk_loop_return = route.recipe or origin.key } },
      font = "default-small" }
end

-- The PNG export draws the same layout without the window's GUI elements.
SK.chart = { name = localised_name, sprite = sprite_for, base_key = base_key, color = ribbon_color, rate = node_rate,
  usage = selected_usage, heading = column_heading, cell_inputs = cell_inputs, returns = draw_return,
  return_caption = return_caption, return_markers = draw_return_markers, format = fmt }

local function chart_selection(us)
  return us.sel or (us.view == "focus" and us.focus or nil)
end

local function label_forced(n, us)
  return n.forced_label == true or n.key == us.pinned or n.kind == "group" or n.kind == "folded" or n.transport ~= nil or n.mining ~= nil
    or (us.view == "focus" and base_key(n.key) == us.focus)
end

local function compact_selected_label(canvas, node, visual, zoom, bound)
  local width = math.min(bound, 260)
  local x = math.min(node.x * zoom, bound - width)
  local y = math.max(0, node.y * zoom - 18)
  if visual.selected_label then
    place(visual.selected_label, x, y, width, 18, visual.selected_reset)
    visual.selected_label.style.maximal_width = width
    return
  end
  local label, reset = wrapped(canvas, x, y, width, 18, {type="label", caption=localised_name(node),
    ignored_by_interaction=true, tags={ssk_label=node.key}})
  label.parent.ignored_by_interaction = true
  label.style.font, label.style.single_line = "default-small-bold", true
  label.style.width, label.style.height = width, 18
  visual.selected_label, visual.selected_reset = label, reset
end

local function plot_background(canvas, w, h)
  local background = add_sprite(canvas, "ssk-plot-background")
  background.parent.ignored_by_interaction = true
  return background, place(background, 0, 0, w, h)
end

local PAINT_BUDGET = 72
local ZOOM_PAINT_BUDGET = 288
local ZOOM_RESCALE_BUDGET = 480

local function paint_stages(work, sliced, stages, budget)
  budget = budget or PAINT_BUDGET
  local remaining = sliced and budget or math.huge
  local function take(cost)
    -- An unusually expensive item may use a whole slice on its own.
    if remaining < cost and remaining < budget then return false end
    remaining = remaining - cost
    return true
  end
  for phase = work.phase or 1, #stages do
    local done, fraction = stages[phase](take)
    if not done then
      work.phase = phase
      work.progress = (phase - 1 + (fraction or 0)) / #stages
      return false
    end
    work.index, work.row = nil, nil
  end
  work.progress = 1
  return true
end

local function paint_list(work, items, take, cost, paint)
  for i = work.index or 1, #items do
    local item = items[i]
    if not take(type(cost) == "number" and cost or cost(item)) then
      work.index = i
      return false, (i - 1) / #items
    end
    paint(item, i)
  end
  return true
end

local function paint_columns(work, columns, take, cost, paint)
  local row = work.row or 1
  for ci = work.index or 1, #columns do
    local col = columns[ci]
    for i = row, #col do
      if not take(cost) then
        work.index, work.row = ci, i
        return false, (ci - 1 + (i - 1) / #col) / #columns
      end
      paint(col[i])
    end
    row = 1
  end
  return true
end

-- One ribbon or return can emit many widgets. Retain only the current item's
-- pending widget arguments when its placement crosses a tick boundary.
local function paint_emissions(work, sliced, items, take, prepare_cost, emit, paint)
  if not sliced then
    for i, item in ipairs(items) do emit(item, paint, i) end
    return true
  end
  for i = work.index or 1, #items do
    local emissions = work.emissions
    if not emissions then
      if not take(prepare_cost(items[i])) then
        work.index = i
        return false, (i - 1) / #items
      end
      emissions = {}
      emit(items[i], function(...) emissions[#emissions + 1] = table.pack(...) end, i)
    end
    for j = work.row or 1, #emissions do
      if not take(2) then
        work.index, work.row, work.emissions = i, j, emissions
        return false, (i - 1 + (j - 1) / #emissions) / #items
      end
      local args = emissions[j]
      paint(table.unpack(args, 1, args.n))
    end
    work.row, work.emissions = nil, nil
  end
  return true
end

local function paint_reachable(work, neighbors, visited, key, edge_count, take)
  local queue = work.queue
  if not queue then
    queue = { key }
    work.queue, visited[key] = queue, true
  end
  local index, row = work.index or 1, work.row or 0
  local visited_steps = work.visited_steps or 0
  while index <= #queue do
    local edges = neighbors[queue[index]] or EMPTY_LIST
    while row <= #edges do
      if not take(1) then
        work.index, work.row = index, row
        work.visited_steps = visited_steps
        return false, visited_steps / (2 * edge_count + 1)
      end
      local next_key = edges[row]
      if next_key and not visited[next_key] then
        visited[next_key] = true
        queue[#queue + 1] = next_key
      end
      visited_steps = visited_steps + 1
      row = row + 1
    end
    index, row = index + 1, 0
  end
  work.queue, work.visited_steps = nil, nil
  return true
end

local function size_sprite(r, zoom, scale, previous_scale)
  local p = r.piece
  if p then
    local q = Geometry.scaled_piece(p, zoom)
    if q.k ~= r.k then
      r.k, r.box_h = q.k, q.box_h
      r.elem.sprite = ribbon_sprite(r, r._dimmed and palette.DIM or palette.muted(r.color))
    end
    local w, h = Geometry.sprite_size(q, scale)
    if previous_scale then
      local old_w, old_h = Geometry.sprite_size(q, previous_scale)
      if old_w == w and old_h == h then return end
    end
    r.reset = place(r.elem, q.x, q.y, w, h, r.reset)
    return
  end
  local x, y, w, h = r.x * zoom, r.y * zoom, r.w * zoom, r.h * zoom
  if r.connected then
    x, y, w, h = Geometry.box(x, y, w, h)
    local span = Geometry.sprite_span(x, w, scale)
    if previous_scale and Geometry.sprite_span(x, w, previous_scale) == span then return end
    w = span
  elseif previous_scale then
    return
  end
  r.reset = place(r.elem, x, y, w, h, r.reset)
end

local function size_overlay(canvas, st, d, zoom, bound, us)
  local detailed = zoom >= 0.8
  local x, y, w, h = d[1] * zoom, d[2] * zoom, d[3] * zoom, d[4] * zoom
  local draw = detailed or d.keep or (d.always and w >= 28)
  if d.compact then
    h = d.selected and 18 or 12
    w = math.min(bound, d.selected and d.selected_width or math.floor(w))
    draw = not detailed and (d.selected or (d.compact_visible and w >= 28 and (d[2] - d.compact_top) * zoom >= h + 1))
    x, y = math.min(x, bound - w), math.max(0, y - h - (d.selected and 0 or 1))
  elseif d.cell_label and not detailed and d.keep then
    y, h = math.max(0, d.cell_label * zoom - 13), 12
  elseif d.return_label then
    w = math.min(w, bound - x - 2 * zoom)
  end
  local e = d.elem
  if not draw then
    if e then
      e.parent.destroy()
      d.reset.destroy()
      d.elem, d.reset = nil, nil
    end
    return
  end
  x, y, w, h = Geometry.box(x, y, w, h)
  w, h = math.max(1, w), math.max(d.always and 14 or 1, h)
  if e then
    place(e, x, y, w, h, d.reset)
    e.style.maximal_width = w
  else
    e, d.reset = wrapped(canvas, x, y, w, h, d[5])
    d.elem = e
    if (d.keep and not d.cell_label) or d.node_stem then e.parent.ignored_by_interaction = true end
    if d.align then e.style.horizontal_align = d.align end
    if d[5].type == "label" then e.style.single_line = d.single_line ~= false end
    if d.node_icon then
      e.toggled = st.selection and d.node_icon == us.sel or not st.selection and d.toggled or false
    elseif d.node_label and not d.cell_label and st.selection then
      local node = st.selection.nodes[d.node_label]
      e.visible = d.node_label == st.selected or us.show_labels == true or node.forced_label
    end
    if d.node_stem then e.style.stretch_image_to_widget_size = true end
  end
  local visual = st.node_visuals[d.node_icon or d.node_label or d.node_stem]
  local font = d.font
  if d.cell_label and not detailed and d.keep then font = "default-tiny-bold" end
  if font then
    local compact = d.compact or d.cell_label and not detailed
    e.style.font = not compact and zoom < 1 and "default-tiny-bold" or zoom > 1.25 and "default-bold" or font
  end
  if d.fill or d[5].type == "label" then e.style.width, e.style.height = w, h end
  if d.node_icon then
    visual.icon, visual.grayscale = e, false
    visual.icon_bounds = {x, y, x + w, y + h}
    e.style.draw_grayscale_picture = visual.dimmed or visual.grayscale
  elseif d.node_label then
    local color = d.color or {1, 1, 1}
    visual.labels[#visual.labels + 1] = {element=e, original=color}
    e.style.font_color = visual.dimmed and {0.4, 0.4, 0.4} or color
  elseif d.node_stem then
    if visual.dimmed then e.sprite = S.bar(palette.DIM) end
    visual.sprites[#visual.sprites + 1] = {element=e, original=d[5].sprite, stem=true}
  elseif d.color then
    e.style.font_color = d.color
  end
end

local function hover_regions(target, zoom, visit)
  local pieces = target.pieces
  if zoom ~= 1 then
    pieces = {}
    for i, piece in ipairs(target.pieces) do pieces[i] = Geometry.scaled_piece(piece, zoom) end
  end
  Geometry.hover_regions(pieces, visit, zoom)
end

local function size_hover(canvas, target, i, x, y, w, h, anchor)
  local hit = target.hits[i]
  if not hit then
    local spec = {type="sprite", sprite="ssk-node-hit", resize_to_sprite=false,
      tooltip=target.tip, tags=target.tags, raise_hover_events=true}
    local index = anchor and anchor.get_index_in_parent()
    local e, reset = wrapped(canvas, x, y, w, h, spec, index)
    hit = {elem=e, reset=reset}
    target.hits[i] = hit
  else
    place(hit.elem, x, y, w, h, hit.reset)
    hit.elem.style.maximal_width = w
    hit.elem.parent.visible, hit.reset.visible = true, true
    hit.elem.raise_hover_events = true
  end
  hit.elem.style.width, hit.elem.style.height = w, h
end

local function draw(canvas, L, us, st, player, W, H, zoom, recipe_icons, read_balance, detailed_ribbons, overview_returns, label_bound, work, paths)
  local sliced = work ~= nil and not work.immediate
  work = work or {}
  local first = work.late == nil
  local selection = st.selection
  if first then
    st.ribbons, st.node_visuals, st.paths = {}, {}, {}
    st.chains = nil
    st.dim_nodes = not us.neighborhood
    st.selected = chart_selection(us)
    if us.neighborhood then st.selected = us.pinned end
    st.display_zoom = zoom
    st.sprites, st.overlays, st.hover_targets, st.hover_anchor = {}, {}, {}, nil
    st.bg_elem, st.bg_reset, st.camera_info, st.camera_elem = nil, nil, nil, nil
    work.late, work.balance_tooltips = st.overlays, {}
    work.meshes, work.mesh_order, work.tooltips, work.hover = {}, {}, {}, st.hover_targets
    if sliced and st.dim_nodes and st.selected then
      work.upstream, work.downstream = {}, {}
      work.chain = { upstream={}, downstream={} }
    end
  end
  local count = work.count or 0
  local cx = L.col_x
  local late, balance_tooltips = work.late, work.balance_tooltips
  local meshes, mesh_order, tooltips, hover = work.meshes, work.mesh_order, work.tooltips, work.hover
  local scale = player and player.display_scale or 1
  local function put(e, x, y, w, h, connected)
    local r = {elem=e, x=x, y=y, w=w, h=h, connected=connected}
    st.sprites[#st.sprites + 1] = r
    size_sprite(r, zoom, scale)
  end
  local poly
  local function rect(x, y, w, h, color)
    return poly.rect(x, y, w, h, color)
  end
  local function backdrop(color, x, y, w, h, kind_, tip)
    if poly then return rect(x, y, w, h, Canvas.col(color, kind_ == "bg" and 0.10 or 0.35)) end
    put(add_sprite(canvas, string.format("ssk-%s-c%02d", kind_, color), tip), x, y, w, h)
  end
  if first then
    if us.renderer ~= "poly" and player and not work.camera then Canvas.clear(player.index) end
    st.bg_elem, st.bg_reset = plot_background(canvas, W, H)
  end
  if us.renderer == "poly" and player then
    local pw, ph = math.ceil(L.content_w), math.ceil(L.content_h)
    poly = first and Canvas.begin(player, pw, ph, work.camera) or Canvas.resume(player, pw, ph, work.camera)
    if first then
      local cw, ch = math.max(1, math.ceil(L.content_w * zoom)), math.max(1, math.ceil(L.content_h * zoom))
      local info = {ox=poly.ox, oy=poly.oy, surface_index=poly.surface.index, content_w=L.content_w, content_h=L.content_h}
      local cam = canvas.add(Canvas.camera_spec(player, info, 0, nil, zoom, cw, ch))
      place(cam, 0, 0, cw, ch)
      cam.ignored_by_interaction = true
      st.camera_elem, st.camera_info = cam, info
    end
  end

  -- 1. lanes and sub-lanes (behind everything)
  local function lane(ln, emit)
    local x0 = cx[ln.c0] - View.LANE_LEFT
    local x1 = cx[ln.c1] + View.NODE_W + View.LANE_RIGHT
    emit(ln.color, x0, ln.y0, x1 - x0, ln.h, "bg", ln.name)
    emit(ln.color, x0, ln.y0, 4, ln.h, "line", ln.name)
    late[#late + 1] = { x0 + 10, ln.y0 + 2, 220, 20, { type = "label", caption = ln.name, ignored_by_interaction = true },
                        font = "default-bold", color = { 0.85, 0.85, 0.85 } }
    count = count + 2
    if ln.titled then
      for _, sb in ipairs(ln.sub_list) do
        local sx0 = cx[sb.c0] - View.LANE_LEFT + 10
        local sx1 = cx[sb.c1] + View.NODE_W + View.LANE_RIGHT - 10
        emit(ln.color, sx0, sb.y0, sx1 - sx0, sb.h, "bg", Loc.join(ln.name, " › ", sb.name))
        emit(ln.color, sx0, sb.y0, sx1 - sx0, 1, "line")
        late[#late + 1] = { sx0 + 4, sb.y0 + 1, 200, 14, { type = "label", caption = sb.name, ignored_by_interaction = true },
                            font = "default-small", color = { 0.75, 0.75, 0.75 } }
        count = count + 2
      end
    end
  end

  -- 2. Shared route primitives; backend selection cannot change the route.
  local function ribbon(l, xa, xb, color)
    -- A zoom repaints the same layout in the same route order as the published plot.
    local previous = paths and paths[#st.paths + 1]
    local route = previous and previous.pieces or Geometry.route(l, xa, xb, l.y1, l.y2)
    local link = l.link or l
    st.paths[#st.paths + 1] = { from=l.from, to=l.to, pieces=route, color=color, weight=link.w }
    if work.chain then
      local upstream, downstream = work.upstream, work.downstream
      if not upstream[l.to] then upstream[l.to] = {} end
      if not downstream[l.from] then downstream[l.from] = {} end
      upstream[l.to][#upstream[l.to] + 1] = l.from
      downstream[l.from][#downstream[l.from] + 1] = l.to
    end
    if detailed_ribbons or link.transport or link.mining then
      if not tooltips[link] then
        tooltips[link] = link.mining and mining_tooltip(link.a, L.seconds) or ribbon_tooltip(link, recipe_icons)
      end
      hover[#hover + 1] = { pieces=route, tip=tooltips[link], hits={},
        tags=link.transport and transport_tags(link.transport)
          or link.mining and { ssk_sk = "ribbon", key = link.to, mining_node = link.from,
            fx = us.view == "focus", ssk_card_material = material_key(link.a) }
          or {ssk_sk="ribbon", from=l.from, to=l.to} }
    end
    if poly then
      local key = Loc.join(l.from, ">", l.to)
      if not meshes[key] then
        meshes[key] = { from = l.from, to = l.to, color = color, pieces = {} }
        mesh_order[#mesh_order + 1] = key
      end
      for _, p in ipairs(route) do table.insert(meshes[key].pieces, p) end
      return
    end
    for _, p in ipairs(route) do
      local r = { kind=p.kind, corner=p.corner, dir=p.dir, k=p.k, piece=p,
        color=color, from=l.from, to=l.to }
      r.elem = add_sprite(canvas, ribbon_sprite(r, color))
      r.elem.ignored_by_interaction = true
      size_sprite(r, zoom, scale)
      st.sprites[#st.sprites + 1] = r
      st.ribbons[#st.ribbons + 1] = r
    end
  end
  local function segment(sg)
    local x1 = sg.a.kind == "via" and sg.a.x or sg.a.x + (sg.a.width or View.NODE_W)
    if sg.b.x > x1 then
      ribbon(sg, x1, sg.b.x, ribbon_color(us, sg.link))
      count = count + 1
    end
  end
  local function link(l)
    local x1, x2 = l.a.x + View.NODE_W, l.b.x
    if x2 > x1 then
      ribbon(l, x1, x2, ribbon_color(us, l))
      count = count + 1
    end
  end
  local function mesh(key)
    local r = meshes[key]
    r.ro = poly.ribbon(r.pieces, Canvas.col(r.color))
    st.ribbons[#st.ribbons + 1] = r
  end
  local function hover_hit(target, i, x, y, w, h)
    size_hover(canvas, target, i, x, y, w, h)
  end
  local function hover_target(target, add_hit)
    local i = 0
    hover_regions(target, zoom, function(x, y, w, h)
      i = i + 1
      add_hit(target, i, x, y, w, h)
    end)
  end
  local function return_sprite(sprite, x, y, w, h, tip, tags)
    local element = add_sprite(canvas, sprite, tip)
    if tip == nil then element.ignored_by_interaction = true end
    if tags then element.tags = tags end
    put(element, x, y, w, h)
  end
  local markers = player and player.mod_settings["ssk-return-direction-markers"]
  local function return_widgets(route, emit, i)
    draw_return(L, late, math.huge, markers and markers.value, 1, overview_returns, i, route, emit)
    late[#late].return_label = true
  end
  -- 3. stubs + node bars (sprites); buttons and labels deferred
  local function node(n)
      local visual = { sprites = {}, shapes = {}, labels = {}, dimmed = false }
      st.node_visuals[n.key] = visual
      local function stub(x, y, h, tip)
        local width = View.STUB / #palette.stub_alpha
        local right = x > n.x
        for step, alpha in ipairs(palette.stub_alpha) do
          local offset = right and (step - 1) * width or View.STUB - step * width
          if poly then
            local object = rect(x + offset, y, width, h, Canvas.col(palette.GREY, alpha))
            if object then visual.shapes[#visual.shapes + 1] = { object=object, color=palette.GREY, alpha=alpha } end
          else
            local name = S.stub(step)
            local e = add_sprite(canvas, name)
            e.parent.ignored_by_interaction = true
            put(e, x + offset, y, width, h, true)
            visual.sprites[#visual.sprites + 1] = { element=e, original=name, dim=S.stub(step, true) }
          end
        end
        put(add_sprite(canvas, "ssk-node-hit", tip), x, y, View.STUB, h)
      end
      local lab_use = n.lab_use or 0
      local other_use = n.stub_out - lab_use
      local lab_tip = lab_use > 0 and (Loc("sankey-labs-estimated-s", fmt(lab_use)))
      if n.stub_out > 0 then
        local use_tip = lab_tip and (Loc("sankey-estimated-from-consumption-outside-recorded-recipes", lab_tip))
          or Loc("sankey-other-uses-of-s-not-shown-outside", display_name(n), fmt(n.stub_out))
        if lab_tip and other_use > 1e-4 then use_tip = Loc("sankey-other-uses-s", use_tip, fmt(other_use)) end
        local stub_x = n.x + View.NODE_W
        stub(stub_x, n.stub_out_y, n.t_stub_out, use_tip)
        count = count + 1
      end
      if n.stub_in > 0 then
        stub(n.x - View.STUB, n.stub_in_y, n.t_stub_in, Loc("sankey-other-sources-of-s-outside-this-view", display_name(n), fmt(n.stub_in)))
        count = count + 1
      end
      local rate = node_rate(L, us, n)
      local tooltip, details = n.tooltip, n.tooltip
      local pin_key, usage, loop_badge, recipe_info
      if not tooltip then
        local tip = {}
        tip[#tip + 1] = Loc.join(rt(sprite_for(n)), " ", display_name(n), "  [", n.ginfo.super_name, " › ", n.ginfo.name, "]  ", View.tier_label(n.tier), (n.era and Loc.join(" ", Loc("sankey-tech-era", string.format("%d", n.era))) or Loc.join(" ", Loc("sankey-production-depth-2"))))
        if n.context then tip[#tip + 1] = n.context end
        if n.note then tip[#tip + 1] = n.note end
        if n.kind == "item" or n.kind == "fluid" or n.kind == "group" then
          tip[#tip + 1] = Loc("sankey-produced-consumed", fmt(n.prod), units(n), fmt(n.cons), units(n))
          if n.kind == "group" then tip[#tip + 1] = Loc("sankey-totals-across-these-members-expand-the-group") end
        end
        if n.copies and n.copies > 1 then
          tip[#tip + 1] = Loc("sankey-split-input-this-copy-feeds-with-s", n.ginfo.super_name, fmt(n.sout), string.format("%.0f", (n.share or 0) * 100), fmt(n.total_prod or n.prod), string.format("%d", n.copies))
        end
        if n.stub_in > 0 then tip[#tip + 1] = Loc("sankey-other-sources-s", fmt(n.stub_in)) end
        if lab_tip then tip[#tip + 1] = lab_tip end
        if other_use > 1e-4 then tip[#tip + 1] = Loc("sankey-other-uses-s-2", fmt(other_use)) end
        if (n.catalyst or 0) > 0 then tip[#tip + 1] = Loc("sankey-catalyst-consumed-and-returned-netted-out-s", fmt(n.catalyst)) end
        loop_badge = false
        for _, lp in ipairs(n.loops) do
          if not lp.routed then
            loop_badge = true
            local what = rt(base_key(lp.what))
            if lp.back and lp.out then
              tip[#tip + 1] = Loc("sankey-feeds-back-s-into-loop-not-drawn", fmt(lp.rate), what)
            elseif lp.back then
              tip[#tip + 1] = Loc("sankey-gets-s-back-from-loop-not-drawn", fmt(lp.rate), what)
            elseif lp.late then
              tip[#tip + 1] = Loc("sankey-s-later-tech-producer-not-drawn", what, fmt(lp.rate))
            else
              tip[#tip + 1] = Loc("sankey-s-recycling-reversing-recipe-not-drawn", what, fmt(lp.rate))
            end
          end
        end
        local members
        if n.folded_members then
          local parts = {}
          for _, member in ipairs(n.folded_members) do
            parts[#parts + 1] = Loc.join(rt(sprite_for(member)), " ", localised_name(member), "  ", folded_member_rate(member))
          end
          members = Loc("sankey-members", Loc.join_list(parts, "\n"))
        elseif n.members then
          local parts = {}
          for _, mk in ipairs(n.members) do parts[#parts + 1] = rt(mk) end
          tip[#tip + 1] = Loc("sankey-members", Loc.join_list(parts, " "))
        end
        details = Loc.join_list(tip, "\n")
        usage = selected_usage(us, n)
        if usage then details=Loc("sankey-consumes-selected", display_name(L.nodes[us.focus]), rate, details) end
        tooltip = { "", rt(sprite_for(n)), " ", localised_name(n), "\n", rate }
        if n.folded_members then
          if n.flow_kind == "mixed" then tooltip[#tooltip + 1] = Loc.join("\n", Loc("inspector-folded-mixed-rate")) end
          tooltip[#tooltip + 1] = Loc.join("\n", Loc("inspector-folded-kept"), "\n\n", members)
          tooltip[#tooltip + 1] = Loc.join("\n", Loc("inspector-folded-open"))
        end
        if n.note then tooltip[#tooltip + 1] = Loc.join("\n", n.note) end
        if usage then
          tooltip[#tooltip+1]=Loc.join(" ", Loc("selected-material-consumed", localised_name(L.nodes[us.focus])))
          if n.kind~="recipe" then tooltip[#tooltip+1]=Loc("sankey-consumer-production", fmt(n.prod), units(n)) end
        end
        if not n.transport and not n.mining then
          if read_balance and (n.kind == "item" or n.kind == "fluid") then
            local key = material_key(n)
            if not balance_tooltips[key] then
              local row = read_balance(key)
              if selection then selection.material_rows[key] = row end
              balance_tooltips[key] = BalanceUI.hover_details(row.prod, row.cons, units(n), row)
            end
            tooltip[#tooltip + 1] = Loc.join("\n\n", balance_tooltips[key])
          elseif n.kind == "item" or n.kind == "fluid" or n.kind == "group" then
            local rates = BalanceUI.hover_details(n.total_prod or n.prod, n.total_cons or n.cons, units(n))
            if n.kind == "group" then
              rates = Loc.join(rates, "\n", Loc("sankey-totals-across-these-members-expand-the-group"))
            end
            tooltip[#tooltip + 1] = Loc.join("\n\n", rates)
          end
        end
        if lab_tip then tooltip[#tooltip + 1] = Loc.join("\n", lab_tip) end
        pin_key = not n.transport and (not us.is_cell_chart or L.details) and material_key(n)
        if pin_key then
          local docked = us.view ~= "focus" and not us.neighborhood and not us.is_cell_chart
          if docked then tooltip[#tooltip + 1] = Loc.join("\n\n", Loc("sankey-rate-card-click")) end
          tooltip[#tooltip + 1] = Loc.join(docked and "\n" or "\n\n", Loc("rate-card-alt-click"))
        end
        if L.details and not n.transport and not n.mining and not n.is_cell then
          if n.kind == "recipe" then
            recipe_info = RecipeDetails.recipe(L.details, base_key(n.key):sub(8), fmt)
          elseif n.kind == "item" or n.kind == "fluid" then
            recipe_info = RecipeDetails.material(L.details, base_key(n.key), fmt, 2, recipe_icons)
          end
        end
        local breakdown = recipe_summary(n, 3, recipe_icons)
        if #breakdown > 0 then
          breakdown = Loc.join("\n\n", Loc.join_list(breakdown, "\n"))
          if not recipe_info then tooltip[#tooltip + 1] = breakdown end
          details = Loc.join(details, breakdown)
        end
        local imports=external_supply(n)
        if imports then
          -- Preserve the selected-material rate and usage positions in the hover.
          tooltip[#tooltip + 1] = "\n\n"
          tooltip[#tooltip + 1] = imports
          details=Tooltip.lines({details,"\n\n",imports})
        end
        if recipe_info then
          tooltip[#tooltip+1]="\n\n"
          tooltip[#tooltip+1]=recipe_info
          details=Tooltip.lines({details,"\n\n",recipe_info})
        end
      end
      if selection then
        local selected = {key=n.key, kind=n.kind, x=n.x, y=n.y, h=n.h,
          base=n.base, group=n.group, flow_kind=n.flow_kind, caption=n.caption,
          sprite=n.sprite, is_cell=n.is_cell, mining=n.mining, mining_target=n.mining_target,
          mining_material=n.mining_material, mining_sprite=n.mining_sprite, mining_group_name=n.mining_group_name,
          ginfo=n.mining and n.ginfo or nil, transport=n.transport,
          forced_label=label_forced(n, us)}
        if n.kind == "group" or n.kind == "folded" then
          selected.ginfo, selected.members, selected.recipe_rows = n.ginfo, n.members, n.recipe_rows
          selected.prod, selected.cons = n.prod, n.cons
        else
          selected.masked = recipe_summary(n, 3, recipe_icons, true)
        end
        if n.kind == "recipe" and not n.is_cell then
          selected.recipe_info = recipe_info
          local name = base_key(n.key):sub(8)
          local measured = L.details and L.details.rates and L.details.rates[name]
          local rate = L.recipe_rates and L.recipe_rates[name]
          selected.crafts = measured and (measured.normal + measured.bonus) or rate and rate.cps
        end
        selection.nodes[n.key] = selected
        local key = material_key(n)
        if key and not n.mining and not n.transport and (not selection.material_nodes[key] or n.key == key) then
          selection.material_nodes[key] = n.key
        end
      end
      if n.transport then
        tooltip=transport_tooltip(n.transport,true)
        details=tooltip
      elseif n.mining then
        tooltip = mining_tooltip(n, L.seconds)
        details = tooltip
      end
      local function node_bar(x, y, width, height, color, caption, tags)
        local bar
        if poly then
          local object = rect(x, y, width, height, Canvas.col(color, 1))
          if object then visual.shapes[#visual.shapes + 1] = { object=object, color=color, alpha=1 } end
          bar = add_sprite(canvas, "ssk-node-hit", caption)
        else
          bar = add_sprite(canvas, S.bar(color), caption)
          visual.sprites[#visual.sprites + 1] = { element=bar, original=bar.sprite }
        end
        put(bar, x, y, width, height, not poly)
        bar.raise_hover_events = true
        bar.tags = tags
        count = count + 1
      end
      local bar_tags = n.transport and transport_tags(n.transport,n,us)
        or { ssk_sk = n.kind == "folded" and "inspector_folded" or "node",
          key = n.mining_target or n.key, mining_node = n.mining and n.key or nil,
          mining_target_hover = n.has_mining, fx = (us.view == "focus"), part = "bar",
          electricity = us.is_electricity_chart,
          ssk_card_material = pin_key or nil }
      if n.is_cell then
        local half = n.width / 2
        local function stack(segments, side, x)
          if #segments == 0 then
            node_bar(x, n.y, half, n.h, palette.GREY, tooltip, bar_tags)
          end
          for _, sg in ipairs(segments) do
            local link = sg.link
            local material = side == "inputs" and link.a or link.b
            local edge = side == "inputs" and sg.y2 or sg.y1
            local center = edge + sg.t / 2
            local height = sg.cell_band_h
            local sprite = sprite_for(material)
            local band_tip = tooltips[link] or ribbon_tooltip(link, recipe_icons)
            local tags = { ssk_sk = "node", key = n.key, part = "bar", side = side, cell_material = sprite, cells = us.cell_panel }
            node_bar(x, center - height / 2, half, height, ribbon_color(us, link), band_tip, tags)
            local size = View.CELL_ICON
            late[#late + 1] = { x + (half - size) / 2, center - size / 2, size, size,
              { type = "sprite-button", style = "slot_button", sprite = sprite, tooltip = band_tip, raise_hover_events = true,
                tags = { ssk_sk = "node", key = n.key, part = "icon", side = side, cell_material = sprite, cells = us.cell_panel } }, fill = true }
          end
        end
        stack(cell_inputs(n), "inputs", n.x)
        stack(n.fouts, "outputs", n.x + half)
        local label_w = L.label_w[n.ci]
        -- The name opens the cell: entered whole when it has subdivisions.
        local cell_id = tonumber(string.match(n.key, "^recipe/cell%-(%d+)$"))
        local compact_label = us.keep_cell_labels and us.show_labels
        late[#late + 1] = { n.x + (n.width - label_w) / 2, n.top, label_w, 18,
          { type = "label", style = cell_id and "clickable_label" or "caption_label", caption = cell_id and Loc.join("[img=utility/right_arrow] ", n.cell_name) or n.cell_name,
            tooltip = cell_id and Loc.join(Loc("cells-open-node", n.cell_name), "\n\n", tooltip) or tooltip,
            tags = { ssk_label = n.key, ssk_ui = cell_id and "cell_open" or nil, cell_id = cell_id } },
          align = "center", node_label = n.key, cell_label = n.y, font = cell_id and "default-bold" or nil,
          -- Cell names stay clickable when zoomed out to find a cell.
          keep = compact_label, always = cell_id ~= nil }
      else
        node_bar(n.x, n.y, View.NODE_W, n.h, n.color or n.ginfo.color, tooltip, bar_tags)
      local iy = n.y - View.NODE_W - View.ICON_GAP
      local label_w = View.node_label_width(L, n)
      local selected = not selection and n.key == st.selected
      late[#late + 1] = { n.x, n.y, label_w, 12,
        {type="label", caption=localised_name(n), ignored_by_interaction=true, tags={ssk_label=n.key}},
        font=selected and "default-small-bold" or "default-tiny-bold", keep=true, node_label=n.key,
        compact=true, selected=selected, selected_width=not us.neighborhood and 260 or nil,
        compact_visible=us.show_labels or n.forced_label, compact_top=n.top or iy - 18 }
      do
        late[#late + 1] = { n.x + View.NODE_W / 2 - 1, iy + View.NODE_W, 2, View.ICON_GAP,
          {type="sprite", sprite=S.bar(n.color or n.ginfo.color), resize_to_sprite=false, ignored_by_interaction=true},
          fill=true, node_stem=n.key }
        late[#late + 1] = { n.x, iy, View.NODE_W, View.NODE_W,
          { type = "sprite-button", sprite = sprite_for(n), tooltip = tooltip, style = "slot_button",
            raise_hover_events = true, tags = (n.mining or n.kind == "folded") and bar_tags or n.transport and transport_tags(n.transport,n,us) or
              { ssk_sk = "node", key = n.key, mining_target_hover = n.has_mining, cells = us.cell_panel,
                fx = (us.view == "focus"), electricity = us.is_electricity_chart, ssk_card_material = pin_key or nil } },
          toggled = (selection and st.selected == n.key and us.focus ~= n.key or not selection and us.sel == n.key),
          fill = true, node_icon=n.key }
      end
      local show_label = us.show_labels or (selection and st.selected == n.key or not selection and n.key == us.sel)
        or label_forced(n, us)
      local label_node = n.kind == "recipe" or us.is_electricity_chart
      local label_tags = { ssk_label = n.key, ssk_sk = label_node and "node" or nil,
        key = label_node and n.key or nil, fx = us.view == "focus", electricity = us.is_electricity_chart }
      if L.label_above then
        late[#late + 1] = { n.x, n.top or (iy - 18), label_w, 16,
          { type = "label", caption = localised_name(n),
            tooltip = n.tooltip or (n.kind == "folded" and tooltip or Loc.join(localised_name(n), "\n", details)),
            visible = show_label == true, tags = label_tags, raise_hover_events = us.is_electricity_chart },
          font = "default-small-bold", node_label=n.key }
        if usage or n.power_flow or (n.kind ~= "recipe" and n.kind ~= "group") then
          local rate_w = math.max(1, label_w - View.NODE_W - 6)
          late[#late + 1] = { n.x + View.NODE_W + 6, iy + 8, rate_w, 16,
            { type = "label", caption = rate,
              visible = show_label == true, ignored_by_interaction = true, tags = { ssk_rate = n.key } },
            font = "default-small", color = { 0.75, 0.75, 0.75 }, node_label=n.key }
        end
      else
        late[#late + 1] = { n.x + View.NODE_W + 3, iy + 6, 80, 16,
          { type = "label", caption = rate, tooltip = details, visible = show_label == true,
            tags = label_tags, raise_hover_events = us.is_electricity_chart },
          font = "default-small-bold", node_label=n.key }
      end
      if loop_badge then
        late[#late + 1] = { n.x - 18, iy + 4, 18, 20, { type = "label", caption = "↺", ignored_by_interaction = true }, font = "default-bold", node_label=n.key }
      end
      end
  end

  -- 4. column headers
  local function header(t, ci)
    local heading = column_heading(L, us, t, ci)
    late[#late + 1] = { cx[ci], 6, (us.neighborhood or L.column_labels) and L.label_w[ci] or 60, us.neighborhood and 40 or 18,
      { type = "label", caption = heading, tooltip=heading, tags={ssk_column=us.neighborhood and ci>(L.center_ci or 2) and "uses" or "other"} },
      single_line=not us.neighborhood, font = "default-small-bold", color = { 0.6, 0.6, 0.6 } }
  end

  -- 5. deferred labels / buttons, each in a fixed-size wrapper
  local function deferred(d)
    size_overlay(canvas, st, d, zoom, label_bound, us)
    count = count + 1
  end
  local done = paint_stages(work, sliced, {
    function(take)
      return paint_emissions(work, sliced, L.lane_list, take,
        function(ln) return 1 + (ln.titled and #ln.sub_list or 0) end, lane, backdrop)
    end,
    function(take)
      if L.segments then return paint_list(work, L.segments, take, 4, segment) end
      return paint_list(work, L.links, take, 4, link)
    end,
    function(take)
      return paint_list(work, mesh_order, take, function(key) return 2 + #meshes[key].pieces end, mesh)
    end,
    function(take)
      local done, fraction = paint_emissions(work, sliced, hover, take, function() return 1 end, hover_target, hover_hit)
      if not done then return false, fraction end
      if #hover > 0 then
        local anchor = canvas.add{type="empty-widget", ignored_by_interaction=true}
        anchor.style.width, anchor.style.height = 0, 0
        st.hover_anchor = anchor
      end
      return true
    end,
    function(take)
      return paint_emissions(work, sliced, L.returns or EMPTY_LIST, take,
        function(route) return 1 + #route.sources + #route.targets end, return_widgets, return_sprite)
    end,
    function(take) return paint_columns(work, L.cols, take, 6, node) end,
    function(take) return paint_list(work, L.col_tiers, take, 1, header) end,
    function(take) return paint_list(work, late, take, 2, deferred) end,
    function(take)
      if not work.chain then return true end
      return paint_reachable(work, work.upstream, work.chain.upstream, st.selected, #st.paths, take)
    end,
    function(take)
      if not work.chain then return true end
      return paint_reachable(work, work.downstream, work.chain.downstream, st.selected, #st.paths, take)
    end,
    function(take)
      if not sliced then return true end
      return paint_list(work, st.ribbons, take, 1, function(r) highlight_ribbon(r, work.chain) end)
    end,
    function(take)
      if not work.chain then return true end
      return paint_columns(work, L.cols, take, 3, function(n) highlight_node(st.node_visuals[n.key], n.key, work.chain) end)
    end,
  }, paths and ZOOM_PAINT_BUDGET)
  work.count = count
  if not done then return nil, nil end
  if not sliced then return count, highlight(st, st.selected) end
  if work.chain then st.chains = { [st.selected] = work.chain } end
  return count, work.chain
end

local function position_overview_dot(dot, active, scale)
  local w = math.max(active and 6 or 3, View.NODE_W * scale)
  local h = math.max(active and 7 or 4, dot.h)
  place(dot.widget, dot.x - w / 2, dot.y - h / 2, w, h, dot.reset)
end

local function overview_height(height)
  return math.max(42, math.min(108, math.floor(height * 0.32)))
end

local function render_overview(side, L, key, paths, chain, width, height, player, managed_scroll, overview_bands, returns, work, staged)
  local sliced = work ~= nil
  work = work or {}
  local first = work.drawn == nil
  local name = staged and "ssk_next_overview" or "ssk_overview"
  local overview = side[name]
  if not overview then
    overview = side.add{type="frame", name=name, index=1, style="inside_deep_frame", direction="vertical"}
    overview.style.padding = 8
    overview.add{type="label", style="caption_label", caption=Loc("sankey-chart-overview")}
    local map = overview.add{type="flow", name="ssk_overview_map", direction="vertical"}
    map.style.vertical_spacing = 0
    map.add{type="flow", name="ssk_overview_paths", direction="vertical", ignored_by_interaction=true}.style.vertical_spacing = 0
    map.add{type="flow", name="ssk_overview_nodes", direction="vertical"}.style.vertical_spacing = 0
  end
  local map = overview.ssk_overview_map
  local ribbons, nodes = map.ssk_overview_paths, map.ssk_overview_nodes
  local map_w, map_h = width - 16, overview_height(height)
  local selected = L.nodes[key]
  local selected_key = selected and selected.key
  -- Dots still trace the selection on a dense map. Keep its background bands
  -- readable without recoloring thousands of tiny GUI sprites on every click.
  local trace_bands = #paths <= OVERVIEW_CHAIN_LIMIT
  if not selected or work.has_route == false then chain = nil end
  if first then
    overview.style.width = width
    overview.visible = not staged and next(L.nodes) ~= nil
    map.style.width, map.style.height = map_w, map_h
    ribbons.style.width, ribbons.style.height, ribbons.style.bottom_margin = map_w, map_h, -map_h
    nodes.style.width, nodes.style.height = map_w, map_h
    if managed_scroll then
      nodes.style.bottom_margin = -map_h
      local outline = map.ssk_viewport_outline
      if not outline then
        outline = map.add{type="flow", name="ssk_viewport_outline", direction="vertical", ignored_by_interaction=true}
        outline.style.vertical_spacing = 0
        for _ = 1, 4 do place(add_sprite(outline, "ssk-plot-measured"), 0, 0, 1, 1) end
      end
      outline.style.width, outline.style.height = map_w, map_h
    end
    ribbons.clear()
    if nodes.tags.key ~= selected_key then
      nodes.clear()
      nodes.tags = {key=selected_key}
    end
    work.drawn, work.previous, work.previous_order = {}, {}, {}
    work.visuals = {dots={}, bands={}, selected=selected_key, widget=nodes}
  end
  local scale = math.min((map_w - 10) / math.max(1, L.content_w), (map_h - 10) / math.max(1, L.content_h))
  local ox, oy = (map_w - L.content_w * scale) / 2, (map_h - L.content_h * scale) / 2

  local function piece(shape, color, band)
      local p = Geometry.overview_piece(shape, scale, ox, oy, player.display_scale)
      local x, y, w, h = p.x, p.y, p.w, p.h
      local sprite = ribbon_sprite(p, color)
      local key = table.concat({sprite, x, y, w, h, band and band.from or "", band and band.to or ""}, ":")
      if work.drawn[key] then return end
      work.drawn[key] = true
      local e = ribbons.add{type="sprite", sprite=sprite, resize_to_sprite=false, ignored_by_interaction=true}
      if band then band.pieces[#band.pieces + 1] = {widget=e, prefix=sprite:sub(1, -3)} end
      local style = e.style
      style.stretch_image_to_widget_size = true
      style.width, style.height = w, h
      style.left_margin, style.top_margin, style.bottom_margin = x, y, -h
      -- Cancel the height and offset separately to keep fractional scaling aligned.
      local reset = ribbons.add{type="empty-widget", ignored_by_interaction=true}
      reset.style.width, reset.style.height, reset.style.top_margin = 0, 0, -y
      reset.style.left_margin, reset.style.bottom_margin = 0, 0
  end
  local function draw_paths(take, emphasized)
    local function related(path) return chain ~= nil and chain_contains_link(chain, path.from, path.to) end
    return paint_list(work, paths, take, function(path)
      return related(path) == emphasized and (1 + 2 * #path.pieces) or 1
    end, function(path)
      if related(path) == emphasized then
        local color = trace_bands and (emphasized and path.color or chain and palette.OVERVIEW_DIM)
          or palette.muted(path.color)
        local band = trace_bands and {from=path.from, to=path.to, original=path.color, color=color, pieces={}}
        for _, shape in ipairs(path.pieces) do piece(shape, color, band) end
        if band and #band.pieces > 0 then work.visuals.bands[#work.visuals.bands + 1] = band end
      end
    end)
  end
  local function stub(n)
    if n.t_stub_in > 0 then
      piece({kind="bar", x=n.x-View.STUB, y=n.stub_in_y, w=View.STUB, h=n.t_stub_in}, palette.GREY)
    end
    if n.t_stub_out > 0 then
      piece({kind="bar", x=n.x+View.NODE_W, y=n.stub_out_y, w=View.STUB, h=n.t_stub_out}, palette.GREY)
    end
  end
  local previous = work.previous
  local function dot(n, active)
    local old = previous[n.key]
    previous[n.key] = nil
    local dim = chain and not chain_contains(chain, n.key)
    local original = n.color or n.ginfo.color
    local color = dim and palette.DIM or original
    local sprite = S.bar(color)
    local e = old and old.widget or add_sprite(nodes, sprite, Loc("sankey-overview-jump", n.overview_title or display_name(n)))
    if not old then e.tags = {ssk_sk="overview_jump", key=n.mining_target or n.key, map_key=n.mining and n.key or nil}
    elseif e.sprite ~= sprite then e.sprite = sprite end
    local dot = {widget=e, reset=old and old.reset, original=original, color=color,
      x=ox + (n.x + View.NODE_W / 2) * scale, y=oy + (n.y + n.h / 2) * scale, h=n.h * scale}
    local w, h = math.max(3, View.NODE_W * scale), math.max(4, dot.h)
    dot.reset = dot.reset or place(e, dot.x - w / 2, dot.y - h / 2, w, h)
    position_overview_dot(dot, active, scale)
    work.visuals.dots[n.key] = dot
  end
  local done = paint_stages(work, sliced, {
    function(take)
      -- A visible but isolated selection has no bands to emphasize.
      if chain then
        for i = work.index or 1, #paths do
          if not take(1) then
            work.index = i
            return false, (i - 1) / #paths
          end
          local path = paths[i]
          if chain_contains_link(chain, path.from, path.to) then return true end
        end
        chain, work.has_route = nil, false
      end
      return true
    end,
    function(take)
      if not overview_bands then return true end
      return draw_paths(take, false)
    end,
    function(take)
      if not overview_bands then return true end
      return paint_columns(work, L.cols, take, 3, stub)
    end,
    function(take)
      if not overview_bands then return true end
      return paint_list(work, returns, take, 2, function(shape) piece(shape, palette.muted(shape.color)) end)
    end,
    function(take)
      if not overview_bands or not chain then return true end
      return draw_paths(take, true)
    end,
    function(take)
      local children = work.children or nodes.children
      for i = work.index or 1, #children, 2 do
        if not take(1) then
          work.children, work.index = children, i
          return false, (i - 1) / #children
        end
        local widget = children[i].children[1]
        local old_key = widget.tags.map_key or widget.tags.key
        previous[old_key] = {widget=widget, reset=children[i + 1]}
        work.previous_order[#work.previous_order + 1] = old_key
      end
      work.children = nil
      return true
    end,
    function(take)
      return paint_columns(work, L.cols, take, 2, function(n) if n.key ~= key then dot(n, false) end end)
    end,
    function(take)
      if selected then
        if not take(2) then return false end
        dot(selected, true)
      end
      return true
    end,
    function(take)
      return paint_list(work, work.previous_order, take, 1, function(old_key)
        local obsolete = previous[old_key]
        if obsolete then
          obsolete.widget.parent.destroy()
          obsolete.reset.destroy()
        end
      end)
    end,
  }, 180)
  if not done then return nil end
  work.visuals.scale = scale
  return scale, ox, oy, work.visuals
end

local function select_overview(map, key, chain)
  if not map then return end
  local related
  if chain then
    for _, band in ipairs(map.bands) do
      if chain_contains_link(chain, band.from, band.to) then related = true; break end
    end
    -- Maps with bands disabled still show the chain on their dots.
    if #map.bands > 0 and not related then chain = nil end
  end
  for _, band in ipairs(map.bands) do
    local color = not chain and palette.muted(band.original)
      or chain_contains_link(chain, band.from, band.to) and band.original or palette.OVERVIEW_DIM
    if color ~= band.color then
      local suffix = string.format("%02d", color)
      for _, piece in ipairs(band.pieces) do piece.widget.sprite = piece.prefix .. suffix end
      band.color = color
    end
  end
  key = map.dots[key] and key or nil
  for node_key, dot in pairs(map.dots) do
    local color = chain and not chain_contains(chain, node_key) and palette.DIM or dot.original
    if color ~= dot.color then dot.widget.sprite, dot.color = S.bar(color), color end
  end
  if map.selected ~= key then
    local old, new = map.dots[map.selected], map.dots[key]
    if old then position_overview_dot(old, false, map.scale) end
    if new then position_overview_dot(new, true, map.scale) end
    map.selected, map.widget.tags = key, {key=key}
  end
end

local function select_node_visual(st, canvas, key, us, active)
  local visual, node = st.node_visuals[key], st.selection.nodes[key]
  if not (visual and node) then return end
  if visual.icon then visual.icon.toggled = active and us.sel == key end
  local compact = st.display_zoom < 0.8 and active and not node.is_cell
  if compact then
    compact_selected_label(canvas, node, visual, st.display_zoom, st.selection.label_bound)
  end
  if visual.selected_label then visual.selected_label.visible = compact end
  for _, label in ipairs(visual.labels) do
    if not node.is_cell then label.element.visible = not compact and (active or us.show_labels or node.forced_label) end
  end
end

local function apply_chart_selection(st, canvas, us, keep_overview)
  local key = chart_selection(us)
  if st.selected ~= key then select_node_visual(st, canvas, st.selected, us, false) end
  st.selected = key
  select_node_visual(st, canvas, key, us, true)
  local chain = highlight(st, key)
  if not keep_overview then select_overview(st.selection.map, key, chain) end
end

local function clamp_pan(value, maximum)
  return math.max(0, math.min(round(value), maximum))
end

local SCROLLBAR = 12

local function chart_viewport_size(w, h, content_w, content_h, reserve_horizontal)
  -- Start with neither track. Each axis can only add overflow to the other.
  local x = content_w > w
  local y = content_h > h - ((x or reserve_horizontal) and SCROLLBAR or 0)
  x = x or content_w > w - (y and SCROLLBAR or 0)
  return w - (y and SCROLLBAR or 0), h - ((x or reserve_horizontal) and SCROLLBAR or 0), x, y
end

local function scroll_track(parent, axis)
  local track = parent.add{type="flow", name="ssk_scroll_"..axis, direction="vertical"}
  track.style.vertical_spacing = 0
  for _, part in ipairs({"before", "after", "thumb"}) do
    local thumb = part == "thumb"
    local sprite = add_sprite(track, thumb and "ssk-scroll-thumb-"..axis or "ssk-plot-background")
    if thumb then
      sprite.raise_hover_events = true
      sprite.tags = {ssk_scroll_visual=axis}
    else sprite.tags = {ssk_scroll_axis=axis, ssk_scroll_page=part == "before" and -1 or 1} end
    place(sprite,0,0,1,1)
  end
  if axis == "x" then plot_background(track, SCROLLBAR, SCROLLBAR) end
end

local function update_track(track, axis, length, position, maximum)
  if not track then return end
  local horizontal = axis=="x"
  local style = track.style
  style.width, style.height = horizontal and length or SCROLLBAR, horizontal and SCROLLBAR or length
  local thumb_length = math.min(length, math.max(18, round(length * length / (length + maximum))))
  local travel = length - thumb_length
  local start = maximum > 0 and round(travel * position / maximum) or 0
  local children = track.children
  local function segment(index, offset, extent, inset)
    local wrapper, reset = children[index], children[index+1]
    local shown = maximum > 0 and extent > 0
    wrapper.visible, reset.visible = shown, shown
    local thickness = SCROLLBAR - 2 * inset
    if shown then
      local x, y = horizontal and offset or inset, horizontal and inset or offset
      local w, h = horizontal and extent or thickness, horizontal and thickness or extent
      place(wrapper.children[1],x,y,w,h,reset)
    end
  end
  segment(1,0,start,0)
  segment(3,start+thumb_length,travel-start,0)
  segment(5,start,thumb_length,1)
  return travel, start, thumb_length
end

local function render_viewport(c, st)
  local v = st.viewport
  local x, y = v.x, v.y
  local canvas = SK.scroll_pane(c).ssk_canvas
  canvas.style.left_margin, canvas.style.top_margin = -x, -y
  -- Slot button chrome can draw outside the pane. Bars and ribbons clip normally.
  for _, visual in pairs(v.has_nodes and st.node_visuals or {}) do
    local icon = visual.icon
    if icon then
      local bounds, guard = visual.icon_bounds, 8
      local inside = bounds[1] >= x + guard and bounds[2] >= y + guard
        and bounds[3] <= x + v.w - guard and bounds[4] <= y + v.h - guard
      if icon.visible ~= inside then
        icon.visible = inside
        icon.parent.ignored_by_interaction = not inside
      end
    end
  end
  local side = c.ssk_body.ssk_sidebar
  if side and v.map_scale then
    local outline = side.ssk_overview.ssk_overview_map.ssk_viewport_outline
    local scale, ox, oy = v.map_scale, v.map_x, v.map_y
    local left, top = round(ox + x / v.zoom * scale), round(oy + y / v.zoom * scale)
    local right = round(ox + math.min(v.content_w, (x + v.w) / v.zoom) * scale)
    local bottom = round(oy + math.min(v.content_h, (y + v.h) / v.zoom) * scale)
    local w, h = math.max(1, right - left), math.max(1, bottom - top)
    local t = math.min(2, w, h)
    local el = outline.children
    place(el[1].children[1], left, top, w, t, el[2])
    place(el[3].children[1], left, top + h - t, w, t, el[4])
    place(el[5].children[1], left, top, t, h, el[6])
    place(el[7].children[1], left + w - t, top, t, h, el[8])
  end
  local chart = c.ssk_body.ssk_viewport
  local track_x = chart.ssk_scroll_x
  v.travel_x, v.thumb_x, v.thumb_w = update_track(track_x, "x", v.w, x, v.max_x)
  local background, reset = track_x.children[7], track_x.children[8]
  local empty_track = v.reserve_horizontal and v.max_x == 0
  local show_background = empty_track or (v.max_x > 0 and v.max_y > 0)
  background.visible, reset.visible = show_background, show_background
  if show_background then
    local width = v.w + (v.max_y > 0 and SCROLLBAR or 0)
    local left = empty_track and 0 or v.w
    track_x.style.width = width
    place(background.children[1], left, 0, width - left, SCROLLBAR, reset)
  end
  v.travel_y, v.thumb_y, v.thumb_h = update_track(chart.ssk_viewport_row.ssk_scroll_y, "y", v.h, y, v.max_y)
end

local function update_selection_menu(summary, selected, key, us, player, text_width)
  local pane = summary.ssk_selected_scroll
  local more = summary.ssk_selection_actions.ssk_selection_more
  local menu_open = selected ~= nil and us.selection_actions == key
  local newly_opened = more and menu_open and not more.toggled
  if more then
    more.enabled, more.toggled = selected ~= nil, menu_open
    more.tooltip = Loc(selected and "sankey-selection-actions" or "sankey-selection-actions-unavailable")
  end
  local menu = pane.ssk_selection_menu
  if menu and (not selected or menu.tags.group ~= selected.group or menu.tags.layout ~= us.layout) then
    menu.destroy()
    menu = nil
  end
  if menu_open and not menu then
    menu = pane.add{type="frame", name="ssk_selection_menu", index=1, style="inside_shallow_frame", direction="vertical",
      tags={group=selected.group, layout=us.layout}}
    menu.style.padding, menu.style.width = 8, text_width
    menu.style.bottom_margin = 4
    selection_controls(menu, selected, us, player, text_width - 16)
  end
  if menu then menu.visible = menu_open end
  if newly_opened then return menu end
end

local function recipe_materials(body, parts, heading, options, us, width)
  local section = body.add{type="flow", direction="vertical"}
  section.add{type="label", style="caption_label", caption=heading}
  if #parts == 0 then section.add{type="label", style="grey_label", caption="—"} end
  for _, part in ipairs(parts) do
    local key = part.key
    local row = section.add{type="flow", direction="horizontal"}
    row.style.vertical_align = "center"
    local name = localised_name({key=key})
    local on_chart = us.view ~= "focus" and options.material_nodes and options.material_nodes[key]
    local tip = Loc.join(name, "\n", Loc(on_chart and "recipe-inspector-select-material" or "sankey-open-material-in-focus"))
    row.add{type="sprite-button", style="slot_button", sprite=key, tooltip=tip, tags={ssk_sk="recipe_material", key=key}}
    local label = row.add{type="label", caption=name, tooltip=name}
    label.style.single_line, label.style.maximal_width = false, width - 46
  end
end

local function place_selection_drawer(summary, height, drawer_x, inspector_h)
  local top, drawer_height = -height + 4, inspector_h - 8
  summary.style.height, summary.style.left_margin = drawer_height, drawer_x
  summary.style.top_margin, summary.style.bottom_margin = top, -(top + drawer_height)
end

local function render_selection(parent, L, us, width, height, player, options, drawer_x, inspector_h)
  local key, sidx = chart_selection(us), us.sidx or player.surface.index
  local focus = us.view == "focus"
  local can_deselect = not focus or (us.sel ~= nil and us.sel ~= us.focus)
  local selected = L.nodes[key]
  local recipe_name = selected and selected.kind == "recipe" and not selected.is_cell and base_key(key):sub(8)
  local recipe = recipe_name and storage.graph and storage.graph.recipes[recipe_name]
  local material = key and material_key(selected or {key=key})
  if material then
    local kind, name = material:match("^(%a+)/(.+)$")
    if not prototypes[kind][name] then material = nil end
  end
  local staged = options.selection_stage
  local name = (options.hidden_drawer or staged == "build") and "ssk_next_material" or "ssk_selected_material"
  local current = parent.ssk_selected_material
  -- Keep the scroll pane and its current body available during a redraw.
  -- Factorio owns the scroll offset and only exposes commands to change it.
  local keep = staged == "build" and key and current and current.tags.key == key
    and current.tags.width == width and current.tags.can_deselect == can_deselect
  if keep then name = "ssk_selected_material" end
  local summary = parent[name]
  local has_bars = next(L.nodes) ~= nil
  if summary and (summary.tags.key ~= key or summary.tags.width ~= width or summary.tags.can_deselect ~= can_deselect
    or not key and summary.tags.has_bars ~= has_bars) then
    summary.destroy()
    summary = nil
  end
  if not keep and (not selected or us.selection_actions ~= key) then us.selection_actions = nil end
  if drawer_x and not key then return end
  local text_width = width - 36
  if not summary then
    summary = parent.add{type="frame", name=name, style="inside_deep_frame", direction="vertical",
      tags={key=key, width=width, has_bars=has_bars, can_deselect=can_deselect}}
    summary.style.width, summary.style.padding = width, 8
    summary.style.vertically_stretchable = key ~= nil and not drawer_x
    if staged == "build" then summary.visible = false end
    if key then
      local node = selected or {key=key}
      local title = Loc.join(rt(sprite_for(node)), " ", display_name(node))
      local header = summary.add{type="flow", direction="horizontal", style="frame_header_flow"}
      header.style.vertical_align = "center"
      local label = header.add{type="label", style="caption_label", caption=title, tooltip=title}
      label.style.single_line, label.style.maximal_width = false, text_width - 22
      header.add{type="empty-widget", ignored_by_interaction=true}.style.horizontally_stretchable = true
      if can_deselect then
        header.add{type="sprite-button", style="frame_action_button", sprite="utility/close",
          tooltip=Loc("sankey-deselect"), tags={ssk_sk="deselect"}}
      end
      local row = option_row(summary, "ssk_selection_actions")
      row.style.top_margin = 2
      if material then selection_links(row, material, focus and us.focus or nil) end
      if recipe then
        machine_action(row, "recipe/" .. recipe_name, true)
        small(row, Loc("sankey-selection-machines"))
      end
      row.add{type="empty-widget", ignored_by_interaction=true}.style.horizontally_stretchable = true
      if not focus then
        row.add{type="sprite-button", name="ssk_selection_more", style="tool_button", sprite="utility/expand_dots",
          tags={ssk_sk="selection_actions"}}
      end
      local divider = summary.add{type="line", name="ssk_selection_header_divider"}
      divider.style.width, divider.style.top_margin, divider.style.bottom_margin = text_width, 2, 2
    else
      summary.add{type="label", name="ssk_selection_empty", style="caption_label", caption=Loc("sankey-selection-empty")}
      if has_bars then
        local prompt = summary.add{type="label", name="ssk_selection_prompt", style="grey_label", caption=Loc("sankey-overview-empty")}
        prompt.style.single_line, prompt.style.maximal_width = false, text_width
        prompt.style.top_margin = 2
      end
      return
    end
    local pane = summary.add{type="scroll-pane", name="ssk_selected_scroll", style="naked_scroll_pane",
      horizontal_scroll_policy="never", vertical_scroll_policy="auto-and-reserve-space"}
    pane.style.vertically_stretchable = true
    pane.add{type="flow", name="ssk_rate_card_body", direction="vertical"}.style.vertical_spacing = 6
  end
  if not key then return end
  if drawer_x and not keep then
    -- Cancel the drawer's height so opening a selection leaves the chart in place.
    place_selection_drawer(summary, height, drawer_x, inspector_h)
    summary.visible = not (options.hidden_drawer or staged == "build" or us.settings_open)
  end

  local pane = summary.ssk_selected_scroll
  local reveal = not keep and update_selection_menu(summary, selected, key, us, player, text_width)
  if staged == "publish" then
    if reveal then pane.scroll_to_element(reveal, "in-view") end
    return
  end

  local body = pane.ssk_rate_card_body
  if keep then
    body = pane.ssk_next_rate_card_body
    if not body then
      body = pane.add{type="flow", name="ssk_next_rate_card_body", direction="vertical"}
      body.style.vertical_spacing, body.visible = 6, false
    end
  end
  body.tags = {tick=math.floor(game.tick / 300)}
  local function row(caption, style, index)
    local label = body.add{type="label", caption=caption, style=style, index=index}
    label.style.width, label.style.single_line = text_width, false
    return label
  end
  if material then
    local result = RateCard.render_body(body, sidx, material, us.period or Sampler.DEFAULT_PERIOD, text_width, options)
    if result == "pending" then return result end
    if result == false then
      if keep then body.destroy() end
      return
    end
    if selected then
      local masked = selected.masked or recipe_summary(selected, 3, options.recipe_icons, true)
      if #masked > 0 then
        body.add{type="line"}
        for _, line in ipairs(masked) do row(line, "grey_label") end
      end
    else
      row(Loc("sankey-selection-no-bar"), "grey_label", 2)
    end
  else
    body.clear()
    if not selected then
      row(Loc("sankey-selection-no-bar"), "grey_label")
    elseif selected.transport then
      row(transport_tooltip(selected.transport, false))
    elseif selected.kind == "recipe" then
      local rate = L.recipe_rates and L.recipe_rates[base_key(selected.key):sub(8)]
      local measured = recipe and L.details and L.details.rates and L.details.rates[recipe_name]
      local crafts = selected.crafts or (measured and measured.normal + measured.bonus) or (rate and rate.cps)
      if crafts then row(Loc.join(fmt(crafts), " ", units(selected)), "semibold_label") end
      if recipe then
        local details = selected.recipe_info or RecipeDetails.recipe(L.details, recipe_name, fmt)
        if details then row(details) end
        body.add{type="line"}
        recipe_materials(body, recipe.ingredients, Loc("recipe-inspector-ingredients"), options, us, text_width)
        recipe_materials(body, recipe.products, Loc("recipe-inspector-products"), options, us, text_width)
      end
    else
      row(Loc.join(selected.ginfo.super_name, " › ", selected.ginfo.name), "grey_label")
      row(Loc("sankey-produced-consumed", fmt(selected.prod), units(selected), fmt(selected.cons), units(selected)))
      for _, line in ipairs(recipe_summary(selected, nil, options.recipe_icons)) do row(line) end
    end
  end
  if reveal then pane.scroll_to_element(reveal, "in-view") end
end

-- st: runtime per-player render state (ribbon element refs for hover)
local function render_key(pi, view)
  return (view == "focus" or view == "electricity" or view == "cells") and pi .. ":" .. view or pi
end

local function chart_render_view(us)
  return us.cell_panel and "cells" or us.is_electricity_chart and "electricity" or us.view
end

local function forget_zoom_charts(index)
  zoom_charts[index] = nil
  zoom_charts[render_key(index, "cells")] = nil
  zoom_charts[render_key(index, "electricity")] = nil
  zoom_charts[render_key(index, "focus")] = nil
end

local function rstate(pi, view)
  storage.sk_render = storage.sk_render or {}
  local k = render_key(pi, view)
  storage.sk_render[k] = storage.sk_render[k] or { ribbons = {} }
  return storage.sk_render[k]
end

local function close_folded_panel(inspector)
  local left = inspector and inspector.left
  if not (left and left.valid) then return false end
  local list, recipe = left.ssk_inspector_overflow, left.ssk_inspector_recipe
  if not (list or recipe) then return false end
  if list then list.destroy() end
  if recipe then recipe.destroy() end
  if left.ssk_bal_root then left.ssk_bal_root.visible = true end
  return true
end

function SK.close_balance_overflow(player)
  local st = storage.sk_render and storage.sk_render[player.index .. ":focus"]
  return st and close_folded_panel(st.folded_inspector)
end

local function folded_scope_matches(inspector, player, us)
  return inspector and us.neighborhood and inspector.left and inspector.left.valid and inspector.left.ssk_bal_root
    and inspector.parent.valid and inspector.pane and inspector.pane.valid
    and inspector.pane == inspector.parent.ssk_sp and inspector.focus == us.focus and inspector.period == us.period
    and inspector.surface == (us.sidx or player.surface.index) and inspector.force == ForceScope.view_index(player)
end

local FOLDED_HEADER_H = ROW_H + 4 + 24 + 2 * STRIP_PAD_Y

local function folded_panel(inspector, name, caption, context, back_tip)
  local left = inspector.left
  local panel = left.add { type = "frame", name = name, style = "inside_deep_frame", direction = "vertical" }
  panel.style.width, panel.style.height = inspector.width, inspector.height
  panel.style.padding = 0
  local header = panel.add { type = "frame", style = "subheader_frame", direction = "vertical" }
  header.style.horizontally_stretchable = true
  header.style.height = FOLDED_HEADER_H
  header.style.left_padding, header.style.right_padding = STRIP_PAD_X, STRIP_PAD_X
  header.style.top_padding, header.style.bottom_padding = STRIP_PAD_Y, STRIP_PAD_Y
  local row = header.add { type = "flow", direction = "horizontal" }
  row.style.horizontally_stretchable, row.style.vertical_align = true, "center"
  row.style.horizontal_spacing, row.style.height = STRIP_PAD_Y, ROW_H
  if back_tip then
    row.add { type = "sprite-button", style = "tool_button", sprite = "utility/left_arrow",
      tooltip = back_tip, tags = { ssk_sk = "inspector_back" } }
  end
  local title = row.add { type = "label", style = "subheader_caption_label", caption = caption, tooltip = caption }
  title.style.horizontally_squashable = true
  title.style.single_line = true
  title.style.maximal_width = inspector.width - (back_tip and 96 or 64)
  row.add { type = "empty-widget" }.style.horizontally_stretchable = true
  row.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = Loc("help-close"), tags = { ssk_sk = "inspector_close" } }
  local subtitle = header.add { type = "label", style = "subheader_semibold_label", caption = context, tooltip = context }
  subtitle.style.single_line, subtitle.style.maximal_width = true, inspector.width - 2 * STRIP_PAD_X
  return panel
end

local function folded_list(parent, name, scrolls)
  local list = parent.add { type = "scroll-pane", name = name, style = "naked_scroll_pane",
    horizontal_scroll_policy = "never",
    vertical_scroll_policy = scrolls and "auto-and-reserve-space" or "dont-show-but-allow-scrolling" }
  list.style.horizontally_stretchable, list.style.vertically_stretchable = true, true
  list.style.minimal_height = 0
  list.style.margin = STRIP_PAD_X
  return list
end

local function show_folded_members(inspector, key, bucket)
  local left = inspector.left
  local previous = left.ssk_inspector_overflow
  if previous and previous.tags.key == key then
    if left.ssk_inspector_recipe then
      left.ssk_inspector_recipe.destroy()
      previous.visible = true
    else
      close_folded_panel(inspector)
    end
    return
  end
  close_folded_panel(inspector)
  local material = material_caption(inspector.focus)
  local context = Loc.join(material, " · ", bucket.column)
  local panel = folded_panel(inspector, "ssk_inspector_overflow", bucket.caption, context)
  panel.tags = { key = key }
  left.ssk_bal_root.visible = false
  local scrolls = (#bucket.members + 1) * ROW_H > inspector.height - FOLDED_HEADER_H - 2 * STRIP_PAD_X
  local list = folded_list(panel, "ssk_inspector_members", scrolls)
  local rows = list.add { type = "table", name = "ssk_inspector_rows", style = "ssk_striped_rows", column_count = 1 }
  rows.style.top_cell_padding, rows.style.bottom_cell_padding, rows.style.vertical_spacing = 0, 0, 0
  rows.style.left_cell_padding, rows.style.right_cell_padding = 0, 0
  local row_width = inspector.width - 2 * STRIP_PAD_X - (scrolls and (SCROLLBAR + 8) or 0)
  local rate_width = math.min(152, math.floor(row_width / 3))
  for i, member in ipairs(bucket.members) do
    local row = rows.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "center"
    row.style.width, row.style.height, row.style.horizontal_spacing = row_width, ROW_H, 4
    row.style.left_padding, row.style.right_padding = 4, 4
    local rate, display = folded_member_rate(member), localised_name(member)
    local tags = member.transport and transport_tags(member.transport, member)
      or { ssk_sk = "inspector_member", key = member.key, kind = member.kind, index = i,
        ssk_card_material = material_key(member) }
    local tooltip = member.transport and transport_tooltip(member.transport, true) or Loc.join(display, "\n", rate)
    local icon = row.add { type = "sprite-button", style = "tool_button", sprite = sprite_for(member), tooltip = tooltip, tags = tags }
    icon.style.width, icon.style.height = 24, 24
    local label = row.add { type = "label", style = "clickable_label", caption = display, tooltip = tooltip, tags = tags }
    label.style.horizontally_stretchable, label.style.single_line = true, true
    label.style.width = row_width - rate_width - (member.mining_target and 68 or 40)
    if member.mining_target then
      local mining = row.add { type = "sprite-button", style = "tool_button", sprite = "utility/search",
        tooltip = Loc.join(mining_caption({mining_material = member.mining_target}), "\n", Loc("mining-flow-select")),
        tags = { ssk_sk = "inspector_member", kind = "mining", key = member.mining_target, index = i,
          ssk_card_material = member.mining_target } }
      mining.style.width, mining.style.height = 24, 24
    end
    local value = row.add { type = "label", style = "label", caption = rate, tooltip = tooltip }
    value.style.width, value.style.single_line, value.style.horizontal_align = rate_width, true, "right"
  end
end

local function show_folded_recipe(inspector, member, list, bucket)
  local caption = Loc.join(rt(sprite_for(member)), " ", localised_name(member))
  local panel = folded_panel(inspector, "ssk_inspector_recipe", caption, material_caption(inspector.focus),
    Loc("sankey-back-to", bucket.caption))
  panel.tags = { key = member.key }
  list.visible = false
  local pane = folded_list(panel, "ssk_inspector_recipe_detail", true)
  local detail = pane.add { type = "label", style = "label", caption = Loc("sankey-consumes-selected",
    localised_name({key = inspector.focus}), folded_member_rate(member), member.context or "") }
  detail.style.single_line, detail.style.maximal_width = false, inspector.width - 2 * STRIP_PAD_X - SCROLLBAR
end

function SK.toolbar_height(us)
  local extra_rows = (separate_trail_row(us) and 1 or 0) + (separate_focus_actions(us) and 1 or 0)
  return 2 * STRIP_PAD_Y + FIRST_ROW_H + extra_rows * (ROW_H + STRIP_PAD_Y)
end

-- c: tab content (vertical flow). full=false keeps the scroll-pane (and its scroll position).
function SK.scroll_pane(c)
  local body = c.ssk_body
  local chart = body and body.ssk_viewport
  return chart and chart.ssk_viewport_row.ssk_sp or body and body.ssk_sp or c.ssk_sp
end

function SK.pan_to(player, c, us, x, y)
  if SK.draw_blocks_input(player.index) then return false end
  local st = rstate(player.index, us.is_electricity_chart and "electricity" or us.view)
  local v = st.viewport
  if not (v and c and c.valid and c.ssk_body and c.ssk_body.ssk_viewport) then return false end
  x, y = clamp_pan(x, v.max_x), clamp_pan(y, v.max_y)
  if x == v.x and y == v.y then return true end
  SK.clear_hover(player.index)
  v.x, v.y = x, y
  render_viewport(c, st)
  return true
end

local function update_chart_inspector(inspector, layout, model, us, width, height, player,
    read_balance, recipe_icons, fresh, drawer_x, inspector_h, work, hidden_drawer, selection_stage, material_nodes)
  local options = {model=model, read_balance=read_balance, recipe_rates=layout.details and layout.details.rates,
    recipe_icons=recipe_icons, plot_height=100, recipe_tables=true, player=player, fresh=fresh}
  options.work, options.hidden_drawer = work, hidden_drawer
  options.selection_stage, options.material_nodes = selection_stage, material_nodes
  return render_selection(inspector, layout, us, width, height, player, options, drawer_x, inspector_h)
end

local function center_chart(player, st, us, key)
  local selection, canvas = st.selection, st.completed_canvas
  local node = selection.nodes[key]
  local w, h, zoom = selection.inner_w, selection.inner_h, st.display_zoom
  local cw, ch = st.plot_w or canvas.style.minimal_width, st.plot_h or canvas.style.minimal_height
  local x = node and (node.x + View.NODE_W / 2) * zoom - w / 2 or (cw - w) / 2
  local y = node and (node.y + node.h / 2) * zoom - h / 2 or (ch - h) / 2
  if st.viewport then
    SK.pan_to(player, selection.chart, us, x, y)
  else
    local anchor = selection.anchor
    if not anchor then
      anchor = canvas.add{type="empty-widget", ignored_by_interaction=true}
      selection.anchor = anchor
    end
    place(anchor, clamp_pan(x, cw - w), clamp_pan(y, ch - h), w, h)
    SK.scroll_pane(selection.chart).scroll_to_element(anchor)
  end
end

local function refresh_chart_selection(player, st, us, menu_only)
  local selection = st.selection
  if not menu_only then
    SK.clear_hover(player.index)
    apply_chart_selection(st, st.completed_canvas, us)
    local job = storage.sk_draws and storage.sk_draws.jobs[player.index]
    if job then job.card_key = nil end
  end
  local inspector = selection.inspector
  if not inspector then return end
  if menu_only then
    local summary = inspector.ssk_selected_material
    if summary and summary.ssk_selected_scroll then
      local key = chart_selection(us)
      local menu = update_selection_menu(summary, selection.nodes[key], key, us, player, selection.width - 36)
      if menu then summary.ssk_selected_scroll.scroll_to_element(menu, "in-view") end
    end
    return
  end
  local summary = inspector.ssk_selected_material
  if summary and summary.tags.key and summary.tags.key ~= st.selected then
    retire_layers(player.index, nil, nil, nil, nil, summary)
  end
  local material = material_key(selection.nodes[st.selected] or {key=st.selected or ""})
  local balance = material and selection.material_rows[material]
  local reader = balance and function() return balance end
  -- Publish material totals with the selection. The history plots and recipe
  -- tables can be populated independently without queuing a chart draw.
  local work = balance and not game.tick_paused and {} or nil
  local pending = update_chart_inspector(inspector, selection, nil, us, selection.width, selection.height, player, reader,
    observed_recipe_icons(player, us), false, selection.drawer_x, selection.inspector_h, work, nil, nil,
    selection.material_nodes)
  local inspections = storage.sk_inspections
  local key = render_key(player.index, us.view)
  if pending == "pending" then
    inspections = inspections or {}
    storage.sk_inspections = inspections
    inspections[key] = {player=player.index, key=st.selected, canvas=st.completed_canvas, work=work,
      body=inspector.ssk_selected_material.ssk_selected_scroll.ssk_rate_card_body, tick=game.tick}
  elseif inspections then
    inspections[key] = nil
  end
end

function SK.step_inspections(tick)
  local inspections = storage.sk_inspections
  if not inspections then return end
  for key, job in pairs(inspections) do
    local index = job.player
    local player = game.get_player(index)
    local ui = storage.ui and storage.ui[index]
    local us = ui and (ui.tab_id == "sankey" and ui or ui.tab_id == "focus" and ui.fx)
    local st = us and render_key(index, us.view) == key and storage.sk_render and storage.sk_render[key]
    local selection = st and st.selection
    local window = player and player.valid ~= false and player.gui.screen.ssk_main
    if not (window and job.canvas.valid and job.body.valid) then
      inspections[key] = nil
    elseif selection and st.completed_canvas == job.canvas and st.selected == job.key
      and chart_selection(us) == job.key and window.visible and player.connected ~= false and tick > job.tick then
      local force = ForceScope.view(player)
      local icons = ForceScope.run(force, observed_recipe_icons, player, us)
      local pending = ForceScope.run(force, update_chart_inspector, selection.inspector, selection, nil, us,
        selection.width, selection.height, player, nil, icons, false, selection.drawer_x, selection.inspector_h,
        job.work, nil, nil, selection.material_nodes)
      if pending ~= "pending" then inspections[key] = nil end
      break
    end
  end
  if not next(inspections) then storage.sk_inspections = nil end
end

function SK.clear_window_state(index)
  forget_zoom_charts(index)
  for _, field in ipairs({ "sk_render", "sk_inspections" }) do
    local states = storage[field]
    if states then
      states[index], states[render_key(index, "focus")], states[render_key(index, "electricity")] = nil, nil, nil
      states[render_key(index, "cells")] = nil
      if field == "sk_inspections" and not next(states) then storage[field] = nil end
    end
  end
end

local function staged_selection(inspector)
  if not (inspector and inspector.valid) then return end
  local summary = inspector.ssk_selected_material
  local pane = summary and summary.ssk_selected_scroll
  return inspector.ssk_next_material or (pane and pane.ssk_next_rate_card_body)
end

local function publish_selection(inspector, layout, us, width, height, player, drawer_x, inspector_h)
  local replacement = staged_selection(inspector)
  local previous
  if replacement then
    local is_summary = replacement.name == "ssk_next_material"
    local name = is_summary and "ssk_selected_material" or "ssk_rate_card_body"
    previous = replacement.parent[name]
    if previous then previous.name = "ssk_previous_" .. name end
    replacement.name = name
    replacement.visible = not (is_summary and drawer_x and us.settings_open)
    if previous then previous.visible = false end
  end
  render_selection(inspector, layout, us, width, height, player, {selection_stage="publish"}, drawer_x, inspector_h)
  return previous
end

local DRAW_NODE_THRESHOLD, DRAW_LINK_THRESHOLD = 40, 60
local CLEAR_WIDGET_BATCH, CLEAR_CAMERA_BATCH = 288, 72
local WIDGET_RETIRE_PROGRESS = {0.18, 0.28, 0.31, 0.32}
local MIN_CHART_DISPLAY_TICKS = 150
-- Returning to a finished chart within one automatic refresh interval shows it as it is.
local CHART_FRESH_TICKS = 300
-- Settings that change the finished chart. They can change while another tab is open.
local CHART_PLAYER_SETTINGS = {"ssk-detailed-sankey-ribbons", "ssk-min-ribbon-px", "ssk-fluid-scale", "ssk-return-direction-markers"}
local CHART_GLOBAL_SETTINGS = {"ssk-sankey-overview-bands", "ssk-bypass-sankey-size-limit"}

local function chart_settings(player)
  local values = {}
  for _, name in ipairs(CHART_PLAYER_SETTINGS) do
    local setting = player.mod_settings[name]
    values[#values + 1] = tostring(setting and setting.value)
  end
  for _, name in ipairs(CHART_GLOBAL_SETTINGS) do
    local setting = settings.global[name]
    values[#values + 1] = tostring(setting and setting.value)
  end
  return table.concat(values, "|")
end

-- A joining peer can replay GUI events with cold module locals. Only use the
-- transient layout to choose a different drawing schedule in single player.
local function can_cache_zoom()
  return not (game.is_multiplayer and game.is_multiplayer())
end

local ZOOM_SCOPE_FIELDS = {"sidx", "period", "view", "preset", "layout", "heights", "height_mode", "lines", "split_raw",
  "renderer", "tier_mode", "tier_lo", "tier_hi", "top_n", "reflow", "show_labels", "color_mode", "plain_names",
  "sidebar_folded", "is_cell_chart", "is_electricity_chart", "cell_panel", "focus", "neighborhood", "pinned",
  "focus_steps", "input_depth", "balance_cell_entries"}
local ZOOM_LAYOUT_MAPS = {"hidden", "collapsed", "overview_open", "pos", "gpos", "lpos", "earlier_focus_materials"}

local function zoom_scope(player, us)
  local root = storage.ui and storage.ui[player.index]
  local cells = us.cell_panel and root and root.cells
  local force_cells = cells and ForceScope.data().production_cells
  local res = player.display_resolution
  local managed = player.mod_settings["ssk-live-sankey-overview"]
  local scope = {
    surface=us.sidx or player.surface.index, force=ForceScope.view_index(player), owner=player.force.index,
    settings=chart_settings(player), managed=managed and managed.value, scale=player.display_scale,
    width=res.width, height=res.height, tab=root and root.tab_id,
    selected_cell=cells and cells.selected, cell_scope=cells and cells.scope, cell_mode=cells and cells.mode,
    cell_view=cells and cells.view, cell_revision=force_cells and force_cells.revision,
    cell_full_speed=us.is_electricity_chart and root and root.bal_cell_full_speed,
    balance_cell=us.neighborhood and root and root.bal_entry_cell_id,
    balance_capacity=us.neighborhood and root and root.bal_cell_capacity,
  }
  for _, field in ipairs(ZOOM_SCOPE_FIELDS) do scope[field] = us[field] end
  return scope
end

local function same_zoom_fields(previous, current)
  for key, value in pairs(previous) do if current[key] ~= value then return false end end
  for key, value in pairs(current) do if previous[key] ~= value then return false end end
  return true
end

function SK.draw_pending(index)
  local draws = storage.sk_draws
  return draws ~= nil and draws.jobs[index] ~= nil
end

function SK.zoom_draw_pending(index)
  local job = storage.sk_draws and storage.sk_draws.jobs[index]
  return job and job.zoom_only
end

function SK.draw_blocks_input(index)
  local draws = storage.sk_draws
  local job = draws and draws.jobs[index]
  return job ~= nil and not job.buffered
end

-- A replacement draws into hidden siblings. Keep the scroll pane itself so
-- the native scroll offset and the player's current hit targets survive.
retire_layers = function(index, canvas, side, drawer, camera, card)
  if drawer and drawer.valid then drawer.destroy() end
  local queues = storage.sk_retired or {}
  local queue = queues[index] or {}
  local layers = {camera=camera, containers={}}
  local function hide(element)
    if not (element and element.valid) then return end
    element.visible = false
    element.name = "ssk_retired_" .. (#queue + 1) .. "_" .. element.name
    layers.containers[#layers.containers + 1] = element
  end
  hide(canvas)
  hide(side)
  local overview = side and side.valid and (side.ssk_overview or side)
  local map = overview and overview.ssk_overview_map
  if map then
    layers.containers[#layers.containers + 1] = map.ssk_overview_nodes
    layers.containers[#layers.containers + 1] = map.ssk_overview_paths
  end
  hide(card)
  queue[#queue + 1] = layers
  queues[index], storage.sk_retired = queue, queues
end

-- Drain the largest child lists in reverse order before their parent. No
-- layout, tooltip or model data needs to be retained once the swap is done.
local function drain_retired(index, immediate)
  local queues = storage.sk_retired
  local queue = queues and queues[index]
  if not queue then return end
  repeat
    local layer = queue[#queue]
    local containers = layer.containers
    local container = containers[#containers]
    if container then
      if container.valid then
        if not immediate then
          local children = layer.children or container.children
          for i = #children, math.max(1, #children - CLEAR_WIDGET_BATCH + 1), -1 do
            if children[i].valid then children[i].destroy() end
            children[i] = nil
          end
          if #children > 0 then layer.children = children; return end
        end
        container.destroy()
      end
      containers[#containers], layer.children = nil, nil
    elseif layer.camera and #layer.camera.objs > 0 then
      local limit
      if not immediate then limit = CLEAR_CAMERA_BATCH end
      Canvas.clear(index, limit, layer.camera)
    else
      if layer.camera then Canvas.clear(index, nil, layer.camera) end
      queue[#queue] = nil
    end
  until not immediate or #queue == 0
  if #queue == 0 then queues[index] = nil end
  if not next(queues) then storage.sk_retired = nil end
end

function SK.retiring(index)
  return storage.sk_retired ~= nil and storage.sk_retired[index] ~= nil
end

function SK.discard_retired(index)
  drain_retired(index, true)
end

function SK.cancel_draw(index, replace, keep_zoom)
  local draws = storage.sk_draws
  local job = draws and draws.jobs[index]
  if not job then return end
  if not keep_zoom and not (job.buffered and job.only_auto) then zoom_charts[job.render_key or index] = nil end
  draws.jobs[index] = nil
  if not next(draws.jobs) then storage.sk_draws = nil end
  if job.zoom_label and job.zoom_label.valid and not keep_zoom then
    job.zoom_label.caption = SK.zoom_caption(job.us, false, job.shown_zoom)
  end
  if job.rescale then
    if not keep_zoom then
      job.st.redraw, job.st.partial_zoom = true, true
      if job.canvas.valid then job.canvas.visible = false end
    end
    return
  end
  if job.progress and job.progress.valid then job.progress.destroy() end
  if job.buffered then
    -- The published chart stays, without the change this drawing was asked for.
    local shown = storage.sk_render and storage.sk_render[job.render_key or index]
    if job.only_auto then
      job.us.layout_snapshot = job.previous_layout
      if shown then job.us.render_zoom = shown.display_zoom end
    end
    if shown and not job.only_auto and not (job.zoom_only and keep_zoom) then shown.redraw = true end
    if job.zoom_only then
      retire_layers(index, job.canvas, nil, nil, job.plot.camera)
    elseif job.stage_details then
      retire_layers(index, job.canvas, job.side and job.side.valid and job.side.ssk_next_overview, nil,
        job.plot.camera, staged_selection(job.inspector))
    else
      retire_layers(index, job.canvas, job.side, job.c.valid and job.c.ssk_next_material, job.plot.camera)
    end
    return
  end
  local visible = job.visibility or job.body
  if visible.valid then visible.visible = true end
  if job.drawer and job.c.valid then
    if job.c.ssk_next_material then job.c.ssk_next_material.destroy() end
    if job.c.ssk_selected_material then job.c.ssk_selected_material.visible = true end
  end
  job.us.render_fingerprint = nil
  -- A replacement draw can retire the partial widgets in bounded batches.
  if replace == job.c and job.c.valid then return end
  job.us.chart_viewport, job.st.viewport = nil, nil
  job.st.paths, job.st.ribbons, job.st.node_visuals, job.st.chains = nil, {}, {}, nil
  if job.cell_overview then
    retire_layers(index, job.canvas)
    return
  end
  if job.canvas.valid then job.canvas.clear() end
  if job.side and job.side.valid then job.side.clear() end
  if job.drawer and job.c.valid and job.c.ssk_selected_material then job.c.ssk_selected_material.destroy() end
  local camera = Canvas.set_aside(index)
  if camera.slot ~= nil or #camera.objs > 0 then retire_layers(index, nil, nil, nil, camera) end
end

function SK.cancel_draws()
  zoom_charts = {}
  local draws = storage.sk_draws
  if draws then
    for index in pairs(draws.jobs) do SK.cancel_draw(index) end
  end
  for index in pairs(storage.sk_retired or {}) do SK.discard_retired(index) end
end

-- The finished Full Sankey on screen, or nil while it is empty or unfinished.
local function finished_chart(index, c)
  local st = storage.sk_render and storage.sk_render[index]
  local pane = c and c.valid and SK.scroll_pane(c)
  local canvas = pane and pane.ssk_canvas
  if st and canvas and st.completed_canvas == canvas then return st, canvas end
end

-- Cells uses sprite widgets. Leave the finished plot in its tab with a
-- separate render state while the active tab reuses the main Sankey state.
function SK.cell_chart_due(player, plot, scope, chart)
  local st = finished_chart(render_key(player.index, "cells"), plot)
  if not st or st.cell_overview ~= scope or st.redraw or st.settings ~= chart_settings(player) then return "redraw" end
  if chart.live ~= false and not chart.oversized and game.tick - st.data_tick >= CHART_FRESH_TICKS then return "refresh" end
end

function SK.retire_cell_chart(index, c)
  zoom_charts[render_key(index, "cells")] = nil
  local pane = c and c.valid and SK.scroll_pane(c)
  if pane and pane.ssk_canvas then retire_layers(index, pane.ssk_canvas) end
  if c and c.valid and c.ssk_size_notice then c.ssk_size_notice.visible = false end
  if storage.sk_render then storage.sk_render[render_key(index, "cells")] = nil end
end

-- A tab layout can change while retired chart widgets still belong to it.
-- Drain those widgets before destroying their ancestor.
function SK.retire_cell_layout(index, split)
  local queue = storage.sk_retired and storage.sk_retired[index]
  if not queue then split.destroy(); return end
  split.visible, split.name = false, "ssk_retired_cell_split_" .. (split.index or split.get_index_in_parent())
  table.insert(queue, 1, { containers = { split } })
end

-- Other tabs reuse the render state and, with the camera renderer, the player's
-- drawing. Keep both for a finished Full Sankey until the player returns to it.
function SK.park_chart(index, c)
  local st = finished_chart(index, c)
  if not st then zoom_charts[index] = nil; return false end
  storage.sk_parked = storage.sk_parked or {}
  storage.sk_parked[index] = {render=st, camera=st.camera and Canvas.set_aside(index) or nil}
  storage.sk_render[index] = nil
  return true
end

local function forget_parked(index)
  storage.sk_parked[index] = nil
  if not next(storage.sk_parked) then storage.sk_parked = nil end
end

function SK.restore_chart(index)
  local parked = storage.sk_parked and storage.sk_parked[index]
  if not parked then return end
  storage.sk_render = storage.sk_render or {}
  storage.sk_render[index] = parked.render
  if parked.camera then
    Canvas.clear(index)
    Canvas.exchange(index, parked.camera)
  end
  forget_parked(index)
end

function SK.drop_parked(index, retire_camera)
  zoom_charts[index] = nil
  local parked = storage.sk_parked and storage.sk_parked[index]
  if not parked then return end
  if parked.camera then
    if retire_camera then retire_layers(index, nil, nil, nil, parked.camera)
    else Canvas.clear(index, nil, parked.camera) end
  end
  forget_parked(index)
end

function SK.retire_window_cameras(index)
  SK.drop_parked(index, true)
  local camera = Canvas.set_aside(index)
  if camera.slot ~= nil or #camera.objs > 0 then retire_layers(index, nil, nil, nil, camera) end
end

-- Whether the finished chart still belongs to this window and scope.
function SK.chart_matches(player, c, us)
  local st = finished_chart(player.index, c)
  local managed = player.mod_settings["ssk-live-sankey-overview"]
  return st ~= nil and st.surface == us.sidx and st.period == us.period and st.force == ForceScope.view_index(player)
    and st.renderer == us.renderer and st.scale == player.display_scale
    and (c.ssk_body.ssk_viewport ~= nil) == (managed ~= nil and managed.value == true)
end

-- What a matching chart still needs: "redraw" after a canceled or missed change,
-- "refresh" once its rates have aged, or nothing.
function SK.chart_due(player, us)
  local st = storage.sk_render[player.index]
  if st.redraw or st.settings ~= chart_settings(player) then return "redraw" end
  if us.live ~= false and not us.oversized and game.tick - st.data_tick >= CHART_FRESH_TICKS then return "refresh" end
end

-- Remove the floating controls that closing or leaving the tab dismisses.
function SK.close_flyouts(c)
  if not (c and c.valid) then return end
  if c.ssk_settings then c.ssk_settings.destroy() end
  local strip = c.ssk_bar and c.ssk_bar.ssk_toolbar_strip
  local rows = strip and strip.ssk_toolbar_rows
  local controls = rows and (rows.ssk_toolbar_compact or rows.ssk_focus_actions or rows.ssk_toolbar_main)
  local actions = controls and controls.ssk_toolbar_actions
  if actions and actions.ssk_chart_settings then actions.ssk_chart_settings.toggled = false end
  local summary = (c.ssk_body and c.ssk_body.ssk_sidebar or c).ssk_selected_material
  if not summary then return end
  summary.visible = true
  local buttons, pane = summary.ssk_selection_actions, summary.ssk_selected_scroll
  if buttons and buttons.ssk_selection_more then buttons.ssk_selection_more.toggled = false end
  if pane and pane.ssk_selection_menu then pane.ssk_selection_menu.visible = false end
end

-- Hand a hidden window's chart to the bounded cleanup, so destroying the window
-- afterwards has little left to do.
function SK.retire_window(index, c)
  local pane = c and c.valid and SK.scroll_pane(c)
  local canvas = pane and pane.ssk_canvas
  local parked = storage.sk_parked and storage.sk_parked[index]
  local camera = parked and parked.camera
  if parked then forget_parked(index) end
  local side = canvas and c.ssk_body and c.ssk_body.ssk_sidebar
  local active = storage.canvas and storage.canvas[index]
  if active and #active.objs > 0 then
    storage.canvas[index] = nil
    if camera then retire_layers(index, nil, nil, nil, camera) end
    camera = active
  end
  if canvas or camera then retire_layers(index, canvas, side, nil, camera) end
  SK.clear_window_state(index)
end

local function chart_readers(player, job)
  local icons, reader
  if (job.full_chart and job.nn > 0) or (job.inspector and chart_selection(job.us)) then
    if job.icons then icons = function(key) return job.icons[key] end
    else icons = observed_recipe_icons(player, job.us) end
  end
  local model = job.model
  local shown = job.zoom_only and storage.sk_render[job.render_key]
  local rows = shown and shown.selection and shown.selection.material_rows
  if rows and next(rows) then
    reader = function(key) return rows[key] end
  elseif not job.source and model and model.used and model.rates
    and (job.nn > 0 or (job.inspector and chart_selection(job.us))) then
    local read
    reader = function(key)
      read = read or Balance.material_reader(job.us.sidx or player.surface.index, model, true, job.balance_snapshot)
      return read(key)
    end
  end
  return icons, reader
end

local ZOOM_PAINT_FIELDS = {"c", "body", "visibility", "pane", "side", "inspector", "us", "render_key", "cell_overview", "full_chart",
  "sidebar_chart", "drawer", "layout", "nn", "chart_w", "inspector_w", "sidebar_w", "detailed_ribbons",
  "managed_scroll", "reserve_horizontal", "settings", "model", "balance_snapshot", "icons", "staged",
  "focus_graph", "layout_w", "layout_height", "overview_bands", "overview_returns"}

local function remember_zoom_chart(player, job)
  local us = job.us
  if not (job.nn > 0 and (job.full_chart or job.focus_graph or job.source and job.source.chart_zoom) and can_cache_zoom()) then return end
  local chart, maps = {}, {}
  for _, field in ipairs(ZOOM_PAINT_FIELDS) do chart[field] = job[field] end
  chart.viewH = job.viewH
  local source = job.source
  if source then chart.source = {chart_zoom=source.chart_zoom, fit_if_readable=source.fit_if_readable} end
  for _, field in ipairs(ZOOM_LAYOUT_MAPS) do
    local copy = {}
    for key, value in pairs(us[field] or {}) do copy[key] = value end
    maps[field] = copy
  end
  local st = job.st
  zoom_charts[job.render_key] = {chart=chart, scope=zoom_scope(player, us), maps=maps, canvas=job.canvas,
    signature=us.layout_snapshot and us.layout_snapshot.signature, data_tick=st.data_tick}
end

local function finish_chart(player, job)
  local L, us, st = job.layout, job.us, job.st
  local chart_w, viewH, zoom = job.chart_w, job.viewH, job.zoom
  local CW, CH, inner_w, inner_h = job.CW, job.CH, job.inner_w, job.inner_h
  local canvas, pane, side = job.canvas, job.pane, job.side
  if job.nn > 0 and not job.managed_scroll
    and (us.center_pending or (us.neighborhood and (us.centered_focus ~= us.focus or job.full))) then
    local n = L.nodes[chart_selection(us)]
    local aw, ah = inner_w, inner_h
    if not job.sidebar_chart then aw, ah = math.min(chart_w - 26, CW), math.min(viewH - 24, CH) end
    local mx = n and (n.x + View.NODE_W / 2) * zoom or (us.fit_pending and aw / 2 or job.width / 2)
    local my = n and (n.y + n.h / 2) * zoom or (us.fit_pending and ah / 2 or job.height / 2)
    local x = math.max(0, math.min(CW - aw, mx - aw / 2))
    local y = math.max(0, math.min(CH - ah, my - ah / 2))
    local anchor = canvas.add{type="empty-widget", ignored_by_interaction=true}
    place(anchor, x, y, aw, ah)
    pane.scroll_to_element(anchor)
    us.center_pending, us.centered_focus = false, us.focus
    us.fit_pending = nil
  end
  if side and job.managed_scroll then
    side.ssk_overview.ssk_overview_map.ssk_viewport_outline.visible = job.nn > 0
  end
  if job.managed_scroll then
    local previous = us.chart_viewport
    local v = {w=inner_w, h=inner_h, zoom=zoom, max_x=CW-inner_w, max_y=CH-inner_h,
      reserve_horizontal=job.reserve_horizontal}
    local x, y = previous and previous.x or 0, previous and previous.y or 0
    if us.fit_pending or job.nn == 0 then
      x, y = 0, 0
    elseif us.center_pending and not us.zoom_pending then
      local n = L.nodes[chart_selection(us)]
      x = (n and (n.x + View.NODE_W / 2) * zoom or job.width / 2) - v.w / 2
      y = (n and (n.y + n.h / 2) * zoom or job.height / 2) - v.h / 2
    elseif previous and previous.zoom ~= zoom then
      x = (x + previous.w / 2) * zoom / previous.zoom - v.w / 2
      y = (y + previous.h / 2) * zoom / previous.zoom - v.h / 2
    end
    v.x, v.y = clamp_pan(x, v.max_x), clamp_pan(y, v.max_y)
    st.viewport, us.chart_viewport = v, v
    v.content_w, v.content_h, v.has_nodes = L.content_w, L.content_h, job.nn > 0
    v.map_scale, v.map_x, v.map_y = job.map_scale, job.map_x, job.map_y
    render_viewport(job.c, st)
    us.center_pending, us.fit_pending = nil, nil
  end
  if st.selection then
    local selection = st.selection
    selection.chart, selection.inspector, selection.width, selection.height = job.c, job.inspector, job.inspector_w, viewH
    selection.drawer_x, selection.inspector_h = job.drawer_x, job.inspector_h
    selection.inner_w, selection.inner_h = inner_w, inner_h
    st.completed_canvas = canvas
  end
  if job.full_chart or us.view == "focus" or job.source and job.source.chart_zoom then
    st.completed_canvas, st.surface, st.period, st.cell_overview = canvas, us.sidx, us.period, job.cell_overview
    st.force = ForceScope.view_index(player)
    st.renderer, st.scale, st.settings = us.renderer, player.display_scale, job.settings
    st.camera = us.renderer == "poly" and job.nn > 0 or nil
    st.data_tick, st.redraw, st.partial_zoom = job.data_tick or job.request_tick or game.tick, nil, nil
    st.content_w, st.content_h = L.content_w, L.content_h
    if not job.rescale then
      st.resize = {nn=job.nn, full_chart=job.full_chart, drawer=job.drawer,
        managed_scroll=job.managed_scroll, reserve_horizontal=job.reserve_horizontal,
        overview_bands=job.overview_bands, notice=L.budget ~= nil, map_h=overview_height(viewH)}
      if job.side then
        local map = {nodes={}, cols={}, content_w=L.content_w, content_h=L.content_h}
        for i, col in ipairs(L.cols) do
          local nodes = {}
          for j, n in ipairs(col) do
            local dot = {key=n.key, x=n.x, y=n.y, h=n.h, color=n.color or n.ginfo.color,
              mining=n.mining ~= nil, mining_target=n.mining_target, overview_title=display_name(n),
              t_stub_in=n.t_stub_in, t_stub_out=n.t_stub_out, stub_in_y=n.stub_in_y, stub_out_y=n.stub_out_y}
            nodes[j], map.nodes[n.key] = dot, dot
          end
          map.cols[i] = nodes
        end
        st.resize.overview, st.resize.returns = map, job.overview_returns
      end
    end
  end
  us.zoom_pending, us.fit_pending, us.render_fingerprint = nil, nil, L.render_fingerprint
  us.last_order, us.last_lanes, us.last_subs = L.order, L.lane_order, L.sub_order
  if job.keep_inspector then
    local summary = job.drawer and job.inspector.ssk_selected_material
    if summary then place_selection_drawer(summary, viewH, job.drawer_x, job.inspector_h) end
    local inspection = storage.sk_inspections and storage.sk_inspections[job.render_key]
    if inspection then inspection.canvas = canvas end
  end
  local label = job.zoom_label
  if label and label.valid then label.caption = SK.zoom_caption(us) end
  if not job.retained_only then remember_zoom_chart(player, job) end
end

local function compute_zoom(us, L, source, scalable_chart, chart_w, viewH)
  local zoom = 1
  if scalable_chart then
    zoom = us.chart_zoom or 1
    local default_fit = source and source.fit_if_readable and us.chart_fit == nil and us.chart_zoom == nil
    if us.chart_fit or default_fit then
      zoom = math.min(1, math.max(1, chart_w - 26) / math.max(1, L.content_w),
        math.max(1, viewH - 12) / math.max(1, L.content_h))
      local step = math.floor(zoom * 10) / 10
      if step > 0 then zoom = step end
      -- Open dense sources at reading size. Grid Flow uses the detailed icons and wattage labels.
      local readable_zoom = us.is_electricity_chart and 0.8 or 0.7
      if default_fit and zoom < readable_zoom then zoom = 1 end
    end
    us.render_zoom = zoom
  end
  return zoom
end

-- Dimensions depend on the finished geometry, including return routes. Both
-- immediate views and the scheduled chart apply the same viewport rules.
local function size_canvas(job, zoom)
  local L, canvas, pane, body = job.layout, job.canvas, job.pane, job.body
  local chart_w, viewH, inspector_w = job.chart_w, job.viewH, job.inspector_w
  local sidebar_chart, drawer = job.sidebar_chart, job.drawer
  local cell_chart = job.source and job.source.chart_zoom
  local managed_scroll, reserve_horizontal = job.managed_scroll, job.reserve_horizontal
  local drawer_x, inspector_h
  local width = math.ceil(L.content_w * zoom)
  local height = math.ceil(L.content_h * zoom)
  local inner_w, inner_h, scroll_x, scroll_y
  if sidebar_chart then
    inner_w, inner_h, scroll_x, scroll_y = chart_viewport_size(chart_w, viewH, width, height, reserve_horizontal)
    if drawer then drawer_x, inspector_h = inner_w - inspector_w, inner_h end
    if not job.buffered or job.publishing then
      pane.style.width, pane.style.height = chart_w, viewH
      pane.horizontal_scroll_policy = (not managed_scroll and scroll_x) and "always" or "never"
      pane.vertical_scroll_policy = (not managed_scroll and scroll_y) and "always" or "never"
      if managed_scroll then
        pane.style.width, pane.style.height = inner_w, inner_h
        body.ssk_viewport.ssk_scroll_x.visible = scroll_x or reserve_horizontal
        body.ssk_viewport.ssk_viewport_row.ssk_scroll_y.visible = scroll_y
      end
    end
  else
    inner_h = viewH - 4
    inner_w = cell_chart and chart_w - (height > inner_h and SCROLLBAR or 0) or chart_w
    if not job.buffered or job.publishing then
      pane.style.height = viewH
      pane.horizontal_scroll_policy = width > inner_w and "auto" or "never"
    end
  end
  local CW = math.max(inner_w, width)
  local CH = math.max(inner_h, height)
  if not job.rescale or job.publishing then
    canvas.style.width, canvas.style.height = CW, CH
    job.st.plot_w, job.st.plot_h = CW, CH
    if job.st.selection then
      job.st.selection.label_bound = sidebar_chart and math.max(width, chart_w - SCROLLBAR) or CW
    end
  end
  job.width, job.height, job.zoom = width, height, zoom
  job.CW, job.CH, job.inner_w, job.inner_h = CW, CH, inner_w, inner_h
  job.drawer_x, job.inspector_h = drawer_x, inspector_h
  job.label_bound = sidebar_chart and math.max(width, chart_w - SCROLLBAR) or CW
end

local function paint_chart(player, job)
  local L, us, st = job.layout, job.us, job.st
  local request = job.layout_request
  if request then
    if not View.step_layout(L, us, request) then
      local progress = request.work and (request.work.progress or 0) or 1
      job.bar.value = math.max(job.bar.value, 0.18 * progress)
      return false
    end
    local zoom = compute_zoom(us, L, job.source, true, job.chart_w, job.viewH)
    size_canvas(job, zoom)
    local label = job.zoom_label
    if label and label.valid then label.caption = SK.zoom_caption(us, job.interactive_zoom) end
    job.layout_request = nil
    job.bar.value = 0.18
    return false
  end
  local recipe_icons, read_balance = chart_readers(player, job)
  local shown = job.zoom_only and storage.sk_render[job.render_key]
  if not job.paint_done then
    if job.nn > 0 and not job.plot_done then
      local count, chain = draw(job.canvas, L, us, st, player, job.CW, job.CH, job.zoom, recipe_icons, read_balance,
        job.detailed_ribbons, job.overview_returns, job.label_bound, job.plot, shown and not job.focus_graph and shown.paths)
      if job.progress then
        job.bar.value = 0.36 + 0.46 * (job.plot.progress or 0)
        if count == nil then return false end
      end
      job.plot_done, job.chain = true, chain
      if job.progress and job.side and not job.keep_overview then return false end
    end
    if job.side and not job.keep_overview then
      local scale, x, y, map = render_overview(job.side, L, st.selected, st.paths or {}, job.chain,
        job.sidebar_w, job.viewH, player, job.managed_scroll, job.overview_bands, job.overview_returns, job.map,
        job.buffered and job.stage_details)
      if job.progress and not scale then
        job.bar.value = 0.82 + 0.13 * (job.map.progress or 0)
        return false
      end
      job.map_scale, job.map_x, job.map_y = scale, x, y
      st.selection.map = map
    end
    job.paint_done = true
    if job.progress and job.inspector and not job.keep_inspector then
      job.bar.value = 0.95
      job.card = {}
      return false
    end
  end
  if job.inspector and not job.keep_inspector then
    local card_key = chart_selection(us)
    if job.card and job.card_key ~= card_key then
      local stale = staged_selection(job.inspector)
      if stale then stale.destroy() end
      job.card, job.card_key = {}, card_key
    end
    local pending = update_chart_inspector(job.inspector, L, job.model, us, job.inspector_w, job.viewH, player,
      read_balance, recipe_icons, not job.only_auto, job.drawer_x, job.inspector_h, job.card,
      not job.stage_details and job.progress and job.drawer, job.stage_details and "build",
      st.selection and st.selection.material_nodes)
    if pending == "pending" then return false end
  end
  local previous_card
  if job.stage_details and job.inspector and not job.keep_inspector then
    previous_card = publish_selection(job.inspector, L, us, job.inspector_w, job.viewH, player, job.drawer_x, job.inspector_h)
  end
  if st.selection then
    if job.keep_overview then st.selection.map = shown.selection.map end
    if job.nn > 0 then apply_chart_selection(st, job.canvas, us, job.keep_overview)
    else st.selected = chart_selection(us) end
  end
  if job.buffered then
    SK.clear_hover(player.index)
    local old = job.plot.camera and Canvas.exchange(player.index, job.plot.camera)
    local side = not job.keep_overview and job.body.ssk_sidebar
    if job.stage_details then side = side and side.ssk_overview end
    retire_layers(player.index, job.pane.ssk_canvas, side, nil, old, previous_card)
    job.canvas.name, job.canvas.visible = "ssk_canvas", true
    if job.side and not job.keep_overview then
      if job.stage_details then
        local overview = job.side.ssk_next_overview
        overview.name, overview.visible = "ssk_overview", job.nn > 0
      else
        job.side.name, job.side.visible = "ssk_sidebar", true
      end
    end
    storage.sk_render[job.render_key or player.index] = st
    job.publishing = true
    size_canvas(job, job.zoom)
  end
  if st.partial_zoom then job.canvas.visible = true end
  if job.progress then
    if job.drawer and not job.stage_details and not job.keep_inspector then
      local previous = job.c.ssk_selected_material
      if previous then previous.destroy() end
      local next_card = job.c.ssk_next_material
      if next_card then next_card.name, next_card.visible = "ssk_selected_material", not us.settings_open end
    end
    job.progress.destroy()
    local visible = job.visibility or job.body
    visible.visible = true
  end
  if previous_card and not job.buffered then previous_card.destroy() end
  finish_chart(player, job)
  return true
end

local function queue_draw(player, job)
  job.force_index, job.owner_index = ForceScope.view(player).index, player.force.index
  job.surface_index, job.period = job.us.sidx, job.us.period
  local resolution = player.display_resolution
  job.display_width, job.display_height, job.display_scale = resolution.width, resolution.height, player.display_scale
  job.request_tick = game.tick
  local draws = storage.sk_draws or {jobs={}, last_player=0}
  draws.jobs[player.index] = job
  storage.sk_draws = draws
end

local function enqueue_draw(player, job, width)
  local c, body = job.c, job.visibility
  local progress = c.add{type="flow", name="ssk_chart_drawing", direction="vertical", index=body.get_index_in_parent()}
  local style = progress.style
  style.width, style.height, style.vertical_spacing = width, job.viewH, 8
  style.horizontal_align, style.vertical_align = "center", "center"
  progress.add{type="label", caption=Loc("sankey-drawing-chart")}
  local bar = progress.add{type="progressbar", name="ssk_draw_bar", value=0}
  bar.style.width = math.min(240, width - 32)
  job.progress, job.bar, job.plot, job.map = progress, bar, {}, {}
  if job.buffered then
    progress.visible = false
    if job.us.renderer == "poly" then job.plot.camera = Canvas.back_layer(player.index) end
  else
    body.visible = false
    if job.drawer and c.ssk_selected_material then c.ssk_selected_material.visible = false end
  end
  local model = job.model
  if not job.zoom_only and model and model.used and model.rates then
    job.model = {used=model.used, rates=model.rates, residuals=model.residuals, capacity=model.capacity}
    job.balance_snapshot = {}
    Balance.material_reader(job.us.sidx or player.surface.index, job.model, true, job.balance_snapshot)
  end
  if job.full_chart and not job.zoom_only then
    local observed = observed_recipe_icons(player, job.us)
    job.icons = {}
    local details = job.layout.details
    for name in pairs(details and details.rates or {}) do
      local key = "recipe/" .. name
      job.icons[key] = observed(key)
    end
    for key, node in pairs(job.layout.nodes) do
      if details and node.kind == "recipe" then RecipeDetails.snapshot_machines(details) end
      if key:sub(1, 7) == "recipe/" then job.icons[key] = observed(key) end
    end
  end
  queue_draw(player, job)
end

local function resize_plot(player, job)
  local st, zoom = job.st, job.zoom
  if st.bg_elem and st.bg_elem.valid then place(st.bg_elem, 0, 0, job.CW, job.CH, st.bg_reset) end
  if st.camera_elem and st.camera_elem.valid then
    local info = st.camera_info
    local w = math.max(1, math.ceil(info.content_w * zoom))
    local h = math.max(1, math.ceil(info.content_h * zoom))
    place(st.camera_elem, 0, 0, w, h)
    Canvas.update_camera(st.camera_elem, player, info, zoom, w, h)
  end
end

local function step_rescale(player, job)
  local st, us, zoom = job.st, job.us, job.zoom
  local work = job.work
  local done = paint_stages(work, not job.immediate, {
    function(take)
      return paint_list(work, st.sprites, take, 1, function(r) size_sprite(r, zoom, player.display_scale) end)
    end,
    function(take)
      if not work.overlay_started then
        work.overlay_started = true
        for _, v in pairs(st.node_visuals) do
          v.labels, v.icon, v.icon_bounds = {}, nil, nil
          local last = v.sprites[#v.sprites]
          if last and last.stem then v.sprites[#v.sprites] = nil end
        end
      end
      return paint_list(work, st.overlays, take, function(d) return d.elem and 1 or 3 end, function(d)
        size_overlay(job.canvas, st, d, zoom, job.label_bound, us)
      end)
    end,
    function(take)
      local targets = st.hover_targets
      for i = work.index or 1, #targets do
        local target = targets[i]
        local regions = work.regions
        if not regions then
          if not take(1) then work.index = i; return false end
          regions = {}
          hover_regions(target, zoom, function(...) regions[#regions + 1] = {...} end)
          work.regions = regions
        end
        for j = work.row or 1, math.max(#target.hits, #regions) do
          -- A new wrapped target adds the wrapper, reset and sprite.
          if not take(target.hits[j] and 1 or 3) then work.index, work.row = i, j; return false end
          if regions[j] then
            local region = regions[j]
            size_hover(job.canvas, target, j, region[1], region[2], region[3], region[4], st.hover_anchor)
          else
            local hit = target.hits[j]
            hit.elem.parent.visible, hit.reset.visible = false, false
            if storage.sk_hover and storage.sk_hover[player.index] == hit.elem then SK.end_hover(player.index) end
          end
        end
        work.regions, work.row = nil, nil
      end
      return true
    end,
  }, ZOOM_RESCALE_BUDGET)
  if not done then return false end
  job.publishing = true
  size_canvas(job, zoom)
  resize_plot(player, job)
  st.display_zoom = zoom
  if st.selection then apply_chart_selection(st, job.canvas, us, true) end
  finish_chart(player, job)
  local hovered = not job.parked and storage.sk_hover and storage.sk_hover[player.index]
  if hovered then
    if hovered.valid and hovered.visible ~= false and hovered.parent and hovered.parent.visible ~= false then
      SK.on_hover({element=hovered, player_index=player.index}, true)
    else
      SK.clear_hover(player.index)
    end
  end
  return true
end

local function start_rescale(player, job, shown, canvas, caption, restarting)
  local us, v = job.us, shown.viewport
  job.rescale, job.work, job.st, job.canvas = true, {}, shown, canvas
  job.zoom_only, job.buffered, job.keep_inspector, job.prepared = true, true, true, true
  job.data_tick, job.zoom_label, job.shown_zoom = shown.data_tick, caption, shown.display_zoom
  if v then job.map_scale, job.map_x, job.map_y = v.map_scale, v.map_x, v.map_y end
  job.immediate = game.tick_paused or job.parked or (us.renderer == "poly" and #shown.hover_targets == 0)
  local zoom = compute_zoom(us, job.layout, job.source, true, job.chart_w, job.viewH)
  if zoom == shown.display_zoom and not restarting then job.work.phase = 4 end
  size_canvas(job, zoom)
  if not step_rescale(player, job) then
    if caption then caption.caption = SK.zoom_caption(us, true) end
    queue_draw(player, job)
  end
  return true
end

local function retained_chart(st, c, us, key)
  local selection, resize = st.selection, st.resize
  if not (selection and resize and resize.full_chart and st.sprites) then return end
  local side, pane = c.ssk_body.ssk_sidebar, SK.scroll_pane(c)
  return {c=c, body=c.ssk_body, pane=pane, side=side, inspector=selection.inspector, us=us,
    render_key=key, full_chart=true, sidebar_chart=true, drawer=resize.drawer, nn=resize.nn,
    retained_only=true, settings=st.settings, chart_w=us.toolbar_width - (side and INSPECTOR_W or 0),
    viewH=selection.height, inspector_w=selection.width, sidebar_w=side and INSPECTOR_W or 0,
    managed_scroll=resize.managed_scroll, reserve_horizontal=resize.reserve_horizontal,
    layout={content_w=st.content_w, content_h=st.content_h, nodes=selection.nodes,
      order=us.last_order, lane_order=us.last_lanes, sub_order=us.last_subs, render_fingerprint=us.render_fingerprint}}
end

function SK.zoom_chart(player, us, caption)
  if not (us.zoom_pending or us.fit_pending) then return false end
  local index = player.index
  local key = render_key(index, chart_render_view(us))
  local cached = can_cache_zoom() and zoom_charts[key]
  local shown = storage.sk_render and storage.sk_render[key]
  local pending = storage.sk_draws and storage.sk_draws.jobs[index]
  local rescaling = pending and pending.rescale and pending.st == shown and pending.us == us
  -- A camera can magnify its serialized geometry after a reload or in multiplayer.
  -- The graph/layout cache below remains local to single player.
  if not cached and us.renderer == "poly" and (not pending or rescaling) and shown and not shown.redraw and shown.selection then
    local c = shown.selection.chart
    if c.valid and SK.chart_matches(player, c, us) and shown.settings == chart_settings(player) then
      local job = retained_chart(shown, c, us, key)
      if job then
        if rescaling then SK.cancel_draw(index, nil, true) end
        return start_rescale(player, job, shown, shown.completed_canvas, caption, rescaling)
      end
    end
  end
  if not (cached and shown and shown.completed_canvas == cached.canvas and cached.canvas.valid
    and not shown.redraw and shown.data_tick == cached.data_tick and cached.chart.us == us
    and (not pending or pending.render_key == key and (pending.zoom_only or pending.buffered and pending.only_auto))
    and (cached.signature == (us.layout_snapshot and us.layout_snapshot.signature)
      or pending and pending.only_auto and pending.previous_layout and cached.signature == pending.previous_layout.signature
      or us.view == "focus" and us.fit_pending)
    and same_zoom_fields(cached.scope, zoom_scope(player, us))) then return false end
  for field, previous in pairs(cached.maps) do
    if not same_zoom_fields(previous, us[field] or {}) then return false end
  end
  SK.cancel_draw(index, nil, true)
  local job = {}
  for field, value in pairs(cached.chart) do job[field] = value end
  job.zoom_only, job.buffered, job.keep_overview, job.keep_inspector = true, true, true, true
  job.data_tick, job.prepared, job.zoom_label, job.shown_zoom = shown.data_tick, true, caption, shown.display_zoom
  local viewport = shown.viewport
  if viewport then job.map_scale, job.map_x, job.map_y = viewport.map_scale, viewport.map_x, viewport.map_y end

  if not job.focus_graph and shown.sprites then
    return start_rescale(player, job, shown, cached.canvas, caption, pending ~= nil)
  end

  job.canvas = job.pane.add{type="flow", name="ssk_next_canvas", direction="vertical"}
  job.canvas.style.vertical_spacing, job.canvas.visible = 0, false
  job.st = {ribbons={}}
  if shown.selection then
    job.st.selection = {nodes={}, material_nodes={}, material_rows={}, details=shown.selection.details}
  end
  if job.focus_graph then
    job.layout = View.relayout_focus(job.focus_graph, us, job.layout_w, job.layout_height)
    job.keep_overview = false
    job.stage_details = job.side ~= nil
    job.keep_inspector = true
    -- Focus reflows its topology-derived geometry instead of magnifying a fixed plot.
    if job.overview_bands then job.overview_returns = {} end
  end
  local zoom = compute_zoom(us, job.layout, job.source, not job.focus_graph, job.chart_w, job.viewH)
  size_canvas(job, zoom)
  if not game.tick_paused and not job.focus_graph
    and (job.staged or job.nn >= DRAW_NODE_THRESHOLD or #job.layout.links >= DRAW_LINK_THRESHOLD) then
    if caption then caption.caption = SK.zoom_caption(us, true) end
    enqueue_draw(player, job, job.chart_w)
  else
    job.plot = {immediate=true, camera=us.renderer == "poly" and Canvas.back_layer() or nil}
    paint_chart(player, job)
  end
  return true
end

function SK.resize_crosses_breakpoint(us, old_w, new_w)
  if (old_w < SIDEBAR_MIN_W) ~= (new_w < SIDEBAR_MIN_W) then return true end
  if us.view ~= "focus" then return (old_w < COMPACT_TOOLBAR_W) ~= (new_w < COMPACT_TOOLBAR_W) end
  local previous = {view=us.view, neighborhood=us.neighborhood, balance_cell_entries=us.balance_cell_entries, canvas_w=old_w}
  local current = {view=us.view, neighborhood=us.neighborhood, balance_cell_entries=us.balance_cell_entries, canvas_w=new_w}
  return (old_w < 1200) ~= (new_w < 1200)
    or separate_trail_row(previous) ~= separate_trail_row(current)
    or separate_focus_actions(previous) ~= separate_focus_actions(current)
end

function SK.zoom_label(c)
  local strip = c and c.ssk_bar and c.ssk_bar.ssk_toolbar_strip
  local rows = strip and strip.ssk_toolbar_rows
  local controls = rows and (rows.ssk_toolbar_compact or rows.ssk_focus_actions or rows.ssk_toolbar_main)
  local actions = controls and controls.ssk_toolbar_actions
  return actions and actions.ssk_zoom
end

function SK.resize_chart(player, c, us, W, viewH, parked)
  local index = player.index
  local key = render_key(index, chart_render_view(us))
  local st, canvas
  if parked then
    st = parked.render
    canvas = st.completed_canvas
  else
    st, canvas = finished_chart(key, c)
  end
  if not (st and st.resize and canvas and canvas.valid and not st.redraw) then return false end
  local resize = st.resize
  local unadjusted_height = viewH
  if resize.full_chart and W < COMPACT_TOOLBAR_W then viewH = math.max(100, viewH - ROW_H) end
  local layout_height = resize.reserve_horizontal and viewH - SCROLLBAR or unadjusted_height
  if resize.notice and not resize.full_chart then viewH = math.max(100, viewH - 24) end
  local body = c.ssk_body
  local side = body.ssk_sidebar
  local sidebar_w = side and INSPECTOR_W or 0
  local inspector_w = math.min(INSPECTOR_W, W - 16)
  local inspector = resize.drawer and c or side
  local job = {st=st, canvas=canvas, pane=SK.scroll_pane(c), c=c, body=body, side=side, us=us,
    layout={content_w=st.content_w, content_h=st.content_h}, nn=resize.nn,
    sidebar_chart=true, full_chart=resize.full_chart, drawer=resize.drawer,
    managed_scroll=resize.managed_scroll, reserve_horizontal=resize.reserve_horizontal,
    chart_w=W - sidebar_w, viewH=viewH, sidebar_w=sidebar_w, inspector_w=inspector_w}
  us.toolbar_width, c.ssk_bar.style.width = W, W
  local rows = c.ssk_bar.ssk_toolbar_strip.ssk_toolbar_rows
  for _, row in ipairs(rows.children) do
    if row.name == "ssk_toolbar_main" or row.name == "ssk_toolbar_compact" or row.name == "ssk_focus_actions" then
      row.style.width = math.max(240, W - 2 * STRIP_PAD_X)
    end
  end
  size_canvas(job, st.display_zoom)
  resize_plot(player, job)
  if side then
    side.style.width, side.style.height = sidebar_w, viewH
    local height = overview_height(viewH)
    if resize.map_h ~= height then
      resize.map_h = height
      local chain = st.dim_nodes and st.selected and selected_chain(st.paths, st.selected)
      local scale, x, y, map = render_overview(side, resize.overview, st.selected, st.paths or {}, chain,
        sidebar_w, viewH, player, resize.managed_scroll, resize.overview_bands, resize.returns)
      st.selection.map = map
      if st.viewport then st.viewport.map_scale, st.viewport.map_x, st.viewport.map_y = scale, x, y end
    end
  end
  local selection = st.selection
  selection.width, selection.height, selection.inner_w, selection.inner_h = inspector_w, viewH, job.inner_w, job.inner_h
  selection.drawer_x, selection.inspector_h = job.drawer_x, job.inspector_h
  local summary = inspector and inspector.ssk_selected_material
  if summary then
    summary.style.width = inspector_w
    if resize.drawer then place_selection_drawer(summary, viewH, job.drawer_x, job.inspector_h) end
  end
  local v = st.viewport
  if v then
    v.w, v.h = job.inner_w, job.inner_h
    v.max_x, v.max_y = job.CW - v.w, job.CH - v.h
    v.x, v.y = clamp_pan(v.x, v.max_x), clamp_pan(v.y, v.max_y)
    render_viewport(c, st)
  end
  local old_scale = st.scale
  st.scale = player.display_scale
  if us.renderer ~= "poly" and old_scale ~= st.scale then
    for _, r in ipairs(st.sprites or EMPTY_LIST) do size_sprite(r, st.display_zoom, st.scale, old_scale) end
  end
  local cached = zoom_charts[key]
  if cached then
    local chart, scope = cached.chart, cached.scope
    chart.chart_w, chart.viewH, chart.inspector_w, chart.sidebar_w = job.chart_w, viewH, inspector_w, sidebar_w
    chart.layout_w, chart.layout_height = job.chart_w - (resize.full_chart and 0 or SCROLLBAR), layout_height
    scope.width, scope.height, scope.scale = player.display_resolution.width, player.display_resolution.height, player.display_scale
  end
  if us.chart_fit and compute_zoom(us, job.layout, nil, true, job.chart_w, viewH) ~= st.display_zoom then
    us.fit_pending = true
  end
  if not (us.zoom_pending or us.fit_pending) then return true end
  if parked and (us.renderer ~= "poly" or #(st.hover_targets or EMPTY_LIST) > 0) then return true end
  local caption = SK.zoom_label(c)
  if not parked and SK.zoom_chart(player, us, caption) then return true end
  local retained = retained_chart(st, c, us, key)
  if not retained then return false end
  retained.parked = parked ~= nil and parked ~= false
  return start_rescale(player, retained, st, canvas, caption, true)
end

local function retire_container(job, stage)
  if stage == 1 then return job.canvas end
  local overview = job.side and not (job.buffered and job.stage_details) and job.side.ssk_overview
  local map = overview and overview.ssk_overview_map
  if not map then return end
  if stage == 2 then return map.ssk_overview_paths end
  local selected = job.layout.nodes[chart_selection(job.us)]
  local nodes = map.ssk_overview_nodes
  if nodes.tags.key ~= (selected and selected.key) then return nodes end
end

local function prepare_draw(index, job)
  local stage = job.retire_stage or 1
  while stage < #WIDGET_RETIRE_PROGRESS do
    local retire = job.retire
    if not retire then
      local container = retire_container(job, stage)
      if container then
        -- Fetch the children of only this container. Yield before looking up
        -- any sibling container, even if this list fits in one batch.
        retire = container.children
        job.retire, job.retire_initial = retire, #retire
      end
    end
    if retire then
      for i = #retire, math.max(1, #retire - CLEAR_WIDGET_BATCH + 1), -1 do
        local child = retire[i]
        if child.valid then child.destroy() end
        retire[i] = nil
      end
      local from, to = WIDGET_RETIRE_PROGRESS[stage], WIDGET_RETIRE_PROGRESS[stage + 1]
      if #retire > 0 then
        job.bar.value = from + (to - from) * (1 - #retire / job.retire_initial)
        job.retire_stage = stage
      else
        job.bar.value = to
        job.retire_stage, job.retire, job.retire_initial = stage + 1, nil, nil
      end
      return false
    end
    stage = stage + 1
  end
  job.retire_stage = stage
  local camera = not job.buffered and storage.canvas and storage.canvas[index]
  if camera and #camera.objs > 0 then
    job.retire_camera_initial = job.retire_camera_initial or #camera.objs
    Canvas.clear(index, CLEAR_CAMERA_BATCH)
    job.bar.value = 0.32 + (0.36 - 0.32) * (1 - #camera.objs / job.retire_camera_initial)
    return false
  end
  job.prepared = true
  job.bar.value = 0.36
  return true
end

local function draw_force(player, index, job)
  local us = storage.ui and storage.ui[index]
  local cell = job.cell_overview
  local cells = cell and us and us.cells
  local frame = cells and player and player.valid ~= false and player.gui.screen.ssk_main
  local zoom_cell = job.zoom_only and job.us.cell_panel
  local zoom_power = job.zoom_only and job.us.is_electricity_chart
  local tab = (cell or zoom_cell) and "cells" or zoom_power and "balance" or "sankey"
  if not (player and player.valid ~= false and player.connected ~= false and player.index == index
    and us and us.tab_id == tab
    and (frame and frame.valid and frame.visible ~= false and cells.chart == job.us and cells.overview == cell
      and not cells.view and cells.selected == cell.selected and cells.scope == cell.scope
      and (cells.mode == "capacity" and "capacity" or "measured") == cell.mode
      or not cell and (us == job.us or zoom_cell and us.cells and us.cells.chart == job.us and not us.cells.view
        or zoom_power and us.bal_mode ~= "history" and (us.bal_cell_power_selected and us.bal_cell_power_fx == job.us
          or us.bal_electricity_selected and us.bal_elec_fx == job.us)))
    and us.sidx == job.surface_index and us.period == job.period
    and job.c.valid and job.pane.valid and job.canvas.valid and job.body.valid
    and (job.rescale or job.progress.valid and job.bar.valid) and (not job.side or job.side.valid) and player.force.index == job.owner_index) then
    return
  end
  local resolution = player.display_resolution
  if resolution.width ~= job.display_width or resolution.height ~= job.display_height
    or player.display_scale ~= job.display_scale or (us.spectator_access == true) ~= ForceScope.spectator(player) then
    return
  end
  local force = ForceScope.view(player)
  if force and force.valid ~= false and force.index == job.force_index
    and (force == game.forces.player or ForceScope.selectable(force)) then
    if cell then
      local data = force == game.forces.player and storage or ForceScope.team(force)
      local cells = data and data.production_cells
      if cell.revision ~= (cells and cells.revision or 0) or (cell.surface and not game.surfaces[cell.surface]) then return end
    end
    return force
  end
end

function SK.can_resume_draw(player, chart)
  local draws = storage.sk_draws
  local job = draws and draws.jobs[player.index]
  return job ~= nil and job.c == chart and draw_force(player, player.index, job) ~= nil
end

function SK.step_draws(tick)
  local draws = storage.sk_draws
  if not draws and not storage.sk_retired then return end
  if not draws then
    draws = {jobs={}, last_player=0}
    storage.sk_draws = draws
  end
  if draws.last_tick == tick then return end
  local first, after
  local function consider(index)
    if not first or index < first then first = index end
    if index > draws.last_player and (not after or index < after) then after = index end
  end
  for index, job in pairs(draws.jobs) do
    if tick > job.request_tick and not (job.zoom_only and storage.ui_resize_pending and storage.ui_resize_pending[index]) then consider(index) end
  end
  for index in pairs(storage.sk_retired or {}) do consider(index) end
  local index = after or first
  if not index then
    if not next(draws.jobs) then storage.sk_draws = nil end
    return
  end
  draws.last_player, draws.last_tick = index, tick
  local job = draws.jobs[index]
  local retired = storage.sk_retired and storage.sk_retired[index]
  local ready = job and tick > job.request_tick and not (job.zoom_only and storage.ui_resize_pending and storage.ui_resize_pending[index])
  if retired and (not ready or #retired > 4 or job.only_auto) then
    drain_retired(index)
    return
  end
  if not ready then return end
  local player = game.get_player(index)
  local force = draw_force(player, index, job)
  if not force then
    SK.cancel_draw(index)
    return
  end
  if not job.layout_request and not job.prepared and not prepare_draw(index, job) then return end
  if not ForceScope.run(force, job.rescale and step_rescale or paint_chart, player, job) then return end
  job.us.last_staged_draw_tick = tick - job.request_tick >= MIN_CHART_DISPLAY_TICKS and tick or nil
  draws.jobs[index] = nil
  if not next(draws.jobs) and not storage.sk_retired then storage.sk_draws = nil end
  return player
end

function SK.fill(player, c, us, W, viewH, full, only_auto, source, refresh_graph, balance_left, staged)
  if SK.draw_pending(player.index) then
    if only_auto and not full then return end
    SK.cancel_draw(player.index, c)
  end
  if staged and only_auto and not full and us.last_staged_draw_tick
    and game.tick - us.last_staged_draw_tick < MIN_CHART_DISPLAY_TICKS then
    return
  end
  local view = chart_render_view(us)
  local key = render_key(player.index, view)
  local st = rstate(player.index, view)
  local folded = st.folded_inspector
  if folded then
    if folded.parent ~= c or not folded_scope_matches(folded, player, us) then
      close_folded_panel(folded)
      st.folded_inspector = nil
      SK.clear_hover(player.index)
    elseif only_auto and not full and not refresh_graph and folded.left.ssk_inspector_overflow then
      return
    end
  end
  if only_auto and not full and us.oversized then return end
  local hovered=storage.sk_hover and storage.sk_hover[player.index]
  if hovered and hovered.valid then
    local ancestor=hovered
    while ancestor and ancestor~=c do ancestor=ancestor.parent end
    if ancestor==c and only_auto and not full then return end
  end
  local cached = zoom_charts[key]
  local shown_zoom = st.display_zoom
  SK.clear_hover(player.index)
  SK.defaults(us)
  local keep_controls = (only_auto or refresh_graph) and not full
  local full_chart = not source and us.view ~= "focus" and not us.neighborhood
  local focus_chart = not source and us.view == "focus" and not us.neighborhood
  local sidebar_chart = full_chart or focus_chart
  local expanded = sidebar_chart and not us.sidebar_folded and (not focus_chart or us.focus ~= nil)
  local compact_toolbar = full_chart and W < COMPACT_TOOLBAR_W
  local layout_height = viewH
  if compact_toolbar then viewH = math.max(100, viewH - ROW_H) end
  local ribbon_setting = player.mod_settings["ssk-detailed-sankey-ribbons"]
  local detailed_ribbons = not full_chart or (ribbon_setting ~= nil and ribbon_setting.value == true)
  us.detailed_ribbons = detailed_ribbons
  local scalable_chart = full_chart or (source and source.chart_zoom)
  -- A cell chart fills its plot; a scrollbar takes width only while one is needed.
  local cell_chart = scalable_chart and not full_chart
  local inspector_w = math.min(INSPECTOR_W, W - 16)
  local sidebar_w = expanded and W >= SIDEBAR_MIN_W and INSPECTOR_W or 0
  local chart_w = W - sidebar_w
  local with_sidebar = sidebar_w > 0
  local band_setting = settings.global["ssk-sankey-overview-bands"]
  local overview_bands = with_sidebar and (not band_setting or band_setting.value)
  local setting = player.mod_settings["ssk-live-sankey-overview"]
  local managed_scroll = sidebar_chart and setting ~= nil and setting.value == true
  -- Keep the plot height steady when filtering causes the custom track to appear or disappear.
  local reserve_horizontal = full_chart and managed_scroll
  if reserve_horizontal then layout_height = viewH - SCROLLBAR end
  local drawer = expanded and not with_sidebar
  local body = c.ssk_body
  if full or not SK.scroll_pane(c) or (body ~= nil) ~= sidebar_chart
    or (body and (body.ssk_viewport ~= nil) ~= managed_scroll) then
    c.clear()
    c.add { type = "scroll-pane", name = "ssk_bar", style = "naked_scroll_pane", horizontal_scroll_policy = "auto", vertical_scroll_policy = "auto" }
    c.ssk_bar.style.height = SK.toolbar_height()
    body = c
    if sidebar_chart then
      body = c.add{type="flow", name="ssk_body", direction="horizontal"}
      body.style.horizontal_spacing = 0
    end
    local chart, row = body, body
    if managed_scroll then
      chart = body.add{type="flow", name="ssk_viewport", direction="vertical"}
      chart.style.vertical_spacing = 0
      row = chart.add{type="flow", name="ssk_viewport_row", direction="horizontal"}
      row.style.horizontal_spacing = 0
    end
    local sp = row.add { type = "scroll-pane", name = "ssk_sp", style = "naked_scroll_pane",
                       horizontal_scroll_policy = "never", vertical_scroll_policy = "auto-and-reserve-space" }
    sp.style.horizontally_stretchable = not sidebar_chart
    if sidebar_chart then sp.style.padding = 0 end
    sp.style.height = viewH
    if managed_scroll then
      scroll_track(row,"y")
      scroll_track(chart,"x")
    end
  end
  body = body or c
  local side = body.ssk_sidebar
  if with_sidebar and not side then
    side = body.add{type="flow", name="ssk_sidebar", direction="vertical"}
  elseif side and not with_sidebar then
    side.destroy()
    side = nil
  end
  if c.ssk_selected_material and (not drawer or not chart_selection(us)) then
    c.ssk_selected_material.destroy()
  end
  c.ssk_bar.visible = not source
  c.ssk_bar.style.width = W
  us.toolbar_width = W
  local pane = SK.scroll_pane(c)
  if not sidebar_chart then pane.vertical_scroll_policy = cell_chart and "auto" or "auto-and-reserve-space" end
  if not full_chart then c.ssk_bar.style.height = SK.toolbar_height(us) end
  c.ssk_bar.style.padding = 0
  local canvas = pane.ssk_canvas or pane.add { type = "flow", name = "ssk_canvas", direction = "vertical" }
  canvas.style.vertical_spacing = 0
  if not only_auto or not us.focus or not us.neighborhood then
    close_folded_panel(st.folded_inspector)
    st.folded_inspector = nil
  end
  if us.view == "focus" and not us.focus then
    zoom_charts[key] = nil
    if not keep_controls or #c.ssk_bar.children==0 then
      focus_toolbar(c.ssk_bar, us, player)
      settings_panel(c, us, nil, W, viewH)
    end
    pane.style.height = viewH
    if sidebar_chart then
      pane.style.width = chart_w
      pane.vertical_scroll_policy = "never"
    end
    local empty_w = sidebar_chart and chart_w or chart_w - SCROLLBAR
    local empty_h = sidebar_chart and viewH or viewH - 4
    local prompt = canvas.ssk_focus_prompt
    if keep_controls and prompt and prompt.tags.width == empty_w and prompt.tags.height == empty_h then return end
    canvas.clear()
    storage.sk_render[key] = {ribbons={}}
    us.chart_viewport = nil
    canvas.style.left_margin, canvas.style.top_margin = 0, 0
    canvas.style.width, canvas.style.height = empty_w, empty_h
    pane.horizontal_scroll_policy = "never"
    if c.ssk_size_notice then c.ssk_size_notice.destroy() end
    us.oversized = false
    if managed_scroll then
      body.ssk_viewport.ssk_scroll_x.visible = false
      body.ssk_viewport.ssk_viewport_row.ssk_scroll_y.visible = false
    end
    Canvas.clear(player.index)
    local l = canvas.add { type = "label", name = "ssk_focus_prompt", tags={width=empty_w, height=empty_h},
      caption = us.neighborhood and Loc("sankey-select-an-item-or-fluid-from-the") or Loc("sankey-pick-an-item-or-fluid-above-or") }
    l.style.single_line = false
    place(l, 24, 40, math.max(100, W - 48), 60)
    return
  end
  -- Focus and Cells budget for a potential vertical track in the layout.
  -- The viewport can reclaim unused space without reflowing the graph.
  local layout_w = (cell_chart or focus_chart) and chart_w - SCROLLBAR or chart_w
  local layout_changed = sidebar_chart and (us.chart_layout_width ~= layout_w or us.chart_layout_height ~= layout_height)
  if sidebar_chart then
    if layout_changed then us.layout_snapshot = nil end
    us.chart_layout_width, us.chart_layout_height = layout_w, layout_height
  end
  -- An exported image lays the chart out for the same space as the window.
  us.export_width, us.export_height = layout_w, layout_height
  local cell_overview = source and source.overview
  local defer = staged and (full_chart or cell_overview) and not game.tick_paused
    and {nodes=DRAW_NODE_THRESHOLD, links=DRAW_LINK_THRESHOLD}
  local cache_focus = not source and us.view == "focus" and can_cache_zoom()
  local L, model, unchanged, focus_graph = View.build(player, us, layout_w, layout_height, source,
    only_auto and not full and not layout_changed and (st.completed_canvas == canvas or #canvas.children > 0), defer, cache_focus)
  local inspector = expanded and (side or c)
  local drawer_x, inspector_h
  if not L then
    if not unchanged then zoom_charts[key] = nil end
    if unchanged and (full_chart or cell_overview) then st.data_tick = source and source.data_tick or game.tick end
    if unchanged and cached and cached.canvas == canvas and same_zoom_fields(cached.scope, zoom_scope(player, us)) then
      cached.data_tick = st.data_tick
      zoom_charts[key] = cached
    end
    -- The history clock advances even when every rate and ribbon on the chart is unchanged.
    local summary = inspector and inspector.ssk_selected_material
    local scroll = summary and summary.ssk_selected_scroll
    local body = scroll and scroll.ssk_rate_card_body
    if unchanged and body and body.tags.tick ~= math.floor(game.tick / 300) then
      if drawer then
        local selection = st.selection
        drawer_x, inspector_h = selection.drawer_x, selection.inspector_h
      end
      update_chart_inspector(inspector, unchanged, model, us, inspector_w, viewH, player,
        nil, observed_recipe_icons(player, us), false, drawer_x, inspector_h, nil, nil, full_chart and "build",
        st.selection and st.selection.material_nodes)
      if full_chart then
        local previous = publish_selection(inspector, unchanged, us, inspector_w, viewH, player, drawer_x, inspector_h)
        if previous then previous.destroy() end
      end
    end
    return
  end
  close_folded_panel(st.folded_inspector)
  st.folded_inspector = nil
  local size_changed = us.oversized ~= (L.budget ~= nil)
  us.oversized = L.budget ~= nil
  local notice = c.ssk_size_notice
  if full_chart then
    if notice then notice.destroy() end
  else
    if not notice then
      notice = c.add { type = "label", name = "ssk_size_notice", index = 2 }
      notice.style.height = 24
      notice.style.left_padding = 8
    end
    update_size_notice(notice, L.budget)
    if L.budget then
      viewH = math.max(100, viewH - 24)
    end
  end
  local layout_request = defer and defer.request
  local zoom = layout_request and (us.render_zoom or us.chart_zoom or 1)
    or compute_zoom(us, L, source, scalable_chart, chart_w, viewH)
  local strip = c.ssk_bar.ssk_toolbar_strip
  local rows = strip and strip.ssk_toolbar_rows
  local compact = rows and rows.ssk_toolbar_compact
  local controls = rows and (compact or rows.ssk_focus_actions or rows.ssk_toolbar_main)
  local toolbar_changed = full_chart and (compact_toolbar ~= (compact ~= nil) or not (controls and controls.ssk_toolbar_middle))
  if us.neighborhood and rows then
    toolbar_changed = separate_focus_actions(us) ~= (rows.ssk_focus_actions ~= nil)
  end
  if not source and (not keep_controls or size_changed or not controls or toolbar_changed) then
    controls = build_toolbar(c.ssk_bar, us, player)
    settings_panel(c, us, L, W, viewH)
  elseif source then
    if not keep_controls or size_changed or (us.settings_open and not c.ssk_settings) then
      settings_panel(c, us, L, W, viewH, source.mode ~= "capacity")
    end
  else
    local actions = controls and controls.ssk_toolbar_actions
    if actions and actions.ssk_zoom then
      actions.ssk_zoom.caption = Loc("sankey-chart-zoom", round((scalable_chart and zoom or (us.zoom or 1)) * 100))
    end
  end
  if full_chart then
    local middle = controls.ssk_toolbar_middle
    local notice = middle.ssk_size_notice
    local height = SK.toolbar_height() + (compact_toolbar and ROW_H or 0)
    c.ssk_bar.style.height, controls.parent.parent.style.height = height, height
    update_size_notice(notice, L.budget)
    middle.tooltip = L.budget and Loc.join(notice.caption, "\n", notice.tooltip) or nil
  end
  local nn = 0
  local buckets = {}
  for _, n in pairs(L.nodes) do
    nn = nn + 1
    if n.folded_members and balance_left then
      local distance = (L.center_ci or 2) - n.ci
      local column = distance < 0 and Loc("sankey-used-by")
        or distance == 1 and Loc("sankey-materials") or Loc("sankey-inputs-2", distance)
      buckets[n.key] = { caption = n.caption, members = n.folded_members, column = column }
    end
  end
  if next(buckets) then
    local size = balance_left.style
    st.folded_inspector = { parent = c, pane = pane, left = balance_left, focus = us.focus, period = us.period,
      surface = us.sidx or player.surface.index, force = ForceScope.view_index(player),
      width = size.minimal_width, height = size.minimal_height, buckets = buckets }
  end
  local buffered = layout_request and st.completed_canvas == canvas and st.surface == us.sidx
    and st.period == us.period and st.force == ForceScope.view_index(player)
    and st.cell_overview == cell_overview
  if buffered then
    st = {ribbons={}}
    canvas = pane.add{type="flow", name="ssk_next_canvas", direction="vertical"}
    canvas.style.vertical_spacing, canvas.visible = 0, false
  else
    zoom_charts[key] = nil
    st.viewport, st.completed_canvas = nil, nil
    if sidebar_chart and not managed_scroll then us.chart_viewport = nil end
  end
  st.selection = sidebar_chart and {nodes={}, material_nodes={}, material_rows={},
    details=L.details and {rates=L.details.rates}} or nil
  if side then
    side.style.width, side.style.height, side.style.vertical_spacing = sidebar_w, viewH, 8
  end
  local job = {c=c, body=body, visibility=cell_overview and pane or body, pane=pane,
    focus_graph=focus_graph, layout_w=layout_w, layout_height=layout_height,
    previous_layout=buffered and only_auto and us.layout_snapshot or nil, canvas=canvas, side=side,
    inspector=inspector, us=us, st=st, render_key=key, cell_overview=cell_overview,
    full_chart=full_chart, sidebar_chart=sidebar_chart, drawer=drawer, full=full, only_auto=only_auto,
    source=source, model=model, layout=L, nn=nn, layout_request=layout_request, buffered=buffered, staged=layout_request ~= nil,
    stage_details=full_chart and (buffered or not layout_request),
    chart_w=chart_w, viewH=viewH, inspector_w=inspector_w, sidebar_w=sidebar_w,
    detailed_ribbons=detailed_ribbons, managed_scroll=managed_scroll, reserve_horizontal=reserve_horizontal,
    overview_bands=overview_bands, overview_returns=overview_bands and {} or nil,
    zoom_label=cell_overview and staged, data_tick=source and source.data_tick,
    settings=(full_chart or scalable_chart) and chart_settings(player) or nil}
  if layout_request then
    local actions = controls and controls.ssk_toolbar_actions
    job.zoom_label = job.zoom_label or (actions and actions.ssk_zoom)
    job.interactive_zoom, job.shown_zoom = us.zoom_pending or us.fit_pending, shown_zoom
    if job.interactive_zoom and job.zoom_label then
      local target = us.zoom_pending and us.chart_zoom or us.render_zoom
      job.zoom_label.caption = SK.zoom_caption(us, true, target)
    end
    enqueue_draw(player, job, W)
    return
  end
  size_canvas(job, zoom)
  canvas.clear()
  if nn == 0 then
    Canvas.clear(player.index)
    st.paths, st.sprites, st.overlays, st.hover_targets, st.hover_anchor = nil, nil, nil, nil, nil
    st.ribbons, st.chains, st.node_visuals = {}, nil, nil
    st.bg_elem, st.bg_reset, st.camera_info, st.camera_elem = nil, nil, nil, nil
    st.display_zoom = zoom
    local caption = (L.seconds < 2)
      and Loc("sankey-collecting-data-rates-appear-after-the-first")
      or Loc("sankey-nothing-to-show-for-this-preset-scope")
    if us.view == "focus" and L.seconds >= 2 then
      caption = Loc("no-recorded-material-flow", localised_name({key=us.focus}))
    end
    local l = canvas.add { type = "label", caption = source and source.empty or caption }
    l.style.single_line = false
    local empty_width = (sidebar_chart and job.inner_w or chart_w) - 48
    if job.drawer_x and chart_selection(us) and not us.settings_open then
      empty_width = job.drawer_x - 32
      l.visible = empty_width >= 100
    end
    place(l, 24, 40, math.max(100, empty_width), 80)
  end
  paint_chart(player, job)
  if staged then us.last_staged_draw_tick = nil end
end

---------------------------------------------------------------------------
-- interaction
---------------------------------------------------------------------------
-- ▲/▼ cascade: inside the node's (sub-lane, column) bucket; at the bucket edge the
-- sub-lane moves inside its lane; at the lane edge the whole lane moves.
local function reorder(list, i, dir, to_end)
  local j
  if to_end then j = (dir < 0) and 1 or #list else j = i + dir end
  if j < 1 or j > #list or j == i then return false end
  local v = table.remove(list, i)
  table.insert(list, j, v)
  return true
end

local function move(player, us, dir, to_end)
  local key = us.sel
  if not key then return end
  local bucket, idx
  for bid, list in pairs(us.last_order or {}) do
    for i, k in ipairs(list) do if k == key then bucket, idx = bid, i end end
  end
  if not bucket then return end
  local list = us.last_order[bucket]
  if reorder(list, idx, dir, to_end) then
    for i, k in ipairs(list) do us.pos[k] = i end
    return
  end
  -- sub-lane level
  us.gpos = us.gpos or {}
  us.lpos = us.lpos or {}
  local gid = string.match(bucket, "^(.-)@%d+$")
  for li, lane in ipairs(us.last_lanes or {}) do
    local subs = (us.last_subs or {})[lane] or {}
    for si, sid in ipairs(subs) do
      if sid == gid then
        if reorder(subs, si, dir, false) then
          for i, g in ipairs(subs) do us.gpos[g] = i end
        else
          local lanes = us.last_lanes
          if reorder(lanes, li, dir, false) then
            for i, l in ipairs(lanes) do us.lpos[l] = i end
          end
        end
        return
      end
    end
  end
end

-- returns: nil (not ours) | "redraw" | "rebuild"
function SK.select_focus(us, key)
  if not key or key == us.focus then return false end
  us.folded_visit = nil
  us.focus_hist = us.focus_hist or {}
  if us.focus then table.insert(us.focus_hist, us.focus) end
  trim_history(us.focus_hist, us)
  us.focus = key
  if not us.neighborhood then us.sel = nil end
  us.focus_forward = {}
  return true
end

function SK.step_history(us, steps)
  if not steps or steps == 0 then return false end
  us.focus_hist, us.focus_forward = us.focus_hist or {}, us.focus_forward or {}
  local from = steps < 0 and us.focus_hist or us.focus_forward
  local to = steps < 0 and us.focus_forward or us.focus_hist
  if math.abs(steps) > #from then return false end
  us.folded_visit = nil
  for _ = 1, math.abs(steps) do
    if us.focus then to[#to + 1] = us.focus end
    us.focus = table.remove(from)
  end
  if not us.neighborhood then us.sel = nil end
  return true
end

local function click_selection(e, us, player, action, tags)
  local focus = us.view == "focus"
  if us.neighborhood or us.is_cell_chart then return end
  local st = rstate(player.index, us.view)
  local selection, canvas = st.selection, st.completed_canvas
  if not (selection and canvas and canvas.valid and selection.chart.valid) then return end
  local element = e.element
  while element and element ~= selection.chart do element = element.parent end
  if not element then return end

  local key = tags.key
  if action == "recipe_material" then
    if focus and key == us.focus then
      us.sel = nil
      refresh_chart_selection(player, st, us)
      return "none"
    end
    key = not focus and selection.material_nodes[key]
    if not key then return "focus_material" end
  end
  if action == "node" or action == "overview_jump" or action == "recipe_material" then
    local n = selection.nodes[key]
    if not n or (focus and action == "node" and n.kind ~= "recipe") then return end
    us.sel = key
    if focus and key == us.focus or action == "node" and key == st.selected then us.sel = nil end
    if action == "overview_jump" or action == "recipe_material" then
      refresh_chart_selection(player, st, us)
      center_chart(player, st, us, tags.map_key or key)
      return "pan"
    end
  elseif action == "deselect" or action == "unpin" and not focus then
    if action == "unpin" then us.pinned = nil end
    us.sel = nil
  elseif action == "selection_actions" and not focus then
    if us.settings_open then
      us.settings_open = nil
      SK.close_flyouts(selection.chart)
    end
    us.selection_actions = us.selection_actions ~= us.sel and us.sel or nil
    refresh_chart_selection(player, st, us, true)
    return "none"
  elseif action == "center_selection" then
    center_chart(player, st, us, chart_selection(us))
    return "pan"
  else
    return
  end
  refresh_chart_selection(player, st, us)
  return "none"
end

function SK.on_click(e, us)
  local tags = e.element.tags
  if tags and tags.ssk_ui=="transport_history" then return nil end
  local a = tags and tags.ssk_sk
  if not a then return nil end
  if a == "ribbon" and tags.mining_node then a = "node" end
  SK.defaults(us)
  local player = game.get_player(e.player_index)
  local pi = player.index
  local selection = click_selection(e, us, player, a, tags)
  if selection then return selection end
  if a == "inspector_folded" or a == "inspector_member" or a == "inspector_close" or a == "inspector_back" then
    local inspector = us.neighborhood and rstate(pi, us.view).folded_inspector
    if not folded_scope_matches(inspector, player, us) then return "none" end
    local left = inspector.left
    local list, recipe = left.ssk_inspector_overflow, left.ssk_inspector_recipe
    local target = a == "inspector_folded" and inspector.parent
      or a == "inspector_member" and not recipe and list
      or a == "inspector_back" and recipe
      or a == "inspector_close" and (recipe or list)
    if not target then return "none" end
    local ancestor = e.element
    while ancestor and ancestor ~= target do ancestor = ancestor.parent end
    if not ancestor then return "none" end
    if a == "inspector_close" then
      close_folded_panel(inspector)
    elseif a == "inspector_back" then
      recipe.destroy()
      list.visible = true
    elseif a == "inspector_folded" then
      local bucket = inspector.buckets[tags.key]
      if bucket then show_folded_members(inspector, tags.key, bucket) end
    else
      local bucket = inspector.buckets[list.tags.key]
      local member = bucket and bucket.members[tags.index]
      if member and member.key == tags.key then
        if member.kind == "recipe" then
          show_folded_recipe(inspector, member, list, bucket)
        else
          local key = tags.kind == "mining" and member.mining_target or material_key(member)
          close_folded_panel(inspector)
          local previous = us.focus
          if SK.select_focus(us, key) then
            us.folded_visit = {from = previous, to = key}
            return "rebuild"
          end
        end
      end
    end
    return "none"
  elseif a == "node" and us.neighborhood and e.shift then
    us.pinned = us.pinned ~= tags.key and tags.key or nil
  elseif a == "unpin" then us.pinned=nil; if us.view~="focus" then us.sel=nil end
  elseif a == "center_selection" then us.center_pending=true
  elseif a == "overview_jump" then
    us.sel = (us.view ~= "focus" or tags.key ~= us.focus) and tags.key or nil
    us.center_pending = true
  elseif a == "node" and us.is_electricity_chart then
    if not tags.electricity then return "none" end
    us.sel = us.sel ~= tags.key and tags.key or nil
  elseif a == "node" and us.view == "focus" then
    local k = base_key(tags.key)
    if k:sub(1, 7) == "recipe/" then
      if us.neighborhood then return "none" end
      us.sel = us.sel ~= tags.key and tags.key or nil
    elseif k:sub(1, 6) == "group/" or k == us.focus then return "none"
    else SK.select_focus(us, k) end
  elseif a == "recipe_material" then
    return "focus_material"
  elseif a == "f_clear_history" then
    us.focus, us.sel, us.pinned = nil, nil, nil
    us.focus_hist, us.focus_forward, us.earlier_focus_materials = {}, {}, nil
    us.focus_trail_prefix = nil
  elseif a == "f_back" or a == "f_forward" or a == "f_trail" then
    if not SK.step_history(us, a == "f_back" and -1 or a == "f_forward" and 1 or tags.steps) then return "none" end
  elseif a == "node" then
    us.sel = (us.sel ~= tags.key) and tags.key or nil
  elseif a == "chart_settings" then
    us.selection_actions = nil
    us.settings_open = not us.settings_open or nil
  elseif a == "sidebar_toggle" then
    us.sidebar_folded = not us.sidebar_folded or nil
  elseif a == "selection_actions" then
    us.settings_open = nil
    us.selection_actions = us.selection_actions ~= us.sel and us.sel or nil
  elseif a == "inputs_more" then us.input_depth = math.min(View.MAX_INPUT_DEPTH, (us.input_depth or 1) + 1)
  elseif a == "inputs_less" then us.input_depth = math.max(1, (us.input_depth or 1) - 1)
  elseif a == "deselect" then us.sel = nil
  elseif a == "zoom_in" or a == "zoom_out" then
    SK.step_zoom(us, a == "zoom_in" and 1 or -1)
  elseif a == "zoom_fit" then
    if us.view == "focus" or us.neighborhood then
      us.zoom, us.layout_snapshot = 1, nil
    else
      us.chart_fit = true
    end
    us.center_pending, us.fit_pending = true, true
  elseif a == "reflow" then us.reflow = (us.reflow or 0) + 1; us.auto_rank = {}
  elseif a == "overview_reset" then us.overview_open = {}; us.sel = nil
  elseif a == "reset_layout" then
    us.pos, us.gpos, us.lpos, us.hidden, us.collapsed = {}, {}, {}, {}, {}
    us.layout_snapshot, us.auto_rank, us.overview_open = nil, {}, {}
  elseif a == "up" or a == "down" then move(player, us, a == "up" and -1 or 1, e.shift)
  elseif a == "hide" then
    if us.sel then us.hidden[base_key(us.sel)] = true; us.sel = nil end
  elseif a == "unhide_all" then us.hidden = {}
  elseif a == "collapse" then us.collapsed[tags.gid] = true; us.sel = Loc.join("group/", tags.gid)
  elseif a == "expand" then
    if us.view == "overview" and string.sub(tags.gid, 1, 1) == "@" then
      us.overview_open = us.overview_open or {}; us.overview_open[string.sub(tags.gid, 2)] = true
    else us.collapsed[tags.gid] = nil end
    us.sel = nil
  elseif a == "ungroup" then if us.sel then Gr.unassign(pi, base_key(us.sel)) end
  elseif a == "new_group" then
    local tf = e.element.parent.ssk_newgroup
    local name = tf and tf.text or ""
    if us.sel and name ~= "" then
      local cur = Gr.info(pi, Gr.of(pi, base_key(us.sel)))
      local id = Gr.create(pi, name, cur.super)
      Gr.assign(pi, base_key(us.sel), id)
    else
      player.print(Loc("sankey-type-a-group-name-first"))
      return "redraw"
    end
  else
    return nil
  end
  return "rebuild"
end

function SK.on_selection(e, us)
  local tags = e.element.tags
  local a = tags and tags.ssk_sk
  if not a then return nil end
  SK.defaults(us)
  local i = e.element.selected_index
  if a == "view" then
    us.view = i == 1 and "overview" or "detail"
    us.sel, us.tier_lo, us.tier_hi = nil, nil, nil
  elseif a == "f_history" then
    if not SK.step_history(us, tags.steps and tags.steps[i - 1]) then return "none" end
  elseif a == "layout" then us.layout = (i == 2) and "lanes" or "clean"
  elseif a == "f_steps" then us.focus_steps = i
  elseif a == "f_heights" then us.heights = (i == 2) and "sqrt" or "linear"
  elseif a == "balance_colors" then us.color_mode = i==2 and "source" or "destination"
  elseif a == "f_lines" then us.lines = (i == 2) and "metro" or "curves"
  elseif a == "preset" then us.preset = us.preset_ids and us.preset_ids[i] or "all"; us.tier_lo, us.tier_hi = nil, nil
  elseif a == "tier_mode" then
    us.tier_mode = (i == 2) and "depth" or "tech"
    us.tier_lo, us.tier_hi = nil, nil
  elseif a == "tier_lo" then
    local v = us.tier_vals or {}
    us.tier_lo = (i > 1) and v[i] or nil
  elseif a == "tier_hi" then
    local v = us.tier_vals or {}
    us.tier_hi = (i < #v) and v[i] or nil
  elseif a == "move_group" then
    local id = us.group_ids and us.group_ids[i]
    if id and us.sel then Gr.assign(e.player_index, base_key(us.sel), id) end
  else
    return nil
  end
  return "rebuild"
end

function SK.on_checked(e, us)
  local tags = e.element.tags
  if not tags then return nil end
  if tags.ssk_sk == "live" then
    us.live = e.element.state
    return "none"
  elseif tags.ssk_sk == "split_raw" then
    us.split_raw = e.element.state
    return "rebuild"
  elseif tags.ssk_sk == "show_labels" then
    us.show_labels = e.element.state
    return "rebuild"
  end
  return nil
end

-- focus item pickers
function SK.on_elem_changed(e, us)
  local tags = e.element.tags
  local a = tags and tags.ssk_sk
  if a ~= "f_item" and a ~= "f_fluid" then return nil end
  local v = e.element.elem_value
  if type(v) == "table" then v = v.name end
  if not v then return "none" end
  local k = Loc.join(((a == "f_item") and "item/" or "fluid/"), v)
  SK.select_focus(us, k)
  return "rebuild"
end

-- state for the focus tab (kept inside the player's UI state)
function SK.focus_state(us)
  local fx = us.fx
  if not fx then
    fx = { view = "focus", focus_steps = 2, heights = "sqrt", lines = "curves", renderer = us.renderer }
    us.fx = fx
  end
  fx.period, fx.sidx = us.period, us.sidx
  fx.canvas_w, fx.canvas_h = us.canvas_w, us.canvas_h
  if fx.show_labels == nil then fx.show_labels = true end
  MaterialPicker.sanitize_state(fx)
  return fx
end

function SK.balance_state(us)
  if not us.bal_fx then us.bal_fx = { view = "focus", neighborhood = true, focus_steps = 1,
    heights = "sqrt", lines = "curves", renderer = us.renderer, live = true } end
  local fx = us.bal_fx
  fx.period, fx.sidx = us.period, us.sidx
  if fx.show_labels == nil then fx.show_labels = true end
  MaterialPicker.sanitize_state(fx, us.bal_cell_capacity or us.bal_cell_entries)
  return fx
end

function SK.electricity_state(us, cell_power)
  local field = cell_power and "bal_cell_power_fx" or "bal_elec_fx"
  if not us[field] then
    us[field] = { view = "detail", heights = "sqrt", lines = "curves", renderer = us.renderer,
      live = true, show_labels = true, is_cell_chart = true, is_electricity_chart = true }
  end
  local fx = us[field]
  fx.period, fx.sidx = us.period, us.sidx
  return fx
end

function SK.clear_hover(index)
  if storage.sk_hover then storage.sk_hover[index]=nil end
end

-- A chart kept off screen gets no leave event, so end its hover highlight here.
function SK.end_hover(index)
  local element = storage.sk_hover and storage.sk_hover[index]
  if element and element.valid then SK.on_hover({element=element, player_index=index}, false) end
  SK.clear_hover(index)
end

function SK.on_hover(e, entering)
  local tags = e.element.valid and e.element.tags
  if not tags or (tags.ssk_sk ~= "node" and tags.ssk_sk ~= "ribbon" and tags.ssk_sk ~= "inspector_folded") then return false end
  if SK.draw_blocks_input(e.player_index) then return true end
  -- Hover events are player/tick events. The saved element reference must also
  -- survive a script reload, since it controls deterministic GUI rebuilds.
  storage.sk_hover=storage.sk_hover or {}
  if entering then storage.sk_hover[e.player_index]=e.element
  elseif storage.sk_hover[e.player_index]==e.element then SK.clear_hover(e.player_index) end
  if tags.ssk_sk == "ribbon" and not tags.mining_node then return true end
  local st = rstate(e.player_index, tags.cells and "cells" or tags.electricity and "electricity" or tags.fx and "focus" or nil)
  local key = entering and (tags.mining_node or tags.key) or st.selected
  highlight(st, key, entering and (tags.mining_node or tags.mining_target_hover))
  return true
end

return SK
