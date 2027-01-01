local ForceScope = require("scripts.force_scope")
-- Station visits belong to physical stops. Train schedules and reservations
-- describe current game state and are never used to infer a fixed rail route.
local Loader = require("scripts.cell_train_loaders")
local Handoff = require("scripts.cell_train_handoff")
local Rail = {}
local RETAIN = 2048
local DEPARTURE_DISTANCE_SQUARED = 4
local TYPES = { container = true, ["logistic-container"] = true, ["storage-tank"] = true }
Rail.roles = { "import", "export", "both" }

local function state()
  local force_data = ForceScope.data()
  force_data.cell_rail = force_data.cell_rail or { stops = {}, buffers = {}, visits = {}, history = {}, serial = 0 }
  return force_data.cell_rail
end

local function eligible(entity, surface)
  return entity and entity.valid and entity.unit_number and entity.surface.index == surface
    and entity.force == ForceScope.force()
end

function Rail.live_stop(stop, surface)
  local entity = stop.entity
  return not stop.detached and eligible(entity, surface) and entity.type == "train-stop" and entity or nil
end

function Rail.live_buffer(entity, surface)
  return eligible(entity, surface) and TYPES[entity.type] and entity or nil
end

function Rail.linked_buffers(record, buffers)
  for _, stop in pairs(record.stops or {}) do
    if Rail.live_stop(stop, record.surface_index) then
      for _, entity in pairs(stop.buffers or {}) do
        if Rail.live_buffer(entity, record.surface_index) then
          buffers[entity.unit_number] = entity
        end
      end
    end
  end
  return buffers
end

