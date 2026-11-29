-- Full-speed ratio check for one cell. Pure: it reads only the tables passed in,
-- so the offline suite can drive it with synthetic recipes.
--
-- rates:   recipe name -> { normal = crafts/s, bonus = productivity crafts/s,
--          machines = machine count, entities = { entity name -> count } }
--          (Capacity.rates output).
-- recipes: recipe name -> { ingredients = { { key, amount } },
--          products = { { key, amount, prod } } } (storage.graph.recipes).
-- fuels:   material key -> { recipe name -> burned per second } (optional).
--
-- An intermediate is a material the cell both makes and uses. Each line is
-- balanced on its own by changing the number of machines on the recipe that
-- makes it, never its users: a deficit adds ceil(deficit / per-machine output)
-- machines and a surplus removes floor(surplus / per-machine output), so a
-- suggested removal never creates a deficit. The per-machine output is the
-- recipe's net output of that material averaged over the cell's own machines
-- (their speed, modules and productivity). With several making recipes the one
-- with the most machines is adjusted, ties broken by recipe name.
local Ratio = {}

-- Rates within this share of the larger side count as balanced.
Ratio.TOLERANCE = 0.001
Ratio.EPSILON = 1e-6

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map or {}) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

-- The entity most of a recipe's machines use; ties go to the first name.
local function main_entity(entities)
  local best, count
  for _, name in ipairs(sorted_keys(entities)) do
    if not best or entities[name] > count then best, count = name, entities[name] end
  end
  return best
end

local function balanced(net, scale)
  return math.abs(net) <= math.max(Ratio.EPSILON, Ratio.TOLERANCE * scale)
end

function Ratio.compute(rates, recipes, fuels)
  local made, used, by_recipe = {}, {}, {}
  local function add(key, name, amount, producing)
    if producing then made[key] = (made[key] or 0) + amount
    else used[key] = (used[key] or 0) + amount end
    local per = by_recipe[key] or {}
    by_recipe[key] = per
    per[name] = (per[name] or 0) + (producing and amount or -amount)
  end
  for _, name in ipairs(sorted_keys(rates)) do
    local rate, recipe = rates[name], recipes[name]
    if recipe then
      for _, input in ipairs(recipe.ingredients or {}) do
        add(input.key, name, rate.normal * input.amount, false)
      end
      for _, output in ipairs(recipe.products or {}) do
        add(output.key, name, rate.normal * output.amount + (rate.bonus or 0) * (output.prod or 0), true)
      end
    end
  end
  for _, key in ipairs(sorted_keys(fuels)) do
    local users = fuels[key]
    for _, name in ipairs(sorted_keys(users)) do add(key, name, users[name], false) end
  end

  local result = { lines = {}, outputs = {}, inputs = {} }
  local keys = {}
  for key in pairs(made) do keys[key] = true end
  for key in pairs(used) do keys[key] = true end
  for _, key in ipairs(sorted_keys(keys)) do
    local m, u = made[key] or 0, used[key] or 0
    local net, scale = m - u, math.max(m, u)
    local intermediate = m > Ratio.EPSILON and u > Ratio.EPSILON
    if intermediate then
      local line = { key = key, made = m, used = u, net = net, relative = scale > 0 and math.abs(net) / scale or 0 }
      if balanced(net, scale) then
        line.status, line.relative = "balanced", 0
      else
        line.status = net > 0 and "surplus" or "deficit"
        local best, best_machines
        for _, name in ipairs(sorted_keys(by_recipe[key])) do
          if by_recipe[key][name] > Ratio.EPSILON then
            local machines = rates[name].machines or 1
            if not best or machines > best_machines then best, best_machines = name, machines end
          end
        end
        if best then
          local per_machine = by_recipe[key][best] / best_machines
          line.recipe, line.machines, line.per_machine = best, best_machines, per_machine
          line.entity = main_entity(rates[best].entities)
          if net < 0 then
            line.change = math.ceil(-net / per_machine - 1e-9)
          else
            line.change = -math.min(best_machines, math.floor(net / per_machine + 1e-9))
          end
        end
      end
      result.lines[#result.lines + 1] = line
    end
    if not balanced(net, scale) then
      local list = net > 0 and result.outputs or result.inputs
      list[#list + 1] = { key = key, rate = math.abs(net), intermediate = intermediate }
    end
  end

  table.sort(result.lines, function(a, b)
    if a.relative ~= b.relative then return a.relative > b.relative end
    return a.key < b.key
  end)
  local function by_rate(a, b)
    if a.rate ~= b.rate then return a.rate > b.rate end
    return a.key < b.key
  end
  table.sort(result.outputs, by_rate)
  table.sort(result.inputs, by_rate)
  -- The intermediate furthest short of its users limits the cell; its users
  -- can run at made / used of full speed.
  for _, line in ipairs(result.lines) do
    if line.status == "deficit" then
      local short = -line.net / line.used
      if not result.limiting or short > result.limiting_short then
        result.limiting, result.limiting_short = line, short
      end
    end
  end
  if result.limiting then
    result.limiting.limiting = true
    result.limiting_fraction = result.limiting.made / result.limiting.used
  end
  result.limiting_short = nil
  return result
end

return Ratio
