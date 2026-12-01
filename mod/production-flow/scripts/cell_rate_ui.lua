local Flow = require("scripts.cell_flow")
local Layout = require("scripts.transfer_history_layout")
local Loc = require("scripts.locale")
local MachineRate = require("scripts.cell_rate_machine")
local compact = require("scripts.compact_number")

local UI = {}

local function material(key)
  local kind, name = key:match("^([^/]+)/(.+)$")
  local proto = prototypes[kind] and prototypes[kind][name]
  return proto and Loc.join("[img=", key, "] ", proto.localised_name) or key
end

local function number(value)
  return compact(value, 5, 0.00001)
end

local function label(parent, caption, width, style, name, tags)
  local element = parent.add { type = "label", caption = caption, style = style, name = name, tags = tags }
  element.style.maximal_width, element.style.single_line = width, false
  return element
end

local function grid(parent, name, columns, spacing)
  local element = parent.add { type = "table", name = name, column_count = columns }
  element.style.horizontal_spacing, element.style.vertical_spacing = spacing, 4
  return element
end

function UI.refresh_measured(panel, record, period)
  local scroll = panel.ssk_rate_scroll
  local rows = scroll and scroll.ssk_rate_body.ssk_rate_boundary
  if not record or not rows then return end
  local net = Flow.boundary_rates(record, "measured", period, panel.tags.ports)
  for _, element in ipairs(rows.children) do
    local tags = element.tags
    if tags.ssk_rate_measured then
      local value = net and net[tags.key]
      local sign = tags.side == "outputs" and 1 or -1
      element.caption = number(net and value ~= false and math.max(0, sign * (value or 0)) or nil)
    end
  end
end

local function raw_materials(parent, rows, width)
  local column = parent.add { type = "flow", direction = "vertical" }
  for _, row in ipairs(rows) do
    label(column, Loc.join(material(row.key), " · ", Loc("rate-per-second", number(row.raw))), width)
  end
end

