-- Color contracts and finished drawing operations, using the export UI fixture.
return function(layout, chart, assert_saved)
  local Themes, palette = TREQ("shared.export_themes"), TREQ("shared.palette")
  local Scene, Cards = TREQ("scripts.export_scene"), TREQ("scripts.export_cards")
  local Colors = TREQ("shared.plot_colors")

  local function rgba(c)
    local r, g, b, a = c.r or c[1], c.g or c[2], c.b or c[3], c.a or c[4] or 1
    for i = 1, 4 do
      local v = ({ r, g, b, a })[i]
      assert(type(v) == "number" and v >= 0 and v <= 1, "Invalid export color channel " .. i)
    end
    return r, g, b, a
  end
  local function packed(c) return { rgba(c) } end
  local function same(c, expected)
    assert(type(c) == "table")
    local actual, reference = packed(c), packed(expected)
    for i = 1, 4 do assert(actual[i] == reference[i], "Changed legacy color channel " .. i) end
  end
  local function luminance(c)
    local r, g, b = rgba(c)
    local function linear(v) return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
  end
  local function contrast(a, b)
    local x, y = luminance(a), luminance(b)
    return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
  end
  local function hex(r, g, b) return { r / 255, g / 255, b / 255 } end

  local dark = Themes.resolve()
  assert(dark.id == "dark" and dark == Themes.resolve("unknown"))
  for key, color in pairs({
    background = Colors.background, title = { 1, 1, 1 }, subtitle = { 0.75, 0.75, 0.75 },
    faint = { 0.6, 0.6, 0.6 }, watermark = { 0.6, 0.6, 0.6 }, lane_label = { 0.85, 0.85, 0.85 },
    slot = { 0.23, 0.23, 0.24 }, slot_edge = { 0.05, 0.05, 0.055 },
    card_border = hex(0x0d, 0x0c, 0x0e), card_bg = hex(0x29, 0x28, 0x2a), card_line = hex(0x3c, 0x3b, 0x3f),
    card_band = hex(0x30, 0x31, 0x34), card_shadow = hex(0x12, 0x12, 0x14), card_title = hex(0x18, 0x16, 0x14),
    card_text = { 1, 1, 1 }, card_soft = { 0.82, 0.82, 0.82 }, card_muted = { 0.62, 0.62, 0.62 },
    card_accent = hex(0x7d, 0xb4, 0xe8),
  }) do same(dark[key], color) end
  for index = 1, palette.count do
    local rgb, header, returning = palette.rgb(index), {}, {}
    for i, value in ipairs(rgb) do
      header[i] = (value * 0.4 + 255 * 0.6) / 255
      returning[i] = (value / 255 + 1) / 2
    end
    same(Themes.node_color(dark, index), palette.tint(index, 1))
    same(Themes.ribbon_color(dark, index), palette.tint(palette.muted(index)))
    same(Themes.return_color(dark, index), returning)
    same(Cards.header_color(index), header)
    same(Themes.lane_fill(dark, index), palette.tint(index, 0.10))
    same(Themes.lane_edge(dark, index), palette.tint(index, 0.35))
  end
  for _, alpha in ipairs(palette.stub_alpha) do same(Themes.stub_color(dark, alpha), palette.tint(palette.GREY, alpha)) end

  local function grid_count(scene, theme)
    local horizontal, vertical, chart_started = 0, 0, false
    for i = 2, #scene.shapes do
      local shape = scene.shapes[i]
      if shape.color == theme.grid_line then
        assert(not chart_started, "Drafting grid must be behind chart shapes")
        if shape.w == 1 then
          assert(shape.h == scene.h and shape.x >= scene.x and shape.x + 1 <= scene.x + scene.w)
          vertical = vertical + 1
        else
          assert(shape.h == 1 and shape.w == scene.w and shape.y >= scene.y and shape.y + 1 <= scene.y + scene.h)
          horizontal = horizontal + 1
        end
      else
        chart_started = true
      end
    end
    assert(horizontal > 0 and horizontal <= 80 and vertical > 0 and vertical <= 80)
    return horizontal, vertical
  end

  assert(table.concat(Themes.IDS, ",") == "dark,light,print,blueprint,oled,industrial,slate")
  assert(palette.NCAT == 24)
  local white = { 1, 1, 1 }
  local print_theme = Themes.resolve("print")
  same(print_theme.background, white)
  assert(print_theme.card_shadow == nil)
  assert(contrast(print_theme.faint, white) >= 4.5)
  for _, alpha in ipairs(palette.stub_alpha) do
    same(Themes.stub_color(print_theme, alpha), Themes.stub_color(Themes.resolve("light"), alpha))
  end
  local scene_count = 0
  for _, id in ipairs(Themes.IDS) do
    local theme = Themes.resolve(id)
    local canvas, cards, min_header = {}, {}, math.huge
    for i, key in ipairs({ "title", "subtitle", "watermark" }) do
      canvas[i] = contrast(theme[key], theme.background)
      assert(canvas[i] >= 4.5, id .. " " .. key .. " contrast: " .. canvas[i])
    end
    for i, key in ipairs({ "card_text", "card_soft", "card_accent" }) do
      cards[i] = math.min(contrast(theme[key], theme.card_bg), contrast(theme[key], theme.card_band))
      assert(cards[i] >= 4.5, id .. " " .. key .. " contrast: " .. cards[i])
    end
    local muted_bg, muted_band = contrast(theme.card_muted, theme.card_bg), contrast(theme.card_muted, theme.card_band)
    if id ~= "dark" then
      assert(muted_bg >= 4.5, id .. " muted card background contrast: " .. muted_bg)
      assert(muted_band >= 4.5, id .. " muted card band contrast: " .. muted_band)
    end
    for index = 1, palette.GREY do
      min_header = math.min(min_header, contrast(Cards.header_color(index, theme), theme.card_title))
    end
    assert(min_header >= (id == "print" and 10 or 7), id .. " card header contrast: " .. min_header)
    print(("EXPORT CONTRAST %s: canvas title %.4f, subtitle %.4f, watermark %.4f; card text %.4f, soft %.4f, accent %.4f, header %.4f, muted bg %.4f, muted band %.4f")
      :format(id, canvas[1], canvas[2], canvas[3], cards[1], cards[2], cards[3], min_header, muted_bg, muted_band))

    for _, style in ipairs(TREQ("scripts.export").STYLES) do
      local built = assert(Scene.build(layout, chart, "Export Title", "Export Subtitle", true, style, "Export Watermark", id))
      assert(built.theme == id)
      assert_saved(built, "export scene", {})
      local translated = {}
      for i, caption in ipairs(Scene.strings(built)) do translated[i] = LOC(caption) end
      local scene = Scene.finish(built, translated)
      assert(scene.theme == id and scene.w > 0 and scene.h > 0 and #scene.shapes > 1 and #scene.texts > 3)
      same(scene.shapes[1].color, id == "print" and white or theme.background)
      scene_count = scene_count + 1
      if id == "print" then
        local borders = 0
        for i, shape in ipairs(scene.shapes) do
          if shape.color == theme.card_border then
            borders = borders + 1
            local previous = scene.shapes[i - 1]
            assert(not (previous.x == shape.x + 2 and previous.y == shape.y + 2
              and previous.w == shape.w and previous.h == shape.h), "Print card drew a shadow")
          end
        end
        if style ~= "compact" then assert(borders > 0, "Print fixture needs card borders") end
      end
      for _, entry in ipairs(scene.shapes) do rgba(entry.color) end
      for _, entry in ipairs(scene.texts) do rgba(entry.color) end
      for i, key in ipairs({ "title", "subtitle", "watermark" }) do
        same(scene.texts[#scene.texts - 3 + i].color, theme[key])
      end
      if theme.grid_line then grid_count(scene, theme) end
    end
  end

  for _, id in ipairs({ "light", "print" }) do
    local cap = id == "print" and 0.42 or 0.46
    local theme = Themes.resolve(id)
    local total, min_ribbon, min_return, min_node = 0, math.huge, math.huge, math.huge
    for index = 1, palette.NCAT do
      local node = Themes.node_color(theme, index)
      local ribbon = Themes.ribbon_color(theme, index)
      local returning = Themes.return_color(theme, index)
      local ribbon_contrast = contrast(ribbon, theme.background)
      assert(ribbon_contrast >= 1.35, id .. " ribbon contrast for color " .. index .. ": " .. ribbon_contrast)
      assert(luminance(node) <= cap and luminance(node) < luminance(returning)
        and luminance(returning) < luminance(ribbon), id .. " flow hierarchy for color " .. index)
      min_ribbon = math.min(min_ribbon, ribbon_contrast)
      min_return = math.min(min_return, contrast(returning, theme.background))
      min_node = math.min(min_node, contrast(node, theme.background))
      total = total + luminance(ribbon)
    end
    local average = total / palette.NCAT
    assert(average >= 0.25, id .. " average ribbon luminance: " .. average)
    local red = Themes.ribbon_color(theme, palette.material("item/advanced-circuit"))
    local green = Themes.ribbon_color(theme, palette.material("item/electronic-circuit"))
    local copper = Themes.ribbon_color(theme, palette.material("item/copper-plate"))
    assert(red.r - red.g >= 0.22 and red.b > red.g, id .. " red lost its crimson hue")
    assert(green.g - green.r >= 0.18 and green.b > green.r, id .. " green lost its hue")
    assert(copper.r - copper.b >= 0.22 and copper.r > copper.g and copper.g > copper.b,
      id .. " copper lost its orange hue")
    print(("EXPORT FLOWS %s: average ribbon luminance %.4f; minimum canvas contrast ribbon %.4f, return %.4f, node %.4f")
      :format(id, average, min_ribbon, min_return, min_node))
  end

  -- Only one request arrives. Everything else must fit as a plain fallback,
  -- including nested captions, paired row labels/rates, and tier badges.
  local long = "se-extremely-long-untranslated-modded-name-" .. string.rep("wide-name-", 60)
  local missing = { "recipe-name." .. long }
  local missing_rate = { "", "99 · ", { "entity-name." .. long } }
  local title = { "export-fixture.header" }
  local partial = Scene.build(layout, chart, title, { "__1__ fallback", missing }, true, "tier_legend",
    { "production-flow.export-watermark-note", "Generated", missing })
  local expected_titles, badge_count = 0, 0
  for _, tier in ipairs(partial.contents.tiers) do
    for _, block in ipairs(tier.blocks) do
      block.title = { "production-flow.export-card-recipe", missing }
      block.rows = {
        { k = "item", name = missing, note = missing_rate, amount = "14 ×" },
        { k = "value", name = { "", "Row · ", missing }, note = missing_rate },
      }
      expected_titles = expected_titles + 1
    end
  end
  for _, tags in pairs(partial.contents.tags) do
    for _, tag in ipairs(tags) do tag.text = missing; badge_count = badge_count + 1 end
  end
  local state = Scene.begin_finish(partial, { [1] = "Translated header" })
  local result
  repeat result = Scene.finish_step(state, 11) until result
  assert(expected_titles > 0 and badge_count > 0)
  local checked = 0
  for _, card in ipairs(state.cards) do
    local rows, count = {}, 0
    for _, text in ipairs(result.texts) do
      if text.fitted and text.y > card.y and text.y < card.y + card.height and text.x > card.x and text.x < card.x + card.w then
        assert(type(text.text) == "string" and not text.text:find("recipe-name.", 1, true))
        local width = Scene.text_width(text.text, text.size)
        local left = text.align == "right" and text.x - width or text.x
        assert(left > card.x and left + width < card.x + card.w)
        rows[text.y] = rows[text.y] or {}
        table.insert(rows[text.y], { left = left, right = left + width })
        count = count + 1
      end
    end
    assert(count == 5, "Every card title, label and paired note is rendered")
    for _, row in pairs(rows) do
      if #row == 2 then
        table.sort(row, function(a, b) return a.left < b.left end)
        assert(row[2].left - row[1].right >= 8 - 1e-7)
      end
    end
    checked = checked + count
  end
  local badges = 0
  for _, rect in ipairs(result.shapes) do
    if rect.color == dark.slot_edge and rect.h == 14 then
      for _, text in ipairs(result.texts) do
        if text.align == "center" and text.x == rect.x + rect.w / 2 and text.y == rect.y + 7 then
          assert(type(text.text) == "string" and Scene.text_width(text.text, text.size) <= rect.w - 4 + 1e-7)
          badges = badges + 1
        end
      end
    end
  end
  assert(badges == badge_count)
  assert(result.texts[#result.texts - 2].text == "Translated header")
  assert(result.texts[#result.texts - 1].text:find("^se%-extremely"))
  assert(result.texts[#result.texts].text:find("^Generated"))
  print(("EXPORT PARTIAL TRANSLATION PASS: %d card captions, %d badges, at least 8 px between labels and rate notes"):format(checked, badges))

  local blueprint = Themes.resolve("blueprint")
  local huge = Scene.finish({ theme = blueprint.id, x0 = -100, y0 = -100, x1 = 120000, y1 = 120000,
    title = "Title", subtitle = "Subtitle", texts = {}, shapes = {} }, {})
  local horizontal, vertical = grid_count(huge, blueprint)
  assert(#huge.shapes == 1 + horizontal + vertical)
  assert(scene_count == 21)
  print(("EXPORT THEMES PASS: %d scenes; large blueprint grid %d horizontal and %d vertical lines"):format(scene_count, horizontal, vertical))
end
