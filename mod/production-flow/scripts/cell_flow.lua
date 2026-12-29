local ForceScope = require("scripts.force_scope")
local Cells = require("scripts.cells")
local PowerFlow = require("scripts.cell_power_flow")
local ElectricityBalance = require("scripts.electricity_balance")
local MachineRate = require("scripts.cell_rate_machine")
local Capacity = require("scripts.cell_capacity")
local FluidFuel = require("scripts.fluid_fuel")
local Electricity = require("scripts.electricity")
local Ratio = require("scripts.cell_ratio")
local Sampler = require("scripts.sampler")
local Loc = require("scripts.locale")
local Selection = require("shared.cell_selection")

local Flow = {}

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

function Flow.records()
  local force_data = ForceScope.data()
  return force_data.production_cells and force_data.production_cells.records or {}
end

-- Production order. A cell is in stage 1 unless another cell on its surface
-- makes one of its inputs; then it comes one stage after the latest such cell.
-- Smelting therefore precedes casting, which precedes the cells using the
-- castings. Cells feeding each other in a loop are ordered by creation: the
-- oldest waiting cell is placed first.
function Flow.stages(ids, records, port_overrides)
  local makers, ports = {}, {}
  for _, id in ipairs(ids) do
    local record = records[id]
    ports[id] = port_overrides and port_overrides[id] or Cells.boundary(record)
    for key in pairs(ports[id].outputs) do
      local where = record.surface_index .. "|" .. key
      makers[where] = makers[where] or {}
      table.insert(makers[where], id)
    end
  end
  local feeds, fanout = {}, {}
  for _, id in ipairs(ids) do
    feeds[id], fanout[id] = {}, 0
    for key in pairs(ports[id].inputs) do
      for _, maker in ipairs(makers[records[id].surface_index .. "|" .. key] or {}) do
        if maker ~= id then feeds[id][maker] = true end
      end
    end
  end
  for _, id in ipairs(ids) do
    for maker in pairs(feeds[id]) do
      fanout[maker] = (fanout[maker] or 0) + 1
    end
  end
  local stage, waiting = {}, #ids
  while waiting > 0 do
    local placed = false
    for _, id in ipairs(ids) do
      if not stage[id] then
        local ready, at = true, 1
        for maker in pairs(feeds[id]) do
          if not stage[maker] then ready = false; break end
          at = math.max(at, stage[maker] + 1)
        end
        if ready then stage[id], waiting, placed = at, waiting - 1, true end
      end
    end
    if not placed then
      -- Break cycles by placing the cell with the widest downstream fanout
      -- first (fewest unplaced feeders, then creation order as tie-breakers).
      local best, best_fanout, best_waiting
      for _, id in ipairs(ids) do
        if not stage[id] then
          local unplaced = 0
          for maker in pairs(feeds[id]) do
            if not stage[maker] then unplaced = unplaced + 1 end
          end
          local f = fanout[id] or 0
          if not best or f > best_fanout or (f == best_fanout and unplaced < best_waiting) then
            best, best_fanout, best_waiting = id, f, unplaced
          end
        end
      end
      local at = 1
      for maker in pairs(feeds[best]) do
        if stage[maker] then at = math.max(at, stage[maker] + 1) end
      end
      stage[best], waiting = at, waiting - 1
    end
  end
  return stage
end

