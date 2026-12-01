-- Two-phase simplex for max(c*x), with nonnegative variables and <= or = rows.
local Linear = {}
local CANCELLATION_EPS = 1e-14
local STAGNANT_EPS = 1e-15
local TABLEAU_EPS = 1e-14
local EMPTY_EQUALITY_EPS = 1e-13
local RESIDUAL_EPS = 4e-15
local ROUNDING_STEP = 2^-52
local MIN_STEP = 2^-1074

local function finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function keys(values)
  local ordered = {}
  for key in pairs(values) do ordered[#ordered + 1] = key end
  table.sort(ordered)
  return ordered
end

local function fix_zeros(constraints, row_keys, budget)
  local fixed, reductions = {}, {}
  local changed = true
  while changed do
    changed = false
    for i, constraint in ipairs(constraints) do
      if constraint.limit == 0 then
        local positive, negative = {}, {}
        budget.left = budget.left - #row_keys[i] - 1
        if budget.left < 0 then return nil end
        for _, j in ipairs(row_keys[i]) do
          local coefficient = constraint.coeffs[j]
          if not fixed[j] then
            if coefficient > 0 then positive[#positive + 1] = j end
            if coefficient < 0 then negative[#negative + 1] = j end
          end
        end
        local forced = #negative == 0 and positive or (constraint.eq and #positive == 0 and negative)
        if forced and #forced > 0 then
          for _, j in ipairs(forced) do fixed[j] = true end
          reductions[#reductions + 1] = {row = i, vars = forced}
          changed = true
        end
      end
    end
  end
  return fixed, reductions
end

local function restore_duals(constraints, row_keys, objective, duals, fixed, reductions)
  if #reductions == 0 then return true end
  local reduced = {}
  for j in pairs(fixed) do reduced[j] = objective[j] or 0 end
  for i, constraint in ipairs(constraints) do
    if duals[i] ~= 0 then
      for _, j in ipairs(row_keys[i]) do
        if fixed[j] then
          reduced[j] = reduced[j] - duals[i] * constraint.coeffs[j]
          if not finite(reduced[j]) then return nil end
        end
      end
    end
  end
  -- Undo reductions backwards. A forcing row only involves the variables it
  -- fixed and variables fixed earlier, so its dual preserves later reductions.
  for k = #reductions, 1, -1 do
    local reduction = reductions[k]
    local i = reduction.row
    local coeffs = constraints[i].coeffs
    local dual = 0
    for _, j in ipairs(reduction.vars) do
      dual = math.max(dual, reduced[j] / math.abs(coeffs[j]))
      reduced[j] = nil
    end
    if not finite(dual) then return nil end
    duals[i] = coeffs[reduction.vars[1]] < 0 and -dual or dual
    if dual ~= 0 then
      for _, j in ipairs(row_keys[i]) do
        if reduced[j] then
          reduced[j] = reduced[j] - duals[i] * coeffs[j]
          if not finite(reduced[j]) then return nil end
        end
      end
    end
  end
  return true
end

local function compensated_add(sum, correction, term)
  local next_sum = sum + term
  if math.abs(sum) >= math.abs(term) then
    correction = correction + ((sum - next_sum) + term)
  else
    correction = correction + ((term - next_sum) + sum)
  end
  return next_sum, correction
end

local function check_residuals(constraints, row_keys, values, empty_equalities, round_inward)
  local rounded = false
  for i, constraint in ipairs(constraints) do
    local sum, correction, magnitude = -constraint.limit, 0, 0
    local nonnegative, largest, largest_term = not constraint.eq, nil, 0
    for _, j in ipairs(row_keys[i]) do
      local coefficient = constraint.coeffs[j]
      local term = coefficient * (values[j] or 0)
      sum, correction = compensated_add(sum, correction, term)
      magnitude = magnitude + math.abs(term)
      if coefficient < 0 then nonnegative = false end
      if term > largest_term then largest, largest_term = j, term end
    end
    local difference = sum + correction
    local tolerance = empty_equalities[i] and EMPTY_EQUALITY_EPS
      or RESIDUAL_EPS * math.max(1, math.abs(constraint.limit), magnitude)
    if not finite(difference) or not finite(magnitude) or difference > tolerance
      or (constraint.eq and difference < -tolerance) then return nil end
    if nonnegative and difference > 0 then
      if not round_inward or not largest then return nil end
      -- Correct rounding at a monotone upper bound. An extra floating-point
      -- step keeps rounding of the subtraction and product inside the bound.
      local amount = values[largest]
      local corrected = amount - difference / constraint.coeffs[largest]
      values[largest] = math.max(0, corrected - math.max(amount * ROUNDING_STEP, MIN_STEP))
      rounded = true
    end
  end
  return true, rounded
end

function Linear.solve(count, constraints, objective, budget)
  local rows = #constraints
  local basic, columns, signs, scales, tab = {}, {}, {}, {}, {}
  local rhs, goal, phase_one = 0, rows + 1, rows + 2
  local phase, has_artificial = {[rhs] = 0}, false
  local target = {[rhs] = 0}
  for j, value in pairs(objective) do
    if not finite(value) or type(j) ~= "number" or j % 1 ~= 0 or j < 1 or j > count then return nil, "invalid" end
  end
  local row_keys, empty_equalities = {}, {}
  for i, constraint in ipairs(constraints) do
    if not finite(constraint.limit) then return nil, "invalid" end
    for j, value in pairs(constraint.coeffs) do
      if not finite(value) or type(j) ~= "number" or j % 1 ~= 0 or j < 1 or j > count then return nil, "invalid" end
    end
    row_keys[i] = keys(constraint.coeffs)
  end
  local fixed, reductions = fix_zeros(constraints, row_keys, budget)
  if not fixed then return nil, "complex" end
  for j = 1, count do
    if not fixed[j] then
      columns[j] = j
      if objective[j] and objective[j] ~= 0 then target[j] = -objective[j] end
    end
  end
  for i, constraint in ipairs(constraints) do
    local limit, scale, original_scale = constraint.limit, 0, 0
    for _, j in ipairs(row_keys[i]) do
      local magnitude = math.abs(constraint.coeffs[j])
      original_scale = math.max(original_scale, magnitude)
      if not fixed[j] then scale = math.max(scale, magnitude) end
    end
    local zero = scale == 0
    if zero then
      if constraint.eq and original_scale == 0 then empty_equalities[i] = true end
      local tolerance = empty_equalities[i] and EMPTY_EQUALITY_EPS or 0
      if (constraint.eq and math.abs(limit) > tolerance) or (not constraint.eq and limit < 0) then
        return nil, "infeasible"
      end
      limit, scale = 0, 1
    else
      limit = limit / scale
      if not finite(limit) then return nil, "numerical" end
    end
    scales[i] = scale
    local sign = limit < 0 and -1 or 1
    local slack = count + i
    local line = {[rhs] = sign * limit}
    signs[i], tab[i] = sign, line
    for _, j in ipairs(row_keys[i]) do
      if not fixed[j] then
        local value = sign * (constraint.coeffs[j] / scale)
        if value ~= 0 then line[j] = value end
      end
    end
    if not zero and (constraint.eq or sign < 0) then
      has_artificial = true
      -- The equality's fixed-zero column records its RHS sensitivity.
      columns[slack], line[slack] = slack, constraint.eq and 1 or -1
      basic[i] = count + rows + i
      for _, j in ipairs(keys(line)) do
        local value = (phase[j] or 0) - line[j]
        if not finite(value) then return nil, "numerical" end
        phase[j] = value
      end
    else
      basic[i] = slack
    end
    budget.left = budget.left - (#keys(line) + 1)
    if budget.left < 0 then return nil, "complex" end
  end
  tab[goal], tab[phase_one] = target, phase
  local slots = keys(columns)

  local function pivot(r, s)
    local line = tab[r]
    local inverse = 1 / line[s]
    local leaving = basic[r]
    -- An artificial variable can be discarded as soon as it leaves the basis.
    local retain = leaving <= count + rows
    local changed = keys(line)
    budget.left = budget.left - phase_one - #changed
    for i, other in ipairs(tab) do
      local coefficient = other[s]
      if i ~= r and coefficient then
        local factor = coefficient * inverse
        if not finite(factor) then return nil, "numerical" end
        budget.left = budget.left - #changed
        for _, j in ipairs(changed) do
          if j ~= s then
            local previous = other[j] or 0
            local delta = line[j] * factor
            local value = previous - delta
            if not finite(value) then return nil, "numerical" end
            local scale = math.max(math.abs(previous), math.abs(delta))
            other[j] = (j == rhs or math.abs(value) > CANCELLATION_EPS * scale) and value or nil
          end
        end
        other[s] = retain and -factor or nil
      end
    end
    for _, j in ipairs(changed) do
      if j ~= s then
        line[j] = line[j] * inverse
        if not finite(line[j]) then return nil, "numerical" end
      end
    end
    line[s] = retain and inverse or nil
    basic[r], columns[s] = columns[s], retain and leaving or nil
    if budget.left < 0 then return nil, "complex" end
    return true
  end

  local function can_enter(variable)
    return variable and (variable <= count or not constraints[variable - count].eq)
  end

  local function optimize(which)
    local stagnant, bland = 0, false
    while true do
      local enter, best = nil, 0
      for _, j in ipairs(slots) do
        local variable, cost = columns[j], tab[which][j]
        if can_enter(variable) and cost and cost < 0
          and ((bland and (not enter or variable < columns[enter])) or (not bland and cost < best)) then
          enter, best = j, cost
        end
      end
      if not enter then return true end
      local leave, ratio
      for i = 1, rows do
        local coefficient = tab[i][enter]
        if coefficient and coefficient > 0 then
          local bound = tab[i][rhs]
          if bound < -TABLEAU_EPS then return nil, "numerical" end
          local limit = math.max(0, bound) / coefficient
          -- Even a one-ULP difference can distinguish a real bound from a looser row.
          if not leave or limit < ratio or (limit == ratio and basic[i] < basic[leave]) then
            leave, ratio = i, limit
          end
        end
      end
      if not leave then return nil, "unbounded" end
      if not finite(ratio) then return nil, "numerical" end
      local ok, reason = pivot(leave, enter)
      if not ok then return nil, reason end
      stagnant = ratio <= STAGNANT_EPS and stagnant + 1 or 0
      bland = bland or stagnant > 128
    end
  end

  if has_artificial then
    local ok, reason = optimize(phase_one)
    if not ok then return nil, reason end
    if math.abs(phase[rhs]) > TABLEAU_EPS then return nil, "infeasible" end
    for i = 1, rows do
      if basic[i] > count + rows then
        for _, j in ipairs(slots) do
          if can_enter(columns[j]) and (tab[i][j] or 0) ~= 0 then
            local pivoted, failure = pivot(i, j)
            if not pivoted then return nil, failure end
            break
          end
        end
      end
    end
  end
  local ok, reason = optimize(goal)
  if not ok then return nil, reason end
  local values, duals = {}, {}
  for i = 1, rows do
    duals[i] = 0
    if basic[i] <= count then
      local value = tab[i][rhs]
      if not finite(value) or value < -TABLEAU_EPS then return nil, "numerical" end
      values[basic[i]] = math.max(0, value)
    end
  end
  for _, j in ipairs(slots) do
    local variable = columns[j]
    if variable and variable > count then
      local i = variable - count
      duals[i] = (target[j] or 0) * (constraints[i].eq and signs[i] or 1) / scales[i]
      if not finite(duals[i]) then return nil, "numerical" end
    end
  end
  if not restore_duals(constraints, row_keys, objective, duals, fixed, reductions) then return nil, "numerical" end
  local feasible, rounded = check_residuals(constraints, row_keys, values, empty_equalities, true)
  if not feasible or (rounded and not check_residuals(constraints, row_keys, values, empty_equalities, false)) then
    return nil, "numerical"
  end
  local value = 0
  for j = 1, count do value = value + (objective[j] or 0) * (values[j] or 0) end
  if not finite(value) then return nil, "numerical" end
  return value, values, duals
end

return Linear
