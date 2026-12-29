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
local cell_grids, _, grid_by_unit = Balance.cell_grids(plant, surface, force, nil, true)
assert(#cell_grids == 2 and cell_grids[1].id == 10 and cell_grids[2].id == 20,
  "Cell connections map to unique grids scoped to the owner and surface")
assert(grid_by_unit[200] == 20 and not grid_by_unit[1] and not grid_by_unit[2])
plant.members[1].electric_networks = {right, unknown_sub}
local _, _, joined = Balance.cell_grids(plant, surface, force, nil, true)
assert(joined[1] == 10, "Different subnetworks can resolve to the same grid row")
plant.members[1].electric_networks = {left, right}
assert(#Balance.cell_grids(plant, ship, force) == 0)
assert(#Balance.cell_grids(plant, surface, other) == 1, "Grid membership uses the active force")

do
  local local_surface = { valid = true, index = 3 }
  local network = grid({ 96 }, 15, 5)
  local subnet = network.sub_networks[1]
  local pole_subnet = { valid = true, id = subnet.id, parent_network = network }
  local local_pole = { valid = true, type = "electric-pole", unit_number = 96, force = force, surface = local_surface,
    position = { x = 0, y = 0 }, electric_network = pole_subnet }
  local member = machine(97, force, { subnet })
  member.surface, member.position = local_surface, { x = 1, y = 0 }
  local_surface.find_entities_filtered = function(filter)
    if filter.type == "electric-pole" then return { local_pole } end
    return { local_pole, member }
  end
  local grids, internal_only = Balance.cell_grids({ surface_index = local_surface.index, members = { [97] = member } },
    local_surface, force)
  assert(#grids == 1 and grids[1].internal and internal_only[97],
    "An internal grid must match distinct subnetwork proxies by ID")
  Balance.on_surface_deleted(local_surface.index)
end

do
  local local_surface = { valid = true, index = 4 }
  local network = grid({ 96 }, 15, 5)
  local subnet = network.sub_networks[1]
  local poles = {
    { valid = true, unit_number = 96, force = force, surface = local_surface,
      position = { x = 0, y = 0 }, electric_network = subnet },
    { valid = true, unit_number = 97, force = force, surface = local_surface,
      position = { x = 500, y = 0 }, electric_network = subnet },
  }
  local member = machine(98, force, { subnet })
  member.surface = local_surface
  member.bounding_box = { left_top = { x = 0, y = 0 }, right_bottom = { x = 500, y = 1 } }
  local queries, count = 0, 255
  local_surface.find_entities_filtered = function(filter)
    if filter.type == "electric-pole" then return poles end
    queries = queries + 1
    assert(filter.limit == 256, "The engine query must cap its results")
    local entities = {}
    for i = 1, count do entities[i] = member end
    return entities
  end
  local cell = { surface_index = local_surface.index, members = { [98] = member } }
  local grids, internal = Balance.cell_grids(cell, local_surface, force)
  assert(not grids[1].internal and not internal[98] and queries == 0,
    "Skip the entity query even when both distant poles fit inside the cell")
  poles[2].position = { x = 0, y = 500 }
  member.bounding_box.right_bottom = { x = 1, y = 500 }
  Balance.refresh(local_surface, force)
  grids, internal = Balance.cell_grids(cell, local_surface, force)
  assert(not grids[1].internal and not internal[98] and queries == 0,
    "The same cap applies to tall grids")
  poles[2].position = { x = 0, y = 8 }
  Balance.refresh(local_surface, force)
  grids, internal = Balance.cell_grids(cell, local_surface, force)
  assert(grids[1].internal and internal[98] and queries == 1)
  count = 256
  grids, internal = Balance.cell_grids(cell, local_surface, force)
  assert(not grids[1].internal and not internal[98] and queries == 2,
    "A saturated query cannot establish that every connected member is inside the cell")
  Balance.on_surface_deleted(local_surface.index)
end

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
    assert(scans == start_scans + 1 and #grids == 2 and grids[1].pole == first and grids[2].pole == detached,
      "Cells recover an eventless split immediately from the cached pole references")
  else
    game.tick = game.tick + 1
    Balance.on_tick(game.tick)
    assert(scans == start_scans + 1, "Rolling validation must not search the surface")
  end
  local current, subnetworks, current_anchors = Balance.networks(surface, force)
  assert(scans == start_scans + 1 and #current == 2 and first.valid and second.valid)
  assert(subnetworks[100] == current_anchors["100"] and subnetworks[100] == current_anchors["101"])
  assert(subnetworks[101] == current_anchors["102"] and subnetworks[101].network == detached_grid)
  local grids = Balance.cell_grids(cell, surface, force)
  assert(scans == start_scans + 1 and #grids == 2 and grids[2].id == 101 and grids[2].anchor == "102",
    "The detached grid must remain linked through its new anchor without another scan")
  Balance.on_surface_deleted(surface.index)
end

check_copper_split(false)
check_copper_split(true)

do
  poles = {}
  local start_scans = scans
  local old_grid, added_grid = grid({ 102 }, 3, 3), grid({ 103 }, 3, 3)
  pole(100, force, old_grid.sub_networks[1])
  assert(#Balance.networks(surface, force) == 1)
  pole(101, force, added_grid.sub_networks[1])
  for _ = 1, 5 do
    game.tick = game.tick + 300
    assert(#Balance.networks(surface, force) == 1 and scans == start_scans + 1)
  end
  game.tick = game.tick + 300
  assert(#Balance.networks(surface, force) == 2 and scans == start_scans + 2,
    "Periodic discovery still finds a newly built pole with no event")
  Balance.on_surface_deleted(surface.index)
end

local function generator(unit, name, kind, x, y, networks)
  return { valid = true, unit_number = unit, name = name, localised_name = name, type = kind,
    position = { x = x, y = y }, electric_networks = networks, surface = surface, force = force }
end

local landmark = { valid = true, unit_number = 8, surface = surface, position = { x = -3.5, y = 1.5 } }
local locatable = { anchor = "8", pole = landmark, caption = "Grid 20", network = connected }
local generators = {
  generator(19, "solar-panel", "solar-panel", 10, 0, { left }),
  generator(10, "solar-panel", "solar-panel", -54, 0, { enemy_sub, left }),
  generator(17, "solar-panel", "solar-panel", 70, 0, { left }),
  generator(9, "steam-engine", "generator", -50, 0, { left }),
  generator(11, "solar-panel", "solar-panel", -55, 0, { right }),
  generator(5, "lightning-rod", "lightning-attractor", -50, 0, { left }),
  generator(6, "accumulator", "accumulator", -50, 0, { left }),
  generator(7, "solar-panel", "solar-panel", -51, 0, { left }),
}
generators[#generators].valid = false
local foreign = generator(4, "solar-panel", "solar-panel", -51, 0, { left })
foreign.force = other
generators[#generators + 1] = foreign
surface.find_entities_filtered = function(filter)
  assert(filter.force == force and table.concat(filter.type, ","):find("burner-generator,fusion-generator,generator,solar-panel", 1, true))
  local found = {}
  for _, entity in ipairs(generators) do
    for _, kind in ipairs(filter.type) do
      if entity.type == kind and entity.force == filter.force then found[#found + 1] = entity end
    end
  end
  return found
end

local function check_locations()
  local targets, omitted = Balance.jump_targets(locatable, surface, force)
  assert(#targets == 4 and omitted == 0)
  assert(targets[1].kind == "landmark" and targets[1].unit_number == 8 and targets[1].entity == landmark)
  assert(targets[2].kind == "generator" and targets[2].entity_name == "solar-panel"
    and targets[2].unit_number == 10 and targets[2].count == 2 and targets[2].x == -54 and targets[2].y == 0)
  assert(targets[3].unit_number == 17 and targets[3].count == 1 and targets[4].unit_number == 9,
    "A generator overlapping two representatives joins the earliest representative")
  assert(targets[3].surface_index == surface.index and targets[3].position.x == 70)
end
check_locations()
for i = 1, math.floor(#generators / 2) do
  local j = #generators - i + 1
  generators[i], generators[j] = generators[j], generators[i]
end
check_locations()

surface.planet = { name = "fulgora" }
local locations = Balance.jump_targets(locatable, surface, force)
assert(#locations == 5 and locations[3].entity_name == "lightning-rod")
surface.planet = nil

for i = 1, 28 do
  generators[#generators + 1] = generator(100 + i, "solar-panel", "solar-panel", 200 + 65 * i, 0, { left })
end
local limited, overflow = Balance.jump_targets(locatable, surface, force)
assert(#limited == 25 and overflow == 7 and limited[25].unit_number == 122)

local onboard = generator(200, "solar-panel", "solar-panel", 5, 5, {})
onboard.surface = ship
ship.find_entities_filtered = function(filter)
  assert(filter.force == force)
  return { onboard }
end
local ship_targets = Balance.jump_targets(ship_rows[1], ship, force)
assert(#ship_targets == 2 and ship_targets[1].kind == "landmark" and ship_targets[2].entity == onboard,
  "The global platform grid includes generators without pole subnetworks")

do
  local scoped_surface = { valid = true, index = 90 }
  local actual, surface_queries, pole_reads = {}, 0, 0
  scoped_surface.count_entities_filtered = function() error("Unexpected surface-wide force count") end
  scoped_surface.find_entities_filtered = function(filter)
    if filter.area then return {} end
    assert(filter.type == "electric-pole" and not filter.force, "Discovery indexes every force in one query")
    surface_queries = surface_queries + 1
    return actual
  end
  local function scoped_pole(unit, owner, sub)
    local pole = { valid = true, type = "electric-pole", unit_number = unit,
      surface = scoped_surface, force = owner, position = { x = 0, y = 0 } }
    setmetatable(pole, { __index = function(_, key)
      if key == "electric_network" then pole_reads = pole_reads + 1; return sub end
    end })
    actual[#actual + 1] = pole
    return pole
  end

  local joined, reads = grid({501, 502}, 10, 10)
  local left, right = table.unpack(joined.sub_networks)
  scoped_pole(1, force, left)
  scoped_pole(2, force, left)
  local unretained = scoped_pole(3, force, left)
  scoped_pole(4, force, right)
  local initial, _, anchors = Balance.networks(scoped_surface, force)
  assert(#initial == 1 and not anchors["3"] and reads() == 1)
  unretained.force = other
  game.tick = game.tick + 1
  local _, remapped = Balance.networks(scoped_surface, force)
  assert(remapped[501].shared and remapped[502].shared and reads() == 1 and surface_queries == 1,
    "An ownership change on an unretained pole withholds the shared grid using cached references")

  unretained.force = force
  game.tick = game.tick + 1
  local member = {valid = true, force = force, surface = scoped_surface, electric_networks = {right},
    position = { x = 0, y = 0 }}
  local record, cache = { surface_index = scoped_surface.index, members = { [5] = member } }, {}
  local _, _, connected = Balance.cell_grids(record, scoped_surface, force, cache, true)
  assert(connected[5] == 501)
  local split = grid({}, 10, 10)
  joined.sub_networks, split.sub_networks, right.parent_network = {left}, {right}, split
  game.tick = game.tick + 1
  local _, _, disconnected = Balance.cell_grids(record, scoped_surface, force, cache, true)
  assert(disconnected[5] == 502, "A staged calculation must resolve a known subnet's new parent after a switch opens")

  local other_grid = grid({503}, 10, 10)
  for unit = 10, 269 do scoped_pole(unit, other, other_grid.sub_networks[1]) end
  local expected_reads = 0
  for id = 1000, 2025 do
    local independent = grid({id}, 10, 10)
    local flow = independent.flow_last_tick
    setmetatable(independent, { __index = function(_, key)
      assert(key == "flow_last_tick")
      expected_reads = expected_reads + 1
      return flow
    end })
    scoped_pole(id, force, independent.sub_networks[1])
  end
  table.remove(actual, 3)
  actual[#actual + 1] = unretained
  Balance.refresh(scoped_surface, force)
  cache = {}
  for _ = 1, 10 do
    game.tick = game.tick + 1
    local checked = pole_reads
    Balance.on_tick(game.tick)
    assert(pole_reads - checked <= 64, "One rolling tick must respect the global pole-read cap")
    local rows, _, current = Balance.cell_grids(record, scoped_surface, force, cache, true)
    assert(current[5] == 502 and not rows[1].shared)
  end
  assert(expected_reads == 1026 and surface_queries == 2,
    "One staged scope reads every stable grid once across ten advancing ticks")
  local _, current = Balance.networks(scoped_surface, force)
  for id = 1000, 2025 do
    assert(current[id].requested_w and not current[id].shared,
      "Unrelated foreign poles never turn independent grids into shared grids")
  end

  unretained.force = other
  for _ = 1, math.ceil(#actual / 64) do
    game.tick = game.tick + 1
    local checked = pole_reads
    Balance.on_tick(game.tick)
    assert(pole_reads - checked <= 64)
  end
  _, current = Balance.networks(scoped_surface, force)
  assert(current[501].shared and not current[502].shared and surface_queries == 2,
    "Rolling validation catches an eventless ownership change beyond the retained landmarks")
  game.tick = game.tick + 361
  local checked = pole_reads
  Balance.on_tick(game.tick)
  Balance.on_tick(game.tick + 1)
  assert(pole_reads == checked and not storage.balance_electricity_pole_watch[scoped_surface.index],
    "No cached entity access continues after the last view's watch expires")
  Balance.on_surface_deleted(scoped_surface.index)
end
print("ELECTRICITY BALANCE OK: periodic and immediate copper-wire split discovery, measured load and scoped grids")
