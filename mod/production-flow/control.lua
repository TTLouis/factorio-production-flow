local ForceScope = require("scripts.force_scope")
local Loc = require("scripts.locale")
-- Production Flow — control stage entry point (event wiring only)

local Graph = require("scripts.graph")
local Sampler = require("scripts.sampler")
local UI = require("scripts.ui")
local CellOutlines = require("scripts.cell_outlines")
local Canvas = require("scripts.canvas")
local Transfers = require("scripts.transfers")
local SERockets = require("scripts.se_rockets")
local SECannons = require("scripts.se_cannons")
local Cells = require("scripts.cells")
local CellRail = require("scripts.cell_rail")
local CellCapacity = require("scripts.cell_capacity")
local Mining = require("scripts.mining_details")
local CellTips = require("scripts.cell_tips")
local Export = require("scripts.export")
local CellSelection = require("shared.cell_selection")
local ElectricityBalance = require("scripts.electricity_balance")

local WINDOW_SHORTCUT = require("shared.window_shortcut")
local STATS_EVERY = 60
local UI_REFRESH_STRIDE, UI_REFRESH_SLOTS = 6, 50 -- One pass per player every 300 ticks.

local function init_team(rescan)
  Sampler.init()
  if rescan then Sampler.rescan() end
  if ForceScope.data().production_cells then Cells.reindex() end
end

local function track(force)
  if ForceScope.register(force) then
    ForceScope.run(force, init_team, true)
    UI.on_teams_changed()
  end
end

-- GUI and selection handlers run against the caller's current team.
local function on_player_event(event, handler)
  script.on_event(event, function(e)
    local player = game.get_player(e.player_index)
    if player then return ForceScope.run(ForceScope.view(player), handler, e) end
  end)
end

-- When Factorio dissolves a team, move its cell definitions into the survivor.
-- Re-baseline statistics because the engine may combine cumulative counters.
if defines.events.on_forces_merged then
  script.on_event(defines.events.on_forces_merged, function(e)
    ElectricityBalance.on_force_changed()
    Export.on_forces_merged(e.source_index, e.destination.index)
    UI.discard_all_hidden()
    Mining.invalidate(nil, nil, e.source_index, e.destination.index)
    local teams = storage.force_production
    local source = teams and teams[e.source_index]
    if not source and e.destination ~= game.forces.player and not ForceScope.team(e.destination) then
      if e.source_name == "spectator" then UI.on_teams_changed() end
      return
    end
    ForceScope.register(e.destination)
    ForceScope.run(e.destination, function()
      init_team(true)
      ForceScope.data().stat_last = {}
      if source then Cells.import_records(source.production_cells) end
    end)
    if teams then teams[e.source_index] = nil end
    UI.on_teams_changed(e.destination)
  end)
end

local function setup(rescan)
  storage.test = storage.test or {}
  storage.ui = storage.ui or {}
  Graph.build()
  CellCapacity.index()
  for _, player in pairs(game.players) do ForceScope.register(player.force) end
  ForceScope.each(init_team, rescan)
  if SERockets.available() then SERockets.init(game.tick) end
  if SECannons.available() then SECannons.init(game.tick) end
  for _, p in pairs(game.players) do UI.ensure_button(p) end
  if game.simulation and not remote.interfaces[CellTips.interface] then CellTips.register(UI) end
end

if SECannons.available() then
  script.on_event(defines.events.on_script_trigger_effect, function(e) SECannons.on_effect(e) end)
end

-- SE declares public custom events in the data stage. Registration occurs on
-- every control load (including save reload), with no private SE state access.
if SERockets.available() then
  script.on_event(defines.events.se_on_cargo_rocket_launched, SERockets.on_launch)
  if type(defines.events.se_on_cargo_rocket_padless)=="number" then
    script.on_event(defines.events.se_on_cargo_rocket_padless, SERockets.on_padless)
  end
end

script.on_init(function() setup(true) end)
script.on_configuration_changed(function()
  -- Never carry a closed window's widgets into another version of the mod or game.
  UI.discard_all_hidden()
  Mining.invalidate()
  Export.cancel_all()
  setup(true)
  UI.sanitize_saved_states()
  ForceScope.each(Cells.prune_transport_adjustments)
  for _, player in pairs(game.connected_players) do
    if UI.is_open(player) then UI.open(player) end
  end
end)

script.on_event(defines.events.on_player_controller_changed, function(e)
  CellOutlines.on_controller_changed(e)
  local player = game.get_player(e.player_index)
  if player then UI.sync_spectator_access(player) end
end)

