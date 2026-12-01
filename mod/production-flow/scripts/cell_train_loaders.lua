local Layout = require("scripts.cell_rate_layout")
local buffer_arms = require("scripts.cell_train_buffer_arms")

local Loader = {}
local function is_loader(entity)
  return entity.type == "loader" or entity.type == "loader-1x1"
end

-- Keep the engine-confirmed wagon endpoint for a loader whose inventory
-- disappears when the train departs. Repositioned or flipped loaders must
-- qualify again before they can use that observation.
function Loader.remember(connections, loader, wagon)
  connections[loader.unit_number] = {wagon = wagon.unit_number, direction = loader.direction,
    x = loader.position.x, y = loader.position.y, mode = loader.loader_type}
end

function Loader.faces_wagon(device, wagon, box, docked, incoming, berth)
  if device.loader_type ~= (incoming and "output" or "input") or not device.prototype.allow_rail_interaction then
    return false
  end
  local target = device.loader_container
  if target then return target == wagon end
  if not docked then
    local saved = berth and berth.loaders and berth.loaders[device.unit_number]
    if saved and saved.direction == device.direction and saved.mode == device.loader_type
      and saved.x == device.position.x and saved.y == device.position.y then return saved.wagon == wagon.unit_number end
  end
  if not box then return false end
  -- Older saves, docked loaders without a woken rail target, and equipment
  -- placed between visits resolve via their pickup/drop point.
  local distance = device.prototype.container_distance * (incoming and -1 or 1)
  local x, y, direction = device.position.x, device.position.y, device.direction
  if direction == defines.direction.north then y = y - distance
  elseif direction == defines.direction.south then y = y + distance
  elseif direction == defines.direction.east then x = x + distance
  elseif direction == defines.direction.west then x = x - distance
  else return false end
  return x >= box.left_top.x and x < box.right_bottom.x and y >= box.left_top.y and y < box.right_bottom.y
end

local function allows_item(loader, name)
  local mode = loader.loader_filter_mode
  if not mode then return true end
  local used, matched = 0, 0
  for i = 1, loader.filter_slot_count do
    local filter = loader.get_filter(i)
    if filter then
      used = used + 1
      if filter.quality and (not filter.name or filter.name == name) then return nil end
      if filter.name == name then
        matched = matched + 1
      end
    end
  end
  if used == 0 then return true end
  if loader.prototype.per_lane_filters and matched ~= loader.filter_slot_count then return nil end
  return (matched > 0) ~= (mode == "blacklist")
end

local function stack_height(loader)
  local limit = loader.prototype.loader_max_belt_stack_size or 1
  local override = loader.loader_belt_stack_size_override
  if override > 0 then limit = math.min(limit, override) end
  return math.min(limit, 1 + loader.force.belt_stack_size_bonus)
end

function Loader.is_belt(entity)
  return is_loader(entity) or entity.type == "transport-belt" or entity.type == "underground-belt"
    or entity.type == "splitter" or entity.type == "lane-splitter"
end

-- Reject a shared segment across independent endpoints. Summing each wagon's
-- apparent bandwidth through the same belt would invent transfer capacity.
local function finish(rate, visited, context)
  if rate > 0 then
    context.used = context.used or {}
    for unit in pairs(visited) do
      if context.used[unit] then return nil end
      context.used[unit] = true
    end
  end
  return rate
end

local function arm_capacity(arms, pickup_height, drop_height)
  if not arms then return math.huge end
  table.sort(arms, function(a, b) return a.unit_number < b.unit_number end)
  local total = 0
  for _, arm in ipairs(arms) do
    local rate, unavailable = Layout.inserter_capacity(arm, pickup_height, drop_height)
    if not rate then return nil, unavailable end
    total = total + rate
  end
  return total
end

