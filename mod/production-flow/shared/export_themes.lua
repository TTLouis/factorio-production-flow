local palette = require("shared.palette")
local Colors = require("shared.plot_colors")

local Themes = {
  IDS = { "dark", "light", "print", "blueprint", "oled", "industrial", "slate" },
  DEFAULT = "dark",
}

local function hex(value)
  return { r = math.floor(value / 65536) / 255, g = math.floor(value / 256) % 256 / 255,
    b = value % 256 / 255, a = 1 }
end

local themes = {
  dark = {
    background = Colors.background,
    title = { 1, 1, 1 }, subtitle = { 0.75, 0.75, 0.75 }, faint = { 0.6, 0.6, 0.6 },
    lane_label = { 0.85, 0.85, 0.85 },
    slot = { r = 0.23, g = 0.23, b = 0.24, a = 1 },
    slot_edge = { r = 0.05, g = 0.05, b = 0.055, a = 1 },
    card_bg = hex(0x29282a), card_band = hex(0x303134), card_border = hex(0x0d0c0e),
    card_line = hex(0x3c3b3f), card_shadow = hex(0x121214), card_title = hex(0x181614),
    card_text = { 1, 1, 1 }, card_soft = { 0.82, 0.82, 0.82 },
    card_muted = { 0.62, 0.62, 0.62 }, card_accent = hex(0x7db4e8),
  },
  light = {
    background = hex(0xf6f5f1), title = hex(0x1a1d21), subtitle = hex(0x4c545e),
    faint = hex(0x757d87), slot = hex(0xe5e3dc), slot_edge = hex(0xbdb9ae),
    card_bg = hex(0xffffff), card_band = hex(0xf2f0ea), card_border = hex(0xc4c0b6),
    card_line = hex(0xe2dfd7), card_shadow = hex(0xd9d6cd), card_title = hex(0x14171a),
    card_text = hex(0x1b1f24), card_soft = hex(0x4a525c), card_muted = hex(0x656d78),
    card_accent = hex(0x1d64b8), watermark = hex(0x666f79),
  },
  print = {
    background = hex(0xffffff), title = hex(0x000000), subtitle = hex(0x3a4049),
    faint = hex(0x575f6b), watermark = hex(0x575f6b),
    slot = hex(0xf0f2f5), slot_edge = hex(0x88909c),
    card_bg = hex(0xffffff), card_band = hex(0xf3f4f6), card_border = hex(0x88909c),
    card_line = hex(0xcfd5dd), card_title = hex(0x000000),
    card_text = hex(0x111317), card_soft = hex(0x3a4049), card_muted = hex(0x575f6b),
    card_accent = hex(0x1453a3),
  },
  blueprint = {
    background = hex(0x0f2540), title = hex(0xf0f7ff), subtitle = hex(0xa4c7eb),
    faint = hex(0x6b97c4), slot = hex(0x18385e), slot_edge = hex(0x081729),
    card_bg = hex(0x132e4f), card_band = hex(0x193a61), card_border = hex(0x3d76b3),
    card_line = hex(0x244d7a), card_shadow = hex(0x081629), card_title = hex(0x0c1d33),
    card_text = hex(0xeef6ff), card_soft = hex(0xb5d3f2), card_muted = hex(0x93bce3),
    card_accent = hex(0x6ee2ff), grid_line = hex(0x17365b), watermark = hex(0x86b1dc),
  },
  oled = {
    background = hex(0x07080a), title = hex(0xffffff), subtitle = hex(0xd4d8df),
    faint = hex(0x98a0ad), slot = hex(0x1a1d24), slot_edge = hex(0x474e5c),
    card_bg = hex(0x13161d), card_band = hex(0x1b202b), card_border = hex(0x828c9e),
    card_line = hex(0x343c4d), card_shadow = hex(0x000000), card_title = hex(0x090a0c),
    card_text = hex(0xffffff), card_soft = hex(0xdce0e6), card_muted = hex(0xa3aab5),
    card_accent = hex(0x7cc7ff),
  },
  industrial = {
    background = hex(0x241f19), title = hex(0xffe6c0), subtitle = hex(0xcbb99e),
    faint = hex(0x8f816d), slot = hex(0x383027), slot_edge = hex(0x14100c),
    card_bg = hex(0x2e271f), card_band = hex(0x383026), card_border = hex(0x7a6140),
    card_line = hex(0x4f4234), card_shadow = hex(0x13100d), card_title = hex(0x1c1712),
    card_text = hex(0xf7efe2), card_soft = hex(0xd4c5b0), card_muted = hex(0xb3a086),
    card_accent = hex(0xf0a43b), watermark = hex(0xa6957e),
  },
  slate = {
    background = hex(0x222c3c), title = hex(0xeceff4), subtitle = hex(0xb8c4d4),
    faint = hex(0x8190a6), slot = hex(0x324056), slot_edge = hex(0x141b26),
    card_bg = hex(0x2a364a), card_band = hex(0x324056), card_border = hex(0x526785),
    card_line = hex(0x42546e), card_shadow = hex(0x141a24), card_title = hex(0x1d222b),
    card_text = hex(0xeceff4), card_soft = hex(0xc8d2e0), card_muted = hex(0x9fb2ca),
    card_accent = hex(0x88c0d0), watermark = hex(0x95a9c4),
  },
}

for _, id in ipairs(Themes.IDS) do
  local theme = themes[id]
  theme.id = id
  theme.watermark = theme.watermark or theme.faint
  theme.lane_label = theme.lane_label or theme.title
