-- Proposes subcells for one large selection. Pure: it works on plain machine
-- entries so the grouping can be tested offline and gives the same result on
-- every client.
--
-- An entry is { unit = unit_number, box = {x1, y1, x2, y2}, recipe = name|nil,
-- speed = crafting speed|nil }.
-- A result is an ordered list of groups, each a sorted list of unit numbers.
-- Nested results also give each group a `parent`: 0 for the whole selection,
-- else the index of an earlier group that contains it.
-- Machines left out of every group stay only in the whole-selection cell.
local Split = { GAP = 4, MAX_GROUPS = 12, MIN_MACHINES = 2 }

local function sorted_units(entries)
  local list = {}
  for _, entry in ipairs(entries) do list[#list + 1] = entry end
  table.sort(list, function(a, b) return a.unit < b.unit end)
  return list
end

local function gap(a, b)
  local dx = math.max(0, math.max(a[1], b[1]) - math.min(a[3], b[3]))
  local dy = math.max(0, math.max(a[2], b[2]) - math.min(a[4], b[4]))
  return math.max(dx, dy)
end

local function finder(count)
  local parent = {}
  for i = 1, count do parent[i] = i end
  local function find(i)
    while parent[i] ~= i do
      parent[i] = parent[parent[i]]
      i = parent[i]
    end
    return i
  end
  -- The lower index is kept as the root, so the result does not depend on
  -- the order in which pairs are joined.
  local function join(a, b)
    a, b = find(a), find(b)
    if a == b then return end
    if a < b then parent[b] = a else parent[a] = b end
  end
  return find, join
end

-- Groups listed by size, then by their lowest unit number.
local function ordered(groups)
  for _, group in ipairs(groups) do table.sort(group) end
  table.sort(groups, function(a, b)
    if #a ~= #b then return #a > #b end
    return a[1] < b[1]
  end)
  return groups
end

local function bounds(boxes)
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  for _, box in ipairs(boxes) do
    x1, y1 = math.min(x1, box[1]), math.min(y1, box[2])
    x2, y2 = math.max(x2, box[3]), math.max(y2, box[4])
  end
  return { x1, y1, x2, y2 }
end

-- Machines whose boxes are within GAP tiles of each other share a group.
-- Groups too small to stand alone, then the closest groups beyond the cap,
-- merge into their nearest neighbour.
function Split.by_layout(entries, opts)
  opts = opts or {}
  local limit = opts.gap or Split.GAP
  local list = sorted_units(entries)
  local count = #list
  if count == 0 then return {} end
  local find, join = finder(count)
  -- Bucket by box centre. A bucket is wide enough that touching neighbours are
  -- always in the same or an adjacent bucket.
  local widest = 0
  for _, entry in ipairs(list) do
    local box = entry.box
    widest = math.max(widest, box[3] - box[1], box[4] - box[2])
  end
  local size = math.max(16, widest + limit + 1)
  local buckets, keys = {}, {}
  for i, entry in ipairs(list) do
    local box = entry.box
    local bx = math.floor((box[1] + box[3]) / 2 / size)
    local by = math.floor((box[2] + box[4]) / 2 / size)
    keys[i] = { bx, by }
    local key = bx .. ":" .. by
    buckets[key] = buckets[key] or {}
    local bucket = buckets[key]
    bucket[#bucket + 1] = i
  end
  for i, entry in ipairs(list) do
    local bx, by = keys[i][1], keys[i][2]
    for dx = -1, 1 do
      for dy = -1, 1 do
        for _, j in ipairs(buckets[(bx + dx) .. ":" .. (by + dy)] or {}) do
          if j > i and gap(entry.box, list[j].box) <= limit then join(i, j) end
        end
      end
    end
  end

  local by_root, clusters = {}, {}
  for i = 1, count do
    local root = find(i)
    local cluster = by_root[root]
    if not cluster then
      cluster = { members = {}, boxes = {} }
      by_root[root] = cluster
      clusters[#clusters + 1] = cluster
    end
    cluster.members[#cluster.members + 1] = list[i].unit
    cluster.boxes[#cluster.boxes + 1] = list[i].box
  end
  for _, cluster in ipairs(clusters) do cluster.bounds = bounds(cluster.boxes) end

  local function merge_smallest(force)
    local smallest
    for index, cluster in ipairs(clusters) do
      local small = #cluster.members < (opts.min_machines or Split.MIN_MACHINES)
      if (small or force) and (not smallest or #cluster.members < #clusters[smallest].members) then
        smallest = index
      end
    end
    if not smallest or #clusters < 2 then return false end
    local from = clusters[smallest]
    local nearest, distance
    for index, cluster in ipairs(clusters) do
      if index ~= smallest then
        local d = gap(from.bounds, cluster.bounds)
        if not distance or d < distance then nearest, distance = index, d end
      end
    end
    local into = clusters[nearest]
    for k, unit in ipairs(from.members) do
      into.members[#into.members + 1] = unit
      into.boxes[#into.boxes + 1] = from.boxes[k]
    end
    into.bounds = bounds(into.boxes)
    table.remove(clusters, smallest)
    return true
  end
  -- Ties keep the first cluster, which has the lowest unit number.
  while merge_smallest(false) do end
  while #clusters > (opts.max_groups or Split.MAX_GROUPS) and merge_smallest(true) do end

  local groups = {}
  for _, cluster in ipairs(clusters) do groups[#groups + 1] = cluster.members end
  return ordered(groups)
end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

-- One group per final product: a material made here and used by none of the
-- selection's recipes. A recipe joins a product's group when everything it
-- makes leads only to that product. Recipes serving several products, and
-- machines without a recipe, stay in the whole-selection cell. Products made
-- by the same recipe share a group.
function Split.by_product(entries, recipes, opts)
  opts = opts or {}
  local list = sorted_units(entries)
  local present, produced, consumed = {}, {}, {}
  for _, entry in ipairs(list) do
    local recipe = entry.recipe and recipes[entry.recipe]
    if recipe then present[entry.recipe] = recipe end
  end
  local names = sorted_keys(present)
  for _, name in ipairs(names) do
    local recipe = present[name]
    for _, product in ipairs(recipe.products or {}) do
      produced[product.key] = produced[product.key] or {}
      produced[product.key][#produced[product.key] + 1] = name
    end
    for _, ingredient in ipairs(recipe.ingredients or {}) do consumed[ingredient.key] = true end
  end
  local finals = {}
  for _, key in ipairs(sorted_keys(produced)) do
    if not consumed[key] then finals[#finals + 1] = key end
  end
  if #finals == 0 then return {} end

  -- Join co-produced finals so one recipe never has to pick between them.
  local final_index = {}
  for i, key in ipairs(finals) do final_index[key] = i end
  local find, join = finder(#finals)
  for _, name in ipairs(names) do
    local first
    for _, product in ipairs(present[name].products or {}) do
      local index = final_index[product.key]
      if index then
        if first then join(first, index) else first = index end
      end
    end
  end

  -- Which final groups each recipe's products reach, iterated to a fixed point
  -- so loops such as recycling settle.
  local users = {}
  for _, name in ipairs(names) do
    for _, ingredient in ipairs(present[name].ingredients or {}) do
      users[ingredient.key] = users[ingredient.key] or {}
      users[ingredient.key][name] = true
    end
  end
  local reach = {}
  for _, name in ipairs(names) do
    reach[name] = {}
    for _, product in ipairs(present[name].products or {}) do
      local index = final_index[product.key]
      if index then reach[name][find(index)] = true end
    end
  end
  local changed = true
  while changed do
    changed = false
    for _, name in ipairs(names) do
      for _, product in ipairs(present[name].products or {}) do
        for user in pairs(users[product.key] or {}) do
          if user ~= name then
            for group in pairs(reach[user]) do
              if not reach[name][group] then reach[name][group] = true; changed = true end
            end
          end
        end
      end
    end
  end

  local by_group = {}
  for _, entry in ipairs(list) do
    local targets = entry.recipe and reach[entry.recipe]
    local only = targets and next(targets)
    if only and next(targets, only) == nil then
      by_group[only] = by_group[only] or {}
      by_group[only][#by_group[only] + 1] = entry.unit
    end
  end
  local groups = {}
  for _, group in ipairs(sorted_keys(by_group)) do
    local units = by_group[group]
    if #units >= (opts.min_machines or Split.MIN_MACHINES) then groups[#groups + 1] = units end
  end
  groups = ordered(groups)
  -- Beyond the cap, the smallest groups stay in the whole-selection cell.
  for i = #groups, (opts.max_groups or Split.MAX_GROUPS) + 1, -1 do groups[i] = nil end
  return groups
end

-- Nested process steps. Recipes are linked by the share of an item one makes
-- and the other uses, by the share of an ingredient they both use (parallel
-- lines), and by being built next to each other. A material spread over many
-- recipes (water, steam, electrodes) gives each pair only a small share. The
-- two groups with the strongest average link merge first; cutting that one
-- merge sequence at each level's group count gives nested groups. Each result
-- group carries `parent`: 0 for the whole selection, else an earlier index.
Split.LEVELS = { 3, 5, 8 }
Split.ADJACENT = 0.3
Split.SIBLING = 0.5

local function rate_maps(names, units, speed, recipes)
  local made, used = {}, {}
  for i, name in ipairs(names) do
    local recipe = recipes[name]
    local crafts = speed[name] / math.max(recipe.energy or 1, 1e-9)
    for _, product in ipairs(recipe.products or {}) do
      if (product.amount or 1) > 0 then
        made[product.key] = made[product.key] or {}
        made[product.key][i] = (made[product.key][i] or 0) + crafts * (product.amount or 1)
      end
    end
    for _, ingredient in ipairs(recipe.ingredients or {}) do
      if (ingredient.amount or 1) > 0 then
        used[ingredient.key] = used[ingredient.key] or {}
        used[ingredient.key][i] = (used[ingredient.key][i] or 0) + crafts * (ingredient.amount or 1)
      end
    end
  end
  return made, used
end

local function sum(map)
  local total = 0
  for _, value in pairs(map) do total = total + value end
  return total
end

function Split.by_flow(entries, recipes, opts)
  opts = opts or {}
  local limit = opts.gap or Split.GAP
  local list = sorted_units(entries)
  local units, speed = {}, {}
  for _, entry in ipairs(list) do
    local name = entry.recipe
    if name and recipes[name] then
      units[name] = units[name] or {}
      units[name][#units[name] + 1] = entry
      speed[name] = (speed[name] or 0) + (entry.speed or 1)
    end
  end
  local names = sorted_keys(units)
  local n = #names
  if n < 2 then return {} end
  local index = {}
  for i, name in ipairs(names) do index[name] = i end

  local weight = {}
  for i = 1, n do weight[i] = {} end
  local function add(a, b, w)
    if a == b or w <= 0 then return end
    weight[a][b] = (weight[a][b] or 0) + w
    weight[b][a] = (weight[b][a] or 0) + w
  end
  local made, used = rate_maps(names, units, speed, recipes)
  for _, key in ipairs(sorted_keys(used)) do
    local users = used[key]
    local used_total = sum(users)
    local makers = made[key]
    local made_total = makers and sum(makers) or 0
    if made_total > 0 then
      for a = 1, n do
        if makers[a] then
          for b = 1, n do
            if users[b] then add(a, b, makers[a] / made_total * users[b] / used_total) end
          end
        end
      end
    end
    for a = 1, n do
      if users[a] then
        for b = a + 1, n do
          if users[b] then add(a, b, Split.SIBLING * users[a] / used_total * users[b] / used_total) end
        end
      end
    end
  end

  -- Recipes with machines built next to each other.
  local placed = {}
  local size = 16
  for _, name in ipairs(names) do
    for _, entry in ipairs(units[name]) do
      placed[#placed + 1] = entry
      local box = entry.box
      size = math.max(size, box[3] - box[1] + limit + 1, box[4] - box[2] + limit + 1)
    end
  end
  local buckets, cell = {}, {}
  for k, entry in ipairs(placed) do
    local box = entry.box
    local bx, by = math.floor((box[1] + box[3]) / 2 / size), math.floor((box[2] + box[4]) / 2 / size)
    cell[k] = { bx, by }
    local key = bx .. ":" .. by
    buckets[key] = buckets[key] or {}
    buckets[key][#buckets[key] + 1] = k
  end
  local adjacent = {}
  for k, entry in ipairs(placed) do
    local a = index[entry.recipe]
    for dx = -1, 1 do
      for dy = -1, 1 do
        for _, j in ipairs(buckets[(cell[k][1] + dx) .. ":" .. (cell[k][2] + dy)] or {}) do
          local b = index[placed[j].recipe]
          if j > k and a ~= b and gap(entry.box, placed[j].box) <= limit then
            adjacent[math.min(a, b) * (n + 1) + math.max(a, b)] = true
          end
        end
      end
    end
  end
  for _, key in ipairs(sorted_keys(adjacent)) do
    add(math.floor(key / (n + 1)), key % (n + 1), Split.ADJACENT)
  end

  -- Groups of recipe indexes; weight[g][h] is the summed link between them.
  local groups, alive, live = {}, {}, n
  for i = 1, n do groups[i], alive[i] = { i }, true end
  local function machine_count(g)
    local count = 0
    for _, r in ipairs(groups[g]) do count = count + #units[names[r]] end
    return count
  end
  local function merge(g, h)
    for _, r in ipairs(groups[h]) do groups[g][#groups[g] + 1] = r end
    for x = 1, n do
      if alive[x] and x ~= g and x ~= h then
        local w = (weight[g][x] or 0) + (weight[h][x] or 0)
        if w > 0 then weight[g][x], weight[x][g] = w, w end
      end
      weight[h][x], weight[x][h] = nil, nil
    end
    weight[g][h], weight[h][g] = nil, nil
    alive[h], live = false, live - 1
  end
  -- A recipe with too few machines to stand alone first joins the recipe it is
  -- most linked to.
  local tiny = math.max(opts.min_machines or Split.MIN_MACHINES, #list * 0.02)
  for i = 1, n do
    if alive[i] and machine_count(i) < tiny then
      local best, best_w
      for x = 1, n do
        local w = alive[x] and x ~= i and weight[i][x]
        if w and (not best_w or w > best_w) then best, best_w = x, w end
      end
      if best then merge(best, i) end
    end
  end
  local levels = opts.levels or Split.LEVELS
  local cuts = {}
  for level = #levels, 1, -1 do
    -- Groups average at least two recipes, so a few recipes are not split one by one.
    local target = math.min(levels[level], math.max(2, math.floor(n / 2)))
    while live > target do
      local best_g, best_h, best
      for g = 1, n do
        if alive[g] then
          for h = g + 1, n do
            local w = alive[h] and weight[g][h]
            if w then
              local score = w / (#groups[g] * #groups[h])
              if not best or score > best then best, best_g, best_h = score, g, h end
            end
          end
        end
      end
      if not best then break end
      merge(best_g, best_h)
    end
    local cut = {}
    for g = 1, n do
      if alive[g] then
        for _, r in ipairs(groups[g]) do cut[r] = g end
      end
    end
    cuts[level] = cut
  end

  -- Coarse groups go under the whole selection, then each finer level's groups
  -- under their coarser group when it splits into two or more.
  local min_machines = opts.min_machines or Split.MIN_MACHINES
  local result = {}
  local function units_of(recipe_list)
    local out = {}
    for _, r in ipairs(recipe_list) do
      for _, entry in ipairs(units[names[r]]) do out[#out + 1] = entry.unit end
    end
    table.sort(out)
    return out
  end
  local function parts_of(cut, filter)
    local by_id, ids = {}, {}
    for r = 1, n do
      if filter[r] then
        local id = cut[r]
        if not by_id[id] then by_id[id] = {}; ids[#ids + 1] = id end
        by_id[id][#by_id[id] + 1] = r
      end
    end
    local parts = {}
    for _, id in ipairs(ids) do
      parts[#parts + 1] = { recipes = by_id[id], units = units_of(by_id[id]) }
    end
    table.sort(parts, function(a, b)
      if #a.units ~= #b.units then return #a.units > #b.units end
      return a.units[1] < b.units[1]
    end)
    return parts
  end
  local function emit(level, filter, parent)
    if level > #levels then return end
    local parts = parts_of(cuts[level], filter)
    if #parts < 2 then return emit(level + 1, filter, parent) end
    for _, part in ipairs(parts) do
      if #part.units >= min_machines then
        local group = part.units
        group.parent = parent
        result[#result + 1] = group
        local own, inner = #result, {}
        for _, r in ipairs(part.recipes) do inner[r] = true end
        emit(level + 1, inner, own)
      end
    end
  end
  local everything = {}
  for r = 1, n do everything[r] = true end
  emit(1, everything, 0)
  local top = 0
  for _, group in ipairs(result) do if group.parent == 0 then top = top + 1 end end
  if top < 2 then return {} end
  return result
end

-- The product a group of machines is mainly for: made there more than used
-- there. It prefers the main (first) product of the most machines, each
-- counted by the share of that product leaving the group, then items over
-- fluids, then what leaves the whole selection, then the largest surplus.
-- By-products such as sorting leftovers rank last.
function Split.main_product(units, entries, recipes)
  local inside = {}
  for _, unit in ipairs(units) do inside[unit] = true end
  local made, used, makers, used_anywhere = {}, {}, {}, {}
  for _, entry in ipairs(sorted_units(entries)) do
    local recipe = entry.recipe and recipes[entry.recipe]
    if recipe then
      local crafts = (entry.speed or 1) / math.max(recipe.energy or 1, 1e-9)
      for _, ingredient in ipairs(recipe.ingredients or {}) do
        used_anywhere[ingredient.key] = true
        if inside[entry.unit] then
          used[ingredient.key] = (used[ingredient.key] or 0) + crafts * (ingredient.amount or 1)
        end
      end
      if inside[entry.unit] then
        for index, product in ipairs(recipe.products or {}) do
          made[product.key] = (made[product.key] or 0) + crafts * (product.amount or 1)
          if index == 1 then makers[product.key] = (makers[product.key] or 0) + 1 end
        end
      end
    end
  end
  local best, best_score
  for _, key in ipairs(sorted_keys(made)) do
    local surplus = made[key] - (used[key] or 0)
    if surplus > made[key] * 1e-4 then
      local score = { (makers[key] or 0) * surplus / made[key], key:sub(1, 5) == "item/" and 1 or 0,
        used_anywhere[key] and 0 or 1, surplus }
      local better = not best_score
      for i = 1, #score do
        if better or score[i] ~= best_score[i] then
          better = better or score[i] > best_score[i]
          break
        end
      end
      if better then best, best_score = key, score end
    end
  end
  return best
end

Split.modes = { "flow", "layout", "product" }

function Split.groups(mode, entries, recipes, opts)
  local groups
  if mode == "product" then groups = Split.by_product(entries, recipes or {}, opts)
  elseif mode == "flow" then groups = Split.by_flow(entries, recipes or {}, opts)
  else groups = Split.by_layout(entries, opts) end
  -- A single group is no split at all.
  if #groups < 2 then return {} end
  return groups
end

return Split
