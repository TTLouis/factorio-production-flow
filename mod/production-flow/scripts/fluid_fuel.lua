local FluidFuel = {}

local function usable(value)
  return type(value) == "number" and value > 0 and value < math.huge
end

local function filter(source)
  local fluid = source.fluid_box and source.fluid_box.filter
  return type(fluid) == "string" and fluid or fluid and fluid.name
end

function FluidFuel.compatible(source, key)
  if not (source and source.burns_fluid and key:sub(1, 6) == "fluid/") then return false end
  local name = key:sub(7)
  local required = filter(source)
  local fluid = prototypes.fluid and prototypes.fluid[name]
  return (not required or required == name) and fluid and usable(fluid.fuel_value) or false
end

local function supplied(entity, source)
  local box = source.fluid_box
  if box and entity.get_fluid_box_prototype then
    for index = 1, entity.fluids_count do
      local storage = entity.get_fluid_box_prototype(index)
      local matches = storage == box
      if not matches and type(storage) == "table" then
        for _, part in ipairs(storage) do
          if part == box then matches = true; break end
        end
      end
      if matches then
        local fluid = entity.get_fluid(index)
        if fluid then return fluid.name, fluid.temperature end
        local filtered = entity.get_fluid_filter and entity.get_fluid_filter(index)
        if filtered then return filtered.name end
      end
    end
  end
  return filter(source)
end

-- Reading the fuel box by its prototype keeps recipe fluids out of the fuel
-- estimate on machines that have both kinds of fluid connection.
function FluidFuel.resolve(entity, source, candidates)
  if not (source and source.burns_fluid) then return nil, nil, "no_fuel", {} end
  local fluid, temperature = supplied(entity, source)
  local choices = {}
  if fluid then
    choices[1] = "fluid/" .. fluid
  else
    for key in pairs(candidates or {}) do
      if FluidFuel.compatible(source, key) then choices[#choices + 1] = key end
    end
    table.sort(choices)
  end
  if #choices == 0 then return nil, nil, "no_fuel", choices end
  if #choices > 1 then return nil, nil, "ambiguous", choices end
  local key = choices[1]
  local too_cold = temperature and source.minimum_input_temperature and temperature < source.minimum_input_temperature
  local too_hot = temperature and source.maximum_input_temperature and temperature > source.maximum_input_temperature
  if too_cold or too_hot or not FluidFuel.compatible(source, key) or not usable(source.effectivity) then
    return nil, nil, "invalid_fuel", choices
  end
  local joules = prototypes.fluid[key:sub(7)].fuel_value * source.effectivity
  if not usable(joules) then return nil, nil, "invalid_fuel", choices end
  return key, joules, "ok"
end

return FluidFuel
