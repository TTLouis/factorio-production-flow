package.path = "./?.lua;" .. package.path
local Palette, Sprites = require("shared.palette"), require("shared.sprites")
local View = require("scripts.view")

assert(Palette.NCAT == 24 and Palette.count <= 99)
assert(Palette.material("electricity/power#power-output") == 3 and Palette.material("electricity/heat#power-flow") == 5)

local sprites, inputs = {}, {}
data = { raw = { ["gui-style"] = { default = {} } } }
function data:extend(prototypes)
  for _, prototype in ipairs(prototypes) do
    if prototype.type == "sprite" then
      assert(not sprites[prototype.name], "Duplicate sprite " .. prototype.name)
      sprites[prototype.name] = prototype
    elseif prototype.type == "custom-input" then
      assert(not inputs[prototype.name], "Duplicate custom input " .. prototype.name)
      inputs[prototype.name] = prototype
    end
  end
end
mods = {}
dofile("data.lua")
for _, zoom in ipairs({{"in","up"},{"out","down"}}) do
  local input = assert(inputs["ssk-sankey-zoom-" .. zoom[1]])
  assert(input.key_sequence == "CONTROL + mouse-wheel-" .. zoom[2] and input.consuming == "none")
  assert(not input.block_modifiers and input.localised_name[2][1] == "production-flow.ui-full-sankey"
    and input.localised_name[4][1] == "production-flow.sankey-zoom-" .. zoom[1])
end
for color = 1, Palette.count do
  assert(sprites[Sprites.return_line(color)] and sprites[string.format("ssk-bg-c%02d", color)])
  for _, direction in ipairs(Sprites.DIRS) do
    for step = 1, Sprites.steps.count do assert(sprites[Sprites.name(direction, step, color)]) end
  end
  for _, corner in ipairs(Sprites.steps.elbow_corners) do
    for step = 1, Sprites.steps.elbow_steps do assert(sprites[Sprites.elbow_name(corner, step, color)]) end
  end
end

local L = { nodes = {}, cols = { {}, {}, {} }, links = {} }
local function node(column, key, kind)
  local col = L.cols[column]
  local n = { key = key, y = #col, ins = {}, outs = {}, kind = kind }
  L.nodes[key], col[#col + 1] = n, n
  return n
end
local function link(a, b)
  local l = { a = a, b = b }
  a.outs[#a.outs + 1], b.ins[#b.ins + 1], L.links[#L.links + 1] = l, l, l
end

local recipe = node(2, "recipe/contrast", "recipe")
for i = 1, 15 do
  link(node(1, "item/source-" .. i), recipe)
  link(recipe, node(3, "item/product-" .. i))
end
local folded = node(3, "folded/other", "folded")
link(recipe, folded)
local us = { neighborhood = true, color_mode = "contrast", colors = { [recipe.key] = 7 } }
View.assign_colors(L, us)
local assigned, distinct = {}, {}
for key, n in pairs(L.nodes) do
  assigned[key] = n.color
  if n ~= folded then distinct[n.color] = true end
end
local count = 0
for _ in pairs(distinct) do count = count + 1 end
assert(count == Palette.NCAT, "Least-used colours must spread the chart across the full palette")
assert(recipe.color == 7 and folded.color == Palette.INSPECTOR_FOLDED)
for _, col in ipairs(L.cols) do
  for i = 2, #col do assert(col[i].color ~= col[i - 1].color, "Adjacent bars share a colour") end
end
for i = 1, #recipe.ins do
  local a = recipe.ins[i].a
  assert(a.color ~= recipe.color, "Directly connected nodes share a colour")
  for j = i + 1, #recipe.ins do assert(a.color ~= recipe.ins[j].a.color, "Inputs share a colour") end
end
for i = 1, #recipe.outs do
  local b = recipe.outs[i].b
  assert(b.color ~= recipe.color, "Directly connected nodes share a colour")
  for j = i + 1, #recipe.outs do assert(b.color ~= recipe.outs[j].b.color, "Outputs share a colour") end
end
View.assign_colors(L, us)
for key, n in pairs(L.nodes) do assert(n.color == assigned[key], "Contrast colour shifted on refresh") end
print("PALETTE OK: 24 hues, data-stage sprites, semantic power colours and stable graph contrast")
