local ForceScope = require("scripts.force_scope")
local ElectricityBalance = require("scripts.electricity_balance")
local Fusion = require("scripts.fusion_power")
local Selection = require("shared.cell_selection")
local Loc = require("scripts.locale")
local Layout = require("scripts.transfer_history_layout")

local Electricity = {}
local TICKS_PER_SECOND = 60
local FLUID_READ_LIMIT = 1024
local PREFIXES = { "", "k", "m", "g", "t", "p", "e" }
local CARD_GAP, CARD_PADDING = 8, 8
local OVERFLOW_SLACK, CARD_SCROLLBAR_WIDTH = 8, 12
local LABEL_LINE_HEIGHT, SECTION_GAP, SECTION_DIVIDER_HEIGHT, TABLE_CELL_PADDING = 20, 4, 8, 2
local EQUIPMENT_WIDTHS = { [2] = 72, [3] = 124 }

local function finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function quantity(value, unit, precise)
  if not finite(value) then return "—" end
  local prefix = 1
  while math.abs(value) >= (precise and 1000 or 999.5) and prefix < #PREFIXES do
    value, prefix = value / 1000, prefix + 1
  end
  local symbol = PREFIXES[prefix]
  return string.format(precise and "%.7g %s%s" or "%.3g %s%s",
    value, prefix > 2 and symbol:upper() or symbol, unit:upper())
end

function Electricity.watts(value, precise) return quantity(value, "w", precise) end
function Electricity.joules(value) return quantity(value, "j") end

function Electricity.add_consumer(metrics, entity)
  local prototype = entity.prototype
  local source = prototype and prototype.electric_energy_source_prototype
  if not source then return end
  metrics.consumer_count = metrics.consumer_count + 1
  local usage = prototype.get_max_energy_usage and prototype.get_max_energy_usage(entity.quality)
  if not finite(usage) then metrics.partial = true; return 0 end
  local drain = entity.electric_drain or source.drain or 0
  local consumption = math.max(0.2, 1 + (entity.consumption_bonus or 0))
  local active_w, drain_w = usage * consumption * TICKS_PER_SECOND, drain * TICKS_PER_SECOND
  local watts = active_w + drain_w
  if not finite(watts) then metrics.partial = true; return 0 end
  metrics.draw_w = metrics.draw_w + watts
  return watts, active_w, drain_w
end

local function rated_generation(entity)
  local prototype = entity.prototype
  local production = prototype and prototype.get_max_energy_production and prototype.get_max_energy_production(entity.quality)
  if finite(production) then return production * TICKS_PER_SECOND end
end

local function add_generator(metrics, entity, kind, measured_w)
  metrics.generator_count = metrics.generator_count + 1
  local watts = rated_generation(entity)
  if not watts then metrics.partial, watts = true, 0 end
  metrics.capacity_w = metrics.capacity_w + watts
  -- The runtime exposes this reading for Generator only, including an actual zero.
  local generated = kind == "generator" and entity.energy_generated_last_tick
  if finite(generated) then
    metrics.generated_w = (metrics.generated_w or 0) + generated * TICKS_PER_SECOND
  elseif measured_w ~= nil then
    metrics.generated_w = (metrics.generated_w or 0) + measured_w
  else
    metrics.unmeasured_generators = metrics.unmeasured_generators + 1
    metrics.partial = true
  end
  return watts
end

local function add_accumulator(metrics, entity)
  local energy, capacity = entity.energy, entity.electric_buffer_size
  if finite(energy) then metrics.stored_j = metrics.stored_j + energy else metrics.partial = true end
  if finite(capacity) then metrics.storage_capacity_j = metrics.storage_capacity_j + capacity else metrics.partial = true end
end

function Electricity.contains_steam(tank)
  if not tank.get_fluid then return false end
  for index = 1, math.min(tank.fluids_count or 0, FLUID_READ_LIMIT) do
    local fluid = tank.get_fluid(index)
    if fluid and fluid.name == "steam" and fluid.amount > 0 then return true end
  end
  return false
