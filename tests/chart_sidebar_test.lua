local UI, SK = TREQ("scripts.ui"), TREQ("scripts.sankey_ui")
local player = game.players[1]
local previous_ui = storage.ui[1]
local setting = "ssk-live-sankey-overview"
local previous_setting = player.mod_settings[setting]
local previous_limits, previous_set_limits = player.zoom_limits, player.set_zoom_limits
local focus_key, other_key = "item/iron-plate", "item/iron-gear-wheel"

local function find(e, action, key)
  if e.tags.ssk_sk == action and (not key or e.tags.key == key) then return e end
  for _, child in ipairs(e.children) do
    local result = find(child, action, key)
    if result then return result end
  end
end

local function click(element, alt)
  assert(UI.on_click{element=assert(element), player_index=1, alt=alt})
end

local function chart(tab)
  return player.gui.screen.ssk_main.ssk_inner.ssk_tabs["content_" .. tab].ssk_chart
end

local function details(panel)
  local side = panel.ssk_body.ssk_sidebar
  return (side or panel).ssk_selected_material
end

local function fold_button(panel, expanded)
  local button = assert(find(panel.ssk_bar, "sidebar_toggle"))
  local children = button.parent.children
  assert(children[button.get_index_in_parent() + 1].name == "ssk_chart_settings")
  assert(button.type == "sprite-button" and button.spec.style == "tool_button" and button.toggled == expanded)
  assert(LOC(button.tooltip) == (expanded and "Hide overview and details" or "Show overview and details"))
  return button
end

