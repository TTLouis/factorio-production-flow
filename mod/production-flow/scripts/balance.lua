local Loc = require("scripts.locale")
-- Balance tab: per item, is it in deficit (draining a buffer), in surplus (filling one),
-- held back by its supply, or over-built for its demand?
--
-- Inputs (all measured):
--   produced / consumed : force production statistics (window average)
--   machine utilisation : normal crafts / capacity (sum of crafting_speed / energy)
--   stock + trend       : physical chest contents, scanned in bounded batches

local Graph = require("scripts.graph")
local Model = require("scripts.model")
local Sampler = require("scripts.sampler")
local ForceScope = require("scripts.force_scope")
local Cells = require("scripts.cells")
local Capacity = require("scripts.cell_capacity")
local Ratio = require("scripts.cell_ratio")
local Rail = require("scripts.cell_rail")
local RailSuggestions = require("scripts.cell_rail_suggestions")
local PowerFlow = require("scripts.cell_power_flow")
local Electricity = require("scripts.electricity")
local ElectricityBalance = require("scripts.electricity_balance")
local ELECTRICITY = PowerFlow.electricity

local B = {}

B.NET_TOL = 0.05   -- |net| below 5 % of throughput counts as balanced
B.LOW = 0.85       -- machines below 85 % busy are "waiting"
B.HIGH = 0.95      -- machines above 95 % busy are "maxed"

B.STATUS = {
  stored = { order = 8, label = Loc("balance-stock-only"), color = "0.7,0.7,0.7",
             help = Loc("balance-stored-in-chests-with-no-measured-production") },
  deficit   = { order = 1, label = Loc("balance-deficit"),          color = "1,0.35,0.35",
                help = Loc("balance-measured-consumption-exceeds-production-by-more-than") },
  limited   = { order = 2, label = Loc("balance-possible-supply-limit"), color = "1,0.6,0.2",
                help = Loc("balance-rates-roughly-balance-consumer-utilisation-is-below") },
  starved   = { order = 3, label = Loc("balance-low-activity"),          color = "1,0.8,0.3",
                help = Loc("balance-rates-roughly-balance-and-both-producer-and") },
  surplus   = { order = 4, label = Loc("balance-surplus"),          color = "1,0.9,0.3",
                help = Loc("balance-measured-production-exceeds-consumption-by-more-than") },
  overbuilt = { order = 5, label = Loc("balance-spare-capacity"),    color = "0.45,0.7,1",
                help = Loc("balance-rates-roughly-balance-producer-utilisation-is-below") },
  ok        = { order = 6, label = Loc("balance-ok"),               color = "0.5,0.9,0.5",
                help = Loc("balance-measured-rates-match-within-5-with-no") },
  source    = { order = 7, label = Loc("balance-source-sink"),    color = "0.7,0.7,0.7",
                help = Loc("balance-mined-pumped-or-consumed-outside-crafting-machines") },
}

-- Residuals are keyed by material ("item/name" or "fluid/name") and contain
-- optional prod/cons rates per second. Stock entries contain count and optional
-- per_min trend; missing stock means unknown, distinct from a known zero count.
-- Graph recipe names, rate recipe names and capacity keys share the same IDs.

---@param recipe_names string[]
---@param rates ProductionFlowRates Recipe rates indexed by recipe name.
---@param capacity table<string, number> Normal crafts per second by recipe.
---@param used table<string, boolean> Non-reversing recipes included in the model.
---@return number|nil utilisation Nil when no included positive capacity exists.
local function utilisation_of(recipe_names, rates, capacity, used)
  local completed, possible = 0, 0
  for _, recipe_name in ipairs(recipe_names) do
    if used[recipe_name] and capacity[recipe_name] and capacity[recipe_name] > 0 then
      local recipe_rate = rates.recipes[recipe_name]
      local normal_crafts = recipe_rate and recipe_rate.normal_cps or 0
      completed = completed + normal_crafts
      possible = possible + capacity[recipe_name]
    end
  end
  if possible <= 0 then return nil end
  return completed / possible
end

---@return table<string, boolean> used Recipe membership, excluding reversing recipes.
local function used_recipes(graph, model)
  local used = {}
  for _, recipe_name in ipairs(model.used) do
    local recipe = graph.recipes[recipe_name]
    if recipe and not recipe.reversing then used[recipe_name] = true end
  end
  return used
end

-- Copy membership without mutating model residuals; positive stock adds empty
-- residual entries so stored-only materials can become rows.
---@return table<string, table> residuals Original residual values or empty tables.
local function residuals_with_stock(model_residuals, stock, tanks)
  local residuals = {}
  for key, residual in pairs(model_residuals) do residuals[key] = residual end
  for _, snapshot in ipairs({stock, tanks}) do
    for key, entry in pairs(snapshot) do
      if entry.count > 0 and not residuals[key] then residuals[key] = {} end
    end
  end
  return residuals
end

-- A completed scan supplies known zeros only for its own material kind.
---@return ProductionFlowStockEntry|nil entry
local function stock_for(key, stock, known)
  local entry = stock[key]
  if not entry and known and (key:sub(1, 5) == "item/" or key:sub(1, 6) == "fluid/") then entry = { count = 0 } end
  return entry
