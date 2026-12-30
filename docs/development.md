# Development and native validation

Each player force has its own measured production, capacity, chest stock and Cells. The default force keeps its existing save tables. Other forces are indexed when a player first joins, including players already assigned to custom forces when upgrading. Their records continue to accumulate while players are offline. The default registry also watches for machines and chests that change ownership without an engine event. An ownership round trip between sampler visits is indistinguishable from uninterrupted ownership.

Factorio provides a spectator controller. A scenario that creates a force named `spectator` opts into membership-based access to the Force dropdown. On other maps, the spectator controller grants access, including remote view entered from that controller. Ordinary character and god controllers see only their own team. Leaving spectator access clears the selected team and open inspectors.

Changing teams closes the old views and discards the player's draft. A force merge moves saved cell definitions and their hierarchy into the destination, preserving destination cell IDs. The destination retains its production history and begins measuring transferred machines from a fresh baseline. Source-only sampling history and rail visits expire with the dissolved force.

Install `requirements-dev.txt`, then run `python tests/run_lua.py`.
The offline suite uses synthetic data and does not need a Factorio installation.
The focused suites run separately with `python tests/run_lua.py` followed by
`tests/history_data_test.lua`, `tests/transfers_test.lua` or
`tests/machine_status_test.lua`.

Surface Full Sankey, Groups and Focus pin mining-dominant materials at 50%
and release the pin below 40%. The share is the measured mining residual divided
by the material's full measured production. Recipe outputs include measured
catalysts and recipe returns. Recorded imports included in production statistics
reduce the mining residual. The latch is evaluated when the chart reads a
production window and is saved per force, surface, supported period and material.
Grouped bars apply the combined 50% threshold and preserve other members'
external recipe feeds. A dominant resource's required fluid sets a minimum tier
when the fluid is visible and the dependency is acyclic. This adds no ribbon.
Mixed sources are compared by drill target counts. A tie favours fluid-free mining.
Recycling products cut from the forward graph appear on the existing return lines.

Optional native checks (Windows, a local licensed Factorio installation required):

Keep test and review sessions muted. Automated clients use `--disable-audio`;
interactive isolated profiles set `[sound]` `master-volume=0` and `master-muted=true`.

### Interactive manual playtest

When launching Factorio for the user to playtest a change manually:

- Always stage an **isolated directory** under `tests/out/` (never modify the
  live `%APPDATA%\Factorio` profile, mods, or original saves).
- Put the **clean, unhooked** `production-flow_<version>.zip` archive (not the
  hooked test copy) alongside the synced mods and a copy of a **clean save**
  (never reuse an automated `_autosave-rail-playtest.zip` containing synthetic
  test cells).
- Always launch **windowed and muted**: set `[graphics] full-screen=false`,
  `[sound] master-volume=0`, `master-muted=true`, and `[other] autosave-interval=0`
  in the isolated `config.ini`, and pass `--window-size 1920x1080 --disable-audio --disable-migration-window`.
- Launch `Factorio.exe` directly via Python `subprocess.run(...)` with
  `SteamAppId=427520` and `SteamGameId=427520` in the environment so Steam does
  not restart the process or strip `--mod-directory`, and so the command stays
  attached until the user closes the window:

```powershell
python -c "import os, subprocess; subprocess.run(['D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe', '--config', 'tests/out/<playtest>/config.ini', '--mod-directory', 'tests/out/<playtest>/mods', '--load-game', 'tests/out/<playtest>/playtest.zip', '--window-size', '1920x1080', '--disable-audio', '--disable-migration-window'], env=dict(os.environ, SteamAppId='427520', SteamGameId='427520'))"
```

```powershell
python tests/engine_smoke.py "C:/path/to/Factorio/bin/x64/Factorio.exe"
python tests/save_test.py --exe "C:/path/to/Factorio/bin/x64/Factorio.exe" --save "C:/path/to/your-space-age-save.zip"
```

The save runner copies a Space Age save using only bundled mods, records at least
600 seconds of history, and takes native screenshots. Original save/profile hashes
are checked. The isolated stage is under `tests/out/`. Reuse the returned stage
with `--stage tests/out/<stage> --phase full` or `--phase scroll`. Additional
phases are `ux` (controls and help), `audit` (network reservations versus physical
stored items), `focus` (active and empty Focus flows, both renderers and Back),
`selection` (scrolled Balance row selection before/after captures), `picker` (combined material search, Back/Forward, trail and Clear
history, compact/expanded Balance and Focus controls, framed list headers and
grouped activity counts), `warmup` (fresh-install defaults and incomplete history),
`diagnostics` (Balance sort controls, watches, sampled machine status, preview
zoom and remote view), `history-view` (Balance's Flow and History selector,
material and metric changes, shared time axes, and measured and estimated stock),
`transfer-view` (native cargo arrivals and route and material filters), and
`ribbon-view` (itemised hover details in Balance History, Focus, Full Sankey and Transfers at 100% scale),
and `portal` (Mod Portal gallery images 30–37 from real save data: it records another 20 game
minutes, then picks the busiest real platforms and writes the choice to `portal-platforms.json`).
Phase-specific evidence records native image hashes and the clean archive hash.
Release packages contain Balance with Flow and History, Focus, Cells and Full
Sankey. Transfers is available with a supported Space Age or Space Exploration
installation. Local diagnostic and render fixtures live under `tests/development/`.
The native harness
injects its diagnostic helper into an isolated test copy after creating the clean
candidate archive. These helpers and test hooks are excluded from release ZIPs.

