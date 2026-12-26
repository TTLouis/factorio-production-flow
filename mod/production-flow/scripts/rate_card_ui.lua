local Loc = require("scripts.locale")
local Balance = require("scripts.balance")
local BalanceUI = require("scripts.balance_ui")
local Capacity = require("scripts.cell_capacity")
local Cells = require("scripts.cells")
local Flow = require("scripts.cell_flow")
local History = require("scripts.history")
local HistoryUI = require("scripts.history_ui")
local ForceScope = require("scripts.force_scope")
local Mining = require("scripts.mining_details")
local Patches = require("scripts.resource_patches")
local Model = require("scripts.model")
local RecipeDetails = require("scripts.recipe_details")
local Sampler = require("scripts.sampler")
local Surfaces = require("scripts.surfaces")

local R = {NAME = "ssk_rate_card"}
local PINNED = R.NAME .. "_pinned:"
local MIN_HISTORY_SECONDS = 600
local PATCH_LIMIT = 8
local PATCH_OVERFLOW = "ssk_rate_card_patch_overflow"
local RECIPE_DRAW_BATCH = 6

local function pinned_name(tags)
  local tab = tags.tab and tags.tab .. ":" or ""
  return PINNED .. tab .. tags.surface .. ":" .. (tags.cell or 0) .. ":" .. tags.key
end

