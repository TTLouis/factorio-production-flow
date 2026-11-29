-- Production accounting belongs to a force. The default team keeps the original
-- save tables in place; additional player teams use identical, independent stores.
local F = {}
local active_force, active_data

function F.force()
  return active_force or (game and game.forces and game.forces.player)
end

function F.data()
  return active_data or storage
end

function F.team(force)
  return storage.force_production and storage.force_production[force.index]
end

function F.spectator(player)
  if game and game.forces and game.forces.spectator then return player.force == game.forces.spectator end
  local controller = defines and defines.controllers and defines.controllers.spectator
  return controller ~= nil and (player.controller_type == controller or player.physical_controller_type == controller)
end

function F.can_edit_cells(player)
  return player.force == F.force() and not F.spectator(player)
end

function F.selectable(force)
  return force and force.valid and force.name ~= "spectator" and (force == game.forces.player or F.team(force) ~= nil)
end

function F.view(player)
  if not F.spectator(player) then return player.force end
  local ui = storage.ui and storage.ui[player.index]
  local chosen = ui and ui.observed_force
  if F.selectable(chosen) then return chosen end
  return game.forces.player
end

function F.view_index(player)
  if F.spectator(player) then return F.view(player).index end
  return player.force_index
end

function F.choices()
  local names = {}
  for _, data in pairs(storage.force_production or {}) do
    if data.force.valid and data.force.name ~= "spectator" then names[#names + 1] = data.force.name end
  end
  table.sort(names)
  table.insert(names, 1, game.forces.player.name)
  return names
end

function F.register(force)
  if force == game.forces.player or force.name == "spectator" then return false end
  storage.force_production = storage.force_production or {}
  local existing = storage.force_production[force.index]
  if existing and existing.force == force then return false end
  storage.force_production[force.index] = { force = force }
  return true
end

function F.run(force, fn, ...)
  if force == F.force() then return fn(...) end
  local data
  if force ~= game.forces.player then
    data = F.team(force)
    if not data or data.force ~= force then return end
  end
  local previous_force, previous_data = active_force, active_data
  active_force, active_data = force, data
  local ok, result = pcall(fn, ...)
  active_force, active_data = previous_force, previous_data
  if not ok then error(result, 0) end
  return result
end

function F.each(fn, ...)
  F.run(game.forces.player, fn, ...)
  if not storage.force_production then return end
  for _, data in pairs(storage.force_production) do
    if data.force.valid then F.run(data.force, fn, ...) end
  end
end

return F
