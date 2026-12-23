local Sm,UI,SK,B=TREQ("scripts.sampler"),TREQ("scripts.ui"),TREQ("scripts.sankey_ui"),TREQ("scripts.balance")
local player=game.players[1]
player.mod_settings["ssk-debug-tabs"]={value=false}
local us=storage.ui[1];us.tab_id="balance";us.bal_filter="all";us.period=600
SK.balance_state(us).focus="fluid/water"
UI.open(player)
local function find(e,pred)
 if pred(e) then return e end
 for _,c in ipairs(e.children) do local x=find(c,pred);if x then return x end end
end
local root=player.gui.screen.ssk_main
UI.on_click({element=find(root,function(e)return e.tags.ssk_sk=="chart_settings" end),player_index=1})
local live=find(root,function(e)return e.tags.ssk_sk=="live" end)
assert(LOC(live.caption) == "Auto-update chart","update control must name its scope")
local period=find(root,function(e)return e.tags.ssk_ui=="period" end)
local period_names={};for i,item in ipairs(period.items) do period_names[i]=LOC(item) end
assert(table.concat(period_names, " ")=="1m 10m 1H 10H 50H 250H 1000H","Period must match the fixed production scopes")
local uses=find(root,function(e)return e.tags.ssk_column=="uses" end)
assert(type(uses.caption)=="table" and LOC(uses.caption):find("consumed"),"Uses must identify selected-material consumption")
local saved_coverage=Sm.coverage
Sm.coverage=function() return 42 end
UI.refresh(player,true)
assert(root.ssk_window_bar.ssk_history.visible and LOC(root.ssk_window_bar.ssk_history.caption):find("42 s / 10 min",1,true),"warm-up must show available history")
Sm.coverage=saved_coverage
local help=find(root,function(e)return e.tags.ssk_ui=="help" end)
assert(help.type=="sprite-button" and help.sprite=="utility/questionmark","Help must use the built-in question-mark frame action icon")
assert(not find(root,function(e)return e.tags.ssk_ui=="export" or e.tags.ssk_sk=="f_renderer" end),"normal menus must exclude developer controls")
for _,action in ipairs({"help","refresh","close"}) do
  assert(find(root,function(e)return e.tags.ssk_ui==action end),"Title bar is missing "..action)
end
UI.on_click({element=help,player_index=1})
local h=player.gui.screen.ssk_help
assert(h and h.ssk_help_inner.ssk_help_tabs,"in-game help must open without replacing the main window")
UI.refresh(player,true)
assert(player.gui.screen.ssk_help==h and player.gui.screen.ssk_main==root,"updates must leave help open")
UI.on_closed({element=root,player_index=1})
assert(not player.gui.screen.ssk_help and player.gui.screen.ssk_main==root,"Escape must close help before the main window")
UI.on_click({element=help,player_index=1});h=player.gui.screen.ssk_help
local close=find(h,function(e)return e.tags.ssk_ui=="help_close" end)
UI.on_click({element=close,player_index=1})
assert(not player.gui.screen.ssk_help and player.opened==root,"closing help must return to the chart")
-- Help must follow the same provider precedence as the Transfers screen.
local help_ui = TREQ("scripts.help_ui")
local space_age, exploration = TREQ("scripts.transfers"), TREQ("scripts.se_rockets")
local old_age, old_exploration = space_age.available, exploration.available
for _, case in ipairs({
  {true, false, "help-flow"}, {false, true, "se-logistics"}, {true, true, "help-flow"}, {false, false, "help-transfers"},
}) do
  space_age.available = function() return case[1] end
  exploration.available = function() return case[2] end
  local tabs = help_ui.open(player, "transfers").ssk_help_inner.ssk_help_tabs
  local section = tabs["ssk_help_topic_" .. tabs.selected_tab_index].children[1]
  assert(section.children[1].caption[1] == "production-flow." .. case[3], "Transfers Help must match the active provider")
  for _, label in ipairs(section.children) do
    if case[1] then assert(label.caption[1] ~= "production-flow.se-help") end
    if not case[1] then assert(label.caption[1] ~= "production-flow.help-history") end
  end
  help_ui.close(player)
end
space_age.available, exploration.available = old_age, old_exploration
local fx=SK.balance_state(us);local focus=fx.focus
local list=root.ssk_inner.ssk_tabs.content_balance.ssk_balance_split.ssk_balance_table.ssk_bal_root
local update=find(root,function(e)return e.tags.ssk_ui=="bal_update" end)
UI.on_click({element=update,player_index=1})
assert(root.ssk_inner.ssk_tabs.content_balance.ssk_balance_split.ssk_balance_table.ssk_bal_root==list and fx.focus==focus,
  "Refresh table must preserve the scroll pane and inspected material when rows are unchanged")
assert(LOC(B.STATUS.starved.label)=="Low activity" and LOC(B.STATUS.limited.label)=="Possible supply limit","activity alerts must avoid claiming a confirmed cause")
print("USABILITY OK: physical stock, controls, help and explicit list refresh")
