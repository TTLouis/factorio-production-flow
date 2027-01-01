local H = require("scripts.history")
local Sampler = require("scripts.sampler")
local Transport = require("scripts.transport_flows")
local original_events = Transport.events
local crossings, crossing_metadata = {}, {}
Transport.events = function(force, surface, last, seconds, filters)
  assert(force == game.forces.player and surface == game.surfaces[surface.index])
  local result = {}
  for _, event in ipairs(crossings) do
    if event.surface_index == surface.index and event.tick >= last - seconds * 60 and event.tick <= last
      and (not filters.material or event.material == "item/" .. filters.material) then result[#result + 1] = event end
  end
  return result, crossing_metadata
end
local material = "item/iron-plate"
local other = H.OTHER
prototypes = { get_entity_filtered = function() return {
  lab = { lab_inputs = { "modded-science", { name = "automation-science-pack" } } },
} end }

local function near(actual, expected)
  assert(actual and math.abs(actual - expected) < 1e-8, tostring(actual) .. " ~= " .. expected)
end

local function reset(tick)
  storage = { bins = {}, rings = {}, stock = {}, stock_basis = "physical-storage-v2" }
  settings = { global = { ["ssk-window-seconds"] = { value = 60 } } }
  game = { tick = tick, forces = { player = { index = 1, valid = true } }, surfaces = {
    { index = 1, valid = true }, { index = 2, valid = true }, { index = 3, valid = true } } }
  crossings, crossing_metadata = {}, {}
end

local function stats(made, used)
  return { [material] = { i = made, o = used } }
end

local function fine(second, first, second_surface, samples)
  storage.bins[second] = { id = second, stat = { first, second_surface }, rec = samples or {} }
end

local function scan(tick, first, second)
  local function inventory(count)
    if count == nil then return nil end
    return count == 0 and {} or { [material] = count }
  end
  storage.stock[#storage.stock + 1] = { tick = tick, s = {
    inventory(first), inventory(second),
  } }
end

local function stock_at(history, tick)
  for _, point in ipairs(history.stock) do
    if point.tick == tick then return point end
  end
end

local function totals(history)
  local made, used = 0, 0
  for _, point in ipairs(history.points) do
    if point.made then
      made = made + point.made * point.seconds
      used = used + point.used * point.seconds
    end
  end
  return made, used
end