GUI changes follow the vanilla button, frame and label rules in
[ui-style.md](ui-style.md).

`python tests/gui_interaction.py` runs a vanilla chart regression using launch
arguments and isolated mod/config copies at 100%, 125% and 150% scale. It checks
native wrapper geometry, ribbon event flags and top/middle/bottom node hit regions
in Balance, Focus and Full Sankey with both renderers, then records screenshots.
Its hit model and separately reported handler dispatches do not constitute engine
mouse input. `--source-ref TAG --expect-obstruction` checks the historical row
obstruction without changing the working checkout. The fixture uses synthetic
vanilla recipe rates; it is not a working-factory or modded-save validation.

`python tests/gui_simulation.py` complements those captures with actual engine
mouse events. A private main-menu simulation captions existing fixed-size chart
icons for lookup, moves Factorio's simulation cursor and clicks through the
normal mod event handler. It checks top/middle/bottom selection in all three
charts with both renderers at configured 100%, 125% and 150% scale. Virtual
simulation players report scale 1, so the test uses a fixed chart panel rather
than asserting full-window sizing; `gui_interaction.py` covers normal windows.
Both runners keep clean candidate archives, source hashes and logs in fresh
ignored stages, and leave the live profile and source saves untouched. The Lua
suite additionally checks Transfer hover geometry, target reuse and hidden
targets at fractional scales, and normal-window native checks cover indexed GUI insertion.

`python tests/button_placement_native.py` checks the per-player **Production Flow
button** setting. It captures the unchanged `HEAD` build and the working tree in
every mode, upgrades a `HEAD` save, and checks two players in a simulation. Factorio
greys out an unavailable shortcut but keeps it on the bar. The hidden
`ssk-toggle-window` technology keeps it off the bar entirely until someone on the
team chooses it; `LuaPlayer.set_shortcut_available` then applies per player.

Run `python tests/cells_native.py` to validate manual production cell selection
on a disposable vanilla map. The fixture dispatches registered handlers with
native entities and GUI elements, checks that saving and replacing membership
require confirmation, and captures the draft, saved list, and both Cells
Sankey views at 100% UI scale. It also replaces members in the engine: a
fast-replace upgrade (raised as `script_raised_built`) and a ghost revival
(`script_raised_revive`) must rejoin the cell, and the editor must report the
missing machine in between. The offline `cells_membership_test.lua` covers the
slot index, edit keep/forget, replacement drags, shared slots and deletion.
Use `python tests/cells_native.py --space-age` to also check the Bioflux
production loop with real biochambers and capture its Capacity chart.

The **+** tooltip links to **Tips and tricks → Production Flow → Create a production cell**.
Shift-dragging with the cell tool proposes subdivisions for a new cell
(`scripts/cell_split.lua`). It fills the same draft session as **+**, so Apply
saves the whole cell and every proposal together. **Process steps**, the default,
links recipes by the share of an item one makes and the other uses, by the share
of an ingredient they both use, and by machines built within four tiles of each
other. Recipes too small to stand alone first join their strongest link, then
the groups with the strongest average link merge. That one merge order is cut at
3, 5 and 8 groups (never fewer than two recipes per group on average), giving up
to three nested levels; each proposal's `parent_draft` points at the coarser one
holding it. Proposals are named after the main product of most of their machines.
**Layout** joins machines whose
boxes are within four tiles; lone machines join their nearest group and groups
beyond twelve merge with their closest neighbour. **Final product** gives each
material that no selected recipe uses the machines that lead only to it;
co-products share a group, and shared, idle or single-machine work stays in the
whole cell. Train stops and buffers stay on the whole cell. The grouping drop-down
regenerates proposals until one is edited, and any subdivision can be discarded.
Grouping sorts by unit number, so every client builds the same proposals.
A proposal's ports are suggested when it is first opened or applied, not on the
drag. `cell_port_suggestions.lua` reads each belt, pipe and logistic chest once
per tick, so applying overlapping proposals does not repeat those reads; the
cache holds only the current tick's state, so every peer builds the same one.
`cells_split_test.lua` covers the rules and the editor offline; `cells_native.py`
dispatches the alternate-selection event over two real blocks, switches grouping, discards and applies them.

