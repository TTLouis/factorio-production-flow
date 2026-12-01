local Layout = require("scripts.cell_rate_layout")
local Loader = require("scripts.cell_train_loaders")
local Handoff = {}

local function material_exists(kind, name)
  return prototypes[kind] and prototypes[kind][name]
end

local function wagon_load(wagon, kind, name, dedicated)
  local amount = 0
  if kind == "item" and wagon.type == "cargo-wagon" then
    local proto = prototypes.item[name]
    local inventory = wagon.get_inventory(defines.inventory.cargo_wagon)
    local last = inventory.supports_bar() and inventory.get_bar() - 1 or #inventory
    for i = 1, last do
      local filter = inventory.get_filter(i)
      if filter and filter.quality and (not filter.name or filter.name == name) then return nil end
      if (filter and filter.name == name) or (not filter and dedicated) then
        amount = amount + proto.stack_size
      end
    end
  elseif kind == "fluid" and wagon.type == "fluid-wagon" and dedicated then
    amount = wagon.get_fluid_capacity(1)
  end
  return amount
end

function Handoff.payload(train, kind, name, dedicated)
  if not material_exists(kind, name) then return nil end
  local total = 0
  for _, wagon in ipairs(train.carriages) do
    local load = wagon_load(wagon, kind, name, dedicated)
    if not load then return nil end
    total = total + load
  end
  return total
end

local function controlled(device)
  return device.get_circuit_network(defines.wire_connector_id.circuit_red)
    or device.get_circuit_network(defines.wire_connector_id.circuit_green)
end

local function inside(box, p)
  return p.x >= box.left_top.x and p.x < box.right_bottom.x and p.y >= box.left_top.y and p.y < box.right_bottom.y
end

local function wagon_area(box)
  return {{box.left_top.x - 8, box.left_top.y - 8}, {box.right_bottom.x + 8, box.right_bottom.y + 8}}
end

local function arm_rate(arm, wagon, box, docked, buffers, name, incoming)
  local source, target = arm.pickup_target, arm.drop_target
  if not incoming then source, target = target, source end
  if not target or target.force ~= arm.force then return 0 end
  local belt = Loader.is_belt(target) and target
  if not belt and buffers[target.unit_number] ~= target then return 0 end
  if docked then
    if source ~= wagon then return 0 end
  else
    local position = incoming and arm.pickup_position or arm.drop_position
    if source or not inside(box, position) then return 0 end
  end
  if arm.disabled_by_script or controlled(arm) then return nil end
  if arm.use_filters then
    local matched = false
    for i = 1, arm.filter_slot_count do
      local filter = arm.get_filter(i)
      if filter then
        if filter.quality and (not filter.name or filter.name == name) then return nil end
        if filter.name == name then matched = true end
      end
    end
    if matched == (arm.inserter_filter_mode == "blacklist") then return 0 end
  end
  if belt and arm.inserter_target_pickup_count > 0 then return 0, belt end
  return Layout.inserter_capacity(arm)
end

local function same_pump(saved, pump)
  return saved and saved.direction == pump.direction and saved.x == pump.position.x and saved.y == pump.position.y
end

local function targets_wagon(target, wagon, box)
  -- The engine exposes the aligned rail entity for vanilla pumps.
  return target and target.valid and (target == wagon or (target.position and inside(box, target.position)))
end

local function pump_link(rails, wagons, slots)
  if #rails ~= 1 then return nil end
  local target, link = rails[1], nil
  for _, wagon in ipairs(wagons) do
    if targets_wagon(target, wagon, slots[wagon.unit_number]) then
      if link then return nil end
      link = {wagon = wagon.unit_number, rail = target ~= wagon and target or nil}
    end
  end
  return link
end

