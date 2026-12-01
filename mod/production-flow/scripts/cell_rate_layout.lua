local Layout = { margin = 16 }

function Layout.inserter_drop_height(entity)
  -- The runtime exposes a hand-size override (included in target pickup
  -- count), but only loaders expose a separate belt stack override.
  return math.min(entity.prototype.inserter_max_belt_stack_size or 1,
    1 + (entity.force.belt_stack_size_bonus or 0))
end

function Layout.inserter_capacity(entity, pickup_height, drop_height)
  local origin, pickup, drop = entity.position, entity.pickup_position, entity.drop_position
  local ax, ay, bx, by = pickup.x - origin.x, pickup.y - origin.y, drop.x - origin.x, drop.y - origin.y
  local ar, br = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
  if ar <= 0 or br <= 0 then return end
  local angle = math.acos(math.max(-1, math.min(1, (ax * bx + ay * by) / (ar * br)))) / (2 * math.pi)
  local proto = entity.prototype
  local rotation = proto.get_inserter_rotation_speed(entity.quality)
  local extension = proto.get_inserter_extension_speed(entity.quality)
  if not rotation or rotation <= 0 or not extension or extension <= 0 then return end
  local swing = math.max(angle / rotation, math.abs(ar - br) / extension)
  local stack = entity.inserter_target_pickup_count
  if stack <= 0 then return 0 end
  -- A partial hand can change drop timing and what the receiver picks up.
  -- The prototype flag can also reduce the hand unless a partial drop is forced.
  if drop_height and stack % drop_height ~= 0 then return nil, "cells-handoff-partial-stack" end
  -- With saturated endpoints, each belt interaction moves up to one whole
  -- belt stack. Inventory endpoints can move the full hand in one tick.
  local pickup_ticks = pickup_height and math.ceil(stack / pickup_height) or 1
  local drop_ticks = drop_height and math.ceil(stack / drop_height) or 1
  return 60 * stack / (2 * math.ceil(swing) + pickup_ticks + drop_ticks)
end

return Layout