The Cells tab shows measured throughput by default: the sampler attributes each
member's crafts to its cells from the moment a cell is created, and the chart
uses the selected period, clipped to the cell's age. The Capacity switch shows
every member at full crafting speed. The All view groups cells by surface and
leaves out machines shared by several cells in both modes. The native fixture
powers and feeds its machines, compares the measured cable crafts with the
engine's `products_finished`, and captures the Capacity view. The offline
`cells_measured_test.lua` covers attribution, ring roll-up, creation clipping,
shared exclusion, membership changes, utilisation and purge on delete.

In Capacity, a selected cell's ratio check (`scripts/cell_ratio.lua`) uses the
right quarter of the Flow subtab. On smaller windows the panel reserves 328 px
when available and gives the chart at least half the body, less the divider.
It lists every intermediate, a material the cell both makes and uses, with made,
used and net per second at full speed, then the cell's net outputs and inputs.
Each line is balanced on its own by changing the recipe that makes the material:
a shortfall adds `ceil(shortfall / per-machine net output)` machines, a surplus
removes `floor(surplus / per-machine net output)`, so a removal never creates a
shortfall. The per-machine output averages the cell's own machines on that
recipe; with several making recipes the one with the most machines is used,
ties by recipe name. Burner fuel counts as use. Lines within 0.1% are balanced,
and the intermediate furthest short of its users is marked as limiting. The All
view and Measured keep the full-width chart. `cells_ratio_test.lua` covers the
rules and the split layout offline; `cells_native.py` checks an inserter cell
and captures `capacity-ratio.png`.

