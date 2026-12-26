local UI, SK = TREQ("scripts.ui"), TREQ("scripts.sankey_ui")
local View = TREQ("scripts.view")
local player = game.players[1]
local old_ui, old_build = storage.ui[1], View.build
local old_renderer = settings.startup["ssk-chart-renderer"].value
local old_managed = player.mod_settings["ssk-live-sankey-overview"]
local oil = "recipe/advanced-oil-processing"
local split = oil .. "#2"
local material = "fluid/heavy-oil"
local unrelated = "item/iron-plate"

local function find(e, action, key)
  if e.tags.ssk_sk == action and (not key or e.tags.key == key) then return e end
  for _, child in ipairs(e.children) do
    local hit = find(child, action, key)
    if hit then return hit end
  end
end

local function text(e)
  local content = {e.caption and LOC(e.caption) or ""}
  for _, child in ipairs(e.children) do content[#content + 1] = text(child) end
  return table.concat(content, "\n")
end

local function chart(tab)
  return player.gui.screen.ssk_main.ssk_inner.ssk_tabs["content_" .. tab].ssk_chart
end

local function detail(panel)
  return (panel.ssk_body.ssk_sidebar or panel).ssk_selected_material
end

local function click(e)
  assert(UI.on_click{element=assert(e), player_index=1})
end

-- Exercise the inspector with a split recipe key while keeping real recipe
-- definitions, measurement, machine sampling, layout and rendering.
View.build = function(p, us, ...)
  local layout, model, unchanged = old_build(p, us, ...)
  if layout and us.view == "detail" and layout.nodes[oil] then
    local node = layout.nodes[oil]
    layout.nodes[oil], layout.nodes[split], node.key = nil, node, split
    for _, list in ipairs({layout.links, layout.segments or {}}) do
      for _, edge in ipairs(list) do
        if edge.from == oil then edge.from = split end
        if edge.to == oil then edge.to = split end
      end
    end
  end
  return layout, model, unchanged
end

for _, case in ipairs({{renderer="gui", managed=true}, {renderer="camera", managed=false}}) do
  local us = {tab_id="sankey", period=60, chart_zoom=1, live=false, show_labels=false,
    readability_defaults=true, plain_names_default=true, period_default_10m=true}
  storage.ui[1] = us
  settings.startup["ssk-chart-renderer"].value = case.renderer
  player.mod_settings["ssk-live-sankey-overview"] = {value=case.managed}
  UI.open(player, {width=1430, height=800})
  local panel = chart("sankey")
  local pane = SK.scroll_pane(panel)
  local canvas = pane.ssk_canvas
  local render = storage.sk_render[1]
  local visual, other = assert(render.node_visuals[split]), assert(render.node_visuals[unrelated])
  local clears, chart_clear, canvas_clear = 0, panel.clear, canvas.clear
  panel.clear = function() clears = clears + 1; chart_clear() end
  canvas.clear = function() clears = clears + 1; canvas_clear() end
  local first = canvas.children[1]
  click(other.icon)
  assert(us.sel == unrelated and other.icon.toggled and detail(panel).tags.key == unrelated)
  assert(other.labels[1].element.visible and not visual.labels[1].element.visible)
  click(visual.icon)
  local inspector = detail(panel)
  assert(us.sel == split and render.selected == split and inspector.tags.key == split)
  assert(visual.icon.toggled and not other.icon.toggled and other.dimmed and not visual.dimmed)
  assert(visual.labels[1].element.visible and not other.labels[1].element.visible)
  assert(render.selection.map.selected == split)
  for _, expected in ipairs({"0.200 crafts/s", "Recipe (5 s)", "Measured, all machines", "[entity=am]",
    "Crafting speed: 1 (+33%)", "Ingredients", "Products", "[fluid=heavy-oil]"}) do
    assert(text(inspector):find(expected, 1, true), expected .. " missing from " .. text(inspector))
  end
  local machines = inspector.ssk_selection_actions.ssk_machine_action
  assert(machines.tags.key == oil and machines.tooltip)
  local body = inspector.ssk_selected_scroll.ssk_rate_card_body
  local action = assert(find(inspector, "selection_actions"))
  click(action)
  assert(action.toggled and find(inspector, "hide") and body.valid)
  click(action)
  assert(not action.toggled and not inspector.ssk_selected_scroll.ssk_selection_menu.visible)
  local build = View.build
  View.build = function() return nil, nil, render.selection end
  body.tags = {tick=-1}
  SK.fill(player, panel, us, us.canvas_w, render.selection.height, false, true)
  View.build = build
  local part = assert(find(inspector, "recipe_material", material))
  assert(part.type == "sprite-button" and part.spec.style == "slot_button" and part.tooltip)
  assert(LOC(part.tooltip):find("Select this material on the chart", 1, true))
  assert(find(inspector, "recipe_material", "fluid/crude-oil"))
  click(part)
  assert(us.sel == material and detail(panel).tags.key == material and render.selection.map.selected == material)
  if case.managed then assert(us.chart_viewport == render.viewport) else assert(pane.last_scroll_target) end
  local current = detail(panel).ssk_selected_scroll.ssk_rate_card_body
  assert(storage.sk_inspections[1] and not current.ssk_rate_card_history and not SK.draw_pending(1))
  player.gui.screen.ssk_main.visible = true
  for offset = 1, 20 do SK.step_inspections(game.tick + offset) end
  assert(current.ssk_card_net_plot and not storage.sk_inspections and first.valid and not SK.draw_pending(1))
  click(find(detail(panel), "deselect"))
  assert(not us.sel and not render.selected and not other.dimmed and not render.node_visuals[material].icon.toggled)
  assert(detail(panel).ssk_selection_empty and not render.selection.map.selected)
  assert(clears == 0 and first.valid and canvas == pane.ssk_canvas and not SK.draw_pending(1))
  panel.clear, canvas.clear = chart_clear, canvas_clear

  us.chart_zoom = 0.5
  us.canvas_w = 620
  UI.refresh(player)
  render, canvas = storage.sk_render[1], pane.ssk_canvas
  visual = assert(render.node_visuals[split])
  assert(not visual.icon and not visual.selected_label and not panel.ssk_body.ssk_sidebar)
  click(find(canvas, "node", split))
  assert(visual.selected_label.visible and visual.selected_label.ignored_by_interaction)
  assert(detail(panel).tags.key == split and detail(panel).style.top_margin < 0)
  click(find(detail(panel), "deselect"))
  assert(not visual.selected_label.visible and not detail(panel) and pane.ssk_canvas == canvas)

  us.tab_id, us.canvas_w = "focus", 1430
  local focus = SK.focus_state(us)
  focus.focus = material
  UI.open(player, {width=1430, height=800})
  panel = chart("focus")
  canvas = SK.scroll_pane(panel).ssk_canvas
  render = storage.sk_render["1:focus"]
  visual = assert(render.node_visuals[oil])
  first = canvas.children[1]
  click(visual.icon)
  assert(focus.focus == material and focus.sel == oil and visual.icon.toggled and not focus.focus_hist)
  assert(detail(panel).tags.key == oil and text(detail(panel)):find("Recipe (5 s)", 1, true))
  click(visual.icon)
  assert(focus.focus == material and not focus.sel and detail(panel).tags.key == material and not visual.icon.toggled)
  click(visual.icon)
  click(find(detail(panel), "deselect"))
  assert(focus.focus == material and not focus.sel and first.valid and not focus.focus_hist)
  click(visual.icon)
  click(find(detail(panel), "recipe_material", "fluid/light-oil"))
  assert(focus.focus == "fluid/light-oil" and focus.focus_hist[1] == material and not focus.sel)
end

View.build = old_build
UI.close(player)
storage.ui[1] = old_ui
settings.startup["ssk-chart-renderer"].value = old_renderer
player.mod_settings["ssk-live-sankey-overview"] = old_managed
UI.open(player)
print("SANKEY SELECTION OK: split recipe, both renderers, compact drawer, overview, materials and Focus root")
