-- Turns a finished chart layout into plain drawing operations for an exported
-- image. Positions are layout pixels, exactly as the window's chart uses them.
-- The result holds no engine objects, so a job can keep it in storage.
local Loc = require("scripts.locale")
local SK = require("scripts.sankey_ui")
local View = require("scripts.view")
local Geometry = require("scripts.ribbon_geometry")
local palette = require("shared.palette")
local Colors = require("shared.plot_colors")

local Scene = {}

-- Pixel sizes of the export fonts declared in data.lua.
Scene.FONTS = { ["ssk-export"] = 24, ["ssk-export-bold"] = 24, ["ssk-export-title"] = 36 }

local PAD, HEADER = 24, 52
local TITLE_SIZE, SUBTITLE_SIZE = 18, 12
local MIN_SHRINK = 0.75 -- smaller names are shortened instead
local ICON_INSET = 2
local WHITE, SOFT, FAINT = { 1, 1, 1 }, { 0.75, 0.75, 0.75 }, { 0.6, 0.6, 0.6 }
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

-- Each rich-text icon is about one character square; other tags take no room.
function Scene.text_width(text, size)
  local icons = select(2, text:gsub("%[[%a%-]+=[^%]]*%]", "")) - select(2, text:gsub("%[color=[^%]]*%]", ""))
    - select(2, text:gsub("%[font=[^%]]*%]", ""))
  local width = icons * 1.3
  for character in text:gsub("%[/?[%a%-]+=?[^%]]*%]", ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    width = width + character_width(character)
  end
  return width * size
end

-- Shrink a long name slightly, then shorten it.
function Scene.fit(text, size, limit)
  local width = Scene.text_width(text, size)
  if width <= limit then return text, size, width end
  local scaled = math.max(MIN_SHRINK, limit / width)
  size, width = size * scaled, width * scaled
  if width <= limit + 0.01 then return text, size, width end
  if text:find("[", 1, true) then return text, size * limit / width, limit end
  local room, kept = limit - Scene.text_width("…", size), {}
  for character in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    room = room - character_width(character) * size
    if room < 0 then break end
    kept[#kept + 1] = character
  end
  return (table.concat(kept):gsub("%s+$", "")) .. "…", size, limit
end

---------------------------------------------------------------------------
-- drawing operations
---------------------------------------------------------------------------
-- title/subtitle: LocalisedStrings above the chart.
-- Returns {shapes, sprites, texts}; Scene.finish adds the image bounds.
function Scene.build(L, us, title, subtitle, show_markers)
  local chart, cx = SK.chart, L.col_x
  local shapes, sprites, texts = {}, {}, {}
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  local function grow(x, y, w, h)
    x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x + w), math.max(y1, y + h)
  end
  local function rect(x, y, w, h, color)
    if w <= 0 or h <= 0 then return end
    grow(x, y, w, h)
    shapes[#shapes + 1] = { x = x, y = y, w = w, h = h, color = color }
  end
  local function icon(sprite, x, y, size)
    if type(sprite) ~= "string" or not helpers.is_valid_sprite_path(sprite) then return end
    grow(x, y, size, size)
    sprites[#sprites + 1] = { sprite = sprite, x = x + size / 2, y = y + size / 2, size = size }
  end
  -- y is the middle of the line; limit keeps the text inside its column.
  local function label(caption, x, y, limit, size, color, font, align)
    texts[#texts + 1] = { text = caption, x = x, y = y, limit = limit, size = size, color = color, font = font, align = align }
  end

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
    local mesh = meshes[key]
    if not mesh then
      mesh = { pieces = {}, color = palette.tint(palette.muted(chart.color(us, link))) }
      meshes[key], shapes[#shapes + 1] = mesh, mesh
    end
    for _, piece in ipairs(Geometry.route(l, xa, xb, l.y1, l.y2)) do
      mesh.pieces[#mesh.pieces + 1] = piece
      local top = piece.kind == "curve" and math.min(piece.ya, piece.yb) or piece.y
      local height = piece.kind == "curve" and math.abs(piece.yb - piece.ya) + math.max(piece.t0, piece.t1 or 0) or piece.h
      grow(piece.x, top, piece.w, height)
    end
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

  local function stub(x, y, h, outgoing)
    local width = View.STUB / #palette.stub_alpha
    for step, alpha in ipairs(palette.stub_alpha) do
      rect(x + (outgoing and (step - 1) * width or View.STUB - step * width), y, width, h, palette.tint(palette.GREY, alpha))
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
        grow(n.x, n.top, n.width, n.h)
      else
        local color, size = palette.tint(n.color or n.ginfo.color, 1), View.NODE_W
        local iy = n.y - size - View.ICON_GAP
        rect(n.x, n.y, size, n.h, color)
        rect(n.x + size / 2 - 1, iy + size, 2, View.ICON_GAP, color)
        rect(n.x, iy, size, size, SLOT)
        icon(chart.sprite(n), n.x + ICON_INSET, iy + ICON_INSET, size - 2 * ICON_INSET)
        local rate = chart.rate(L, us, n)
        if L.label_above then
          local width = View.node_label_width(L, n)
          label(chart.name(n), n.x, (n.top or (iy - 18)) + 8, width, 12, WHITE, "ssk-export-bold")
          if chart.usage(us, n) or (n.kind ~= "recipe" and n.kind ~= "group") then
            label(rate, n.x + size + 6, iy + 16, math.max(1, width - size - 6), 12, SOFT, "ssk-export")
          end
        else
          label(rate, n.x + size + 3, iy + 14, 80, 12, WHITE, "ssk-export-bold")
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
  if x0 > x1 then return nil end
  return { shapes = shapes, sprites = sprites, texts = texts, title = title, subtitle = subtitle, x0 = x0, y0 = y0, x1 = x1, y1 = y1 }
end

-- Every caption that needs a translation, in a stable order.
function Scene.strings(scene)
  local strings = { scene.title, scene.subtitle }
  for _, text in ipairs(scene.texts) do strings[#strings + 1] = text.text end
  return strings
end

-- translated[i] is the player's text for Scene.strings()[i], or nil when it did
-- not arrive. Untranslated captions still draw in the player's language, unfitted.
function Scene.finish(scene, translated)
  local x0, y0, x1, y1 = scene.x0, scene.y0, scene.x1, scene.y1
  for i, text in ipairs(scene.texts) do
    local plain, width = translated[i + 2], text.limit
    if plain then text.text, text.size, width = Scene.fit(plain, text.size, text.limit) end
    local left = text.align == "center" and text.x - width / 2 or text.x
    x0, x1 = math.min(x0, left), math.max(x1, left + width)
    y0, y1 = math.min(y0, text.y - text.size * 0.7), math.max(y1, text.y + text.size * 0.7)
  end
  y0 = y0 - HEADER
  for i, spec in ipairs({ { scene.title, TITLE_SIZE, "ssk-export-title", WHITE, 10 },
      { scene.subtitle, SUBTITLE_SIZE, "ssk-export", SOFT, 30 } }) do
    local plain = translated[i]
    x1 = math.max(x1, x0 + (plain and Scene.text_width(plain, spec[2]) or 300))
    scene.texts[#scene.texts + 1] = { text = plain or spec[1], x = x0, y = y0 + spec[5], size = spec[2], font = spec[3], color = spec[4] }
  end
  scene.x, scene.y = math.floor(x0 - PAD), math.floor(y0 - PAD)
  scene.w, scene.h = math.ceil(x1 + PAD) - scene.x, math.ceil(y1 + PAD) - scene.y
  table.insert(scene.shapes, 1, { x = scene.x - PAD, y = scene.y - PAD, w = scene.w + 2 * PAD, h = scene.h + 2 * PAD,
    color = Colors.background })
  return scene
end

return Scene
