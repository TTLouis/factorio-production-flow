local PowerFlow = require("scripts.cell_power_flow")
local Loc = require("scripts.locale")
-- Material selector using vanilla filter-group controls, ordered subgroup rows
-- and native item slots. Its searchable contents include only items and fluids.
local P = {}
local NAME = "ssk_material_picker"
-- Keep the native filter-frame side insets. The right inset becomes the
-- scrollbar rail when needed, rather than adding a second gutter beside it.
local COLUMNS, GROUP_COLUMNS, SLOT, SCROLLBAR, SIDE = 10, 6, 40, 12, 12
-- Mods can add any number of item groups: tabs wrap onto new rows and, past
-- MAX_TAB_ROWS, the tab area scrolls so the grid keeps its space. The grid takes
-- the remaining screen height, between MIN_ROWS and MAX_ROWS.
local MAX_TAB_ROWS, MIN_ROWS, MAX_ROWS, CHROME = 4, 4, 12, 200

-- Blueprint parameters and signal/miscellaneous categories are not production
-- materials. Apply the same rule to browsing, search and translation requests.
local EXCLUDED_GROUPS = { signals = true, other = true }
local open_catalogs = {}
local function selectable(proto)
  local group = proto.group or (proto.subgroup and proto.subgroup.group)
  return not proto.hidden and not proto.parameter
    and not EXCLUDED_GROUPS[group and group.name or "other"]
end

local function label(key)
  local kind, name = key:match("^(%a+)/(.+)$")
  local power = PowerFlow.port(key)
  if power then return Loc.join("[img=" .. power.sprite .. "] ", power.localised_name) end
  local proto = prototypes[kind] and prototypes[kind][name]
  return { "", Loc.join("[", kind, "=", name, "] "),
    proto and proto.localised_name or name:gsub("%-", " ") }
end

local function kinds_for(target)
  return target == "cell" and { "item", "fluid", "recipe" } or { "item", "fluid" }
end

local function valid_material(key)
  if type(key) ~= "string" then return false end
  local kind, name = key:match("^(%a+)/(.+)$")
  return (kind == "item" or kind == "fluid") and prototypes[kind] and prototypes[kind][name] ~= nil
end

local function valid_for(key, target)
  if type(key) ~= "string" then return false end
  local kind, name = key:match("^(%a+)/(.+)$")
  if target == "cell" and PowerFlow.port(key) then return true end
  if target == "cell" and kind == "recipe" then
    return prototypes.recipe and prototypes.recipe[name] ~= nil
  end
  return valid_material(key)
end

