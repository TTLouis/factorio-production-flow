local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
local Budget = require("scripts.chart_budget")
-- M4 view model + layout: turns the measured Model into a drawable Sankey.
--
-- Display graph (D1):
--   * single-output recipes are elided: each ingredient links straight to the product
--   * multi-output recipes (oil processing, uranium, scrap…) stay as small recipe nodes
--   * ribbons carry the SOURCE item's units (x/s of the item leaving the node)
--   * reversing recipes and cycle back-edges use thin returns outside the ribbon layout
-- Filters: preset roots (+ancestors) → hidden → collapsed groups → tier range (D19, D20)
-- Stubs:   right = consumption not shown (other uses), left = production not from shown
--          recipes (mining, handcraft, recycling…) — so every node keeps its full flow.
-- Layout:  x = column (longest path, system-owned); y = group-clustered, barycenter-ordered,
--          player order keys override (D10–D12); linear fit scale × zoom (D14).

local Model = require("scripts.model")
local Sampler = require("scripts.sampler")
local Gr = require("scripts.groups")
local Graph = require("scripts.graph")
local Default = require("shared.groups_default")
local palette = require("shared.palette")
local Geometry = require("scripts.ribbon_geometry")
local Neighborhood = require("scripts.neighborhood")
local Mining = require("scripts.mining_details")
local Transport = require("scripts.transport_flows")
local RecipeDetails = require("scripts.recipe_details")

local V = {}
V.MAX_INPUT_DEPTH = Neighborhood.MAX_DEPTH

local EPS = 1e-4
V.NODE_W = 32      -- node bar width (= icon size)
V.CELL_W = 96
V.CELL_ICON = 22
V.HEADER_W = 176   -- reserved horizontal band for readable item headers
V.F_LABEL = 18     -- single-line name strip above the icon
V.ICON_GAP = 4     -- short connecting stem between icon and flow bar
V.NODE_HEAD = V.F_LABEL + V.NODE_W + V.ICON_GAP
V.SLOT_MIN = 30    -- minimum vertical slot per node (icon never overlaps a neighbour)
V.PAD_L = 60
V.PAD_R = 150
V.PAD_TOP = 34     -- room for the tier headers
V.PAD_BOTTOM = 16
V.GAP_IN = 16      -- gap between nodes in the same sub-lane column
V.LANE_GAP = 26    -- gap between packed lanes
V.SUB_GAP = 10     -- gap between sub-lanes inside a lane
V.FLOW_SHARE = 0.45 -- flows get at least this share of the total height (canvas scrolls if needed)
V.LANE_HEAD = 24   -- lane title height
V.SUB_HEAD = 16    -- sub-lane title height
V.LANE_PAD = 6
V.LANE_LEFT = 48   -- lane rect starts this far left of its first column
V.LANE_RIGHT = 118 -- ... and ends this far right of its last column's node bar
V.STUB = 14

local function kind(key) return string.match(key, "^(%a+)/") end

