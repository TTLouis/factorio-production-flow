local ForceScope = require("scripts.force_scope")
local Rail = require("scripts.cell_rail")
-- Physical storage and cargo buffers. Bounded reads; publish complete scans only.
local C = {}
C.TYPES = {"container", "logistic-container", "temporary-container", "cargo-landing-pad", "space-platform-hub", "rocket-silo", "cargo-pod", "storage-tank"}
local INVENTORY={container="chest",["logistic-container"]="chest",["temporary-container"]="chest",["cargo-landing-pad"]="cargo_landing_pad_main",
  ["space-platform-hub"]="hub_main",["rocket-silo"]="rocket_silo_attached_cargo_unit",["cargo-pod"]="cargo_unit"}
C.PER_TICK = 32
local function state() return ForceScope.data().chest_stock end

function C.interval()
  local setting=settings.global["ssk-stock-scan-minutes"]
  return math.max(1,setting and setting.value or 5)*3600
end

function C.reschedule()
  local force_data = ForceScope.data()
  local s=state()
  if s.batch then return end -- The new cooldown applies when the active scan finishes.
  local h=force_data.stock or {};local last=h[#h]
  s.next_tick=last and last.tick+C.interval() or 0
end

function C.init()
  local force_data = ForceScope.data()
  if force_data.stock_basis ~= "physical-storage-v2" then
    force_data.stock, force_data.chest_stock = {}, nil
    force_data.stock_basis = "physical-storage-v2"
  end
  force_data.chest_stock = force_data.chest_stock or {list={}, entities={}, next_tick=0}
end

function C.add(e)
  if not (e and e.valid) then return end
  local kind = e.type
  if kind ~= "storage-tank" and not INVENTORY[kind] then return end
  local team = ForceScope.data().force
  if team and e.force ~= team then return end
  local s, u = state(), e.unit_number
  if not s or not u or s.entities[u] then return end
  s.entities[u] = e
  s.list[#s.list+1] = u
end

function C.refresh_cell_buffers(records, ids)
  Rail.refresh_buffer_revisions()
  local data = ForceScope.data()
  local stops = data.cell_rail and data.cell_rail.stops or {}
  local units, cells, by_cell, scopes, fingerprints = {}, {}, {}, {}, {}
  if not ids then
    ids = {}
    for id in pairs(records) do ids[#ids + 1] = id end
    table.sort(ids)
  end
  for _, id in ipairs(ids) do
    local record = records[id]
    for unit in pairs(record.stops or {}) do
      local stop = stops[unit]
      if stop and stop.cell == id then
        local owner = id
        while owner and records[owner] do
          local revisions = fingerprints[owner] or {}
          fingerprints[owner] = revisions
          revisions[stop.buffer_rev] = true
          owner = records[owner].parent_id
        end
      end
    end
    for unit, entity in pairs(Rail.linked_buffers(record, {})) do
      local owners = units[unit] or {}
      units[unit] = owners
      C.add(entity)
      local owner = id
      while owner and records[owner] and not owners[owner] do
        owners[owner], cells[owner] = true, true
        by_cell[owner] = by_cell[owner] or {}
        by_cell[owner][unit] = true
        owner = records[owner].parent_id
      end
    end
  end
  for unit, owners in pairs(units) do
    local sorted = {}
    for id in pairs(owners) do sorted[#sorted + 1] = id end
    table.sort(sorted)
    units[unit] = sorted
  end
  for id, buffers in pairs(by_cell) do scopes[id] = Rail.buffer_signature(buffers) end
  local previous = data.cell_buffer_states or {}
  local states = {}
  for _, id in ipairs(ids) do
    local record, old = records[id], previous[id]
    local links = Rail.buffer_signature(fingerprints[id] or {})
    local scope, surface, parent = scopes[id], record.surface_index, record.parent_id
    local rev = old and old.rev
    if not old or old.scope ~= scope or old.surface ~= surface or old.links ~= links or old.parent ~= parent then
      data.cell_buffer_revision = (data.cell_buffer_revision or 0) + 1
      rev = data.cell_buffer_revision
    end
    states[id] = {scope=scope, surface=surface, links=links, parent=parent, rev=rev}
  end
  data.cell_buffer_states = states
  data.cell_buffer_units, data.cell_buffer_cells, data.cell_buffer_scopes = units, cells, scopes
end

function C.purge_cells(removed)
  local function purge(scan)
    if not scan.cells then return end
    for id in pairs(removed) do
      scan.cells[id] = nil
      if scan.cell_scopes then scan.cell_scopes[id] = nil end
      if scan.cell_scope_revs then scan.cell_scope_revs[id] = nil end
      if scan.cell_surfaces then scan.cell_surfaces[id] = nil end
      if scan.expected_cells then scan.expected_cells[id] = nil end
    end
  end
  for _, scan in ipairs(ForceScope.data().stock or {}) do purge(scan) end
  local s = state()
  if s and s.batch then
    purge(s.batch)
    if not s.batch.cells then s.batch.cell_buffers = nil end
  end
end

function C.rescan()
  local force_data = ForceScope.data()
  force_data.chest_stock = {list={}, entities={}, next_tick=0, tanks_indexed=true}
  for _, surface in pairs(game.surfaces) do
    for _, e in pairs(surface.find_entities_filtered{type=C.TYPES,force=force_data.force}) do C.add(e) end
  end
end

function C.on_surface_deleted(index)
  local force_data = ForceScope.data()
  for _, snapshot in ipairs(force_data.stock or {}) do
    snapshot.s[index] = nil
    if snapshot.tanks then snapshot.tanks[index] = nil end
  end
  local s = state()
  if not s then return end
  local batch = s.batch
  if batch and batch.discover then
    local discover, dcursor = {}, 1
    for i, sidx in ipairs(batch.discover) do
      if sidx ~= index then
        discover[#discover + 1] = sidx
        if i < (batch.dcursor or 1) then dcursor = dcursor + 1 end
      end
    end
    batch.discover, batch.dcursor = discover, dcursor
  end
  local list, cursor, limit = {}, 1, 0
  for i, unit in ipairs(s.list) do
    local entity = s.entities[unit]
    local entity_surface = entity and entity.valid and (entity.surface_index or (entity.surface and entity.surface.index))
    if entity_surface == index then
      s.entities[unit] = nil
    else
      list[#list + 1] = unit
      if batch and i < batch.cursor then cursor = cursor + 1 end
      if batch and i <= batch.limit then limit = limit + 1 end
    end
  end
  s.list = list
  if batch then
    batch.cursor, batch.limit, batch.s[index] = cursor, limit, nil
    if batch.tanks then batch.tanks[index] = nil end
  end
end

local function discover_surface(surface_index, batch, player_force, check_se)
  local surface = game.surfaces[surface_index]
  if not surface or surface.valid == false then return end
  batch.s[surface_index] = batch.s[surface_index] or {}
  if batch.tanks then
    batch.tanks[surface_index] = batch.tanks[surface_index] or {}
    -- Mods can create tanks without raising a build event. Reconcile them
    -- before fixing this scan's registry limit, just like cargo pods.
    for _, tank in ipairs(surface.find_entities_filtered{type="storage-tank", force=player_force}) do C.add(tank) end
  end
  -- Engine-created pods do not raise the normal entity-built events. Cargo
  -- waiting at a platform hatch has already left hub_main, but has not yet
  -- dispatched. Discover it before fixing this scan's bounded registry.
  for _, pod in pairs(surface.find_entities_filtered{type="cargo-pod", force=player_force}) do C.add(pod) end
  -- SE creates surviving padless cargo containers without a built event.
  -- Read the public entity prototype/inventory; this is physical stock,
  -- never an inferred received-shipment manifest.
  if check_se then
    for _, pod in pairs(surface.find_entities_filtered{name="se-cargo-rocket-cargo-pod", force=player_force}) do C.add(pod) end
  end
end

function C.request(tick)
  local s = state()
  -- Finish an old item-only batch, then index tanks without waiting for its cooldown.
  if s.batch or (s.tanks_indexed and tick < s.next_tick) then return end
  local discover = {}
  for _, surface in pairs(game.surfaces) do
    if surface.valid ~= false then discover[#discover + 1] = surface.index end
  end
  table.sort(discover)
  local data = ForceScope.data()
  if data.production_cells then C.refresh_cell_buffers(data.production_cells.records) end
  local batch = {start=tick, discover=discover, dcursor=1, cursor=1, limit=#s.list, s={}, tanks={}, reads=0,
    cells={}, expected_cells={}, expected_units={}, read_units={}, cell_buffers=data.cell_buffer_units}
  local player_force = ForceScope.force()
  for id, cell in pairs(data.cell_buffer_states or {}) do
    if cell.scope then
      batch.expected_cells[id] = {scope=cell.scope, surface=cell.surface, rev=cell.rev, units={}}
      batch.cells[id] = {}
    end
  end
  for unit, owners in pairs(batch.cell_buffers or {}) do
    local entity = s.entities[unit]
    batch.expected_units[unit] = {surface=entity.surface_index or entity.surface.index, force=player_force.index}
    for _, id in ipairs(owners) do batch.expected_cells[id].units[unit] = true end
  end
  s.batch = batch
end

local function add_cell_amount(cells, cids, key, amount)
  for _, id in ipairs(cids) do
    local totals = cells[id]
    if totals then totals[key] = (totals[key] or 0) + amount end
  end
end

local function read_entity(batch, entity, cids)
  local kind = entity.type
  if kind == "storage-tank" then
    if not batch.tanks then return end
    local index = entity.surface_index or entity.surface.index
    local totals = batch.tanks[index] or {}; batch.tanks[index] = totals
    local contents = entity.get_fluid_contents()
    for name, amount in pairs(contents) do
      local key = "fluid/" .. name
      totals[key] = (totals[key] or 0) + amount
    end
    if cids then
      for name, amount in pairs(contents) do add_cell_amount(batch.cells, cids, "fluid/" .. name, amount) end
    end
    return true
  end
  if kind == "cargo-pod" then
    local origin = entity.cargo_pod_origin
    if entity.cargo_pod_state ~= "awaiting_launch" or not origin or not origin.valid
      or (origin.type ~= "space-platform-hub" and origin.type ~= "cargo-landing-pad") then return end
  end
  local id = defines.inventory[INVENTORY[kind]]
  local inventory = id and entity.get_inventory(id)
  if inventory and inventory.valid then
    local index = entity.surface_index or entity.surface.index
    local totals = batch.s[index] or {}; batch.s[index] = totals
    local contents = inventory.get_contents()
    for _, item in pairs(contents) do
      local key = "item/" .. item.name
      totals[key] = (totals[key] or 0) + item.count
    end
    -- Only revisit the returned contents for linked entities. The ordinary
    -- per-stack loop stays unchanged and each inventory is read once.
    if cids then
      for _, item in pairs(contents) do add_cell_amount(batch.cells, cids, "item/" .. item.name, item.count) end
    end
    return true
  end
end

local function matches_buffer(entity, expected, force)
  return entity and entity.valid and entity.force == force and force.index == expected.force
    and (entity.surface_index or entity.surface.index) == expected.surface
end

local function publish_cells(batch, entities, data, force, scan)
  if not batch.expected_cells then return end
  if data.production_cells then C.refresh_cell_buffers(data.production_cells.records) end
  scan.cells, scan.cell_scopes, scan.cell_scope_revs, scan.cell_surfaces = {}, {}, {}, {}
  for id, expected in pairs(batch.expected_cells) do
    local live = data.production_cells and data.cell_buffer_states[id]
    local complete = live and live.surface == expected.surface and live.scope == expected.scope
      and live.rev == expected.rev
    if complete then
      for unit in pairs(expected.units) do
        if not batch.read_units[unit] or not matches_buffer(entities[unit], batch.expected_units[unit], force) then
          complete = false
          break
        end
      end
    end
    if complete then
      scan.cells[id], scan.cell_scopes[id] = batch.cells[id], expected.scope
      scan.cell_scope_revs[id], scan.cell_surfaces[id] = expected.rev, expected.surface
    end
  end
end

function C.tick(tick)
  local force_data = ForceScope.data()
  local s = state()
  C.request(tick)
  local b = s.batch
  if not b then return end
  local player_force = ForceScope.force()
  if b.discover then
    local total = #b.discover
    if b.dcursor <= total then
      local check_se = script and script.active_mods and script.active_mods["space-exploration"]
        and prototypes.entity and prototypes.entity["se-cargo-rocket-cargo-pod"] ~= nil
      discover_surface(b.discover[b.dcursor], b, player_force, check_se)
      b.dcursor = b.dcursor + 1
    end
    if b.dcursor > total then
      b.discover, b.dcursor = nil, nil
      b.limit = #s.list
      if b.tanks then s.tanks_indexed = true end
    end
    -- Spread multi-surface discovery (1 surface/tick) to avoid megabase stalls;
    -- single-surface maps still read their first batch in the same tick.
    if b.discover or total > 1 then return end
  end
  local cell_buffers = b.cell_buffers
  for _=1,C.PER_TICK do
    if b.cursor > b.limit then break end
    local u = s.list[b.cursor]
    local e = s.entities[u]
    if not (e and e.valid) or (force_data.force and e.force ~= player_force) then
      -- Keep new entries (after limit) outside this scan, without a full-list compaction.
      local n = #s.list
      s.entities[u] = nil
      s.list[b.cursor] = s.list[b.limit]
      s.list[b.limit] = s.list[n]
      s.list[n] = nil
      b.limit = b.limit-1
    else
      if e.force == player_force then
        local expected = b.expected_units and b.expected_units[u]
        local linked = expected and matches_buffer(e, expected, player_force)
        if read_entity(b, e, linked and cell_buffers[u] or nil) then
          b.reads = b.reads + 1
          if linked then b.read_units[u] = true end
        end
      elseif storage.force_production then
        local owner = ForceScope.team(e.force)
        if owner and not owner.chest_stock.entities[u] then ForceScope.run(e.force, C.add, e) end
      end
      b.cursor = b.cursor+1
    end
  end
  if b.cursor > b.limit then
    local h = force_data.stock
    local scan = {tick=tick, start=b.start, s=b.s, tanks=b.tanks}
    publish_cells(b, s.entities, force_data, player_force, scan)
    h[#h+1] = scan
    while #h>7 do table.remove(h,1) end
    s.last = {ticks=tick-b.start+1, reads=b.reads, tick=tick}
    s.next_tick, s.batch = tick+C.interval(), nil
  end
end

function C.known(sidx, kind)
  local force_data = ForceScope.data()
  local h = force_data.stock or {}
  local last = h[#h]
  if not last then return false end
  local samples = last.s
  if kind == "fluid" then samples = last.tanks end
  return samples ~= nil and (not sidx or samples[sidx] ~= nil)
end

function C.status()
  local force_data = ForceScope.data()
  local s = state()
  local h=force_data.stock or {};local snapshot=h[#h]
  return {tracked=#s.list, per_tick=C.PER_TICK, interval=C.interval(), updated_tick=snapshot and snapshot.tick,
          last=s.last, active=s.batch~=nil}
end

return C