function UI.render(panel, record, period, width, only_auto)
  local result = record and MachineRate.calculate(record)
  local signature = result and MachineRate.signature(record, result) or false
  if only_auto and panel.tags.record_id == (record and record.id or false) and panel.tags.model_sig == signature then
    UI.refresh_measured(panel, record, period)
    return
  end
  panel.clear()
  panel.tags = { record_id = record and record.id or false, model_sig = signature }
  local bar = Layout.strip(panel, "ssk_rate_header")
  label(bar, Loc("cells-rate-cell-heading"), width - 54, "subheader_caption_label")
  bar.add { type = "empty-widget" }.style.horizontally_stretchable = true
  bar.add { type = "sprite-button", style = "tool_button", sprite = "utility/refresh",
    tooltip = Loc("ui-refresh"), enabled = record ~= nil, tags = { ssk_rate = "refresh" } }
  local scroll = panel.add { type = "scroll-pane", name = "ssk_rate_scroll", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
  scroll.style.horizontally_stretchable, scroll.style.vertically_stretchable = true, true
  scroll.style.padding = 8
  local body = scroll.add { type = "flow", name = "ssk_rate_body", direction = "vertical" }
  body.style.horizontally_stretchable, body.style.vertical_spacing = true, 8
  width = width - 16 - Layout.SCROLL_GUTTER
  local spacing = width < 480 and 4 or 12
  label(body, Loc("cells-rate-machine-note"), width, "grey_label")
  if not record then
    label(body, Loc("cells-rate-select-cell"), width)
    return
  end

  if #result.recipes == 0 then label(body, Loc("cells-flow-empty"), width) end
  local warning = Flow.capacity_warning(result)
  if warning then label(body, warning, width, "red_label") end
  if #result.unresolved_burners > 0 then
    label(body, Loc("cells-rate-fuel-unknown"), width, "red_label")
    for _, burner in ipairs(result.unresolved_burners) do
      local recipe = prototypes.recipe[burner.recipe]
      local reason = burner.reason == "ambiguous" and Loc("cells-rate-fuel-ambiguous")
        or burner.reason == "no_fuel" and Loc("cells-rate-fuel-missing") or Loc("cells-rate-fuel-invalid")
      local choices = {}
      for _, key in ipairs(burner.candidates) do choices[#choices + 1] = material(key) end
      label(body, Loc.join(tostring(burner.count), " × [entity=", burner.machine, "] ",
        recipe and recipe.localised_name or burner.recipe, " · ", reason,
        #choices > 0 and Loc.join(" · ", Loc.join_list(choices, ", ")) or ""), width)
    end
  end
  if #result.rows > 0 then
    local ports = { inputs = {}, outputs = {} }
    label(body, Loc("cells-rate-boundary"), width, "heading_2_label")
    local rows = grid(body, "ssk_rate_boundary", 5, spacing)
    local available = width - 4 * spacing
    local numeric = math.min(132, math.floor(available / 5.5))
    local material_width = available - 4 * numeric
    label(rows, Loc("cells-rate-material"), material_width, "semibold_label")
    for i, column in ipairs({
      { Loc("cells-rate-full-speed") },
      { Loc("cells-rate-balanced") },
      { Loc("cells-rate-gap"), Loc("cells-rate-gap-tip") },
      { Loc("cells-interval-measured"), Loc("cells-rate-measured-tip") },
    }) do
      rows.style.column_alignments[i + 1] = "right"
      local heading = label(rows, Loc.join(column[1], " (/s)"), numeric, "semibold_label")
      if column[2] then heading.tooltip = column[2] end
    end
    for i, row in ipairs(result.rows) do
      ports[row.side][row.key] = true
      local output = row.side == "outputs"
      label(rows, Loc.join(Loc(output and "cells-rate-out" or "cells-rate-in"), " · ", material(row.key)),
        material_width, nil, nil, { side = row.side, key = row.key })
      label(rows, number(math.max(0, output and row.raw_net or -row.raw_net)), numeric)
      local tip = warning or (result.unresolved_materials[row.key] and Loc("cells-rate-fuel-unknown") or nil)
      label(rows, number(row.balanced), numeric).tooltip = tip
      label(rows, number(row.gap), numeric).tooltip = tip
      label(rows, "—", numeric, nil, "measured_" .. i,
        { ssk_rate_measured = true, side = row.side, key = row.key })
    end
    panel.tags = { record_id = record.id, model_sig = signature, ports = ports }
    UI.refresh_measured(panel, record, period)
  else
    label(body, Loc("cells-rate-no-net"), width)
  end

  if #result.bottlenecks > 0 then
    label(body, Loc("cells-rate-limiting"), width, "heading_2_label")
    for _, limit in ipairs(result.bottlenecks) do
      label(body, Loc(limit.surplus and "cells-rate-surplus" or limit.missing and "cells-rate-missing" or "cells-rate-internal", material(limit.key)), width)
    end
  end
  if #result.recipes > 0 then
    label(body, Loc("cells-rate-raw-machines"), width, "heading_2_label")
    local show_utilisation = #result.unresolved_burners > 0 and not warning
    for _, group in ipairs(result.recipes) do
      if group.balanced_cps and group.balanced_cps / group.max_cps < 1 - 1e-7 then show_utilisation = true; break end
    end
    local columns = show_utilisation and 4 or 3
    local recipes = grid(body, "ssk_rate_recipes", columns, spacing)
    local available = width - (columns - 1) * spacing
    local utilisation = show_utilisation and math.min(92, math.floor(available / 4)) or 0
    local column = math.floor((available - utilisation) / 3)
    label(recipes, Loc("cells-rate-machine-recipe"), column, "semibold_label")
    label(recipes, Loc.join(Loc("cells-rate-raw-inputs"), " (/s)"), column, "semibold_label")
    label(recipes, Loc.join(Loc("cells-rate-raw-outputs"), " (/s)"), column, "semibold_label")
    if show_utilisation then label(recipes, Loc("cells-rate-utilisation"), utilisation, "semibold_label") end
    for _, group in ipairs(result.recipes) do
      local recipe = prototypes.recipe[group.recipe]
      label(recipes, Loc.join(tostring(group.count), " × [entity=", group.machine, "] ",
        recipe and recipe.localised_name or group.recipe), column)
      raw_materials(recipes, group.inputs, column)
      raw_materials(recipes, group.outputs, column)
      local usage = group.balanced_cps and group.balanced_cps / group.max_cps
      if show_utilisation then
        label(recipes, not usage and "—" or usage < 1 - 1e-7 and Flow.percent(usage) or "", utilisation)
      end
    end
  end
end

return UI
