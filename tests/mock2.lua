-- run from the mod folder:  cd mod/production-flow && lua5.2 ../../tests/mock2.lua
TESTDIR = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = "./?.lua;" .. package.path
-- ---------- mock GUI ----------
local Elem = {}
local RESERVED = {}
for w in ("name caption value style visible text state toggled switch_state tabs children children_names parent type index gui player_index tooltip sprite tags location direction elem_value items selected_index enabled selected_tab_index badge_text drag_target auto_center number position surface zoom column_count resize_to_sprite clicked_sprite hovered_sprite elem_type horizontal_scroll_policy vertical_scroll_policy entity anchor"):gmatch("%S+") do RESERVED[w] = true end
local GUI_PROPERTIES = {
  toggled = { button = true, ["sprite-button"] = true, error = "Only callable on button.", default = false },
  state = { checkbox = true, radiobutton = true, error = "Only callable on checkbox or radiobutton." },
  switch_state = { switch = true, error = "Only callable on switch." },
  selected_index = { ["drop-down"] = true, ["list-box"] = true, error = "Only callable on dropdown or listbox." },
}
LABELS = 0
local function invalidate_tree(element)
  for _, child in ipairs(element.children) do invalidate_tree(child) end
  element.valid = false
end
-- Factorio copies tags on read and write. Only nested, gap-free sequences keep numeric keys.
local function copy_tags(tags, dictionary)
  local size, count = #tags, 0
  for key in pairs(tags) do
    count = count + 1
    if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > size then dictionary = true end
  end
  dictionary = dictionary or count ~= size
  local copy = {}
  for key, value in pairs(tags) do
    copy[dictionary and tostring(key) or key] = type(value) == "table" and copy_tags(value) or value
  end
  return copy
end

local SPACING_DIRECTIONS = { horizontal_spacing = "horizontal", vertical_spacing = "vertical" }
local function new_style(spec, name)
  local values = spec.type == "table" and { column_alignments = {} } or {}
  values.name = name or spec.style or spec.type
  return setmetatable({}, {
    __index = values,
    __newindex = function(_, key, value)
      local direction = SPACING_DIRECTIONS[key]
      if direction and spec.type ~= "table"
        and not (spec.type == "flow" and (spec.direction or "horizontal") == direction) then
        error(key .. " requires a table or " .. direction .. " flow", 2)
      end
      values[key] = value
    end,
  })
end

