local ForceScope = require("scripts.force_scope")
local Model = require("scripts.model")

local PortSuggestions = {}
local EPSILON = 1e-9

local BELT_TYPES = { "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1" }
local FLUID_TYPES = { "pipe", "pipe-to-ground", "pump" }

local function inside(area, pos)
  if not (area and pos) then return false end
  local lt, rb = area.left_top or area[1], area.right_bottom or area[2]
  if not (lt and rb) then return false end
  local x1, y1 = lt.x or lt[1], lt.y or lt[2]
  local x2, y2 = rb.x or rb[1], rb.y or rb[2]
  return pos.x >= x1 and pos.x <= x2 and pos.y >= y1 and pos.y <= y2
end

-- Unit vector for cardinal pump directions (Factorio 2.0/2.1 defines.direction uses 16 steps).
local function direction_vector(dir)
  local d = defines and defines.direction
  if not d then return 0, 0 end
  if dir == d.north then return 0, -1
  elseif dir == d.east then return 1, 0
  elseif dir == d.south then return 0, 1
  elseif dir == d.west then return -1, 0 end
  return 0, 0
end

local function has_outside(list, area)
  for _, position in ipairs(list) do
    if not inside(area, position) then return true end
  end
  return false
end

-- Applying several proposals scans overlapping areas in one tick. Each belt,
-- pipe or chest is read once per tick; the cache holds only that tick's game
-- state, so every peer builds the same one.
local cache_tick, cache = nil, {}
local function cached(entity, read)
  local tick = game and game.tick
  local unit = entity.unit_number
  if not (tick and unit) then return read(entity) end
  if tick ~= cache_tick then cache_tick, cache = tick, {} end
  local facts = cache[unit]
  if not facts then
    facts = read(entity)
    cache[unit] = facts
  end
  return facts
end

