-- Factorio-style tooltip cards for exported images: their contents, their look
-- and the two layouts that use them. "cards" puts them on the chart in place of
-- the bars, "tier_legend" lists them under the tier they belong to.
--
-- Contents are plain data, so a job can keep them while names are translated.
-- Layouts read the finished chart and return new tables; they never change it.
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")
local View = require("scripts.view")
local Geometry = require("scripts.ribbon_geometry")
local RecipeDetails = require("scripts.recipe_details")
local Sampler = require("scripts.sampler")
local palette = require("shared.palette")

local Themes = require("shared.export_themes")

local Cards = {}

local TITLE_H, ROW_H, SUB_H, NOTE_H, LINE_H, FOOT = 24, 20, 18, 16, 7, 6
local PAD, ICON = 8, 16
local TITLE, BODY, SMALL = 13, 12, 11
Cards.RECIPE_W, Cards.MATERIAL_W = { 240, 340 }, { 164, 240 }

function Cards.header_color(index, theme)
  return Themes.header_color(theme or Themes.resolve(), index)
end

local function node_color(n) return n.color or n.ginfo and n.ginfo.color or palette.GREY end
local function top_of(n) return n.top or n.y end

---------------------------------------------------------------------------
-- contents
---------------------------------------------------------------------------
local function number(x)
  return (string.format("%.2f", x):gsub("0+$", ""):gsub("%.$", ""))
end

local function material_name(key) return SK.chart.name({ key = key }) end

-- "1", "1–3" or "0.7% 1", as the game's own recipe tooltip words a product.
local function product_amount(product)
  local extra = product.extra_count_fraction or 0
  local text = product.amount and number(product.amount + extra)
    or number((product.amount_min or 0) + extra) .. "–" .. number((product.amount_max or 0) + extra)
  local chance = product.independent_probability or product.probability or 1
  if product.shared_probability then chance = chance * (product.shared_probability.max - product.shared_probability.min) end
  if chance < 1 then text = string.format("%.3g", chance * 100) .. "% " .. text end
  return text .. " ×"
end

local function crafts_of(L, name)
  local rate = L.details and L.details.rates and L.details.rates[name]
  if rate and rate.normal + rate.bonus > 1e-9 then return rate.normal, rate end
  return nil, rate
end

