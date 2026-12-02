local Graph = require("scripts.graph")

local M = {}

function M.yield(amount, normal, minimum)
  return math.max(amount, minimum) / math.max(1, normal)
end

function M.drill_rates(mining_speed, speed_bonus, productivity_bonus, mining_time, drain_percent, yield, fluid_amount)
  local cycles = mining_time > 0 and mining_speed * math.max(0, 1 + speed_bonus) / mining_time or 0
  -- Productivity already includes force research, modules and beacons.
  local output = cycles * yield
  -- The mining drill consumes one fluid unit per ten units of mineable fluid_amount.
  return output, output * productivity_bonus, cycles * drain_percent / 100, cycles * fluid_amount / 10
end

function M.product(mineable, key)
  local amount, eligible = 0, 0
  for _, product in ipairs(mineable.products) do
    if product.type .. "/" .. product.name == key then
      local base, bonus = Graph.expected_product(product)
      amount, eligible = amount + base, eligible + bonus
    end
  end
  return amount, eligible
end

return M
