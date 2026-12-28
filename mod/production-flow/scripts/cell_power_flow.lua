local Electricity = require("scripts.electricity")
local Loc = require("scripts.locale")
local Selection = require("shared.cell_selection")

local Power = { heat = "electricity/heat", electricity = "electricity/power" }
local HEAT, ELECTRICITY = Power.heat, Power.electricity
local TICKS_PER_SECOND, MW = 60, 1e6
local virtual = {
  [HEAT] = { sprite = "entity/heat-pipe", localised_name = Loc("elec-flow-heat") },
  [ELECTRICITY] = { sprite = "tooltip-category-electricity", localised_name = Loc("elec-flow-electricity") },
}
local stages = { reactor = 1, ["fusion-reactor"] = 1, boiler = 2, generator = 3,
  ["fusion-generator"] = 3, ["solar-panel"] = 3, ["burner-generator"] = 3 }

function Power.port(key) return virtual[key] end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function finite(value)
  return type(value) == "number" and value >= 0 and value < math.huge
end

local function per_second(method, quality)
  local value = method and method(quality)
  return finite(value) and value * TICKS_PER_SECOND or 0
end

-- Prefer a placeable machine item so the editor and sidebar use the same icon.
function Power.display_item(members)
  local best
  for _, unit in ipairs(sorted_keys(members or {})) do
    local entity = members[unit]
    if entity.valid and (not best or (Selection.generators[entity.type] and not Selection.generators[best.type])) then
      best = entity
    end
  end
  if not best then return nil end
  for _, item in ipairs(best.prototype and best.prototype.items_to_place_this or {}) do
    if prototypes.item[item.name] then return item.name end
  end
  local item = best.name and prototypes.item[best.name]
  if item and item.place_result and item.place_result.name == best.name then return best.name end
  return ELECTRICITY
end

local function add(side, key, amount, watts)
  if key then side[key] = { amount = amount, watts = watts } end
end

local function burner_fuel(stage, entity, burner, base_w, chosen, catalog)
  if not burner then return end
  local source = entity.burner
  local burning = source and source.currently_burning
  local fuel = burning and burning.name
  if type(fuel) == "string" then fuel = prototypes.item[fuel] end
  if not fuel and source and source.inventory then
    local inventory = source.inventory
    for i = 1, #inventory do
      local stack = inventory[i]
      if stack.valid_for_read then fuel = stack.prototype; break end
    end
  end
  if not fuel then
    local inferred, matches = nil, 0
    for _, item in ipairs(catalog) do
      for _, category in ipairs(item.fuel_categories or {}) do
        if burner.fuel_categories and burner.fuel_categories[category] then
          local key = "item/" .. item.name
          stage.fuels[key] = item
          if chosen and chosen[key] then
            if not fuel then fuel = item end
          end
          inferred, matches = item, matches + 1
          break
        end
      end
    end
    fuel = fuel or (matches == 1 and inferred or nil)
  end
  if not fuel or not finite(fuel.fuel_value) or fuel.fuel_value == 0 then return end
  local joules = fuel.fuel_value * (burner.effectivity or 1)
  if joules <= 0 then return end
  local amount = base_w / joules
  local key = "item/" .. fuel.name
  if fuel.burnt_result then add(stage.outputs, "item/" .. fuel.burnt_result.name, amount, base_w * 0.12) end
  stage.fuels[key] = fuel
  add(stage.inputs, key, amount, base_w)
end

local function fluids(entity, prototype)
  local input, live, output, has_output
  local boxes = prototype.fluidbox_prototypes or {}
  for _, index in ipairs(sorted_keys(boxes)) do
    local box = boxes[index]
    if (box.production_type == "input" or box.production_type == "input-output") and not input then
      live = entity.get_fluid and entity.get_fluid(index)
      input = box.filter or (live and prototypes.fluid[live.name])
    elseif box.production_type == "output" and not output then
      output, has_output = box.filter, true
    end
  end
  if not input and entity.get_fluid then
    live = entity.get_fluid(1)
    input = live and prototypes.fluid[live.name]
  end
  return input, output, live, has_output
end

local function fluid_key(fluid) return fluid and "fluid/" .. fluid.name end

local function thermal_energy(fluid, temperature, origin)
  return (fluid.heat_capacity or 0) * math.max(0, temperature - origin)
end