end

---@return string status A key in B.STATUS; precedence is significant.
local function status_for(reference, net_fraction, producer_utilisation, consumer_utilisation, stock)
  local status
  if reference <= 1e-3 then status = "stored"
  elseif net_fraction < -B.NET_TOL then status = "deficit"
  elseif net_fraction > B.NET_TOL then status = "surplus"
  elseif producer_utilisation == nil or consumer_utilisation == nil then
    status = (producer_utilisation == nil and consumer_utilisation == nil) and "source" or "ok"
  elseif consumer_utilisation < B.LOW and producer_utilisation >= B.HIGH then status = "limited"
  elseif consumer_utilisation < B.LOW and producer_utilisation < B.LOW then status = "starved"
  elseif producer_utilisation < B.LOW and consumer_utilisation >= B.HIGH then status = "overbuilt"
  else status = "ok" end
  -- A deficit without machine production or known stock is a source/sink.
  if status == "deficit" and producer_utilisation == nil and not stock then status = "source" end
  return status
end

---@return number|nil seconds Prefer a measured stock drain, then a negative net rate.
function B.time_to_empty(stock, net)
  if stock and stock.count > 0 then
    local drain = (stock.per_min and stock.per_min < 0) and (-stock.per_min / 60)
      or ((net < 0) and -net or 0)
    if drain > 0 then return stock.count / drain end
  end
end

-- Rows retain public abbreviated field names used by the Balance UI/exporters:
-- prod/cons/net are per-second rates, netp is net / max(prod, cons), pu/cu are
-- optional utilisation ratios, stock/trend are optional count/per-minute values,
-- and eta is optional seconds to empty. Unknown optional fields remain absent.
---@return table|nil row Inactive materials are included only for chart inspection.
local function material_row(key, residual, graph, model, capacity, used, stock, known, include_inactive)
  local produced, consumed = residual and residual.prod or 0, residual and residual.cons or 0
  local reference = math.max(produced, consumed)
  local listed = reference > 1e-3 or (stock[key] and stock[key].count > 0)
  if listed or include_inactive then
    local node = graph.nodes[key]
    local producer_utilisation = node and utilisation_of(node.producers, model.rates, capacity, used)
    local consumer_utilisation = node and utilisation_of(node.consumers, model.rates, capacity, used)
    local net = produced - consumed
    local net_fraction = reference > 0 and net / reference or 0
    local entry = stock_for(key, stock, known)
    return {
      key = key, prod = produced, cons = consumed, net = net, netp = net_fraction,
      pu = producer_utilisation, cu = consumer_utilisation,
      stock = entry and entry.count, trend = entry and entry.per_min,
      eta = B.time_to_empty(entry, net),
      status = status_for(reference, net_fraction, producer_utilisation, consumer_utilisation, entry),
      inactive = not listed or nil,
    }
  end
end

function B.row_before(a, b)
  local order_a, order_b = B.STATUS[a.status].order, B.STATUS[b.status].order
  if order_a ~= order_b then return order_a < order_b end
  local severity_a, severity_b = math.abs(a.netp), math.abs(b.netp)
  if severity_a ~= severity_b then return severity_a > severity_b end
  return a.key < b.key
end

local SORT_VALUES = {
  deficit = function(row) return row.net < 0 and row.net or math.huge end,
  surplus = function(row) return row.net and row.net > 0 and -row.net or math.huge end,
  made = function(row) return row.prod and -row.prod or math.huge end,
  empty = function(row) return row.eta or math.huge end,
}

-- Order an existing section by measurement, preserving its priority order for ties.
function B.sort(rows, order)
  local value = SORT_VALUES[order]
  if not value or #rows < 2 then return end
  local position = {}
  for i, row in ipairs(rows) do position[row] = i end
  table.sort(rows, function(a, b)
    local va, vb = value(a), value(b)
    if va ~= vb then return va < vb end
    return position[a] < position[b]
  end)
end

-- Both the table and the chart use the model for their selected surface and period.
function B.material_reader(sidx, model, include_inactive, snapshot)
  local graph = Graph.get()
  -- A multi-tick chart keeps its measurements in storage and reconstructs
  -- the reader on demand. Other callers only need the current measurements.
  snapshot = snapshot or {}
  if not snapshot.stock then
    snapshot.capacity = model.capacity or Sampler.capacity(sidx)
    snapshot.stock = Sampler.stock(sidx)
    snapshot.known = Sampler.stock_known(sidx)
    snapshot.used = used_recipes(graph, model)
  end
  local capacity, stock, known, used = snapshot.capacity, snapshot.stock, snapshot.known, snapshot.used
  local tanks, tanks_known = snapshot.tanks or {}, snapshot.tanks_known
  local function read(key)
    local totals = model.residuals[key]
    if not totals and include_inactive then totals = model.rates.nodes and model.rates.nodes[key] end
    if key:sub(1, 6) == "fluid/" then
      return material_row(key, totals, graph, model, capacity, used, tanks, tanks_known, include_inactive)
    end
    return material_row(key, totals, graph, model, capacity, used, stock, known, include_inactive)
  end
  return read, stock, known
