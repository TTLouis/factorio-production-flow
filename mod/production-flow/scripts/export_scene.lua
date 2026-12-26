-- Turns a finished chart layout into plain drawing operations for an exported
-- image. Positions are layout pixels, exactly as the window's chart uses them.
-- The result holds no engine objects, so a job can keep it in storage.
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")
local View = require("scripts.view")
local Geometry = require("scripts.ribbon_geometry")
local Cards = require("scripts.export_cards")
local palette = require("shared.palette")
local Colors = require("shared.plot_colors")

local Scene = {}

-- Pixel sizes of the export fonts declared in data.lua.
Scene.FONTS = { ["ssk-export"] = 24, ["ssk-export-bold"] = 24, ["ssk-export-title"] = 36 }

local PAD, HEADER = 24, 52
local TITLE_SIZE, SUBTITLE_SIZE = 18, 12
local WATERMARK_SIZE, WATERMARK_GAP = 11, 18
local MIN_SHRINK = 0.75 -- smaller names are shortened instead
local ICON_INSET = 2
local WHITE, SOFT, FAINT = { 1, 1, 1 }, { 0.75, 0.75, 0.75 }, { 0.6, 0.6, 0.6 }
local SLOT_EDGE = { r = 0.05, g = 0.05, b = 0.055, a = 1 }
local SLOT = { r = 0.23, g = 0.23, b = 0.24, a = 1 }

local function return_color(index)
  local rgb = palette.rgb(index)
  return { r = (rgb[1] / 255 + 1) / 2, g = (rgb[2] / 255 + 1) / 2, b = (rgb[3] / 255 + 1) / 2, a = 1 }
end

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
function Scene.fit(text, size, limit)
  text = single_line(text)
  if limit <= 0 then return "", size, 0 end
  local units, rich = measure(text)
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
  return clipped, size, Scene.text_width(clipped, size)
end

---------------------------------------------------------------------------
-- drawing operations
---------------------------------------------------------------------------
-- A list of drawing operations and the area they cover.
local function new_canvas()
  local c = { shapes = {}, sprites = {}, texts = {}, x0 = math.huge, y0 = math.huge, x1 = -math.huge, y1 = -math.huge }
  function c.grow(x, y, w, h)
    c.x0, c.y0, c.x1, c.y1 = math.min(c.x0, x), math.min(c.y0, y), math.max(c.x1, x + w), math.max(c.y1, y + h)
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
      c.rect(x + (outgoing and (step - 1) * width or View.STUB - step * width), y, width, h, palette.tint(palette.GREY, alpha))
    end
  end
  c.return_color = return_color
  return c
end

-- Recipe badges beside a node's icon, as many as the row holds.
local function draw_badges(canvas, tags, hint, x, y, limit)
  local right = x + limit
  for _, tag in ipairs(tags or {}) do
    local plain = canvas.plain(tag.text)
    local width = (plain and math.ceil(canvas.width(plain, 10)) or 24) + 9
    if x + width > right then break end
    canvas.rect(x, y - 7, width, 14, SLOT_EDGE)
    canvas.rect(x + 1, y - 6, width - 2, 12, Cards.header_color(tag.color))
    canvas.label(tag.text, x + width / 2, y, width - 4, 10, Cards.TITLE_COLOR, "ssk-export-bold", "center")
    x = x + width + 3
  end
  if hint and right - x > 30 then canvas.label(hint, x + 2, y, right - x - 2, 11, SOFT, "ssk-export") end
end

