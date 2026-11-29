return function(handlers)
  local Sm,UI=TREQ('scripts.sampler'),TREQ('scripts.ui')
  local p=game.players[1];local canonical=game.forces.player
  local foreign={name='other',recipes={},index=2}
  local unit=989898
  local e={valid=true,type='assembling-machine',name='assembling-machine-1',unit_number=unit,
    surface=game.surfaces[1],force=foreign,products_finished=0,crafting_speed=3200,
    productivity_bonus=0,crafting_progress=0,bonus_progress=0}
  e.get_recipe=function()return {name='iron-plate'}end
  local function total()
    local n=0
    for _,bin in pairs(storage.bins) do
      local sample=bin.rec[1] and bin.rec[1]['iron-plate']
      if sample then n=n+sample.c end
    end
    return n
  end
  local function advance()
    for _=1,60 do game.tick=game.tick+1;Sm.on_tick(game.tick) end
  end
  local base_capacity=Sm.capacity(1)['iron-plate']
  local base_count=Sm.machine_counts(1)['iron-plate']
  local crafts=total()
  Sm.add(e);e.products_finished=100;advance()
  assert(storage.machines[unit] and storage.machines[unit].r==nil,
    'Foreign machine may be an ownership candidate, never a sampled recipe')
  assert(Sm.capacity(1)['iron-plate']==base_capacity and Sm.machine_counts(1)['iron-plate']==base_count
    and total()==crafts,'Foreign crafts/capacity/counts leaked into player-force accounting')
  e.force=canonical;advance()
  assert(total()==crafts and Sm.capacity(1)['iron-plate']==base_capacity+1000,
    'Foreign-to-player transition must reset the counter baseline and include capacity')
  e.products_finished=101;advance();assert(total()==crafts+1)
  e.force=foreign;e.products_finished=151
  assert(Sm.capacity(1)['iron-plate']==base_capacity and Sm.machine_counts(1)['iron-plate']==base_count,
    'Capacity/counts must exclude a force change before its next sampled visit')
  advance();assert(total()==crafts+1)
  e.force=canonical;e.products_finished=201;advance()
  assert(total()==crafts+1,'Foreign interval was counted after returning to player ownership')
  e.products_finished=202;advance();assert(total()==crafts+2)
  e.valid=false;advance();assert(storage.machines[unit]==nil)
  local scope=TREQ('scripts.force_scope')
  foreign.valid=true
  game.forces[foreign.name]=foreign
  UI.open(p);p.force=foreign
  handlers.on_player_changed_force{player_index=p.index,force=canonical}
  assert(not UI.is_open(p) and p.gui.top.ssk_toggle.enabled, 'Changing teams closes old charts and enables the new toolbar')
  UI.open(p)
  assert(UI.is_open(p), 'Players on custom forces can open Production Flow')
  scope.run(foreign,function()
    assert(Sm.capacity(1)['iron-plate']==nil and scope.data().bins~=storage.bins)
    e.force,e.valid,e.products_finished=foreign,true,0
    Sm.add(e);e.products_finished=12;advance()
    assert(Sm.capacity(1)['iron-plate']==1000 and Sm.machine_counts(1)['iron-plate']==1)
    local count=0
    for _,b in pairs(scope.data().bins) do
      local sample=b.rec[1] and b.rec[1]['iron-plate']
      count=count+(sample and sample.c or 0)
    end
    assert(count==12,'Custom force records only its own crafts')
  end)
  assert(total()==crafts+2 and Sm.capacity(1)['iron-plate']==base_capacity)
  p.force=canonical;handlers.on_player_changed_force{player_index=p.index,force=foreign}
  assert(not UI.is_open(p) and p.gui.top.ssk_toggle.enabled)
  e.valid=false
  scope.run(foreign,advance)
  game.forces[foreign.name]=nil;storage.force_production[foreign.index]=nil
  UI.open(p)
  print('FORCE SCOPE OK: separate production and capacity, reset on ownership changes, team UI switch')
end