end

---@param sidx number|nil Surface index, passed through to the model and samplers.
---@param period number|nil Model sampling period, passed through unchanged.
---@return table[] rows Sorted by status, descending absolute netp, then material key.
---@return number seconds Model's measured window length.
---@return table<string, ProductionFlowStockEntry> stock Physical item stock measurements for watches.
---@return boolean known Whether items missing from stock can be treated as empty.
---@return table<string, table> totals Measured production and consumption rates per second.
function B.rows(sidx, period)
  local model = Model.build(sidx, period)
  local tanks = Sampler.stock(sidx, "fluid")
  local read, stock, known = B.material_reader(sidx, model, false, {tanks = tanks, tanks_known = Sampler.stock_known(sidx, "fluid")})
  local residuals = residuals_with_stock(model.residuals, stock, tanks)
  local rows = {}
  for key in pairs(residuals) do
    local row = read(key)
    if row then rows[#rows + 1] = row end
  end
  table.sort(rows, B.row_before)
  return rows, model.seconds, stock, known, model.rates and model.rates.nodes or model.residuals
end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function add_capacity(totals, key, side, amount, include_idle)
  if amount <= 0 and not include_idle then return end
  local total = totals[key]
  if not total then
    total = { key = key, prod = 0, cons = 0 }
    totals[key] = total
  end
  total[side] = total[side] + amount
  return total
end

local function material_totals(rates, fuels, activity)
  local totals = {}
  local function flow(side, name, key, amount)
    local total = add_capacity(totals, key, side, amount)
    if activity and total and rates[name].normal > 0 then
      total.recipes = total.recipes or {prod = {}, cons = {}}
      total.recipes[side][name] = true
    end
  end
  Capacity.flows(rates, function(...) flow("cons", ...) end, function(...) flow("prod", ...) end)
  for key, users in pairs(fuels or {}) do
    for _, name in ipairs(sorted_keys(users)) do
      local total = add_capacity(totals, key, "cons", users[name])
      if activity and total then total.fuel = true end
    end
  end
  return totals
end

local function cell_memberships(records, ids, selected)
  local members_by_cell, power_by_cell, assigned, shared = {}, {}, {}, {}
  local excluded
  -- The oldest top-level cell owns each shared unit for this calculation.
  local function assign(members)
    for unit in pairs(members) do
      if assigned[unit] then
        members[unit], shared[unit] = nil, true
        if excluded then excluded[unit] = true end
      else
        assigned[unit] = true
      end
    end
    return members
  end
  for _, id in ipairs(ids) do
    if id == selected then excluded = {} end
    members_by_cell[id] = assign(Cells.members(records[id]))
    power_by_cell[id] = assign(Cells.power_members(records[id]))
    if excluded then break end
  end
  return members_by_cell, shared, power_by_cell, excluded
end

local function cell_activity(record, id, members, shared, period, sources)
  local surface = record.surface_index
  local scope = Sampler.cell_history_scope(record)
  if not sources[scope] then
    local bins, start_tick = Sampler.rate_sources(scope ~= 0 and scope or nil, period)
    sources[scope] = {bins = bins, start_tick = start_tick}
  end
  local source = sources[scope]
  local measured, seconds = Sampler.cell_rates(id, surface, period, record.since, true, source.bins, source.start_tick)
  local ambiguous = {}
  if shared and next(shared) then
    for unit, machine in pairs(members) do
      local name = shared[unit] and Sampler.current_recipe(machine)
      if name then ambiguous[name] = true end
    end
  end
  return {id = id, measured = measured, covered = seconds > 0, ambiguous = ambiguous}
end

local function recipe_activity(capacity, side, rates, activity)
  local names = capacity and capacity.recipes and capacity.recipes[side]
  if not activity.covered or not names or not next(names) or (side == "cons" and capacity.fuel) then return end
  local possible, completed = 0, 0
  for _, name in ipairs(sorted_keys(names)) do
    if activity.ambiguous[name] then return end
    local measured = activity.measured[name]
    possible = possible + rates[name].normal
    completed = completed + (measured and measured.normal_cps or 0)
  end
  return possible, completed
end

local function add_cell_flow(totals, key, capacity, side, amount, rates, activity, include_idle)
  local row = add_capacity(totals, key, side, amount, include_idle)
  if not row or not activity then return end
  row.activity = row.activity or {prod = {possible = 0, completed = 0}, cons = {possible = 0, completed = 0}, low = {}}
  local combined = row.activity[side]
  local possible, completed = recipe_activity(capacity, side, rates, activity)
  if not possible then combined.unknown = true; return end
  combined.possible, combined.completed = combined.possible + possible, combined.completed + completed
  if completed < B.LOW * possible then
    local low = row.activity.low
    low[activity.id] = low[activity.id] or {}
    low[activity.id][side] = true
  end
end

local function recorded_totals(activity, capacity)
  local rates = {}
  local recipes = storage.graph and storage.graph.recipes or {}
  for name, rate in pairs(activity.measured) do
    if recipes[name] then
      rates[name] = {normal = rate.normal_cps, bonus = math.max(0, rate.cps - rate.normal_cps)}
    end
  end
  local totals = material_totals(rates)
  for key in pairs(capacity) do
    if not totals[key] then totals[key] = {key = key, prod = 0, cons = 0} end
  end
  return totals
end

local function equipment_rates(members, measured, ports, internal, grid_by_unit, fusion_cache)
  local _, power, stages = PowerFlow.step_rates(
    PowerFlow.start_rates(members, measured, ports and ports.inputs, nil, internal, nil, nil, grid_by_unit, fusion_cache), math.huge)
  return power, stages
end

local function merge_equipment(totals, power, draw)
  for key, amount in pairs(power.produced) do add_capacity(totals, key, "prod", amount, true) end
  for key, amount in pairs(power.consumed) do
    if key ~= ELECTRICITY then add_capacity(totals, key, "cons", amount, true) end
  end
  if draw > 0 then add_capacity(totals, ELECTRICITY, "cons", draw) end
  return totals
end

local function recipe_load(machine, activity, rates)
  local name = Sampler.current_recipe(machine)
  local possible = name and rates[name]
  if not possible or possible.normal <= 0 then return 0 end
  if not activity.covered or activity.ambiguous[name] then return 1 end
  local rate = activity.measured[name]
  local completed = rate and rate.normal_cps or 0
  if completed ~= completed then return 0 end
  return math.max(0, math.min(1, completed / possible.normal))
end

local function add_electric_port(ports, unit, side, actual, rated)
  local grid = ports.grids[unit]
  -- A member without a unique resolved grid contributes to its gross side.
  local key = grid and ("grid:" .. grid) or side
  local total = ports.totals[key] or {prod = 0, cons = 0, rated_net = 0}
  total[side] = total[side] + actual
  total.rated_net = total.rated_net + (side == "prod" and rated or -rated)
  ports.totals[key] = total
end

local function net_boundary(net, idle, rated, output, input)
  local direction = idle and rated or net
  if output and direction > Ratio.EPSILON then return math.max(0, net), 0, idle, false end
  if input and direction < -Ratio.EPSILON then return 0, math.max(0, -net), false, idle end
  return 0, 0, false, false
end

local function net_electric_ports(totals, measured, output, input, scopes)
  local produced, consumed, idle_prod, idle_cons = 0, 0, false, false
  for _, key in ipairs(sorted_keys(totals)) do
    local total = totals[key]
    local idle = measured and total.prod == 0 and total.cons == 0
    local prod, cons, ip, ic = net_boundary(total.prod - total.cons, idle, total.rated_net, output, input)
    produced, consumed = produced + prod, consumed + cons
    idle_prod, idle_cons = idle_prod or ip, idle_cons or ic
    if scopes and (prod > 0 or cons > 0) then scopes[key] = {prod = prod, cons = cons} end
  end
  return produced, consumed, idle_prod, idle_cons
end

local function net_plasma_ports(key, power, rated, produced, consumed, craft_rated_net, measured, output, input)
  local prod, cons, idle_prod, idle_cons = 0, 0, false, false
  for _, group in ipairs(sorted_keys(rated.plasma)) do
    local possible = rated.plasma[group]
    if possible.material == key then
      local actual = power.plasma[group]
      local made, used = actual and actual.prod or 0, actual and actual.cons or 0
      produced, consumed = produced - made, consumed - used
      local p, c, ip, ic = net_boundary(made - used, measured and made == 0 and used == 0,
        possible.prod - possible.cons, output, input)
      prod, cons, idle_prod, idle_cons = prod + p, cons + c, idle_prod or ip, idle_cons or ic
    end
  end
  local idle = measured and math.abs(produced) <= Ratio.EPSILON and math.abs(consumed) <= Ratio.EPSILON
  local p, c, ip, ic = net_boundary(produced - consumed, idle, craft_rated_net, output, input)
  return prod + p, cons + c, idle_prod or ip, idle_cons or ic
end

local function electrical_draw(members, activity, rates, stages, internal, ports)
  local metrics = { consumer_count = 0, draw_w = 0 }
  local full, used = 0, 0
  local function add(unit, entity, factor)
    local watts, active, drain = Electricity.add_consumer(metrics, entity)
    if watts then
      local actual = active and drain + active * factor or watts
      full = full + watts
      used = used + actual
      if ports then add_electric_port(ports, unit, "cons", actual, watts) end
    end
  end
  for _, unit in ipairs(sorted_keys(members)) do
    local machine = members[unit]
    if not internal[unit] then
      local factor = activity and recipe_load(machine, activity, rates) or 1
      add(unit, machine, factor)
    end
  end
  for _, stage in ipairs(stages) do
    if stage.rated_draw and not internal[stage.unit] then
      full, used = full + stage.rated_draw, used + stage.draw
      if ports then add_electric_port(ports, stage.unit, "cons", stage.draw, stage.rated_draw) end
    end
  end
  return full, used
end

local function accumulator_stock(power_members)
  local stock, max = 0, 0
  for _, unit in ipairs(sorted_keys(power_members)) do
    local entity = power_members[unit]
    if entity.type == "accumulator" then
      stock = stock + (entity.energy or 0)
      max = max + (entity.electric_buffer_size or 0)
    end
  end
  return stock, max
end

local function cell_totals(records, ports_only, period, measured, focus)
  local ids, totals, sources, grids, fusion_cache = sorted_keys(records), {}, {}, {}, {}
  local members_by_cell, shared, power_by_cell = cell_memberships(records, ids)
  local electricity = { rated = 0, generated = 0, unmeasured = 0, full_draw = 0, used = 0, stock = 0, max = 0 }
  local flows = focus and {}
  for _, id in ipairs(ids) do
    local record, members, equipment = records[id], members_by_cell[id], power_by_cell[id]
    local ports = record.ports
    local activity
    if measured or (period and next(members)) then activity = cell_activity(record, id, members, shared, period, sources) end
    local rates, fuels = Capacity.rates(members, measured and shared or nil, ports and ports.inputs, not measured)
    local capacity = material_totals(rates, fuels, activity ~= nil)
    local has_craft_data = not measured or activity.covered
    local visible = measured and (has_craft_data and recorded_totals(activity, capacity) or {}) or capacity
    local internal, grid_by_unit = {}, {}
    local has_equipment = next(equipment) ~= nil
    if has_equipment or (focus == ELECTRICITY and next(members)) then
      local _, internal_units, member_grids =
        ElectricityBalance.cell_connections(record, grids, ports_only or focus == ELECTRICITY)
      -- An ordinary crafting cell still imports power from a compact grid.
      if has_equipment then internal = internal_units end
      grid_by_unit = member_grids
    end
    local power, stages = equipment_rates(equipment, measured, ports, internal, grid_by_unit, fusion_cache)
    local electric_ports = (ports_only or focus == ELECTRICITY) and {grids = grid_by_unit, totals = {}}
    if electric_ports then
      for _, stage in ipairs(stages) do
        local flow = stage.outputs[ELECTRICITY]
        if flow then add_electric_port(electric_ports, stage.unit, "prod", flow.amount * stage.factor, flow.amount) end
      end
    end
    local full_draw, used = electrical_draw(members, measured and activity, rates, stages,
      ports_only and internal or {}, electric_ports)
    if full_draw > 0 then add_capacity(visible, ELECTRICITY, "cons", 0, true) end
    merge_equipment(visible, power, used)
    -- Keep the measured and rated plasma in the same topology even while idle.
    local rated_power = measured and ports_only and equipment_rates(equipment, false, ports, internal) or power
    local stock, max = accumulator_stock(equipment)
    electricity.stock, electricity.max = electricity.stock + stock, electricity.max + max
    if measured then
      if not ports_only or not ports or ports.outputs[ELECTRICITY] then
        electricity.rated = electricity.rated + power.rated_w
        electricity.generated = electricity.generated + power.generated_w
        electricity.unmeasured = electricity.unmeasured + power.unmeasured
      end
      electricity.full_draw, electricity.used = electricity.full_draw + full_draw, electricity.used + used
    end

    for _, key in ipairs(sorted_keys(visible)) do
      local total, possible = visible[key], capacity[key]
      local produced, consumed = total.prod, total.cons
      local power_material = PowerFlow.port(key) or power.outputs[key] or power.inputs[key]
      local known_activity = has_craft_data and not power_material and activity or nil
      local idle_prod = measured and possible and possible.prod > 0
      local idle_cons = measured and possible and possible.cons > 0
      local scopes = focus == key and key == ELECTRICITY and {} or nil
      if ports_only then
        local output = not ports or ports.outputs[key]
        -- Electrical supply is implicit for ordinary cells and older saves.
        local input = not ports or ports.inputs[key] or (key == ELECTRICITY and ports.inputs[key] ~= false)
        if key == ELECTRICITY then
          produced, consumed, idle_prod, idle_cons = net_electric_ports(electric_ports.totals, measured, output, input, scopes)
        elseif power.plasma_materials[key] or rated_power.plasma_materials[key] then
          local craft_net = possible and possible.prod - possible.cons or 0
          produced, consumed, idle_prod, idle_cons = net_plasma_ports(key, power, rated_power, produced, consumed,
            craft_net, measured, output, input)
        else
          local net = produced - consumed
          local idle = measured and produced == 0 and consumed == 0
          local direction = net
          if idle then direction = (possible and possible.prod - possible.cons or 0) + (rated_power.net[key] or 0) end
          produced = direction > Ratio.EPSILON and output and math.max(0, net) or 0
          consumed = direction < -Ratio.EPSILON and input and math.max(0, -net) or 0
          idle_prod, idle_cons = idle and direction > Ratio.EPSILON and output, idle and direction < -Ratio.EPSILON and input
        end
      elseif measured then
        idle_prod = idle_prod or power.outputs[key]
        idle_cons = idle_cons or power.inputs[key] or key == ELECTRICITY and full_draw > 0
      end
      add_cell_flow(totals, key, possible, "prod", produced, rates, known_activity, idle_prod)
      add_cell_flow(totals, key, possible, "cons", consumed, rates, known_activity, idle_cons)
      local combined = totals[key]
      if combined then
        if power_material and (produced > 0 or idle_prod) then combined.power_prod = true end
        if power_material and (consumed > 0 or idle_cons) then combined.power_cons = true end
      end
      if focus == key and (produced > 0 or consumed > 0) then
        local estimated = power.estimated[key] or (key == ELECTRICITY and activity and not activity.covered and consumed > 0)
        if scopes then
          for _, group in ipairs(sorted_keys(ports_only and scopes or electric_ports.totals)) do
            local total = ports_only and scopes[group] or electric_ports.totals[group]
            local scope = group:sub(1, 5) == "grid:" and (record.surface_index .. ":" .. group)
              or ("cell:" .. id .. ":" .. group)
            flows[#flows + 1] = {id = id, name = record.name, prod = total.prod, cons = total.cons,
              estimated = estimated, scope = scope}
          end
        else
          flows[#flows + 1] = {id = id, name = record.name, prod = produced, cons = consumed, estimated = estimated}
        end
      end
    end
  end
  if electricity.max > 0 and not totals[ELECTRICITY] then add_capacity(totals, ELECTRICITY, "prod", 0, true) end
  return totals, electricity, flows
end

local function activity_fraction(activity)
  if activity and not activity.unknown and activity.possible > 0 then
    return activity.completed / activity.possible
  end
end

local function material_kind(key)
  return key:match("^[^/]+")
end

local function buffer_materials(stop, ports)
  local candidates = RailSuggestions.materials(Rail.name(stop) or "")
  if not next(candidates) and ports then
    if stop.role == "import" or stop.role == "both" then
      for key in pairs(ports.inputs) do candidates[key] = true end
    end
    if stop.role == "export" or stop.role == "both" then
      for key in pairs(ports.outputs) do candidates[key] = true end
    end
  end
  local single = {}
  for key in pairs(candidates) do
    local kind = material_kind(key)
    if single[kind] == nil then single[kind] = key else single[kind] = false end
  end
  return candidates, single
end

local function buffer_kind(entity)
  if entity.type == "storage-tank" then return "fluid" end
  if entity.type == "container" or entity.type == "logistic-container" then return "item" end
end

local function dedicated_buffer(entity, kind, key, contents)
  local item = contents[1]
  if not key or #contents > 1 or (item and key ~= item.kind .. "/" .. item.name) then return end
  local count, maximum, quality = item and item.count or 0
  if kind == "fluid" then
    local boxes = entity.prototype.fluidbox_prototypes
    if boxes and #boxes == 1 then
      maximum = entity.get_fluid_capacity(1)
    end
  else
    local inventory = entity.get_inventory(defines.inventory.chest)
    if inventory and inventory.get_insertable_count then
      quality = item and item.quality or "normal"
      maximum = count + inventory.get_insertable_count({name = key:sub(6), quality = quality})
    end
  end
  if maximum and maximum > 0 and count <= maximum then
    return {count = count, maximum = maximum, quality = quality}
  end
end

local function record_buffer(target, key, fill)
  local total = target[key] or {count = 0, maximum = 0}
  target[key] = total
  if not fill or (total.maximum > 0 and total.quality ~= fill.quality) then
    total.unknown = true
  else
    total.count = total.count + fill.count
    total.maximum = total.maximum + fill.maximum
    total.quality = fill.quality
  end
end

local function cell_root(id, records, roots)
  local root = id
  while not roots[root] and records[root] and records[root].parent_id do root = records[root].parent_id end
  root = roots[root] or root
  local at = id
  while at ~= root and not roots[at] do
    roots[at] = root
    at = records[at].parent_id
  end
  roots[root] = root
  return root
end

local function linked_buffer_stock(records, totals, all_records, root_id, seen)
  local stock, maxima, by_cell, roots = {}, {}, {}, {}
  seen = seen or {}
  for _, id in ipairs(sorted_keys(records)) do
    local record = records[id]
    local surface, stops = record.surface_index, record.stops
    local root = root_id or cell_root(id, all_records, roots)
    local cell = by_cell[root] or {import = {}, export = {}}
    by_cell[root] = cell
    for _, unit in ipairs(sorted_keys(stops)) do
      local stop = stops[unit]
      local ports = record.ports
      local candidates, single = buffer_materials(stop, ports)
      local cargo_directions
      local function observe(key, fill)
        if not totals[key] then return end
        record_buffer(maxima, key, fill)
        local role = stop.role
        if role == "both" then
          local input, output = ports and ports.inputs[key], ports and ports.outputs[key]
          if input and output then return end
          if input then
            role = "import"
          elseif output then
            role = "export"
          else
            cargo_directions = cargo_directions or Rail.cargo_directions(unit)
            role = cargo_directions[key]
          end
        end
        local directional = cell[role]
        if directional then record_buffer(directional, key, fill) end
      end
      if Rail.live_stop(stop, surface) then
        for _, buffer in ipairs(sorted_keys(stop.buffers)) do
          local entity = stop.buffers[buffer]
          local kind = Rail.live_buffer(entity, surface) and buffer_kind(entity)
          if not kind then
            for key in pairs(candidates) do observe(key) end
          elseif not seen[entity.unit_number] then
            seen[entity.unit_number] = true
            local contents = Rail.stock({buffers = {[entity.unit_number] = entity}}, surface)
            local dedicated = single[kind]
            local fill = dedicated_buffer(entity, kind, dedicated, contents)
            for _, item in ipairs(contents) do
              local key = item.kind .. "/" .. item.name
              if totals[key] then stock[key] = (stock[key] or 0) + item.count end
              if not candidates[key] then observe(key) end
            end
            for key in pairs(candidates) do
              if material_kind(key) == kind then
                if totals[key] and #contents == 0 then stock[key] = stock[key] or 0 end
                observe(key, key == dedicated and fill or nil)
              end
            end
          else
            for key in pairs(candidates) do if material_kind(key) == kind then observe(key) end end
          end
        end
      else
        for key in pairs(candidates) do observe(key) end
      end
    end
  end
  return stock, maxima, by_cell
end

function B.cell_linked_stock(record, key)
  local cells = ForceScope.data().production_cells
  local linked = {}
  local function collect(cell)
    if cell.stops and next(cell.stops) then linked[cell.id] = cell end
    for _, id in ipairs(cells.children and cells.children[cell.id] or {}) do collect(cells.records[id]) end
  end
  if not cells then return end
  collect(record)
  if not next(linked) then return end
  local stock, maxima = linked_buffer_stock(linked, {[key] = true}, cells.records, record.id)
  local maximum = maxima[key]
  return stock[key], maximum and not maximum.unknown and maximum.maximum or nil
end

local function low_activity_status(empty, full, low)
  if empty and not full then return "limited" end
  if full and not empty then return "overbuilt" end
  if low then return "starved" end
end

local function activity_status(row, by_cell)
  local low_activity, empty, full
  for id, low in pairs(row.activity.low) do
    local producer, consumer = row.pu and low.prod, row.cu and low.cons
    if producer or consumer then
      low_activity = true
      local cell = by_cell[id]
      local input = consumer and cell and cell.import[row.key]
      local output = producer and cell and cell.export[row.key]
      empty = empty or (input and not input.unknown and input.count == 0)
      full = full or (output and not output.unknown and output.maximum - output.count <= Ratio.EPSILON)
    end
  end
  return low_activity_status(empty, full, low_activity)
end

local function scoped_cells(sidx, include_stock)
  local cells = ForceScope.data().production_cells
  local records, stock_records = {}, {}
  for id, record in pairs(cells and cells.records or {}) do
    if not sidx or record.surface_index == sidx then
      if not record.parent_id then records[id] = record end
      if include_stock and record.stops and next(record.stops) then stock_records[id] = record end
    end
  end
  return records, stock_records, cells and cells.records
end

function B.cell_entry_excluded(sidx, id)
  local records = scoped_cells(sidx)
  local _, _, _, excluded = cell_memberships(records, sorted_keys(records), id)
  return excluded
end

-- Scope production to saved cells on the viewed force and surface. Measured
-- rows use recorded crafts, while full-speed rows use current machine capacity.
-- In port mode each top-level cell's internal flows are netted before combining.
function B.cell_rows(sidx, ports_only, period, measured)
  local records, stock_records, all = scoped_cells(sidx, measured or period)
  local totals, electricity = cell_totals(records, ports_only, period, measured)
  local stock, maxima, by_cell = {}, {}, {}
  if next(stock_records) and next(totals) then stock, maxima, by_cell = linked_buffer_stock(stock_records, totals, all) end
  local rows = {}
  for _, row in pairs(totals) do
    local reference = math.max(row.prod, row.cons)
    row.net = row.prod - row.cons
    row.netp = reference > 0 and row.net / reference or 0
    if math.abs(row.net) <= math.max(Ratio.EPSILON, Ratio.TOLERANCE * reference) then
      row.status = "ok"
    else
      row.status = row.net > 0 and "surplus" or "deficit"
    end
    if row.activity then
      if not row.power_prod then row.pu = activity_fraction(row.activity.prod) end
      if not row.power_cons then row.cu = activity_fraction(row.activity.cons) end
      row.activity_status = activity_status(row, by_cell)
      row.activity = nil
    end
    row.stock = stock[row.key]
    local maximum = maxima[row.key]
    if maximum and not maximum.unknown then row.stock_max = maximum.maximum end
    if row.key == ELECTRICITY then
      if measured and electricity.rated > 0 and electricity.unmeasured == 0 then
        row.pu = electricity.generated / electricity.rated
      end
      if measured and electricity.full_draw > 0 then row.cu = electricity.used / electricity.full_draw end
      if electricity.max > 0 then row.stock, row.stock_max = electricity.stock, electricity.max end
    end
    row.power_prod, row.power_cons = nil, nil
    rows[#rows + 1] = row
  end
  table.sort(rows, B.row_before)
  return rows
end

local function input_activity(keys, recorded, capacity, rates, activity, evidence)
  local sum, count, limited = 0, 0, false
  for _, key in ipairs(keys) do
    local possible = capacity[key]
    if recipe_activity(possible, "cons", rates, activity) then
      local ratio = (recorded[key] and recorded[key].cons or 0) / possible.cons
      sum, count = sum + ratio, count + 1
      local buffer = evidence and evidence.import[key]
      limited = limited or (ratio < B.LOW and buffer and not buffer.unknown and buffer.count == 0)
    end
  end
  return count > 0 and sum / count or nil, limited
end

-- Keep each configured output tied to a specific top-level cell. Input activity
-- averages material ratios, so abundant fluids do not outweigh small item inputs.
function B.cell_entries(sidx, period, measured)
  local records, stock_records, all = scoped_cells(sidx, true)
  local ids, rows, sources, roots, buffers, seen = sorted_keys(records), {}, {}, {}, {}, {}
  local members, shared, equipment = cell_memberships(records, ids)
  local grids, fusion_cache = {}, {}
  for id, record in pairs(stock_records) do
    local root = cell_root(id, all, roots)
    buffers[root] = buffers[root] or {}
    buffers[root][id] = record
  end
  for _, id in ipairs(ids) do
    local record = records[id]
    local ports = record.ports
    if ports and next(ports.outputs) then
      local rates, fuels = Capacity.rates(members[id], nil, ports.inputs, true)
      local capacity = material_totals(rates, fuels, true)
      local activity = cell_activity(record, id, members[id], shared, period, sources)
      local recorded = activity.covered and recorded_totals(activity, capacity) or nil
      local internal, grid_by_unit = {}, {}
      if next(equipment[id]) then
        local _
        _, internal, grid_by_unit = ElectricityBalance.cell_connections(record, grids, true)
      end
      local rated_power, rated_stages = equipment_rates(equipment[id], false, ports, internal, grid_by_unit)
      local live_power, live_stages = equipment_rates(equipment[id], true, ports, internal, grid_by_unit, fusion_cache)
      local stored, stored_max = accumulator_stock(equipment[id])
      local power = measured and live_power or rated_power

      local stock, maxima, evidence = {}, {}, nil
      if buffers[id] then
        local relevant, by_cell = {}, nil
        for key in pairs(ports.inputs) do relevant[key] = true end
        for key in pairs(ports.outputs) do relevant[key] = true end
        stock, maxima, by_cell = linked_buffer_stock(buffers[id], relevant, all, id, seen)
        evidence = by_cell[id]
      end
      local inputs = {}
      for _, key in ipairs(sorted_keys(ports.inputs)) do
        if not PowerFlow.port(key) then inputs[#inputs + 1] = key end
      end
      local cu, limited
      if recorded then cu, limited = input_activity(inputs, recorded, capacity, rates, activity, evidence) end

      local visible = measured and (recorded or {}) or capacity
      merge_equipment(visible, power, 0)
      for _, key in ipairs(sorted_keys(ports.outputs)) do
        local total = visible[key]
        local possible, completed = recipe_activity(capacity[key], "prod", rates, activity)
        local pu = possible and completed / possible or nil
        local maximum, output = maxima[key], evidence and evidence.export[key]
        local amount, stock_amount = total and total.prod - total.cons or 0, stock[key]
        local max_amount = maximum and not maximum.unknown and maximum.maximum or nil
        local output_known = not measured or recorded ~= nil or power.outputs[key] or PowerFlow.port(key)
        if rated_power.outputs[key] then pu = nil end
        if key == ELECTRICITY then
          local electric_ports = { grids = grid_by_unit, totals = {} }
          local stages = measured and live_stages or rated_stages
          for _, stage in ipairs(stages) do
            local flow = stage.outputs[ELECTRICITY]
            if flow then add_electric_port(electric_ports, stage.unit, "prod", flow.amount * stage.factor, flow.amount) end
          end
          electrical_draw(members[id], measured and activity, rates, stages, internal, electric_ports)
          amount = net_electric_ports(electric_ports.totals, measured, true, false)
          if live_power.rated_w > 0 and live_power.unmeasured == 0 then pu = live_power.generated_w / live_power.rated_w end
          if stored_max > 0 then stock_amount, max_amount = stored, stored_max end
        end
        local material_output = not PowerFlow.port(key)
        local input_util = material_output and cu or nil
        local low_output = material_output and pu and pu < B.LOW
        local full = low_output and output and not output.unknown and output.maximum - output.count <= Ratio.EPSILON
        rows[#rows + 1] = {
          key = key, cell_id = id, cell_name = record.name, input_count = #inputs,
          prod = output_known and amount or nil, pu = pu, cu = input_util, stock = stock_amount, stock_max = max_amount,
          activity_status = low_activity_status(material_output and limited, full, low_output or input_util and input_util < B.LOW),
        }
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.cell_name ~= b.cell_name then return a.cell_name < b.cell_name end
    if a.cell_id ~= b.cell_id then return a.cell_id < b.cell_id end
    return a.key < b.key
  end)
  return rows
end

function B.cell_power_graph(sidx, ports_only, period, measured, key)
  local records = scoped_cells(sidx)
  local _, _, flows = cell_totals(records, ports_only, period, measured, key)
  return PowerFlow.cell_graph(key, flows, measured)
end

return B
