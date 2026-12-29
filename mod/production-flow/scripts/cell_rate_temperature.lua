local Graph = require("scripts.graph")

local Temperature = {}

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function fluid_recipe(name)
  -- Read the current prototypes so a saved graph built by an earlier version
  -- needs no migration or temperature fields copied into its chart data.
  local prototype = prototypes.recipe and prototypes.recipe[name]
  if not prototype then return {}, {} end
  local inputs, outputs = {}, {}
  for _, ingredient in ipairs(prototype.ingredients or {}) do
    if ingredient.type == "fluid" then
      inputs[#inputs + 1] = { key = "fluid/" .. ingredient.name, amount = ingredient.amount,
        minimum = ingredient.temperature or ingredient.minimum_temperature,
        maximum = ingredient.temperature or ingredient.maximum_temperature }
    end
  end
  for _, product in ipairs(prototype.products or {}) do
    if product.type == "fluid" then
      local base, bonus = Graph.expected_product(product)
      local fluid = prototypes.fluid and prototypes.fluid[product.name]
      local temperature = product.temperature or (fluid and fluid.default_temperature)
      if temperature then
        outputs[#outputs + 1] = { key = "fluid/" .. product.name, temperature = temperature, base = base, bonus = bonus }
      end
    end
  end
  return inputs, outputs
end

-- Keep material names in the chart model. For a fluid with temperature limits,
-- add separate supply pools and allocate their compatible streams to consumers.
-- Separate pools conservatively model routes that do not mix temperatures.
function Temperature.constraints(groups, imports, exports, add_constraint)
  local recipes, fluids = {}, {}
  for _, group in ipairs(groups) do
    if not recipes[group.recipe] then
      local inputs, outputs = fluid_recipe(group.recipe)
      recipes[group.recipe] = { inputs = inputs, outputs = outputs }
      for _, input in ipairs(inputs) do
        if input.minimum or input.maximum then fluids[input.key] = { supply = {}, demand = {} } end
      end
    end
  end
  if not next(fluids) then return #groups, {} end

  for i, group in ipairs(groups) do
    local recipe = recipes[group.recipe]
    local described = {}
    for _, input in ipairs(recipe.inputs) do
      local fluid = fluids[input.key]
      if fluid then
        local amount = input.amount * group.max_cps
        described[input.key] = (described[input.key] or 0) + amount
        fluid.demand[#fluid.demand + 1] = { group = i, amount = amount, minimum = input.minimum, maximum = input.maximum }
      end
    end
    for key, amount in pairs(group.inputs) do
      local remainder = amount * group.max_cps - (described[key] or 0)
      if fluids[key] and remainder > 1e-7 then
        local demand = fluids[key].demand
        demand[#demand + 1] = { group = i, amount = remainder }
      end
    end
    for _, product in ipairs(recipe.outputs) do
      local fluid = fluids[product.key]
      if fluid then
        local supply = fluid.supply[product.temperature] or {}
        fluid.supply[product.temperature] = supply
        supply[i] = (supply[i] or 0) - (product.base + group.productivity * product.bonus) * group.max_cps
      end
    end
  end

  local columns, constrained = #groups, {}
  for _, key in ipairs(sorted_keys(fluids)) do
    local fluid = fluids[key]
    local temperatures = sorted_keys(fluid.supply)
    local rows = {}
    constrained[key] = rows
    for _, demand in ipairs(fluid.demand) do
      local sign = imports[key] and -1 or 1
      local row = { [demand.group] = sign * demand.amount }
      for _, t in ipairs(temperatures) do
        if (not demand.minimum or t >= demand.minimum) and (not demand.maximum or t <= demand.maximum) then
          columns = columns + 1
          row[columns], fluid.supply[t][columns] = -sign, 1
        end
      end
      if not imports[key] then rows[#rows + 1] = add_constraint(row, 0, true)
      else add_constraint(row, 0) end
    end
    for _, t in ipairs(temperatures) do add_constraint(fluid.supply[t], 0, not exports[key]) end
  end
  return columns, constrained
end

return Temperature
