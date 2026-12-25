-- The Export flyout under the window's title bar. It is part of the window, so
-- it moves and closes with it. Its presence is its only state.
local Loc = require("scripts.locale")
local Export = require("scripts.export")

local UI = {}
UI.NAME = "ssk_export"
local WIDTH, ROW_H, ROW_GAP, STATUS_H = 480, 28, 8, 64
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

function UI.close(window)
  if not UI.is_open(window) then return false end
  window[UI.NAME].destroy()
  local button = toggle_button(window)
  if button then button.toggled = false end
  return true
end

function UI.open(window, us)
  UI.close(window)
  local options = Export.options(us)
  local panel = window.add { type = "frame", name = UI.NAME, direction = "vertical", tags = { signature = signature(options) } }
  panel.style.bottom_padding = 16
  local title = panel.add { type = "flow", direction = "horizontal" }
  title.style.vertical_align, title.style.height, title.style.bottom_margin = "center", 24, 8
  title.add { type = "label", caption = Loc("export-title"), style = "frame_title", ignored_by_interaction = true }
  title.add { type = "empty-widget", ignored_by_interaction = true }.style.horizontally_stretchable = true
  title.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tooltip = Loc("export-close"),
    tags = { ssk_ui = "export" } }
  local inner = panel.add { type = "frame", name = "inner", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  inner.style.horizontally_stretchable = true
  local rows = inner.add { type = "table", name = "rows", column_count = 3 }
  rows.style.vertical_spacing, rows.style.horizontal_spacing = ROW_GAP, BUTTON_GAP
  for _, row in ipairs(options) do
    local caption = rows.add { type = "label", caption = row.label }
    caption.style.horizontally_stretchable = true
    caption.style.single_line = true
    for _, format in ipairs(row.formats) do
      local button = rows.add { type = "button", style = "green_button", enabled = row.enabled, caption = CAPTIONS[format],
        tooltip = row.enabled and HELP[format] or row.reason,
        tags = { ssk_ui = "export_file", source = row.source, format = format } }
      button.style.width, button.style.height = BUTTON_W, ROW_H
    end
  end
  local status = inner.add { type = "label", name = "status", style = "grey_label",
    caption = Loc("export-folder", Loc.join("script-output/", Export.FOLDER)) }
  status.style.single_line = false
  status.style.top_margin, status.style.height, status.style.width = 8, STATUS_H, WIDTH - 48
  local height = 4 + 24 + 8 + 4 + 24 + #options * ROW_H + (#options - 1) * ROW_GAP + 8 + STATUS_H + 16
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
function UI.sync(window, us)
  if UI.is_open(window) and window[UI.NAME].tags.signature ~= signature(Export.options(us)) then UI.open(window, us) end
end

local function set_status(player, caption)
  local window = player.gui.screen.ssk_main
  if UI.is_open(window) then window[UI.NAME].inner.status.caption = caption end
end

function UI.working(player)
  if Export.pending(player.index) then set_status(player, Loc("export-working")) end
end

-- The window can cover the chat line, so the flyout repeats it.
Export.on_message = set_status

return UI