local function positions(list)
  local out = {}
  for _, neighbour in ipairs(list or {}) do
    if neighbour and neighbour.valid then out[#out + 1] = neighbour.position end
  end
  return out
end

local function belt_facts(entity)
  local bn = entity.belt_neighbours
  local facts = { inputs = positions(bn and bn.inputs), outputs = positions(bn and bn.outputs) }
  if entity.type == "underground-belt" then
    local pair = entity.underground_belt_neighbour
    if pair and pair.valid then facts.pair, facts.pair_type = pair.position, entity.belt_to_ground_type end
  end
  return facts
end

local function belt_contents(entity)
  local items = {}
  local max_lines = entity.get_max_transport_line_index and entity.get_max_transport_line_index() or 0
  for i = 1, max_lines do
    local line = entity.get_transport_line(i)
    if line and line.valid then
      for _, stack in ipairs(line.get_contents() or {}) do
        if (stack.count or 0) > 0 then items["item/" .. stack.name] = true end
      end
    end
  end
  return items
end

local function chest_facts(entity)
  local facts = { requests = {}, provides = {} }
  local mode = entity.prototype and entity.prototype.logistic_mode
  if mode == "requester" or mode == "buffer" then
    local sections = entity.get_logistic_sections and entity.get_logistic_sections()
    if sections and sections.valid then
      for _, section in ipairs(sections.sections or {}) do
        if section.valid and section.active then
          for _, filter in ipairs(section.filters or {}) do
            local val = filter.value
            if val and val.name and (val.type == nil or val.type == "item") and (filter.min or 0) > 0 then
              facts.requests["item/" .. val.name] = true
            end
          end
        end
      end
    end
  elseif mode == "active-provider" or mode == "passive-provider" then
    local inv = entity.get_inventory and entity.get_inventory(defines.inventory.chest)
    if inv then
      for _, stack in ipairs(inv.get_contents() or {}) do
        if (stack.count or 0) > 0 then facts.provides["item/" .. stack.name] = true end
      end
    end
  end
  return facts
end

local function pipe_facts(entity)
  local facts = { neighbours = {}, contents = {}, position = entity.position, type = entity.type }
  for _, group in ipairs(entity.fluidbox_neighbours or {}) do
    for _, neighbour in ipairs(group or {}) do
      if neighbour and neighbour.valid then facts.neighbours[#facts.neighbours + 1] = neighbour.position end
    end
  end
  if #facts.neighbours > 0 then
    for fluid, amount in pairs(entity.get_fluid_contents and entity.get_fluid_contents() or {}) do
      if amount > 0 then facts.contents["fluid/" .. fluid] = true end
    end
    if entity.type == "pump" then facts.dx, facts.dy = direction_vector(entity.direction) end
  end
  return facts
end

local function scan_boundary(surface, area, relevant, net)
  local boundary_in, boundary_out, pipe_boundary = {}, {}, {}
  if not (surface and area and surface.find_entities_filtered and next(relevant)) then
    return boundary_in, boundary_out, pipe_boundary
  end
  local force = game and game.forces and ForceScope.force()
  if not force then return boundary_in, boundary_out, pipe_boundary end

  -- 1. Transport belts, undergrounds, splitters and loaders crossing the selection border.
  for _, entity in ipairs(surface.find_entities_filtered { area = area, type = BELT_TYPES, force = force }) do
    if entity.valid then
      local facts = cached(entity, belt_facts)
      local from_outside = has_outside(facts.inputs, area)
      local to_outside = has_outside(facts.outputs, area)
      if facts.pair and not inside(area, facts.pair) then
        if facts.pair_type == "output" then from_outside = true
        elseif facts.pair_type == "input" then to_outside = true end
      end
      if from_outside or to_outside then
        facts.items = facts.items or belt_contents(entity)
        for key in pairs(facts.items) do
          if relevant[key] then
            if from_outside then boundary_in[key] = true end
            if to_outside then boundary_out[key] = true end
          end
        end
      end
    end
  end

  -- 2. Logistic containers inside the selection (requester/buffer -> input, provider -> output).
  for _, entity in ipairs(surface.find_entities_filtered { area = area, type = "logistic-container", force = force }) do
    if entity.valid then
      local facts = cached(entity, chest_facts)
      for key in pairs(facts.requests) do if relevant[key] then boundary_in[key] = true end end
      for key in pairs(facts.provides) do if relevant[key] then boundary_out[key] = true end end
    end
  end

  -- 3. Pipes, underground pipes and pumps crossing the selection border.
  for _, entity in ipairs(surface.find_entities_filtered { area = area, type = FLUID_TYPES, force = force }) do
    if entity.valid then
      local facts = cached(entity, pipe_facts)
      local outside = {}
      for _, position in ipairs(facts.neighbours) do
        if not inside(area, position) then outside[#outside + 1] = position end
      end
      if #outside > 0 then
        for key in pairs(facts.contents) do
          if relevant[key] then
            if facts.type == "pump" then
              for _, position in ipairs(outside) do
                local dot = (position.x - facts.position.x) * facts.dx + (position.y - facts.position.y) * facts.dy
                if dot > 0 then boundary_out[key] = true
                elseif dot < 0 then boundary_in[key] = true end
              end
            else
              pipe_boundary[key] = true
            end
          end
        end
      end
    end
  end

  for key in pairs(pipe_boundary) do
    if not boundary_in[key] and not boundary_out[key] then
      local amount = net[key] or 0
      if amount < -EPSILON then boundary_in[key] = true
      elseif amount > EPSILON then boundary_out[key] = true end
    end
  end

  return boundary_in, boundary_out
end

-- Suggest default cell boundary ports from recipe topology plus physical boundary
-- evidence (belts, pipes, pumps and logistic chests). Internal intermediates
-- (both produced and consumed inside the cell) stay excluded by default so
-- ratio mismatches do not leak into inputs/outputs, unless they belong to a
-- terminal/source cycle (e.g. Kovarex) or physically cross the selection border.
function PortSuggestions.suggest(net, produced, consumed, rates, fuels, surface, area)
  local ports = { inputs = {}, outputs = {} }
  local materials, feeds = {}, {}
  for key in pairs(produced or {}) do
    if not (fuels and fuels[key]) then materials[key] = true end
  end
  for name, rate in pairs(rates or {}) do
    local recipe = storage.graph and storage.graph.recipes and storage.graph.recipes[name]
    if recipe then
      for _, product in ipairs(recipe.products) do
        local key = product.key
        if not (fuels and fuels[key]) and rate.normal * product.amount + rate.bonus * product.prod > EPSILON then
          for _, ingredient in ipairs(recipe.ingredients) do
            local input = ingredient.key
            if input ~= key and ingredient.amount > 0 and not (fuels and fuels[input]) then
              materials[input] = true
              feeds[input] = feeds[input] or {}
              feeds[input][#feeds[input] + 1] = key
            end
          end
        end
      end
    end
  end

  local keys = {}
  for key in pairs(materials) do keys[#keys + 1] = key end
  table.sort(keys)
  local component = Model._tarjan(keys, feeds)

  local has_upstream, has_downstream = {}, {}
  for _, key in ipairs(keys) do
    local from_id = component[key]
    for _, product in ipairs(feeds[key] or {}) do
      local to_id = component[product]
      if to_id and to_id ~= from_id then
        has_downstream[from_id] = true
        has_upstream[to_id] = true
      end
    end
  end

  local all_keys, intermediates = {}, {}
  for key in pairs(net or {}) do all_keys[key] = true end
  for key in pairs(produced or {}) do all_keys[key] = true end
  for key in pairs(consumed or {}) do all_keys[key] = true end
  for key in pairs(fuels or {}) do all_keys[key] = true end

  for key in pairs(all_keys) do
    local is_prod = (produced and produced[key] or 0) > EPSILON
    local is_cons = consumed and consumed[key] or false
    local is_fuel = fuels and fuels[key] ~= nil or false
    local amount = net and net[key] or 0

    if is_fuel then
      if amount < -EPSILON then ports.inputs[key] = true end
    elseif is_cons and not is_prod then
      ports.inputs[key] = true
    elseif is_prod and not is_cons then
      ports.outputs[key] = true
    elseif is_prod and is_cons then
      intermediates[key] = true
      local scc = component[key]
      if scc then
        if not has_downstream[scc] and amount > EPSILON then
          ports.outputs[key] = true
        elseif not has_upstream[scc] and amount < -EPSILON then
          ports.inputs[key] = true
        end
      end
    end
  end

  if next(intermediates) and surface and area then
    local boundary_in, boundary_out = scan_boundary(surface, area, intermediates, net or {})
    for key in pairs(intermediates) do
      local bin, bout = boundary_in[key], boundary_out[key]
      if bin and not bout then
        ports.inputs[key], ports.outputs[key] = true, nil
      elseif bout and not bin then
        ports.outputs[key], ports.inputs[key] = true, nil
      elseif bin and bout then
        local amount = net and net[key] or 0
        if amount < -EPSILON then
          ports.inputs[key], ports.outputs[key] = true, nil
        elseif amount > EPSILON then
          ports.outputs[key], ports.inputs[key] = true, nil
        end
      end
    end
  end

  return ports
end

return PortSuggestions