end

function Themes.resolve(id)
  return themes[id] or themes.dark
end

-- Mix the material hue into each theme without changing the shared game palette.
local function mix_rgb(rgb, weight, base)
  return {
    r = (rgb[1] * weight + base[1] * (1 - weight)) / 255,
    g = (rgb[2] * weight + base[2] * (1 - weight)) / 255,
    b = (rgb[3] * weight + base[3] * (1 - weight)) / 255,
    a = 1,
  }
end

local function mix(index, weight, base)
  return mix_rgb(palette.rgb(index), weight, base)
end

local function linear(channel)
  local value = channel / 255
  return value <= 0.04045 and value / 12.92 or ((value + 0.055) / 1.055) ^ 2.4
end

-- Increase HSL saturation, then lower lightness only for hues that are too bright on paper.
local function paper_hue(rgb, cap)
  local low, high = math.min(rgb[1], rgb[2], rgb[3]), math.max(rgb[1], rgb[2], rgb[3])
  local lightness = (low + high) / 2
  if low == high then return rgb end
  local saturation = math.min(1, 1.2 * (high - low) / (2 * math.min(lightness, 255 - lightness)))
  local function at(level)
    local chroma = 2 * math.min(level, 255 - level) * saturation
    local function channel(value)
      return level + chroma * ((value - low) / (high - low) - 0.5)
    end
    return { channel(rgb[1]), channel(rgb[2]), channel(rgb[3]) }
  end
  local function luminance(color)
    return 0.2126 * linear(color[1]) + 0.7152 * linear(color[2]) + 0.0722 * linear(color[3])
  end
  local color = at(lightness)
  if luminance(color) <= cap then return color end

  local lower, upper = 0, lightness
  for _ = 1, 12 do
    local middle = (lower + upper) / 2
    if luminance(at(middle)) <= cap then lower = middle else upper = middle end
  end
  return at(lower)
end

local white = { 255, 255, 255 }
local paper = {
  light = { base = { 246, 245, 241 }, cap = 0.46, ribbon = 0.62, returning = 0.92, colors = {} },
  print = { base = white, cap = 0.42, ribbon = 0.68, returning = 0.94, colors = {} },
}
for _, style in pairs(paper) do
  for index = 1, palette.count do style.colors[index] = paper_hue(palette.rgb(index), style.cap) end
end

local hues = {
  light = { header = 0.26, paper = { 255, 255, 255 } },
  print = { header = 0.24, paper = white },
  blueprint = { base = { 153, 213, 255 }, node = 0.88, ribbon = 0.78, returning = 0.54,
    header = 0.37, paper = { 220, 240, 255 } },
  oled = { base = { 255, 255, 255 }, node = 1, ribbon = 0.96, returning = 0.58,
    header = 0.36, paper = { 255, 255, 255 } },
  industrial = { base = { 226, 164, 95 }, node = 0.85, ribbon = 0.73, returning = 0.46,
    header = 0.42, paper = { 252, 244, 232 } },
  slate = { base = { 150, 175, 198 }, node = 0.78, ribbon = 0.62, returning = 0.42,
    ribbon_base = { 34, 44, 60 },
    header = 0.33, paper = { 219, 232, 247 } },
}

function Themes.node_color(theme, index)
  local style = paper[theme.id]
  if style then return mix_rgb(style.colors[index], 1, style.base) end
  local hue = hues[theme.id]
  return hue and mix(index, hue.node, hue.base) or palette.tint(index, 1)
end

function Themes.ribbon_color(theme, index)
  local style = paper[theme.id]
  if style then return mix_rgb(style.colors[index], style.ribbon, style.base) end
  local hue = hues[theme.id]
  return hue and mix(index, hue.ribbon, hue.ribbon_base or hue.base) or palette.tint(palette.muted(index))
end

function Themes.return_color(theme, index)
  local style = paper[theme.id]
  if style then return mix_rgb(style.colors[index], style.returning, style.base) end
  local hue = hues[theme.id]
  if hue then return mix(index, hue.returning, hue.base) end
  local rgb = palette.rgb(index)
  return { r = (rgb[1] / 255 + 1) / 2, g = (rgb[2] / 255 + 1) / 2, b = (rgb[3] / 255 + 1) / 2, a = 1 }
end

function Themes.header_color(theme, index)
  local hue = hues[theme.id]
  if hue then return mix(index, hue.header, hue.paper) end
  local rgb = palette.rgb(index)
  local function channel(value) return (value * 0.4 + 255 * 0.6) / 255 end
  return { r = channel(rgb[1]), g = channel(rgb[2]), b = channel(rgb[3]), a = 1 }
end

local function with_alpha(color, alpha)
  return { r = color.r * alpha, g = color.g * alpha, b = color.b * alpha, a = alpha }
end

function Themes.lane_fill(theme, index)
  if theme.id == "dark" then return palette.tint(index, 0.10) end
  return with_alpha(Themes.node_color(theme, index), 0.10)
end

function Themes.lane_edge(theme, index)
  if theme.id == "dark" then return palette.tint(index, 0.35) end
  return with_alpha(Themes.node_color(theme, index), 0.35)
end

local light_stub = hex(0x42474e)

function Themes.stub_color(theme, alpha)
  if paper[theme.id] then return with_alpha(light_stub, alpha) end
  return palette.tint(palette.GREY, alpha)
end

return Themes