-- The ordinary chart. contents adds the recipe badges of the "tier_legend" style.
local function draw_chart(canvas, L, us, show_markers, contents)
  local chart, cx = SK.chart, L.col_x
  local rect, icon, label, stub = canvas.rect, canvas.icon, canvas.label, canvas.stub
  for _, ln in ipairs(L.lane_list or {}) do
    local left = cx[ln.c0] - View.LANE_LEFT
    rect(left, ln.y0, cx[ln.c1] + View.NODE_W + View.LANE_RIGHT - left, ln.h, palette.tint(ln.color, 0.10))
    rect(left, ln.y0, 4, ln.h, palette.tint(ln.color, 0.35))
    label(ln.name, left + 10, ln.y0 + 12, 220, 14, { 0.85, 0.85, 0.85 }, "ssk-export-bold")
    if ln.titled then
      for _, sb in ipairs(ln.sub_list) do
        local from, to = cx[sb.c0] - View.LANE_LEFT + 10, cx[sb.c1] + View.NODE_W + View.LANE_RIGHT - 10
        rect(from, sb.y0, to - from, sb.h, palette.tint(ln.color, 0.10))
        rect(from, sb.y0, to - from, 1, palette.tint(ln.color, 0.35))
        label(sb.name, from + 4, sb.y0 + 8, 200, 12, SOFT, "ssk-export")
      end
    end
  end

  -- One mesh per link keeps the pieces of a long ribbon free of seams.
  local meshes = {}
  local function ribbon(l, xa, xb, link)
    if xb <= xa then return end
    local key = Loc.join(l.from, ">", l.to)
    meshes[key] = canvas.ribbon(Geometry.route(l, xa, xb, l.y1, l.y2), palette.tint(palette.muted(chart.color(us, link))), meshes[key])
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
    for _, bar in ipairs(bars) do rect(bar.x, bar.y, bar.w, bar.h, return_color(bar.color)) end
    for _, entry in ipairs(late) do
      label(entry[5].caption, entry[1], entry[2] + entry[4] / 2, entry[3], 12, SOFT, "ssk-export")
    end
  end

  for _, col in ipairs(L.cols) do
    for _, n in ipairs(col) do
      if n.stub_out > 0 then stub(n.x + View.NODE_W, n.stub_out_y, n.t_stub_out, true) end
      if n.stub_in > 0 then stub(n.x - View.STUB, n.stub_in_y, n.t_stub_in) end
      if n.is_cell then
        local half = n.width / 2
        local function stack(segments, inputs, x)
          if #segments == 0 then rect(x, n.y, half, n.h, palette.tint(palette.GREY, 1)) end
          for _, sg in ipairs(segments) do
            local center = (inputs and sg.y2 or sg.y1) + sg.t / 2
            rect(x, center - sg.cell_band_h / 2, half, sg.cell_band_h, palette.tint(chart.color(us, sg.link), 1))
            icon(chart.sprite(inputs and sg.link.a or sg.link.b), x + (half - View.CELL_ICON) / 2,
              center - View.CELL_ICON / 2, View.CELL_ICON)
          end
        end
        stack(chart.cell_inputs(n), true, n.x)
        stack(n.fouts, false, n.x + half)
        label(n.cell_name, n.x + n.width / 2, n.top + 9, L.label_w[n.ci], 14, WHITE, "ssk-export-bold", "center")
        canvas.grow(n.x, n.top, n.width, n.h)
      else
        local color, size = palette.tint(n.color or n.ginfo.color, 1), View.NODE_W
        local iy = n.y - size - View.ICON_GAP
        rect(n.x, n.y, size, n.h, color)
        rect(n.x + size / 2 - 1, iy + size, 2, View.ICON_GAP, color)
        rect(n.x, iy, size, size, SLOT)
        icon(chart.sprite(n), n.x + ICON_INSET, iy + ICON_INSET, size - 2 * ICON_INSET)
        local rate = chart.rate(L, us, n)
        local tags = contents and contents.tags[n.key]
        local hint = contents and contents.hints[n.key]
        local shows_rate = not L.label_above or chart.usage(us, n) or (n.kind ~= "recipe" and n.kind ~= "group")
        -- Badges share the icon's height with the rate.
        local rate_y = tags and shows_rate and 8 or L.label_above and 16 or 14
        if tags or hint then
          draw_badges(canvas, tags, hint, n.x + size + 6, iy + (shows_rate and 24 or 16),
            L.label_above and View.node_label_width(L, n) - size - 6 or 80)
        end
        if L.label_above then
          local width = View.node_label_width(L, n)
          label(chart.name(n), n.x, (n.top or (iy - 18)) + 8, width, 12, WHITE, "ssk-export-bold")
          if shows_rate then
            label(rate, n.x + size + 6, iy + rate_y, math.max(1, width - size - 6), 12, SOFT, "ssk-export")
          end
        else
          label(rate, n.x + size + 3, iy + rate_y, 80, 12, WHITE, "ssk-export-bold")
        end
        for _, loop in ipairs(n.loops) do
          if not loop.routed then
            label("↺", n.x - 18, iy + 14, 18, 14, WHITE, "ssk-export-bold")
            break
          end
        end
      end
    end
  end
  for ci, tier in ipairs(L.col_tiers) do
    label(chart.heading(L, us, tier, ci), cx[ci], 15, (us.neighborhood or L.column_labels) and L.label_w[ci] * (ci == #L.col_tiers and 2 or 1) or 60, 12, FAINT,
      "ssk-export-bold")
  end
end

---------------------------------------------------------------------------
-- a scene: compact ones are drawn at once, the others when their texts are known
---------------------------------------------------------------------------
-- title/subtitle: LocalisedStrings above the chart. style: see Export.STYLES.
-- Returns plain data, or nil for an empty chart. Never changes L.
function Scene.build(L, us, title, subtitle, show_markers, style, watermark)
  local canvas = new_canvas()
  draw_chart(canvas, L, us, show_markers)
  if canvas.x0 > canvas.x1 then return nil end
  local scene = { texts = canvas.texts, title = title, subtitle = subtitle, watermark = watermark }
  if style and style ~= "compact" then
    scene.contents = Cards.collect(L, us, style)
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

local function draw_detailed(scene, plain)
  local canvas, widths = new_canvas(), {}
  canvas.plain, canvas.clip = plain, Scene.fit
  function canvas.width(text, size)
    widths[text] = widths[text] or Scene.text_width(text, 1)
    return widths[text] * size
  end
  local L, us, contents = scene.layout, scene.chart, scene.contents
  if contents.style == "cards" then Cards.draw_chart(canvas, L, us, contents, scene.markers)
  else
    Cards.draw_tiers(canvas, L, contents, function(layout)
      draw_chart(canvas, layout, us, scene.markers, contents)
      local bottom = canvas.y1
      for _, text in ipairs(canvas.texts) do bottom = math.max(bottom, text.y + text.size * 0.7) end
      return bottom
    end)
  end
  return { shapes = canvas.shapes, sprites = canvas.sprites, texts = canvas.texts, title = scene.title, subtitle = scene.subtitle,
    x0 = canvas.x0, y0 = canvas.y0, x1 = canvas.x1, y1 = canvas.y1 }
end

-- translated[i] is the player's text for Scene.strings()[i], or nil when it did
-- not arrive. Untranslated captions still draw in the player's language, unfitted.
-- Returns the scene to paint, with its image bounds.
function Scene.finish(scene, translated)
  local known = {}
  for i, caption in ipairs(Scene.strings(scene)) do known[caption_key(caption)] = translated[i] end
  local function plain_text(caption)
    local plain = type(caption) == "table" and known[caption_key(caption)] or nil
    if type(caption) == "string" then plain = caption end
    return plain and single_line(plain)
  end
  local watermark = scene.watermark
  if scene.contents then scene = draw_detailed(scene, plain_text) end
  local x0, y0, x1, y1 = scene.x0, scene.y0, scene.x1, scene.y1
  for _, text in ipairs(scene.texts) do
    local plain, width = not text.fitted and plain_text(text.text), text.limit
    if plain then text.text, text.size, width = Scene.fit(plain, text.size, text.limit) end
    local left = text.align == "center" and text.x - width / 2 or text.align == "right" and text.x - width or text.x
    x0, x1 = math.min(x0, left), math.max(x1, left + width)
    y0, y1 = math.min(y0, text.y - text.size * 0.7), math.max(y1, text.y + text.size * 0.7)
  end
  y0 = y0 - HEADER
  for _, spec in ipairs({ { scene.title, TITLE_SIZE, "ssk-export-title", WHITE, 10 },
      { scene.subtitle, SUBTITLE_SIZE, "ssk-export", SOFT, 30 } }) do
    local plain = plain_text(spec[1])
    x1 = math.max(x1, x0 + (plain and Scene.text_width(plain, spec[2]) or 300))
    scene.texts[#scene.texts + 1] = { text = plain or spec[1], x = x0, y = y0 + spec[5], size = spec[2], font = spec[3], color = spec[4] }
  end
  if watermark then
    local plain = plain_text(watermark)
    local half_line = WATERMARK_SIZE * 0.7
    -- If the translation did not arrive, leave room for the credit and the
    -- maximum note width while Factorio resolves the caption itself.
    local width = plain and Scene.text_width(plain, WATERMARK_SIZE, true) or (64 + 120) * WATERMARK_SIZE * 1.1
    x1 = math.max(x1, x0 + width)
    scene.texts[#scene.texts + 1] = { text = plain or watermark, x = x1, y = y1 + WATERMARK_GAP + half_line,
      size = WATERMARK_SIZE, font = "ssk-export", color = FAINT, align = "right", literal = true }
    y1 = y1 + WATERMARK_GAP + 2 * half_line
  end
  scene.x, scene.y = math.floor(x0 - PAD), math.floor(y0 - PAD)
  scene.w, scene.h = math.ceil(x1 + PAD) - scene.x, math.ceil(y1 + PAD) - scene.y
  table.insert(scene.shapes, 1, { x = scene.x - PAD, y = scene.y - PAD, w = scene.w + 2 * PAD, h = scene.h + 2 * PAD,
    color = Colors.background })
  return scene
end

return Scene
