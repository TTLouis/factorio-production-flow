local handlers, event_filters = ...
local Sm, C, B = TREQ("scripts.sampler"), TREQ("scripts.chest_stock"), TREQ("scripts.balance")
local Scope = TREQ("scripts.force_scope")
local saved_storage, saved_tick = storage, game.tick
local saved_interval=settings.global["ssk-stock-scan-minutes"].value
local saved_data,declared=data,nil
data={extend=function(_,entries) for _,entry in ipairs(entries) do
  if entry.name=="ssk-stock-scan-minutes" then declared=entry end
end end}
dofile("settings.lua");data=saved_data
assert(declared and declared.type=="int-setting" and declared.setting_type=="runtime-global"
  and declared.minimum_value==1 and declared.default_value==5,"expose the 1-minute minimum / 5-minute default as a map setting")
storage={stock={{tick=0,s={}}},stock_basis="stored-with-reservations-v1"}
Sm.init()
assert(#storage.stock==0,"changing stock scope must clear the old trend")
local reads=0
local function chest(id,kind,surface,contents,force)
  local e={valid=true,type=kind,unit_number=id,surface={index=surface},force=force or game.forces.player}
  e.contents=contents
  e.get_inventory=function()
    return {valid=true,get_contents=function() reads=reads+1;return e.contents end}
  end
  C.add(e);C.add(e)
  return e
end
local a=chest(1,"container",1,{{name="steel-plate",count=70},{name="steel-plate",quality="rare",count=31}})
local b=chest(2,"logistic-container",1,{{name="steel-plate",count=9}})
chest(3,"container",2,{{name="steel-plate",count=23}})
chest(4,"container",1,{{name="steel-plate",count=9999}}, {})
local removed=chest(5,"container",1,{{name="steel-plate",count=500}});removed.valid=false
for id=6,103 do chest(id,"container",1,{}) end
assert(C.status().tracked==103,"deduplicate build/clone notifications")
Sm.on_tick(1)
assert(reads<=32 and #storage.stock==0,"bounded work and no partial snapshot, even with no crafting machines")
local late=chest(104,"container",1,{{name="steel-plate",count=1000}})
for tick=2,5 do local before=reads;Sm.on_tick(tick);assert(reads-before<=32) end
assert(Sm.stock(1)["item/steel-plate"].count==110,"ordinary/logistic and mixed-quality counts once; late additions deferred")
assert(Sm.stock(2)["item/steel-plate"].count==23 and Sm.stock(nil)["item/steel-plate"].count==133,"surface scopes")
assert(C.status().tracked==103,"invalid entries removed without dropping late builds")
assert(C.interval()==18000,"stock updates must wait five full game minutes")
local completed_tick=storage.stock[#storage.stock].tick
for tick=completed_tick+1,completed_tick+C.interval()-1 do Sm.on_tick(tick) end
assert(#storage.stock==1 and not C.status().active,"no scan may start during the five-minute cooldown")
assert(Sm.stock_known(1) and not Sm.stock_known(999),"known zero requires a completed surface sample")
late.valid=false;b.contents={};a.contents={{name="steel-plate",count=100}}
for tick=18005,18009 do Sm.on_tick(tick) end
local st=Sm.stock(1)["item/steel-plate"]
local h=storage.stock;local expected_trend=-10/((h[#h].tick-h[1].tick)/3600)
assert(st.count==100 and math.abs(st.per_min-expected_trend)<0.01,"trend uses complete-scan timestamps")
local rows=B.rows(1,600);local found
for _,r in ipairs(rows) do if r.key=="item/steel-plate" then found=r end end
assert(found and found.status=="stored" and found.prod==0 and found.cons==0 and found.stock==100,"stored-only items are visible without production history")
-- A saved batch consists solely of serializable state; continuing it after init must preserve progress.
C.request(36010);C.tick(36010)
local cursor=storage.chest_stock.batch.cursor
Sm.init();assert(storage.chest_stock.batch.cursor==cursor)
for tick=36011,36014 do C.tick(tick) end
assert(Sm.stock(1)["item/steel-plate"].count==100,"resume a partial scan without double counting")
local last=storage.stock[#storage.stock].tick
settings.global["ssk-stock-scan-minutes"].value=1
Sm.on_stock_interval_changed()
assert(C.status().interval==3600 and storage.chest_stock.next_tick==last+3600,"shortening a setting reschedules from the last completed scan")
C.tick(last+3599)
assert(not C.status().active,"the 1-minute minimum is a full cooldown")
C.tick(last+3600)
assert(C.status().active,"a shorter cooldown takes effect without rescanning the registry")
local cursor=storage.chest_stock.batch.cursor
settings.global["ssk-stock-scan-minutes"].value=10
Sm.on_stock_interval_changed()
assert(storage.chest_stock.batch.cursor==cursor,"changing interval must not restart an in-flight scan")
for tick=last+3601,last+3604 do C.tick(tick) end
local finished=storage.stock[#storage.stock].tick
assert(storage.chest_stock.next_tick==finished+36000,"an active scan uses the newly selected cooldown on completion")
settings.global["ssk-stock-scan-minutes"].value=15
Sm.on_stock_interval_changed()
assert(storage.chest_stock.next_tick==finished+54000,"increasing the interval postpones the next scan")
settings.global["ssk-stock-scan-minutes"].value=saved_interval
-- Changing the scope invalidates chest-only baselines. Cargo inventories use
-- their dedicated inventory IDs, never the unrelated rocket recipe/result slots.
storage={stock_basis="physical-chests-v1",stock={{tick=0,s={[1]={["item/iron-plate"]=999}}}}}
C.init();assert(storage.stock_basis=="physical-storage-v2" and #storage.stock==0)
local ids=defines.inventory
local old_pad,old_hub,old_silo=ids.cargo_landing_pad_main,ids.hub_main,ids.rocket_silo_attached_cargo_unit
ids.cargo_landing_pad_main,ids.hub_main,ids.rocket_silo_attached_cargo_unit=101,102,103
for i,kind in ipairs({"cargo-landing-pad","space-platform-hub","rocket-silo"}) do
  local entity={valid=true,type=kind,unit_number=900+i,surface={index=1},force=game.forces.player}
  entity.get_inventory=function(id)
    assert(id==100+i,"Wrong cargo stock inventory")
    return {valid=true,get_contents=function() return {{name="iron-plate",count=i*10}} end}
  end
  C.add(entity);C.add(entity)
end
C.tick(1)
assert(storage.stock[1].s[1]["item/iron-plate"]==60 and C.status().tracked==3,
  "Cargo pads, hubs and loaded rocket cargo must join physical stock exactly once")
local surface=game.surfaces[1]
local find_entities=surface.find_entities_filtered
local old_cargo=ids.cargo_unit;ids.cargo_unit=104
local pods={}
for i,entry in ipairs({{"awaiting_launch","space-platform-hub"},{"ascending","space-platform-hub"},
  {"awaiting_launch","rocket-silo"},{"descending","space-platform-hub"}}) do
  local pod={valid=true,type="cargo-pod",unit_number=950+i,surface=surface,force=game.forces.player,
    cargo_pod_state=entry[1],cargo_pod_origin={valid=true,type=entry[2]}}
  pod.get_inventory=function(id)
    assert(i==1 and id==104,"Only waiting platform cargo belongs to stored stock; attached rocket cargo is already counted")
    return {valid=true,get_contents=function() return {{name="iron-plate",count=100}} end}
  end
  pods[#pods+1]=pod
end
surface.find_entities_filtered=function(filter)
  if filter.type=="cargo-pod" then return pods end
  return find_entities(filter)
end
storage.chest_stock.next_tick=0;C.tick(2)
assert(storage.stock[2].s[1]["item/iron-plate"]==160,
  "Cargo waiting at a platform hatch must survive a scan between hub loading and dispatch")
pods[1].cargo_pod_state="ascending"
storage.chest_stock.next_tick=0;C.tick(3)
assert(storage.stock[3].s[1]["item/iron-plate"]==60,
  "A dispatched pod leaves stored stock exactly once at ascent start")
chest(999,"temporary-container",1,{{name="iron-plate",count=7}})
storage.chest_stock.next_tick=0;C.tick(4)
assert(storage.stock[4].s[1]["item/iron-plate"]==67,
  "Landed cargo's temporary container remains physical stock after receipt")
local active,entity_prototypes=script.active_mods,prototypes.entity
script.active_mods={["space-exploration"]="0.7.64"}
prototypes.entity={["se-cargo-rocket-cargo-pod"]={}}
local recovered={valid=true,type="container",name="se-cargo-rocket-cargo-pod",unit_number=1001,
  surface=surface,force=game.forces.player,get_inventory=function(id)
    assert(id==ids.chest)
    return {valid=true,get_contents=function() return {{name="iron-plate",count=33}} end}
  end}
surface.find_entities_filtered=function(filter)
  if filter.name=="se-cargo-rocket-cargo-pod" then return {recovered} end
  if filter.type=="cargo-pod" then return pods end
  return find_entities(filter)
end
storage.chest_stock.next_tick=0;C.tick(5)
assert(storage.stock[5].s[1]["item/iron-plate"]==100 and storage.chest_stock.entities[1001]==recovered,
  "SE's internally-created padless cargo containers must be discovered without a built event or invented receipt")
script.active_mods,prototypes.entity=active,entity_prototypes
surface.find_entities_filtered=find_entities;ids.cargo_unit=old_cargo
ids.cargo_landing_pad_main,ids.hub_main,ids.rocket_silo_attached_cargo_unit=old_pad,old_hub,old_silo

local saved_surfaces = game.surfaces
local key = "fluid/steam"
local function tank(unit, index, amount, force, kind)
  local entity = {unit_number=unit, valid=true, type=kind or "storage-tank", name="modded-tank",
    surface_index=index, surface={index=index}, force=force or game.forces.player, amount=amount, visits=0}
  entity.get_fluid_contents = function()
    assert(entity.type == "storage-tank", "Read the fluid contents of an unsupported entity")
    reads, entity.visits = reads + 1, entity.visits + 1
    return entity.amount > 0 and {[entity.fluid or "steam"]=entity.amount} or {}
  end
  return entity
end

local searches, unscoped_searches = 0, 0
local function tank_surface(index, entities)
  return {index=index, find_entities_filtered=function(filter)
    local found = {}
    if filter.type == "storage-tank" then
      searches = searches + 1
      if filter.force ~= Scope.force() then unscoped_searches = unscoped_searches + 1 end
    end
    for _, entity in ipairs(entities) do
      local wanted = filter.type == entity.type
      if type(filter.type) == "table" then
        for _, kind in ipairs(filter.type) do wanted = wanted or kind == entity.type end
      end
      if entity.valid and wanted and (not filter.force or entity.force == filter.force) then found[#found + 1] = entity end
    end
    return found
  end}
end

local team = {index=42, name="tank-test", valid=true}
local primary, remote_tank, foreign_tank = tank(1101, 1, 1234.5), tank(1102, 2, 40), tank(1103, 1, 33, team)
local pipe, wagon, machine = tank(1104, 1, 77, nil, "pipe"), tank(1105, 1, 77, nil, "fluid-wagon"),
  tank(1106, 1, 77, nil, "assembling-machine")
local surface_one_entities = {primary, foreign_tank, pipe, wagon, machine}
game.surfaces = {[1]=tank_surface(1, surface_one_entities), [2]=tank_surface(2, {remote_tank})}
local legacy = {tick=0, s={[1]={["item/steel-plate"]=110}}}
storage = {stock_basis="physical-storage-v2", stock={legacy}, chest_stock={list={}, entities={}, next_tick=18000}}
Sm.init()
Scope.register(team)
Scope.run(team, C.init)
assert(Sm.stock_known(1) and not Sm.stock_known(1, "fluid") and not next(Sm.stock(1, "fluid")))

local function has_tank_filter(event)
  for _, filter in ipairs(event_filters[event]) do
    if filter.filter == "type" and filter.type == "storage-tank" then return true end
  end
end
assert(has_tank_filter("on_built_entity") and has_tank_filter("on_entity_cloned"))
local built, clone = tank(1107, 1, 1), tank(1108, 1, 2)
handlers.on_built_entity{entity=built}
handlers.on_entity_cloned{source=built, destination=clone}
for i = 1, 32 do handlers.on_built_entity{entity=tank(1200+i, 1, 0)} end
C.add(pipe); C.add(wagon); C.add(machine)
assert(storage.chest_stock.entities[built.unit_number] == built and storage.chest_stock.entities[clone.unit_number] == clone)
assert(not storage.chest_stock.entities[pipe.unit_number] and not storage.chest_stock.entities[wagon.unit_number]
  and not storage.chest_stock.entities[machine.unit_number])

local function scan(tick, should_publish)
  local history, initial = Scope.data().stock, #Scope.data().stock
  for current = tick, tick + 10 do
    local before, before_searches = reads, searches
    C.tick(current)
    assert(reads - before <= C.PER_TICK, "Tanks must share the existing per-tick budget")
    assert(searches - before_searches <= 1, "Tank discovery may query at most one surface per tick")
    if #history > initial then return current end
  end
  assert(not should_publish, "Expected a finished, atomic tank scan")
end

local first = scan(10, true)
assert(first >= 13 and storage.stock[1] == legacy and storage.stock_basis == "physical-storage-v2")
assert(not storage.stock[2].s[1][key] and not Sm.stock(1)[key], "Physical-storage-v2 item consumers must not receive fluids")
local fluid = Sm.stock(1, "fluid")[key]
assert(fluid.count == 1237.5 and fluid.per_min == nil and Sm.stock_known(1, "fluid"))
assert(Sm.stock(2, "fluid")[key].count == 40 and Sm.stock(nil, "fluid")[key].count == 1277.5)
assert(Sm.stock_surfaces()[2] and primary.visits == 1 and built.visits == 1 and clone.visits == 1 and foreign_tank.visits == 0)
assert(searches == 2, "First scan must query each surface once")

Scope.run(team, function()
  C.rescan()
  scan(20, true)
  assert(Sm.stock(1, "fluid")[key].count == 33, "Custom force counts only its own tanks")
end)
local script_tank = tank(1110, 1, 2000)
script_tank.fluid = "water"
surface_one_entities[#surface_one_entities + 1] = script_tank
assert(not storage.chest_stock.entities[script_tank.unit_number], "No build event registered the scripted tank")
local added = tank(1109, 3, 100)
game.surfaces[3] = tank_surface(3, {added})
handlers.on_built_entity{entity=added}
assert(not Sm.stock_known(3, "fluid"), "A new surface has no inherited tank coverage")
primary.amount = 0
local before_reconciliation = searches
local second = scan(first + C.interval(), true)
local water = Sm.stock(1, "fluid")["fluid/water"]
assert(water and water.count == 2000 and script_tank.visits == 1 and primary.visits == 2,
  "Next completed scan must include tanks created without a build event exactly once")
assert(searches - before_reconciliation == 3, "A later scan must reconcile each surface once")
assert(unscoped_searches == 0, "Tank discovery must query only the scanning force")
local surface_one = Sm.stock(1, "fluid")[key]
assert(surface_one.count == 3 and math.abs(surface_one.per_min + 1234.5 / ((second-first)/3600)) < 0.001)
assert(Sm.stock(3, "fluid")[key].per_min == nil and Sm.stock(nil, "fluid")[key].per_min == nil,
  "Newly covered surfaces must not create a trend, including in aggregate")
C.on_surface_deleted(2)
assert(not Sm.stock_known(2, "fluid") and not Sm.stock(2, "fluid")[key] and not storage.chest_stock.entities[remote_tank.unit_number])
assert(Sm.stock(nil, "fluid")[key].count == 103, "Deleted-surface quantities must leave aggregate stock")

storage = {stock_basis="physical-storage-v2", stock={}, chest_stock={list={}, entities={}, next_tick=18000,
  batch={start=100, cursor=1, limit=0, s={[1]={["item/steel-plate"]=12}}, reads=1}}}
C.init()
C.tick(101)
assert(not Sm.stock_known(1, "fluid") and Sm.stock(1)["item/steel-plate"].count == 12,
  "A legacy in-flight item scan must finish with its saved totals")
scan(102, true)
assert(Sm.stock(1, "fluid")["fluid/water"].count == 2000,
  "The first tank scan after a legacy batch must bypass its cooldown")

local Cells = TREQ("scripts.cells")
local item = "item/steel-plate"
local function linked_cell(id, parent, surface_index, stops)
  return {id=id, parent_id=parent, surface_index=surface_index, members={}, positions={}, stops=stops}
end
local function stop(unit, buffers, surface_index)
  local entity = {valid=true, type="train-stop", unit_number=unit,
    force=game.forces.player, surface={index=surface_index or 1}}
  return {entity=entity, buffers=buffers, role="import"}
end
local old_budget = C.PER_TICK
C.PER_TICK = 1
storage = {}
C.init()
local linked_chest = chest(1301, "container", 1, {{name="steel-plate", count=6}, {name="steel-plate", count=3, quality="rare"}})
local empty_chest = chest(1302, "container", 1, {})
local linked_tank = tank(1303, 1, 12.5)
local remote_buffer = tank(1304, 2, 40)
local root, child, empty, remote, late_cell = 6, 2, 4, 9, 10
local records = {
  [root] = linked_cell(root, nil, 1, {[1401]=stop(1401, {[1301]=linked_chest})}),
  [child] = linked_cell(child, root, 1, {[1402]=stop(1402, {[1301]=linked_chest, [1303]=linked_tank})}),
  [empty] = linked_cell(empty, nil, 1, {[1403]=stop(1403, {[1302]=empty_chest})}),
  [remote] = linked_cell(remote, nil, 2, {[1404]=stop(1404, {[1304]=remote_buffer}, 2)}),
}
storage.production_cells = {records=records, drafts={}}
game.surfaces = {[1]=tank_surface(1, {}), [2]=tank_surface(2, {})}
Cells.reindex()
assert(storage.chest_stock.entities[1303] == linked_tank, "Register linked entities even without a build notification")
assert(table.concat(storage.cell_buffer_units[1301], ",") == "2,6")
assert(table.concat(storage.cell_buffer_units[1303], ",") == "2,6")
assert(storage.cell_buffer_cells[root] and storage.cell_buffer_cells[child] and storage.cell_buffer_cells[empty])

C.request(200)
records[late_cell] = linked_cell(late_cell, nil, 1, {[1405]=stop(1405, {[1302]=empty_chest})})
Cells.reindex()
local before_reads = reads
local completed = scan(200, true)
local first_cells = storage.stock[1].cells
assert(first_cells[root][item] == 9 and first_cells[child][item] == 9, "Count shared buffers once per cell")
assert(first_cells[root][key] == 12.5 and first_cells[child][key] == 12.5, "Child-only tanks feed ancestors too")
assert(first_cells[empty] and not next(first_cells[empty]) and not first_cells[late_cell])
assert(reads - before_reads == 4 and linked_tank.visits == 1, "Scan linked and unlinked totals with one read per entity")

local next_scan = completed + C.interval()
C.request(next_scan)
C.on_surface_deleted(2)
Cells.on_surface_deleted(2)
game.surfaces[2] = nil
assert(not records[remote] and not first_cells[remote] and not storage.chest_stock.batch.cells[remote])
C.purge_cells({[child]=true})
assert(not first_cells[child] and not storage.chest_stock.batch.cells[child])
scan(next_scan, true)
local next_cells = storage.stock[2].cells
assert(not next_cells[child] and not next_cells[remote] and next_cells[late_cell] and not next(next_cells[late_cell]))
assert(next_cells[root][item] == 9 and next_cells[root][key] == 12.5)
assert(storage.stock[2].cell_scopes[root] == "1301,1303")
records[empty].ports = {inputs = {[item] = true}, outputs = {}}
assert(B.cell_linked_stock(records[empty], item) == 0)
records[empty].stops[1403].entity.valid = false
assert(B.cell_linked_stock(records[empty], item) == nil)
local after_destroy = storage.stock[2].tick + C.interval()
scan(after_destroy, true)
assert(not storage.stock[3].cells[empty] and not storage.stock[3].cell_scopes[empty],
  "A destroyed stop must not attribute its surviving chest")
assert(storage.chest_stock.entities[1302] == empty_chest, "The surviving chest still counts as physical stock")
-- Lose a buffer after its successful read, before the rest of the batch finishes.
local interrupted = storage.stock[3].tick + C.interval()
C.tick(interrupted)
assert(storage.chest_stock.batch.read_units[1301])
linked_chest.force = {index = 99}
local interrupted_tick = scan(interrupted + 1, true)
local published = storage.stock[4]
assert(published.s[1][item] == 9 and published.tanks[1][key] == 12.5)
assert(not published.cells[root] and not published.cell_scopes[root]
  and not published.cell_scope_revs[root] and not published.cell_surfaces[root])
assert(published.cells[late_cell] and published.cell_scope_revs[late_cell] and published.cell_surfaces[late_cell] == 1)

game.tick = interrupted_tick
local History, Csv = TREQ("scripts.history"), TREQ("scripts.export_csv")
local history = History.cell_history(36000, item, records[root])
assert(#history.stock > 0, "Earlier complete measurements must survive")
for _, point in ipairs(history.stock) do
  assert(not point.measured or point.tick ~= interrupted_tick)
end
for _, row in ipairs(Csv.history({period=36000}, item, records[root]).rows) do
  assert(row.record ~= "stock_measured" or row.end_tick ~= interrupted_tick)
end
C.PER_TICK = old_budget
game.surfaces = saved_surfaces
storage,game.tick=saved_storage,saved_tick
print("CHEST AND TANK STOCK OK: shared budget, complete scans, stock migration, registry events, force/surface scope and trends")
print("SCRIPT-CREATED TANK RECONCILIATION PASS")
print("LINKED STORAGE SCAN PASS: inherited and deduplicated contents, empty buffers, scan-start membership and deletion")
