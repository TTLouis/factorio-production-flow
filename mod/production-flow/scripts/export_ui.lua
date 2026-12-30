-- The Export flyout under the window's title bar. It is part of the window, so
-- it moves and closes with it. The file name is reset when the flyout closes.
local Loc = require("scripts.locale")
local Export = require("scripts.export")

local UI = {}
UI.NAME = "ssk_export"
UI.COPY_NAME = "ssk_export_copy"
UI.STYLES = Export.STYLES
local WIDTH, ROW_H, ROW_GAP, STATUS_H = 600, 28, 8, 56
local BUTTON_W, BUTTON_GAP = 120, 8
-- The vertical frame puts 4 px between its children.
local FRAME_GAP = 4

local CAPTIONS = { png = Loc("export-png"), sankeymatic = Loc("export-sankeymatic"), csv = Loc("export-csv"), json = Loc("export-json") }
local HELP = { png = Loc("export-png-help"), sankeymatic = Loc("export-sankeymatic-help"), csv = Loc("export-csv-help"),
  json = Loc("export-json-help") }

local STYLE_CAPTIONS = { compact = Loc("export-style-compact"), cards = Loc("export-style-cards"), tier_legend = Loc("export-style-tier-legend") }

local function signature(options)
  local parts = {}
  for _, row in ipairs(options) do parts[#parts + 1] = row.source .. (row.enabled and "+" or "-") end
  return table.concat(parts, ",")
end

local function toggle_button(window)
  return window.ssk_window_bar and window.ssk_window_bar.ssk_export_button
end

function UI.is_open(window) return window ~= nil and window[UI.NAME] ~= nil end

function UI.close(window, player)
  if not UI.is_open(window) then return false end
  Export.cancel_copy(player.index)
  local panel = window[UI.NAME]
  if panel.tags.compact then window.ssk_inner.visible = true end
  panel.destroy()
  local button = toggle_button(window)
  if button then button.toggled = false end
  return true
end

local function save_label(index)
  return storage.export_save_names and storage.export_save_names[index] or ""
end

function UI.on_player_removed(index)
  if storage.export_save_names then storage.export_save_names[index] = nil end
  Export.set_png_style(index, nil)
  Export.set_png_theme(index, nil)
  Export.set_watermark(index, true, "")
end

local function fields(panel)
  local entries = panel.inner.names
  return entries.save_label.field, entries.file_name.field
end

local function custom_name(panel, file)
  if file.text ~= panel.tags.suggested then return file.text end
end

local function add_field(entries, name, caption, value, tooltip, width)
  entries.add { type = "label", caption = caption, tooltip = tooltip }.style.width = 136
  local row = entries.add { type = "flow", name = name, direction = "horizontal" }
  row.style.vertical_align = "center"
  local field = row.add { type = "textfield", name = "field", text = value, tooltip = tooltip }
  field.style.width, field.style.height = width, ROW_H
  return row, field
end

local function png_availability(options)
  for _, row in ipairs(options) do
    for _, format in ipairs(row.formats) do
      if format == "png" then return row.enabled, row.reason end
    end
  end
  return false, Loc("export-no-chart")
end

local function selected_index(ids, value)
  for i, id in ipairs(ids) do
    if id == value then return i end
  end
  return 1
end

-- Keep the PNG controls visible even when the current view has no chart.
local function add_picker(entries, kind, ids, value, items, width, enabled, reason)
  local tooltip = enabled and Loc(kind == "theme" and "export-theme-help" or "export-style-help") or reason
  entries.add { type = "label", caption = Loc(kind == "theme" and "export-theme" or "export-style"), tooltip = tooltip }.style.width = 136
  local picker = entries.add { type = "drop-down", name = "png_" .. kind, items = items,
    selected_index = selected_index(ids, value), enabled = enabled, tooltip = tooltip,
    tags = { ssk_ui = "export_png_" .. kind } }
  picker.style.width, picker.style.height = width, ROW_H
end

local THEME_CAPTIONS = {
  dark = Loc("export-theme-dark"), light = Loc("export-theme-light"), print = Loc("export-theme-print"),
  blueprint = Loc("export-theme-blueprint"),
  oled = Loc("export-theme-oled"), industrial = Loc("export-theme-industrial"), slate = Loc("export-theme-slate"),
}
local style_items, theme_items = {}, {}
for i, id in ipairs(UI.STYLES) do style_items[i] = STYLE_CAPTIONS[id] end
for i, id in ipairs(Export.THEMES) do theme_items[i] = THEME_CAPTIONS[id] end

local function add_watermark(entries, index, width)
  local enabled, text = Export.watermark(index)
  local toggle = entries.add { type = "checkbox", name = "watermark_toggle", state = enabled, caption = Loc("export-watermark"),
    tooltip = Loc("export-watermark-help"), tags = { ssk_ui = "export_watermark_toggle" } }
  toggle.style.width = 136
  local field = entries.add { type = "textfield", name = "watermark_text", text = text, enabled = enabled,
    tooltip = Loc("export-watermark-text-help"), tags = { ssk_ui = "export_watermark_text" } }
  field.style.width, field.style.height = width, ROW_H
end

local function icon(parent, sprite, tooltip, tags, enabled)
  local button = parent.add { type = "sprite-button", style = "tool_button", sprite = sprite, tooltip = tooltip,
    tags = tags, enabled = enabled }
  button.style.width, button.style.height = ROW_H, ROW_H
end

local function folder_caption()
  return Loc("export-folder", Loc.join("script-output/", Export.FOLDER))
end

function UI.open(window, us, player, custom)
  UI.close(window, player)
  local window_w, window_h = window.style.minimal_width, window.style.minimal_height
  local width = math.min(WIDTH, window_w - 24)
  local compact = width < WIDTH
  -- Reserve space for the frames and, in the compact panel, the scrollbar.
  local content_w = width - 48
  local field_w = math.min(372, content_w - 136 - 8 - ROW_H - FRAME_GAP)
  local options = Export.options(us)
  local label = save_label(player.index)
  local suggested = Export.suggested_name(us, label)
  local panel = window.add { type = "frame", name = UI.NAME, direction = "vertical",
    tags = { signature = signature(options), suggested = suggested, compact = compact } }
  panel.style.bottom_padding = compact and 8 or 16
  local title = panel.add { type = "flow", direction = "horizontal" }
  title.style.vertical_align, title.style.height, title.style.bottom_margin = "center", 24, compact and 4 or 8
  title.add { type = "label", caption = Loc("export-title"), style = "frame_title", ignored_by_interaction = true }
  title.add { type = "empty-widget", ignored_by_interaction = true }.style.horizontally_stretchable = true
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tooltip = Loc("export-close"),
    tags = { ssk_ui = "export" } }
  local inner
  if compact then
    inner = panel.add { type = "scroll-pane", name = "inner", style = "scroll_pane_in_shallow_frame",
      direction = "vertical", horizontal_scroll_policy = "never", vertical_scroll_policy = "auto-and-reserve-space" }
    inner.style.padding = FRAME_GAP
  else
    inner = panel.add { type = "frame", name = "inner", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  end
  inner.style.horizontally_stretchable = true
  local entries = inner.add { type = "table", name = "names", column_count = 2 }
  entries.style.horizontal_spacing = 8
  entries.style.vertical_spacing, entries.style.bottom_margin = compact and 0 or 4, compact and 4 or 8
  local _, label_field = add_field(entries, "save_label", Loc("export-save-label"), label, Loc("export-save-label-help"), field_w)
  label_field.tags = { ssk_ui = "export_save_label" }
  local file_row = add_field(entries, "file_name", Loc("export-file-name"), custom or suggested, Loc("export-file-name-help"), field_w)
  icon(file_row, "utility/reset", Loc("export-file-name-reset"), { ssk_ui = "export_reset" })
  local png_enabled, png_reason = png_availability(options)
  add_picker(entries, "style", UI.STYLES, Export.png_style(player.index), style_items, field_w, png_enabled, png_reason)
  add_picker(entries, "theme", Export.THEMES, Export.png_theme(player.index), theme_items, field_w, png_enabled, png_reason)
  add_watermark(entries, player.index, field_w)
  local rows = inner.add { type = "table", name = "rows", column_count = compact and 1 or 3 }
  rows.style.vertical_spacing, rows.style.horizontal_spacing = ROW_GAP, BUTTON_GAP
  for _, row in ipairs(options) do
    local group = compact and rows.add { type = "flow", direction = "vertical" } or rows
    local caption = group.add { type = "label", caption = row.label }
    caption.style.horizontally_stretchable = true
    caption.style.single_line = true
    if compact then
      caption.style.width = content_w
      group = group.add { type = "flow", direction = "horizontal" }
      group.style.horizontal_spacing = BUTTON_GAP
    end
    for _, format in ipairs(row.formats) do
      local actions = group.add { type = "flow", direction = "horizontal" }
      actions.style.vertical_align = "center"
      local button = actions.add { type = "button", style = "green_button", enabled = row.enabled, caption = CAPTIONS[format],
        tooltip = row.enabled and HELP[format] or row.reason,
        tags = { ssk_ui = "export_file", source = row.source, format = format } }
      button.style.width, button.style.height = BUTTON_W, ROW_H
      if format == "png" then
        actions.add { type = "empty-widget", ignored_by_interaction = true }.style.width = ROW_H
      else
        icon(actions, "utility/copy", row.enabled and Loc("export-copy-help", CAPTIONS[format]) or row.reason,
          { ssk_ui = "export_copy", source = row.source, format = format }, row.enabled)
      end
    end
  end
  local status = inner.add { type = "label", name = "status", style = "grey_label", caption = folder_caption() }
  status.style.single_line = false
  status.style.top_margin, status.style.width = 8, content_w
  if not compact then status.style.height = STATUS_H end
  local names_height = 5 * ROW_H + 4 * 4 + 8 + FRAME_GAP
  local height = 4 + 24 + 8 + 4 + 24 + names_height + #options * ROW_H + (#options - 1) * ROW_GAP + 8 + STATUS_H + 16
  if compact then
    height = math.min(window_h - 48, height + #options * 24)
    inner.style.height = height - 48
    -- Give the scrollable flyout the tab body's space on short windows.
    window.ssk_inner.visible = false
    panel.style.left_margin, panel.style.top_margin, panel.style.bottom_margin = 0, 0, 0
  else
    -- Overlay the full-size window below the title bar, near the Export button.
    local top = -(window_h - 24 - 24 - FRAME_GAP) + 8
    panel.style.left_margin = math.max(0, window_w - 24 - width - 32)
    panel.style.top_margin, panel.style.bottom_margin = top, -(top + height + FRAME_GAP)
  end
  panel.style.width, panel.style.height = width, height
  local button = toggle_button(window)
  if button then button.toggled = true end
end

-- A refresh can change what the open view offers, such as Balance's Flow or History.
function UI.sync(window, us, player)
  if not UI.is_open(window) then return end
  local panel = window[UI.NAME]
  local _, file = fields(panel)
  local picker = panel.inner.names.png_theme
  local tag = panel.tags
  local suggested = Export.suggested_name(us, save_label(player.index))
  local custom = custom_name(panel, file)
  if not picker or tag.signature ~= signature(Export.options(us)) then
    UI.open(window, us, player, custom ~= "" and custom or nil)
  elseif tag.suggested ~= suggested then
    if not custom or custom == "" then file.text = suggested end
    tag.suggested = suggested
    panel.tags = tag
  end
  if picker and picker.valid then
    local selected = selected_index(Export.THEMES, Export.png_theme(player.index))
    if picker.selected_index ~= selected then picker.selected_index = selected end
  end
end

function UI.reset(window)
  if not UI.is_open(window) then return end
  local panel = window[UI.NAME]
  local _, file = fields(panel)
  file.text = panel.tags.suggested
end

function UI.on_text_changed(window, us, player, element)
  if not UI.is_open(window) or not (element and element.valid) then return false end
  local action = element.tags.ssk_ui
  if action == "export_watermark_text" and element.enabled then
    local enabled = Export.watermark(player.index)
    Export.set_watermark(player.index, enabled, element.text)
    return true
  end
  if action ~= "export_save_label" then return false end
  storage.export_save_names = storage.export_save_names or {}
  storage.export_save_names[player.index] = element.text ~= "" and element.text or nil
  UI.sync(window, us, player)
  return true
end

function UI.on_checked(player, element)
  if not (element and element.valid and element.tags.ssk_ui == "export_watermark_toggle") then return false end
  local _, text = Export.watermark(player.index)
  Export.set_watermark(player.index, element.state, text)
  element.parent.watermark_text.enabled = element.state
  return true
end

function UI.on_selection(player, element)
  local action = element.tags.ssk_ui
  if action == "export_png_theme" then
    local theme = Export.THEMES[element.selected_index]
    if element.enabled and theme then Export.set_png_theme(player.index, theme) end
  elseif action == "export_png_style" then
    local style = UI.STYLES[element.selected_index]
    if style then Export.set_png_style(player.index, style) end
  else
    return false
  end
  return true
end

function UI.names(window, index)
  local custom
  if UI.is_open(window) then
    local panel = window[UI.NAME]
    local _, file = fields(panel)
    custom = custom_name(panel, file)
  end
  return { label = save_label(index), custom = custom }
end

local function set_status(player, caption)
  local window = player.gui.screen.ssk_main
  if UI.is_open(window) then window[UI.NAME].inner.status.caption = caption end
end

function UI.working(player, copy)
  if Export.pending(player.index) then set_status(player, copy and Loc("export-copy-working") or Loc("export-working")) end
end

function UI.close_copy(player, restore)
  local dialog = player.gui.screen[UI.COPY_NAME]
  if not dialog then return false end
  dialog.destroy()
  if restore then player.opened = restore end
  return true
end

local function show_copy(player, format, text)
  local window = player.gui.screen.ssk_main
  if not window or window.visible == false or not UI.is_open(window) then return end
  UI.close_copy(player)
  set_status(player, folder_caption())
  local frame = player.gui.screen.add { type = "frame", name = UI.COPY_NAME, direction = "vertical" }
  local resolution, scale = player.display_resolution, player.display_scale
  local width = math.min(760, math.floor(resolution.width / scale) - 32)
  frame.style.width = width
  local title = frame.add { type = "flow", name = "title", direction = "horizontal" }
  title.drag_target, title.style.vertical_align = frame, "center"
  title.add { type = "label", style = "frame_title", caption = Loc("export-copy-title", CAPTIONS[format]), ignored_by_interaction = true }
  local space = title.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  space.style.horizontally_stretchable, space.style.height = true, 24
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tooltip = Loc("export-close"),
    tags = { ssk_ui = "export_copy_close" } }
  local inner = frame.add { type = "frame", name = "inner", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  inner.add { type = "label", style = "grey_label", caption = Loc("export-copy-hint") }
  local box = inner.add { type = "text-box", name = "contents", text = text }
  box.style.width = width - 48
  box.style.height = math.min(320, math.floor(resolution.height / scale) - 144)
  box.read_only, box.word_wrap = true, false
  frame.auto_center = true
  player.opened = frame
  box.focus()
  box.select_all()
end

-- The window can cover the chat line, so the flyout repeats it.
Export.on_message = set_status
Export.on_copy = show_copy

return UI