local function new_elem(spec, parent)
  local e = { children = {}, stored_style = new_style(spec), valid = true, stored_tags = {}, name = spec.name, type = spec.type,
              parent = parent, spec = spec, selected_tab_index = 1 }
  setmetatable(e, Elem)
  for k, v in pairs(spec) do if k ~= "style" and rawget(e, k) == nil then e[k] = v end end
  e.add = function(sp) assert(sp.type, "no type")
    if sp.name then assert(not RESERVED[sp.name], "reserved GUI name: " .. sp.name) end
    if sp.type == "label" then LABELS = LABELS + 1 end local c = new_elem(sp, e); table.insert(e.children, sp.index or #e.children+1, c); return c end
  e.clear = function() Elem.clear(e) end
  e.scroll_to_element = function(target) assert(target.valid); e.last_scroll_target=target end
  e.scroll_to_top = function() e.last_scroll_target="top" end
  e.get_index_in_parent = function()
    if e.parent then for i,c in ipairs(e.parent.children) do if c==e then return i end end end
  end
  e.destroy = function() Elem.destroy(e) end
  if e.type == "tabbed-pane" then
    e.tabs = {}
    e.add_tab = function(tab, content) e.tabs[#e.tabs + 1] = { tab = tab, content = content } end
    e.remove_tab = function(tab)
      for i, pair in ipairs(e.tabs) do
        if pair.tab == tab then table.remove(e.tabs, i); return end
      end
    end
  end
  e.focus = function() e.focused = true end
  e.select_all = function() e.selected_all = true end
  e.bring_to_front = function() end
  e.force_auto_center = function() e.auto_center = true; e.location = nil end
  return e
end
Elem.__index = function(t, k)
  if k == "tags" then return copy_tags(t.stored_tags, true) end
  if k == "style" then return t.stored_style end
  local property = GUI_PROPERTIES[k]
  if property then
    if not property[t.type] then error(property.error, 2) end
    return property.default
  end
  for _, c in ipairs(rawget(t, "children")) do if c.name == k and c.valid then return c end end
  return nil
end
Elem.__newindex = function(t, k, v)
  if k == "tags" then t.stored_tags = copy_tags(v, true); return end
  if k == "style" then t.stored_style = new_style(t.spec, v); return end
  local property = GUI_PROPERTIES[k]
  if property and not property[t.type] then error(property.error, 2) end
  rawset(t, k, v)
end
function Elem.add(self, spec) assert(spec.type, "no type"); local c = new_elem(spec, self); table.insert(self.children, spec.index or #self.children+1, c); return c end
function Elem.clear(self) for _, c in ipairs(self.children) do invalidate_tree(c) end; self.children = {} end
function Elem.destroy(self) invalidate_tree(self)
  if self.parent then for i, c in ipairs(self.parent.children) do if c == self then table.remove(self.parent.children, i) break end end end end
function Elem.add_tab(self, t, c) end
local function root() return new_elem({ type = "root" }) end
dofile(TESTDIR .. "/gui_mock_lifecycle_test.lua")(root)

-- ---------- mock prototypes ----------
local function R(name, ings, prods, cat, sub, energy)
  local ii, pp = {}, {}
  for _, x in ipairs(ings) do ii[#ii+1] = { type = x[3] or "item", name = x[1], amount = x[2] } end
  for _, x in ipairs(prods) do local p = { type = x[3] or "item", name = x[1], amount = x[2] }
    for k, v in pairs(x.extra or {}) do p[k] = v end; pp[#pp+1] = p end
  return name, { name = name, enabled = ENABLED[name] or false, ingredients = ii, products = pp, category = cat or "crafting",
                 subgroup = { name = sub or "x" }, energy = energy or 1, hidden = false }
end
ENABLED = { ["iron-plate"] = true, ["copper-plate"] = true, ["iron-gear-wheel"] = true, ["iron-gear-wheel-2"] = true, ["copper-cable"] = true, ["electronic-circuit"] = true, ["automation-science-pack"] = true, ["iron-gear-wheel-recycling"] = true }
local recipes = {}
local function add(n, p) recipes[n] = p end
add(R("iron-plate", {{"iron-ore",1}}, {{"iron-plate",1}}, "smelting", nil, 3.2))
add(R("copper-plate", {{"copper-ore",1}}, {{"copper-plate",1}}, "smelting", nil, 3.2))
add(R("iron-gear-wheel", {{"iron-plate",2}}, {{"iron-gear-wheel",1}}))
add(R("copper-cable", {{"copper-plate",1}}, {{"copper-cable",2}}))
add(R("electronic-circuit", {{"iron-plate",1},{"copper-cable",3}}, {{"electronic-circuit",1}}))
add(R("kovarex", {{"uranium-235",40},{"uranium-238",5}}, {{"uranium-235",41, extra={ignored_by_productivity=40}},{"uranium-238",2}}, "centrifuging", nil, 60))
add(R("uranium-processing", {{"uranium-ore",10}}, {{"uranium-235",1,extra={probability=0.007}},{"uranium-238",1,extra={probability=0.993}}}, "centrifuging", nil, 12))
add(R("iron-gear-wheel-recycling", {{"iron-gear-wheel",1}}, {{"iron-plate",0.5}}, "recycling"))
add(R("water-barrel", {{"water",50,"fluid"},{"barrel",1}}, {{"water-barrel",1}}, "crafting", "fill-barrel"))
add(R("empty-water-barrel", {{"water-barrel",1}}, {{"water",50,"fluid"},{"barrel",1}}, "crafting", "empty-barrel"))
add(R("automation-science-pack", {{"copper-plate",1},{"iron-gear-wheel",1}}, {{"automation-science-pack",1}}, "crafting", nil, 5))
add(R("logistic-science-pack", {{"inserter",1},{"transport-belt",1}}, {{"logistic-science-pack",1}}, "crafting", nil, 6))
add(R("inserter", {{"electronic-circuit",1},{"iron-gear-wheel",1},{"iron-plate",1}}, {{"inserter",1}}))
add(R("transport-belt", {{"iron-gear-wheel",1},{"iron-plate",1}}, {{"transport-belt",2}}))
add(R("iron-gear-wheel-2", {{"iron-plate",2}}, {{"iron-gear-wheel",1}}))
add(R("advanced-oil-processing", {{"crude-oil",100,"fluid"},{"water",50,"fluid"}}, {{"heavy-oil",25,"fluid"},{"light-oil",45,"fluid"},{"petroleum-gas",55,"fluid"}}, "oil-processing", nil, 5))
add(R("plastic-bar", {{"petroleum-gas",20,"fluid"},{"coal",1}}, {{"plastic-bar",2}}, "chemistry", nil, 1))
local sub = { name = "x" }
prototypes = { recipe = recipes,
  item = setmetatable({}, { __index = function(_, k) return { name = k, subgroup = sub, group = { name = "g" } } end }),
  fluid = setmetatable({}, { __index = function(_, k) return { name = k, subgroup = { name = "fluid" } } end }),
  entity = setmetatable({}, { __index = function(_, k)
    return { name = k, get_crafting_speed = function(quality) return quality == "rare" and 1.25 or 0.75 end } end }),
  technology = {
    ["logistics"] = { research_unit_ingredients = { { name = "automation-science-pack" } }, prerequisites = {},
                      effects = { { type = "unlock-recipe", recipe = "logistic-science-pack" }, { type = "unlock-recipe", recipe = "inserter" }, { type = "unlock-recipe", recipe = "transport-belt" } } },
    ["oil-processing"] = { research_unit_ingredients = { { name = "automation-science-pack" }, { name = "logistic-science-pack" } }, prerequisites = {},
                      effects = { { type = "unlock-recipe", recipe = "advanced-oil-processing" }, { type = "unlock-recipe", recipe = "plastic-bar" } } },
    ["kovarex"] = { research_unit_ingredients = {}, prerequisites = { ["oil-processing"] = true },
                      effects = { { type = "unlock-recipe", recipe = "kovarex" }, { type = "unlock-recipe", recipe = "uranium-processing" } } },
  },
  get_entity_filtered = function() return { lab = { lab_inputs = { "automation-science-pack", "logistic-science-pack" } } } end }

-- ---------- mock world ----------
local tick = 0
local machines = {}
MOCK_CHESTS = {}
local function M(recipe, speed, prod, surface)
  local e = { valid = true, type = (recipe:find("plate") and "furnace" or "assembling-machine"),
              unit_number = #machines + 1, surface = surface, force = FORCE, products_finished = 0,
              crafting_speed = speed, productivity_bonus = prod, crafting_progress = 0, bonus_progress = 0,
              _r = recipe, name = "am" }
  e.get_recipe = function() return { name = e._r } end
  machines[#machines+1] = e; return e
end
local nauvis = { index = 1, name = "nauvis" }
nauvis.find_entities_filtered = function(filter)
  local t, allowed = {}, {}
  if type(filter.type)=="table" then for _,name in ipairs(filter.type) do allowed[name]=true end
  elseif filter.type then allowed[filter.type]=true end
  for _,list in ipairs({machines,MOCK_CHESTS}) do for _,e in ipairs(list) do
    if e.valid and e.surface==nauvis and (not filter.type or allowed[e.type]) then t[#t+1]=e end
  end end
  return t
end
M("iron-plate", 2, 0, nauvis); M("iron-plate", 2, 0, nauvis); M("copper-plate", 2, 0, nauvis)
M("copper-cable", 1, 0, nauvis); M("electronic-circuit", 1, 0.1, nauvis); M("iron-gear-wheel", 1, 0, nauvis)
M("kovarex", 1, 0, nauvis); M("uranium-processing", 1, 0, nauvis); M("iron-gear-wheel-recycling", 1, 0, nauvis)
M("iron-plate", 2, 0, nauvis); M("iron-plate", 2, 0, nauvis); M("iron-plate", 2, 0, nauvis)
M("automation-science-pack", 1, 0, nauvis); M("logistic-science-pack", 1, 0, nauvis); M("inserter", 1, 0, nauvis)
M("transport-belt", 1, 0, nauvis); M("iron-gear-wheel-2", 1, 0, nauvis); M("iron-gear-wheel-2", 1, 0, nauvis)
M("advanced-oil-processing", 1, 0, nauvis); M("plastic-bar", 1, 0.1, nauvis)
FSTATS = { input_counts = { ["crude-oil"] = 0 }, output_counts = {} }
local stats_in, stats_out = { ["iron-plate"] = 0, ["iron-ore"] = 0 }, { ["iron-ore"] = 0, ["iron-plate"] = 0 }
local fstats = { input_counts = stats_in, output_counts = stats_out }
local player = { index = 1, mod_settings = { ["ssk-min-ribbon-px"] = { value = 6 }, ["ssk-fluid-scale"] = { value = 0.001 }, ["ssk-debug-tabs"] = { value = true } }, surface = nauvis, display_resolution = { width = 3440, height = 1440 }, display_scale = 1,
                 gui = { screen = root(), top = root(), left = root() }, print = print }
FORCE = { logistic_networks = { nauvis = { { get_contents = function() return { { name = "iron-plate", count = math.max(0, 5000 - game.tick / 10), quality = "normal" }, { name = "electronic-circuit", count = 200 + game.tick / 50, quality = "normal" } } end } } }, get_item_production_statistics = function() return fstats end,
                get_fluid_production_statistics = function() return FSTATS end,
                recipes = setmetatable({}, { __index = function() return { productivity_bonus = 0 } end }) }
player.force=FORCE
for _,machine in ipairs(machines) do machine.force=FORCE end
game = { tick = 0, surfaces = setmetatable({ nauvis }, { __index = function(t, k) if k == "nauvis" then return rawget(t, 1) end end }), players = { player }, connected_players = { player },
         forces = { player = FORCE }, get_player = function() return player end,
         create_random_generator = function(seed) local s = seed
           return function(a, b) s = (s * 1103515245 + 12345) % 2147483648; local f = s / 2147483648
             if a then return a + math.floor(f * (b - a + 1)) end return f end end }
settings = { global = { ["ssk-stock-scan-minutes"] = { value = 5 }, ["ssk-entities-per-tick"] = { value = 3 }, ["ssk-window-seconds"] = { value = 60 }, ["ssk-auto-export-minutes"] = { value = 5 } } }
settings.startup = { ["ssk-chart-renderer"] = { value = "gui" } }
WRITES = {}
local function tojson(v)
  local t = type(v)
  if t == "table" then
    if #v > 0 or next(v) == nil then local a = {} for _, x in ipairs(v) do a[#a+1] = tojson(x) end return "[" .. table.concat(a, ",") .. "]" end
    local a = {} for k, x in pairs(v) do a[#a+1] = string.format("%q", tostring(k)) .. ":" .. tojson(x) end return "{" .. table.concat(a, ",") .. "}"
  elseif t == "string" then return string.format("%q", v) elseif t == "nil" then return "null" else return tostring(v) end
end
helpers = { is_valid_sprite_path = function() return true end, table_to_json = tojson,
            write_file = function(n, d, append, pi) WRITES[n] = (append and (WRITES[n] or "") or "") .. d end }
storage = {}
package.loaded["mod-gui"] = { button_style = "mod_gui_button", get_button_flow = function(p) return p.gui.top end }
local handlers, nth, event_filters = {}, {}, {}
defines = { inventory={chest=1}, events = setmetatable({}, { __index = function(_, k) return k end }) }
script = { active_mods = { ["production-flow"] = "0.0.6", base = "2.0.77", ["space-age"] = "2.0.77" }, on_init = function(f) handlers.init = f end, on_configuration_changed = function(f) handlers.cc = f end,
           on_event = function(id, f, filters) handlers[id], event_filters[id] = f, filters end, on_nth_tick = function(n, f) nth[n] = f end }
commands = { add_command = function(n, h, f) handlers["cmd_" .. n] = f end }

dofile(TESTDIR .. "/render_mock.lua")
dofile("control.lua")
local Diag = dofile(TESTDIR .. "/development/diag.lua")
local RenderTest = dofile(TESTDIR .. "/development/render_test.lua")
local real_require = require
require = function(name) error("Require can't be used outside of control.lua parsing (" .. name .. ")", 2) end
TREQ = function(name) return package.loaded[name] or real_require(name) end
MOCK_CHESTS[1]={valid=true,type="container",unit_number=800001,surface=nauvis,force=FORCE,
  get_inventory=function() return {valid=true,get_contents=function() return {
    {name="iron-plate",count=math.max(0,5000-game.tick/10),quality="normal"},
    {name="electronic-circuit",count=200+game.tick/50,quality="normal"}} end} end}
handlers.init()
assert(player.gui.top.ssk_toggle, "toolbar button missing")
assert(loadfile(TESTDIR .. "/electricity_cells_test.lua"))(handlers, event_filters)
if arg[1] == "cells-electricity" then return end
dofile(TESTDIR .. "/electricity_power_flow_test.lua")
if arg[1] == "power-flow" then return end
dofile(TESTDIR .. "/electricity_balance_ui_test.lua")
if arg[1] == "balance-electricity" then return end
dofile(TESTDIR .. "/electricity_charts_test.lua")
if arg[1] == "electricity-charts" then return end
if arg[1] == "cells-overview" then
  dofile(TESTDIR .. "/cells_overview_jobs_test.lua")(handlers)
  return
end
print("graph:", storage.graph.n_nodes, storage.graph.n_recipes, storage.graph.n_reversing, "tracked:", #storage.mlist)

-- simulate 5 minutes: machines craft at speed/energy per second
for t = 1, 60 * 300 do
  game.tick = t
  for _, m in ipairs(machines) do
    local rate = m.crafting_speed / recipes[m._r].energy / 60
    local crafting = m.crafting_progress + rate
    local bonus = m.bonus_progress + rate * m.productivity_bonus
    local whole, extra = math.floor(crafting), math.floor(bonus)
    m.crafting_progress, m.bonus_progress = crafting - whole, bonus - extra
    m.products_finished = m.products_finished + whole + extra
    if whole + extra > 0 and m.valid then
      local rp = recipes[m._r]
      for _, p in ipairs(rp.products) do local T = p.type == "fluid" and FSTATS or fstats
        local eligible = math.max(0, p.amount - (p.ignored_by_productivity or 0))
        T.input_counts[p.name] = (T.input_counts[p.name] or 0) + (whole * p.amount + extra * eligible) * (p.probability or 1) end
      for _, i in ipairs(rp.ingredients) do local T = i.type == "fluid" and FSTATS or fstats
        T.output_counts[i.name] = (T.output_counts[i.name] or 0) + whole * i.amount end
    end
  end
  -- stats: iron ore mined 1.5/s, iron-plate produced 1.25/s consumed 1.0/s
  stats_in["iron-ore"] = stats_in["iron-ore"] + 4/60
  stats_in["copper-ore"] = (stats_in["copper-ore"] or 0) + 0.7/60
  FSTATS.input_counts["crude-oil"] = FSTATS.input_counts["crude-oil"] + 20/60
  stats_out["automation-science-pack"] = (stats_out["automation-science-pack"] or 0) + 0.15/60
  handlers.on_tick({ tick = t })
  if t % 60 == 0 then nth[60]({ tick = t }) end
  if t % 6 == 0 then nth[6]({ tick = t }) end
  if t % 600 == 0 then nth[600]({ tick = t }) end
  if t == 100 then machines[6].valid = false end   -- removed gear machine
end
print("tracked after removal:", #storage.mlist, "cycle ticks:", storage.cycle.last)

local Model = TREQ("scripts.model")
local m = Model.build(1)
do
  local chart = Model.build(1, nil, true)
  assert(not chart.vertices and not chart.sccs and #chart.edges == #m.edges)
  for i, e in ipairs(m.edges) do
    local other = chart.edges[i]
    assert(e.from == other.from and e.to == other.to and e.rate == other.rate and e.reversing == other.reversing)
  end
  for k, totals in pairs(m.residuals) do
    for field, value in pairs(totals) do assert(chart.residuals[k][field] == value) end
  end
  for k in pairs(chart.residuals) do assert(m.residuals[k]) end
end
print("window s:", m.seconds)
for r, x in pairs(m.rates.recipes) do print(string.format("  %-28s %.4f cps  normal %.4f cps", r, x.cps, x.normal_cps)) end
for _, v in ipairs(m.verts) do print(string.format("  T%d %-32s comp %d", m.vertices[v].tier, v, m.vertices[v].comp)) end
for i, s in ipairs(m.sccs) do print("  SCC", i, table.concat(s, ", ")) end
local r = m.residuals["item/iron-plate"]
print(string.format("iron-plate: prod %.3f measIn %.3f otherSrc %.3f | cons %.3f measOut %.3f otherSink %.3f",
  r.prod, r.meas_in, r.other_src, r.cons, r.meas_out, r.other_sink))

-- Exercise the release UI, including saved preferences from old development builds.
local UI = TREQ("scripts.ui")
handlers.on_gui_click({ element = player.gui.top.ssk_toggle, player_index = 1 })
local win = player.gui.screen.ssk_main; assert(win, "window not open")
assert(storage.ui[1].tab_id == "balance", "balance should be the default tab")
assert(storage.ui[1].period == 600, "10 minutes should be the default period")
for _, id in ipairs({ "balance", "focus", "sankey" }) do
  storage.ui[1].tab_id = id; local before = LABELS; UI.refresh(player)
  if id == "balance" then
    assert(win.ssk_inner.ssk_tabs.content_balance.ssk_balance_split.ssk_balance_table.ssk_bal_root, "balance content missing")
  else
    assert(LABELS > before, "tab " .. id .. " rendered nothing")
  end
end
assert(#win.ssk_inner.ssk_tabs.children == 10, "Release must have five tabs even with old debug preference")
for _, name in ipairs({"sankey-test", "sankey-probe", "sankey-export"}) do
  assert(not handlers["cmd_"..name], "Release registered development command: "..name)
end
assert(not nth[3600] and not next(WRITES), "Release scheduled diagnostic exports or wrote diagnostic files")
storage.ui[1].tab_id="graph"; UI.open(player)
assert(storage.ui[1].tab_id=="balance", "Old development tab must fall back to Balance")
-- observation periods
local Sampler = TREQ("scripts.sampler")
local live = Sampler.rates(1, 0)
for _, per in ipairs({ 600, 3600, 36000 }) do
  local r, secs = Sampler.rates(1, per)
  local a, b = live.recipes["iron-plate"].cps, r.recipes["iron-plate"] and r.recipes["iron-plate"].cps or 0
  print(string.format("period %5d: %.0f s of history, iron-plate %.4f cps (live %.4f)", per, secs, b, a))
  assert(secs > 250 and secs <= 300, "period history length")
  assert(math.abs(a - b) / a < 0.05, "period rate differs from live")
end
storage.ui[1].period = 3600; storage.ui[1].tab_id = "balance"; UI.refresh(player)
handlers.on_gui_selection_state_changed({ element = { valid = true, tags = { ssk_ui = "period" }, selected_index = 3 }, player_index = 1 })
assert(storage.ui[1].period == 3600)
-- eras: fixed point
local g = storage.graph
print("eras:", g.nodes["item/inserter"].era, g.nodes["item/logistic-science-pack"].era, g.nodes["item/plastic-bar"].era, g.nodes["item/uranium-238"].era)
print("depth:", g.nodes["item/iron-plate"].depth, g.nodes["item/electronic-circuit"].depth, g.nodes["item/inserter"].depth, g.nodes["item/logistic-science-pack"].depth)
assert(g.nodes["item/inserter"].era == 1 and g.nodes["item/plastic-bar"].era == 2 and g.nodes["item/uranium-238"].era == 2)
-- Standalone development helpers remain usable outside the release runtime.
RenderTest.open(player,"margin")
assert(player.gui.screen.ssk_test_frame, "Local render fixture did not open")
RenderTest.on_click({element={valid=true,tags={ssk_rt="mode"}},player_index=1})
RenderTest.on_click({element={valid=true,tags={ssk_rt="randomize"}},player_index=1})
RenderTest.on_closed({element=player.gui.screen.ssk_test_frame,player_index=1})
handlers.cc()
Diag.export(player,"manual")
if not NO_TEST_OUTPUT then
  local f = assert(io.open(TESTDIR .. "/out/latest.json", "w"))
  f:write(WRITES["production-flow/latest.json"])
  f:close()
end
dofile(TESTDIR .. "/sk_test.lua")
dofile(TESTDIR .. "/bal_test.lua")
dofile(TESTDIR .. "/groups_test.lua")
dofile(TESTDIR .. "/fx_test.lua")
dofile(TESTDIR .. "/drawing_test.lua")
dofile(TESTDIR .. "/gui_plot_test.lua")
dofile(TESTDIR .. "/gui_hit_test.lua")
dofile(TESTDIR .. "/tooltip_position_test.lua")
dofile(TESTDIR .. "/transport_graph_ui_test.lua")
dofile(TESTDIR .. "/transport_history_ui_test.lua")
dofile(TESTDIR .. "/transport_history_entities_test.lua")
dofile(TESTDIR .. "/hover_labels_test.lua")
dofile(TESTDIR .. "/split_test.lua")
dofile(TESTDIR .. "/history_test.lua")
dofile(TESTDIR .. "/readability_test.lua")
dofile(TESTDIR .. "/balance_readability_test.lua")
dofile(TESTDIR .. "/neighborhood_test.lua")
dofile(TESTDIR .. "/full_readability_test.lua")
dofile(TESTDIR .. "/sankey_selection_test.lua")
dofile(TESTDIR .. "/recipe_api_test.lua")
dofile(TESTDIR .. "/productivity_test.lua")
dofile(TESTDIR .. "/selection_refresh_test.lua")
dofile(TESTDIR .. "/balance_capacity_ui_test.lua")
dofile(TESTDIR .. "/chart_budget_test.lua")
dofile(TESTDIR .. "/history_ui_test.lua")
dofile(TESTDIR .. "/plain_names_test.lua")
dofile(TESTDIR .. "/usability_test.lua")
assert(loadfile(TESTDIR .. "/chest_stock_test.lua"))(handlers, event_filters)
dofile(TESTDIR .. "/material_picker_test.lua")
dofile(TESTDIR .. "/watch_test.lua")
dofile(TESTDIR .. "/tab_visibility_test.lua")(handlers)
dofile(TESTDIR .. "/cells_membership_test.lua")
dofile(TESTDIR .. "/cells_measured_test.lua")(handlers, nth)
dofile(TESTDIR .. "/cells_clone_test.lua")
dofile(TESTDIR .. "/cells_ports_test.lua")
dofile(TESTDIR .. "/cells_split_test.lua")
dofile(TESTDIR .. "/cells_ratio_test.lua")
dofile(TESTDIR .. "/cell_favourites_test.lua")
dofile(TESTDIR .. "/transfers_ui_test.lua")
dofile(TESTDIR .. "/se_logistics_ui_test.lua")
dofile(TESTDIR .. "/gui_state_lifecycle_test.lua")(handlers)
dofile(TESTDIR .. "/chart_sidebar_test.lua")
dofile(TESTDIR .. "/force_scope_test.lua")(handlers)
dofile(TESTDIR .. "/button_placement_test.lua")(handlers, root)
dofile(TESTDIR .. "/localization_test.lua")
dofile(TESTDIR .. "/audit_perf_test.lua")
dofile(TESTDIR .. "/resource_patches_test.lua")(handlers, root())
dofile(TESTDIR .. "/mining_graph_test.lua")

-- Return overlays share the Full Sankey zoom transform.
dofile(TESTDIR .. "/return_zoom_test.lua")
dofile(TESTDIR .. "/chart_multitick_test.lua")(handlers, root)
dofile(TESTDIR .. "/sankey_cache_test.lua")(handlers, nth, root)
dofile(TESTDIR .. "/cells_overview_jobs_test.lua")(handlers)
dofile(TESTDIR .. "/export_test.lua")(handlers)
print("ALL OK")
