local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
local Graph = require("scripts.graph")
local Sampler = require("scripts.sampler")
local Surfaces = require("scripts.surfaces")

local M = {}
local STATUS, PREVIEW, MAIN = "ssk_machine_status", "ssk_machine_preview", "ssk_main"
local CAMERA, ZOOM = "ssk_machine_camera", "ssk_machine_zoom"
local DEFAULT_ZOOM = 0.85
local ISSUES = {
  { id = "input", heading = Loc("machine-status-missing-input"), narrow = Loc("machine-status-input") },
  { id = "output", heading = Loc("machine-status-blocked-output"), narrow = Loc("machine-status-output") },
  { id = "power", heading = Loc("machine-status-power"), narrow = Loc("machine-status-power") },
}

local function frame(player, name, width, title)
  local f = player.gui.screen.add { type = "frame", name = name, direction = "vertical" }
  f.style.width = width
  local header = f.add { type = "flow", direction = "horizontal" }
  header.drag_target = f
  header.style.vertical_align = "center"
  header.add { type = "label", caption = title, style = "frame_title", ignored_by_interaction = true }
  local drag = header.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  drag.style.horizontally_stretchable, drag.style.height = true, 24
  f.auto_center = true
  if f.bring_to_front then f.bring_to_front() end
  return f, header
end

local function header_button(header, sprite, tooltip, action)
  header.add { type = "sprite-button", style = "frame_action_button", sprite = Loc.join("utility/", sprite),
    tooltip = tooltip, tags = { ssk_machine_status = action } }
end

local function dimensions(player, max_width, max_height)
  local resolution, scale = player.display_resolution, player.display_scale
  return math.min(max_width, math.floor(resolution.width / scale) - 32),
         math.min(max_height, math.floor(resolution.height / scale) - 48)
end

local function caption(kind, name)
  local proto = prototypes[kind] and prototypes[kind][name]
  local plain = name:gsub("%-", " ")
  local label = proto and proto.localised_name and { "?", proto.localised_name, plain } or plain
  return { "", Graph.rt(Loc.join(kind, "/", name)), " ", label }
end

local function age(tick)
  local seconds = math.max(0, math.floor((game.tick - tick) / 60))
  if seconds == 0 then return Loc("sample-age-under-second") end
  if seconds < 60 then return Loc("duration-seconds", seconds) end
  return Loc("machine-status-m-s", string.format("%d", math.floor(seconds / 60)), string.format("%02d", seconds % 60))
end

local function columns(width)
  local cells = width >= 500 and { 98, 110, 62, 88 } or { 58, 60, 58, 58 }
  -- Leave room for the two frame paddings, cell spacing and scroll rail.
  table.insert(cells, 1, width - cells[1] - cells[2] - cells[3] - cells[4] - 72)
  return cells
end

local function grid(parent)
  local t = parent.add { type = "table", column_count = 5 }
  t.style.horizontal_spacing, t.style.vertical_spacing = 4, 4
  return t
end

local function cell(parent, width)
  local f = parent.add { type = "flow", direction = "horizontal" }
  f.style.width, f.style.vertical_align = width, "center"
  return f
end

local function add_headings(parent, widths, compact)
  local t = grid(parent)
  cell(t, widths[1]).add { type = "label", style = "heading_2_label", caption = Loc("machine-status-recipe") }
  for i, issue in ipairs(ISSUES) do
    cell(t, widths[i + 1]).add { type = "label", style = "heading_2_label",
      caption = compact and issue.narrow or issue.heading, tooltip = issue.heading }
  end
  cell(t, widths[5]).add { type = "label", style = "heading_2_label",
    caption = compact and Loc("machine-status-age") or Loc("machine-status-sample-age"), tooltip = Loc("machine-status-time-since-the-latest-observation-of-this") }
end