local function competing_feeder(start, visited, source)
  -- The run is bounded by Layout.margin. Include another margin for the reach
  -- of nearby devices. A longer prototype reach or a saturated scan leaves
  -- exclusivity unknown. Drop targets identify tiles rather than lanes.
  if prototypes.max_inserter_reach_distance > Layout.margin - 1 then return true end
  local p, reach = start.position, 2 * Layout.margin
  local limit = 1024
  local devices = start.surface.find_entities_filtered {
    area = {{p.x - reach, p.y - reach}, {p.x + reach, p.y + reach}},
    type = {"inserter", "mining-drill"}, limit = limit,
  }
  if #devices == limit then return true end
  for _, device in ipairs(devices) do
    local drop = device.drop_target
    if device ~= source and drop and visited[drop.unit_number] then return true end
  end
  return false
end

-- Follow a dedicated belt run in cargo-flow order (reversed for pickup).
-- A split or merge needs allocation across consumers/wagons, so its rate
-- stays unknown. Independent runs are summed by the caller.
function Loader.rate(start, buffers, name, incoming, context, wagon_arms)
  local current, visited = start, {}
  local belt_rate, buffer_arms_found, height = math.huge, nil, 1
  local buffer_loader_found = false
  local limit = 2 * Layout.margin + 2
  for step = 1, limit do
    if not current.valid or current.force ~= start.force or current.surface ~= start.surface then return nil end
    if visited[current.unit_number] or math.abs(current.position.x - start.position.x) > Layout.margin
      or math.abs(current.position.y - start.position.y) > Layout.margin then return nil end
    visited[current.unit_number] = true
    if current.type == "splitter" or current.type == "lane-splitter" then return nil end
    if not is_loader(current) and current.type ~= "transport-belt" and current.type ~= "underground-belt" then return nil end
    if current.get_circuit_network(defines.wire_connector_id.circuit_red)
      or current.get_circuit_network(defines.wire_connector_id.circuit_green) then return nil end
    if current.disabled_by_script then
      if is_loader(current) then return nil, "cells-handoff-script-disabled" end
      return 0
    end
    belt_rate = math.min(belt_rate, current.prototype.belt_speed * 480)
    if is_loader(current) then
      local allowed = allows_item(current, name)
      if allowed == nil then return nil end
      if not allowed then return 0 end
      if current ~= start then
        local target = current.loader_container
        buffer_loader_found = current.loader_type == (incoming and "input" or "output")
          and target and buffers[target.unit_number] == target
        if buffer_loader_found and buffer_arms_found then return nil end
        if buffer_loader_found and not incoming then height = stack_height(current) end
        break
      end
      if incoming then height = stack_height(current) end
    end
    context.arms = context.arms or buffer_arms(buffers, name, incoming)
    local endpoint = context.arms[current.unit_number]
    if endpoint ~= nil then
      if not endpoint or buffer_arms_found then return nil end
      buffer_arms_found = endpoint
    end
    local neighbours = current.belt_neighbours
    if #neighbours.inputs > 1 or #neighbours.outputs > 1 then return nil end
    if incoming and current == start and wagon_arms and #neighbours.inputs > 0 then
      return nil, "cells-handoff-belt-shared"
    end
    if current.type == "underground-belt" and current.belt_to_ground_type == (incoming and "input" or "output") then
      current = current.underground_belt_neighbour
    else
      current = (incoming and neighbours.outputs or neighbours.inputs)[1]
    end
    if not current then break end
    if step == limit then return nil end
  end
  if not buffer_arms_found and not buffer_loader_found then return 0 end
  local source_arms, sink_arms = wagon_arms, buffer_arms_found
  if not incoming then source_arms, sink_arms = sink_arms, source_arms end
  -- An inserter fills one lane. Its effective drop height also determines
  -- how many items the receiving inserters can grab in one belt interaction.
  if source_arms then
    local arm = source_arms[1]
    if not incoming then
      local drop = arm.drop_target
      if drop and #drop.belt_neighbours.inputs > 0 then return nil, "cells-handoff-belt-shared" end
    end
    height = Layout.inserter_drop_height(arm)
    belt_rate = belt_rate / 2
  end
  local supply, unavailable = arm_capacity(source_arms, nil, height)
  if not supply then return nil, unavailable end
  if competing_feeder(start, visited, source_arms and source_arms[1]) then
    return nil, "cells-handoff-belt-shared"
  end
  local demand = arm_capacity(sink_arms, height)
  if not demand then return nil end
  return finish(math.min(supply, demand, belt_rate * height), visited, context)
end

return Loader