-- A mod configuration change can remove a material that was selected or saved
-- in the visit trail. Keep those obsolete keys out of native sprite controls.
function P.sanitize_state(s, allow_power)
  local function valid(key)
    return valid_material(key) or allow_power and PowerFlow.port(key) ~= nil
  end
  if not valid(s.focus) then s.focus = nil end
  if s.sel~=nil and type(s.sel)~="string" then s.sel=nil end
  if type(s.sel)=="string" then
    local base=s.sel:gsub("#.*$","")
    local kind,name=base:match("^(%a+)/(.+)$")
    -- Group/transport keys are view identities, rather than prototype names.
    if (kind=="item" or kind=="fluid" or kind=="recipe")
      and not (prototypes[kind] and prototypes[kind][name]) then s.sel=nil end
  end
  for key in pairs(s.earlier_focus_materials or {}) do
    if not valid_material(key) then s.earlier_focus_materials[key] = nil end
  end
  for _, field in ipairs({ "focus_hist", "focus_forward", "focus_trail_prefix" }) do
    local list = s[field]
    if type(list) == "table" then
      local kept = {}
      for _, key in ipairs(list) do
        if valid(key) then kept[#kept + 1] = key end
      end
      s[field] = kept
    end
  end
end

function P.update_button(button, key, target)
  if not valid_for(key, target) then key = nil end
  local power = key and PowerFlow.port(key)
  button.sprite = power and power.sprite or key or "utility/search"
  button.tags = { ssk_picker = "open", target = target, current = key or "" }
  if target == "cell" then
    button.tooltip = key and Loc("cells-display-item-current", label(key)) or Loc("cells-display-item-tip")
    return
  end
  button.tooltip = key and { "", label(key), Loc("material-picker-choose-an-item-or-fluid") } or Loc("material-picker-choose-an-item-or-fluid-2")
end

function P.button(row, key, target, name)
  local b = row.add { type = "sprite-button", name = name, style = "slot_button" }
  b.style.width, b.style.height = SLOT, SLOT
  P.update_button(b, key, target)
  return b
end

local function add_heading_caption(heading, index)
  local caption = heading.add { type = "label", name = "ssk_material_name", style = "caption_label", index = index }
  caption.style.maximal_width = 160
  caption.style.single_line = true
  return caption
end

function P.add_heading(row, width)
  local heading = row.add { type = "flow", name = "ssk_material_heading", direction = "horizontal", tags = { width = width } }
  heading.style.vertical_align = "center"
  heading.style.horizontal_spacing = 8
  heading.add { type = "label", name = "ssk_material_prompt", caption = Loc("material-picker-item-fluid") }
  P.button(heading, nil, "balance", "ssk_material_slot")
  if width >= 680 then add_heading_caption(heading) end
  return heading
end

local function heading_material(key)
  local power = PowerFlow.port(key)
  if power then return power.localised_name, key end
  local kind, name
  if key then kind, name = key:match("^([^/]+)/(.+)$") end
  local proto = kind and prototypes[kind] and prototypes[kind][name]
  return proto and proto.localised_name or name or Loc("history-no-material-selected"), proto and key
end

function P.update_heading(heading, key)
  local caption, material = heading_material(key)
  P.update_button(heading.ssk_material_slot, material, "balance")
  if heading.ssk_material_name then
    heading.ssk_material_name.caption = caption
    heading.ssk_material_name.tooltip = caption
  end
end

function P.update_balance_jump(heading, key, cell_id, cell_name, history, separate_actions, surface_scope)
  if not heading then return end
  local button = heading.ssk_jump_to_cells
  local show = type(cell_id) == "number" and (valid_material(key) or PowerFlow.port(key) ~= nil)
  if show and not button then
    button = heading.add { type = "sprite-button", name = "ssk_jump_to_cells", style = "tool_button",
      sprite = "utility/right_arrow", tooltip = Loc("balance-jump-to-cell") }
    button.style.width, button.style.height = 28, 28
  end
  if button then
    button.enabled, button.visible = show, show
    button.tags = show and { ssk_ui = "balance_jump_cells", key = key, cell_id = cell_id } or {}
  end
  local name, prompt = heading.ssk_material_name, heading.ssk_material_prompt
  local width, back = heading.tags.width or 0, heading.ssk_folded_back
  -- Reserve space for the material slot, arrow, and adjacent toolbar controls.
  local reserved = (separate_actions and 116 or history and 368 or 536) + (back and 36 or 0)
  local material = heading_material(key)
  if prompt then
    if surface_scope then
      local context = key and Loc.join(Loc("balance-surface-scope"), " · ", material) or Loc("balance-surface-scope")
      local context_width = math.max(44, math.min(180, math.floor((width - reserved) * 0.45)))
      prompt.caption, prompt.tooltip = context, Loc.join(context, "\n", Loc("balance-measured-inspector-help"))
      prompt.style.maximal_width, prompt.style.single_line = context_width, true
      prompt.style.horizontally_squashable = true
      reserved = reserved + context_width + 8
    else
      prompt.caption, prompt.tooltip = Loc("material-picker-item-fluid"), ""
      prompt.style.maximal_width, prompt.style.single_line = 180, true
      prompt.style.horizontally_squashable = false
    end
    prompt.visible = surface_scope == true or not show
  end
  if show then
    name = name or add_heading_caption(heading, button.get_index_in_parent())
    local identity = (cell_name and cell_name ~= "" and cell_name .. " " or "") .. "#" .. cell_id
    local caption = Loc("cells-node-name", identity)
    name.caption, name.visible = caption, true
    name.tooltip = Loc.join(caption, "\n", material)
    name.style.maximal_width = math.max(24, math.min(440, width - reserved))
    name.style.horizontally_squashable = true
    heading.style.horizontally_squashable = true
    button.tooltip = Loc.join(Loc("balance-jump-to-cell"), "\n", caption)
  elseif name then
    if width >= 680 then
      local caption = heading_material(key or heading.ssk_material_slot.tags.current)
      name.caption, name.tooltip = caption, caption
      name.visible = not surface_scope
      name.style.maximal_width = back and 124 or 160
      name.style.horizontally_squashable = false
    else
      name.destroy()
    end
  end
  if not show then heading.style.horizontally_squashable = surface_scope == true end
end

-- Per-player serialized state: locale identifies the translation cache, names maps
-- typed material keys to translated text, and pending maps translation IDs to keys.
-- A locale change replaces both maps; GUI selection remains in the frame tags.
local function state(player)
  storage.material_picker = storage.material_picker or {}
  local s = storage.material_picker[player.index]
  if not s or s.locale ~= player.locale then
    s = { locale = player.locale, names = {}, pending = {} }
    storage.material_picker[player.index] = s
  end
  return s
end

local function fit(player, f, group_count, material_rows)
  local inner = f.ssk_material_inner
  local tab_rows = math.max(1, math.ceil(group_count / GROUP_COLUMNS))
  local shown = math.min(tab_rows, MAX_TAB_ROWS)
  local screen = math.floor(player.display_resolution.height / player.display_scale)
  -- Keep the content width fixed, like vanilla logistics sections. The deep
  -- slot pane adds its scrollbar outside the grid only while it is needed.
  local width = COLUMNS * SLOT + 2 * SIDE
  local tab_width = width - (tab_rows > MAX_TAB_ROWS and SCROLLBAR or 0)
  local tab_size = math.floor(tab_width / GROUP_COLUMNS)
  local rows = math.max(MIN_ROWS, math.min(MAX_ROWS, math.floor((screen - CHROME - shown * tab_size) / SLOT)))
  inner.ssk_group_scroll.style.width, inner.ssk_group_scroll.style.height = width, shown * tab_size
  local spare = tab_width - GROUP_COLUMNS * tab_size
  local tabs = inner.ssk_group_scroll.ssk_groups
  tabs.style.left_margin, tabs.style.right_margin = math.floor(spare / 2), math.ceil(spare / 2)
  local slots = inner.ssk_slot_frame
  slots.style.left_padding = SIDE
  slots.style.right_padding = material_rows > rows and 0 or SIDE
  slots.style.width = width
  slots.ssk_slot_scroll.style.height = rows * SLOT
  return tab_size
end

local function matches_query(query, display, name)
  return query == "" or Loc.search_lower(display):find(query, 1, true)
    or name:lower():gsub("%-", " "):find(query, 1, true)
end

-- Entries are transient tables: key is the typed item/fluid key, name and kind
-- identify the prototype, group selects a tab, subgroup marks row boundaries,
-- and sort is the complete group/subgroup/prototype ordering key.
-- Groups and total cover all selectable prototypes, even while searching;
-- entries and matched_groups cover only the current text query.
local function collect_catalog(allowed, target, current)
  local entries, groups, total = {}, {}, 0
  local seen_names = {}
  for _, kind in ipairs(kinds_for(target)) do
    for name, proto in pairs(prototypes[kind] or {}) do
      local key = Loc.join(kind, "/", name)
      local duplicate_recipe = kind == "recipe" and seen_names[name] and key ~= current
      if not duplicate_recipe and (not allowed or allowed[key]) and selectable(proto) then
        if kind ~= "recipe" then seen_names[name] = true end
        local group = kind == "fluid" and { name = "fluids", order = "zzzz", localised_name = { "item-group-name.fluids" } }
          or proto.group or (proto.subgroup and proto.subgroup.group)
          or { name = "other", order = "z", localised_name = Loc("material-picker-other") }
        total = total + 1
        local subgroup = proto.subgroup or { name = kind, order = "" }
        groups[group.name] = group
        local name_lower = name:lower()
        entries[#entries + 1] = { key = key, name = name, kind = kind, group = group.name,
          subgroup = Loc.join(group.name, "/", subgroup.name),
          name_search = name_lower:gsub("%-", " "),
          tooltip = label(key),
          elem_tooltip = { type = kind, name = name },
          sort = Loc.join((group.order or ""), "\t", group.name, "\t", (subgroup.order or ""), "\t", subgroup.name, "\t", (proto.order or ""), "\t", name, "\t", kind) }
      end
    end
  end
  table.sort(entries, function(a, b) return a.sort < b.sort end)
  local group_list = {}
  for _, group in pairs(groups) do group_list[#group_list + 1] = group end
  table.sort(group_list, function(a, b)
    if (a.order or "") ~= (b.order or "") then return (a.order or "") < (b.order or "") end
    return a.name < b.name
  end)
  return { entries = entries, groups = groups, group_list = group_list, total = total }
end

local function filter_entries(catalog, picker_state, query)
  local entries, matched_groups = {}, {}
  local names = picker_state.names
  for _, entry in ipairs(catalog.entries) do
    local display = names[entry.key]
    if query == "" or entry.name_search:find(query, 1, true)
      or (display and Loc.search_lower(display):find(query, 1, true)) then
      matched_groups[entry.group] = true
      entries[#entries + 1] = entry
    end
  end
  return entries, matched_groups
end

-- Search spans every group without changing the remembered browsing tab.
local function filter_group(frame, query, entries, groups, group_list, chosen_group)
  if query ~= "" then return entries, chosen_group end
  if not chosen_group or chosen_group == "" or not groups[chosen_group] then
    chosen_group = group_list[1] and group_list[1].name or ""
    local tags = frame.tags; tags.group = chosen_group; frame.tags = tags
  end
  local visible = {}
  for _, entry in ipairs(entries) do if entry.group == chosen_group then visible[#visible + 1] = entry end end
  entries = visible
  return entries, chosen_group
end

local function render_materials(frame, entries, total)
  local grid = frame.ssk_material_inner.ssk_slot_frame.ssk_slot_scroll.ssk_results
  local keys = {}
  local current = frame.tags.current or ""
  for i, entry in ipairs(entries) do keys[i] = entry.key end
  local sig = current .. "\n" .. total .. "\n" .. table.concat(keys, "\n")
  local prev = grid.tags
  if prev and prev._sig == sig and prev._rows ~= nil and (#entries == 0 or #grid.children > 0) then
    return grid, keys, prev._rows
  end
  grid.clear()
  local last_subgroup, occupied = nil, 0
  local columns = grid.column_count
  for _, entry in ipairs(entries) do
    if last_subgroup and entry.subgroup ~= last_subgroup then
      while occupied % columns ~= 0 do
        local gap = grid.add { type = "empty-widget" }
        gap.style.width, gap.style.height = SLOT, SLOT
        occupied = occupied + 1
      end
    end
    grid.add { type = "sprite-button", style = "slot_button", sprite = entry.key,
      toggled = entry.key == current, tooltip = entry.tooltip,
      elem_tooltip = entry.elem_tooltip,
      tags = { ssk_picker = "pick", key = entry.key } }
    occupied, last_subgroup = occupied + 1, entry.subgroup
  end
  local material_rows = math.ceil(occupied / columns)
  grid.tags = { keys = keys, total = total, _sig = sig, _rows = material_rows }
  return grid, keys, material_rows
end

local function render_groups(frame, group_list, matched_groups, query, chosen_group, tab_size)
  local tabs = frame.ssk_material_inner.ssk_group_scroll.ssk_groups
  local names = {}
  for i, group in ipairs(group_list) do names[i] = group.name end
  local sig = tostring(tab_size) .. "\n" .. table.concat(names, "\n")
  local prev = tabs.tags
  if prev and prev._sig == sig and #tabs.children == #group_list then
    local children = tabs.children
    for i, group in ipairs(group_list) do
      local tab = children[i]
      tab.toggled = query == "" and chosen_group == group.name
      tab.enabled = query == "" or matched_groups[group.name] == true
    end
    return
  end
  tabs.clear()
  for _, group in ipairs(group_list) do
    local tab = tabs.add { type = "sprite-button", style = "filter_group_button_tab_slightly_larger", sprite = Loc.join("item-group/", group.name),
      toggled = query == "" and chosen_group == group.name, tooltip = group.localised_name or group.name,
      tags = { ssk_picker = "group", group = group.name } }
    tab.enabled = query == "" or matched_groups[group.name] == true
    tab.style.width, tab.style.height = tab_size, tab_size
    local before = math.floor((tab_size - 64) / 2)
    local after = tab_size - 64 - before
    tab.style.left_padding, tab.style.right_padding, tab.style.top_padding, tab.style.bottom_padding = before, after, before, after
  end
  tabs.tags = { _sig = sig }
end

-- Use the game's filter-group buttons and deep slot grid, populated exclusively
-- from item/fluid prototypes. The signal choose-elem dialog cannot filter types.
local function populate(player)
  local frame = player.gui.screen[NAME]
  if not frame then return end
  local picker_state = state(player)
  local query = Loc.search_lower(frame.ssk_title.ssk_query.text)
  local chosen_group = query == "" and frame.tags.group or ""
  local catalog = open_catalogs[player.index]
  if not catalog then
    catalog = collect_catalog(frame.tags.allowed, frame.tags.target, frame.tags.current)
    open_catalogs[player.index] = catalog
  end
  local entries, matched_groups = filter_entries(catalog, picker_state, query)
  local groups, group_list, total = catalog.groups, catalog.group_list, catalog.total
  entries, chosen_group = filter_group(frame, query, entries, groups, group_list, chosen_group)
  local _, _, material_rows = render_materials(frame, entries, total)
  local tab_size = fit(player, frame, #group_list, material_rows)
  render_groups(frame, group_list, matched_groups, query, chosen_group, tab_size)
  frame.ssk_count.caption = #entries == 0 and Loc("material-picker-no-matching-materials") or (Loc("material-count", #entries))
end

function P.on_group(e)
  local player = game.get_player(e.player_index)
  local f = player.gui.screen[NAME]
  if not f then return end
  local tags = f.tags
  tags.group = e.element.tags.group
  f.tags = tags
  f.ssk_title.ssk_query.text = ""
  populate(player)
end

function P.close(player)
  open_catalogs[player.index] = nil
  local f = player.gui.screen[NAME]
  if f then f.destroy() end
  local main = player.gui.screen.ssk_main
  -- A closed window can stay hidden for a while; it must not take Esc back.
  if main and main.visible ~= false then player.opened = main end
end

-- The search field sits in the title bar and the search button shows or hides it,
-- as in the base game's selectors. Hiding it clears the search.
function P.toggle_search(player)
  local f = player.gui.screen[NAME]
  if not f then return end
  local query = f.ssk_title.ssk_query
  query.visible = query.visible == false
  if query.visible then
    if query.focus then query.focus() end
  elseif query.text ~= "" then
    query.text = ""
    populate(player)
  end
end

function P.open(player, target, current, allowed)
  P.close(player)
  local group = ""
  local kind, name = (current or ""):match("^(%a+)/(.+)$")
  if kind == "fluid" then
    group = "fluids"
  elseif kind == "item" or (kind == "recipe" and target == "cell") then
    local proto = prototypes[kind] and prototypes[kind][name]
    group = proto and proto.group and proto.group.name or ""
  end
  -- Frame tags retain the selection target, browsing group and current typed key.
  local f = player.gui.screen.add { type = "frame", name = NAME, direction = "vertical", tags = { target = target, group = group, current = current or "", allowed = allowed } }
  local title = f.add { type = "flow", name = "ssk_title", direction = "horizontal" }
  title.style.horizontal_spacing = 8
  title.add { type = "label", caption = Loc(target == "cell" and "material-picker-select-display" or "material-picker-select-item-fluid"), style = "frame_title" }
  local drag = title.add { type = "empty-widget", style = "draggable_space_header" }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  drag.style.minimal_width = 24
  drag.drag_target = f
  local query = title.add { type = "textfield", name = "ssk_query", text = "", style = "search_popup_textfield",
    tags = { ssk_picker = "query" }, tooltip = Loc("material-picker-search-item-and-fluid-names") }
  query.style.width = 150
  title.add { type = "sprite-button", sprite = "utility/search", style = "frame_action_button",
    tags = { ssk_picker = "search" }, tooltip = Loc("material-picker-search-item-and-fluid-names") }
  title.add { type = "sprite-button", sprite = "utility/close", style = "frame_action_button",
    tags = { ssk_picker = "close" }, tooltip = Loc("material-picker-close-material-picker") }
  local inner = f.add { type = "frame", name = "ssk_material_inner", style = "inside_deep_frame", direction = "vertical" }
  local tab_scroll = inner.add { type = "scroll-pane", name = "ssk_group_scroll", style = "naked_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
  local tabs = tab_scroll.add { type = "table", name = "ssk_groups", style = "slot_table", column_count = GROUP_COLUMNS }
  tabs.style.horizontal_spacing, tabs.style.vertical_spacing = 0, 0
  local slots = inner.add { type = "frame", name = "ssk_slot_frame", style = "filter_frame", direction = "vertical" }
  local scroll = slots.add { type = "scroll-pane", name = "ssk_slot_scroll", style = "deep_slots_scroll_pane",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" }
  scroll.style.width = COLUMNS * SLOT
  local grid = scroll.add { type = "table", name = "ssk_results", style = "filter_slot_table", column_count = COLUMNS }
  grid.style.horizontal_spacing, grid.style.vertical_spacing = 0, 0
  local count = f.add { type = "label", name = "ssk_count", style = "grey_label" }
  count.style.font = "default-small"
  f.auto_center = true
  -- Keep the main frame as player.opened. Switching to the dialog raises a
  -- synchronous close event for the main frame, which would destroy both.
  if f.bring_to_front then f.bring_to_front() end
  if query.focus then query.focus() end
  local s = state(player)
  s.pending = {}
  local strings, keys, seen_names = {}, {}, {}
  for _, kind in ipairs(kinds_for(target)) do
    for name, proto in pairs(prototypes[kind] or {}) do
      local key = Loc.join(kind, "/", name)
      local duplicate_recipe = kind == "recipe" and seen_names[name] and key ~= current
      if not duplicate_recipe and (not allowed or allowed[key]) and selectable(proto) then
        if kind ~= "recipe" then seen_names[name] = true end
        if not s.names[key] then
          keys[#keys + 1] = key
          strings[#strings + 1] = proto.localised_name or name:gsub("%-", " ")
        end
      end
    end
  end
  if #strings > 0 and player.request_translations then
    for i, id in ipairs(player.request_translations(strings)) do s.pending[id] = keys[i] end
  end
  populate(player)
end

function P.on_text_changed(e)
  if not (e.element.tags and e.element.tags.ssk_picker == "query") then return false end
  populate(game.get_player(e.player_index))
  return true
end

function P.on_translated(e)
  local player = game.get_player(e.player_index)
  if not player then return end
  local s = state(player)
  local key = s.pending[e.id]
  if not key then return end
  s.pending[e.id] = nil
  if e.translated then s.names[key] = e.result end
  if not next(s.pending) then populate(player) end
end

function P.selection(e)
  local tags = e.element.tags
  if not (tags and tags.ssk_picker == "pick") then return false end
  local player = game.get_player(e.player_index)
  local f = player.gui.screen[NAME]
  local key = tags.key
  if not f or not key or (f.tags.allowed and not f.tags.allowed[key]) then return true end
  local target = f.tags.target
  P.close(player)
  return true, key, target
end

function P.on_closed(e)
  if not (e.element and e.element.valid and e.element.name == NAME) then return false end
  P.close(game.get_player(e.player_index))
  return true
end

return P
