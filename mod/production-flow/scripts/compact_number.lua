local Loc = require("scripts.locale")

-- Keep the caller's existing precision below 1,000, and use three significant
-- digits for compact values. Promote rounded values at suffix boundaries.
local function plain_decimal(text)
  local sign, whole, fraction, exponent = text:match("^([+-]?)(%d+)%.?(%d*)[eE]([+-]?%d+)$")
  if not exponent then return text end
  local digits, position = whole .. fraction, #whole + tonumber(exponent)
  if position < -6 then return text end
  if position <= 0 then return sign .. "0." .. string.rep("0", -position) .. digits end
  if position >= #digits then return sign .. digits .. string.rep("0", position - #digits) end
  return sign .. digits:sub(1, position) .. "." .. digits:sub(position + 1)
end

local function compact(value, precision, zero_threshold, upper_k)
  if value == nil or value ~= value or math.abs(value) == math.huge then return "—" end
  if zero_threshold and math.abs(value) < zero_threshold then return "0" end
  local magnitude = math.abs(value)
  if magnitude < 1000 then return plain_decimal(string.format("%." .. precision .. "g", value)) end
  local divisor, suffix = 1000, "balance-k"
  if magnitude >= 1e9 then divisor, suffix = 1e9, "history-g"
  elseif magnitude >= 1e6 then divisor, suffix = 1e6, "balance-m" end
  local scaled = value / divisor
  local places = math.abs(scaled) < 10 and 2 or math.abs(scaled) < 100 and 1 or 0
  local rounded = tonumber(string.format("%." .. places .. "f", scaled))
  if math.abs(rounded) >= 1000 and divisor < 1e9 then
    divisor = divisor * 1000
    suffix = divisor == 1e6 and "balance-m" or "history-g"
    rounded, places = value / divisor, 2
  end
  local text = string.format("%." .. places .. "f", rounded)
  if places > 0 then text = text:gsub("0+$", ""):gsub("%.$", "") end
  return suffix == "balance-k" and (upper_k and Loc("rail-count-k", text) or Loc("balance-k", text))
    or suffix == "balance-m" and Loc("balance-m", text) or Loc("history-g", text)
end

return compact
