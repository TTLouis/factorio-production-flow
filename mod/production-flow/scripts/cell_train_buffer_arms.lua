local BELTS = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true,
  ["lane-splitter"] = true, loader = true, ["loader-1x1"] = true }
local CHESTS = { container = true, ["logistic-container"] = true, ["linked-container"] = true }

-- incoming means a belt feeds a registered chest; false means a chest feeds a belt.
return function(buffers, name, incoming)
  local result, seen = {}, {}
  for _, chest in pairs(buffers or {}) do
    if chest.valid and CHESTS[chest.type] then
      local box = chest.bounding_box
      local area = {{box.left_top.x - 8, box.left_top.y - 8}, {box.right_bottom.x + 8, box.right_bottom.y + 8}}
      for _, arm in pairs(chest.surface.find_entities_filtered {area = area, type = "inserter", force = chest.force}) do
        if arm.valid and arm.unit_number and not seen[arm.unit_number] then
          seen[arm.unit_number] = true
          local belt = incoming and arm.pickup_target or arm.drop_target
          local target = incoming and arm.drop_target or arm.pickup_target
          if target and target.valid and buffers[target.unit_number] == target and CHESTS[target.type]
            and belt and belt.valid and belt.unit_number and BELTS[belt.type]
            and arm.force == target.force and arm.force == belt.force
            and arm.surface == target.surface and arm.surface == belt.surface then
            local allowed, uncertain = true, false
            if arm.use_filters then
              local matched = false
              for i = 1, arm.filter_slot_count do
                local filter = arm.get_filter(i)
                if filter then
                  if filter.quality and (not filter.name or filter.name == name) then uncertain = true end
                  if filter.name == name then matched = true end
                end
              end
              allowed = matched ~= (arm.inserter_filter_mode == "blacklist")
            end
            if allowed or uncertain then
              if arm.disabled_by_script
                or arm.get_circuit_network(defines.wire_connector_id.circuit_red)
                or arm.get_circuit_network(defines.wire_connector_id.circuit_green) then uncertain = true end
              local id = belt.unit_number
              local endpoint = result[id]
              if uncertain then result[id] = false
              elseif endpoint ~= false and arm.inserter_target_pickup_count > 0 then
                if not incoming and endpoint then
                  result[id] = false
                else
                  if not endpoint then endpoint = {}; result[id] = endpoint end
                  endpoint[#endpoint + 1] = arm
                end
              end
            end
          end
        end
      end
    end
  end
  return result
end
