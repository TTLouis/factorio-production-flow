local Capacity = require("scripts.cell_capacity")
local Cells = require("scripts.cells")
local FluidFuel = require("scripts.fluid_fuel")
local Linear = require("scripts.cell_rate_linear")
local PowerFlow = require("scripts.cell_power_flow")
local Sampler = require("scripts.sampler")
local Temperature = require("scripts.cell_rate_temperature")

local MachineRate = {}
local EPS = 1e-7

local function keys(map)
  local ordered = {}
  for key in pairs(map) do ordered[#ordered + 1] = key end
  table.sort(ordered)
  return ordered
end

local function add(map, key, amount)
  map[key] = (map[key] or 0) + amount
end

local function compatible(item, burner)
  for _, category in ipairs(item and item.fuel_categories or {}) do
    if burner.fuel_categories[category] then return true end
  end
  return false
end

local function fuel_rate(machine, burner, candidates)
  local energy = machine.prototype.get_max_energy_usage(machine.quality) * 60
  local usage = energy * math.max(0.2, 1 + (machine.consumption_bonus or 0))
  if burner.fluid then
    local key, joules, status, choices = FluidFuel.resolve(machine, machine.prototype.fluid_energy_source_prototype,
      candidates)
    if not key then return status, nil, nil, choices end
    local rate = usage / joules
    if rate < 0 or rate ~= rate or rate == math.huge then return "invalid_fuel", nil, nil, { key } end
    return "ok", key, rate
  end
  local live = machine.burner
  local burning = live and live.currently_burning
  -- Factorio 2.1 returns an item/quality pair. Older versions return a prototype.
  local fuel = burning and burning.name
  if type(fuel) == "string" then fuel = prototypes.item[fuel] end
  local choices = {}
  if fuel then
    choices[1] = "item/" .. fuel.name
  else
    for _, key in ipairs(keys(candidates)) do
      local item = key:sub(1, 5) == "item/" and prototypes.item[key:sub(6)]
      if compatible(item, burner) then choices[#choices + 1] = key end
    end
    if #choices > 1 then return "ambiguous", nil, nil, choices end
    if #choices == 0 then return "no_fuel", nil, nil, choices end
    fuel = prototypes.item[choices[1]:sub(6)]
  end
  local denominator = fuel.fuel_value * burner.effectivity
  if fuel.fuel_value <= 0 or burner.effectivity <= 0 or denominator <= 0
    or denominator ~= denominator or denominator == math.huge then
    return "invalid_fuel", nil, nil, choices
  end
  local rate = usage / denominator
  if rate < 0 or rate ~= rate or rate == math.huge then return "invalid_fuel", nil, nil, choices end
  return "ok", choices[1], rate
end

-- Cell selection includes crafting machines, furnaces and rocket silos.
-- Labs, boilers, mining drills and pumpjacks are outside its scope.
local function profiles(members, imports)
  local recipes = storage.graph and storage.graph.recipes
  if not recipes or not next(members) then return {} end
  local active, candidates = {}, {}
  for key in pairs(imports) do candidates[key] = true end
  for _, unit in ipairs(keys(members)) do
    local machine = members[unit]
    local name, force_recipe = Sampler.current_recipe(machine)
    local recipe = recipes[name]
    if recipe and recipe.energy > 0 and machine.crafting_speed > 0 then
      local cps = machine.crafting_speed / recipe.energy
      local prod = Sampler.craft_productivity(machine, name, force_recipe, recipe)
      active[#active + 1] = { machine = machine, recipe = name, cps = cps, prod = prod }
      for _, product in ipairs(recipe.products) do
        if product.amount + prod * product.prod > 0 then candidates[product.key] = true end
      end
    end
  end

  local burners = Capacity.fuel_index()
  local groups, profiles_by_key = {}, {}
  for _, entry in ipairs(active) do
    local machine, recipe = entry.machine, recipes[entry.recipe]
    local burner = burners[machine.name]
    local status, fuel, per_second, choices
    if burner then status, fuel, per_second, choices = fuel_rate(machine, burner, candidates) end
    local per_craft = per_second and per_second / entry.cps or 0
    local profile = table.concat({entry.recipe, machine.name, string.format("%.17g", entry.prod),
      fuel or status or "", choices and table.concat(choices, "\0") or "", string.format("%.17g", per_craft)}, "\0")
    local group = profiles_by_key[profile]
    if not group then
      group = { recipe = entry.recipe, machine = machine.name, productivity = entry.prod,
        count = 0, max_cps = 0, inputs = {}, outputs = {} }
      if choices then
        group.unresolved = {machine = machine.name, recipe = entry.recipe, reason = status, candidates = choices}
        group.burner = burner
        group.fluid_source = burner.fluid and machine.prototype.fluid_energy_source_prototype or nil
      end
      profiles_by_key[profile] = group
      for _, input in ipairs(recipe.ingredients) do add(group.inputs, input.key, input.amount) end
      for _, output in ipairs(recipe.products) do
        add(group.outputs, output.key, output.amount + entry.prod * output.prod)
      end
      if fuel then add(group.inputs, fuel, per_craft) end
    end
    group.count, group.max_cps = group.count + 1, group.max_cps + entry.cps
  end
  for _, profile in ipairs(keys(profiles_by_key)) do groups[#groups + 1] = profiles_by_key[profile] end
  return groups
end

local function totals(groups)
  local raw_in, raw_out, raw_net, coeffs = {}, {}, {}, {}
  for i, group in ipairs(groups) do
    for key, amount in pairs(group.inputs) do
      local rate = amount * group.max_cps
      add(raw_in, key, rate)
      coeffs[key] = coeffs[key] or {}
      add(coeffs[key], i, rate)
    end
    for key, amount in pairs(group.outputs) do
      local rate = amount * group.max_cps
      add(raw_out, key, rate)
      coeffs[key] = coeffs[key] or {}
      add(coeffs[key], i, -rate)
    end
  end
  for key in pairs(coeffs) do raw_net[key] = (raw_out[key] or 0) - (raw_in[key] or 0) end
  return raw_in, raw_out, raw_net, coeffs
end

local function net_row(coefficients)
  local row = {}
  for i, amount in pairs(coefficients) do row[i] = -amount end
  return row
end

local function net_at(coefficients, plan)
  local value = 0
  for _, i in ipairs(keys(coefficients)) do value = value - coefficients[i] * (plan[i] or 0) end
  return value
end

local function solve(groups, coeffs, raw_in, raw_out, imports, exports)
  local count = #groups
  if count == 0 then return {} end
  local constraints, intermediate, surplus, objective = {}, {}, {}, {}
  local budget = { left = 2000000 }
  local function constraint(row, limit, eq)
    constraints[#constraints + 1] = { coeffs = row, limit = limit, eq = eq }
    return #constraints
  end
  -- Each variable represents x_g / max_g, the group's share of full speed.
  for i, group in ipairs(groups) do
    constraint({[i] = 1}, group.unresolved and 0 or 1)
    objective[i] = 1
  end
  for _, key in ipairs(keys(raw_in)) do
    if raw_in[key] > EPS and not imports[key] then intermediate[key] = constraint(coeffs[key], 0) end
  end
  for _, key in ipairs(keys(raw_out)) do
    if raw_out[key] > EPS and not exports[key] then surplus[key] = constraint(net_row(coeffs[key]), 0) end
  end
  local columns, thermal_rows = Temperature.constraints(groups, imports, exports, constraint)

  local targets, potential, evidence = {}, {}, {}
  for _, key in ipairs(keys(exports)) do
    if (raw_out[key] or 0) > EPS then
      local maximum, candidate, duals = Linear.solve(columns, constraints, net_row(coeffs[key]), budget)
      if not maximum then return nil, candidate end
      for row, dual in ipairs(duals) do
        evidence[row] = math.max(evidence[row] or 0, dual)
      end
      if maximum > EPS then
        targets[#targets + 1] = key
        potential[key] = maximum
      end
    end
  end
  if #targets == 0 then
    local value, plan, duals = Linear.solve(columns, constraints, objective, budget)
    if not value then return nil, plan end
    return plan, nil, intermediate, surplus, {evidence, duals}, thermal_rows
  end

  local fraction = columns + 1
  local function target(key, variable)
    local row = { [variable] = potential[key] }
    for i, amount in pairs(coeffs[key]) do row[i] = amount end
    constraint({[variable] = 1}, 1)
    constraint(row, 0)
  end
  for _, key in ipairs(targets) do target(key, fraction) end
  local floor, floor_plan, floor_duals = Linear.solve(fraction, constraints, {[fraction] = 1}, budget)
  if not floor then return nil, floor_plan end
  constraint({[fraction] = 1}, math.min(1, math.max(0, floor)), true)

  local sum = {}
  for j, key in ipairs(targets) do
    local variable = fraction + j
    target(key, variable)
    sum[variable] = 1
  end
  -- Sorted target columns and the simplex pivot rules break ties deterministically.
  local variables = fraction + #targets
  local total, chosen, total_duals = Linear.solve(variables, constraints, sum, budget)
  if not total then return nil, chosen end
  for _, key in ipairs(targets) do constraint(coeffs[key], -net_at(coeffs[key], chosen)) end
  for i = 1, count do objective[i] = -1 end
  local minimum, plan = Linear.solve(variables, constraints, objective, budget)
  if not minimum then return nil, plan end
  return plan, nil, intermediate, surplus, {evidence, floor_duals, total_duals}, thermal_rows
end

local function unresolved(groups, imports, exports, raw_in, raw_out, coeffs)
  local burners, materials, categories, fluid_sources = {}, {}, {}, {}
  local affected, pending = {}, {}
  local function add_material(key)
    if materials[key] then return end
    materials[key] = true
    pending[#pending + 1] = key
  end
  local function mark(group)
    for key in pairs(group.inputs) do add_material(key) end
    for key in pairs(group.outputs) do add_material(key) end
  end
  for i, group in ipairs(groups) do
    local burner = group.unresolved
    if burner then
      burner.count = group.count
      burners[#burners + 1] = burner
      affected[i] = true
      mark(group)
      for _, key in ipairs(burner.candidates) do add_material(key) end
      if burner.reason == "no_fuel" then
        if group.fluid_source then
          fluid_sources[#fluid_sources + 1] = group.fluid_source
        else
          for category in pairs(group.burner.fuel_categories) do categories[category] = true end
        end
      end
    end
  end
  if next(categories) then
    local compatible_burner = {fuel_categories = categories}
    for name, item in pairs(prototypes.item) do
      if compatible(item, compatible_burner) then add_material("item/" .. name) end
    end
  end
  for name in pairs(#fluid_sources > 0 and prototypes.fluid or {}) do
    local key = "fluid/" .. name
    for _, source in ipairs(fluid_sources) do
      if FluidFuel.compatible(source, key) then add_material(key); break end
    end
  end

  -- A shared balance constraint can also change another recipe's achievable rate.
  local index = 1
  while index <= #pending do
    local key = pending[index]
    index = index + 1
    if (not imports[key] and (raw_in[key] or 0) > EPS)
      or (not exports[key] and (raw_out[key] or 0) > EPS) then
      for i, coefficient in pairs(coeffs[key]) do
        if coefficient ~= 0 and not affected[i] then
          affected[i] = true
          mark(groups[i])
        end
      end
    end
  end
  return burners, materials, affected
end

function MachineRate.calculate(record, members, ports)
  members = members or Cells.members(record)
  ports = ports or Cells.boundary(record, members)
  local imports, exports = ports.inputs, ports.outputs
  local groups = profiles(members, imports)
  local raw_in, raw_out, raw_net, coeffs = totals(groups)
  local plan, reason, intermediate, surplus, duals, thermal_rows = solve(groups, coeffs, raw_in, raw_out, imports, exports)
  local burners, materials, affected = unresolved(groups, imports, exports, raw_in, raw_out, coeffs)
  local status = plan and "ok" or (reason == "invalid" and "numerical" or reason)
  local result = { rows = {}, net = plan and {} or nil, recipes = groups, bottlenecks = {}, status = status,
    reason = reason, unresolved_burners = burners, unresolved_materials = materials }
  local throttled = false
  for i, group in ipairs(groups) do
    local usage = plan and math.min(1, plan[i] or 0) or 1
    throttled = throttled or usage < 1 - EPS
    group.balanced_cps = plan and not affected[i] and group.max_cps * usage or nil
    group.burner, group.fluid_source, group.productivity = nil, nil, nil
    for _, side in ipairs({"inputs", "outputs"}) do
      local materials = {}
      for _, key in ipairs(keys(group[side])) do
        local raw = group[side][key] * group.max_cps
        local balanced = group.balanced_cps and raw * usage
        materials[#materials + 1] = { key = key, raw = raw, balanced = balanced }
        if plan then add(result.net, key, raw * usage * (side == "inputs" and -1 or 1)) end
      end
      group[side] = materials
    end
  end
  if plan then
    for key, amount in pairs(result.net) do
      if math.abs(amount) < EPS then result.net[key] = 0 end
    end
    for key in pairs(materials) do result.net[key] = false end
  end
  for _, side in ipairs({"outputs", "inputs"}) do
    local sign = side == "outputs" and 1 or -1
    for _, key in ipairs(keys(side == "outputs" and exports or imports)) do
      if not PowerFlow.port(key) then
        local raw = math.max(0, sign * (raw_net[key] or 0))
        local balanced = plan and not materials[key] and math.max(0, sign * (result.net[key] or 0)) or nil
        result.rows[#result.rows + 1] = { side = side, key = key, raw_in = raw_in[key] or 0,
          raw_out = raw_out[key] or 0, raw_net = raw_net[key] or 0, balanced = balanced, gap = balanced and raw - balanced }
      end
    end
  end

  if plan and throttled then
    local function limiting(row)
      for _, values in ipairs(duals) do if (values[row] or 0) > EPS then return true end end
      return false
    end
    for _, key in ipairs(keys(intermediate)) do
      local row = intermediate[key]
      local missing = (raw_out[key] or 0) <= EPS
      local thermal_limit = false
      for _, thermal in ipairs(thermal_rows[key] or {}) do thermal_limit = thermal_limit or limiting(thermal) end
      if not materials[key] and (missing or thermal_limit or limiting(row)) then
        result.bottlenecks[#result.bottlenecks + 1] = { key = key, missing = missing }
      end
    end
    for _, key in ipairs(keys(surplus)) do
      local no_outlet = (raw_in[key] or 0) <= EPS
      if not materials[key] and math.abs(result.net[key] or 0) <= EPS and (no_outlet or limiting(surplus[key])) then
        result.bottlenecks[#result.bottlenecks + 1] = { key = key, surplus = true }
      end
    end
  end
  return result
end

function MachineRate.signature(record, result)
  local parts = {}
  local function append(...)
    for i = 1, select("#", ...) do
      local value = select(i, ...)
      local token = type(value) == "number" and string.format("%.17g", value) or tostring(value)
      parts[#parts + 1] = #token .. ":" .. token
    end
  end
  append(record.id, result.status, result.reason)
  for _, row in ipairs(result.rows) do append(row.side, row.key, row.balanced) end
  for _, group in ipairs(result.recipes) do
    append(group.machine, group.recipe, group.count, group.max_cps, group.balanced_cps)
    for _, side in ipairs({"inputs", "outputs"}) do
      append(side)
      for _, row in ipairs(group[side]) do append(row.key, row.raw) end
    end
    if group.unresolved then
      append(group.unresolved.reason)
      for _, key in ipairs(group.unresolved.candidates) do append(key) end
    end
  end
  return table.concat(parts)
end

function MachineRate.net(record, members, ports)
  local result = MachineRate.calculate(record, members, ports)
  return result.net, result
end

return MachineRate