local function machine_rows(rows, L, name)
  local groups = L.details and RecipeDetails.machine_groups(L.details, name) or {}
  if #groups > 0 then
    for _, group in ipairs(groups) do
      local entity = prototypes.entity[group.name]
      local caption = entity and entity.localised_name or group.name
      if group.quality ~= "normal" then
        local quality = prototypes.quality and prototypes.quality[group.quality]
        caption = Loc("export-card-quality", caption, quality and quality.localised_name or group.quality)
      end
      rows[#rows + 1] = { k = "item", icon = "entity/" .. group.name, amount = string.format("%d ×", group.count), name = caption,
        note = Loc("export-card-speed", number(group.speed)) }
    end
  else
    for _, crafter in ipairs(RecipeDetails.crafters(name)) do
      rows[#rows + 1] = { k = "item", icon = "entity/" .. crafter.name, name = crafter.localised_name or crafter.name }
    end
  end
end

-- The vanilla recipe tooltip's order: ingredients, crafting time, products, machines.
local function recipe_block(L, name, color)
  local recipe, prototype = storage.graph.recipes[name], prototypes.recipe[name]
  local rows, fmt = {}, SK.chart.format
  local crafts, rate = crafts_of(L, name)
  local group = prototype and prototype.group and prototype.group.localised_name
  local sub = {}
  if crafts then
    if L.details.capacity then sub[1] = Loc("cells-mode-capacity") end
    sub[#sub + 1] = Loc.join(fmt(crafts), " ", Loc("sankey-crafts-s"))
  end
  sub[#sub + 1] = group
  if #sub > 0 then rows[1] = { k = "sub", text = Loc.join_list(sub, " · ") } end
  local function side(heading, parts, input, products)
    if #parts == 0 then return end
    rows[#rows + 1] = { k = "head", text = heading }
    for i, part in ipairs(parts) do
      local flow = rate and RecipeDetails.rate_of(rate, part, input)
      rows[#rows + 1] = { k = "item", icon = part.key, name = material_name(part.key),
        amount = products and products[i] and product_amount(products[i]) or number(part.amount) .. " ×",
        note = flow and flow > 1e-9 and Loc("recipe-details-rate", fmt(flow)) or nil }
    end
  end
  side(Loc("export-card-ingredients"), recipe.ingredients, true)
  rows[#rows + 1] = { k = "item", icon = "utility/clock", name = Loc("export-card-crafting-time", number(recipe.energy)) }
  local products = {}
  for _, product in pairs(prototype and prototype.products or {}) do
    if product.type == "item" or product.type == "fluid" then products[#products + 1] = product end
  end
  side(Loc("export-card-products"), recipe.products, false, products)
  local machines = {}
  machine_rows(machines, L, name)
  if #machines > 0 then
    rows[#rows + 1] = { k = "head", text = Loc("export-card-made-in"), line = true }
    for _, row in ipairs(machines) do rows[#rows + 1] = row end
  end
  return { kind = "recipe", recipe = name, color = color,
    title = Loc("export-card-recipe", SK.chart.name({ key = "recipe/" .. name })), rows = rows }
end

local function signed(x, scale)
  if math.abs(x) <= math.max(1e-3, scale * 0.0005) then return "0" end
  return x > 0 and Loc.join("+", SK.chart.format(x)) or SK.chart.format(x)
end

local function amount(x) return x > 1e-9 and SK.chart.format(x) or "0" end

local function net_text(n, stock)
  if n.transport or n.mining or n.kind ~= "item" and n.kind ~= "fluid" and n.kind ~= "group" then return end
  local made, used = n.prod or 0, n.cons or 0
  local net = signed(made - used, math.max(made, used))
  local held = n.kind ~= "group" and stock[n.group_key or SK.chart.base_key(n.key)]
  return held and Loc("export-card-net-stock", net, SK.chart.format(held)) or Loc("export-card-net", net)
end

local function material_members(rows, n)
  for _, member in ipairs(n.folded_members or {}) do
    local key = member.key or SK.chart.base_key(member.graph_key)
    rows[#rows + 1] = { k = "item", icon = key, name = material_name(key),
      note = Loc("recipe-details-rate", SK.chart.format(member.rate)) }
  end
  if n.kind == "group" then
    for _, key in ipairs(n.members or {}) do
      rows[#rows + 1] = { k = "item", icon = SK.chart.base_key(key), name = material_name(key) }
    end
  end
end

local function material_block(L, us, n, stock)
  -- Balance's uses are rated by how much of the selected material they take.
  local icon = SK.chart.usage(us, n) and us.focus or SK.chart.sprite(n)
  local rows = { { k = "value", icon = icon, text = SK.chart.rate(L, us, n) } }
  local net = net_text(n, stock)
  if net then
    rows[#rows + 1] = { k = "note", text = Loc("export-card-made-used", amount(n.prod or 0), amount(n.cons or 0)) }
    rows[#rows + 1] = { k = "note", text = net }
  end
  material_members(rows, n)
  return { kind = "material", color = node_color(n), title = SK.chart.name(n), rows = rows }
end

local function cell_block(n)
  local rows = { { k = "value", icon = SK.chart.sprite(n), text = n.rate_line or n.context or "" } }
  local function side(heading, segments, inputs)
    if #segments == 0 then return end
    rows[#rows + 1] = { k = "head", text = heading, line = true }
    for _, segment in ipairs(segments) do
      local other = inputs and segment.link.a or segment.link.b
      rows[#rows + 1] = { k = "item", icon = SK.chart.sprite(other), name = SK.chart.name(other),
        note = Loc("recipe-details-rate", SK.chart.format(segment.link.rate)) }
    end
  end
  side(Loc("cells-inputs"), SK.chart.cell_inputs(n), true)
  side(Loc("cells-outputs"), n.fouts, false)
  return { kind = "cell", color = node_color(n), title = n.cell_name or SK.chart.name(n), rows = rows }
end

-- A recipe with one product has no bar of its own: the chart draws it as the
-- ribbon into that product. Its card therefore belongs to the product's node.
local function node_recipes(L, n)
  local known, found, seen = storage.graph and storage.graph.recipes or {}, {}, {}
  local function add(key)
    local name = key and key:match("^recipe/([^#]+)")
    if name and known[name] and not seen[name] then
      seen[name] = true
      found[#found + 1] = name
    end
  end
  if n.is_cell or n.mining or n.transport then return found end
  if n.kind == "recipe" then
    add(n.key)
    return found
  end
  for _, link in ipairs(n.ins or {}) do
    if link.a.kind ~= "recipe" then
      for _, detail in ipairs(link.details or {}) do add(detail.recipe) end
    end
  end
  for _, contribution in ipairs(n.contrib or {}) do
    if contribution.recipe and #contribution.via == 0 then add(contribution.recipe) end
  end
  local base, made = n.group_key or n.base or SK.chart.base_key(n.key), {}
  for _, name in ipairs(found) do
    local _, rate = crafts_of(L, name)
    made[name] = 0
    for _, part in ipairs(rate and known[name].products or {}) do
      if part.key == base or n.kind == "group" then made[name] = made[name] + RecipeDetails.rate_of(rate, part, false) end
    end
  end
  table.sort(found, function(a, b)
    if made[a] ~= made[b] then return made[a] > made[b] end
    return a < b
  end)
  return found
end

local function stock_of(us)
  local stock = {}
  -- A cell's chart covers part of a surface, so the surface's stock would mislead.
  if us.is_cell_chart then return stock end
  for _, kind in ipairs({ "item", "fluid" }) do
    if Sampler.stock_known(us.sidx, kind) then
      for key, entry in pairs(Sampler.stock(us.sidx, kind)) do stock[key] = stock[key] or entry.count end
    end
  end
  return stock
end

local function sorted_nodes(col)
  local list = {}
  for i, n in ipairs(col) do list[i] = n end
  table.sort(list, function(a, b)
    if top_of(a) ~= top_of(b) then return top_of(a) < top_of(b) end
    return a.key < b.key
  end)
  return list
end

-- Everything the cards say:
--   nodes[key] = blocks from top to bottom, for "cards"
--   tiers[ci]  = { heading, blocks }, tags[key] = { {text, color} }, hints[key], for "tier_legend"
function Cards.begin_collect(us, style)
  local contents = { style = style }
  if style == "cards" then contents.nodes = {}
  else contents.tiers, contents.tags, contents.hints = {}, {}, {} end
  return { contents = contents, stock = stock_of(us), built = {}, ci = 1, ni = 1, tags = {}, count = 0 }
end

function Cards.collect_step(L, us, state, limit)
  local contents = state.contents
  if state.details then L = setmetatable({ details = state.details }, { __index = L }) end
  local function recipe(name, color)
    local id = name .. "|" .. color
    state.built[id] = state.built[id] or recipe_block(L, name, color)
    return state.built[id]
  end
  for _ = 1, limit do
    local ci = state.ci
    if not L.cols[ci] then return contents end
    if not state.column then
      state.column = contents.nodes and L.cols[ci] or sorted_nodes(L.cols[ci])
      state.tier, state.listed, state.rows = { blocks = {} }, {}, {}
      state.recipes_here, state.materials = 0, 0
    end
    local n = state.column[state.ni]
    local tier, listed, rows, stock = state.tier, state.listed, state.rows, state.stock
    if not n then
      if contents.tiers then
        local recipes_here = state.recipes_here
        local heading = SK.chart.heading(L, us, L.col_tiers[ci], ci)
        if #rows > 0 then
          tier.blocks[#tier.blocks + 1] = { kind = "summary", color = palette.GREY, title = Loc("export-card-materials"), rows = rows }
        end
        local numbered = not (us.neighborhood or L.column_labels or L.col_tiers[ci] == L.mining_column)
        local total = string.format("%d", recipes_here)
        if recipes_here > 0 then
          heading = numbered and Loc("export-card-tier-recipes", heading, total)
            or Loc.join(heading, " · ", Loc("export-card-recipes", total))
        elseif numbered and #rows > 0 then heading = Loc.join(heading, " · ", Loc("export-card-materials")) end
        tier.heading = heading
        contents.tiers[ci] = tier
      end
      state.ci, state.ni, state.column = ci + 1, 1, nil
    elseif not state.recipes then
      state.recipes, state.ri = node_recipes(L, n), 1
      if contents.nodes then
        local blocks = {}
        if n.is_cell then blocks[1] = cell_block(n)
        elseif n.kind ~= "recipe" then blocks[1] = material_block(L, us, n, stock) end
        contents.nodes[n.key] = blocks
      end
    else
      local recipes, name = state.recipes, state.recipes[state.ri]
      if name then
        if contents.nodes then
          local blocks = contents.nodes[n.key]
          blocks[#blocks + 1] = recipe(name, node_color(n))
        else
          if not state.tags[name] then
            state.count = state.count + 1
            state.tags[name] = Loc("export-card-tag", string.format("%d", state.count))
          end
          if not listed[name] then
            listed[name], state.recipes_here = node_color(n), state.recipes_here + 1
            local card = {}
            for key, value in pairs(recipe(name, node_color(n))) do card[key] = value end
            card.title = Loc.join(state.tags[name], " · ", card.title)
            tier.blocks[#tier.blocks + 1] = card
          end
          contents.tags[n.key] = contents.tags[n.key] or {}
          table.insert(contents.tags[n.key], { text = state.tags[name], color = listed[name], recipe = name })
        end
        state.ri = state.ri + 1
      elseif contents.nodes then
        local blocks = contents.nodes[n.key]
        if #blocks == 0 then blocks[1] = material_block(L, us, n, stock) end
      else
        if n.is_cell then
          tier.blocks[#tier.blocks + 1] = cell_block(n)
        elseif n.kind == "recipe" then
          local parts, machines, name = {}, 0, recipes[1]
          local crafts = name and crafts_of(L, name)
          if crafts then parts[1] = Loc("rate-per-second", SK.chart.format(crafts)) end
          for _, group in ipairs(name and L.details and RecipeDetails.machine_groups(L.details, name) or {}) do machines = machines + group.count end
          if machines > 0 then parts[#parts + 1] = string.format("%d×", machines) end
          if #parts > 0 then contents.hints[n.key] = Loc.join_list(parts, " · ") end
        else
          state.materials = state.materials + 1
          rows[#rows + 1] = { k = "item", icon = SK.chart.sprite(n), name = SK.chart.name(n), tint = node_color(n), line = state.materials > 1,
            note = SK.chart.rate(L, us, n) }
          local net = net_text(n, stock)
          if net then rows[#rows + 1] = { k = "note", text = net, indent = true } end
          material_members(rows, n)
        end
      end
      if not name then state.ni, state.recipes = state.ni + 1, nil end
    end
  end
end

function Cards.collect(L, us, style)
  return Cards.collect_step(L, us, Cards.begin_collect(us, style), math.huge)
end

-- Captions that need a translation, in a stable order.
function Cards.texts(contents)
  local list = {}
  local function add(value) if type(value) == "table" then list[#list + 1] = value end end
  local function add_blocks(blocks)
    for _, block in ipairs(blocks) do
      add(block.title)
      for _, row in ipairs(block.rows) do add(row.text); add(row.name); add(row.note) end
    end
  end
  local keys = {}
  for key in pairs(contents.nodes or contents.tags) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    if contents.nodes then
      add_blocks(contents.nodes[key])
    else
      for _, tag in ipairs(contents.tags[key]) do add(tag.text) end
      add(contents.hints[key])
    end
  end
  for _, tier in ipairs(contents.tiers or {}) do
    add(tier.heading)
    add_blocks(tier.blocks)
  end
  return list
end

---------------------------------------------------------------------------
-- one card. kit holds the drawing calls and the translated text:
--   rect(x, y, w, h, color), icon(sprite, x, y, size), text(plain, x, y, width, size, color, font, align)
--   plain(caption) -> string, width(text, size), clip(text, size, limit) -> text, size, width
---------------------------------------------------------------------------
local BOLD, PLAIN = "ssk-export-bold", "ssk-export"
local ROW = { sub = { SUB_H, SMALL, "card_accent" }, head = { ROW_H, BODY, "card_text", BOLD },
  item = { ROW_H, BODY, "card_soft" }, value = { ROW_H + 2, TITLE, "card_text", BOLD },
  note = { NOTE_H, SMALL, "card_muted" } }

function Cards.height(block)
  local h = TITLE_H + 2 + FOOT
  for _, row in ipairs(block.rows) do h = h + ROW[row.k][1] + (row.line and LINE_H or 0) end
  return h
end

local function text_left(row)
  return PAD + ((row.k == "item" or row.k == "value" or row.indent) and ICON + 6 or 0)
end

-- Measure the title and rows incrementally before the geometry pass.
function Cards.measure(kit, block, progress, limit)
  if not progress.row then
    progress.width = kit.width(kit.plain(block.title), TITLE) * 1.04 + 2 * PAD
    progress.row = 1
    limit = limit - 1
  end
  local last = math.min(#block.rows, progress.row + limit - 1)
  for i = progress.row, last do
    local row = block.rows[i]
    local style = ROW[row.k]
    local text = (row.amount and row.amount .. " " or "") .. kit.plain(row.name or row.text)
    local note = row.note and kit.width(kit.plain(row.note), SMALL) + 14 or 0
    progress.width = math.max(progress.width, text_left(row) + kit.width(text, style[2]) + note + PAD)
  end
  limit = limit - (last - progress.row + 1)
  progress.row = last + 1
  if progress.row > #block.rows then return progress.width + 2, limit end
  return nil, limit
end

-- The width a column needs for these cards, within the readable range.
function Cards.width(kit, blocks)
  local low, high, w = Cards.MATERIAL_W[1], Cards.MATERIAL_W[2], 0
  for _, block in ipairs(blocks) do
    if block.kind == "recipe" or block.kind == "cell" then low, high = Cards.RECIPE_W[1], Cards.RECIPE_W[2] end
    if block.kind == "summary" then high = math.max(high, 270) end
    w = math.max(w, kit.measure and kit.measure[block] or Cards.measure(kit, block, {}, math.huge))
  end
  return math.ceil(math.min(high, math.max(low, w)))
end

function Cards.draw(kit, block, x, y, w, opts, theme, progress, limit)
  theme = theme or Themes.resolve()
  progress, limit = progress or {}, limit or math.huge
  local h = progress.height or math.max(Cards.height(block), opts and opts.height or 0)
  local function put(prefix, caption, left, middle, limit, size, color, font, align)
    local plain = kit.plain(caption)
    if limit <= 0 then return end
    if prefix and kit.width(prefix .. " ", size) >= limit then
      plain, prefix = prefix .. " " .. plain, nil
    end
    local room = limit - (prefix and kit.width(prefix .. " ", size) or 0)
    local used
    plain, size, used = kit.clip(plain, size, room)
    if prefix then
      plain, used = "[font=ssk-export-bold]" .. prefix .. "[/font] " .. plain, used + limit - room
    end
    kit.text(plain, left, middle, used, size, color, font, align)
  end
  if not progress.row then
    if theme.card_shadow and not (opts and opts.shadow == false) then
      kit.rect(x + 2, y + 2, w, h, theme.card_shadow)
    end
    kit.rect(x, y, w, h, theme.card_border)
    kit.rect(x + 1, y + 1, w - 2, h - 2, theme.card_bg)
    local header = Cards.header_color(block.color, theme)
    kit.rect(x + 1, y + 1, w - 2, TITLE_H, header)
    kit.rect(x + 1, y + TITLE_H - 1, w - 2, 2, { r = header.r * 0.86, g = header.g * 0.86, b = header.b * 0.86, a = 1 })
    put(nil, block.title, x + PAD, y + 1 + TITLE_H / 2, (w - 2 * PAD) / 1.04, TITLE, theme.card_title, BOLD)
    progress.height, progress.at, progress.row = h, y + 1 + TITLE_H + 2, 1
    limit = limit - 1
  end
  local at = progress.at
  local last = math.min(#block.rows, progress.row + limit - 1)
  for i = progress.row, last do
    local row = block.rows[i]
    local style = ROW[row.k]
    if row.line then
      kit.rect(x + PAD, at + 3, w - 2 * PAD, 1, theme.card_line)
      at = at + LINE_H
    end
    local middle, left, right = at + style[1] / 2, x + text_left(row), x + w - PAD
    if row.icon then kit.icon(row.icon, x + PAD, middle - ICON / 2, ICON) end
    if row.note then
      local plain, known = kit.plain(row.note)
      local width = kit.width(plain, SMALL)
      local room = right - left - 8
      if not known or width >= room then width = math.min(width, math.max(0, room / 2)) end
      put(nil, row.note, right, middle, width, SMALL, theme.card_muted, PLAIN, "right")
      right = right - width - 8
    end
    local color = theme[style[3]]
    if row.tint then
      if theme.id == "light" or theme.id == "print" then
        color = theme.card_accent
      else
        color = Cards.header_color(row.tint, theme)
      end
    end
    put(row.amount, row.name or row.text, left, middle, right - left, style[2], color, style[4] or PLAIN)
    at = at + style[1]
  end
  limit = limit - (last - progress.row + 1)
  progress.at, progress.row = at, last + 1
  return h, progress.row > #block.rows, limit
end

---------------------------------------------------------------------------
-- cards on the chart
---------------------------------------------------------------------------
local TOP, CARD_GAP, STACK_GAP, NODE_GAP, BAR = 36, 90, 4, 20, 8
local LEG, LEG_START, CLEAR = 5, 12, View.STUB + 8
local PORT_ROOM = 14

-- Least-squares positions that keep the order and the gaps (pool adjacent violators).
local function settle(items, gap)
  local offset, pools = 0, {}
  for _, item in ipairs(items) do
    item.offset = offset
    offset = offset + item.h + gap
    pools[#pools + 1] = { sum = (item.want - item.offset) * item.weight, weight = item.weight, count = 1 }
    while #pools > 1 and pools[#pools - 1].sum / pools[#pools - 1].weight > pools[#pools].sum / pools[#pools].weight do
      local last = table.remove(pools)
      local pool = pools[#pools]
      pool.sum, pool.weight, pool.count = pool.sum + last.sum, pool.weight + last.weight, pool.count + last.count
    end
  end
  local i = 0
  for _, pool in ipairs(pools) do
    for _ = 1, pool.count do
      i = i + 1
      items[i].y = pool.sum / pool.weight + items[i].offset
    end
  end
end

local function middle(item) return item.y + item.h / 2 end

-- Positions for every card, ribbon and return line. Returns
-- { columns = {{x, w}}, items = {[node key] = {x, y, w, h}}, segments, returns, lanes, bottom }.
function Cards.arrange(kit, L, contents)
  local E = { columns = {}, items = {}, segments = {}, returns = {}, lanes = {} }
  local lanes = L.lane_list and #L.lane_list > 0 and L.lane_list or nil
  local cols = {}
  for ci, col in ipairs(L.cols) do
    cols[ci] = {}
    local blocks = {}
    for _, n in ipairs(sorted_nodes(col)) do
      local own, content_h = contents.nodes[n.key], -STACK_GAP
      for _, block in ipairs(own) do
        blocks[#blocks + 1] = block
        content_h = content_h + Cards.height(block) + STACK_GAP
      end
      local item = { node = n, key = n.key, ci = ci, blocks = own, content_h = content_h, order = top_of(n), ins = {}, outs = {},
        stub_in = n.stub_in > 0 and n.t_stub_in or 0, stub_out = n.stub_out > 0 and n.t_stub_out or 0, legs_in = 0, legs_out = 0 }
      E.items[n.key] = item
      cols[ci][#cols[ci] + 1] = item
    end
    E.columns[ci] = { w = #blocks > 0 and Cards.width(kit, blocks) + 2 * BAR or View.NODE_W }
  end

  -- A ribbon that skips a tier gets a slot of its own there, so no card covers it.
  local via_top = {}
  for _, sg in ipairs(L.segments or {}) do
    if sg.b.kind == "via" then via_top[sg.b.key] = sg.b.top end
  end
  for _, link in ipairs(L.links) do
    local from, to = E.items[link.a.key], E.items[link.b.key]
    local previous = from
    local function join(item)
      local sg = { a = previous, b = item, link = link, t = link.t, from = link.from, to = link.to, gap = item.ci - 1 }
      E.segments[#E.segments + 1] = sg
      previous.outs[#previous.outs + 1], item.ins[#item.ins + 1] = sg, sg
      previous = item
    end
    if not lanes then
      for ci = from.ci + 1, to.ci - 1 do
        local key = link.from .. ">" .. link.to .. "@" .. ci
        local share = (ci - from.ci) / (to.ci - from.ci)
        local via = { via = true, key = key, ci = ci, h = link.t, ins = {}, outs = {}, stub_in = 0, stub_out = 0,
          order = via_top[key] or link.a.y + (link.b.y - link.a.y) * share }
        cols[ci][#cols[ci] + 1] = via
        join(via)
      end
    end
    join(to)
  end

  -- Return lines leave and enter beside the cards, one track per route and gap.
  local tracks_out, tracks_in = {}, {}
  for i, route in ipairs(L.returns or {}) do
    local R = { route = route, sources = {}, targets = {} }
    E.returns[i] = R
    local used_out, used_in = {}, {}
    for _, n in ipairs(route.sources) do
      local item = E.items[n.key]
      if item then
        if not used_out[item.ci] then
          tracks_out[item.ci] = (tracks_out[item.ci] or 0) + 1
          used_out[item.ci] = tracks_out[item.ci]
        end
        item.legs_out = item.legs_out + 1
        R.sources[#R.sources + 1] = { item = item, track = used_out[item.ci], port = item.legs_out }
      end
    end
    for _, target in ipairs(route.targets) do
      local item = E.items[target.node.key]
      if item then
        if not used_in[item.ci] then
          tracks_in[item.ci] = (tracks_in[item.ci] or 0) + 1
          used_in[item.ci] = tracks_in[item.ci]
        end
        item.legs_in = item.legs_in + 1
        R.targets[#R.targets + 1] = { item = item, track = used_in[item.ci], port = item.legs_in }
      end
    end
  end

  local function total(list, stub)
    local sum = stub
    for _, sg in ipairs(list) do sum = sum + sg.t end
    return sum
  end
  for _, col in ipairs(cols) do
    table.sort(col, function(a, b)
      if a.order ~= b.order then return a.order < b.order end
      return a.key < b.key
    end)
    local y = TOP
    for _, item in ipairs(col) do
      item.tin, item.tout = total(item.ins, item.stub_in), total(item.outs, item.stub_out)
      if not item.via then
        -- Return lines meet the bar below the ribbons.
        local function room(legs) return legs > 0 and 2 * (PORT_ROOM + LEG * legs) or 0 end
        item.h = math.max(item.content_h, item.tin + room(item.legs_in), item.tout + room(item.legs_out))
      end
      item.y = y
      y = y + item.h + NODE_GAP
    end
  end

  if lanes then
    local sky = {}
    for _, lane in ipairs(lanes) do
      local y0 = TOP
      for ci = lane.c0, lane.c1 do y0 = math.max(y0, sky[ci] or 0) end
      local placed = { lane = lane, c0 = lane.c0, c1 = lane.c1, y = y0, subs = {} }
      local inner, bottom = {}, y0 + View.LANE_HEAD
      for _, sub in ipairs(lane.sub_list) do
        local top = y0 + View.LANE_HEAD
        for ci = sub.c0, sub.c1 do top = math.max(top, inner[ci] or 0) end
        local low = top
        for ci in pairs(sub.cols) do
          local y = top + (lane.titled and View.SUB_HEAD + 6 or 0)
          for _, item in ipairs(cols[ci]) do
            if item.node.sub == sub then
              item.y, y = y, y + item.h + NODE_GAP
            end
          end
          low = math.max(low, y - NODE_GAP + 10)
        end
        placed.subs[#placed.subs + 1] = { sub = sub, c0 = sub.c0, c1 = sub.c1, y = top, h = low - top }
        for ci = sub.c0, sub.c1 do inner[ci] = low + View.SUB_GAP end
        bottom = math.max(bottom, low)
      end
      placed.h = bottom + View.LANE_PAD - y0
      for ci = lane.c0, lane.c1 do sky[ci] = y0 + placed.h + View.LANE_GAP end
      E.lanes[#E.lanes + 1] = placed
    end
  else
    -- Pull each card towards the ones it is joined to, without changing the order.
    for pass = 1, 8 do
      local forward = pass % 2 == 1
      for at = 1, #cols do
        local col = cols[forward and at or #cols + 1 - at]
        for _, item in ipairs(col) do
          local sum, weight = 0, 0
          for _, sg in ipairs(forward and item.ins or item.outs) do
            sum, weight = sum + middle(forward and sg.a or sg.b) * sg.t, weight + sg.t
          end
          item.want = (weight > 0 and sum / weight or middle(item)) - item.h / 2
          item.weight = item.via and 4 or 1
        end
        settle(col, NODE_GAP)
      end
    end
    local low = math.huge
    for _, col in ipairs(cols) do for _, item in ipairs(col) do low = math.min(low, item.y) end end
    for _, col in ipairs(cols) do for _, item in ipairs(col) do item.y = math.floor(item.y - low + TOP + 0.5) end end
  end

  -- Ports are ordered by where their ribbons come from, and centred on the card.
  E.bottom = TOP
  for _, col in ipairs(cols) do
    for _, item in ipairs(col) do
      E.bottom = math.max(E.bottom, item.y + item.h)
      local function ports(list, stub, sum, other, edge, stub_edge)
        table.sort(list, function(a, b)
          local ya, yb = middle(a[other]), middle(b[other])
          if ya ~= yb then return ya < yb end
          if a.from ~= b.from then return a.from < b.from end
          return a.to < b.to
        end)
        local y = item.y + (item.h - sum) / 2
        for _, sg in ipairs(list) do sg[edge], y = y, y + sg.t end
        if stub > 0 then item[stub_edge] = y end
      end
      ports(item.ins, item.stub_in, item.tin, "a", "y2", "stub_in_y")
      ports(item.outs, item.stub_out, item.tout, "b", "y1", "stub_out_y")
    end
  end

  -- Column gaps: room for smooth ribbons, for the bends of steep ones and for return lines.
  local by_gap = {}
  for _, sg in ipairs(E.segments) do
    by_gap[sg.gap] = by_gap[sg.gap] or {}
    table.insert(by_gap[sg.gap], sg)
  end
  local x = View.PAD_L + LEG * (tracks_in[1] or 0)
  for ci, column in ipairs(E.columns) do
    column.x = math.floor(x + 0.5)
    local bends, radius = {}, 0
    for _, sg in ipairs(by_gap[ci] or {}) do
      local drop = math.abs(sg.y2 - sg.y1)
      if Geometry.steep(CARD_GAP, drop, sg.t, false) then
        sg.ortho = Geometry.bend(sg.t, drop, math.huge)
        if sg.ortho then
          bends[#bends + 1] = sg
          radius = math.max(radius, sg.ortho.R)
        end
      end
    end
    local left = CLEAR + LEG * (tracks_out[ci] or 0)
    local right = CLEAR + LEG * (tracks_in[ci + 1] or 0)
    local gap = math.max(CARD_GAP, left + right)
    if #bends > 0 then
      local tracks, width = View.pack_tracks(bends)
      gap = math.max(gap, width + 2 * radius + left + right)
      local at = column.x + column.w + (gap - width) / 2
      for _, track in ipairs(tracks) do
        for _, entry in ipairs(track.segments) do entry.segment.ortho.xv = at end
        at = at + track.width + 6
      end
    end
    x = column.x + column.w + gap
  end
  for ci, col in ipairs(cols) do
    for _, item in ipairs(col) do item.x, item.w = E.columns[ci].x, E.columns[ci].w end
  end
  for _, sg in ipairs(E.segments) do
    -- In swimlanes a long ribbon stays level behind the cards and turns in the last gap.
    sg.xa, sg.xb = sg.a.x + sg.a.w, sg.b.x
    sg.cx0 = E.columns[sg.gap].x + E.columns[sg.gap].w
    sg.curve_x0 = sg.cx0 > sg.xa and sg.cx0 or nil
  end
  local return_y = E.bottom + 24
  for i, R in ipairs(E.returns) do
    R.y = return_y + 28 * (i - 1)
    for _, leg in ipairs(R.sources) do
      leg.x = leg.item.x + leg.item.w + LEG_START + LEG * (leg.track - 1)
      leg.y = leg.item.y + leg.item.h - LEG_START - LEG * (leg.port - 1)
    end
    for _, leg in ipairs(R.targets) do
      leg.x = leg.item.x - LEG_START - 4 - LEG * (leg.track - 1)
      leg.y = leg.item.y + leg.item.h - LEG_START - LEG * (leg.port - 1)
    end
  end
  return E
end

function Cards.draw_chart(kit, L, us, contents, show_markers, theme)
  theme = theme or Themes.resolve()
  local chart, E = SK.chart, Cards.arrange(kit, L, contents)
  local columns = E.columns
  for _, placed in ipairs(E.lanes) do
    local lane = placed.lane
    local left, right = columns[placed.c0].x - 22, columns[placed.c1].x + columns[placed.c1].w + 22
    kit.rect(left, placed.y, right - left, placed.h, Themes.lane_fill(theme, lane.color))
    kit.rect(left, placed.y, 4, placed.h, Themes.lane_edge(theme, lane.color))
    kit.label(lane.name, left + 10, placed.y + 12, right - left - 20, 14, theme.lane_label, BOLD)
    if lane.titled then
      for _, sub in ipairs(placed.subs) do
        local from, to = columns[sub.c0].x - 14, columns[sub.c1].x + columns[sub.c1].w + 14
        kit.rect(from, sub.y, to - from, sub.h, Themes.lane_fill(theme, lane.color))
        kit.rect(from, sub.y, to - from, 1, Themes.lane_edge(theme, lane.color))
        kit.label(sub.sub.name, from + 4, sub.y + 9, to - from - 8, 12, theme.card_soft, PLAIN)
      end
    end
  end

  for _, sg in ipairs(E.segments) do
    local color = Themes.ribbon_color(theme, chart.color(us, sg.link))
    local pieces = Geometry.route(sg, sg.xa, sg.xb, sg.y1, sg.y2)
    if sg.b.via then Geometry.rect(pieces, sg.xb, sg.b.outs[1].y1, sg.b.w, sg.t) end
    kit.ribbon(pieces, color)
  end

  for i, R in ipairs(E.returns) do
    if #R.sources > 0 and #R.targets > 0 then
      local color = Themes.return_color(theme, node_color(R.route.sources[1]))
      local first, last, stops = math.huge, -math.huge, {}
      local function reach(at, kind)
        first, last = math.min(first, at), math.max(last, at)
        stops[at] = stops[at] or {}
        stops[at][kind] = true
      end
      for _, leg in ipairs(R.sources) do
        local edge = leg.item.x + leg.item.w
        kit.rect(edge, leg.y, leg.x - edge, 2, color)
        kit.rect(leg.x, leg.y, 2, R.y - leg.y + 2, color)
        reach(leg.x, "source")
      end
      for _, leg in ipairs(R.targets) do
        kit.rect(leg.x, leg.y, leg.item.x - leg.x, 2, color)
        kit.rect(leg.x, leg.y, 2, R.y - leg.y + 2, color)
        kit.icon("utility/forward_arrow", leg.item.x - 9, leg.y - 6, 14)
        reach(leg.x, "target")
      end
      kit.rect(first, R.y, last - first + 2, 2, color)
      if show_markers then
        chart.return_markers(R.y, stops, 1, function(sprite, x, y, size) kit.icon(sprite, x, y, size) end)
      end
      kit.label(chart.return_caption(R.route), first + 6, R.y + 14, 480, 12, theme.card_soft, PLAIN)
    end
  end

  for ci, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      local item = E.items[n.key]
      local color = Themes.node_color(theme, node_color(n))
      if item.stub_out > 0 then kit.stub(item.x + item.w, item.stub_out_y, item.stub_out, true) end
      if item.stub_in > 0 then kit.stub(item.x - View.STUB, item.stub_in_y, item.stub_in, false) end
      local bar_top, bar_bottom = math.huge, -math.huge
      local function bar(list, edge, stub_y, stub, legs, x)
        if #list == 0 and stub == 0 and legs == 0 then return end
        local low, high = math.huge, -math.huge
        local function cover(y, h) low, high = math.min(low, y), math.max(high, y + h) end
        for _, sg in ipairs(list) do cover(sg[edge], sg.t) end
        if stub > 0 then cover(stub_y, stub) end
        if legs > 0 then cover(item.y + item.h - LEG_START - LEG * legs, LEG * legs + 5) end
        if high - low < 22 then
          local center = (low + high) / 2
          low = math.max(item.y, math.min(item.y + item.h - 22, center - 11))
          high = low + 22
        end
        bar_top, bar_bottom = math.min(bar_top, low), math.max(bar_bottom, high)
        kit.rect(x, low, BAR, high - low, n.is_cell and Themes.node_color(theme, palette.GREY) or color)
        if n.is_cell then
          for _, sg in ipairs(list) do kit.rect(x, sg[edge], BAR, sg.t, Themes.node_color(theme, chart.color(us, sg.link))) end
        end
      end
      bar(item.ins, "y2", item.stub_in_y, item.stub_in, item.legs_in, item.x)
      bar(item.outs, "y1", item.stub_out_y, item.stub_out, item.legs_out, item.x + item.w - BAR)
      local y0 = item.y + (item.h - item.content_h) / 2
      local y1 = y0 + item.content_h
      if bar_top < math.huge then
        if bar_top < y0 then y0 = bar_top end
        if bar_bottom > y1 then y1 = bar_bottom end
      end
      local extra = math.max(0, (y1 - y0) - item.content_h)
      local y = y0
      for i, block in ipairs(item.blocks) do
        local opts = { shadow = false, height = i == #item.blocks and Cards.height(block) + extra or nil }
        y = y + (kit.card or Cards.draw)(kit, block, item.x + BAR, y, item.w - 2 * BAR, opts, theme) + STACK_GAP
      end
      item.bar_top, item.bar_bottom = bar_top < math.huge and bar_top or nil, bar_bottom > -math.huge and bar_bottom or nil
      item.card_top, item.card_bottom = y0, y - STACK_GAP
      for _, loop in ipairs(n.loops) do
        if not loop.routed then
          kit.label("↺", item.x - 14, item.y + 12, 18, 14, theme.card_text, BOLD)
          break
        end
      end
    end
    kit.label(chart.heading(L, us, L.col_tiers[ci], ci), columns[ci].x + BAR, 15, columns[ci].w + CARD_GAP - 24, 12, theme.card_muted, BOLD)
  end
  return E
end

---------------------------------------------------------------------------
-- cards under the chart
---------------------------------------------------------------------------
local COLUMN_PAD, BAND_LEFT, BAND_GAP = 30, 14, 6

-- A copy of the layout whose columns fit the cards and badge rows.
-- The extra room goes between a node's name and the next gap's bends, so
-- every ribbon keeps its shape. Returns the copy, each column's left edge and width.
function Cards.widen(L, widths)
  local count = #L.cols
  local left, reach, shift = {}, {}, { 0 }
  local lanes = L.lane_list and #L.lane_list > 0
  for ci, col in ipairs(L.cols) do
    local low, high = L.col_x[ci], L.col_x[ci]
    for _, n in ipairs(col) do low, high = math.min(low, n.x), math.max(high, n.x) end
    left[ci] = low
    reach[ci] = high + (lanes and View.NODE_W + View.STUB + 1 or math.max(View.NODE_W + 1, math.min(260, L.label_w[ci])))
  end
  for ci = 1, count - 1 do
    shift[ci + 1] = shift[ci] + math.max(0, math.ceil(widths[ci] + COLUMN_PAD - (left[ci + 1] - left[ci])))
  end
  local function at(x)
    if not x then return nil end
    local ci = 1
    while ci < count and left[ci + 1] <= x + 0.01 do ci = ci + 1 end
    return x + (ci < count and x >= reach[ci] and shift[ci + 1] or shift[ci])
  end
  local W = {}
  for key, value in pairs(L) do W[key] = value end
  local copies = {}
  local function node(n)
    if not n then return nil end
    local copy = copies[n]
    if not copy then
      copy = {}
      copies[n] = copy
      for key, value in pairs(n) do copy[key] = value end
      -- A slot for a passing ribbon has no node of its own to follow.
      copy.x = n.x and n.x + shift[n.ci]
    end
    return copy
  end
  local function line(l)
    local copy = {}
    for key, value in pairs(l) do copy[key] = value end
    copy.a, copy.b = node(l.a), node(l.b)
    for _, field in ipairs({ "cx0", "cx1", "curve_x0", "curve_x1" }) do copy[field] = at(l[field]) end
    if l.ortho then copy.ortho = { k = l.ortho.k, R = l.ortho.R, xv = at(l.ortho.xv) } end
    return copy
  end
  W.cols, W.nodes, W.links, W.returns, W.col_x, W.label_w = {}, {}, {}, {}, {}, {}
  for ci, col in ipairs(L.cols) do
    W.cols[ci] = {}
    for i, n in ipairs(col) do W.cols[ci][i] = node(n) end
    W.col_x[ci] = L.col_x[ci] + shift[ci]
    local staggered = L.staggered_x and L.staggered_x[ci]
    W.label_w[ci] = L.label_w[ci] + (ci < count and not staggered and shift[ci + 1] - shift[ci] or 0)
  end
  for key, n in pairs(L.nodes) do W.nodes[key] = node(n) end
  for i, l in ipairs(L.links) do W.links[i] = line(l) end
  if L.segments then
    W.segments = {}
    for i, sg in ipairs(L.segments) do W.segments[i] = line(sg) end
  end
  for i, route in ipairs(L.returns or {}) do
    local copy = {}
    for key, value in pairs(route) do copy[key] = value end
    copy.sources, copy.targets = {}, {}
    for j, n in ipairs(route.sources) do copy.sources[j] = node(n) end
    for j, target in ipairs(route.targets) do
      copy.targets[j] = { node = node(target.node), rate = target.rate, route_x = at(target.route_x), target_y = target.target_y }
    end
    if route.source_legs then
      copy.source_legs = {}
      for j, leg in pairs(route.source_legs) do
        copy.source_legs[j] = { from = at(leg.from), x = at(leg.x), y = leg.y }
      end
    end
    W.returns[i] = copy
  end
  local spans = {}
  for ci = 1, count do
    spans[ci] = { x = left[ci] + shift[ci],
      w = ci < count and left[ci + 1] + shift[ci + 1] - left[ci] - shift[ci] - BAND_GAP or math.max(widths[ci], math.min(260, L.label_w[ci])) + COLUMN_PAD }
  end
  return W, spans
end

local function badge_row(kit, tags, hint)
  local row = { badges = {} }
  local x = View.NODE_W + 6
  for _, tag in ipairs(tags or {}) do
    local plain, known = kit.plain(tag.text)
    local width = math.ceil(kit.width(plain, 10))
    local w = (known and width or math.min(width, 24)) + 9
    row.badges[#row.badges + 1] = { x = x, w = w, tag = tag }
    x = x + w + 3
  end
  if hint then
    local plain, known = kit.plain(hint)
    local width = math.ceil(kit.width(plain, 11))
    local w = known and width or math.min(width, 120)
    row.hint = { x = x + 2, w = w, text = hint }
    row.w = row.hint.x + w
  else
    row.w = x - 3
  end
  return row
end

-- draw_compact(layout, badge_rows) paints the chart and returns its lowest edge.
function Cards.draw_tiers(kit, L, contents, draw_compact, theme)
  theme = theme or Themes.resolve()
  local widths, card_widths, badge_rows = {}, {}, {}
  for ci, tier in ipairs(contents.tiers) do
    local col = L.cols[ci]
    local left = L.col_x[ci]
    for _, n in ipairs(col) do left = math.min(left, n.x) end
    local badge_width = 0
    for _, n in ipairs(col) do
      local tags, hint = contents.tags[n.key], contents.hints[n.key]
      if tags or hint then
        local row = badge_row(kit, tags, hint)
        badge_rows[n.key] = row
        badge_width = math.max(badge_width, n.x - left + row.w)
      end
    end
    card_widths[ci] = #tier.blocks > 0 and Cards.width(kit, tier.blocks) or 0
    widths[ci] = math.max(card_widths[ci], badge_width)
  end
  local W, spans = Cards.widen(L, widths)
  local bands = {}
  for ci, span in ipairs(spans) do bands[ci] = kit.rect(span.x - BAND_LEFT, 2, span.w, 10, theme.card_band) end
  local line = math.ceil(draw_compact(W, badge_rows)) + 18
  local left, right = spans[1].x - BAND_LEFT, spans[#spans].x - BAND_LEFT + spans[#spans].w
  kit.rect(left, line, right - left, 2, { r = 0.42, g = 0.42, b = 0.43, a = 1 })
  local placed, bottom = {}, line
  for ci, tier in ipairs(contents.tiers) do
    local y = line + 34
    if #tier.blocks > 0 then
      kit.label(tier.heading, spans[ci].x, line + 18, spans[ci].w - 2 * BAND_LEFT, 13, theme.card_text, BOLD)
      for _, block in ipairs(tier.blocks) do
        local w = card_widths[ci]
        local h = (kit.card or Cards.draw)(kit, block, spans[ci].x, y, w, nil, theme)
        placed[#placed + 1] = { ci = ci, block = block, x = spans[ci].x, y = y, w = w, h = h }
        y = y + h + 14
      end
    end
    bottom = math.max(bottom, y)
  end
  for _, band in ipairs(bands) do band.h = bottom - 2 end
  kit.grow(left, 2, right - left, bottom - 2)
  return { layout = W, spans = spans, cards = placed, line = line, bottom = bottom }
end

return Cards
