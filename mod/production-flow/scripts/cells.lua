local PowerFlow = require("scripts.cell_power_flow")
local Electricity = require("scripts.electricity")
local ElectricityBalance = require("scripts.electricity_balance")
local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
local Selection = require("shared.cell_selection")
local Outlines = require("scripts.cell_outlines")
local Sampler = require("scripts.sampler")
local ChestStock = require("scripts.chest_stock")
local Capacity = require("scripts.cell_capacity")
local Model = require("scripts.model")
local Picker = require("scripts.material_picker")
local Su = require("scripts.surfaces")
local Rail = require("scripts.cell_rail")
local RailSuggestions = require("scripts.cell_rail_suggestions")
local BufferSuggestions = require("scripts.cell_rail_buffer_suggestions")
local PortSuggestions = require("scripts.cell_port_suggestions")
local Split = require("scripts.cell_split")

local Cells = { NAME = "ssk_cells", DELETE_NAME = "ssk_cell_delete" }
local selection_modes = { select = true, add = true, remove = true }
-- Clicks that change a proposed subdivision. Machine drags and picked
-- materials are marked where they are applied.
local edit_tags = { port = true, port_suggestion = true, forget = true, unlink_stop = true, clear_buffers = true }

-- A proposed subdivision counts as edited once the player changes it or its name.
local function split_edited(session)
  for _, child in ipairs(session.staged) do
    if not child.proposed or child.touched or child.name ~= child.suggested_name then return true end
  end
  return false
end
local supported = {}
for _, kind in ipairs(Selection.types) do supported[kind] = true end
local power_types = Selection.power_equipment
local type_options = { "auto", "production", "electricity" }
Cells.POWER_BADGE = "[img=tooltip-category-electricity] "

local function state()
  local force_data = ForceScope.data()
  force_data.production_cells = force_data.production_cells or { next_id = 1, records = {}, drafts = {} }
  return force_data.production_cells
end

function Cells.save_transport_adjustment(view, id, key, value)
  local cells = ForceScope.data().production_cells
  if not cells or not cells.records[id] then return false end
  local transport = view.other_transport or {}
  local adjustments = transport[id] or {}
  adjustments[key] = value
  transport[id] = next(adjustments) and adjustments or nil
  view.other_transport = next(transport) and transport or nil
  return true
end

function Cells.prune_transport_adjustments()
  local cells = ForceScope.data().production_cells
  local force = ForceScope.force()
  for index, ui in pairs(storage.ui or {}) do
    local view = ui.cells
    local transport = view and view.other_transport
    local player = transport and game.get_player(index)
    if player and ForceScope.view(player) == force then
      for id, adjustments in pairs(transport) do
        if not cells or not cells.records[id] or not next(adjustments) then transport[id] = nil end
      end
      if not next(transport) then view.other_transport = nil end
    end
  end
end

local function eligible(entity, surface_index, types)
  return Selection.in_scope(entity, ForceScope.force(), surface_index) and types[entity.type] and entity.unit_number
end

local function live_members(entities, surface_index, types)
  local members, count = {}, 0
  for _, entity in pairs(entities or {}) do
    if eligible(entity, surface_index, types or supported) and not members[entity.unit_number] then
      members[entity.unit_number] = entity
      count = count + 1
    end
  end
  return members, count
end

-- Members are stored by unit number. A record also keeps each member's position so
-- that a machine built where a member was removed (upgrade, fast-replace, ghost
-- revival, manual re-placement) can take over its slot. Positions are half-tile
-- keys because machine centres sit on tile or half-tile coordinates.
local function position_key(position)
  return math.floor(position.x * 2 + 0.5) .. ":" .. math.floor(position.y * 2 + 0.5)
end

local function spot(entity, power)
  return { x = entity.position.x, y = entity.position.y, w = entity.tile_width, h = entity.tile_height,
    power_kind = power and entity.type or nil,
    electric = not power and entity.prototype and entity.prototype.electric_energy_source_prototype ~= nil or nil }
end

local function positions_of(members, power_members)
  local positions = {}
  for unit, entity in pairs(members or {}) do
    if entity.valid then positions[unit] = spot(entity) end
  end
  for unit, entity in pairs(power_members or {}) do
    if entity.valid then positions[unit] = spot(entity, true) end
  end
  return positions
end

local function member_at(record, unit)
  return (record.power_members and record.power_members[unit]) or record.members[unit]
end

local function draft_vacancies(draft)
  local vacant, original = {}, draft.original
  if not original or original.surface_index ~= draft.surface_index then return vacant end
  local positions = original.positions or {}
  local force = ForceScope.force()
  for unit in pairs(draft.vacant or {}) do
    local entity = member_at(original, unit)
    if entity and not Selection.in_scope(entity, force, draft.surface_index) then vacant[unit] = positions[unit] end
  end
  for unit, entity in pairs(draft.members or {}) do
    if not Selection.in_scope(entity, force, draft.surface_index) then vacant[unit] = positions[unit] end
  end
  for unit, entity in pairs(draft.power_members or {}) do
    if not Selection.in_scope(entity, force, draft.surface_index) then vacant[unit] = positions[unit] end
  end
  return vacant
end

local function keep_vacancies(draft, members, power_members, positions)
  local vacant = draft_vacancies(draft)
  if not next(vacant) then return end
  local occupied = {}
  for _, position in pairs(positions) do occupied[position_key(position)] = true end
  for unit, position in pairs(vacant) do
    local key = position_key(position)
    if not occupied[key] then
      local group = position.power_kind and power_members or members
      group[unit], positions[unit], occupied[key] = member_at(draft.original, unit), position, true
    end
  end
end

local function count_keys(map)
  local count = 0
  for _ in pairs(map) do count = count + 1 end
  return count
end

local storage_types = Selection.reserves

function Cells.power_type(record, grid_cache, internal_only)
  if record.type_override then return record.type_override end
  local generators = record.generator_count or 0
  if generators > 0 and record.surface_index and next(record.power_members or {}) then
    if not internal_only then
      local _
      _, internal_only = ElectricityBalance.cell_connections(record, grid_cache)
    end
    for unit in pairs(internal_only) do
      local entity = record.power_members[unit]
      if entity and Selection.generators[entity.type] then generators = generators - 1 end
    end
  end
  if generators > 0 then return "electricity" end
  if (record.reserve_count or record.accumulator_count or 0) > 0 and not next(record.members or {}) then return "storage" end
  return "production"
end

function Cells.has_power_tab(record)
  return record ~= nil and ((record.generator_count or 0) > 0
    or (record.reserve_count or record.accumulator_count or 0) > 0
    or (record.electric_count or 0) > 0
    or record.type_override == "electricity" or record.type_override == "storage")
end

Cells.has_power = Cells.has_power_tab

