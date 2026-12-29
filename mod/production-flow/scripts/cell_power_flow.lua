local Electricity = require("scripts.electricity")
local FluidFuel = require("scripts.fluid_fuel")
local Fusion = require("scripts.fusion_power")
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

local function flow_factor(flow, stage)
  return flow.actual and 1 or stage.factor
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
  local input, live, output, has_output, input_index
  local boxes = prototype.fluidbox_prototypes or {}
  for _, index in ipairs(sorted_keys(boxes)) do
    local box = boxes[index]
    if (box.production_type == "input" or box.production_type == "input-output") and not input_index then
      live, input_index = entity.get_fluid and entity.get_fluid(index), index
      local filter = not live and not box.filter and entity.get_fluid_filter and entity.get_fluid_filter(index)
      input = box.filter or (live and prototypes.fluid[live.name]) or (filter and prototypes.fluid[filter.name])
    elseif box.production_type == "output" and not output then
      output, has_output = box.filter, true
    end
  end
  if not input_index and entity.get_fluid then
    live, input_index = entity.get_fluid(1), 1
    input = live and prototypes.fluid[live.name]
  end
  return input, output, live, has_output, input_index
end

local function fluid_key(fluid) return fluid and "fluid/" .. fluid.name end

local function thermal_energy(fluid, temperature, origin)
  return (fluid.heat_capacity or 0) * math.max(0, temperature - origin)
end

local function fusion_input(entity, topology)
  local input, output, live, _, index = fluids(entity, entity.prototype)
  local reactor = entity.type == "fusion-reactor"
  local box = not reactor and Fusion.add_input(topology, entity, index)
  return { input = input, output = output, live = live, reactor = reactor, box = box }
end

