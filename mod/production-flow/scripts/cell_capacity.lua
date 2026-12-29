local Sampler = require("scripts.sampler")
local Selection = require("shared.cell_selection")
local FluidFuel = require("scripts.fluid_fuel")

local Capacity = {}
local FUEL_INDEX_VERSION = 1

function Capacity.index()
  local filters, burners = {}, {}
  for _, kind in ipairs(Selection.types) do
    filters[#filters + 1] = { filter = "type", type = kind, mode = "or" }
  end
  for name, entity in pairs(prototypes.get_entity_filtered(filters)) do
    local burner = entity.burner_prototype
    local fluid = entity.fluid_energy_source_prototype
    if burner then
      burners[name] = { fuel_categories = burner.fuel_categories, effectivity = burner.effectivity }
    elseif fluid and fluid.burns_fluid then
      burners[name] = { fluid = true }
    end
  end
  storage.cell_burner_prototypes = burners
  storage.cell_fuel_index_version = FUEL_INDEX_VERSION
  return burners
end

function Capacity.fuel_index()
  local index = storage.cell_burner_prototypes
  if index and (storage.cell_fuel_index_version == FUEL_INDEX_VERSION or not prototypes.get_entity_filtered) then
    return index
  end
  return Capacity.index()
end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function fuel_for(machine, burner, candidates)
  local live = machine.burner
  local burning = live and live.currently_burning
  if burning then
    local item = burning.name
    if type(item) == "string" then return prototypes.item[item] end
    return item
  end
  local fuel
  for key in pairs(candidates) do
    local item = key:sub(1, 5) == "item/" and prototypes.item[key:sub(6)]
    for _, category in ipairs(item and item.fuel_categories or {}) do
      if burner.fuel_categories[category] then
        if fuel and fuel.name ~= item.name then return nil end
        fuel = item
      end
    end
  end
  return fuel
end

-- Full-speed crafts and estimated burner demand, grouped by fuel and recipe.
-- A stopped burner uses an unambiguous fuel from the cell's products or inputs.
function Capacity.start_rates(members, shared, inputs, estimate_fuel, force, surface_index)
  local recipes = storage.graph and storage.graph.recipes
  return { members = members, shared = shared, inputs = inputs, rates = {}, fuels = {}, burners = {},
    force = force, surface_index = surface_index,
    units = recipes and sorted_keys(members) or {}, at = 1,
    index = recipes and estimate_fuel and Capacity.fuel_index() }
end

local function readable(machine, work)
  if work.surface_index then return Selection.in_scope(machine, work.force, work.surface_index) end
  return machine.valid ~= false
end

function Capacity.step_rates(work, limit)
  local rates, fuels, burners = work.rates, work.fuels, work.burners
  local members, shared, index = work.members, work.shared, work.index
  local recipes = storage.graph and storage.graph.recipes
  while work.at <= #work.units and limit > 0 do
    local unit = work.units[work.at]
    work.at, limit = work.at + 1, limit - 1
    if not (shared and shared[unit]) then
      local machine = members[unit]
      local name, force_recipe
      if readable(machine, work) then name, force_recipe = Sampler.current_recipe(machine) end
      local recipe = recipes[name]
      if recipe and recipe.energy > 0 then
        local normal = machine.crafting_speed / recipe.energy
        local bonus = Sampler.craft_productivity(machine, name, force_recipe, recipe)
        local rate = rates[name] or { normal = 0, bonus = 0, machines = 0, entities = {} }
        rate.normal, rate.bonus = rate.normal + normal, rate.bonus + normal * bonus
        -- The ratio check sizes machine changes from these counts.
        rate.machines = rate.machines + 1
        rate.entities[machine.name] = (rate.entities[machine.name] or 0) + 1
        rates[name] = rate

        local burner = index and index[machine.name]
        if burner then burners[#burners + 1] = { machine = machine, burner = burner, recipe = name } end
      end
    end
  end

  if work.at <= #work.units then return limit end
  if #burners == 0 then return limit, rates, fuels end
  if not work.candidates then
    local candidates = {}
    for key in pairs(work.inputs or {}) do candidates[key] = true end
    for name, rate in pairs(rates) do
      for _, product in ipairs(recipes[name].products) do
        if rate.normal * product.amount + rate.bonus * product.prod > 0 then candidates[product.key] = true end
      end
    end
    work.candidates, work.burner_at = candidates, 1
  end
  while work.burner_at <= #burners and limit > 0 do
    local entry = burners[work.burner_at]
    work.burner_at, limit = work.burner_at + 1, limit - 1
    local machine, burner = entry.machine, entry.burner
    local key, joules
    if readable(machine, work) then
      if burner.fluid then
        key, joules = FluidFuel.resolve(machine, machine.prototype.fluid_energy_source_prototype, work.candidates)
      else
        local fuel = fuel_for(machine, burner, work.candidates)
        if fuel and fuel.fuel_value > 0 and burner.effectivity > 0 then
          key, joules = "item/" .. fuel.name, fuel.fuel_value * burner.effectivity
        end
      end
    end
    if key then
      local energy = machine.prototype.get_max_energy_usage(machine.quality) * 60
      local usage = energy * math.max(0.2, 1 + (machine.consumption_bonus or 0))
      local users = fuels[key] or {}
      users[entry.recipe] = (users[entry.recipe] or 0) + usage / joules
      fuels[key] = users
    end
  end
  if work.burner_at > #burners then return limit, rates, fuels end
  return limit
end

function Capacity.rates(members, shared, inputs, estimate_fuel)
  local _, rates, fuels = Capacity.step_rates(Capacity.start_rates(members, shared, inputs, estimate_fuel), math.huge)
  return rates, fuels
end

function Capacity.flows(rates, consume, produce)
  for _, name in ipairs(sorted_keys(rates)) do
    local rate, recipe = rates[name], storage.graph.recipes[name]
    for _, input in ipairs(recipe.ingredients) do
      consume(name, input.key, rate.normal * input.amount)
    end
    for _, output in ipairs(recipe.products) do
      produce(name, output.key, rate.normal * output.amount + rate.bonus * output.prod)
    end
  end
end

return Capacity
