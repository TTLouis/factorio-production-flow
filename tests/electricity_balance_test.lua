local Balance = require("scripts.electricity_balance")

local force = { valid = true, index = 1, name = "player" }
local other = { valid = true, index = 2, name = "other" }
game = { tick = 0, forces = { player = force } }
storage = {}
prototypes = { entity = {}, fluid = {} }
local surface = { valid = true, index = 1 }
local poles, scans = {}, 0
surface.find_entities_filtered = function(filter)
  assert(filter.type == "electric-pole")
  scans = scans + 1
  return poles
end

local function grid(ids, demand, delivered)
  local samples = 0
  local network = { valid = true, sub_networks = {} }
  for i, id in ipairs(ids) do
    network.sub_networks[i] = { valid = true, id = id, parent_network = network }
  end
  local flow = {
    primary_demand = demand / 4, primary_demand_usage = demand > 0 and delivered / demand or 0,
    secondary_demand = demand * 3 / 4, secondary_demand_usage = demand > 0 and delivered / demand or 0,
    primary_output = 2, primary_output_usage = 0.5,
    secondary_output = 24, secondary_output_usage = 0.125,
    solar_output = 8, solar_output_usage = 0.25,
    tertiary_demand = 100, tertiary_demand_usage = 0.5,
    tertiary_output = 100, tertiary_output_usage = 0.25,
    accumulator_energy = 2000, accumulator_capacity = 5000,
  }
  setmetatable(network, { __index = function(_, key)
    assert(key == "flow_last_tick")
    samples = samples + 1
    return flow
  end })
  return network, function() return samples end
end