end

local function add_tank(metrics, reserve, entity, steam)
  local count = entity.fluids_count
  if not finite(count) or not entity.get_fluid then metrics.partial = true; return end
  local limit = math.min(count, FLUID_READ_LIMIT - reserve.fluid_reads)
  if limit < count then metrics.partial = true end
  reserve.fluid_reads = reserve.fluid_reads + limit
  for index = 1, limit do
    local fluid = entity.get_fluid(index)
    if fluid and fluid.name == "steam" then
      if steam and finite(fluid.amount) and finite(fluid.temperature) then
        metrics.steam_j = metrics.steam_j + fluid.amount * steam.heat_capacity
          * math.max(0, fluid.temperature - steam.default_temperature)
        if fluid.amount > 0 then
          reserve.steam_amount = reserve.steam_amount + fluid.amount
          reserve.steam_min = math.min(reserve.steam_min or fluid.temperature, fluid.temperature)
          reserve.steam_max = math.max(reserve.steam_max or fluid.temperature, fluid.temperature)
        end
      else
        metrics.partial = true
      end
    end
  end
end

local function heat_prototype(entity, name, kind, cache)
  if name and cache[name] ~= nil then return cache[name] end
  local prototype = entity.prototype
  local buffer
  if prototype then
    if kind == "boiler" then buffer = prototype.heat_energy_source_prototype
    else buffer = prototype.heat_buffer_prototype end
  end
  local reading = false
  if buffer or kind ~= "boiler" then
    reading = { specific_heat = buffer and buffer.specific_heat,
      threshold = kind == "boiler" and buffer.min_working_temperature }
  end
  if name then cache[name] = reading end
  return reading
end

local function add_heat_buffer(metrics, reserve, entity, reading)
  reserve.heat_count = reserve.heat_count + 1
  if finite(reading.specific_heat) then
    local threshold = reading.threshold
    if finite(threshold) then reserve.heat_threshold = math.min(reserve.heat_threshold or threshold, threshold) end
    local index = #reserve.heat_entities + 1
    reserve.heat_entities[index] = entity
    reserve.specific_heats[index] = reading.specific_heat
  else
    metrics.partial = true
  end
end

local function sum_heat(metrics, reserve, entity_prototypes)
  if #reserve.heat_entities == 0 then return end
  local threshold = reserve.heat_threshold
  if not threshold then
    local exchanger = entity_prototypes and entity_prototypes["heat-exchanger"]
    local source = exchanger and exchanger.heat_energy_source_prototype
    threshold = source and source.min_working_temperature
  end
  if not finite(threshold) then metrics.partial = true; return end
  reserve.heat_threshold = threshold
  for index, entity in ipairs(reserve.heat_entities) do
    local temperature = entity.temperature
    if finite(temperature) then
      metrics.heat_j = metrics.heat_j + math.max(0, temperature - threshold) * reserve.specific_heats[index]
    else
      metrics.partial = true
    end
  end
end

local function eligible(entity, surface_index, force)
  return entity and entity.valid and (not force or entity.force == force)
    and (entity.surface_index or (entity.surface and entity.surface.index)) == surface_index
end

