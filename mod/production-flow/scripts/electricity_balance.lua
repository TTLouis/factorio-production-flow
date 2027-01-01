local Loc = require("scripts.locale")
local ForceScope = require("scripts.force_scope")
local Selection = require("shared.cell_selection")

local Balance = {}
local CELL_PADDING = 6
local MAX_INTERNAL_GRID_SPAN, MAX_INTERNAL_GRID_ENTITIES = 160, 256
local MAX_INTERNAL_GRID_SUBNETWORKS = 256
local POLE_CHECKS_PER_TICK, POLE_WATCH_TICKS = 64, 360
local JUMP_RADIUS, MAX_JUMP_CLUSTERS = 64, 24
local GENERATOR_TYPES = {}
for kind in pairs(Selection.generators) do GENERATOR_TYPES[#GENERATOR_TYPES + 1] = kind end
table.sort(GENERATOR_TYPES)
local FULGORA_GENERATOR_TYPES = { table.unpack(GENERATOR_TYPES) }
FULGORA_GENERATOR_TYPES[#FULGORA_GENERATOR_TYPES + 1] = "lightning-attractor"

local function extend(bounds, min_x, min_y, max_x, max_y)
  bounds.min_x = math.min(bounds.min_x or min_x, min_x)
  bounds.min_y = math.min(bounds.min_y or min_y, min_y)
  bounds.max_x = math.max(bounds.max_x or max_x, max_x)
  bounds.max_y = math.max(bounds.max_y or max_y, max_y)
end

local function contains(outer, inner)
  return outer.min_x and inner.min_x and inner.min_x >= outer.min_x and inner.max_x <= outer.max_x
    and inner.min_y >= outer.min_y and inner.max_y <= outer.max_y
end

local function entity_bounds(entity, bounds)
  local box, position = entity.bounding_box, entity.position
  if box then
    extend(bounds, box.left_top.x, box.left_top.y, box.right_bottom.x, box.right_bottom.y)
  elseif position then
    extend(bounds, position.x, position.y, position.x, position.y)
  end
end

local function pole_reach(pole)
  local prototype = pole.prototype
  if not prototype then return 0 end
  if prototype.get_supply_area_distance then return prototype.get_supply_area_distance(pole.quality) or 0 end
  -- Older plain-table fixtures may provide the pre-2.1 field.
  return type(prototype) == "table" and prototype.supply_area_distance or 0
end
local TICKS_PER_SECOND = 60
local POLE_REDISCOVERY_TICKS = 30 * TICKS_PER_SECOND

local function subnetwork(entity)
  local sub = entity.valid and entity.electric_network
  if sub and sub.valid then return sub end
end

-- Keep landmarks from every force so a circuit shared through a power switch
-- can be recognized. A second pole keeps the landmark after a single removal.
-- Stable topology reuses these landmarks across live refreshes.
local function discover(surface, previous, poles_found)
  local groups, observations = {}, {}
  for _, pole in ipairs(poles_found) do
    local here = pole.valid and pole.surface == surface
    local sub = here and subnetwork(pole)
    local force_id = here and pole.force.index
    if force_id and pole.unit_number then
      observations[#observations + 1] = { pole = pole, force = force_id, subnet = sub and sub.id }
    end
    if sub and pole.unit_number then
      local by_force = groups[sub.id] or {}
      groups[sub.id] = by_force
      local pair = by_force[force_id] or {}
      by_force[force_id] = pair
      pair.sub = sub
      pair.pole_count = (pair.pole_count or 0) + 1
      local position = pole.position
      if position then
        local reach = pole_reach(pole)
        extend(pair, position.x - reach, position.y - reach, position.x + reach, position.y + reach)
      else
        pair.incomplete = true
      end
      if not pair[1] or pole.unit_number < pair[1].unit_number then
        pair[1], pair[2] = pole, pair[1]
      elseif not pair[2] or pole.unit_number < pair[2].unit_number then
        pair[2] = pole
      end
    end
  end
  local poles, retained, subnets = {}, {}, {}
  for _, by_force in pairs(groups) do
    for _, pair in pairs(by_force) do
      for _, pole in ipairs(pair) do
        retained[pole.unit_number], subnets[pole.unit_number] = true, pair.sub.id
        poles[#poles + 1] = pole
      end
      pair[1], pair[2] = nil, nil
    end
  end
  -- A wired merge can leave an older anchor outside the new landmark pair.
  -- Keep valid known poles so refresh cannot lose that anchor before a split.
  for _, pole in ipairs(previous and previous.poles or {}) do
    if pole.valid and pole.surface == surface and not retained[pole.unit_number] then
      poles[#poles + 1] = pole
      local sub = subnetwork(pole)
      if sub then subnets[pole.unit_number] = sub.id end
    end
  end
  table.sort(poles, function(a, b) return a.unit_number < b.unit_number end)
  return { surface = surface, poles = poles, bounds = groups, subnets = subnets, observations = observations }
end

local function platform_subnetwork(surface)
  local sub = surface.global_electric_network
  if sub and sub.valid then return sub end
end

local function has_other_members(sub)
  local network = sub and sub.parent_network
  if not network or not network.valid then return false end
  for _, member in ipairs(network.sub_networks) do
    if member.valid and member.id ~= sub.id then return true end
  end
  return false
end

function Balance.on_pole_changed(entity)
  if not entity or not entity.valid or entity.type ~= "electric-pole" then return end
  local entry = storage.balance_electricity_poles and storage.balance_electricity_poles[entity.surface.index]
  if entry then entry.dirty = true end
end

function Balance.on_surface_deleted(index)
  if storage.balance_electricity_poles then storage.balance_electricity_poles[index] = nil end
  if storage.balance_electricity_pole_watch then storage.balance_electricity_pole_watch[index] = nil end
end

function Balance.on_force_changed()
  for index, entry in pairs(storage.balance_electricity_poles or {}) do
    if entry.surface.valid then entry.dirty = true else Balance.on_surface_deleted(index) end
  end
end

-- Watch all known poles, including ones omitted from the landmark pairs.
-- Scripted force changes and copper rewiring can occur without an event.
local function check_observations(entry, tick)
  local observations = entry.observations
  if entry.dirty or entry.changed or not observations then return end
  local first = entry.next_observation or 1
  local last = math.min(first + POLE_CHECKS_PER_TICK - 1, #observations)
  for i = first, last do
    local observed = observations[i]
    local pole = observed.pole
    local sub = subnetwork(pole)
    if not pole.valid or pole.force.index ~= observed.force or (sub and sub.id) ~= observed.subnet
      or pole.surface ~= entry.surface then
      entry.changed = true
      break
    end
  end
  entry.next_observation = last < #observations and last + 1 or 1
  entry.checked_tick = tick
end

local function watch_poles(entry, tick)
  storage.balance_electricity_pole_watch = storage.balance_electricity_pole_watch or {}
  storage.balance_electricity_pole_watch[entry.surface.index] = tick + POLE_WATCH_TICKS
  entry.used_tick = tick
end

function Balance.on_tick(tick)
  local watch = storage.balance_electricity_pole_watch
  if not watch then return end
  local cursor = storage.balance_electricity_pole_cursor
  local index = next(watch, watch[cursor] and cursor or nil) or next(watch)
  if not index then return end
  local entry = storage.balance_electricity_poles[index]
  if tick > watch[index] or not (entry and entry.surface.valid) then
    watch[index] = nil
    return
  end
  storage.balance_electricity_pole_cursor = index
  check_observations(entry, tick)
end

local function index_poles(cache, surface, previous, poles_found)
  local entry = discover(surface, previous and previous.surface == surface and previous, poles_found)
  entry.discovered_tick = game and game.tick or 0
  entry.checked_tick = entry.discovered_tick
  cache[surface.index] = entry
  return entry
end

function Balance.refresh(surface, force)
  local platform = surface.platform
  if platform and surface.has_global_electric_network then
    if not platform.valid or platform.force ~= (force or ForceScope.force())
      or not has_other_members(platform_subnetwork(surface)) then return end
  end
  storage.balance_electricity_poles = storage.balance_electricity_poles or {}
  local cache = storage.balance_electricity_poles
  for index, entry in pairs(cache) do
    if not entry.surface.valid then cache[index] = nil end
  end
  return index_poles(cache, surface, cache[surface.index],
    surface.find_entities_filtered { type = "electric-pole" })
end

local function network_poles(surface, force)
  local entry = storage.balance_electricity_poles and storage.balance_electricity_poles[surface.index]
  local tick = game and game.tick or 0
  if entry and not entry.dirty then
    if entry.observations and #entry.observations <= POLE_CHECKS_PER_TICK then check_observations(entry, tick) end
    for _, pole in ipairs(entry.poles) do
      if not pole.valid then entry.dirty = true; break end
    end
  end
  if not entry or entry.surface ~= surface or entry.dirty or not entry.observations
    or tick - (entry.discovered_tick or 0) >= POLE_REDISCOVERY_TICKS
    or (entry.used_tick and tick - entry.used_tick > POLE_WATCH_TICKS) then
    entry = Balance.refresh(surface, force)
  elseif entry.changed then
    -- Reindex eventless changes using the cached entity references. Keep the
    -- last census time so newly created poles with no event still get found.
    local previous, poles_found = entry, {}
    for i, observed in ipairs(previous.observations) do poles_found[i] = observed.pole end
    entry = index_poles(storage.balance_electricity_poles, surface, previous, poles_found)
    entry.discovered_tick = previous.discovered_tick
  end
  if entry then watch_poles(entry, tick) end
  local owned, foreign, anchors, moved = {}, {}, {}, {}
  for _, pole in ipairs(entry and entry.poles or {}) do
    local sub = subnetwork(pole)
    if sub and pole.surface.index == surface.index then
      local old_id = entry.subnets and entry.subnets[pole.unit_number]
      if old_id and old_id ~= sub.id then moved[old_id], moved[sub.id] = true, true end
      if pole.force == force then
        if not owned[sub.id] then owned[sub.id] = { pole = pole, sub = sub } end
        anchors[pole.unit_number] = sub.id
      else
        foreign[sub.id] = true
      end
    end
  end
  if entry then
    for id, by_force in pairs(entry.bounds) do
      for force_id in pairs(by_force) do
        if force_id ~= force.index then foreign[id] = true; break end
      end
    end
  end
  return owned, foreign, anchors, moved
end

local function read(row, network)
  row.network = network
  local flow = network.flow_last_tick
  if not flow then return end
  -- Priority groups describe ordinary load. Tertiary energy is tracked
  -- separately because it also includes accumulator charge and discharge.
  local primary, secondary = flow.primary_demand, flow.secondary_demand
  local demand = primary + secondary
  local delivered = primary * flow.primary_demand_usage + secondary * flow.secondary_demand_usage
  row.requested_w, row.delivered_w = demand * TICKS_PER_SECOND, delivered * TICKS_PER_SECOND
  local generated = (flow.primary_output or 0) * (flow.primary_output_usage or 0)
    + (flow.secondary_output or 0) * (flow.secondary_output_usage or 0)
    + (flow.solar_output or 0) * (flow.solar_output_usage or 0)
  row.generated_w = generated * TICKS_PER_SECOND
  if demand > 0 then row.satisfaction = math.max(0, math.min(1, delivered / demand)) end
  row.stored_j, row.storage_capacity_j = flow.accumulator_energy, flow.accumulator_capacity
  row.tertiary_in_w = flow.tertiary_demand * flow.tertiary_demand_usage * TICKS_PER_SECOND
  row.tertiary_out_w = flow.tertiary_output * flow.tertiary_output_usage * TICKS_PER_SECOND
end

local function network_order(a, b)
  local as, bs = a.satisfaction or 1, b.satisfaction or 1
  if as ~= bs then return as < bs end
  return a.id < b.id
end

function Balance.summary(rows)
  local summary = { count = #rows, measured = 0 }
  local generated, requested, delivered = 0, 0, 0
  local stored, capacity
  for _, row in ipairs(rows) do
    if row.requested_w ~= nil then
      summary.measured = summary.measured + 1
      generated = generated + row.generated_w
      requested = requested + row.requested_w
      delivered = delivered + row.delivered_w
      if row.stored_j ~= nil then stored = (stored or 0) + row.stored_j end
      if row.storage_capacity_j ~= nil then capacity = (capacity or 0) + row.storage_capacity_j end
    end
  end
  if summary.measured > 0 then
    summary.generated_w, summary.requested_w, summary.delivered_w = generated, requested, delivered
    local net = generated - requested
    local tolerance = 1e-12 * math.max(1, generated, requested)
    summary.net_w = math.abs(net) <= tolerance and 0 or net
    summary.stored_j, summary.storage_capacity_j = stored, capacity
    if requested > 0 then summary.satisfaction = math.max(0, math.min(1, delivered / requested)) end
  end
  return summary
end

local function platform_grid(surface, platform, force)
  if not platform.valid or platform.force ~= force then return {}, {}, {} end
  local sub = platform_subnetwork(surface)
  if not sub then return {}, {}, {} end
  local row = { id = sub.id, platform_name = platform.name, anchor = "platform",
    caption = platform.name, row_caption = platform.name }
  local by_subnet = { [sub.id] = row }
  local network = sub.parent_network
  if network and network.valid then
    local owned, foreign
    row.scope_subnets = {}
    row.scope_size = #network.sub_networks
    -- Poles on the platform contribute local subnetworks to its global grid.
    -- Discover their landmarks only when there is a member to verify.
    for _, member in ipairs(network.sub_networks) do
      if member.valid then row.scope_subnets[member.id] = true end
      if member.valid and member.id ~= sub.id then
        if not owned then
          owned, foreign = network_poles(surface, force)
        end
        if owned[member.id] then by_subnet[member.id] = row end
        if not owned[member.id] or foreign[member.id] or foreign[sub.id] then row.shared = true end
      end
    end
    if not row.shared then read(row, network) end
  end
  return { row }, by_subnet, { platform = row }
end

function Balance.networks(surface, force)
  if not surface or not surface.valid or not force then return {}, {}, {} end
  local platform = surface.platform
  if platform and surface.has_global_electric_network then return platform_grid(surface, platform, force) end
  local owned, foreign, anchors, moved = network_poles(surface, force)
  local rows, by_subnet, visited = {}, {}, {}
  local ids = {}
  for id in pairs(owned) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local landmark = owned[id]
    local network = landmark.sub.parent_network
    if not visited[id] and network and network.valid then
      local row = { id = id, pole = landmark.pole, scope_subnets = {}, scope_size = #network.sub_networks }
      local ids = {}
      -- The engine's parent changes when a switch opens or closes. Re-resolve
      -- it from the cached poles and map each local subnetwork to its current row.
      for _, sub in ipairs(network.sub_networks) do
        if sub.valid then
          local sub_id = sub.id
          row.scope_subnets[sub_id] = true
          visited[sub_id] = true
          if moved[sub_id] then row.bounds_uncertain = true end
          if owned[sub_id] then
            if sub_id < row.id then row.id, row.pole = sub_id, owned[sub_id].pole end
            ids[#ids + 1] = sub_id
          end
          -- A global or linked surface network can include subnetworks with
          -- no local force-specific landmark. Its totals cannot be scoped here.
          if not owned[sub_id] or foreign[sub_id] then row.shared = true end
        end
      end
      visited[id], by_subnet[id] = true, row
      for _, sub_id in ipairs(ids) do by_subnet[sub_id] = row end
      if not row.shared then read(row, network) end
      row.anchor = tostring(row.pole.unit_number)
      row.caption = Loc("elec-bal-grid", row.id)
      row.row_caption = row.caption
      local position = row.pole.position
      if position then
        local x, y = math.floor(position.x), math.floor(position.y)
        row.row_caption = Loc.join(row.caption, " (", x, ", ", y, ")")
        row.landmark = Loc("elec-bal-landmark", row.pole.localised_name, x, y)
        row.caption = Loc("elec-bal-grid-label", row.id, row.pole.localised_name, x, y)
      end
      rows[#rows + 1] = row
    end
  end
  table.sort(rows, network_order)
  local by_anchor = {}
  for unit, id in pairs(anchors) do by_anchor[tostring(unit)] = by_subnet[id] end
  return rows, by_subnet, by_anchor
end

-- Resolve each member's subnetwork to the same scoped row Balance uses.
function Balance.jump_target(grid, surface)
  local pole = grid and grid.pole
  if pole and pole.valid then return pole.surface, pole.position, pole end
  local platform = surface and surface.valid and surface.platform
  if grid and platform and platform.valid then return surface, {0, 0} end
end

local function connected_to(entity, subnet_ids)
  for _, sub in ipairs(entity.electric_networks or {}) do
    if sub.valid and subnet_ids[sub.id] then return true end
  end
  return false
end

-- Search on demand. Unit order fixes the representative even when a generator
-- overlaps two groups. The spatial buckets only index those representatives.
function Balance.jump_targets(grid, surface, force)
  local targets = {}
  if not (grid and surface and surface.valid and force) then return targets, 0 end
  local target_surface, position, pole = Balance.jump_target(grid, surface)
  if position then
    local x, y = position.x or position[1], position.y or position[2]
    targets[1] = { kind = "landmark", caption = grid.caption, surface = target_surface,
      surface_index = target_surface.index, position = position, x = x, y = y, count = 1,
      entity = pole, unit_number = pole and pole.unit_number }
  end

  local global = surface.platform and surface.has_global_electric_network
  local subnet_ids = {}
  if grid.network and grid.network.valid then
    for _, sub in ipairs(grid.network.sub_networks) do
      if sub.valid then subnet_ids[sub.id] = true end
    end
  end
  if not global and not next(subnet_ids) then return targets, 0 end
  local types = surface.planet and surface.planet.name == "fulgora" and FULGORA_GENERATOR_TYPES or GENERATOR_TYPES
  local generators = {}
  for _, entity in ipairs(surface.find_entities_filtered { type = types, force = force }) do
    if entity.valid and entity.unit_number and (global or connected_to(entity, subnet_ids)) then
      generators[#generators + 1] = entity
    end
  end
  table.sort(generators, function(a, b) return a.unit_number < b.unit_number end)

  local clusters, by_name = {}, {}
  for _, entity in ipairs(generators) do
    local name, unit, pos = entity.name, entity.unit_number, entity.position
    local x, y = pos.x, pos.y
    local cell_x, cell_y = math.floor(x / JUMP_RADIUS), math.floor(y / JUMP_RADIUS)
    local buckets = by_name[name]
    if not buckets then buckets = {}; by_name[name] = buckets end
    local best
    for bx = cell_x - 1, cell_x + 1 do
      local column = buckets[bx]
      if column then
        for by = cell_y - 1, cell_y + 1 do
          for _, cluster in ipairs(column[by] or {}) do
            local dx, dy = x - cluster.x, y - cluster.y
            if dx * dx + dy * dy <= JUMP_RADIUS * JUMP_RADIUS
              and (not best or cluster.unit_number < best.unit_number) then best = cluster end
          end
        end
      end
    end
    if best then
      best.count = best.count + 1
    else
      local cluster = { kind = "generator", entity_name = name, caption = entity.localised_name,
        unit_number = unit, entity = entity, surface = surface, surface_index = surface.index,
        position = { x = x, y = y }, x = x, y = y, count = 1 }
      local column = buckets[cell_x] or {}
      local bucket = column[cell_y] or {}
      buckets[cell_x], column[cell_y] = column, bucket
      bucket[#bucket + 1] = cluster
      clusters[#clusters + 1] = cluster
    end
  end
  table.sort(clusters, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    if a.entity_name ~= b.entity_name then return a.entity_name < b.entity_name end
    return a.unit_number < b.unit_number
  end)
  for i = 1, math.min(#clusters, MAX_JUMP_CLUSTERS) do targets[#targets + 1] = clusters[i] end
  return targets, math.max(0, #clusters - MAX_JUMP_CLUSTERS)
end

function Balance.jump_state(grid, surface_index, force, landmark_only)
  local surface = surface_index and game.surfaces[surface_index]
  local target = Balance.jump_target(grid, surface)
  return {
    tags = { ssk_electricity = "jump_grid", anchor = grid and grid.anchor, surface = surface_index,
      force = force and force.index },
    enabled = target ~= nil,
    tooltip = target and (grid.landmark and Loc(landmark_only and "elec-grid-jump-landmark"
      or "elec-grid-jump-locations-landmark", grid.landmark)
      or Loc(landmark_only and "elec-grid-jump" or "elec-grid-jump-locations"))
      or Loc("elec-grid-jump-unavailable"),
  }
end

local function internal_grid(row, cell_box, surface, force, pole_bounds)
  if row.shared or row.bounds_uncertain or not (row.network and row.network.valid) or surface.has_global_electric_network then return false end
  local subnetworks = row.network.sub_networks
  if #subnetworks > MAX_INTERNAL_GRID_SUBNETWORKS then return false end
  local supply, subnet_ids = {}, {}
  for _, sub in ipairs(subnetworks) do
    if not sub.valid then return false end
    local by_force = pole_bounds[sub.id]
    local bounds = by_force and by_force[force.index]
    if not bounds or bounds.incomplete or not (bounds.sub and bounds.sub.valid and bounds.sub.id == sub.id)
      or not contains(cell_box, bounds) then return false end
    subnet_ids[sub.id] = true
    extend(supply, bounds.min_x, bounds.min_y, bounds.max_x, bounds.max_y)
  end
  if not supply.min_x or supply.max_x - supply.min_x > MAX_INTERNAL_GRID_SPAN
    or supply.max_y - supply.min_y > MAX_INTERNAL_GRID_SPAN then return false end
  local entities = surface.find_entities_filtered {
    area = {{supply.min_x, supply.min_y}, {supply.max_x, supply.max_y}}, force = force, limit = MAX_INTERNAL_GRID_ENTITIES,
  }
  -- A full result may omit equipment that crosses the cell boundary.
  if #entities >= MAX_INTERNAL_GRID_ENTITIES then return false end
  for _, entity in ipairs(entities) do
    if entity.valid and entity.type ~= "electric-pole" and entity.type ~= "power-switch" then
      local networks = entity.electric_networks or {}
      if #networks > MAX_INTERNAL_GRID_SUBNETWORKS then return false end
      for _, sub in ipairs(networks) do
        if sub.valid and subnet_ids[sub.id] then
          local bounds = {}
          entity_bounds(entity, bounds)
          if not contains(cell_box, bounds) then return false end
          break
        end
      end
    end
  end
  return true
end

-- The overview collects connections during its budgeted member scan.
function Balance.start_cell_grid_scan(record, surface, force)
  surface = surface or game and game.surfaces and game.surfaces[record.surface_index]
  force = force or ForceScope.force()
  if not surface or not surface.valid or surface.index ~= record.surface_index or not force
    or not surface.find_entities_filtered then return end
  return { surface = surface, force = force, cell_box = {}, connections = {}, subnet_ids = {},
    subnetworks = {}, crafting = false }
end

function Balance.collect_cell_grid_member(scan, unit, entity, is_crafting)
  if not (entity.valid and entity.force == scan.force and entity.surface == scan.surface) then return end
  if is_crafting then scan.crafting = true end
  entity_bounds(entity, scan.cell_box)
  for _, sub in ipairs(entity.electric_networks or {}) do
    if sub.valid then
      scan.subnet_ids[sub.id], scan.subnetworks[sub.id] = true, sub
      local ids = scan.connections[unit] or {}
      scan.connections[unit], ids[sub.id] = ids, true
    end
  end
end

local function pole_cache(surface)
  return storage.balance_electricity_poles and storage.balance_electricity_poles[surface.index]
end

-- Switches can change a parent's members without changing its Lua object.
-- Inspect just the parents reached by this cell when reusing a staged scope.
local function scope_changed(scan, scope)
  local checked = {}
  for id, sub in pairs(scan.subnetworks) do
    local row = scope.by_subnet[id]
    if row and not checked[row] then
      local network = sub.valid and sub.parent_network
      local anchor = row.pole
      if anchor and not (anchor.valid and anchor.force == scan.force and anchor.surface == scan.surface) then
        return true
      end
      if not (network and network.valid) or (row.network and row.network ~= network) then return true end
      local members = network.sub_networks
      if #members ~= row.scope_size then return true end
      for _, member in ipairs(members) do
        if member.valid and not row.scope_subnets[member.id] then return true end
      end
      checked[row] = true
    end
  end
  return false
end

-- A batch cache belongs to one force and one calculation. Grid rows are
-- surface-wide, so keep the cell-specific flag on a copy.
function Balance.finish_cell_grid_scan(scan, cache, resolve_units)
  local grid_by_unit = resolve_units and {} or nil
  if not scan then return {}, {}, grid_by_unit end
  local surface, force = scan.surface, scan.force
  if not (surface.valid and force.valid ~= false) then return {}, {}, grid_by_unit end
  local subnet_ids, connections, cell_box = scan.subnet_ids, scan.connections, scan.cell_box
  if not next(subnet_ids) then return {}, {}, grid_by_unit end
  if cell_box.min_x then
    cell_box.min_x, cell_box.min_y = cell_box.min_x - CELL_PADDING, cell_box.min_y - CELL_PADDING
    cell_box.max_x, cell_box.max_y = cell_box.max_x + CELL_PADDING, cell_box.max_y + CELL_PADDING
  end

  local scope = cache and cache[surface.index]
  local entry = pole_cache(surface)
  local expired = entry and entry.used_tick and game.tick - entry.used_tick > POLE_WATCH_TICKS
  if entry and not expired then
    watch_poles(entry, game.tick)
    if entry.checked_tick ~= game.tick and entry.observations and #entry.observations <= POLE_CHECKS_PER_TICK then
      check_observations(entry, game.tick)
    end
  end
  if not scope or expired or scope.force ~= force or scope.entry ~= entry or (entry and (entry.dirty or entry.changed))
    or scope_changed(scan, scope) then
    local _, by_subnet = Balance.networks(surface, force)
    scope = { by_subnet = by_subnet, entry = pole_cache(surface), force = force, retried = {} }
    if cache then cache[surface.index] = scope end
  end
  for id in pairs(subnet_ids) do
    if not scope.by_subnet[id] and not scope.retried[id] then
      -- A copper split can leave a member without a cached landmark.
      Balance.refresh(surface, force)
      local _, by_subnet = Balance.networks(surface, force)
      scope.by_subnet, scope.entry = by_subnet, pole_cache(surface)
      for subnet_id in pairs(subnet_ids) do
        if not by_subnet[subnet_id] then scope.retried[subnet_id] = true end
      end
      break
    end
  end
  local result, connected, internal_subnets, external = {}, {}, {}, false
  local pole_bounds = scope.entry and scope.entry.bounds or {}
  local rows = {}
  for id in pairs(subnet_ids) do
    local row = scope.by_subnet[id]
    if not row then external = true
    elseif not connected[row] then
      connected[row] = true
      rows[#rows + 1] = row
    end
  end
  table.sort(rows, function(a, b) return a.id < b.id end)
  for _, row in ipairs(rows) do
    local copy = {}
    for key, value in pairs(row) do copy[key] = value end
    copy.internal = internal_grid(row, cell_box, surface, force, pole_bounds)
    connected[row], result[#result + 1] = copy, copy
    if not copy.internal then external = true end
  end
  for id in pairs(subnet_ids) do
    local row = connected[scope.by_subnet[id]]
    if row and row.internal then internal_subnets[id] = true end
  end
  local internal_only = {}
  if external or scan.crafting then
    for unit, ids in pairs(connections) do
      local only = true
      for id in pairs(ids) do
        if not internal_subnets[id] then only = false; break end
      end
      if only then internal_only[unit] = true end
    end
  end
  if grid_by_unit then
    for unit, ids in pairs(connections) do
      local resolved
      for id in pairs(ids) do
        local row = scope.by_subnet[id]
        if not row or (resolved and row ~= resolved) then resolved = nil; break end
        resolved = row
      end
      if resolved then grid_by_unit[unit] = resolved.id end
    end
  end
  return result, internal_only, grid_by_unit
end

function Balance.cell_grids(record, surface, force, cache, resolve_units)
  local scan = Balance.start_cell_grid_scan(record, surface, force)
  if scan then
    for unit, entity in pairs(record.members or {}) do Balance.collect_cell_grid_member(scan, unit, entity, true) end
    for unit, entity in pairs(record.power_members or {}) do Balance.collect_cell_grid_member(scan, unit, entity) end
  end
  return Balance.finish_cell_grid_scan(scan, cache, resolve_units)
end

function Balance.cell_connections(record, cache, resolve_units)
  return Balance.cell_grids(record, nil, nil, cache, resolve_units)
end

function Balance.primary_cell_grid(record, surface, force)
  local grids = Balance.cell_grids(record, surface, force)
  for _, grid in ipairs(grids) do
    if not grid.internal then return grid, #grids end
  end
  return grids[1], #grids
end

return Balance