local function add_recipes(parent, title, names, rows, widths)
  parent.add { type = "label", style = "caption_label", caption = title }
  local shown, seen = {}, {}
  for _, name in ipairs(names) do
    if rows[name] and not seen[name] then
      seen[name] = true
      shown[#shown + 1] = name
    end
  end
  if #shown == 0 then
    parent.add { type = "label", style = "grey_label", caption = Loc("machine-status-no-machines-observed") }
    return
  end
  table.sort(shown)
  local t = grid(parent)
  for _, name in ipairs(shown) do
    local row = rows[name]
    local recipe = caption("recipe", name)
    local label = cell(t, widths[1]).add { type = "label", caption = recipe, tooltip = recipe }
    label.style.maximal_width = widths[1]
    for i, issue in ipairs(ISSUES) do
      local f = cell(t, widths[i + 1])
      local observation = row.issues[issue.id]
      local count = tostring(observation and observation.count or 0)
      local count_label = f.add { type = "label", name = "ssk_machine_count", caption = count,
        style = observation and "semibold_label" or "grey_label", tooltip = observation and count or nil }
      if observation then
        f.style.horizontal_spacing = 4
        count_label.style.maximal_width = widths[i + 1] - 28
        local inspect = f.add { type = "sprite-button", style = "tool_button", sprite = "utility/search",
          tooltip = Loc("machine-status-preview-one-matching-machine", issue.heading),
          tags = { ssk_machine_status = "preview", recipe = name, issue = issue.id } }
        inspect.style.width, inspect.style.height = 24, 24
      end
    end
    cell(t, widths[5]).add { type = "label", caption = age(row.sample_tick),
      tooltip = Loc("machine-status-time-since-the-latest-observation-of-this-2"),
      tags = { ssk_machine_age = name, sample_tick = row.sample_tick } }
  end
end

function M.on_player_removed(index)
  if storage.rate_card_preview then storage.rate_card_preview[index] = nil end
end

function M.close(player)
  local screen = player.gui.screen
  if screen[PREVIEW] then screen[PREVIEW].destroy() end
  if screen[STATUS] then screen[STATUS].destroy() end
  M.on_player_removed(player.index)
end

local function refresh_rows(panel, node, surface, force, widths, recipe)
  local rows, warming = Sampler.machine_status(surface, force)
  panel.ssk_machine_hint.caption = warming and Loc("machine-status-first-pass-in-progress-refresh-as-more")
    or Loc("machine-status-latest-observations-across-machines-refresh-to-update")
  panel.ssk_machine_notice.visible = false
  local list = panel.ssk_machine_scroll.ssk_machine_rows
  list.clear()
  if recipe then
    local actions = list.add{type="flow", direction="horizontal"}
    actions.style.vertical_align = "center"
    actions.add{type="sprite-button", style="tool_button", sprite="utility/search",
      tooltip=Loc("machine-status-find-recipe-machine"), tags={ssk_machine_status="preview", recipe=recipe}}
    actions.add{type="label", caption=Loc("machine-status-find-recipe-machine")}
    add_recipes(list, Loc("machine-status-recipe"), {recipe}, rows or {}, widths)
  else
    add_recipes(list, Loc("balance-producers"), node.producers, rows or {}, widths)
    add_recipes(list, Loc("balance-consumers"), node.consumers, rows or {}, widths)
  end
end

local function status_target(key)
  local graph = Graph.get()
  local recipe = type(key) == "string" and key:match("^recipe/(.+)$")
  if recipe and graph.recipes[recipe] then return graph.recipes[recipe], recipe end
  return graph.nodes[key]
end

function M.open(player, surface, material)
  M.close(player)
  local width, height = dimensions(player, 610, 530)
  local f, header = frame(player, STATUS, width, Loc("help-machine-status"))
  f.tags = { surface = surface, material = material or "", force = ForceScope.view_index(player), width = width, height = height }
  header_button(header, "refresh", Loc("machine-status-refresh-machine-status-counts"), "refresh")
  header_button(header, "close", Loc("machine-status-close-machine-status"), "close")
  local panel = f.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical",
    name = "ssk_machine_panel" }
  panel.style.horizontally_stretchable = true
  local note = panel.add { type = "label", name = "ssk_machine_notice", style = "red_label", visible = false }
  note.style.single_line, note.style.maximal_width = false, width - 40
  local node, recipe = status_target(material)
  if not node then
    panel.add { type = "label", caption = Loc("machine-status-select-an-item-or-fluid-to-see") }
    return f
  end
  local scope = panel.add { type = "label", style = "caption_label",
    caption = Loc("material-on-surface", caption(recipe and "recipe" or node.type, recipe or node.name),
      Surfaces.rich(game.surfaces[surface])) }
  scope.style.single_line, scope.style.maximal_width = false, width - 40
  local hint = panel.add { type = "label", name = "ssk_machine_hint", style = "grey_label" }
  hint.style.single_line, hint.style.maximal_width = false, width - 40
  local widths = columns(width)
  local strip = panel.add { type = "frame", style = "subheader_frame", direction = "horizontal" }
  strip.style.horizontally_stretchable = true
  strip.style.left_padding = 0
  add_headings(strip, widths, width < 500)
  local scroller = panel.add { type = "scroll-pane", name = "ssk_machine_scroll", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
  scroller.style.horizontally_stretchable = true
  scroller.style.maximal_height = math.max(56, height - 180)
  local list = scroller.add { type = "flow", name = "ssk_machine_rows", direction = "vertical" }
  list.style.vertical_spacing = 8
  refresh_rows(panel, node, surface, f.tags.force, widths, recipe)
  return f
end

local function close_preview(player)
  local screen = player.gui.screen
  if screen[PREVIEW] then screen[PREVIEW].destroy() end
  M.on_player_removed(player.index)
  local status = screen[STATUS]
  if status then
    status.visible = true
    if status.bring_to_front then status.bring_to_front() end
  end
end

local function show_unavailable(player)
  close_preview(player)
  local f = player.gui.screen[STATUS]
  if not f then return end
  local notice = f.ssk_machine_panel.ssk_machine_notice
  notice.caption = Loc("machine-status-no-matching-machine-is-currently-available-refresh")
  notice.visible = true
end

local function preview_frame(player, entity, scope, from_status)
  local width, height = dimensions(player, 560, 390)
  local f, header = frame(player, PREVIEW, width, Loc("machine-status-machine-preview"))
  f.tags = scope
  if from_status then
    header_button(header, "left_arrow", Loc("machine-status-back-to-machine-status"), "back")
  else
    header_button(header, "close", Loc("rate-card-close"), "back")
  end
  local panel = f.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  panel.style.horizontally_stretchable = true
  if not entity then
    local notice = panel.add{type="label", style="grey_label",
      caption=Loc("machine-status-no-matching-machine-is-currently-available-refresh")}
    notice.style.single_line, notice.style.maximal_width = false, width - 32
    return
  end
  local toolbar = panel.add { type = "frame", style = "subheader_frame", direction = "horizontal" }
  toolbar.style.horizontally_stretchable, toolbar.style.vertical_align = true, "center"
  toolbar.add { type = "label", style = "subheader_caption_label", caption = Loc("machine-status-zoom") }
  local slider = toolbar.add { type = "slider", name = ZOOM, minimum_value = 0.25, maximum_value = 2,
    value = DEFAULT_ZOOM, value_step = 0.05, tags = { ssk_machine_status = "zoom" } }
  slider.style.width = math.min(180, width - 135)
  toolbar.add { type = "empty-widget" }.style.horizontally_stretchable = true
  toolbar.add { type = "sprite-button", style = "tool_button", sprite = "utility/map",
    tooltip = Loc("machine-status-jump-to-this-machine-in-remote-view"), tags = { ssk_machine_status = "jump" } }
  local camera = panel.add { type = "camera", name = CAMERA, surface_index = scope.surface,
    position = entity.position, zoom = DEFAULT_ZOOM }
  camera.style.width, camera.style.height = width - 24, math.max(70, height - 100)
end

local function open_preview(player, status, tags)
  local scope = status.tags
  if ForceScope.view_index(player) ~= scope.force then
    M.open(player, scope.surface, scope.material)
    return
  end
  local entity = Sampler.find_status_machine(scope.surface, scope.force, tags.recipe, tags.issue)
  if not entity then show_unavailable(player); return end
  preview_frame(player, entity, {unit=entity.unit_number, surface=scope.surface, force=scope.force,
    recipe=tags.recipe, issue=tags.issue}, true)
  status.visible = false
end

local function matches_card(entity, scope)
  if not (entity and entity.valid and entity.surface_index == scope.surface
    and entity.force_index == scope.force and entity.name == scope.machine) then return false end
  if scope.recipe then return Sampler.current_recipe(entity) == scope.recipe end
  local target = entity.type == "mining-drill" and entity.mining_target
  return target and target.valid and target.type == "resource" and target.name == scope.resource
end

local function find_card_machine(player, scope)
  local force_data = ForceScope.data()
  local surface = game.surfaces[scope.surface]
  if not surface then return end
  if scope.recipe then
    for _, unit in ipairs(force_data.mlist or {}) do
      local rec = force_data.machines[unit]
      if rec and rec.r == scope.recipe and rec.s == scope.surface and matches_card(rec.e, scope) then return rec.e end
    end
  elseif scope.resource then
    for _, drill in ipairs(surface.find_entities_filtered{name=scope.machine, type="mining-drill", force=ForceScope.view(player)}) do
      if matches_card(drill, scope) then return drill end
    end
  end
end

local function open_card_preview(player, tags)
  M.close(player)
  local scope = {card=true, surface=tags.surface, force=ForceScope.view_index(player), machine=tags.machine,
    recipe=tags.recipe, resource=tags.resource}
  local entity = find_card_machine(player, scope)
  storage.rate_card_preview = storage.rate_card_preview or {}
  storage.rate_card_preview[player.index] = entity
  preview_frame(player, entity, scope, false)
end

local function preview_entity(player, preview)
  local t = preview.tags
  if ForceScope.view_index(player) ~= t.force then return end
  if t.card then
    local e = storage.rate_card_preview and storage.rate_card_preview[player.index]
    if matches_card(e, t) then return e end
  else
    return Sampler.status_machine(t.unit, t.surface, t.force, t.recipe, t.issue)
  end
end

function M.on_click(player, element, close_all)
  local tags = element.tags
  local action = tags and tags.ssk_machine_status
  local status = player.gui.screen[STATUS]
  local preview = player.gui.screen[PREVIEW]
  if action == "card_preview" then open_card_preview(player, tags); return true end
  if not action or not (status or preview) then return false end
  if action == "close" then
    M.close(player)
  elseif action == "refresh" and status then
    local scope = status.tags
    local panel = status.ssk_machine_panel
    local node, recipe = status_target(scope.material)
    local width, height = dimensions(player, 610, 530)
    local scroll = panel and panel.ssk_machine_scroll
    if scroll and node and game.surfaces[scope.surface] and scope.force == ForceScope.view_index(player)
      and width == scope.width and height == scope.height then
      close_preview(player)
      refresh_rows(panel, node, scope.surface, scope.force, columns(width), recipe)
    else
      M.open(player, scope.surface, scope.material)
    end
  elseif action == "preview" and status then
    if not player.gui.screen[PREVIEW] then open_preview(player, status, tags) end
  elseif action == "back" then
    close_preview(player)
  elseif action == "jump" then
    local entity = preview and preview_entity(player, preview)
    if not entity then
      if preview and preview.tags.card then
        local scope = preview.tags
        close_preview(player)
        preview_frame(player, nil, scope, false)
      else
        show_unavailable(player)
      end
      return true
    end
    close_all(player)
    player.centered_on = entity
  else
    return false
  end
  return true
end

function M.on_value_changed(player, element)
  if not (element and element.valid and element.tags.ssk_machine_status == "zoom") then return false end
  local preview = player.gui.screen[PREVIEW]
  if not preview then return false end
  local camera = element.parent.parent[CAMERA]
  if camera then camera.zoom = element.slider_value end
  return true
end

function M.on_closed(player, element)
  local screen = player.gui.screen
  if not ((screen[STATUS] or screen[PREVIEW]) and element and element.valid) then return false end
  if element.name ~= MAIN and element.name ~= STATUS and element.name ~= PREVIEW then return false end
  if screen[PREVIEW] then close_preview(player) else M.close(player) end
  if screen[MAIN] and screen[MAIN].visible ~= false then player.opened = screen[MAIN] end
  return true
end

function M.on_surface_deleted(player, surface)
  local screen = player.gui.screen
  if (screen[STATUS] and screen[STATUS].tags.surface == surface)
    or (screen[PREVIEW] and screen[PREVIEW].tags.surface == surface) then M.close(player) end
end

return M