---@param surface_index integer? Only cells on this surface.
function Flow.scope_ids(surface_index, scope)
  local records, ids = Flow.records(), {}
  for _, id in ipairs(sorted_keys(records)) do
    if records[id].parent_id == scope and (not surface_index or records[id].surface_index == surface_index) then
      ids[#ids + 1] = id
    end
  end
  return ids
end

function Flow.order_ids(ids, stage)
  table.sort(ids, function(a, b)
    if stage[a] ~= stage[b] then return stage[a] < stage[b] end
    return a < b
  end)
end

---@return integer[] ids In production order, then by creation.
---@return table<integer, integer> stage
function Flow.ids(surface_index, scope)
  local ids = Flow.scope_ids(surface_index, scope)
  local stage = Flow.stages(ids, Flow.records())
  Flow.order_ids(ids, stage)
  return ids, stage
end

-- Measured: crafts the sampler attributed to the cell over the period.
function Flow.measured_rates(record, period, exclusive, since, pre_sources, pre_period_start, pre_end_tick)
  local recipes, seconds, requested = Sampler.cell_rates(record.id, record.surface_index, period,
    math.max(record.since or 0, since or 0), exclusive, pre_sources, pre_period_start, pre_end_tick)
  local rates = {}
  for name, rate in pairs(recipes) do
    if storage.graph.recipes[name] then
      rates[name] = { normal = rate.normal_cps, bonus = math.max(0, rate.cps - rate.normal_cps) }
    end
  end
  return rates, seconds, requested
end

-- Signed external rates, after subtracting production used inside the cell.
function Flow.boundary_rates(record, mode, period, ports)
  local members = Cells.members(record)
  if mode == "capacity" then
    return MachineRate.net(record, members, ports)
  end
  local rates, seconds = Flow.measured_rates(record, period, false)
  if seconds <= 0 then return nil, seconds end
  local net = {}
  Capacity.flows(rates,
    function(_, key, amount) net[key] = (net[key] or 0) - amount end,
    function(_, key, amount) net[key] = (net[key] or 0) + amount end)
  -- Craft counters do not measure fuel burned. Avoid reporting zero demand or
  -- a known surplus for a boundary fuel that a member could have consumed.
  local burners = Capacity.fuel_index()
  local categories, fluid_sources = {}, {}
  for _, member in pairs(members) do
    local burner = burners[member.name]
    for category in pairs(burner and burner.fuel_categories or {}) do categories[category] = true end
    if burner and burner.fluid then fluid_sources[#fluid_sources + 1] = member.prototype.fluid_energy_source_prototype end
  end
  if next(categories) or #fluid_sources > 0 then
    for _, side in ipairs(Cells.SIDES) do
      for key in pairs(ports[side]) do
        local item = key:sub(1, 5) == "item/" and prototypes.item[key:sub(6)]
        for _, category in ipairs(item and item.fuel_categories or {}) do
          if categories[category] then net[key] = false; break end
        end
        for _, source in ipairs(fluid_sources) do
          if FluidFuel.compatible(source, key) then net[key] = false; break end
        end
      end
    end
  end
  return net, seconds
end

function Flow.capacity_warning(meta)
  if not meta or meta.status == "ok" then return nil end
  if meta.reason == "complex" then return Loc("cells-rate-complex") end
  if meta.reason == "infeasible" then return Loc("cells-rate-infeasible") end
  if meta.reason == "unbounded" then return Loc("cells-rate-unbounded") end
  return Loc("cells-rate-numerical")
end

-- Share of capacity in use, weighted by crafting time so recipes of different
-- lengths compare fairly. nil when the cell has no capacity.
local function utilisation(measured, capacity)
  local used, available = 0, 0
  local recipes = storage.graph.recipes
  for name, rate in pairs(capacity) do available = available + rate.normal * recipes[name].energy end
  for name, rate in pairs(measured) do
    if recipes[name] then used = used + rate.normal * recipes[name].energy end
  end
  if available <= 1e-9 then return nil end
  return used / available
end
Flow.utilisation = utilisation

local function percent(fraction)
  return Loc("cells-percent", string.format("%.0f", fraction * 100))
end
Flow.percent = percent

local function node(graph, key)
  local n = graph.nodes[key]
  if not n then
    n = { key = key, kind = key:match("^(%a+)/"), prod = 0, cons = 0, loops = {}, contrib = {} }
    graph.nodes[key] = n
  end
  return n
end

local function connect(graph, from, to, amount)
  if amount <= 1e-6 then return end
  local a, b = node(graph, from), node(graph, to)
  if a.kind ~= "recipe" then a.cons = a.cons + amount end
  if b.kind ~= "recipe" then
    b.prod = b.prod + amount
    if not b.power_flow then b.contrib[#b.contrib + 1] = { rate = amount, via = {from} } end
  end
  local id = from .. ">" .. to
  local link = graph.links[id]
  if not link then
    link = { from = from, to = to, rate = 0, details = {} }
    graph.links[id] = link
  end
  link.rate = link.rate + amount
  return link
end

local function fmt(value)
  return string.format(value >= 100 and "%.0f" or value >= 10 and "%.1f" or "%.2f", value)
end

local function add_fuel(graph, fuels)
  graph.fuel_returns = {}
  for _, key in ipairs(sorted_keys(fuels)) do
    local users, demand = fuels[key], 0
    local recipes = sorted_keys(users)
    for _, name in ipairs(recipes) do demand = demand + users[name] end
    local material = graph.nodes[key]
    local available = material and (material.prod - material.cons) or 0
    local internal = demand > 0 and math.max(0, math.min(1, available / demand)) or 0
    local consumers = {}
    for _, name in ipairs(recipes) do
      local recipe, rate = "recipe/" .. name, users[name]
      if rate * internal > 1e-6 then
        consumers[#consumers + 1] = { key = recipe, rate = rate * internal }
        material.cons = material.cons + rate * internal
        material.loop_out = (material.loop_out or 0) + rate * internal
      end
      if rate * (1 - internal) > 1e-6 then
        local supply = node(graph, key .. "#cell-fuel-input")
        supply.group_key = key
        supply.note = Loc("cells-fuel-external")
        connect(graph, supply.key, recipe, rate * (1 - internal))
      end
    end
    if #consumers > 0 then
      material.note = Loc("cells-fuel-cold-start")
      graph.fuel_returns[#graph.fuel_returns + 1] = { key = key, consumers = consumers }
    end
  end
end

-- Trace the selected outputs upstream through ingredients and internal fuel.
-- A product used inside the cell gets a separate endpoint for its surplus.
local function trace_boundary(graph, ports)
  local pending, keep, upstream = {}, {}, {}
  local materials = {}
  for _, key in ipairs(sorted_keys(graph.nodes)) do
    local n = graph.nodes[key]
    if n.kind ~= "recipe" and (n.power_flow or not n.group_key) then
      local material = n.group_key or key
      materials[material] = materials[material] or {}
      local aliases = materials[material]
      aliases[#aliases + 1] = n
      -- Crafting and power stages have separate bars for a shared material.
      -- Match their surplus and shortage before applying external ports.
      local craft = n.power_flow and not n.plasma and graph.nodes[material]
      if craft then
        local incoming = math.min(craft.prod - craft.cons, n.used - n.made)
        local outgoing = math.min(n.made - n.used, craft.cons - craft.prod)
        if incoming > 1e-6 then PowerFlow.bridge(graph, craft, n, incoming) end
        if outgoing > 1e-6 then PowerFlow.bridge(graph, n, craft, outgoing) end
      end
    end
  end
  local function require_node(key)
    if not keep[key] then
      keep[key] = true
      pending[#pending + 1] = key
    end
  end
  local function depends_on(to, from)
    upstream[to] = upstream[to] or {}
    upstream[to][#upstream[to] + 1] = from
  end
  for _, key in ipairs(sorted_keys(ports.outputs)) do
    for _, material in ipairs(materials[key] or {}) do
      if material.prod > 0 then
        require_node(material.key)
        if material.cons <= 0 then
          material.cell_output = true
        elseif material.power_flow then
          local output = PowerFlow.export(graph, material)
          if output then require_node(output) end
        else
          local output = node(graph, key .. "#cell-output")
          output.group_key, output.cell_output = key, true
          connect(graph, key, output.key, material.prod - material.cons)
          require_node(output.key)
        end
      end
    end
  end
  -- A chosen input can supplement in-cell production of the same material.
  for _, key in ipairs(sorted_keys(ports.inputs)) do
    for _, material in ipairs(materials[key] or {}) do
      if material.power_flow then
        if material.made > 0 then PowerFlow.import(graph, material) end
      elseif material.prod > 1e-6 and material.cons - material.prod > 1e-6 then
        local supply = node(graph, key .. "#cell-input")
        supply.group_key = key
        connect(graph, supply.key, key, material.cons - material.prod)
      end
    end
  end
  for id, link in pairs(graph.links) do
    local source = graph.nodes[link.from]
    if source.kind == "recipe" or source.prod > 1e-6 or (source.made or 0) > 0
      or source.required_power or ports.inputs[source.group_key or source.key] then
      depends_on(link.to, link.from)
    else
      graph.links[id] = nil
    end
  end
  for _, routes in ipairs({graph.fuel_returns or {}, graph.cell_returns or {}}) do
    for _, route in ipairs(routes) do
      for _, consumer in ipairs(route.consumers) do depends_on(consumer.key, route.key) end
    end
  end
  while #pending > 0 do
    for _, key in ipairs(upstream[table.remove(pending)] or {}) do require_node(key) end
  end
  for key in pairs(graph.nodes) do
    if not keep[key] then graph.nodes[key] = nil end
  end
  for id, link in pairs(graph.links) do
    if not (keep[link.from] and keep[link.to]) then graph.links[id] = nil end
  end
end

local function net_flows(rates, fuels)
  local net = {}
  Capacity.flows(rates,
    function(_, key, rate) net[key] = (net[key] or 0) - rate end,
    function(_, key, rate) net[key] = (net[key] or 0) + rate end)
  for key, users in pairs(fuels) do
    for _, rate in pairs(users) do net[key] = (net[key] or 0) - rate end
  end
  return net
end

---@param selected integer? Cell id; nil builds the All view.
---@param opts table? { mode = "measured"|"capacity", period = seconds, surface = index?, excluded = units? }
function Flow.build(selected, opts)
  opts = opts or {}
  local measured_mode = opts.mode ~= "capacity"
  local graph = { nodes = {}, links = {}, overlap = false, mode = measured_mode and "measured" or "capacity" }
  local records = Flow.records()
  -- An entry describes the top-level cell's owned members, even when it has children.
  local selected_ids = selected and not opts.excluded and Flow.scope_ids(opts.surface, selected)
  local parent_id = selected_ids and #selected_ids > 0 and selected or nil
  if selected and not parent_id then
    local record = records[selected]
    if not record then return graph end
    local members = Cells.members(record)
    for unit in pairs(opts.excluded or {}) do members[unit] = nil end
    local capacity, fuels = Capacity.rates(members, nil, record.ports and record.ports.inputs, not measured_mode)
    local rates = capacity
    if measured_mode then
      local seconds, requested
      local scope = Sampler.cell_history_scope(record)
      local sources, first, last = Sampler.rate_sources(scope ~= 0 and scope or nil, opts.period)
      rates, seconds, requested = Flow.measured_rates(record, opts.period, opts.excluded ~= nil, nil, sources, first, last)
      graph.seconds, graph.requested = seconds, requested
      graph.utilisation = utilisation(rates, capacity)
      graph.partial = next(members) ~= nil and seconds + 1 < requested
    end
    -- Recipe bar tooltips list these rates and the members running each recipe.
    graph.recipe_rates, graph.members = rates, members
    Capacity.flows(rates,
      function(recipe, key, rate) connect(graph, key, "recipe/" .. recipe, rate) end,
      function(recipe, key, rate) connect(graph, "recipe/" .. recipe, key, rate) end)
    if not measured_mode then
      add_fuel(graph, fuels)
      -- The Capacity view lists the cell's full-speed ratios beside the chart.
      graph.ratio = Ratio.compute(rates, storage.graph.recipes, fuels)
    end
    local power_members = Cells.power_members(record)
    if next(power_members) then
      local _, internal, grids = ElectricityBalance.cell_connections(record, nil, true)
      PowerFlow.add_graph(graph, power_members, record.ports and record.ports.inputs, true, opts.excluded, internal, grids)
      if graph.power_flow then graph.fit_if_readable = true end
    end
    local ports = record.ports
    if not ports and graph.power_flow then ports = Cells.boundary(record, members) end
    if ports then
      graph.choose_outputs = not next(ports.outputs)
      trace_boundary(graph, ports)
    end
    if graph.power_flow then PowerFlow.finish_graph(graph) end
    if measured_mode then
      for name, rate in pairs(rates) do
        local n = graph.nodes["recipe/" .. name]
        local full = capacity[name]
        if n then
          n.rate_line = full and full.normal > 1e-9
            and Loc("cells-recipe-utilisation", fmt(rate.normal), percent(rate.normal / full.normal))
            or Loc("cells-recipe-rate", fmt(rate.normal))
        end
      end
    end
    return graph
  end

  local job = Flow.start_overview(parent_id, opts, selected_ids and parent_id and selected_ids)
  job.immediate = true
  return Flow.step_overview(job, math.huge)
end

local MW = 1e6

local function overview_power_label(n, consumption)
  local port = PowerFlow.port(n.group_key)
  if port then
    n.rate_line = Electricity.watts(MW * math.max(n.prod, consumption or n.cons))
    n.tooltip = Loc.join(port.localised_name, "\n", n.rate_line)
  end
end

local function overview_power_link(n, link)
  if link and PowerFlow.port(n.group_key) then
    link.tooltip = Loc.join(n.caption, "\n", Electricity.watts(MW * link.rate, true))
  end
end

local function trim_parent(graph, parent)
  -- Keep internal transfers while limiting external imports and exports to
  -- the parent's chosen boundary. Separate input/output nodes may represent
  -- the same material when the production order contains a return.
  local materials = {}
  for _, id in ipairs(sorted_keys(graph.links)) do
    local link = graph.links[id]
    local from, to = graph.nodes[link.from], graph.nodes[link.to]
    local material = from.is_cell and to or from
    local key = material.group_key
    if key then
      local where = material.flow_scope or key
      local bucket = materials[where] or { key = key, made = {}, used = {}, production = 0, consumption = 0 }
      materials[where] = bucket
      if from.is_cell then
        bucket.made[#bucket.made + 1] = link
        bucket.production = bucket.production + link.rate
      else
        bucket.used[#bucket.used + 1] = link
        bucket.consumption = bucket.consumption + link.rate
      end
    end
  end
  for _, route in ipairs(graph.cell_returns or {}) do
    local material = graph.nodes[route.key]
    local bucket = materials[material.flow_scope or material.group_key]
    bucket.back = route.consumers
    for _, consumer in ipairs(route.consumers) do bucket.consumption = bucket.consumption + consumer.rate end
  end
  local ports = parent.ports
  for _, bucket in pairs(materials) do
    local key = bucket.key
    local function trim(links, factor)
      for _, link in ipairs(links) do
        local old = link.rate
        link.rate = old * factor
        local from, to = graph.nodes[link.from], graph.nodes[link.to]
        if not from.is_cell then from.cons = from.cons - (old - link.rate) end
        if not to.is_cell then to.prod = to.prod - (old - link.rate) end
        if link.rate <= 1e-6 then graph.links[link.from .. ">" .. link.to] = nil
        else overview_power_link(from.is_cell and to or from, link) end
      end
    end
    if not ports.outputs[key] and bucket.production > bucket.consumption then
      trim(bucket.made, bucket.consumption / bucket.production)
    end
    if not ports.inputs[key] and bucket.consumption > bucket.production then
      local factor = bucket.production / bucket.consumption
      trim(bucket.used, factor)
      for _, consumer in ipairs(bucket.back or {}) do consumer.rate = consumer.rate * factor end
      bucket.consumption = bucket.production
    end
  end
  for key, n in pairs(graph.nodes) do
    if not n.is_cell then
      if n.prod <= 1e-6 and n.cons <= 1e-6 then graph.nodes[key] = nil
      else overview_power_label(n, materials[n.flow_scope or n.group_key].consumption) end
    end
  end
end

-- Only the overview uses these continuations. They contain plain tables and
-- engine references so the job can be saved and resumed on every peer.
Flow.MEMBER_BUDGET = 320
local CELL_COST = 48

function Flow.start_overview(parent, opts, ids, stage)
  local scope = Flow.records()[parent or opts.scope]
  return { parent = parent, ids = ids or Flow.scope_ids(opts.surface, parent or opts.scope), tick = game.tick,
    force = ForceScope.force(),
    stage = stage, opts = opts, at = 1, phase = "members", seen = {}, shared = {}, assigned = {},
    rows = {}, ports = {}, entries = {}, sources = {}, grids = {}, since = scope and scope.since or 0,
    graph = { nodes = {}, links = {}, overlap = false, mode = opts.mode == "capacity" and "capacity" or "measured" } }
end

local function overview_sources(job, key)
  local source = job.sources[key]
  if not source then
    local bins, first, last
    if job.immediate then
      bins, first, last = Sampler.rate_sources(key ~= 0 and key or nil, job.opts.period, job.tick)
    else
      bins, first, last = Sampler.cell_rate_sources(key, job.opts.period, job.tick)
    end
    source = { bins = bins, first = first, last = last }
    job.sources[key] = source
  end
  return source
end

local function measured(job, record, exclusive)
  local source = overview_sources(job, Sampler.cell_history_scope(record))
  return Flow.measured_rates(record, job.opts.period, exclusive, job.since, source.bins, source.first, source.last)
end

local function collect_members(job, record, limit, is_parent)
  local scan = job.scan
  if not scan then
    scan = { members = {}, missing = 0, surface_index = record.surface_index }
    if next(record.power_members or {}) then scan.grid_scan = ElectricityBalance.start_cell_grid_scan(record) end
    job.scan = scan
  end
  local visit
  if is_parent and job.opts.consumer_draw then
    scan.power = scan.power or { consumer_count = 0, draw_w = 0 }
    visit = function(_, entity, is_power)
      if not is_power then Electricity.add_consumer(scan.power, entity) end
    end
  elseif not is_parent then
    visit = function(unit)
      if job.seen[unit] then
        job.shared[unit], job.assigned[unit], job.graph.overlap = true, nil, true
      else
        job.seen[unit] = true
        if job.parent then job.assigned[unit] = true end
      end
    end
  end
  if scan.grid_scan then
    local visit_member = visit
    visit = function(unit, entity, is_power)
      ElectricityBalance.collect_cell_grid_member(scan.grid_scan, unit, entity, not is_power)
      if visit_member then visit_member(unit, entity, is_power) end
    end
  end
  local done
  limit, done = Cells.step_members(record, scan, limit, visit)
  if done then
    if scan.grid_scan then
      job.grids = job.grids or {}
      local _, internal, grids = ElectricityBalance.finish_cell_grid_scan(scan.grid_scan, job.grids, true)
      scan.internal, scan.grid_by_unit, scan.grid_scan = internal, grids, nil
    end
    job.rows[record.id], job.scan = scan, nil
    if not job.parent or is_parent or next(scan.members) or next(scan.power_members or {}) then
      job.since = math.max(job.since, record.since or 0)
    end
  end
  return limit, done
end

local function collect_power_rates(job, row, limit, measured_mode, chosen, excluded)
  if not job.power_result then
    if not job.power_work then
      local parent = job.rows[job.parent]
      if parent and row ~= parent and parent.internal and next(parent.internal) then
        row.internal = row.internal or {}
        for unit in pairs(row.power_members or {}) do
          if parent.internal[unit] then row.internal[unit] = true end
        end
      end
      job.fusion_cache = job.fusion_cache or {}
      local grid_scope = job.grids[row.surface_index]
      job.power_work = PowerFlow.start_rates(row.power_members, measured_mode, chosen, excluded, row.internal,
        job.force, row.surface_index, row.grid_by_unit, job.fusion_cache, grid_scope and grid_scope.by_subnet)
    end
    limit, job.power_result = PowerFlow.step_rates(job.power_work, limit)
    if job.power_result then job.power_work = nil end
  end
  return limit, job.power_result
end

local function collect_legacy_ports(job, record, limit)
  local row = job.rows[record.id]
  local display = row.power_display_unit and row.power_members[row.power_display_unit]
  local display_power = { display and Selection.in_scope(display, job.force, record.surface_index) and display or nil }
  local needs_ports = not record.ports and record.id ~= job.parent
  if record.display_item == nil or needs_ports then
    local power
    if needs_ports then
      limit, power = collect_power_rates(job, row, limit, false)
      if not power then return limit, false end
    end
    local with_fuel = record.display_item == nil
    job.rate_work = job.rate_work or Capacity.start_rates(row.members, nil, record.ports and record.ports.inputs,
      with_fuel, job.force, record.surface_index)
    local rates, fuels
    limit, rates, fuels = Capacity.step_rates(job.rate_work, limit)
    if not rates then return limit, false end
    job.rate_work, job.power_result = nil, nil
    if record.display_item == nil then row.sprite = Cells.display_item(record, row.members, rates, fuels, display_power) end
    if needs_ports then job.ports[record.id] = Cells.boundary(record, row.members, rates, {}, power) end
  end
  if record.display_item ~= nil then row.sprite = Cells.display_item(record, nil, nil, nil, display_power) end
  return limit, true
end

local function overview_net(rates, fuels, power)
  local net = net_flows(rates, fuels)
  for key, amount in pairs(power.net) do
    if key ~= PowerFlow.electricity then net[key] = (net[key] or 0) + amount end
  end
  for _, id in ipairs(sorted_keys(power.plasma)) do
    local flow = power.plasma[id]
    net[flow.material] = (net[flow.material] or 0) - (flow.prod - flow.cons)
  end
  return net
end

local function add_overview_boundary(flows, key, amount, ports, scope)
  local scale = PowerFlow.port(key) and MW or 1
  local side = amount > 0 and "outputs" or "inputs"
  local allowed = not ports or ports[side][key]
    or key == PowerFlow.electricity and side == "inputs" and ports.inputs[key] ~= false
  if allowed and math.abs(amount) / scale > 1e-6 then
    flows[#flows + 1] = { key = key, amount = amount, scope = scope }
  end
end

local function add_overview_entry(job, record, capacity, fuels, power)
  local id, graph = record.id, job.graph
  local surface = game.surfaces[record.surface_index]
  if not surface then return end
  local rates, seconds, requested = capacity
  if graph.mode == "measured" then
    if id == job.parent then
      rates, seconds, requested = job.parent_rates, graph.seconds, graph.requested
    else
      rates, seconds, requested = measured(job, record, true)
      for name, rate in pairs(rates) do
        local remainder = job.parent_rates and job.parent_rates[name]
        if remainder then
          remainder.normal = math.max(0, remainder.normal - rate.normal)
          remainder.bonus = math.max(0, remainder.bonus - rate.bonus)
        end
      end
    end
    graph.requested = requested
    job.coverage = math.min(job.coverage or seconds, seconds)
    if seconds + 1 < requested then graph.newest = math.min(graph.newest or seconds, seconds) end
  end
  if id == job.parent then
    local has_production = false
    for _, rate in pairs(rates) do
      if rate.normal + rate.bonus > 1e-6 then has_production = true; break end
    end
    if not has_production then
      for _, amount in pairs(power.net) do
        if math.abs(amount) > 1e-6 then has_production = true; break end
      end
    end
    if not has_production then
      local out, supply = PowerFlow.electric_boundary(power)
      has_production = out > 1 or supply > 1
    end
    if not has_production then
      for _, flow in pairs(power.plasma) do
        if math.abs(flow.prod - flow.cons) > 1e-6 then has_production = true; break end
      end
    end
    if not has_production then return end
  end
  local cell = "recipe/cell-" .. id
  local n = node(graph, cell)
  n.caption, n.cell_name = Loc("cells-node-name", record.name), record.name
  n.sprite = job.rows[id].sprite or "entity/assembling-machine-1"
  n.context, n.tier, n.is_cell = surface.name, 2 * job.stage[id], true
  if graph.mode == "measured" then
    local used = utilisation(rates, capacity)
    if used then n.rate_line = Loc("cells-node-utilisation", percent(used)) end
    if seconds + 1 < requested then n.note = Loc("cells-node-measured-since", Sampler.duration(seconds)) end
  end
  local ports, flows = id ~= job.parent and (record.ports or next(job.rows[id].power_members or {}) and job.ports[id]), {}
  local net = overview_net(rates, fuels, power)
  for _, key in ipairs(sorted_keys(net)) do add_overview_boundary(flows, key, net[key], ports) end
  for _, group in ipairs(sorted_keys(power.electricity_by_grid)) do
    local row = power.electricity_by_grid[group]
    local scope = group:sub(1, 5) == "grid:" and group or ("cell:" .. id .. ":" .. group)
    add_overview_boundary(flows, PowerFlow.electricity, row.prod - row.cons, ports, scope)
  end
  for _, group in ipairs(sorted_keys(power.plasma)) do
    local row = power.plasma[group]
    local scope = group:match("@(.+)$")
    add_overview_boundary(flows, row.material, row.prod - row.cons, ports, scope)
  end
  job.entries[id] = { id = id, cell = cell, surface = surface, stage = job.stage[id], flows = flows }
end

local function collect_rates(job, record, limit, whole)
  local id, graph = record.id, job.graph
  local excluded = job.shared
  if id == job.parent then excluded = not whole and job.assigned or nil end
  local row = job.rows[id]
  local chosen = record.ports and record.ports.inputs
  local power
  if not whole then
    limit, power = collect_power_rates(job, row, limit, graph.mode == "measured", chosen, excluded)
    if not power then return limit, false end
  end
  job.rate_work = job.rate_work or Capacity.start_rates(row.members, excluded, chosen, graph.mode == "capacity",
    job.force, record.surface_index)
  local rates, fuels
  limit, rates, fuels = Capacity.step_rates(job.rate_work, limit)
  if rates then
    job.rate_work, job.power_result = nil, nil
    if whole then
      graph.ratio = Ratio.compute(rates, storage.graph.recipes, fuels)
    elseif id == job.parent then
      job.parent_capacity, job.parent_fuels, job.parent_power = rates, fuels, power
      local ports = { inputs = {}, outputs = {} }
      for key, amount in pairs(overview_net(rates, fuels, power)) do
        if amount < -1e-6 then ports.inputs[key] = true end
        if amount > 1e-6 then ports.outputs[key] = true end
      end
      local exported, imported = PowerFlow.electric_boundary(power)
      if exported > 1 then ports.outputs[PowerFlow.electricity] = true end
      if imported > 1 then ports.inputs[PowerFlow.electricity] = true end
      for _, flow in pairs(power.plasma) do
        if flow.prod - flow.cons > 1e-6 then ports.outputs[flow.material] = true end
        if flow.cons - flow.prod > 1e-6 then ports.inputs[flow.material] = true end
      end
      job.ports[id] = ports
      if graph.mode == "measured" then
        job.parent_rates, graph.seconds, graph.requested = measured(job, record, false)
        graph.partial = next(row.members) ~= nil and graph.seconds + 1 < graph.requested
      end
    else
      add_overview_entry(job, record, rates, fuels, power)
    end
  end
  return limit, rates ~= nil
end

function Flow.step_overview(job, limit)
  local records, parent = Flow.records(), job.parent
  local ids, graph = job.ids, job.graph
  if graph.mode == "measured" and job.opts.surface and #ids > 0 then overview_sources(job, job.opts.surface) end
  limit = limit or Flow.MEMBER_BUDGET
  while limit >= CELL_COST do
    local id = ids[job.at]
    local done
    if job.phase == "members" then
      local scan_id = id or parent
      if scan_id then limit, done = collect_members(job, records[scan_id], limit, not id) end
      if not scan_id or (not id and done) then job.at, job.phase = 0, "ports"; done = true end
    elseif job.phase == "ports" then
      local scan_id = id or parent
      if scan_id and (id or job.at == #ids + 1) then
        limit, done = collect_legacy_ports(job, records[scan_id], limit)
      else
        job.at, job.phase = 0, parent and "parent" or "stage"
        done = true
      end
    elseif job.phase == "parent" then
      limit, done = collect_rates(job, records[parent], limit)
      if done then job.at, job.phase = 0, graph.mode == "capacity" and "ratio" or "stage" end
    elseif job.phase == "ratio" then
      limit, done = collect_rates(job, records[parent], limit, true)
      if done then job.at, job.phase = 0, "stage" end
    elseif job.phase == "stage" then
      if not job.stage then table.sort(ids) end
      local sidebar_stage = job.stage or Flow.stages(ids, records, job.ports)
      Flow.order_ids(ids, sidebar_stage)
      if parent then
        -- Determine the remainder's stage with its own boundary. The sidebar
        -- retains the order of the siblings without that remainder.
        job.link_ids = {}
        for i, child in ipairs(ids) do job.link_ids[i] = child end
        job.link_ids[#ids + 1] = parent
        table.sort(job.link_ids)
        job.stage = Flow.stages(job.link_ids, records, job.ports)
      else
        job.stage = sidebar_stage
        job.link_ids = ids
      end
      job.at, job.phase, done = 0, "rates", true
    elseif job.phase == "rates" then
      if id then
        limit, done = collect_rates(job, records[id], limit)
      else
        if parent then add_overview_entry(job, records[parent], job.parent_capacity, job.parent_fuels, job.parent_power) end
        graph.seconds = graph.seconds or job.coverage
        job.at, job.phase, done = 0, "links", true
      end
    else
      if not job.linking then
        local entries = {}
        for _, link_id in ipairs(job.link_ids) do
          if job.entries[link_id] then entries[#entries + 1] = job.entries[link_id] end
        end
        job.linking = { entries = entries }
      end
      if not Flow.step_links(graph, job.linking, limit) then return end
      if parent and records[parent].ports then trim_parent(graph, records[parent]) end
      return graph
    end
    if not done then return end
    job.at, limit = job.at + 1, limit - CELL_COST
  end
end

-- Material columns sit between cell stages. An item made by earlier cells and
-- used by later ones is a single node joining them; items no cell makes enter
-- just before their first user. Backward loop uses route as thin return lines
-- from the material's output node back to the consuming cell.
function Flow.step_links(graph, work, limit)
  if not work.materials then
    work.materials, work.order, work.returns, work.groups = {}, {}, {}, {}
    work.entry, work.flow, work.last = 1, 1, 1
  end
  while not work.output and limit > 0 do
    local entry = work.entries[work.entry]
    if not entry then
      work.output, work.edge = 1, 1
      break
    end
    limit = limit - 1
    work.last = math.max(work.last, entry.stage)
    local flow = entry.flows[work.flow]
    if flow then
      work.flow = work.flow + 1
      local base = entry.surface.index .. "|" .. flow.key
      local where = flow.scope and base .. "|" .. flow.scope or base
      local material = work.materials[where]
      if not material then
        material = { key = flow.key, surface = entry.surface, makers = {}, users = {}, back = {},
          base = base, scope = flow.scope, made_by = 0, first = math.huge }
        work.materials[where], work.order[#work.order + 1] = material, where
        work.groups[base] = (work.groups[base] or 0) + 1
      end
      local edges = flow.amount > 0 and material.makers or material.users
      local scale = PowerFlow.port(flow.key) and MW or 1
      edges[#edges + 1] = { entry = entry, rate = math.abs(flow.amount) / scale }
      if flow.amount > 0 then material.made_by = math.max(material.made_by, entry.stage)
      else material.first = math.min(material.first, entry.stage) end
    else
      work.entry, work.flow = work.entry + 1, 1
    end
  end
  local function material_node(material, suffix, tier)
    local group_suffix = work.groups[material.base] > 1 and ("-" .. (material.scope or "material")) or ""
    local n = node(graph, material.key .. "#surface-" .. material.surface.index .. suffix .. group_suffix)
    n.group_key, n.tier, n.context = material.key, tier, material.surface.name
    if material.scope then n.flow_scope = material.base .. "|" .. material.scope end
    local port = PowerFlow.port(material.key)
    if port then n.caption, n.sprite, n.power_flow = port.localised_name, port.sprite, true end
    return n.key
  end
  while limit > 0 do
    local material = work.materials[work.order[work.output]]
    if not material then
      if #work.returns > 0 then graph.cell_returns = work.returns end
      graph.stages, graph.columns = work.last, { Loc("cells-inputs") }
      for stage = 1, work.last do
        graph.columns[2 * stage] = work.last == 1 and Loc("cells-tab") or Loc("cells-stage", stage)
        graph.columns[2 * stage + 1] = stage == work.last and Loc("cells-outputs") or Loc("cells-between-stages")
      end
      return true
    end
    if not material.node then
      material.node = material.made_by > 0 and material_node(material, "-output", 2 * material.made_by + 1)
        or material_node(material, "-input", 2 * material.first - 1)
    end
    local edge = work.edge
    local maker, user = material.makers[edge], material.users[edge - #material.makers]
    local n = graph.nodes[material.node]
    if maker then
      overview_power_link(n, connect(graph, maker.entry.cell, material.node, maker.rate))
    elseif user then
      if material.made_by == 0 or user.entry.stage > material.made_by then
        overview_power_link(n, connect(graph, material.node, user.entry.cell, user.rate))
      else
        material.back[#material.back + 1] = { key = user.entry.cell, rate = user.rate }
      end
    else
      if #material.back > 0 then work.returns[#work.returns + 1] = { key = material.node, consumers = material.back } end
      local consumption = n.cons
      for _, consumer in ipairs(material.back) do consumption = consumption + consumer.rate end
      overview_power_label(n, consumption)
      work.output, edge = work.output + 1, 0
    end
    work.edge, limit = edge + 1, limit - 1
  end
  return false
end

function Flow.link_stages(graph, entries)
  Flow.step_links(graph, { entries = entries }, math.huge)
end

return Flow