local function pole(unit, owner, sub)
  local entity = { valid = true, type = "electric-pole", unit_number = unit, force = owner, surface = surface, electric_network = sub }
  poles[#poles + 1] = entity
  return entity
end

local connected, reads = grid({ 20, 10 }, 12, 3)
local left, right = table.unpack(connected.sub_networks)
local right_first = pole(9, force, right)
local right_lowest = pole(4, force, right)
pole(1, force, left)
local empty = grid({ 30 }, 0, 0)
pole(5, force, empty.sub_networks[1])
local enemy_grid = grid({ 40 }, 25, 25)
pole(6, other, enemy_grid.sub_networks[1])

local rows, by_subnet, by_anchor = Balance.networks(surface, force)
assert(scans == 1 and reads() == 1 and #rows == 2, "Each connected grid is read once per refresh")
local live = rows[1]
assert(live == by_subnet[10] and live == by_subnet[20] and live.id == 10 and live.pole == right_lowest)
assert(live.network == connected and by_anchor["1"] == live and by_anchor["9"] == live and by_anchor["4"] == live)
assert(live.requested_w == 720 and live.delivered_w == 180 and live.satisfaction == 0.25)
assert(live.generated_w == 360, "Generation counts the used output of three priority groups and excludes tertiary output")
assert(live.stored_j == 2000 and live.storage_capacity_j == 5000)
assert(live.tertiary_in_w == 3000 and live.tertiary_out_w == 1500, "Storage flows stay separate from ordinary demand")
assert(rows[2].requested_w == 0 and not rows[2].satisfaction and not by_subnet[40])
local summary = Balance.summary(rows)
assert(summary.count == 2 and summary.measured == 2 and summary.generated_w == 720)
assert(summary.requested_w == 720 and summary.delivered_w == 180 and summary.satisfaction == 0.25)
assert(summary.net_w == 0 and summary.stored_j == 4000 and summary.storage_capacity_j == 10000)
local near_zero = Balance.summary({ {generated_w = 0.1 + 0.2, requested_w = 0.3, delivered_w = 0.3} })
assert(near_zero.net_w == 0 and near_zero.stored_j == nil, "Suppress floating-point residue and unknown storage")
local idle = Balance.summary({ rows[2] })
assert(idle.requested_w == 0 and idle.satisfaction == nil)
local no_grids = Balance.summary({})
assert(no_grids.count == 0 and no_grids.measured == 0 and no_grids.requested_w == nil)

local split = grid({}, 10, 10)
split.sub_networks = { right }
connected.sub_networks = { left }
right.parent_network = split
rows = Balance.networks(surface, force)
assert(scans == 1 and #rows == 3, "A known switch split does not scan the surface")
right_lowest.valid = false
rows, by_subnet, by_anchor = Balance.networks(surface, force)
assert(not by_anchor["4"] and by_anchor["9"] == by_subnet[10] and by_anchor["1"] == by_subnet[20])
assert(scans == 2 and #rows == 3, "An invalid cached landmark rediscovers the remaining poles")
assert(by_subnet[10] ~= by_subnet[20] and by_subnet[10].pole == right_first)
assert(by_subnet[10].satisfaction == 1 and by_subnet[20].satisfaction == 0.25)
summary = Balance.summary(rows)
assert(summary.satisfaction == 13 / 22, "Surface satisfaction must be weighted by requested power")
assert(summary.net_w == -240, "Net subtracts requested rather than delivered power")

local enemy_sub = enemy_grid.sub_networks[1]
split.sub_networks = { right, enemy_sub }
enemy_sub.parent_network = split
rows, by_subnet = Balance.networks(surface, force)
assert(by_subnet[10].shared and not by_subnet[10].network and not by_subnet[10].requested_w and not by_subnet[40])
summary = Balance.summary(rows)
assert(summary.count == 3 and summary.measured == 2 and summary.requested_w == 720 and summary.satisfaction == 0.25,
  "A shared grid must count toward scope coverage without contributing to totals")
assert(summary.stored_j == 4000 and summary.storage_capacity_j == 10000)
local unavailable = Balance.summary({ by_subnet[10], {id = 99} })
assert(unavailable.count == 2 and unavailable.measured == 0 and unavailable.generated_w == nil)
local unknown_sub = { valid = true, id = 50, parent_network = split }
split.sub_networks = { right, unknown_sub }
rows, by_subnet = Balance.networks(surface, force)
assert(by_subnet[10].shared and not by_subnet[10].requested_w and not by_subnet[50],
  "A global or out-of-scope subnetwork cannot expose totals")
pole(29, force, unknown_sub)
Balance.refresh(surface)
rows, by_subnet = Balance.networks(surface, force)
assert(scans == 3 and by_subnet[10] == by_subnet[50] and by_subnet[50].requested_w == 600)

local ship_grid, ship_reads = grid({ 60 }, 20, 15)
local ship_sub = ship_grid.sub_networks[1]
local ship_poles, ship_scans = {}, 0
local ship = {
  valid = true, index = 2, has_global_electric_network = true, global_electric_network = ship_sub,
  platform = { valid = true, name = "Platform 7", force = force },
  find_entities_filtered = function(filter)
    assert(filter.type == "electric-pole")
    ship_scans = ship_scans + 1
    return ship_poles
  end,
}
Balance.refresh(ship)
local ship_rows, ship_grids = Balance.networks(ship, force)
assert(ship_reads() == 1 and ship_scans == 0 and #ship_rows == 1 and ship_grids[60] == ship_rows[1])
assert(ship_rows[1].platform_name == "Platform 7" and not ship_rows[1].pole and ship_rows[1].requested_w == 1200)
assert(Balance.summary(ship_rows).satisfaction == 0.75)
ship_rows = Balance.networks(ship, other)
assert(#ship_rows == 0 and ship_reads() == 1, "A spectator of another force must not see the platform's power")

local local_pole_sub = { valid = true, id = 61, parent_network = ship_grid }
ship_grid.sub_networks[2] = local_pole_sub
ship_poles[1] = { valid = true, unit_number = 70, force = force, surface = ship, electric_network = local_pole_sub }
ship_rows, ship_grids = Balance.networks(ship, force)
assert(ship_reads() == 2 and ship_scans == 1 and #ship_rows == 1 and not ship_rows[1].shared)
assert(ship_grids[60] == ship_rows[1] and ship_grids[61] == ship_rows[1] and ship_rows[1].stored_j == 2000)
Balance.networks(ship, force)
assert(ship_reads() == 3 and ship_scans == 1, "The platform reads its grid once per refresh and caches its pole landmarks")

local unscoped = { valid = true, id = 62, parent_network = ship_grid }
ship_grid.sub_networks[3] = unscoped
ship_rows, ship_grids = Balance.networks(ship, force)
assert(ship_rows[1].shared and not ship_rows[1].requested_w and not ship_grids[62] and ship_reads() == 3 and ship_scans == 1,
  "A platform's global grid must not expose readings shared with an unscoped subnetwork")
ship_poles[2] = { valid = true, unit_number = 71, force = other, surface = ship, electric_network = unscoped }
Balance.refresh(ship, other)
assert(ship_scans == 1, "Rescan cannot discover poles for another force's platform")
Balance.refresh(ship)
ship_rows, ship_grids = Balance.networks(ship, force)
assert(ship_rows[1].shared and not ship_grids[62] and ship_reads() == 3 and ship_scans == 2,
  "An explicit rescan still withholds readings shared with a foreign pole")
ship_poles[2].force = force
ship_rows, ship_grids = Balance.networks(ship, force)
assert(not ship_rows[1].shared and ship_grids[62] == ship_rows[1] and ship_reads() == 4 and ship_scans == 2,
  "Cached pole landmarks recheck their current force")

local machine_prototype = { electric_energy_source_prototype = { drain = 1 }, get_max_energy_usage = function() return 3 end }
local function machine(unit, owner, networks)
  return { valid = true, force = owner, unit_number = unit, surface = surface, type = "assembling-machine",
    prototype = machine_prototype, electric_networks = networks }
end
local solar = { valid = true, unit_number = 200, force = force, surface = surface, type = "solar-panel",
  electric_networks = { left }, prototype = { get_max_energy_production = function() return 10 end } }
local plant = { name = "Plant", surface_index = 1, power_members = { [200] = solar },
  members = { machine(1, force, { left, right }), machine(2, force, {}), machine(3, other, { enemy_sub }) } }
local cell_grids = Balance.cell_grids(plant, surface, force)
assert(#cell_grids == 2 and cell_grids[1].id == 10 and cell_grids[2].id == 20,
  "Cell connections map to unique grids scoped to the owner and surface")
assert(#Balance.cell_grids(plant, ship, force) == 0)
assert(#Balance.cell_grids(plant, surface, other) == 1, "Grid membership uses the active force")

local new_grid = grid({ 95 }, 15, 5)
local fresh = pole(95, force, new_grid.sub_networks[1])
Balance.on_pole_changed(fresh)
rows, by_subnet, by_anchor = Balance.networks(surface, force)
assert(scans == 4 and #rows == 4 and by_subnet[95] == by_anchor["95"],
  "A new isolated grid appears after the initial scan without a manual refresh")
Balance.networks(surface, force)
assert(scans == 4, "Reconciliation clears the surface dirty flag")
Balance.on_force_changed()
Balance.networks(surface, force)
assert(scans == 5, "A force change rechecks pole ownership")
Balance.on_surface_deleted(surface.index)
assert(not storage.balance_electricity_poles[surface.index])

local function check_copper_split(immediate)
  local start_scans = scans
  local main_grid, detached_grid = grid({ 100 }, 12, 12), grid({ 101 }, 3, 3)
  local main_sub, detached_sub = main_grid.sub_networks[1], detached_grid.sub_networks[1]
  poles = {}
  local first, second, detached = pole(100, force, main_sub), pole(101, force, main_sub), pole(102, force, main_sub)
  local initial, _, anchors = Balance.networks(surface, force)
  assert(scans == start_scans + 1 and #initial == 1 and anchors["100"] == initial[1] and anchors["101"] == initial[1])
  assert(not anchors["102"], "Only the two lowest poles should be cached initially")

  -- Copper wires change the pole's network without a pole event or invalidating either landmark.
  detached.electric_network = detached_sub
  local cell = { surface_index = surface.index,
    members = { machine(103, force, { main_sub, detached_sub }), machine(104, force, { detached_sub }) } }
  if immediate then
    local grids = Balance.cell_grids(cell, surface, force)
    assert(scans == start_scans + 2 and #grids == 2 and grids[1].pole == first and grids[2].pole == detached,
      "Cells must rediscover the split immediately and link each grid only once")
  else
    game.tick = game.tick + 1799
    assert(#Balance.networks(surface, force) == 1 and scans == start_scans + 1,
      "Balance should reuse landmarks before the rediscovery interval")
    game.tick = game.tick + 1
    assert(scans == start_scans + 1, "Elapsed time alone must not rescan")
  end
  local current, subnetworks, current_anchors = Balance.networks(surface, force)
  assert(scans == start_scans + 2 and #current == 2 and first.valid and second.valid)
  assert(subnetworks[100] == current_anchors["100"] and subnetworks[100] == current_anchors["101"])
  assert(subnetworks[101] == current_anchors["102"] and subnetworks[101].network == detached_grid)
  local grids = Balance.cell_grids(cell, surface, force)
  assert(scans == start_scans + 2 and #grids == 2 and grids[2].id == 101 and grids[2].anchor == "102",
    "The detached grid must remain linked through its new anchor without another scan")
  Balance.on_surface_deleted(surface.index)
end

check_copper_split(false)
check_copper_split(true)
print("ELECTRICITY BALANCE OK: periodic and immediate copper-wire split discovery, measured load and scoped grids")