script.on_event(defines.events.on_player_removed, function(e)
  Export.cancel(e.player_index)
  UI.on_player_removed(e.player_index)
  ForceScope.each(Cells.on_player_removed, e.player_index)
end)

script.on_event(defines.events.on_player_left_game, function(e)
  Export.cancel(e.player_index)
  UI.on_player_left(e.player_index)
end)

script.on_event(defines.events.on_player_created, function(e)
  local player = game.get_player(e.player_index)
  track(player.force)
  UI.ensure_button(player)
end)

script.on_event(defines.events.on_player_joined_game, function(e)
  local player = game.get_player(e.player_index)
  track(player.force)
  UI.on_player_joined(player)
end)

script.on_event(defines.events.on_force_created, function(e)
  Canvas.on_force_created(e.force)
  if e.force.name == "spectator" then UI.on_teams_changed() end
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(e)
  if e.setting == "ssk-button-placement" and e.player_index then
    local player = game.get_player(e.player_index)
    if player then UI.ensure_button(player) end
  end
  if e.setting == "ssk-live-sankey-overview" and e.player_index then
    local player = game.get_player(e.player_index)
    if player then UI.on_sankey_viewport_setting_changed(player) end
  end
  if (e.setting == "ssk-detailed-sankey-ribbons" or e.setting == "ssk-min-ribbon-px"
    or e.setting == "ssk-fluid-scale") and e.player_index then
    local player = game.get_player(e.player_index)
    if player then UI.on_sankey_ribbon_setting_changed(player) end
  end
  if e.setting == "ssk-sankey-overview-bands" then
    for _, player in pairs(game.connected_players) do
      UI.on_sankey_overview_bands_changed(player)
    end
  end
  if e.setting == "ssk-window-seconds" then ForceScope.each(Sampler.init) end
  if e.setting == "ssk-stock-scan-minutes" then ForceScope.each(Sampler.on_stock_interval_changed) end
  if e.setting == "ssk-allow-small-window" then
    local player = e.player_index and game.get_player(e.player_index)
    if player then UI.on_display_changed(player) end
  end
  if e.setting == "ssk-return-direction-markers" then
    local player = e.player_index and game.get_player(e.player_index)
    if player and UI.is_open(player) then UI.refresh(player) end
  end
end)

---------------------------------------------------------------------------
-- entity registry
---------------------------------------------------------------------------
local build_filter = { {filter="type",type="container"}, {filter="type",type="logistic-container"},
  {filter="type",type="temporary-container"}, {filter="type",type="cargo-landing-pad"}, {filter="type",type="space-platform-hub"},
  {filter="type",type="electric-pole"}, {filter="type",type="mining-drill"} }
