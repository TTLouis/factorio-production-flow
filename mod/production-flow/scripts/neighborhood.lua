-- Immediate materials -> selected item -> uses, for the Balance inspector.
local Loc = require("scripts.locale")
local N = {}
N.MAX_DEPTH = 6 -- room for enrichment, molten metal and ingots in modded chains
N.MAX_COLUMN_NODES = 8 -- eight minimum-height slots fit the standard inspector
local EPS = 1e-4
local MIN_BEND_GAP = 48

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys)
  return keys
end

local function flow_kind(node)
  return node.flow_kind or (node.transport and node.transport.material:match("^(%a+)/")) or node.kind
end

local function fold_columns(nodes, links, center)
  local columns, rates, folded = {}, {}, {}
  local ids = sorted_keys(links)
  for _, id in ipairs(ids) do
    local l = links[id]
    local key = l.from == center.key and l.to or l.from
    rates[key] = (rates[key] or 0) + l.rate
  end
  for key in pairs(rates) do
    local n = nodes[key]
    local tier = n.neighborhood_tier
    columns[tier] = columns[tier] or {}
    columns[tier][#columns[tier] + 1] = n
  end
  for _, tier in ipairs(sorted_keys(columns)) do
    local col = columns[tier]
    if #col > N.MAX_COLUMN_NODES then
      table.sort(col, function(a, b)
        if rates[a.key] ~= rates[b.key] then return rates[a.key] > rates[b.key] end
        return a.key < b.key
      end)
      local key = "folded/" .. tier
      local is_use = tier > center.neighborhood_tier
      local n = { key = key, kind = "folded", neighborhood_tier = tier, loops = {}, prod = 0, cons = 0,
        sprite = "utility/expand_dots", folded_members = {}, folded_rate = 0,
        flow_kind = flow_kind(is_use and center or col[N.MAX_COLUMN_NODES]),
        caption = Loc("inspector-folded-count", #col - N.MAX_COLUMN_NODES + 1) }
      for i = N.MAX_COLUMN_NODES, #col do
        local member = col[i]
        local rate = rates[member.key]
        local member_kind = flow_kind(member)
        n.folded_members[#n.folded_members + 1] = { key = member.group_key, graph_key = member.key,
          kind = member.kind, flow_kind = is_use and center.kind or member_kind,
          rate = rate, transport = member.transport, context = member.context,
          mining_target = member.mining_source and member.group_key }
        n.folded_rate = n.folded_rate + rate
        if not is_use and n.flow_kind ~= member_kind then n.flow_kind = "mixed" end
        folded[member.key] = key
        nodes[member.key] = nil
      end
      nodes[key] = n
    end
  end
  if not next(folded) then return links end

  -- Retain each connection between columns, even when both ends were folded.
  local merged = {}
  for _, id in ipairs(ids) do
    local l = links[id]
    local from, to = folded[l.from], folded[l.to]
    if from or to then
      from, to = from or l.from, to or l.to
      local key = from .. ">" .. to
      local edge = merged[key]
      if not edge then
        edge = { from = from, to = to, rate = 0, accounted_rate = 0, fluid_rate = 0, details = {} }
        merged[key] = edge
      end
      edge.rate = edge.rate + l.rate
      if not l.transport then edge.accounted_rate = edge.accounted_rate + l.rate end
      if l.flow_kind == "fluid" then edge.fluid_rate = edge.fluid_rate + l.rate end
      edge.note = edge.note or l.note
      for _, detail in ipairs(l.details) do edge.details[#edge.details + 1] = detail end
    else
      merged[id] = l
    end
  end
  for _, n in pairs(nodes) do
    for _, c in ipairs(n.contrib or {}) do
      local via, seen = {}, {}
      for _, source in ipairs(c.via) do
        local key = folded[source] or source
        if not seen[key] then via[#via + 1], seen[key] = key, true end
      end
      c.via = via
    end
  end
  return merged
end

function N.build(nodes, links, model, focus, depth)
  depth = math.max(1, math.min(N.MAX_DEPTH, depth or 1))
  local nn, nl = {}, {}
  local function copy(key, distance)
    local alias = distance == 0 and key or key .. (distance == -1 and "#use"
      or distance == 1 and "#input" or "#input" .. distance)
    if nn[alias] then return nn[alias] end
    local original, out = nodes[key], {}
    if original then for k, v in pairs(original) do out[k] = v end end
    local rates = model.residuals[key] or {}
    out.key, out.kind, out.group_key = alias, key:match("^(%a+)/"), key
    out.prod, out.cons = rates.prod or out.prod or 0, rates.cons or out.cons or 0
    out.loops, out.contrib, out.neighborhood_tier = {}, {}, depth - distance
    nn[alias] = out
    return out
  end
  local function link(from, to, original, share, note)
    local rate = original.rate * share
    if rate <= 0 then return end
    local id = from.key .. ">" .. to.key
    local edge = nl[id]
    if not edge then
      edge = { from = from.key, to = to.key, rate = 0, details = {},
        flow_kind = flow_kind(from.kind == "recipe" and to or from) }
      nl[id] = edge
    end
    edge.rate = edge.rate + rate
    edge.note = note or edge.note
    edge.transport = original.transport
    for _, detail in ipairs(original.details or {}) do
      local scaled = {}
      for k, v in pairs(detail) do scaled[k] = v end
      scaled.rate = detail.rate * share
      edge.details[#edge.details + 1] = scaled
    end
  end
  local in_links, out_links = {}, {}
  for _, id in ipairs(sorted_keys(links)) do
    local l = links[id]
    local il = in_links[l.to]
    if not il then il = {}; in_links[l.to] = il end
    il[#il + 1] = l
    local ol = out_links[l.from]
    if not ol then ol = {}; out_links[l.from] = ol end
    ol[#ol + 1] = l
  end
  local visited = {}
  local function inputs(key, distance)
    local target = copy(key, distance)
    if distance >= depth or visited[target.key] then return target end
    visited[target.key] = true
    local via_map = {}
    for _, l in ipairs(in_links[key] or {}) do
      local via = {}
      if nodes[l.from].kind == "recipe" then
        -- Rates are net of catalysts. Use the raw output units per second as
        -- weights, including fluids, since there is no item-to-fluid conversion.
        local total = 0
        for _, product in ipairs(out_links[l.from] or {}) do total = total + product.rate end
        if total > 0 and l.rate > 0 then
          local share = l.rate / total
          for _, ingredient in ipairs(in_links[l.from] or {}) do
            if ingredient.rate > EPS then
              local input = inputs(ingredient.from, distance + 1)
              link(input, target, ingredient, share, Loc("shared-recipe-input"))
              via[#via + 1] = input.key
            end
          end
        end
      elseif l.rate > EPS then
        local input = inputs(l.from, distance + 1)
        link(input, target, l, 1)
        via[#via + 1] = input.key
      end
      via_map[l.from] = via
    end
    for _, contribution in ipairs(nodes[key] and nodes[key].contrib or {}) do
      local via = {}
      for _, source in ipairs(contribution.via) do
        for _, alias in ipairs(via_map[source] or {}) do via[#via + 1] = alias end
      end
      target.contrib[#target.contrib + 1] = { rate = contribution.rate, via = via }
    end
    return target
  end
  local center = inputs(focus, 0)
  for _, l in ipairs(out_links[focus] or {}) do
    if l.rate > EPS then
      local use = copy(l.to, -1)
      link(center, use, l, 1)
      use.selected_usage = (use.selected_usage or 0) + l.rate
      use.selected_material = focus
      if use.kind == "recipe" then
        local outputs = {}
        for _, product in ipairs(out_links[l.to] or {}) do
          outputs[#outputs + 1] = product.to
        end
        table.sort(outputs)
        for i, key in ipairs(outputs) do
          local kind, name = key:match("^(%a+)/(.+)$")
          local proto = prototypes[kind] and prototypes[kind][name]
          outputs[i] = proto and proto.localised_name or name
        end
        use.context = Loc("multi-output-products", Loc.join_list(outputs, ", "))
      end
    end
  end
  return nn, fold_columns(nn, nl, center)
end

function N.layout(L, us, W, viewH, V)
  local top = V.PAD_TOP + 16 -- Reserve both lines of the selected-material Uses heading.
  local available = math.max(100, viewH - top - V.PAD_BOTTOM)
  -- Solve against complete node/port/header bounds, including minimum ribbons.
  -- Fixed icon and text sizes are the lower bound; oversized graphs scroll.
  local function packed(scale)
    local highest = 0
    for _, col in ipairs(L.cols) do
      local height = 0
      for _, n in ipairs(col) do
        local tin = n.w_stub_in > 0 and math.max(L.min_t, n.w_stub_in*scale) or 0
        local tout = n.w_stub_out > 0 and math.max(L.min_t, n.w_stub_out*scale) or 0
        for _, l in ipairs(n.ins) do tin=tin+math.max(L.min_t,l.w*scale) end
        for _, l in ipairs(n.outs) do tout=tout+math.max(L.min_t,l.w*scale) end
        height=height+V.NODE_HEAD+math.max(V.F_BAR_MIN,n.wvalue*scale,tin,tout)+V.F_GAP
      end
      highest=math.max(highest,height-V.F_GAP)
    end
    return highest
  end
  local max_weight = 0
  for _, n in pairs(L.nodes) do max_weight=math.max(max_weight,n.wvalue) end
  local lo, hi = 0, max_weight > 0 and 140/max_weight or 1
  local target = math.max(available, packed(0))
  for _=1,32 do
    local mid=(lo+hi)/2
    if packed(mid)<=target+0.01 then lo=mid else hi=mid end
  end
  L.fit = lo
  L.scale = us.keep_layout and us.layout_snapshot.scale or lo*(us.zoom or 1)
  for _, l in ipairs(L.links) do l.t = math.max(L.min_t, l.w * L.scale) end
  local heights, H = {}, available
  for ci, col in ipairs(L.cols) do
    table.sort(col, function(a, b)
      if (a.kind == "folded") ~= (b.kind == "folded") then return b.kind == "folded" end
      local pa, pb = (us.auto_rank or {})[a.key] or math.huge, (us.auto_rank or {})[b.key] or math.huge
      if pa ~= pb then return pa < pb end
      return a.key < b.key
    end)
    local h = 0
    for _, n in ipairs(col) do
      local tin = n.w_stub_in > 0 and math.max(L.min_t, n.w_stub_in * L.scale) or 0
      local tout = n.w_stub_out > 0 and math.max(L.min_t, n.w_stub_out * L.scale) or 0
      n.t_stub_in, n.t_stub_out = tin, tout
      for _, l in ipairs(n.ins) do tin = tin + l.t end
      for _, l in ipairs(n.outs) do tout = tout + l.t end
      n.tin, n.tout = tin, tout
      n.h = math.max(V.F_BAR_MIN, n.wvalue * L.scale, tin, tout)
      n.icon_above, n.slot = true, V.NODE_HEAD + n.h
      h = h + n.slot + V.F_GAP
    end
    heights[ci] = math.max(0, h - V.F_GAP)
    H = math.max(H, heights[ci])
  end
  if us.keep_layout and us.layout_snapshot.neighborhood_height then
    H=math.max(H,us.layout_snapshot.neighborhood_height)
  end
  local right_label = math.min(148, math.max(80, math.floor(W * 0.22)))
  L.center_ci = L.nodes[us.focus].ci
  W = math.max(W, 2 * (right_label + 12 + MIN_BEND_GAP + 8) + V.NODE_W)
  L.col_x = { 24, math.floor(W / 2 - V.NODE_W / 2), W - right_label - 12 }
  if #L.cols > 3 then
    W = math.max(W, (#L.cols - 1) * (V.HEADER_W + 48) + V.HEADER_W + 24)
    L.col_x = {}
    for ci = 1, #L.cols do L.col_x[ci] = 24 + (ci - 1) * (W - V.HEADER_W - 24) / (#L.cols - 1) end
  end
  L.label_above, L.label_w = true, {}
  for ci, col in ipairs(L.cols) do
    local y = top + (H - heights[ci]) / 2
    if us.keep_layout then y=top end
    L.label_w[ci] = ci < #L.cols and math.min(V.HEADER_W - 8,
      L.col_x[ci + 1] - L.col_x[ci] - MIN_BEND_GAP - 8) or right_label
    for _, n in ipairs(col) do
      if us.keep_layout and us.layout_snapshot.tops[n.key] then
        y=math.max(y,us.layout_snapshot.tops[n.key])
      end
      n.x, n.top, n.y = L.col_x[ci], y, y + V.NODE_HEAD
      H=math.max(H,n.top+n.slot-top)
      y = y + n.slot + V.F_GAP
    end
  end
  if L.has_mining then
    H = math.max(H, V.pack_mining(L.cols, L.nodes, top, V.F_GAP) - top)
  end
  for _, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      table.sort(n.ins, function(a, b)
        local ay = a.a.y + (n.has_mining and a.a.h / 2 or 0)
        local by = b.a.y + (n.has_mining and b.a.h / 2 or 0)
        if ay ~= by then return ay < by end
        return a.from < b.from
      end)
      table.sort(n.outs, function(a, b) return a.b.y == b.b.y and a.to < b.to or a.b.y < b.b.y end)
      local off = V.mining_input_offset(n, n.ins, n.tin, (n.h - n.tin) / 2)
      for _, l in ipairs(n.ins) do l.y2 = n.y + off; off = off + l.t end
      n.stub_in_y = n.y + off
      off = (n.h - n.tout) / 2
      for _, l in ipairs(n.outs) do l.y1 = n.y + off; off = off + l.t end
      n.stub_out_y = n.y + off
    end
  end
  L.H = top + H - V.PAD_TOP
  L.neighborhood_height = H
  V.route(L, us, true); V.assign_colors(L, us)
  us.auto_rank = {}
  for _, n in pairs(L.nodes) do us.auto_rank[n.key] = n.top end
  L.order, L.lane_order, L.sub_order, L.lane_list = {}, {}, {}, {}
  L.content_w, L.content_h, L.clamped = W, math.ceil(V.PAD_TOP + L.H + V.PAD_BOTTOM), 0
end

return N
