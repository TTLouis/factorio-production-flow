local ElectricityBalance = require("scripts.electricity_balance")

local Fusion = {}
local REACTOR, GENERATOR = "fusion-reactor", "fusion-generator"
local CENSUS_LIMIT = 1024

function Fusion.is_equipment(entity)
  return entity.type == REACTOR or entity.type == GENERATOR
end

function Fusion.plasma_temperature(entity, fluid)
  local prototype = entity.prototype
  local temperature = prototype.target_temperature or fluid.default_temperature
  local bonus = 0
  for _, link in ipairs(entity.neighbour_connectable_connections or {}) do
    if link.first and link.target_real and link.target and link.target.valid and link.target.type == REACTOR then
      bonus = bonus + (prototype.neighbour_bonus or 0)
    end
  end
  return temperature * (1 + bonus)
end

function Fusion.start_topology()
  return { boxes = {}, pending = {}, at = 1, edge = 1, origins = {}, first = 1, last = 0, reverse = 1 }
end

local function connect_box(work, entity, index)
  local id = entity.unit_number .. ":" .. tostring(index)
  local box = work.boxes[id]
  if not box then
    box = { entity = entity, index = index, downstream = {}, sources = {}, seen = {} }
    work.boxes[id], work.pending[#work.pending + 1] = box, box
  end
  return box
end

function Fusion.add_input(work, entity, index)
  return connect_box(work, entity, index)
end

local function propagate(work, box, reactor)
  local unit = reactor.unit_number
  if box.seen[unit] then return end
  box.seen[unit] = true
  box.sources[#box.sources + 1] = reactor
  work.last = work.last + 1
  work.origins[work.last] = { box = box, reactor = reactor }
end

-- Read each upstream fluid box once, then follow its reverse links once per
-- distinct reactor. A visited pair makes recirculating generators safe.
function Fusion.step_topology(work, limit)
  while work.pending[work.at] and limit > 0 do
    local box = work.pending[work.at]
    if not work.connections then
      work.connections = box.entity.valid and box.index and box.entity.get_fluid_box_pipe_connections
        and box.entity.get_fluid_box_pipe_connections(box.index) or {}
      limit = limit - 1
    else
      local connection = work.connections[work.edge]
      if not connection then
        work.at, work.edge, work.connections = work.at + 1, 1, nil
      else
        work.edge, limit = work.edge + 1, limit - 1
        local target = connection.target
        if connection.flow_direction ~= "output" and target and target.valid and target.unit_number then
          if target.type == REACTOR then
            propagate(work, box, target)
          elseif target.type == GENERATOR and connection.target_fluidbox_index then
            local upstream = connect_box(work, target, connection.target_fluidbox_index)
            upstream.downstream[#upstream.downstream + 1] = box
          end
        end
      end
    end
  end
  if work.pending[work.at] then return limit, false end
  while work.first <= work.last and limit > 0 do
    local item = work.origins[work.first]
    local downstream = item.box.downstream[work.reverse]
    if downstream then
      -- The source may have been removed since the connection was read.
      if item.reactor.valid then propagate(work, downstream, item.reactor) end
      work.reverse = work.reverse + 1
    else
      work.origins[work.first] = nil
      work.first, work.reverse = work.first + 1, 1
    end
    limit = limit - 1
  end
  return limit, work.first > work.last
end

local function quality_name(entity)
  return entity.quality and entity.quality.name or "normal"
end

local function group_id(entity)
  return entity.name .. "/" .. quality_name(entity)
end

local function rated(entity)
  local prototype = entity.prototype
  local read = entity.type == GENERATOR and prototype.get_max_energy_production or prototype.get_max_energy_usage
  local value = read and read(entity.quality) or 0
  if not (value >= 0 and value < math.huge) then return 0 end
  if entity.type == REACTOR then value = value + (entity.electric_drain or 0) end
  return value * 60
end

function Fusion.start_census(surface, force, cache, staged, by_subnet)
  local precision = defines.flow_precision_index and defines.flow_precision_index.one_minute
  if not (precision and surface and surface.valid and surface.find_entities_filtered and force) then return end
  local previous = cache and cache[surface.index]
  if previous and previous.force == force and (staged or previous.tick == game.tick) then return previous end
  local work = { by_unit = {}, at = 1, surface = surface, force = force,
    tick = game.tick, precision = precision, by_subnet = by_subnet }
  if cache then cache[surface.index] = work end
  return work
end

local function scoped_grid(work, scopes, row)
  local scoped = scopes[row]
  if scoped ~= nil then return scoped end
  scoped = not row.shared and row.network and row.network.valid
  if scoped then
    for _, sub in ipairs(row.network.sub_networks) do
      if not sub.valid or work.by_subnet[sub.id] ~= row then scoped = false; break end
    end
  end
  scopes[row] = scoped
  return scoped
end

local function capture_member(work, scopes, buckets, groups, entity)
  if not (entity.valid and entity.unit_number and Fusion.is_equipment(entity)) then return end
  local rows, unresolved = {}, false
  for _, sub in ipairs(entity.electric_networks or {}) do
    local row = sub.valid and work.by_subnet[sub.id]
    if row and row.network == sub.parent_network and scoped_grid(work, scopes, row) then
      rows[row] = true
    else
      unresolved = true
    end
  end
  local unique = not unresolved and next(rows)
  unique = unique and not next(rows, unique)
  for row in pairs(rows) do
    local by_prototype = buckets[row] or {}
    buckets[row] = by_prototype
    local key = group_id(entity)
    local group = by_prototype[key]
    if not group then
      group = { count = 0, rated_w = 0, network = row.network, name = entity.name,
        quality = quality_name(entity), category = entity.type == GENERATOR and "output" or "input" }
      by_prototype[key], groups[#groups + 1] = group, group
    end
    if not (unique and entity.force == work.force and entity.surface == work.surface) then
      group.blocked = true
    else
      local observations = work.observations
      observations[#observations + 1] = {unit = entity.unit_number, group = group, rated_w = rated(entity)}
    end
  end
end

local function capture(work)
  local entities = work.surface.find_entities_filtered { type = { REACTOR, GENERATOR }, limit = CENSUS_LIMIT }
  work.observations = {}
  -- An incomplete census cannot rule out other contributors. Freeze the
  -- connections of at most CENSUS_LIMIT - 1 entities and one sample per
  -- qualifying group in this callback. A later tick can change either one.
  if #entities >= CENSUS_LIMIT then return end
  local scopes, buckets, groups = {}, {}, {}
  for _, entity in ipairs(entities) do capture_member(work, scopes, buckets, groups, entity) end
  for _, group in ipairs(groups) do
    if not group.blocked then
      local stats = group.network.statistics
      local value = stats and stats.valid and stats.get_flow_count {
        category = group.category, name = { name = group.name, quality = group.quality },
        precision_index = work.precision, sample_index = 1,
      }
      group.watts = type(value) == "number" and value >= 0 and value * 60 or false
    end
  end
end

function Fusion.step_census(work, limit)
  if not work or work.done then return limit, true end
  if not work.surface.valid then work.done = true; return limit, true end
  if not work.observations and limit > 0 then
    if not work.by_subnet then
      local _
      _, work.by_subnet = ElectricityBalance.networks(work.surface, work.force)
      limit = limit - 1
      if limit == 0 then return limit, false end
    end
    if not next(work.by_subnet) then work.done = true; return limit, true end
    capture(work)
    work.by_subnet = nil
    limit = limit - 1
  end
  local observations = work.observations
  while observations and observations[work.at] and limit > 0 do
    local observed = observations[work.at]
    local group = observed.group
    group.count, group.rated_w = group.count + 1, group.rated_w + observed.rated_w
    work.by_unit[observed.unit] = observed
    work.at, limit = work.at + 1, limit - 1
  end
  if observations and not observations[work.at] then
    work.done, work.observations = true, nil
  end
  return limit, work.done
end

--- Each statistic is aggregate. Use it only if every entity that could
--- contribute to the prototype and quality is in the selected group.
function Fusion.select(work, selected, entity)
  local known = work and work.by_unit[entity.unit_number]
  if known and entity.surface == work.surface and entity.force == work.force
    and entity.name == known.group.name and quality_name(entity) == known.group.quality then
    local group = known.group
    selected[group] = (selected[group] or 0) + 1
  end
end

function Fusion.reading(work, selected, entity)
  local known = work and work.by_unit[entity.unit_number]
  local group = known and known.group
  if not (group and group.watts and group.count == selected[group] and group.rated_w > 0
    and group.watts <= group.rated_w * 1.001 and group.network.valid
    and entity.surface == work.surface and entity.force == work.force
    and entity.name == group.name and quality_name(entity) == group.quality) then return end
  -- The entity may have switched between networks while the calculation yielded.
  local connected = false
  for _, subnet in ipairs(entity.electric_networks or {}) do
    if not subnet.valid or subnet.parent_network ~= group.network then return end
    connected = true
  end
  if connected then return group.watts * known.rated_w / group.rated_w end
end

function Fusion.measure(members, cache)
  local _, first = next(members)
  local readings, selected = {}, {}
  local work = first and Fusion.start_census(first.surface, first.force, cache)
  if not work then return readings end
  Fusion.step_census(work, math.huge)
  for _, entity in pairs(members) do
    if not (entity.valid and entity.surface == work.surface and entity.force == work.force) then return readings end
    Fusion.select(work, selected, entity)
  end
  for unit, entity in pairs(members) do readings[unit] = Fusion.reading(work, selected, entity) end
  return readings
end

return Fusion
