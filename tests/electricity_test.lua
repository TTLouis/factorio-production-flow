local Electricity = require("scripts.electricity")
local ForceScope = require("scripts.force_scope")

local force, other = { index = 1 }, { index = 2 }
game = { forces = { player = force } }
storage = { force_production = { [2] = { force = other } } }
prototypes = {
  fluid = { steam = { heat_capacity = 200, default_temperature = 15 } },
  entity = { ["heat-exchanger"] = { heat_energy_source_prototype = { min_working_temperature = 500 } } },
}

local function entity(name, kind, properties)
  properties.valid, properties.surface, properties.force = true, { index = 1 }, force
  properties.surface_index = 1
  properties.quality = properties.quality or "normal"
  properties.name, properties.type = name, kind
  return properties
end

local machine = entity("assembling-machine-3", "assembling-machine", {
  quality = "rare", consumption_bonus = 0.6, electric_drain = 200,
  prototype = {
    electric_energy_source_prototype = { drain = 170 },
    get_max_energy_usage = function(quality) assert(quality == "rare"); return 10000 end,
  },
})
local efficient = entity("electric-furnace", "furnace", {
  consumption_bonus = -0.95,
  prototype = { electric_energy_source_prototype = { drain = 100 }, get_max_energy_usage = function() return 3000 end },
})
local burner = entity("steel-furnace", "furnace", { prototype = { get_max_energy_usage = function() error("burner") end } })
local turbine = entity("steam-turbine", "generator", {
  quality = "normal", energy_generated_last_tick = 50000,
  prototype = { get_max_energy_production = function(quality) assert(quality == "normal"); return 97000 end },
})
local solar = setmetatable(entity("solar-panel", "solar-panel", {
  prototype = { get_max_energy_production = function() return 1000 end },
}), { __index = function(_, key) error("Unsupported solar property " .. key) end })
local accumulator = entity("accumulator", "accumulator", { energy = 3000000, electric_buffer_size = 8000000 })
local fluid_reads = 0
local tank = entity("storage-tank", "storage-tank", { fluids_count = 3, get_fluid = function(index)
  fluid_reads = fluid_reads + 1
  if index == 1 then return { name = "steam", temperature = 500, amount = 25000 } end
  if index == 2 then return { name = "water", temperature = 100, amount = 24 } end
  if index == 3 then return { name = "steam", temperature = 165, amount = 25000 } end
  error("out-of-range fluid storage")
end })
local reactor = entity("nuclear-reactor", "reactor", {
  temperature = 700, prototype = { heat_buffer_prototype = { specific_heat = 10000000 } },
})
local pipe = entity("heat-pipe", "heat-pipe", {
  temperature = 550, prototype = { heat_buffer_prototype = { specific_heat = 1000000 } },
})
local cold = entity("cold-heat-pipe", "heat-pipe", {
  temperature = 300, prototype = { heat_buffer_prototype = { specific_heat = 1000000 } },
})
local exchanger = entity("hot-exchanger", "boiler", {
  temperature = 540, prototype = { heat_energy_source_prototype = { specific_heat = 800000, min_working_temperature = 525 } },
})
local invalid = setmetatable({ valid = false }, { __index = function(_, key) error("Invalid entity read " .. key) end })
local foreign = entity("foreign-turbine", "generator", { prototype = turbine.prototype, energy_generated_last_tick = 700 })
foreign.force = other
local distant = entity("distant-tank", "storage-tank", { get_fluid = function() error("wrong surface") end })
distant.surface_index = 2
local record = {
  surface_index = 1, members = { [1] = machine, [2] = efficient, [3] = burner, [13] = invalid },
  power_members = { [4] = turbine, [5] = solar, [6] = accumulator, [7] = tank, [8] = reactor, [9] = pipe,
    [10] = cold, [11] = exchanger, [12] = foreign, [13] = invalid, [14] = distant },
}

local metrics = Electricity.cell(record)
assert(metrics.consumer_count == 2 and metrics.draw_w == (10000 * 1.6 + 200 + 3000 * 0.2 + 100) * 60)
assert(metrics.generator_count == 2 and metrics.capacity_w == 5880000 and metrics.generated_w == 3000000)
assert(metrics.partial, "solar output lacks a last-tick reading")
assert(metrics.stored_j == 3000000 and metrics.storage_capacity_j == 8000000)
assert(fluid_reads == 3 and metrics.steam_j == 3175000000)
assert(metrics.heat_j == 1750000000 + 25000000 + 12000000)

local summary = Electricity.summary(record)
assert(summary.draw_w == metrics.draw_w and summary.generated_w == metrics.generated_w and summary.stored_j == metrics.stored_j)
assert(summary.heat_j == 0 and summary.steam_j == 0 and fluid_reads == 3, "summary reads no thermal storage")
assert(ForceScope.run(other, Electricity.cell, record).generator_count == 1)
assert(ForceScope.run(other, Electricity.cell, record).generated_w == 700 * 60)

turbine.energy_generated_last_tick = 0
local stopped = Electricity.cell({ surface_index = 1, power_members = { [4] = turbine } })
assert(stopped.generated_w == 0 and not stopped.partial)
local old = Electricity.cell({ surface_index = 1, members = {} })
assert(old.generated_w == nil and old.draw_w == 0 and old.heat_j == 0 and not old.partial)
assert(Electricity.cell({ surface_index = 1, power_members = { reactor, pipe } }).heat_j == 2050000000)

local heat_reads, prototype_reads = 0, 0
local heat_members = {}
for unit = 4100, 1, -1 do
  heat_members[unit] = setmetatable(entity("heat-pipe", "heat-pipe", {}), {
    __index = function(_, key)
      if key == "prototype" then prototype_reads = prototype_reads + 1; return pipe.prototype end
      assert(key == "temperature")
      heat_reads = heat_reads + 1
      return 501
    end,
  })
end
local large_heat_selection = { surface_index = 1, power_members = heat_members }
heat_members[4101] = tank
local large_heat = Electricity.cell(large_heat_selection)
assert(not large_heat.partial and heat_reads == 4100 and prototype_reads == 1 and large_heat.heat_j == 4100000000)
assert(large_heat.steam_j == 3175000000, "large heat selections still read the steam reserve")
Electricity.summary(large_heat_selection)
assert(heat_reads == 4100 and prototype_reads == 1, "ordinary summary must not scan heat buffers")
local large_tank = entity("modded-tank", "storage-tank", { fluids_count = 65535, get_fluid = function(index)
  assert(index <= 1024)
  fluid_reads = fluid_reads + 1
end })
fluid_reads = 0
local bounded_fluid = Electricity.cell({ surface_index = 1, power_members = { large_tank, tank } })
assert(bounded_fluid.partial and fluid_reads == 1024 and bounded_fluid.steam_j == 0)

assert(Electricity.watts(0) == "0 W" and Electricity.watts(999999) == "1 MW" and Electricity.watts(nil) == "—")
assert(Electricity.joules(5820000) == "5.82 MJ" and Electricity.joules(2.426e9) == "2.43 GJ")
print("ELECTRICITY METRICS PASS: scope, quality, drain, generation, charge, thermal reserves, limits and details")