local function describe(entity, measured, chosen, catalog)
  local kind, prototype, quality = entity.type, entity.prototype, entity.quality
  local rank = stages[kind]
  if not (rank and prototype) then return nil end
  local generator = Selection.generators[kind]
  local stage = { name = entity.name, caption = prototype.localised_name or entity.name, rank = rank,
    inputs = {}, outputs = {}, fuels = {}, factor = 1, evidence = measured and "rated" or "capacity" }
  local burner = prototype.burner_prototype
  local usage = not generator and per_second(prototype.get_max_energy_usage, quality) or 0
  local rated = generator and per_second(prototype.get_max_energy_production, quality) or 0
  local reading = measured and kind == "generator" and entity.energy_generated_last_tick
  local live_w = finite(reading) and reading * TICKS_PER_SECOND or nil
  local fuel_w
  if kind == "reactor" then
    local watts = usage * (burner and burner.effectivity or 1) * (1 + (entity.neighbour_bonus or 0))
    add(stage.outputs, HEAT, watts, watts)
    stage.primary, fuel_w = HEAT, usage
  elseif kind == "boiler" then
    local input, output = fluids(entity, prototype)
    local watts = usage * (burner and burner.effectivity or 1)
    local target = prototype.target_temperature
    if input and not output then output = input end
    if input and output and target then
      local delta = math.max(1, target - input.default_temperature)
      local input_j, output_j = delta * input.heat_capacity, delta * output.heat_capacity
      add(stage.inputs, fluid_key(input), input_j > 0 and watts / input_j or 0, watts)
      add(stage.outputs, fluid_key(output), output_j > 0 and watts / output_j or 0, watts)
      stage.primary = fluid_key(output)
    end
    if prototype.heat_energy_source_prototype then add(stage.inputs, HEAT, usage, usage) end
    fuel_w = usage
  elseif kind == "fusion-reactor" then
    local input, output = fluids(entity, prototype)
    local amount = per_second(prototype.get_fluid_usage_per_tick, quality)
    local watts = output and amount * thermal_energy(output, prototype.target_temperature or output.default_temperature, 0) or 0
    add(stage.inputs, fluid_key(input), amount, watts)
    add(stage.outputs, fluid_key(output), amount, watts)
    stage.primary, fuel_w = fluid_key(output), watts
  elseif generator then
    if kind == "generator" or kind == "fusion-generator" then
      local input, output, live, has_output = fluids(entity, prototype)
      local amount = per_second(prototype.get_fluid_usage_per_tick, quality)
      local joules
      if input then
        local burns = prototype.burns_fluid
        local effectivity = prototype.effectivity or 1
        if burns then
          joules = input.fuel_value
        elseif kind == "fusion-generator" then
          local temperature = measured and live and live.temperature or input.default_temperature
          joules = thermal_energy(input, temperature, 0)
        else
          local maximum = prototype.maximum_temperature or input.max_temperature or input.default_temperature
          local temperature = measured and live and live.temperature or maximum
          joules = thermal_energy(input, math.min(temperature, maximum), input.default_temperature)
        end
        if joules and joules > 0 and effectivity > 0 then
          if live_w and live_w > 0 and rated > 0 then
            local need = live_w / (joules * effectivity)
            local actual = amount > 0 and math.min(amount, need) or need
            amount = actual * rated / live_w
          elseif burns or kind == "fusion-generator" or prototype.scale_fluid_usage then
            local need = rated / (joules * effectivity)
            amount = amount > 0 and math.min(amount, need) or need
          end
        end
      end
      local input_w = joules and joules > 0 and amount * joules or rated
      add(stage.inputs, fluid_key(input), amount, input_w)
      local spent = kind == "generator" and (prototype.spent_fluid or (input and input.spent_fluid))
      if has_output and not output and spent and spent.name then
        output = prototypes.fluid and prototypes.fluid[spent.name]
      end
      if output then
        add(stage.outputs, fluid_key(output), amount * (spent and spent.amount or 1), input_w)
      end
    elseif kind == "burner-generator" then
      fuel_w = rated
    end
    if live_w and rated > 0 then
      stage.factor, stage.evidence = live_w / rated, "live"
    end
    add(stage.outputs, ELECTRICITY, rated, rated)
    stage.primary = ELECTRICITY
  end
  if fuel_w then burner_fuel(stage, entity, burner, fuel_w, chosen, catalog) end
  return stage
