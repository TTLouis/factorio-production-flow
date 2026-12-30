-- Turns a finished chart layout into plain drawing operations for an exported
-- image. Positions are layout pixels, exactly as the window's chart uses them.
-- The result holds no engine objects, so a job can keep it in storage.
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")
local View = require("scripts.view")
local Geometry = require("scripts.ribbon_geometry")
local Cards = require("scripts.export_cards")
local palette = require("shared.palette")
local Themes = require("shared.export_themes")

local Scene = {}

-- Pixel sizes of the export fonts declared in data.lua.
Scene.FONTS = { ["ssk-export"] = 24, ["ssk-export-bold"] = 24, ["ssk-export-title"] = 36 }

local PAD, HEADER = 24, 52
local TITLE_SIZE, SUBTITLE_SIZE = 18, 12
local WATERMARK_SIZE, WATERMARK_GAP = 11, 18
local MIN_SHRINK = 0.75 -- smaller names are shortened instead
local ICON_INSET = 2
---------------------------------------------------------------------------
-- text fitting: the runtime cannot measure text, so widths are estimated
---------------------------------------------------------------------------
local WIDE = { m = true, w = true, M = true, W = true }
for character in string.gmatch("@%ШЩЖЮМФЫшщжюмфы—", "[%z\1-\127\194-\244][\128-\191]*") do WIDE[character] = true end

local ICON_TAGS = { img = true, item = true, fluid = true, recipe = true, entity = true, ["virtual-signal"] = true,
  technology = true, tile = true, armor = true, gps = true, ["special-item"] = true, achievement = true,
  ["item-group"] = true, train = true, ["train-stop"] = true, quality = true, ["space-location"] = true, planet = true }
local STYLE_TAGS = { color = true, font = true }

local function single_line(text)
  return (text:gsub("\r\n", " "):gsub("[\r\n]", " "))
end

local FALLBACK = {
  ["production-flow.export-card-tag"] = "R__1__",
  ["production-flow.export-card-recipe"] = "__1__ (Recipe)",
  ["production-flow.export-card-tier-recipes"] = "__1__ Recipes (__2__)",
  ["production-flow.export-card-quality"] = "__1__ (__2__)",
  ["production-flow.export-watermark-credit"] = "Generated from Production Flow by TTLouis",
  ["production-flow.export-watermark-note"] = "__1__ · __2__",
  ["production-flow.rate-per-second"] = "__1__/s",
}