local function sorted_units(members, power_members)
  local units = {}
  for unit in pairs(members) do units[#units + 1] = unit end
  for unit in pairs(power_members) do
    if members[unit] == nil then units[#units + 1] = unit end
  end
  table.sort(units)
  return units
end

local function count_member(counts, entity, watts)
  local name = entity.name
  if not name then return end
  local row = counts[name]
  if not row then
    row = { name = name, count = 0, watts = 0, caption = entity.prototype and entity.prototype.localised_name or name }
    counts[name] = row
  end
  row.count, row.watts = row.count + 1, row.watts + (watts or 0)
end

local function summarize(record, include_reserves, breakdown, internal_only)
  local metrics = { generator_count = 0, unmeasured_generators = 0, consumer_count = 0, capacity_w = 0, draw_w = 0,
    internal_generator_count = 0, internal_capacity_w = 0,
    stored_j = 0, storage_capacity_j = 0, steam_j = 0, heat_j = 0, partial = false }
  local reserve = { accumulators = 0, tanks = 0, heat_count = 0, fluid_reads = 0, steam_amount = 0,
    heat_entities = {}, specific_heats = {} }
  if not record or not record.surface_index then return metrics, reserve end
  local force, surface_index = ForceScope.force(), record.surface_index
  local members, power_members = record.members or {}, record.power_members or {}
  local fluids = include_reserves and prototypes and prototypes.fluid
  local steam = fluids and fluids.steam
  if steam and not (finite(steam.heat_capacity) and finite(steam.default_temperature)) then steam = nil end
  local heat_prototypes = include_reserves and {}
  local fusion = {}
  for unit, entity in pairs(power_members) do
    if eligible(entity, surface_index, force) and entity.type == "fusion-generator"
      and not (internal_only and internal_only[unit]) then fusion[unit] = entity end
  end
  local measured_fusion = next(fusion) and Fusion.measure(fusion) or fusion

  for _, unit in ipairs(sorted_units(members, power_members)) do
    local machine, power = members[unit], power_members[unit]
    if eligible(machine, surface_index, force) then
      local watts = Electricity.add_consumer(metrics, machine)
      if breakdown and watts then count_member(breakdown.consumers, machine, watts) end
    end
    if eligible(power, surface_index, force) then
      local kind = power.type
      if Selection.generators[kind] then
        if internal_only and internal_only[unit] then
          metrics.internal_generator_count = metrics.internal_generator_count + 1
          metrics.internal_capacity_w = metrics.internal_capacity_w + (rated_generation(power) or 0)
        else
          local watts = add_generator(metrics, power, kind, measured_fusion[unit])
          if breakdown then count_member(breakdown.generators, power, watts) end
        end
      elseif kind == "fusion-reactor" then
          local watts = Electricity.add_consumer(metrics, power)
        if breakdown then
          if watts then count_member(breakdown.consumers, power, watts)
          else count_member(breakdown.heat, power) end
        end
      elseif kind == "accumulator" then
        reserve.accumulators = reserve.accumulators + 1
        add_accumulator(metrics, power)
      elseif include_reserves and kind == "storage-tank" then
        reserve.tanks = reserve.tanks + 1
        add_tank(metrics, reserve, power, steam)
      elseif include_reserves and (Selection.heat_buffers[kind] or kind == "boiler") then
        local name = power.name
        local reading = heat_prototype(power, name, kind, heat_prototypes)
        if reading then
          add_heat_buffer(metrics, reserve, power, reading)
          if breakdown then count_member(breakdown.heat, power) end
        end
      end
    end
  end
  if include_reserves then sum_heat(metrics, reserve, prototypes and prototypes.entity) end
  return metrics, reserve
end

function Electricity.cell(record)
  local internal_only
  if record and next(record.power_members or {}) then
    local _
    _, internal_only = ElectricityBalance.cell_connections(record)
  end
  return (summarize(record, true, nil, internal_only))
end

function Electricity.consumer_draw(record)
  local metrics = { consumer_count = 0, draw_w = 0 }
  local force = ForceScope.force()
  for _, unit in ipairs(sorted_units(record.members, {})) do
    local machine = record.members[unit]
    if eligible(machine, record.surface_index, force) then Electricity.add_consumer(metrics, machine) end
  end
  return metrics
end

-- List rows need power and charge only. Leave the thermal readings to the selected detail.
function Electricity.summary(record)
  local internal_only
  if record and next(record.power_members or {}) then
    local _
    _, internal_only = ElectricityBalance.cell_connections(record)
  end
  return (summarize(record, false, nil, internal_only))
end

local function card(parent, name, title)
  local frame = parent.add { type = "frame", name = name, style = "inside_deep_frame", direction = "vertical" }
  frame.style.padding = 0
  local bar = frame.add { type = "frame", name = "ssk_power_card_header", style = "shallow_frame", direction = "horizontal" }
  bar.style.height, bar.style.padding = Layout.STRIP_HEIGHT, { 0, 12 }
  bar.style.horizontally_stretchable, bar.style.vertical_align = true, "center"
  bar.add { type = "label", name = "ssk_power_card_title", caption = title, style = "subheader_caption_label" }
  local scroll = frame.add { type = "scroll-pane", name = "ssk_power_card_scroll", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "dont-show-but-allow-scrolling" }
  scroll.style.padding, scroll.style.horizontally_stretchable = 0, true
  local content = scroll.add { type = "flow", name = "ssk_power_card_content", direction = "vertical" }
  content.style.horizontally_stretchable, content.style.vertical_spacing = true, CARD_GAP
  content.style.padding = { CARD_PADDING, 12 }
  return content
end

local function row_table(parent, name, columns, style)
  local grid = parent.add { type = "table", name = name, style = style, column_count = columns }
  grid.style.horizontally_stretchable = true
  grid.style.horizontal_spacing, grid.style.vertical_spacing = 8, 0
  grid.style.top_cell_padding, grid.style.bottom_cell_padding = TABLE_CELL_PADDING, TABLE_CELL_PADDING
  local alignments = grid.style.column_alignments
  for column = 2, columns do alignments[column] = "right" end
  return grid
end

-- Retain rows across live refreshes so the scroll position and hovered actions stay put.
local function fill_rows(grid, rows, widths)
  local columns, children, index, height = grid.column_count, grid.children, 0, 0
  for _, row in ipairs(rows) do
    local label_height = row.multiline and 2 * LABEL_LINE_HEIGHT or LABEL_LINE_HEIGHT
    height = height + math.max(label_height, row.action and 24 or 0) + 2 * TABLE_CELL_PADDING
    for column = 1, columns do
      index = index + 1
      local cell = children[index]
      local action = column == columns and row.action
      local kind = action and "sprite-button" or "label"
      local insert_at
      if cell and cell.type ~= kind then
        cell.destroy()
        cell, insert_at = nil, index
      end
      if action then
        if not cell then
          cell = grid.add { type = kind, index = insert_at, style = "tool_button", sprite = "utility/go_to_arrow",
            tooltip = Loc("elec-power-open-grid") }
          cell.style.width, cell.style.height = 24, 24
        end
        cell.tags = action
      else
        local style = column == 1 and "label" or row.value_style or "bold_label"
        cell = cell or grid.add { type = kind, index = insert_at, style = style }
        if cell.style.name ~= style then cell.style = style end
        cell.style.horizontally_stretchable = column == 1
        cell.style.horizontally_squashable = column == 1 or row.multiline == true
        cell.style.single_line = column > 1 and not row.multiline
        cell.style.horizontal_align = column == 1 and "left" or "right"
        if widths and widths[column] then cell.style.width = widths[column] end
        cell.caption, cell.tooltip = row[column], row.tooltip
      end
    end
  end
  grid.visible = #rows > 0
  for i = #children, index + 1, -1 do children[i].destroy() end
  return height
end

local function section(parent, name, title, columns, headings)
  local divider = parent.add { type = "line", name = name .. "_divider", direction = "horizontal" }
  divider.style.height, divider.style.horizontally_stretchable = SECTION_DIVIDER_HEIGHT, true
  local box = parent.add { type = "flow", name = name, direction = "vertical" }
  box.style.horizontally_stretchable, box.style.vertical_spacing = true, SECTION_GAP
  box.add { type = "label", caption = title, style = "caption_label" }
  if headings then
    local header = row_table(box, "ssk_power_columns", columns, "ssk_balance_grid")
    for column, caption in ipairs(headings) do
      local label = header.add { type = "label", style = "semibold_label", caption = caption }
      label.style.single_line = false
      label.style.horizontally_stretchable = column == 1
      if column > 1 then
        label.style.width, label.style.horizontal_align = EQUIPMENT_WIDTHS[column], "right"
      end
    end
    box.add { type = "line", name = "ssk_power_columns_divider", direction = "horizontal" }
  end
  row_table(box, "ssk_power_rows", columns, "ssk_striped_rows")
  return box
end

local function equipment_rows(counts, show_watts)
  local equipment, rows = {}, {}
  for _, row in pairs(counts) do equipment[#equipment + 1] = row end
  table.sort(equipment, function(a, b)
    if a.watts ~= b.watts then return a.watts > b.watts end
    return a.name < b.name
  end)
  for i, row in ipairs(equipment) do
    rows[i] = { Loc.join("[entity=", row.name, "] ", row.caption), tostring(row.count),
      show_watts and Electricity.watts(row.watts) or nil }
  end
  return rows
end

local function progress(parent, name)
  local bar = parent.add { type = "progressbar", name = name, style = "progressbar" }
  bar.style.horizontally_stretchable = true
end

local function update_progress(bar, fraction)
  bar.visible = fraction ~= nil
  if fraction then
    fraction = math.max(0, math.min(1, fraction))
    bar.value = fraction
    bar.tooltip = string.format("%.0f%%", 100 * fraction)
  end
end

local function note(parent, name, caption)
  local label = parent.add { type = "label", name = name, style = "grey_label", caption = caption }
  label.style.single_line, label.style.horizontally_squashable = false, true
end

local function build_cards(parent)
  local cards = parent.add { type = "flow", name = "ssk_power_cards", index = 1,
    direction = "vertical" }
  cards.style.vertical_spacing = CARD_GAP
  local generation = card(cards, "ssk_power_generation")
  row_table(generation, "ssk_power_summary", 2, "ssk_striped_rows")
  progress(generation, "ssk_power_generation_load")
  section(generation, "ssk_power_grids", Loc("elec-power-connected-grids"), 3)
  section(generation, "ssk_power_generators", Loc("elec-power-generators"), 3,
    { Loc("elec-power-equipment"), Loc("elec-power-count"), Loc("elec-power-rated") })
  section(generation, "ssk_power_consumers", Loc("elec-power-consumers"), 3,
    { Loc("elec-power-equipment"), Loc("elec-power-count"), Loc("elec-power-full-speed") })
  note(generation, "ssk_power_empty", Loc("elec-power-storage-empty"))
  note(generation, "ssk_power_partial", Loc("elec-metric-partial"))
  local energy = card(cards, "ssk_power_storage", Loc("elec-metric-storage"))
  row_table(energy, "ssk_power_accumulators", 2, "ssk_striped_rows")
  progress(energy, "ssk_power_charge")
  row_table(energy, "ssk_power_thermal_reserve", 2, "ssk_striped_rows")
  section(energy, "ssk_power_thermal", Loc("elec-power-thermal-equipment"), 2,
    { Loc("elec-power-equipment"), Loc("elec-power-count") })
  note(energy, "ssk_power_partial", Loc("elec-metric-partial"))
  return cards
end

-- Factorio exposes style constraints, so estimate the content height from the visible rows and decorations.
local function card_height(...)
  local height = Layout.STRIP_HEIGHT + 2 * CARD_PADDING
  local gap = 0
  for i = 1, select("#", ...) do
    local section_height = select(i, ...)
    if section_height > 0 then
      height = height + gap + section_height
      gap = CARD_GAP
    end
  end
  return height
end

local function size_card(card, width, min_height, max_height, stretch, scrolls)
  local style, scroll = card.style, card.ssk_power_card_scroll
  style.width = width
  style.minimal_height, style.maximal_height = min_height, max_height
  style.vertically_stretchable, style.vertically_squashable = stretch, stretch
  local flex_content = stretch or min_height > 0
  scroll.style.vertically_stretchable, scroll.style.vertically_squashable = flex_content, flex_content
  scroll.style.minimal_height = 0
  local policy = scrolls and "auto" or "dont-show-but-allow-scrolling"
  if scroll.vertical_scroll_policy ~= policy then scroll.vertical_scroll_policy = policy end
  scroll.ssk_power_card_content.style.width = width - (scrolls and CARD_SCROLLBAR_WIDTH or 0)
end

local function size_wide_cards(generation, storage, width, height, generation_height, storage_height)
  local available = height - CARD_GAP
  local half = math.floor(available / 2)
  if generation.visible ~= storage.visible then
    local visible = generation.visible and generation or storage
    local hidden = generation.visible and storage or generation
    size_card(visible, width, height, height, false, generation_height + storage_height + OVERFLOW_SLACK > height)
    size_card(hidden, width, 0, 0, false, false)
  elseif generation_height + storage_height + OVERFLOW_SLACK <= available then
    size_card(generation, width, 0, 0, false, false)
    size_card(storage, width, 0, 0, true, false)
  elseif storage_height + OVERFLOW_SLACK <= half then
    size_card(generation, width, 0, 0, true, true)
    size_card(storage, width, 0, half, false, false)
  elseif generation_height + OVERFLOW_SLACK <= half then
    size_card(generation, width, 0, half, false, false)
    size_card(storage, width, 0, 0, true, true)
  else
    size_card(generation, width, half, half, false, true)
    size_card(storage, width, available - half, available - half, false, true)
  end
end

function Electricity.render_cell(parent, record, width, grids, column_height, stacked_height, internal_only)
  local breakdown = { generators = {}, consumers = {}, heat = {} }
  local metrics, reserve = summarize(record, true, breakdown, internal_only)
  local has_thermal_equipment = next(breakdown.heat) ~= nil
  local has_storage = reserve.accumulators + reserve.tanks + reserve.heat_count > 0 or has_thermal_equipment
  local has_generators, has_consumers = metrics.generator_count > 0, metrics.consumer_count > 0
  local has_power = has_generators or has_consumers or #grids > 0 or metrics.internal_generator_count > 0
  local cards = parent.ssk_power_cards or build_cards(parent)
  local generation_card, storage_card = cards.ssk_power_generation, cards.ssk_power_storage
  local title
  if has_generators then
    title = Loc(has_consumers and "elec-metric-power" or "elec-chart-generation")
  elseif has_consumers then
    title = Loc("elec-power-demand")
  else
    title = Loc("elec-cell-power-tab")
  end
  generation_card.ssk_power_card_header.ssk_power_card_title.caption = title
  generation_card.visible, storage_card.visible = has_power or not has_storage, has_storage
  local generation = generation_card.ssk_power_card_scroll.ssk_power_card_content
  local energy = storage_card.ssk_power_card_scroll.ssk_power_card_content
  generation.ssk_power_empty.visible = not has_power and not has_storage
  generation.ssk_power_partial.visible = metrics.partial
  energy.ssk_power_partial.visible = not generation_card.visible and metrics.partial

  local unavailable = Loc("elec-bal-unavailable")
  local summary = {}
  if has_generators then
    summary[1] = { Loc("elec-metric-capacity"), Electricity.watts(metrics.capacity_w), tooltip = Loc("elec-metric-capacity-tip") }
    summary[2] = { Loc("elec-metric-generated"), metrics.generated_w and Electricity.watts(metrics.generated_w) or unavailable,
      tooltip = Loc("elec-metric-generated-tip"), value_style = metrics.generated_w == nil and "grey_label" or nil }
  end
  if has_consumers then
    summary[#summary + 1] = { Loc("elec-metric-draw"), Electricity.watts(metrics.draw_w), tooltip = Loc("elec-metric-draw-tip") }
  end
  if metrics.internal_generator_count > 0 then
    summary[#summary + 1] = { Loc("elec-power-internal-generation"),
      Electricity.watts(metrics.internal_capacity_w), value_style = "grey_label",
      tooltip = Loc("elec-power-internal-generation-tip", metrics.internal_generator_count) }
  end
  local load
  if metrics.capacity_w > 0 and metrics.generated_w ~= nil and metrics.unmeasured_generators == 0 then
    load = math.max(0, math.min(1, metrics.generated_w / metrics.capacity_w))
    summary[#summary + 1] = { Loc("elec-power-output-load"), string.format("%.0f%%", 100 * load) }
  end
  local summary_height = fill_rows(generation.ssk_power_summary, summary)
  update_progress(generation.ssk_power_generation_load, load)

  local connected = {}
  for i, grid in ipairs(grids) do
    local status = grid.shared and Loc("elec-bal-shared") or unavailable
    if grid.generated_w then
      local satisfaction = grid.satisfaction and string.format("%.0f%%", 100 * grid.satisfaction) or Loc("elec-bal-idle")
      status = Loc.join(Loc("elec-bal-satisfaction", satisfaction), "\n",
        Loc("elec-power-grid-generation", Electricity.watts(grid.generated_w)))
    end
    local label = Loc.join("[img=tooltip-category-electricity] ", grid.row_caption)
    if grid.internal then label = Loc.join(label, " · ", Loc("elec-power-grid-internal")) end
    connected[i] = { label, status,
      tooltip = grid.internal and Loc("elec-power-grid-internal-tip") or nil,
      value_style = grid.generated_w ~= nil and "label" or "grey_label",
      multiline = grid.generated_w ~= nil,
      action = { ssk_electricity = "open_grid", anchor = grid.anchor, cell = record.id,
        force = ForceScope.force().index, surface = record.surface_index } }
  end
  generation.ssk_power_grids.visible = #connected > 0
  local grids_height = fill_rows(generation.ssk_power_grids.ssk_power_rows, connected)
  generation.ssk_power_generators.visible = has_generators
  local generators_height = fill_rows(generation.ssk_power_generators.ssk_power_rows, equipment_rows(breakdown.generators, true),
    EQUIPMENT_WIDTHS)
  generation.ssk_power_consumers.visible = has_consumers
  local consumers_height = fill_rows(generation.ssk_power_consumers.ssk_power_rows, equipment_rows(breakdown.consumers, true),
    EQUIPMENT_WIDTHS)
  local top_visible = generation.ssk_power_summary.visible or generation.ssk_power_generation_load.visible
  local grids_visible = generation.ssk_power_grids.visible
  generation.ssk_power_grids_divider.visible = grids_visible and top_visible
  generation.ssk_power_generators_divider.visible = has_generators and (top_visible or grids_visible)
  generation.ssk_power_consumers_divider.visible = has_consumers and (top_visible or grids_visible or has_generators)

  local charge = metrics.storage_capacity_j > 0 and metrics.stored_j / metrics.storage_capacity_j or nil
  local stored, capacity = Electricity.joules(metrics.stored_j), Electricity.joules(metrics.storage_capacity_j)
  local charge_rows = {}
  if reserve.accumulators > 0 then
    local amount = charge and Loc("elec-metric-charge-percent", stored, capacity, string.format("%.0f%%", charge * 100))
      or Loc("elec-metric-charge", stored, capacity)
    charge_rows[1] = { Loc("elec-power-accumulators", reserve.accumulators), amount }
  end
  local accumulators_height = fill_rows(energy.ssk_power_accumulators, charge_rows)
  update_progress(energy.ssk_power_charge, charge)

  local thermal_reserve = {}
  if reserve.tanks > 0 then
    local amount = string.format(reserve.steam_amount >= 10000 and "%.0f" or "%.4g", reserve.steam_amount)
    if reserve.steam_amount >= 10000 then
      amount = amount:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    end
    local contents = amount
    if reserve.steam_min then
      local low, high = string.format("%.1f", reserve.steam_min), string.format("%.1f", reserve.steam_max)
      contents = low == high and Loc("elec-metric-steam-amount", amount, low)
        or Loc("elec-metric-steam-range", amount, low, high)
    end
    thermal_reserve = {
      { Loc("elec-metric-steam"), Electricity.joules(metrics.steam_j), tooltip = Loc("elec-metric-steam-tip") },
      { Loc("elec-power-steam-stored"), contents },
      { Loc("elec-power-tanks"), tostring(reserve.tanks) },
    }
  end
  if reserve.heat_count > 0 then
    local heading, display = Loc("elec-metric-heat"), unavailable
    if reserve.heat_threshold then
      heading = Loc("elec-metric-heat-above", string.format("%g", reserve.heat_threshold))
      display = Electricity.joules(metrics.heat_j)
    end
    thermal_reserve[#thermal_reserve + 1] = { heading, display, tooltip = Loc("elec-metric-heat-tip"),
      value_style = not reserve.heat_threshold and "grey_label" or nil }
  end
  local reserve_height = fill_rows(energy.ssk_power_thermal_reserve, thermal_reserve)
  energy.ssk_power_thermal.visible = has_thermal_equipment
  local thermal_height = fill_rows(energy.ssk_power_thermal.ssk_power_rows, equipment_rows(breakdown.heat), EQUIPMENT_WIDTHS)
  energy.ssk_power_thermal_divider.visible = has_thermal_equipment
    and (energy.ssk_power_accumulators.visible or energy.ssk_power_charge.visible or energy.ssk_power_thermal_reserve.visible)

  local generation_height, storage_height = 0, 0
  if column_height then
    local section_heading = LABEL_LINE_HEIGHT + SECTION_GAP
    local column_heading = LABEL_LINE_HEIGHT + 2 * TABLE_CELL_PADDING + 2 * SECTION_GAP + 1
    generation_height = generation_card.visible and card_height(summary_height, load and 8 or 0,
      generation.ssk_power_grids_divider.visible and SECTION_DIVIDER_HEIGHT or 0,
      grids_height > 0 and section_heading + grids_height or 0,
      generation.ssk_power_generators_divider.visible and SECTION_DIVIDER_HEIGHT or 0,
      generators_height > 0 and section_heading + column_heading + generators_height or 0,
      generation.ssk_power_consumers_divider.visible and SECTION_DIVIDER_HEIGHT or 0,
      consumers_height > 0 and section_heading + column_heading + LABEL_LINE_HEIGHT + consumers_height or 0,
      generation.ssk_power_empty.visible and 2 * LABEL_LINE_HEIGHT or 0,
      generation.ssk_power_partial.visible and 2 * LABEL_LINE_HEIGHT or 0) or 0
    storage_height = storage_card.visible and card_height(accumulators_height, charge and 8 or 0,
      reserve_height, energy.ssk_power_thermal_divider.visible and SECTION_DIVIDER_HEIGHT or 0,
      thermal_height > 0 and section_heading + column_heading + thermal_height or 0,
      energy.ssk_power_partial.visible and 2 * LABEL_LINE_HEIGHT or 0) or 0
  end
  if stacked_height then
    local gap = generation_card.visible and storage_card.visible and CARD_GAP or 0
    local overflow = generation_height + gap + storage_height + stacked_height > column_height
    local policy = overflow and "auto" or "dont-show-but-allow-scrolling"
    local scroll = parent.parent
    if scroll.vertical_scroll_policy ~= policy then scroll.vertical_scroll_policy = policy end
    if overflow then width = width - Layout.SCROLL_GUTTER end
  end
  local fill_height = not stacked_height and column_height or 0
  cards.style.minimal_height, cards.style.maximal_height = fill_height, fill_height
  cards.style.width = width
  if fill_height > 0 then
    size_wide_cards(generation_card, storage_card, width, fill_height, generation_height, storage_height)
  else
    size_card(generation_card, width, 0, 0, false, false)
    size_card(storage_card, width, 0, 0, false, false)
  end
  return metrics, width
end

return Electricity