local function is_pinned(card)
  return (card.name or ""):sub(1, #PINNED) == PINNED
end

local function cell_totals(cell, key, period, capacity)
  local rates, fuels
  if capacity then
    rates, fuels = Capacity.rates(Cells.members(cell), nil, cell.ports and cell.ports.inputs, true)
  else
    rates = Flow.measured_rates(cell, period)
  end
  local made, used = 0, 0
  Capacity.flows(rates, function(_, material, rate)
    if material == key then used = used + rate end
  end, function(_, material, rate)
    if material == key then made = made + rate end
  end)
  for _, rate in pairs(fuels and fuels[key] or {}) do used = used + rate end
  return made, used, rates
end

local function material(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  if kind == "item" or kind == "fluid" then return prototypes[kind][name], kind end
end

local function dimensions(player)
  local scale, resolution = player.display_scale, player.display_resolution
  local screen_w, screen_h = math.floor(resolution.width / scale), math.floor(resolution.height / scale)
  return math.min(430, screen_w - 32), screen_w, screen_h
end

function R.close(player)
  local card = player.gui.screen[R.NAME]
  if not card then return false end
  card.destroy()
  return true
end

function R.close_scoped(player, surface)
  local cards = player.gui.screen.children
  for i = #cards, 1, -1 do
    local card = cards[i]
    if (card.name == R.NAME or is_pinned(card)) and (not surface or card.tags.surface == surface) then
      card.destroy()
    end
  end
end

local function update_pin(button, pinned)
  button.toggled = pinned
  button.sprite = pinned and "utility/track_button" or "utility/track_button_white"
  button.tooltip = Loc(pinned and "rate-card-unpin" or "rate-card-pin")
end

local function update_fold(button, folded)
  button.sprite = folded and "utility/expand" or "utility/collapse"
  button.tooltip = Loc(folded and "rate-card-expand" or "rate-card-fold")
end

local function drill_icons(counts)
  local drill_names = {}
  for name in pairs(counts or {}) do drill_names[#drill_names + 1] = name end
  table.sort(drill_names)
  local drills = {}
  for _, name in ipairs(drill_names) do
    drills[#drills + 1] = "[entity=" .. name .. "]×" .. counts[name]
  end
  return drills
end

local function mining_columns(row, consuming)
  local drills = drill_icons(row.drills)
  local keys = {}
  for key in pairs(row.resource.products) do keys[#keys + 1] = key end
  table.sort(keys)
  local outputs, icons = {}, {}
  for _, key in ipairs(keys) do
    outputs[#outputs + 1] = RecipeDetails.material_label(key)
    icons[#icons + 1] = "[" .. key:gsub("/", "=", 1) .. "]"
  end
  local input = row.resource.input
  local from = input and RecipeDetails.material_label(input) or "—"
  local input_icon = input and ("[" .. input:gsub("/", "=", 1) .. "]") or "—"
  return #drills > 0 and Loc.join_list(drills, "\n") or "0",
    consuming and Loc.join_list(outputs, "\n") or from,
    input_icon .. " → " .. table.concat(icons, " + ")
end

local function depletion_duration(seconds)
  if seconds >= 86400 then
    return Loc("duration-days-hours", math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600))
  end
  return Sampler.duration(seconds)
end

local function ranked_patches(mines)
  local ranked, groups, names = {}, {}, {}
  local estimated = 0
  for _, mine in ipairs(mines) do
    if mine.patches and #mine.patches > 0 then
      groups[mine.resource.name] = {mine=mine, visible={}, hidden={}}
      estimated = estimated + mine.estimated
      for _, patch in ipairs(mine.patches) do ranked[#ranked + 1] = patch end
    end
  end
  if #ranked == 0 then return end
  table.sort(ranked, Patches.by_rate)
  local limit = math.min(#ranked, PATCH_LIMIT)
  local hidden_rate = 0
  for i, patch in ipairs(ranked) do
    local group = groups[patch.resource]
    if not group.ranked then
      group.ranked = true
      names[#names + 1] = patch.resource
    end
    if i <= limit then
      group.visible[#group.visible + 1] = patch
    else
      group.hidden[#group.hidden + 1] = patch
      hidden_rate = hidden_rate + patch.rate
    end
  end
  return ranked, groups, names, estimated, hidden_rate
end

local function patch_label(parent, caption, style, width, tooltip)
  local element = parent.add{type="label", caption=caption, style=style, tooltip=tooltip}
  element.style.single_line, element.style.maximal_width = false, width
  return element
end

local function patch_rate(value, units)
  return Loc("rate-card-patch-rate", BalanceUI.format_rate(value), units)
end

local function patch_rows(section, groups, names, list, scope, units, width)
  local row_index = 0
  local secondary_style = list == "visible" and "grey_label" or nil
  for _, name in ipairs(names) do
    local group = groups[name]
    local rows = group[list]
    if list == "visible" or #rows > 0 then
      patch_label(section, Loc.join("[entity=" .. name .. "] ", group.mine.resource.caption), "semibold_label", width)
    end
    for _, patch in ipairs(rows) do
      row_index = row_index + 1
      local row = section.add{type="flow", direction="horizontal", name="ssk_rate_card_patch_" .. row_index,
        tags={resource=name, assigned=patch.assigned, working=patch.working, drills=patch.drills,
          rate=patch.rate, remaining=patch.remaining, depletion=patch.depletion, yield=patch.yield,
          fluid=patch.fluid, fluid_rate=patch.fluid_rate}}
      row.style.horizontal_spacing = 6
      local x, y = math.floor(patch.x), math.floor(patch.y)
      local button = row.add{type="sprite-button", name="ssk_rate_card_patch_jump", style="tool_button",
        sprite="utility/map", tooltip=Loc("rate-card-patch-jump", x, y),
        tags={ssk_rate_card="patch_jump", surface=scope.surface, force=scope.force, key=scope.key,
          resource=name, id=patch.id, x=patch.x, y=patch.y}}
      button.style.width, button.style.height = 24, 24
      local details = row.add{type="flow", direction="vertical"}
      local detail_width = width - 30
      local drills = Loc.join_list(drill_icons(patch.drills), " ")
      local idle = patch.working == 0
      local output = idle and Loc("rate-card-patch-idle") or patch_rate(patch.rate, units)
      patch_label(details, Loc("rate-card-patch-drills", drills, patch.working, patch.assigned, output),
        idle and secondary_style or nil, detail_width)
      local reserves, tooltip
      if patch.yield then
        reserves = Loc("rate-card-patch-yield", string.format("%.0f", patch.yield * 100))
      else
        local remaining = BalanceUI.format_rate(patch.remaining)
        reserves, tooltip = remaining, Loc("rate-card-patch-remaining", remaining)
        if not idle then
          local duration = patch.depletion and depletion_duration(patch.depletion)
          local depletion = duration and Loc("rate-card-patch-depletion", duration) or Loc("rate-card-patch-no-depletion")
          tooltip = Loc.join(tooltip, "\n", depletion)
          if duration then
            reserves = Loc.join(remaining, " · ", Loc("rate-card-patch-time-left", duration))
          elseif list == "hidden" then
            reserves = Loc.join(remaining, " · ", depletion)
          end
        end
      end
      local reserve_label = patch_label(details, Loc.join(Loc("rate-card-patch-location", x, y), " · ", reserves),
        secondary_style, detail_width, tooltip)
      reserve_label.style.font = "default-small"
      if patch.fluid and patch.fluid_rate > 0 then
        local fluid = RecipeDetails.material_label("fluid/" .. patch.fluid)
        patch_label(details, Loc("rate-card-patch-fluid", fluid, patch_rate(patch.fluid_rate, Loc("unit-fluid-rate"))),
          secondary_style, detail_width)
      end
    end
    if list == "visible" and #names > 1 then
      patch_label(section, Loc("rate-card-patch-subtotal", patch_rate(group.mine.estimated, units)), "grey_label", width)
    end
    if group.mine.partial and (list == "visible" or #rows > 0) then
      patch_label(section, Loc("rate-card-patch-partial", Patches.DRILL_LIMIT), secondary_style, width)
    end
  end
end

local function patch_section(body, mines, measured, period_caption, units, scope)
  local ranked, groups, names, estimated, hidden_rate = ranked_patches(mines)
  if not ranked then return end
  local width = scope.width
  body.add{type="line"}
  local section = body.add{type="flow", direction="vertical", name="ssk_rate_card_patches", tags=scope}
  section.style.vertical_spacing = 4
  patch_label(section, Loc("rate-card-patches"), "caption_label", width)
  patch_label(section, Loc("rate-card-patch-comparison", patch_rate(estimated, units), period_caption,
    patch_rate(measured, units)), "grey_label", width, Loc("rate-card-patch-comparison-tooltip"))
  patch_rows(section, groups, names, "visible", scope, units, width)
  if #ranked > PATCH_LIMIT then
    local more = section.add{type="flow", direction="horizontal"}
    more.style.vertical_align = "center"
    local tooltip = Loc("rate-card-patch-more-tooltip", patch_rate(hidden_rate, units))
    more.add{type="sprite-button", name="ssk_rate_card_patch_more", style="tool_button", sprite="utility/list_view",
      tooltip=tooltip, tags={ssk_rate_card="patch_more"}}
    patch_label(more, Loc("rate-card-patch-more", #ranked - PATCH_LIMIT), "grey_label", width - 36, tooltip)
  end
end

local function close_patch_overflow(frame)
  local source = frame.parent[frame.tags.scroll]
  if source then source.visible = true end
  frame.destroy()
end

local function patch_scope(player, tags)
  local surface = tags.surface and game.surfaces[tags.surface]
  if surface and surface.valid and tags.force == ForceScope.view_index(player) then
    return surface, ForceScope.view(player)
  end
end

local function open_patch_overflow(player, button)
  local section = button.parent.parent
  local source = section.parent.parent
  local scope = section.tags
  local surface, force = patch_scope(player, scope)
  if not surface or not source or source.type ~= "scroll-pane" or source.visible == false
    or not source.parent or source.parent[PATCH_OVERFLOW] then return end
  local mines = Mining.sources_and_uses(scope.surface, scope.key, force, false, true)
  local ranked, groups, names, _, hidden_rate = ranked_patches(mines)
  if not ranked or #ranked <= PATCH_LIMIT then return end

  local width = scope.width
  local _, kind = material(scope.key)
  local units = Loc(kind == "fluid" and "unit-fluid-rate" or "history-items-s")
  scope.scroll = source.name
  local frame = source.parent.add{type="frame", name=PATCH_OVERFLOW, direction="vertical",
    style="inside_shallow_frame_with_padding", tags=scope}
  frame.style.vertically_stretchable = true
  frame.style.width = width + 14
  local header = frame.add{type="flow", direction="horizontal"}
  header.style.vertical_align = "center"
  patch_label(header, Loc("rate-card-patch-overflow"), "caption_label", width - 32)
  header.add{type="empty-widget", ignored_by_interaction=true}.style.horizontally_stretchable = true
  header.add{type="sprite-button", name="ssk_rate_card_patch_overflow_close", style="frame_action_button",
    sprite="utility/close", tooltip=Loc("rate-card-patch-overflow-close"), tags={ssk_rate_card="patch_close"}}
  patch_label(frame, Loc("rate-card-patch-hidden-rate", patch_rate(hidden_rate, units)), nil, width - 16)
  local scroll = frame.add{type="scroll-pane", name="ssk_rate_card_patch_overflow_scroll", style="naked_scroll_pane",
    horizontal_scroll_policy="never", vertical_scroll_policy="auto-and-reserve-space", direction="vertical"}
  scroll.style.vertically_stretchable = true
  local max_height = source.style.maximal_height
  scroll.style.maximal_height = math.min(360, math.max(100, (max_height or 420) - 60))
  patch_rows(scroll, groups, names, "hidden", scope, units, width - 20)
  source.visible = false
end

local function jump_to_patch(player, button, close_all)
  local tags = button.tags
  local surface, force = patch_scope(player, tags)
  if not surface or not tags.key then return end
  local section = button.parent.parent
  local frame = section.parent
  local overflow = frame.name == PATCH_OVERFLOW and frame or nil
  local scope = (overflow or section).tags
  if tags.surface ~= scope.surface or tags.force ~= scope.force or tags.key ~= scope.key then return end
  if not overflow and frame.parent and frame.parent.visible == false then return end
  if button.parent.visible == false or section.visible == false or frame.visible == false then return end
  local mines = Mining.sources_and_uses(tags.surface, tags.key, force, true, true, tags.resource)
  for _, mine in ipairs(mines) do
    if mine.resource.name == tags.resource then
      for _, patch in ipairs(mine.patches or {}) do
        if tags.id == patch.id and tags.x == patch.x and tags.y == patch.y then
          if overflow then close_patch_overflow(overflow) end
          close_all(player)
          player.set_controller{type=defines.controllers.remote, surface=surface, position={tags.x, tags.y}}
          return
        end
      end
    end
  end
end

local function recipe_table(body, rows, mines, width, consuming, recipe_icons, observed, surface, work)
  if #rows + #mines == 0 then return true end
  local name = consuming and "ssk_rate_card_used_by" or "ssk_rate_card_made_by"
  local grid = work and work.index and body[name]
  local first = work and work.index or 1
  local limit = consuming and #rows or math.min(#rows, RecipeDetails.MATERIAL_PREVIEW_LIMIT)
  local total = limit + #mines
  local last = work and math.min(total, first + RECIPE_DRAW_BATCH - 1) or total
  if not grid then
    body.add{type="label", style="caption_label", caption=Loc(consuming and "sankey-used-by" or "sankey-made-by")}
    grid = body.add{type="table", name=name, column_count=3}
    grid.style.horizontal_spacing, grid.style.vertical_spacing = 4, 4
  end
  local machine_w, recipe_w = math.floor(width * 0.17), math.floor(width * 0.56)
  local item_w = width - machine_w - recipe_w - 8
  local function column(caption, column_width, style, tooltip)
    local label = grid.add{type="label", style=style, caption=caption, tooltip=tooltip}
    label.style.width, label.style.single_line = column_width, false
    label.style.horizontal_align = "right"
  end
  local function machines(types, recipe, resource)
    local names = {}
    for name in pairs(types or {}) do names[#names + 1] = name end
    if #names == 0 then return false end
    table.sort(names)
    local holder = grid.add{type="flow", direction="horizontal"}
    holder.style.width, holder.style.horizontal_align = machine_w, "right"
    local icons = holder.add{type="table", column_count=resource and 1 or math.max(1, math.floor(machine_w / 20))}
    icons.style.horizontal_spacing, icons.style.vertical_spacing = 0, 2
    for _, name in ipairs(names) do
      local prototype = prototypes.entity[name]
      local count = resource and types[name]
      local caption = "[entity=" .. name .. "]"
      if count then caption = caption .. "×" .. count end
      local link = icons.add{type="label", style="clickable_label", caption=caption,
        tooltip=Loc("rate-card-preview-machine", prototype and prototype.localised_name or name),
        tags={ssk_machine_status="card_preview", surface=surface, recipe=recipe, resource=resource,
          machine=name, count=count or nil}}
      link.style.width, link.style.horizontal_align, link.style.single_line = resource and machine_w or 20, "right", true
    end
    return true
  end
  if first == 1 then
    column(Loc("rate-card-machine"), machine_w, "grey_label")
    column(Loc(consuming and "rate-card-recipe-to" or "rate-card-recipe-from"), item_w, "grey_label")
    column(Loc("machine-status-recipe"), recipe_w, "grey_label")
  end
  for i = first, math.min(last, limit) do
    local row = rows[i]
    local items, recipe = RecipeDetails.material_columns(row, consuming, BalanceUI.format_rate)
    local observation = observed and observed[row.name]
    if not machines(observation and observation.entities, row.name) then
      local icons = recipe_icons and recipe_icons("recipe/" .. row.name)
      column(icons or "—", machine_w, nil, icons and recipe or Loc("machine-status-no-machines-observed"))
    end
    column(items, item_w, nil, recipe)
    column(recipe, recipe_w, nil, recipe)
  end
  for i = math.max(1, first - limit), last - limit do
    local mine = mines[i]
    local drill_counts, items, resource = mining_columns(mine, consuming)
    if not machines(surface and mine.drills, nil, mine.resource.name) then
      column(drill_counts, machine_w, nil, Loc("rate-card-mining-drill-count"))
    end
    local item_tip = not consuming and mine.resource.input and Loc("rate-card-mining-required-fluid", items)
    column(items, item_w, nil, item_tip or nil)
    column(resource, recipe_w, nil, Loc("rate-card-mining-resource", mine.resource.caption))
  end
  if last < total then
    work.index = last + 1
    return false
  end
  if #rows > limit then
    body.add{type="label", style="grey_label", caption=Loc("recipe-details-more", string.format("%d", #rows - limit))}
  end
  return true
end

local function begin_body(body, sidx, key, period, width, options, force, work)
  local overflow = body.parent and body.parent.parent and body.parent.parent[PATCH_OVERFLOW]
  if overflow then
    local scope = overflow.tags
    if force and force.index == scope.force and sidx == scope.surface and key == scope.key and period == scope.period
      and width == scope.width then return false end
    close_patch_overflow(overflow)
  end
  body.clear()
  body.style.width = width
  local cell, capacity = options.cell, options.capacity
  local made, used, rates, row
  if cell then
    made, used, rates = cell_totals(cell, key, period, capacity)
  else
    local model = options.model
    if not model and (not options.read_balance or not options.recipe_rates) then model = Model.build(sidx, period) end
    local read = options.read_balance or Balance.material_reader(sidx, model, true)
    row = read(key)
    made, used = row.prod, row.cons
    rates = options.recipe_rates or RecipeDetails.from_model(model.rates.recipes)
  end
  local _, kind = material(key)
  local units = Loc(kind == "fluid" and "unit-fluid-rate" or "history-items-s")
  local surface = game.surfaces[sidx]
  local scope = cell and Loc.join(Surfaces.rich(surface), " · ", cell.name) or Surfaces.rich(surface)
  local rate_seconds = period > 0 and period or settings.global["ssk-window-seconds"].value
  local history_seconds = math.min(Sampler.PERIODS[#Sampler.PERIODS], math.max(MIN_HISTORY_SECONDS, rate_seconds * 2))
  local period_caption = Sampler.duration(rate_seconds)
  local context = body.add{type = "label", style = "grey_label", caption = Loc.join(scope, " · ",
    capacity and Loc("cells-mode-capacity") or period_caption)}
  context.style.single_line, context.style.maximal_width = false, width
  BalanceUI.card_totals(body, made, used, row)
  work.made, work.used, work.rates, work.has_row = made, used, rates, row ~= nil
  work.units, work.rate_seconds, work.history_seconds, work.period_caption = units, rate_seconds, history_seconds, period_caption
  return true
end

local function begin_history(body, sidx, key, options, work)
  local history = History.card_rates(sidx, work.history_seconds, key, options.cell)
  body.add{type = "line"}
  body.add{type = "label", name = "ssk_rate_card_history", style = "caption_label",
    caption = Loc("rate-card-history", Sampler.duration(work.history_seconds))}
  if history.seconds > 0 then
    work.history = history
  else
    local caption = body.add{type = "label", style = "grey_label", caption = Loc("rate-card-no-samples")}
    caption.style.single_line = false
  end
end

local function snapshot_recipe_rows(rows, observed, snapshot)
  for _, row in ipairs(rows) do
    local observation = observed[row.name]
    if observation and not snapshot[row.name] then
      local names = {}
      for name in pairs(observation.entities or {}) do names[name] = true end
      snapshot[row.name] = {entities=names}
    end
  end
end

local function snapshot_patches(mined)
  -- Mining rows inherit their sampler snapshot through an unregistered
  -- metatable. Copy the fields this card uses before retaining them in storage.
  for _, mine in ipairs(mined) do
    for i, patch in ipairs(mine.patches or {}) do
      mine.patches[i] = {resource=patch.resource, id=patch.id, x=patch.x, y=patch.y,
        assigned=patch.assigned, working=patch.working, drills=patch.drills,
        rate=patch.rate, remaining=patch.remaining, depletion=patch.depletion, yield=patch.yield,
        fluid=patch.fluid, fluid_rate=patch.fluid_rate}
    end
  end
end

local function begin_recipes(body, sidx, key, width, options, force, work, sliced)
  local cell, rates = options.cell, work.rates
  work.rates = nil
  local recipe_caption
  if not options.capacity and work.rate_seconds < work.history_seconds and (work.made == 0 or work.used == 0) then
    rates = cell and Flow.measured_rates(cell, work.history_seconds)
      or RecipeDetails.from_model(Sampler.rates(sidx, work.history_seconds).recipes)
    recipe_caption = Loc("rate-card-recent-recipes", Sampler.duration(work.history_seconds))
  end
  local recipe_context = {rates = rates}
  local mined, mining_uses = {}, {}
  if not cell then
    mined, mining_uses = Mining.sources_and_uses(sidx, key, force, options.fresh ~= false, force ~= nil)
  end
  if options.recipe_tables or #mined + #mining_uses > 0 then
    local made_by = RecipeDetails.material_rows(recipe_context, key, false)
    local used_by = RecipeDetails.material_rows(recipe_context, key, true)
    if #made_by + #used_by + #mined + #mining_uses > 0 then
      body.add{type="line"}
      if recipe_caption and #made_by + #used_by > 0 then
        body.add{type="label", caption=recipe_caption, style="grey_label"}
      end
      local observed = options.player and not cell and Sampler.machine_status(sidx, ForceScope.view_index(options.player))
      if sliced then
        if observed then
          local snapshot = {}
          snapshot_recipe_rows(made_by, observed, snapshot)
          snapshot_recipe_rows(used_by, observed, snapshot)
          observed = snapshot
        end
        snapshot_patches(mined)
      end
      work.made_by, work.used_by, work.mined, work.mining_uses = made_by, used_by, mined, mining_uses
      work.observed = observed
      return true
    end
    return false
  end
  local recipes = RecipeDetails.material(recipe_context, key, BalanceUI.format_rate, nil, options.recipe_icons)
  if recipes then
    body.add{type = "line"}
    if recipe_caption then body.add{type = "label", caption = recipe_caption, style = "grey_label"} end
    local label = body.add{type = "label", caption = recipes}
    label.style.single_line = false
    label.style.width = width
  end
  return false
end

function R.render_body(body, sidx, key, period, width, options)
  local force = not options.cell and (options.player and ForceScope.view(options.player) or ForceScope.force())
  local sliced = options.work ~= nil
  local work = options.work or {}
  if work.phase == "done" then return end
  if not work.phase then
    if not begin_body(body, sidx, key, period, width, options, force, work) then return false end
    work.phase = "history"
    if sliced then return "pending" end
  end
  if work.phase == "history" then
    begin_history(body, sidx, key, options, work)
    work.phase = work.history and "plots" or "recipes"
    if sliced then return "pending" end
  end
  if work.phase == "plots" then
    if sliced then work.plot = work.plot or {} end
    if not HistoryUI.draw_card_rates(body, work.history, width, work.units, options.plot_height, work.plot) then
      return "pending"
    end
    work.history, work.plot = nil, nil
    work.phase = "recipes"
    if sliced then return "pending" end
  end
  if work.phase == "recipes" then
    if not begin_recipes(body, sidx, key, width, options, force, work, sliced) then
      work.phase = "done"
      return
    end
    work.phase = "made_by"
    if sliced then return "pending" end
  end
  local preview_surface = options.player and sidx
  if work.phase == "made_by" then
    if sliced then work.recipe_table = work.recipe_table or {} end
    if not recipe_table(body, work.made_by, work.mined, width, false,
      options.recipe_icons, work.observed, preview_surface, work.recipe_table) then return "pending" end
    work.made_by, work.recipe_table = nil, nil
    work.phase = "used_by"
    if sliced then return "pending" end
  end
  if work.phase == "used_by" then
    if sliced then work.recipe_table = work.recipe_table or {} end
    if not recipe_table(body, work.used_by, work.mining_uses, width, true,
      options.recipe_icons, work.observed, preview_surface, work.recipe_table) then return "pending" end
    work.used_by, work.mining_uses, work.observed, work.recipe_table = nil, nil, nil, nil
    work.phase = "patches"
    if sliced and work.has_row and #work.mined > 0 then return "pending" end
  end
  if force and work.has_row then
    patch_section(body, work.mined, work.made, work.period_caption, work.units,
      {surface=sidx, force=force.index, key=key, period=period, width=width})
  end
  work.mined, work.phase = nil, "done"
end

local function refresh_card(player, card, us, bring_forward, models, fresh)
  local tags = card.tags
  local cell = tags.cell and Flow.records()[tags.cell]
  local pinned = is_pinned(card)
  if not game.surfaces[tags.surface] or not material(tags.key) or tags.force and tags.force ~= ForceScope.view_index(player)
    or tags.cell and (not cell or cell.surface_index ~= tags.surface)
    or not pinned and (not us or us.sidx ~= tags.surface
      or tags.tab and us.tab_id ~= tags.tab
      or tags.cell and (us.tab_id ~= "cells" or not us.cells or us.cells.selected ~= tags.cell)
      or not tags.cell and us.tab_id == "cells") then
    card.destroy()
    return
  end
  if bring_forward then card.bring_to_front() end
  local capacity = pinned and tags.capacity or not pinned and cell and us.cells.mode == "capacity"
  local period = (pinned and tags.period or us and us.period) or Sampler.DEFAULT_PERIOD
  local width, _, screen_h = dimensions(player)
  if tags.folded then
    card.style.width = width
    return
  end
  local scroll = card.ssk_rate_card_scroll
  local style = scroll.style.name
  if style and style ~= "ssk_rate_card_scroll" then
    scroll.style = "ssk_rate_card_scroll"
    scroll.vertical_scroll_policy = "auto-and-reserve-space"
    tags.tick = nil
  end
  local tick = math.floor(game.tick / 300)
  if not fresh and tags.tick == tick and tags.period == period and tags.capacity == capacity and tags.width == width
    and tags.screen_h == screen_h then return end
  tags.tick, tags.period, tags.capacity, tags.width, tags.screen_h = tick, period, capacity, width, screen_h
  card.tags = tags
  card.style.width = width
  scroll.style.horizontally_stretchable = true
  local location = card.location
  local top = location and (location.y or location[2]) or 0
  scroll.style.maximal_height = math.max(140, screen_h - math.floor(top / player.display_scale) - 59)
  local context
  if not cell then
    local scope = tags.surface .. ":" .. period
    context = models[scope]
    if not context then
      local model = Model.build(tags.surface, period)
      context = {model=model, read_balance=Balance.material_reader(tags.surface, model, true)}
      models[scope] = context
    end
  end
  R.render_body(scroll.ssk_rate_card_body, tags.surface, tags.key, period, width - 48,
    {cell=cell, capacity=capacity, model=context and context.model, read_balance=context and context.read_balance,
      recipe_tables=true, player=player, fresh=fresh ~= false})
end

function R.refresh(player, us, bring_forward, fresh)
  local models = {}
  local cards = player.gui.screen.children
  for i = #cards, 1, -1 do
    local card = cards[i]
    if card.name == R.NAME or is_pinned(card) then refresh_card(player, card, us, bring_forward, models, fresh) end
  end
end

function R.on_click(player, element, us, close_all)
  if not element.valid then return false end
  local tags = element.tags
  local action = tags.ssk_rate_card
  if not action then return false end
  if action == "patch_jump" then
    jump_to_patch(player, element, close_all)
    return true
  elseif action == "patch_more" then
    open_patch_overflow(player, element)
    return true
  elseif action == "patch_close" then
    close_patch_overflow(element.parent.parent)
    return true
  end
  local card = element.parent.parent
  if action == "close" then
    card.destroy()
  elseif action == "fold" then
    if card[PATCH_OVERFLOW] then close_patch_overflow(card[PATCH_OVERFLOW]) end
    local tags = card.tags
    tags.folded = not tags.folded
    if not tags.folded then tags.tick = nil end
    card.tags = tags
    card.ssk_rate_card_scroll.visible = not tags.folded
    update_fold(element, tags.folded)
    if not tags.folded then refresh_card(player, card, us, false, {}, true) end
  elseif action == "pin" then
    if is_pinned(card) then
      R.close(player)
      card.name = R.NAME
      update_pin(element, false)
    else
      card.name = pinned_name(card.tags)
      update_pin(element, true)
    end
  else
    return false
  end
  return true
end

function R.toggle(player, us, key)
  local prototype = type(key) == "string" and material(key)
  local surface = us.sidx
  if not prototype or not surface then return false end
  local cell
  if us.tab_id == "cells" then
    cell = us.cells and us.cells.selected
    local record = cell and Flow.records()[cell]
    if not record or record.surface_index ~= surface or #Flow.ids(surface, cell) > 0 then return false end
  end
  local screen = player.gui.screen
  local tab = (us.tab_id == "sankey" or us.tab_id == "focus") and us.tab_id or nil
  local tags = {key=key, surface=surface, cell=cell, tab=tab, force=ForceScope.view_index(player)}
  local pinned = screen[pinned_name(tags)]
  if pinned then
    pinned.bring_to_front()
    return true
  end
  local previous = screen[R.NAME]
  if previous and previous.tags.key == key and previous.tags.surface == surface
    and previous.tags.cell == cell and previous.tags.tab == tab then
    return R.close(player)
  end
  R.close(player)
  local width, screen_w, screen_h = dimensions(player)
  local occupied = {}
  for _, other in ipairs(screen.children) do
    if is_pinned(other) and other.tags.slot then occupied[other.tags.slot] = true end
  end
  local slot = 0
  while occupied[slot] do slot = slot + 1 end
  tags.slot = slot
  local card = screen.add{type = "frame", name = R.NAME, direction = "vertical", tags=tags}
  local scale = player.display_scale
  local columns = math.max(1, math.floor((screen_w - 48) / (width + 12)))
  local row = math.floor(slot / columns) % math.max(1, math.floor((screen_h - 160) / 28))
  local x = screen_w - width - 36 - (slot % columns) * (width + 12) - row * 12
  card.location = {math.floor(math.max(12, x) * scale), math.floor((96 + row * 28) * scale)}
  local header = card.add{type = "flow", style = "frame_header_flow", direction = "horizontal"}
  header.drag_target = card
  local title = header.add{type = "label", style = "frame_title",
    caption = Loc.join("[", key:gsub("/", "=", 1), "] ", prototype.localised_name or key)}
  title.style.maximal_width, title.style.single_line = width - 108, true
  title.tooltip = prototype.localised_name or key
  title.ignored_by_interaction = true
  local stretch = header.add{type = "empty-widget", style = "draggable_space_header"}
  stretch.style.horizontally_stretchable = true
  stretch.style.height = 24
  stretch.drag_target = card
  local fold = header.add{type="sprite-button", name="ssk_rate_card_fold", style="frame_action_button",
    sprite="utility/collapse", tags={ssk_rate_card="fold"}}
  update_fold(fold, false)
  local pin = header.add{type="sprite-button", name="ssk_rate_card_pin", style="frame_action_button",
    sprite="utility/track_button_white", hovered_sprite="utility/track_button",
    clicked_sprite="utility/track_button", tags={ssk_rate_card="pin"}}
  update_pin(pin, false)
  header.add{type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip=Loc("rate-card-close"), tags = {ssk_rate_card = "close"}}
  local scroll = card.add{type="scroll-pane", name="ssk_rate_card_scroll", style="ssk_rate_card_scroll",
    horizontal_scroll_policy="never", vertical_scroll_policy="auto-and-reserve-space"}
  scroll.add{type="flow", name="ssk_rate_card_body", direction="vertical"}.style.vertical_spacing = 5
  refresh_card(player, card, us, false, {}, true)
  card.bring_to_front()
  return true
end

return R
