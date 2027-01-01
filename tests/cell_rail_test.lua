local Rail = require("scripts.cell_rail")
storage = {}
prototypes = {item = {["iron-plate"] = {stack_size = 100}}}
defines = { train_state = { wait_station = 1, no_path = 2, on_the_path = 3 }, inventory = { chest = 1 } }
local force, surface = { name = "player" }, { index = 1, find_entities_filtered = function() return {} end }
local function entity(unit, kind)
  return { unit_number = unit, type = kind, valid = true, surface = surface, force = force }
end
local a, b, chest = entity(1, "train-stop"), entity(2, "train-stop"), entity(3, "container")
a.backer_name, b.backer_name = "Intake", "Intake"
a.position, a.direction = {x = 2, y = 0}, 0
chest.get_inventory = function()
  return { get_contents = function()
    return {{name = "iron-plate", quality = "normal", count = 9}, {name = "iron-plate", quality = "rare", count = 2}}
  end }
end
game = { tick = 0, forces = {player = force} }
local draft = { id = 4, surface_index = surface.index }
assert(Rail.select_stops(draft, {a,b}))
assert(Rail.select_buffers(draft, a.unit_number, {chest}))
assert(not Rail.select_buffers(draft, b.unit_number, {chest}), "A buffer may only belong to one physical stop")
assert(not Rail.conflict(draft.id, draft.stops))
local records = {[4] = {surface_index = 1, stops = draft.stops}}
Rail.reindex(records)
assert(storage.cell_rail.stops[1].since == game.tick, "A newly registered stop starts tracking now")
assert(Rail.conflict(5, draft.stops))
local stock, count, missing = Rail.stock(draft.stops[1], 1)
assert(count == 1 and missing == 0 and #stock == 2 and stock[2].quality == "rare")

local front = entity(9, "locomotive")
front.position = { x = 0, y = 0 }
local back = entity(10, "cargo-wagon")
back.position = { x = 0, y = 7 }
back.bounding_box = {left_top = {x = -1, y = 4}, right_bottom = {x = 1, y = 10}}
local train = { id = 8, valid = true, station = a, speed = 0, state = 1, front_stock = front, back_stock = back }
train.carriages = {front, back}
local cargo = {
  {name = "iron-plate", quality = "normal", count = 17},
  {name = "iron-plate", quality = "rare", count = 2},
}
local water = 100
train.get_contents = function() return cargo end
train.get_fluid_contents = function() return {water = water} end
a.get_train_stop_trains = function() return {train} end
b.get_train_stop_trains = a.get_train_stop_trains
a.get_stopped_train = function() return train.station == a and train or nil end
b.get_stopped_train = function() return nil end
game.train_manager = { get_trains = function() return {train} end }
local loader = {unit_number = 11, position = {x = 2, y = 6}, direction = 2, loader_type = "output", loader_container = back}
surface.find_entities_filtered = function() return {loader} end

Rail.on_state { train = train, tick = 1, old_state = 3 }
assert(Rail.traffic(draft.stops, 1, force)[1].stopped == train)
local berth = assert(draft.stops[1].berth)
assert(berth.train == train and berth.direction == a.direction and berth.position.x == 2)
assert(berth.slots[10].left_top.y == 4 and not berth.slots[9] and not draft.stops[2].berth,
  "Record the freight wagon footprint only at the visited physical stop")
assert(berth.loaders[11].wagon == back.unit_number, "The arrival event captures the connected loader")
local edited = Rail.copy(draft.stops)
assert(edited[1] ~= draft.stops[1] and not edited[1].berth)
game.tick, records[4].stops, edited[1].role = 2, edited, "both"
Rail.reindex(records)
assert(storage.cell_rail.stops[1].since == 0 and edited[1].berth == berth and edited[1].berth.loaders[11] == berth.loaders[11],
  "Saving a role edit keeps the physical stop's tracking start, berth and captured loaders")
cargo = { {name = "iron-plate", quality = "normal", count = 12}, {name = "iron-plate", quality = "rare", count = 3} }
water = 40
train.station, train.state = nil, 2
Rail.on_state { train = train, tick = 10, old_state = 1 }
Rail.on_tick(10)
assert(Rail.read_history(draft.stops, 0)[1].pending, "Losing the stop and path leaves the visit pending")
train.has_path, train.path_end_stop, train.state = true, b, 3
local scheduled_elsewhere = { id = 7, valid = true, front_stock = front }
a.get_train_stop_trains = function() return {train, scheduled_elsewhere} end
b.get_train_stop_trains = a.get_train_stop_trains
local status = Rail.traffic(draft.stops, 1, force, 2)
assert(status[1].scheduled == status[2].scheduled and #status[1].headed == 0 and status[2].headed[1] == train)
assert(status[1].scheduled_trains == nil and #status[2].scheduled_trains == 2)
assert(status[2].scheduled_trains[1] == scheduled_elsewhere and status[2].scheduled_trains[2] == train)
do
  local old_script, old_remote = script, remote
  local old_candidates, old_find, old_get_trains = a.get_train_stop_trains, surface.find_entities_filtered, game.train_manager.get_trains
  local orbit, unrelated, other_force = {index = 2}, {index = 3}, {name = "other"}
  local function candidate(id, location, owner)
    return {id = id, valid = true, front_stock = {valid = true, surface = location, force = owner}}
  end
  local orbital_train = candidate(4, orbit, force)
  local candidates = {train, candidate(3, unrelated, force), orbital_train, candidate(2, surface, other_force),
    candidate(5, orbit, other_force), scheduled_elsewhere, {id = 6, valid = true}, {id = 9, valid = false},
    {id = 10, valid = true, front_stock = {valid = false}}}
  a.get_train_stop_trains = function() return candidates end
  b.get_train_stop_trains = a.get_train_stop_trains
  game.train_manager.get_trains = function(filter)
    assert(filter.force == force)
    return filter.surface == surface.index and {train} or {orbital_train}
  end
  orbital_train.has_path, orbital_train.path_end_stop = true, b

  local name = "se-space-elevator"
  local old_entity_prototypes = prototypes.entity
  local ground_elevator, orbit_elevator = entity(30, "simple-entity"), entity(31, "simple-entity")
  ground_elevator.name, orbit_elevator.name, orbit_elevator.surface = name, name, orbit
  local scans, calls = 0, 0
  local function scan(filter, elevator)
    assert(filter.name == name and filter.force == force)
    scans = scans + 1
    return elevator and {elevator} or {}
  end
  local ground_link, orbit_link = ground_elevator, orbit_elevator
  surface.find_entities_filtered = function(filter) return scan(filter, ground_link) end
  orbit.find_entities_filtered = function(filter) return scan(filter, orbit_link) end
  local constructed, broken = true, false
  remote = {
    interfaces = {["space-exploration"] = {get_space_elevator_info = true}},
    call = function(interface, method, args)
      assert(interface == "space-exploration" and method == "get_space_elevator_info")
      calls = calls + 1
      if broken then error("unavailable space elevator") end
      if args.unit_number == ground_elevator.unit_number then
        return {main = ground_elevator, opposite = orbit_elevator, constructed = constructed, powered = false}
      end
      assert(args.unit_number == orbit_elevator.unit_number)
      return {main = orbit_elevator, opposite = ground_elevator, constructed = constructed, powered = false}
    end,
  }
  local function ground_traffic()
    local rows = Rail.traffic(draft.stops, surface.index, force, b.unit_number)
    assert(rows[1].scheduled == rows[2].scheduled and rows[1].scheduled_trains == nil)
    assert(#rows[1].headed == 0 and #rows[2].headed == 1 and rows[2].headed[1] == train)
    assert(rows[2].stopped == nil)
    return rows[2]
  end
  script = {active_mods = {}}
  assert(ground_traffic().scheduled == 2)
  script.active_mods["space-age"] = "2.1"
  assert(ground_traffic().scheduled == 2 and scans == 0 and calls == 0)
  script.active_mods["space-exploration"] = "0.7.64"
  assert(ground_traffic().scheduled == 2 and scans == 0 and calls == 0)
  prototypes.entity = {[name] = {}}
  local combined = ground_traffic()
  assert(combined.scheduled == 3 and scans == 1 and calls == 1)
  assert(combined.scheduled_trains[1] == orbital_train and combined.scheduled_trains[2] == scheduled_elsewhere
    and combined.scheduled_trains[3] == train and candidates[1] == train)

  local orbit_stop = entity(32, "train-stop")
  orbit_stop.surface, orbit_stop.backer_name = orbit, b.backer_name
  orbit_stop.get_train_stop_trains, orbit_stop.get_stopped_train = a.get_train_stop_trains, b.get_stopped_train
  local reverse = Rail.traffic({[32] = {entity = orbit_stop}}, orbit.index, force, 32)[32]
  assert(reverse.scheduled == 3 and reverse.scheduled_trains[1] == orbital_train and #reverse.headed == 0)
  constructed = false
  assert(ground_traffic().scheduled == 2)
  constructed, broken = true, true
  assert(ground_traffic().scheduled == 2)
  broken, orbit_elevator.valid = false, false
  assert(ground_traffic().scheduled == 2)
  orbit_elevator.valid, orbit_elevator.force = true, other_force
  assert(ground_traffic().scheduled == 2)
  orbit_elevator.force, ground_link = force, nil
  assert(ground_traffic().scheduled == 2)
  ground_link, remote.interfaces = ground_elevator, {}
  assert(ground_traffic().scheduled == 2)
  script, remote = old_script, old_remote
  prototypes.entity = old_entity_prototypes
  a.get_train_stop_trains, b.get_train_stop_trains = old_candidates, old_candidates
  surface.find_entities_filtered, game.train_manager.get_trains = old_find, old_get_trains
end
local arrival_rev = storage.cell_rail.stops[1].buffer_rev
edited[1].buffers = {}
Rail.reindex(records)
edited[1].buffers = {[3] = chest}
Rail.reindex(records)
train.speed, train.front_stock, train.back_stock, back.position = 0.1, back, front, {x = 3, y = 7}
back.bounding_box = {left_top = {x = 2, y = 4}, right_bottom = {x = 4, y = 10}}
Rail.on_tick(20)
local visits = Rail.read_history(draft.stops, 0)
assert(#visits == 1 and visits[1].stop == 1 and visits[1].tick == 20)
assert(visits[1].surface_index == 1 and visits[1].has_buffers and visits[1].buffer_sig == "3"
  and visits[1].buffer_rev == arrival_rev and visits[1].scope_mismatch,
  "An unlink/relink during the visit invalidates its arrival scope")
assert(visits[1].arrival == 1 and berth.slots[10].left_top.x == -1,
  "Save the actual arrival and retain the stationary wagon footprint after departure")
local up, down = Rail.summary(1, 0)
assert(#up == 1 and up[1].quality == "rare" and up[1].count == 1)
assert(#down == 2 and down[1].kind == "fluid" and down[1].count == 60 and down[2].count == 5)
train.station, train.state, train.speed = a, 1, 0
Rail.on_state { train = train, tick = 21, old_state = 3 }
Rail.on_train_created { old_train_id_1 = train.id }
assert(#Rail.read_history(draft.stops, 0) == 1, "Split and merge invalidates an incomplete visit")
Rail.reindex({})
assert(#Rail.read_history(draft.stops, 0) == 0, "Deleting or reassigning the linked stop clears its retained measurements")
local RailUI = require("scripts.cell_rail_ui")
local History = require("scripts.cell_rail_history")
local function count(kind, value)
  local result = History.material_count { kind = kind, count = value }
  if type(result) ~= "table" then return result end
  local suffix = ({ ["production-flow.rail-count-k"] = "K", ["production-flow.balance-m"] = "M",
    ["production-flow.history-g"] = "G" })[result[1]]
  assert(suffix, "Unexpected quantity suffix")
  return result[2] .. suffix
end
assert(count("fluid", 117180) == "117K" and count("item", 1200000) == "1.2M")
assert(count("item", 999) == "999" and count("fluid", 1000) == "1K")
assert(count("fluid", 999500) == "1M" and count("fluid", 999400) == "999K")
assert(count("fluid", 0.12345) == "0.12345" and count("item", 12) == "12")
local tree = {
  [10] = { id = 10, stops = {[1] = draft.stops[1]} },
  [11] = { id = 11, parent_id = 10, stops = {[2] = draft.stops[2]} },
  [12] = { id = 12, parent_id = 11, stops = {[3] = {}} },
  [13] = { id = 13, stops = {[4] = {}} },
}
local scoped, groups = RailUI.scope(tree, {10, 11, 13})
assert(scoped[1] and scoped[2] and scoped[3] and scoped[4] and #groups == 4,
  "Overlapping subtree roots must include each owned stop and group once")
scoped, groups = RailUI.scope(tree, {10, 13}, 11)
assert(not scoped[1] and scoped[2] and scoped[3] and not scoped[4] and #groups == 2,
  "Selected parent train scope must include only its own subtree")
storage.production_cells = { records = tree }
local state = { rail = {} }
assert(RailUI.on_click({ ssk_rail = "jump", cell = 12, unit = 3 }, state))
assert(state.selected == 12 and state.scope == 11 and #state.path == 2 and state.path[1] == 10
  and state.path[2] == 11 and state.rail.stop == 3, "Jump must select the actual owner in its sidebar scope")
-- Train limit reporting: finite limits are preserved, uint32 max (unlimited) is nil.
do
  local saved_tm = game.train_manager
  game.train_manager = { get_trains = function() return {} end }
  local function mk_stop(unit, limit, stopped)
    return {
      valid = true, unit_number = unit, type = "train-stop", surface = { index = 1 }, force = game.forces.player,
      backer_name = "S" .. unit, trains_limit = limit,
      get_train_stop_trains = function() return {} end,
      get_stopped_train = function() return stopped end,
    }
  end
  local s1 = mk_stop(901, 1, { id = 10 })
  local s2 = mk_stop(902, 4294967295, nil)
  local traffic = Rail.traffic({ [901] = { entity = s1, role = "import", buffers = {} },
    [902] = { entity = s2, role = "export", buffers = {} } }, 1, game.forces.player, 901)
  assert(traffic[901].limit == 1 and traffic[901].stopped.id == 10, "Finite trains_limit must be recorded")
  assert(traffic[902].limit == nil, "Unlimited uint32 max trains_limit must be nil")
  game.train_manager = saved_tm
end

-- A migrated stop initializes its tracking start without diluting over the cell's lifetime.
do
  local Cells = require("scripts.cells")
  local Flow = require("scripts.cell_flow")
  local StationCard = require("scripts.cell_station_rate_card")
  local record = {id = 4, surface_index = 1, since = 0, members = {}, ports = {inputs = {}, outputs = {}},
    stops = {[1] = edited[1]}}
  storage.production_cells = {records = {[4] = record}}
  local unloaded = {{kind = "item", name = "iron-plate", count = 60}}
  game.tick = 36000
  storage.cell_rail.stops[1] = {cell = 4, surface = 1, stop = edited[1]}
  storage.cell_rail.history[1] = {rows = {
    {id = 1, stop = 1, tick = 33300, unloaded = unloaded, loaded = {}},
    {id = 2, stop = 1, tick = 35100, unloaded = unloaded, loaded = {}},
  }}
  a.get_train_stop_trains, a.get_stopped_train = function() return {} end, function() return nil end
  Cells.reindex()
  local owner = storage.cell_rail.stops[1]
  assert(owner.since == 33300, "Reindex seeds a migrated stop from its earliest retained visit")
  local stocks = {[1] = {items = unloaded}}
  local rate_state = {rail = {}, period = 600}
  local _, _, row = RailUI.station_rates(record, record.stops, stocks, 1, rate_state)
  assert(row.moved == 120 and row.observed == 0.5 and row.per_minute == 160,
    "A migrated stop computes its moved rate over the retained visit span rather than cell lifetime")
  owner.since = nil
  _, _, row = RailUI.station_rates(record, record.stops, stocks, 1, rate_state)
  assert(row.per_minute == 160, "Even before reindex, station_rates falls back to the earliest retained visit")
  storage.cell_rail.history[1] = nil
  _, _, row = RailUI.station_rates(record, record.stops, stocks, 1, rate_state)
  assert(row.per_minute == nil, "Without tracking start or visits, per_minute stays nil")
  Cells.reindex()
  assert(storage.cell_rail.stops[1].since == 36000, "Reindex seeds an empty migrated stop from game.tick")
  storage.cell_rail.history[1] = {rows = {
    {id = 1, stop = 1, tick = 33300, unloaded = unloaded, loaded = {}},
    {id = 2, stop = 1, tick = 35100, unloaded = unloaded, loaded = {}},
  }}
  storage.cell_rail.stops[1].since = 32400
  _, _, row = RailUI.station_rates(record, record.stops, stocks, 1, rate_state)
  assert(row.per_minute == 120, "Known tracking start limits the rate denominator")

  -- Station rates reflects cell measured consumption/production * 60 for non-shared stops
  -- and falls back to per-stop moved rate for shared or unmeasured stops.
  local saved_boundary = Flow.boundary_rates
  Flow.boundary_rates = function(_, mode)
    if mode == "measured" then return {["item/iron-plate"] = -7.5}, 600 end
    return {["item/iron-plate"] = -10}, {status = "ok"}
  end
  _, _, row = RailUI.station_rates(record, record.stops, stocks, 1, rate_state)
  Flow.boundary_rates = saved_boundary
  assert(row.measured == 450 and row.rate == 10, "station_rates records cell measured rate in /min")

  prototypes = prototypes or {item = {}, fluid = {}}
  local function mk_lbl()
    local st = {}
    return setmetatable({caption = "", tooltip = ""}, {
      __index = function(_, k) if k == "style" then return st end end,
      __newindex = function(t, k, v)
        if k == "style" and type(v) == "string" then st.name = v else rawset(t, k, v) end
      end,
    })
  end
  local card = {
    material = mk_lbl(),
    comparison = {units = mk_lbl(), cadence = mk_lbl(), moved_label = mk_lbl(), target_label = mk_lbl(),
      moved = mk_lbl(), observed = mk_lbl(), target = mk_lbl(), required = mk_lbl()},
    metrics = {load = mk_lbl(), buffer = mk_lbl(), transfer = mk_lbl(), dwell = mk_lbl()},
    status = {handoff = mk_lbl(), handoff_label = mk_lbl()},
    tags = {col = 80, status_width = 100},
  }
  row.other = 60
  row.rail_rate = 9
  row.payload, row.required = 540, 1
  row.handoff = {station = "Intake", train = 7, rate = 20, seconds = 20, dwell = 25,
    payload = 400, slowest_load = 300, slowest_rate = 15}
  StationCard.update(card, row)
  assert(card.comparison.moved.caption == "450" and card.comparison.moved.style.name == "red_label",
    "Non-shared stop shows cell measured rate/min against balanced cell requirement")
  assert(card.comparison.target.caption == "540",
    "The displayed target is the rail share, even when the observed rate is the full cell measurement")
  local function find_tip(value, key)
    if type(value) ~= "table" then return end
    if value[1] == "production-flow." .. key then return value end
    for i = 2, #value do
      local found = find_tip(value[i], key)
      if found then return found end
    end
  end
  local function expect(label, key, ...)
    local tip = assert(find_tip(label.tooltip, key), key)
    assert(#tip == select("#", ...) + 1)
    for i = 1, #tip - 1 do
      local expected = select(i, ...)
      if type(expected) == "table" then
        assert(tip[i + 1][1] == expected[1] and tip[i + 1][2] == expected[2], key)
      else
        assert(tip[i + 1] == expected, key)
      end
    end
  end
  expect(card.comparison.moved, "train-rate-measured-calc", "600", "7.5", "450")
  expect(card.comparison.target, "train-rate-rail-calc", "600", "60", "540")
  expect(card.comparison.required, "train-rate-required-interval-calc", "540", "540", "1")
  expect(card.comparison.observed, "train-rate-observed-calc", "0.5", "1", "0.5")
  expect(card.comparison.moved_label, "train-rate-observed-calc", "0.5", "1", "0.5")
  expect(card.comparison.cadence, "train-rate-required-interval-calc", "540", "540", "1")
  expect(card.metrics.load, "train-rate-item-load-calc", "540")
  expect(card.metrics.buffer, "train-rate-buffer-calc", "400", "20", {"production-flow.balance-k", "1.2"})
  expect(card.metrics.transfer, "train-rate-transfer-calc", "300", "15", "20")
  expect(card.metrics.dwell, "train-rate-dwell-calc", {"production-flow.balance-k", "1.5"}, "25")
  expect(card.status.handoff_label, "train-rate-handoff-calc", "400", "540", "44.44")
  row.measured = 600
  StationCard.update(card, row)
  assert(card.comparison.moved.caption == "600" and card.comparison.moved.style.name == "green_label")
  row.shared = true
  StationCard.update(card, row)
  assert(card.comparison.moved.caption == "120" and card.comparison.moved.style.name == "label")
  expect(card.comparison.moved, "train-rate-moved-shared")
  expect(card.comparison.moved, "train-rate-moved-calc", "120", "1", "120")
  row.shared, row.measured = false, nil
  StationCard.update(card, row)
  expect(card.comparison.moved, "rail-moved-tip")
  expect(card.comparison.moved, "train-rate-moved-calc", "120", "1", "120")
  print("STATION RATE TOOLTIPS PASS: live parameters, shared stops, and unmeasured fallbacks")
end

do
  local function element(spec)
    local style, selected = {}, spec.selected_index or 0
    local e = {children = {}, tags = {}}
    for key, value in pairs(spec) do
      if key ~= "style" and key ~= "selected_index" then e[key] = value end
    end
    setmetatable(e, {
      __index = function(_, key)
        if key == "style" then return style end
        if key == "selected_index" then return selected end
        for _, child in ipairs(e.children) do if child.name == key then return child end end
      end,
      __newindex = function(_, key, value)
        if key == "style" then style = {}
        elseif key == "selected_index" then
          selected, e.selection_writes = value, (e.selection_writes or 0) + 1
        else rawset(e, key, value) end
      end,
    })
    e.add = function(child_spec)
      local child = element(child_spec)
      child.parent = e
      table.insert(e.children, child_spec.index or #e.children + 1, child)
      return child
    end
    e.clear = function() e.children = {} end
    e.scroll_to_top = function() e.scrolled = true end
    return e
  end

  local previous_rates, previous_traffic, previous_history = RailUI.station_rates, Rail.traffic, Rail.read_history
  local record = {id = 12, name = "Intake cell", stops = Rail.copy(draft.stops)}
  local gui = element {type = "flow"}
  local view = {rail = {}, sidx = 1, period = 60}
  local player = {force = force}
  local first, second = {id = 7, carriages = {}}, {id = 18, carriages = {}}
  local scheduled = {first}
  local material = {key = "item/iron-plate", kind = "item", name = "iron-plate", count = 12, stacks = {}}
  local choices = {material}
  RailUI.station_rates = function() return choices, material end
  Rail.traffic = function(stops)
    local traffic = {}
    for unit in pairs(stops) do
      traffic[unit] = {headed = {}, scheduled = #scheduled, scheduled_trains = scheduled}
    end
    return traffic
  end
  local function refresh(automatic)
    RailUI.render(player, gui, record.stops, {record}, view, 1200, 540, record, automatic)
  end
  local function find(root, name)
    if root.name == name then return root end
    for _, child in ipairs(root.children) do
      local found = find(child, name)
      if found then return found end
    end
  end
  refresh(false)
  local overview = gui.ssk_rail_all
  local old_cards = overview.children[1]
  scheduled = {first, second}
  refresh(true)
  assert(gui.ssk_rail_all == overview and overview.children[1] ~= old_cards,
    "The All train-stop overview updates while keeping its scroll pane")
  refresh(false)
  assert(gui.ssk_rail_all == overview)

  view.selected, view.rail.stop, view.rail.train = 12, 1, first.id
  record.stops[1].role, record.stops[2].role = "import", "import"
  for unit = 3, 4 do
    local stop = entity(unit, "train-stop")
    stop.backer_name = "Stop " .. unit
    record.stops[unit] = {entity = stop, role = "import", buffers = {}}
  end
  refresh(false)
  local imports = gui.ssk_rail_stop_view.ssk_rail_roles.ssk_rail_imports
  local stop_rows = find(imports, "ssk_rail_stop_rows")
  assert(stop_rows.vertical_scroll_policy == "auto")
  local headings = find(imports, "ssk_rail_stop_headings").children[1].children
  local overflow_width = headings[1].style.width + 3 * headings[2].style.width
  local stock = find(gui, "ssk_rail_stock")
  local trains = find(gui, "ssk_rail_scheduled_trains")
  local local_trains = find(gui, "ssk_rail_local_trains")
  local selection_writes = trains.selection_writes
  scheduled = {first}
  choices = {}
  for unit = 2, 4 do record.stops[unit].role = "export" end
  refresh(true)
  assert(find(imports, "ssk_rail_stop_rows") == stop_rows and #stop_rows.ssk_rail_stop_entries.children == 1)
  assert(stop_rows.vertical_scroll_policy == "dont-show-but-allow-scrolling"
    and headings[1].style.width + 3 * headings[2].style.width > overflow_width,
    "Dropping below the overflow threshold must reclaim the scrollbar width in place")
  assert(find(gui, "ssk_rail_stock") == stock and #stock.ssk_stock_rows.children == 0)
  assert(find(gui, "ssk_rail_scheduled_trains") == trains and #trains.items == 1
    and trains.selection_writes == selection_writes and trains.selected_index == 1,
    "A schedule change must keep an offscreen selected train without reselecting it")
  assert(find(gui, "ssk_rail_local_trains") == local_trains)
  refresh(false)
  assert(find(gui, "ssk_rail_scheduled_trains") == trains and find(gui, "ssk_rail_stock") == stock)

  local visits = {{id = 1, stop = 1, train = 7, tick = game.tick - 120, loaded = {}, unloaded = {}}}
  Rail.read_history = function() return visits end
  local history_gui = element {type = "flow"}
  History.render(player, history_gui, record.stops, {1, 2}, view.rail, view.period, 680, 540)
  local visit_scroll = history_gui.ssk_rail_visits
  visits[2] = {id = 2, stop = 2, train = 18, tick = game.tick - 60, loaded = {}, unloaded = {}}
  History.render(player, history_gui, record.stops, {1, 2}, view.rail, view.period, 680, 540)
  assert(history_gui.ssk_rail_visits == visit_scroll and #visit_scroll.children == 2 and not visit_scroll.scrolled,
    "New train visits must refresh the contents of the existing log without scrolling it")
  view.rail.event = 2
  History.render(player, history_gui, record.stops, {1, 2}, view.rail, view.period, 680, 540)
  assert(history_gui.ssk_rail_visits == visit_scroll and #visit_scroll.children == 1 and visit_scroll.scrolled,
    "Choosing a timeline event must show the new result")
  RailUI.station_rates, Rail.traffic, Rail.read_history = previous_rates, previous_traffic, previous_history
  print("CELL RAIL SCROLL PASS: refreshed overview, stop rows, buffers, train lists and visit log")
end

print("CELL RAIL PASS: scoped stops, exclusive buffers, quality and fluid net cargo, physical departure, and split/merge")