-- Overlapping resolutions, a partial coarse bin, a measured idle surface, and
-- a missing fine stats sample are all different cases.
reset(150 * 60 + 30)
for sec = 50, 139 do fine(sec, stats(20, 4), stats(500, 0)) end
fine(125, nil, stats(500, 0))
fine(150, stats(1e6, 1e6)) -- Still accumulating.
storage.rings[1] = { secs = 60, bins = {
  { id = 0, secs = 60, stat = { stats(600, 0) }, rec = {} },
  { id = 1, secs = 60, stat = { stats(9999, 9999) }, rec = {} },
  { id = 2, secs = 30, stat = { stats(9999, 9999) }, rec = {} },
} }
local h = H.build(1, 600, material)
assert(h.end_tick == game.tick and h.start_tick == game.tick - 600 * 60)
assert(#h.points <= 61 and h.points[1].made == nil and h.points[#h.points].made == nil)
near(h.seconds, 139)
local made, used = totals(h)
near(made, 600 + 79 * 20)
near(used, 79 * 4)
local found_partial
for _, point in ipairs(h.points) do
  if point.partial then found_partial = true; near(point.seconds, 9) end
end
assert(found_partial, "a missing sample inside a bucket is distinguishable from a known zero")
local second_surface = H.build(2, 600, material)
near(second_surface.seconds, 90)
near(totals(second_surface), 45000)
assert(H.build(999, 600, material).seconds == 0)

-- Keep the finest coverage when the rolling start falls inside a coarse bin.
-- Fractional chart edges must neither lose nor duplicate the measured duration.
reset(130 * 60 + 30)
for sec = 70, 129 do fine(sec, stats(3, 1)) end
storage.rings[1] = { secs = 60, bins = {
  { id = 1, secs = 60, stat = { stats(6000, 0) }, rec = {} },
} }
h = H.build(1, 0, material)
near(h.seconds, 59.5)
near(totals(h), 178.5)

-- A completed 10-minute source replaces an incomplete minute prefix without
-- being counted alongside it. A fully covered next minute still stays fine.
reset(660 * 60)
for sec = 600, 659 do fine(sec, stats(2, 1)) end
storage.rings = {
  { secs = 60, bins = { { id = 0, secs = 60, stat = { stats(500, 0) }, rec = {} } } },
  { secs = 600, bins = { { id = 0, secs = 600, stat = { stats(600, 300) }, rec = {} } } },
}
h = H.build(1, 36000, material)
near(h.seconds, 660)
near(totals(h), 720)

reset(10 * 60)
local a, b, c, d, x = "item/gear", "fluid/oil", "item/circuit", "item/belt", "item/unused"
local function input(key, amount) return { key = key, amount = amount } end
local function recipe(ingredients, ...)
  return { ingredients = ingredients, products = { ... } }
end
local single = { input(material, 1) }
local catalyst = "item/catalyst"
storage.graph = { nodes = { [material] = { consumers = { "a", "a", "a2", "b", "c", "d", "multi", "return_all", "x" } } },
  recipes = {
    a = recipe({ input(material, 4), input(material, 1), input(catalyst, 3) },
      input(a, 1), input(material, 2), input(catalyst, 3)),
    a2 = recipe(single, input(a, 2)), b = recipe(single, input(b, 1)), c = recipe(single, input(c, 1)),
    d = recipe(single, input(d, 1)), multi = recipe(single, input(a, 1), input(b, 1)),
    return_all = recipe(single, input(material, 1), input(x, 1)), x = recipe(single, input(x, 1)),
  } }
local function crafts(c, p) return { c = c, p = p or 0 } end
fine(0, stats(2, 12), stats(0, 100), {
  { a = crafts(4, 4), a2 = crafts(2), b = crafts(7), c = crafts(4), d = crafts(1), multi = crafts(3), return_all = crafts(99) },
  { x = crafts(100) },
})
fine(1, stats(6, 100), {}, { { b = crafts(2), c = crafts(1), d = crafts(10) } })
fine(2, stats(1, 0), {}, { { x = crafts(1000) } })
fine(3, stats(0, 20), {}, { { untracked = crafts(50) } })
fine(4, {}, {})
h = H.build(1, 10, material)
assert(table.concat(h.usage_keys, ",") == table.concat({ d, b, a, other }, ","))
local first, next_point, third, fourth, idle, gap = table.unpack(h.points, 1, 6)
near(first.made, 2); near(first.used, 12); near(first.net, -10)
near(first.uses[a], 8 * 12 / 23); near(first.uses[b], 7 * 12 / 23); near(first.uses[d], 12 / 23)
near(first.uses[other], 7 * 12 / 23)
near(first.usage_detail[c], 4 * 12 / 23)
near(first.usage_detail[other], 3 * 12 / 23)
near(h.usage_totals[c], 4 * 12 / 23 + 1)
near(next_point.uses[d], 10); near(next_point.uses[a], 0)
near(third.uses[other], 0); near(fourth.uses[other], 20)
assert(idle.made == 0 and idle.used == 0 and gap.made == nil and gap.used == nil)
assert(H.build(2, 10, material).usage_keys[1] == x)
for _, point in ipairs(h.points) do
  if point.uses then
    local sum = 0
    for _, key in ipairs(h.usage_keys) do sum = sum + point.uses[key] end
    near(sum, point.used)
    local detailed = 0
    for _, rate in pairs(point.usage_detail) do detailed = detailed + rate end
    near(detailed, point.used)
  end
end

-- A productivity payout can occur while a regular craft is still in progress.
-- It must not receive any of the material consumption in that time bucket.
reset(60)
storage.graph = { nodes = { [material] = { consumers = { "a", "b" } } }, recipes = {
  a = recipe(single, input(a, 1)), b = recipe(single, input(b, 1)),
} }
fine(0, stats(0, 2), nil, { { a = { c = 1, n = 0 }, b = { c = 2, n = 1 } } })
h = H.build(1, 1, material)
assert(h.usage_totals[a] == nil)
near(h.usage_totals[b], 1)
near(h.usage_totals[other], 1)

-- Science consumption left after recipes is estimated lab use. Keep ambiguous
-- recipe outputs separate, and recognise modded lab inputs from prototypes.
reset(60)
local science = "item/modded-science"
local science_input = { input(science, 1) }
storage.graph = { nodes = { [science] = { consumers = { "a", "multi" } } }, recipes = {
  a = recipe(science_input, input(a, 1)), multi = recipe(science_input, input(a, 1), input(b, 1)),
} }
fine(0, { [science] = { i = 3, o = 9 } }, { [science] = { i = 0, o = 5 } }, { { a = crafts(2), multi = crafts(1) } })
h = H.build(1, 1, science)
near(h.points[1].used, 9)
near(h.usage_totals[H.LABS], 6)
near(h.usage_totals[a], 2)
near(h.usage_totals[other], 1)
local labs_only = H.build(2, 3600, science)
assert(#labs_only.usage_keys == 1 and labs_only.usage_keys[1] == H.LABS)
near(labs_only.rolling_points[#labs_only.rolling_points].uses[H.LABS], 5)

-- Rolling windows are trailing, duration-weighted, and independent of the
-- raw buckets used for totals. An incomplete newest bucket only adds its own time.
reset(2700 * 60)
storage.graph = { nodes = { [material] = { consumers = { "a" } } }, recipes = { a = recipe(single, input(a, 1)) } }
storage.rings[1] = { secs = 600, bins = {} }
for id = 0, 3 do
  local made_rate, used_rate = 10 * (id + 1), 8 * (id + 1)
  storage.rings[1].bins[id] = { id = id, secs = 600, stat = { stats(made_rate * 600, used_rate * 600) },
    rec = { { a = crafts(used_rate * 300) } } }
end
for sec = 2400, 2699 do fine(sec, stats(50, 40), nil, { { a = crafts(20) } }) end
h = H.build(1, 36000, material)
near(h.rolling_seconds, 1800)
local newest = h.rolling_points[#h.rolling_points]
near(newest.average_start_tick, 900 * 60)
near(newest.end_tick, 2700 * 60)
near(newest.made, 35); near(newest.used, 28); near(newest.net, 7)
near(newest.usage_detail[a], 14); near(newest.uses[a], 14); near(newest.uses[other], 14)
near(h.points[#h.points].made, 50); near(h.seconds, 2700)
local raw_made, raw_used = totals(h)
near(raw_made, 75000); near(raw_used, 60000); near(h.usage_totals[a], 30000)
assert(H.build(1, 600, material).rolling_points == nil)
for _, window in ipairs({ {3600, 180}, {180000, 9000}, {900000, 45000}, {3600000, 180000} }) do
  near(H.build(1, window[1], material).rolling_seconds, window[2])
end
storage.rings[1].bins[2] = nil
h = H.build(1, 36000, material)
newest = h.rolling_points[#h.rolling_points]
near(newest.average_start_tick, 1800 * 60)
near(newest.made, (600 * 40 + 300 * 50) / 900)
storage.bins[2600] = nil
h = H.build(1, 36000, material)
assert(h.rolling_points[#h.rolling_points].partial, "A gap within a bucket stays a gap in the rolling chart")

-- Earlier samples warm the plotted average without changing visible period totals.
reset(7200 * 60 + 30)
storage.graph = { nodes = { [material] = { consumers = { "a", "b" } } }, recipes = {
  a = recipe(single, input(a, 1)), b = recipe(single, input(b, 1)),
} }
for sec = 3420, 3599 do fine(sec, stats(0, 3), nil, { { b = crafts(3) } }) end
for sec = 3600, 3659 do fine(sec, stats(90, 9), nil, { { a = crafts(9) } }) end
h = H.build(1, 3600, material)
local leading = h.rolling_points[1]
near(leading.start_tick, h.start_tick)
near(leading.average_start_tick, 3480 * 60)
near(leading.made, 30); near(leading.used, 5)
near(leading.uses[a], 3); near(leading.uses[other], 2)
near(leading.usage_detail[b], 2)
assert(#h.rolling_points == #h.points and #h.usage_keys == 2 and h.usage_keys[1] == a and h.usage_keys[2] == other)
assert(h.usage_totals[b] == nil, "Earlier usage must not affect the visible rankings or totals")
near(h.seconds, 59.5); near(h.usage_totals[a], 59.5 * 9)
storage.bins[3599] = nil
h = H.build(1, 3600, material)
near(h.rolling_points[1].average_start_tick, 3600 * 60)
near(h.rolling_points[1].made, 90)

reset(7190 * 60)
storage.rings[1] = { secs = 60, bins = {
  { id = 59, secs = 60, stat = { stats(900, 0) }, rec = {} },
} }
for sec = 3590, 3599 do fine(sec, stats(90, 0)) end
h = H.build(1, 3600, material)
near(h.points[1].seconds, 10)
near(h.points[1].made, 90)
near(h.seconds, 10)
near(h.rolling_points[1].average_start_tick, 3540 * 60)
near(h.rolling_points[1].made, 15)

reset(12 * 60 + 20)
for sec = 0, 11 do
  fine(sec, stats(sec < 5 and 20 or 0, sec >= 5 and sec < 10 and 10 or 0), stats(500, 0))
end
scan(30, 100, 700)
scan(630, 130, 900)
scan(690, 0, 1000)
storage.chest_stock = { batch = { s = { { [material] = 1e6 } } } }
h = H.build(1, 12, material)
assert(stock_at(h, 30).measured and stock_at(h, 630).measured and stock_at(h, 690).measured)
assert(not stock_at(h, 30).joined and stock_at(h, 630).joined and stock_at(h, 690).joined)
near(stock_at(h, 30).count, 100); near(stock_at(h, 630).count, 130); near(stock_at(h, 690).count, 0)
assert(not stock_at(h, 300).measured)
near(stock_at(h, 300).count, 190)
near(stock_at(h, 600).count, 140)
assert(h.stock[#h.stock].live and h.stock[#h.stock].extrapolated and h.stock[#h.stock].tick == game.tick,
  "a supported fractional-second tail reaches the current time")
near(h.stock[#h.stock].count, 0)
near(stock_at(H.build(2, 12, material), 300).count, 2950)
near(stock_at(H.build(nil, 12, material), 300).count, 3140)
local water = "fluid/water"
local no_tanks = H.build(1, 12, water)
assert(no_tanks.stock_supported and #no_tanks.stock == 0, "Legacy scans must not appear as zero tank stock")
assert(#H.build(999, 12, material).stock == 0)

for second = 0, 11 do
  storage.bins[second].stat[1][water] = { i = 12, o = 2 }
  storage.bins[second].stat[2][water] = { i = 100, o = 0 }
end
storage.stock[2].tanks = {[1]={[water]=25.5}}
storage.stock[3].tanks = {[1]={[water]=35.5}}
local surface_events = Transport.events
Transport.events = function() error("Fluid history must not request item receipts") end
local tank_history = H.build(1, 12, water)
assert(not stock_at(tank_history, 30) and not stock_at(tank_history, 630).joined)
near(stock_at(tank_history, 630).count, 25.5)
near(stock_at(tank_history, 660).count, 30.5)
assert(stock_at(tank_history, 690).measured and stock_at(tank_history, 690).joined)
near(stock_at(tank_history, 690).count, 35.5)
near(stock_at(tank_history, game.tick).count, 35.5 + 50 / 6)
local all_tanks = H.build(nil, 12, water)
near(stock_at(all_tanks, 660).count, 30.5)
near(stock_at(all_tanks, game.tick).count, 35.5 + 50 / 6)
assert(not all_tanks.import_receipts and #all_tanks.stock_events == 0)
storage.stock[3].tanks[2] = {}
assert(not stock_at(H.build(nil, 12, water), 690).joined, "Different tank scopes must not join")
assert(stock_at(H.build(2, 12, water), 690).count == 0, "Covered empty tank stock must be measured as zero")
Transport.events = surface_events

local clipped = H.build(1, 10, material)
assert(not stock_at(clipped, 30) and stock_at(clipped, 300))
assert(clipped.stock[1].tick == clipped.start_tick and not clipped.stock[1].measured,
  "a complete scan interval should fill the visible time axis from its left edge")
near(stock_at(clipped, 300).count, 190)
storage.bins[4] = nil
h = H.build(1, 12, material)
assert(stock_at(h, 30) and stock_at(h, 630) and not stock_at(h, 300), "no estimates over a rate gap")
assert(not stock_at(h, 630).joined, "a measured scan following a gap must start a new run")
assert(stock_at(h, 660) and stock_at(h, 660).count >= 0, "later interval can still be estimated")
fine(4, stats(20, 0), stats(500, 0))
table.insert(storage.stock, 2, { tick = 390, s = { [2] = { [material] = 800 } } })
h = H.build(1, 12, material)
assert(stock_at(h, 30) and stock_at(h, 630) and not stock_at(h, 300), "no estimates over a missing surface scan")
assert(not stock_at(h, 390), "unscanned surface must not appear as an empty chest scan")
assert(not stock_at(H.build(nil, 12, material), 300), "aggregate scope changed between scans")

reset(6 * 60 + 15)
for sec = 0, 5 do fine(sec, stats(4, 1), stats(9, 2)) end
scan(3 * 60, 20, 30)
local last_scan = storage.stock[1]
h = H.build(1, 20, material)
local last = h.stock[#h.stock]
assert(last.live and last.extrapolated and not last.measured and last.tick == game.tick)
near(last.count, 29.75)
near(stock_at(h, last_scan.tick).count, 20)
near(stock_at(H.build(nil, 20, material), 360).count, 80)
near(stock_at(H.build(nil, 20, material), game.tick).count, 82.5)
near(h.seconds, 6)
made, used = totals(h); near(made, 24); near(used, 6)
fine(6, stats(1e6, 0), stats(1e6, 0)) -- The current accumulating bin is not a measurement.
game.tick = 6 * 60 + 30
h = H.build(1, 20, material)
near(h.stock[#h.stock].count, 30.5)
assert(h.stock[#h.stock].tick == game.tick and h.stock[#h.stock].extrapolated)
near(h.seconds, 6)
made, used = totals(h); near(made, 24); near(used, 6)
game.tick = 9 * 60
for sec = 6, 8 do fine(sec, stats(4, 1), stats(9, 2)); storage.bins[sec].stat[3] = stats(100, 0) end
h = H.build(1, 20, material)
near(h.stock[#h.stock].count, 38)
assert(h.stock[#h.stock].tick == game.tick and storage.stock[1] == last_scan and #storage.stock == 1)
near(stock_at(H.build(nil, 20, material), game.tick).count, 110)
local tail = H.build(1, 2, material)
assert(tail.stock[1].tick == tail.start_tick and tail.stock[1].live,
  "a scan before the visible range must still anchor live estimates")
storage.bins[7] = nil
h = H.build(1, 20, material)
last = h.stock[#h.stock]
assert(last.live and last.tick == 420, "stop at gaps even when there are later rates")
near(last.count, 32)

-- Extrapolation is limited to the current incomplete second. It cannot make
-- stale or retained suffix history contiguous with a scan across missing data.
reset(6 * 60 + 15)
scan(3 * 60, 20, 30)
assert(#H.build(1, 20, material).stock == 1, "a scan alone cannot forecast stock")
for sec = 0, 5 do fine(sec, stats(4, 1), stats(9, 2)) end
storage.bins[4] = nil
h = H.build(1, 20, material)
assert(h.stock[#h.stock].tick == 240 and not h.stock[#h.stock].extrapolated,
  "later current rates cannot bridge a genuine gap")
storage.bins[4] = nil; storage.bins[3] = nil
h = H.build(1, 20, material)
assert(#h.stock == 1, "a retained suffix cannot bridge discarded history after a scan")
fine(3, stats(4, 1), stats(9, 2)); fine(4, stats(4, 1), stats(9, 2))
storage.bins[5].stat[1] = nil
h = H.build(1, 20, material)
assert(h.stock[#h.stock].tick == 300 and not h.stock[#h.stock].extrapolated,
  "another surface's newest coverage does not extend the selected scope")
local scoped = H.build(2, 20, material)
assert(scoped.stock[#scoped.stock].tick == game.tick and scoped.stock[#scoped.stock].extrapolated)
near(scoped.stock[#scoped.stock].count, 52.75)
local combined = H.build(nil, 20, material)
assert(combined.stock[#combined.stock].tick == 300,
  "aggregate estimates require the latest scan's whole surface scope")
fine(5, stats(4, 1), stats(9, 2))
game.tick = 7 * 60
h = H.build(1, 20, material)
assert(h.stock[#h.stock].tick == 360 and not h.stock[#h.stock].extrapolated,
  "a missing complete second is stale history, not a fractional tail")

-- A measurement on the completed boundary can anchor a current forecast. A
-- measurement inside the current second also closes interpolation without
-- discarding the whole preceding interval; that actual scan remains unchanged.
reset(6 * 60 + 15)
for sec = 0, 5 do fine(sec, stats(4, 1), stats(9, 2)) end
scan(360, 20, 30)
h = H.build(1, 20, material)
assert(h.stock[#h.stock].tick == game.tick and h.stock[#h.stock].extrapolated)
near(h.stock[#h.stock].count, 20.75)
storage.stock = {}
scan(6 * 60 + 5, 20, 30)
h = H.build(1, 20, material)
assert(h.stock[#h.stock].tick == game.tick and h.stock[#h.stock].extrapolated,
  "a scan inside the current second can anchor its remaining fractional tail")
near(h.stock[#h.stock].count, 20.5)
storage.stock = {}
scan(180, 20, 30); scan(game.tick, 60, 80)
local newest_scan = storage.stock[2]
h = H.build(1, 20, material)
assert(stock_at(h, 360) and stock_at(h, game.tick).joined,
  "a fractional newest measured scan retains its preceding estimated interval")
near(stock_at(h, 360).count, 29)
assert(stock_at(h, game.tick).measured and not stock_at(h, game.tick).extrapolated)
near(stock_at(h, game.tick).count, 60)
assert(storage.stock[2] == newest_scan and newest_scan.s[1][material] == 60)
made, used = totals(h); near(made, 24); near(used, 6)

reset(6 * 60 + 45)
for sec = 0, 5 do fine(sec, stats(0, 8)) end
scan(360, 2)
h = H.build(1, 20, material)
assert(h.stock[#h.stock].extrapolated and h.stock[#h.stock].tick == game.tick)
near(h.stock[#h.stock].count, 0)

reset(6 * 60)
for sec = 0, 5 do fine(sec, stats(sec < 3 and 0 or 100, sec < 3 and 100 or 0)) end
scan(0, 1)
scan(360, 1)
h = H.build(1, 6, material)
near(stock_at(h, 180).count, 0)
near(stock_at(h, 360).count, 1)
storage.stock_basis = "legacy-logistic-network"
assert(#H.build(1, 6, material).stock == 0)

-- Physical crossings change the estimate on their observed boundary, never
-- before it. Later scans reset the baseline without spreading their residual
-- backwards through the earlier production/transport history.
local function event(tick, delta, surface, included, name)
  return {key=tostring(#crossings+1),tick=tick,delta=delta,surface_index=surface or 1,
    material=name or material,stats_included=included,kind=delta<0 and "sent" or "received",provider="se"}
end
reset(600)
for sec=0,9 do fine(sec,stats(2,1),stats(0,0)) end
scan(0,100,50)
crossings[1]=event(150,-10,1,false)
crossings[2]=event(330,20,1,false)
h=H.build(1,10,material)
near(stock_at(h,120).count,102)
near(stock_at(h,150).count,92.5)
near(stock_at(h,180).count,93)
near(stock_at(h,330).count,115.5)
near(stock_at(h,600).count,120)
assert(stock_at(h,150).boundary and stock_at(h,150).transport==crossings[1])
assert(stock_at(h,330).boundary and stock_at(h,330).transport==crossings[2])
made,used=totals(h);near(made,20);near(used,10)
scan(480,80,50)
crossings[3]=event(480,5,1,false)
h=H.build(1,10,material)
near(stock_at(h,330).count,115.5)
near(stock_at(h,480).count,80)
near(stock_at(h,600).count,82)
assert(stock_at(h,480).measured and stock_at(h,480).boundary,
  "a measured scan resets the estimate and owns same-tick transport")

reset(600)
for sec=0,9 do fine(sec,stats(2,1),stats(0,0)) end
scan(0,100,50)
crossings[1]=event(150,-10,1,true)
h=H.build(1,10,material)
near(stock_at(h,600).count,110)
assert(not stock_at(h,150),"a crossing already included in statistics cannot be added again")
crossings[1]=event(150,20,1,nil)
h=H.build(1,10,material)
near(stock_at(h,600).count,110)
assert(h.stock_transport_incomplete and not stock_at(h,150),
  "unverified statistics accounting is disclosed, never guessed")
crossings={};crossing_metadata={provider="se"}
h=H.build(1,10,material)
near(stock_at(h,600).count,110)
assert(h.stock_transport_incomplete and #h.stock_events==0,
  "an unknown SE receipt cannot create a positive stock event")
crossings={};crossing_metadata={provider="sa",received_partial=true}
h=H.build(1,10,material)
near(stock_at(h,600).count,110)
assert(h.stock_transport_incomplete and #h.stock_events==0,
  "an unknown cargo receipt cannot create a positive stock event")
crossing_metadata={provider="sa",coverage_known=true,period_seconds=10,coverage={sent=10,received=5}}
h=H.build(1,10,material)
assert(h.stock_transport_incomplete,"lost receipt coverage must mark the estimate incomplete")
crossing_metadata.coverage.received=10
h=H.build(1,10,material)
assert(not h.stock_transport_incomplete,"complete independent SA boundaries permit a complete estimate")

reset(600)
for sec=0,9 do fine(sec,stats(2,1),stats(0,0)) end
scan(0,100,50)
crossings[1]=event(150,-10,1,false)
crossings[2]=event(150,10,2,false)
crossings[3]=event(180,1000,3,false)
h=H.build(nil,10,material)
near(stock_at(h,150).count,152.5)
near(stock_at(h,600).count,160)
assert(#h.stock_events==2,"aggregate scope cannot include an unscanned surface")
scan(300,100,nil)
crossings={event(400,-10,1,false),event(400,10,2,false)}
h=H.build(nil,10,material)
near(stock_at(h,400).count,100+100/60-10)
near(stock_at(h,600).count,95)
assert(stock_at(h,300).measured and not stock_at(h,300).joined,
  "a changed aggregate scan scope establishes a new baseline")

-- A coarse source still yields every requested chart point around shipment
-- boundaries. Aggregate interpolation uses only surfaces in the anchored scan,
-- including the historical interval before a later measured reset.
reset(600)
storage.rings={{secs=60,bins={{id=0,secs=10,first=0,last=10,
  stat={stats(20,10),stats(0,0),stats(1000,0)},rec={},
  coverage={[0]={0,10},[1]={0,10},[2]={0,10},[3]={0,10}}}}}}
scan(0,100,50);scan(600,200,50)
crossings[1]=event(150,-10,1,false)
crossings[2]=event(330,20,1,false)
h=H.build(nil,10,material)
near(stock_at(h,60).count,151)
near(stock_at(h,120).count,152)
near(stock_at(h,150).count,142.5)
near(stock_at(h,180).count,143)
near(stock_at(h,300).count,145)
near(stock_at(h,330).count,165.5)
near(stock_at(h,540).count,169)
near(stock_at(h,600).count,250)
assert(stock_at(h,600).measured and stock_at(h,600).boundary)

-- Any-surface coarse coverage cannot stand in for the full physical scan scope.
-- Each surface's net total also has its own observed duration in that bin.
reset(600)
storage.rings={{secs=60,bins={{id=0,secs=10,first=0,last=10,
  stat={stats(10,0),stats(20,0)},rec={},
  coverage={[0]={0,10},[1]={0,5},[2]={0,10}}}}}}
scan(0,100,50)
h=H.build(nil,10,material)
near(stock_at(h,300).count,170)
assert(h.stock[#h.stock].tick==300 and not stock_at(h,360),
  "aggregate stock stops when one anchored surface loses coarse coverage")
near(stock_at(H.build(1,10,material),300).count,110)
near(stock_at(H.build(2,10,material),600).count,70)

-- An internal hole remains a gap even if another surface covers the whole bin.
storage.rings[1].bins[1].coverage[1]={0,3,5,10}
h=H.build(nil,10,material)
assert(h.stock[#h.stock].tick==180 and not stock_at(h,240),
  "aggregate stock cannot bridge a hole hidden by any-surface coverage")
near(stock_at(h,180).count,150+10*3/8+20*3/10)
scan(300,100,50)
h=H.build(nil,10,material)
assert(stock_at(h,300).measured and not stock_at(h,300).joined)
near(stock_at(h,600).count,150+10*5/8+20*5/10)

-- A dense observed ledger retains every actual boundary and exact running
-- total, including simultaneous events, without changing production totals.
reset(600)
for sec=0,9 do fine(sec,stats(2,1)) end
scan(0,10000)
for i=1,4096 do crossings[i]=event(math.ceil(i/8),-1,1,false) end
h=H.build(1,10,material)
near(stock_at(h,1).count,10000+1/60-8)
near(stock_at(h,512).count,10000+512/60-4096)
near(stock_at(h,600).count,5914)
made,used=totals(h);near(made,20);near(used,10)

-- Balance's receipt overlay is observation-only. Qualities at one arrival
-- share a marker; lookback/export/foreign/material events cannot leak into it.
reset(600)
for sec=0,9 do fine(sec,stats(2,1)) end
scan(0,100)
crossings={event(150,100,1,false),event(330,20,1,true),event(330,7,1,nil),
  event(450,-3,1,false),event(360,99,2,false),event(370,55,1,false,"item/copper-plate"),event(700,50,1,false)}
h=H.build(1,5,material)
assert(#h.import_receipts==1 and h.import_receipts[1].tick==330 and h.import_receipts[1].count==27,
  "receipt markers must use visible local arrivals and sum their qualities")
near(stock_at(h,600).count,207)
made,used=totals(h);near(made,10);near(used,5)
assert(#h.stock_events==2,"receipt overlay changed independent stock accounting")
storage.stock={}
h=H.build(1,5,material)
assert(#h.stock==0 and #h.import_receipts==1,"receipts must remain visible before the first stock scan")
assert(not H.build(1,5,"fluid/water").import_receipts,"item receipts leaked into fluid history")
crossings={};crossing_metadata={provider="se"}
h=H.build(1,5,material)
assert(#h.import_receipts==0,"unknown SE receipts must never invent an import marker")
crossings={};crossing_metadata={provider="sa",received_partial=true}
h=H.build(1,5,material)
assert(#h.import_receipts==0,"unknown cargo receipts must never invent an import marker")

reset(600)
fine(6, stats(3, 7))
fine(7, {})
fine(9, stats(8, 2))
h = H.card_rates(1, 4, material)
near(h.points[1].net, -4)
near(h.points[2].net, 0)
assert(h.points[3].net == nil, "missing coverage must stay a gap")
near(h.points[4].net, 6)

storage.graph = {nodes = {[material] = {producers = {"smelt", "smelt"}, consumers = {"gear", "gear"}}},
  recipes = {
    smelt = {products = {{key = material, amount = 1, prod = 1}, {key = material, amount = 2, prod = 0}}},
    gear = {ingredients = {{key = material, amount = 2}, {key = material, amount = 1}}},
  }}
storage.bins[6].cell = {[2] = {smelt = {c = 99, n = 99}}}
storage.bins[7].cell = {[2] = {smelt = {c = 3, n = 2}, gear = {c = 2, n = 2}}, [3] = {smelt = {c = 20, n = 20}}}
h = H.card_rates(1, 4, material, {id = 2, since = 7 * 60})
assert(h.points[1].made == nil and h.points[3].made == nil, "chart must honor the cell's creation and coverage")
near(h.points[2].made, 7)
near(h.points[2].used, 6)
near(h.points[4].net, 0)

-- Two cells sharing an output and some machines retain separate craft histories.
local cell_graph = {nodes = {[material] = {producers = {"smelt"}, consumers = {"gear", "multi"}}},
  recipes = {
    smelt = recipe({}, {key = material, amount = 1, prod = 1}, {key = material, amount = 2, prod = 0}),
    gear = recipe({input(material, 3)}, input(a, 1)),
    multi = recipe({input(material, 1)}, input(a, 1), input(b, 1)),
  }}
reset(10 * 60)
storage.graph = cell_graph
fine(5, stats(100, 200), stats(800, 700))
fine(6, stats(100, 200), stats(800, 700))
fine(7, nil, stats(800, 700))
fine(8, {}, stats(800, 700))
fine(9, {}, stats(800, 700))
storage.bins[5].cell = {[2] = {smelt = {c = 100, n = 100}}}
storage.bins[6].cell = {
  [2] = {smelt = {c = 6, n = 4}, gear = {c = 3, n = 3}, multi = {c = 1, n = 1}},
  [3] = {smelt = {c = 50, n = 50}},
}
storage.bins[6].cell_shared = {
  [2] = {smelt = {c = 2, n = 2}, gear = {c = 1, n = 1}},
  [3] = {smelt = {c = 2, n = 2}},
}
scan(5 * 60, 1000)
storage.stock[1].cells = {[2]={[material]=900}}
scan(7 * 60, 1000)
storage.stock[2].cells = {[2]={[material]=25, [water]=14.5}}
scan(8 * 60, 1000)
storage.stock[3].cells = {[2]={}, [4]={}}
scan(11 * 60, 1000)
storage.stock[4].cells = {[2]={[material]=900}}
storage.cell_buffer_cells = {[5]=true}
Transport.events = function() error("Cell History must not request surface transport events") end
local cell = {id = 2, surface_index = 1, since = 6 * 60 + 30}
h = H.cell_history(5, material, cell)
assert(h.start_tick == 5 * 60 and h.end_tick == 10 * 60 and #h.stock == 2 and h.stock_supported)
assert(h.stock[1].tick == 7 * 60 and h.stock[1].count == 25 and h.stock[1].measured and h.stock[1].boundary)
assert(h.stock[2].tick == 8 * 60 and h.stock[2].count == 0 and h.stock[2].measured and h.stock[2].boundary)
local short_stock = H.cell_history(2, material, cell).stock
assert(#short_stock == 1 and short_stock[1].tick == 480 and short_stock[1].measured,
  "Measured cell readings must stay inside the history window")
assert(not h.stock[2].joined, "A gap in recorded rates must separate physical scans")
assert(h.stock_transport_incomplete, "Legacy scope metadata permits measured readings only")
near(H.cell_history(5, water, cell).stock[1].count, 14.5)
local unlinked = H.cell_history(5, material, {id=3, surface_index=1})
assert(#unlinked.stock == 0 and not unlinked.stock_supported)
local awaiting = H.cell_history(5, material, {id=5, surface_index=1, stops = {
  [50] = {entity = {valid=true, type="train-stop", unit_number=50, force=game.forces.player, surface=game.surfaces[1]},
    buffers = {[51] = {valid=true, type="container", unit_number=51, force=game.forces.player, surface=game.surfaces[1]}}},
}})
assert(#awaiting.stock == 0 and awaiting.stock_supported)
storage.stock_basis = "physical-chests-v1"
assert(#H.cell_history(5, material, cell).stock == 0, "Ignore snapshots from other stock bases")
storage.stock_basis = "physical-storage-v2"
assert(not h.import_receipts and not h.stock_events and not h.rolling_points)
assert(h.points[1].made == nil and h.points[2].start_tick == cell.since and h.points[3].made == nil)
near(h.points[2].made, 16); near(h.points[2].used, 14); near(h.points[2].net, 2)
near(h.points[4].made, 0); near(h.points[4].used, 0); near(h.seconds, 2.5)
assert(h.usage_keys[1] == a and h.usage_keys[2] == H.OTHER and #h.usage_keys == 2)
near(h.usage_totals[a], 6); near(h.usage_totals[H.OTHER], 1)
local inclusive = H.cell_history(5, material, cell, {exclusive = false})
near(inclusive.points[2].made, 28); near(inclusive.points[2].used, 20); near(inclusive.points[2].net, 8)
near(inclusive.usage_totals[a], 9); near(inclusive.usage_totals[H.OTHER], 1)
near(inclusive.seconds, h.seconds)
local explicit_exclusive = H.cell_history(5, material, cell, {exclusive = true})
near(explicit_exclusive.points[2].made, h.points[2].made)
near(explicit_exclusive.points[2].used, h.points[2].used)
local same_output = H.cell_history(5, material, {id = 3, surface_index = 1, since = 6 * 60})
near(totals(same_output), 144)
assert(#same_output.usage_keys == 0 and storage.bins[6].cell[2].smelt.c == 6
  and storage.bins[6].cell_shared[2].smelt.c == 2, "History must leave all shared sources unchanged")
local warmup = H.cell_history(5, material, {id = 4, surface_index = 1, since = game.tick})
assert(warmup.seconds == 0 and warmup.points[#warmup.points].made == nil)

-- A cell's material chart uses its whole lifetime across a completed move.
reset(120 * 60)
storage.graph = cell_graph
storage.rings = {{secs = 60, bins = {
  {id = 1, first = 60, last = 120, secs = 60, stat = {}, rec = {},
    coverage = {[1] = {60, 119}, [2] = {119, 120}, [0] = {60, 120}},
    cell = {[4] = {smelt = {c = 60, n = 60}}}},
}}}
local moved_history = H.cell_history(60, material, {id = 4, surface_index = 2, since = 0, cross_surface_history = true})
near(moved_history.seconds, 60)
near(totals(moved_history), 180)
near(moved_history.points[1].made, 3)

-- A split coarse bucket uses all covered post-creation runs as its denominator,
-- even when the requested window only shows some of those runs.
reset(7500 * 60)
storage.graph = cell_graph
storage.rings = {{secs = 60, bins = {
  {id = 65, secs = 60, stat = {stats(1e6, 1e6)}, rec = {}, coverage = {[1] = {3900, 3910, 3920, 3935, 3945, 3960}},
    cell = {[2] = {smelt = {c = 45, n = 30}, gear = {c = 12, n = 12}}}},
  {id = 66, secs = 60, stat = {stats(1e6, 1e6)}, rec = {}, coverage = {[1] = {3960, 4020}},
    cell = {[2] = {smelt = {c = 20, n = 20}}}},
  {id = 67, secs = 60, stat = {stats(1e6, 1e6)}, rec = {}, coverage = {[1] = {4020, 4080}},
    cell = {[2] = {smelt = {c = 40, n = 40}}}},
}}}
cell.since = 3920 * 60 + 30
local function single_scan(period)
  local history_sources, scans = Sampler.history_sources, 0
  Sampler.history_sources = function(...)
    scans = scans + 1
    return history_sources(...)
  end
  local history = H.cell_history(period, material, cell)
  Sampler.history_sources = history_sources
  assert(scans == 1, "Summary and plot must share one sampler scan")
  return history
end
h = single_scan(3600)
near(h.rolling_seconds, 180)
assert(#h.points == #h.rolling_points and h.points[1].start_tick == cell.since and h.rolling_points[1].partial)
near(h.points[1].seconds, 29.5)
near(h.points[1].made, 105 / 29.5)
near(h.points[1].used, 36 / 29.5)
near(h.rolling_points[2].made, 1)
near(h.rolling_points[3].made, 1.5)
assert(h.rolling_points[2].average_start_tick == 3960 * 60 and h.rolling_points[4].made == nil,
  "Rolling averages must restart after a gap")
game.tick = 3960 * 60
local cropped = H.cell_history(25, material, cell)
near(cropped.seconds, 15)
near(totals(cropped), 105 * 15 / 29.5)

-- The summary can use a complete fine suffix even when the rolling chart
-- prefers its containing coarse bin for the extra earlier coverage.
reset(7210 * 60)
storage.graph = cell_graph
cell.since = 0
storage.rings = {{secs = 60, bins = {{id = 60, secs = 60, stat = {{}}, rec = {},
  cell = {[2] = {smelt = {c = 60, n = 60}}}}}}}
for sec = 3610, 3659 do
  fine(sec, {})
  storage.bins[sec].cell = {[2] = {smelt = {c = 10, n = 10}}}
end
storage.stock = {{tick = 3600 * 60, cells = {[2] = {[material] = 5}}}}
h = single_scan(3600)
near(h.points[1].made, 30)
near(h.rolling_points[1].made, 3)
near(totals(h), 1500)
assert(h.stock_transport_incomplete and not stock_at(h, 3610 * 60),
  "Legacy scans without scope metadata cannot anchor estimates")

do
  reset(630)
  storage.graph = cell_graph
  local force, surface = game.forces.player, game.surfaces[1]
  local function stop(unit)
    return {entity = {valid = true, unit_number = unit, force = force, surface = surface, type = "train-stop"},
      buffers = {[99] = {valid = true, unit_number = 99, force = force, surface = surface, type = "container"}}}
  end
  local linked = {id = 2, surface_index = 1, since = 210, stops = {[10] = stop(10)}}
  storage.cell_buffer_states = {[2] = {scope = "99", surface = 1, rev = 1}}
  storage.production_cells = {children = {[2] = {3}, [3] = {4}}, records = {
    [2] = linked, [3] = {id = 3, surface_index = 1, stops = {[20] = stop(20)}}, [4] = {id = 4, surface_index = 1, stops = {[30] = stop(30)}},
    [5] = {id = 5, stops = {[40] = {}}},
  }}
  for sec = 4, 9 do
    fine(sec, stats(100, 200))
    storage.bins[sec].cell = {[2] = {smelt = {c = 2, n = 2}, gear = {c = 1, n = 1}}}
  end
  for _, sample in ipairs({{180, 999}, {240, 100}, {300, 10}, {420, 30}, {540, 7}, {660, 999}}) do
    storage.stock[#storage.stock + 1] = {tick = sample[1], cells = {[2] = {[material] = sample[2]}},
      cell_scopes = {[2] = "99"}, cell_surfaces = {[2] = 1}, cell_scope_revs = {[2] = 1}}
  end
  table.insert(storage.stock, 5, {tick = 450})
  local function item(count, quality) return {kind = "item", name = "iron-plate", quality = quality, count = count} end
  local other_cargo = {kind = "fluid", name = "iron-plate", count = 900}
  local function visit(id, tick, unloaded, loaded)
    return {id = id, tick = tick, surface_index = 1, has_buffers = true, buffer_sig = "99", buffer_rev = 1,
      unloaded = unloaded or {}, loaded = loaded or {}}
  end
  storage.cell_rail = {history = {
    [10] = {rows = {
      visit(1, 300, {item(200)}), visit(3, 315, {item(4)}), visit(2, 360, nil, {item(5)}),
      visit(5, 420, {item(99)}), visit(9, 480, {item(11)}, {item(11)})}},
    [20] = {lost_tick = 300, rows = {visit(10, 360, {item(10), item(3, "rare"), other_cargo}),
      visit(11, 390, nil, {item(100)}), visit(12, 631, {item(999)})}},
    [30] = {rows = {visit(13, 600, nil, {item(2)}), visit(14, 630, {item(6)})}},
    [40] = {rows = {visit(15, 540, {item(999)})}},
  }, visits = {[101] = {stop = 10, tick = 450, train = {valid = true}}}}

  h = H.cell_history(5, material, linked)
  assert(h.stock_transport_incomplete and h.stock_supported and #h.stock_events == 7)
  assert(h.stock_transport_truncated)
  assert(h.stock_events[1].tick == 315 and h.stock_events[2].key == "rail:10" and h.stock_events[3].key == "rail:2",
    "Keep pre-window rail deltas and sort simultaneous visits by event key")
  assert(h.stock_events[2].surface_index == 1 and h.stock_events[2].delta == 13 and h.stock_events[3].delta == -5)
  assert(h.stock[1].tick == 330 and not h.stock[1].measured and not stock_at(h, 300) and not stock_at(h, 315))
  near(h.stock[1].count, 15.5)
  near(stock_at(h, 360).count, 25)
  near(stock_at(h, 390).count, 0)
  local measured = stock_at(h, 420)
  assert(measured.measured and measured.joined and measured.boundary and measured.count == 30)
  near(stock_at(h, 480).count, 33)
  near(stock_at(h, 540).count, 7)
  near(stock_at(h, 600).count, 8)
  near(stock_at(h, 630).count, 15.5)
  assert(stock_at(h, 630).live and stock_at(h, 630).extrapolated and not stock_at(h, 630).measured)
  for _, sample in ipairs(h.stock) do
    assert(sample.count >= 0 and sample.tick <= h.end_tick)
    assert(sample.transport_incomplete == (not sample.measured or nil))
  end

  local tail = H.cell_history(1, material, linked)
  assert(tail.stock_supported and not tail.stock_transport_incomplete and #tail.stock_events == 2)
  for _, sample in ipairs(tail.stock) do assert(not sample.measured and sample.tick >= tail.start_tick) end
  near(stock_at(tail, 630).count, 15.5)
end

do
  reset(300)
  storage.graph = cell_graph
  local force = game.forces.player
  local surface = {index = 1}
  local stop = {valid = true, unit_number = 10, type = "train-stop", force = force, surface = surface}
  local chest = {valid = true, unit_number = 11, type = "container", force = force, surface = surface}
  local linked = {id = 2, surface_index = 1, stops = {[10] = {entity = stop, buffers = {[11] = chest}}}}
  storage.cell_buffer_states = {[2] = {scope = "11", surface = 1, rev = 1}}
  local function reading(tick, count, scope, rev)
    return {tick = tick, cells = count and {[2] = {[material] = count}} or {},
      cell_scopes = {[2] = scope}, cell_surfaces = {[2] = 1}, cell_scope_revs = {[2] = rev}}
  end
  storage.stock = {reading(200, 100, "11", 1)}
  storage.cell_rail = {visits = {}, history = {[10] = {rows = {{
    id = 1, stop = 10, arrival = 100, tick = 250, unloaded = {{kind = "item", name = "iron-plate", count = 100}}, loaded = {},
  }}}}}
  for sec = 3, 4 do fine(sec, {}) end
  local history = H.cell_history(5, material, linked)
  assert(history.stock_transport_incomplete and not stock_at(history, 250))
  near(assert(stock_at(history, 300)).count, 100)

  local rail = storage.cell_rail.history[10]
  local legacy_visit = rail.rows[1]
  local visit = {id = 2, stop = 10, arrival = 185, tick = 190, surface_index = 1, has_buffers = true,
    buffer_sig = "11", buffer_rev = 1, unloaded = legacy_visit.unloaded, loaded = {}}
  storage.stock[1].start = 180
  rail.rows[1] = visit
  history = H.cell_history(5, material, linked)
  assert(history.stock_transport_incomplete and #history.stock_events == 1 and not stock_at(history, 190))
  near(assert(stock_at(history, 300)).count, 100)
  for _, point in ipairs(history.stock) do
    assert(point.transport_incomplete == (not point.measured or nil))
  end

  visit.surface_index = 2
  history = H.cell_history(5, material, linked)
  assert(not history.stock_transport_incomplete and stock_at(history, 300).transport_incomplete == false)

  visit.surface_index, visit.arrival, visit.tick = 1, 255, 260
  storage.stock[2] = reading(270, 20, "11", 1)
  storage.stock[2].start = 250
  history = H.cell_history(5, material, linked)
  assert(history.stock_transport_incomplete and not stock_at(history, 260))
  assert(stock_at(history, 240).transport_incomplete and stock_at(history, 300).transport_incomplete)
  near(stock_at(history, 240).count, 100)
  near(stock_at(history, 300).count, 20)

  visit.tick = 280
  history = H.cell_history(5, material, linked)
  assert(history.stock_transport_incomplete and not stock_at(history, 280))
  assert(stock_at(history, 240).transport_incomplete == true,
    "A visit spanning the ending scan must qualify estimates before that scan")
  assert(stock_at(history, 300).transport_incomplete == true)
  near(stock_at(history, 240).count, 100)
  near(stock_at(history, 300).count, 20)

  local Csv = require("scripts.export_csv")
  game.surfaces[1].name = "nauvis"
  local data = Csv.history({period = 5}, material, linked)
  assert(data.columns[#data.columns] == "stock_transport_incomplete")
  Csv.strings(data)
  local csv = Csv.encode(data, {})
  local expected = {[200] = "", [240] = "1", [270] = "", [300] = "1"}
  for line in csv:gmatch("[^\r\n]+") do
    local tick = tonumber(line:match("^stock_%a+,[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,(%d+),"))
    if tick then
      assert(line:match("([^,]*)$") == expected[tick], "Unexpected CSV stock qualification at tick " .. tick)
      expected[tick] = nil
    end
  end
  assert(next(expected) == nil, "CSV must include both scans and both estimates")

  storage.stock[1].start, storage.stock[2], rail.rows[1] = nil, nil, legacy_visit
  local second_chest = {valid = true, unit_number = 12, type = "container", force = force, surface = surface}
  linked.stops[10].buffers = {[12] = second_chest}
  history = H.cell_history(5, material, linked)
  assert(#history.stock == 1 and history.stock[1].measured and not stock_at(history, 300))
  storage.stock[2] = reading(270, 20, "12", 2)
  storage.cell_buffer_states[2] = {scope = "12", surface = 1, rev = 2}
  history = H.cell_history(5, material, linked)
  assert(stock_at(history, 200).measured and stock_at(history, 270).measured and not stock_at(history, 270).joined)
  near(assert(stock_at(history, 300)).count, 20)
  linked.stops[10].buffers = {}
  storage.stock[3] = reading(290)
  history = H.cell_history(5, material, linked)
  assert(#history.stock == 2 and not stock_at(history, 300))
end

do
  reset(360)
  storage.graph = cell_graph
  local Rail, ChestStock = require("scripts.cell_rail"), require("scripts.chest_stock")
  ChestStock.init()
  local function entity(unit, kind, surface)
    return {unit_number = unit, type = kind, surface = game.surfaces[surface], valid = true, force = game.forces.player}
  end
  local station, buffer = entity(10, "train-stop", 1), entity(11, "container", 1)
  local linked = {id = 2, surface_index = 1, stops = {[10] = {entity = station, buffers = {[11] = buffer}}}}
  local records = {[2] = linked}
  storage.production_cells = {records = records}
  local function reindex()
    Rail.reindex(records)
    ChestStock.refresh_cell_buffers(records)
  end
  local function reading(tick, count)
    local scope = storage.cell_buffer_states[2]
    return {tick = tick, cells = {[2] = {[material] = count}}, cell_scopes = {[2] = scope.scope},
      cell_surfaces = {[2] = scope.surface}, cell_scope_revs = {[2] = scope.rev}}
  end
  for sec = 2, 5 do fine(sec, {}, {}) end
  reindex()
  storage.stock = {reading(180, 40)}
  local first = storage.stock[1]
  linked.stops[10].buffers = {}
  reindex()
  linked.stops[10].buffers = {[11] = buffer}
  reindex()
  storage.stock[2] = reading(300, 42)
  local second = storage.stock[2]
  assert(first.cell_scopes[2] == second.cell_scopes[2] and first.cell_scope_revs[2] < second.cell_scope_revs[2])
  local history = H.cell_history(6, material, linked)
  assert(stock_at(history, 180).measured and stock_at(history, 300).measured
    and not stock_at(history, 300).joined and not stock_at(history, 240) and history.stock_transport_incomplete)

  local rail = storage.cell_rail
  local prev_rev = rail.stops[10].buffer_rev
  local function visit(id, surface, sig, rev, has_buffers)
    return {id = id, stop = 10, surface_index = surface, buffer_sig = sig, buffer_rev = rev,
      has_buffers = has_buffers, arrival = 250, tick = 300, loaded = {},
      unloaded = {{kind = "item", name = "iron-plate", count = 500}}}
  end
  local old_visit = visit(1, 1, "11", prev_rev, true)
  rail.history[10] = {rows = {old_visit}}
  local clone, clone_buffer = entity(20, "train-stop", 2), entity(21, "container", 2)
  Rail.on_cloned(station, clone)
  Rail.on_cloned(buffer, clone_buffer)
  Rail.move(linked, 2, game.tick, true)
  linked.surface_index = 2
  local unlinked_stop = entity(22, "train-stop", 2)
  linked.stops[22] = {entity = unlinked_stop, buffers = {}}
  reindex()
  assert(rail.history[20].rows[1] == old_visit and old_visit.stop == 20 and old_visit.surface_index == 1
    and old_visit.buffer_sig == "11" and old_visit.buffer_rev == prev_rev and rail.stops[20].buffer_rev > prev_rev)
  local unlinked_visit = visit(2, 2, nil, rail.stops[22].buffer_rev, false)
  unlinked_visit.stop = 22
  storage.stock = {reading(240, 40)}
  history = H.cell_history(6, material, linked)
  near(assert(stock_at(history, 360)).count, 40)
  assert(not history.stock_transport_incomplete, "A prior-surface visit on a cloned stop must not affect estimates")
  rail.history[22] = {rows = {unlinked_visit}}
  history = H.cell_history(6, material, linked)
  near(assert(stock_at(history, 360)).count, 40)
  assert(not history.stock_transport_incomplete, "A visit without eligible buffers must not affect estimates")
end

-- A steady factory's eight-second poll reports one or two deltas in each
-- ten-second display bucket. Keep the recorded totals and de-alias the plot.
reset(720 * 60)
storage.graph, storage.cycle = cell_graph, {last = 480}
cell.since = 0
for sec = 100, 719 do
  fine(sec, stats(120, 30))
  if sec % 8 == 7 then storage.bins[sec].cell = {[2] = {smelt = {c = 320, n = 320}, gear = {c = 80, n = 80}}} end
end
h = single_scan(600)
assert(h.bucket_seconds == 10 and #h.rolling_points == #h.points and h.rolling_seconds == nil)
assert(h.points[1].made ~= 120, "Fixture must show aliasing in recorded, unsmoothed buckets")
local made, used = totals(h)
near(made, 120 * 600); near(used, 30 * 600)
near(h.usage_totals[a], 30 * 600)
for _, point in ipairs(h.rolling_points) do
  near(point.made, 120); near(point.used, 30); near(point.net, 90); near(point.uses[a], 30)
end

for sec = 360, 379 do storage.bins[sec] = nil end
for sec = 520, 559 do storage.bins[sec].cell = nil end
for sec = 720, 726 do fine(sec, {}) end
game.tick = 727 * 60
h = H.cell_history(600, material, cell)
local gaps, idle
for _, point in ipairs(h.rolling_points) do
  if point.start_tick == 360 * 60 then gaps = point end
  if point.start_tick == 530 * 60 then idle = point end
end
assert(gaps and gaps.made == nil and idle and idle.made == 0 and idle.used == 0)
assert(h.points[#h.points].made == 0 and h.rolling_points[#h.rolling_points].made == nil,
  "Only the plotted latest incomplete pass should be hidden")

-- Factorio records a fractional-second polling cadence in one-second bins, so
-- preserve slight timing uncertainty without the original 100/200 spikes.
reset(720 * 60)
storage.graph, storage.cycle = cell_graph, {last = 500}
for sec = 100, 719 do fine(sec, stats(120, 0)) end
for tick = 100 * 60, game.tick - 1, 500 do
  storage.bins[math.floor(tick / 60)].cell = {[2] = {smelt = {c = 1000 / 3, n = 1000 / 3}}}
end
local function check_fractional_poll()
  h = H.cell_history(600, material, cell)
  assert(h.rolling_points, "Saved samples should be de-aliased while the first poll is pending")
  local full_points = 0
  for _, point in ipairs(h.rolling_points) do
    if point.seconds == 10 then
      full_points = full_points + 1
      assert(math.abs(point.made - 120) <= 9, "Fractional polling still spikes in the plot")
    end
  end
  assert(full_points > 1)
  return totals(h)
end
local recorded_made, recorded_used = check_fractional_poll()

-- Same scale as a loaded K2SE registry before the first complete pass.
settings.global["ssk-entities-per-tick"] = {value = 50}
storage.mlist = {}
for i = 1, 25018 do storage.mlist[i] = i end
storage.cycle.last = 0
made, used = check_fractional_poll()
near(made, recorded_made); near(used, recorded_used)
storage.cycle = nil
check_fractional_poll()
storage.cycle = {last = 1}
assert(H.cell_history(600, material, cell).rolling_points == nil, "Use an available measured poll interval")

-- A late bucket must not fall to the 25% already polled for the next pass.
reset(724 * 60)
storage.graph, storage.cycle = cell_graph, {last = 480}
for sec = 100, 723 do
  fine(sec, stats(120, 30))
  local share = sec % 8 == 3 and 0.25 or sec % 8 == 7 and 0.75
  if share then
    storage.bins[sec].cell = {[2] = {smelt = {c = 320 * share, n = 320 * share},
      gear = {c = 80 * share, n = 80 * share}}}
  end
end
local function check_staggered_tail(history, end_tick)
  local latest
  for _, point in ipairs(history.rolling_points) do
    if point.made then latest = point end
  end
  assert(latest and latest.end_tick == end_tick)
  near(latest.made, 120); near(latest.used, 30); near(latest.uses[a], 30)
end
h = H.cell_history(600, material, cell)
check_staggered_tail(h, 716 * 60)
near(totals(h), 120 * 600)

-- Rebuilding partway through a bin makes it impossible to use that bin's
-- visits for the plot; the recorded totals still include those observations.
storage.bins[721].cell = {[2] = {smelt = {c = 4, n = 4}}}
local before_rebuild = H.cell_history(600, material, cell)
storage.cycle = {start = 721 * 60 + 15, last = 0}
settings.global["ssk-entities-per-tick"] = {value = 50}
storage.mlist = {}
for i = 1, 24000 do storage.mlist[i] = i end
h = H.cell_history(600, material, cell)
check_staggered_tail(h, 713 * 60)
recorded_made, recorded_used = totals(before_rebuild)
made, used = totals(h)
near(made, recorded_made); near(used, recorded_used)

-- A real shutdown still reaches zero once a complete idle pass is recorded.
storage.cycle.last = 480
for sec = 724, 731 do fine(sec, {}) end
game.tick = 732 * 60
h = H.cell_history(600, material, cell)
assert(h.rolling_points[#h.rolling_points].end_tick == game.tick)
near(h.rolling_points[#h.rolling_points].made, 0); near(h.rolling_points[#h.rolling_points].used, 0)

-- Four-second reads also alias with ten-second display buckets.
reset(720 * 60)
storage.graph, storage.cycle = cell_graph, {last = 240}
for sec = 100, 719 do
  fine(sec, stats(120, 0))
  if sec % 4 == 3 then storage.bins[sec].cell = {[2] = {smelt = {c = 160, n = 160}}} end
end
h = H.cell_history(600, material, cell)
assert(h.points[1].made ~= 120 and h.rolling_points)
for _, point in ipairs(h.rolling_points) do near(point.made, 120) end

Transport.events=original_events
print("MATERIAL HISTORY OK: aligned rates, gaps, ranked usage, stock, surface scopes and de-aliased cell histories")
