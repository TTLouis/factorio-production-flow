local SK,V,P,S=TREQ("scripts.sankey_ui"),TREQ("scripts.view"),TREQ("shared.palette"),TREQ("shared.sprites")
local player=game.players[1]
local previous_mode=player.mod_settings["ssk-live-sankey-overview"]
player.mod_settings["ssk-live-sankey-overview"]={value=true}
local c=player.gui.screen.add{type="flow",name="full_readability_test"}
local function find(e,action,key)
  if e.tags.ssk_sk==action and (not key or e.tags.key==key) then return e end
  for _,child in ipairs(e.children) do local hit=find(child,action,key); if hit then return hit end end
end
local function event(e) return {player_index=1,element=e} end
local function find_rate(e,key)
  if e.tags.ssk_rate==key then return e end
  for _,child in ipairs(e.children) do local hit=find_rate(child,key); if hit then return hit end end
end
for _,renderer in ipairs({"poly","sprites"}) do
  local us={view="detail",layout="clean",lines="curves",heights="sqrt",renderer=renderer,
    period=600,canvas_w=1600,settings_open=true} -- Unpin and Colors live in Chart settings
  SK.fill(player,c,us,1600,850,true)
  assert(#c.ssk_bar.ssk_toolbar_strip.ssk_toolbar_rows.children==1,"Full Sankey must reclaim the hint row")
  local L=V.build(player,us,us.chart_layout_width,850)
  local before={}
  for k,n in pairs(L.nodes) do before[k]={n.top,n.x} end
  local segments=0
  for _,sg in ipairs(L.segments or {}) do if sg.a.kind=="via" or sg.b.kind=="via" then segments=segments+1 end end
  assert(segments>0,"fixture must test a ribbon across intermediate columns")
  for _,r in ipairs(storage.sk_render[1].ribbons) do
    assert(r.color==P.material(r.to),"every segment must use the logical destination color")
    if r.ro then assert(math.abs(r.ro.color.r-P.tint(P.muted(r.color)).r)<1e-8) end
  end
  local function overview_color(key)
    return assert(find(c,"overview_jump",key)).sprite
  end
  local function overview_has_ribbon(color)
    local paths=c.ssk_body.ssk_sidebar.ssk_overview.ssk_overview_map.ssk_overview_paths
    local suffix=string.format("-c%02d",color)
    for _,piece in ipairs(paths.children) do
      if piece.type=="sprite" and piece.sprite:sub(-#suffix)==suffix then return true end
    end
    return false
  end
  local upstream, unrelated="item/copper-ore","item/plastic-bar"
  local upstream_color, unrelated_color=overview_color(upstream),overview_color(unrelated)
  assert(SK.on_click(event(find(c,"node","item/electronic-circuit")),us)=="rebuild")
  SK.fill(player,c,us,1600,850,false)
  assert(storage.sk_render[1].selected=="item/electronic-circuit")
  assert(overview_color(upstream)==upstream_color and overview_color(unrelated)==S.bar(P.DIM),
    "The overview must keep the full upstream chain coloured and dim unrelated nodes")
  assert(overview_has_ribbon(P.OVERVIEW_DIM) and overview_has_ribbon(P.material(us.sel))
    and not overview_has_ribbon(P.DIM) and overview_color(us.sel)==S.bar(P.material(us.sel)),
    "Overview ribbons must keep readable background links and emphasize the selected chain")
  local node=find(c,"node","item/plastic-bar")
  SK.on_hover(event(node),true)
  assert(overview_color(unrelated)==S.bar(P.DIM),"Hovering must keep the overview on the pinned selection")
  SK.on_hover(event(node),false)
  assert(storage.sk_render[1].selected==us.sel)
  SK.on_click(event(find(c,"center_selection")),us)
  SK.fill(player,c,us,1600,850,false)
  assert(us.chart_viewport and not us.center_pending)
  L=V.build(player,us,us.chart_layout_width,850)
  for k,n in pairs(L.nodes) do assert(n.top==before[k][1] and n.x==before[k][2],"pin/center must not reflow") end
  SK.on_click(event(find(c,"unpin")),us); assert(us.sel==nil)
  local colors=find(c,"balance_colors"); colors.selected_index=2
  SK.on_selection(event(colors),us); SK.fill(player,c,us,1600,850,false)
  assert(overview_color(unrelated)==unrelated_color and not overview_has_ribbon(P.OVERVIEW_DIM)
    and overview_has_ribbon(P.muted(P.material(upstream))),
    "Clearing the selection must restore overview colours")
  for _,r in ipairs(storage.sk_render[1].ribbons) do assert(r.color==P.material(r.from)) end
end

for _,renderer in ipairs({"poly","sprites"}) do
  local us={view="detail",layout="clean",renderer=renderer,period=600,show_labels=true,
    hidden={["item/transport-belt"]=true}}
  local key="item/iron-plate"
  SK.fill(player,c,us,900,360,true)
  local pane=SK.scroll_pane(c)
  local layout=V.build(player,us,us.chart_layout_width,360)
  local tip=LOC(assert(find(pane,"node",key)).tooltip)
  assert(tip:find("Made by",1,true) and tip:find("Used by",1,true) and tip:find("items/s",1,true))
  assert(SK.on_click(event(assert(find(c,"overview_jump",key))),us)=="rebuild")
  SK.fill(player,c,us,900,360,false)
  assert(us.sel==key and not us.center_pending,"overview node must select and center")
  local side=c.ssk_body.ssk_sidebar.ssk_selected_material
  local scroll=side.ssk_selected_scroll
  local card=scroll.ssk_rate_card_body
  local breakdown={}
  for _, row in ipairs(card.children) do
    if row.caption then breakdown[#breakdown+1]=LOC(row.caption) end
  end
  local selected_rates=table.concat(breakdown,"\n")
  local masked=assert(selected_rates:find("Masked from the chart",1,true))
  assert(selected_rates:find("transport belt",masked,true),selected_rates)
  local more=assert(find(side,"selection_actions"))
  assert(not more.toggled and not find(side,"hide") and find(side,"deselect"))
  SK.on_click(event(more),us)
  SK.fill(player,c,us,900,360,false)
  assert(more.toggled and scroll.ssk_selection_menu.visible and find(side,"hide") and find(side,"move_group") and find(side,"new_group"),
    "chart edits must open from the selected material")
  assert(not find(c.ssk_bar,"hide") and not find(c.ssk_bar,"move_group"))
  local group=find(side,"move_group")
  local field=find(side,"new_group").parent.ssk_newgroup
  local preset=find(c.ssk_bar,"preset")
  local mark=find(c,"overview_jump",key)
  field.text="Unsubmitted group"
  for _,automatic in ipairs{true,false} do
    local rate=scroll.ssk_rate_card_body.children[1]
    SK.fill(player,c,us,900,360,false,automatic,nil,not automatic)
    assert(side.ssk_selected_scroll == scroll and scroll.valid)
    assert(group==find(side,"move_group") and field.text=="Unsubmitted group")
    assert(preset==find(c.ssk_bar,"preset") and mark==find(c,"overview_jump",key))
    assert(rate.valid == automatic, "Unchanged rates should only be rebuilt on a manual refresh")
  end
  SK.on_click(event(find(c,"zoom_in")),us)
  SK.fill(player,c,us,900,360,false)
  assert(us.render_zoom==1.1 and pane.ssk_canvas.style.width>layout.content_w and pane.ssk_canvas.style.height>layout.content_h)
  local viewport = us.chart_viewport
  local map = c.ssk_body.ssk_sidebar.ssk_overview.ssk_overview_map
  local outline = map.ssk_viewport_outline
  local left = outline.children[1]
  SK.pan_to(player,c,us,0,0)
  local initial_top = left.style.top_margin
  assert(viewport.max_y>0 and SK.pan_to(player,c,us,viewport.max_x,viewport.max_y))
  assert(pane.ssk_canvas.style.top_margin==-viewport.max_y and left.style.top_margin>initial_top)
  assert(outline.children[1]==left and outline.ignored_by_interaction,"viewport outline must be retained and click-through")
  SK.on_click(event(find(c,"zoom_out")),us)
  SK.fill(player,c,us,900,360,false)
  assert(math.abs(us.render_zoom-1)<1e-8)
  SK.on_click(event(find(c,"zoom_fit")),us)
  SK.fill(player,c,us,900,360,false)
  assert(us.render_zoom<0.8 and us.sel==key and pane.horizontal_scroll_policy=="never")
  assert(us.chart_viewport.x==0 and us.chart_viewport.y==0 and us.chart_viewport.max_x==0 and us.chart_viewport.max_y==0)
  assert(pane.ssk_canvas.style.height<=360 and find(pane,"node",key).tags.part=="bar")
  local fitted=V.build(player,us,us.chart_layout_width,360)
  local limit=math.min(1,(us.chart_layout_width-26)/fitted.content_w,(pane.style.height-12)/fitted.content_h)
  assert(us.render_zoom==math.floor(limit*10)/10,"Fit must round down to the largest fitting 10% step")
  for k,n in pairs(fitted.nodes) do
    assert(n.x==layout.nodes[k].x and n.y==layout.nodes[k].y,"zoom must preserve the routing layout")
  end
  local function overview_labels()
    local labels={}
    for _, wrapper in ipairs(pane.ssk_canvas.children) do
      local child=wrapper.children[1]
      if child and child.tags.ssk_label then
        assert(wrapper.ignored_by_interaction and child.ignored_by_interaction)
        labels[child.tags.ssk_label]=child
      end
      assert(not child or (not child.tags.ssk_rate and child.type~="sprite-button"),
        "Labels below 80% must show just material names")
    end
    return labels
  end
  us.chart_zoom,us.chart_fit=0.4,false
  SK.fill(player,c,us,900,360,false)
  local labels=overview_labels()
  assert(labels[key] and labels["item/iron-ore"] and LOC(labels["item/iron-ore"].caption):lower()=="iron ore")
  us.show_labels=false
  SK.fill(player,c,us,900,360,false)
  labels=overview_labels()
  local name=next(labels)
  assert(name==key and next(labels,name)==nil,"Show labels off must keep only the selected material name")
  local toolbar_height=c.ssk_bar.style.height
  SK.fill(player,c,us,600,360,false)
  local drawer=assert(c.ssk_selected_material)
  assert(drawer.tags.key==key and drawer.style.left_margin+drawer.style.width==SK.scroll_pane(c).style.width
    and c.ssk_bar.style.height==toolbar_height,"narrow selection must overlay the chart without resizing it")
  SK.on_click(event(find(drawer,"deselect")),us)
  SK.fill(player,c,us,600,360,false)
  assert(not c.ssk_selected_material and not us.sel,"closing the drawer must clear the selection")
end
-- Native GUI lengths are rounded separately after scaling. Each tight wrapper
-- and its following Y-reset must return to the canvas origin.
-- The old top + height - (top + height) cancellation drifts at 125%.
local original_scale=player.display_scale
local function pixels(value,scale)
  local n=(value or 0)*scale
  return n<0 and math.ceil(n) or math.floor(n)
end
for _,scale in ipairs({1,1.25,1.5}) do
  player.display_scale=scale
  for _,renderer in ipairs({"poly","sprites"}) do
    local us={view="detail",layout="clean",renderer=renderer,period=600,show_labels=true}
    SK.fill(player,c,us,1600,850,true)
    local advance=0
    local overlays=SK.scroll_pane(c).ssk_canvas.children
    assert(#overlays>20,"scaling regression needs multiple overlays")
    for i,overlay in ipairs(overlays) do
      local s=overlay.style
      advance=advance+pixels(s.top_margin,scale)+pixels(s.height,scale)+pixels(s.bottom_margin,scale)
      if overlay.type=="flow" then
        assert(overlays[i+1] and overlays[i+1].tags.ssk_position_reset,"positioned flow needs a Y reset")
        assert(advance==pixels(s.top_margin,scale),"scaled wrapper height did not cancel")
      else
        assert(advance==0,"scaled overlays move subsequent icons, bars or ribbon hover targets")
      end
      if overlay.type=="flow" then
        local child=assert(overlay.children[1])
        assert((child.style.top_margin or 0)+(child.style.height or 0)<=s.height,
          "overlay wrapper would cull its child")
      end
    end
    assert(advance==0,"last overlay must restore canvas origin")
  end
end
player.display_scale=original_scale
-- Regression: dense columns must not fall back to scale=1 and giant ribbons.
local us={view="detail",layout="clean",lines="curves",heights="linear",period=600}
SK.defaults(us)
local dense=V.build(player,us,900,180)
local slots={}
for k,n in pairs(dense.nodes) do slots[k]=n end
for _,sg in ipairs(dense.segments) do slots[sg.a.key]=sg.a; slots[sg.b.key]=sg.b end
local minimum,actual={},{}
for _,n in pairs(slots) do
  local h=dense.min_t
  if n.kind~="via" then
    local tin=(#n.ins+(n.w_stub_in>0 and 1 or 0))*dense.min_t
    local tout=(#n.outs+(n.w_stub_out>0 and 1 or 0))*dense.min_t
    h=V.NODE_HEAD+math.max(V.F_BAR_MIN,tin,tout)
  end
  minimum[n.ci]=(minimum[n.ci] or -V.F_GAP)+h+V.F_GAP
  actual[n.ci]=(actual[n.ci] or -V.F_GAP)+n.slot+V.F_GAP
end
local target=180-V.PAD_TOP-V.PAD_BOTTOM
for _,h in pairs(minimum) do target=math.max(target,h) end
for _,h in pairs(actual) do assert(h<=target+0.02,"dense fit enlarged columns beyond their readable minimum") end
for _,col in ipairs(dense.cols) do
  table.sort(col,function(a,b) return a.top<b.top end)
  local previous=-1e9
  for _,n in ipairs(col) do
    assert(n.top>=V.PAD_TOP-0.01 and n.top>=previous-0.01)
    assert(n.y+n.h<=dense.content_h+0.01)
    previous=n.top+n.slot+V.F_GAP
  end
end
-- Balance uses report selected material consumed, including multi-output recipes.
local N=TREQ("scripts.neighborhood")
local nodes={ ["fluid/water"]={kind="fluid",prod=100,cons=80},
  ["item/concrete"]={kind="item",prod=20,cons=19},
  ["recipe/oil"]={kind="recipe"},["fluid/heavy-oil"]={kind="fluid"} }
local aliases=N.build(nodes,{{from="fluid/water",to="item/concrete",rate=35},
  {from="fluid/water",to="recipe/oil",rate=45},{from="recipe/oil",to="fluid/heavy-oil",rate=30}},
  {residuals={}},"fluid/water",1)
assert(aliases["item/concrete#use"].selected_usage==35 and aliases["item/concrete#use"].prod==20)
assert(aliases["recipe/oil#use"].selected_usage==45)
for _,focus in ipairs({"item/iron-plate","fluid/petroleum-gas"}) do
local fx={view="focus",neighborhood=true,focus=focus,period=600,renderer="poly",show_labels=true}
SK.fill(player,c,fx,900,700,true)
local material=V.build(player,fx,900,700)
local checked=0
for k,n in pairs(material.nodes) do
  if n.selected_usage then
    local target=find(c,"node",k)
    assert(LOC(target.tooltip[7]):find(" consumed", 1, true), "consumer tooltip must identify selected material usage")
    assert(LOC(target.tooltip[6]):find(focus:sub(1,5)=="fluid" and "fluid/s" or "items/s",1,true))
    assert(find_rate(c,k).caption==target.tooltip[6],"visible uses label must match selected-material consumption")
    if n.kind~="recipe" then assert(LOC(target.tooltip[8]):find("Consumer production:",1,true)) end
    checked=checked+1
  end
end
assert(checked>0)
end
c.destroy(); TREQ("scripts.canvas").clear(player.index)
player.mod_settings["ssk-live-sankey-overview"]=previous_mode
print("FULL READABILITY OK: logical ribbon colors, fit bounds, stable pin/center and selected-material usage")