Sankey bar hover cards carry recipe details (`scripts/recipe_details.lua`). A
recipe bar lists the recipe per craft, its rates summed over all machines
(measured, or at full speed in a cell's Capacity view) and the machines running
it, one line per type, quality and crafting speed with the speed bonus over the
prototype's quality speed. An item or fluid bar lists up to three running
recipes that make it and three that use it, each with its rate line. The main
views read the period's model rates and the sampler's machine registry, whose
records keep the entity name and quality (`n`, `q`) after the first read and
use the sampled speed, so redraws make no per-machine entity calls. A cell's
graph passes its own rates and members; the All view has no recipe bars. The
counts are cached for one tick only, so every client builds identical cards.
`hover_labels_test.lua` checks the card layout and both kinds of details, and
`cells_native.lua` builds them from real entities.

The create and edit forms have one material grid for Cell inputs and one for
Cell outputs. A new cell preselects recommended net inputs and outputs based
on full-speed recipes and estimated burner demand. Fuel produced for the
cell starts excluded as an output. Clicking a slot toggles the selection. The
**+** in the next free slot opens the material picker for any item or fluid. Picking a
material on one side transfers it from the other. Edits preserve existing selections and
saving records the selected slots.

Input slots start with burner fuels and rank other materials from upstream
ingredients to intermediates, with higher net demand first within a level.
Output slots run from final products to progressively earlier ingredients.
Higher full-speed production rates come first within each level. Burner fuels
go at the end, and recipes making fuel do not add a production level. The
highest-ranked item is the automatic display item, and the player can choose
any item or fluid to represent the cell. The surface graph still treats
items mined from resources, plants, trees and fish as raw when other recipes
also make them.

The single-cell Flow chart traces the recipes feeding the chosen outputs,
displays their net surplus in the final column and shows external supply
for the selected inputs. In-cell production can be supplemented by a chosen
input when the cell consumes more than it makes. Legacy cells without saved
boundaries keep the full recipe graph until a boundary is saved.

Capacity includes combustible item and fluid fuels at full speed, adjusted for
the machine's consumption effects and the energy source's efficiency. The
estimate uses the current fuel, the fluid fuel box's filter or a unique
compatible fuel among the cell's products and selected inputs. Fuel the cell
can supply from its own production returns to the consuming recipes on a
separate line. A shortfall appears as external
running fuel when that fuel is a selected input. The estimate excludes
cold-start fuel. Measured displays recorded crafts and does not estimate the
historical fuel burn.
The balanced capacity calculation keeps separate temperature streams where a
fluid recipe specifies temperature limits. It allocates compatible streams to
those recipes and assumes the streams remain separate.

Sankey charts use the same thin arrows for recipe cycles, reversing recipes
such as unbarreling and recycling, and circulating catalysts. A return appears
when its endpoints are in view. Arrow tooltips give the return rates, while
forward ribbons continue to use the regular production tiers and widths.
The per-player **Show direction arrows along return lines** setting adds
markers to long horizontal stretches with one direction. The native fixture
captures the same charts with the setting off and on.

The All view
charts a chosen output when the cell makes more of it than it uses, and a chosen
input when it uses more than it makes. Cells saved before boundaries were chosen
by hand show every net flow, and editing one starts from those flows. Each named
cell bar has contiguous input bands on the left and output bands on the right.
Each band uses the full material colour and centres the icon at the join
with its shaded ribbon. Bands follow the net rates with a 28 px minimum
to fit the 22 px icon.
Ribbon thickness still follows the chart's rate scale. The native refinery
fixture checks simultaneous selection and net rates for heavy oil, light oil
and petroleum gas alongside in-cell heavy-oil cracking.

The All view orders cells into stages from their
boundaries (`Flow.stages`): a cell whose input another cell makes comes one
stage later, the shared item becomes one node between them, and the tab's list
follows the same order. Loops are ordered by creation. Like the other tabs, the Cells tab lists
and charts only the cells on the surface chosen in the window header. Surface
labels use the header picker's localised name and icon, and cell nodes do not
repeat the surface. The Production cells window (editor and saved list) opens
docked at the left and reopens where the player last left it, so changing
items or saving does not move it. Its saved list shows one surface: Where I am
by default, or another surface with cells from its drop-down. The saved-cells
list's Production Flow button opens the
Cells tab on that cell and switches the header to the cell's surface when it
differs. The Cells tab's list header has New; a shared Edit sits at the right of the
sub-tab strip, and subdivision and Delete remain in the Flow and Map toolbars. Cells
with missing members carry a warning icon. Flow and Map sub-tabs share the
area beside the list. Map shows the selected cell, or every listed cell for All,
fitted to the members' current positions at 80% of the fitting zoom (never past
0.8x); its subheader
has a zoom slider, move buttons (an eighth of the view per click), Fit, a
remote-view jump, subdivision and Delete. A player's
zoom and moves are kept per cell until Fit or a surface change. The Map tab
outlines each shown cell's machines for the viewing player only
(`scripts/cell_outlines.lua`): the cell's colour and a name label, red for
missing members. The outlines are redrawn only when the cells, names or
missing members change, stay visible after a jump until the player leaves
remote view, and are cleared on another tab or when the window closes. The
machines of a cell being created or edited are outlined the same way until it
is saved or cancelled. The Flow frame
has a fixed width, so a cell with many tiers scrolls horizontally instead of
running past the window. Guidance lives in the in-game help's Cells topic, not
in chat: picking a selection tool prints nothing, and chat messages are kept
for errors such as a wrong surface or an empty selection.
`cells_ports_test.lua` covers accepting suggestions, adding, removing and moving boundary items, saving
and editing them, older cells, display-item ranking (a bioflux cell), mined raw
depth, the kept window place, the saved list's surface choice, the All view
filter and the surface scope; `cells_native.lua`
checks the Show button, the tab and heading buttons, the Map tab (centring,
zoom, moves, Fit, outlines and the jump), draft outlines, horizontal scrolling of
a wide chart, the empty-surface message and the help topic.

A cell follows machines that are cloned to another surface (Space Exploration
spaceship launches and landings) only when every live member has an eligible
copy on the same new surface and the originals are gone. Copies that leave the
originals in place, partial moves and splits across surfaces keep the cell where
it was. Measured craft history follows the cell on a completed move. Confirmed
stop and buffer clones can follow. A stop left behind appears as a missing link
and becomes available to other cells. The native fixture clones a cell's
machines to a new surface. `cells_clone_test.lua` covers the wait, copy grace
period, partial and split moves and a source surface deleted in the same tick.

### Cell train stops

The editor has separate map selection tools for train stops and each stop's
buffer chests or tanks. A physical stop belongs to one cell and a buffer to one
stop. Confirming the cell saves the selected entities and roles. The Train
stops and Train History tabs appear when the selected scope has a linked stop.
In **All**, clicking an import or export stop opens that exact stop in its cell.

Inside a cell, the Import and Export tables show current buffer quantities
with inline item or fluid icons and aligned columns for scheduled, approaching,
and stopped train counts. The details column gives equal height to buffer
contents, trains stopped at or headed to the physical stop, and **Train with
this station**. The scheduled count and list include station-name matches from
the selected force on the selected surface. With Space Exploration, they also
include matches on the surface directly linked by a constructed space elevator
belonging to that force, even when the elevator is unpowered. Scheduled-train
payload and interval estimates use the same scope. Each section scrolls separately.
Selecting a train in either list moves the preview camera to that train's middle
carriage. Net cargo measurements appear in Train History.

