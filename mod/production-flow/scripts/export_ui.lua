-- The Export flyout under the window's title bar. It is part of the window, so
-- it moves and closes with it. Only the save label persists between openings.
local Loc = require("scripts.locale")
local Export = require("scripts.export")

local UI = {}
UI.NAME = "ssk_export"
UI.COPY_NAME = "ssk_export_copy"
local WIDTH, ROW_H, ROW_GAP, STATUS_H = 600, 28, 8, 56
local BUTTON_W, BUTTON_GAP = 120, 8
-- The vertical frame puts 4 px between its children.
local FRAME_GAP = 4

local CAPTIONS = { png = Loc("export-png"), sankeymatic = Loc("export-sankeymatic"), csv = Loc("export-csv"), json = Loc("export-json") }
local HELP = { png = Loc("export-png-help"), sankeymatic = Loc("export-sankeymatic-help"), csv = Loc("export-csv-help"),
  json = Loc("export-json-help") }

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
  window[UI.NAME].destroy()
  local button = toggle_button(window)
  if button then button.toggled = false end
  return true
end

local function save_label(index)
  return storage.export_save_names and storage.export_save_names[index] or ""
end

function UI.on_player_removed(index)
  if storage.export_save_names then storage.export_save_names[index] = nil end
end

local function fields(panel)
  local entries = panel.inner.names
  return entries.save_label.field, entries.file_name.field
end

local function custom_name(panel, file)
  if file.text ~= panel.tags.suggested then return file.text end
end

local function add_field(entries, name, caption, value, tooltip)
  entries.add { type = "label", caption = caption }.style.width = 136
  local row = entries.add { type = "flow", name = name, direction = "horizontal" }
  row.style.vertical_align = "center"
  local field = row.add { type = "textfield", name = "field", text = value, tooltip = tooltip }
  field.style.width, field.style.height = 372, ROW_H
  return row, field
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
  local options = Export.options(us)
  local label = save_label(player.index)
  local suggested = Export.suggested_name(us, label)
  local panel = window.add { type = "frame", name = UI.NAME, direction = "vertical",
    tags = { signature = signature(options), suggested = suggested } }
  panel.style.bottom_padding = 16
  local title = panel.add { type = "flow", direction = "horizontal" }
  title.style.vertical_align, title.style.height, title.style.bottom_margin = "center", 24, 8
  title.add { type = "label", caption = Loc("export-title"), style = "frame_title", ignored_by_interaction = true }
  title.add { type = "empty-widget", ignored_by_interaction = true }.style.horizontally_stretchable = true
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tooltip = Loc("export-close"),
    tags = { ssk_ui = "export" } }
  local inner = panel.add { type = "frame", name = "inner", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  local entries = inner.add { type = "table", name = "names", column_count = 2 }
  entries.style.horizontal_spacing, entries.style.vertical_spacing, entries.style.bottom_margin = 8, 4, 8
  local _, label_field = add_field(entries, "save_label", Loc("export-save-label"), label, Loc("export-save-label-help"))
  label_field.tags = { ssk_ui = "export_save_label" }
  local file_row = add_field(entries, "file_name", Loc("export-file-name"), custom or suggested, Loc("export-file-name-help"))
  icon(file_row, "utility/reset", Loc("export-file-name-reset"), { ssk_ui = "export_reset" })
  local rows = inner.add { type = "table", name = "rows", column_count = 3 }
  rows.style.vertical_spacing, rows.style.horizontal_spacing = ROW_GAP, BUTTON_GAP
  for _, row in ipairs(options) do
    local caption = rows.add { type = "label", caption = row.label }
    caption.style.horizontally_stretchable = true
    caption.style.single_line = true
    for _, format in ipairs(row.formats) do
      local actions = rows.add { type = "flow", direction = "horizontal" }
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
  status.style.top_margin, status.style.height, status.style.width = 8, STATUS_H, WIDTH - 48
  local names_height = 2 * ROW_H + 4 + 8 + FRAME_GAP
  local height = 4 + 24 + 8 + 4 + 24 + names_height + #options * ROW_H + (#options - 1) * ROW_GAP + 8 + STATUS_H + 16
  panel.style.width, panel.style.height = WIDTH, height
  -- Lay the panel over the window's content, below the title bar, with its
  -- right edge near the button that opened it.
  local window_w, window_h = window.style.minimal_width, window.style.minimal_height
  local top = -(window_h - 24 - 24 - FRAME_GAP) + 8
  panel.style.left_margin = math.max(0, window_w - 24 - WIDTH - 32)
  panel.style.top_margin, panel.style.bottom_margin = top, -(top + height + FRAME_GAP)
  local button = toggle_button(window)
  if button then button.toggled = true end
end

-- A refresh can change what the open view offers, such as Balance's Flow or History.
function UI.sync(window, us, player)
  if not UI.is_open(window) then return end
  local panel = window[UI.NAME]
  local _, file = fields(panel)
  local tag = panel.tags
  local suggested = Export.suggested_name(us, save_label(player.index))
  local custom = custom_name(panel, file)
  if tag.signature ~= signature(Export.options(us)) then
    UI.open(window, us, player, custom ~= "" and custom or nil)
  elseif tag.suggested ~= suggested then
    if not custom or custom == "" then file.text = suggested end
    tag.suggested = suggested
    panel.tags = tag
  end
end

function UI.reset(window)
  if not UI.is_open(window) then return end
  local panel = window[UI.NAME]
  local _, file = fields(panel)
  file.text = panel.tags.suggested
end

function UI.on_text_changed(window, us, player, element)
  if not UI.is_open(window) or element.tags.ssk_ui ~= "export_save_label" then return false end
  storage.export_save_names = storage.export_save_names or {}
  storage.export_save_names[player.index] = element.text ~= "" and element.text or nil
  UI.sync(window, us, player)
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