local function sorted_keys(t)
  local ks = {}
  for k in pairs(t) do ks[#ks + 1] = k end
  table.sort(ks)
  return ks
end

---------------------------------------------------------------------------
-- presets (D19)
---------------------------------------------------------------------------
function V.presets()
  local _, packs = Graph.lab_inputs()
  local out = {
    { id = "all", name = Loc("balance-everything") },
    { id = "science", name = Loc("preset-sciences") },
  }
  for _, n in ipairs(packs) do
    out[#out + 1] = { id = "pack:" .. n, name = Loc.join("  [item=" .. n .. "] ", prototypes.item[n] and prototypes.item[n].localised_name or n) }
  end
  out[#out + 1] = { id = "super:oil", name = Loc("preset-oil") }
  out[#out + 1] = { id = "roots:item/processing-unit", name = Loc("groups-default-electronics") }
  out[#out + 1] = { id = "roots:item/copper-plate", name = Loc("preset-copper") }
  out[#out + 1] = { id = "roots:item/rocket-part", name = Loc("groups-default-rocket") }
  out[#out + 1] = { id = "super:nuclear", name = Loc("groups-default-nuclear") }
  return out
end

local function preset_roots(pi, preset, nodes)
  if preset == "all" or not preset then return nil end
  local roots = {}
  if preset == "science" then
    roots = Graph.lab_inputs()
  elseif string.sub(preset, 1, 5) == "pack:" then
    roots["item/" .. string.sub(preset, 6)] = true
  elseif string.sub(preset, 1, 6) == "roots:" then
    roots[string.sub(preset, 7)] = true
  elseif string.sub(preset, 1, 6) == "super:" then
    local sup = string.sub(preset, 7)
    for k in pairs(nodes) do
      if Gr.info(pi, Gr.of(pi, k)).super == sup then roots[k] = true end
    end
  end
  return roots
end

---------------------------------------------------------------------------
-- display graph
---------------------------------------------------------------------------
local function add_link(links, from, to, rate)
  local id = from .. ">" .. to
  local link = links[id]
  if not link then
    link = { from = from, to = to, rate = 0, details = {} }
    links[id] = link
  end
  link.rate = link.rate + rate
  return link
end

local function remap_link(links, link, from, to)
  if from == to then return end
  local merged = add_link(links, from, to, link.rate)
  for _, detail in ipairs(link.details) do merged.details[#merged.details + 1] = detail end
  merged.note = merged.note or link.note
  merged.transport = link.transport
end

local function add_transport(nodes, links, crossings)
  for _, key in ipairs(sorted_keys(crossings.materials or {})) do
    local evidence = crossings.materials[key]
    local exports = evidence.exports
    local rate = exports and exports.activity and exports.sent_rate
    if rate and rate > EPS then
      nodes[key] = nodes[key] or { key=key, kind=kind(key), prod=0, cons=0, shown_in=0, loops={} }
      local history = exports.history or {}
      local transport = { direction="exports", material=key, evidence=exports, rate=rate,
        history={provider=history.provider or evidence.provider or crossings.provider,
          surface_index=history.surface_index or crossings.surface_index, material=history.material or key:sub(6),
          direction="exports", method=history.method} }
      local id = "transport/exports/" .. key
      nodes[id] = { key=id, kind="transport", prod=0, cons=0, shown_in=0, loops={}, transport=transport }
      add_link(links, key, id, rate).transport = transport
    end
    local material = nodes[key]
    if material then
      material.transport_material = true
      if evidence.imports and evidence.imports.activity then
        material.external_imports = { { material=key, evidence=evidence.imports } }
      end
    end
  end
end

local function collect_imports(target, source)
  if not source.external_imports then return end
  target.external_imports = target.external_imports or {}
  for _, entry in ipairs(source.external_imports) do target.external_imports[#target.external_imports + 1] = entry end
end

local function build_graph(pi, m, us)
  local nodes, links, reversing = {}, {}, {}
  local function node(k)
    local n = nodes[k]
    if not n then
      local r = m.residuals[k]
      n = { key = k, kind = kind(k), prod = r and r.prod or 0, cons = r and r.cons or 0,
            shown_in = 0, loops = {}, members = nil }
      nodes[k] = n
    end
    return n
  end
  local function link(a, b, rate, recipe)
    if rate <= EPS or a == b then return end
    local l = add_link(links, a, b, rate)
    l.details[#l.details + 1] = { from = a, to = b, rate = rate, recipe = recipe }
  end

  local by_recipe = {}
  for _, e in ipairs(m.edges) do
    local r, side
    if kind(e.from) == "recipe" then r, side = e.from, "outs" else r, side = e.to, "ins" end
    local x = by_recipe[r]
    if not x then x = { ins = {}, outs = {}, reversing = e.reversing }; by_recipe[r] = x end
    table.insert(x[side], e)
  end

  -- catalysts: an item that a recipe both consumes and produces (Kovarex U-235, coal
  -- liquefaction heavy oil, bacteria…) is netted, so only the real gain/loss is drawn
  for _, r in ipairs(sorted_keys(by_recipe)) do
    local x = by_recipe[r]
    if not x.reversing then
      local inr, outr = {}, {}
      for _, e in ipairs(x.ins) do inr[e.from] = (inr[e.from] or 0) + e.rate end
      for _, e in ipairs(x.outs) do outr[e.to] = (outr[e.to] or 0) + e.rate end
      local ignored_in, ignored_out = {}, {}
      local name = string.sub(r, 8)
      local recipe = Graph.get().recipes[name]
      local rate = m.rates and m.rates.recipes[name]
      if recipe and rate then
        local normal = rate.normal_cps or 0
        local bonus = math.max(0, (rate.cps or normal) - normal)
        for _, ingredient in ipairs(recipe.ingredients) do
          ignored_in[ingredient.key] = (ignored_in[ingredient.key] or 0) + (ingredient.ignored_by_stats or 0) * normal
        end
        for _, product in ipairs(recipe.products) do
          ignored_out[product.key] = (ignored_out[product.key] or 0) + (product.ignored_by_stats or 0) * normal
            + (product.ignored_stats_productivity or 0) * bonus
        end
      end
      x.catalyst_ignored_in, x.catalyst_ignored_out = ignored_in, ignored_out
      local ni, no = {}, {}
      for _, e in ipairs(x.ins) do
        local both = outr[e.from]
        if both then
          local net = inr[e.from] - both
          if net > EPS then ni[#ni + 1] = { from = e.from, to = e.to, rate = net, reversing = e.reversing } end
          x.catalyst = x.catalyst or {}
          x.catalyst[e.from] = math.min(inr[e.from], both)
        else
          ni[#ni + 1] = e
        end
      end
      for _, e in ipairs(x.outs) do
        local both = inr[e.to]
        if both then
          local net = outr[e.to] - both
          if net > EPS then no[#no + 1] = { from = e.from, to = e.to, rate = net, reversing = e.reversing } end
        else
          no[#no + 1] = e
        end
      end
      x.ins, x.outs = ni, no
    end
  end

  for _, r in ipairs(sorted_keys(by_recipe)) do
    local x = by_recipe[r]
    if x.reversing then
      reversing[#reversing + 1] = { recipe = r, inputs = x.ins, outputs = x.outs }
      for _, i in ipairs(x.ins) do if i.rate > EPS then node(i.from) end end
      for _, o in ipairs(x.outs) do
        if o.rate > EPS then table.insert(node(o.to).loops, { what = r, rate = o.rate }) end
      end
    end
    if x.catalyst and not x.reversing then
      for k, amt in pairs(x.catalyst) do
        local nn = node(k)
        nn.catalyst = (nn.catalyst or 0) + amt
        -- Statistics may already exclude some circulating material. Remove
        -- only the catalyst that is still present in each measured side.
        nn.catalyst_in = (nn.catalyst_in or 0) + math.max(0, amt - (x.catalyst_ignored_out[k] or 0))
        nn.catalyst_out = (nn.catalyst_out or 0) + math.max(0, amt - (x.catalyst_ignored_in[k] or 0))
      end
    end
    if x.reversing then
      -- handled above
    elseif #x.outs == 1 then
      local o = x.outs[1]
      local pn = node(o.to)
      pn.shown_in = pn.shown_in + o.rate
      -- remember which drawn links carry this production, so the "other sources" stub can
      -- grow again when those links are filtered out (focus, presets, hidden items)
      local via = {}
      for _, i in ipairs(x.ins) do node(i.from); link(i.from, o.to, i.rate, r); via[#via + 1] = i.from end
      pn.contrib = pn.contrib or {}
      table.insert(pn.contrib, { rate = o.rate, via = via, recipe = r })
    elseif #x.outs > 1 then
      local rn = node(r)
      for _, i in ipairs(x.ins) do node(i.from); link(i.from, r, i.rate, r) end
      for _, o in ipairs(x.outs) do
        local pn = node(o.to)
        pn.shown_in = pn.shown_in + o.rate
        link(r, o.to, o.rate, r)
        pn.contrib = pn.contrib or {}
        table.insert(pn.contrib, { rate = o.rate, via = { r } })
      end
      rn.shown_in = math.huge -- recipe nodes have no stubs
    end
  end
  return nodes, links, reversing, by_recipe
end

-- Attach evidence before display filters. The model's other_src subtracts
-- gross recipe products. Reconcile catalysts as the stubs do, and include all
-- reversing outputs regardless of whether their returns can be routed.
local function measure_mining(nodes, model, reversing, surface, force, crossings, period, pin_enabled)
  local shares = {}
  local returned = {}
  for _, recipe in ipairs(reversing) do
    for _, output in ipairs(recipe.outputs) do
      returned[output.to] = (returned[output.to] or 0) + output.rate
    end
  end
  local rates = model.rates and model.rates.nodes or model.residuals
  for _, key in ipairs(sorted_keys(rates)) do
    local totals, node = rates[key], nodes[key]
    local recipe_output = (node and node.shown_in or 0) + (node and node.catalyst_in or 0)
      + (returned[key] or 0)
    local crossing = (crossings.materials or {})[key]
    local imports = crossing and crossing.imports
    -- Known out-of-statistics receipts are excluded from the residual already.
    -- For other providers/versions, reserve observed quantities using the
    -- production sample denominator. Receipts unavailable to transport history
    -- and other unattributed production cannot be distinguished in these stats.
    local received = 0
    if imports and not crossings.receipt_stats_excluded then
      received = imports.received and model.seconds > 0 and imports.received / model.seconds
        or imports.received_rate or 0
    end
    local rate = (totals.prod or 0) - recipe_output - received
    if rate > EPS then
      local sources = Mining.active_sources(surface, key, force)
      if sources then
        node = node or { key = key, kind = kind(key), prod = totals.prod, cons = totals.cons or 0,
          shown_in = 0, loops = {} }
        node.mining_source = { rate = rate, resources = sources }
        nodes[key] = node
        shares[key] = rate / totals.prod
      end
    end
  end
  if pin_enabled then
    local pinned = Mining.pins(surface, force, period or Sampler.DEFAULT_PERIOD, shares)
    for key in pairs(pinned) do
      nodes[key].mined_pin = true
      nodes[key].mining_share = shares[key]
    end
  end
end

-- A condensed ribbon is measured in ingredient units. Keep an explicit
-- recipe node when a potential mining return needs a distinct product rate.
local function expand_mining_recipes(nodes, links, recipes, kmap)
  for _, key in ipairs(sorted_keys(nodes)) do
    local n = nodes[key]
    if n.mined_pin then
      for _, contribution in ipairs(n.contrib or {}) do
        local recipe = contribution.recipe
        local r = recipes[recipe]
        if r and #r.ins > 0 and (#r.ins > 1 or r.ins[1].rate ~= contribution.rate) then
          local expanded
          for _, input in ipairs(r.ins) do
            local from = kmap[input.from] or input.from
            local id = from .. ">" .. key
            local old = links[id]
            if old then
              local remaining, removed = {}, 0
              for _, detail in ipairs(old.details) do
                if detail.recipe == recipe then
                  local incoming = add_link(links, from, recipe, detail.rate)
                  incoming.details[#incoming.details + 1] = detail
                  removed = removed + detail.rate
                else
                  remaining[#remaining + 1] = detail
                end
              end
              old.details, old.rate = remaining, old.rate - removed
              if #remaining == 0 then links[id] = nil end
              if removed > 0 then expanded = true end
            end
          end
          if expanded then
            nodes[recipe] = { key=recipe, kind="recipe", prod=0, cons=0, shown_in=math.huge, loops={} }
            add_link(links, recipe, key, contribution.rate).details[1] =
              {from=recipe, to=key, rate=contribution.rate, recipe=recipe}
            contribution.via = {recipe}
          end
        end
      end
    end
  end
end

local function collect_mining(target, source)
  local mining = source.mining_source
  if mining then
    local combined = target.mining_source or { rate = 0, resources = {} }
    combined.rate = combined.rate + mining.rate
    for name, row in pairs(mining.resources) do combined.resources[name] = row end
    target.mining_source = combined
  end
  if source.mined_pin then
    target.mined_members = target.mined_members or {}
    target.mined_members[source.key] = source.mining_share
  end
  target.catalyst_in = (target.catalyst_in or 0) + (source.catalyst_in or 0)
  if source.contrib then
    target.contrib = target.contrib or {}
    for _, entry in ipairs(source.contrib) do target.contrib[#target.contrib + 1] = entry end
  end
end

local function recipe_rows(nodes, links, returns, recipes)
  local materials, shown = {}, {}
  for _, n in pairs(nodes) do
    if n.kind == "item" or n.kind == "fluid" then
      local key = (n.key:gsub("#.*$", ""))
      materials[key] = materials[key] or {made={}, used={}, masked_made={}, masked_used={}}
      n.recipe_rows = materials[key]
    end
  end
  local function mark(key, direction, recipe)
    if not materials[key] then return end
    shown[key] = shown[key] or {made={}, used={}}
    shown[key][direction][recipe] = true
  end
  local function mark_details(l)
    for _, item in ipairs(l.details or {}) do
      mark(item.from, "used", item.recipe)
      mark(item.to, "made", item.recipe)
    end
  end
  for _, l in ipairs(links) do mark_details(l) end
  for _, route in ipairs(returns) do mark_details(route) end
  local function add(recipe, edges, endpoint, direction)
    local totals = {}
    for _, edge in ipairs(edges) do
      local key = edge[endpoint]
      if materials[key] then totals[key] = (totals[key] or 0) + edge.rate end
    end
    for key, rate in pairs(totals) do
      if rate > EPS then
        local visible = shown[key] and shown[key][direction][recipe]
        local rows = materials[key][visible and direction or "masked_" .. direction]
        rows[#rows + 1] = {recipe=recipe, rate=rate}
      end
    end
  end
  for recipe, sides in pairs(recipes) do
    add(recipe, sides.ins, "from", "used")
    add(recipe, sides.outs, "to", "made")
  end
  local function order(a, b)
    if a.rate ~= b.rate then return a.rate > b.rate end
    return a.recipe < b.recipe
  end
  for _, sides in pairs(materials) do
    for _, rows in pairs(sides) do table.sort(rows, order) end
  end
end

local function drop_nodes(nodes, links, keep_fn)
  for k in pairs(nodes) do if not keep_fn(k) then nodes[k] = nil end end
  for id, l in pairs(links) do
    if not (nodes[l.from] and nodes[l.to]) then links[id] = nil end
  end
end

local function apply_preset(pi, nodes, links, preset)
  local roots = preset_roots(pi, preset, nodes)
  if not roots then return end
  local rev = {}
  for _, l in pairs(links) do
    rev[l.to] = rev[l.to] or {}
    table.insert(rev[l.to], l.from)
  end
  local keep, stack = {}, {}
  for k in pairs(roots) do if nodes[k] then keep[k] = true; stack[#stack + 1] = k end end
  while #stack > 0 do
    local k = table.remove(stack)
    for _, p in ipairs(rev[k] or {}) do
      if not keep[p] then keep[p] = true; stack[#stack + 1] = p end
    end
  end
  for _, l in pairs(links) do if l.transport and keep[l.from] then keep[l.to] = true end end
  drop_nodes(nodes, links, function(k) return keep[k] end)
end

local function apply_collapse(pi, nodes, links, collapsed)
  if not next(collapsed) then return nodes, links, {} end
  local map = {}
  for k in pairs(nodes) do
    local g = Gr.of(pi, k)
    if collapsed[g] and nodes[k].kind ~= "recipe" and not nodes[k].transport then
      map[k] = "group/" .. g .. (nodes[k].kind == "fluid" and "#fluid" or "")
    end
  end
  if not next(map) then return nodes, links, {} end
  local nn, nl = {}, {}
  for _, k in ipairs(sorted_keys(nodes)) do
    local n = nodes[k]
    local t = map[k]
    if t then
      local g = nn[t]
      if not g then
        g = { key = t, kind = "group", flow_kind = n.kind, group_id = Gr.of(pi, k),
          prod = 0, cons = 0, shown_in = math.huge, loops = {}, members = {} }
        nn[t] = g
      end
      g.prod = g.prod + n.prod
      g.cons = g.cons + n.cons
      collect_imports(g, n)
      collect_mining(g, n)
      table.insert(g.members, k)
      for _, lp in ipairs(n.loops) do table.insert(g.loops, lp) end
    else
      nn[k] = n
    end
  end
  for _, id in ipairs(sorted_keys(links)) do
    local l = links[id]
    local a, b = map[l.from] or l.from, map[l.to] or l.to
    remap_link(nl, l, a, b)
  end
  return nn, nl, map
end

-- Expand N material steps in each direction from the active trail. Recipes cost no steps.
-- Everything else is dropped; its share of the flow shows up as grey stubs.
local function apply_focus(nodes, links, us)
  local focus, steps = us.focus, us.focus_steps or 2
  if not (focus and nodes[focus]) then
    -- An unrecorded selection is an empty Focus view, not an unfiltered chart.
    drop_nodes(nodes, links, function() return false end)
    return true
  end
  local fwd, rev = {}, {}
  for _, l in pairs(links) do
    fwd[l.from] = fwd[l.from] or {}; table.insert(fwd[l.from], l.to)
    rev[l.to] = rev[l.to] or {};     table.insert(rev[l.to], l.from)
  end
  local roots = { [focus] = true }
  for _, key in ipairs(us.focus_hist or {}) do
    if nodes[key] then roots[key] = true end
  end
  for key in pairs(us.earlier_focus_materials or {}) do
    if nodes[key] then roots[key] = true end
  end
  local keep = {}
  for _, adj in ipairs({ fwd, rev }) do
    local dist, queue, head = {}, {}, 1
    for key in pairs(roots) do
      dist[key], keep[key] = 0, true
      queue[#queue + 1] = key
    end
    while queue[head] do
      local k = queue[head]; head = head + 1
      for _, nb in ipairs(adj[k] or {}) do
        local d = dist[k] + ((kind(nb) == "recipe") and 0 or 1)
        if d <= steps and (dist[nb] == nil or d < dist[nb]) then
          dist[nb] = d; keep[nb] = true; queue[#queue + 1] = nb
        end
      end
    end
  end
  -- a recipe node at the edge keeps only if it still connects two kept items
  drop_nodes(nodes, links, function(k) return keep[k] end)
  return true
end

-- Overview: each lane has separate item/fluid nodes; raw resources and recipes stay individual.
local function apply_overview(pi, nodes, links, opened)
  -- Expanding a group also exposes the specific materials feeding it, without
  -- expanding every unrelated member of the neighbouring groups.
  local roots, exposed, recipes = {}, {}, {}
  for k in pairs(nodes) do
    if (opened or {})[Gr.info(pi, Gr.of(pi, k)).super] then roots[k], exposed[k] = true, true end
  end
  for _, l in pairs(links) do
    if roots[l.to] then
      exposed[l.from] = true
      if nodes[l.from].kind == "recipe" then recipes[l.from] = true end
    end
  end
  for _, l in pairs(links) do if recipes[l.to] then exposed[l.from] = true end end
  local map = {}
  for k, n in pairs(nodes) do
    local g = Gr.of(pi, k)
    local info = Gr.info(pi, g)
    if n.kind ~= "recipe" and not n.transport and info.super ~= "raw" and not exposed[k] then
      map[k] = "group/@" .. info.super .. (n.kind == "fluid" and "#fluid" or "")
    end
  end
  local nn, nl = {}, {}
  for _, k in ipairs(sorted_keys(nodes)) do
    local n, t = nodes[k], map[k]
    if t then
      local g = nn[t]
      if not g then
        g = { key = t, kind = "group", flow_kind = n.kind,
          super_id = Gr.info(pi, Gr.of(pi, k)).super,
          prod = 0, cons = 0, shown_in = math.huge, loops = {}, members = {} }
        nn[t] = g
      end
      if n.kind ~= "recipe" then
        g.prod = g.prod + n.prod
        g.cons = g.cons + n.cons
        collect_imports(g, n)
        collect_mining(g, n)
      end
      table.insert(g.members, k)
    else
      nn[k] = n
    end
  end
  for _, id in ipairs(sorted_keys(links)) do
    local l = links[id]
    local a, b = map[l.from] or l.from, map[l.to] or l.to
    remap_link(nl, l, a, b)
  end
  return nn, nl, map
end

-- Top-N: keep only the N heaviest ribbons (fluids weighted by the fluid scale)
local function apply_top_n(nodes, links, n, ff)
  local list = {}
  for id, l in pairs(links) do
    local f = (kind(l.from) == "fluid" or (kind(l.from) == "recipe" and kind(l.to) == "fluid")) and ff or 1
    list[#list + 1] = { id = id, w = l.rate * f }
  end
  table.sort(list, function(a, b) if a.w ~= b.w then return a.w > b.w end return a.id < b.id end)
  for i = n + 1, #list do links[list[i].id] = nil end
  local touched = {}
  for _, l in pairs(links) do touched[l.from] = true; touched[l.to] = true end
  drop_nodes(nodes, links, function(k) return touched[k] end)
end

-- era of a display node (tech mode)
local function node_era(g, n)
  if n.kind == "recipe" then
    local r = g.recipes[string.sub(n.key, 8)]
    return r and r.era or 0
  elseif n.kind == "group" then
    local e = math.huge
    for _, mk in ipairs(n.members) do
      local nd = g.nodes[mk]
      if nd and nd.era < e then e = nd.era end
    end
    return (e == math.huge) and 0 or e
  end
  local nd = g.nodes[n.transport and n.transport.material or n.key]
  return nd and nd.era or 0
end

-- Tiers (D25). Sets n.tier (number) for every node. Cycle returns stay outside
-- the tier graph. Returns the sorted list of distinct tier values.
--   depth: longest path from raw over the SCC condensation (integers)
--   tech : era (tech tree) + fractional production depth inside the era:
--          E(n) = max(era(n), E(p) for inputs p whose own era ≤ era(n))
--          (a producer from a LATER era, e.g. Vulcanus molten iron → iron plate, is a
--           late alternative and is shown as a loop badge, not a backwards ribbon)
--          d(n) = longest chain of same-E inputs;  tier = E + d / (D_E + 1)
local function record_feedback(nodes, link)
  local from, to, rate = link.from, link.to, link.rate
  table.insert(nodes[to].loops, { what=from, rate=rate, back=true })
  table.insert(nodes[from].loops, { what=to, rate=rate, back=true, out=true, details=link.details })
  nodes[from].loop_out = (nodes[from].loop_out or 0) + rate
end

local function tier_adjacency(links, ids)
  local adj = {}
  for _, id in ipairs(ids) do
    local l = links[id]
    if l then
      adj[l.from] = adj[l.from] or {}
      table.insert(adj[l.from], l.to)
    end
  end
  return adj
end

local function reaches(adj, start, target)
  local pending, seen = {start}, {[start]=true}
  while #pending > 0 do
    local key = table.remove(pending)
    if key == target then return true end
    for _, to in ipairs(adj[key] or {}) do
      if not seen[to] then seen[to] = true; pending[#pending + 1] = to end
    end
  end
  return false
end

local function tiers(nodes, links, mode)
  local verts = sorted_keys(nodes)
  -- Set aside recipe feeds before SCC breaking so the ore's real
  -- downstream chain cannot be chosen as the recycling return.
  local deferred, placements = {}, {}
  -- All passes below only remove links. Keep their original sorted order.
  local ids = sorted_keys(links)
  for _, id in ipairs(ids) do
    local l = links[id]
    if nodes[l.to].mined_pin then
      deferred[#deferred + 1] = {id=id, link=l}
      links[id] = nil
    end
  end
  local adj = tier_adjacency(links, ids)
  local comp, ncomp = Model._tarjan(verts, adj)
  local members = {}
  for _, v in ipairs(verts) do
    local c = comp[v]
    members[c] = members[c] or {}
    table.insert(members[c], v)
  end

  -- Break each cycle with a minimal-weight feedback set (Eades–Lin–Smyth, rate-weighted):
  -- feedback links are drawn separately from the forward ribbons.
  local inner = {}
  for _, id in ipairs(ids) do
    local l = links[id]
    if l and comp[l.from] == comp[l.to] then
      local c = comp[l.from]
      inner[c] = inner[c] or {}
      inner[c][#inner[c] + 1] = id
    end
  end
  for c, ids in pairs(inner) do
    local rem, outw, inw, out_edges, in_edges = {}, {}, {}, {}, {}
    for _, v in ipairs(members[c]) do rem[v] = true; outw[v] = 0; inw[v] = 0; out_edges[v] = {}; in_edges[v] = {} end
    for _, id in ipairs(ids) do
      local l = links[id]
      outw[l.from] = outw[l.from] + l.rate
      inw[l.to] = inw[l.to] + l.rate
      out_edges[l.from][#out_edges[l.from] + 1] = l
      in_edges[l.to][#in_edges[l.to] + 1] = l
    end
    local s1, s2_rev, left = {}, {}, #members[c]
    local function drop(v)
      rem[v] = nil
      left = left - 1
      for _, l in ipairs(out_edges[v]) do
        if rem[l.to] then inw[l.to] = inw[l.to] - l.rate end
      end
      for _, l in ipairs(in_edges[v]) do
        if rem[l.from] then outw[l.from] = outw[l.from] - l.rate end
      end
    end
    while left > 0 do
      local changed = true
      while changed do
        changed = false
        for _, v in ipairs(members[c]) do
          if rem[v] and outw[v] <= 1e-9 then s2_rev[#s2_rev + 1] = v; drop(v); changed = true
          elseif rem[v] and inw[v] <= 1e-9 then s1[#s1 + 1] = v; drop(v); changed = true end
        end
      end
      if left > 0 then
        local best, bd
        for _, v in ipairs(members[c]) do
          if rem[v] then
            local dlt = outw[v] - inw[v]
            if not bd or dlt > bd then best, bd = v, dlt end
          end
        end
        s1[#s1 + 1] = best
        drop(best)
      end
    end
    local pos = {}
    for i, v in ipairs(s1) do pos[v] = i end
    local s2_len = #s2_rev
    for i = 1, s2_len do pos[s2_rev[s2_len + 1 - i]] = #s1 + i end
    for _, id in ipairs(ids) do
      local l = links[id]
      if pos[l.from] >= pos[l.to] then
        record_feedback(nodes, l)
        links[id] = nil
      end
    end
  end

  -- Insert fluid requirements into the DAG in material-key order. They
  -- participate in placement only and never enter the ribbon table.
  adj = tier_adjacency(links, ids)
  for _, key in ipairs(verts) do
    local n = nodes[key]
    local fluid = n.mining_fluid
    if fluid and nodes[fluid] and not reaches(adj, key, fluid) then
      placements[#placements + 1] = {from=fluid, to=key, placement=true}
      adj[fluid] = adj[fluid] or {}
      table.insert(adj[fluid], key)
      nodes[fluid].mining_fluid_anchor = true
      n.placed_after_fluid = true
    end
  end
  comp, ncomp = Model._tarjan(verts, adj)
  members = {}
  for _, v in ipairs(verts) do
    local c = comp[v]
    members[c] = members[c] or {}
    table.insert(members[c], v)
  end
  -- predecessors per component (topological order = ncomp .. 1)
  local preds = {}
  local function add_pred(l)
    local d = comp[l.to]
    preds[d] = preds[d] or {}
    table.insert(preds[d], l)
  end
  for _, id in ipairs(ids) do if links[id] then add_pred(links[id]) end end
  for _, l in ipairs(placements) do add_pred(l) end

  local ctier = {}
  if mode ~= "tech" then
    local g = Graph.get()
    for c = ncomp, 1, -1 do
      -- nothing flowing in right now (idle item, or fed from stock): use its static
      -- recipe depth instead of drawing it as a raw resource
      local t = 0
      if not preds[c] then
        for _, v in ipairs(members[c]) do
          local nd = g.nodes[nodes[v].base or v]
          if not nodes[v].mined_pin and nd and nd.depth and nd.depth > t then t = nd.depth end
        end
      end
      for _, l in ipairs(preds[c] or {}) do
        local p = ctier[comp[l.from]] + 1
        if p > t then t = p end
      end
      ctier[c] = t
    end
    for k, n in pairs(nodes) do n.tier = ctier[comp[k]] end
  else
    local g = Graph.get()
    local cera, E = {}, {}
    for c = ncomp, 1, -1 do
      local e = math.huge
      for _, v in ipairs(members[c]) do
        local x = nodes[v].mined_pin and 0 or node_era(g, nodes[v])
        if x < e then e = x end
      end
      cera[c] = (e == math.huge) and 0 or e
      local t = cera[c]
      for _, l in ipairs(preds[c] or {}) do
        local pc = comp[l.from]
        if (l.placement or cera[pc] <= cera[c]) and E[pc] > t then t = E[pc] end
      end
      E[c] = t
    end
    local d, D = {}, {}
    for c = ncomp, 1, -1 do
      local x = 0
      for _, l in ipairs(preds[c] or {}) do
        local pc = comp[l.from]
        if E[pc] == E[c] and d[pc] + 1 > x then x = d[pc] + 1 end
      end
      d[c] = x
      if not D[E[c]] or x > D[E[c]] then D[E[c]] = x end
    end
    for k, n in pairs(nodes) do
      local c = comp[k]
      n.era = E[c]
      n.tier = E[c] + d[c] / (D[E[c]] + 1)
    end
    -- anything that still points backwards is a late alternative producer
    for id, l in pairs(links) do
      if nodes[l.from].tier >= nodes[l.to].tier then
        table.insert(nodes[l.to].loops, { what = l.from, rate = l.rate, late = true })
        local src = nodes[l.from]
        src.late_outs = src.late_outs or {}
        table.insert(src.late_outs, { key = l.to, rate = l.rate })
        links[id] = nil
      end
    end
  end

  for _, pending in ipairs(deferred) do
    local l = pending.link
    if nodes[l.from].tier < nodes[l.to].tier then
      links[pending.id] = l
    else
      record_feedback(nodes, l)
      local from = nodes[l.from]
      from.mining_feedback_out = (from.mining_feedback_out or 0) + l.rate
    end
  end

  local last = -1
  for _, n in pairs(nodes) do
    if not n.cell_output then last = math.max(last, n.tier) end
  end
  local set, list, rounded = {}, {}, {}
  local collision
  for _, n in pairs(nodes) do
    local key = math.floor(n.tier * 1000 + 0.5) / 1000
    if rounded[key] and rounded[key] ~= n.tier then collision = true end
    rounded[key] = n.tier
  end
  for _, n in pairs(nodes) do
    if n.cell_output then n.tier = last + 1 end
    local key = math.floor(n.tier * 1000 + 0.5) / 1000
    if collision then key = n.tier end
    n.tier = key
    if not set[key] then set[key] = true; list[#list + 1] = key end
  end
  table.sort(list)
  return list
end

function V.tier_label(t)
  if t == math.floor(t) then return Loc("tier", string.format("%d", t)) end
  local s = string.format("%.2f", t)
  s = string.gsub(s, "0+$", "")
  return Loc("tier", s)
end

local function visible_returns(nodes, kmap, reversing, fuel_returns, cell_returns, inspect_only)
  local routes, copies, catalysts = {}, {}, {}
  local keys = sorted_keys(nodes)
  for _, key in ipairs(keys) do
    local n = nodes[key]
    local base = n.base or n.group_key
    if base and not copies[base] then copies[base] = n end
  end
  local function resolve(key)
    key = kmap[key] or key
    return nodes[key] or copies[key]
  end
  for _, fuel in ipairs(fuel_returns or {}) do
    local material, targets, rate = resolve(fuel.key), {}, 0
    for _, user in ipairs(fuel.consumers) do
      local destination = resolve(user.key)
      if destination then
        targets[#targets + 1] = { node = destination, rate = user.rate }
        rate = rate + user.rate
      end
    end
    if material and #targets > 0 then
      routes[#routes + 1] = { sources = { material }, targets = targets, fuel = true, rate = rate }
    end
  end
  for _, ret in ipairs(cell_returns or {}) do
    local material, targets, rate = resolve(ret.key), {}, 0
    for _, user in ipairs(ret.consumers) do
      local destination = resolve(user.key)
      if destination then
        targets[#targets + 1] = { node = destination, rate = user.rate }
        rate = rate + user.rate
      end
    end
    if material and #targets > 0 then
      routes[#routes + 1] = { sources = { material }, targets = targets, rate = rate }
    end
  end
  for _, key in ipairs(keys) do
    local n = nodes[key]
    for _, lp in ipairs(n.loops) do
      local target = lp.back and lp.out and resolve(lp.what)
      if target then
        routes[#routes + 1] = { sources = { n }, targets = { { node = target, rate = lp.rate } }, rate = lp.rate, details = lp.details }
        if not inspect_only then
          lp.routed = true
          for _, incoming in ipairs(target.loops) do
            if incoming.back and not incoming.out and incoming.what == (n.base or n.key) then incoming.routed = true end
          end
        end
      end
    end
    local base = n.base or n.group_key or key
    if (n.catalyst or 0) > EPS and not catalysts[base] then
      catalysts[base] = true
      routes[#routes + 1] = {
        sources = { n }, targets = { { node = n, rate = n.catalyst } }, rate = n.catalyst, catalyst = true,
      }
    end
  end
  for _, reverse in ipairs(reversing or {}) do
    local sources, targets, input_rates, outputs = {}, {}, {}, {}
    for _, link in ipairs(reverse.inputs) do
      local n = resolve(link.from)
      if n and link.rate > EPS then
        if not input_rates[n] then sources[#sources + 1] = n end
        input_rates[n] = (input_rates[n] or 0) + link.rate
      end
    end
    if #sources > 0 then
      for _, link in ipairs(reverse.outputs) do
        local n = resolve(link.to)
        if n and link.rate > EPS then
          local target = outputs[n]
          if not target then
            target = { node = n, rate = 0 }
            outputs[n] = target
            targets[#targets + 1] = target
          end
          target.rate = target.rate + link.rate
          if not inspect_only then
            for _, lp in ipairs(n.loops) do
              if lp.what == reverse.recipe then lp.routed = true end
            end
          end
        end
      end
      if #targets > 0 then
        if not inspect_only then
          for n, rate in pairs(input_rates) do n.return_out = (n.return_out or 0) + rate end
          for _, target in ipairs(targets) do
            local n = target.node
            n.return_in = (n.return_in or 0) + target.rate
          end
        end
        routes[#routes + 1] = { sources = sources, targets = targets, recipe = reverse.recipe }
      end
    end
  end
  return routes
end

---------------------------------------------------------------------------
-- public: build everything needed to draw
---------------------------------------------------------------------------
function V.node_label_width(L, n)
  return math.min(260, (L.label_w and L.label_w[n.ci]) or 260)
end

function V.route_returns(L)
  if not L.label_above then return end
  local next_header, headers = {}, {}
  for ci, col in ipairs(L.cols) do
    local ordered = {}
    for _, n in ipairs(col) do ordered[#ordered + 1] = n end
    table.sort(ordered, function(a, b)
      if a.top ~= b.top then return a.top < b.top end
      return a.key < b.key
    end)
    for i = 1, #ordered - 1 do next_header[ordered[i]] = ordered[i + 1].top end
    local last = ordered[#ordered]
    if last then headers[ci] = {left=last.x, right=last.x + V.node_label_width(L, last), bottom=last.y} end
  end

  local gutters = {}
  local function reserve(ci, x)
    if not headers[ci] then return end
    local gutter = gutters[ci]
    if not gutter then
      gutter = {blocked={}, slots={}, next_x=math.ceil(headers[ci].right + 3)}
      gutters[ci] = gutter
    end
    -- Keep four pixels between leg starts, including fractional approach positions.
    for px = math.floor(x - 4) + 1, math.ceil(x + 4) - 1 do gutter.blocked[px] = true end
  end

  local sources = {}
  for i, route in ipairs(L.returns) do
    route.offset = 10 + 4 * ((i - 1) % 5)
    route.source_legs = {}
    for j, n in ipairs(route.sources) do
      local group = sources[n]
      if not group then
        group = {used={}, next_offset=30}
        sources[n] = group
      end
      local offset = route.offset
      if group.used[offset] then
        offset = group.next_offset
        group.next_offset = offset + 4
      end
      group.used[offset] = true
      local from = n.x + V.NODE_W + offset
      group[#group + 1] = {route=route, index=j, from=from}
      if offset ~= route.offset then route.source_legs[j] = {from=from} end
      -- Even a straight fallback occupies its approach for the entire drop.
      reserve(n.ci, from)
    end
    for _, target in ipairs(route.targets) do reserve(target.node.ci - 1, target.node.x - route.offset) end
  end

  local function take_slot(gutter, limit)
    local candidate = gutter.next_x
    while candidate <= limit and gutter.blocked[candidate] do candidate = candidate + 1 end
    gutter.next_x = candidate
    if candidate <= limit then
      gutter.next_x = candidate + 4
      return candidate
    end
  end

  local function route_source(n, group)
    local header, gutter = headers[n.ci], gutters[n.ci]
    local bottom = n.y + n.h
    local last_y = math.min(next_header[n] or L.return_y, L.return_y) - 4
    if not gutter or bottom + 3 > last_y or bottom + 3 >= header.bottom then return end

    table.sort(group, function(a, b) return a.from < b.from end)
    local limit = (L.col_x[n.ci + 1] or L.content_w) - 4
    local last = #group
    -- An approach already clear of the headers stays straight. Stay inside it.
    while last > 0 and group[last].from >= header.right + 3 do
      limit = math.min(limit, group[last].from - 4)
      last = last - 1
    end
    local slots = {}
    for _ = 1, math.min(last, 1 + math.floor((last_y - bottom - 3) / 4)) do
      local x = take_slot(gutter, limit)
      if not x then break end
      slots[#slots + 1] = x
    end
    local first_y = bottom + 6
    if first_y + 4 * (#slots - 1) > last_y then first_y = bottom + 3 end
    -- Shift the outermost approaches. A straight inner leg then stays to the
    -- left of every jog, and each shifted inner leg turns below its neighbors.
    for i, x in ipairs(slots) do
      local leg = group[last - #slots + i]
      leg.route.source_legs[leg.index] = {from=leg.from, x=x, y=first_y + 4 * (#slots - i)}
      gutter.slots[leg.route] = gutter.slots[leg.route] or x
    end
  end

  for _, route in ipairs(L.returns) do
    for _, n in ipairs(route.sources) do
      if sources[n] then
        route_source(n, sources[n])
        sources[n] = nil
      end
    end
    for _, target in ipairs(route.targets) do
      local n = target.node
      local header, gutter = headers[n.ci - 1], gutters[n.ci - 1]
      local y = target.target_y or (n.y + n.h / 2)
      local x = n.x - route.offset
      target.route_x = nil
      if gutter and y < header.bottom and x + 2 > header.left and x < header.right + 3 then
        local slot = gutter.slots[route] or take_slot(gutter, n.x - 4)
        if slot and slot <= n.x - 4 then
          target.route_x, gutter.slots[route] = slot, slot
        end
      end
    end
  end
end

-- Count the same via segments that the layered layout would allocate. Decide
-- before creating them so a long, sparse graph also gets the layout budget.
local function large_layout(L, lanes, limits)
  if #L.links >= limits.links then return true end
  local count = 0
  for _, col in ipairs(L.cols) do count = count + #col end
  if count >= limits.nodes then return true end
  if not lanes then
    local segments = 0
    for _, link in ipairs(L.links) do
      segments = segments + math.max(1, link.b.ci - link.a.ci)
      if segments >= limits.links then return true end
    end
  end
  return false
end

local function finish_layout(L, us, signature, return_room, source)
  if return_room > 0 then
    L.return_y = L.content_h
    if not source then V.route_returns(L) end
    L.content_h = L.content_h + return_room
  end
  local snap = { signature = signature, scale = L.scale, fit = L.fit, content_h = L.content_h,
    neighborhood_height = L.neighborhood_height, tops = {}, col_x = L.col_x, lanes = {}, subs = {} }
  for k, y in pairs(us.auto_rank or {}) do snap.tops[k] = y end
  for i, lane in ipairs(L.lane_list) do
    snap.lanes[lane.id] = i
    for j, sub in ipairs(lane.sub_list) do snap.subs[sub.id] = j end
  end
  us.layout_snapshot = snap
end

function V.step_layout(L, us, request)
  if request.work then
    local done
    if request.lanes then
      done = V.layout(L, us, request.width, request.height, request.work)
    else
      done = V.layout_focus(L, us, request.width, request.height, true, request.work)
    end
    if done then request.work = nil end
    return false
  end
  finish_layout(L, us, request.signature, request.return_room, request.source)
  return true
end

-- Copy only the parts of the prepared graph that layout can mutate.
-- Recipe details and other measured data are shared with the prepared graph.
local function copy_focus_graph(L)
  local copy, nodes, links, cols, returns, edges = {}, {}, {}, {}, {}, {}
  for k, v in pairs(L) do copy[k] = v end
  for key, node in pairs(L.nodes) do
    local n = {}
    for k, v in pairs(node) do n[k] = v end
    n.ins, n.outs = {}, {}
    nodes[key] = n
  end
  for i, link in ipairs(L.links) do
    local l = {}
    for k, v in pairs(link) do l[k] = v end
    l.a, l.b = nodes[link.from], nodes[link.to]
    links[i], edges[link] = l, l
  end
  for key, node in pairs(L.nodes) do
    local n = nodes[key]
    for i, link in ipairs(node.ins) do n.ins[i] = edges[link] end
    for i, link in ipairs(node.outs) do n.outs[i] = edges[link] end
  end
  for ci, col in ipairs(L.cols) do
    cols[ci] = {}
    for i, node in ipairs(col) do cols[ci][i] = nodes[node.key] end
  end
  for i, route in ipairs(L.returns) do
    local r = {sources={}, targets={}}
    for k, v in pairs(route) do if r[k] == nil then r[k] = v end end
    for j, node in ipairs(route.sources) do r.sources[j] = nodes[node.key] end
    for j, target in ipairs(route.targets) do
      local t = {}
      for k, v in pairs(target) do t[k] = v end
      t.node = nodes[target.node.key]
      r.targets[j] = t
    end
    returns[i] = r
  end
  copy.nodes, copy.links, copy.cols, copy.returns = nodes, links, cols, returns
  return copy
end

function V.relayout_focus(prepared, us, W, viewH)
  local L = copy_focus_graph(prepared.graph)
  L.W = W
  local room = 28 * #L.returns
  if L.budget then viewH = math.max(100, viewH - 24) end
  if room > 0 then viewH = math.max(100, viewH - math.min(room, math.floor(viewH / 5))) end
  us.keep_layout = false
  if us.neighborhood then Neighborhood.layout(L, us, W, viewH, V)
  else V.layout_focus(L, us, W, viewH, not prepared.focused) end
  -- The next measured refresh will establish a new data/layout fingerprint.
  L.render_fingerprint = nil
  finish_layout(L, us, nil, room, false)
  return L
end

function V.build(player, us, W, viewH, source, automatic, defer, cache_focus)
  local pi = player.index
  local sidx = us.sidx or player.surface.index -- surfaces are never combined
  local m, nodes, links, reversing, recipes
  local fixed_columns = source and source.electricity
  if source then
    -- Supplied graphs are self-contained, with no material history or transport.
    m = { residuals = {}, seconds = 0 }
    nodes, links = source.nodes, source.links
    if fixed_columns then
      -- Layout adds positions, ports and endpoint references to its working graph.
      nodes, links = {}, {}
      for key, node in pairs(source.nodes) do
        nodes[key] = {}
        for field, value in pairs(node) do nodes[key][field] = value end
      end
      for key, link in pairs(source.links) do
        links[key] = {}
        for field, value in pairs(link) do links[key][field] = value end
      end
    end
  else
    m = Model.build(sidx, us.period, defer ~= nil and defer ~= false)
    nodes, links, reversing, recipes = build_graph(pi, m, us)
    if not us.is_cell_chart then
      local force, surface = ForceScope.view(player), game.surfaces[sidx]
      local crossings = Transport.query(force, surface, game.tick, us.period, { skip_events = true })
      local pin_enabled = not us.neighborhood
      measure_mining(nodes, m, reversing, surface, force, crossings, us.period, pin_enabled)
      add_transport(nodes, links, crossings)
    end
  end
  local ff = player.mod_settings["ssk-fluid-scale"].value
  local min_t = player.mod_settings["ssk-min-ribbon-px"].value
  local focused, neighborhood_limit
  if us.neighborhood and us.focus then
    local limit = Neighborhood.column_limit(us.input_depth, W, viewH, min_t, V)
    local function needs_return_gutters(neighbors, selected)
      local returns = visible_returns(neighbors, {}, reversing, source and source.fuel_returns, source and source.cell_returns, true)
      for _, route in ipairs(returns) do
        -- Return legs reserve gutters against one aligned set of card headers.
        for _, n in ipairs(route.sources) do if n ~= selected then return true end end
        for _, target in ipairs(route.targets) do if target.node ~= selected then return true end end
      end
      return false
    end
    nodes, links, neighborhood_limit = Neighborhood.build(nodes, links, m, us.focus, us.input_depth, limit, needs_return_gutters)
    focused = true
  else focused = (us.view == "focus") and apply_focus(nodes, links, us) end
  if not focused then apply_preset(pi, nodes, links, us.preset) end
  drop_nodes(nodes, links, function(k)
    local n = nodes[k]
    return k == us.focus or not us.hidden[k]
      and not (n.mining_source and n.group_key and us.hidden[n.group_key])
      and not (n.transport and us.hidden[n.transport.material])
  end)
  local kmap
  if us.view == "overview" then
    nodes, links, kmap = apply_overview(pi, nodes, links, us.overview_open)
    local collapsed_map
    nodes, links, collapsed_map = apply_collapse(pi, nodes, links, us.collapsed)
    for key, target in pairs(kmap) do kmap[key] = collapsed_map[target] or target end
    for key, target in pairs(collapsed_map) do kmap[key] = target end
  else
    nodes, links, kmap = apply_collapse(pi, nodes, links, us.collapsed)
  end
  -- Aggregate keys only exist after grouping. Hide both unit variants together,
  -- matching the selection toolbar's group key.
  drop_nodes(nodes, links, function(k)
    return k == us.focus or not us.hidden[k] and not us.hidden[(k:gsub("#fluid$", ""))]
  end)
  if not source and not us.is_cell_chart and not us.neighborhood then
    -- A collapsed node may only turn minor recipe supply of its mined
    -- members into returns. Keep any other member's external feed forward.
    for _, n in pairs(nodes) do
      if n.kind == "group" and n.mined_members and n.mining_source and n.prod > 0 then
        n.mined_pin = n.mining_source.rate / n.prod >= 0.5
      end
    end
    for _, l in pairs(links) do
      local n = nodes[l.to]
      if n.kind == "group" and n.mined_pin then
        for _, detail in ipairs(l.details) do
          if (n.mined_members[detail.to] or 0) <= 0.5 then
            n.mined_pin = nil
            break
          end
        end
      end
    end
    for _, n in pairs(nodes) do
      if n.mined_pin then
        local fluid = Mining.required_fluid(n.mining_source.resources)
        n.mining_fluid = fluid and (kmap[fluid] or fluid)
      end
    end
    expand_mining_recipes(nodes, links, recipes, kmap)
  end
  if us.top_n and us.top_n > 0 then apply_top_n(nodes, links, us.top_n, ff) end
  -- A group's members span tech eras. Production depth keeps the overview's
  -- raw inputs before their groups instead of hiding them as later-era sources.
  local tier_list
  if source and source.columns then
    tier_list = {}
    for i = 1, #source.columns do tier_list[i] = i end
  elseif us.neighborhood then
    tier_list = {}
    -- Keep Materials / Selected / Uses, but don't reserve empty upstream
    -- columns when the requested expansion has already reached a raw input.
    local first_tier = (us.input_depth or 1) - 1
    for _, n in pairs(nodes) do first_tier = math.min(first_tier, n.neighborhood_tier) end
    for i = first_tier, (us.input_depth or 1) + 1 do tier_list[#tier_list + 1] = i end
    for _, n in pairs(nodes) do n.tier = n.neighborhood_tier end
  else tier_list = tiers(nodes, links, (focused or us.view == "overview") and "depth" or (us.tier_mode or "depth")) end

  -- drop isolated idle nodes
  local touched = {}
  for _, l in pairs(links) do touched[l.from] = true; touched[l.to] = true end
  drop_nodes(nodes, links, function(k)
    local n = nodes[k]
    return n.is_cell or n.cell_output or n.placed_after_fluid or n.mining_fluid_anchor
      or n.kind == "recipe" and (n.loop_out or 0) > 0 or us.neighborhood and k == us.focus or touched[k]
      or n.prod > EPS or n.cons > EPS or (n.catalyst or 0) > EPS
  end)

  -- tier range (values; nil = open)
  local present = {}
  for _, n in pairs(nodes) do present[n.tier] = true end
  local all_tiers = {}
  local keep_empty_columns = us.neighborhood or fixed_columns and next(nodes)
  for _, t in ipairs(tier_list) do
    if keep_empty_columns or present[t] then all_tiers[#all_tiers + 1] = t end
  end
  local lo = us.tier_lo or -math.huge
  local hi = us.tier_hi or math.huge
  if hi < lo then hi = lo end
  drop_nodes(nodes, links, function(k) local t = nodes[k].tier; return t >= lo and t <= hi end)
  local returns = visible_returns(nodes, kmap, reversing, source and source.fuel_returns, source and source.cell_returns)
  local full_chart = not source and us.view ~= "focus" and not us.neighborhood
  local budget
  if us.is_cell_chart or full_chart then
    budget, returns = Budget.apply(nodes, links, returns, us, kmap, ff, automatic)
  end

  -- per-node sums, stubs, value
  for _, n in pairs(nodes) do n.ins, n.outs, n.sin, n.sout = {}, {}, 0, 0 end
  local link_list = {}
  for _, id in ipairs(sorted_keys(links)) do
    local l = links[id]
    local a, b = nodes[l.from], nodes[l.to]
    l.a, l.b = a, b
    table.insert(a.outs, l); table.insert(b.ins, l)
    if not l.transport then
      local rate = l.accounted_rate or l.rate
      a.sout = a.sout + rate
      b.sin = b.sin + rate
    end
    link_list[#link_list + 1] = l
  end

  -- drawing weight: fluids are drawn at a fraction of their rate (setting);
  -- "sqrt" height mode draws every ribbon at the square root of its rate
  local sq = ((us.heights or us.height_mode) == "sqrt") and math.sqrt or function(x) return x end
  local function factor_of(n)
    if n.kind == "fluid" and not n.power_flow then return ff end
    if n.kind == "group" and (n.flow_kind == "fluid" or (n.members and kind(n.members[1]) == "fluid")) then return ff end
    return 1
  end
  for _, l in ipairs(link_list) do
    -- units: an item/fluid/group source carries its own units; a recipe node's outputs carry the product's
    local f = (l.a.kind == "recipe") and factor_of(l.b) or factor_of(l.a)
    l.w = sq(l.fluid_rate and (l.rate - l.fluid_rate + l.fluid_rate * ff) or l.rate * f)
    if l.a.is_cell or l.b.is_cell then l.cell_weight = l.rate * f end
  end
  local lab_inputs = Graph.lab_inputs()
  for _, n in pairs(nodes) do
    local f = factor_of(n)
    local cat_in, cat_out = n.catalyst_in or n.catalyst or 0, n.catalyst_out or n.catalyst or 0
    n.stub_out = (n.kind == "item" or n.kind == "fluid")
      and math.max(0, n.cons - n.sout - (n.loop_out or 0) - (n.return_out or 0) - cat_out) or 0
    -- production that reaches this node through a drawn link; the rest is "other sources"
    -- Power graphs record their production directly in the link weights.
    local shown = n.power_flow and n.sin or 0
    local looped = {}
    for _, lp in ipairs(n.loops) do if (lp.back or lp.late) and not lp.out then looped[lp.what] = true end end
    for _, c in ipairs(n.contrib or {}) do
      for _, from in ipairs(c.via) do
        local f = (kmap or {})[from] or from
        -- Grouping removes self-links, but their production is still accounted for.
        if links[f .. ">" .. n.key] or looped[f] or (n.kind == "group" and f == n.key) then
          shown = shown + c.rate
          break
        end
      end
    end
    local available = math.max(0, n.prod - shown - (n.return_in or 0) - cat_in)
    local mining_rate = n.mining_source and math.min(n.mining_source.rate, available) or 0
    n.mining_rate = mining_rate > EPS and mining_rate or nil
    n.stub_in = (n.kind == "item" or n.kind == "fluid" or n.mining_source)
      and math.max(0, available - (n.mining_rate or 0)) or 0
    if n.mining_rate then n.accounted_prod = n.prod - available end
    if n.stub_out < EPS then n.stub_out = 0 end
    local key = n.group_key or n.key
    local measured = lab_inputs[key] and m.residuals[key]
    if measured and measured.other_sink >= EPS then n.lab_use = math.min(n.stub_out, measured.other_sink) end
    if n.stub_in < EPS then n.stub_in = 0 end
    n.w_stub_out, n.w_stub_in = sq(n.stub_out * f), sq(n.stub_in * f)
    local win, wout = n.w_stub_in, n.w_stub_out
    for _, l in ipairs(n.ins) do win = win + l.w end
    for _, l in ipairs(n.outs) do wout = wout + l.w end
    n.wvalue = math.max(win, wout)
    if n.kind == "group" and string.sub(n.key, 7, 7) == "@" then
      -- overview node: a whole lane
      local sup = n.super_id or string.match(string.sub(n.key, 8), "^([^#]+)")
      local mi
      for _, mk in ipairs(n.members) do
        if kind(mk) ~= "recipe" then mi = Gr.info(pi, Gr.of(pi, mk)); break end
      end
      n.group = "@" .. sup
      n.ginfo = { id = n.group, name = mi and mi.super_name or sup, super = sup,
                  super_name = mi and mi.super_name or sup, color = mi and mi.color or 17,
                  order = 0, super_order = mi and mi.super_order or 99 }
    elseif n.kind == "group" then
      n.group = n.group_id or string.match(string.sub(n.key, 7), "^([^#]+)")
    elseif n.kind == "recipe" then
      -- a multi-output recipe lives in the lane of its biggest product
      local best, bw = nil, -1
      for _, l in ipairs(n.outs) do if l.rate > bw then best, bw = l.to, l.rate end end
      n.group = best and Gr.of(pi, best) or "recipes"
    elseif n.transport then
      n.group = Gr.of(pi, n.transport.material)
    else
      n.group = Gr.of(pi, n.group_key or n.key)
    end
    n.ginfo = n.ginfo and n.ginfo.id == n.group and n.ginfo or Gr.info(pi, n.group)
    n.lane = n.ginfo.super
  end

  -- columns = distinct tiers still shown
  local idx, col_tiers = {}, {}
  local occupied
  if budget and budget.oversized and not budget.bypass then
    occupied = {}
    for _, n in pairs(nodes) do occupied[n.tier] = true end
  end
  for _, t in ipairs(all_tiers) do
    if t >= lo and t <= hi and (not occupied or occupied[t]) then col_tiers[#col_tiers + 1] = t; idx[t] = #col_tiers end
  end
  for _, n in pairs(nodes) do n.ci = idx[n.tier] end

  -- recipe nodes live with their product; if every product is raw (asteroid crushing → ore)
  -- or hidden as a later-tech producer, they follow the products' then the inputs' lane
  for _, k in ipairs(sorted_keys(nodes)) do
    local n = nodes[k]
    if n.kind == "recipe" then
      local function pick(cands)
        local best, bw = nil, -1
        for _, c in ipairs(cands) do
          if c.node and c.node.lane and c.node.lane ~= "raw" and c.rate > bw then best, bw = c.node, c.rate end
        end
        return best
      end
      local outs, late, ins = {}, {}, {}
      for _, l in ipairs(n.outs) do outs[#outs + 1] = { node = l.b, rate = l.rate } end
      for _, x in ipairs(n.late_outs or {}) do late[#late + 1] = { node = nodes[x.key], rate = x.rate } end
      for _, l in ipairs(n.ins) do ins[#ins + 1] = { node = l.a, rate = l.rate } end
      local best = pick(outs) or pick(late) or pick(ins)
      if best then n.lane, n.group, n.ginfo = best.lane, best.group, best.ginfo end
    end
  end
  -- raw items that are only produced here (fish breeding, coal synthesis…) sit with their
  -- biggest non-raw input, in that lane's Inputs sub-lane
  for _, k in ipairs(sorted_keys(nodes)) do
    local n = nodes[k]
    if (n.kind == "item" or n.kind == "fluid") and n.lane == "raw" and #n.outs == 0 and #n.ins > 0 then
      local best, bw = nil, -1
      for _, l in ipairs(n.ins) do
        if l.a.lane and l.a.lane ~= "raw" and l.rate > bw then best, bw = l.a, l.rate end
      end
      if best then
        local sup = Default.supers[best.lane]
        n.lane = best.lane
        n.ginfo = { id = "inputs@" .. best.lane, name = Loc("group-inputs"), super = best.lane,
                    super_name = sup and sup.name or best.ginfo.super_name, color = n.ginfo.color,
                    order = -1, super_order = sup and Default.super_order[best.lane] or 99 }
        n.group = n.ginfo.id
      end
    end
  end
  if us.split_raw ~= false and not focused then
    local split = V.split_raw(nodes, link_list, pi, budget, sq, ff)
    for _, route in ipairs(returns) do
      for i, n in ipairs(route.sources) do route.sources[i] = split[n] or n end
      for _, target in ipairs(route.targets) do target.node = split[target.node] or target.node end
    end
    -- a copy whose consumer was itself a raw item (steam → water) follows that consumer's
    -- final lane
    for _ = 1, 3 do
      for _, k in ipairs(sorted_keys(nodes)) do
        local n = nodes[k]
        if n.lane == "raw" and #n.outs > 0 then
          local best, bw = nil, -1
          for _, l in ipairs(n.outs) do
            if l.b.lane ~= "raw" and l.rate > bw then best, bw = l.b, l.rate end
          end
          if best then
            local sup = Default.supers[best.lane]
            if n.kind == "group" and n.mining_rate then
              n.mining_group_name = n.ginfo.localised_name or n.ginfo.name
            end
            n.lane = best.lane
            n.ginfo = { id = "inputs@" .. best.lane, name = Loc("group-inputs"), super = best.lane,
                        super_name = sup and sup.name or best.ginfo.super_name, color = n.ginfo.color,
                        order = -1, super_order = sup and Default.super_order[best.lane] or 99 }
            n.group = n.ginfo.id
          end
        end
      end
    end
  end

  -- Raw inputs can move beside a later-tier consumer, leaving their former
  -- column empty. Compact all aligned column indexes before either layout.
  local has_mining = false
  for _, n in pairs(nodes) do
    if (n.mining_rate or 0) > 0 then has_mining = true; break end
  end
  if not fixed_columns and ((not focused and us.split_raw ~= false) or (us.neighborhood and has_mining)) then
    local occupied, remap, compact_tiers = {}, {}, {}
    for _, n in pairs(nodes) do occupied[n.ci] = true end
    for ci, tier in ipairs(col_tiers) do
      if occupied[ci] then
        compact_tiers[#compact_tiers + 1] = tier
        remap[ci] = #compact_tiers
      end
    end
    col_tiers = compact_tiers
    for _, n in pairs(nodes) do n.ci = remap[n.ci] end
  end
  local mining_column
  if has_mining then
    for _, n in pairs(nodes) do
      if n.ci == 1 and (n.mining_rate or 0) > 0 then
        mining_column = col_tiers[1] - 1
        table.insert(col_tiers, 1, mining_column)
        for _, member in pairs(nodes) do member.ci = member.ci + 1 end
        break
      end
    end
    -- Add satellite nodes after tiering, ranking and raw-lane splitting. Each
    -- copy gets a local source, so its link is always one column wide.
    for _, key in ipairs(sorted_keys(nodes)) do
      local n = nodes[key]
      local rate = n.mining_rate
      if rate then
        local id = "mining/" .. key
        local w = sq(rate * factor_of(n))
        local bar = { key = id, kind = "mining", flow_kind = n.flow_kind or n.kind,
          mining = n.mining_source, mining_target = key,
          mining_material = n.base or n.group_key or key, mining_sprite = n.members and n.members[1],
          mining_group_name = n.mining_group_name,
          prod = 0, cons = 0,
          ins = {}, outs = {}, loops = {}, sin = 0, sout = rate, stub_in = 0, stub_out = 0,
          w_stub_in = 0, w_stub_out = 0, wvalue = w, mining_rate = rate,
          tier = col_tiers[n.ci - 1], era = n.era, ci = n.ci - 1,
          group = n.group, ginfo = n.ginfo, lane = n.lane }
        local link = { from = id, to = key, a = bar, b = n, rate = rate, w = w, mining = true, details = {} }
        bar.outs[1] = link
        n.ins[#n.ins + 1] = link
        n.sin = n.sin + rate
        n.has_mining = true
        local win = n.w_stub_in
        for _, input in ipairs(n.ins) do win = win + input.w end
        n.wvalue = math.max(n.wvalue, win)
        nodes[id], link_list[#link_list + 1] = bar, link
      end
      n.mining_source, n.mining_rate, n.accounted_prod = nil, nil, nil
    end
  end
  local cols = {}
  for i = 1, #col_tiers do cols[i] = {} end
  for _, k in ipairs(sorted_keys(nodes)) do
    local n = nodes[k]
    table.insert(cols[n.ci], n)
  end

  local L = { nodes = nodes, links = link_list, cols = cols, col_tiers = col_tiers, all_tiers = all_tiers,
              seconds = m.seconds, recipe_rates=m.rates and m.rates.recipes or {}, W = W, fluid_factor = ff,
              column_labels = source and source.columns, mining_column = mining_column, has_mining = has_mining or nil,
              min_t = min_t, neighborhood_limit = neighborhood_limit }
  -- Recipe details for bar tooltips: the view's rates and the machines behind
  -- them. A cell's graph brings its own rates and members; its All view has none.
  if source then
    L.details = source.recipe_rates and { rates = source.recipe_rates, members = source.members,
      capacity = source.mode == "capacity", sidx = sidx }
    for _, n in pairs(nodes) do
      if n.cell_output then
        L.column_labels = { [n.tier] = Loc("cells-outputs") }
        break
      end
    end
  else
    L.details = { rates = RecipeDetails.from_model(m.rates and m.rates.recipes), sidx = sidx }
  end
  L.returns = returns
  if budget and budget.oversized then
    L.budget = budget
    if not full_chart then viewH = math.max(100, viewH - 24) end
  end
  for _, route in ipairs(returns) do
    local origin = route.sources[1]
    if origin then
      local f = factor_of(origin)
      for _, user in ipairs(route.targets) do
        if user.node and user.node.is_cell then
          user.w = sq(user.rate * f)
          user.cell_weight = user.rate * f
        end
      end
    end
  end
  local return_room = 28 * #L.returns
  if return_room > 0 then viewH = math.max(100, viewH - math.min(return_room, math.floor(viewH / 5))) end
  if recipes and us.view ~= "focus" and not us.neighborhood then recipe_rows(nodes, link_list, returns, recipes) end
  -- Rates change every sample; topology and explicit layout controls define when
  -- it is useful to optimise again. Renderer changes do not invalidate geometry.
  local signature = { us.neighborhood and "inspector-fit-v3" or "readable-fit-v4", tostring(sidx), tostring(us.period), tostring(W), tostring(viewH),
    us.view or "detail", tostring(us.neighborhood), us.layout or "clean", us.heights or "sqrt", us.lines or "metro",
    tostring(focused and us.zoom or 1), tostring(us.reflow), tostring(L.min_t), tostring(ff) }
  if has_mining then signature[#signature + 1] = "packed-mining" end
  for _, k in ipairs(sorted_keys(nodes)) do
    local n = nodes[k]
    local mining_placement = n.mined_pin and ":mined:" .. tostring(n.mining_fluid) or ""
    signature[#signature + 1] = k .. ":" .. n.ci .. ":" .. n.group .. mining_placement
      .. (n.is_cell and ":" .. V.CELL_W or "")
  end
  for _, l in ipairs(link_list) do signature[#signature + 1] = l.from .. ">" .. l.to end
  for _, field in ipairs({ "pos", "gpos", "lpos" }) do
    for _, k in ipairs(sorted_keys(us[field] or {})) do signature[#signature + 1] = field .. k .. "=" .. us[field][k] end
  end
  signature = table.concat(signature, "|")
  if not (budget and budget.oversized) then
    local minimum_evidence = m.seconds >= 2
    local stock_known, stock_snap, status_snap
    if not source then
      stock_known = Sampler.stock_known(sidx)
      local all_stock = Sampler.stock(sidx)
      stock_snap = {}
      for _, n in pairs(L.nodes) do
        local base = n.group_key or n.base or (n.transport and n.transport.material) or n.key
        if base and not stock_snap[base] and all_stock[base] then
          local st = all_stock[base]
          stock_snap[base] = { st.count, st.per_min }
        end
      end
      -- The chart shows only which machine types were observed per recipe (tooltip
      -- icons). Issue unit sets, latest_unit and sample_tick change on every status
      -- sample and the inspector refreshes separately, so keep them out.
      local obs = Sampler.machine_status(sidx, ForceScope.view_index(player))
      if obs then
        status_snap = {}
        local function add_obs(rname)
          local row = obs[rname]
          if row and not status_snap[rname] then
            local names = {}
            for name in pairs(row.entities or {}) do names[name] = true end
            status_snap[rname] = names
          end
        end
        for k in pairs(L.nodes) do
          if k:sub(1, 7) == "recipe/" then add_obs(k:sub(8):gsub("#.*$", "")) end
        end
        if L.details and L.details.rates then
          for rname in pairs(L.details.rates) do add_obs(rname) end
        end
      end
    end
    L.render_fingerprint = Budget.fingerprint(signature, L, {
      minimum_evidence, has_mining and L.seconds, source and source.empty, L.column_labels, L.all_tiers, L.details and L.details.rates,
      L.details and RecipeDetails.machine_counts(L.details), (source or us.neighborhood) and us.sel, us.pinned, us.show_labels,
      us.renderer, us.color_mode, player.display_scale, us.detailed_ribbons,
      player.mod_settings["ssk-return-direction-markers"] and player.mod_settings["ssk-return-direction-markers"].value,
      stock_known, stock_snap, status_snap,
    })
    if automatic and us.render_fingerprint == L.render_fingerprint then return nil, m, L end
  end
  us.keep_layout = us.layout_snapshot and us.layout_snapshot.signature == signature or false
  local staged_lanes = full_chart and us.layout == "lanes"
  if defer and (full_chart or source and source.overview) and next(nodes) and large_layout(L, staged_lanes, defer) then
    defer.request = {width=W, height=viewH, lanes=staged_lanes, signature=signature,
      return_room=return_room, source=source ~= nil, work={}}
    return L, m
  end
  local prepared = cache_focus and {graph=copy_focus_graph(L), focused=focused}
  if us.neighborhood then Neighborhood.layout(L, us, W, viewH, V)
  elseif (source and source.columns) or focused or (us.view ~= "focus" and us.layout ~= "lanes") then
    V.layout_focus(L, us, W, viewH, not focused)
  else V.layout(L, us, W, viewH) end
  finish_layout(L, us, signature, return_room, source)
  return L, m, nil, prepared
end

---------------------------------------------------------------------------
-- raw inputs follow their consumers (D30)
--   A raw input (Raw lane or a pure-source fluid, nothing drawn flowing into it) is split
--   into one copy per consuming lane. Each copy sits in that lane, one column before its
--   earliest consumer there, in an Loc("group-inputs") sub-lane. Mining and other sources are shared out in
--   proportion; "other uses" stays on the biggest copy.
---------------------------------------------------------------------------
function V.split_raw(nodes, links, pi, budget, weight, fluid_factor)
  local split = {}
  for _, key in ipairs(sorted_keys(nodes)) do
    local n = nodes[key]
    local raw = not n.transport_material and (n.kind == "item" or n.kind == "fluid") and #n.outs > 0
                and (n.lane == "raw" or (n.kind == "fluid" and #n.ins == 0))
    if (n.kind == "item" or n.kind == "fluid") and n.lane == "raw" and #n.outs == 0 and #n.ins > 0 then
      -- a raw item that is only produced here: show it next to its producer
      local p = n.ins[1].a
      n.lane = p.lane
      n.ginfo = { id = "inputs@" .. p.lane, name = Loc("group-inputs"), super = p.lane, super_name = p.ginfo.super_name,
                  color = n.ginfo.color, order = -1, super_order = p.ginfo.super_order }
      n.group = n.ginfo.id
    end
    if raw then
      -- consumers grouped by lane
      local by_lane, order = {}, {}
      for _, l in ipairs(n.outs) do
        local lane = l.b.lane
        if not by_lane[lane] then by_lane[lane] = { links = {}, rate = 0, w = 0, ci = l.b.ci }; order[#order + 1] = lane end
        local g = by_lane[lane]
        table.insert(g.links, l)
        g.rate, g.w = g.rate + l.rate, g.w + l.w
        if l.b.ci < g.ci then g.ci = l.b.ci end
      end
      table.sort(order, function(a, b)
        if by_lane[a].rate ~= by_lane[b].rate then return by_lane[a].rate > by_lane[b].rate end
        return a < b
      end)
      local total = n.sout
      -- Mining feedback belongs to the same copy as the outgoing return.
      local feedback = math.min(n.mining_feedback_out or 0, math.max(0, n.cons - total - n.stub_out))
      local copies = #order
      if not budget or Budget.reserve_copies(budget, copies - 1) then
        nodes[key] = nil
        for i, lane in ipairs(order) do
          local g = by_lane[lane]
          local share = (total > 0) and (g.rate / total) or (1 / copies)
          local ck = (copies > 1) and (key .. "#" .. lane) or key
          local sup = Default.supers[lane]
          local c = {
            key = ck, base = key, kind = n.kind, loops = (i == 1) and n.loops or {}, members = nil,
            prod = n.prod * share, cons = g.rate + (i == 1 and n.stub_out + feedback or 0),
            loop_out = i == 1 and n.loop_out or nil,
            total_prod = n.prod, total_cons = n.cons, copies = copies, share = share,
            stub_in = n.stub_in * share, stub_out = (i == 1) and n.stub_out or 0,
            lab_use = i == 1 and n.lab_use or nil,
            w_stub_in = n.w_stub_in * share, w_stub_out = (i == 1) and n.w_stub_out or 0,
            ins = (i == 1) and n.ins or {}, outs = g.links, sin = (i == 1) and n.sin or 0, sout = g.rate,
            tier = n.tier, era = n.era, shown_in = n.shown_in,
            mined_pin = n.mined_pin, mining_fluid = n.mining_fluid,
            -- Keep both ends of a fluid requirement in their assigned columns.
            ci = (n.mined_pin or n.mining_fluid_anchor) and n.ci or math.max(1, g.ci - 1),
            group = "inputs@" .. lane, lane = lane,
          }
          c.ginfo = { id = c.group, name = Loc("group-inputs"), super = lane,
                      super_name = sup and sup.name or (n.ginfo and n.ginfo.super_name) or lane,
                      color = n.ginfo.color, order = -1, super_order = sup and Default.super_order[lane] or 99 }
          if n.mining_rate then
            local mined = n.mining_rate * share
            if mined > EPS then
              c.mining_source, c.mining_rate = n.mining_source, mined
            else
              c.stub_in = c.stub_in + mined
              c.w_stub_in = weight(c.stub_in * (c.kind == "fluid" and fluid_factor or 1))
            end
            local accounted = n.accounted_prod
            c.prod = (n.prod - accounted) * share + (i == 1 and accounted or 0)
          end
          c.origin_ginfo = n.ginfo
          local wout, win = c.w_stub_out, c.w_stub_in
          for _, l in ipairs(g.links) do l.a, l.from = c, ck; wout = wout + l.w end
          for _, l in ipairs(c.ins) do l.b, l.to = c, ck; win = win + l.w end
          c.wvalue = math.max(win, wout)
          nodes[ck] = c
          if i == 1 then split[n] = c end
        end
      end
    end
  end
  return split
end

---------------------------------------------------------------------------
-- layout: packed swimlanes (D24)
--   lane     = super-group; spans only the columns it has nodes in
--   sub-lane = group inside a lane (titled when the lane has ≥ 2 groups)
--   packing  = skyline per column: a lane sits as high as all its columns allow,
--              so lanes that share no column share a height
--   nodes    = stacked per (sub-lane, column); order = player keys, else barycenter
---------------------------------------------------------------------------
local function center(n) return n.y + n.h / 2 end

-- Treat each mining bar and its target as one vertical position. Merge
-- satellites into each column in target order, retaining the ordinary order
-- (including any invisible ribbon slots). A shared order across columns lets
-- us satisfy all spacing constraints in one top-to-bottom pass.
function V.pack_mining(cols, nodes, top, gap, compact)
  local entries, by_node, bars = {}, {}, {}
  for _, col in pairs(cols) do
    local y = top
    for _, n in ipairs(col) do
      if n.mining then
        bars[#bars + 1] = n
      else
        if compact then
          n.y, n.top = y + (n.y - n.top), y
          y = y + n.slot + gap
        end
        local entry = { node = n, desired = center(n) }
        by_node[n] = entry
        entries[#entries + 1] = entry
      end
    end
  end
  for _, bar in ipairs(bars) do by_node[nodes[bar.mining_target]].bar = bar end
  table.sort(entries, function(a, b)
    if a.desired ~= b.desired then return a.desired < b.desired end
    return a.node.key < b.node.key
  end)
  local next_top, bottom = {}, top
  for ci, col in pairs(cols) do
    next_top[ci] = top
    for i = #col, 1, -1 do col[i] = nil end
  end
  local function limit(n)
    return next_top[n.ci] + center(n) - n.top
  end
  local function place(n, y)
    local offset = center(n) - n.top
    n.top, n.y = y - offset, y - n.h / 2
    local edge = n.top + n.slot
    next_top[n.ci] = edge + gap
    bottom = math.max(bottom, edge)
    table.insert(cols[n.ci], n)
  end
  for _, entry in ipairs(entries) do
    local n, bar = entry.node, entry.bar
    local y = math.max(entry.desired, limit(n))
    if bar then y = math.max(y, limit(bar)); place(bar, y) end
    place(n, y)
  end
  return bottom
end

-- Keep the incoming stack contiguous. When there is spare bar height, use it
-- to bring the mining port as close as possible to the centre.
function V.mining_input_offset(n, inputs, total, default)
  if not n.has_mining then return default end
  local before = 0
  for _, input in ipairs(inputs) do
    if (input.link or input).mining then
      return math.max(0, math.min(n.h - total, (n.h - input.t) / 2 - before))
    end
    before = before + input.t
  end
  return default
end

-- skyline packing of items {px0, px1, h} (in order) at BIN px resolution, using each box's
-- real pixel extent (so boxes that only touch neighbouring columns can't overlap)
local BIN = 8
local function pack(items, _, gap)
  local sky = {}
  local total = 0
  for _, it in ipairs(items) do
    local b0, b1 = math.floor(it.px0 / BIN), math.floor(it.px1 / BIN)
    local y = 0
    for b = b0, b1 do if (sky[b] or 0) > y then y = sky[b] end end
    it.y = y
    for b = b0, b1 do sky[b] = y + it.h + gap end
    if y + it.h > total then total = y + it.h end
  end
  return total
end

local function build_structure(L, us)
  local lanes, lane_list = {}, {}
  for ci, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      local ln = lanes[n.lane]
      if not ln then
        ln = { id = n.lane, name = n.ginfo.super_name, color = n.ginfo.color, order = n.ginfo.super_order,
               subs = {}, sub_list = {}, c0 = ci, c1 = ci }
        lanes[n.lane] = ln
        lane_list[#lane_list + 1] = ln
      end
      if ci < ln.c0 then ln.c0 = ci end
      if ci > ln.c1 then ln.c1 = ci end
      local sb = ln.subs[n.group]
      if not sb then
        sb = { id = n.group, name = n.ginfo.name, color = n.ginfo.color, order = n.ginfo.order,
               cols = {}, c0 = ci, c1 = ci, lane = ln }
        ln.subs[n.group] = sb
        ln.sub_list[#ln.sub_list + 1] = sb
      end
      if ci < sb.c0 then sb.c0 = ci end
      if ci > sb.c1 then sb.c1 = ci end
      sb.cols[ci] = sb.cols[ci] or {}
      table.insert(sb.cols[ci], n)
      n.sub = sb
    end
  end
  local lpos, gpos = us.lpos or {}, us.gpos or {}
  if us.keep_layout then lpos, gpos = us.layout_snapshot.lanes, us.layout_snapshot.subs end
  table.sort(lane_list, function(a, b)
    local ka, kb = lpos[a.id] or a.order, lpos[b.id] or b.order
    if ka ~= kb then return ka < kb end
    return a.id < b.id
  end)
  for _, ln in ipairs(lane_list) do
    table.sort(ln.sub_list, function(a, b)
      local ka, kb = gpos[a.id] or a.order, gpos[b.id] or b.order
      if ka ~= kb then return ka < kb end
      return a.id < b.id
    end)
    ln.titled = #ln.sub_list >= 2
  end
  L.lane_list = lane_list
end

-- node heights for a given scale (ribbons clamped to min_t; node grows to fit its ribbons)
local function size_nodes(L, scale)
  for _, l in ipairs(L.links) do l.t = math.max(L.min_t, l.w * scale) end
  for _, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      local tin = (n.w_stub_in > 0) and math.max(L.min_t, n.w_stub_in * scale) or 0
      local tout = (n.w_stub_out > 0) and math.max(L.min_t, n.w_stub_out * scale) or 0
      n.t_stub_in, n.t_stub_out = tin, tout
      for _, l in ipairs(n.ins) do tin = tin + l.t end
      for _, l in ipairs(n.outs) do tout = tout + l.t end
      n.h = math.max(L.min_t, n.wvalue * scale, tin, tout)
      n.icon_above = true
      n.slot = V.NODE_HEAD + math.max(n.h, V.SLOT_MIN)
    end
  end
end

-- sizes + packing; returns total height
local function measure(L, mining_packed)
  local ncol = #L.cols
  local cx = L.col_x
  for _, ln in ipairs(L.lane_list) do
    ln.px0 = cx[ln.c0] - V.LANE_LEFT
    ln.px1 = cx[ln.c1] + V.NODE_W + V.LANE_RIGHT
    for _, sb in ipairs(ln.sub_list) do
      sb.px0 = cx[sb.c0] - V.LANE_LEFT + 10
      sb.px1 = cx[sb.c1] + V.NODE_W + V.LANE_RIGHT - 10
      if not mining_packed then
        local h = 0
        for _, list in pairs(sb.cols) do
          local s = -V.GAP_IN
          for _, n in ipairs(list) do s = s + n.slot + V.GAP_IN end
          if s > h then h = s end
        end
        sb.body = h
      end
      sb.h = sb.body + (ln.titled and V.SUB_HEAD or 0)
    end
    local body = pack(ln.sub_list, ncol, V.SUB_GAP)
    ln.h = V.LANE_HEAD + body + V.LANE_PAD
  end
  return pack(L.lane_list, ncol, V.LANE_GAP)
end

local function place_nodes(L)
  for _, ln in ipairs(L.lane_list) do
    ln.y0 = V.PAD_TOP + ln.y
    ln.y1 = ln.y0 + ln.h
    for _, sb in ipairs(ln.sub_list) do
      sb.y0 = ln.y0 + V.LANE_HEAD + sb.y
      sb.y1 = sb.y0 + sb.h
      local top = sb.y0 + (ln.titled and V.SUB_HEAD or 0)
      for _, list in pairs(sb.cols) do
        local y = top
        for _, n in ipairs(list) do
          n.top = y
          n.y = y + V.NODE_HEAD + (n.slot - V.NODE_HEAD - n.h) / 2
          y = y + n.slot + V.GAP_IN
        end
      end
    end
  end
end

local function pack_lane_mining(L)
  for _, ln in ipairs(L.lane_list) do
    for _, sb in ipairs(ln.sub_list) do
      local has_mining
      for _, list in pairs(sb.cols) do
        for _, n in ipairs(list) do has_mining = has_mining or n.mining end
      end
      sb.packed_top = sb.y0 + (ln.titled and V.SUB_HEAD or 0)
      if has_mining then
        sb.body = V.pack_mining(sb.cols, L.nodes, sb.packed_top, V.GAP_IN, true) - sb.packed_top
      end
    end
  end
  L.H = measure(L, true)
  for _, ln in ipairs(L.lane_list) do
    ln.y0 = V.PAD_TOP + ln.y
    ln.y1 = ln.y0 + ln.h
    for _, sb in ipairs(ln.sub_list) do
      sb.y0 = ln.y0 + V.LANE_HEAD + sb.y
      sb.y1 = sb.y0 + sb.h
      local dy = sb.y0 + (ln.titled and V.SUB_HEAD or 0) - sb.packed_top
      for _, list in pairs(sb.cols) do
        for _, n in ipairs(list) do n.top, n.y = n.top + dy, n.y + dy end
      end
      sb.packed_top = nil
    end
  end
  for _, col in ipairs(L.cols) do table.sort(col, function(a, b) return a.top < b.top end) end
end

local function order_bucket(list, us)
  local pos = us.pos or {}
  local keyed = {}
  for _, n in ipairs(list) do if pos[n.key] then keyed[#keyed + 1] = n end end
  for _, n in ipairs(list) do
    n.key_sort = pos[n.key]
    if not n.key_sort then
      local best = -1
      for _, k in ipairs(keyed) do
        if (k.bc or 0) <= (n.bc or 0) and pos[k.key] > best then best = pos[k.key] end
      end
      n.key_sort = best + 0.5 + (n.bc or 0) * 1e-7
    end
  end
  table.sort(list, function(a, b)
    if a.key_sort ~= b.key_sort then return a.key_sort < b.key_sort end
    return a.key < b.key
  end)
end

local function sweep(L, us, forward)
  local ncol = #L.cols
  local first, last, step = 2, ncol, 1
  if not forward then first, last, step = ncol - 1, 1, -1 end
  for c = first, last, step do
    for _, n in ipairs(L.cols[c]) do
      local ls = forward and n.ins or n.outs
      local sw, sy = 0, 0
      for _, l in ipairs(ls) do
        local o = forward and l.a or l.b
        sw = sw + l.w; sy = sy + l.w * center(o)
      end
      n.bc = (sw > 0) and (sy / sw) or center(n)
    end
    for _, ln in ipairs(L.lane_list) do
      for _, sb in ipairs(ln.sub_list) do
        if sb.cols[c] then order_bucket(sb.cols[c], us) end
      end
    end
    place_nodes(L)
  end
end

---------------------------------------------------------------------------
-- overlap minimisation on the backend geometry
---------------------------------------------------------------------------
-- crossings between the links of two nodes u, v in the same column (u above v).
-- Links on the same side cross when their far ends are in the opposite order.
local function pair_crossings(u, v)
  local c = 0
  for _, side in ipairs({ "ins", "outs" }) do
    local far = (side == "ins") and "a" or "b"
    for _, lu in ipairs(u[side]) do
      local yu = center(lu[far])
      for _, lv in ipairs(v[side]) do
        if center(lv[far]) < yu then c = c + math.min(lu.t, lv.t) end
      end
    end
  end
  return c
end

-- transpose heuristic: swap adjacent nodes in a bucket while it reduces weighted crossings
function V.optimise(L, us)
  local pos = us.pos or {}
  local improved, passes = true, 0
  while improved and passes < 4 do
    improved, passes = false, passes + 1
    for _, ln in ipairs(L.lane_list) do
      for _, sb in ipairs(ln.sub_list) do
        for _, list in pairs(sb.cols) do
          for i = 1, #list - 1 do
            local u, v = list[i], list[i + 1]
            if not pos[u.key] and not pos[v.key] then
              if pair_crossings(v, u) + 0.01 < pair_crossings(u, v) then
                list[i], list[i + 1] = v, u
                improved = true
              end
            end
          end
        end
      end
    end
    if improved then place_nodes(L) end
  end
  -- total crossings for the info line
  local total = 0
  for _, col in ipairs(L.cols) do
    table.sort(col, function(a, b) return a.y < b.y end)
    for i = 1, #col do
      for j = i + 1, math.min(#col, i + 12) do total = total + pair_crossings(col[i], col[j]) end
    end
  end
  L.crossing_cost = total
end

local function fan_is_ordered(links)
  table.sort(links, function(a, b) return a.y1 < b.y1 end)
  local bottom = -math.huge
  for _, l in ipairs(links) do
    if l.y2 < bottom then return false end
    bottom = l.y2 + l.t
  end
  return true
end

local function route_fan_tracks(links, left, right, down)
  local tracks, used = {}, 0
  local width = right - left
  for _, l in ipairs(links) do
    local drop = l.y2 - l.y1
    if (drop > 0) == down and math.abs(drop) > 2 then
      local bend = Geometry.steep(width, math.abs(drop), l.t, true) and Geometry.bend(l.t, math.abs(drop), width)
      if not bend then return end
      local span = 2 * bend.R + l.t
      tracks[#tracks + 1] = { link = l, bend = bend, span = span }
      used = used + span
    end
  end
  local gap = 4
  used = used + gap * (#tracks + 1)
  if used > width then return end
  -- Downward routes below their neighbors turn first. The ascending half is
  -- mirrored. Keep the full bends apart, or use a common curve for every route
  -- in that direction. Drops of at most 2 px fit inside the 4 px port gaps.
  table.sort(tracks, function(a, b)
    if down then return a.link.y1 > b.link.y1 end
    return a.link.y1 < b.link.y1
  end)
  local x = left + gap + (width - used) / 2
  for _, track in ipairs(tracks) do
    track.bend.xv = x + track.bend.R
    track.link.ortho = track.bend
    x = x + track.span + gap
  end
end

-- Long links use one flat section and one curve. Choose where the flat section
-- crosses fewer node slots: at the source height ("late") or target height ("early").
function V.route(L, us, inspector)
  local metro = us.lines == "metro"
  local cx = L.col_x
  local channel_bottom = L.has_mining and L.H and V.PAD_TOP + L.H
  local function after_label(ci)
    return cx[ci] + math.max(V.NODE_W, L.label_w[ci]) + 8
  end
  local function overlap(ci0, ci1, y0, y1)
    local o, mining = 0, false
    for ci = ci0, ci1 do
      for _, n in ipairs(L.cols and L.cols[ci] or {}) do
        local a = math.max(y0, (n.top or n.y) - 4)
        local b = math.min(y1, (n.top or n.y) + n.slot + 4)
        if b > a then
          o = o + (b - a)
          mining = mining or n.mining ~= nil
        end
      end
    end
    return o, mining
  end
  for _, l in ipairs(L.links) do
    local ca, cb = l.a.ci, l.b.ci
    local fan = L.inspector_fan and cb == ca + 1 and L.inspector_fan[ca]
    l.curve_x0, l.curve_x1 = nil, nil
    if fan then
      -- Shared bend bounds keep the same interpolation across ordered ports.
      l.route, l.curve_x0, l.curve_x1 = "direct", fan.left, fan.right
    elseif cb - ca > 1 then
      local late, late_mining = overlap(ca + 1, cb - 1, l.y1, l.y1 + l.t)
      local early, early_mining = overlap(ca + 1, cb - 1, l.y2, l.y2 + l.t)
      if channel_bottom and late_mining and early_mining then
        -- Neither endpoint offers a clear run past the mining slots. Turn
        -- in the first and last gaps and reserve a through run below the lanes.
        l.route = "channel"
        l.channel_y = channel_bottom + V.GAP_IN
        channel_bottom = l.channel_y + l.t
        l.curve_x0, l.curve_x1 = cx[ca + 1], cx[cb - 1] + V.NODE_W
      elseif (not early_mining and late_mining) or (not inspector and early_mining == late_mining and early < late) then
        l.route = "early"
        l.curve_x0, l.curve_x1 = inspector and after_label(ca) or cx[ca] + V.NODE_W, cx[ca + 1]
      else
        l.route = "late"
        l.curve_x0, l.curve_x1 = inspector and after_label(cb - 1) or cx[cb - 1] + V.NODE_W, cx[cb]
      end
    else
      l.route = "direct"
      if inspector and not l.mining then l.curve_x0 = after_label(ca) end
    end
    -- the curved part spans [cx0, cx1]
    l.cx0 = l.curve_x0 or l.a.x + V.NODE_W
    l.cx1 = l.curve_x1 or l.b.x
  end

  if channel_bottom then L.H = channel_bottom - V.PAD_TOP end

  -- Rounded bends keep their width through steep runs in either line mode.
  local gaps, fans = {}, {}
  for _, l in ipairs(L.links) do
    local w = l.cx1 - l.cx0
    local D = math.abs(l.y2 - l.y1)
    local fan = L.inspector_fan and l.b.ci == l.a.ci + 1 and L.inspector_fan[l.a.ci]
    l.ortho = nil
    if fan then
      if metro then
        fans[l.a.ci] = fans[l.a.ci] or {}
        table.insert(fans[l.a.ci], l)
      end
    else
      l.ortho = not l.mining and l.route ~= "channel" and Geometry.steep(w, D, l.t, metro) and Geometry.bend(l.t, D, w) or nil
      if l.ortho then
        local g = gaps[l.cx0]
        if not g then g = { x0 = l.cx0, x1 = l.cx1, links = {} }; gaps[l.cx0] = g end
        table.insert(g.links, l)
      end
    end
  end
  for ci, links in pairs(fans) do
    local fan = L.inspector_fan[ci]
    if not fan.check_order or fan_is_ordered(links) then
      route_fan_tracks(links, fan.left, fan.right, true)
      route_fan_tracks(links, fan.left, fan.right, false)
    end
  end
  for _, x in ipairs(sorted_keys(gaps)) do
    local g = gaps[x]
    -- order tracks so ribbons going far down use the left tracks: fewer crossings at the corners
    table.sort(g.links, function(a, b)
      local da, db = a.y2 - a.y1, b.y2 - b.y1
      if (da > 0) ~= (db > 0) then return da > 0 end
      if inspector and a.y1 == b.y1 then
        return a.from == b.from and a.to < b.to or a.from < b.from
      end
      if da > 0 then return a.y1 > b.y1 end
      return a.y1 < b.y1
    end)
    if inspector then
      local tracks, used, radius = {}, 0, 0
      local width = g.x1 - g.x0 - 4
      for _, l in ipairs(g.links) do
        local r = math.max(radius, l.ortho.R)
        if used + l.t + 2 * r <= width then
          tracks[#tracks + 1], used, radius = l, used + l.t, r
        else
          -- Even touching tracks would overlap. Use a curve for this ribbon.
          l.ortho = nil
        end
      end
      local spacing = (width - used - 2 * radius) / (#tracks + 1)
      local xv = g.x0 + 2 + radius + spacing
      for _, l in ipairs(tracks) do
        l.ortho.xv = xv
        xv = xv + l.t + spacing
      end
    else
      local next_xv = g.x0
      for _, l in ipairs(g.links) do
        local R = l.ortho.R
        local xv = math.max(next_xv, g.x0 + R + 2)
        if xv + l.t + R > g.x1 - 2 then xv = g.x0 + R + 2 end -- out of room: start over
        l.ortho.xv = xv
        next_xv = xv + l.t + 4
      end
    end
  end
end

-- Contrast colouring separates neighbours in a column, linked nodes and
-- ribbons sharing either endpoint. Keep compatible assignments across refreshes.
local function contrast_color(s)
  local h = 0
  for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 1000003 end
  return h % palette.NCAT + 1
end

local function contrast_colors(L, us)
  local K = palette.NCAT
  us.colors = us.colors or {}
  local nbr = {}
  local function colorable(n) return n.kind ~= "mining" and n.kind ~= "folded" and n.kind ~= "via" end
  local function add(a, b)
    if a == b or not colorable(a) or not colorable(b) then return end
    nbr[a] = nbr[a] or {}; nbr[b] = nbr[b] or {}
    nbr[a][b] = true; nbr[b][a] = true
  end
  for _, col in ipairs(L.cols) do
    local list = {}
    for _, n in ipairs(col) do
      if colorable(n) then list[#list + 1] = n end
    end
    table.sort(list, function(a, b)
      if a.y ~= b.y then return a.y < b.y end
      return a.key < b.key
    end)
    for i = 1, #list - 1 do add(list[i], list[i + 1]) end
    for _, n in ipairs(list) do
      for i = 1, #n.ins do
        for j = i + 1, #n.ins do add(n.ins[i].a, n.ins[j].a) end
        add(n.ins[i].a, n)
      end
    end
    for _, n in ipairs(col) do
      local outs = n.outs or {}
      for i = 1, #outs do
        for j = i + 1, #outs do add(outs[i].b, outs[j].b) end
        add(n, outs[i].b)
      end
    end
  end
  for _, p in ipairs(L.extra_pairs or {}) do add(p[1], p[2]) end
  local order, deg = {}, {}
  for _, n in pairs(L.nodes) do
    if n.kind == "mining" then
      us.colors[n.key] = nil
    elseif n.kind == "folded" then
      n.color = palette.INSPECTOR_FOLDED
    elseif colorable(n) then
      local d = 0
      for _ in pairs(nbr[n] or {}) do d = d + 1 end
      deg[n] = d
      order[#order + 1] = n
    end
  end
  table.sort(order, function(a, b)
    if deg[a] ~= deg[b] then return deg[a] > deg[b] end
    return a.key < b.key
  end)
  local assigned, counts, preferences = {}, {}, {}
  for _, n in ipairs(order) do
    local base = n.base or n.key
    local used = {}
    for m in pairs(nbr[n] or {}) do if assigned[m] then used[assigned[m]] = true end end
    local saved = us.colors[n.key] or us.colors[base]
    local pref = saved and saved >= 1 and saved <= K and saved or contrast_color(base)
    local c = saved == pref and not used[pref] and pref or nil
    if not c then
      local least = math.huge
      for i = 0, K - 1 do
        local candidate = (pref - 1 + i) % K + 1
        local count = counts[candidate] or 0
        if not used[candidate] and count < least then c, least = candidate, count end
      end
    end
    c = c or pref
    n.color, assigned[n] = c, c
    counts[c] = (counts[c] or 0) + 1
    preferences[base] = preferences[base] or c
    preferences[n.key] = c
  end
  for key, color in pairs(preferences) do us.colors[key] = color end
end

function V.assign_colors(L, us)
  if us.color_mode == "contrast" then
    contrast_colors(L, us)
  elseif us.neighborhood then
    for _, n in pairs(L.nodes) do
      if not n.mining then
        n.color = n.kind == "folded" and palette.INSPECTOR_FOLDED or palette.material(n.group_key or n.key)
      end
    end
  else
    for _, n in pairs(L.nodes) do
      if n.kind ~= "mining" then n.color = palette.material(n.key) end
    end
  end
  for _, n in pairs(L.nodes) do
    if n.kind == "mining" then
      -- The link holds the displayed node, including its copy and quality.
      -- Prefer the designated material if the bar ever has multiple outputs.
      local target
      for _, l in ipairs(n.outs) do
        if l.mining then
          if l.b.key == n.mining_target then
            target = l.b
            break
          end
          if not target or l.b.key < target.key then target = l.b end
        end
      end
      n.color = target and target.color
    end
  end
end

-- lane order: hill-climb adjacent swaps that shorten the thickness-weighted vertical distance
-- between connected lanes (lanes the player moved with ▲/▼ stay put)
function V.optimise_lanes(L, us, work)
  local lpos = us.lpos or {}
  local pairs_w = {}
  for _, l in ipairs(L.links) do
    local a, b = l.a.lane, l.b.lane
    if a ~= b then
      local k = (a < b) and (a .. "|" .. b) or (b .. "|" .. a)
      pairs_w[k] = (pairs_w[k] or 0) + l.t
    end
  end
  local function cost()
    measure(L)
    local cy = {}
    for _, ln in ipairs(L.lane_list) do cy[ln.id] = ln.y + ln.h / 2 end
    local c = 0
    for k, w in pairs(pairs_w) do
      local a, b = string.match(k, "^(.-)|(.*)$")
      if cy[a] and cy[b] then c = c + w * math.abs(cy[a] - cy[b]) end
    end
    return c
  end
  local list = L.lane_list
  local best = work and work.lane_cost or cost()
  local attempts = 0
  for pass = work and work.lane_pass or 1, 12 do
    local improved = work and work.improved or false
    for i = work and work.swap or 1, #list - 1 do
      if work and attempts == 4 then
        work.lane_cost, work.lane_pass, work.swap, work.improved = best, pass, i, improved
        work.progress = (1 + (pass - 1 + (i - 1) / #list) / 12) / 9
        return false
      end
      attempts = attempts + 1
      if not lpos[list[i].id] and not lpos[list[i + 1].id] then
        list[i], list[i + 1] = list[i + 1], list[i]
        local c = cost()
        if c + 1e-6 < best then best, improved = c, true
        else list[i], list[i + 1] = list[i + 1], list[i] end
      end
    end
    if work then work.swap, work.improved = nil, nil end
    if not improved then break end
  end
  L.lane_cost = best
  return true
end

-- Keep the synchronous path on the same passes as staged Full Sankey.
function V.layout(L, us, W, viewH, work)
  for phase = work and work.phase or 1, 9 do
    if phase == 1 then
      local ncol = #L.cols
      local span = math.max(W - V.PAD_L - V.PAD_R - V.NODE_W, (ncol - 1) * (V.NODE_W + V.F_MIN_GAP))
      for ci, col in ipairs(L.cols) do
        local x = V.PAD_L + ((ncol > 1) and math.floor(span * (ci - 1) / (ncol - 1) + 0.5) or math.floor(span / 2))
        for _, n in ipairs(col) do n.x = x end
      end
      L.col_x = {}
      for ci, col in ipairs(L.cols) do L.col_x[ci] = col[1].x end
      L.label_above, L.label_w = true, {}
      for ci = 1, ncol do
        L.label_w[ci] = ci < ncol and (L.col_x[ci + 1] - L.col_x[ci] - 8) or 260
      end
      L.content_w = (L.col_x[ncol] or V.PAD_L) + V.NODE_W + math.max(V.PAD_R, 270)

      build_structure(L, us)

      -- fit: find the scale where the packed height fills the viewport (then × zoom)
      size_nodes(L, 0)
      local H0 = measure(L)
      -- the viewport, but never so small that flows are squeezed to their minimum thickness
      local target = math.max(viewH - V.PAD_TOP - V.PAD_BOTTOM, H0 / (1 - V.FLOW_SHARE))
      local maxw = 0
      for _, l in ipairs(L.links) do if l.w > maxw then maxw = l.w end end
      local s = (maxw > 0) and (target * 0.25 / maxw) or 1
      for _ = 1, 3 do
        size_nodes(L, s)
        local H1 = measure(L)
        if H1 - H0 < 1 then break end
        s = s * math.max(0.05, (target - H0) / (H1 - H0))
      end
      if s <= 0 or s ~= s then s = 1e-6 end
      L.fit = s
      L.scale = us.keep_layout and us.layout_snapshot.scale or s * (us.view == "focus" and us.zoom or 1)
      size_nodes(L, L.scale)
      L.H = measure(L)
    elseif phase == 2 then
      if not us.keep_layout and not V.optimise_lanes(L, us, work) then return false end
      L.H = measure(L)
    elseif phase == 3 then
      -- initial order: previous refresh's order (stability), then barycenter sweeps
      local prev = us.auto_rank or {}
      for _, col in ipairs(L.cols) do for _, n in ipairs(col) do n.bc = prev[n.key] or 1e6 end end
      for _, ln in ipairs(L.lane_list) do
        for _, sb in ipairs(ln.sub_list) do
          for _, list in pairs(sb.cols) do order_bucket(list, us) end
        end
      end
      place_nodes(L)
    elseif phase == 4 then
      if not us.keep_layout then
        for pass = work and work.sweep or 1, 6 do
          sweep(L, us, pass % 2 == 1)
          if work and pass < 6 then
            work.sweep, work.progress = pass + 1, (3 + pass / 6) / 9
            return false
          end
        end
      end
    elseif phase == 5 then
      if not us.keep_layout then V.optimise(L, us) end
      if L.has_mining then pack_lane_mining(L) end
    elseif phase == 6 then
      -- ribbon stacking at both ends (ordered by the other end's y), then stubs
      L.clamped = 0
      for _, l in ipairs(L.links) do if l.w * L.scale < L.min_t then L.clamped = L.clamped + 1 end end
      for _, col in ipairs(L.cols) do
        for _, n in ipairs(col) do
          table.sort(n.outs, function(a, b) if a.b.y ~= b.b.y then return a.b.y < b.b.y end return a.to < b.to end)
          table.sort(n.ins, function(a, b)
            local ay, by = a.a.y, b.a.y
            if n.has_mining then ay, by = center(a.a), center(b.a) end
            if ay ~= by then return ay < by end
            return a.from < b.from
          end)
          local off = 0
          for _, l in ipairs(n.outs) do l.y1 = n.y + off; off = off + l.t end
          n.stub_out_y = n.y + off
          off = 0
          if n.has_mining then
            local total = n.t_stub_in
            for _, l in ipairs(n.ins) do total = total + l.t end
            off = V.mining_input_offset(n, n.ins, total, off)
          end
          for _, l in ipairs(n.ins) do l.y2 = n.y + off; off = off + l.t end
          n.stub_in_y = n.y + off
        end
      end
    elseif phase == 7 then
      V.route(L, us, false)
    elseif phase == 8 then
      V.assign_colors(L, us)
    elseif phase == 9 then
      -- remember the automatic order (next refresh starts from it) and the displayed order for ▲/▼
      us.auto_rank = {}
      for _, col in ipairs(L.cols) do for _, n in ipairs(col) do us.auto_rank[n.key] = n.y end end
      L.order = {}
      for _, ln in ipairs(L.lane_list) do
        for _, sb in ipairs(ln.sub_list) do
          for ci, list in pairs(sb.cols) do
            local keys = {}
            for i, n in ipairs(list) do keys[i] = n.key end
            L.order[sb.id .. "@" .. ci] = keys
          end
        end
      end
      L.lane_order, L.sub_order = {}, {}
      for i, ln in ipairs(L.lane_list) do
        L.lane_order[i] = ln.id
        L.sub_order[ln.id] = {}
        for j, sb in ipairs(ln.sub_list) do L.sub_order[ln.id][j] = sb.id end
      end
      L.content_h = math.floor(V.PAD_TOP + L.H + V.PAD_BOTTOM + 0.5)
    end
    if work then
      work.phase, work.progress = phase + 1, phase / 9
      return phase == 9
    end
  end
end

---------------------------------------------------------------------------
-- Layered layout with reserved header bands and via slots; crossings can remain.
--   * columns = longest path inside the focused subgraph
--   * a link that skips columns gets an invisible "via" slot in every column it passes,
--     stacked like a node, so its straight run can never lie on a node or another run
--   * order: barycenter sweeps + transpose over nodes AND vias (crossings minimised)
--   * y: stacked with gaps, then pulled toward their neighbours' ports (keeps vias straight)
--   * gaps reserve space for vertical tracks, shared in Full Sankey by bends with disjoint spans
--   * labels sit above their node, inside the node's slot
---------------------------------------------------------------------------
V.F_GAP = 14       -- vertical gap between slots
V.F_BAR_MIN = 22   -- a node bar is never thinner than this (ribbons are centred on it)
V.F_MIN_GAP = 140  -- minimum horizontal gap between columns
V.F_MAX_GAP = 420

local CELL_BAND_MIN = V.CELL_ICON + 6

local function cell_band_ratio(links, scale)
  local ratio = 0
  for _, link in ipairs(links) do
    local thickness = link.w * scale
    if thickness > CELL_BAND_MIN then ratio = math.max(ratio, thickness / link.cell_weight) end
  end
  return ratio
end

local function cell_stack_height(links, ratio)
  local height = 0
  for _, link in ipairs(links) do height = height + math.max(CELL_BAND_MIN, link.cell_weight * ratio) end
  return height
end

local function size_cell_bands(segments, height, min_ratio)
  if #segments == 0 then return end
  local weight = 0
  for _, sg in ipairs(segments) do weight = weight + sg.link.cell_weight end
  -- Reserve the icon floor for small flows and redistribute any space it takes
  -- from the other bands in proportion to their rates. Each still fits its ribbon.
  local ratio = height / weight
  while ratio > min_ratio do
    local free_height, free_weight = height, weight
    for _, sg in ipairs(segments) do
      local w = sg.link.cell_weight
      if w * ratio < CELL_BAND_MIN then
        free_height, free_weight = free_height - CELL_BAND_MIN, free_weight - w
      end
    end
    if free_weight <= 0 then break end
    local next_ratio = math.max(min_ratio, free_height / free_weight)
    if next_ratio >= ratio then break end
    ratio = next_ratio
  end
  for _, sg in ipairs(segments) do sg.cell_band_h = math.max(CELL_BAND_MIN, sg.link.cell_weight * ratio) end
end

-- The occupied vertical span includes the horizontal ports and both corners.
-- Disjoint bends can use the same X track without drawing over one another.
local function pack_tracks(segments)
  table.sort(segments, function(a, b)
    if a.y1 ~= b.y1 then return a.y1 < b.y1 end
    if a.y2 ~= b.y2 then return a.y2 < b.y2 end
    if a.from ~= b.from then return a.from < b.from end
    return a.to < b.to
  end)
  local tracks = {}
  for _, sg in ipairs(segments) do
    local top = math.min(sg.y1, sg.y2)
    local bottom = math.max(sg.y1, sg.y2) + sg.t
    local slot
    for _, track in ipairs(tracks) do
      local clear = true
      for _, other in ipairs(track.segments) do
        if top < other.bottom + 2 and bottom + 2 > other.top then clear = false; break end
      end
      if clear then slot = track; break end
    end
    if not slot then
      slot = { width = 0, segments = {} }
      tracks[#tracks + 1] = slot
    end
    slot.width = math.max(slot.width, sg.t)
    slot.segments[#slot.segments + 1] = {segment=sg, top=top, bottom=bottom}
  end
  local width = 0
  for _, track in ipairs(tracks) do width = width + track.width + 6 end
  return tracks, width
end
V.pack_tracks = pack_tracks

local FOCUS_LAYOUT_UNITS = 1280
local FOCUS_LAYOUT_PHASES = 16

-- Each handler is recreated on entry. Only the phase data and numeric cursors
-- survive between updates, including when a game is saved before it finishes.
function V.layout_focus(L, us, W, viewH, wide, work)
  local sliced = work ~= nil
  work = work or {}
  local budget = sliced and FOCUS_LAYOUT_UNITS or math.huge
  local function take(cost)
    if budget < cost then return false end
    budget = budget - cost
    return true
  end
  local number, fraction = 0, 0
  local function phase(run)
    number = number + 1
    if (work.phase or 1) > number then return true end
    fraction = 0
    if run() then
      work.phase = number + 1
      work.progress = number / FOCUS_LAYOUT_PHASES
      return true
    end
    work.progress = math.max(work.progress or 0, (number - 1 + fraction) / FOCUS_LAYOUT_PHASES)
    return false
  end
  local ncol = #L.cols
  -- the whole-base view is wide (scrolls sideways): tighter gaps, fewer dedicated tracks
  local header_w = wide and 128 or V.HEADER_W
  local MIN_GAP = (wide and 32 or V.F_MIN_GAP) + header_w - V.NODE_W
  local MAX_GAP = wide and 222 or V.F_MAX_GAP
  if not phase(function()
    local cols, col_widths = {}, {}
    for ci = 1, ncol do cols[ci], col_widths[ci] = {}, V.NODE_W end
    for ci, col in ipairs(L.cols) do
      for _, n in ipairs(col) do
        n.ci, n.fins, n.fouts = ci, {}, {}
        if n.is_cell then n.width, col_widths[ci] = V.CELL_W, V.CELL_W end
        table.insert(cols[ci], n)
      end
    end

    -- 1. split long links into segments through via slots
    local segs = {}
    for _, l in ipairs(L.links) do
      local a, b = l.a, l.b
      local prev = a
      for ci = a.ci + 1, b.ci - 1 do
        local v = { kind = "via", key = l.from .. ">" .. l.to .. "@" .. ci, ci = ci, link = l,
                    ins = {}, outs = {}, ginfo = a.ginfo, color = nil }
        table.insert(cols[ci], v)
        local s = { a = prev, b = v, link = l, from = l.from, to = l.to, rate = l.rate, w = l.w }
        if prev == a then l.first_seg = s end
        table.insert((prev.kind == "via") and prev.outs or prev.fouts, s); table.insert(v.ins, s); segs[#segs + 1] = s
        prev = v
      end
      local s = { a = prev, b = b, link = l, from = l.from, to = l.to, rate = l.rate, w = l.w }
      l.first_seg = (prev.kind == "via") and l.first_seg or s
      if prev.kind == "via" then table.insert(prev.outs, s) else table.insert(prev.fouts, s) end
      table.insert(b.fins, s); segs[#segs + 1] = s
    end
    for _, route in ipairs(L.returns or {}) do
      local origin = route.sources[1]
      if origin then
        for _, user in ipairs(route.targets) do
          local consumer = user.node
          if consumer and consumer.is_cell and user.cell_weight then
            local pseudo = { a = origin, b = consumer, from = origin.key, to = consumer.key,
              rate = user.rate, w = user.w, cell_weight = user.cell_weight, is_return = true, details = {} }
            consumer.return_ins = consumer.return_ins or {}
            consumer.return_ins[#consumer.return_ins + 1] = pseudo
            consumer.return_fins = consumer.return_fins or {}
            consumer.return_fins[#consumer.return_fins + 1] = { a = origin, b = consumer, link = pseudo,
              from = origin.key, to = consumer.key, rate = user.rate, w = user.w, t = 0, route_target = user }
          end
        end
      end
    end
    work.cols, work.col_widths, work.segs = cols, col_widths, segs
    return true
  end) then return false end
  local cols, col_widths, segs = work.cols, work.col_widths, work.segs

  local function cell_inputs(n)
    if not n.return_ins then return n.ins end
    local all = {}
    for _, l in ipairs(n.ins) do all[#all + 1] = l end
    for _, l in ipairs(n.return_ins) do all[#all + 1] = l end
    return all
  end
  local function cell_input_segs(n)
    if not n.return_fins then return n.fins end
    local all = {}
    for _, sg in ipairs(n.fins) do all[#all + 1] = sg end
    for _, sg in ipairs(n.return_fins) do all[#all + 1] = sg end
    return all
  end

  -- Fit complete columns, including port stacks, headers and invisible long-link
  -- slots. Dense columns retain scrolling at the minimum readable geometry.
  local function bar_height(n, scale, tin, tout)
    if n.is_cell then
      local ins = cell_inputs(n)
      local input_ratio = cell_band_ratio(ins, scale)
      local output_ratio = cell_band_ratio(n.outs, scale)
      return math.max(CELL_BAND_MIN, cell_stack_height(ins, input_ratio), cell_stack_height(n.outs, output_ratio)),
        input_ratio, output_ratio
    end
    return math.max(V.F_BAR_MIN, L.min_t, n.wvalue * scale, tin, tout)
  end
  local function head_height(n) return n.is_cell and V.F_LABEL + 4 or V.NODE_HEAD end

  local snap = us.keep_layout and us.layout_snapshot
  local viewport_room = math.max(100, viewH - V.PAD_TOP - V.PAD_BOTTOM - 24)
  local function packed(state, scale, debit)
    local column, index = state.column or 1, state.index or 1
    local highest, height = state.highest or 0, state.height or 0
    while column <= ncol do
      local col = cols[column]
      while index <= #col do
        local n = col[index]
        if not debit(math.min(120, 1 + math.floor((#n.ins + #n.outs) / 32))) then
          state.column, state.index, state.highest, state.height = column, index, highest, height
          return
        end
        if n.kind == "via" then
          height = height + math.max(L.min_t, n.link.w * scale) + V.F_GAP
        else
          local tin = n.w_stub_in > 0 and math.max(L.min_t, n.w_stub_in * scale) or 0
          local tout = n.w_stub_out > 0 and math.max(L.min_t, n.w_stub_out * scale) or 0
          for _, l in ipairs(n.ins) do tin = tin + math.max(L.min_t, l.w * scale) end
          for _, l in ipairs(n.outs) do tout = tout + math.max(L.min_t, l.w * scale) end
          height = height + head_height(n) + bar_height(n, scale, tin, tout) + V.F_GAP
        end
        index = index + 1
      end
      highest = math.max(highest, height - V.F_GAP)
      column, index, height = column + 1, 1, 0
    end
    state.column, state.index, state.highest, state.height = nil, nil, nil, nil
    return highest
  end

  if not phase(function()
    if snap and snap.scale then
      L.fit, L.scale = snap.fit or snap.scale, snap.scale
      return true
    end
    if not work.fit then
      local weight = 0
      for _, n in pairs(L.nodes) do weight = math.max(weight, n.wvalue) end
      work.fit = { lo=0, hi=weight > 0 and 140 / weight or 1, iteration=0 }
    end
    local fit = work.fit
    if fit.iteration == 0 then
      local minimum = packed(fit, 0, take)
      if not minimum then return false end
      fit.target, fit.iteration = math.max(viewport_room, minimum), 1
    end
    while fit.iteration <= 32 do
      local mid = (fit.lo + fit.hi) / 2
      local height = packed(fit, mid, take)
      if not height then fraction = fit.iteration / 33; return false end
      if height <= fit.target + 0.01 then fit.lo = mid else fit.hi = mid end
      fit.iteration = fit.iteration + 1
    end
    L.fit, L.scale = fit.lo, fit.lo * (not wide and us.zoom or 1)
    work.fit = nil
    return true
  end) then return false end

  if not phase(function()
    for _, l in ipairs(L.links) do l.t = math.max(L.min_t, l.w * L.scale) end
    for _, sg in ipairs(segs) do sg.t = sg.link.t end
    for ci = 1, ncol do
      for _, n in ipairs(cols[ci]) do
        if n.kind == "via" then
          n.h = n.link.t
          n.slot = n.h
        else
          local tin = (n.w_stub_in > 0) and math.max(L.min_t, n.w_stub_in * L.scale) or 0
          local tout = (n.w_stub_out > 0) and math.max(L.min_t, n.w_stub_out * L.scale) or 0
          n.t_stub_in, n.t_stub_out = tin, tout
          for _, l in ipairs(n.ins) do tin = tin + l.t end
          for _, l in ipairs(n.outs) do tout = tout + l.t end
          n.tin, n.tout = tin, tout
          local height, input_ratio, output_ratio = bar_height(n, L.scale, tin, tout)
          n.h = height
          if n.is_cell then
            for _, sg in ipairs(n.return_fins or {}) do sg.t = math.max(L.min_t, sg.w * L.scale) end
            size_cell_bands(cell_input_segs(n), n.h, input_ratio)
            size_cell_bands(n.fouts, n.h, output_ratio)
          end
          -- a thin bar would hide behind its icon: then the icon sits above the bar
          n.icon_above = true
          n.slot = head_height(n) + n.h
        end
      end
    end
    L.clamped = 0
    for _, l in ipairs(L.links) do if l.w * L.scale < L.min_t then L.clamped = L.clamped + 1 end end
    return true
  end) then return false end

  -- port helpers: bar top of a slot, and centre of the bar
  local function bar_y(n)
    if n.kind == "via" then return n.top end
    return n.top + head_height(n)
  end
  local function mid(n) return bar_y(n) + n.h / 2 end
  local function ins_of(n) return (n.kind == "via") and n.ins or n.fins end
  local function outs_of(n) return (n.kind == "via") and n.outs or n.fouts end

  -- 3. order: previous order, then barycenter sweeps + transpose
  local function stack(ci)
    local y = V.PAD_TOP
    for _, n in ipairs(cols[ci]) do n.top = y; y = y + n.slot + V.F_GAP end
  end
  local function bary(n, forward)
    local sw, sy = 0, 0
    for _, sg in ipairs(forward and ins_of(n) or outs_of(n)) do
      local o = forward and sg.a or sg.b
      sw = sw + sg.t; sy = sy + sg.t * mid(o)
    end
    return (sw > 0) and sy / sw or mid(n)
  end

  local function walk_columns(visit)
    local ci, index = work.column or 1, work.index or 1
    while ci <= ncol do
      local col = cols[ci]
      while index <= #col do
        if not take(1) then work.column, work.index = ci, index; return false end
        visit(col[index], ci, index)
        index = index + 1
      end
      ci, index = ci + 1, 1
    end
    work.column, work.index = nil, nil
    return true
  end

  -- Start with the remembered order and alternate the sweep direction.
  if not phase(function()
    local prev = us.auto_rank or {}
    local ci = work.column or 1
    while ci <= ncol do
      if not take(math.min(120, math.max(1, #cols[ci]))) then work.column = ci; return false end
      table.sort(cols[ci], function(a, b)
        local pa, pb = prev[a.key] or 1e9, prev[b.key] or 1e9
        if pa ~= pb then return pa < pb end
        return a.key < b.key
      end)
      stack(ci)
      ci = ci + 1
    end
    work.column = nil
    return true
  end) then return false end

  if not phase(function()
    if us.keep_layout then return true end
    local pass = work.pass or 1
    while pass <= 8 do
      local forward = pass % 2 == 1
      local step = forward and 1 or -1
      local ci = work.column or (forward and 2 or ncol - 1)
      local limit = forward and ncol or 1
      while (limit - ci) * step >= 0 do
        local col = cols[ci]
        if not take(math.min(120, math.max(1, #col))) then
          work.pass, work.column = pass, ci
          fraction = (pass - 1 + (forward and ci - 2 or ncol - 1 - ci) / math.max(1, ncol - 1)) / 8
          return false
        end
        for _, n in ipairs(col) do n.bc = bary(n, forward) end
        table.sort(col, function(a, b) if a.bc ~= b.bc then return a.bc < b.bc end return a.key < b.key end)
        stack(ci)
        ci = ci + step
      end
      pass, work.column = pass + 1, nil
    end
    work.pass = nil
    return true
  end) then return false end

  -- Preserve the summation order when a high-degree pair spans more than one update.
  local function cross(u, v)
    local cursor = work.cross
    if not cursor then
      if not take(1) then return end
      cursor = { side=1, a=1, b=1, count=0 }
      work.cross = cursor
    end
    while cursor.side <= 2 do
      local incoming = cursor.side == 1
      local lu = incoming and ins_of(u) or outs_of(u)
      local lv = incoming and ins_of(v) or outs_of(v)
      if #lv > 0 then
        for i = cursor.a, #lu do
          local a = lu[i]
          local ya = mid(incoming and a.a or a.b)
          for j = cursor.b, #lv do
            if not take(1) then cursor.a, cursor.b = i, j; return end
            local b = lv[j]
            if mid(incoming and b.a or b.b) < ya then cursor.count = cursor.count + math.min(a.t, b.t) end
          end
          cursor.b = 1
        end
      end
      cursor.side, cursor.a, cursor.b = cursor.side + 1, 1, 1
    end
    work.cross = nil
    return cursor.count
  end

  if not phase(function()
    if us.keep_layout then return true end
    local pass, ci, i = work.pass or 1, work.column or 1, work.index or 1
    while pass <= 4 do
      while ci <= ncol do
        local list = cols[ci]
        while i < #list do
          work.reverse_cost = work.reverse_cost or cross(list[i + 1], list[i])
          if work.reverse_cost == nil then work.pass, work.column, work.index = pass, ci, i; return false end
          local cost = cross(list[i], list[i + 1])
          if cost == nil then work.pass, work.column, work.index = pass, ci, i; return false end
          if work.reverse_cost + 0.01 < cost then
            list[i], list[i + 1] = list[i + 1], list[i]
            work.improved = true
          end
          work.reverse_cost, i = nil, i + 1
        end
        stack(ci)
        ci, i = ci + 1, 1
      end
      if not work.improved then break end
      work.improved, pass, ci = nil, pass + 1, 1
    end
    work.pass, work.column, work.index, work.improved = nil, nil, nil, nil
    return true
  end) then return false end

  local snap_tops = snap and snap.tops
  local function separate(list)
    for i = 2, #list do
      local lim = list[i - 1].top + list[i - 1].slot + V.F_GAP
      if list[i].top < lim then list[i].top = lim end
    end
  end
  -- Prefer complete saved coordinates. The fallback marks slot positions and
  -- gathers the segment lists shared by alignment and routing.
  if not phase(function()
    work.use_snap = type(snap_tops) == "table"
    if work.use_snap then
      for _, col in ipairs(cols) do
        for _, n in ipairs(col) do
          if snap_tops[n.key] == nil then work.use_snap = false; break end
        end
        if not work.use_snap then break end
      end
    end
    work.gaps, work.all = {}, {}
    for _, sg in ipairs(segs) do
      local ci = sg.a.ci
      local gap = work.gaps[ci] or {}
      gap[#gap + 1], work.gaps[ci] = sg, gap
    end
    if work.use_snap then
      for _, col in ipairs(cols) do
        for _, n in ipairs(col) do n.top = snap_tops[n.key] end
        separate(col)
      end
    else
      for _, col in ipairs(cols) do
        for i, n in ipairs(col) do n.pos = i; work.all[#work.all + 1] = n end
      end
    end
    return true
  end) then return false end

  if not phase(function()
    if work.use_snap then return true end
    work.marked = work.marked or {}
    local gap, i, j = work.column or 1, work.index or 1, work.other or 1
    while gap < ncol do
      if not work.conflicts then
        local inner, outer = {}, {}
        for _, sg in ipairs(work.gaps[gap] or {}) do
          local list = sg.a.kind == "via" and sg.b.kind == "via" and inner or outer
          list[#list + 1] = sg
        end
        work.conflicts = { inner=inner, outer=outer }
      end
      local inner, outer = work.conflicts.inner, work.conflicts.outer
      while i <= #outer do
        local a = outer[i]
        while j <= #inner do
          if not take(1) then
            work.column, work.index, work.other = gap, i, j
            fraction = (gap - 1 + (i - 1) / #outer) / math.max(1, ncol - 1)
            return false
          end
          local b = inner[j]
          if (a.a.pos - b.a.pos) * (a.b.pos - b.b.pos) < 0 then work.marked[a] = true; break end
          j = j + 1
        end
        i, j = i + 1, 1
      end
      work.conflicts = nil
      gap, i = gap + 1, 1
    end
    work.column, work.index, work.other = nil, nil, nil
    return true
  end) then return false end

  -- Brandes–Köpf alignment, followed by a depth-first block placement with a
  -- saved stack. An unset shift is equivalent to the original infinite bound.
  if not phase(function()
    if work.use_snap then return true end
    work.results = work.results or {}
    local all = work.all
    while #work.results < 4 do
      local orientation = #work.results + 1
      fraction = (orientation - 1) / 4
      local pred, hdir = orientation <= 2, orientation % 2 == 1 and 1 or -1
      if not work.aligning then
        work.aligning = { root={}, align={}, sink={}, shift={}, x={}, stack={}, init=1 }
      end
      local b = work.aligning
      local function mp(n) return hdir == 1 and n.pos or (#cols[n.ci] + 1 - n.pos) end
      local function at(ci, k)
        local list = cols[ci]
        return hdir == 1 and list[k] or list[#list + 1 - k]
      end
      while b.init <= #all do
        if not take(1) then return false end
        local n = all[b.init]
        b.root[n], b.align[n], b.sink[n] = n, n, n
        b.init = b.init + 1
      end
      local step, limit = pred and 1 or -1, pred and ncol or 1
      b.ci = b.ci or (pred and 2 or ncol - 1)
      while (limit - b.ci) * step >= 0 do
        local list = cols[b.ci]
        local k = b.k or 1
        while k <= #list do
          if not take(1) then b.k = k; return false end
          local v = at(b.ci, k)
          local nb, links = {}, pred and ins_of(v) or outs_of(v)
          for _, sg in ipairs(links) do nb[#nb + 1] = { n=pred and sg.a or sg.b, sg=sg } end
          if #nb > 0 then
            table.sort(nb, function(p1, p2) return mp(p1.n) < mp(p2.n) end)
            local d = #nb
            for _, m in ipairs({math.floor((d + 1) / 2), math.ceil((d + 1) / 2)}) do
              if b.align[v] == v then
                local u, sg = nb[m].n, nb[m].sg
                if not work.marked[sg] and (not b.r or b.r < mp(u)) then
                  b.align[u], b.root[v], b.align[v], b.r = v, b.root[u], b.root[u], mp(u)
                end
              end
            end
          end
          k = k + 1
        end
        b.ci, b.k, b.r = b.ci + step, nil, nil
      end
      b.block = b.block or 1
      while b.block <= #all or #b.stack > 0 do
        if not take(1) then return false end
        local frames = b.stack
        local frame = frames[#frames]
        if not frame then
          local n = all[b.block]
          b.block = b.block + 1
          if b.root[n] == n and b.x[n] == nil then
            b.x[n] = 0
            frames[1] = { v=n, w=n }
          end
        else
          local v, w = frame.v, frame.w
          local k = mp(w)
          local waiting = false
          if k > 1 then
            local pw = at(w.ci, k - 1)
            local u = b.root[pw]
            if b.x[u] == nil then
              b.x[u] = 0
              frames[#frames + 1] = { v=u, w=u }
              waiting = true
            else
              if b.sink[v] == v then b.sink[v] = b.sink[u] end
              local d = pw.slot / 2 + V.F_GAP + w.slot / 2
              if b.sink[v] ~= b.sink[u] then
                local t = b.sink[u]
                local shift = b.x[v] - b.x[u] - d
                b.shift[t] = b.shift[t] and math.min(b.shift[t], shift) or shift
              else
                b.x[v] = math.max(b.x[v], b.x[u] + d)
              end
            end
          end
          if not waiting then
            frame.w = b.align[w]
            if frame.w == v then frames[#frames] = nil end
          end
        end
      end
      b.out, b.out_index = b.out or {}, b.out_index or 1
      while b.out_index <= #all do
        if not take(1) then return false end
        local n = all[b.out_index]
        local root = b.root[n]
        local y = (b.x[root] + (b.shift[b.sink[root]] or 0)) * hdir
        b.out[n] = y
        local lo, hi = y - n.slot / 2, y + n.slot / 2
        b.lo, b.hi = math.min(b.lo or lo, lo), math.max(b.hi or hi, hi)
        b.out_index = b.out_index + 1
      end
      work.results[orientation] = { y=b.out, h=hdir, lo=b.lo or 0, hi=b.hi or 0 }
      work.aligning = nil
    end
    work.marked, work.all = nil, nil
    return true
  end) then return false end

  if not phase(function()
    if work.use_snap then return true end
    local results, best, width = work.results
    for _, r in ipairs(results) do
      if not width or r.hi - r.lo < width then best, width = r, r.hi - r.lo end
    end
    return walk_columns(function(n, ci, i)
      local values = {}
      for k, r in ipairs(results) do
        local offset = r.h == 1 and (best.lo - r.lo) or (best.hi - r.hi)
        values[k] = r.y[n] + offset
      end
      table.sort(values)
      n.top = snap_tops and snap_tops[n.key] or (values[2] + values[3]) / 2 - n.slot / 2
      local previous = cols[ci][i - 1]
      if previous then n.top = math.max(n.top, previous.top + previous.slot + V.F_GAP) end
    end)
  end) then return false end
  local function stack_ports(n, list, total, edge)
    local offset = (n.is_cell or n.kind == "via") and 0 or (n.h - total) / 2
    if edge == "y2" then offset = V.mining_input_offset(n, list, total, offset) end
    local y = n.y + offset
    for _, sg in ipairs(list) do
      local height = n.is_cell and sg.cell_band_h or sg.t
      sg[edge] = y + (height - sg.t) / 2
      y = y + height
    end
    return y
  end
  local function set_ports(n)
    n.y = bar_y(n)
    local o, i = outs_of(n), ins_of(n)
    table.sort(o, function(a, b) local ya, yb = mid(a.b), mid(b.b); if ya ~= yb then return ya < yb end return a.to < b.to end)
    table.sort(i, function(a, b)
      local ya, yb = mid(a.a), mid(b.a)
      if ya ~= yb then return ya < yb end
      return a.from < b.from
    end)
    n.stub_out_y = stack_ports(n, o, n.tout, "y1")
    n.stub_in_y = stack_ports(n, i, n.tin, "y2")
    if n.is_cell and n.return_fins then
      local y = n.stub_in_y
      for _, sg in ipairs(n.return_fins) do
        local height = sg.cell_band_h
        sg.y2 = y + (height - sg.t) / 2
        sg.route_target.target_y = y + height / 2
        y = y + height
      end
    end
  end

  if not phase(function()
    if not work.projected then
      -- The balanced alignment can leave large empty stretches between branches.
      -- Project it into the measured packed height, retaining order and all reserved
      -- slots. This fits the finished geometry, not just the sum of flow weights.
      if not us.keep_layout then
        local low,high=math.huge,-math.huge
        for _,col in ipairs(cols) do for _,n in ipairs(col) do
          low=math.min(low,n.top); high=math.max(high,n.top+n.slot)
        end end
        local available=math.max(viewport_room,packed({}, L.scale, function() return true end))
        if high-low>available+0.01 then
          for _,col in ipairs(cols) do
            local bottom=V.PAD_TOP
            for _,n in ipairs(col) do
              local desired=V.PAD_TOP+(n.top-low)/math.max(1,high-low-n.slot)*math.max(0,available-n.slot)
              n.top=math.max(bottom,desired)
              bottom=n.top+n.slot+V.F_GAP
            end
            bottom=V.PAD_TOP+available
            for j=#col,1,-1 do
              local n=col[j]
              n.top=math.min(n.top,bottom-n.slot)
              bottom=n.top-V.F_GAP
            end
          end
        end
      end
      work.projected = true
      work.results = nil
    end
    return walk_columns(set_ports)
  end) then return false end

  if not phase(function()
    if not work.centered then
      -- Center the finished bounds when they fit. Retain live positions after the
      -- first layout; graphs that exceed the viewport start at the readable top.
      local miny,maxy = math.huge,-math.huge
      for _,col in ipairs(cols) do for _,n in ipairs(col) do
        miny=math.min(miny,n.top); maxy=math.max(maxy,n.top+n.slot)
      end end
      local dy=us.keep_layout and math.max(0,V.PAD_TOP-miny)
        or V.PAD_TOP-miny+math.max(0,(viewport_room-(maxy-miny))/2)
      local H = 0
      for ci = 1, ncol do
        for _, n in ipairs(cols[ci]) do
          n.top = n.top + dy
          n.y = bar_y(n)
          if n.top + n.slot > H then H = n.top + n.slot end
        end
      end

      -- 5. final port positions after balancing the columns
      if L.has_mining then H = V.pack_mining(cols, L.nodes, V.PAD_TOP, V.F_GAP) end
      work.H, work.centered = H, true
    end
    return walk_columns(set_ports)
  end) then return false end

  -- 6. Reserve room for rounded bends that would otherwise be too steep at
  -- the normal column spacing, including curves mode.
  local metro = us.lines == "metro"
  work.gap_need = work.gap_need or {}
  local gap_need = work.gap_need
  local clearance = V.STUB + 8
  work.packed_gaps = work.packed_gaps or {}
  local packed_gaps = work.packed_gaps
  local last_width = col_widths[ncol] or V.NODE_W
  local right_pad = header_w + 8 - last_width
  local avail = W - V.PAD_L - right_pad
  for _, width in ipairs(col_widths) do avail = avail - width end
  local default_gap = ncol > 1 and math.max(MIN_GAP, math.min(MAX_GAP, avail / (ncol - 1))) or MIN_GAP

  local gap_segs = work.gaps
  local function pack_gap(gap)
    if not sliced then return pack_tracks(gap.bends) end
    if not gap.tracks then
      table.sort(gap.bends, function(a, b)
        if a.y1 ~= b.y1 then return a.y1 < b.y1 end
        if a.y2 ~= b.y2 then return a.y2 < b.y2 end
        if a.from ~= b.from then return a.from < b.from end
        return a.to < b.to
      end)
      gap.tracks, gap.bend = {}, 1
    end
    local tracks = gap.tracks
    while gap.bend <= #gap.bends do
      local sg = gap.bends[gap.bend]
      local top, bottom = math.min(sg.y1, sg.y2), math.max(sg.y1, sg.y2) + sg.t
      local track, entry = gap.track or 1, gap.entry or 1
      while tracks[track] do
        local occupants = tracks[track].segments
        while entry <= #occupants do
          if not take(1) then gap.track, gap.entry = track, entry; return end
          local other = occupants[entry]
          if top < other.bottom + 2 and bottom + 2 > other.top then break end
          entry = entry + 1
        end
        if entry > #occupants then break end
        track, entry = track + 1, 1
      end
      local slot = tracks[track]
      if not slot then slot = { width=0, segments={} }; tracks[track] = slot end
      slot.width = math.max(slot.width, sg.t)
      slot.segments[#slot.segments + 1] = { segment=sg, top=top, bottom=bottom }
      gap.track, gap.entry, gap.bend = nil, nil, gap.bend + 1
    end
    local width = 0
    for _, track in ipairs(tracks) do width = width + track.width + 6 end
    return tracks, width
  end

  if not phase(function()
    local ci = work.column or 1
    while ci < ncol do
      local band = header_w - col_widths[ci]
      local width = default_gap - band
      local gap = work.preparing_gap or { index=1, need=0, radius=0, curve_width=0, bends={} }
      work.preparing_gap = gap
      local list = gap_segs[ci] or {}
      while gap.index <= #list do
        if not take(2) then
          work.column = ci
          fraction = (ci - 1 + 0.5 * (gap.index - 1) / #list) / math.max(1, ncol - 1)
          return false
        end
        local sg = list[gap.index]
        local drop = math.abs(sg.y2 - sg.y1)
        if not sg.link.mining and Geometry.steep(width, drop, sg.t, metro) then
          sg.ortho = Geometry.bend(sg.t, drop, math.huge)
          if sg.ortho then
            gap.need = gap.need + sg.t + 6
            gap.radius = math.max(gap.radius, sg.ortho.R)
            if wide then gap.bends[#gap.bends + 1] = sg end
          end
        else
          gap.curve_width = math.max(gap.curve_width, Geometry.curve_width(drop, sg.t, metro))
        end
        gap.index = gap.index + 1
      end
      local need = gap.need
      if wide then
        local slots, packed_width = pack_gap(gap)
        if not slots then
          work.column = ci
          fraction = (ci - 0.5 + 0.5 * (gap.bend - 1) / #gap.bends) / math.max(1, ncol - 1)
          return false
        end
        packed_gaps[ci], need = {slots=slots, radius=gap.radius}, packed_width
      end
      local tracks = need > 0 and need + 2 * (gap.radius + clearance) or 0
      gap_need[ci] = math.ceil(math.max(MIN_GAP + V.NODE_W - col_widths[ci], band + math.max(gap.curve_width, tracks)))
      work.preparing_gap = nil
      ci = ci + 1
    end
    work.column = nil
    local sum = 0
    for ci = 1, ncol - 1 do sum = sum + gap_need[ci] end
    local slack = 0
    for ci = 1, ncol - 1 do slack = slack + math.max(0, default_gap - gap_need[ci]) end
    local fill = slack > 0 and math.min(1, math.max(0, (avail - sum) / slack)) or 0
    local x = V.PAD_L
    if ncol == 1 then x = math.max(V.PAD_L,math.floor((W-header_w)/2)) end
    if us.keep_layout then x=us.layout_snapshot.col_x[1] or x end
    L.col_x = {}
    for ci = 1, ncol do
      L.col_x[ci] = math.floor(x + 0.5)
      for _, n in ipairs(cols[ci]) do n.x = L.col_x[ci] end
      if ci < ncol then
        local gap = gap_need[ci] + fill * math.max(0, default_gap - gap_need[ci])
        x = math.floor(L.col_x[ci] + col_widths[ci] + gap + 0.5)
        if us.keep_layout then
          x = math.max(us.layout_snapshot.col_x[ci + 1] or x,
            math.floor(L.col_x[ci] + col_widths[ci] + gap_need[ci] + 0.5))
        end
      end
    end
    L.content_w = x + last_width + right_pad
    if ncol>1 and not us.keep_layout and L.content_w<W then
      local dx=math.floor((W-L.content_w)/2)
      for ci,col in ipairs(cols) do
        L.col_x[ci]=L.col_x[ci]+dx
        for _,n in ipairs(col) do n.x=L.col_x[ci] end
      end
      L.content_w=L.content_w+dx
    end
    L.content_w=math.max(W,L.content_w)
    return true
  end) then return false end

  -- Final routing assigns each gap from the same packed tracks as the
  -- synchronous path. The compatible narrow path also keeps its track ordering.
  if not phase(function()
    local ci = work.column or 1
    while ci < ncol do
      local list = gap_segs[ci]
      if list then
        if not take(math.min(180, math.max(1, #list))) then work.column = ci; return false end
        local x0, x1 = L.col_x[ci] + header_w, L.col_x[ci + 1]
        local tracks = {}
        for _, sg in ipairs(list) do
          -- Stay level throughout the header band; all turns happen beyond labels.
          sg.route, sg.curve_x0, sg.cx0, sg.cx1 = "late", x0, x0, x1
          if sg.ortho and not wide then tracks[#tracks + 1] = sg end
        end
        if wide then
          local packed = packed_gaps[ci]
          local xv = x0 + clearance + packed.radius
          for _, track in ipairs(packed.slots) do
            for _, entry in ipairs(track.segments) do entry.segment.ortho.xv = xv end
            xv = xv + track.width + 6
          end
        end
        -- downward runs on the left, ordered so corners nest instead of crossing
        table.sort(tracks, function(a, b)
          local da, db = a.y2 - a.y1, b.y2 - b.y1
          if (da > 0) ~= (db > 0) then return da > 0 end
          if da > 0 then return a.y1 > b.y1 end
          return a.y1 < b.y1
        end)
        -- a route's departure leg (at its source height, x0 → corner) must not lie on another
        -- route's arrival leg (corner → x1) when their heights overlap: the one that leaves
        -- has to turn before the other one comes in
        local placed = {}
        local function yover(a0, a1, b0, b1) return math.min(a1, b1) - math.max(a0, b0) > 0.5 end
        local xv = x0 + clearance
        for _, sg in ipairs(tracks) do
          local R, t = sg.ortho.R, sg.t
          local first = math.max(xv, x0 + clearance + R)
          local last = x1 - clearance - t - R
          local lo, hi = first, last
          for _, p in ipairs(placed) do
            if yover(sg.y1, sg.y1 + t, p.y2, p.y2 + p.t) then
              hi = math.min(hi, p.ortho.xv + p.t + p.ortho.R + R)       -- turn before p arrives
            end
            if yover(sg.y2, sg.y2 + t, p.y1, p.y1 + p.t) then
              lo = math.max(lo, p.ortho.xv - p.ortho.R - t - R)          -- arrive after p left
            end
          end
          if lo > hi then lo = first end -- keep a dedicated track even when legs must cross
          if lo <= last then
            sg.ortho.xv = lo
            xv = lo + t + 6
            placed[#placed + 1] = sg
          else
            sg.ortho = nil
          end
        end
      end
      ci = ci + 1
    end
    work.column = nil
    return true
  end) then return false end

  if not phase(function()
    if not work.visible_geometry then
      -- 8. hand the drawer real nodes + segments (vias stay invisible)
      local real = {}
      for ci = 1, ncol do
        real[ci] = {}
        for _, n in ipairs(cols[ci]) do if n.kind ~= "via" then table.insert(real[ci], n) end end
      end
      L.cols = real
      for _, sg in ipairs(segs) do
        sg.via_from = sg.a.kind == "via"
        sg.src = sg.link.a
      end
      L.segments = segs
      L.label_above = true
      L.label_w = {}
      for ci = 1, ncol do
        L.label_w[ci] = header_w - 8
      end
      L.lane_list = {}
      -- ribbons that cross inside a gap get different colours (contrast mode only)
      L.extra_pairs = {}
      work.visible_geometry = true
    end
    if us.color_mode == "contrast" then
      local ci, i, j = work.column or 1, work.index or 1, work.other or 2
      while ci < ncol do
        local list = gap_segs[ci] or {}
        while i < #list do
          while j <= #list do
            if not take(1) then work.column, work.index, work.other = ci, i, j; return false end
            local a, b = list[i], list[j]
            if (a.y1 - b.y1) * (a.y2 - b.y2) < 0 then
              L.extra_pairs[#L.extra_pairs + 1] = { a.link.a, b.link.a }
            end
            j = j + 1
          end
          i, j = i + 1, i + 2
        end
        ci, i, j = ci + 1, 1, 2
      end
    end
    work.column, work.index, work.other = nil, nil, nil
    return true
  end) then return false end

  if not phase(function()
    local ci, i, j = work.column or 1, work.index or 1, work.other or 2
    local total = work.total or 0
    while ci <= ncol do
      local list = cols[ci]
      while i < #list do
        while j <= math.min(#list, i + 12) do
          local cost = cross(list[i], list[j])
          if cost == nil then work.column, work.index, work.other, work.total = ci, i, j, total; return false end
          total, j = total + cost, j + 1
        end
        i, j = i + 1, i + 2
      end
      ci, i, j = ci + 1, 1, 2
    end
    V.assign_colors(L, us)
    for _, sg in ipairs(segs) do sg.color = (sg.link.mining and sg.link.b or sg.link.a).color end
    L.crossing_cost = total
    us.auto_rank = {}
    for _, col in ipairs(cols) do for _, n in ipairs(col) do us.auto_rank[n.key] = n.top end end
    local H = work.H
    L.order, L.lane_order, L.sub_order = {}, {}, {}
    L.H = H
    L.content_h = math.floor(H + V.PAD_BOTTOM + 0.5)
    return true
  end) then return false end

  if sliced then return true end
end

return V