end

function Power.start_rates(members, measured, chosen, excluded, internal_only, force, surface_index)
  return { members = members, units = sorted_keys(members or {}), measured = measured, chosen = chosen,
    force = force, surface_index = surface_index,
    excluded = excluded, internal_only = internal_only, at = 1, stages = {}, ranks = {{}, {}, {}}, capacity = {{}, {}, {}},
    rank = 3, stage_at = 1, demand = {}, upstream = {}, result = { inputs = {}, outputs = {}, fuels = {}, net = {}, produced = {}, consumed = {}, factors = {}, estimated = {},
      rated_w = 0, generated_w = 0, unmeasured = 0 } }
end

local function fuel_catalog()
  local catalog = {}
  for _, item in pairs(prototypes.item) do
    if item.fuel_value and item.fuel_value > 0 then catalog[#catalog + 1] = item end
  end
  table.sort(catalog, function(a, b) return a.name < b.name end)
  return catalog
end

-- Infer upstream use from downstream fluid/heat demand at a later rank.
local function infer_stage(work, stage)
  local key = stage.primary
  local needed = key and work.demand[key]
  local capacity = key and work.capacity[stage.rank][key] or 0
  if needed and capacity > 0 then
    stage.factor = math.min(1, needed.amount / capacity)
    stage.evidence = needed.derived and not needed.rated and "derived" or "rated"
  end
  for material, flow in pairs(stage.inputs) do
    local entry = work.upstream[material] or { amount = 0 }
    entry.amount = entry.amount + flow.amount * stage.factor
    if stage.factor > 0 then entry.rated = entry.rated or stage.evidence == "rated" end
    entry.derived = entry.derived or stage.evidence == "live" or stage.evidence == "derived"
    work.upstream[material] = entry
  end
end

local function sum_stage(result, stage)
  result.factors[stage.unit] = stage.factor
  local electric = stage.outputs[ELECTRICITY]
  if electric then
    result.rated_w = result.rated_w + electric.amount
    if stage.evidence == "live" then
      result.generated_w = result.generated_w + electric.amount * stage.factor
    elseif stage.evidence == "rated" then
      result.unmeasured = result.unmeasured + 1
    end
  end
  for key in pairs(stage.fuels) do result.fuels[key] = true end
  for key, flow in pairs(stage.inputs) do
    local amount = flow.amount * stage.factor
    if amount > 0 and stage.evidence == "rated" then result.estimated[key] = true end
    result.inputs[key] = true
    result.consumed[key] = (result.consumed[key] or 0) + amount
    result.net[key] = (result.net[key] or 0) - amount
  end
  for key, flow in pairs(stage.outputs) do
    local amount = flow.amount * stage.factor
    if amount > 0 and stage.evidence == "rated" then result.estimated[key] = true end
    result.outputs[key] = true
    result.produced[key] = (result.produced[key] or 0) + amount
    result.net[key] = (result.net[key] or 0) + amount
  end
end

function Power.step_rates(work, limit)
  while work.at <= #work.units and limit > 0 do
    local unit = work.units[work.at]
    work.at, limit = work.at + 1, limit - 1
    local entity = work.members[unit]
    if entity.valid and (not work.surface_index or Selection.in_scope(entity, work.force, work.surface_index))
      and stages[entity.type] and not (work.excluded and work.excluded[unit])
      and not (work.internal_only and work.internal_only[unit] and Selection.generators[entity.type]) then
      if not work.catalog and entity.prototype and entity.prototype.burner_prototype then work.catalog = fuel_catalog() end
      local stage = describe(entity, work.measured, work.chosen, work.catalog)
      if stage then
        stage.unit = unit
        work.stages[#work.stages + 1] = stage
        if work.measured then
          local rank, key = work.ranks[stage.rank], stage.primary
          rank[#rank + 1] = stage
          if key and key ~= ELECTRICITY then
            local capacity = work.capacity[stage.rank]
            capacity[key] = (capacity[key] or 0) + stage.outputs[key].amount
          end
        else
          sum_stage(work.result, stage)
        end
      end
    end
  end
  if work.at <= #work.units then return limit end
  if work.measured then
    while work.rank > 0 do
      local stage = work.ranks[work.rank][work.stage_at]
      if stage then
        if limit == 0 then return limit end
        infer_stage(work, stage)
        sum_stage(work.result, stage)
        work.stage_at, limit = work.stage_at + 1, limit - 1
      else
        for key, entry in pairs(work.upstream) do
          local previous = work.demand[key]
          if previous then
            entry.amount = entry.amount + previous.amount
            entry.derived = entry.derived or previous.derived
            entry.rated = entry.rated or previous.rated
          end
          work.demand[key] = entry
        end
        work.rank, work.stage_at, work.upstream = work.rank - 1, 1, {}
      end
    end
  end
  return limit, work.result, work.stages
end

function Power.ports(members, chosen, internal_only)
  local _, result = Power.step_rates(Power.start_rates(members, false, chosen, nil, internal_only), math.huge)
  return result
end

local function rate(key, amount, compact)
  if virtual[key] then return Electricity.watts(amount, not compact) end
  if compact and amount >= 1000 then
    return Loc("rate-per-second", string.format("%.3gk", amount / 1000))
  end
  return Loc("rate-per-second", string.format(compact and "%.3g" or "%.7g", amount))
end

local function evidence(flags)
  local notes = {}
  if flags.live then notes[#notes + 1] = Loc("elec-flow-live") end
  if flags.derived then notes[#notes + 1] = Loc("elec-flow-derived") end
  if flags.rated then notes[#notes + 1] = Loc("elec-flow-rated-estimate") end
  if #notes == 0 then return Loc("elec-flow-capacity") end
  return Loc.join_list(notes, "\n")
end

local function material_node(graph, material, suffix)
  local key = material .. "#power-" .. suffix
  local n = graph.nodes[key]
  if n then return n end
  local kind, name = material:match("^(%a+)/(.+)$")
  local descriptor = virtual[material] or (prototypes[kind] and prototypes[kind][name])
  n = { key = key, kind = kind, group_key = material, sprite = virtual[material] and descriptor.sprite or material,
    caption = descriptor and descriptor.localised_name or name, power_flow = true,
    loops = {}, contrib = {}, prod = 0, cons = 0, made = 0, used = 0, evidence = {} }
  graph.nodes[key] = n
  return n
end

local function add_link(graph, from, to, material, flow, stage)
  local amount, weight = flow.amount * stage.factor, flow.watts * stage.factor / MW
  if amount <= 0 or weight <= 0 then return end
  local id = from.key .. ">" .. to.key
  local link = graph.links[id] or { from = from.key, to = to.key, rate = 0, amount = 0, material = material, details = {},
    evidence = {} }
  local n = from.kind == "recipe" and to or from
  if n == to then n.prod, n.made = n.prod + weight, n.made + amount
  else n.cons, n.used = n.cons + weight, n.used + amount end
  n.evidence[stage.evidence], link.evidence[stage.evidence] = true, true
  link.rate, link.amount = link.rate + weight, link.amount + amount
  graph.links[id] = link
end

function Power.export(graph, source)
  local amount = source.made - source.used
  if amount <= 1e-6 then return end
  local output = material_node(graph, source.group_key, "boundary")
  output.cell_output = true
  graph.links[source.key .. ">" .. output.key] = { from = source.key, to = output.key,
    rate = source.prod * amount / source.made, amount = amount, material = source.group_key,
    evidence = source.evidence, details = {} }
  return output.key
end

function Power.import(graph, target)
  local amount = target.used - target.made
  if amount <= 1e-6 then return end
  local input = material_node(graph, target.group_key, "input")
  graph.links[input.key .. ">" .. target.key] = { from = input.key, to = target.key,
    rate = target.cons * amount / target.used, amount = amount, material = target.group_key,
    evidence = target.evidence, details = {} }
end

function Power.finish_graph(graph)
  for _, n in pairs(graph.nodes) do
    if n.power_flow and not n.count then
      n.prod, n.cons, n.made, n.used = 0, 0, 0, 0
    end
  end
  for _, key in ipairs(sorted_keys(graph.links)) do
    local link = graph.links[key]
    if link.amount then
      local a, b = graph.nodes[link.from], graph.nodes[link.to]
      if a.power_flow and not a.count then
        a.cons = a.cons + link.rate
        if not b.cell_output then a.used = a.used + link.amount end
      end
      if b.power_flow and not b.count then b.prod, b.made = b.prod + link.rate, b.made + link.amount end
      if link.evidence then
        link.tooltip = Loc.join(a.caption, " → ", b.caption, "\n", rate(link.material, link.amount), "\n", evidence(link.evidence))
      end
    end
  end
  for _, n in pairs(graph.nodes) do
    if n.power_flow then
      if n.count then
        n.rate_line = rate(n.rate_key, n.amount, true)
        n.tooltip = Loc.join(n.caption, " ×", n.count, "\n", rate(n.rate_key, n.amount), "\n", evidence(n.evidence))
      else
        n.rate_line = rate(n.group_key, math.max(n.made, n.used), true)
        local quantities = n.made > 0 and n.used > 0
          and Loc("elec-flow-made-used", rate(n.group_key, n.made), rate(n.group_key, n.used))
          or rate(n.group_key, math.max(n.made, n.used))
        n.tooltip = Loc.join(n.caption, "\n", quantities, "\n", evidence(n.evidence))
      end
    end
  end
end

function Power.add_graph(graph, members, chosen, defer_format, excluded, internal_only)
  local _, _, stages_list = Power.step_rates(
    Power.start_rates(members, graph.mode == "measured", chosen, excluded, internal_only), math.huge)
  if #stages_list == 0 then return end
  graph.power_flow = true
  local last_consumer = {}
  for _, stage in ipairs(stages_list) do
    for key in pairs(stage.inputs) do last_consumer[key] = math.max(last_consumer[key] or 0, stage.rank) end
  end
  for _, stage in ipairs(stages_list) do
    local key = "recipe/" .. stage.name .. "#power-stage"
    local n = graph.nodes[key] or { key = key, kind = "recipe", sprite = "entity/" .. stage.name,
      caption = stage.caption, power_flow = true, loops = {}, contrib = {}, prod = 0, cons = 0,
      count = 0, amount = 0, evidence = {}, rate_key = stage.primary }
    graph.nodes[key] = n
    n.count, n.evidence[stage.evidence] = n.count + 1, true
    local primary = stage.primary and stage.outputs[stage.primary]
    if primary then n.amount = n.amount + primary.amount * stage.factor end
    for _, material in ipairs(sorted_keys(stage.inputs)) do
      local flow = stage.inputs[material]
      if stage.factor * flow.watts > 0 and flow.amount > 0 then
        add_link(graph, material_node(graph, material, "flow"), n, material, flow, stage)
      end
    end
    for _, material in ipairs(sorted_keys(stage.outputs)) do
      local flow = stage.outputs[material]
      if stage.factor * flow.watts > 0 and flow.amount > 0 then
        local suffix = (last_consumer[material] or 0) > stage.rank and "flow" or "output"
        add_link(graph, n, material_node(graph, material, suffix), material, flow, stage)
      end
    end
  end
  if not defer_format then Power.finish_graph(graph) end
end

function Power.cell_graph(key, flows, measured)
  local graph = { nodes = {}, links = {}, power_flow = true, chart_zoom = true, fit_if_readable = true,
    mode = measured and "measured" or "capacity",
    empty = Loc("sankey-nothing-to-show-for-this-preset-scope") }
  local material = material_node(graph, key, "cells")
  material.tier = 2
  if #flows == 0 then graph.nodes[material.key] = nil end
  local function add_cell(flow, side, tier, amount)
    if amount <= 0 then return end
    local id = "recipe/cell-" .. flow.id .. "#" .. side
    local node = { key = id, kind = "recipe", tier = tier, caption = flow.name,
      cell_name = flow.name .. " · " .. Electricity.watts(amount), is_cell = true,
      prod = 0, cons = 0, loops = {}, contrib = {}, rate_line = rate(key, amount, true),
      tooltip = Loc.join(flow.name, " #", flow.id, "\n", rate(key, amount)) }
    graph.nodes[id] = node
    local from, to = node, material
    if tier == 3 then from, to = material, node end
    local evidence = measured and (flow.estimated and "rated" or "derived") or "capacity"
    add_link(graph, from, to, key, { amount = amount, watts = amount }, { factor = 1, evidence = evidence })
    if tier == 1 then node.prod = amount / MW else node.cons = amount / MW end
  end
  for _, flow in ipairs(flows) do
    add_cell(flow, "production", 1, flow.prod)
    add_cell(flow, "consumption", 3, flow.cons)
  end
  Power.finish_graph(graph)
  return graph
end

return Power
