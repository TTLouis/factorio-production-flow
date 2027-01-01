local ForceScope = require("scripts.force_scope")
-- History reads completed sampler bins and chest scans without changing them.
local Sampler = require("scripts.sampler")
local Graph = require("scripts.graph")
local Rail = require("scripts.cell_rail")
local Transport = require("scripts.transport_flows")
local Cells = require("scripts.cells")
local PowerFlow = require("scripts.cell_power_flow")
local ElectricityBalance = require("scripts.electricity_balance")

local H = { OTHER = "other", LABS = "labs" }
local TICKS_PER_SECOND = 60
local MAX_BUCKETS = 60
local ROLLING_MIN_PERIOD = 3600
local ROLLING_BUCKETS = 3

local function candidate_recipes(key)
  local graph = storage.graph
  local node = graph and graph.nodes[key]
  local result = {}
  for _, name in ipairs(node and node.consumers or {}) do
    if not result[name] then
      local recipe = graph.recipes[name]
      local inputs, outputs = {}, {}
      for _, input in ipairs(recipe.ingredients) do
        inputs[input.key] = (inputs[input.key] or 0) + input.amount
      end
      for _, product in ipairs(recipe.products) do
        outputs[product.key] = (outputs[product.key] or 0) + product.amount
      end
      -- Returned inputs are catalysts. Credit a recipe to a single net output
      -- when possible, and keep ambiguous co-products together in Other uses.
      local amount = (inputs[key] or 0) - (outputs[key] or 0)
      if amount > 0 then
        local output
        for product, produced in pairs(outputs) do
          if product ~= key and produced > (inputs[product] or 0) then
            if output then output = H.OTHER; break end
            output = product
          end
        end
        result[name] = { key = output or H.OTHER, amount = amount }
      end
    end
  end
  return result
end

local function add_estimates(estimates, samples, recipes)
  if not samples or not recipes then return end
  for name, recipe in pairs(recipes) do
    local sample = samples[name]
    if sample and sample.c > 0 then
      local crafts = Sampler.normal_crafts(sample)
      if crafts > 0 then
        estimates[recipe.key] = (estimates[recipe.key] or 0) + crafts * recipe.amount
      end
    end
  end
end

local function material_totals(source, sidx, key, recipes)
  local made, used, estimates = 0, 0, {}
  local stats, crafts = source.bin.stat, source.bin.rec
  if sidx then
    local measured = stats[sidx][key]
    if measured then made, used = measured.i, measured.o end
    add_estimates(estimates, crafts[sidx], recipes)
  else
    for index, materials in pairs(stats) do
      local measured = materials[key]
      if measured then made, used = made + measured.i, used + measured.o end
      add_estimates(estimates, crafts[index], recipes)
    end
  end
  source.made, source.used, source.estimates = made, used, estimates
end

