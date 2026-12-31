local N=TREQ("scripts.transport_history_entities")
local Panels=TREQ("scripts.se_transfer_panels")
local player=game.players[1]
local us=storage.ui[player.index]
local force,surface=player.force,player.surface
local saved=us.transport_entity_favs;us.transport_entity_favs={}
local function endpoint(id,name,kind,sf,owner)
  return {unit_number=id,name=name,kind=kind,surface=sf or surface,force=owner or force,entity={valid=false}}
end
local a=endpoint(2001,"se-rocket-launch-pad","rocket_sender")
local b=endpoint(2002,"se-rocket-launch-pad","rocket_sender")
local c=endpoint(2003,"se-delivery-cannon","delivery-cannon")
local d=endpoint(2004,"se-delivery-cannon","delivery-cannon")
local foreign=endpoint(2005,"se-rocket-launch-pad","rocket_sender",surface,{valid=true})
local away=endpoint(2006,"se-rocket-launch-pad","rocket_sender",{index=991,valid=true})
local idle_launch=endpoint(2007,"se-rocket-launch-pad")
local idle_landing=endpoint(2008,"se-rocket-landing-pad")
local landing=endpoint(2009,"se-rocket-landing-pad","rocket_receiver")
local receiver=endpoint(2010,"se-delivery-cannon-chest")
local items={{name="iron-plate",count=100,quality="normal"}}
local data={from_tick=game.tick-600,to_tick=game.tick,records={
  {key="entity:a",method="rocket",direction="exports",tick=game.tick-180,sender=a,sent=items},
  {key="entity:a2",method="rocket",direction="exports",tick=game.tick-120,sender=a,receiver=a,sent=items},
  {key="entity:b",method="rocket",direction="exports",tick=game.tick-60,sender=b,receiver=away,sent=items},
  {key="entity:c",method="cannon",direction="unpaired",tick=game.tick-30,sender=c}}}
local discovered={cannons={{endpoint=d}},receivers={{endpoint=receiver}},
  launch_pads={{endpoint=idle_launch},{endpoint=a},{endpoint=foreign},{endpoint=away}},
  landing_pads={{endpoint=landing},{endpoint=idle_landing}}}
local records={data.records[1],data.records[2],data.records[3],data.records[4],
  {key="entity:landing",method="rocket",direction="imports",tick=game.tick-150,arrival_tick=game.tick-90,receiver=landing}}
local entries,map=N.entries({records=records},surface,force,discovered)
assert(#entries==8 and map[N.key(a,surface,force)].count==2 and map[N.key(a,surface,force)].last==game.tick-120,
  "Discovered launch pad must preserve its unique records and latest departure")
assert(map[N.key(landing,surface,force)].count==1 and map[N.key(landing,surface,force)].last==game.tick-90,
  "Discovered landing pad must preserve its latest receipt")
assert(N.key(foreign,surface,force)==nil and N.key(away,surface,force)==nil,"Foreign or remote entities leaked into the list")
for i,group in ipairs({"cannon","cannon","rocket_sender","rocket_sender","rocket_sender","rocket_receiver","rocket_receiver","receiver"}) do
  assert(entries[i].group==group,"Entity groups have unstable ordering")
end
assert(entries[5].endpoint==idle_launch and entries[5].count==0 and entries[5].last==nil)
assert(entries[6].endpoint==idle_landing and entries[6].count==0 and entries[6].last==nil)
local rockets=N.entries({records={}},surface,force,discovered,"rocket")
assert(#rockets==4 and rockets[1].endpoint==a and rockets[2].endpoint==idle_launch
  and rockets[3].endpoint==idle_landing and rockets[4].endpoint==landing)