The collector records arrivals at linked stops and confirms the end of an
automatic visit only after departure movement or arrival at a different
physical stop. Losing the station reference can still leave a visit pending.
Manual changes and train splits or merges invalidate incomplete measurements.
Visits observed from arrival contribute net item quantities by quality and net
fluid quantities. The collector retains up to 2,048 visits per stop. Train
History **Time** preserves elapsed gaps, and **Events** uses consecutive slots
for completed cargo exchanges. A timeline selection filters the expandable
station visit log.

Run `python tests/modded_gui.py --cells-rail --save PATH --mods PATH --width 1920 --height 1080 --scale 1 --warm-seconds 180`
with a user-authorized Space Exploration save and matching private mod profile.
The fixture links existing entities through the native editor, takes both
History captures and real train camera screenshots, and saves the resulting
private playtest map. The original save and live profile hashes are checked.

For the sampler cost, run `python tests/cells_benchmark.py --save PATH` on an
authorized save. It snapshots the source, benchmarks a private copy without
cells and with every sampled machine in two overlapping cells, alternating the
order, and reports steady-state update times. `--no-overlap` drops the
per-surface cell and `--limit N` caps the number of small cells for a more
typical layout.

For an authorized modded save, use Factorio's `--sync-mods` with an isolated
`--config` and `--mod-directory` first. Then run
`python tests/modded_gui.py --save PATH --mods SYNCED_MOD_DIRECTORY`.
The default capture is 2560×1440 at 125%. This runner copies the save and selected
mods, adds the current Production Flow source, collects at least 600 seconds of
real production history, and captures the three charts with both renderers.
It accelerates and unpauses only the private copy during warmup, then returns to
normal speed and suppresses other mods' screen dialogs for the captures. Its
evidence identifies actual mod versions and distinguishes native geometry checks
from engine mouse-input tests. Save, profile and source hashes are checked after
the run. Mod synchronization can select newer compatible releases; record those
differences instead of claiming the reporter's original mod set is identical.

Player-facing text follows [localization.md](localization.md). The normal Lua
runner also validates locale keys, parameters and catalog coverage, runs the
validator's Python regression tests, and exercises native LocalisedString shapes
in the Lua UI tests. Native graphical save phases additionally translate every
key and plural test case through Factorio itself. Use `--language` with a fresh
stage to select any shipped catalog. The default is English. The runner
records the actual client locale and preserves phase-specific screenshots.

The prototype rename to production-flow makes it a separate mod from the old
unpublished signal-sankey experiments. Do not enable both in the same test.
History from the experimental mod is not migrated; the beta collects new history.

Replay tools require your own diagnostic exports. Private development fixtures
under tests/data are deliberately not included in the repository.

Build with `python tools/build.py`. It reads the name/version from info.json,
packages a single matching root directory, includes LICENSE and changelog.txt,
and excludes development tools. Building locally does not publish; the GitHub
release workflow below handles publication.

## Publishing from GitHub

Before drafting update notes or a mod description, follow the
[release writing guide](release-writing-guide.md). Keep public copy concise and
player-facing; reserve fuller technical explanations for GitHub.

Start the next changelog with the [changes queued for the next release](next-release.md).

Release history has one editable source: `mod/production-flow/changelog.txt`.
After editing it, run `python tools/changelog.py --write` to regenerate the root
`CHANGELOG.md`, then `python tools/changelog.py --check`. Generate GitHub release
notes with `python tools/changelog.py --release VERSION`; do not maintain separate
release bullets manually. The check verifies the root rendering and the latest
version against `info.json`. Historical engineering detail lives in
[validation.md](validation.md).

Repository hygiene CI runs the check plus the changelog and publisher Python
suites on pushes and pull requests. The publisher checks new release sources,
puts the generated version-specific notes into the verified bundle, and uses them
as the GitHub release body during publication. Older immutable release tags
without this tooling retain their original publication behavior.

Local tooling checks:

```powershell
python tools/changelog.py --check
python -m unittest discover -s tests -p changelog_test.py -v
python -m unittest discover -s tests -p publish_test.py -v
```

The **Publish Mod Portal** Actions workflow runs when a GitHub release is
published, including beta pre-releases. Ordinary pushes do not publish. The
release tag must be `v` followed by the exact version in `info.json`.

For interactive publishing on Windows, use the dedicated Playwright CLI
profile. Start from the workspace root. For the first sign-in, or when GitHub
requests authentication again, append `--headed` to the open command. After
sign-in, close the named session and run the same command headlessly.

```powershell
$publishProfile = Join-Path $env:LOCALAPPDATA 'FactorioModPublishing/playwright-profile'
playwright-cli -s=factorio-publish open https://github.com/TTLouis/factorio-production-flow/releases --browser=msedge --profile="$publishProfile"
playwright-cli -s=factorio-publish close
```