local function add_unit(units, unit, id)
  local list = units[unit]
  if not list then list = {}; units[unit] = list end
  list[#list + 1] = id
  return list
end

function Cells.revision()
  local cells = ForceScope.data().production_cells
  return cells and cells.revision or 0
end

local function reindex_buffers(records, ids)
  ChestStock.refresh_cell_buffers(records, ids)
  -- Reindex also runs during configuration changes and force merges. Retain
  -- older readings after unlinking, but drop IDs whose records are gone.
  local data, removed = ForceScope.data(), {}
  local function find_removed(scan)
    for id in pairs(scan.cells or {}) do
      if not records[id] then removed[id] = true end
    end
  end
  for _, scan in ipairs(data.stock or {}) do find_removed(scan) end
  local batch = data.chest_stock and data.chest_stock.batch
  if batch then find_removed(batch) end
  if next(removed) then ChestStock.purge_cells(removed) end
end

-- storage.production_cells.slots[surface_index][position_key][cell_id] = unit_number
-- storage.cell_units[unit_number] = { cell_id, ... } is read by the sampler to
-- attribute measured crafts; ids are sorted so attribution order is stable.
function Cells.reindex()
  local cells = state()
  cells.revision = (cells.revision or 0) + 1
  local slots, units, power_units, children = {}, {}, {}, {}
  local ids = {}
  for id in pairs(cells.records) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local record = cells.records[id]
    local scope = record.parent_id or 0
    children[scope] = children[scope] or {}
    children[scope][#children[scope] + 1] = id
    if not record.positions then record.positions = positions_of(record.members, record.power_members) end
    record.since = record.since or game.tick
    local by_key = slots[record.surface_index] or {}
    slots[record.surface_index] = by_key
    local generators, consumers, reserves = 0, 0, 0
    for unit, position in pairs(record.positions) do
      local entity = member_at(record, unit)
      if entity and entity.valid then
        if record.power_members and record.power_members[unit] then
          position.power_kind = entity.type
        else
          position.electric = entity.prototype and entity.prototype.electric_energy_source_prototype ~= nil or nil
        end
      end
      if Selection.generators[position.power_kind] then generators = generators + 1 end
      if storage_types[position.power_kind] then reserves = reserves + 1 end
      if position.electric then consumers = consumers + 1 end
      local key = position_key(position)
      by_key[key] = by_key[key] or {}
      by_key[key][id] = unit
    end
    record.generator_count, record.electric_count = generators, consumers
    record.reserve_count = reserves
    for unit in pairs(record.members) do add_unit(units, unit, id) end
    for unit in pairs(record.power_members or {}) do add_unit(power_units, unit, id) end
  end
  cells.slots, cells.power_units, cells.children = slots, power_units, children
  -- Only peers compete in an overview; ancestor inclusion is intentional.
  local shared = {}
  for unit, list in pairs(units) do
    local counts = {}
    for _, id in ipairs(list) do
      local scope = cells.records[id].parent_id or 0
      counts[scope] = (counts[scope] or 0) + 1
    end
    for _, id in ipairs(list) do
      if counts[cells.records[id].parent_id or 0] > 1 then
        shared[unit] = shared[unit] or {}
        shared[unit][id] = true
      end
    end
  end
  Sampler.set_cell_membership(next(units) and units or nil, next(shared) and shared or nil)
  Rail.reindex(cells.records)
  reindex_buffers(cells.records, ids)
end

local function includes_members(parent, child)
  for unit in pairs(child.members or {}) do
    if not parent.members[unit] then return false end
  end
  for unit in pairs(child.power_members or {}) do
    if not (parent.power_members and parent.power_members[unit]) then return false end
  end
  return true
end

-- Destination ids can already exist, including the same parent and child ids.
function Cells.import_records(source)
  if not source or not next(source.records) then return end
  local cells, ids, remap = state(), {}, {}
  for id in pairs(source.records) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    remap[id] = cells.next_id
    cells.next_id = cells.next_id + 1
  end
  for _, id in ipairs(ids) do
    local record = source.records[id]
    record.id, record.parent_id, record.since = remap[id], remap[record.parent_id], game.tick
    cells.records[record.id] = record
  end
  Cells.reindex()
end

-- Validate inclusive membership, including vacant replacement slots.
function Cells.valid_hierarchy(records, record)
  local parent = record.parent_id and records[record.parent_id]
  if record.parent_id and (not parent or parent.surface_index ~= record.surface_index) then return false, "cells-parent-changed" end
  local seen, current = { [record.id] = true }, parent
  while current do
    if seen[current.id] then return false, "cells-parent-changed" end
    seen[current.id] = true
    current = current.parent_id and records[current.parent_id]
  end
  if parent and not includes_members(parent, record) then return false, "cells-outside-parent" end
  for _, child in pairs(records) do
    if child.parent_id == record.id then
      if child.surface_index ~= record.surface_index then return false, "cells-child-members" end
      if not includes_members(record, child) then return false, "cells-child-members" end
    end
  end
  return true
end

function Cells.missing(record, crafting_only)
  local positions = record.positions or {}
  local force = ForceScope.force()
  local count = 0
  for unit, entity in pairs(record.members) do
    if positions[unit] and not Selection.in_scope(entity, force, record.surface_index) then count = count + 1 end
  end
  if not crafting_only then
    for unit, entity in pairs(record.power_members or {}) do
      if positions[unit] and not Selection.in_scope(entity, force, record.surface_index) then count = count + 1 end
    end
  end
  return count
end

-- Reattach a built member to any matching vacant slot at its position.
function Cells.on_built(entity)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  if not (cells and next(cells.records) and entity and entity.valid) then return end
  local power = power_types[entity.type]
  if not (power or supported[entity.type]) then return end
  if not (cells.slots and cells.power_units) then Cells.reindex() end
  local surface_index = entity.surface_index or entity.surface.index
  local by_key = cells.slots[surface_index]
  local slot = by_key and by_key[position_key(entity.position)]
  if not slot then return end
  local unit = entity.unit_number
  if not (unit and eligible(entity, surface_index, power and power_types or supported)) then return end
  local affected_units
  for id, old in pairs(slot) do
    local record = cells.records[id]
    local position = record and record.positions[old]
    local old_kind = position and position.power_kind
    local matches = power and old_kind and (old_kind == entity.type
      or (Selection.generators[old_kind] and Selection.generators[entity.type])) or not power and not old_kind
    local group = record and (power and record.power_members or not power and record.members)
    local previous = group and group[old]
    if matches and previous and not eligible(previous, surface_index, power and power_types or supported)
      and old ~= unit and not group[unit] then
      local replacement = spot(entity, power)
      group[old], record.positions[old] = nil, nil
      group[unit], record.positions[unit] = entity, replacement
      record.electric_count = (record.electric_count or 0) + (replacement.electric and 1 or 0) - (position.electric and 1 or 0)
      slot[id] = unit
      affected_units = affected_units or {}
      affected_units[old] = true
      affected_units[unit] = true
    end
  end
  if affected_units then
    cells.revision = (cells.revision or 0) + 1
    local new_units, new_shared = {}, {}
    local sorted_ids = {}
    for id in pairs(cells.records) do sorted_ids[#sorted_ids + 1] = id end
    table.sort(sorted_ids)
    if power then
      for target in pairs(affected_units) do cells.power_units[target] = nil end
    end
    for target in pairs(affected_units) do
      local list, counts = {}, {}
      for _, id in ipairs(sorted_ids) do
        local record = cells.records[id]
        if power then
          if record.power_members and record.power_members[target] then add_unit(cells.power_units, target, id) end
        elseif record.members[target] then
          list[#list + 1] = id
          local scope = record.parent_id or 0
          counts[scope] = (counts[scope] or 0) + 1
        end
      end
      if #list > 0 then
        new_units[target] = list
        local sh = {}
        for _, id in ipairs(list) do
          if counts[cells.records[id].parent_id or 0] > 1 then sh[id] = true end
        end
        if next(sh) then new_shared[target] = sh end
      end
    end
    if not power then Sampler.update_cell_units(affected_units, new_units, new_shared) end
  end
end

-- Space Exploration moves a spaceship by cloning its entities to another surface
-- and destroying the originals. A cell follows its machines only when every
-- member that was live when cloning began arrived on one surface and none of the
-- originals remains. Copies (originals kept) and partial moves leave the cell
-- where it is; members that left become missing slots.
local CLONE_GRACE_TICKS = 600

function Cells.on_cloned(source, destination)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local units = force_data.cell_units
  local unit = source and source.valid and source.unit_number
  local ids = unit and ((units and units[unit]) or (cells and cells.power_units and cells.power_units[unit]))
  if not (ids and destination and destination.valid and destination.unit_number) then return end
  local pending = cells.clones or {}
  local origin = source.position
  cells.clones = pending
  for _, id in ipairs(ids) do
    local record = cells.records[id]
    if record then
      local move = pending[id]
      if not move then
        local live = {}
        for unit, entity in pairs(record.members) do
          if entity.valid then live[unit] = true end
        end
        for unit, entity in pairs(record.power_members or {}) do
          if entity.valid then live[unit] = true end
        end
        move = { first = game.tick, live = live, map = {} }
        pending[id] = move
      end
      move.map[source.unit_number] = destination
      move.origins = move.origins or {}
      move.origins[source.unit_number] = origin
    end
  end
end

local function translated_slot(position, dx, dy)
  return { x = position.x + dx, y = position.y + dy, w = position.w, h = position.h,
    power_kind = position.power_kind, electric = position.electric }
end

local function move_members(record, move, surface, uniform, dx, dy, deleting_source)
  local members, power_members, positions = {}, {}, {}
  local function move_group(original, group, power)
    for unit, entity in pairs(original or {}) do
      local copy = move.map[unit]
      if copy and copy.valid then
        group[copy.unit_number], positions[copy.unit_number] = copy, spot(copy, power)
      elseif uniform and not move.live[unit] and record.positions[unit] then
        group[unit], positions[unit] = entity, translated_slot(record.positions[unit], dx, dy)
      end
    end
  end
  move_group(record.members, members)
  move_group(record.power_members, power_members, true)
  if record.surface_index ~= surface then
    Rail.move(record, surface, move.first, deleting_source)
    record.cross_surface_history = true
  end
  record.members, record.power_members = members, next(power_members) and power_members or nil
  record.positions, record.surface_index = positions, surface
end

---@param deleting_surface integer? Decide now only for cells on this surface.
function Cells.resolve_clones(deleting_surface)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local pending = cells and cells.clones
  if not pending then return end
  local changed = false
  for id, move in pairs(pending) do
    local record = cells.records[id]
    local waiting = deleting_surface and record and record.surface_index ~= deleting_surface
    if record and not record.parent_id and not waiting then
      local remaining, surface, complete = false, nil, true
      for unit in pairs(move.live) do
        local original = member_at(record, unit)
        if original and original.valid and not deleting_surface then remaining = true end
        local copy = move.map[unit]
        if not (copy and copy.valid) then
          complete = false
        else
          surface = surface or copy.surface.index
          local power = record.power_members and record.power_members[unit]
          if not eligible(copy, surface, power and power_types or supported) then complete = false end
        end
      end
      if remaining then
        waiting = game.tick < move.first + CLONE_GRACE_TICKS
      elseif not deleting_surface and game.tick <= move.first then
        waiting = true
      elseif complete and surface then
        local dx, dy, uniform = nil, nil, true
        for unit in pairs(move.live) do
          local copy = move.map[unit]
          local position = copy.position
          local origin = (move.origins and move.origins[unit]) or record.positions[unit]
          if origin then
            local x, y = position.x - origin.x, position.y - origin.y
            if dx and (dx ~= x or dy ~= y) then uniform = false end
            dx, dy = x, y
          else
            uniform = false
          end
        end
        -- Vacant slots have no clone. A common offset locates them on the new
        -- surface. With inconsistent offsets there is no safe replacement slot.
        move_members(record, move, surface, uniform, dx, dy, deleting_surface)
        -- The root's complete move decides the whole tree. Descendants use the
        -- same mapping, never move independently on a partial child clone.
        local function move_children(parent_id)
          for _, child_id in ipairs((cells.children and cells.children[parent_id]) or {}) do
            local child = cells.records[child_id]
            move_members(child, move, surface, uniform, dx, dy, deleting_surface)
            move_children(child_id)
          end
        end
        move_children(id)
        changed = true
      end
    end
    if not waiting then pending[id] = nil end
  end
  if not next(pending) then cells.clones = nil end
  if changed then Cells.reindex() end
end

-- The All view charts the inputs and outputs the player chose for the cell.
local SIDES = { "inputs", "outputs" }
Cells.SIDES = SIDES

local function boundary_flows(members, inputs, rates, fuels)
  local net, produced, consumed = {}, {}, {}
  if not rates then rates, fuels = Capacity.rates(members, nil, inputs, inputs ~= nil) end
  Capacity.flows(rates,
    function(_, key, rate)
      net[key] = (net[key] or 0) - rate
      if rate > 1e-9 then consumed[key] = true end
    end,
    function(_, key, rate)
      net[key] = (net[key] or 0) + rate
      if rate > 1e-9 then produced[key] = (produced[key] or 0) + rate end
    end)
  for key, users in pairs(fuels) do
    for _, rate in pairs(users) do net[key] = (net[key] or 0) - rate end
  end
  return net, produced, rates, fuels, consumed
end

Cells.boundary_flows = boundary_flows

local function net_ports(net)
  local ports = { inputs = {}, outputs = {} }
  for key, amount in pairs(net) do
    if amount < -1e-9 then ports.inputs[key] = true elseif amount > 1e-9 then ports.outputs[key] = true end
  end
  return ports
end

-- Inputs follow the production chain forward. Outputs follow it backward
-- from final products. Recipes making only burner fuel add no level.
local function material_order(net, produced, rates, fuels)
  local materials, feeds = {}, {}
  for key in pairs(produced) do
    if not fuels[key] then materials[key] = true end
  end
  for name, rate in pairs(rates) do
    local recipe = storage.graph.recipes[name]
    for _, product in ipairs(recipe.products) do
      local key = product.key
      if not fuels[key] and rate.normal * product.amount + rate.bonus * product.prod > 1e-9 then
        for _, ingredient in ipairs(recipe.ingredients) do
          local input = ingredient.key
          if input ~= key and ingredient.amount > 0 and not fuels[input] then
            materials[input] = true
            feeds[input] = feeds[input] or {}
            feeds[input][#feeds[input] + 1] = key
          end
        end
      end
    end
  end
  local keys = {}
  for key in pairs(materials) do keys[#keys + 1] = key end
  table.sort(keys)
  -- Each dependency lowers a product by a level. Rank recycling cycles
  -- together and keep a closed cycle below products that have no further use.
  local component, count = Model._tarjan(keys, feeds)
  local members, output_level, input_level = {}, {}, {}
  for _, key in ipairs(keys) do
    local id = component[key]
    members[id] = members[id] or {}
    members[id][#members[id] + 1] = key
  end
  for id = 1, count do
    local depth = #members[id] > 1 and 1 or 0
    for _, key in ipairs(members[id]) do
      for _, product in ipairs(feeds[key] or {}) do
        local next_id = component[product]
        if next_id ~= id then depth = math.max(depth, output_level[next_id] + 1) end
      end
    end
    output_level[id] = depth
  end
  for id = count, 1, -1 do
    local depth = input_level[id] or (#members[id] > 1 and 1 or 0)
    input_level[id] = depth
    for _, key in ipairs(members[id]) do
      for _, product in ipairs(feeds[key] or {}) do
        local next_id = component[product]
        if next_id ~= id then input_level[next_id] = math.max(input_level[next_id] or 0, depth + 1) end
      end
    end
  end
  return {
    inputs = function(a, b)
      if (fuels[a] ~= nil) ~= (fuels[b] ~= nil) then return fuels[a] ~= nil end
      local ra, rb = net[a] or 0, net[b] or 0
      local x = input_level[component[a]] or (ra < -1e-9 and 0 or math.huge)
      local y = input_level[component[b]] or (rb < -1e-9 and 0 or math.huge)
      if x ~= y then return x < y end
      if ra ~= rb then return ra < rb end
      return a < b
    end,
    outputs = function(a, b)
      if (fuels[a] ~= nil) ~= (fuels[b] ~= nil) then return not fuels[a] end
      local x, y = output_level[component[a]] or math.huge, output_level[component[b]] or math.huge
      if x ~= y then return x < y end
      local ra, rb = produced[a] or 0, produced[b] or 0
      if ra ~= rb then return ra > rb end
      return a < b
    end,
  }
end

local function main_product(produced, before, rates)
  local best
  for key in pairs(produced) do
    local kind, name = key:match("^(%a+)/(.+)$")
    local valid = kind == "item" and prototypes.item[name] or kind == "fluid" and prototypes.fluid[name]
    if valid and (not best or before(key, best)) then best = key end
  end
  if not best then return nil end
  if rates and storage.graph and storage.graph.recipes then
    local best_recipe, best_rate
    for name, rate in pairs(rates) do
      local recipe = storage.graph.recipes[name]
      if recipe then
        local out = 0
        for _, product in ipairs(recipe.products) do
          if product.key == best then out = out + rate.normal * product.amount + rate.bonus * product.prod end
        end
        if out > 1e-9 and (not best_recipe or out > best_rate or (out == best_rate and name < best_recipe)) then
          best_recipe, best_rate = name, out
        end
      end
    end
    if best_recipe and prototypes.recipe and prototypes.recipe[best_recipe]
      and best ~= "item/" .. best_recipe and best ~= "fluid/" .. best_recipe then
      return "recipe/" .. best_recipe
    end
  end
  return best:sub(1, 5) == "item/" and best:sub(6) or best
end

local function suggested_item(members, inputs, power_members, rates, fuels)
  local net, produced, rates, fuels = boundary_flows(members, inputs or {}, rates, fuels)
  return main_product(produced, material_order(net, produced, rates, fuels).outputs, rates)
    or PowerFlow.display_item(power_members)
end

local function copy_ports(ports)
  local out = { inputs = {}, outputs = {} }
  for _, side in ipairs(SIDES) do
    for key in pairs(ports and ports[side] or {}) do out[side][key] = true end
  end
  return out
end

-- Default boundary from the recipes and the belts, pipes and chests crossing
-- the drag area. Burner fuel made inside the cell is not an output.
local function add_power_ports(ports, power, produced, consumed, net, fuels)
  local electricity, plasma_keys = PowerFlow.electricity, {}
  if power.electricity_by_grid then
    local exported, imported = PowerFlow.electric_boundary(power)
    if power.inputs[electricity] or power.outputs[electricity] then
      ports.inputs[electricity], ports.outputs[electricity] = imported > 1 or nil, exported > 1 or nil
    end
  end
  for _, flow in pairs(power.plasma or {}) do
    if not plasma_keys[flow.material] then
      ports.inputs[flow.material], ports.outputs[flow.material] = nil, nil
      plasma_keys[flow.material] = true
    end
    if flow.cons > 0 and flow.prod == 0 then ports.inputs[flow.material] = true end
    if flow.prod > 0 and flow.cons == 0 then ports.outputs[flow.material] = true end
  end
  -- Use production topology for power intermediates even if rated stages are
  -- mismatched or the drag crosses part of the heat/steam network.
  for key in pairs(power.inputs) do
    if key ~= electricity and not plasma_keys[key] then
      if power.outputs[key] then
        ports.inputs[key], ports.outputs[key] = nil, nil
      elseif not produced[key] or (net[key] or 0) + power.net[key] < 0 then
        ports.inputs[key], ports.outputs[key] = true, nil
      end
    end
  end
  for key in pairs(power.outputs) do
    if key ~= electricity and not plasma_keys[key] and not (power.inputs[key] or fuels[key]) and not consumed[key] then
      ports.inputs[key], ports.outputs[key] = nil, true
    end
  end
end

local function initial_ports(draft, net, produced, consumed, rates, fuels, power)
  local ports = copy_ports(PortSuggestions.suggest(net, produced, consumed, rates, fuels,
    game.surfaces[draft.surface_index], draft.selection_area))
  for fuel in pairs(fuels) do ports.outputs[fuel] = nil end
  add_power_ports(ports, power, produced, consumed, net, fuels)
  return ports
end

-- Proposed subdivisions get their ports when first opened or applied, so an
-- Shift-drag does not scan the boundary of every proposal at once.
local function power_ports(record, members, power_members)
  local _, internal_only, grids = ElectricityBalance.cell_connections({
    surface_index = record.surface_index, members = members, power_members = power_members,
  }, nil, true)
  return PowerFlow.ports(power_members, record.ports and record.ports.inputs, internal_only, grids)
end

local function ensure_ports(draft, members, power_members)
  if draft.ports then return end
  local net, produced, rates, fuels, consumed = boundary_flows(members, {})
  draft.ports = initial_ports(draft, net, produced, consumed, rates, fuels, power_ports(draft, members, power_members))
end

local function port_prototype(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  return PowerFlow.port(key) or kind == "item" and prototypes.item[name] or kind == "fluid" and prototypes.fluid[name] or nil
end

local function display_prototype(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  if kind == "recipe" then return prototypes.recipe and prototypes.recipe[name] or nil end
  return port_prototype(key)
end

local function remember_name(player, draft)
  local window = player.gui.screen[Cells.NAME]
  local form = window and window.ssk_cell_panel.ssk_cell_form
  if form then draft.name = form.ssk_cell_name_column.ssk_cell_name.text end
end

-- Track steam tanks and tanks deliberately dragged into a thermal plant.
-- Train buffers retain their ownership even when the drag includes generators.
local function filter_power_tanks(draft, power_members, vacant)
  local thermal = false
  for _, entity in pairs(power_members) do
    if entity.type == "generator" then thermal = true; break end
  end
  if not thermal then
    for _, position in pairs(vacant or {}) do
      if position.power_kind == "generator" then thermal = true; break end
    end
  end
  local rail = ForceScope.data().cell_rail
  local buffers = {}
  for _, stop in pairs(draft.stops or {}) do
    for unit in pairs(stop.buffers) do buffers[unit] = true end
  end
  for unit, entity in pairs(power_members) do
    if entity.type == "storage-tank" then
      local station = rail and rail.buffers and rail.buffers[unit]
      local owner = station and rail.stops[station]
      local original = draft.original and draft.original.power_members
      if buffers[unit] or (owner and owner.cell ~= draft.id)
        or not (thermal or (original and original[unit]) or Electricity.contains_steam(entity)) then
        power_members[unit] = nil
      end
    end
  end
end

local function draft_members(draft)
  local members, count = live_members(draft.members, draft.surface_index)
  local power_members = live_members(draft.power_members, draft.surface_index, power_types)
  local vacant = draft_vacancies(draft)
  filter_power_tanks(draft, power_members, vacant)
  local positions = positions_of(members, power_members)
  if draft.id then keep_vacancies(draft, members, power_members, positions) end
  return members, power_members, positions, count > 0 or next(power_members) ~= nil
end

local function power_counts(power_members, vacant)
  local generators, reserves = 0, 0
  local function count(kind)
    if Selection.generators[kind] then generators = generators + 1 end
    if storage_types[kind] then reserves = reserves + 1 end
  end
  for _, entity in pairs(power_members or {}) do
    if entity.valid then count(entity.type) end
  end
  for _, position in pairs(vacant or {}) do count(position.power_kind) end
  return generators, reserves
end

local function resolved_type(draft, vacant)
  local generators, reserves = power_counts(draft.power_members, vacant or draft_vacancies(draft))
  local kind = Cells.power_type { type_override = draft.type_override, generator_count = generators,
    reserve_count = reserves, members = draft.members, power_members = draft.power_members, surface_index = draft.surface_index }
  return kind, generators
end

local function type_preview(draft, vacant)
  local kind, generators = resolved_type(draft, vacant)
  local resolved = Loc(kind == "electricity" and "elec-cell-type-electricity"
    or kind == "storage" and "elec-cell-type-storage" or "elec-cell-type-production")
  return generators > 0 and Loc("elec-cell-type-preview", resolved, generators) or resolved
end

function Cells.on_type(player, element)
  if not ForceScope.can_edit_cells(player) then return end
  local draft = state().drafts[player.index]
  local choice = type_options[element.selected_index]
  if not draft or not choice then return end
  draft.type_override = choice ~= "auto" and choice or nil
  if draft.proposed then draft.touched = true end
  remember_name(player, draft)
  Cells.open(player)
end

-- A saved cell's boundary. Cells saved before boundaries were chosen by hand
-- keep every net flow of their machines.
function Cells.boundary(record, members, rates, fuels, power)
  if record.ports then return record.ports end
  local net, produced, _, fuels, consumed = boundary_flows(members or Cells.members(record), nil, rates, fuels)
  local ports = net_ports(net)
  add_power_ports(ports, power or power_ports(record, members, Cells.power_members(record)), produced, consumed, net, fuels)
  return ports
end

function Cells.members(record)
  return live_members(record.members, record.surface_index)
end

-- The caller checks the Cells revision before resuming a scan. A replacement
-- changes the member table and invalidates its iterator.
function Cells.step_members(record, scan, limit, visit)
  local positions = record.positions or {}
  while limit > 0 do
    local is_power = scan.scanning_power
    local members = is_power and (record.power_members or {}) or record.members
    local unit, entity = next(members, scan.cursor)
    if unit then
      scan.cursor, limit = unit, limit - 1
      if eligible(entity, record.surface_index, is_power and power_types or supported) then
        local live_unit = entity.unit_number
        local found = is_power and scan.power_members or scan.members
        if not found[live_unit] then
          found[live_unit] = entity
          if is_power then
            local priority = Selection.generators[entity.type] and 2 or 1
            local best = scan.power_display_unit
            if not best or priority > scan.power_priority or (priority == scan.power_priority and live_unit < best) then
              scan.power_display_unit, scan.power_priority = live_unit, priority
            end
          end
          if visit then visit(live_unit, entity, is_power) end
        end
      elseif not is_power and positions[unit] then
        scan.missing = scan.missing + 1
      end
    elseif is_power or not record.power_members then
      return limit, true
    else
      scan.scanning_power, scan.cursor, scan.power_members = true, nil, {}
    end
  end
  return limit, false
end

function Cells.power_members(record)
  return (live_members(record.power_members, record.surface_index, power_types))
end

function Cells.has_power_members(record)
  for _, entity in pairs(record.power_members or {}) do
    if eligible(entity, record.surface_index, power_types) then return true end
  end
  return false
end

-- Display items are stored as an item name (older cells and items) or a typed
-- key such as fluid/petroleum-gas or recipe/advanced-oil-processing; this
-- returns the typed key if it still exists.
local function display_key(value)
  if not value then return nil end
  local key = value:find("/", 1, true) and value or "item/" .. value
  return display_prototype(key) and key or nil
end

-- The typed key of the cell's display item or fluid.
function Cells.display_item(record, members, rates, fuels, power_members)
  local value = record.display_item
  power_members = power_members or record.power_members
  if value == nil then value = suggested_item(members, record.ports and record.ports.inputs, power_members, rates, fuels) end
  -- Older power cells may have been saved before the automatic icon existed.
  if value == false then value = PowerFlow.display_item(power_members) end
  local key = display_key(value)
  local virtual = key and PowerFlow.port(key)
  return virtual and virtual.sprite or key
end

function Cells.close(player)
  local force_data = ForceScope.data()
  local picker = player.gui.screen.ssk_material_picker
  if picker and (picker.tags.target or ""):sub(1, 4) == "cell" then Picker.close(player) end
  local window = player.gui.screen[Cells.NAME]
  if window then
    -- The window reopens where the player left it while they edit.
    local cells = force_data.production_cells
    if cells then
      cells.places = cells.places or {}
      cells.places[player.index] = { x = window.location.x, y = window.location.y }
    end
    window.destroy()
  end
end

local function clear_confirmation(player)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  if cells and cells.deletions then cells.deletions[player.index] = nil end
  local confirmation = player.gui.screen[Cells.DELETE_NAME]
  if confirmation then confirmation.destroy() end
end

local function holding_tool(player)
  local cursor = player and player.cursor_stack
  return cursor and cursor.valid_for_read and (cursor.name == Selection.tool
    or cursor.name == Selection.stop_tool or cursor.name == Selection.buffer_tool) or false
end

local function sync_cursor_outlines(player)
  local force_data = ForceScope.data()
  if not player then return end
  local cells = force_data.production_cells
  if ForceScope.can_edit_cells(player) and holding_tool(player) and cells and next(cells.records) then
    local draft = cells.drafts and cells.drafts[player.index]
    Outlines.show_surface(player, cells.records, player.surface.index, draft and draft.id)
  else
    Outlines.clear(player.index, "cursor")
  end
end

function Cells.cancel(player)
  local force_data = ForceScope.data()
  clear_confirmation(player)
  if force_data.production_cells then state().drafts[player.index] = nil end
  Outlines.clear(player.index, "draft")
  Outlines.clear(player.index, "cursor")
  local cursor = player.cursor_stack
  if holding_tool(player) then cursor.clear() end
  Cells.close(player)
end

local function action(parent, name, sprite, tooltip, style, id)
  return parent.add { type = "sprite-button", sprite = sprite, style = style or "tool_button",
    tooltip = tooltip, tags = { ssk_cell = name, cell_id = id } }
end

local function rail_editor(panel, draft)
  local title = panel.add { type = "frame", style = "subheader_frame" }
  title.style.horizontally_stretchable = true
  title.add { type = "label", style = "subheader_caption_label", caption = Loc("rail-stops") }
  title.add { type = "empty-widget" }.style.horizontally_stretchable = true
  action(title, "pick_stops", "utility/cross_select", Loc("rail-pick-stops"))
  if not next(draft.stops or {}) then return end
  local scroll = panel.add { type = "scroll-pane", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
  scroll.style.maximal_height, scroll.style.horizontally_stretchable = 155, true
  local units = {}
  for unit in pairs(draft.stops) do units[#units + 1] = unit end
  table.sort(units)
  for _, unit in ipairs(units) do
    local stop = draft.stops[unit]
    local row = scroll.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "center"
    local live = Rail.live_stop(stop, draft.surface_index)
    local caption = live and Rail.name(stop) or Loc("rail-missing-stop", Rail.name(stop))
    local name = row.add { type = "label", caption = caption, tooltip = caption }
    name.style.width, name.style.single_line = 138, true
    local index = stop.role == "both" and 3 or stop.role == "export" and 2 or 1
    row.add { type = "drop-down", items = { Loc("rail-import"), Loc("rail-export"), Loc("rail-both") },
      selected_index = index, tags = { ssk_rail_role = unit } }.style.width = 96
    local count, missing = 0, 0
    for _, entity in pairs(stop.buffers) do
      if entity.valid and entity.surface.index == draft.surface_index and entity.force == ForceScope.force() then count = count + 1
      else missing = missing + 1 end
    end
    action(row, "pick_buffers", "utility/cross_select", Loc("rail-pick-buffers"), nil, unit).enabled = live ~= nil
    local stock = row.add { type = "label", caption = count + missing > 0 and tostring(count) or "",
      tooltip = Loc("rail-buffer-count", count) }
    stock.style.width = 52
    if missing > 0 then
      row.add { type = "sprite", sprite = "utility/warning_icon", tooltip = Loc("rail-missing-buffers", missing) }
    end
    if count + missing > 0 then action(row, "clear_buffers", "utility/reset", Loc("rail-clear-buffers"), nil, unit) end
    action(row, "unlink_stop", "utility/trash", Loc("rail-unlink-stop"), "tool_button_red", unit)
  end
end

function Cells.on_rail_role(player, element)
  local draft = state().drafts[player.index]
  local stop = draft and draft.stops and draft.stops[element.tags.ssk_rail_role]
  local role = Rail.roles[element.selected_index]
  if ForceScope.can_edit_cells(player) and stop and role then
    stop.role = role
    if draft.proposed then draft.touched = true end
  end
end

local function power_equipment_summary(panel, draft, power_members, vacant)
  if not next(power_members) and resolved_type(draft, vacant) ~= "electricity" then return end
  local group = panel.add { type = "flow", name = "ssk_cell_power_equipment", direction = "vertical" }
  group.style.horizontally_stretchable, group.style.vertical_spacing = true, 0
  local title = group.add { type = "frame", style = "subheader_frame" }
  title.style.horizontally_stretchable = true
  title.add { type = "label", caption = Loc("elec-editor-equipment"), style = "subheader_caption_label" }
  local list = group.add { type = "flow", direction = "vertical" }
  list.style.padding = 8
  list.style.vertical_spacing = 2
  local totals = Electricity.summary(draft)
  local thermal, storage_counts = {}, {}
  for _, entity in pairs(power_members) do
    local kind = entity.type
    local counts = kind == "accumulator" or kind == "storage-tank" or kind == "heat-pipe" or kind == "heat-interface"
    local group_counts = counts and storage_counts or thermal
    if kind == "boiler" and entity.prototype and entity.prototype.heat_energy_source_prototype then kind = "exchanger" end
    if not Selection.generators[kind] then group_counts[kind] = (group_counts[kind] or 0) + 1 end
  end
  local function line(caption)
    local label = list.add { type = "label", caption = caption }
    label.style.single_line, label.style.maximal_width = false, 348
  end
  local function equipment(...)
    local parts = {}
    for i = 1, select("#", ...) do
      local part = select(i, ...)
      if part then parts[#parts + 1] = part end
    end
    if #parts > 0 then line(Loc.join_list(parts, " · ")) end
  end
  line(Loc("elec-editor-generators", totals.generator_count, Electricity.watts(totals.capacity_w)))
  equipment(
    thermal.reactor and Loc("elec-editor-reactors", thermal.reactor),
    thermal.exchanger and Loc("elec-editor-exchangers", thermal.exchanger),
    thermal.boiler and Loc("elec-editor-boilers", thermal.boiler),
    thermal["fusion-reactor"] and Loc("elec-editor-fusion-reactors", thermal["fusion-reactor"]))
  equipment(
    storage_counts.accumulator and Loc("elec-editor-accumulators", storage_counts.accumulator),
    storage_counts["storage-tank"] and Loc("elec-editor-tanks", storage_counts["storage-tank"]),
    storage_counts["heat-pipe"] and Loc("elec-editor-heat-pipes", storage_counts["heat-pipe"]),
    storage_counts["heat-interface"] and Loc("elec-editor-heat-interfaces", storage_counts["heat-interface"]))
  local consumers = Electricity.consumer_draw(draft).consumer_count
  if consumers > 0 then line(Loc("elec-editor-consumers", consumers)) end
end

function Cells.open(player, focus_side, focus_key)
  Cells.close(player)
  if not ForceScope.can_edit_cells(player) then return end
  local cells = state()
  local draft = cells.drafts[player.index]
  local vacant = draft and draft_vacancies(draft)
  -- The machines being selected stay outlined until the draft is saved or cancelled.
  if draft then Outlines.show_draft(player, draft, cells.next_id, vacant) else Outlines.clear(player.index, "draft") end
  local frame = player.gui.screen.add { type = "frame", name = Cells.NAME, direction = "vertical" }
  local title = frame.add { type = "flow", style = "frame_header_flow" }
  title.drag_target = frame
  title.add { type = "label", style = "frame_title", caption = Loc("cells-title"), ignored_by_interaction = true }
  local spacer = title.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  spacer.style.horizontally_stretchable = true
  spacer.style.height = 24
  action(title, "close", "utility/close", Loc("help-close"), "frame_action_button")

  local panel = frame.add { type = "frame", name = "ssk_cell_panel", direction = "vertical", style = "inside_shallow_frame" }
  panel.style.minimal_width = 368
  panel.style.horizontally_stretchable = true
  local bar = panel.add { type = "frame", style = "subheader_frame" }
  bar.style.horizontally_stretchable = true
  if draft then
    local members, count = live_members(draft.members, draft.surface_index)
    local power_members, power_count = live_members(draft.power_members, draft.surface_index, power_types)
    local total = count + power_count
    bar.add { type = "label", style = "subheader_caption_label",
      caption = power_count > 0 and Loc("elec-cell-member-count", total) or Loc("cells-machine-count", count) }
    local missing = count_keys(vacant)
    if missing > 0 then
      bar.add { type = "label", name = "ssk_cell_missing", style = "subheader_caption_label",
        caption = Loc("cells-missing-count", missing), tooltip = Loc("cells-missing-tip") }
    end
    local right = bar.add { type = "empty-widget" }
    right.style.horizontally_stretchable = true
    action(bar, "add", "utility/add", Loc("elec-cell-add-members"))
    action(bar, "remove", "utility/close", Loc("elec-cell-remove-members"), "tool_button_red").enabled = total > 0
    action(bar, "select", "utility/cross_select", Loc("elec-cell-reselect-members"))
    if missing > 0 then action(bar, "forget", "utility/trash", Loc("cells-forget-missing"), "tool_button_red") end
    do
      local session = draft.session
      local group = panel.add { type = "flow", name = "ssk_cell_drafts", direction = "vertical" }
      group.style.padding = 8
      group.style.horizontally_stretchable = true
      group.add { type = "label", caption = Loc("cells-draft-bounds", session and session.active > 0
        and ((session.staged[draft.parent_draft] or session.root).name) or Loc("cells-whole")) }
      if session and session.split_mode then
        local row = group.add { type = "flow", name = "split", direction = "horizontal" }
        row.style.vertical_align = "center"
        row.add { type = "label", caption = Loc("cells-split-by") }
        local edited = split_edited(session)
        local mode_index = 1
        for i, mode in ipairs(Split.modes) do if mode == session.split_mode then mode_index = i end end
        local modes = row.add { type = "drop-down", name = "mode", selected_index = mode_index,
          items = { Loc("cells-split-flow"), Loc("cells-split-layout"), Loc("cells-split-product") },
          tooltip = edited and Loc("cells-split-locked") or Loc("cells-split-tip"),
          tags = { ssk_cell_split_mode = true } }
        modes.enabled = not edited
        row.add { type = "label", name = "result", style = #session.staged > 0 and "label" or "grey_label",
          caption = #session.staged > 0 and Loc("cells-split-count", #session.staged) or Loc("cells-split-none") }
      end
      if session then
        local nav = group.add { type = "scroll-pane", name = "nav", style = "naked_scroll_pane",
          horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
        nav.style.horizontally_stretchable = true
        nav.style.maximal_height = 220
        nav = nav.add { type = "flow", name = "list", direction = "vertical" }
        nav.style.horizontally_stretchable = true
        local root_button = nav.add { type = "button", name = "ssk_cell_draft_0", style = "tool_button", caption = session.root.name ~= "" and Loc("cells-whole-named", session.root.name) or Loc("cells-whole"), tags = { ssk_cell = "draft_switch", draft_index = 0 } }
        root_button.toggled = session.active == 0
        for i, child in ipairs(session.staged) do
          local button = nav.add { type = "button", name = "ssk_cell_draft_" .. i, style = "tool_button", caption = child.name ~= "" and child.name or Loc("cells-subdivision"), tags = { ssk_cell = "draft_switch", draft_index = i } }
          button.toggled = session.active == i
          -- Nested subdivisions are indented under the one that contains them.
          local depth, parent = 0, child.parent_draft or 0
          while parent > 0 and parent < i and depth < 8 do
            depth = depth + 1
            parent = session.staged[parent].parent_draft or 0
          end
          button.style.left_margin = 16 * depth
        end
      end
      local actions = group.add { type = "flow", name = "actions", direction = "horizontal" }
      local add = actions.add { type = "sprite-button", style = "tool_button", sprite = "utility/add",
        tooltip = Loc("cells-add-subdivision"), tags = { ssk_cell = "draft_add" } }
      add.enabled = total > 0
      if session and session.active > 0 then
        actions.add { type = "sprite-button", name = "discard", style = "tool_button_red", sprite = "utility/trash",
          tooltip = Loc("cells-discard-subdivision"), tags = { ssk_cell = "draft_discard" } }
      end
    end
    local form = panel.add { type = "flow", name = "ssk_cell_form", direction = "horizontal" }
    form.style.padding = 8
    form.style.horizontal_spacing = 8
    form.style.horizontally_stretchable = true
    local name_column = form.add { type = "flow", name = "ssk_cell_name_column", direction = "vertical" }
    name_column.style.horizontally_stretchable = true
    name_column.add { type = "label", caption = Loc("cells-name") }
    local field = name_column.add { type = "textfield", name = "ssk_cell_name", text = draft.name }
    field.style.horizontally_stretchable = true
    field.style.maximal_width = 0
    field.focus()
    name_column.add { type = "label", caption = Loc("elec-cell-type") }.style.top_margin = 4
    local type_field = name_column.add { type = "drop-down", name = "ssk_cell_type", tags = { ssk_cell_type = true },
      items = { Loc("elec-cell-type-auto"), Loc("elec-cell-type-production"), Loc("elec-cell-type-electricity") },
      selected_index = draft.type_override == "electricity" and 3 or draft.type_override == "production" and 2 or 1 }
    type_field.style.horizontally_stretchable = true
    local preview = name_column.add { type = "label", name = "ssk_cell_type_preview", style = "grey_label",
      caption = type_preview(draft, vacant) }
    preview.style.single_line = false
    preview.style.maximal_width = 260

    local net, produced, rates, fuels, consumed = boundary_flows(members, draft.ports and draft.ports.inputs or {})
    local power = power_ports(draft, members, power_members)
    local candidates = net_ports(net)
    local order = material_order(net, produced, rates, fuels)
    if not draft.ports then draft.ports = initial_ports(draft, net, produced, consumed, rates, fuels, power) end
    for key in pairs(power.inputs) do candidates.inputs[key] = true end
    for key in pairs(power.fuels) do candidates.inputs[key] = true end
    for key in pairs(power.outputs) do candidates.outputs[key] = true end
    -- Offer internal ingredients and products as excluded choices as well.
    for key in pairs(consumed) do candidates.inputs[key] = true end
    for key in pairs(produced) do candidates.outputs[key] = true end
    -- A linked stop remains a source of optional named ports after Save/Edit.
    if next(draft.stops or {}) then
      local rail_net = RailSuggestions.net(members)
      for _, stop in pairs(draft.stops) do
        local suggested = RailSuggestions.ports(Rail.name(stop), stop.role, rail_net)
        for _, side in ipairs(SIDES) do
          for key in pairs(suggested[side]) do candidates[side][key] = true end
        end
      end
    end

    -- Any item or fluid can represent the cell. Until the player picks one, it
    -- follows the cell's main product.
    if not (draft.display_chosen and display_key(draft.display_item)) then
      draft.display_item = main_product(produced, order.outputs, rates) or PowerFlow.display_item(power_members)
      draft.display_chosen = nil
    end
    local item_column = form.add { type = "flow", name = "ssk_cell_item_column", direction = "vertical" }
    item_column.add { type = "label", caption = Loc("cells-display-item") }
    Picker.button(item_column, display_key(draft.display_item), "cell", "ssk_cell_display_item")

    power_equipment_summary(panel, draft, power_members, vacant)

    local ports = panel.add { type = "flow", name = "ssk_cell_ports", direction = "vertical" }
    ports.style.padding = 8
    ports.style.vertical_spacing = 8
    ports.style.horizontally_stretchable = true
    for _, side in ipairs(SIDES) do
      local selected = draft.ports[side]
      local opposite = draft.ports[side == "inputs" and "outputs" or "inputs"]
      local section = ports.add { type = "flow", name = side, direction = "vertical" }
      section.style.vertical_spacing = 4
      section.style.horizontally_stretchable = true
      section.add { type = "label", style = "caption_label", tooltip = Loc("cells-ports-tip"),
        caption = side == "inputs" and Loc("cells-inputs") or Loc("cells-outputs") }
      local options, listed = candidates[side], {}
      for key in pairs(selected) do options[key] = true end
      for key in pairs(draft.off_ports and draft.off_ports[side] or {}) do options[key] = true end
      for key in pairs(options) do
        if not opposite[key] and port_prototype(key) then listed[#listed + 1] = key end
      end
      table.sort(listed, order[side])
      local slots = section.add { type = "frame", name = "slots", style = "slot_button_deep_frame" }
      local scroll = slots.add { type = "scroll-pane", name = "scroll", style = "naked_scroll_pane",
        horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
      scroll.style.minimal_width, scroll.style.minimal_height, scroll.style.maximal_height = 320, 40, 120
      local grid = scroll.add { type = "table", name = "materials", style = "filter_slot_table", column_count = 8 }
      for _, key in ipairs(listed) do
        local included = selected[key] == true
        local hint = included and Loc("cells-port-deselect") or Loc("cells-port-select")
        local prototype = port_prototype(key)
        local virtual = PowerFlow.port(key)
        local button = grid.add { type = "sprite-button", style = "slot_button", sprite = virtual and virtual.sprite or key,
          tooltip = { "", prototype.localised_name, "\n", hint },
          tags = { ssk_cell = "port", side = side, key = key } }
        button.toggled = included
        button.style.draw_grayscale_picture = not included
        if side == focus_side and key == focus_key then scroll.scroll_to_element(button) end
      end
      grid.add { type = "sprite-button", name = "add_material", style = "slot_button", sprite = "utility/add_white",
        tooltip = side == "inputs" and Loc("cells-ports-add-inputs") or Loc("cells-ports-add-outputs"),
        tags = { ssk_cell = "port_add", side = side } }
    end

    rail_editor(panel, draft)
    local footer = frame.add { type = "flow", style = "dialog_buttons_horizontal_flow" }
    footer.add { type = "button", style = "back_button", caption = Loc("cells-cancel"), tags = { ssk_cell = "list" } }
    local gap = footer.add { type = "empty-widget", style = "draggable_space" }
    gap.style.horizontally_stretchable = true
    footer.add { type = "button", style = "confirm_button", caption = Loc(draft.session and "cells-apply" or "cells-save"), tags = { ssk_cell = "save" } }
  else
    bar.add { type = "label", style = "subheader_caption_label", caption = Loc("cells-saved") }
    local gap = bar.add { type = "empty-widget" }
    gap.style.horizontally_stretchable = true
    -- Like the Production Flow window, the list shows one surface: where the
    -- player is, or another surface that has cells.
    local counts, listed = {}, {}
    for _, record in pairs(cells.records) do
      counts[record.surface_index] = (counts[record.surface_index] or 0) + 1
    end
    for index in pairs(counts) do
      if game.surfaces[index] then listed[#listed + 1] = index end
    end
    table.sort(listed)
    local chosen = cells.list_surfaces and cells.list_surfaces[player.index]
    if chosen and not counts[chosen] then chosen = nil end
    local items, selected = { Loc("ui-where-i-am", Su.rich(player.surface)) }, 1
    for i, index in ipairs(listed) do
      items[i + 1] = Loc.join(Su.rich(game.surfaces[index]), " (", tostring(counts[index]), ")")
      if index == chosen then selected = i + 1 end
    end
    local surfaces = bar.add { type = "drop-down", name = "ssk_cell_list_surface", items = items,
      selected_index = selected, tooltip = Loc("cells-list-surface-tip"),
      tags = { ssk_cell_list_surface = true, surfaces = listed } }
    surfaces.style.width = 180
    action(bar, "select", "utility/add", Loc.join(Loc("elec-cell-tool-description"), "\n", Loc("cells-tips-link")))
    local rows = panel.add { type = "scroll-pane", style = "naked_scroll_pane", direction = "vertical", horizontal_scroll_policy = "never" }
    rows.style.maximal_height = 350
    rows.style.padding = 8
    rows.style.horizontally_stretchable = true
    local shown_surface = chosen and game.surfaces[chosen] or player.surface
    local ids = {}
    for id, record in pairs(cells.records) do
      if record.surface_index == shown_surface.index then ids[#ids + 1] = id end
    end
    table.sort(ids)
    if #ids == 0 then
      local empty = rows.add { type = "label", style = "grey_label",
        caption = next(cells.records) and Loc("cells-empty-surface", Su.rich(shown_surface)) or Loc("cells-empty") }
      empty.style.single_line = false
      empty.style.maximal_width = 340
    end
    local shown, grid_cache = {}, {}
    local function show_row(id, depth)
      if shown[id] then return end
      shown[id] = true
      local record = cells.records[id]
      local _, count = live_members(record.members, record.surface_index)
      local _, power_count = live_members(record.power_members, record.surface_index, power_types)
      local missing = Cells.missing(record)
      local surface = game.surfaces[record.surface_index]
      local row = rows.add { type = "flow" }
      -- Same surface label as the Production Flow header's surface picker.
      local where = Su.rich(surface)
      local name = Cells.power_type(record, grid_cache) == "electricity" and Cells.POWER_BADGE .. record.name or record.name
      local caption
      if power_count > 0 or next(record.power_members or {}) then
        caption = missing > 0 and Loc("elec-cell-row-missing", name, where, count + power_count, missing)
          or Loc("elec-cell-row", name, where, count + power_count)
      else
        caption = missing > 0 and Loc("cells-row-missing", name, where, count, missing) or Loc("cells-row", name, where, count)
      end
      local label = row.add { type = "label", caption = caption }
      label.style.single_line = false
      local indent = math.min(depth, 5) * 14
      row.style.left_padding = indent
      label.style.maximal_width = 290 - indent
      row.style.horizontally_stretchable = true
      row.style.vertical_align = "center"
      local space = row.add { type = "empty-widget" }
      space.style.horizontally_stretchable = true
      action(row, "show", "ssk-icon", Loc("cells-show"), nil, id)
      action(row, "edit", "utility/rename_icon", Loc("cells-edit"), nil, id)
      row.add { type = "sprite-button", style = "tool_button_red", sprite = "utility/trash",
        tooltip = Loc("cells-delete"), tags = { ssk_cell_delete_request = id } }
      for _, child in ipairs((cells.children and cells.children[id]) or {}) do show_row(child, depth + 1) end
    end
    for _, id in ipairs(ids) do
      if not cells.records[id].parent_id then show_row(id, 0) end
    end
    for _, id in ipairs(ids) do show_row(id, 0) end
  end
  -- The editor and the saved-cells list dock at the left edge, below the top-left
  -- buttons, so the cells stay in view. A window the player moved stays there.
  local scale, screen = player.display_scale, player.display_resolution
  local at = cells.places and cells.places[player.index]
  if at and at.x >= 0 and at.y >= 0 and at.x < screen.width - 64 * scale and at.y < screen.height - 64 * scale then
    frame.location = at
  else
    frame.location = { x = math.floor(8 * scale), y = math.floor(64 * scale) }
  end
  player.opened = frame
end

-- A click anywhere outside the saved-cells list closes it; the editor (a draft)
-- stays open until it is saved or cancelled.
function Cells.on_click_anywhere(e)
  local force_data = ForceScope.data()
  local player = game.get_player(e.player_index)
  local window = player and player.gui.screen[Cells.NAME]
  if not window then return end
  local cells = force_data.production_cells
  if cells and cells.drafts[player.index] then return end
  local element = e.element
  while element do
    if element == window then return end
    element = element.parent
  end
  Cells.close(player)
end

-- Build the complete tree in memory first. No ids or saved records are changed
-- until all names, memberships, surfaces and stop ownership pass validation.
function Cells.apply_composite(player, root)
  local cells = state()
  if root.id and (cells.records[root.id] ~= root.original or root.surface_index ~= root.original.surface_index) then
    player.print(Loc("cells-changed")); return false
  end
  if root.parent_id and cells.records[root.parent_id] ~= root.parent_original then
    player.print(Loc("cells-parent-changed")); return false
  end
  local entries = { root }
  for _, child in ipairs(root.staged or {}) do entries[#entries + 1] = child end
  local records, stop_units, buffer_units = {}, {}, {}
  for index, draft in ipairs(entries) do
    local name = (draft.name or ""):match("^%s*(.-)%s*$")
    if name == "" or #name > 120 then player.print(Loc("cells-name-required")); return false end
    local members, power_members, positions, populated = draft_members(draft)
    if not populated then player.print(Loc("elec-cell-no-members")); return false end
    local parent_index = index > 1 and draft.parent_draft
    if index > 1 and (type(parent_index) ~= "number" or parent_index < 0 or parent_index >= index - 1 or parent_index % 1 ~= 0) then
      player.print(Loc("cells-parent-changed")); return false
    end
    local parent = index > 1 and records[parent_index + 1] or nil
    if parent then
      if parent.surface_index ~= draft.surface_index then player.print(Loc("cells-wrong-surface")); return false end
      if not includes_members(parent, { members = members, power_members = power_members }) then
        player.print(Loc("cells-outside-parent")); return false
      end
    end
    if Rail.conflict(index == 1 and root.id or nil, draft.stops) then player.print(Loc("rail-selection-conflict")); return false end
    for unit, stop in pairs(draft.stops or {}) do
      if stop_units[unit] then player.print(Loc("rail-selection-conflict")); return false end
      stop_units[unit] = true
      for buffer in pairs(stop.buffers) do
        if buffer_units[buffer] then player.print(Loc("rail-selection-conflict")); return false end
        buffer_units[buffer] = true
      end
    end
    ensure_ports(draft, members, power_members)
    local locked = { inputs = {}, outputs = {} }
    for _, side in ipairs(SIDES) do
      for port in pairs(draft.ports[side]) do
        if port_prototype(port) then locked[side][port] = true end
      end
    end
    local display = draft.display_chosen and display_key(draft.display_item) and draft.display_item
      or suggested_item(members, locked.inputs, power_members)
    if index == 1 and root.id then
      local valid, reason = Cells.valid_hierarchy(cells.records, {
        id = root.id, parent_id = root.parent_id, surface_index = root.surface_index,
        members = members, power_members = power_members })
      if not valid then
        if reason == "cells-outside-parent" then player.print(Loc("cells-outside-parent"))
        elseif reason == "cells-child-members" then player.print(Loc("cells-child-members"))
        else player.print(Loc("cells-parent-changed")) end
        return false
      end
    end
    local id = index == 1 and root.id or cells.next_id + index - (root.id and 2 or 1)
    records[index] = { id = id, parent_id = parent and parent.id or (index == 1 and root.parent_id or nil), name = name,
      surface_index = draft.surface_index, members = members, positions = positions, since = index == 1 and root.original and root.original.since or game.tick,
      cross_surface_history = index == 1 and root.original and root.original.cross_surface_history or nil,
      power_members = next(power_members) and power_members or nil, type_override = draft.type_override,
      display_item = display or false, display_auto = next(power_members) and not draft.display_chosen or nil,
      ports = locked, stops = draft.stops }
  end
  for _, record in ipairs(records) do cells.records[record.id] = record end
  cells.next_id = cells.next_id + #records - (root.id and 1 or 0)
  cells.drafts[player.index] = nil
  Cells.reindex()
  Cells.open(player)
  return true
end

function Cells.prompt_delete(player, id, from_tab, close_origin)
  if not ForceScope.can_edit_cells(player) then return end
  local cells = state()
  local record = cells.records[id]
  if not record then return end
  close_origin(player)
  clear_confirmation(player)
  cells.deletions = cells.deletions or {}
  cells.deletions[player.index] = { id = id, record = record, from_tab = from_tab }

  local window = player.gui.screen.add { type = "frame", name = Cells.DELETE_NAME, direction = "vertical" }
  local title = window.add { type = "flow", style = "frame_header_flow" }
  title.drag_target = window
  title.add { type = "label", style = "frame_title", caption = Loc("cells-delete") }
  local drag = title.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = Loc("cells-cancel"), tags = { ssk_cell_delete_answer = "cancel" } }

  local panel = window.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  local text = panel.add { type = "label", caption = Loc("cells-delete-question", record.name) }
  text.style.single_line = false
  text.style.maximal_width = 360
  panel.add { type = "label", style = "grey_label", caption = Loc("cells-delete-machines-stay") }

  local footer = window.add { type = "flow", style = "dialog_buttons_horizontal_flow" }
  footer.add { type = "button", style = "back_button", caption = Loc("cells-cancel"),
    tags = { ssk_cell_delete_answer = "cancel" } }
  local gap = footer.add { type = "empty-widget", style = "draggable_space" }
  gap.style.horizontally_stretchable = true
  footer.add { type = "button", style = "red_confirm_button", caption = Loc("cells-delete-button"),
    tags = { ssk_cell_delete_answer = "delete" } }
  window.auto_center = true
  player.opened = window
end

function Cells.finish_delete(player, confirm)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local pending = cells and cells.deletions and cells.deletions[player.index]
  if not pending then return end
  clear_confirmation(player)
  if confirm and ForceScope.can_edit_cells(player) then
    if cells.records[pending.id] == pending.record then
      if cells.children and cells.children[pending.id] and #cells.children[pending.id] > 0 then
        player.print(Loc("cells-has-children")); return pending
      end
      cells.records[pending.id] = nil
      Cells.prune_transport_adjustments()
      Cells.reindex()
      Sampler.purge_cell(pending.id)
    else
      player.print(Loc("cells-changed"))
    end
  end
  return pending
end

function Cells.on_click(player, element)
  local tag = element.tags.ssk_cell
  if not tag then return false end
  if not ForceScope.can_edit_cells(player) then Cells.cancel(player); return true end
  local cells = state()
  local draft = cells.drafts[player.index]
  if draft and draft.proposed and edit_tags[tag] then draft.touched = true end
  if tag == "close" then
    Cells.cancel(player)
  elseif tag == "list" then
    Cells.cancel(player)
    Cells.open(player)
  elseif tag == "edit" then
    local record = cells.records[element.tags.cell_id]
    if record then
      cells.drafts[player.index] = { id = record.id, name = record.name,
        surface_index = record.surface_index, members = record.members, original = record,
        power_members = record.power_members, type_override = record.type_override,
        parent_id = record.parent_id, parent_original = record.parent_id and cells.records[record.parent_id],
        display_item = record.display_item, display_chosen = record.display_item and not record.display_auto or nil,
        ports = copy_ports(Cells.boundary(record)), stops = Rail.copy(record.stops), suggested_stops = {} }
      for unit in pairs(record.stops or {}) do cells.drafts[player.index].suggested_stops[unit] = true end
      Cells.open(player)
    end
  elseif tag == "draft_switch" and draft and draft.session then
    remember_name(player, draft)
    local session, index = draft.session, element.tags.draft_index
    local target = index == 0 and session.root or session.staged[index]
    if target then session.active = index; cells.drafts[player.index] = target; Cells.open(player) end
  elseif tag == "draft_discard" and draft and draft.session and draft.session.active > 0 then
    -- Nested subdivisions of the discarded draft move up to its parent, which
    -- already contains their machines.
    local session = draft.session
    local index = session.active
    local parent = draft.parent_draft or 0
    table.remove(session.staged, index)
    for _, child in ipairs(session.staged) do
      if child.parent_draft == index then child.parent_draft = parent
      elseif child.parent_draft > index then child.parent_draft = child.parent_draft - 1 end
    end
    session.active = parent
    cells.drafts[player.index] = parent == 0 and session.root or session.staged[parent]
    Cells.open(player)
  elseif tag == "draft_add" and draft then
    remember_name(player, draft)
    local session = draft.session
    if not session then
      session = { root = draft, staged = {}, active = 0 }
      draft.session, draft.staged = session, session.staged
    end
    local child = { name = "", surface_index = draft.surface_index, members = {},
      parent_draft = session.active, session = session }
    session.staged[#session.staged + 1] = child
    session.active = #session.staged
    cells.drafts[player.index] = child
    Cells.on_click(player, { tags = { ssk_cell = "select" } })
  elseif tag == "forget" and draft then
    remember_name(player, draft)
    draft.members = live_members(draft.members, draft.surface_index)
    draft.power_members = live_members(draft.power_members, draft.surface_index, power_types)
    filter_power_tanks(draft, draft.power_members)
    draft.vacant = nil
    Cells.open(player)
  elseif (tag == "port" or tag == "port_suggestion" or tag == "port_add") and draft then
    local side = element.tags.side
    if side ~= "inputs" and side ~= "outputs" then return true end
    draft.ports = draft.ports or copy_ports()
    if tag == "port_add" then
      Picker.open(player, "cell-" .. side)
      return true
    end
    local key = element.tags.key
    if not key then return true end
    if tag == "port" and draft.ports[side][key] then
      remember_name(player, draft)
      draft.ports[side][key] = nil
      draft.off_ports = draft.off_ports or copy_ports()
      draft.off_ports[side][key] = true
      draft.port_overrides = draft.port_overrides or {}
      draft.port_overrides[key] = true
      Cells.open(player, side, key)
    else
      Cells.pick_port(player, side, key)
    end
  elseif draft and (tag == "unlink_stop" or tag == "clear_buffers") then
    local unit = element.tags.cell_id
    local stop = draft.stops and draft.stops[unit]
    if stop then
      remember_name(player, draft)
      if tag == "unlink_stop" then draft.stops[unit] = nil else stop.buffers = {} end
      Cells.open(player)
    end
  elseif selection_modes[tag] or (draft and (tag == "pick_stops" or tag == "pick_buffers")) then
    if draft and draft.surface_index ~= player.surface.index then
      player.print(Loc("cells-wrong-surface"))
      return true
    end
    local cursor = player.cursor_stack
    if not cursor then return true end
    local buffer_stop = element.tags.cell_id
    if draft then remember_name(player, draft) end
    if cursor.valid_for_read and not player.clear_cursor() then return true end
    Cells.close(player)
    local tool = tag == "pick_stops" and Selection.stop_tool or tag == "pick_buffers" and Selection.buffer_tool or Selection.tool
    if not cursor.set_stack { name = tool } then
      Cells.open(player)
      return true
    end
    if draft then draft.selection_mode, draft.buffer_stop = tag, buffer_stop end
    sync_cursor_outlines(player)
  elseif tag == "save" and draft then
    local window = player.gui.screen[Cells.NAME]
    if not window then return true end
    local form = window.ssk_cell_panel.ssk_cell_form
    local name = form.ssk_cell_name_column.ssk_cell_name.text:match("^%s*(.-)%s*$")
    if name == "" or #name > 120 then player.print(Loc("cells-name-required")); return true end
    draft.name = name
    if draft.session then
      Cells.apply_composite(player, draft.session.root)
      return true
    end
    if draft.id and (cells.records[draft.id] ~= draft.original or draft.surface_index ~= draft.original.surface_index) then
      player.print(Loc("cells-changed"))
      cells.drafts[player.index] = nil
      Cells.open(player)
      return true
    end
    local members, power_members, positions, populated = draft_members(draft)
    if not populated then player.print(Loc("elec-cell-no-members")); return true end
    if Rail.conflict(draft.id, draft.stops) then player.print(Loc("rail-selection-conflict")); return true end
    local id = draft.id or cells.next_id
    ensure_ports(draft, members, power_members)
    local display_item = draft.display_item
    if not (draft.display_chosen and display_key(display_item)) then
      display_item = suggested_item(members, draft.ports and draft.ports.inputs, power_members)
    end
    local parent = draft.parent_id and cells.records[draft.parent_id]
    if draft.parent_id and (not parent or (draft.parent_original and parent ~= draft.parent_original)) then
      player.print(Loc("cells-parent-changed")); return true
    end
    local valid, reason = Cells.valid_hierarchy(cells.records,
      { id = id, parent_id = draft.parent_id, surface_index = draft.surface_index, members = members, power_members = power_members })
    if not valid then
      if reason == "cells-outside-parent" then player.print(Loc("cells-outside-parent"))
      elseif reason == "cells-child-members" then player.print(Loc("cells-child-members"))
      else player.print(Loc("cells-parent-changed")) end
      return true
    end
    -- Save the boundary the player chose.
    local locked = { inputs = {}, outputs = {} }
    for _, side in ipairs(SIDES) do
      for port in pairs(draft.ports and draft.ports[side] or {}) do
        if port_prototype(port) then locked[side][port] = true end
      end
    end
    -- Measured history continues across edits; a new cell starts measuring now.
    if not draft.id then cells.next_id = id + 1 end
    cells.records[id] = { id = id, name = name, parent_id = draft.parent_id, surface_index = draft.surface_index, members = members,
      positions = positions, since = draft.original and draft.original.since or game.tick,
      cross_surface_history = draft.original and draft.original.cross_surface_history,
      power_members = next(power_members) and power_members or nil, type_override = draft.type_override,
      display_item = display_item or false, display_auto = next(power_members) and not draft.display_chosen or nil,
      ports = locked, stops = draft.stops }
    cells.drafts[player.index] = nil
    Cells.reindex()
    Cells.open(player)
  end
  return true
end

function Cells.start_child(player, id)
  local cells = state()
  local parent = cells.records[id]
  if not parent or not ForceScope.can_edit_cells(player) then return end
  cells.drafts[player.index] = { name = "", surface_index = parent.surface_index, members = {},
    parent_id = id, parent_original = parent, selection_mode = "select" }
  Cells.on_click(player, { tags = { ssk_cell = "select" } })
end

-- Suggestions are applied only when a stop first enters this draft.  A redraw,
-- a repeated drag, or returning to a staged layer cannot reset the player's work.
local function staged_claims(draft)
  local stops, buffers = {}, {}
  local session = draft.session
  if session then
    local function collect(other)
      if other ~= draft then
        for unit, stop in pairs(other.stops or {}) do
          stops[unit] = true
          for buffer in pairs(stop.buffers or {}) do buffers[buffer] = true end
        end
      end
    end
    collect(session.root)
    for _, other in ipairs(session.staged) do collect(other) end
  end
  return stops, buffers
end

local function suggest_stop(draft, unit, claimed, net)
  draft.suggested_stops = draft.suggested_stops or {}
  if draft.suggested_stops[unit] then return end
  draft.suggested_stops[unit] = true
  local stop = draft.stops[unit]
  local name = Rail.name(stop)
  local role = RailSuggestions.role(name, net)
  if role then stop.role = role end
  local ports = RailSuggestions.ports(name, role or stop.role, net)
  draft.ports = draft.ports or copy_ports()
  local materials = RailSuggestions.materials(name)
  for _, side in ipairs({"inputs", "outputs"}) do
    local opposite = side == "inputs" and "outputs" or "inputs"
    for key in pairs(ports[side]) do
      local untouched = not (draft.port_overrides and draft.port_overrides[key])
        and not (draft.off_ports and (draft.off_ports.inputs[key] or draft.off_ports.outputs[key]))
      if untouched and not draft.ports[opposite][key] and port_prototype(key) then
        draft.ports[opposite][key] = nil
        draft.ports[side][key] = true
      end
    end
  end
  for id, entity in pairs(BufferSuggestions.suggest(draft, unit, materials, claimed)) do
    stop.buffers[id] = entity
    claimed[id] = true
  end
end

local function reserve_selected_storage(entities, claimed)
  local reserved, physical = {}, {}
  for id in pairs(claimed) do physical[id] = true end
  for _, entity in ipairs(entities) do
    if entity.valid and entity.unit_number and (entity.type == "container" or entity.type == "logistic-container"
      or entity.type == "storage-tank") then
      reserved[entity.unit_number], physical[entity.unit_number] = true, true
    end
  end
  return reserved, physical
end

local function record_physical_buffers(draft, unit, claimed, reserved)
  for id in pairs(draft.stops[unit].buffers) do if not reserved[id] then claimed[id] = true end end
end

-- Storage included in a station drag is an explicit request to associate it.
-- Consider all selected stations together so ambiguous material matches stay free.
local function add_selected_buffers(draft, entities, claimed)
  local materials = {}
  for _, entity in ipairs(entities) do
    local unit = entity.valid and entity.unit_number
    if unit and entity.type == "train-stop" and draft.stops and draft.stops[unit] and not materials[unit] then
      materials[unit] = RailSuggestions.materials(Rail.name(draft.stops[unit]))
    end
  end
  for unit, buffers in pairs(BufferSuggestions.suggest_selected(draft, claimed, entities, materials, true)) do
    for id, entity in pairs(buffers) do draft.stops[unit].buffers[id] = entity end
  end
end

local function merge_area(a, b)
  if not a then return b end
  if not b then return a end
  local alt, arb = a.left_top or a[1], a.right_bottom or a[2]
  local blt, brb = b.left_top or b[1], b.right_bottom or b[2]
  if not (alt and arb and blt and brb) then return b end
  return {
    left_top = { x = math.min(alt.x or alt[1], blt.x or blt[1]), y = math.min(alt.y or alt[2], blt.y or blt[2]) },
    right_bottom = { x = math.max(arb.x or arb[1], brb.x or brb[1]), y = math.max(arb.y or arb[2], brb.y or brb[2]) },
  }
end

local function refresh_suggested_ports(draft, members, power_members)
  local net, produced, rates, fuels, consumed = boundary_flows(members, {})
  local power = power_ports(draft, members, power_members)
  if draft.id and draft.ports then
    if not next(power.net) or not draft.original then return end
    local old_power = power_ports(draft.original, draft.original.members, draft.original.power_members)
    local before, after = copy_ports(), copy_ports()
    add_power_ports(before, old_power, produced, consumed, net, fuels)
    add_power_ports(after, power, produced, consumed, net, fuels)
    -- Existing selections belong to the saved cell. Suggest ports that only
    -- became relevant after the equipment edit.
    local overrides = draft.port_overrides or {}
    for _, side in ipairs(SIDES) do
      local opposite = side == "inputs" and "outputs" or "inputs"
      for key in pairs(after[side]) do
        if not before[side][key] and not draft.ports[opposite][key] and not overrides[key] then
          draft.ports[side][key] = true
        end
      end
    end
    return
  end
  local suggested = initial_ports(draft, net, produced, consumed, rates, fuels, power)
  if not draft.ports then draft.ports = suggested; return end
  local overrides = draft.port_overrides or {}
  local off = draft.off_ports or { inputs = {}, outputs = {} }
  local all = {}
  for _, side in ipairs(SIDES) do
    for key in pairs(draft.ports[side]) do all[key] = true end
    for key in pairs(suggested[side]) do all[key] = true end
  end
  for key in pairs(all) do
    if not overrides[key] and not off.inputs[key] and not off.outputs[key] then
      draft.ports.inputs[key] = suggested.inputs[key] and true or nil
      draft.ports.outputs[key] = suggested.outputs[key] and not fuels[key] and true or nil
    end
  end
end

local function machine_box(entity)
  local box = entity.bounding_box
  local lt, rb = box and (box.left_top or box[1]), box and (box.right_bottom or box[2])
  if lt and rb then return { lt.x or lt[1], lt.y or lt[2], rb.x or rb[1], rb.y or rb[2] } end
  local p = entity.position
  return { p.x - 1.5, p.y - 1.5, p.x + 1.5, p.y + 1.5 }
end

local function area_of(boxes, margin)
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  for _, box in ipairs(boxes) do
    x1, y1 = math.min(x1, box[1]), math.min(y1, box[2])
    x2, y2 = math.max(x2, box[3]), math.max(y2, box[4])
  end
  return { left_top = { x = x1 - margin, y = y1 - margin }, right_bottom = { x = x2 + margin, y = y2 + margin } }
end

local function plain_name(proto)
  return (proto.name:gsub("-", " "):gsub("^%l", string.upper))
end

-- Replaces the session's subdivisions with groups proposed from the whole
-- draft's machines. Train stops and buffers stay on the whole draft.
local function propose_split(player, root, mode)
  local cells = state()
  local session = root.session
  if not session then
    session = { root = root, staged = {}, active = 0 }
    root.session, root.staged = session, session.staged
  end
  local staged = session.staged
  for i = #staged, 1, -1 do staged[i] = nil end
  local members = live_members(root.members or {}, root.surface_index)
  local entries, boxes = {}, {}
  for unit, entity in pairs(members) do
    boxes[unit] = machine_box(entity)
    local recipe = Sampler.current_recipe(entity)
    entries[#entries + 1] = { unit = unit, box = boxes[unit], recipe = recipe,
      speed = recipe and entity.crafting_speed or nil }
  end
  local recipes = storage.graph and storage.graph.recipes or {}
  local groups = Split.groups(mode, entries, recipes)
  session.split_mode, session.active = mode, 0
  local protos, uses = {}, {}
  for index, units in ipairs(groups) do
    local child_members, child_boxes = {}, {}
    for _, unit in ipairs(units) do
      child_members[unit] = members[unit]
      child_boxes[#child_boxes + 1] = boxes[unit]
    end
    local child = { name = "", surface_index = root.surface_index, members = child_members,
      parent_draft = units.parent or 0,
      session = session, selection_area = area_of(child_boxes, Split.GAP / 2),
      initial_selection_completed = true, proposed = true }
    local key = display_key(Split.main_product(units, entries, recipes))
      or display_key(suggested_item(child_members))
    if key then child.display_item, child.display_chosen = key, true end
    local proto = key and display_prototype(key)
    protos[index] = proto or false
    if proto then uses[proto.name] = (uses[proto.name] or 0) + 1 end
    staged[index] = child
  end
  -- Subdivisions making the same product are numbered in their listed order.
  local counted = {}
  for index, child in ipairs(staged) do
    local proto = protos[index]
    if proto then
      if uses[proto.name] > 1 then
        counted[proto.name] = (counted[proto.name] or 0) + 1
        child.name_suffix = " " .. counted[proto.name]
      end
      child.suggested_name = plain_name(proto) .. (child.name_suffix or "")
      child.translation = player.request_translation(proto.localised_name)
    else
      -- Idle machines have no product to name them after.
      child.suggested_name = (root.name ~= "" and root.name:sub(1, 110) .. " " or "") .. index
    end
    child.name = child.suggested_name
  end
  cells.drafts[player.index] = root
end

-- `proposing` is set by Shift-drag, which opens the editor once its proposals exist.
function Cells.on_selected(e, proposing)
  if e.item ~= Selection.tool and e.item ~= Selection.stop_tool and e.item ~= Selection.buffer_tool then return end
  local player = game.get_player(e.player_index)
  if not player or not ForceScope.can_edit_cells(player) or player.surface ~= e.surface then return end
  local cursor = player.cursor_stack
  if not (cursor and cursor.valid_for_read and cursor.name == e.item) then return end
  local cells = state()
  local draft = cells.drafts[player.index]
  local surface_index = e.surface.index
  if draft and surface_index ~= draft.surface_index then player.print(Loc("cells-wrong-surface")); return end
  if e.item ~= Selection.tool then
    if not draft then return end
    local found
    local claimed_stops, claimed_buffers = staged_claims(draft)
    local candidates = {}
    for _, entity in ipairs(e.entities) do
      if not (e.item == Selection.stop_tool and claimed_stops[entity.unit_number])
        and not (e.item == Selection.buffer_tool and claimed_buffers[entity.unit_number]) then
        candidates[#candidates + 1] = entity
      end
    end
    if e.item == Selection.stop_tool and draft.selection_mode == "pick_stops" then
      local existing = {}
      for unit in pairs(draft.stops or {}) do existing[unit] = true end
      found = Rail.select_stops(draft, candidates)
      local net
      local reserved, physical = reserve_selected_storage(candidates, claimed_buffers)
      local live, live_count = live_members(draft.members or {}, surface_index)
      for _, entity in ipairs(candidates) do
        local unit = entity.unit_number
        if live_count > 0 and unit and draft.stops[unit] and not existing[unit]
          and not (draft.suggested_stops and draft.suggested_stops[unit]) then
          net = net or RailSuggestions.net(live)
          suggest_stop(draft, unit, physical, net)
          record_physical_buffers(draft, unit, claimed_buffers, reserved)
        end
      end
      add_selected_buffers(draft, candidates, claimed_buffers)
    elseif e.item == Selection.buffer_tool and draft.selection_mode == "pick_buffers" then
      found = Rail.select_buffers(draft, draft.buffer_stop, candidates)
    end
    if not found then player.print(Loc("rail-no-selection")); return end
    if draft.power_members then
      draft.vacant = draft_vacancies(draft)
      draft.power_members = live_members(draft.power_members, surface_index, power_types)
      filter_power_tanks(draft, draft.power_members, draft.vacant)
    end
    draft.selection_mode, draft.buffer_stop = nil, nil
    Cells.open(player)
    cursor.clear()
    Outlines.clear(player.index, "cursor")
    return
  end
  local members, count = live_members(e.entities, surface_index)
  local power_members = live_members(e.entities, surface_index, power_types)
  local dragged_power = power_members
  draft = draft or { name = "", surface_index = surface_index }
  local mode = draft.selection_mode
  local vacant = (mode == "add" or mode == "remove") and draft_vacancies(draft) or nil
  if mode == "remove" then
    local removed = false
    local function subtract(remaining, dragged)
      for id in pairs(dragged) do
        if remaining[id] then remaining[id], removed = nil, true end
      end
      return remaining
    end
    members = subtract(live_members(draft.members, surface_index), members)
    power_members = subtract(live_members(draft.power_members, surface_index, power_types), power_members)
    if not removed then player.print(Loc("elec-cell-no-members-in-area")); return end
  elseif mode == "add" then
    local merged = live_members(draft.members, surface_index)
    for id, entity in pairs(members) do merged[id] = entity end
    members = merged
    power_members = live_members(draft.power_members, surface_index, power_types)
    for id, entity in pairs(dragged_power) do power_members[id] = entity end
  end
  filter_power_tanks(draft, power_members, vacant)
  if mode ~= "remove" and count == 0 then
    local selected = false
    for unit in pairs(dragged_power) do
      if power_members[unit] then selected = true; break end
    end
    if not selected then player.print(Loc("elec-cell-no-members")); return end
  end
  local selection = { members = members, power_members = power_members }
  if draft.session and draft ~= draft.session.root then
    local parent_index = draft.parent_draft
    local parent = parent_index == 0 and draft.session.root or draft.session.staged[parent_index]
    if not parent or parent.surface_index ~= surface_index then player.print(Loc("cells-parent-changed")); return end
    if not includes_members(parent, selection) then player.print(Loc("cells-outside-parent")); return end
  end
  if draft.parent_id then
    local parent = cells.records[draft.parent_id]
    if not parent or (draft.parent_original and draft.parent_original ~= parent) then
      player.print(Loc("cells-parent-changed")); return
    end
    if not includes_members(parent, selection) then player.print(Loc("cells-outside-parent")); return end
  end
  local first_selection = not draft.id and not draft.initial_selection_completed
  if mode == "add" then
    draft.selection_area = merge_area(draft.selection_area, e.area)
  elseif mode ~= "remove" then
    draft.selection_area = e.area
  end
  -- Add and Remove keep vacancies. Replace starts from the dragged machines.
  draft.vacant = vacant
  draft.members, draft.power_members, draft.selection_mode = members, power_members, nil
  if draft.proposed then draft.touched = true end
  if first_selection then
    draft.initial_selection_completed = true
    local claimed_stops = staged_claims(draft)
    local stops = {}
    for _, entity in ipairs(e.entities) do
      if entity.valid and entity.unit_number and not claimed_stops[entity.unit_number] then stops[#stops + 1] = entity end
    end
    table.sort(stops, function(a, b) return a.unit_number < b.unit_number end)
    Rail.select_stops(draft, stops)
  end
  local _, claimed = staged_claims(draft)
  refresh_suggested_ports(draft, members, power_members)
  if next(members) then
    local reserved, physical = reserve_selected_storage(first_selection and e.entities or {}, claimed)
    local net, units = nil, {}
    for unit in pairs(draft.stops or {}) do units[#units + 1] = unit end
    table.sort(units)
    for _, unit in ipairs(units) do
      if not (draft.suggested_stops and draft.suggested_stops[unit]) then
        net = net or RailSuggestions.net(members)
        suggest_stop(draft, unit, physical, net)
        record_physical_buffers(draft, unit, claimed, reserved)
      end
    end
  end
  if first_selection then add_selected_buffers(draft, e.entities, claimed) end
  filter_power_tanks(draft, power_members, vacant)
  if not draft.id and (draft.name == "" or draft.name == draft.suggested_name) then
    local primary = suggested_item(members, draft.ports and draft.ports.inputs)
    local key = display_key(primary)
    local proto = key and display_prototype(key)
    if not proto then
      local first, generator
      for unit, entity in pairs(power_members) do
        if not first or unit < first then first = unit end
        if Selection.generators[entity.type] and (not generator or unit < generator) then generator = unit end
      end
      local representative = power_members[generator or first]
      proto = representative and representative.prototype
    end
    draft.suggested_name = proto and proto.name:gsub("-", " "):gsub("^%l", string.upper) or ""
    draft.name = draft.suggested_name
    draft.translation = proto and player.request_translation(proto.localised_name)
  end
  cells.drafts[player.index] = draft
  if not proposing then Cells.open(player) end
  cursor.clear()
  Outlines.clear(player.index, "cursor")
  return true
end

-- Shift-drag with the cell tool selects machines for a new cell and proposes
-- subdivisions for them. It starts only a new draft; editing keeps the normal drag.
function Cells.on_alt_selected(e)
  if e.item ~= Selection.tool then return end
  local player = game.get_player(e.player_index)
  if not player or not ForceScope.can_edit_cells(player) or player.surface ~= e.surface then return end
  local cursor = player.cursor_stack
  if not (cursor and cursor.valid_for_read and cursor.name == e.item) then return end
  local cells = state()
  local draft = cells.drafts[player.index]
  if draft and (draft.id or draft.parent_id or draft.session or draft.initial_selection_completed) then
    player.print(Loc("cells-split-new-only"))
    return
  end
  if not Cells.on_selected(e, true) then return end
  draft = cells.drafts[player.index]
  if draft.initial_selection_completed and not draft.session then propose_split(player, draft, Split.modes[1]) end
  Cells.open(player)
end

-- The grouping drop-down regenerates proposals while none has been edited.
function Cells.on_split_mode(player, element)
  local draft = state().drafts[player.index]
  local session = draft and draft.session
  local mode = Split.modes[element.selected_index]
  if not ForceScope.can_edit_cells(player) or not (session and session.split_mode and mode) then return end
  remember_name(player, draft)
  if split_edited(session) then Cells.open(player); return end
  if mode ~= session.split_mode then propose_split(player, session.root, mode) end
  Cells.open(player)
end

function Cells.on_string_translated(e)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local current = cells and cells.drafts[e.player_index]
  if not current then return end
  -- Proposed subdivisions wait for their own names while another draft is shown.
  local draft, index
  if current.translation == e.id then
    draft = current
  elseif current.session then
    local session = current.session
    if session.root.translation == e.id then draft, index = session.root, 0 end
    for i, child in ipairs(session.staged) do
      if child.translation == e.id then draft, index = child, i end
    end
  end
  if not draft then return end
  draft.translation = nil
  if not e.translated or #e.result > 120 then return end
  local name = e.result .. (draft.name_suffix or "")
  if #name > 120 then return end
  local player = game.get_player(e.player_index)
  local window = player.gui.screen[Cells.NAME]
  local panel = window and window.ssk_cell_panel
  if draft == current then
    local field = panel and panel.ssk_cell_form.ssk_cell_name_column.ssk_cell_name
    if not (field and field.text == draft.suggested_name and name ~= draft.suggested_name) then return end
    field.text = name
    draft.suggested_name, draft.name = name, name
    Outlines.show_draft(player, draft, cells.next_id, draft_vacancies(draft))
  elseif draft.name == draft.suggested_name then
    draft.suggested_name, draft.name = name, name
  else
    return
  end
  local drafts = panel and panel.ssk_cell_drafts
  local list = drafts and drafts.nav and drafts.nav.list
  index = index or (current.session and current.session.active)
  local button = list and index and list["ssk_cell_draft_" .. index]
  if button then button.caption = index == 0 and Loc("cells-whole-named", name) or name end
end

function Cells.open_display_picker(player)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local draft = cells and cells.drafts[player.index]
  if not (draft and player.gui.screen[Cells.NAME]) then return end
  Picker.open(player, "cell", display_key(draft.display_item))
end

function Cells.pick_display_item(player, key)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local draft = cells and cells.drafts[player.index]
  local window = player.gui.screen[Cells.NAME]
  if not (window and draft and display_prototype(key)) then return end
  -- Items keep the plain name older cells use; fluids and recipes keep their typed key.
  draft.display_item = key:sub(1, 5) == "item/" and key:sub(6) or key
  draft.display_chosen = true
  if draft.proposed then draft.touched = true end
  local button = window.ssk_cell_panel.ssk_cell_form.ssk_cell_item_column.ssk_cell_display_item
  Picker.update_button(button, key, "cell")
end

-- Adds an item or fluid the player chose to a boundary side.
function Cells.pick_port(player, side, key)
  local force_data = ForceScope.data()
  local cells = force_data.production_cells
  local draft = cells and cells.drafts[player.index]
  if not (draft and (side == "inputs" or side == "outputs") and port_prototype(key)) then return end
  remember_name(player, draft)
  if draft.proposed then draft.touched = true end
  draft.ports = draft.ports or copy_ports()
  draft.ports[side][key] = true
  draft.port_overrides = draft.port_overrides or {}
  draft.port_overrides[key] = true
  -- An item is either an input or an output of the cell.
  draft.ports[side == "inputs" and "outputs" or "inputs"][key] = nil
  Cells.open(player, side, key)
end

function Cells.on_cursor_changed(player)
  local force_data = ForceScope.data()
  sync_cursor_outlines(player)
  if player.gui.screen[Cells.NAME] then return end
  if holding_tool(player) then return end
  local cells = force_data.production_cells
  local draft = cells and cells.drafts[player.index]
  if draft and draft.selection_mode then
    draft.selection_mode, draft.buffer_stop = nil, nil
    Cells.open(player)
  end
end

-- The saved-cells list's surface drop-down.
function Cells.on_list_surface(player, element)
  local cells = state()
  local index = element.selected_index
  cells.list_surfaces = cells.list_surfaces or {}
  cells.list_surfaces[player.index] = index > 1 and element.tags.surfaces[index - 1] or nil
  Cells.open(player)
end

function Cells.on_player_removed(index)
  local force_data = ForceScope.data()
  Outlines.clear(index)
  local cells = force_data.production_cells
  if not cells then return end
  cells.drafts[index] = nil
  if cells.deletions then cells.deletions[index] = nil end
  if cells.places then cells.places[index] = nil end
  if cells.list_surfaces then cells.list_surfaces[index] = nil end
end

function Cells.on_surface_deleted(index)
  local force_data = ForceScope.data()
  if not force_data.production_cells then return end
  -- A spaceship's old surface is deleted after the move; let its cells follow first.
  Cells.resolve_clones(index)
  local cells = state()
  for id, record in pairs(cells.records) do
    if record.surface_index == index then
      cells.records[id] = nil
      Sampler.purge_cell(id)
    end
  end
  Cells.prune_transport_adjustments()
  Cells.reindex()
  for player_index, draft in pairs(cells.drafts) do
    if draft.surface_index == index then
      local player = game.get_player(player_index)
      if player then Cells.cancel(player) else cells.drafts[player_index] = nil end
    end
  end
end

return Cells