local cannons=N.entries({records={}},surface,force,discovered,"cannon")
assert(#cannons==2 and cannons[1].endpoint==d and cannons[2].endpoint==receiver)
assert(#N.entries({records={}},surface,force,discovered,"cargo-pod")==0)
local fixture=player.gui.screen.add{type="flow",name="entity_history_test",direction="vertical"}
local state={history={}}
local discovered = {cannons={{endpoint=d}}}
local function render(height) N.render(fixture,player,surface,10,state,1200,height or 650,data,discovered) end
local function find(e,predicate)
  if predicate(e) then return e end
  for _,child in ipairs(e.children) do local hit=find(child,predicate);if hit then return hit end end
end
local old_root=fixture.add{type="flow",name="entity_history",tags={width=1200,height=650,framed=2}}
old_root.add{type="flow",name="sidebar"}.add{type="label",name="note"}
render();local root=fixture.entity_history
assert(not old_root.valid and root.tags.framed==4 and root.sidebar.note==nil,"Open sidebars must rebuild without the help label")
assert(root.sidebar.box.style.height==650-56-2*12 and root.sidebar.box.style.top_margin==12,
  "The list frame must fill the reclaimed height inside the sidebar insets")
assert(not root.divider and root.sidebar.spec.type=="frame" and root.main.spec.type=="frame"
  and root.sidebar.spec.style=="inside_deep_frame" and root.main.spec.style==root.sidebar.spec.style
  and root.sidebar.style.padding==0 and root.main.style.padding==4
  and root.sidebar.style.height==650 and root.main.style.height==650
  and root.sidebar.style.width+root.main.style.width+root.style.horizontal_spacing==1200,
  "History must reuse Balance's sibling inset panels with matching depth, padding and exact width")
assert(state.history.entity==nil and root.sidebar.box.total.children[1].toggled and #Panels.last_records(state.history)==4,"Total must be the default aggregate")
assert(not root.sidebar.box.partial.visible)
discovered.landing_truncated = true
for _, entry in ipairs({{"all", true}, {"cannon", false}, {"rocket", true}, {"cargo-pod", false}}) do
  state.history.method = entry[1]
  render()
  assert(root.sidebar.box.partial.visible == entry[2])
end
discovered.landing_truncated, discovered.truncated = false, true
for _, entry in ipairs({{"rocket", false}, {"cannon", true}, {"cargo-pod", false}}) do
  state.history.method = entry[1]
  render()
  assert(root.sidebar.box.partial.visible == entry[2])
end
discovered.truncated, state.history.method = false, nil
render()
local key=N.key(a,surface,force)
local pick=assert(find(root,function(e)return e.tags.history_entity==key end))
assert(N.on_click({element=pick,player_index=player.index},state));render()
assert(state.history.entity==key and #Panels.last_records(state.history)==2,"Entity selection did not filter timeline/log input")
assert(#data.records==4 and data.records[1].sent[1].count==100,"Entity filtering mutated source records")
local search=root.sidebar.strip.controls.search;search.text="2002"
assert(N.on_text_changed({element=search},state));render()
assert(fixture.entity_history==root and root.sidebar.strip.controls.search==search,"Search refresh rebuilt focused controls")
assert(find(root.sidebar.box.scroll,function(e)return e.tags.history_entity==N.key(b,surface,force) end)
  and not find(root.sidebar.box.scroll,function(e)return e.tags.history_entity==key end),"Entity search did not narrow the list")
assert(N.on_click({element={valid=true,tags={history_entity_clear_search=true}},player_index=player.index},state));render()
local star=assert(find(root,function(e)return e.tags.history_entity_favourite==key end))
assert(star.spec.style=="tool_button" and star.style.width==24)
assert(N.on_click({element=star,player_index=player.index},state) and us.transport_entity_favs[key]);render()
state.history.bucket=game.tick-600;state.history.exchange="old"
assert(N.on_click({element=root.sidebar.box.total.children[1],player_index=player.index},state));render()
assert(state.history.entity==nil and state.history.bucket==nil and state.history.exchange==nil and #Panels.last_records(state.history)==4)
assert(N.on_click({element={valid=true,tags={history_entity=key}},player_index=player.index},state));render()
assert(state.history.entity==key,"Destroyed historical entities lost their recorded identities")
render(410)
local compact_box=fixture.entity_history.sidebar.box
assert(compact_box.style.height==410-56-2*12 and compact_box.scroll.vertical_scroll_policy=="dont-show-but-allow-scrolling",
  "The rows must use the reclaimed height before reserving space for a scrollbar")
data.records={};render()
assert(state.history.entity==nil and #Panels.last_records(state.history)==0,"Expired selection did not return to Total")
assert(N.on_click({element={valid=true,tags={history_entity="untrusted"}},player_index=player.index},state))
assert(state.history.entity==nil,"Forged entity key selected unrelated history")
fixture.destroy();us.transport_entity_favs=saved
print("HISTORY ENTITIES PASS: Total default, scoped groups, unique record counts, focus, favourites, search stability, immutable data and safe expiry")