local function rate_points(result, sources, lab_input, rate_start_tick)
  local width = result.bucket_seconds * TICKS_PER_SECOND
  local first, index = rate_start_tick, 1
  local totals, points, duration = {}, {}, 0
  while first < result.end_tick do
    local visible = first >= result.start_tick
    local boundary = visible and result.end_tick or result.start_tick
    local last = math.min(boundary, (math.floor(first / width) + 1) * width)
    local made, used, seconds, seen_first, seen_last = 0, 0, 0, nil, nil
    local estimates = {}
    while sources[index] and sources[index].first < last do
      local source = sources[index]
      local left, right = math.max(first, source.first), math.min(last, source.last)
      if source.known and right > left then
        local fraction = (right - left) / (source.duration or (source.last - source.first))
        made = made + source.made * fraction
        used = used + source.used * fraction
        seconds = seconds + (right - left) / TICKS_PER_SECOND
        seen_first, seen_last = seen_first or left, right
        for key, amount in pairs(source.estimates) do
          estimates[key] = (estimates[key] or 0) + amount * fraction
        end
      end
      if source.last > last then break end
      index = index + 1
    end
    local point = { start_tick = seen_first or first, end_tick = seen_last or last, seconds = seconds }
    if seconds > 0 then
      point.partial = seconds * TICKS_PER_SECOND < point.end_tick - point.start_tick - 1e-6 or nil
      local estimated_total = 0
      for _, amount in pairs(estimates) do estimated_total = estimated_total + amount end
      local scale = estimated_total > used and used / estimated_total or 1
      if lab_input and used - estimated_total > 1e-9 then
        estimates[H.LABS] = used - estimated_total
      end
      point.made, point.used, point.net = made / seconds, used / seconds, (made - used) / seconds
      point.uses = {}
      for key, amount in pairs(estimates) do
        if key ~= H.OTHER and scale > 0 then
          local adjusted = amount * scale
          if visible then totals[key] = (totals[key] or 0) + adjusted end
          point.uses[key] = adjusted / seconds
        end
      end
    end
    points[#points + 1] = point
    if visible then duration = duration + seconds end
    first = last
  end
  return points, totals, duration
end

local function cell_material_amounts(graph, key)
  local made, used = {}, {}
  local node = graph.nodes[key]
  if not node then return made, used end
  for _, name in ipairs(node.producers) do
    if not made[name] then
      local normal, bonus = 0, 0
      for _, part in ipairs(graph.recipes[name].products) do
        if part.key == key then
          normal = normal + part.amount
          bonus = bonus + (part.prod or part.amount)
        end
      end
      made[name] = {normal=normal, bonus=bonus}
    end
  end
  for _, name in ipairs(node.consumers) do
    if not used[name] then
      local amount = 0
      for _, part in ipairs(graph.recipes[name].ingredients) do
        if part.key == key then amount = amount + part.amount end
      end
      used[name] = amount
    end
  end
  return made, used
end

local function cell_crafts(sample, shared)
  if not sample then return 0, 0 end
  local normal = Sampler.normal_crafts(sample)
  if not shared then return normal, sample.c - normal end
  local count = sample.c - shared.c
  if count <= 1e-9 then return 0, 0 end
  normal = math.max(0, normal - Sampler.normal_crafts(shared))
  return normal, math.max(0, count - normal)
end

local function cell_material_totals(source, bin, id, outputs, inputs, recipes, exclusive)
  local samples = bin.cell and bin.cell[id]
  local shared = exclusive and bin.cell_shared and bin.cell_shared[id]
  local made, used, estimates = 0, 0, {}
  if samples then
    for name, sample in pairs(samples) do
      local output, input = outputs[name], inputs[name]
      if output or input then
        local normal, bonus = cell_crafts(sample, shared and shared[name])
        if output then made = made + normal * output.normal + bonus * output.bonus end
        if input then
          used = used + normal * input
          local recipe = recipes and recipes[name]
          if recipe and normal > 0 then
            estimates[recipe.key] = (estimates[recipe.key] or 0) + normal * recipe.amount
          end
        end
      end
    end
  end
  source.made, source.used, source.estimates = made, used, estimates
end

-- The pinned card needs rates only. Read the same recorded coverage as
-- History, without computing stock estimates or recipe usage bands.
function H.card_rates(sidx, period, key, cell)
  local now = game.tick
  local result = {start_tick = now - period * TICKS_PER_SECOND, end_tick = now,
    bucket_seconds = math.ceil(period / MAX_BUCKETS)}
  local since = cell and math.floor((cell.since or 0) / TICKS_PER_SECOND) * TICKS_PER_SECOND
  local first = since and math.max(result.start_tick, since) or result.start_tick
  local sources = Sampler.history_sources(sidx, first, now, not cell)
  local outputs, inputs
  if cell then outputs, inputs = cell_material_amounts(Graph.get(), key) end
  for _, source in ipairs(sources) do
    if source.known then
      if cell then
        source.first = math.max(source.first, since)
        cell_material_totals(source, source.bin, cell.id, outputs, inputs)
      else
        material_totals(source, sidx, key)
      end
    end
  end
  local points, _, seconds = rate_points(result, sources, nil, result.start_tick)
  result.points, result.seconds = points, seconds
  return result
end

local function ranked_uses(totals)
  local keys = {}
  for key in pairs(totals) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b)
    if a == H.LABS or b == H.LABS then return a == H.LABS and b ~= H.LABS end
    if totals[a] == totals[b] then return a < b end
    return totals[a] > totals[b]
  end)
  return { table.unpack(keys, 1, math.min(3, #keys)) }
end

local function group_uses(points, keys, totals)
  local has_other = false
  for _, point in ipairs(points) do
    if point.uses then
      local unattributed = point.used
      for _, rate in pairs(point.uses) do unattributed = unattributed - rate end
      point.usage_detail = point.uses
      if unattributed > 1e-9 then
        point.usage_detail[H.OTHER] = unattributed
        if totals then totals[H.OTHER] = (totals[H.OTHER] or 0) + unattributed * point.seconds end
      end
      local bands, left = {}, point.used
      for _, key in ipairs(keys) do
        local rate = math.min(left, point.uses[key] or 0)
        bands[key], left = rate, left - rate
      end
      if left > 1e-9 then has_other = true end
      bands[H.OTHER] = left
      point.uses = bands
    end
  end
  return has_other
end

local function add_weighted_rates(target, rates, weight)
  for key, rate in pairs(rates) do target[key] = (target[key] or 0) + rate * weight end
end

-- Keep the non-overlapping buckets for period totals and stock. Only the
-- plotted rates use overlapping trailing windows, bounded by recorded runs.
local function rolling_points(points, window_ticks)
  local rolling, first = {}, 1
  for i, point in ipairs(points) do
    if point.made == nil or point.partial then
      rolling[i], first = point, i + 1
    else
      if i > 1 and points[i - 1].end_tick ~= point.start_tick then first = i end
      local end_tick = point.end_tick
      local start_tick = math.max(points[first].start_tick, end_tick - window_ticks)
      while points[first].end_tick <= start_tick do first = first + 1 end
      local duration = end_tick - start_tick
      local average = { start_tick = point.start_tick, end_tick = end_tick,
        average_start_tick = start_tick, made = 0, used = 0, uses = {}, usage_detail = {} }
      for j = first, i do
        local sample = points[j]
        local weight = (sample.end_tick - math.max(start_tick, sample.start_tick)) / duration
        average.made = average.made + sample.made * weight
        average.used = average.used + sample.used * weight
        add_weighted_rates(average.uses, sample.uses, weight)
        add_weighted_rates(average.usage_detail, sample.usage_detail, weight)
      end
      average.net = average.made - average.used
      rolling[i] = average
    end
  end
  return rolling
end

local function add_rolling(result, points)
  local rolling = rolling_points(points, result.rolling_seconds * TICKS_PER_SECOND)
  local has_other = false
  result.rolling_points = {}
  for i = #points - #result.points + 1, #points do
    local point = rolling[i]
    result.rolling_points[#result.rolling_points + 1] = point
    has_other = has_other or point.uses and (point.uses[H.OTHER] or 0) > 1e-9
  end
  return has_other
end

local function stock_scope(scan, fluid)
  if fluid then return scan.tanks end
  return scan.s
end

local function stock_count(snap, sidx, key, is_fluid)
  local scope = stock_scope(snap, is_fluid)
  if not scope then return nil end
  if sidx then
    local surface = scope[sidx]
    return surface and (surface[key] or 0)
  end
  if not next(scope) then return nil end
  local count = 0
  for _, surface in pairs(scope) do count = count + (surface[key] or 0) end
  return count
end

local function same_stock_scope(left, right, is_fluid)
  local left_scope, right_scope = stock_scope(left, is_fluid), stock_scope(right, is_fluid)
  for index in pairs(left_scope) do if not right_scope[index] then return false end end
  for index in pairs(right_scope) do if not left_scope[index] then return false end end
  return true
end

local function stock_net(source, scope, key)
  if not source.known then return nil end
  if source.stock_rate then return source.stock_rate * (source.last - source.first) end
  if not scope then return source.made - source.used end
  local net = 0
  for index in pairs(scope) do
    local materials = source.bin.stat[index]
    if not materials then return nil end
    local measured = materials[key]
    if measured then net = net + measured.i - measured.o end
  end
  return net
end

local function scoped_stock_sources(sources, scope, key)
  if not scope then return sources end
  local result = {}
  for _, source in ipairs(sources) do
    if source.known then
      local intervals = { { first = source.first, last = source.last, rate = 0 } }
      for index in pairs(scope) do
        local materials = source.bin.stat[index]
        local runs = source.bin.coverage and source.bin.coverage[index]
        if not materials or source.bin.coverage and not runs then intervals = {}; break end
        local duration = source.duration or (source.last - source.first)
        if runs then
          duration = 0
          for i = 1, #runs, 2 do duration = duration + (runs[i + 1] - runs[i]) * TICKS_PER_SECOND end
        end
        local measured = materials[key]
        local rate = measured and (measured.i - measured.o) / duration or 0
        local covered = {}
        for _, interval in ipairs(intervals) do
          if runs then
            for i = 1, #runs, 2 do
              local first = math.max(interval.first, runs[i] * TICKS_PER_SECOND)
              local last = math.min(interval.last, runs[i + 1] * TICKS_PER_SECOND)
              if last > first then covered[#covered + 1] = { first = first, last = last, rate = interval.rate + rate } end
            end
          else
            covered[#covered + 1] = { first = interval.first, last = interval.last, rate = interval.rate + rate }
          end
        end
        intervals = covered
      end
      -- Aggregate coverage means any surface was sampled. Stock requires every
      -- surface in its physical baseline, with each total divided by its own
      -- observed duration. Intersect those runs instead of bridging their gaps.
      for _, interval in ipairs(intervals) do
        result[#result + 1] = { first = interval.first, last = interval.last, known = true, stock_rate = interval.rate }
      end
    end
  end
  return result
end

local function matches_linked_stock(event, anchor)
  if event.surface_index and event.surface_index ~= anchor.surface then return false end
  if event.scope_mismatch then return nil end
  if event.has_buffers == false then return false end
  if event.has_buffers == nil or not event.surface_index
    or not event.buffer_sig or not event.buffer_rev then return nil end
  local scope = "," .. anchor.scope .. ","
  for unit in event.buffer_sig:gmatch("[^,]+") do
    if not scope:find("," .. unit .. ",", 1, true) then return false end
  end
  return true
end

local function add_stock_estimates(result, sources, from, to, old, new, scope, key, anchor)
  sources = scoped_stock_sources(sources, scope, key)
  local live = new == nil
  local tick, net, point_index = from, 0, 1
  local estimates, last_rate, last_rate_end = {}, nil, nil
  local interval_incomplete = result.stock_transport_truncated == true
  local from_start = anchor and anchor.start or from
  local to_start = anchor and anchor.end_start or to
  local crossings={}
  for _,event in ipairs(result.stock_events or {}) do
    local within = event.tick > from and event.tick <= to
    local arrival = event.arrival or event.tick
    local overlaps_start = from_start < from and event.tick > from_start and arrival <= from
    local overlaps_end = not live and (
      (anchor and event.arrival and event.arrival <= to and event.tick > to)
      or (to_start < to and event.tick > to_start and event.tick <= to))
    if (within or overlaps_start or overlaps_end) and (not scope or scope[event.surface_index]) then
      local matches = true
      if anchor then matches = matches_linked_stock(event, anchor) end
      if matches ~= false and (matches == nil or overlaps_start or overlaps_end or arrival <= from) then
        interval_incomplete = true
        result.stock_transport_incomplete = true
      elseif matches then
        crossings[#crossings+1] = event
      end
    end
  end
  local shipment_index, shipment_total, crossing_index = 1, 0, 1
  local function shipment_net(at)
    while crossings[shipment_index] and crossings[shipment_index].tick <= at do
      shipment_total = shipment_total + crossings[shipment_index].delta
      shipment_index = shipment_index + 1
    end
    return shipment_total
  end
  local completed = math.floor(result.end_tick / TICKS_PER_SECOND) * TICKS_PER_SECOND
  local function advance(stop, net_per_tick, extrapolated)
    while crossings[crossing_index] and crossings[crossing_index].tick <= stop do
      local event = crossings[crossing_index]
      if event.tick>tick and event.tick>=result.start_tick then
        estimates[#estimates+1]={tick=event.tick,net=net+(event.tick-tick)*net_per_tick,
          extrapolated=extrapolated,boundary=true,event=event}
      end
      crossing_index = crossing_index + 1
    end
    local start = result.start_tick
    if start > from and start > tick and start <= stop and start < to then
      estimates[#estimates + 1] = { tick = start, net = net + (start - tick) * net_per_tick,
        extrapolated = extrapolated }
    end
    while result.points[point_index] and result.points[point_index].end_tick <= stop do
      local at = result.points[point_index].end_tick
      if at > from and at < to and at > tick then
        estimates[#estimates + 1] = { tick = at, net = net + (at - tick) * net_per_tick,
          extrapolated = extrapolated }
      end
      point_index = point_index + 1
    end
    net = net + (stop - tick) * net_per_tick
    tick = stop
  end
  for _, source in ipairs(sources) do
    if source.last == completed and source.last <= from then
      -- A scan on or after the latest completed boundary can still use that
      -- immediately preceding observation for the remaining fractional second.
      local change = stock_net(source, scope, key)
      last_rate = change and change / (source.duration or (source.last - source.first)) or nil
      last_rate_end = source.last
    elseif source.last > tick then
      if source.first > tick then break end
      local change = stock_net(source, scope, key)
      if change == nil then break end
      local stop = math.min(source.last, to)
      local net_per_tick = change / (source.duration or (source.last - source.first))
      advance(stop, net_per_tick)
      last_rate, last_rate_end = net_per_tick, stop
      if tick == to then break end
    end
  end
  -- Completed-bin statistics never include the accumulating second. Forecast
  -- only its short tail, after a contiguous run reaches the current completed
  -- boundary. Older missing history or missing surface coverage stays a gap.
  local extrapolated = last_rate ~= nil and last_rate_end == completed and tick >= completed and to > tick
    and to - completed < TICKS_PER_SECOND and to <= result.end_tick
  if extrapolated then advance(to, last_rate, true) end
  if live then
    -- The final point follows the current time only when the short forecast
    -- above is supported; otherwise it stops at the last covered observation.
    local last = estimates[#estimates]
    if tick >= result.start_tick and tick > from and (not last or last.tick < tick) then
      estimates[#estimates + 1] = { tick = tick, net = net, extrapolated = extrapolated or nil }
    end
  elseif tick ~= to then
    return nil
  end
  table.sort(estimates,function(a,b) return a.tick<b.tick end)
  local unique={}
  for _,point in ipairs(estimates) do
    local previous=unique[#unique]
    if previous and previous.tick==point.tick then
      previous.boundary=previous.boundary or point.boundary;previous.event=previous.event or point.event
    else unique[#unique+1]=point end
  end
  for _, point in ipairs(unique) do if live or point.tick<to then
    result.stock[#result.stock + 1] = { tick = point.tick, measured = false, live = live or nil, joined = true,
      boundary=point.boundary,transport=point.event,extrapolated = point.extrapolated,
      transport_incomplete = anchor and interval_incomplete,
      count = math.max(0, old + point.net + shipment_net(point.tick)) }
  end end
  return true
end

local function stock_events(result,scans,sidx,key,first,last)
  if key:sub(1, 5) ~= "item/" then return {} end
  local force=game.forces and ForceScope.force()
  if not (force and force.valid and game.surfaces) then return {} end
  local scopes={}
  if sidx then scopes[sidx]=true else for _,scan in ipairs(scans) do for index in pairs(scan.s) do scopes[index]=true end end end
  local events,receipts={},{}
  for index in pairs(scopes) do
    local surface=game.surfaces[index]
    if surface and surface.valid then
      local observed,metadata=Transport.events(force,surface,last,(last-first)/60,{material=key:sub(6)})
      if metadata and metadata.provider then result.import_receipts=result.import_receipts or {} end
      for _,event in ipairs(observed or {}) do
        if event.material==key then
          -- Receipt markers are observations, independent of whether this
          -- engine version includes cargo in production statistics. Combine
          -- qualities arriving on the same tick without changing accounting.
          if event.kind=="received" and event.delta>0 and event.tick>=result.start_tick and event.tick<=last then
            local receipt=receipts[event.tick]
            if not receipt then
              receipt={tick=event.tick,count=0};receipts[event.tick]=receipt
              result.import_receipts=result.import_receipts or {}
              result.import_receipts[#result.import_receipts+1]=receipt
            end
            receipt.count=receipt.count+event.delta
          end
          if event.stats_included==false then events[#events+1]=event
          elseif event.stats_included==nil then result.stock_transport_incomplete=true end
        end
      end
      if metadata and metadata.provider then
        local coverage, seconds = metadata.coverage or {}, metadata.period_seconds or (last-first)/60
        if metadata.truncated or metadata.provider=="se" or metadata.received_partial or not metadata.coverage_known
          or (coverage.sent or 0) < seconds or (coverage.received or 0) < seconds then
          result.stock_transport_incomplete=true
        end
      end
    end
  end
  if result.import_receipts then table.sort(result.import_receipts,function(a,b)return a.tick<b.tick end) end
  table.sort(events,function(a,b) if a.tick~=b.tick then return a.tick<b.tick end;return a.key<b.key end)
  return events
end

local function stock_points(result, sources, scans, sidx, key, is_fluid)
  local previous, old
  for _, scan in ipairs(scans) do
    if scan.tick > result.end_tick then break end
    local count = stock_count(scan, sidx, key, is_fluid)
    if scan.tick >= result.start_tick then
      local joined
      if count ~= nil and old ~= nil and scan.tick > previous.tick and (sidx or same_stock_scope(previous, scan, is_fluid)) then
        local scope = not sidx and stock_scope(previous, is_fluid) or nil
        joined = add_stock_estimates(result, sources, previous.tick, scan.tick, old, count, scope, key)
      end
      if count ~= nil then
        result.stock[#result.stock + 1] = { tick = scan.tick, count = count, measured = true, joined = joined, boundary=true }
      end
    end
    previous, old = scan, count
  end
  if previous and old ~= nil and previous.tick < result.end_tick then
    local scope = not sidx and stock_scope(previous, is_fluid) or nil
    add_stock_estimates(result, sources, previous.tick, result.end_tick, old, nil, scope, key)
  end
end

local function history_window(period, stock_supported)
  local requested = period and period > 0 and period or settings.global["ssk-window-seconds"].value
  local now = game.tick
  local result = { start_tick = now - requested * TICKS_PER_SECOND, end_tick = now, seconds = 0,
    bucket_seconds = math.ceil(requested / MAX_BUCKETS), points = {}, usage_keys = {}, stock = {},
    stock_supported = stock_supported }
  local rate_start_tick = result.start_tick
  if requested >= ROLLING_MIN_PERIOD then
    result.rolling_seconds = result.bucket_seconds * ROLLING_BUCKETS
    rate_start_tick = rate_start_tick - result.rolling_seconds * TICKS_PER_SECOND
  end
  return result, rate_start_tick
end

-- Measured surface rates and stock from scans or estimates. Times are game
-- ticks, and missing rate buckets remain gaps in the chart.
function H.build(sidx, period, key)
  local force_data = ForceScope.data()
  local is_fluid = key:sub(1, 6) == "fluid/"
  local result, rate_start_tick = history_window(period, key:sub(1, 5) == "item/" or is_fluid)
  local now = result.end_tick
  local scans = result.stock_supported and force_data.stock_basis == "physical-storage-v2" and force_data.stock or {}
  local start_tick = result.start_tick
  -- A scan just before the visible range can still anchor estimates in it.
  for i = #scans, 1, -1 do
    if scans[i].tick < result.start_tick then
      start_tick = scans[i].tick
      break
    end
  end
  local sources = Sampler.history_sources(sidx, start_tick, now, true)
  local recipes = candidate_recipes(key)
  local separate_lookback = rate_start_tick < start_tick
  local recipe_start = separate_lookback and result.start_tick or rate_start_tick
  for _, source in ipairs(sources) do
    if source.known then
      material_totals(source, sidx, key, source.last > recipe_start and recipes or nil)
    end
  end
  local lab_inputs = result.stock_supported and not is_fluid and Graph.lab_inputs()
  local lab_input = lab_inputs and lab_inputs[key]
  result.points, result.usage_totals, result.seconds = rate_points(result, sources, lab_input, result.start_tick)
  result.usage_keys = ranked_uses(result.usage_totals)
  local has_other = group_uses(result.points, result.usage_keys, result.usage_totals)
  if result.rolling_seconds then
    local lookback = separate_lookback and Sampler.history_sources(sidx, rate_start_tick, now, true) or sources
    local points = result.points
    if lookback[1] and lookback[1].first < result.start_tick then
      -- The visible totals retain their fine cutoff. Build each rolling point
      -- from one set of sources so a coarse bin and its finer suffix cannot overlap.
      if separate_lookback then
        for _, source in ipairs(lookback) do
          if source.known then material_totals(source, sidx, key, recipes) end
        end
      end
      points = rate_points(result, lookback, lab_input, rate_start_tick)
      group_uses(points, result.usage_keys)
    end
    has_other = add_rolling(result, points) or has_other
  end
  if has_other then result.usage_keys[#result.usage_keys + 1] = H.OTHER end
  result.stock_events=stock_events(result,scans,sidx,key,start_tick,now)
  stock_points(result, sources, scans, sidx, key, is_fluid)
  return result
end

local function cell_source_duration(source, sidx, since)
  local runs = source.bin.coverage and source.bin.coverage[sidx]
  if not runs then return source.last - math.max(source.first, since) end
  local duration = 0
  for i = 1, #runs, 2 do
    local first, last = runs[i] * TICKS_PER_SECOND, runs[i + 1] * TICKS_PER_SECOND
    duration = duration + math.max(0, last - math.max(first, since))
  end
  return duration
end

local function cell_history_sources(sources, bins, cell, scope, outputs, inputs, recipes, exclusive)
  local result = {}
  local since = cell.since or 0
  for _, source in ipairs(sources) do
    local left = math.max(source.first, since)
    if source.known and source.last > left then
      local bin = source.bin
      local sample = bins[bin]
      if not sample then
        -- A coarse bin records only crafts after the cell was created. Weight
        -- its counts over that coverage, including runs outside the view.
        sample = {duration = cell_source_duration(source, scope, since)}
        cell_material_totals(sample, bin, cell.id, outputs, inputs, recipes, exclusive)
        bins[bin] = sample
      end
      if sample.duration > 0 then
        result[#result + 1] = {first = left, last = source.last, duration = sample.duration, known = true,
          made = sample.made, used = sample.used, estimates = sample.estimates, fine = not bin.secs}
      end
    end
  end
  return result
end

local function cell_poll(result)
  local data = ForceScope.data()
  local cycle = data.cycle
  local ticks, read_end = cycle and cycle.last, result.end_tick
  if type(ticks) ~= "number" or ticks <= 0 then
    -- A registry rebuild can reset the measured interval while saved bins remain.
    local budget = settings.global["ssk-entities-per-tick"]
    if not data.mlist or not budget or budget.value <= 0 then return end
    ticks = #data.mlist / budget.value
    -- First visits after rebuilding may only have a fraction of a pass's delta.
    if cycle and cycle.start then read_end = math.min(read_end, cycle.start) end
  end
  if ticks > TICKS_PER_SECOND
      and (not result.rolling_seconds or ticks * 2 >= result.bucket_seconds * TICKS_PER_SECOND) then
    return ticks, math.floor(read_end / TICKS_PER_SECOND) * TICKS_PER_SECOND
  end
end

-- Fine bins put the entire counter delta in the second the machine was read.
-- Spread it backward over one registry pass for plotting, bounded by continuous
-- coverage. Partial edges retain the full denominator so they cannot spike.
local function spread_cell_run(result, sources, first, last, poll_ticks, read_end)
  local left, right = sources[first].first, sources[last].last
  local plot_end = right
  if last == #sources and right > read_end - poll_ticks then
    -- Machines read at different points in the pass can still be missing from
    -- its latest spans. A full pass without any activity confirms idle instead.
    local complete = right - poll_ticks
    for i = last, first, -1 do
      local source = sources[i]
      if source.last <= complete then break end
      if source.made > 0 or source.used > 0 then plot_end = complete; break end
    end
  end

  local events, times = {}, {}
  local function change(tick, source, weight)
    local event = events[tick]
    if not event then
      event = {made = 0, used = 0, estimates = {}}
      events[tick] = event
      times[#times + 1] = tick
    end
    if source then
      event.made = event.made + source.made * weight
      event.used = event.used + source.used * weight
      add_weighted_rates(event.estimates, source.estimates, weight)
    end
  end
  change(left)
  change(right)
  for i = first, last do
    local source = sources[i]
    if source.made > 0 or source.used > 0 then
      local weight = (source.last - source.first) / source.duration / poll_ticks
      change(math.max(left, source.last - poll_ticks), source, weight)
      change(source.last, source, -weight)
    end
  end
  table.sort(times)
  local made, used, rates = 0, 0, {}
  for i = 1, #times - 1 do
    local at = times[i]
    if at >= plot_end then break end
    local following = math.min(times[i + 1], plot_end)
    local event, duration = events[at], following - at
    made, used = made + event.made, used + event.used
    add_weighted_rates(rates, event.estimates, 1)
    local estimates = {}
    for key, rate in pairs(rates) do
      if rate > 1e-12 then estimates[key] = rate * duration end
    end
    result[#result + 1] = {first = at, last = following, known = true, duration = duration,
      made = math.max(0, made) * duration, used = math.max(0, used) * duration, estimates = estimates}
  end
end

local function spread_cell_sources(sources, poll_ticks, read_end)
  local result, i = {}, 1
  while i <= #sources do
    local source = sources[i]
    if source.fine then
      local last = i
      while sources[last + 1] and sources[last + 1].fine and sources[last].last == sources[last + 1].first do
        last = last + 1
      end
      spread_cell_run(result, sources, i, last, poll_ticks, read_end)
      i = last + 1
    else
      result[#result + 1], i = source, i + 1
    end
  end
  return result
end

local function cell_power_material(cell, key)
  if not next(cell.power_members or {}) then return false end
  local members = Cells.power_members(cell)
  if not next(members) then return false end
  local _, internal = ElectricityBalance.cell_connections(cell)
  local power = PowerFlow.ports(members, cell.ports and cell.ports.inputs, internal)
  return power.inputs[key] or power.outputs[key]
end

local function cell_crafts_material(cell, outputs, inputs, points)
  for _, point in ipairs(points) do
    if point.seconds > 0 and (point.made > 0 or point.used > 0) then return true end
  end
  if not next(outputs) and not next(inputs) then return false end
  for _, machine in pairs(Cells.members(cell)) do
    local recipe = Sampler.current_recipe(machine)
    if outputs[recipe] or inputs[recipe] then return true end
  end
  return false
end

local function cell_stock_scans(force_data, result, cell)
  local scans = {}
  if force_data.stock_basis ~= "physical-storage-v2" then return scans end
  local anchor, since = nil, cell.since or 0
  for _, scan in ipairs(force_data.stock or {}) do
    if scan.tick > result.end_tick then break end
    if scan.tick >= since and scan.cells then
      if scan.tick < result.start_tick then
        anchor = scan
      else
        if anchor then scans[#scans + 1], anchor = anchor, nil end
        scans[#scans + 1] = scan
      end
    end
  end
  if anchor then scans[1] = anchor end
  return scans
end

local function cell_stock_events(result, cell, cells, first, key)
  local stops = {}
  local function collect(record)
    for unit, stop in pairs(record.stops or {}) do stops[unit] = stop end
    for _, id in ipairs(cells and cells.children and cells.children[record.id] or {}) do
      if cells.records[id] then collect(cells.records[id]) end
    end
  end
  collect(cell)
  if not next(stops) then return end

  local function cargo_count(cargo)
    local count = 0
    for _, item in ipairs(cargo) do
      if item.kind .. "/" .. item.name == key then count = count + item.count end
    end
    return count
  end
  local rows, truncated = Rail.read_history(stops, first)
  local events = {}
  for _, row in ipairs(rows) do
    if not row.pending and row.tick > first and row.tick <= result.end_tick then
      local delta = cargo_count(row.unloaded) - cargo_count(row.loaded)
      local stop = stops[row.stop]
      local legacy_buffers = row.has_buffers == nil and next(stop and stop.buffers or {}) ~= nil
      local missing_scope = row.has_buffers and (not row.surface_index or not row.buffer_sig or not row.buffer_rev)
      if row.scope_mismatch or legacy_buffers or missing_scope or (row.has_buffers and delta ~= 0) then
        events[#events + 1] = { tick = row.tick, arrival = row.arrival, delta = delta,
          surface_index = row.surface_index, has_buffers = row.has_buffers, buffer_sig = row.buffer_sig,
          buffer_rev = row.buffer_rev, scope_mismatch = row.scope_mismatch, key = "rail:" .. tostring(row.id or row.tick) }
      end
    end
  end
  table.sort(events, function(a, b)
    if a.tick ~= b.tick then return a.tick < b.tick end
    return a.key < b.key
  end)
  result.stock_events = events
  if truncated then
    result.stock_transport_truncated = true
    result.stock_transport_incomplete = true
  end
end

local function cell_stock_points(result, sources, scans, id, key, current)
  local previous, old, anchor
  local function estimate(tick, count, endpoint)
    if not (old ~= nil and tick > previous.tick) then return end
    if anchor.scope and anchor.rev and anchor.surface and endpoint
      and anchor.scope == endpoint.scope and anchor.surface == endpoint.surface and anchor.rev == endpoint.rev then
      anchor.end_start = endpoint.start
      return add_stock_estimates(result, sources, previous.tick, tick, old, count, nil, key, anchor)
    end
    result.stock_transport_incomplete = true
  end
  for _, scan in ipairs(scans) do
    local counts = scan.cells[id]
    local endpoint = {start = scan.start or scan.tick, scope = scan.cell_scopes and scan.cell_scopes[id],
      surface = scan.cell_surfaces and scan.cell_surfaces[id], rev = scan.cell_scope_revs and scan.cell_scope_revs[id]}
    local count = counts and (counts[key] or 0)
    if scan.tick >= result.start_tick then
      if count ~= nil then
        local joined = estimate(scan.tick, count, endpoint)
        result.stock[#result.stock + 1] = { tick = scan.tick, count = count, measured = true, joined = joined, boundary = true }
      elseif old ~= nil then
        result.stock_transport_incomplete = true
      end
    end
    previous, old, anchor = scan, count, endpoint
  end
  estimate(result.end_tick, nil, current)
end

-- Shared crafts use the same exclusive attribution as Balance. Linked stock
-- combines the cell's recorded rates, physical scans, and completed train visits.
function H.cell_history(period, key, cell, options)
  local result, rate_start_tick = history_window(period, false)
  local exclusive = not (options and options.exclusive == false)
  local outputs, inputs = cell_material_amounts(Graph.get(), key)
  local recipes = candidate_recipes(key)
  local poll_ticks, read_end = cell_poll(result)
  local since = cell.since or 0
  local first = math.max(result.start_tick, since)
  local force_data = ForceScope.data()
  local scans = cell_stock_scans(force_data, result, cell)
  local stock_start_tick = scans[1] and math.max(since, scans[1].tick) or first
  local source_first = math.min(first, stock_start_tick)
  local plot_first = math.max(math.min(result.start_tick, rate_start_tick - (poll_ticks or 0)), since)
  local plot_last = read_end or result.end_tick
  local sources, detailed, stock_sources = {}, nil, nil
  local bins = {}
  local scope = Sampler.cell_history_scope(cell)
  if scope and source_first < result.end_tick then
    local surface = scope
    if scope == 0 then surface = nil end
    local alternate = plot_first < plot_last and (plot_first ~= first or plot_last ~= result.end_tick)
      and {first = plot_first, last = plot_last} or nil
    -- A scan can change which resolution covers the oldest stock interval.
    -- Resolve that wider range independently to preserve the visible rate totals.
    local stock_window = source_first < first and {first = source_first, last = result.end_tick} or nil
    sources, detailed, stock_sources = Sampler.history_sources(surface, first, result.end_tick,
      false, alternate, stock_window)
    sources = cell_history_sources(sources, bins, cell, scope, outputs, inputs, recipes, exclusive)
    if detailed then detailed = cell_history_sources(detailed, bins, cell, scope, outputs, inputs, recipes, exclusive) end
    if stock_sources then stock_sources = cell_history_sources(stock_sources, bins, cell, scope, outputs, inputs, recipes, exclusive) end
  end
  result.points, result.usage_totals, result.seconds = rate_points(result, sources, nil, result.start_tick)
  if cell_power_material(cell, key) then
    result.power_material = true
    if not cell_crafts_material(cell, outputs, inputs, result.points) then
      result.power_only = true
      result.points, result.usage_totals, result.seconds = {}, nil, 0
      return result
    end
  end
  result.usage_keys = ranked_uses(result.usage_totals)
  local has_other = group_uses(result.points, result.usage_keys, result.usage_totals)
  local plot_points = result.points
  if poll_ticks then
    -- Keep measured bucket totals for the summary and use the allocation only
    -- for the plot and its tooltips. Include the preceding pass at the left edge.
    local spread = spread_cell_sources(plot_first >= plot_last and {} or detailed or sources, poll_ticks, read_end)
    plot_points = rate_points(result, spread, nil, rate_start_tick)
    has_other = group_uses(plot_points, result.usage_keys) or has_other
  elseif detailed and detailed[1] and detailed[1].first < result.start_tick then
    plot_points = rate_points(result, detailed, nil, rate_start_tick)
    group_uses(plot_points, result.usage_keys)
  end
  if result.rolling_seconds then
    has_other = add_rolling(result, plot_points) or has_other
  elseif poll_ticks then
    result.rolling_points = plot_points
  end
  if has_other then result.usage_keys[#result.usage_keys + 1] = H.OTHER end
  local current_scope, links = Rail.cell_buffer_scope(cell, force_data.production_cells)
  local current = force_data.cell_buffer_states and force_data.cell_buffer_states[cell.id]
  if current and (current.scope ~= current_scope or current.surface ~= cell.surface_index or current.links ~= links) then
    current = nil
  end
  if scans[1] then
    local rail_start_tick = math.max(since, scans[1].start or scans[1].tick)
    cell_stock_events(result, cell, force_data.production_cells, rail_start_tick, key)
    cell_stock_points(result, stock_sources or sources, scans, cell.id, key, current)
  end
  result.stock_supported = #result.stock > 0 or current_scope ~= nil
  return result
end

return H
