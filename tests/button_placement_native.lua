-- Injected into a private mod copy by button_placement_native.py. No OS input.
local T = {}
local NAME, SETTING = "ssk-toggle-window", "ssk-button-placement"
local mode = require("scripts.button_placement_mode")
local out = "button-placement/"

local function shot(name)
  game.take_screenshot { player = 1, path = out .. name .. ".png", resolution = { 1920, 1080 }, show_gui = true, force_render = true }
end

local function button(p)
  local frame = p.gui.top.mod_gui_top_frame
  return frame and frame.mod_gui_inner_frame and frame.mod_gui_inner_frame.ssk_toggle
end

local function state(p)
  local s = { top_button = button(p) ~= nil, top_frame = p.gui.top.mod_gui_top_frame ~= nil,
    window = p.gui.screen.ssk_main ~= nil }
  if prototypes.shortcut[NAME] then
    s.available, s.toggled = p.is_shortcut_available(NAME), p.is_shortcut_toggled(NAME)
    s.docked = p.force.technologies[NAME].researched
  end
  return s
end

local function expect(p, name, want)
  local got = state(p)
  for key, value in pairs(want) do
    assert(got[key] == value, name .. "." .. key .. ": " .. helpers.table_to_json(got))
  end
  storage.placement.results[name] = got
end

local function set(p, value) p.mod_settings[SETTING] = { value = value } end
local function click_top(p)
  script.get_event_handler(defines.events.on_gui_click) { player_index = p.index, element = button(p), tick = game.tick }
end
local function click_bar(p, action)
  for _, element in ipairs(p.gui.screen.ssk_main.ssk_window_bar.children) do
    if element.tags.ssk_ui == action then
      script.get_event_handler(defines.events.on_gui_click) { player_index = p.index, element = element, tick = game.tick }
      return
    end
  end
  error("Missing title-bar button " .. action)
end
local function press(p)
  script.get_event_handler(defines.events.on_lua_shortcut) { player_index = p.index, prototype_name = NAME, tick = game.tick }
end
local other = "ssk-placement-companion"

-- Each step acts, then the state is checked and captured after the GUI settles.
local corner = { top_button = true, top_frame = true, window = false }
local steps = {
  { "top-left-closed", function() end, corner },
  { "top-left-open", click_top, { top_button = true, window = true } },
  { "help", function(p) click_bar(p, "help") end, { window = true } },
}
if not mode.baseline then
  corner.available, corner.toggled, corner.docked = false, false, false
  local more = {
    { "shortcut-bar-closed", function(p) click_top(p); set(p, "shortcut-bar") end,
      { top_button = false, top_frame = false, available = true, toggled = false, docked = true, window = false } },
    { "shortcut-bar-open", press, { top_button = false, top_frame = false, available = true, toggled = true, window = true } },
    { "both-open", function(p) set(p, "both") end, { top_button = true, available = true, toggled = true, window = true } },
    { "both-closed", press, { top_button = true, top_frame = true, available = true, toggled = false, window = false } },
    { "none", function(p) set(p, "none") end, { top_button = false, top_frame = false, available = false, toggled = false, window = false } },
    { "back-to-top-left", function(p) set(p, "top-left") end, { top_button = true, top_frame = true, available = false, toggled = false } },
    { "other-mod-shown", function(p) remote.call(other, "add", p.index) end, { top_button = true, top_frame = true } },
    { "other-mod-shortcut-bar", function(p) set(p, "shortcut-bar") end, { top_button = false, top_frame = true, available = true },
      function(p) assert(#p.gui.top.mod_gui_top_frame.mod_gui_inner_frame.children == 1, "Companion button must survive") end },
    { "force-reset", function(p) p.force.reset() end, { top_button = false, available = true, docked = false } },
  }
  for _, step in ipairs(more) do steps[#steps + 1] = step end
end

local GAP = 40
function T.tick()
  local p = game.get_player(1)
  if not p or not p.connected then return end
  local s = storage.placement
  if not s then s = { start = game.tick + 20, results = {} }; storage.placement = s end
  if p.controller_type == defines.controllers.cutscene then p.exit_cutscene() end
  local d = game.tick - s.start
  if d < 0 or s.done then return end
  local step, phase = steps[math.floor(d / GAP) + 1], d % GAP
  if not step then
    if phase == 0 then
      s.done = true
      helpers.write_file(out .. "results.json", helpers.table_to_json { engine = helpers.game_version,
        resolution = p.display_resolution, scale = p.display_scale, states = s.results })
      log("BUTTON PLACEMENT NATIVE PASS: " .. #steps .. " states")
    end
  elseif phase == 0 then step[2](p)
  elseif phase == 15 then
    expect(p, step[1], step[3])
    if step[4] then step[4](p) end
    shot(step[1])
  end
end

-- Two players in a private main-menu simulation. Handler dispatch, not mouse
-- input: simulations never draw the shortcut bar, so it cannot be clicked there.
function T.install_simulation()
  remote.add_interface("ssk-placement-simulation", { tick = function()
    local sim, s = game.simulation, storage.sim
    if not s then
      s = { a = sim.create_test_player { name = "a" }, b = sim.create_test_player { name = "b" }, n = 0 }
      storage.sim = s
      -- Test players do not raise on_player_created.
      for _, p in ipairs({ s.a, s.b }) do
        script.get_event_handler(defines.events.on_player_created) { player_index = p.index, tick = game.tick }
      end
      return
    end
    s.n = s.n + 1
    local a, b = state(s.a), state(s.b)
    local kept = b.top_button and not b.available and not b.toggled and not b.window
    if s.n == 5 then
      assert(a.top_button and not a.available and kept, "defaults")
      set(s.a, "shortcut-bar")
    elseif s.n == 10 then
      assert(not a.top_button and not a.top_frame and a.available and kept, "setting changed for one player")
      press(s.a)
    elseif s.n == 15 then
      assert(a.window and a.toggled and kept, "window opened for one player")
      press(s.a)
    elseif s.n == 20 then
      assert(not a.window and not a.toggled and kept, "window closed for one player")
      log("BUTTON PLACEMENT PLAYERS PASS: " .. helpers.table_to_json { a = a, b = b })
    end
  end })
end

return T
