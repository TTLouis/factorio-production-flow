local SK, Model, View = TREQ("scripts.sankey_ui"), TREQ("scripts.model"), TREQ("scripts.view")
local player = game.players[1]
local model = { seconds=60, edges={}, residuals={}, rates={recipes={}} }
for _, name in ipairs({"water-barrel", "empty-water-barrel"}) do
  local recipe = assert(storage.graph.recipes[name])
  model.rates.recipes[name] = {normal_cps=1,cps=1}
  for _, part in ipairs(recipe.ingredients) do
    local r=model.residuals[part.key] or {prod=0,cons=0}; r.cons=r.cons+part.amount; model.residuals[part.key]=r
    model.edges[#model.edges+1]={from=part.key,to="recipe/"..name,rate=part.amount,reversing=recipe.reversing}
  end
  for _, part in ipairs(recipe.products) do
    local r=model.residuals[part.key] or {prod=0,cons=0}; r.prod=r.prod+part.amount; model.residuals[part.key]=r
    model.edges[#model.edges+1]={from="recipe/"..name,to=part.key,rate=part.amount,reversing=recipe.reversing}
  end
end
local original=Model.build
Model.build=function() return model end
player.mod_settings["ssk-return-direction-markers"]={value=true}
local c=player.gui.screen.add{type="flow",name="return_zoom_test"}
local us={view="detail",layout="clean",lines="curves",heights="sqrt",renderer="sprites",period=600,chart_fit=false,chart_zoom=1}
local function all(e,key,value,out)
  out=out or {}
  if e.tags[key]==value then out[#out+1]=e end
  for _, child in ipairs(e.children) do all(child,key,value,out) end
  return out
end
local function capture(zoom)
  us.chart_zoom=zoom
  SK.fill(player,c,us,1600,850,true)
  local markers=all(c,"ssk_return_direction","left")
  local labels=all(c,"ssk_loop_return","recipe/empty-water-barrel")
  assert(#markers>0,"fixture must have visible return direction markers")
  local coords={}
  for _,m in ipairs(markers) do
    local s=m.parent.style
    coords[#coords+1]={s.left_margin,s.top_margin,s.width,s.height}
  end
  return coords,labels
end
local one,labels=capture(1)
assert(#labels>0,"return label must be present at full detail")
local half,small_labels=capture(.5)
assert(#small_labels==0,"small zoom intentionally suppresses detailed labels")
assert(#one==#half,"zoom must preserve return marker count")
for i=1,#one do for j=1,4 do
  assert(math.abs(half[i][j]-one[i][j]*.5)<=1,"return markers must follow chart zoom")
end end
-- Exercise the same drawing and viewport pipeline for an opted-in cell graph.
local original_build, layout = View.build
View.build = function(...) layout = original_build(...); return layout end
capture(1)
View.build = function() return layout end
do
  local Geometry, Palette, Sprites = TREQ("scripts.ribbon_geometry"), TREQ("shared.palette"), TREQ("shared.sprites")
  local route = layout.returns[1]
  local n = route.sources[1]
  local color = n.color or n.ginfo.color
  local from = n.x + View.NODE_W + (route.offset or 10) + 20
  local leg = {from=from, x=from+16, y=n.y+n.h+6}
  local previous = route.source_legs
  route.source_legs = {leg}
  capture(1)
  local function has_piece(root, sprite, x, y, w, h, wrapped)
    if root.type == "sprite" and root.sprite == sprite then
      local s = (wrapped and root.parent or root).style
      if s.left_margin == x and s.top_margin == y and s.width == w and s.height == h then return true end
    end
    for _, child in ipairs(root.children) do
      if has_piece(child, sprite, x, y, w, h, wrapped) then return true end
    end
  end
  local function round(x) return math.floor(x + .5) end
  assert(has_piece(c, Sprites.return_line(color), round(from), round(leg.y), 18, 2, true),
    "The chart must draw the jog from the adjusted approach")
  local map = c.ssk_body.ssk_sidebar.ssk_overview.ssk_overview_map
  local w, h = map.style.width, map.style.height
  local scale = math.min((w-10)/layout.content_w, (h-10)/layout.content_h)
  local piece = Geometry.overview_piece({kind="bar", x=from, y=leg.y, w=18, h=2}, scale,
    (w-layout.content_w*scale)/2, (h-layout.content_h*scale)/2, player.display_scale)
  assert(has_piece(map.ssk_overview_paths, Sprites.bar(Palette.muted(color)), piece.x, piece.y, piece.w, piece.h),
    "The overview must draw the same jog")
  route.source_legs = previous
end
local cell = {chart_zoom=1}
local source = {chart_zoom=true}
local function cell_capture(zoom)
  cell.chart_zoom, cell.chart_fit = zoom, false
  SK.fill(player,c,cell,800,500,true,false,source)
  local markers=all(c,"ssk_return_direction","left")
  local coords={}
  for _,m in ipairs(markers) do
    local s=m.parent.style
    coords[#coords+1]={s.left_margin,s.top_margin,s.width,s.height}
  end
  return coords
end
local cell_one, cell_half = cell_capture(1), cell_capture(.5)
assert(#cell_one > 0 and #cell_one == #cell_half, "cell returns stay visible at both zoom levels")
for i=1,#cell_one do for j=1,4 do
  assert(math.abs(cell_half[i][j]-cell_one[i][j]*.5)<=1,"cell return markers must scale")
end end
local function click(action)
  SK.on_click({player_index=player.index,element={tags={ssk_sk=action}}},cell)
end
cell.render_zoom=2.5; click("zoom_in"); assert(cell.chart_zoom==2.5)
cell.render_zoom=.02; click("zoom_out"); assert(cell.chart_zoom==.02)
click("zoom_fit"); assert(cell.chart_fit and cell.fit_pending)
SK.fill(player,c,cell,800,500,false,false,source)
assert(cell.render_zoom <= 1 and cell.render_zoom > 0 and cell.chart_fit, "fit uses the cell viewport")
local fitted=cell.render_zoom
SK.fill(player,c,cell,800,500,false,true,source)
assert(cell.render_zoom==fitted and cell.chart_fit, "refresh preserves cell zoom")
View.build=original_build
Model.build=original
c.destroy()
-- Model the captured Focus layout: a return leaves the upper recipe and
-- descends across the header of another recipe in the same column.
do
  local function node(key, kind, ci)
    return {key=key,kind=kind,ci=ci,ins={},outs={},wvalue=1,w_stub_in=0,w_stub_out=0}
  end
  local ore = node("item/copper-ore", "item", 1)
  local filter = node("recipe/filter-copper-ore", "recipe", 2)
  local other = node("recipe/filter-iron-ore", "recipe", 2)
  local route = {sources={filter}, targets={{node=ore}}}
  local L = {nodes={[ore.key]=ore,[filter.key]=filter,[other.key]=other},
    cols={{ore},{filter,other}},links={},returns={route},min_t=6}
  View.layout_focus(L, {view="focus",zoom=1,auto_rank={[filter.key]=1,[other.key]=2}}, 900, 600)
  L.return_y = L.content_h
  local original_x = filter.x + View.NODE_W + 10
  local left, right = other.x, other.x + math.min(260, L.label_w[other.ci])
  assert(filter.y + filter.h / 2 < other.top and other.top + 16 < L.return_y)
  assert(original_x >= left and original_x + 2 <= right, "Fixture must reproduce the crossing")
  local function source_x()
    if View.route_returns then View.route_returns(L) end
    local jog = route.source_legs and route.source_legs[1]
    return jog and jog.x or original_x, jog and jog.y
  end
  local x, y = source_x()
  assert(x >= right and x + 2 <= L.content_w, "Focus return leg must clear the lower recipe label")
  assert(y >= filter.y + filter.h and y + 2 <= other.top, "Jog must fit between rows")
  L.content_w = right + 2
  assert(source_x() == original_x, "Return leg must keep its old route when the gutter is too narrow")
end
do
  local upper = {key="upper", ci=1, x=10, y=20, h=10, top=10}
  local lower = {key="lower", ci=1, x=10, y=110, h=10, top=100}
  local next_col = {key="next", ci=2, x=132, y=30, h=10, top=20}
  local first = {sources={upper}, targets={}}
  local second = {sources={upper}, targets={{node=next_col}}}
  local third = {sources={}, targets={{node=next_col}}}
  local unshifted = {sources={lower}, targets={{node=next_col}}}
  local L = {label_above=true, cols={{upper,lower},{next_col}}, label_w={100,100},
    returns={first,{sources={},targets={}},unshifted,second,third}, col_x={10,132}, content_w=380, return_y=160}
  View.route_returns(L)
  local a, b, c = first.source_legs[1].x, second.source_legs[1].x, third.targets[1].route_x
  assert(b - a >= 4 and c - b >= 4 and c <= next_col.x - 4, "Shared gutter must stagger source and target routes")
  assert(second.targets[1].route_x == b, "One route can reuse its slot on both sides of the gutter")
  assert(not unshifted.source_legs[1] and not unshifted.targets[1].route_x)
  assert(a - (next_col.x - unshifted.offset) >= 4, "Shifted legs must avoid an unshifted approach")
  View.route_returns(L)
  assert(first.source_legs[1].x == a and second.source_legs[1].x == b and third.targets[1].route_x == c)
end
do
  local function fixture(indices, next_top, label_width)
    local source = {key="source", ci=1, x=10, y=20, h=10, top=10}
    local below = {key="below", ci=1, x=10, y=next_top+16, h=10, top=next_top}
    local routes, selected = {}, {}
    for i = 1, indices[#indices] do routes[i] = {sources={}, targets={}} end
    for _, i in ipairs(indices) do
      routes[i].sources = {source}
      selected[#selected+1] = routes[i]
    end
    local L = {label_above=true, cols={{source,below}}, label_w={label_width or 100},
      returns=routes, col_x={10}, content_w=220, return_y=180}
    View.route_returns(L)
    return source, selected, L
  end

  local function geometry(source, route, return_y)
    local leg = route.source_legs[1]
    local from = leg and leg.from or (source.x + View.NODE_W + route.offset)
    local top = source.y + source.h / 2
    if not leg or not leg.y then return {{from,top,from,return_y}} end
    return {{from,top,from,leg.y}, {from,leg.y,leg.x,leg.y}, {leg.x,leg.y,leg.x,return_y}}
  end

  local function check_segments(source, routes, return_y)
    for i, route in ipairs(routes) do
      for j = i+1, #routes do
        for _, a in ipairs(geometry(source, route, return_y)) do
          for _, b in ipairs(geometry(source, routes[j], return_y)) do
            local av, bv = a[1] == a[3], b[1] == b[3]
            if av and bv then
              assert(a[1] ~= b[1] or math.max(a[2],b[2]) >= math.min(a[4],b[4]),
                "Same-source legs must not overlap vertically beyond the bar stub")
            elseif not av and not bv then
              assert(a[2] ~= b[2] or math.max(a[1],b[1]) >= math.min(a[3],b[3]),
                "Same-source jogs must not overlap horizontally")
            else
              local v, h = a, b
              if bv then v, h = b, a end
              assert(v[1] < h[1] or v[1] > h[3] or h[2] < v[2] or h[2] > v[4],
                "Same-source legs must not cross above the return tracks")
            end
          end
        end
      end
    end
  end

  local failures = {}
  local function check(name, test)
    local ok, err = pcall(test)
    if not ok then failures[#failures+1] = name .. ": " .. err end
  end
  check("same source, reversed approach order", function()
    local source, routes, L = fixture({5,6}, 100)
    check_segments(source, routes, L.return_y)
    local outer, inner = routes[1].source_legs[1], routes[2].source_legs[1]
    assert(inner.y - outer.y >= 4 and outer.x - inner.x >= 4)
    assert(outer.y >= source.y + source.h + 6)
  end)
  check("one jog fits", function()
    local source, routes, L = fixture({1,2}, 37)
    assert(not routes[1].source_legs[1], "Inner leg must keep its original approach")
    assert(routes[2].source_legs[1].y == 33, "Outer jog must fit with 4 px of clearance")
    check_segments(source, routes, L.return_y)
  end)
  check("wrapped approaches in a tight gap", function()
    local source, routes, L = fixture({1,2,3,4,5,6}, 37)
    check_segments(source, {routes[1],routes[6]}, L.return_y)
    check_segments(source, routes, L.return_y)
    local count = 0
    for _, route in ipairs(routes) do
      local leg = route.source_legs[1]
      if leg and leg.y then count = count + 1 end
    end
    assert(count == 1)
  end)
  check("no jog fits", function()
    local source, routes, L = fixture({1,2}, 36)
    assert(not routes[1].source_legs[1] and not routes[2].source_legs[1])
    check_segments(source, routes, L.return_y)
  end)
  check("minimum horizontal jog length", function()
    local source, routes = fixture({1}, 100, 42)
    local leg = assert(routes[1].source_legs[1])
    assert(leg.x - (source.x + View.NODE_W + routes[1].offset) >= 4)
  end)
  assert(#failures == 0, table.concat(failures, "\n"))
end
print("RETURN ZOOM PASS: Full Sankey return markers scale with chart; detail labels hide below 80%")
