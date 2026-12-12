-- Cache current drill targets for surface charts and rate cards.
local Mining = {}
local Patches = require("scripts.resource_patches")
local PatchMath = require("scripts.resource_patch_math")
local Sampler = require("scripts.sampler")

local periods = {}
for _, period in ipairs(Sampler.PERIODS) do periods[period] = true end

-- Keep only latched materials, independently for each measured window.
-- No player, layout, or filter is part of the key.
function Mining.pins(surface, force, period, shares)
  local saved = storage.mining_pins
  local index = force and (force.index or force.name or 0)
  local tracked = surface and index and periods[period]
  local scoped = tracked and saved and saved[surface.index]
  local scope = scoped and scoped[index]
  local previous = scope and scope[period]
  local pinned = {}
  for key, share in pairs(shares) do
    if share >= (previous and previous[key] and 0.4 or 0.5) then pinned[key] = true end
  end
  if tracked and next(pinned) then
    saved = saved or {}
    storage.mining_pins = saved
    scoped = scoped or {}
    saved[surface.index] = scoped
    scope = scope or {}
    scoped[index] = scope
    scope[period] = pinned
  elseif scope then
    scope[period] = nil
    if not next(scope) then scoped[index] = nil end
    if not next(scoped) then saved[surface.index] = nil end
  end
  return pinned
end

function Mining.required_fluid(sources)
  local best, fluid, count
  for name, row in pairs(sources) do
    local drills = 0
    for _, n in pairs(row.drills) do drills = drills + n end
    if not best or drills > count or drills == count and (
      not row.input and fluid or (row.input == nil) == (fluid == nil) and name < best
    ) then
      best, fluid, count = name, row.input, drills
    end
  end
  return fluid
end

local by_material
local DRILL_CACHE_TICKS = 300

local function index_resources()
  local materials = {}
  local function add(key, resource)
    local definitions = materials[key]
    if not definitions then
      definitions = {}
      materials[key] = definitions
    end
    definitions[resource.name] = resource
  end
  for name, prototype in pairs(prototypes.get_entity_filtered{{filter="type", type="resource"}}) do
    local mineable = prototype.mineable_properties
    if mineable and mineable.minable and mineable.products and #mineable.products > 0 then
      local resource = {name=name, caption=prototype.localised_name, products={}}
      for _, product in ipairs(mineable.products) do
        local key = product.type .. "/" .. product.name
        resource.products[key] = true
        add(key, resource)
      end
      if mineable.required_fluid and (mineable.fluid_amount or 0) > 0 then
        resource.input = "fluid/" .. mineable.required_fluid
        add(resource.input, resource)
      end
    end
  end
  return materials
end

function Mining.invalidate(sidx, discard, merged_source, merged_destination)
  Patches.invalidate(sidx, discard)
  if merged_source and storage.mining_pins then
    for index, scoped in pairs(storage.mining_pins) do
      scoped[merged_source], scoped[merged_destination] = nil, nil
      if not next(scoped) then storage.mining_pins[index] = nil end
    end
  elseif not sidx then
    storage.mining_pins = nil
  elseif discard and storage.mining_pins then
    storage.mining_pins[sidx] = nil
  end
  if not sidx then by_material = nil end
  local cache = storage and storage.mining_cache
  if not cache then return end
  if not sidx then
    storage.mining_cache = {}
    return
  end
  local prefix = tostring(sidx) .. ":"
  for k in pairs(cache) do
    if k:sub(1, #prefix) == prefix then cache[k] = nil end
  end
end

local function drill_census(surface, force, fresh, revalidate)
  local target_force = force or (game.forces and game.forces.player) or "player"
  local force_key = type(target_force) == "string" and target_force or target_force.index
  local cache_key = surface.index .. ":" .. tostring(force_key)
  local cache
  if storage then
    cache = storage.mining_cache
    if not cache then cache = {}; storage.mining_cache = cache end
  end
  local entry = cache and cache[cache_key]
  if not revalidate and entry and entry.targets and entry.surface == surface and game.tick >= entry.tick then
    local age = game.tick - entry.tick
    if (fresh and age == 0) or (not fresh and age < DRILL_CACHE_TICKS) then
      return entry
    end
  end
  local counts, targets = {}, {}
  for _, drill in ipairs(surface.find_entities_filtered{type="mining-drill", force=target_force}) do
    local target = drill.mining_target
    if target and target.valid and target.type == "resource" then
      local types = counts[target.name]
      if not types then types = {}; counts[target.name] = types end
      types[drill.name] = (types[drill.name] or 0) + 1
      local drills = targets[target.name]
      if not drills then drills = {}; targets[target.name] = drills end
      drills[#drills + 1] = drill
    end
  end
  entry = {tick=game.tick, surface=surface, counts=counts, targets=targets}
  if cache then
    for k, v in pairs(cache) do
      if v.surface and v.surface.valid == false then cache[k] = nil end
    end
    cache[cache_key] = entry
  end
  return entry
end

function Mining.active_sources(surface, key, force)
  if not by_material then by_material = index_resources() end
  local definitions = by_material[key]
  if not definitions or not surface then return end
  local census = drill_census(surface, force)
  local sources = {}
  for name, resource in pairs(definitions) do
    if resource.products[key] and census.counts[name] then
      sources[name] = { drills = census.counts[name], input = resource.input }
    end
  end
  if next(sources) then return sources end
end

function Mining.sources_and_uses(sidx, key, force, fresh, include_patches, patch_to_validate)
  if not by_material then by_material = index_resources() end
  local made, used = {}, {}
  local definitions = by_material[key]
  local surface = definitions and game.surfaces[sidx]
  if not surface then return made, used end
  local census = drill_census(surface, force, fresh, patch_to_validate ~= nil)
  for name, resource in pairs(definitions) do
    local row = {resource=resource, drills=census.counts[name]}
    if resource.products[key] then made[#made + 1] = row end
    if resource.input == key and row.drills then used[#used + 1] = row end
  end
  local function by_name(a, b) return a.resource.name < b.resource.name end
  table.sort(made, by_name)
  table.sort(used, by_name)
  if include_patches then
    for _, row in ipairs(made) do
      if row.drills then
        local name = row.resource.name
        local snapshots, partial = Patches.read(surface, force, name, census.targets[name], name == patch_to_validate)
        local amount, eligible = PatchMath.product(prototypes.entity[name].mineable_properties, key)
        row.patches, row.partial, row.estimated = {}, partial, 0
        for _, snapshot in ipairs(snapshots) do
          local rate = snapshot.output * amount + snapshot.productivity * eligible
          row.patches[#row.patches + 1] = setmetatable({rate=rate}, {__index=snapshot})
          row.estimated = row.estimated + rate
        end
      end
    end
  end
  return made, used
end

return Mining
