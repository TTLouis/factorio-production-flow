-- Per-player button placement: top-left mod_gui flow, shortcut bar, both or none.
return function(handlers, root)
  local UI = TREQ("scripts.ui")
  local mod_gui = package.loaded["mod-gui"]
  local NAME = "ssk-toggle-window"
  local first = game.players[1]
  local original = { flow = mod_gui.get_button_flow, get_player = game.get_player, players = game.players,
    connected = game.connected_players, second_ui = storage.ui[2] }
  UI.close(first)

  -- The shared mock uses gui.top as the flow. Mirror core/lualib/mod-gui.lua here,
  -- including the frames it creates as a side effect.
  local flow_calls = 0
  mod_gui.get_button_flow = function(player)
    flow_calls = flow_calls + 1
    local gui = player.gui.top
    if gui.mod_gui_button_flow then return gui.mod_gui_button_flow end
    local frame = gui.mod_gui_top_frame or gui.add { type = "frame", name = "mod_gui_top_frame" }
    return frame.mod_gui_inner_frame or frame.add { type = "frame", name = "mod_gui_inner_frame" }
  end

  local function new_player(index)
    local p = { index = index, surface = first.surface, print = first.print, force = first.force, force_index = 1,
      display_resolution = first.display_resolution, display_scale = 1, available = {}, toggled = {},
      gui = { screen = root(), top = root(), left = root() },
      mod_settings = setmetatable({}, { __index = first.mod_settings }) }
    p.set_shortcut_available = function(name, value) assert(name == NAME and type(value) == "boolean"); p.available[name] = value end
    p.set_shortcut_toggled = function(name, value) assert(name == NAME and type(value) == "boolean"); p.toggled[name] = value end
    return p
  end
  local a, b = new_player(1), new_player(2)
  local unlock = { researched = false }
  FORCE.technologies = { [NAME] = unlock }
  game.players, game.connected_players = { a, b }, { a, b }
  game.get_player = function(index) return game.players[index] end

  local function set(player, value)
    player.mod_settings["ssk-button-placement"] = { value = value }
    handlers.on_runtime_mod_setting_changed { player_index = player.index, setting = "ssk-button-placement",
      setting_type = "runtime-per-user" }
  end
  local function top(player)
    local frame = player.gui.top.mod_gui_top_frame
    return frame and frame.mod_gui_inner_frame and frame.mod_gui_inner_frame.ssk_toggle
  end
  local function check(player, corner, bar, message)
    assert((top(player) ~= nil) == corner, message .. ": top-left button")
    assert(player.available[NAME] == bar, message .. ": shortcut availability")
    assert(player.toggled[NAME] == UI.is_open(player), message .. ": toggled state")
  end
  local function press(player, name)
    handlers.on_lua_shortcut { player_index = player.index, prototype_name = name or NAME }
  end

  -- A missing setting and the default value both keep the original button.
  handlers.on_player_created { player_index = 1 }
  handlers.on_player_created { player_index = 2 }
  check(a, true, false, "missing setting")
  set(a, "top-left")
  check(a, true, false, "default")
  assert(#a.gui.top.mod_gui_top_frame.mod_gui_inner_frame.children == 1, "one button only")
  assert(not unlock.researched, "The default must not dock a greyed-out shortcut")

  -- Every transition leaves exactly the chosen buttons and no empty frame.
  local modes = { ["top-left"] = { true, false }, ["shortcut-bar"] = { false, true }, both = { true, true }, none = { false, false } }
  set(a, "none")
  assert(not unlock.researched, "Hiding the button must not dock the shortcut")
  for from, was in pairs(modes) do
    for to, want in pairs(modes) do
      set(a, from); check(a, was[1], was[2], from)
      set(a, to); check(a, want[1], want[2], from .. " -> " .. to)
      assert((a.gui.top.mod_gui_top_frame ~= nil) == want[1], from .. " -> " .. to .. " left an empty frame")
    end
  end
  assert(unlock.researched, "Choosing the shortcut bar docks the shortcut")
  check(b, true, false, "another player's setting")

  -- Removing the button never creates the frame it is about to remove.
  set(a, "none")
  local calls = flow_calls
  UI.ensure_button(a)
  assert(flow_calls == calls and #a.gui.top.children == 0, "none must not create mod_gui frames")

  -- The shortcut toggles only the caller's window; every close path clears it.
  set(a, "shortcut-bar")
  press(a, "ssk-cell-tool")
  assert(not UI.is_open(a), "Other shortcuts must be ignored")
  press(a)
  assert(UI.is_open(a) and a.toggled[NAME] and not UI.is_open(b) and not b.toggled[NAME], "Shortcut opens one window")
  set(a, "both"); check(a, true, true, "changing the setting while open")
  UI.open(a); assert(a.toggled[NAME], "Reopening keeps the shortcut pressed")
  press(a)
  assert(not UI.is_open(a) and a.toggled[NAME] == false, "Shortcut closes the window")
  handlers.on_gui_click { player_index = 1, element = top(a) }
  assert(UI.is_open(a) and a.toggled[NAME], "Top-left button also presses the shortcut")
  handlers.on_gui_closed { player_index = 1, element = a.gui.screen.ssk_main }
  assert(not UI.is_open(a) and a.toggled[NAME] == false, "Esc releases the shortcut")
  handlers.cmd_sankey { player_index = 1 }
  assert(a.toggled[NAME], "The command presses the shortcut")
  handlers.cmd_sankey { player_index = 1 }
  a.display_resolution = { width = 300, height = 200 }
  press(a)
  assert(not UI.is_open(a) and a.toggled[NAME] == false, "A refused window leaves the shortcut released")
  a.display_resolution = first.display_resolution

  -- Other mods' buttons keep the shared frame, and ours keeps its position.
  set(a, "top-left")
  local inner = a.gui.top.mod_gui_top_frame.mod_gui_inner_frame
  local other = inner.add { type = "sprite-button", name = "other_mod_button" }
  UI.ensure_button(a)
  assert(inner.children[1].name == "ssk_toggle" and inner.children[2] == other, "Refreshing must not reorder buttons")
  for _, mode in ipairs({ "none", "shortcut-bar" }) do
    set(a, "top-left"); set(a, mode)
    assert(a.gui.top.mod_gui_top_frame.valid and inner.valid and other.valid and #inner.children == 1,
      "Another mod's button must survive")
  end
  other.destroy()
  UI.ensure_button(a)
  assert(inner.valid, "An empty frame we did not empty is not ours to remove")
  set(a, "top-left")
  a.gui.top.mod_gui_top_frame.add { type = "flow", name = "other_mod_flow" }
  set(a, "none")
  assert(a.gui.top.mod_gui_top_frame and a.gui.top.mod_gui_top_frame.other_mod_flow, "Foreign frame content must survive")
  a.gui.top.mod_gui_top_frame.destroy()

  -- Older mod_gui flow.
  local legacy = a.gui.top.add { type = "flow", name = "mod_gui_button_flow" }
  set(a, "top-left"); assert(legacy.ssk_toggle)
  set(a, "none"); assert(legacy.valid and not legacy.ssk_toggle)
  legacy.destroy()

  -- A setting changed while away applies on join, upgrade and team changes.
  a.mod_settings["ssk-button-placement"] = { value = "shortcut-bar" }
  handlers.on_player_joined_game { player_index = 1 }
  check(a, false, true, "join")
  a.mod_settings["ssk-button-placement"] = { value = "both" }
  unlock.researched = false
  handlers.cc()
  check(a, true, true, "configuration change"); check(b, true, false, "configuration change")
  assert(unlock.researched)
  a.mod_settings["ssk-button-placement"] = { value = "none" }
  handlers.init()
  check(a, false, false, "init")
  press(a); assert(UI.is_open(a))
  UI.on_force_changed(a); check(a, false, false, "team change")

  -- Map settings and other per-player settings leave the buttons alone.
  a.available = {}
  handlers.on_runtime_mod_setting_changed { setting = "ssk-button-placement" }
  handlers.on_runtime_mod_setting_changed { setting = "ssk-min-ribbon-px", player_index = 1 }
  assert(next(a.available) == nil)

  UI.on_player_removed(2)
  FORCE.technologies = nil
  mod_gui.get_button_flow, game.get_player = original.flow, original.get_player
  game.players, game.connected_players, storage.ui[2] = original.players, original.connected, original.second_ui
  UI.open(first)
  print("BUTTON PLACEMENT OK: four modes, per-player isolation, shortcut toggling and shared mod_gui frame cleanup")
end