for _, managed in ipairs({false, true}) do
  player.mod_settings[setting] = {value=managed}
  local us = {tab_id="sankey", chart_zoom=2.5, sel=focus_key, pinned=focus_key,
    plain_names_default=true, readability_defaults=true}
  storage.ui[1] = us
  local fx = SK.focus_state(us)
  fx.focus, fx.zoom, fx.pinned = focus_key, 8, other_key
  UI.open(player)
  local full = chart("sankey")
  local pane = SK.scroll_pane(full)
  assert(details(full).tags.key == focus_key)
  local width = us.chart_layout_width
  if managed then assert(SK.pan_to(player, full, us, 1e6, 1e6)) end
  local before = us.chart_viewport
  click(fold_button(full, true))
  assert(not details(full) and not full.ssk_body.ssk_sidebar)
  assert(SK.scroll_pane(full) == pane and us.chart_layout_width == width + 328)
  assert(us.sel == focus_key and us.pinned == focus_key and us.chart_zoom == 2.5)
  if managed then
    local v = us.chart_viewport
    assert(v.x == math.min(before.x, v.max_x) and v.y == math.min(before.y, v.max_y))
  end
  local node = assert(find(pane, "node", other_key))
  click(node, true)
  local floating = assert(player.gui.screen.ssk_rate_card)
  assert(floating.tags.key == other_key and floating.tags.tab == "sankey")
  click(floating.children[1].ssk_rate_card_pin)
  assert(floating.valid and not player.gui.screen.ssk_rate_card)
  click(node)
  assert(us.sel == other_key and not details(full))

  us.tab_id = "focus"
  UI.open(player, {width=800, height=440})
  local panel = chart("focus")
  local side = assert(panel.ssk_body.ssk_sidebar)
  local overview = assert(side.ssk_overview)
  assert((overview.ssk_overview_map.ssk_viewport_outline ~= nil) == managed)
  local detail = details(panel)
  assert(detail.tags.key == focus_key and not find(detail, "deselect"))
  assert(not detail.ssk_selection_actions.ssk_selection_focus)
  local scroll = detail.ssk_selected_scroll
  assert(scroll.ssk_rate_card_body.ssk_rate_card_history)
  local text = {}
  local function captions(element)
    if element.caption then text[#text + 1] = LOC(element.caption) end
    for _, child in ipairs(element.children) do captions(child) end
  end
  captions(scroll)
  local lines = table.concat(text, "\n")
  assert(lines:find("Made by", 1, true) and lines:find("Used by", 1, true))
  local target = assert(find(overview, "overview_jump", other_key))
  click(target)
  assert(fx.focus == focus_key and fx.sel == other_key and not fx.center_pending and not fx.focus_hist)
  assert(details(panel).tags.key == other_key and details(panel).ssk_selection_actions.ssk_selection_focus)
  local focus_pane = SK.scroll_pane(panel)
  if not managed then assert(focus_pane.last_scroll_target) end
  click(find(focus_pane, "node", other_key), true)
  local focus_card = assert(player.gui.screen.ssk_rate_card)
  assert(focus_card.tags.tab == "focus" and floating.valid)
  click(focus_card.children[1].ssk_rate_card_pin)
  assert(focus_card.name ~= floating.name)
  focus_card.destroy()
  floating.destroy()
  click(find(details(panel), "deselect"))
  assert(details(panel).tags.key == focus_key and not fx.sel)
  local auto_scroll = details(panel).ssk_selected_scroll
  UI.refresh(player, true)
  assert(auto_scroll.valid and auto_scroll == details(panel).ssk_selected_scroll)
  click(fold_button(panel, true))
  assert(not details(panel) and fx.zoom == 8 and fx.pinned == other_key)
  if managed then
    local v = fx.chart_viewport
    assert(v.max_y > 0 or v.max_x > 0, "Focus fixture must exercise scrolling")
    SK.pan_to(player, panel, fx, 0, 0)
    UI.on_chart_page({player_index=1}, 1)
    assert(v.x == math.min(v.w, v.max_x))
    player.zoom_limits = {closest={zoom=1}, furthest={zoom=1}, furthest_game_view=1}
    player.set_zoom_limits = function(_, limits) player.zoom_limits = limits end
    UI.on_chart_wheel({player_index=1, element=focus_pane.ssk_canvas}, 0, 1e6)
    assert(v.y == v.max_y)
    UI.release_chart_zoom(game.tick + 1)
  end
  UI.open(player)
  fold_button(chart("focus"), false)
  player.mod_settings[setting].value = not managed
  UI.on_sankey_viewport_setting_changed(player)
  panel = chart("focus")
  fold_button(panel, false)
  assert((panel.ssk_body.ssk_viewport ~= nil) == not managed)
  player.mod_settings[setting].value = managed
  us.tab_id = "sankey"
  UI.open(player)
  fold_button(chart("sankey"), false)
  assert(fx.sidebar_folded and us.sidebar_folded)
  us.canvas_w = 620
  UI.refresh(player)
  full = chart("sankey")
  click(fold_button(full, false))
  local drawer = assert(details(full))
  assert(not full.ssk_body.ssk_sidebar and drawer.style.top_margin < 0 and drawer.tags.key == other_key)
  assert(SK.scroll_pane(full).style.width == (managed and us.chart_viewport.w or 620))
  click(fold_button(full, true))
  assert(not details(full) and us.sel == other_key)

  us.tab_id = "focus"
  UI.refresh(player)
  panel = chart("focus")
  click(fold_button(panel, false))
  assert(details(panel).tags.key == focus_key and not panel.ssk_body.ssk_sidebar)
  click(find(panel, "f_clear_history"))
  assert(not details(panel) and not panel.ssk_body.ssk_sidebar and not fx.chart_viewport)
  assert(not fold_button(panel, true).enabled)

  local balance = player.gui.screen.add{type="flow"}
  local inspector = SK.balance_state(us)
  inspector.focus = focus_key
  SK.fill(player, balance, inspector, 900, 360, true)
  assert(balance.ssk_sp and not balance.ssk_body and not find(balance, "sidebar_toggle"))
  balance.destroy()
end

-- Force each overflow combination without depending on fixture recipe counts.
do
  local View = TREQ("scripts.view")
  local original_build = View.build
  local panel = player.gui.screen.add{type="flow"}
  local L = {nodes={}, cols={}, seconds=60}
  local build_width, build_height
  View.build = function(_, _, width, height)
    build_width, build_height = width, height
    return L
  end
  for _, managed in ipairs({false, true}) do
    player.mod_settings[setting] = {value=managed}
    for _, view in ipairs({"detail", "focus"}) do
      for _, mode in ipairs({"expanded", "folded", "drawer"}) do
        local W, H = mode == "drawer" and 620 or 1400, 400
        local input_h = H + (view == "detail" and mode == "drawer" and 28 or 0)
        local chart_w = mode == "expanded" and W - 328 or W
        local us = {view=view, focus=view == "focus" and focus_key or nil, sel=focus_key,
          sidebar_folded=mode == "folded"}
        local reserve_horizontal = managed and view == "detail"
        local content_h = reserve_horizontal and H - 12 or H
        local seen_width
        for _, case in ipairs({
          {0, 0, false, false}, {1, -12, true, false}, {-12, 1, false, true},
          {1, 0, true, true}, {0, 1, true, true}, {-1, -1, false, false},
        }) do
          local x, y = case[3], case[4]
          if reserve_horizontal then y = case[2] > 0 end
          local inner_w, inner_h = chart_w - (y and 12 or 0), H - ((x or reserve_horizontal) and 12 or 0)
          L.content_w, L.content_h = chart_w + case[1], content_h + case[2]
          SK.fill(player, panel, us, W, input_h, seen_width == nil)
          seen_width = seen_width or build_width
          assert(build_width == seen_width, "Overflow must not change the layout width")
          if reserve_horizontal then assert(build_height == H - 12, "Layout must account for the reserved track") end
          local pane = SK.scroll_pane(panel)
          assert(panel.ssk_body.style.horizontal_spacing == 0, "Chart and sidebar must meet")
          assert(pane.style.width == (managed and inner_w or chart_w))
          assert(pane.style.height == (managed and inner_h or H))
          assert(pane.ssk_canvas.style.width == math.max(inner_w, L.content_w))
          assert(pane.ssk_canvas.style.height == math.max(inner_h, L.content_h))
          if managed then
            local track = panel.ssk_body.ssk_viewport
            local v = us.chart_viewport
            local track_visible = x or reserve_horizontal
            assert(track.ssk_scroll_x.visible == track_visible and track.ssk_viewport_row.ssk_scroll_y.visible == y)
            assert(track.ssk_scroll_x.children[7].visible == ((x and y) or (reserve_horizontal and not x)))
            assert(track.ssk_scroll_x.style.width == inner_w + (track_visible and y and 12 or 0))
            assert(v.w == inner_w and v.h == inner_h)
            assert(v.max_x == math.max(0, L.content_w - inner_w) and v.max_y == math.max(0, L.content_h - inner_h))
          else
            assert(pane.horizontal_scroll_policy == (x and "always" or "never"))
            assert(pane.vertical_scroll_policy == (y and "always" or "never"))
          end
          if mode == "drawer" then
            local drawer = assert(details(panel))
            assert(drawer.style.left_margin + drawer.style.width == inner_w)
            assert(drawer.style.height == inner_h - 8)
          elseif mode == "expanded" then
            assert(panel.ssk_body.ssk_sidebar.style.vertical_spacing == 8)
          end
        end
        if view == "focus" then
          L.budget = {nodes=1, links=1}
          L.content_w, L.content_h = 10, H - 24
          SK.fill(player, panel, us, W, H, false)
          assert(panel.ssk_size_notice.visible and SK.scroll_pane(panel).style.height == H - 24)
          assert(SK.scroll_pane(panel).ssk_canvas.style.width == chart_w)
          L.budget = nil
          us.focus, us.sel = nil, nil
          SK.fill(player, panel, us, W, H, false)
          local pane = SK.scroll_pane(panel)
          assert(pane.ssk_canvas.style.width == W and pane.ssk_canvas.style.height == H)
          assert(not us.chart_viewport and pane.vertical_scroll_policy == "never")
        end
      end
    end
  end
  View.build = original_build
  panel.destroy()
end

UI.close(player)
storage.ui[1] = previous_ui
player.mod_settings[setting] = previous_setting
player.zoom_limits, player.set_zoom_limits = previous_limits, previous_set_limits
UI.open(player)
print("CHART SIDEBAR OK: separate saved folds, Focus details and jump, native/managed scrolling, narrow drawer")
