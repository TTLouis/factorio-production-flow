local ForceScope = require("scripts.force_scope")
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
  if not u or s.entities[u] then return end
  s.entities[u] = e
  s.list[#s.list+1] = u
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
  s.batch = {start=tick, discover=discover, dcursor=1, cursor=1, limit=#s.list, s={}, tanks={}, reads=0}
end

local function read_entity(batch, entity)
  local kind = entity.type
  if kind == "storage-tank" then
    if not batch.tanks then return end
    local index = entity.surface_index or entity.surface.index
    local totals = batch.tanks[index] or {}; batch.tanks[index] = totals
    for name, amount in pairs(entity.get_fluid_contents()) do
      local key = "fluid/" .. name
      totals[key] = (totals[key] or 0) + amount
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
    for _, item in pairs(inventory.get_contents()) do
      local key = "item/" .. item.name
      totals[key] = (totals[key] or 0) + item.count
    end
    return true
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
        if read_entity(b, e) then b.reads = b.reads + 1 end
      elseif storage.force_production then
        local owner = ForceScope.team(e.force)
        if owner and not owner.chest_stock.entities[u] then ForceScope.run(e.force, C.add, e) end
      end
      b.cursor = b.cursor+1
    end
  end
  if b.cursor > b.limit then
    local h = force_data.stock
    h[#h+1] = {tick=tick, start=b.start, s=b.s, tanks=b.tanks}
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