local function fusion_stage(unit, entity, info, measured, source_rates)
  local plasma = info.reactor and info.output or info.input
  local ids, shares, temperature, weight = {}, {}, 0, 0
  local sources = {}
  for _, source in ipairs(info.box and info.box.sources or {entity}) do
    if source.valid then sources[#sources + 1] = source end
  end
  table.sort(sources, function(a, b) return a.unit_number < b.unit_number end)
  for _, source in ipairs(sources) do
    local id = tostring(source.unit_number)
    local key = plasma and id .. "/" .. plasma.name or id
    local rate = source_rates[key]
    if not rate then
      local amount = per_second(source.prototype.get_fluid_usage_per_tick, source.quality)
      rate = { amount = amount, energy = plasma and Fusion.plasma_temperature(source, plasma) * amount or 0 }
      source_rates[key] = rate
    end
    ids[#ids + 1] = id
    shares[#shares + 1] = {group = id, amount = rate.amount, energy = rate.energy}
    temperature = temperature + rate.energy
    weight = weight + rate.amount
  end
  local group = #ids > 0 and table.concat(ids, "+") or "unit-" .. unit
  local burns = not info.reactor and entity.prototype.burns_fluid
  for _, share in ipairs(shares) do
    share.amount = weight > 0 and share.amount / weight or 1 / #shares
    share.energy = not burns and temperature > 0 and share.energy / temperature or share.amount
  end
  if #shares == 0 then shares[1] = {group = group, amount = 1, energy = 1} end
  info.group, info.shares = group, shares
  info.temperature = plasma and (measured and info.live and not info.reactor and info.live.temperature
    or weight > 0 and temperature / weight or plasma.default_temperature)
end

-- An empty unfiltered fluid burner can only infer its fuel from a unique
-- compatible boundary choice. A live fuel or box filter takes precedence.
local function generator_fuel(stage, chosen)
  local selected
  for key, enabled in pairs(chosen or {}) do
    local name = enabled and key:match("^fluid/(.+)$")
    local fluid = name and prototypes.fluid[name]
    if fluid and finite(fluid.fuel_value) and fluid.fuel_value > 0 then
      if selected then stage.fuel_unresolved = true; return end
      selected = fluid
    end
  end
  if not selected then stage.fuel_unresolved = true end
  return selected
end

local function describe(entity, measured, chosen, catalog, fusion, internal)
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
  local live_w = finite(reading) and reading * TICKS_PER_SECOND or (fusion and fusion.reading)
  local fuel_w
  if kind == "reactor" then
    -- The energy source delivers this usage after fuel conversion losses.
    local watts = usage * (1 + (entity.neighbour_bonus or 0))
    add(stage.outputs, HEAT, watts, watts)
    stage.primary, fuel_w = HEAT, usage
  elseif kind == "boiler" then
    local input, output = fluids(entity, prototype)
    local watts = usage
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
    local input, output = fusion.input, fusion.output
    local amount = per_second(prototype.get_fluid_usage_per_tick, quality)
    local watts = output and amount * thermal_energy(output, fusion.temperature, 0) or 0
    local base_w = output and amount * thermal_energy(output, prototype.target_temperature or output.default_temperature, 0) or 0
    add(stage.inputs, fluid_key(input), amount, watts)
    add(stage.outputs, fluid_key(output), amount, watts)
    stage.primary, stage.plasma_output, stage.plasma_group, fuel_w = fluid_key(output), fluid_key(output), fusion.group, base_w
    local electric = prototype.electric_energy_source_prototype
    if electric then
      local drain = entity.electric_drain or electric.drain or 0
      stage.rated_draw, stage.draw_drain = usage + drain * TICKS_PER_SECOND, drain * TICKS_PER_SECOND
      stage.measured_draw = fusion.reading
      if not internal then add(stage.inputs, ELECTRICITY, stage.rated_draw, stage.rated_draw) end
    end
  elseif generator then
    if kind == "generator" or kind == "fusion-generator" then
      local input, output, live, has_output
      if fusion then
        input, output = fusion.input, fusion.output
        stage.plasma_input, stage.plasma_group = fluid_key(input), fusion.group
        stage.plasma_shares = fusion.shares
      else
        input, output, live, has_output = fluids(entity, prototype)
        if not input and prototype.burns_fluid then input = generator_fuel(stage, chosen) end
      end
      local amount = per_second(prototype.get_fluid_usage_per_tick, quality)
      local joules
      if input then
        local burns = prototype.burns_fluid
        local effectivity = prototype.effectivity or 1
        if burns then
          joules = input.fuel_value
        elseif kind == "fusion-generator" then
          joules = thermal_energy(input, fusion.temperature, 0)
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
      stage.factor, stage.evidence = live_w / rated, fusion and "grid" or "live"
    end
    add(stage.outputs, ELECTRICITY, rated, rated)
    stage.primary = ELECTRICITY
  end
  if fuel_w then
    burner_fuel(stage, entity, burner, fuel_w, chosen, catalog)
    local source = not burner and prototype.fluid_energy_source_prototype
    if source and source.burns_fluid then
      local key, joules, _, choices = FluidFuel.resolve(entity, source, chosen)
      for _, candidate in ipairs(choices or {}) do stage.fuels[candidate] = true end
      if key then
        stage.fuels[key] = true
        add(stage.inputs, key, fuel_w / joules, fuel_w)
      else
        stage.fuel_unresolved = true
      end
    end
  end
  return stage
end

function Power.start_rates(members, measured, chosen, excluded, internal_only, force, surface_index, grid_by_unit,
  fusion_cache, by_subnet)
  return { members = members, units = sorted_keys(members or {}), measured = measured, chosen = chosen,
    force = force, surface_index = surface_index, grid_by_unit = grid_by_unit or {}, fusion_cache = fusion_cache, by_subnet = by_subnet,
    excluded = excluded, internal_only = internal_only, at = 1, stages = {}, ranks = {{}, {}, {}}, capacity = {{}, {}, {}},
    rank = 3, stage_at = 1, demand = {}, upstream = {}, result = { inputs = {}, outputs = {}, fuels = {}, net = {}, produced = {}, consumed = {}, factors = {}, estimated = {},
      rated_w = 0, generated_w = 0, unmeasured = 0, electricity_by_grid = {}, plasma = {}, plasma_materials = {} } }
end

local function fuel_catalog()
  local catalog = {}
  for _, item in pairs(prototypes.item) do
    if item.fuel_value and item.fuel_value > 0 then catalog[#catalog + 1] = item end
  end
  table.sort(catalog, function(a, b) return a.name < b.name end)
  return catalog
end

local function output_key(stage, key)
  if key and key == stage.plasma_output then
    return key .. "@" .. stage.plasma_group
  end
  return key
end

local function record_demand(upstream, key, amount, stage)
  local entry = upstream[key] or { amount = 0 }
  entry.amount = entry.amount + amount
  if stage.factor > 0 then entry.rated = entry.rated or stage.evidence == "rated" end
  entry.derived = entry.derived or stage.evidence == "live" or stage.evidence == "grid" or stage.evidence == "derived"
  upstream[key] = entry
end

-- Infer upstream use from downstream fluid/heat demand at a later rank.
local function infer_stage(work, stage)
  local key = output_key(stage, stage.primary)
  local needed = key and work.demand[key]
  local capacity = key and work.capacity[stage.rank][key] or 0
  if needed and capacity > 0 then
    stage.factor = math.min(1, needed.amount / capacity)
    stage.evidence = needed.derived and not needed.rated and "derived" or "rated"
  elseif stage.plasma_output and stage.measured_draw and stage.rated_draw > stage.draw_drain then
    stage.factor = math.max(0, math.min(1, (stage.measured_draw - stage.draw_drain) / (stage.rated_draw - stage.draw_drain)))
    stage.evidence = "derived"
  end
  for material, flow in pairs(stage.inputs) do
    local amount = flow.amount * stage.factor
    if material == stage.plasma_input then
      for _, share in ipairs(stage.plasma_shares) do
        record_demand(work.upstream, material .. "@" .. share.group, amount * share.amount, stage)
      end
    else
      record_demand(work.upstream, material, amount, stage)
    end
  end
end

local function update_draw(stage)
  if not stage.rated_draw then return end
  stage.draw = stage.measured_draw or stage.draw_drain + (stage.rated_draw - stage.draw_drain) * stage.factor
  local flow = stage.inputs[ELECTRICITY]
  if flow then
    flow.amount, flow.watts, flow.actual = stage.draw, stage.draw, true
    flow.evidence = stage.measured_draw and "grid" or stage.evidence
  end
end

local function electric_group(stage, side)
  return stage.grid and ("grid:" .. stage.grid) or side
end

local function add_electricity(result, stage, side, amount)
  local key = electric_group(stage, side)
  local row = result.electricity_by_grid[key] or { prod = 0, cons = 0 }
  row[side] = row[side] + amount
  result.electricity_by_grid[key] = row
end

local function add_plasma(result, group, key, side, amount)
  local id = key .. "@" .. group
  local row = result.plasma[id] or { material = key, prod = 0, cons = 0 }
  row[side] = row[side] + amount
  result.plasma[id] = row
  result.plasma_materials[key] = true
end

local function sum_stage(result, stage)
  update_draw(stage)
  result.factors[stage.unit] = stage.factor
  local electric = stage.outputs[ELECTRICITY]
  if electric then
    result.rated_w = result.rated_w + electric.amount
    if stage.evidence == "live" or stage.evidence == "grid" then
      result.generated_w = result.generated_w + electric.amount * stage.factor
    elseif stage.evidence == "rated" then
      result.unmeasured = result.unmeasured + 1
    end
  end
  if stage.fuel_unresolved then result.fuel_unresolved = true end
  for key in pairs(stage.fuels) do result.fuels[key] = true end
  for key, flow in pairs(stage.inputs) do
    local amount = flow.amount * flow_factor(flow, stage)
    if key == ELECTRICITY then add_electricity(result, stage, "cons", amount) end
    if key == stage.plasma_input then
      for _, share in ipairs(stage.plasma_shares) do add_plasma(result, share.group, key, "cons", amount * share.amount) end
    end
    if amount > 0 and (flow.evidence or stage.evidence) == "rated" then result.estimated[key] = true end
    result.inputs[key] = true
    result.consumed[key] = (result.consumed[key] or 0) + amount
    result.net[key] = (result.net[key] or 0) - amount
  end
  for key, flow in pairs(stage.outputs) do
    local amount = flow.amount * stage.factor
    if key == ELECTRICITY then add_electricity(result, stage, "prod", amount) end
    if key == stage.plasma_output then add_plasma(result, stage.plasma_group, key, "prod", amount) end
    if amount > 0 and stage.evidence == "rated" then result.estimated[key] = true end
    result.outputs[key] = true
    result.produced[key] = (result.produced[key] or 0) + amount
    result.net[key] = (result.net[key] or 0) + amount
  end
end

local function selected_equipment(work, unit, entity)
  return entity.valid and stages[entity.type] and not (work.excluded and work.excluded[unit])
    and not (work.internal_only and work.internal_only[unit] and Selection.generators[entity.type])
end

local function eligible(work, unit, entity)
  return selected_equipment(work, unit, entity)
    and (not work.surface_index or Selection.in_scope(entity, work.force, work.surface_index))
end

local function collect_stage(work, unit, entity, fusion)
  if not work.catalog and entity.prototype and entity.prototype.burner_prototype then work.catalog = fuel_catalog() end
  local stage = describe(entity, work.measured, work.chosen, work.catalog, fusion,
    work.internal_only and work.internal_only[unit])
  if not stage then return end
  stage.unit, stage.grid = unit, work.grid_by_unit[unit]
  work.stages[#work.stages + 1] = stage
  if work.measured then
    local rank, key = work.ranks[stage.rank], stage.primary
    rank[#rank + 1] = stage
    if key and key ~= ELECTRICITY then
      local capacity = work.capacity[stage.rank]
      local output = output_key(stage, key)
      capacity[output] = (capacity[output] or 0) + stage.outputs[key].amount
    end
  else
    sum_stage(work.result, stage)
  end
end

local function step_fusion(work, limit)
  local fusion = work.fusion
  if not fusion.topology_done then
    limit, fusion.topology_done = Fusion.step_topology(fusion.topology, limit)
    if not fusion.topology_done then return limit end
    fusion.topology = nil
  end
  if work.measured and not fusion.selection_done then
    if not fusion.census_started and limit > 0 then
      fusion.census_started = true
      fusion.census = Fusion.start_census(fusion.surface, fusion.force, work.fusion_cache,
        work.surface_index ~= nil, work.by_subnet)
    end
    local done
    limit, done = Fusion.step_census(fusion.census, limit)
    if not done then return limit end
    while fusion.units[fusion.select_at] and limit > 0 do
      local unit = fusion.units[fusion.select_at]
      local entity = work.members[unit]
      if eligible(work, unit, entity) then Fusion.select(fusion.census, fusion.selected, entity) end
      fusion.select_at, limit = fusion.select_at + 1, limit - 1
    end
    if fusion.units[fusion.select_at] then return limit end
    fusion.selection_done = true
  end
  while fusion.units[fusion.at] and limit > 0 do
    local unit = fusion.units[fusion.at]
    local entity = work.members[unit]
    if eligible(work, unit, entity) then
      local info = fusion.info[unit]
      fusion_stage(unit, entity, info, work.measured, fusion.source_rates)
      info.reading = Fusion.reading(fusion.census, fusion.selected, entity)
      collect_stage(work, unit, entity, info)
    end
    fusion.at, limit = fusion.at + 1, limit - 1
  end
  if not fusion.units[fusion.at] then work.fusion = nil end
  return limit
end

function Power.step_rates(work, limit)
  while work.at <= #work.units and limit > 0 do
    local unit = work.units[work.at]
    work.at, limit = work.at + 1, limit - 1
    local entity = work.members[unit]
    if selected_equipment(work, unit, entity) then
      if Fusion.is_equipment(entity) then
        -- A saved member can rejoin the force before the description phase.
        -- Prepare its topology now and check live scope again before output.
        local fusion = work.fusion or { units = {}, info = {}, topology = Fusion.start_topology(),
          at = 1, select_at = 1, selected = {}, source_rates = {},
          surface = work.surface_index and game.surfaces[work.surface_index] or entity.surface,
          force = work.force or entity.force }
        work.fusion = fusion
        fusion.units[#fusion.units + 1] = unit
        fusion.info[unit] = fusion_input(entity, fusion.topology)
      elseif not work.surface_index or Selection.in_scope(entity, work.force, work.surface_index) then
        collect_stage(work, unit, entity)
      end
    end
  end
  if work.at <= #work.units then return limit end
  if work.fusion then
    limit = step_fusion(work, limit)
    if work.fusion then return limit end
  end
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

function Power.electric_boundary(result)
  local produced, consumed = 0, 0
  for _, key in ipairs(sorted_keys(result.electricity_by_grid)) do
    local row = result.electricity_by_grid[key]
    produced = produced + math.max(0, row.prod - row.cons)
    consumed = consumed + math.max(0, row.cons - row.prod)
  end
  return produced, consumed
end

function Power.ports(members, chosen, internal_only, grid_by_unit)
  local _, result = Power.step_rates(Power.start_rates(members, false, chosen, nil, internal_only, nil, nil, grid_by_unit), math.huge)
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
  if flags.grid then notes[#notes + 1] = Loc("elec-flow-grid-sample") end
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
  local factor = flow_factor(flow, stage)
  local amount, weight = flow.amount * factor, flow.watts * factor / MW
  if amount <= 0 or weight <= 0 then return end
  local id = from.key .. ">" .. to.key
  local link = graph.links[id] or { from = from.key, to = to.key, rate = 0, amount = 0, material = material, details = {},
    evidence = {} }
  local n = from.kind == "recipe" and to or from
  if n == to then n.prod, n.made = n.prod + weight, n.made + amount
  else n.cons, n.used = n.cons + weight, n.used + amount end
  local observed = flow.evidence or stage.evidence
  n.evidence[observed], link.evidence[observed] = true, true
  link.rate, link.amount = link.rate + weight, link.amount + amount
  graph.links[id] = link
end

function Power.bridge(graph, from, to, amount)
  local outgoing = from.power_flow
  local power = outgoing and from or to
  local rate_per_unit = outgoing and power.prod / power.made or power.cons / power.used
  local weight = amount * rate_per_unit
  if outgoing then
    from.cons, from.used, to.prod = from.cons + weight, from.used + amount, to.prod + amount
  else
    from.cons, to.prod, to.made = from.cons + amount, to.prod + weight, to.made + amount
  end
  graph.links[from.key .. ">" .. to.key] = { from = from.key, to = to.key, amount = amount,
    rate = weight, material = power.group_key, evidence = power.evidence, details = {} }
end

function Power.export(graph, source)
  local amount = source.made - source.used
  if amount <= 1e-6 then return end
  local output = material_node(graph, source.group_key, "boundary" .. (source.topology_suffix or ""))
  output.cell_output = true
  graph.links[source.key .. ">" .. output.key] = { from = source.key, to = output.key,
    rate = source.prod * amount / source.made, amount = amount, material = source.group_key,
    evidence = source.evidence, details = {} }
  return output.key
end

function Power.import(graph, target)
  local amount = target.used - target.made
  if amount <= 1e-6 then return end
  local input = material_node(graph, target.group_key, "input" .. (target.topology_suffix or ""))
  graph.links[input.key .. ">" .. target.key] = { from = input.key, to = target.key,
    rate = target.cons * amount / target.used, amount = amount, material = target.group_key,
    evidence = target.evidence, details = {} }
end

function Power.finish_graph(graph)
  for _, n in pairs(graph.nodes) do
    if n.power_flow and not n.count then
      local used = n.internal_electricity or 0
      n.prod, n.cons, n.made, n.used = 0, used / MW, 0, used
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
        local caption = a.caption or b.caption
        link.tooltip = Loc.join(a.caption or caption, " → ", b.caption or caption, "\n",
          rate(link.material, link.amount), "\n", evidence(link.evidence))
      end
    end
  end
  for _, n in pairs(graph.nodes) do
    if n.power_flow then
      if n.count then
        n.rate_line = rate(n.rate_key, n.amount, true)
        n.tooltip = Loc.join(n.caption, " ×", n.count, "\n", rate(n.rate_key, n.amount), "\n", evidence(n.evidence))
        if n.fuel_unresolved then
          n.tooltip = Loc.join(n.tooltip, "\n", Loc("elec-flow-fluid-fuel-unknown"))
        end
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

function Power.add_graph(graph, members, chosen, defer_format, excluded, internal_only, grid_by_unit)
  local _, result, stages_list = Power.step_rates(
    Power.start_rates(members, graph.mode == "measured", chosen, excluded, internal_only, nil, nil, grid_by_unit), math.huge)
  if #stages_list == 0 then return end
  graph.power_flow = true
  local last_consumer, group_count, seen_group = {}, 0, {}
  local function use_group(group)
    if group and not seen_group[group] then seen_group[group], group_count = true, group_count + 1 end
  end
  for _, stage in ipairs(stages_list) do
    for key in pairs(stage.inputs) do
      if key == stage.plasma_input then
        for _, share in ipairs(stage.plasma_shares) do
          local input = key .. "@" .. share.group
          last_consumer[input] = math.max(last_consumer[input] or 0, stage.rank)
          use_group(share.group)
        end
      else
        last_consumer[key] = math.max(last_consumer[key] or 0, stage.rank)
      end
    end
    use_group(stage.plasma_group)
  end
  local prod_groups, cons_groups, recipe_groups = {}, {}, {}
  for _, stage in ipairs(stages_list) do
    local production, consumption = stage.outputs[ELECTRICITY], stage.inputs[ELECTRICITY]
    if production and production.amount * stage.factor > 0 then prod_groups[electric_group(stage, "prod")] = true end
    if consumption and consumption.amount > 0 then cons_groups[electric_group(stage, "cons")] = true end
    if production or consumption then
      local key = stage.name .. ":" .. (stage.plasma_group or "")
      local group = electric_group(stage, production and "prod" or "cons")
      if recipe_groups[key] == nil then recipe_groups[key] = group
      elseif recipe_groups[key] ~= group then recipe_groups[key] = false end
    end
  end
  local first_prod, first_cons = next(prod_groups), next(cons_groups)
  local separate_prod = first_prod and next(prod_groups, first_prod)
  local separate_cons = first_cons and next(cons_groups, first_cons)
  local draw_returns, power_outputs = {}, {}
  for _, stage in ipairs(stages_list) do
    local key = "recipe/" .. stage.name .. "#power-stage"
    local group = group_count > 1 and stage.plasma_group and ("-" .. stage.plasma_group) or ""
    key = key .. group
    if recipe_groups[stage.name .. ":" .. (stage.plasma_group or "")] == false then
      key = key .. "-" .. electric_group(stage, stage.outputs[ELECTRICITY] and "prod" or "cons")
    end
    local n = graph.nodes[key] or { key = key, kind = "recipe", sprite = "entity/" .. stage.name,
      caption = stage.caption, power_flow = true, loops = {}, contrib = {}, prod = 0, cons = 0,
      count = 0, amount = 0, evidence = {}, rate_key = stage.primary }
    graph.nodes[key] = n
    n.count, n.evidence[stage.evidence] = n.count + 1, true
    n.fuel_unresolved = n.fuel_unresolved or stage.fuel_unresolved
    local primary = stage.primary and stage.outputs[stage.primary]
    if primary then n.amount = n.amount + primary.amount * stage.factor end
    for _, material in ipairs(sorted_keys(stage.inputs)) do
      local flow = stage.inputs[material]
      if flow_factor(flow, stage) * flow.watts > 0 and flow.amount > 0 then
        if material == stage.plasma_input then
          for _, share in ipairs(stage.plasma_shares) do
            local suffix = group_count > 1 and "flow-" .. share.group or "flow"
            local portion = {amount = flow.amount * share.amount, watts = flow.watts * share.energy}
            local supply = material_node(graph, material, suffix)
            supply.topology_suffix = group_count > 1 and ("-" .. share.group) or nil
            supply.plasma = true
            add_link(graph, supply, n, material, portion, stage)
          end
        elseif material == ELECTRICITY then
          local grid = electric_group(stage, "cons")
          local row = result.electricity_by_grid[grid]
          local internal = row.prod > 0 and math.min(1, row.prod / row.cons) * flow.amount or 0
          if internal > 0 then
            local consumers = draw_returns[grid] or {}
            consumers[#consumers + 1] = {key = n.key, rate = internal / MW}
            draw_returns[grid] = consumers
          end
          if flow.amount > internal then
            local suffix = separate_cons and ("-" .. grid) or ""
            local supply = material_node(graph, material, "flow" .. suffix)
            supply.required_power, supply.topology_suffix = true, suffix
            local external = flow.amount - internal
            add_link(graph, supply, n, material, {amount = external, watts = external,
              actual = true, evidence = flow.evidence}, stage)
          end
        else
          add_link(graph, material_node(graph, material, "flow"), n, material, flow, stage)
        end
      end
    end
    for _, material in ipairs(sorted_keys(stage.outputs)) do
      local flow = stage.outputs[material]
      if stage.factor * flow.watts > 0 and flow.amount > 0 then
        local output = output_key(stage, material)
        local suffix = (last_consumer[output] or 0) > stage.rank and "flow" or "output"
        local topology_suffix
        if material == stage.plasma_output then topology_suffix = group end
        if material == ELECTRICITY and separate_prod then topology_suffix = "-" .. electric_group(stage, "prod") end
        local destination = material_node(graph, material, suffix .. (topology_suffix or ""))
        destination.topology_suffix = topology_suffix
        destination.plasma = material == stage.plasma_output
        if material == ELECTRICITY then power_outputs[electric_group(stage, "prod")] = destination end
        add_link(graph, n, destination, material, flow, stage)
      end
    end
  end
  for _, grid in ipairs(sorted_keys(draw_returns)) do
    local output = power_outputs[grid]
    local row = result.electricity_by_grid[grid]
    output.internal_electricity = math.min(row.prod, row.cons)
    output.used, output.cons = output.internal_electricity, output.internal_electricity / MW
    graph.cell_returns = graph.cell_returns or {}
    graph.cell_returns[#graph.cell_returns + 1] = {key = output.key, consumers = draw_returns[grid]}
  end
  if not defer_format then Power.finish_graph(graph) end
  return result
end

function Power.cell_graph(key, flows, measured)
  local graph = { nodes = {}, links = {}, power_flow = true, chart_zoom = true, fit_if_readable = true,
    mode = measured and "measured" or "capacity",
    empty = Loc("sankey-nothing-to-show-for-this-preset-scope") }
  local scopes = {}
  for _, flow in ipairs(flows) do
    if flow.prod > 0 or flow.cons > 0 then scopes[flow.scope or "material"] = true end
  end
  local first = next(scopes)
  local separate = first and next(scopes, first)
  local function add_cell(flow, side, tier, amount)
    if amount <= 0 then return end
    local suffix = separate and ("-" .. (flow.scope or "material")) or ""
    local material = material_node(graph, key, "cells" .. suffix)
    material.tier = 2
    local id = "recipe/cell-" .. flow.id .. "#" .. side
    if graph.nodes[id] then id = id .. suffix end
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
