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
local function residuals_with_stock(model_residuals, stock)
  local residuals = {}
  for key, residual in pairs(model_residuals) do residuals[key] = residual end
  for key, entry in pairs(stock) do
    if entry.count > 0 and not residuals[key] then residuals[key] = {} end
  end
  return residuals
end

-- A completed stock scan supplies known zeros for items, never for fluids.
---@return ProductionFlowStockEntry|nil entry
local function stock_for(key, stock, known)
  local entry = stock[key]
  if not entry and known and key:sub(1, 5) == "item/" then entry = { count = 0 } end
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

local function row_before(a, b)
  local order_a, order_b = B.STATUS[a.status].order, B.STATUS[b.status].order
  if order_a ~= order_b then return order_a < order_b end
  local severity_a, severity_b = math.abs(a.netp), math.abs(b.netp)
  if severity_a ~= severity_b then return severity_a > severity_b end
  return a.key < b.key
end

local SORT_VALUES = {
  deficit = function(row) return row.net < 0 and row.net or math.huge end,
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
  local function read(key)
    local totals = model.residuals[key]
    if not totals and include_inactive then totals = model.rates.nodes and model.rates.nodes[key] end
    return material_row(key, totals, graph, model, capacity, used, stock, known, include_inactive)
  end
  return read, stock, known
end

---@param sidx number|nil Surface index, passed through to the model and samplers.
---@param period number|nil Model sampling period, passed through unchanged.
---@return table[] rows Sorted by status, descending absolute netp, then material key.
---@return number seconds Model's measured window length.
---@return table<string, ProductionFlowStockEntry> stock Physical stock measurements.
---@return boolean known Whether items missing from stock can be treated as empty.
---@return table<string, table> totals Measured production and consumption rates per second.
function B.rows(sidx, period)
  local model = Model.build(sidx, period)
  local read, stock, known = B.material_reader(sidx, model)
  local residuals = residuals_with_stock(model.residuals, stock)
  local rows = {}
  for key in pairs(residuals) do
    local row = read(key)
    if row then rows[#rows + 1] = row end
  end
  table.sort(rows, row_before)
  return rows, model.seconds, stock, known, model.rates and model.rates.nodes or model.residuals
end

return B