-- Train events and the periodic visit update call this after the stop is
-- registered. Pumps can connect several ticks after the arrival event.
function Handoff.remember_pumps(berth, station)
  local pumps, seen, wagons, slots = berth.pumps or {}, {}, {}, berth.slots
  for _, wagon in ipairs(berth.train.carriages) do
    if wagon.type == "fluid-wagon" and slots[wagon.unit_number] then
      wagons[#wagons + 1] = wagon
    end
  end
  for _, wagon in ipairs(wagons) do
    for _, pump in pairs(station.surface.find_entities_filtered {
      area = wagon_area(slots[wagon.unit_number]), type = "pump", force = station.force,
    }) do
      local unit = pump.unit_number
      if not seen[unit] then
        seen[unit] = true
        local saved = pumps[unit]
        if not same_pump(saved, pump) then
          saved = {direction = pump.direction, x = pump.position.x, y = pump.position.y}
        end
        local input, output = pump.pump_input_rail_targets, pump.pump_output_rail_targets
        if #input > 0 then saved.input = pump_link(input, wagons, slots) end
        if #output > 0 then saved.output = pump_link(output, wagons, slots) end
        pumps[unit] = (saved.input or saved.output) and saved or nil
      end
    end
  end
  for unit in pairs(pumps) do if not seen[unit] then pumps[unit] = nil end end
  berth.pumps = next(pumps) and pumps or nil
end

local function pump_rate(pump, wagon, box, docked, berth, tanks, name, incoming)
  local buffered = false
  for i = 1, pump.fluids_count do
    local filter = pump.get_fluid_filter(i)
    if filter and filter.name ~= name then return 0 end
    for _, port in pairs(pump.get_fluid_box_pipe_connections(i) or {}) do
      local target, index = port.target, port.target_fluidbox_index
      if port.flow_direction == (incoming and "output" or "input") and target and target.valid
        and index and target.has_fluid_segment(index) then
        buffered = buffered or tanks[target.get_fluid_segment_id(index)]
      end
    end
  end
  if not buffered then return 0 end
  local side = incoming and "input" or "output"
  local rails = incoming and pump.pump_input_rail_targets or pump.pump_output_rail_targets
  if docked then
    if #rails > 1 then return nil, "cells-handoff-pump-link-unknown" end
    if not targets_wagon(rails[1], wagon, box) then return 0 end
  else
    local saved = berth.pumps and berth.pumps[pump.unit_number]
    local link = same_pump(saved, pump) and saved[side]
    if not link or (link.rail and not link.rail.valid) then return nil, "cells-handoff-pump-link-unknown" end
    if link.wagon ~= wagon.unit_number then return 0 end
    if #rails > 1 or (#rails == 1 and rails[1] ~= (link.rail or wagon)) then
      return nil, "cells-handoff-pump-link-unknown"
    end
  end
  if pump.disabled_by_script then return nil, "cells-handoff-script-disabled" end
  if controlled(pump) then return nil end
  local speed = pump.prototype.get_pumping_speed(pump.quality)
  return speed and 60 * speed
end

-- A train cannot finish until the slowest allocated wagon finishes. Parallel
-- arms on one wagon add, but spare arms on a different wagon cannot help it.
function Handoff.inspect(station, stop, kind, name, dedicated, incoming, scheduled)
  local result = {station = station.backer_name}
  if not next(stop.buffers or {}) then return result end
  if not material_exists(kind, name) then
    result.unavailable = "cells-handoff-material-removed"
    return result
  end
  local train = station.get_stopped_train()
  local docked = train and train.valid
  local berth = stop.berth
  if not docked then
    if not berth or not berth.train.valid or berth.direction ~= station.direction
      or berth.position.x ~= station.position.x or berth.position.y ~= station.position.y then return result end
    for _, candidate in ipairs(scheduled or {}) do
      if candidate == berth.train then train = candidate; break end
    end
    if not train or not train.valid then return result end
  end
  result.train = train.id
  local tanks = {}
  for _, tank in pairs(stop.buffers) do
    if tank.valid and tank.type == "storage-tank" and tank.force == station.force and tank.surface == station.surface then
      for i = 1, tank.fluids_count do
        if tank.has_fluid_segment(i) then tanks[tank.get_fluid_segment_id(i)] = true end
      end
    end
  end
  local seconds, payload, blocked = 0, 0, false
  local loader_context = {}
  for _, wagon in ipairs(train.carriages) do
    local load = wagon_load(wagon, kind, name, dedicated)
    if not load then return result end
    if load > 0 then
      local box = docked and wagon.bounding_box or berth.slots[wagon.unit_number]
      if not box then return result end
      local capacity, belt_arms = 0, {}
      for _, device in pairs(station.surface.find_entities_filtered {
        area = wagon_area(box), type = kind == "item" and {"inserter", "loader", "loader-1x1"} or "pump", force = station.force,
      }) do
        local rate, unavailable
        if kind == "fluid" then
          rate, unavailable = pump_rate(device, wagon, box, docked, berth, tanks, name, incoming)
        elseif device.type == "inserter" then
          local belt
          rate, belt = arm_rate(device, wagon, box, docked, stop.buffers, name, incoming)
          if belt then
            local port = belt_arms[belt.unit_number]
            if port then
              -- Multiple drops can compete for the very same belt slots.
              if incoming then return result end
              port.arms[#port.arms + 1] = device
            else
              belt_arms[belt.unit_number] = {belt = belt, arms = {device}}
            end
          end
        elseif Loader.faces_wagon(device, wagon, box, docked, incoming, berth and berth.train == train and berth) then
          rate, unavailable = Loader.rate(device, stop.buffers, name, incoming, loader_context)
        else
          rate = 0
        end
        if not rate then result.unavailable = unavailable; return result end
        capacity = capacity + rate
      end
      for _, port in pairs(belt_arms) do
        local rate, unavailable = Loader.rate(port.belt, stop.buffers, name, incoming, loader_context, port.arms)
        if not rate then result.unavailable = unavailable; return result end
        capacity = capacity + rate
      end
      if capacity == 0 then
        blocked = true
      else
        local transfer = load / capacity
        if transfer > seconds then
          seconds, result.slowest_load, result.slowest_rate = transfer, load, capacity
        end
      end
      payload = payload + load
    end
  end
  if blocked then result.rate = 0; return result end
  if seconds == 0 then return result end
  result.rate, result.seconds, result.payload = payload / seconds, seconds, payload
  local schedule = train.schedule
  local record = docked and schedule and schedule.records[schedule.current]
  if not record or record.station ~= station.backer_name then
    record = nil
    for _, visit in ipairs(schedule and schedule.records or {}) do
      if visit.station == station.backer_name then
        if record then record = nil; break end
        record = visit
      end
    end
  end
  local waits = record and record.wait_conditions
  if waits and #waits == 1 and waits[1].type == "time" and waits[1].ticks then
    result.dwell = waits[1].ticks / 60
  end
  return result
end

function Handoff.status(handoff, demand)
  if handoff and handoff.unavailable then return "unknown" end
  if demand == 0 then return "idle" end
  if not handoff or handoff.rate == nil or not demand then return "unknown" end
  if handoff.rate < demand then return "slow" end
  if handoff.dwell then
    if handoff.seconds > handoff.dwell then return "short" end
    if handoff.rate * handoff.seconds < demand * handoff.dwell then return "occupied" end
    return "fits"
  end
  return "dwell"
end

return Handoff