local function fallback_text(caption)
  if type(caption) ~= "table" then return caption == nil and "" or tostring(caption) end
  local key = caption[1] or ""
  if key == "?" then return fallback_text(caption[#caption]) end
  local parts = {}
  for i = 2, #caption do parts[i - 1] = fallback_text(caption[i]) end
  if key == "" then return table.concat(parts) end
  local template = FALLBACK[key] or key
  if template:find("__%d+__") then
    return (template:gsub("__(%d+)__", function(i) return parts[tonumber(i)] or "" end))
  end
  local label = key:gsub("^[%w%-]+%.", "")
  return #parts == 0 and label or label .. " " .. table.concat(parts, " ")
end

local function character_width(character)
  local byte = string.byte(character)
  if byte >= 226 and character ~= "—" and character ~= "…" and character ~= "·" then return 1.05 end
  if WIDE[character] then return 0.95 end
  if byte >= 128 then return 0.64 end
  if character:find("[iljtfI .,:;'|!%(%)%[%]]") then return 0.33 end
  if character:find("[r%-/]") then return 0.42 end
  if character:find("[%u%d_+=<>?&#$~]") then return 0.62 end
  return 0.56
end

-- Each rich-text icon is about one character square; style tags take no room.
local function measure(text, literal)
  local width, rich = 0, false
  if not literal then
    text = text:gsub("%[([/.]?)([%a%-]+)([^%[%]]*)%]", function(prefix, tag, value)
      if prefix == "" and value:sub(1, 1) == "=" and #value > 1 then
        if ICON_TAGS[tag] then
          width, rich = width + 1.3, true
          return ""
        end
        if STYLE_TAGS[tag] then rich = true; return "" end
      elseif (prefix == "/" or prefix == ".") and value == "" and STYLE_TAGS[tag] then
        rich = true
        return ""
      end
    end)
  end
  for character in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    width = width + character_width(character)
  end
  return width, rich
end

function Scene.text_width(text, size, literal)
  return (measure(single_line(text), literal)) * size
end

-- Shrink a long name slightly, then shorten it.
function Scene.fit(text, size, limit, literal)
  text = single_line(text)
  if limit <= 0 then return "", size, 0 end
  local units, rich = measure(text, literal)
  local width = units * size
  if width <= limit then return text, size, width end
  if rich or limit / width >= MIN_SHRINK then return text, limit / units, limit end
  size = size * MIN_SHRINK
  local ellipsis = character_width("…")
  if ellipsis * size > limit then return "…", limit / ellipsis, limit end
  local room, kept = limit - ellipsis * size, {}
  for character in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    room = room - character_width(character) * size
    if room < 0 then break end
    kept[#kept + 1] = character
  end
  local clipped = (table.concat(kept):gsub("%s+$", "")) .. "…"
  return clipped, size, Scene.text_width(clipped, size, literal)
end

---------------------------------------------------------------------------
-- drawing operations
---------------------------------------------------------------------------
-- A list of drawing operations and the area they cover.
local function new_canvas(theme, data)
  data = data or { shapes = {}, sprites = {}, texts = {}, x0 = math.huge, y0 = math.huge, x1 = -math.huge, y1 = -math.huge }
  local c = setmetatable({ data = data }, { __index = data })
  function c.grow(x, y, w, h)
    data.x0, data.y0, data.x1, data.y1 = math.min(c.x0, x), math.min(c.y0, y), math.max(c.x1, x + w), math.max(c.y1, y + h)
  end
  function c.rect(x, y, w, h, color)
    if w <= 0 or h <= 0 then return end
    c.grow(x, y, w, h)
    local shape = { x = x, y = y, w = w, h = h, color = color }
    c.shapes[#c.shapes + 1] = shape
    return shape
  end
  function c.icon(sprite, x, y, size)
    if type(sprite) ~= "string" or not helpers.is_valid_sprite_path(sprite) then return end
    c.grow(x, y, size, size)
    c.sprites[#c.sprites + 1] = { sprite = sprite, x = x + size / 2, y = y + size / 2, size = size }
  end
  -- y is the middle of the line; limit keeps the text inside its column.
  function c.label(caption, x, y, limit, size, color, font, align)
    c.texts[#c.texts + 1] = { text = caption, x = x, y = y, limit = limit, size = size, color = color, font = font, align = align }
  end
  -- Text that already fits the given width.
  function c.text(caption, x, y, width, size, color, font, align)
    c.label(caption, x, y, width, size, color, font, align)
    c.texts[#c.texts].fitted = true
  end
  local function cover(piece)
    local top = piece.kind == "curve" and math.min(piece.ya, piece.yb) or piece.y
    local height = piece.kind == "curve" and math.abs(piece.yb - piece.ya) + math.max(piece.t0, piece.t1 or 0) or piece.h
    c.grow(piece.x, top, piece.w, height)
  end
  function c.ribbon(pieces, color, mesh)
    if #pieces == 0 then return mesh end
    if not mesh then
      mesh = { pieces = {}, color = color }
      c.shapes[#c.shapes + 1] = mesh
    end
    for _, piece in ipairs(pieces) do
      mesh.pieces[#mesh.pieces + 1] = piece
      cover(piece)
    end
    return mesh
  end
  function c.stub(x, y, h, outgoing)
    local width = View.STUB / #palette.stub_alpha
    for step, alpha in ipairs(palette.stub_alpha) do
      c.rect(x + (outgoing and (step - 1) * width or View.STUB - step * width), y, width, h, Themes.stub_color(theme, alpha))
    end
  end
  return c
end

-- Cards.draw_tiers reserves space for the entire measured row.
local function draw_badges(canvas, row, x, y, theme)
  for _, badge in ipairs(row.badges) do
    local left, w = x + badge.x, badge.w
    canvas.rect(left, y - 7, w, 14, theme.slot_edge)
    canvas.rect(left + 1, y - 6, w - 2, 12, Cards.header_color(badge.tag.color, theme))
    canvas.label(badge.tag.text, left + w / 2, y, w - 4, 10, theme.card_title, "ssk-export-bold", "center")
  end
  local hint = row.hint
  if hint then canvas.label(hint.text, x + hint.x, y, hint.w, 11, theme.subtitle, "ssk-export") end
end

-- The ordinary chart, with recipe badge rows for the tier legend.
local function draw_chart(canvas, L, us, show_markers, badge_rows, theme)
  local chart, cx = SK.chart, L.col_x
  local rect, icon, label, stub = canvas.rect, canvas.icon, canvas.label, canvas.stub
  for _, ln in ipairs(L.lane_list or {}) do
    local left = cx[ln.c0] - View.LANE_LEFT
    rect(left, ln.y0, cx[ln.c1] + View.NODE_W + View.LANE_RIGHT - left, ln.h, Themes.lane_fill(theme, ln.color))
    rect(left, ln.y0, 4, ln.h, Themes.lane_edge(theme, ln.color))
    label(ln.name, left + 10, ln.y0 + 12, 220, 14, theme.lane_label, "ssk-export-bold")
    if ln.titled then
      for _, sb in ipairs(ln.sub_list) do
        local from, to = cx[sb.c0] - View.LANE_LEFT + 10, cx[sb.c1] + View.NODE_W + View.LANE_RIGHT - 10
        rect(from, sb.y0, to - from, sb.h, Themes.lane_fill(theme, ln.color))
        rect(from, sb.y0, to - from, 1, Themes.lane_edge(theme, ln.color))
        label(sb.name, from + 4, sb.y0 + 8, 200, 12, theme.subtitle, "ssk-export")
      end
    end
  end

  -- One mesh per link keeps the pieces of a long ribbon free of seams.
  local meshes = {}
  local function ribbon(l, xa, xb, link)
    if xb <= xa then return end
    local key = Loc.join(l.from, ">", l.to)
    meshes[key] = canvas.ribbon(Geometry.route(l, xa, xb, l.y1, l.y2), Themes.ribbon_color(theme, chart.color(us, link)), meshes[key])
  end
  if L.segments then
    for _, sg in ipairs(L.segments) do
      ribbon(sg, sg.a.kind == "via" and sg.a.x or sg.a.x + (sg.a.width or View.NODE_W), sg.b.x, sg.link)
    end
  else
    for _, l in ipairs(L.links) do ribbon(l, l.a.x + View.NODE_W, l.b.x, l) end
  end

  for i, route in ipairs(L.returns or {}) do
    local late, bars = {}, {}
    chart.returns(L, late, math.huge, show_markers, 1, bars, i, route, function(sprite, x, y, w)
      if sprite:sub(1, 8) == "utility/" then icon(sprite, x, y, w) end
    end)
    for _, bar in ipairs(bars) do rect(bar.x, bar.y, bar.w, bar.h, Themes.return_color(theme, bar.color)) end
    for _, entry in ipairs(late) do
      label(entry[5].caption, entry[1], entry[2] + entry[4] / 2, entry[3], 12, theme.subtitle, "ssk-export")
    end
  end

  for _, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      if n.stub_out > 0 then stub(n.x + View.NODE_W, n.stub_out_y, n.t_stub_out, true) end
      if n.stub_in > 0 then stub(n.x - View.STUB, n.stub_in_y, n.t_stub_in) end
      if n.is_cell then
        local half = n.width / 2
        local function stack(segments, inputs, x)
          if #segments == 0 then rect(x, n.y, half, n.h, Themes.node_color(theme, palette.GREY)) end
          for _, sg in ipairs(segments) do
            local center = (inputs and sg.y2 or sg.y1) + sg.t / 2
            rect(x, center - sg.cell_band_h / 2, half, sg.cell_band_h, Themes.node_color(theme, chart.color(us, sg.link)))
            icon(chart.sprite(inputs and sg.link.a or sg.link.b), x + (half - View.CELL_ICON) / 2,
              center - View.CELL_ICON / 2, View.CELL_ICON)
          end
        end
        stack(chart.cell_inputs(n), true, n.x)
        stack(n.fouts, false, n.x + half)
        label(n.cell_name, n.x + n.width / 2, n.top + 9, L.label_w[n.ci], 14, theme.title, "ssk-export-bold", "center")
        canvas.grow(n.x, n.top, n.width, n.h)
      else
        local color, size = Themes.node_color(theme, n.color or n.ginfo.color), View.NODE_W
        local iy = n.y - size - View.ICON_GAP
        rect(n.x, n.y, size, n.h, color)
        rect(n.x + size / 2 - 1, iy + size, 2, View.ICON_GAP, color)
        rect(n.x, iy, size, size, theme.slot)
        icon(chart.sprite(n), n.x + ICON_INSET, iy + ICON_INSET, size - 2 * ICON_INSET)
        local rate = chart.rate(L, us, n)
        local badges = badge_rows and badge_rows[n.key]
        local shows_rate = not L.label_above or chart.usage(us, n) or (n.kind ~= "recipe" and n.kind ~= "group")
        -- Badges share the icon's height with the rate.
        local rate_y = badges and shows_rate and 8 or L.label_above and 16 or 14
        if badges then
          draw_badges(canvas, badges, n.x, iy + (shows_rate and 24 or 16), theme)
        end
        if L.label_above then
          local width = View.node_label_width(L, n)
          label(chart.name(n), n.x, (n.top or (iy - 18)) + 8, width, 12, theme.title, "ssk-export-bold")
          if shows_rate then
            label(rate, n.x + size + 6, iy + rate_y, math.max(1, width - size - 6), 12, theme.subtitle, "ssk-export")
          end
        else
          label(rate, n.x + size + 3, iy + rate_y, 80, 12, theme.title, "ssk-export-bold")
        end
        for _, loop in ipairs(n.loops) do
          if not loop.routed then
            label("↺", n.x - 18, iy + 14, 18, 14, theme.title, "ssk-export-bold")
            break
          end
        end
      end
    end
  end
  for ci, tier in ipairs(L.col_tiers) do
    label(chart.heading(L, us, tier, ci), cx[ci], 15, (us.neighborhood or L.column_labels) and L.label_w[ci] * (ci == #L.col_tiers and 2 or 1) or 60, 12, theme.faint,
      "ssk-export-bold")
  end
end

---------------------------------------------------------------------------
-- a scene: compact ones are drawn at once, the others when their texts are known
---------------------------------------------------------------------------
-- title/subtitle: LocalisedStrings above the chart. style: see Export.STYLES.
-- Returns plain data, or nil for an empty chart. Never changes L.
function Scene.build(L, us, title, subtitle, show_markers, style, watermark, theme_id, defer)
  local theme = Themes.resolve(theme_id)
  local canvas = new_canvas(theme)
  draw_chart(canvas, L, us, show_markers, nil, theme)
  if canvas.x0 > canvas.x1 then return nil end
  local scene = { texts = canvas.texts, title = title, subtitle = subtitle, watermark = watermark, theme = theme.id }
  if style and style ~= "compact" then
    if defer then
      scene.collection = Cards.begin_collect(us, style)
      scene.collection.details = L.details
    else scene.contents = Cards.collect(L, us, style) end
    -- Card contents hold the machine census as text. The layout used after
    -- translation needs geometry only, so leave live cell members behind.
    scene.layout, scene.chart, scene.markers = {}, us, show_markers
    for key, value in pairs(L) do if key ~= "details" then scene.layout[key] = value end end
  else
    scene.shapes, scene.sprites = canvas.shapes, canvas.sprites
    scene.x0, scene.y0, scene.x1, scene.y1 = canvas.x0, canvas.y0, canvas.x1, canvas.y1
  end
  return scene
end

function Scene.collect_step(scene, limit)
  scene.contents = Cards.collect_step(scene.layout, scene.chart, scene.collection, limit)
  if scene.contents then scene.collection = nil end
  return scene.contents ~= nil
end

-- The same caption always gives the same key.
local function caption_key(caption)
  if type(caption) ~= "table" then return type(caption) .. ":" .. tostring(caption) end
  local parts = {}
  for i = 1, #caption do parts[i] = caption_key(caption[i]) end
  return "{" .. table.concat(parts, "\1") .. "}"
end

-- Every caption that needs a translation, once each and in a stable order.
function Scene.strings(scene)
  local strings, seen = {}, {}
  local function add(caption)
    if type(caption) ~= "table" then return end
    local key = caption_key(caption)
    if seen[key] then return end
    seen[key] = true
    strings[#strings + 1] = caption
  end
  add(scene.title)
  add(scene.subtitle)
  add(scene.watermark)
  for _, text in ipairs(scene.texts) do add(text.text) end
  if scene.contents then
    for _, caption in ipairs(Cards.texts(scene.contents)) do add(caption) end
  end
  return strings
end

local function plain_reader(known)
  return function(caption)
    local translated = type(caption) == "table" and known[caption_key(caption)] or nil
    return single_line(translated or fallback_text(caption)), translated ~= nil or type(caption) ~= "table"
  end
end

local function card_kit(theme, known, data, widths)
  local canvas = new_canvas(theme, data)
  canvas.plain, canvas.clip = plain_reader(known), Scene.fit
  function canvas.width(text, size)
    widths[text] = widths[text] or Scene.text_width(text, 1)
    return widths[text] * size
  end
  return canvas
end

function Scene.begin_finish(scene, translated, strings)
  local state = { known = {}, cards = {}, card = 1, text = 1, widths = {} }
  for i, caption in ipairs(strings or Scene.strings(scene)) do state.known[caption_key(caption)] = translated[i] end
  if scene.contents then
    local blocks = {}
    local function add(list)
      for _, block in ipairs(list) do blocks[#blocks + 1] = block end
    end
    if scene.contents.nodes then
      for _, col in ipairs(scene.layout.cols) do
        for _, node in ipairs(col) do add(scene.contents.nodes[node.key]) end
      end
    else
      for _, tier in ipairs(scene.contents.tiers) do add(tier.blocks) end
    end
    state.input, state.blocks, state.measured, state.block = scene, blocks, {}, 1
    state.measure_progress = {}
  else
    state.scene = scene
  end
  return state
end

local function place_cards(state)
  local scene = state.input
  local theme = Themes.resolve(scene.theme)
  local canvas = card_kit(theme, state.known, nil, state.widths)
  canvas.measure = state.measured
  function canvas.card(_, block, x, y, w, opts)
    local h = math.max(Cards.height(block), opts and opts.height or 0)
    state.cards[#state.cards + 1] = { block = block, x = x, y = y, w = w, opts = opts, height = h }
    canvas.grow(x, y, w, h)
    return h
  end
  local L, us, contents = scene.layout, scene.chart, scene.contents
  if contents.style == "cards" then Cards.draw_chart(canvas, L, us, contents, scene.markers, theme)
  else
    Cards.draw_tiers(canvas, L, contents, function(layout, badge_rows)
      draw_chart(canvas, layout, us, scene.markers, badge_rows, theme)
      local bottom = canvas.y1
      for _, text in ipairs(canvas.texts) do bottom = math.max(bottom, text.y + text.size * 0.7) end
      return bottom
    end, theme)
  end
  state.scene = canvas.data
  state.scene.title, state.scene.subtitle, state.scene.watermark, state.scene.theme =
    scene.title, scene.subtitle, scene.watermark, theme.id
  state.input, state.blocks, state.measured, state.measure_progress = nil, nil, nil, nil
end

-- Card placement uses the whole layout. Emitting card drawings and fitting
-- the remaining chart labels use separate cursors on plain saved data.
function Scene.finish_step(state, limit)
  if state.input then
    local kit = card_kit(Themes.resolve(state.input.theme), state.known, nil, state.widths)
    while limit > 0 and state.block <= #state.blocks do
      local block = state.blocks[state.block]
      local width
      width, limit = Cards.measure(kit, block, state.measure_progress, limit)
      if width then
        state.measured[block] = width
        state.block, state.measure_progress = state.block + 1, {}
      end
    end
    if state.block <= #state.blocks then return end
    place_cards(state)
  end
  local scene = state.scene
  local theme = Themes.resolve(scene.theme)
  local canvas = card_kit(theme, state.known, scene, state.widths)
  while limit > 0 and state.card <= #state.cards do
    local card = state.cards[state.card]
    state.draw_progress = state.draw_progress or { height = card.height }
    local _, done
    _, done, limit = Cards.draw(canvas, card.block, card.x, card.y, card.w, card.opts, theme, state.draw_progress, limit)
    if done then state.card, state.draw_progress = state.card + 1, nil end
  end
  if state.card <= #state.cards then return end
  local plain_text = canvas.plain
  local stop = math.min(#scene.texts, state.text + limit - 1)
  for i = state.text, stop do
    local text = scene.texts[i]
    local width = text.limit
    if not text.fitted then text.text, text.size, width = Scene.fit(plain_text(text.text), text.size, width) end
    local left = text.align == "center" and text.x - width / 2 or text.align == "right" and text.x - width or text.x
    canvas.grow(left, text.y - text.size * 0.7, width, text.size * 1.4)
  end
  state.text = stop + 1
  if state.text <= #scene.texts then return end
  local x0, y0, x1, y1 = scene.x0, scene.y0, scene.x1, scene.y1
  local watermark = scene.watermark
  y0 = y0 - HEADER
  for _, spec in ipairs({ { scene.title, TITLE_SIZE, "ssk-export-title", theme.title, 10 },
      { scene.subtitle, SUBTITLE_SIZE, "ssk-export", theme.subtitle, 30 } }) do
    local plain, known = plain_text(spec[1])
    local size = spec[2]
    if not known then plain, size = Scene.fit(plain, size, math.max(300, x1 - x0)) end
    x1 = math.max(x1, x0 + Scene.text_width(plain, size))
    scene.texts[#scene.texts + 1] = { text = plain, x = x0, y = y0 + spec[5], size = size, font = spec[3], color = spec[4] }
  end
  if watermark then
    local plain, known = plain_text(watermark)
    local size = WATERMARK_SIZE
    local half_line = size * 0.7
    if not known then plain, size = Scene.fit(plain, size, math.max(300, x1 - x0), true) end
    x1 = math.max(x1, x0 + Scene.text_width(plain, size, true))
    scene.texts[#scene.texts + 1] = { text = plain, x = x1, y = y1 + WATERMARK_GAP + half_line,
      size = size, font = "ssk-export", color = theme.watermark, align = "right", literal = true }
    y1 = y1 + WATERMARK_GAP + 2 * half_line
  end
  scene.x, scene.y = math.floor(x0 - PAD), math.floor(y0 - PAD)
  scene.w, scene.h = math.ceil(x1 + PAD) - scene.x, math.ceil(y1 + PAD) - scene.y
  local background = { x = scene.x - PAD, y = scene.y - PAD, w = scene.w + 2 * PAD, h = scene.h + 2 * PAD,
    color = theme.background }
  if theme.grid_line then
    local shapes = { background }
    local step = math.max(32, math.ceil(math.max(scene.w, scene.h) / 80))
    for x = step, scene.w - 1, step do
      shapes[#shapes + 1] = { x = scene.x + x, y = scene.y, w = 1, h = scene.h, color = theme.grid_line }
    end
    for y = step, scene.h - 1, step do
      shapes[#shapes + 1] = { x = scene.x, y = scene.y + y, w = scene.w, h = 1, color = theme.grid_line }
    end
    for _, shape in ipairs(scene.shapes) do shapes[#shapes + 1] = shape end
    scene.shapes = shapes
  else
    table.insert(scene.shapes, 1, background)
  end
  return scene
end

function Scene.finish(scene, translated)
  -- A direct caller may finish the same input more than once.
  local input = {}
  for key, value in pairs(scene) do input[key] = value end
  if not input.contents then
    input.shapes, input.texts = {}, {}
    for i, shape in ipairs(scene.shapes) do input.shapes[i] = shape end
    for i, text in ipairs(scene.texts) do
      local copy = {}
      for key, value in pairs(text) do copy[key] = value end
      input.texts[i] = copy
    end
  end
  return Scene.finish_step(Scene.begin_finish(input, translated), math.huge)
end

return Scene
