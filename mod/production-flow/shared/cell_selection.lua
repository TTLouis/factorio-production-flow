local Selection = {
  tool = "ssk-cell-selection",
  stop_tool = "ssk-cell-stop-selection",
  buffer_tool = "ssk-cell-buffer-selection",
  click = "ssk-cell-click",
  types = { "assembling-machine", "furnace", "rocket-silo" },
  stop_types = { "train-stop", "container", "logistic-container", "storage-tank" },
  buffer_types = { "container", "logistic-container", "storage-tank" },
}

function Selection.in_scope(entity, force, surface_index)
  return entity.valid and entity.force == force
    and (entity.surface_index or (entity.surface and entity.surface.index)) == surface_index
end

local generators = { "generator", "solar-panel", "burner-generator", "fusion-generator" }
local reserves = { "accumulator", "storage-tank", "boiler", "fusion-reactor" }
local heat_buffers = { "reactor", "heat-pipe", "heat-interface" }
Selection.power_types, Selection.power_equipment = {}, {}
Selection.generators, Selection.reserves, Selection.heat_buffers = {}, {}, {}
for _, kind in ipairs(heat_buffers) do
  Selection.heat_buffers[kind] = true
  reserves[#reserves + 1] = kind
end
for i, types in ipairs({ generators, reserves }) do
  local group = i == 1 and Selection.generators or Selection.reserves
  for _, kind in ipairs(types) do
    group[kind], Selection.power_equipment[kind] = true, true
    Selection.power_types[#Selection.power_types + 1] = kind
  end
end

Selection.initial_types = {}
local seen = {}
for _, types in ipairs({ Selection.types, Selection.stop_types, Selection.power_types }) do
  for _, kind in ipairs(types) do
    if not seen[kind] then
      seen[kind] = true
      Selection.initial_types[#Selection.initial_types + 1] = kind
    end
  end
end

return Selection