function Rail.buffer_signature(units)
  local sorted = {}
  for unit in pairs(units) do sorted[#sorted + 1] = unit end
  table.sort(sorted)
  return #sorted > 0 and table.concat(sorted, ",") or nil
end

local function stop_buffer_signature(entry)
  local buffers = {}
  if Rail.live_stop(entry.stop, entry.surface) then
    for _, entity in pairs(entry.stop.buffers or {}) do
      if Rail.live_buffer(entity, entry.surface) then buffers[entity.unit_number] = true end
    end
  end
  return Rail.buffer_signature(buffers)
end

local function update_buffer_revision(s, entry, previous)
  local links, sig = Rail.buffer_signature(entry.stop.buffers or {}), stop_buffer_signature(entry)
  if previous and previous.buffer_rev and previous.buffer_links == links and previous.buffer_sig == sig then
    entry.buffer_rev = previous.buffer_rev
  else
    s.buffer_rev = (s.buffer_rev or 0) + 1
    entry.buffer_rev = s.buffer_rev
  end
  entry.buffer_links, entry.buffer_sig = links, sig
end

local function update_buffer_revisions(s, stops, previous)
  local units = {}
  for unit in pairs(stops) do units[#units + 1] = unit end
  table.sort(units)
  for _, unit in ipairs(units) do
    local entry, old = stops[unit], previous[unit]
    if old and (old.cell ~= entry.cell or old.surface ~= entry.surface) then old = nil end
    update_buffer_revision(s, entry, old)
  end
end

function Rail.refresh_buffer_revisions()
  local s = ForceScope.data().cell_rail
  if s and s.stops then update_buffer_revisions(s, s.stops, s.stops) end
end

function Rail.cell_buffer_scope(record, cells)
  local buffers, revisions = {}, {}
  local rail = ForceScope.data().cell_rail
  local stops = rail and rail.stops or {}
  local function collect(cell)
    Rail.linked_buffers(cell, buffers)
    for unit in pairs(cell.stops or {}) do
      local entry = stops[unit]
      if entry and entry.cell == cell.id and entry.buffer_rev then
        revisions[entry.buffer_rev] = true
      end
    end
    for _, id in ipairs(cells and cells.children and cells.children[cell.id] or {}) do
      local child = cells.records[id]
      if child then collect(child) end
    end
  end
  collect(record)
  return Rail.buffer_signature(buffers), Rail.buffer_signature(revisions)
end

function Rail.name(stop)
  return not stop.detached and stop.entity.valid and stop.entity.force == ForceScope.force()
    and stop.entity.backer_name or stop.name
end

local function detached_stop(stop)
  return { entity = stop.entity, name = Rail.name(stop), role = stop.role, buffers = {}, detached = true }
end

function Rail.copy(stops)
  local copy = {}
  for unit, stop in pairs(stops or {}) do
    local buffers = {}
    for id, entity in pairs(stop.buffers) do buffers[id] = entity end
    copy[unit] = { entity = stop.entity, name = Rail.name(stop), role = stop.role, buffers = buffers,
      detached = stop.detached }
  end
  return copy
end

function Rail.reindex(records)
  local force_data = ForceScope.data()
  local s = force_data.cell_rail
  local stops, buffers = {}, {}
  for id, record in pairs(records) do
    local detached
    for unit, stop in pairs(record.stops or {}) do
      if not stop.detached then
        if record.surface_index and stop.entity.valid and stop.entity.surface.index ~= record.surface_index then
          -- Older saves can carry a live stop on the cell's former surface.
          detached = detached or {}
          detached[unit] = detached_stop(stop)
        else
          stops[unit] = { cell = id, surface = record.surface_index, stop = stop }
          for buffer, entity in pairs(stop.buffers) do
            if not record.surface_index or not entity.valid or entity.surface.index == record.surface_index then
              buffers[buffer] = unit
            end
          end
        end
      end
    end
    if detached then
      for unit, stop in pairs(detached) do record.stops[unit], record.stops[-unit] = nil, stop end
    end
  end
  if not s and not next(stops) then return end
  s = s or state()
  local function same_owner(unit)
    return stops[unit] and s.stops[unit] and stops[unit].cell == s.stops[unit].cell
      and stops[unit].surface == s.stops[unit].surface
  end
  local function earliest_visit(history)
    local first
    for _, row in pairs(history and history.rows or {}) do
      local tick = row.arrival or row.tick
      if tick and (not first or tick < first) then first = tick end
    end
    return first
  end
  for unit, entry in pairs(stops) do
    if same_owner(unit) then
      local previous = s.stops[unit]
      entry.since = previous.since or earliest_visit(s.history[unit]) or game.tick
      entry.stop.berth = entry.stop.berth or previous.stop.berth
    else
      entry.since = game.tick
    end
  end
  for unit in pairs(s.history) do
    if not same_owner(unit) then s.history[unit] = nil end
  end
  for train, visit in pairs(s.visits) do
    if not same_owner(visit.stop) then s.visits[train] = nil end
  end
  update_buffer_revisions(s, stops, s.stops)
  s.stops, s.buffers = stops, buffers
end

local CLONE_GRACE_TICKS = 600

function Rail.on_cloned(source, destination)
  local s = ForceScope.data().cell_rail
  if not (s and source.valid and destination.valid and source.surface ~= destination.surface) then return end
  local unit = source.unit_number
  if not (s.stops[unit] or s.buffers[unit]) then return end
  s.clones = s.clones or {}
  local copies = s.clones[unit] or {}
  s.clones[unit] = copies
  copies[destination.surface.index] = { entity = destination, tick = game.tick }
end

function Rail.move(record, surface, first, deleting_source)
  local s = ForceScope.data().cell_rail
  if not (s and record.stops) then return end
  local function replacement(unit, original)
    local copy = s.clones and s.clones[unit] and s.clones[unit][surface]
    if copy and (not original.valid or deleting_source) and copy.tick >= first - CLONE_GRACE_TICKS
      and eligible(copy.entity, surface) then
      return copy.entity
    end
  end
  local moved, entries = {}, {}
  for unit, stop in pairs(record.stops) do
    local entity = not stop.detached and replacement(unit, stop.entity)
    if entity and not s.stops[entity.unit_number] then
      local buffers = {}
      for old, buffer in pairs(stop.buffers) do
        local copy = replacement(old, buffer)
        if copy and not s.buffers[copy.unit_number] then buffers[copy.unit_number] = copy end
      end
      local target = entity.unit_number
      moved[target] = { entity = entity, name = entity.backer_name, role = stop.role, buffers = buffers }
      local previous = s.stops[unit]
      local entry = { cell = record.id, surface = surface, stop = moved[target], since = previous and previous.since }
      s.stops[target], entries[target] = entry, entry
      local history = s.history[unit]
      if history then
        for _, row in pairs(history.rows) do row.stop = target end
        s.history[target], s.history[unit] = history, nil
      end
    else
      -- Keep a visible missing-link entry without claiming or querying the
      -- original station, which may remain in service in a different cell.
      moved[-math.abs(unit)] = detached_stop(stop)
    end
  end
  update_buffer_revisions(s, entries, {})
  record.stops = moved
end

function Rail.conflict(cell, stops)
  local force_data = ForceScope.data()
  local s = force_data.cell_rail
  local buffers = {}
  for unit, stop in pairs(stops or {}) do
    local owner = s and s.stops[unit]
    if owner and owner.cell ~= cell then return true end
    for id in pairs(stop.buffers) do
      local old = s and s.buffers[id]
      if buffers[id] or (old and old ~= unit and s.stops[old].cell ~= cell) then return true end
      buffers[id] = true
    end
  end
  return false
end

function Rail.select_stops(draft, entities)
  local force_data = ForceScope.data()
  draft.stops = draft.stops or {}
  local s, found = force_data.cell_rail, false
  for _, entity in ipairs(entities) do
    if eligible(entity, draft.surface_index) and entity.type == "train-stop" then
      local id = entity.unit_number
      local owner = s and s.stops[id]
      if not owner or owner.cell == draft.id then
        draft.stops[id] = draft.stops[id] or { entity = entity, name = entity.backer_name, role = "import", buffers = {} }
        found = true
      end
    end
  end
  return found
end

function Rail.select_buffers(draft, unit, entities)
  local force_data = ForceScope.data()
  local stop = draft.stops and draft.stops[unit]
  if not stop or stop.detached then return false end
  local other, buffers = {}, {}
  for id, candidate in pairs(draft.stops) do
    if id ~= unit then for buffer in pairs(candidate.buffers) do other[buffer] = true end end
  end
  local s = force_data.cell_rail
  for _, entity in ipairs(entities) do
    if eligible(entity, draft.surface_index) and TYPES[entity.type] then
      local id = entity.unit_number
      local owner = s and s.buffers[id]
      if not other[id] and (not owner or s.stops[owner].cell == draft.id) then buffers[id] = entity end
    end
  end
  if not next(buffers) then return false end
  stop.buffers = buffers
  return true
end

local function add(target, kind, name, quality, count)
  local key = kind .. "/" .. name .. "/" .. (quality or "")
  local old = target[key]
  if old then old.count = old.count + count
  else target[key] = { kind = kind, name = name, quality = quality, count = count } end
end

local function items(target, contents)
  for _, item in ipairs(contents) do add(target, "item", item.name, item.quality or "normal", item.count) end
end

local function fluids(target, contents)
  for name, count in pairs(contents) do add(target, "fluid", name, nil, count) end
end

function Rail.sorted(stock)
  local list = {}
  for _, item in pairs(stock or {}) do list[#list + 1] = item end
  table.sort(list, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    if a.kind ~= b.kind then return a.kind < b.kind end
    if a.name ~= b.name then return a.name < b.name end
    return (a.quality or "") < (b.quality or "")
  end)
  return list
end

function Rail.stock(stop, surface)
  local stock, count, missing = {}, 0, 0
  for _, entity in pairs(stop.buffers) do
    if eligible(entity, surface) and TYPES[entity.type] then
      count = count + 1
      if entity.type == "storage-tank" then
        fluids(stock, entity.get_fluid_contents())
      else
        local inventory = entity.get_inventory(defines.inventory.chest)
        if inventory then items(stock, inventory.get_contents()) end
      end
    else
      missing = missing + 1
    end
  end
  return Rail.sorted(stock), count, missing
end

local function cargo(train)
  local stock = {}
  items(stock, train.get_contents())
  fluids(stock, train.get_fluid_contents())
  return stock
end

local function record(s, visit, finish, tick)
  local owner = s.stops[visit.stop]
  if owner then update_buffer_revision(s, owner, owner) end
  local mismatch = not owner or owner.surface ~= visit.surface_index
    or owner.buffer_sig ~= visit.buffer_sig or owner.buffer_rev ~= visit.buffer_rev
  local loaded, unloaded = {}, {}
  for key, old in pairs(visit.cargo) do
    local new = finish[key]
    local difference = old.count - (new and new.count or 0)
    if difference > 1e-5 then add(unloaded, old.kind, old.name, old.quality, difference) end
  end
  for key, new in pairs(finish) do
    local old = visit.cargo[key]
    local difference = new.count - (old and old.count or 0)
    if difference > 1e-5 then add(loaded, new.kind, new.name, new.quality, difference) end
  end
  s.serial = s.serial + 1
  local history = s.history[visit.stop] or { next = 1, rows = {} }
  s.history[visit.stop] = history
  local previous = history.rows[history.next]
  if previous then history.lost_tick = previous.tick end
  history.rows[history.next] = { id = s.serial, stop = visit.stop, train = visit.train.id,
    surface_index = visit.surface_index, has_buffers = visit.has_buffers,
    buffer_sig = visit.buffer_sig, buffer_rev = visit.buffer_rev, scope_mismatch = mismatch or nil,
    arrival = visit.tick, tick = tick, loaded = Rail.sorted(loaded), unloaded = Rail.sorted(unloaded) }
  history.next = history.next % RETAIN + 1
end

function Rail.on_state(e)
  local force_data = ForceScope.data()
  local s, train = force_data.cell_rail, e.train
  if not s or (not next(s.stops) and not next(s.visits)) or not train.valid then return end
  local id, station = train.id, train.station
  local visit = s.visits[id]
  if train.manual_mode or not train.front_stock or train.front_stock.force ~= ForceScope.force() then s.visits[id] = nil; return end
  if train.state == defines.train_state.wait_station and station then
    local unit = station.unit_number
    if visit and visit.stop ~= unit then
      -- A different physical arrival confirms the previous departure. Its
      -- last stop-side snapshot was taken before this stop could exchange cargo.
      local previous = s.stops[visit.stop]
      if visit.exit and previous and Rail.live_stop(previous.stop, previous.surface) then
        record(s, visit, visit.exit, visit.exit_tick)
      end
      s.visits[id], visit = nil, nil
    end
    local owner = not visit and s.stops[unit]
    if owner and Rail.live_stop(owner.stop, owner.surface) == station then
      local front = train.front_stock
      if front then
        local ends = { [front.unit_number] = front.position }
        local back = train.back_stock
        if back then ends[back.unit_number] = back.position end
        -- Keep the last actual berthing positions so the planner can inspect
        -- today's handling equipment between visits, without polling the map.
        local slots, loaders = {}, {}
        for _, wagon in ipairs(train.carriages) do
          if wagon.type == "cargo-wagon" or wagon.type == "fluid-wagon" then
            local box = wagon.bounding_box
            slots[wagon.unit_number] = box
            if wagon.type == "cargo-wagon" and next(owner.stop.buffers or {}) then
              local area = {{box.left_top.x - 8, box.left_top.y - 8}, {box.right_bottom.x + 8, box.right_bottom.y + 8}}
              for _, loader in pairs(station.surface.find_entities_filtered {
                type = {"loader", "loader-1x1"}, force = station.force, area = area,
              }) do
                if loader.loader_container == wagon then Loader.remember(loaders, loader, wagon) end
              end
            end
          end
        end
        owner.stop.berth = {train = train, slots = slots, loaders = loaders, direction = station.direction, position = station.position}
        if next(owner.stop.buffers or {}) then Handoff.remember_pumps(owner.stop.berth, station) end
        update_buffer_revision(s, owner, owner)
        s.visits[id] = { train = train, stop = unit, ends = ends,
          surface_index = owner.surface, has_buffers = owner.buffer_sig ~= nil,
          buffer_sig = owner.buffer_sig, buffer_rev = owner.buffer_rev,
          tick = e.tick or game.tick, cargo = cargo(train) }
      end
    elseif visit then
      visit.exit, visit.exit_tick = nil, nil
    end
  elseif visit and e.old_state == defines.train_state.wait_station then
    local owner = s.stops[visit.stop]
    local stop = owner and Rail.live_stop(owner.stop, owner.surface)
    local berth = stop and owner.stop.berth
    if berth and berth.train == train and next(owner.stop.buffers or {}) then Handoff.remember_pumps(berth, stop) end
    visit.exit, visit.exit_tick = cargo(train), e.tick or game.tick
  end
end

function Rail.on_train_created(e)
  local force_data = ForceScope.data()
  local s = force_data.cell_rail
  if not s then return end
  if e.old_train_id_1 then s.visits[e.old_train_id_1] = nil end
  if e.old_train_id_2 then s.visits[e.old_train_id_2] = nil end
end

function Rail.on_tick(tick)
  local force_data = ForceScope.data()
  local s = force_data.cell_rail
  if s and s.clones and tick % CLONE_GRACE_TICKS == 0 then
    for unit, copies in pairs(s.clones) do
      for surface, copy in pairs(copies) do
        if tick - copy.tick > CLONE_GRACE_TICKS or not copy.entity.valid then copies[surface] = nil end
      end
      if not next(copies) then s.clones[unit] = nil end
    end
    if not next(s.clones) then s.clones = nil end
  end
  if not s or tick % 10 ~= 0 or not next(s.visits) then return end
  for id, visit in pairs(s.visits) do
    local train, owner = visit.train, s.stops[visit.stop]
    local front = train.valid and train.front_stock
    local station = owner and Rail.live_stop(owner.stop, owner.surface)
    local origin = front and (visit.ends and visit.ends[front.unit_number] or visit.front == front.unit_number and visit.position)
    if not origin or front.force ~= ForceScope.force() or not station or front.surface ~= station.surface or train.manual_mode then
      s.visits[id] = nil
    elseif train.station == station and train.state == defines.train_state.wait_station
      and (tick / 10 - id) % 6 == 0 then
      local berth = owner.stop.berth
      if berth and berth.train == train and next(owner.stop.buffers or {}) then Handoff.remember_pumps(berth, station) end
    elseif visit.exit and train.station ~= station and train.speed ~= 0 then
      local x, y = front.position.x - origin.x, front.position.y - origin.y
      if x * x + y * y >= DEPARTURE_DISTANCE_SQUARED then
        record(s, visit, cargo(train), tick)
        s.visits[id] = nil
      end
    end
  end
end

-- The full catalog can use every stop's visits even when cadence is filtered.
function Rail.read_history(stops, from_tick, truncation_stop)
  local force_data = ForceScope.data()
  local s, rows, truncated = force_data.cell_rail, {}, false
  if not s then return rows, truncated end
  for unit in pairs(stops) do
    local history = s.history[unit]
    if history then
      if (not truncation_stop or unit == truncation_stop) and history.lost_tick and history.lost_tick >= from_tick then
        truncated = true
      end
      for _, row in pairs(history.rows) do if row.tick >= from_tick then rows[#rows + 1] = row end end
    end
  end
  for id, visit in pairs(s.visits) do
    if stops[visit.stop] and visit.train.valid then
      rows[#rows + 1] = { stop = visit.stop, train = id, arrival = visit.tick, tick = visit.tick, pending = true }
    end
  end
  table.sort(rows, function(a, b)
    if a.tick ~= b.tick then return a.tick > b.tick end
    return (a.id or -a.train) > (b.id or -b.train)
  end)
  return rows, truncated
end

function Rail.summary(unit, from_tick)
  local rows, truncated = Rail.read_history({[unit] = true}, from_tick)
  local loaded, unloaded = {}, {}
  for _, row in ipairs(rows) do
    if not row.pending then
      for _, item in ipairs(row.loaded) do add(loaded, item.kind, item.name, item.quality, item.count) end
      for _, item in ipairs(row.unloaded) do add(unloaded, item.kind, item.name, item.quality, item.count) end
    end
  end
  return Rail.sorted(loaded), Rail.sorted(unloaded), truncated
end

function Rail.cargo_directions(unit)
  local rail = ForceScope.data().cell_rail
  local history = rail and rail.history[unit]
  local directions = {}
  if not history then return directions end
  local function observe(items, role)
    for _, item in ipairs(items) do
      local key = item.kind .. "/" .. item.name
      local previous = directions[key]
      directions[key] = (previous == nil or previous == role) and role or false
    end
  end
  for _, visit in pairs(history.rows) do
    observe(visit.unloaded, "import")
    observe(visit.loaded, "export")
  end
  return directions
end

local function scheduled_surfaces(surface, force)
  local allowed = {[surface.index] = true}
  local se, name = "space-exploration", "se-space-elevator"
  if not (script and script.active_mods and script.active_mods[se]
    and prototypes.entity and prototypes.entity[name]) then return allowed end
  local interfaces = remote and remote.interfaces
  local api = interfaces and interfaces[se]
  if not (api and api.get_space_elevator_info) then return allowed end
  for _, elevator in ipairs(surface.find_entities_filtered { name = name, force = force }) do
    local ok, info = pcall(remote.call, se, "get_space_elevator_info", { unit_number = elevator.unit_number })
    if ok and type(info) == "table" and info.constructed and info.main == elevator then
      local opposite = info.opposite
      if opposite and opposite.valid and opposite.name == name and opposite.force == force then
        allowed[opposite.surface.index] = true
      end
    end
  end
  return allowed
end

-- Each lookup is shared by the stops on one surface and force for this refresh.
function Rail.scheduled_lookup()
  local allowed
  return function(station)
    local force = station.force
    allowed = allowed or scheduled_surfaces(station.surface, force)
    local scheduled = {}
    for _, train in ipairs(station.get_train_stop_trains()) do
      local front = train.valid and train.front_stock
      if front and front.valid and front.force == force and allowed[front.surface.index] then
        scheduled[#scheduled + 1] = train
      end
    end
    return scheduled
  end
end

function Rail.traffic(stops, surface, force, selected_stop)
  local status, targets = {}, {}
  local lookup = Rail.scheduled_lookup()
  for unit, stop in pairs(stops) do
    local entity = Rail.live_stop(stop, surface)
    local entry = { headed = {}, scheduled = 0 }
    status[unit] = entry
    if entity then
      targets[entity.unit_number] = entry
      local scheduled = lookup(entity)
      entry.scheduled = #scheduled
      if unit == selected_stop then
        table.sort(scheduled, function(a, b) return a.id < b.id end)
        entry.scheduled_trains = scheduled
      end
      entry.stopped = entity.get_stopped_train()
      local limit = entity.trains_limit
      if type(limit) == "number" and limit < 4294967295 then entry.limit = limit end
    end
  end
  if next(targets) then
    for _, train in ipairs(game.train_manager.get_trains { surface = surface, force = force }) do
      local destination = train.has_path and train.path_end_stop
      local entry = destination and destination.valid and targets[destination.unit_number]
      if entry and train.station ~= destination and train ~= entry.stopped then entry.headed[#entry.headed + 1] = train end
    end
    for _, entry in pairs(targets) do table.sort(entry.headed, function(a, b) return a.id < b.id end) end
  end
  return status
end

return Rail
