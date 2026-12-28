local Loc = require("scripts.locale")
local ForceScope = require("scripts.force_scope")

local Balance = {}
local TICKS_PER_SECOND = 60
local POLE_REDISCOVERY_TICKS = 30 * TICKS_PER_SECOND

local function subnetwork(entity)
  local sub = entity.valid and entity.electric_network
  if sub and sub.valid then return sub end
end

-- Keep landmarks from every force so a circuit shared through a power switch
-- can be recognized. A second pole keeps the landmark after a single removal.
-- Stable topology reuses these landmarks across live refreshes.
local function discover(surface, previous)
  local groups = {}
  for _, pole in ipairs(surface.find_entities_filtered { type = "electric-pole" }) do
    local sub = subnetwork(pole)
    if sub and pole.unit_number then
      local by_force = groups[sub.id] or {}
      groups[sub.id] = by_force
      local force_id = pole.force.index
      local pair = by_force[force_id] or {}
      by_force[force_id] = pair
      if not pair[1] or pole.unit_number < pair[1].unit_number then
        pair[1], pair[2] = pole, pair[1]
      elseif not pair[2] or pole.unit_number < pair[2].unit_number then
        pair[2] = pole
      end
    end
  end
  local poles, retained = {}, {}
  for _, by_force in pairs(groups) do
    for _, pair in pairs(by_force) do
      for _, pole in ipairs(pair) do
        retained[pole.unit_number] = true
        poles[#poles + 1] = pole
      end
    end
  end
  -- A wired merge can leave an older anchor outside the new landmark pair.
  -- Keep valid known poles so refresh cannot lose that anchor before a split.
  for _, pole in ipairs(previous and previous.poles or {}) do
    if pole.valid and pole.surface == surface and not retained[pole.unit_number] then
      poles[#poles + 1] = pole
    end
  end
  table.sort(poles, function(a, b) return a.unit_number < b.unit_number end)
  return { surface = surface, poles = poles }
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
end

function Balance.on_force_changed()
  for index, entry in pairs(storage.balance_electricity_poles or {}) do
    if entry.surface.valid then entry.dirty = true else Balance.on_surface_deleted(index) end
  end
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
  local previous = cache[surface.index]
  local entry = discover(surface, previous and previous.surface == surface and previous)
  entry.discovered_tick = game and game.tick or 0
  cache[surface.index] = entry
  return entry
end

local function network_poles(surface, force)
  local entry = storage.balance_electricity_poles and storage.balance_electricity_poles[surface.index]
  if entry and not entry.dirty then
    for _, pole in ipairs(entry.poles) do
      if not pole.valid then entry.dirty = true; break end
    end
  end
  local tick = game and game.tick
  if not entry or entry.surface ~= surface or entry.dirty
    or (tick and tick - (entry.discovered_tick or 0) >= POLE_REDISCOVERY_TICKS) then
    entry = Balance.refresh(surface, force)
  end
  local owned, foreign, anchors = {}, {}, {}
  for _, pole in ipairs(entry and entry.poles or {}) do
    local sub = subnetwork(pole)
    if sub and pole.surface.index == surface.index then
      if pole.force == force then
        if not owned[sub.id] then owned[sub.id] = { pole = pole, sub = sub } end
        anchors[pole.unit_number] = sub.id
      else
        foreign[sub.id] = true
      end
    end
  end
  return owned, foreign, anchors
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
    -- Poles on the platform contribute local subnetworks to its global grid.
    -- Discover their landmarks only when there is a member to verify.
    for _, member in ipairs(network.sub_networks) do
      if member.valid and member.id ~= sub.id then
        if not owned then owned, foreign = network_poles(surface, force) end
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
  local owned, foreign, anchors = network_poles(surface, force)
  local rows, by_subnet, visited = {}, {}, {}
  for id, landmark in pairs(owned) do
    local network = landmark.sub.parent_network
    if not visited[id] and network and network.valid then
      local row = { id = id, pole = landmark.pole }
      local ids = {}
      -- The engine's parent changes when a switch opens or closes. Re-resolve
      -- it from the cached poles and map each local subnetwork to its current row.
      for _, sub in ipairs(network.sub_networks) do
        if sub.valid then
          local sub_id = sub.id
          visited[sub_id] = true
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

function Balance.jump_state(grid, surface_index, force)
  local surface = surface_index and game.surfaces[surface_index]
  local target = Balance.jump_target(grid, surface)
  return {
    tags = { ssk_electricity = "jump_grid", anchor = grid and grid.anchor, surface = surface_index,
      force = force and force.index },
    enabled = target ~= nil,
    tooltip = target and (grid.landmark and Loc("elec-grid-jump-landmark", grid.landmark) or Loc("elec-grid-jump"))
      or Loc("elec-grid-jump-unavailable"),
  }
end

function Balance.cell_grids(record, surface, force)
  if not surface or not surface.valid or surface.index ~= record.surface_index or not force then return {} end
  local _, by_subnet = Balance.networks(surface, force)
  local subnet_ids, missing = {}, false
  local function collect(members)
    for _, entity in pairs(members or {}) do
      if entity.valid and entity.force == force and entity.surface == surface then
        for _, sub in ipairs(entity.electric_networks or {}) do
          if sub.valid then
            subnet_ids[sub.id] = true
            if not by_subnet[sub.id] then missing = true end
          end
        end
      end
    end
  end
  collect(record.members)
  collect(record.power_members)
  if missing then
    -- A wire split can leave a member connected to a branch with no cached pole.
    Balance.refresh(surface, force)
    _, by_subnet = Balance.networks(surface, force)
  end
  local result, connected = {}, {}
  for id in pairs(subnet_ids) do
    local row = by_subnet[id]
    if row and not connected[row] then
      connected[row] = true
      result[#result + 1] = row
    end
  end
  table.sort(result, function(a, b) return a.id < b.id end)
  return result
end

return Balance