for _, t in ipairs(Sampler.TYPES) do build_filter[#build_filter + 1] = { filter = "type", type = t } end
for _, t in ipairs(CellSelection.power_types) do build_filter[#build_filter + 1] = { filter = "type", type = t } end

-- The original registry also detects eventless changes of entity ownership.
-- Additional teams keep only their own machines and storage containers.
local function add_entity(entity)
  Sampler.add(entity)
  if entity.force ~= game.forces.player then ForceScope.run(entity.force, Sampler.add, entity) end
end

local function invalidate_drill(entity)
  if entity and entity.valid and entity.type == "mining-drill" then
    Mining.invalidate(entity.surface_index or (entity.surface and entity.surface.index))
  end
end

for _, name in ipairs({ "on_built_entity", "on_robot_built_entity", "script_raised_built",
                        "script_raised_revive", "on_space_platform_built_entity" }) do
  local id = defines.events[name]
  if id then
    script.on_event(id, function(e)
      ElectricityBalance.on_pole_changed(e.entity)
      add_entity(e.entity)
      ForceScope.run(e.entity.force, Cells.on_built, e.entity)
      invalidate_drill(e.entity)
    end, build_filter)
  end
end
local clone_filter = { { filter = "type", type = "train-stop" } }
for _, filter in ipairs(build_filter) do clone_filter[#clone_filter + 1] = filter end
script.on_event(defines.events.on_entity_cloned, function(e)
  ElectricityBalance.on_pole_changed(e.destination)
  add_entity(e.destination)
  ForceScope.run(e.destination.force, Cells.on_cloned, e.source, e.destination)
  ForceScope.run(e.destination.force, CellRail.on_cloned, e.source, e.destination)
  invalidate_drill(e.destination)
end, clone_filter)
local removal_filter = { { filter = "type", type = "mining-drill" }, { filter = "type", type = "electric-pole" } }
for _, t in ipairs(Sampler.TYPES) do removal_filter[#removal_filter + 1] = { filter = "type", type = t } end
for _, name in ipairs({ "on_player_mined_entity", "on_robot_mined_entity", "on_entity_died",
                        "script_raised_destroy", "on_space_platform_mined_entity" }) do
  local id = defines.events[name]
  if id then
    script.on_event(id, function(e)
      if e.entity and e.entity.valid then ForceScope.run(e.entity.force, Sampler.on_removed, e.entity) end
      ElectricityBalance.on_pole_changed(e.entity)
      invalidate_drill(e.entity)
    end, removal_filter)
  end
end
-- removals are handled lazily by the sampler (invalid entities are dropped on visit)

if defines.events.on_resource_depleted then
  script.on_event(defines.events.on_resource_depleted, function(e)
    if e.entity.valid then Mining.invalidate(e.entity.surface_index) end
  end)
end
if defines.events.on_surface_cleared then
  script.on_event(defines.events.on_surface_cleared, function(e)
    ElectricityBalance.on_surface_deleted(e.surface_index)
    Mining.invalidate(e.surface_index, true)
  end)
end

local track_cargo = Transfers.available()
if track_cargo then
  if defines.events.on_space_platform_changed_state then
    script.on_event(defines.events.on_space_platform_changed_state, Transfers.on_platform_changed_state)
  end
  -- Platform cargo leaves the hub when ascent starts. Capture that manifest
  -- before a storage scan can establish a newer, already-unloaded baseline.
  if defines.events.on_cargo_pod_started_ascending then
    script.on_event(defines.events.on_cargo_pod_started_ascending, Transfers.on_departed)
  end
  if defines.events.on_rocket_launch_ordered then
    script.on_event(defines.events.on_rocket_launch_ordered, Transfers.on_rocket_launch_ordered)
  end
  script.on_event(defines.events.on_cargo_pod_finished_ascending, Transfers.on_departed)
  script.on_event(defines.events.on_cargo_pod_finished_descending, Transfers.on_landed)
  script.on_event(defines.events.on_cargo_pod_delivered_cargo, function(e)
    -- Surface drops create their container internally, without a built event.
    if e.spawned_container then add_entity(e.spawned_container) end
    Transfers.on_delivered(e)
  end)
end

script.on_event(defines.events.on_surface_deleted, function(e)
  ElectricityBalance.on_surface_deleted(e.surface_index)
end)

script.on_event(defines.events.on_pre_surface_deleted, function(e)
  Export.on_surface_deleted(e.surface_index)
  UI.on_chart_surface_deleted(e.surface_index)
  ForceScope.each(Sampler.on_surface_deleted, e.surface_index)
  ForceScope.each(Cells.on_surface_deleted, e.surface_index)
  Mining.invalidate(e.surface_index, true)
  if track_cargo then Transfers.on_surface_deleted(e) end
end)

---------------------------------------------------------------------------
-- ticking
---------------------------------------------------------------------------
-- Mod set and SE version are fixed for a loaded session. Both SE hooks return
-- immediately when nothing is in flight. Production Flow loads after SE, so
-- these run after SE's own on_tick handlers in the same tick.
local se_rockets_active = SERockets.available()
local se_cannons_active = SECannons.available()
script.on_event(defines.events.on_train_changed_state, function(e) ForceScope.each(CellRail.on_state, e) end)
script.on_event(defines.events.on_train_created, function(e) ForceScope.each(CellRail.on_train_created, e) end)
local function tick_team(tick)
  Sampler.on_tick(tick)
  CellRail.on_tick(tick)
  local cells = ForceScope.data().production_cells
  if cells and cells.clones then Cells.resolve_clones() end
end
script.on_event(defines.events.on_tick, function(e)
  UI.release_chart_zoom(e.tick)
  ForceScope.each(tick_team, e.tick)
  if se_rockets_active then SERockets.on_tick(e.tick) end
  if se_cannons_active then SECannons.on_tick(e.tick) end
  ElectricityBalance.on_tick(e.tick)
  UI.step_chart_draws(e.tick)
  Export.on_tick()
end)

script.on_nth_tick(STATS_EVERY, function(e) ForceScope.each(Sampler.on_stats, e.tick) end)
script.on_nth_tick(UI_REFRESH_STRIDE, function(e) UI.auto_refresh(e.tick / UI_REFRESH_STRIDE, UI_REFRESH_SLOTS) end)
script.on_nth_tick(600, function(e)
  UI.expire_hidden(e.tick)
  ForceScope.each(Sampler.on_stock, e.tick)
  if track_cargo then Transfers.on_housekeeping(e.tick) end
  if se_rockets_active then SERockets.prune(e.tick) end
  if se_cannons_active then SECannons.prune(e.tick) end
end)

---------------------------------------------------------------------------
-- GUI events
---------------------------------------------------------------------------
on_player_event(defines.events.on_gui_click, function(e)
  if not (e.element and e.element.valid) then return end
  if UI.on_click(e) then return end
end)

on_player_event(defines.events.on_lua_shortcut, function(e)
  if e.prototype_name == WINDOW_SHORTCUT then UI.toggle(game.get_player(e.player_index)) end
end)

on_player_event(defines.events.on_gui_checked_state_changed, function(e) UI.on_checked(e) end)
on_player_event(defines.events.on_gui_switch_state_changed, function(e) UI.on_switch(e) end)
on_player_event(defines.events.on_gui_elem_changed, function(e) UI.on_elem_changed(e) end)
on_player_event(defines.events.on_gui_text_changed, function(e) UI.on_text_changed(e) end)
on_player_event(defines.events.on_gui_confirmed, function(e) UI.on_confirmed(e) end)
on_player_event(defines.events.on_string_translated, function(e)
  if Export.on_string_translated(e) then return end
  Cells.on_string_translated(e); UI.on_string_translated(e) end)
on_player_event(defines.events.on_gui_selected_tab_changed, function(e) UI.on_tab_changed(e) end)
on_player_event(defines.events.on_gui_selection_state_changed, function(e) UI.on_selection(e) end)
on_player_event(defines.events.on_gui_value_changed, function(e) UI.on_value_changed(e) end)
on_player_event(defines.events.on_gui_location_changed, UI.on_chart_location_changed)
on_player_event(defines.events.on_gui_hover, function(e)
  if UI.on_hover(e, true) then return end
end)
on_player_event(defines.events.on_gui_leave, function(e)
  if UI.on_hover(e, false) then return end
end)

on_player_event(defines.events.on_gui_closed, function(e)
  if UI.on_closed(e) then return end
end)

local function display_changed(e)
  local p = game.get_player(e.player_index)
  UI.on_display_changed(p)
end
on_player_event(defines.events.on_player_display_resolution_changed, display_changed)
on_player_event(defines.events.on_player_display_scale_changed, display_changed)
on_player_event(defines.events.on_player_selected_area, Cells.on_selected)
on_player_event(defines.events.on_player_alt_selected_area, Cells.on_alt_selected)
on_player_event(require("shared.cell_selection").click, Cells.on_click_anywhere)
for _, wheel in ipairs({{"up",0,-48},{"down",0,48},{"left",-48,0},{"right",48,0}}) do
  on_player_event("ssk-sankey-scroll-"..wheel[1], function(e) UI.on_chart_wheel(e,wheel[2],wheel[3]) end)
end
on_player_event("ssk-sankey-zoom-in", function(e) UI.on_chart_zoom_wheel(e, 1) end)
on_player_event("ssk-sankey-zoom-out", function(e) UI.on_chart_zoom_wheel(e, -1) end)
on_player_event("ssk-sankey-page-left", function(e) UI.on_chart_page(e,-1) end)
on_player_event("ssk-sankey-page-right", function(e) UI.on_chart_page(e,1) end)
on_player_event(defines.events.on_player_cursor_stack_changed, function(e)
  Cells.on_cursor_changed(game.get_player(e.player_index))
end)
on_player_event(defines.events.on_player_changed_surface, function(e)
  local player = game.get_player(e.player_index)
  Cells.cancel(player)
  UI.on_surface_changed(player)
end)
script.on_event(defines.events.on_player_changed_force, function(e)
  ElectricityBalance.on_force_changed()
  Export.cancel(e.player_index)
  local player = game.get_player(e.player_index)
  if e.force and e.force.valid ~= false then ForceScope.run(e.force, Cells.cancel, player) end
  track(player.force)
  UI.on_force_changed(player)
end)

---------------------------------------------------------------------------
-- commands
---------------------------------------------------------------------------
commands.add_command("sankey", Loc("control-toggle-the-production-flow-window"), function(cmd)
  local p = game.get_player(cmd.player_index)
  if p then ForceScope.run(ForceScope.view(p), UI.toggle, p) end
end)
