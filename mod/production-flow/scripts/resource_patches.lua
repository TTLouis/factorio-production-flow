-- On-demand geometry and live estimates for the resources under assigned drills.
local Math = require("scripts.resource_patch_math")

local P = {DRILL_LIMIT = 2000, GAP = 2, SAMPLE_TICKS = 60}

local function drill_by_position(a, b)
  if a.x ~= b.x then return a.x < b.x end
  if a.y ~= b.y then return a.y < b.y end
  local a_id, b_id = a.id or math.huge, b.id or math.huge
  if a_id ~= b_id then return a_id < b_id end
  return a.index < b.index
end

local function tile_by_position(a, b)
  if a.x ~= b.x then return a.x < b.x end
  if a.y ~= b.y then return a.y < b.y end
  return a.index < b.index
end

local function ordered_drills(entities)
  local drills, max_radius = {}, 0
  for index, drill in ipairs(entities) do
    if drill.valid then
      local pos = drill.position
      local radius = drill.prototype.get_mining_drill_radius(drill.quality) or 0
      drills[#drills + 1] = {entity=drill, id=drill.unit_number, x=pos.x, y=pos.y, radius=radius, index=index}
    end
  end
  table.sort(drills, drill_by_position)
  local partial = #drills > P.DRILL_LIMIT
  for i = #drills, P.DRILL_LIMIT + 1, -1 do drills[i] = nil end
  for _, drill in ipairs(drills) do max_radius = math.max(max_radius, drill.radius) end
  return drills, max_radius, partial
end

local function same_drills(a, b)
  if #a ~= #b then return false end
  for i, drill in ipairs(a) do
    local old = b[i]
    if drill.id ~= old.id or (not drill.id and drill.entity ~= old.entity)
      or drill.x ~= old.x or drill.y ~= old.y or drill.radius ~= old.radius then return false end
  end
  return true
end

local function clusters(drills, max_radius)
  local parents, by_root, result = {}, {}, {}
  local function root(i)
    while parents[i] ~= i do
      parents[i] = parents[parents[i]]
      i = parents[i]
    end
    return i
  end
  for i = 1, #drills do parents[i] = i end
  for i, a in ipairs(drills) do
    for j = i + 1, #drills do
      local b = drills[j]
      local dx = b.x - a.x
      if dx > a.radius + max_radius + P.GAP then break end
      local reach = a.radius + b.radius + P.GAP
      if dx <= reach and math.abs(b.y - a.y) <= reach then
        local ra, rb = root(i), root(j)
        parents[math.max(ra, rb)] = math.min(ra, rb)
      end
    end
  end
  for i, drill in ipairs(drills) do
    local id = root(i)
    local patch = by_root[id]
    if not patch then
      patch = {id=drill.id, drills={}, min_x=drill.x, min_y=drill.y, max_x=drill.x, max_y=drill.y}
      by_root[id] = patch
      result[#result + 1] = patch
    end
    patch.drills[#patch.drills + 1] = drill
    patch.max_x = drill.x
    patch.min_y = math.min(patch.min_y, drill.y)
    patch.max_y = math.max(patch.max_y, drill.y)
  end
  return result
end

local function reachable(surface, name, drills)
  local tiles, seen = {}, {}
  for _, drill in ipairs(drills) do
    local x, y, r = drill.x, drill.y, drill.radius
    local left, top, right, bottom = x - r, y - r, x + r, y + r
    for _, entity in ipairs(surface.find_entities_filtered{
      area={{left, top}, {right, bottom}}, type="resource", name=name
    }) do
      local pos = entity.position
      if pos.x >= left and pos.x <= right and pos.y >= top and pos.y <= bottom then
        local column = seen[pos.x]
        if not column then column = {}; seen[pos.x] = column end
        if not column[pos.y] then
          column[pos.y] = true
          local index = #tiles + 1
          tiles[index] = {entity=entity, x=pos.x, y=pos.y, index=index}
        end
      end
    end
  end
  table.sort(tiles, tile_by_position)
  return tiles
end

local function sample(patch, name, prototype, mineable, surface, force)
  local remaining, tile_count = 0, 0
  for _, tile in ipairs(patch.tiles) do
    if tile.entity.valid then
      remaining = remaining + tile.entity.amount
      tile_count = tile_count + 1
    end
  end
  local infinite = prototype.infinite_resource
  local normal, minimum = prototype.normal_resource_amount, prototype.minimum_resource_amount
  local row = {id=patch.id, resource=name, x=patch.x, y=patch.y, drills={}, assigned=0, working=0,
    output=0, productivity=0, drain=0, fluid_rate=0, fluid=mineable.required_fluid}
  if infinite then
    row.yield = tile_count > 0 and Math.yield(remaining / tile_count, normal, minimum) or 0
  else
    row.remaining = remaining
  end
  for _, entry in ipairs(patch.drills) do
    local drill = entry.entity
    local target = drill.valid and drill.surface == surface and drill.force == force and drill.mining_target
    if target and target.valid and target.type == "resource" and target.name == name then
      row.assigned = row.assigned + 1
      row.drills[drill.name] = (row.drills[drill.name] or 0) + 1
      if drill.status == defines.entity_status.working then
        row.working = row.working + 1
        local yield = infinite and Math.yield(target.amount, normal, minimum) or 1
        local output, productivity, drain, fluid = Math.drill_rates(drill.prototype.mining_speed,
          drill.speed_bonus, drill.productivity_bonus, mineable.mining_time,
          drill.prototype.resource_drain_rate_percent or 100, yield, row.fluid and mineable.fluid_amount or 0)
        row.output, row.productivity = row.output + output, row.productivity + productivity
        row.drain, row.fluid_rate = row.drain + drain, row.fluid_rate + fluid
      end
    end
  end
  if not infinite and row.drain > 0 then row.depletion = remaining / row.drain end
  if row.assigned > 0 then return row end
end

function P.invalidate(sidx, discard)
  local cache = storage.resource_patch_cache
  if not cache then return end
  if not sidx then
    storage.resource_patch_cache = nil
  elseif discard then
    cache[sidx] = nil
  else
    for _, scope in pairs(cache[sidx] or {}) do
      for _, entry in pairs(scope) do entry.dirty = true end
    end
  end
end

local function resource_entry(surface, force, name)
  storage.resource_patch_cache = storage.resource_patch_cache or {}
  local cache = storage.resource_patch_cache
  cache[surface.index] = cache[surface.index] or {}
  local scopes = cache[surface.index]
  scopes[force.index] = scopes[force.index] or {}
  local scope = scopes[force.index]
  scope[name] = scope[name] or {}
  return scope[name]
end

function P.read(surface, force, name, entities, revalidate)
  local entry = resource_entry(surface, force, name)
  if not revalidate and entry.tick and game.tick - entry.tick < P.SAMPLE_TICKS then return entry.rows, entry.partial end

  if entry.dirty or entry.census ~= entities then
    local drills, max_radius, partial = ordered_drills(entities)
    if entry.dirty or not entry.drills or not same_drills(drills, entry.drills) then
      entry.patches = clusters(drills, max_radius)
      for _, patch in ipairs(entry.patches) do
        patch.x, patch.y = (patch.min_x + patch.max_x) / 2, (patch.min_y + patch.max_y) / 2
        patch.tiles = reachable(surface, name, patch.drills)
      end
      entry.drills = drills
    end
    entry.partial, entry.census, entry.dirty = partial, entities, nil
  end

  local prototype = prototypes.entity[name]
  local mineable = prototype.mineable_properties
  entry.rows = {}
  for _, patch in ipairs(entry.patches) do
    local row = sample(patch, name, prototype, mineable, surface, force)
    if row then entry.rows[#entry.rows + 1] = row end
  end
  entry.tick = game.tick
  return entry.rows, entry.partial
end

function P.by_rate(a, b)
  local a_rate, b_rate = a.rate or -math.huge, b.rate or -math.huge
  if a_rate ~= b_rate then return a_rate > b_rate end
  local a_x, b_x = a.x or math.huge, b.x or math.huge
  if a_x ~= b_x then return a_x < b_x end
  local a_y, b_y = a.y or math.huge, b.y or math.huge
  if a_y ~= b_y then return a_y < b_y end
  local a_resource, b_resource = a.resource or "", b.resource or ""
  if a_resource ~= b_resource then return a_resource < b_resource end
  return (a.id or math.huge) < (b.id or math.huge)
end

return P
