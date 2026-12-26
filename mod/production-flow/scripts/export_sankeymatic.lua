-- Charts as text for the SankeyMATIC diagram builder. Its lines are:
--   // comment
--   Source [rate] Target #colour
--   :Node #colour
-- The builder cannot draw loops, so return flows are written as comments.
local Csv = require("scripts.export_csv")
local Loc = require("scripts.locale")

local Matic = {}

-- The builder's setting that colours a flow like the node at one of its ends.
local function inherit(side) return table.concat({ "flow", "inheritfrom", side }, " ") end

-- Names may not contain the characters that structure a line, nor start with one
-- that turns the line into a comment, a node or an attribute.
function Matic.clean(name)
  name = name:gsub("[%c%s]+", " "):gsub("%[", "("):gsub("%]", ")"):gsub(":", "-"):gsub("#", ""):gsub("\\", "/")
  return (name:gsub("%s+", " "):gsub("^[%s'\"/%.%-]+", ""):gsub("%s+$", ""))
end

-- Nodes with the same name would merge into one, so those also show their id.
-- A chart can show one material twice; its copies are numbered.
local function node_names(data, translated)
  local base, count, names, used, ids, mixed = {}, {}, {}, {}, {}, {}
  for _, row in ipairs(data.rows) do
    if row.record == "node" then
      local name = Matic.clean(Csv.value(data, row, "name", translated))
      if name == "" then name = Matic.clean(row.id) end
      base[#base + 1] = { row = row, name = name }
      count[name] = (count[name] or 0) + 1
      if ids[name] and ids[name] ~= row.id then mixed[name] = true end
      ids[name] = row.id
    end
  end
  for _, entry in ipairs(base) do
    if count[entry.name] == 1 then names[entry.row.index], used[entry.name] = entry.name, true end
  end
  for _, entry in ipairs(base) do
    if count[entry.name] > 1 then
      local label = mixed[entry.name] and Loc.join(entry.name, " (", Matic.clean(entry.row.id), ")") or entry.name
      local name, copy = label, 1
      while used[name] do
        copy = copy + 1
        name = Loc.join(label, " ", tostring(copy))
      end
      names[entry.row.index], used[name] = name, true
    end
  end
  return names
end

-- The written rate, or nil when it rounds to nothing.
local function amount(row)
  local text = row.rate and Csv.number(row.rate) or ""
  return tonumber(text) and tonumber(text) > 0 and text or nil
end

function Matic.drawable(data)
  for _, row in ipairs(data.rows) do
    if row.record == "link" and amount(row) then return true end
  end
  return false
end

-- Captions for Matic.encode, to be translated first.
function Matic.notes(title, subtitle, watermark)
  return { title, subtitle, Loc("export-matic-paste"), Loc("export-matic-units"), Loc("export-matic-returns"), Loc("export-matic-return"), watermark }
end

-- notes[i] is the player's text for Matic.notes()[i], or false when it is missing.
function Matic.encode(data, translated, notes)
  local names, lines, drawn, returns = node_names(data, translated), {}, {}, {}
  local colors, side = {}, data.color_from or "target"
  for _, row in ipairs(data.rows) do if row.record == "node" then colors[row.index] = row.color end end
  local flows = {}
  for _, row in ipairs(data.rows) do
    local rate = row.record ~= "node" and amount(row)
    if rate then
      local flow = Loc.join(names[row.source], " [", rate, "] ", names[row.target])
      if row.record == "return" then
        local prefix = notes[6] and notes[6] ~= "" and Loc.join(notes[6], ": ") or ""
        returns[#returns + 1] = Loc.join("// ", prefix, flow)
      else
        drawn[row.source], drawn[row.target] = true, true
        if row.color and row.color ~= colors[row[side]] then flow = Loc.join(flow, " ", row.color) end
        flows[#flows + 1] = flow
      end
    end
  end
  for i = 1, 5 do
    if notes[i] and (i < 5 or #returns > 0) then
      lines[#lines + 1] = Loc.join("// ", (Csv.plain(notes[i]):gsub("[%c%s]+", " ")))
    end
  end
  if data.watermark ~= nil then
    -- Keep the credit when the client could not return a translation.
    local credit = "Generated from Production Flow by TTLouis"
    local watermark = notes[7] or (data.watermark == "" and credit or Loc.join(credit, " · ", data.watermark))
    lines[#lines + 1] = Loc.join("// ", (watermark:gsub("[%c%s]+", " ")))
  end
  local function block(entries)
    lines[#lines + 1] = ""
    for _, entry in ipairs(entries) do lines[#lines + 1] = entry end
  end
  block({ inherit(side) })
  block(flows)
  local nodes = {}
  for _, row in ipairs(data.rows) do
    if row.record == "node" and drawn[row.index] then nodes[#nodes + 1] = Loc.join(":", names[row.index], " ", row.color) end
  end
  block(nodes)
  if #returns > 0 then block(returns) end
  return table.concat(lines, "\n") .. "\n"
end

return Matic