The workflow runs the tagged source's Lua suite and the publisher's offline
tests. If the release already has its installable ZIP, every archive member must
match the tagged mod source. Text permits CRLF/LF line-ending differences from
Windows/Git checkouts; images and other binary files must match byte for byte.
If no ZIP was attached, the workflow builds it and
attaches that same archive to GitHub before uploading it to Factorio. The
512px thumbnail, MIT license, description and screenshots are checked too.

The credential-free validation job passes an archive and checksum manifest to
the publishing job. The Factorio key is available only in the publishing step.
Add `FACTORIO_API_KEY` under repository Settings > Secrets and variables >
Actions, with **ModPortal: Publish Mods**, **ModPortal: Upload Mods** and
**ModPortal: Edit Mods** permissions. Do not commit the key or put it in an issue.

The first run creates the listing; later releases add versions. The page comes
from `docs/mod-portal.md`. Metadata in `tools/mod_portal.json` uses **Utilities**
for QoL/interface functionality, with no gameplay-feature tags. The workflow
uploads the description's screenshots to Factorio and replaces their inline
links with the portal-hosted URLs. It preserves additional manual gallery images.
GitHub topics are not managed.

Use **Run workflow** on `main` to publish an existing release such as `v0.1.1`.
**Validate only** is checked by default; clear it to publish. A run validates
before publishing and never re-uploads an existing version with the same archive.
A differing archive for the same version stops the run. Interrupted page/gallery
updates can be resumed by running the same release again.

For screenshots after a release ships, update the image references in
`docs/mod-portal.md` on `main` and run the workflow with **Refresh screenshots**
enabled. This mode verifies the existing release on both sites and requires
the live description text and image captions to match before replacing URLs.

For an approved page rewrite, select **Update the summary, description and screenshots**
on `main` with the existing release tag. Leave **Refresh screenshots** unchecked.
This mode uses the summary, description and up to 24 unique screenshots from
`main`. It requires matching published archives on both sites and leaves the
release, other Portal settings and standalone manual images intact.

