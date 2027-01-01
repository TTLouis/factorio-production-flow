-- PNG, SankeyMATIC, CSV and JSON exports: writer rules, file names, image size, the drawing job's
-- lifecycle, multiplayer targeting and the title-bar flyout.
return function(handlers)
  local UI, SK, Csv = TREQ("scripts.ui"), TREQ("scripts.sankey_ui"), TREQ("scripts.export_csv")
  local Json, Matic = TREQ("scripts.export_json"), TREQ("scripts.export_sankeymatic")
  local Export, Scene, Canvas = TREQ("scripts.export"), TREQ("scripts.export_scene"), TREQ("scripts.canvas")
  local Sampler = TREQ("scripts.sampler")
  local player, PX = game.players[1], 1 / 32

  -- Writer -------------------------------------------------------------------
  for _, case in ipairs({ { nil, "" }, { true, "1" }, { false, "0" }, { 0 / 0, "" }, { math.huge, "" }, { 3, "3" }, { 0.5, "0.5" },
      { -2.25, "-2.25" }, { 1 / 3, "0.333333" }, { 1e9, "1000000000" }, { "plain", "plain" }, { "a,b", '"a,b"' },
      { 'say "hi"', '"say ""hi"""' }, { "two\nlines", '"two\nlines"' }, { "=1+1", "'=1+1" }, { "@x", "'@x" }, { "-x", "'-x" } }) do
    local got = Csv.field(case[1])
    assert(got == case[2], "CSV field: expected " .. case[2] .. ", got " .. got)
  end
  -- A strict RFC 4180 reader, so the tests see what a spreadsheet would.
  local function parse(text)
    assert(text:sub(1, 3) == "\239\187\191", "CSV needs a UTF-8 mark for spreadsheets")
    local rows, row, at = {}, {}, 4
    while at <= #text do
      local value
      if text:sub(at, at) == '"' then
        local parts, from = {}, at + 1
        while true do
          local quote = assert(text:find('"', from, true), "Unclosed quoted field")
          parts[#parts + 1] = text:sub(from, quote - 1)
          if text:sub(quote + 1, quote + 1) ~= '"' then at = quote + 1; break end
          parts[#parts + 1], from = '"', quote + 2
        end
        value = table.concat(parts)
      else
        local stop = text:find('[,\r]', at)
        value = text:sub(at, stop - 1)
        assert(not value:find('["\n]'), "Unescaped field " .. value)
        at = stop
      end
      row[#row + 1] = value
      if text:sub(at, at) == "," then at = at + 1
      else
        assert(text:sub(at, at + 1) == "\r\n", "Records end with CRLF")
        rows[#rows + 1], row, at = row, {}, at + 2
      end
    end
    local header, records = table.remove(rows, 1), {}
    for i, fields in ipairs(rows) do
      assert(#fields == #header, "Every record needs every column")
      records[i] = {}
      for j, name in ipairs(header) do records[i][name] = fields[j] end
    end
    return records, header
  end
  local tricky = { columns = { "name", "count" }, rows = { { name = { id = "a", name = { "x" } }, count = 1 },
    { name = { id = "a", name = { "x" } } }, { name = { id = "b", name = { "y" } }, count = 2 }, { name = { id = "c", name = "Stop, \"A\"\r\n" } },
    { name = { id = "d", name = { "z" }, fallback = "Plain" } } } }
  local strings = Csv.strings(tricky)
  assert(#strings == 3, "Repeated names are translated once")
  local back = parse(Csv.encode(tricky, { "[item=iron-plate] Железо" }))
  assert(back[1].name:find("Железо", 1, true) and not back[1].name:find("[", 1, true) and back[2].count == "", "Names lose markup, gaps stay empty")
  assert(back[3].name == "b" and back[4].name:find('Stop, "A"', 1, true), "A missing translation falls back to its id")
  assert(back[5].name == "Plain", "A missing translation prefers a plain name")

  -- Return flows -------------------------------------------------------------
  -- A reversing recipe's rate counts its product; any other loop counts its source.
  do
    local group = { name = "g", color = 1 }
    local function n(kind, name, ci) return { key = kind .. "/" .. name, kind = kind, ci = ci, prod = 1, cons = 1, color = ci, ginfo = group, group = "g" } end
    local plate, water, steam = n("item", "iron-plate", 1), n("fluid", "water", 2), n("fluid", "steam", 3)
    local L = { cols = { { plate }, { water }, { steam } }, links = {
        { a = plate, b = water, rate = 2, details = { { recipe = "recipe/b" }, { recipe = "recipe/a" }, { recipe = "recipe/b" } } } },
      returns = { { sources = { plate }, targets = { { node = water, rate = 5 } }, recipe = "recipe/reverse" },
        { sources = { plate }, targets = { { node = water, rate = 3 } }, details = { { recipe = "recipe/loop" } } },
        { sources = { plate }, targets = { { node = plate, rate = 1 } }, catalyst = true } } }
    local got = Csv.graph(L, { sidx = 1, period = 600, basis = "measured" }).rows
    assert(got[4].record == "link" and got[4].recipes == "a;b" and got[4].source == 0 and got[4].target == 1)
    assert(got[5].record == "return" and got[5].unit == "fluid_per_second" and got[5].recipes == "reverse")
    assert(got[6].unit == "items_per_second" and got[6].recipes == "loop" and got[7].recipes == "" and got[7].target == 0)
  end

  -- JSON ---------------------------------------------------------------------
  -- The engine's encoder, for the lists of one string that the writer passes.
  local table_to_json = helpers.table_to_json
  helpers.table_to_json = function(list)
    assert(#list == 1 and type(list[1]) == "string" and next(list, 1) == nil)
    return '["' .. list[1]:gsub('["\\]', "\\%0"):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t") .. '"]'
  end
  -- A strict reader. NULL marks null, so a missing field is not mistaken for one.
  local NULL = {}
  local function json(text)
    local at = 1
    local value
    local function space() at = text:find("[^ \n]", at) or #text + 1 end
    local function expect(char) space(); assert(text:sub(at, at) == char, "Expected " .. char .. " at " .. at); at = at + 1 end
    local function next_is(char) space(); return text:sub(at, at) == char end
    local function text_value()
      expect('"')
      local parts = {}
      while true do
        local stop = assert(text:find('["\\%c]', at), "Unclosed string")
        parts[#parts + 1] = text:sub(at, stop - 1)
        local char = text:sub(stop, stop)
        if char == '"' then at = stop + 1; return table.concat(parts) end
        assert(char == "\\", "Raw control character in a string")
        parts[#parts + 1] = assert(({ ['"'] = '"', ["\\"] = "\\", ["/"] = "/", n = "\n", r = "\r", t = "\t" })[text:sub(stop + 1, stop + 1)])
        at = stop + 2
      end
    end
    function value()
      if next_is('"') then return text_value() end
      if next_is("{") or next_is("[") then
        local object, result = next_is("{"), {}
        local close = object and "}" or "]"
        at = at + 1
        if next_is(close) then at = at + 1; return result end
        while true do
          local key = object and text_value() or #result + 1
          if object then expect(":") end
          assert(result[key] == nil, "Repeated key " .. tostring(key))
          result[key] = value()
          if next_is(close) then at = at + 1; return result end
          expect(",")
        end
      end
      for word, parsed in pairs({ ["true"] = true, ["false"] = false, null = NULL }) do
        if text:sub(at, at + #word - 1) == word then at = at + #word; return parsed end
      end
      local number = assert(text:match("^%-?%d+%.?%d*", at), "Unexpected token at " .. at)
      assert(not number:find("^%-?0%d") and not number:find("%.$"), "Malformed number " .. number)
      at = at + #number
      return tonumber(number)
    end
    local result = value()
    space()
    assert(at > #text, "Text after the JSON value")
    return result
  end
  local sample = { columns = { "name", "count", "seen", "gap" }, view = "balance", tick = 5, period_seconds = 600, rows = {
    { name = { id = "a", name = 'Say "hi"\\\n' }, count = 1 / 3, seen = false }, { name = { id = "b", name = { "x" } }, count = -0.0000001, seen = true },
    { name = { id = "c", name = { "y" } }, count = 0 / 0 } } }
  Csv.strings(sample)
  local decoded = json(Json.encode(sample, {}))
  assert(decoded.format == "production-flow-table" and decoded.version == 1 and decoded.meta.view == "balance" and decoded.meta.tick == 5
    and decoded.meta.basis == "measured" and decoded.meta.surface_id == NULL and #decoded.columns == 4)
  assert(decoded.rows[1].name == 'Say "hi"\\' and decoded.rows[1].count == 0.333333 and decoded.rows[1].seen == false and decoded.rows[1].gap == NULL)
  assert(decoded.rows[2].name == "b" and decoded.rows[2].count == 0 and decoded.rows[2].seen == true and decoded.rows[3].count == NULL)
  local empty = json(Json.encode({ graph = true, columns = {}, rows = { { record = "node", index = 0, id = "a", name = "A" } } }, {}))
  assert(#empty.nodes == 1 and type(empty.links) == "table" and #empty.links == 0, "No links is an empty list")

  -- SankeyMATIC --------------------------------------------------------------
  for from, to in pairs({ ["A [x]: #1"] = "A (x)- 1", ["  Two\r\n lines\t"] = "Two lines", ["// note"] = "note", ["'quoted"] = "quoted",
      [":node"] = "node", ["-hidden-"] = "hidden-", ["a\\nb"] = "a/nb", [".label"] = "label", ["###"] = "", ["Железо № 1"] = "Железо № 1" }) do
    assert(Matic.clean(from) == to, "Cleaned " .. from .. " to " .. Matic.clean(from))
  end
  -- The builder's own line patterns, as Lua patterns.
  local function matic(text)
    local doc = { flows = {}, colors = {}, returns = {}, comments = {}, order = {} }
    for line in text:gmatch("([^\n]*)\n") do
      if line:find("^//") then
        local source, rate, target = line:match("^// [^:]+: (.+) %[([%d.]+)%] (.+)$")
        if source then doc.returns[#doc.returns + 1] = { source = source, rate = tonumber(rate), target = target }
        else doc.comments[#doc.comments + 1] = line end
      elseif line:find("^:") then
        local name, color = line:match("^:(.+) (#%x%x%x%x%x%x)$")
        assert(name and not doc.colors[name], "Bad or repeated node line " .. line)
        doc.colors[name] = color
      elseif line:find("^flow inheritfrom ") then doc.inherit = line:match("(%a+)$")
      elseif line ~= "" then
        local source, rate, target = line:match("^([^%[%]:#]+) %[(%d+%.?%d*)%] ([^%[%]:]+)$")
        assert(source and tonumber(rate) > 0, "Bad flow line " .. line)
        local color = target:match(" (#%x%x%x%x%x%x)$")
        if color then target = target:sub(1, -9) end
        assert(not target:find("#", 1, true), "Bad flow line " .. line)
        doc.flows[#doc.flows + 1] = { source = source, rate = tonumber(rate), target = target, color = color }
      end
    end
    -- Every flow must join coloured nodes without closing a loop.
    local out, state = {}, {}
    for _, flow in ipairs(doc.flows) do
      assert(doc.colors[flow.source] and doc.colors[flow.target], "Flow joins an unlisted node: " .. flow.source .. " -> " .. flow.target)
      out[flow.source] = out[flow.source] or {}
      table.insert(out[flow.source], flow.target)
    end
    local function visit(name)
      assert(state[name] ~= "open", "The flows contain a loop at " .. name)
      if state[name] then return end
      state[name] = "open"
      for _, target in ipairs(out[name] or {}) do visit(target) end
      state[name] = "done"
    end
    for name in pairs(out) do visit(name) end
    return doc
  end
  local function node(index, id, name, color) return { record = "node", index = index, id = id, name = { id = id, name = name }, color = color or "#aabbcc" } end
  local function link(source, target, rate, color, record) return { record = record or "link", source = source, target = target, rate = rate, color = color } end
  local graph = { graph = true, columns = { "id", "name" }, rows = { node(0, "item/lime", "Lime"), node(1, "fluid/lime", "Lime [x]"), node(2, "fluid/lime-2", "Lime (x)", "#112233"),
    node(3, "item/plate", "Plate"), node(4, "item/plate", "Plate"), node(5, "item/unused", "Unused"), node(6, "item/blank", "[item=x]"),
    link(0, 1, 1.5, "#aabbcc"), link(1, 2, 0.25, "#445566"), link(2, 3, 1 / 3, "#aabbcc"), link(3, 6, 1e6, "#aabbcc"), link(3, 4, 2),
    link(0, 5, 0), link(0, 5, -1), link(0, 5, 0 / 0), link(0, 5, 1e-9), link(3, 0, 4, nil, "return"), link(3, 0, 0, nil, "return") } }
  Csv.strings(graph)
  assert(Matic.drawable(graph) and not Matic.drawable({ rows = { link(0, 1, 0), link(1, 0, 3, nil, "return") } }), "Only forward flows draw a chart")
  local written = Matic.encode(graph, {}, { "Title\nA", "Place", "Paste", "Units", "Loops", "Return" })
  local doc = matic(written)
  assert(#doc.flows == 5 and #doc.returns == 1 and #doc.comments == 5 and doc.comments[1] == "// Title A", "Flows of nothing are left out")
  assert(doc.flows[1].source == "Lime" and doc.flows[1].target == "Lime (x) (fluid/lime)" and doc.flows[2].target == "Lime (x) (fluid/lime-2)", "Different nodes keep different names")
  assert(doc.flows[2].color == "#445566" and not doc.flows[1].color and doc.colors["Lime (x) (fluid/lime-2)"] == "#112233", "A flow states its colour when it differs")
  assert(doc.flows[4].target == "item/blank" and doc.flows[5].source == "Plate" and doc.flows[5].target == "Plate 2" and not doc.colors.Unused)
  assert(written:find("\n// Return: Plate [4] Lime\n", 1, true) and doc.returns[1].rate == 4, "A return flow is a comment")
  local untranslated = Matic.encode(graph, {}, { false, false, false, false, false, false })
  assert(untranslated:find("\n// Plate [4] Lime\n", 1, true) and not untranslated:find("// return", 1, true),
    "A missing return translation leaves the flow as an unlabelled comment")
  graph.rows[#graph.rows], graph.rows[#graph.rows - 1] = nil, nil
  assert(#matic(Matic.encode(graph, {}, { "Title", false, "Paste", "Units", "Loops", "Return" })).comments == 3, "Loops are only explained when there are some")

  -- Markup goes, bracketed words stay.
  assert(Csv.plain("[color=red]Hot[/color] [font=x]pipe[.font] [Mod]") == "Hot pipe [Mod]")

  -- File names ---------------------------------------------------------------
  for _, name in ipairs({ "../../etc/passwd", "..\\..\\x", "C:\\a:b*c?", "a/b", "[item=x]", "\0", "Космос" }) do
    assert(not Export.sanitize(name):find("[^%w%-_]"), "Unsafe file name from " .. name)
  end
  assert(Export.sanitize("  My  Platform #2 ") == "My-Platform-2" and #Export.sanitize(string.rep("a", 400)) <= 48)

  -- Image size ---------------------------------------------------------------
  for _, size in ipairs({ { 800, 600 }, { 2048, 2048 }, { 2100, 900 }, { 30000, 900 }, { 900, 40000 }, { 60000, 60000 }, { 16384, 16384 }, { 1, 1 } }) do
    local resolution, zoom, smooth = Export.resolution(size[1], size[2])
    local w, h = resolution[1], resolution[2]
    local limit = smooth and 4096 or 16384
    assert(w >= 1 and h >= 1 and w <= limit and h <= limit and w * h <= 2 ^ 26, "Image exceeds the engine limit")
    assert(zoom > 0 and zoom <= 2 and math.abs(w - size[1] * zoom) <= 1 and math.abs(h - size[2] * zoom) <= 1, "Zoom must fit the whole chart")
  end
  local fitted, size, width = Scene.fit("Железнодорожный стрелочный перевод", 12, 60)
  assert(fitted:sub(-3) == "…" and size == 9 and width <= 60 and Scene.text_width(fitted, size) <= 60.01, "Long names shrink, then shorten")
  assert(Scene.fit("Iron", 12, 200) == "Iron")
  local name = "[Mod] Very Long Recipe Name with [unknown=value]"
  assert(Scene.text_width(name, 12) == Scene.text_width(name, 12, true), "Literal brackets contribute to width")
  fitted, size, width = Scene.fit(name, 12, 66)
  assert(fitted:sub(1, 5) == "[Mod]" and fitted:sub(-3) == "…" and size == 9 and width <= 66
    and Scene.text_width(fitted, size) <= 66, "A bracketed name clips like plain text")
  local multiline = "Line 1\r\nLine 2\rLine 3\nLine 4"
  assert(Scene.text_width(multiline, 12) == Scene.text_width("Line 1 Line 2 Line 3 Line 4", 12))
  assert(Scene.fit(multiline, 12, 400) == "Line 1 Line 2 Line 3 Line 4")
  fitted, size, width = Scene.fit(multiline, 12, 60)
  assert(not fitted:find("[\r\n]") and fitted:sub(-3) == "…" and width <= 60 and Scene.text_width(fitted, size) <= 60)
  local rich = "[color=red][item=iron-plate][font=default]Long Recipe Name[/font][/color]"
  assert(Scene.text_width(rich, 12) == Scene.text_width("[item=iron-plate]Long Recipe Name", 12))
  assert(Scene.text_width("[img=item/iron-plate]", 12) == Scene.text_width("[item=iron-plate]", 12))
  fitted, size, width = Scene.fit(rich, 12, 30)
  assert(fitted == rich and size < 9 and width <= 30 and Scene.text_width(fitted, size) <= 30.01, "Rich text shrinks with its tags intact")

  -- World --------------------------------------------------------------------
  local saved = { tick = game.tick, ui = storage.ui[1], print = player.print, request = player.request_translations,
    connected = player.connected, writes = WRITES, write = helpers.write_file, shot = game.take_screenshot, sprite = rendering.draw_sprite,
    rect = rendering.draw_rectangle, polygon = rendering.draw_polygon, text = rendering.draw_text, get_player = game.get_player,
    renderer = settings.startup["ssk-chart-renderer"].value, rates = Sampler.rates, sources = Sampler.history_sources,
    save_names = storage.export_save_names, watermarks = storage.export_watermarks, themes = storage.export_png_themes }
  storage.export_watermarks, storage.export_png_themes = nil, nil
  local surface_valid = player.surface.valid
  player.surface.valid = true
  WRITES = {}
  settings.startup["ssk-chart-renderer"].value = "gui"
  local drawn, shots, files, printed, requests, next_id, translate = {}, {}, {}, {}, {}, 1000, true
  local render_by_id, get_render, render_id = {}, rendering.get_object_by_id, 0
  rendering.get_object_by_id = function(id) return render_by_id[id] end
  local function track(object)
    render_id = render_id + 1
    object.id = render_id
    render_by_id[render_id] = object
    return object
  end
  local long_translation
  for kind, original in pairs({ rectangle = saved.rect, polygon = saved.polygon, text = saved.text }) do
    rendering["draw_" .. kind] = function(args)
      local object = track(original(args))
      drawn[#drawn + 1] = { kind = kind, args = args, object = object }
      return object
    end
  end
  rendering.draw_sprite = function(args)
    local object = { valid = true, k = "sprite", a = args }
    object.destroy = function() object.valid = false end
    drawn[#drawn + 1] = { kind = "sprite", args = args, object = object }
    return track(object)
  end
  game.take_screenshot = function(args)
    local index = args.by_player.index
    local job = storage.exports[index].png
    for _, id in ipairs(job.objects) do assert(render_by_id[id].valid, "The drawing must exist when the image is taken") end
    assert(not (storage.export_retired and storage.export_retired[index]), "A screenshot must exclude that player's retired drawings")
    shots[#shots + 1] = args
  end
  helpers.write_file = function(path, data, append, index) files[#files + 1] = { path = path, data = data, append = append, index = index } end
  player.print = function(caption) printed[#printed + 1] = LOC(caption) end
  player.connected = true
  local function queue_translations(player_index, list)
    local ids = {}
    for i, text in ipairs(list) do ids[i] = next_id; requests[#requests + 1] = { player_index = player_index, id = next_id, text = text }; next_id = next_id + 1 end
    return ids
  end
  player.request_translations = function(list) return queue_translations(1, list) end
  local function deliver()
    local pending = requests
    requests = {}
    if not translate then return end
    for i, request in ipairs(pending) do
      if translate == "partial" and i > 1 then break end
      local result = long_translation or LOC(request.text)
      long_translation = nil
      handlers.on_string_translated { player_index = request.player_index or 1, id = request.id, translated = true, result = result, localised_string = request.text }
    end
  end
  local function tick()
    game.tick = game.tick + 1
    Export.on_tick()
    deliver()
  end
  local function settle(limit)
    for _ = 1, limit or 400 do
      if not storage.exports and not storage.export_retired then return end
      tick()
    end
    error("Export did not finish")
  end
  local function clear() drawn, shots, files, printed, requests = {}, {}, {}, {}, {} end
  local function live()
    local count = 0
    for _, entry in ipairs(drawn) do if entry.object.valid then count = count + 1 end end
    return count
  end

  local function find(element, predicate)
    if predicate(element) then return element end
    for _, child in ipairs(element.children) do local hit = find(child, predicate); if hit then return hit end end
  end
  local function window() return player.gui.screen.ssk_main end
  local function bar_button() return window().ssk_window_bar.ssk_export_button end
  local function click(element)
    -- The engine reports a fixed style.width as the minimal width.
    local style = window().style
    style.minimal_width, style.minimal_height = style.width, style.height
    UI.on_click { player_index = 1, element = assert(element, "Missing button") }
  end
  local function option(source, format, copy)
    return find(window().ssk_export, function(e)
      return e.tags.source == source and e.tags.format == format and e.tags.ssk_ui == (copy and "export_copy" or "export_file")
    end)
  end
  local function open(tab, extra)
    local us = { tab_id = tab, view = "detail", layout = "clean", preset = "all", period = 600, bal_filter = "all", live = false,
      readability_defaults = true, plain_names_default = true, period_default_10m = true }
    for key, value in pairs(extra or {}) do us[key] = value end
    storage.ui[1] = us
    if tab == "focus" then SK.focus_state(us).focus = us.pick end
    if tab == "balance" then SK.balance_state(us).focus = us.pick end
    us.pick = nil
    UI.open(player, { width = 1600, height = 860 })
    return us
  end

  -- Earlier suites leave the shared factory idle, so measure a fixed one.
  Sampler.rates = function(_, period)
    local rates = { recipes = {}, nodes = {} }
    for name, crafts in pairs({ ["iron-plate"] = 6, ["copper-plate"] = 2, ["copper-cable"] = 1.5, ["electronic-circuit"] = 1, ["iron-gear-wheel"] = 2 }) do
      rates.recipes[name] = { cps = crafts, normal_cps = crafts }
      for side, field in pairs({ ingredients = "cons", products = "prod" }) do
        for _, material in ipairs(prototypes.recipe[name][side]) do
          local key = material.type .. "/" .. material.name
          rates.nodes[key] = rates.nodes[key] or { prod = 0, cons = 0 }
          rates.nodes[key][field] = rates.nodes[key][field] + (material.amount or 1) * crafts
        end
      end
    end
    return rates, period
  end
  Sampler.history_sources = function(_, first, last)
    local sources, step = {}, (last - first) / 4
    for i = 0, 3 do
      sources[#sources + 1] = { first = first + i * step, last = first + (i + 1) * step, duration = step, known = true,
        bin = { stat = { [1] = { ["item/iron-plate"] = { i = 6 * step / 60, o = 5 * step / 60 } } }, rec = {} } }
    end
    return sources
  end

  -- Flyout -------------------------------------------------------------------
  open("sankey")
  local bar = window().ssk_window_bar
  local order = {}
  for i, child in ipairs(bar.children) do if child.tags.ssk_ui then order[child.tags.ssk_ui] = i end end
  assert(bar_button().sprite == "utility/export" and bar_button().spec.style == "frame_action_button" and order.export == order.help + 1,
    "The Export button sits beside Help")
  assert(LOC(bar_button().tooltip) ~= "")
  local function toggled_open() return window().ssk_export ~= nil and bar_button().toggled == true end
  click(bar_button()); assert(toggled_open(), "The button opens the flyout")
  UI.refresh(player); assert(toggled_open(), "A refresh keeps the flyout")
  assert(option("chart", "png").enabled and option("graph", "csv").enabled and option("chart", "png").spec.style == "green_button")
  assert(LOC(window().ssk_export.inner.status.caption):find("script-output/production-flow/", 1, true), "The flyout names the folder")
  click(bar_button()); assert(not window().ssk_export and not bar_button().toggled, "The button closes the flyout")
  click(bar_button())
  click(find(window().ssk_export, function(e) return e.sprite == "utility/close" end))
  assert(not window().ssk_export, "The flyout's own close button works")
  click(bar_button())
  UI.on_closed { player_index = 1, element = window() }
  assert(window() and not window().ssk_export and player.opened == window(), "Esc closes the flyout before the window")
  click(bar_button())
  local tabs = window().ssk_inner.ssk_tabs
  for i, tab in ipairs(tabs.children) do if tab.name == "tab_focus" or tab.tags.tab == "focus" then tabs.selected_tab_index = i end end
  UI.on_tab_changed { player_index = 1, element = tabs }
  assert(window() and not window().ssk_export and not bar_button().toggled, "Changing tab closes the flyout")
  click(bar_button()); UI.close(player); UI.open(player)
  assert(not window().ssk_export, "Reopening the window starts without the flyout")
  assert(#files == 0 and #shots == 0 and #drawn == 0 and not storage.exports, "Opening and refreshing must never write or draw an export")

  do
    local resolution, scale = player.display_resolution, player.display_scale
    local compact = player.mod_settings["ssk-allow-small-window"]
    player.mod_settings["ssk-allow-small-window"] = { value = true }
    for _, case in ipairs({ { 800, 600, 493 }, { 654, 600, 396 } }) do
      player.display_resolution, player.display_scale = { width = case[1], height = case[2] }, 1.5
      UI.close(player, true)
      UI.open(player)
      assert(window().style.width == case[3])
      click(bar_button())
      local panel = window().ssk_export
      local entries = panel.inner.names
      local content_w = panel.inner.status.style.width
      assert(panel.style.width + panel.style.left_margin <= case[3] and panel.style.left_margin >= 0
        and panel.style.top_margin >= 0 and panel.style.bottom_margin >= 0 and panel.inner.style.padding >= 0
        and entries.style.bottom_margin >= 0 and panel.inner.status.style.top_margin >= 0)
      assert(panel.style.height <= window().style.height - 48 and panel.inner.horizontal_scroll_policy == "never")
      assert(136 + 8 + entries.file_name.field.style.width + 4 + 28 <= content_w, "Both filename controls fit")
      assert(136 + 8 + entries.png_style.style.width <= content_w and #entries.children == 10 and entries.png_theme.style.width == entries.png_style.style.width, "The style control fits beside its label")
      for _, group in ipairs(panel.inner.rows.children) do
        local actions = group.children[2]
        local used = actions.style.horizontal_spacing
        for _, pair in ipairs(actions.children) do
          used = used + pair.children[1].style.width + 4 + pair.children[2].style.width
        end
        assert(used <= content_w and #actions.children == 2, "Both format pairs fit on the action row")
      end
      assert(window().ssk_inner.visible == false)
      click(bar_button())
      assert(window().ssk_inner.visible and not window().ssk_export, "Closing the compact flyout restores the view")
    end
    player.display_resolution, player.display_scale = resolution, scale
    player.mod_settings["ssk-allow-small-window"] = compact
  end

  -- PNG ----------------------------------------------------------------------
  local function assert_saved(value, path, seen)
    local kind = type(value)
    assert(kind == "number" or kind == "string" or kind == "boolean" or kind == "table", "Unsavable " .. kind .. " at " .. path)
    assert(kind ~= "table" or value.object_name ~= "LuaEntity", "Live entity at " .. path)
    if kind ~= "table" or seen[value] then return end
    assert(not getmetatable(value), "Metatable at " .. path)
    seen[value] = true
    for key, field in pairs(value) do assert_saved(key, path, seen); assert_saved(field, path .. "." .. tostring(key), seen) end
  end
  local function export_png(name)
    clear()
    click(bar_button()); click(option("chart", "png"))
    assert(storage.exports and storage.exports[1].png, "The image is drawn over later ticks")
    assert(#shots == 0)
    for _ = 1, 400 do
      if #shots > 0 then break end
      assert_saved(storage.exports, "exports", {})
      tick()
    end
    assert(#shots == 1, "One export takes one image")
    local shot, held = shots[1], live()
    assert(shot.by_player == player and not shot.player, "Only the exporting player renders the file")
    assert(shot.surface == Canvas.surface() and shot.show_gui == false and shot.show_entity_info == false and shot.daytime == 0
      and shot.force_render == true and type(shot.anti_alias) == "boolean")
    assert(shot.path:find("^production%-flow/" .. name .. "[%w%-_]*_Nauvis_10min_t%d+%.png$"), "Unexpected path " .. shot.path)
    local half_w, half_h = shot.resolution[1] / shot.zoom * PX / 2, shot.resolution[2] / shot.zoom * PX / 2
    local left, right = shot.position[1] - half_w - PX, shot.position[1] + half_w + PX
    local top, bottom = shot.position[2] - half_h - PX, shot.position[2] + half_h + PX
    assert(top > 4096, "Exports stay clear of the live charts near y = 0")
    local kinds, names = {}, {}
    for i, entry in ipairs(drawn) do
      local a = entry.args
      kinds[entry.kind] = (kinds[entry.kind] or 0) + 1
      assert(#a.players == 1 and a.players[1] == 1 and a.time_to_live > 60, "Drawings belong to the exporting player and expire")
      assert((entry.kind == "rectangle" or entry.kind == "polygon") == (a.draw_on_ground == true), "Icons and text draw above shapes")
      if i > 1 then
        for _, point in ipairs(a.vertices or a.target and { a.target } or { a.left_top, a.right_bottom }) do
          assert(point[1] >= left and point[1] <= right and point[2] >= top and point[2] <= bottom, entry.kind .. " outside the image")
        end
      end
      if entry.kind == "text" then
        names[a.text] = true
        assert(Scene.FONTS[a.font] and a.scale > 0)
        assert(a.use_rich_text == (a.text ~= LOC({ "production-flow.export-watermark-credit" })))
      end
    end
    assert(kinds.polygon and kinds.sprite and kinds.text and kinds.rectangle > 1, "The image needs ribbons, icons, bars and names")
    local canvas = drawn[1].args
    assert(canvas.left_top[1] <= left + PX and canvas.right_bottom[1] >= right - PX, "The background covers the image")
    assert(held == #drawn and #storage.exports[1].png.objects == held, "Every drawing is tracked until the image is taken")
    assert(printed[#printed]:find("script-output/" .. shot.path, 1, true), "Chat names the written file")
    settle()
    assert(live() == 0 and not storage.exports, "Every temporary drawing is destroyed")
    return kinds, names
  end
  open("sankey")
  local kinds = export_png("full_sankey")
  open("sankey", { layout = "lanes" })
  export_png("full_sankey")
  open("focus", { pick = "item/iron-plate" })
  export_png("focus_iron%-plate")
  open("balance", { pick = "item/iron-plate" })
  export_png("balance_iron%-plate")
  assert(kinds.sprite > 3)

  do
    -- Give the screenshot and both live camera bands overlapping X ranges.
    open("sankey")
    local wide, height = 20000, 900
    local original_layer = Canvas.exchange(1, { objs = {} })
    clear()
    Canvas.begin(player, wide, height)
    local first = drawn[1].args
    local live_layer = Canvas.set_aside(1)
    Canvas.begin(player, wide, height)
    local second = drawn[2].args
    local build = Scene.build
    Scene.build = function(...)
      local scene = build(...)
      scene.x1 = scene.x0 + wide
      return scene
    end
    clear(); click(bar_button()); click(option("chart", "png")); settle()
    Scene.build = build
    local shot = assert(shots[1])
    local half_w, half_h = shot.resolution[1] / shot.zoom * PX / 2, shot.resolution[2] / shot.zoom * PX / 2
    assert(#shots == 2 and 2 * half_w / PX == 16384)
    for _, band in ipairs({ first, second }) do
      assert(shot.position[1] + half_w > band.left_top[1] and shot.position[1] - half_w < band.right_bottom[1])
      assert(shot.position[2] - half_h > band.right_bottom[2] and drawn[1].args.left_top[2] > band.right_bottom[2],
        "The screenshot and its drawing both stay below the live camera bands")
    end
    Canvas.clear(1); Canvas.clear(1, nil, live_layer); Canvas.exchange(1, original_layer)
  end

  -- PNG styles ---------------------------------------------------------------
  do
    local Cards, RecipeDetails, View = TREQ("scripts.export_cards"), TREQ("scripts.recipe_details"), TREQ("scripts.view")
    -- The control.
    local function picker() return find(window().ssk_export, function(e) return e.tags.ssk_ui == "export_png_style" end) end
    local function choose(style)
      if not window().ssk_export then click(bar_button()) end
      for i, name in ipairs(Export.STYLES) do if name == style then picker().selected_index = i end end
      assert(UI.on_selection { player_index = 1, element = picker() } and Export.png_style(1) == style)
    end
    open("sankey"); click(bar_button())
    assert(picker().type == "drop-down" and picker().enabled and #picker().items == 3 and picker().selected_index == 1 and storage.export_png_styles == nil,
      "Compact is the default")
    local function theme_picker() return window().ssk_export.inner.names.png_theme end
    assert(theme_picker().type == "drop-down" and theme_picker().enabled and #theme_picker().items == 7
      and theme_picker().selected_index == 1 and Export.png_theme(1) == "dark")
    assert(theme_picker().items[3][1] == "production-flow.export-theme-print")
    theme_picker().selected_index = 3
    assert(UI.on_selection { player_index = 1, element = theme_picker() })
    assert(Export.png_theme(1) == "print" and storage.export_png_themes[1] == "print")
    theme_picker().selected_index = 4
    assert(UI.on_selection { player_index = 1, element = theme_picker() })
    assert(Export.png_theme(1) == "blueprint" and storage.export_png_themes[1] == "blueprint")
    Export.set_png_theme(2, "slate")
    Export.set_png_theme(1, "invalid")
    UI.refresh(player)
    assert(theme_picker().selected_index == 1 and Export.png_theme(1) == "dark" and Export.png_theme(2) == "slate")
    storage.export_png_themes[1] = "old-invalid-value"
    assert(Export.png_theme(1) == "dark")
    Export.set_png_theme(2, nil)
    Export.set_png_theme(1, "blueprint")
    clear(); click(option("chart", "png"))
    local job = assert(storage.exports[1].png)
    assert(job.theme == "blueprint")
    Export.set_png_theme(1, "light")
    local saw_scene = false
    while #shots == 0 do
      if job.scene then
        assert(job.scene.theme == "blueprint")
        saw_scene = true
      end
      assert(job.theme == "blueprint" and game.tick - job.tick < 400)
      assert_saved(storage.exports, "exports", {})
      tick()
    end
    assert(saw_scene and drawn[1].args.color == TREQ("shared.export_themes").resolve("blueprint").background)
    settle()
    Export.set_png_theme(1, "blueprint")
    choose("cards")
    assert(storage.export_png_styles[1] == "cards")
    click(bar_button()); click(bar_button())
    assert(picker().selected_index == 2 and theme_picker().selected_index == 4, "Both settings persist")
    open("balance", { pick = "item/iron-plate", bal_mode = "history" }); click(bar_button())
    assert(not picker().enabled and LOC(picker().tooltip) == LOC({ "production-flow.export-no-chart" }) and picker().selected_index == 2,
      "A view without a chart keeps the control, disabled")
    assert(not theme_picker().enabled and theme_picker().selected_index == 4
      and LOC(theme_picker().tooltip) == LOC(picker().tooltip))
    theme_picker().selected_index = 1
    assert(UI.on_selection { player_index = 1, element = theme_picker() } and Export.png_theme(1) == "blueprint")
    TREQ("scripts.export_ui").on_player_removed(1)
    assert(storage.export_png_themes == nil and Export.png_theme(1) == "dark")
    assert(storage.export_png_styles == nil and Export.png_style(1) == "compact", "A removed player leaves no style behind")
    -- Panel height covers its rows in the full window; the small ones scroll.
    for _, pick in ipairs({ { "sankey" }, { "balance", { pick = "item/iron-plate" } }, { "transfers" } }) do
      open(pick[1], pick[2]); click(bar_button())
      local panel = window().ssk_export
      local rows = #panel.inner.rows.children / 3
      local content = 24 + 8 + 4 + 24 + 5 * 28 + 4 * panel.inner.names.style.vertical_spacing + 8 + 4 + rows * 28 + (rows - 1) * 8 + 8 + 56 + 4 + 16
      assert(panel.style.height >= content, "The flyout is " .. panel.style.height .. " px high for " .. content .. " px of rows")
      assert(136 + 8 + picker().style.width <= panel.style.width - 48)
    end

    -- Layouts. Capture what each export computed.
    local function digest(value, seen, out)
      if type(value) ~= "table" then out[#out + 1] = tostring(value); return end
      if seen[value] then out[#out + 1] = "@" .. seen[value]; return end
      seen.count = seen.count + 1; seen[value] = seen.count
      local keys = {}
      for key in pairs(value) do keys[#keys + 1] = key end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      for _, key in ipairs(keys) do
        if type(key) ~= "table" then out[#out + 1] = tostring(key) .. "="; digest(value[key], seen, out) end
      end
    end
    local function print_of(value) local out = {}; digest(value, { count = 0 }, out); return table.concat(out, ";") end
    local captured, theme_layout, theme_chart
    local originals = { collect = Cards.collect, collect_step = Cards.collect_step, arrange = Cards.arrange, draw_tiers = Cards.draw_tiers, draw = Cards.draw }
    Cards.collect = function(L, us, style)
      if not theme_layout then theme_layout, theme_chart = L, us end
      captured = { L = L, before = print_of(L), cards = {} }
      captured.contents = originals.collect(L, us, style)
      return captured.contents
    end
    Cards.collect_step = function(L, us, state, limit)
      if not theme_layout then theme_layout, theme_chart = L, us end
      if not captured or captured.L ~= L then captured = { L = L, before = print_of(L), cards = {} } end
      local contents = originals.collect_step(L, us, state, limit)
      if contents then captured.contents = contents end
      return contents
    end
    Cards.arrange = function(...) captured.E = originals.arrange(...); return captured.E end
    Cards.draw_tiers = function(...) captured.T = originals.draw_tiers(...); return captured.T end
    Cards.draw = function(kit, block, x, y, w, opts, theme, progress, limit)
      local h, done, remaining = originals.draw(kit, block, x, y, w, opts, theme, progress, limit)
      if done then captured.cards[#captured.cards + 1] = { x = x, y = y, w = w, h = h, block = block, opts = opts } end
      return h, done, remaining
    end
    local function apart(list, what)
      for i, a in ipairs(list) do
        for j = i + 1, #list do
          local b = list[j]
          assert(a.x + a.w <= b.x or b.x + b.w <= a.x or a.y + a.h <= b.y or b.y + b.h <= a.y, what .. " overlap")
        end
      end
    end
    local asked
    local request = player.request_translations
    player.request_translations = function(list)
      asked = list
      return request(list)
    end
    local function export_style(style)
      clear(); choose(style); click(option("chart", "png"))
      for _ = 1, 400 do
        assert_saved(storage.exports, "exports", {})
        if #shots > 0 then break end
        tick()
      end
      assert(#shots == 1)
      local seen = {}
      for _, caption in ipairs(asked) do
        assert(type(caption) == "table", "Only localised captions are sent for translation")
        local key = print_of(caption)
        assert(not seen[key], "A caption is translated once")
        seen[key] = true
      end
      local shot, texts = shots[1], {}
      local right, bottom = shot.resolution[1] / shot.zoom * PX, shot.resolution[2] / shot.zoom * PX + Export.ORIGIN_Y
      for i, entry in ipairs(drawn) do
        local a = entry.args
        if i > 1 then
          for _, point in ipairs(a.vertices or a.target and { a.target } or { a.left_top, a.right_bottom }) do
            assert(point[1] >= 0 and point[1] <= right and point[2] >= Export.ORIGIN_Y and point[2] <= bottom, entry.kind .. " outside the image")
          end
        end
        if entry.kind == "text" then texts[#texts + 1] = LOC(a.text) end
      end
      for _ = 1, 400 do
        if not storage.exports and not storage.export_retired then break end
        tick()
        if storage.exports then assert_saved(storage.exports, "exports", {}) end
      end
      assert(live() == 0 and not storage.exports, "Every temporary drawing is destroyed")
      return captured, table.concat(texts, "\n")
    end
    local function check_cards()
      captured = nil
      local got, text = export_style("cards")
      assert(got.before == print_of(got.L), "The chart's own layout stays as it was")
      apart(got.cards, "Cards")
      local items = {}
      for key, item in pairs(got.E.items) do
        items[#items + 1] = item
        assert(item.h >= item.content_h and item.tin <= item.h + 0.01 and item.tout <= item.h + 0.01, "Cards hold their ribbons " .. key)
        assert(item.ci == got.L.nodes[key].ci, "Tiers keep their order")
        if item.bar_top then
          assert(item.card_top <= item.bar_top + 0.01 and item.card_bottom >= item.bar_bottom - 0.01,
            "Explainer cell is never shorter than its bar " .. key)
        end
      end
      for _, card in ipairs(got.cards) do
        assert(card.opts and card.opts.shadow == false, "Inline cards omit drop shadow")
      end
      apart(items, "Nodes")
      for ci = 2, #got.E.columns do
        local a, b = got.E.columns[ci - 1], got.E.columns[ci]
        assert(b.x - (a.x + a.w) >= 70, "Ribbons have room between the tiers")
      end
      for _, sg in ipairs(got.E.segments) do
        for _, item in ipairs({ sg.a, sg.b }) do
          local y = item == sg.a and sg.y1 or sg.y2
          assert(y >= item.y - 0.01 and y + sg.t <= item.y + item.h + 0.01, "Ribbons meet the card's edge")
        end
      end
      for _, route in ipairs(got.E.returns) do assert(route.y > got.E.bottom, "Return flows run below the cards") end
      return got, text
    end
    local function check_tiers()
      captured = nil
      local got, text = export_style("tier_legend")
      assert(got.before == print_of(got.L), "The chart's own layout stays as it was")
      apart(got.T.cards, "Tier cards")
      local L, W, spans = got.L, got.T.layout, got.T.spans
      for i, span in ipairs(spans) do
        if spans[i + 1] then assert(span.x + span.w <= spans[i + 1].x, "Tier bands stay apart") end
      end
      for _, card in ipairs(got.T.cards) do
        local span = spans[card.ci]
        assert(card.x >= span.x and card.x + card.w <= span.x + span.w and card.y > got.T.line, "Cards stay under their tier")
      end
      for ci, col in ipairs(W.cols) do
        for i, n in ipairs(col) do
          local original = L.cols[ci][i]
          assert(n ~= original and n.key == original.key and n.y == original.y and n.h == original.h, "Bars keep their height")
          assert(n.x >= spans[ci].x - 0.01 and n.x + View.NODE_W <= spans[ci].x + spans[ci].w, "Bars stand above their tier's cards")
        end
      end
      for i, sg in ipairs(W.segments or W.links) do
        local original = (L.segments or L.links)[i]
        assert(sg.y1 == original.y1 and sg.y2 == original.y2 and sg.t == original.t and sg.b.x - sg.a.x >= original.b.x - original.a.x - 0.01,
          "Ribbons keep their thickness and ends")
        -- Bends stay inside the gap they were routed through.
        for _, pair in ipairs({ { original.cx0, sg.cx0 }, { original.curve_x0, sg.curve_x0 }, { original.curve_x1, sg.curve_x1 },
            { original.ortho and original.ortho.xv, sg.ortho and sg.ortho.xv } }) do
          assert(not pair[1] or pair[2] - sg.a.x >= pair[1] - original.a.x - 0.01 and sg.b.x - pair[2] >= original.b.x - pair[1] - 0.01, "A bend left its gap")
        end
      end
      -- Every badge has a card in its own tier.
      for ci, col in ipairs(L.cols) do
        local listed = {}
        for _, block in ipairs(got.contents.tiers[ci].blocks) do if block.recipe then listed[block.recipe] = true end end
        for _, n in ipairs(col) do
          for _, tag in ipairs(got.contents.tags[n.key] or {}) do assert(listed[tag.recipe], "A badge needs a card under its tier") end
        end
      end
      return got, text
    end

    local crafters = prototypes.get_entity_filtered
    local categories = {}
    prototypes.get_entity_filtered = function(filters)
      if filters[1].filter ~= "crafting-category" then return crafters(filters) end
      local list = {}
      for i = 1, 5 do
        list["maker-" .. i] = { name = "maker-" .. i, type = "assembling-machine", order = tostring(9 - i), localised_name = "Maker " .. i }
      end
      list.hidden = { name = "hidden", type = "assembling-machine", order = "0", hidden = true }
      list.character = { name = "character", type = "character", order = "0" }
      return list
    end
    for _, name in ipairs({ "iron-plate", "copper-plate", "copper-cable", "electronic-circuit", "iron-gear-wheel" }) do
      local recipe = prototypes.recipe[name]
      categories[name] = recipe.categories or false
      if not recipe.categories then recipe.categories = { "crafting" } end
    end
    local fallback = RecipeDetails.crafters("electronic-circuit")
    assert(#fallback == 5 and fallback[1].name == "maker-5", "Craftable machines follow the game's order without hidden ones")

    local function assert_no_more(text)
      assert(not text:find("%+%d+ more"), "PNG cards must render every entry")
    end

    for _, view in ipairs({ { "sankey" }, { "sankey", { layout = "lanes" } }, { "focus", { pick = "item/iron-plate" } }, { "balance", { pick = "item/iron-plate" } } }) do
      for _, check in ipairs({ check_cards, check_tiers }) do
        open(view[1], view[2])
        local got, text = check()
        local recipes = 0
        for _, card in ipairs(got.cards) do if card.block.kind == "recipe" then recipes = recipes + 1 end end
        assert(recipes > 0 and #got.cards > recipes,
          ("Both recipes and materials are described (%s: %d recipes, %d cards)"):format(view[1], recipes, #got.cards))
        for _, key in ipairs({ "export-card-ingredients", "export-card-products", "export-card-made-in" }) do
          assert(text:find(LOC({ "production-flow." .. key }), 1, true), view[1] .. " cards need " .. key)
        end
        for i = 1, 5 do
          assert(text:find("Maker " .. i, 1, true), "A recipe without running machines lists every machine that can craft it")
        end
        assert_no_more(text)
      end
    end

    -- Running machines including distinct speeds and qualities.
    local groups = RecipeDetails.machine_groups
    RecipeDetails.machine_groups = function()
      local list = { { name = "assembling-machine-2", quality = "rare", speed = 2.25, count = 6, bonus = 0 } }
      for i = 1, 5 do list[#list + 1] = { name = "assembling-machine-1", quality = "normal", speed = i, count = 1, bonus = 0 } end
      return list
    end
    for _, check in ipairs({ check_cards, check_tiers }) do
      open("focus", { pick = "item/iron-plate" })
      local _, text = check()
      assert(text:find("6 ×", 1, true) and not text:find("Maker", 1, true), "Running machines replace the craftable ones")
      for _, speed in ipairs({ "2.25", "1", "2", "3", "4", "5" }) do
        local caption = LOC({ "production-flow.export-card-speed", speed })
        assert(("\n" .. text .. "\n"):find("\n" .. caption .. "\n", 1, true), "Every running machine group is listed")
      end
      assert_no_more(text)
    end
    RecipeDetails.machine_groups = groups

    -- Wide badge rows and tall, uncapped lists in the finished image.
    do
      local L = { cols = { {}, {} }, col_x = { 60, 315 }, col_tiers = { 1, 2 }, label_w = { 260, 260 },
        nodes = {}, links = {}, lane_list = {} }
      local chart = { sidx = 1, is_cell_chart = true }
      local function material(key)
        return { key = key, kind = "item", color = 1, prod = 1, cons = 0, stub_in = 0, stub_out = 0, loops = {} }
      end
      local function place(n, ci)
        local col = L.cols[ci]
        n.ci, n.x, n.top, n.h = ci, L.col_x[ci], 42 + #col * 110, 30
        n.y = n.top + View.NODE_HEAD
        L.nodes[n.key], col[#col + 1] = n, n
        return n
      end

      local required, summary_materials = {}, {}
      for i = 1, 14 do
        local n = place(material("item/export-material-" .. i), 1)
        local name = SK.chart.name(n)
        required[name], summary_materials[name] = true, true
      end
      local first = L.cols[1][1]
      local last = place(material("item/export-last"), 2)
      first.contrib, last.contrib = {}, {}
      local known, recipes = storage.graph.recipes, {}
      for i = 1, 20 do
        local name = string.format("export-recipe-%02d", i)
        known[name] = { ingredients = {}, products = {}, energy = 1 }
        recipes[i] = name
        local contribution = { recipe = "recipe/" .. name, via = {} }
        first.contrib[i], last.contrib[i] = contribution, contribution
        required[LOC({ "production-flow.export-card-recipe", SK.chart.name({ key = contribution.recipe }) })] = true
      end

      first.folded_members = {}
      local group = place({ key = "group/export-group", kind = "group", ginfo = { name = "Export Group", color = 1 },
        members = {}, stub_in = 0, stub_out = 0, prod = 1, cons = 0, loops = {} }, 2)
      for i = 1, 9 do
        local folded = material("item/export-folded-" .. i)
        local member = material("item/export-member-" .. i)
        first.folded_members[i], group.members[i] = { key = folded.key, rate = i }, member.key
        required[SK.chart.name(folded)], required[SK.chart.name(member)] = true, true
      end
      local cell = place({ key = "cell/export-cell", kind = "cell", is_cell = true, cell_name = "Export Cell", color = 1,
        rate_line = "20/s", width = View.CELL_W, fins = {}, return_fins = {}, fouts = {}, stub_in = 0, stub_out = 0, loops = {} }, 2)
      local function cell_side(inputs, count)
        for i = 1, count do
          local n = material("item/export-" .. (inputs and "in-" or "out-") .. i)
          local list = inputs and (i <= 6 and cell.fins or cell.return_fins) or cell.fouts
          list[#list + 1] = { link = { a = inputs and n or cell, b = inputs and cell or n, rate = i },
            y1 = cell.y + (i - 1) * 3, y2 = cell.y + (i - 1) * 3, cell_band_h = 3, t = 3 }
          required[SK.chart.name(n)] = true
        end
      end
      cell_side(true, 10)
      cell_side(false, 8)

      local hint = "20 crafts/s · 32×"
      local function finish(style, skip_translation)
        local input = Scene.build(L, chart, "Fixture", "", false, style)
        if style == "tier_legend" then input.contents.hints[first.key] = hint end
        local strings = Scene.strings(input)
        assert(print_of(strings) == print_of(Scene.strings(Scene.build(L, chart, "Fixture", "", false, style))),
          "Each export collects captions in the same order")
        local translated = {}
        if not skip_translation then
          for i, caption in ipairs(strings) do translated[i] = LOC(caption) end
        end
        local result = Scene.finish(input, translated)
        assert(print_of(result) == print_of(Scene.finish(input, translated)), "Drawing the same layout is deterministic")
        assert(captured.before == print_of(L), "The source layout is unchanged")
        return result
      end
      local function check_entries(scene, style)
        local found = {}
        for _, label in ipairs(scene.texts) do
          local text = LOC(label.text)
          assert_no_more(text)
          found[text:gsub("^R%d+ · ", "")] = true
        end
        for name in pairs(required) do assert(found[name], style .. " must render " .. name) end
      end
      check_entries(finish("cards"), "Cards")
      for _, layout in ipairs({ "standard", "staggered", "swimlanes" }) do
        L.label_above = layout ~= "swimlanes"
        L.staggered_x = layout == "staggered" and { [1] = L.col_x[1] + 72 } or nil
        first.x = L.staggered_x and L.staggered_x[1] or L.col_x[1]
        L.lane_list = layout == "swimlanes" and { { c0 = 1, c1 = 2, y0 = 22, h = 1640, color = 1, name = "Export Lane" } } or {}
        local scene = finish("tier_legend", layout == "swimlanes")
        check_entries(scene, "Tier legend")
        local T, seen = captured.T, {}
        for _, card in ipairs(T.cards) do
          if card.ci == 1 and card.block.kind == "summary" then
            for _, row in ipairs(card.block.rows) do
              if row.tint then assert(summary_materials[row.name]); seen[row.name] = true end
            end
          end
        end
        for name in pairs(summary_materials) do assert(seen[name], "The tier summary includes " .. name) end
        for ci, n in ipairs({ first, last }) do
          local W, span = T.layout.nodes[n.key], T.spans[ci]
          local y = W.y - View.NODE_W - View.ICON_GAP + 24
          local tags = captured.contents.tags[n.key]
          assert(#tags == #recipes and span.w > Cards.RECIPE_W[2])
          local badge, right = 0, W.x + View.NODE_W + 3
          for _, shape in ipairs(scene.shapes) do
            if shape.h == 14 and shape.y == y - 7 and shape.x >= W.x and shape.x < span.x + span.w then
              badge = badge + 1
              assert(shape.x == right + 3, "Badge gaps have a consistent width")
              right = shape.x + shape.w
              assert(shape.x >= scene.x and right <= math.min(span.x + span.w, scene.x + scene.w)
                and shape.y >= scene.y and shape.y + shape.h <= scene.y + scene.h, "Badge stays in its column and image")
              local text = "R" .. badge
              local drawn_badge = false
              for _, label in ipairs(scene.texts) do
                if label.y == y and label.x == shape.x + shape.w / 2 and LOC(label.text) == text then drawn_badge = true end
              end
              assert(drawn_badge, layout .. " draws " .. text)
            end
          end
          assert(badge == #recipes, layout .. " draws every badge")
          if ci == 1 then
            local drew_hint = false
            for _, label in ipairs(scene.texts) do
              if label.text == hint and label.y == y then
                drew_hint = true
                assert(label.x == right + 5 and label.x + Scene.text_width(hint, label.size) <= span.x + span.w,
                  "The hint follows the badges and fits in the column")
              end
            end
            assert(drew_hint, layout .. " draws the hint after every badge")
          end
        end
        for _, card in ipairs(T.cards) do
          local span = T.spans[card.ci]
          assert(card.w <= Cards.RECIPE_W[2] and card.x + card.w <= span.x + span.w, "Badges do not stretch the cards")
        end
      end
      -- Exercise the real tick pipeline with more localized captions than fit in a request.
      L.lane_list = {}
      for i = 1, 300 do
        local name = "export-budget-recipe-" .. i
        local key = "recipe/" .. name
        known[name] = { ingredients = {}, products = {}, energy = 1 }
        prototypes.recipe[name] = { localised_name = { "recipe-name." .. name } }
        place({ key = key, kind = "recipe", color = 1, prod = 1, cons = 0, stub_in = 0, stub_out = 0, loops = {} }, 1)
      end
      local input = Scene.build(L, chart, "Budget fixture", "", false, "cards")
      local translated = {}
      for i, caption in ipairs(Scene.strings(input)) do translated[i] = LOC(caption) end
      local expected = Scene.finish(input, translated)
      clear()
      local original_build = Scene.build
      Scene.build = function(_, _, _, _, _, _, _, _, defer)
        return original_build(L, chart, "Budget fixture", "", false, "cards", nil, nil, defer)
      end
      assert(Export.run(player, { tab_id = "sankey", sidx = 1, period = 600 }, "chart", "png"))
      Scene.build = original_build
      local job = storage.exports[1].png
      local phases, maximum = {}, { collect = 0, translate = 0, finish = 0 }
      while job.phase ~= "paint" do
        local phase = job.phase
        phases[phase] = (phases[phase] or 0) + 1
        assert(phases[phase] < 100, "Export phase stalled: " .. phase)
        local before_cards = #captured.cards
        local before_node = job.scene and job.scene.collection and job.scene.collection.ni
        local before_submit = job.submit
        tick()
        assert_saved(job, "budgeted PNG job", {})
        if phase == "collect" and before_node and job.scene.collection and job.scene.collection.ci == 1 then
          maximum.collect = math.max(maximum.collect, job.scene.collection.ni - before_node)
        elseif phase == "translate" then
          maximum.translate = math.max(maximum.translate, job.submit - before_submit)
        elseif phase == "finish" then
          maximum.finish = math.max(maximum.finish, #captured.cards - before_cards)
        end
      end
      assert(maximum.collect > 0 and maximum.collect <= 48 and phases.collect > 1)
      assert(maximum.translate == 256 and phases.translate > 2)
      assert(maximum.finish > 0 and maximum.finish <= 48 and phases.finish > 1)
      assert(print_of(job.scene) == print_of(expected), "Budgeted and synchronous scenes match")
      print(("EXPORT TICK BUDGET PASS: %d captions; collect %d ticks, submit/wait %d ticks, finish %d ticks; maxima %d completed nodes, %d captions, %d cards")
        :format(#translated, phases.collect, phases.translate, phases.finish, maximum.collect, maximum.translate, maximum.finish))
      Export.cancel(1)
      for i = 1, 300 do
        local name = "export-budget-recipe-" .. i
        known[name], prototypes.recipe[name] = nil, nil
      end
      for _, name in ipairs(recipes) do known[name] = nil end
      print("EXPORT UNCAPPED PASS: 20 recipes and badges, 14 tier materials, 9 members per list, 10 cell inputs, 8 outputs")
    end

    -- A probabilistic product and a range read like the game's tooltip.
    local cable = prototypes.recipe["electronic-circuit"]
    local products = cable.products
    cable.products = { { type = "item", name = "electronic-circuit", amount_min = 1, amount_max = 3, probability = 0.25 } }
    open("focus", { pick = "item/electronic-circuit" })
    local _, text = check_cards()
    assert(text:find("25% 1–3 ×", 1, true), "Products show their chance and range")
    cable.products = products

    -- A partial batch must wait for its deadline and still fit its missing captions.
    translate = "partial"
    local timed_recipe = prototypes.recipe["iron-plate"]
    local timed_name = timed_recipe.localised_name
    timed_recipe.localised_name = { "recipe-name.se-extremely-long-untranslated-modded-name-" .. string.rep("wide-", 80) }
    for _, style in ipairs({ "cards", "tier_legend" }) do
      open("focus", { pick = "item/iron-plate" }); clear(); choose(style)
      local started = game.tick
      click(option("chart", "png")); settle(2200)
      assert(game.tick - started > 1800 and #shots == 1 and live() == 0)
      for _, entry in ipairs(drawn) do
        if entry.kind == "text" then assert(type(entry.args.text) == "string") end
      end
    end
    timed_recipe.localised_name, translate = timed_name, true
    -- The compact image does not depend on the other styles.
    open("sankey"); captured = nil
    export_style("compact")
    assert(captured == nil and storage.export_png_styles == nil, "Compact computes no cards")

    -- Selected cells: full-speed and measured rates.
    local Cells = TREQ("scripts.cells")
    local cells, units, shared = storage.production_cells, storage.cell_units, storage.cell_shared_units
    local members, positions = {}, {}
    for id, recipe in ipairs({ "copper-cable", "electronic-circuit" }) do
      local unit = 995000 + id
      members[unit] = { valid = true, object_name = "LuaEntity", destroy = function() end, type = "assembling-machine", name = "assembling-machine-2", unit_number = unit,
        surface = player.surface, force = game.forces.player, position = { x = id * 4, y = 90.5 }, crafting_speed = id == 1 and 1.5 or 0.75,
        productivity_bonus = id == 1 and 1 or 0, products_finished = 0,
        crafting_progress = 0, bonus_progress = 0, get_recipe = function() return { name = recipe } end }
      positions[unit] = members[unit].position
    end
    storage.production_cells = { next_id = 2, drafts = {}, deletions = {}, records = { { id = 1, name = "Circuits", surface_index = 1,
      members = members, positions = positions, since = game.tick, display_item = false } } }
    Cells.reindex()
    local capacity = LOC({ "production-flow.cells-mode-capacity" })
    for _, selected in ipairs({ 1, false }) do
      for _, check in ipairs({ check_cards, check_tiers }) do
        open("cells", { cells = { mode = "capacity", selected = selected or nil } })
        local got, words = check()
        local kinds = {}
        for _, card in ipairs(got.cards) do kinds[card.block.kind] = true end
        if selected then
          assert(kinds.recipe and words:find(capacity .. " · ", 1, true) and words:find("1 ×", 1, true) and words:find("0.75", 1, true),
            "A cell's cards state full-speed rates and its own machines")
        else assert(kinds.cell and words:find("Circuits", 1, true), "Cells All describes each cell") end
      end
    end
    local sample = Sampler.cell_rates
    local normal = 1.5
    Sampler.cell_rates = function(_, _, period)
      return { ["copper-cable"] = { normal_cps = normal, cps = normal + 1.5 },
        ["electronic-circuit"] = { normal_cps = 0.75, cps = 0.75 } }, period, period
    end
    local recipe = prototypes.recipe["copper-cable"]
    local recipe_name = recipe.localised_name
    recipe.localised_name = { "", "[Mod] Line 1\nLine 2" }
    for _, mode in ipairs({ "capacity", "measured", "bonus-only" }) do
      if mode == "bonus-only" then normal = 0 end
      local crafts = SK.chart.format(normal)
      local output = LOC({ "production-flow.recipe-details-rate", SK.chart.format((normal + 1.5) * 2) })
      local expected = crafts .. " " .. LOC({ "production-flow.sankey-crafts-s" })
      for _, check in ipairs({ check_cards, check_tiers }) do
        open("cells", { cells = { mode = mode == "capacity" and mode or "measured", selected = 1 } })
        local got, words = check()
        assert(members[995001].object_name == "LuaEntity", "The selected-cell fixture really contains an entity")
        local found_recipe = false
        for _, card in ipairs(got.cards) do
          if card.block.recipe == "copper-cable" then
            assert(LOC(card.block.rows[1].text):find(expected, 1, true), mode .. " must count only physical crafts")
            for _, row in ipairs(card.block.rows) do
              if row.icon == "item/copper-cable" then assert(LOC(row.note) == output, mode .. " lost the productivity output") end
            end
            found_recipe = true
          end
        end
        assert(found_recipe and words:find(expected, 1, true), "The physical craft rate is rendered for " .. mode)
        assert(words:find("[Mod] Line 1 Line 2", 1, true) and not words:find("[Mod] Line 1\nLine 2", 1, true), "Translated recipe title is single-line")
        if check == check_tiers then
          local key = "recipe/copper-cable"
          local hint = assert(got.contents.hints[key])
          local tag = assert(got.contents.tags[key][1]).text
          local plain_hint, plain_tag = LOC(hint), LOC(tag)
          assert(plain_hint == LOC({ "production-flow.rate-per-second", crafts }) .. " · 1×", "The hint counts physical crafts and machines")
          local listed, emitted = {}, {}
          for _, caption in ipairs(Cards.texts(got.contents)) do listed[caption] = true end
          assert(listed[tag] and listed[hint], "Badges and hints are in the translation batch")
          for _, entry in ipairs(drawn) do
            if entry.kind == "text" then emitted[entry.args.text] = true end
          end
          assert(emitted[plain_tag] and emitted[plain_hint], "The badge and hint reach draw_text as fitted strings")
        end
      end
    end
    Sampler.cell_rates, recipe.localised_name = sample, recipe_name
    storage.production_cells, storage.cell_units, storage.cell_shared_units = cells, units, shared

    for key, value in pairs(originals) do Cards[key] = value end
    dofile(TESTDIR .. "/export_styles_test.lua")(theme_layout, theme_chart, assert_saved)
    for name, value in pairs(categories) do prototypes.recipe[name].categories = value or nil end
    prototypes.get_entity_filtered, player.request_translations = crafters, request
    Export.set_png_style(1, "compact")
    print("EXPORT STYLES PASS: cards stay apart, tiers stay aligned, contrast, machines, capacity, one translation per caption")
  end

  -- Lifecycle ----------------------------------------------------------------
  open("sankey")
  click(bar_button())
  local function budgeted_tick()
    local before, total = live(), #drawn
    tick()
    local created = #drawn - total
    local destroyed = before + created - live()
    assert(created <= 150 and destroyed <= 150, "Each tick creates and destroys at most 150 drawings")
    return created, destroyed
  end
  local function large_png()
    click(option("chart", "png"))
    local job = storage.exports[1].png
    for _ = 1, 400 do
      if job.phase == "paint" then break end
      budgeted_tick()
    end
    assert(job.phase == "paint")
    for _ = 1, 600 do job.scene.shapes[#job.scene.shapes + 1] = job.scene.shapes[1] end
    return job
  end
  do
    local function cover(w, h)
      local tiles = Export.tiles(w, h)
      local x, y, row_height, area = 0, 0, 0, 0
      for _, tile in ipairs(tiles) do
        assert(tile.x == x and tile.y == y and tile.zoom == 1)
        local pw, ph = tile.resolution[1], tile.resolution[2]
        assert(pw == tile.w and ph == tile.h and pw <= 16384 and ph <= 16384 and pw * ph <= 2 ^ 26)
        assert(tile.anti_alias == (pw <= 4096 and ph <= 4096))
        if x == 0 then row_height = ph end
        assert(ph == row_height and x + pw <= w and y + ph <= h)
        area, x = area + pw * ph, x + pw
        if x == w then x, y = 0, y + row_height end
      end
      assert(x == 0 and y == h and area == w * h)
      return tiles
    end
    local tiles = cover(2400, 100000)
    assert(#tiles == 7)
    cover(22000, 9000)
    for _, dimensions in ipairs({ { 600, 400 }, { 9000, 5000 }, { 16384, 4096 } }) do
      local w, h = table.unpack(dimensions)
      local all = Export.tiles(w, h)
      local resolution, zoom, aa = Export.resolution(w, h)
      assert(#all == 1 and all[1].zoom == zoom and all[1].anti_alias == aa)
      assert(all[1].resolution[1] == resolution[1] and all[1].resolution[2] == resolution[2])
    end
    clear()
    local job = large_png()
    job.scene.w, job.scene.h = 2400, 100000
    local base = job.path:sub(1, -5)
    local last_capture
    while job.phase ~= "hold" do
      local before = #shots
      budgeted_tick()
      assert(#shots - before <= 1)
      if #shots > before then
        if last_capture then assert(game.tick == last_capture + 1) end
        last_capture = game.tick
        local shot, tile = shots[#shots], tiles[#shots]
        assert(shot.path == base .. "_part" .. #shots .. ".png" and shot.zoom * 12 >= 12)
        assert(shot.position[1] == (tile.x + tile.w / 2) * PX)
        assert(shot.position[2] == Export.ORIGIN_Y + (tile.y + tile.h / 2) * PX)
        assert(shot.resolution[1] == tile.w and shot.resolution[2] == tile.h)
      end
    end
    assert(#shots == 7 and #printed == 1 and printed[1]:find(base .. "_part7.png", 1, true))
    settle()
    print("EXPORT TILES PASS: 2400 x 100000 covered by 7 consecutive one-tile ticks at zoom 1")
  end
  local function check_retired(index)
    index = index or 1
    local list = storage.export_retired and storage.export_retired[index]
    assert(not Export.pending(index) and list and #list > 150)
    assert_saved(storage.export_retired, "export_retired", {})
    for key, object in pairs(list) do
      assert(type(key) == "number" and key % 1 == 0 and key >= 1 and key <= #list and type(object) == "number")
    end
  end
  local function drain()
    local ticks = 0
    while storage.export_retired do
      budgeted_tick()
      ticks = ticks + 1
      assert(ticks < 20, "Retired drawings did not drain")
    end
    assert(ticks > 1 and live() == 0, "Retired drawings drain over multiple ticks without leaking")
  end
  clear()
  local oversized = large_png()
  local shape, count = oversized.scene.shapes[1], 150 * 3601
  oversized.scene.shapes = setmetatable({}, { __len = function() return count end, __index = function() return shape end })
  oversized.scene.sprites, oversized.scene.texts = {}, {}
  assert(budgeted_tick() == 150)
  local ttl = drawn[1].args.time_to_live
  assert(ttl > 3601 + 60, "The first batch of oversized exports survives past capture and hold")
  oversized.next = count - 149
  game.tick = game.tick + 3600
  assert(budgeted_tick() == 150 and #shots == 1 and oversized.phase == "hold")
  assert(drawn[#drawn].args.time_to_live == ttl, "All paint batches use the same lifetime")
  settle()
  assert(live() == 0)

  clear()
  local large = large_png()
  local paint_ticks = 0
  while large.phase == "paint" do
    local created = budgeted_tick()
    assert(created > 0)
    paint_ticks = paint_ticks + 1
  end
  assert(paint_ticks > 4 and #shots == 1)
  assert(drawn[1].args.time_to_live == 3600, "Normal exports retain the default lifetime")
  local held = live()
  while storage.exports do budgeted_tick() end
  check_retired()
  assert(live() == held, "Hold expiry retires the entire drawing")
  local retired_one = storage.export_retired[1]
  render_by_id[retired_one[#retired_one]].destroy()
  local _, destroyed = budgeted_tick()
  assert(destroyed == 149, "An invalid object still consumes one cleanup slot")
  drain()

  for _, cancel in ipairs({
    function() Export.cancel(1) end,
    function() handlers.on_player_left_game { player_index = 1 } end,
  }) do
    clear()
    local job = large_png()
    budgeted_tick(); budgeted_tick()
    assert(job.phase == "paint" and live() == 300 and #shots == 0)
    cancel()
    check_retired()
    assert(live() == 300)
    drain()
    assert(#shots == 0, "The cancelled export never takes a screenshot")
    UI.open(player, { width = 1600, height = 860 })
    if not window().ssk_export then click(bar_button()) end
  end

  clear()
  large = large_png()
  for _ = 1, 4 do budgeted_tick() end
  assert(large.phase == "paint" and #shots == 0)
  Export.cancel(1)
  check_retired()
  click(option("chart", "png"))
  assert(storage.export_retired and Export.pending(1), "A new export starts while old drawings drain")
  for _ = 1, 400 do
    if not storage.exports and not storage.export_retired then break end
    budgeted_tick()
  end
  assert(#shots == 1 and live() == 0 and not storage.export_retired, "Both exports finish without leaking")

  local surfaces = game.surfaces
  game.surfaces = setmetatable({ [77] = { name = Canvas.SURFACE, index = 77 } }, { __index = surfaces })
  for _, cancel_all in ipairs({ Export.cancel_all, function() Export.on_surface_deleted(77) end }) do
    clear()
    large_png()
    budgeted_tick(); budgeted_tick()
    Export.cancel(1)
    check_retired()
    click(option("chart", "png"))
    assert(Export.pending(1))
    cancel_all()
    assert(live() == 0 and not storage.exports and not storage.export_retired, "Global cancellation clears jobs and retired drawings immediately")
  end
  game.surfaces = surfaces

  local function until_held()
    clear(); click(option("chart", "png"))
    for _ = 1, 400 do if #shots > 0 then return end; tick() end
    error("No image")
  end
  until_held()
  click(option("chart", "png"))
  assert(printed[#printed] == LOC({ "production-flow.export-busy" }) and #shots == 1, "A second image waits for the first")
  handlers.on_player_left_game { player_index = 1 }
  assert(live() > 0 and not storage.exports and storage.export_retired, "Leaving retires the drawing")
  settle()
  UI.open(player, { width = 1600, height = 860 }); click(bar_button()); until_held()
  UI.close(player)
  assert(live() > 0); settle(); assert(live() == 0, "Closing the window still cleans up")
  UI.open(player, { width = 1600, height = 860 }); click(bar_button()); until_held()
  game.surfaces = setmetatable({ [77] = { name = Canvas.SURFACE, index = 77 } }, { __index = surfaces })
  Export.on_surface_deleted(77)
  game.surfaces = surfaces
  assert(live() == 0 and not storage.exports, "Deleting the chart surface drops the job")
  until_held(); Export.cancel_all()
  assert(live() == 0 and not storage.exports, "A configuration change drops the job")
  until_held(); player.connected = false; tick(); player.connected = true
  settle()
  assert(live() == 0 and not storage.exports, "A disconnected player's job ends")
  -- Names that never arrive must not hold the image back forever.
  translate = false; clear(); click(option("chart", "png")); settle(2200); translate = true
  assert(#shots == 1 and live() == 0, "Missing translations fall back to the game's own text")
  -- No tick runs while the game is paused, including when retired drawings exist.
  clear(); game.tick_paused = true; click(option("chart", "png")); deliver()
  assert(#shots == 1 and live() > 0, "A paused game still exports")
  game.tick_paused = nil; settle()
  assert(live() == 0)

  clear()
  large = large_png()
  budgeted_tick(); budgeted_tick()
  Export.cancel(1)
  check_retired(1)
  local prior_retired = live()
  assert(prior_retired == 300 and #shots == 0)
  game.tick_paused = true
  click(option("chart", "png")); deliver()
  assert(#shots == 1 and not (storage.export_retired and storage.export_retired[1]),
    "Paused export clears this player's retired drawings and completes without ticking")
  assert(live() > 0 and live() < prior_retired, "Only the new paused drawing remains live")
  game.tick_paused = nil; settle()
  assert(live() == 0 and not storage.export_retired)

  -- Two players: cancelling player 1's export must not delay player 2's first paint tick.
  do
    local original_get_player = game.get_player
    local peer = setmetatable({ index = 2, name = "peer", connected = true, surface = player.surface, force = player.force,
      mod_settings = player.mod_settings, print = function() end,
      request_translations = function(list) return queue_translations(2, list) end }, { __index = player })
    game.get_player = function(index) return index == 2 and peer or original_get_player(index) end
    clear()
    local retiring_job = large_png()
    local shapes = retiring_job.scene.shapes
    for _ = 1, 1500 do shapes[#shapes + 1] = shapes[1] end
    for _ = 1, 9 do budgeted_tick() end
    Export.cancel(1)
    check_retired(1)
    local peer_us = { tab_id = "focus", sidx = 1, period = 600, fx = { focus = "item/iron-plate" } }
    assert(Export.run(peer, peer_us, "chart", "png"))
    local peer_job = storage.exports[2].png
    for _ = 1, 400 do
      if peer_job.phase == "paint" then break end
      budgeted_tick()
    end
    assert(peer_job.phase == "paint" and storage.export_retired and storage.export_retired[1],
      "Player 2 reaches paint while player 1 still has retired drawings")
    local created = budgeted_tick()
    assert(created > 0 and (#shots == 1 or peer_job.next > 1), "Player 2 paints immediately despite player 1's retired queue")
    settle()
    assert(#shots == 1 and live() == 0 and not storage.exports and not storage.export_retired)
    game.get_player = original_get_player
  end

  do
    local ForceScope = TREQ("scripts.force_scope")
    local primary, spectator = game.forces.player, game.forces.spectator
    local original_index, original_name = primary.index, primary.name
    primary.index, primary.name = original_index or 1, original_name or "player"
    local other = { index = 54, name = "export-test-force", valid = true, recipes = {} }
    game.forces[other.name] = other
    local function chart(tab)
      local us = open(tab or "focus", { pick = "item/iron-plate" })
      click(bar_button())
      return us
    end
    local function partly_painted()
      clear(); click(option("chart", "png"))
      local job = storage.exports[1].png
      assert(job.force_index == ForceScope.view(player).index and job.source_surface == player.surface.index)
      for _ = 1, 400 do if job.phase == "paint" then break end; tick() end
      assert(job.phase == "paint" and #shots == 0)
      -- Force the drawing to span more than one paint tick.
      for _ = 1, 300 do job.scene.shapes[#job.scene.shapes + 1] = job.scene.shapes[1] end
      tick()
      assert(job.phase == "paint" and #shots == 0 and live() > 0)
    end
    local function cancelled(what)
      assert(not storage.exports, what .. " leaves no job")
      settle()
      assert(live() == 0 and not storage.export_retired, what .. " leaves no drawings")
      deliver(); tick()
      assert(#shots == 0 and #files == 0, what .. " cannot write after cancellation")
    end

    chart(); partly_painted()
    player.force = other
    handlers.on_player_changed_force { player_index = 1, force = primary }
    cancelled("Player force switch")
    player.force = primary
    handlers.on_player_changed_force { player_index = 1, force = other }

    chart(); partly_painted()
    player.force = other
    tick()
    cancelled("Tick with a changed viewed force")
    player.force = primary

    local observer = { index = 55, name = "spectator", valid = true, recipes = {} }
    game.forces.spectator, player.force = observer, observer
    chart("sankey"); partly_painted()
    local picker = find(window(), function(element) return element.tags.ssk_ui == "observed_force" end)
    for i, team in ipairs(picker.items) do if team == other.name then picker.selected_index = i; break end end
    handlers.on_gui_selection_state_changed { player_index = 1, element = picker }
    assert(ForceScope.view(player) == other, "The spectator changed the force picker")
    cancelled("Spectator force switch")

    click(bar_button())
    ForceScope.run(other, partly_painted)
    handlers.on_forces_merged { source_index = 56, source_name = "export-merged-force", destination = other }
    cancelled("Merge into the viewed force")
    click(bar_button())
    ForceScope.run(other, partly_painted)
    Export.on_forces_merged(other.index, 56)
    cancelled("Merge out of the viewed force")
    game.forces.spectator, player.force = spectator, primary

    chart(); clear(); click(option("chart", "png"))
    for _ = 1, 400 do
      if #requests > 0 then break end
      game.tick = game.tick + 1
      Export.on_tick()
    end
    assert(storage.exports[1].png.phase == "translate" and #requests > 0)
    player.force, game.tick_paused = other, true
    deliver()
    player.force, game.tick_paused = primary, nil
    cancelled("Translation from a previous force while paused")

    local us = chart()
    partly_painted(); click(option("graph", "json"))
    assert(storage.exports[1].json.source_surface == us.sidx and storage.exports[1].json.phase == "translate")
    Export.on_surface_deleted(9999)
    assert(storage.exports[1].png and storage.exports[1].json, "An unrelated deletion keeps both exports")
    Export.on_surface_deleted(us.sidx)
    cancelled("Source surface deletion")

    game.forces[other.name], storage.force_production[other.index] = nil, nil
    primary.index, primary.name = original_index, original_name
  end

  -- CSV ----------------------------------------------------------------------
  local function export_csv(id)
    clear()
    if not window().ssk_export then click(bar_button()) end
    click(option(id, "csv")); settle()
    assert(#files == 1 and #shots == 0 and #drawn == 0, "One table, written once")
    assert(files[1].index == 1 and files[1].append == false, "Only the exporting player's machine writes")
    assert(files[1].path:find("^production%-flow/[%w%-_]+%.csv$") and printed[#printed]:find(files[1].path, 1, true))
    return parse(files[1].data)
  end
  open("sankey")
  local rows, header = export_csv("graph")
  assert(table.concat(header, ",", 1, 4) == "record,kind,id,name" and header[#header] == "recorded_seconds")
  local nodes, links = {}, 0
  for _, row in ipairs(rows) do
    assert(row.surface_name ~= "" and row.period_seconds == "600" and row.basis == "measured" and row.recorded_seconds ~= "")
    if row.record == "node" then nodes[row.id] = row
    else
      links = links + 1
      assert(nodes[row.from_id] and nodes[row.to_id] and tonumber(row.rate) > 0, "Links join listed nodes")
    end
  end
  local plate = assert(nodes["item/iron-plate"])
  assert(links > 3 and plate.kind == "item" and tonumber(plate.produced) > 0 and plate.unit == "items_per_second")
  open("focus", { pick = "item/iron-plate" })
  assert(#export_csv("graph") > 2)
  open("balance", { pick = "item/iron-plate" })
  local table_rows, table_header = export_csv("balance")
  assert(files[1].path:find("/balance_table_Nauvis_", 1, true), "The whole table is not named after one material")
  local columns = {}
  for _, name in ipairs(table_header) do columns[name] = true end
  for _, name in ipairs({ "id", "name", "produced", "consumed", "net", "unit", "stock", "status" }) do assert(columns[name], "Balance needs " .. name) end
  local found
  for _, row in ipairs(table_rows) do
    if row.id == "iron-plate" then found = row end
    assert(math.abs(tonumber(row.produced) - tonumber(row.consumed) - tonumber(row.net)) < 1e-3, "Net is made minus used")
  end
  assert(found and tonumber(found.produced) > 0)
  assert(#export_csv("graph") > 2, "Balance also exports its flow chart")

  open("balance", { pick = "item/iron-plate", bal_mode = "history" })
  click(bar_button())
  assert(not option("chart", "png").enabled and LOC(option("chart", "png").tooltip) == LOC({ "production-flow.export-no-chart" }), "History has no flow chart")
  local history = export_csv("history")
  local recorded = false
  for _, row in ipairs(history) do recorded = recorded or row.record == "rate" and tonumber(row.produced) > 0 end
  assert(recorded and history[1].id == "iron-plate")

  do
    local Balance, History = TREQ("scripts.balance"), TREQ("scripts.history")
    local old_entries, old_history, old_build, old_cells = Balance.cell_entries, History.cell_history, History.build, storage.production_cells
    local scan_tick = game.tick - 60
    local key, id = "item/iron-plate", 997
    local cell = { id = id, name = "History smelter", surface_index = player.surface.index, members = {},
      ports = { inputs = {}, outputs = { [key] = true } } }
    storage.production_cells = { records = { [id] = cell }, drafts = {} }
    Balance.cell_entries = function()
      return { { key = key, cell_id = id, cell_name = cell.name, prod = 29, activity_status = "limited" } }
    end
    local transport_qualification
    History.cell_history = function(period, material, record, options)
      assert(period == 600 and material == key and record == cell)
      local made = options and options.exclusive == false and 32 or 29
      local point = { start_tick = game.tick - 900, end_tick = game.tick, seconds = 15, made = made, used = 1, net = made - 1, uses = {} }
      local stock = {{tick = scan_tick, count = 44, measured = true},
        {tick = game.tick, count = 46, measured = false, live = true}}
      if transport_qualification == "interval" then
        stock[2].transport_incomplete = true
        table.insert(stock, 2, {tick = scan_tick + 30, count = 45, transport_incomplete = false})
      end
      return { start_tick = point.start_tick, end_tick = point.end_tick, seconds = 15, bucket_seconds = 15,
        points = { point }, stock = stock, stock_transport_incomplete = transport_qualification ~= nil,
        usage_keys = {}, usage_totals = {} }
    end
    local state = open("balance", { bal_mode = "history", bal_cell_entries = true })
    assert(state.bal_entry_cell_id == id)
    local cell_rows = export_csv("history")
    assert(#cell_rows == 3 and cell_rows[1].cell_name == cell.name and tonumber(cell_rows[1].produced) == 29)
    assert(cell_rows[2].record == "stock_measured" and cell_rows[2].cell_name == cell.name and tonumber(cell_rows[2].stock) == 44)
    assert(cell_rows[3].record == "stock_estimated" and cell_rows[3].cell_name == cell.name and tonumber(cell_rows[3].stock) == 46)
    state.bal_entries_filter = "starved"
    UI.refresh(player)
    assert(state.bal_entry_cell_id == id, "The filter keeps the saved selection")
    local surface_rows = export_csv("history")
    assert(surface_rows[1].cell_name == "" and tonumber(surface_rows[1].produced) ~= 29)
    state.tab_id, state.cells = "cells", {view = "history"}
    TREQ("scripts.cells_ui").navigate(state.cells, id)
    UI.open(player)
    local cell_export, clean_header = export_csv("history")
    assert(table.concat(clean_header, ",") == "record,kind,id,name,cell_name,start_tick,end_tick,seconds_ago,"
      .. "produced,consumed,net,unit,stock,use_id,use_rate,surface_name,period_seconds,recorded_seconds,rate_scope")
    assert(#cell_export == 3 and cell_export[1].cell_name == cell.name and cell_export[1].id == "iron-plate"
      and tonumber(cell_export[1].produced) == 32 and tonumber(cell_export[1].net) == 31)
    assert(cell_export[2].record == "stock_measured" and tonumber(cell_export[2].end_tick) == scan_tick)
    assert(cell_export[3].record == "stock_estimated" and cell_export[3].end_tick == cell_export[1].end_tick
      and tonumber(cell_export[3].seconds_ago) == 0 and tonumber(cell_export[3].stock) == 46)
    transport_qualification = "interval"
    local qualified, qualified_header = export_csv("history")
    assert(table.concat(qualified_header, ",") == table.concat(clean_header, ",") .. ",stock_transport_incomplete")
    assert(#qualified == 4 and qualified[1].stock_transport_incomplete == ""
      and qualified[2].record == "stock_measured" and qualified[2].stock_transport_incomplete == ""
      and qualified[3].record == "stock_estimated" and qualified[3].stock_transport_incomplete == ""
      and qualified[4].record == "stock_estimated" and qualified[4].stock_transport_incomplete == "1")
    transport_qualification = "legacy"
    local legacy = export_csv("history")
    assert(legacy[2].stock_transport_incomplete == "" and legacy[3].stock_transport_incomplete == "1")
    History.build = function(surface, period, material)
      if material ~= "fluid/water" then return old_build(surface, period, material) end
      return { start_tick = scan_tick, end_tick = game.tick, seconds = 0, points = {}, usage_keys = {},
        stock_supported = true, stock = {{tick = scan_tick, count = 123.5, measured = true},
          {tick = game.tick, count = 125.5, live = true}} }
    end
    open("balance", { pick = "fluid/water", bal_mode = "history", bal_cell_entries = false })
    local water_export = export_csv("history")
    assert(#water_export == 2 and water_export[1].record == "stock_measured" and water_export[2].record == "stock_estimated")
    assert(water_export[1].kind == "fluid" and water_export[1].id == "water" and water_export[1].cell_name == ""
      and tonumber(water_export[1].stock) == 123.5 and tonumber(water_export[2].stock) == 125.5)
    Balance.cell_entries, History.cell_history, History.build, storage.production_cells = old_entries, old_history, old_build, old_cells
  end

  open("focus"); click(bar_button())
  if not storage.ui[1].fx.focus then
    assert(not option("chart", "png").enabled and not option("graph", "csv").enabled and LOC(option("chart", "png").tooltip) == LOC({ "production-flow.export-pick-material" }))
    clear(); assert(not Export.run(player, storage.ui[1], "chart", "png") and #drawn == 0, "A disabled option does nothing")
  end

  -- Every format of every view ------------------------------------------------
  local EXTENSION = { sankeymatic = "txt", csv = "csv", json = "json" }
  local function export_text(source, format)
    clear()
    if not window().ssk_export then click(bar_button()) end
    click(option(source, format)); settle()
    assert(#files == 1 and #shots == 0 and #drawn == 0, "One file, written once")
    assert(files[1].index == 1 and files[1].append == false, "Only the exporting player's machine writes")
    assert(files[1].path:find("^production%-flow/[%w%-_]+%." .. EXTENSION[format] .. "$") and printed[#printed]:find(files[1].path, 1, true))
    return files[1].data
  end

  do
    local Scene = TREQ("scripts.export_scene")
    local credit = "Generated from Production Flow by TTLouis"
    local note = '[item=iron-plate] [tag] "Review" next'
    local function names() return window().ssk_export.inner.names end
    local function toggle(enabled)
      local checkbox = names().watermark_toggle
      checkbox.state = enabled
      assert(UI.on_checked { player_index = 1, element = checkbox })
      assert(names().watermark_text.enabled == enabled, "The note field follows the checkbox immediately")
    end
    local function image(style, expected)
      Export.set_png_style(1, style)
      clear(); click(option("chart", "png")); settle()
      local shot = assert(shots[1])
      local max_y = 0
      local count = 0
      for i = 2, #drawn do -- The first rectangle is the backdrop.
        local entry = drawn[i]
        local a = entry.args
        local target = a.target
        if entry.kind == "text" and a.use_rich_text == false then
          count = count + 1
          assert(i == #drawn)
          local right, bottom = shot.resolution[1] / shot.zoom * PX, Export.ORIGIN_Y + shot.resolution[2] / shot.zoom * PX
          local size = a.scale * Scene.FONTS[a.font]
          local half_line = size * 0.7 * PX
          assert(a.text == expected and a.alignment == "right" and a.font == "ssk-export" and size == 11 and a.color[1] == 0.6)
          assert(target[1] < right and target[1] - Scene.text_width(a.text, size, true) * PX > 0)
          assert(target[2] + half_line < bottom and target[2] - half_line >= max_y + 18 * PX - 0.001)
        elseif entry.kind == "text" then
          max_y = math.max(max_y, target[2] + a.scale * Scene.FONTS[a.font] * 0.7 * PX)
        elseif entry.kind == "sprite" then
          max_y = math.max(max_y, target[2] + a.sprite_height / 2)
        elseif a.vertices then
          for _, p in ipairs(a.vertices) do max_y = math.max(max_y, p[2]) end
        else
          max_y = math.max(max_y, a.right_bottom[2])
        end
      end
      assert(count == (expected and 1 or 0), "Expected one literal watermark only when enabled")
      return shot.resolution[2] / shot.zoom
    end
    local function check_text(expected, custom)
      local diagram = export_text("chart", "sankeymatic")
      local header = assert(diagram:match("^(.-)\n\n"))
      local count = 0
      for line in header:gmatch("[^\n]+") do
        if line:find("Production Flow by TTLouis", 1, true) then
          assert(line == "// " .. expected)
          count = count + 1
        end
      end
      assert(count == (expected and 1 or 0) and #matic(diagram).flows > 0)
      local meta = json(export_text("graph", "json")).meta
      assert(meta.generator == (expected and "Production Flow" or nil))
      assert(meta.mod_author == (expected and "TTLouis" or nil) and meta.watermark == custom)
      local csv = export_text("graph", "csv")
      assert(csv:match("^\239\187\191record,kind,id,name,") and not csv:find(credit, 1, true) and #parse(csv) > 0)
    end

    open("focus", { pick = "item/iron-plate" }); click(bar_button())
    assert(names().children[6] == names().png_style and names().children[8] == names().png_theme)
    local checkbox, field = names().watermark_toggle, names().watermark_text
    assert(names().children[9] == checkbox and names().children[10] == field)
    assert(checkbox.type == "checkbox" and checkbox.state and LOC(checkbox.caption) == "Watermark" and LOC(checkbox.tooltip) ~= "")
    assert(field.type == "textfield" and field.enabled and field.text == "" and LOC(field.tooltip) ~= "")
    check_text(credit)
    local heights = {}
    for _, style in ipairs(Export.STYLES) do heights[style] = image(style, credit) end

    field.text = '   [item=iron-plate] [tag]\t"Review"\r\nnext\1   '
    assert(UI.on_text_changed { player_index = 1, element = field })
    local enabled, custom = Export.watermark(1)
    assert(enabled and custom == note)
    assert(select(2, Export.watermark(2)) == "", "Players have separate settings")
    Export.set_watermark(2, true, ("中"):rep(121))
    assert(select(2, Export.watermark(2)) == ("中"):rep(120) and select(2, Export.watermark(1)) == note)
    handlers.on_player_removed { player_index = 2 }
    assert(storage.export_watermarks[2] == nil and select(2, Export.watermark(1)) == note)

    toggle(false)
    click(bar_button()); click(bar_button())
    assert(not names().watermark_toggle.state and not names().watermark_text.enabled and names().watermark_text.text == note)
    check_text(nil)
    for _, style in ipairs(Export.STYLES) do
      local off = image(style, nil)
      assert(heights[style] - off >= 33 and heights[style] - off <= 34, "Disabling removes exactly the footer")
    end
    toggle(true)
    local combined = credit .. " · " .. note
    check_text(combined, note)
    for _, style in ipairs(Export.STYLES) do image(style, combined) end

    for _, display in ipairs({ {1920, 1080, 1}, {800, 600, 1.5}, {654, 600, 1.5} }) do
      local w, h = UI.dimensions({ width = display[1], height = display[2] }, display[3])
      open("balance", { pick = "item/iron-plate" })
      UI.open(player, { width = w, height = h })
      click(bar_button())
      local panel = window().ssk_export
      assert(names().watermark_text.text == note and names().watermark_toggle.state)
      assert(names().watermark_toggle.style.width == 136 and names().watermark_text.style.width == names().png_style.style.width)
      local row_width = 136 + 8 + names().watermark_text.style.width
      assert(row_width <= panel.style.width - 48 and panel.style.width <= w - 24)
      if display[3] > 1 then
        assert(panel.tags.compact and panel.style.height <= h - 48 and panel.inner.type == "scroll-pane")
        assert(panel.inner.style.height >= 4 * 28 and not window().ssk_inner.visible)
      end
    end

    UI.close(player, true)
    handlers.on_player_removed { player_index = 1 }
    assert(not storage.export_watermarks and Export.watermark(1) and select(2, Export.watermark(1)) == "")
  end

  -- Both destinations use identical encoders and translation results.
  local function dialog() return player.gui.screen.ssk_export_copy end
  local function copy(source, format)
    clear()
    click(option(source, format, true))
    settle()
    assert(#files == 0 and #shots == 0 and #printed == 0, "Copy does not write or announce a file")
    return assert(dialog(), "Copy opens a dialog")
  end
  open("sankey")
  for _, pair in ipairs({ { "chart", "sankeymatic" }, { "graph", "csv" }, { "graph", "json" } }) do
    local now = game.tick
    local encoded = export_text(pair[1], pair[2])
    game.tick = now
    local frame = copy(pair[1], pair[2])
    local box = frame.inner.contents
    assert(player.opened == frame and box.type == "text-box" and box.text == encoded, pair[2] .. " copy is exactly the file text")
    assert(box.read_only and not box.word_wrap and box.focused and box.selected_all)
    UI.on_closed { player_index = 1, element = window() }
    assert(window().ssk_export and player.opened == frame, "Factorio's close event for the previous GUI leaves both windows intact")
    UI.on_closed { player_index = 1, element = frame }
    assert(not dialog() and player.opened == window() and window().ssk_export, "Esc restores the main window and its flyout")
  end
  assert(not option("chart", "png", true) and not Export.run(player, storage.ui[1], "chart", "png", nil, true))
  clear()
  click(option("graph", "csv", true))
  long_translation = string.rep("x", Export.COPY_LIMIT + 1)
  settle()
  assert(not dialog() and #files == 0 and #shots == 0 and #printed == 1)
  assert(printed[1] == LOC({ "production-flow.export-copy-too-large" }))
  assert(LOC(window().ssk_export.inner.status.caption) == printed[1])
  local frame = copy("chart", "sankeymatic")
  click(find(frame, function(e) return e.tags.ssk_ui == "export_copy_close" end))
  assert(not dialog() and player.opened == window(), "The title-bar close restores focus")
  copy("graph", "json")
  handlers.on_player_left_game { player_index = 1 }
  assert(not dialog(), "Leaving removes the dialog")
  copy("graph", "csv")
  UI.on_force_changed(player)
  assert(not dialog() and not window(), "Changing force removes the dialog")
  open("sankey"); click(bar_button()); copy("graph", "json")
  UI.close(player)
  assert(not dialog(), "Closing the main window removes the dialog")
  open("sankey"); click(bar_button()); clear(); click(option("graph", "json", true))
  UI.close(player); settle()
  assert(not dialog() and #files == 0, "Closing the window cancels pending copy work")

  -- Save labels belong to the save and player. Custom names belong to the flyout.
  local function name_fields()
    local fields = window().ssk_export.inner.names
    return fields.save_label.field, fields.file_name.field
  end
  local us = open("sankey")
  click(bar_button())
  local label, filename = name_fields()
  assert(label.text == "" and filename.text == "full_sankey_Nauvis_10min")
  label.text = "../Bob Angel ?"
  UI.on_text_changed { player_index = 1, element = label }
  assert(filename.text == "Bob-Angel_full_sankey_Nauvis_10min")
  export_text("graph", "csv")
  assert(files[1].path:match("/Bob%-Angel_full_sankey_Nauvis_10min_t%d+%.csv$"))
  filename.text = [[..\Monthly: report?#]]
  export_text("graph", "csv")
  assert(files[1].path == "production-flow/Monthly-report.csv")
  us.period = 3600
  UI.refresh(player)
  assert(filename.text == [[..\Monthly: report?#]], "Changing period preserves a custom filename")
  click(find(window().ssk_export, function(e) return e.tags.ssk_ui == "export_reset" end))
  assert(filename.text == "Bob-Angel_full_sankey_Nauvis_60min")
  us.period = 600
  UI.refresh(player)
  assert(filename.text == "Bob-Angel_full_sankey_Nauvis_10min", "The suggestion follows the current period")
  filename.text = "NUL"
  export_text("graph", "json")
  assert(files[1].path == "production-flow/_NUL.json", "A Windows device name is made safe")
  filename.text = ""
  export_text("graph", "csv")
  assert(files[1].path:match("/Bob%-Angel_full_sankey_Nauvis_10min_t%d+%.csv$"), "An empty filename uses the suggestion")
  UI.close(player); UI.open(player); click(bar_button())
  label, filename = name_fields()
  assert(label.text == "../Bob Angel ?" and filename.text == "Bob-Angel_full_sankey_Nauvis_10min")
  us = open("balance", { pick = "item/iron-plate" }); click(bar_button())
  label, filename = name_fields()
  assert(label.text == "../Bob Angel ?" and filename.text == "Bob-Angel_balance_iron-plate_Nauvis_10min")
  SK.balance_state(us).focus = "item/copper-plate"
  UI.refresh(player)
  assert(filename.text == "Bob-Angel_balance_copper-plate_Nauvis_10min")
  filename.text = "Capacity Review"
  export_text("graph", "json")
  assert(files[1].path == "production-flow/Capacity-Review_flow.json")
  export_text("balance", "json")
  assert(files[1].path == "production-flow/Capacity-Review_table.json")
  export_text("chart", "sankeymatic")
  assert(files[1].path == "production-flow/Capacity-Review.txt")
  label.text = ""
  UI.on_text_changed { player_index = 1, element = label }
  -- The same numbers and names in all three text formats. Only CSV guards a
  -- leading "=" from spreadsheets.
  local function check_graph(view, extra)
    local us = open(view, extra)
    local csv, got = parse(export_text("graph", "csv")), json(export_text("graph", "json"))
    assert(got.format == "production-flow-graph" and got.version == 1)
    assert(got.meta.surface_id == 1 and got.meta.surface_name == csv[1].surface_name and got.meta.period_seconds == 600
      and got.meta.basis == csv[1].basis and got.meta.tick <= game.tick and type(got.meta.view) == "string")
    assert(csv[1].recorded_seconds == (got.meta.recorded_seconds == NULL and "" or Csv.number(got.meta.recorded_seconds)))
    local node_at, link_at = 0, 0
    for _, row in ipairs(csv) do
      if row.record == "node" then
        node_at = node_at + 1
        local n = got.nodes[node_at]
        assert(n.index == node_at - 1 and n.id == row.id and n.name == row.name:gsub("^'=", "=") and n.kind == row.kind and n.color:find("^#%x%x%x%x%x%x$"))
        for _, field in ipairs({ "rate", "produced", "consumed", "other_sources", "other_uses", "column" }) do
          assert(row[field] == (n[field] == NULL and "" or Csv.number(n[field])), field .. " differs between CSV and JSON")
        end
      else
        link_at = link_at + 1
        local l = got.links[link_at]
        local a, b = got.nodes[l.source + 1], got.nodes[l.target + 1]
        assert(a.id == l.source_id and b.id == l.target_id and a.name == l.source_name and b.name == l.target_name, "Links point at their nodes")
        assert(l.source_id == row.from_id and l.target_id == row.to_id and l.kind == (row.record == "return" and "return" or "forward"))
        assert(l.rate == tonumber(row.rate) and l.unit == row.unit and table.concat(l.recipes, ";") == row.recipes)
      end
    end
    assert(node_at == #got.nodes and link_at == #got.links and link_at > 1)
    local chart = matic(export_text("chart", "sankeymatic"))
    assert(files[1].path:find("_sankeymatic_", 1, true) and #chart.comments >= 4 and chart.comments[2]:find("Nauvis", 1, true))
    local forward, back = 0, 0
    for _, l in ipairs(got.links) do
      if l.kind == "return" then back = back + 1 elseif l.rate > 0 then
        forward = forward + 1
        assert(chart.flows[forward].rate == l.rate, "Flows keep their rate")
      end
    end
    assert(forward == #chart.flows and back == #chart.returns)
    return us, got, chart
  end
  local function check_table(source, view, extra)
    open(view, extra)
    local now = game.tick
    local csv, names = parse(export_text(source, "csv"))
    game.tick = now -- Later exports cover a later period.
    local got = json(export_text(source, "json"))
    assert(got.format == "production-flow-table" and got.meta.period_seconds == 600 and #got.rows == #csv and #got.columns == #names)
    for i, row in ipairs(csv) do
      for j, column in ipairs(names) do
        local cell = got.rows[i][column]
        assert(got.columns[j] == column and cell ~= nil, "Every row has every column")
        if type(cell) == "number" then assert(Csv.number(cell) == row[column])
        elseif type(cell) == "boolean" then assert(row[column] == (cell and "1" or "0"))
        else assert((cell == NULL and "" or Csv.field(cell):gsub('^"(.*)"$', "%1"):gsub('""', '"')) == row[column], column) end
      end
    end
  end
  local _, full = check_graph("sankey")
  assert(full.meta.view == "full_sankey" and full.meta.subject == NULL)
  local plate_color
  for _, n in ipairs(full.nodes) do if n.id == "item/iron-plate" then plate_color = n.color end end
  local rgb = TREQ("shared.palette").rgb(TREQ("shared.palette").material("item/iron-plate"))
  assert(plate_color == string.format("#%02x%02x%02x", rgb[1], rgb[2], rgb[3]), "Nodes keep the chart's colour")
  check_graph("sankey", { color_mode = "contrast", colors = { ["item/iron-plate"] = 1 } })
  local _, _, by_source = check_graph("sankey", { color_mode = "source" })
  assert(by_source.inherit == "source", "Flows take the colour of the end the chart uses")
  local _, _, by_target = check_graph("sankey", { color_mode = "target" })
  assert(by_target.inherit == "target")
  for _, chart in ipairs({ by_source, by_target }) do
    for _, flow in ipairs(chart.flows) do assert(not flow.color or flow.color ~= chart.colors[flow[chart.inherit]]) end
  end
  local _, focused = check_graph("focus", { pick = "item/iron-plate" })
  assert(focused.meta.view == "focus" and focused.meta.subject == "item/iron-plate")
  check_graph("balance", { pick = "item/iron-plate" })
  check_table("balance", "balance", { pick = "item/iron-plate" })
  check_table("history", "balance", { pick = "item/iron-plate", bal_mode = "history" })

  -- What each view offers, two format groups to a row.
  local function offers(expected)
    if not window().ssk_export then click(bar_button()) end
    local rows, got = window().ssk_export.inner.rows.children, {}
    for i = 1, #rows, 3 do
      local formats = {}
      for j = 1, 2 do
        local group = rows[i + j]
        local button, copy_button = group.children[1], group.children[2]
        assert(button.style.width == 120 and LOC(button.tooltip) ~= "" and button.enabled == rows[i + 1].children[1].enabled)
        if button.tags.format == "png" then assert(copy_button.type == "empty-widget")
        else
          assert(copy_button.sprite == "utility/copy" and copy_button.spec.style == "tool_button" and copy_button.style.width == 28)
          assert(copy_button.enabled == button.enabled and LOC(copy_button.tooltip) ~= "")
        end
        formats[j] = button.tags.format
      end
      local first = rows[i + 1].children[1]
      got[#got + 1] = first.tags.source .. ":" .. table.concat(formats, "+") .. (first.enabled and "" or "!")
    end
    assert(table.concat(got, " ") == expected, "Expected " .. expected .. ", got " .. table.concat(got, " "))
  end
  local CHART, GRAPH = "chart:png+sankeymatic", " graph:csv+json"
  open("sankey"); offers(CHART .. GRAPH)
  open("focus", { pick = "item/iron-plate" }); offers(CHART .. GRAPH)
  open("balance", { pick = "item/iron-plate" }); offers(CHART .. GRAPH .. " balance:csv+json")
  open("balance", { pick = "item/iron-plate", bal_mode = "history" }); offers(CHART .. "! history:csv+json balance:csv+json")
  open("transfers"); offers(CHART .. "! transfers:csv+json")
  assert(not Export.run(player, storage.ui[1], "transfers", "png") and not Export.run(player, storage.ui[1], "chart", "sankeymatic"), "Only offered formats run")

  -- One job of each format can run at once, each with its own translations.
  open("sankey"); click(bar_button()); clear()
  for _, pair in ipairs({ { "chart", "png" }, { "chart", "sankeymatic" }, { "graph", "csv" }, { "graph", "json" } }) do click(option(pair[1], pair[2])) end
  assert(storage.exports[1].png and storage.exports[1].sankeymatic and storage.exports[1].csv and storage.exports[1].json and Export.pending(1))
  click(option("graph", "json"))
  assert(printed[#printed] == LOC({ "production-flow.export-busy" }))
  assert_saved(storage.exports, "exports", {})
  settle()
  assert(#files == 3 and #shots == 1 and live() == 0 and not Export.pending(1), "Every format finishes")
  for _, file in ipairs(files) do
    if file.path:find("%.csv$") then parse(file.data) elseif file.path:find("%.json$") then json(file.data) else matic(file.data) end
  end
  clear()
  for _, pair in ipairs({ { "chart", "sankeymatic" }, { "graph", "json" } }) do click(option(pair[1], pair[2])) end
  game.tick = game.tick + 1
  Export.on_tick()
  assert(#requests > 0)
  Export.cancel(1); deliver(); tick()
  assert(not storage.exports and #files == 0, "Cancelling drops every format")
  game.tick_paused = true; click(option("chart", "sankeymatic")); deliver(); game.tick_paused = nil
  assert(#files == 1 and not storage.exports, "A paused game still exports text")

  -- Two cells joined by copper cable, one with a name a spreadsheet would run.
  local Cells = TREQ("scripts.cells")
  local cells, units, shared, records = storage.production_cells, storage.cell_units, storage.cell_shared_units, {}
  for id, recipe in ipairs({ "copper-cable", "electronic-circuit" }) do
    local unit = 996000 + id
    local machine = { valid = true, type = "assembling-machine", name = "assembling-machine-2", unit_number = unit, surface = player.surface,
      force = game.forces.player, position = { x = id * 4, y = 80.5 }, crafting_speed = 1, productivity_bonus = 0, products_finished = 0,
      crafting_progress = 0, bonus_progress = 0, get_recipe = function() return { name = recipe } end }
    records[id] = { id = id, name = id == 1 and '=Cable, "A"' or "Circuits", surface_index = 1, members = { [unit] = machine },
      positions = { [unit] = machine.position }, since = game.tick, display_item = false }
  end
  storage.production_cells = { next_id = 3, drafts = {}, deletions = {}, records = records }
  Cells.reindex()
  open("cells", { cells = { mode = "capacity" } })
  local cell_rows, cell_nodes, made, used = export_csv("graph"), {}, false, false
  assert(cell_rows[1].basis == "full_speed" and cell_rows[1].recorded_seconds == "", "Capacity rates are not measurements")
  for _, row in ipairs(cell_rows) do
    if row.record == "node" and row.kind == "cell" then cell_nodes[row.id] = row.name end
    made = made or row.record == "link" and row.from_id == "cell/1" and row.to_id == "item/copper-cable"
    used = used or row.record == "link" and row.from_id == "item/copper-cable" and row.to_id == "cell/2"
  end
  assert(cell_nodes["cell/1"] == '\'=Cable, "A"' and cell_nodes["cell/2"] == "Circuits" and made and used, "Cells Flow lists its cells and the flow between them")
  clear(); click(option("chart", "png")); settle()
  assert(#shots == 1 and shots[1].path:find("^production%-flow/cells_") and live() == 0)
  local _, cell_graph, cell_chart = check_graph("cells", { cells = { mode = "capacity" } })
  assert(cell_graph.meta.basis == "full_speed" and cell_graph.meta.recorded_seconds == NULL)
  assert(cell_chart.comments[2]:find(LOC({ "production-flow.cells-mode-capacity" }), 1, true))
  assert(cell_chart.colors['=Cable, "A"'] and cell_chart.colors.Circuits, "Cells keep their names")
  offers(CHART .. GRAPH)
  storage.ui[1].cells.selected = 1
  UI.refresh(player, false, true)
  clear(); click(option("chart", "png")); settle()
  assert(shots[1].path:find("^production%-flow/cells_Cable%-A%-1_"), "The file names the selected cell and its ID")
  records[1].name = "Ячейка"
  assert(Export.path(storage.ui[1], nil, "png"):find("^production%-flow/cells_1_Nauvis_"), "A non-ASCII cell name falls back to its ID")
  storage.ui[1].cells.view = "map"
  UI.refresh(player, false, true)
  if storage.ui[1].cells.view == "map" then
    assert(not option("chart", "png").enabled and not option("graph", "csv").enabled, "The map has nothing to export")
  end
  do
    local rate_sources, coverage = Sampler.rate_sources, Sampler.coverage
    local last = math.floor(game.tick / 60) * 60
    records[1].since = last - 30 * 60
    Sampler.rate_sources = function(_, period)
      local first = last - period * 60
      return { { first = first, last = last, duration = period * 60, known = true,
        bin = { cell = { [1] = { ["copper-cable"] = { c = 45, n = 45 } } } } } }, first
    end
    Sampler.coverage = function() return 600 end
    open("cells", { cells = { mode = "measured", selected = 1 } })
    assert(parse(export_text("graph", "csv"))[1].recorded_seconds == "30")
    assert(json(export_text("graph", "json")).meta.recorded_seconds == 30)
    local recorded_caption = LOC({ "production-flow.ui-recorded", Sampler.duration(30), Sampler.duration(600) })
    assert(matic(export_text("chart", "sankeymatic")).comments[2]:find(recorded_caption, 1, true))
    clear(); click(option("chart", "png")); settle()
    assert(#shots == 1 and drawn[#drawn - 1].args.text:find(recorded_caption, 1, true))
    Sampler.rate_sources, Sampler.coverage = rate_sources, coverage
  end
  UI.close(player)
  storage.production_cells, storage.cell_units, storage.cell_shared_units = cells, units, shared

  local Transfers = TREQ("scripts.transfers")
  local platform_view = Transfers.platform_view
  local function cargo(name, count) return { pods = 2, count = count, items = { { name = name, count = count } } } end
  Transfers.platform_view = function(_, _, _, filters)
    local place = { surface = player.surface, name = "Nauvis" }
    if filters.view == "history" then
      return { platform = { name = "Hub" }, covered_seconds = 60, buckets = {
        { start_tick = 0, end_tick = 60, loaded = cargo("iron-plate", 100), unloaded = { items = {}, pods = 0 } } } }
    end
    local loading, unloading = cargo("iron-plate", 400), cargo("copper-plate", 50)
    loading.endpoint, unloading.endpoint = place, place
    return { platform = { name = "Hub" }, covered_seconds = 60, loading = { loading }, unloading = { unloading } }
  end
  local flow = parse(Csv.encode(Csv.platform(player, { period = 600, sidx = 1 }), {}))
  assert(#flow == 2 and flow[1].platform_name == "Hub" and flow[1].direction == "loaded" and flow[1].count == "400"
    and flow[2].id == "copper-plate" and flow[2].direction == "unloaded")
  Transfers.platform_view = platform_view
  do
    local force = player.force
    local ledger, platforms = storage.transfers, force.platforms
    local hub = { valid = true, index = 101 }
    local origin, destination = { id = "nauvis", surface = player.surface }, { id = "hub", surface = hub }
    force.platforms = { { valid = true, index = hub.index, name = "Hub", surface = hub } }
    -- Two visits within the same time bucket, with arrivals in both directions.
    storage.transfers = { first = 1, count = 3, recording_start = 0, dropped = {}, history = {
      { tick = 120, force = force, from = origin, to = destination, exchange_id = "visit-a", items = { ["iron-plate"] = 10 } },
      { tick = 130, force = force, from = destination, to = origin, exchange_id = "visit-a", items = { ["copper-plate"] = 5 } },
      { tick = 140, force = force, from = origin, to = destination, exchange_id = "visit-b", items = { ["iron-plate"] = 20 } },
    } }
    local now = game.tick
    game.tick = 600
    local filters = { view = "history", axis = "time", platform = hub.index }
    local function history()
      return parse(Csv.encode(Csv.platform(player, { period = 600, sidx = 1, transfers = filters }), {}))
    end
    local buckets, columns = history()
    assert(#buckets == 2 and buckets[1].count == "30" and buckets[1].exchange == nil and columns[4] == "start_tick")
    filters.axis = "events"
    local events = history()
    assert(#events == 3 and events[1].exchange == "visit-a:hub:nauvis" and events[2].exchange == events[1].exchange
      and events[3].exchange == "visit-b:hub:nauvis")
    assert(events[1].start_tick == "120" and events[1].end_tick == "130" and events[1].count == "10"
      and events[2].direction == "unloaded" and events[3].count == "20")
    filters.exchange = events[1].exchange
    local selected = history()
    assert(#selected == 2 and selected[1].exchange == filters.exchange and selected[2].exchange == filters.exchange)
    filters.from, filters.to = "another-origin", "nauvis"
    local filtered = history()
    assert(#filtered == 1 and filtered[1].direction == "unloaded" and filtered[1].id == "copper-plate")
    game.tick, storage.transfers, force.platforms = now, ledger, platforms
  end
  local shipments = parse(Csv.encode(Csv.shipments({ seconds = 60, records = {
    { key = "7", method = "rocket", direction = "out", status = "done", tick = 10, arrival_tick = 40, sent = { { name = "iron-plate", count = 5 }, { name = "iron-plate", count = 2 } },
      received = { { name = "iron-plate", count = 6 } } },
    { key = "8", method = "rocket", direction = "out", status = "sent", tick = 20, sent = { { name = "copper-plate", quality = "rare", count = 1 } } },
  } }, { period = 600, sidx = 1 }), {}))
  assert(#shipments == 2 and shipments[1].sent == "7" and shipments[1].received == "6", "Stacks of one item share a row")
  assert(shipments[2].received == "" and shipments[2].quality == "rare", "An unobserved side stays empty")

  UI.close(player)
  Export.cancel_all()
  Sampler.rates, Sampler.history_sources = saved.rates, saved.sources
  game.take_screenshot, helpers.write_file, rendering.draw_sprite = saved.shot, saved.write, saved.sprite
  helpers.table_to_json = table_to_json
  rendering.draw_rectangle, rendering.draw_polygon, rendering.draw_text = saved.rect, saved.polygon, saved.text
  rendering.get_object_by_id = get_render
  player.print, player.request_translations, player.connected = saved.print, saved.request, saved.connected
  settings.startup["ssk-chart-renderer"].value = saved.renderer
  player.surface.valid = surface_valid
  game.tick, storage.ui[1], WRITES = saved.tick, saved.ui, saved.writes
  storage.export_save_names = saved.save_names
  storage.export_watermarks, storage.export_png_themes = saved.watermarks, saved.themes
  print("EXPORT PASS: CSV, JSON and SankeyMATIC text, file names, image limits, drawing lifecycle, player targeting and flyout")
end