Local publishing checks: `python -m unittest discover -s tests -p publish_test.py -v`.
The tests use synthetic files and mocked APIs, never live credentials. API
contracts: [initial publication](https://wiki.factorio.com/Mod_publish_API),
[release upload](https://wiki.factorio.com/Mod_upload_API),
[page metadata](https://wiki.factorio.com/Mod_details_API), and
[images](https://wiki.factorio.com/Mod_images_API).


## Sankey refresh and chart limits

Cells Flow and Full Sankey limit the displayed graph to 150 nodes and 300
links, including raw-input copies and return connections. Chart filters and
grouping apply first. The budget prioritizes the selected or pinned material
and its connections, then ranks other links by their scaled flow. Sampling and
saved history retain their full scope.

Mining bars attach to the materials that survive the chart filters and limits.
Their rates come from measured production after accounting for recipes. The
current drill census determines which resources qualify. Observed receipts
are reserved where the transport provider cannot establish that the game
excluded them from production statistics. If receipt history is incomplete or
other sources share the production statistic, the remaining rate cannot be
attributed exclusively to drills.

An oversized chart shows a manual-refresh notice. The map setting **Bypass
Sankey size limit** permits an uncapped draw when a player refreshes or changes
the chart. The setting applies across the save. Oversized charts stay on manual
refresh with either setting. Connected players are assigned stable refresh
phases within each 300-tick interval. For open, under-budget charts, matching
chart data skips layout and GUI reconstruction during automatic refresh.

For a running game, Full Sankey schedules work when a chart has at least
40 nodes, 60 links or 60 routed segments. The first draw shows a progress
bar. When refreshing a completed chart in the same window, force, surface
and period, the existing plot and sidebar remain readable and interactive
until the replacement is ready. Both swap together inside the same scroll
pane. The selected node's details retain their own scroll pane in both the
sidebar and the narrow drawer. The visible details stay scrollable during the
redraw, and selecting a different node starts at the top. Polygon cameras
alternate between separate regions of the hidden canvas.
Canceled refreshes discard only the unfinished layers. Small charts and
requests made while paused draw immediately.

One player advances per tick in round-robin order. The scheduler counts
operations, so measured time never affects multiplayer state. It batches
layout passes, drawing, overview, selected rate-card plots and recipe rows,
and disposal of retired widgets and camera objects. Automatic refresh cannot
interrupt an active job. Model construction, graph filtering and tiering still
run on the request tick. Camera surface preparation, individual plots, mining
lookups and closing a chart can also exceed one tick's time budget.

For native measurements, add `--draw-profile` to the standard
`tests/modded_gui.py` run. Look for `PF DRAW` in the native log. The fill
duration includes the initial graph build. Later geometry, paint, inspector
and retirement samples are logged separately. Script timings cover only the
measured calls. The fixture also clicks Refresh and checks the active chart
during and after replacement. Use `--draw-checkpoint` to save a copy during
the first large draw. Use `--expect-blocking-refresh` only to capture a
comparison from the previous build that hid the chart during refresh.

### Kept charts and hidden windows

A finished Full Sankey stays built while the player visits other tabs. Leaving
the tab parks its render state in `storage.sk_parked`, together with its camera
objects when the camera renderer is active. Other tabs then draw in a separate
band of the hidden canvas. Returning shows the same widgets at the same scroll
position. A chart older than 300 ticks starts a normal background refresh behind
the visible one. A chart whose surface, period, force, renderer, display scale or
viewport kind no longer matches is redrawn from scratch.

Closing the window hides `ssk_main` and records an expiry 3600 ticks later in
`storage.ui_hidden`. Use `UI.is_open(player)` to test for an open window, because
the frame can exist while hidden. Reopening reuses the frame when its
`window_key` still matches. The 600-tick housekeeping event hands an expired
chart to the batched cleanup before destroying the frame, tracked in
`storage.ui_disposing`. Players leaving, force and display changes, a deleted
surface and `on_configuration_changed` remove hidden windows immediately.

`python tests/sankey_cache_native.py` checks both renderers across real saves:
tab switches, hiding, reloading, expiry, cleanup interrupted by a save, and an
upgrade and downgrade of the mod. Add `--perf` for update-time comparisons of
hidden and destroyed windows. That mode needs no other Factorio instance running.

## Graph and table exports

The title bar's Export button opens a flyout (`scripts/export_ui.lua`) with the
exports the open view supports, one row per source of data and one button per
format. `scripts/export.lua` runs them:

- **PNG:** `scripts/export_scene.lua` turns a finished chart layout into plain
  drawing operations. A job in `storage.exports` draws them over several ticks
  as rendering objects on the hidden `ssk-canvas` surface, calls
  `take_screenshot` with `by_player`, keeps the drawing for 60 ticks and then
  destroys it. The region starts at y = 65536, away from the live charts, and is
  visible only to the exporting player. No chunks are generated there.
  The flyout's **PNG style** is each player's own choice, kept in
  `storage.export_png_styles` (`nil` means `compact`) and never changed by the
  size of the chart:
  - `compact` draws the window's chart.
  - `cards` puts a tooltip card at every node. `Cards.arrange` computes its own
    columns and heights from the chart's tiers and links.
  - `tier_legend` draws the compact chart with recipe badges (`R1`, `R2`, …)
    and lists the cards under each tier. `Cards.widen` copies the layout and
    reserves width for full badge rows and cards, so ribbons keep their shape.
  The **PNG theme** is independent of style and stored per player in
  `storage.export_png_themes`. `shared/export_themes.lua` defines Factorio Dark,
  Paper Light, Print, Blueprint, High Contrast, Industrial and Slate. Factorio Dark matches the
  in-game chart palette. Print has no card shadows. Blueprint draws a bounded
  drafting grid with at most 80 lines in each direction.
- **Tooltip cards:** `scripts/export_cards.lua` holds the contents, the look and
  both layouts. `Cards.collect` turns a chart into plain rows of text, icons and
  rates. The job keeps those rows, sends each distinct caption for translation
  once, and computes positions when the names arrive, because card widths depend
  on them. Neither layout changes the chart it reads. A recipe with one product
  has no node of its own, so its card goes with that product. Recipe, machine,
  group-member, and cell input/output lists are uncapped. "Made in" lists
  the machines running the recipe on the surface or in the cell; without any, it
  lists every prototype that could craft it.
- **CSV:** `scripts/export_csv.lua` builds the table. Names are translated for
  the exporting player first, then the file is written in one call with
  `for_player`. The two formats below write the same tables the same way.
- **JSON:** `scripts/export_json.lua` writes `production-flow-graph` or
  `production-flow-table`, version 1. A graph link's `source` and `target` are
  positions in `nodes`. Use them rather than `id`, because a chart can show one
  material twice. Fields without a value are `null`. The file is assembled as
  text, with the engine's encoder escaping each string: it keeps the field
  order, the CSV's six decimals, and empty lists as `[]`. Raise the version when
  a field changes meaning or goes away.
  A forward link's rate counts what its source supplies. A return from a
  reversing recipe counts the product instead and repeats it for every
  ingredient, so do not add those up. `unit` always matches the rate.
- **SankeyMATIC:** `scripts/export_sankeymatic.lua` writes text for
  sankeymatic.com/build. Names lose the characters its syntax uses, and nodes
  that share a name also show their id. The builder cannot draw loops, so return
  flows are comments.

Every peer runs the same job. Only the exporting player's machine writes a file,
so a headless server never does. Leaving the game, changing the mod
configuration or deleting the chart surface drops the job and its drawing.

Factorio limits a screenshot to 16384 px per side, or 8192 px with
antialiasing. Exports use zoom 2 with antialiasing up to 4096 px per side.
Larger charts drop antialiasing first and then zoom. When a chart would need
zoom below 1, the export captures one tile per tick at zoom 1, keeping each
tile within 16384 pixels per side and 64 Mi pixels total. Files are numbered
`_part1.png`, `_part2.png` and so on in row-major order. The drawing stays
alive through the last tile and the normal hold period.

During gameplay, detailed exports budget card collection at 48 steps per tick,
translation submission at 256 captions per tick, and scene finishing at 48 card-title, card-row
or chart-label operations per tick. Missing translations are fitted using measurable
fallback text. Paused exports advance synchronously while they can make progress.

`tests/export_test.lua` covers the rules offline. For a native check, run:

```powershell
python tests/export_native.py
python tests/export_native.py --source-ref HEAD
python tests/export_native.py --multiplayer --cases sankey balance
python tests/export_native.py --width 800 --height 600 --scale 1.5 --flyouts-only --cases sankey history
```

The runner loads a private copy of a save from the workspace `test-saves/`
library (`--save` and `--mods` select another), uses its recorded production,
runs every export and validates the files. SankeyMATIC files are read with that
site's own line patterns, and the text formats are compared with each other. `--source-ref` captures
the same windows from an earlier build. `--multiplayer` starts a headless server
and one client and requires that the server writes no files.

## Chest stock and UPS stress tests

`python tests/stock_stress.py --open --save PATH_TO_COPIED_SPACE_AGE_SAVE`
builds isolated 1,000-, 10,000- and 50,000-chest maps, each with 48 randomized
stacks per chest. Seed 20261024 fixes item, quality and quantity selection.
The fixture uses ordinary steel chests plus every logistic chest type, no
logistic networks or inserters, and non-spoiling visible items. It verifies exact
per-item totals before saving. This tests dense inventory reads; it is not a
substitute for a moving, working factory.

The runner compares the same save with the new stock tick enabled and disabled,
while keeping the rest of Production Flow enabled. Each pair runs 3 x 3,600
updates. It records native `--benchmark-verbose all` timings and excludes the
first 300 updates of each repetition from steady-state mean/p95/p99/max.
Closed-window and open Balance/Everything pairs distinguish background sampling
from UI refresh. Benchmark players are disconnected, so the injected test hook
calls the normal five-second UI refresh explicitly. These headless benchmarks
measure simulation/GUI script cost, not rendering FPS. Normal play caps at 60 UPS;
compare update times with the 16.67 ms budget rather than treating uncapped UPS as
a promised game speed. Laptop scheduling, thermals and garbage collection add
noise; isolated maxima are not deterministic upper bounds.

Use `--stage tests/out/stock-stress-TIMESTAMP --benchmark-only --open` to repeat
existing maps. `--capture` records the native Balance list and a chest inventory.
Stage saves, logs, screenshots, source hashes and results stay under `tests/out`.
Test hooks are injected into private mod copies and never included in release ZIPs.
The separate `tests/save_test.py --phase audit` also verifies wooden/iron chests,
all logistic chest types, mixed qualities and no-network stock on a Space Age copy.


For the five-minute cooldown, use at least `--ticks 40000` when checking scan
cadence so a run includes more than one complete cycle. The native hook asserts
that consecutive completed scans are never less than five game minutes apart.
Keep older high-cadence results separately: the per-active-tick budget remains 32,
but long-run average work is reduced by the cooldown after each complete scan.


`python tests/stock_stress.py --stage PATH_TO_EXISTING_STRESS_STAGE --settings-check`
checks the runtime-global setting in the native engine using its existing
1,000-chest fixture. It verifies the default, edits between 1 and 5 minutes,
rescheduling through the real setting-change event, and retention of an active
scan. This is a functional check, not a performance benchmark. Offline tests also
verify the setting declaration (1-minute minimum, 5-minute default), increasing
and decreasing the cooldown, and applying a new interval after a scan finishes.

`python tests/transport_benchmark.py --open-tab balance --baseline-fixes combined`
builds a disposable native save with 32,768 transfer boundaries and ten real
empty surfaces, then compares closed and open Balance cases for three 40,000-update
runs each. Its private baseline restores full-retention transfer queries and the
previous statistics allocation functions; the report names the exact baseline
commit and records source, settings, save and raw timing hashes. This measures
the combined changes, rather than attributing the timing difference to either
change individually. Use `--baseline-fixes f2` or `f6` for isolated comparisons.
`--offline-check` validates fixtures and hooks without launching Factorio.
