# Production Flow

This file supplies the next Mod Portal description. The screenshots are native Factorio 2.1.24 captures at 100% UI scale.

## Short description

Find production shortages, inspect electric grids, and group machines into cells. Export interactive Sankey views as shareable PNGs with Factorio-style recipe cards. Track train cargo and shipments in Space Age and Space Exploration.

## Mod page description

**Where did all your green circuits go?** Follow the recipes using them, see whether production is keeping up, and check how long your chest stock will last. Group your machines into production cells to see how each part of the factory supplies the next.

**Supported game setups** include base Factorio, Space Age, and Space Exploration. Balance, Focus, Cells, and Full Sankey are available in all three. The optional Space Age and Space Exploration integrations add their own **Transfers** views.

Available in English, Simplified Chinese (简体中文), Traditional Chinese (繁體中文), Russian (русский), Ukrainian (українська), and Belarusian (беларуская). All views, mod settings, help, tutorials, tooltips, and alerts follow your Factorio language setting.

**Feedback needed:** Try Production Flow in your factory and share what works, what is confusing, or what you would like improved. Feedback on Balance, chart readability, mod compatibility and performance is especially helpful. Leave a message in the [Mod Portal discussion](https://mods.factorio.com/mod/production-flow/discussion) or [GitHub Issues](https://github.com/TTLouis/factorio-production-flow/issues). For bugs, include your Factorio/mod versions, what you expected, what happened and a screenshot if possible.

### Group your factory into production cells

Open **Cells**, click **+**, and drag over a production area. The editor suggests a name, an icon, inputs and outputs. Include train stops and their buffer chests or tanks in the same selection to link them, or add them in the editor. Open a saved cell and click **+** in its Flow toolbar to group part of the line into a subdivision. The parent chart shows how the subdivisions feed the rest of the line.

Open **Tips and tricks → Production Flow** for animated lessons on creating a cell, adding subdivisions, and linking train stops and buffers. The same section explains how to read the production charts and how the **Transfers** tab tracks cargo in Space Age and Space Exploration. Click **?** beside **+** in the Cells tab for more on how stop names and item or fluid icons help match buffers.

- **Flow** shows what a cell takes in and makes. Switch between **Measured** and **Capacity** to compare recorded production with what the machines could make at full speed. Choose **All** to compare net inputs and outputs across production stages.
- **Map** shows where the cell's machines, train stops and buffers are. See their outlines in the world and on the map, then jump to the area in remote view.
- **Train stops** shows stock in linked chests and tanks, which trains are scheduled, approaching or stopped, and how many trains the stop can accept. Select a train to preview it or jump to it.
- **Train History** shows when trains loaded or unloaded and how much cargo changed during recorded automatic visits. Switch between elapsed time and individual exchanges, then expand a visit to see amounts by item quality and fluid.
- **Train rates** show the material rate and train frequency needed to keep up. Hover a rate in Train Stops or Train History to see the calculation with your current numbers.

Select power equipment to create an **Electricity production** cell. Open **Power** for rated and measured generation, load, full-speed draw, connected grids, stored energy and a map overview. A dedicated wind or solar network that starts the pumps appears as **Internal** so you can find it while keeping its generation out of the plant’s external output. In **Flow**, trace the equipment, heat, steam and fuel behind that output in **Measured** or **Capacity** mode.

Large **All** and subdivision overviews build in stages to keep the game responsive. Their charts stay cached while you switch tabs.

Machines upgraded or rebuilt in the same spot can rejoin their cell. In Space Exploration, cells can follow a spaceship during launch or landing when their machines move together.

![All Cells Flow shows measured production across a K2SE factory, including battery and rocket control unit production](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/43-cells-all.png)

![The Iron ingot cell shows enrichment, smelting, casting and the returns from filtering dirty water](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/40-cells-flow.png)

![The Oil Processing cell shows crude oil refining and cracking into heavy oil, light oil and petroleum gas](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/44-cells-oil-processing.png)

![Train stops for the Oil Processing cell show import and export stations, buffer stock, and a preview of a stopped petroleum gas train](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/41-train-stops.png)

### Balance production and stock

Sort items and fluids by deficit or time to empty, then select one to inspect what makes and uses it. Star materials or groups to keep them handy, and set watches for a minimum production rate or time to empty.

The Underproducing, OK and Overproducing summaries help you scan the factory at a glance. Turn on **Details** to see utilisation and stock trends. The headings and filters stay visible as you scroll. Use **Refresh table** to reapply your filters and sort order.

![Balance Flow shows what makes and uses electronic circuits](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/30-balance-flow.png)

Click the material slot to search for an item or fluid. Browse familiar item categories or jump straight to the Fluids section.

Switch to **History** to compare Made, Used, Net, estimated use by product and chest stock for the same material. Green markers on the stock chart show confirmed imports from Space Age or Space Exploration. Hover to line up the charts at one point in time. Choose a production period from one minute to 1,000 hours.

![Balance History aligns production rates, net rate and chest stock](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/31-balance-history.png)

Select an **Electricity** row to inspect a standalone grid on the selected surface or a Space Age platform. **Flow** shows generation and demand. **History** charts generation, consumption and accumulator charge and shows live supply satisfaction. Use the map button’s **Map locations** to jump to the landmark pole or a generator cluster. **Cell machines only** and **Cells as entries** also show electricity, heat and power equipment’s material flows. Cell electricity history covers a connected grid. Per-cell material history covers crafting machines only.

### Follow platform cargo in Space Age

Pick a space platform in **Transfers → Flow** to see where it loads and unloads cargo. Follow the ribbons to inspect what moved on each route. The platform card shows how much was loaded, made aboard, unloaded, and kept aboard. Star your regular platforms to keep them at the top.

![Transfers Flow shows a platform loading at four planets, unloading at five and processing ore aboard](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/32-transfers-export.png)

Open **History** to see when cargo moved. Switch to **Time** to see the gaps between deliveries, or **Events** to put recorded cargo exchanges side by side. Expand a delivery in the log to see what was in the pod.

### Track shipments in Space Exploration

- **Flow** maps cargo rocket and delivery cannon routes into and out of the selected surface. Group routes by **Transport** or **Items**, then click a ribbon to open its shipment history.
- **Items** compares quantities sent and received with local production, usage, and chest stock. Select a material to see how its supply and stock changed over time.
- **History** shows shipments by elapsed **Time** or as a compact sequence of **Events**. Expand a shipment to see its contents and any measured losses. Jump to the sender or receiver when its location is available.

![Space Exploration Transfers Flow shows cargo rocket and delivery cannon routes into and out of Nauvis, with zone details](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/38-se-transfers-flow.png)

Received quantities are measured when a rocket lands on a pad with enough room or a delivery chest catches a cannon package. Receipts stay unknown for full-pad landings, off-pad landings, and spilled packages. Delivery cannon tracking requires Space Exploration 0.7.64.

### Explore recipes and inspect machines

Use **Focus** to trace the inputs and consumers of one item or fluid. Open **Machine status** from Balance or Focus to check for missing inputs, blocked outputs or power issues, and preview a machine before jumping to it.

Use **Back**, **Forward** or **Last visits** to revisit materials in Focus. Zoom, Fit and Show labels are on the chart toolbar. Hover a ribbon to see its total flow and rates by recipe, or use the gear for more chart settings.

![Focus traces the recipes connected to electronic circuits](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/35-focus-circuit.png)

**Full Sankey** shows recipe flows across one surface. Click a material bar to pin its rate card, click a recipe bar in Full Sankey or Focus to inspect its craft rate, formula, running machines, ingredients and products, or click a material in the chart overview to jump to it. The card shows Made, Used and Net history and the recipes making and using the material. Recent history stays visible if the bar drops out of the chart. Open **Focus**, **Balance** or **Machines** from the card, or use its three-dot menu for chart edits.

Under **Settings → Mod settings → Per player**, **Production Flow button** can keep the window button at the top left, move it to the shortcut bar, show both, or hide it (`/sankey` always works). Full Sankey also stays built across tab switches and short window closes so you can return without waiting for a redraw.

Alt-click a material to open its rate history in a flyout. Pin multiple flyouts to compare materials and fold them when you need more chart space. Click a machine or drill icon in the Full Sankey rate card to preview it and jump to it in remote view.

The chart overview shows the visible area as you pan and zoom. Scroll horizontally with Shift and the mouse wheel, wheel tilt, or Page Up and Page Down. For fewer elements to draw, turn off **Show Full Sankey overview bands** in map mod settings. The materials stay clickable and the viewport box stays visible. Use **Live Full Sankey overview box** in per-player mod settings to switch between the live box and native scrollbars.

Large **Cells Flow** and **Full Sankey** charts show up to 150 nodes and 300 links. Use **Refresh** to update an oversized chart. Enable **Bypass Sankey size limit** in the save’s map mod settings to draw the full chart on refresh.

The 24-color Sankey palette gives neighboring flows more contrast in dense charts. Hover a material bar to preview its rates. Enable **Detailed Full Sankey ribbons** in per-player mod settings to see recipe details when hovering over a ribbon. Thin return arrows show flows that loop back, such as recycling or circulating catalysts.

![Full Sankey shows the chart overview and a pinned material rate card](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/42-full-sankey-breakdown.png)

### Export charts and data

Click the **Export** button beside **?** in the title bar to see which exports are available for the current view. Save **PNG**, **SankeyMATIC** text, **CSV**, or **JSON** files in `script-output/production-flow/`, or copy text exports in-game. Choose between **Compact** PNGs, inline Factorio-style **Tooltip cards** (ingredients, crafting time, products, and running machines), or a **Chart + tier tooltips** layout aligned under each tier column. You can set a remembered save label, edit filenames, and toggle or customize the export watermark.

Balance table **CSV** includes power rates in **Cell machines only** and **Cells as entries**. Standalone electricity grid rows and their **Flow** and **History** tabs are live in-game views.

![Exported Balance Flow PNG using inline Tooltip cards shows Cellulose fiber recipes, ingredients, products, and running machines](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/45-export-tooltip-cards.png)

![Exported Focus PNG using Chart + tier tooltips pairs a compact eight-tier chain with tier-aligned recipe tooltips underneath](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/46-export-tier-tooltips.png)

### How the calculations work

- **Made, Used and Net.** Made and Used are changes in Factorio's production counters for the selected surface, divided by the recorded duration. Net is Made minus Used. The default period is ten minutes. While a period fills, rates use the history recorded so far. That history survives saving and loading.
- **Recipe connections.** Production Flow samples completed crafts on tracked machines. It uses ingredient amounts and expected product yields to estimate rates for each recipe link, accounting for productivity and the expected yield of probabilistic outputs. Recipe estimates can differ from the measured totals.
- **Selected-material usage.** The **Uses** side shows how much of the selected material each recipe consumes. A recipe running at ten normal crafts per second and using two iron plates per craft consumes twenty iron plates per second.
- **Utilisation and status.** The mod compares observed normal craft rates with the capacity of the current machines, based on crafting speed and recipe time. A net difference within 5% of the larger Made or Used rate counts as roughly balanced. Machine, recipe or module changes can affect comparisons with historical activity. Treat utilisation warnings as clues about where to look.
- **Stock and Empty in.** Stock counts items of all qualities in ordinary and logistic chests on the selected surface, including chests outside a logistic network. Cargo in landing pads, platform hubs, loaded silos and eligible cargo pods also counts. Items stored without recent activity appear as **Stock only**. Production rates refresh every five seconds. Inventory reads are spread across ticks, with a configurable wait after each completed scan of one game minute minimum and five by default. A dash means stock is unavailable, and zero means measured empty. **Empty in** uses the recent drain from up to seven completed scans, or the net production deficit when no drain is measured. Seven scans span about 30 game minutes at the default interval or six at the minimum, with longer spans on large maps. Empty time assumes the current drain continues. Items moving between inventories during a scan can affect the sample.
- **Ribbon widths.** Proportional mode scales widths by rate, while compressed mode uses the square root of the rate. Thin flows have a minimum visible width and fluids use a separate scale. Compare widths within the same material because different materials can use different units.

Open the **?** button in-game for help with controls, measurements and chart limits. See [how the calculations work](https://github.com/TTLouis/factorio-production-flow/blob/main/docs/calculations.md) for more detail.

### Compatibility and scope

Requires **Factorio 2.1**. Space Age and Space Exploration are optional integrations that enable Transfers. Production history and cargo tracking fill as the mod observes activity. Production charts show recipe relationships on a single surface, and Transfers records observed cargo shipments between surfaces, with the measurement limits described above. Broader modpack compatibility, multiplayer and large-factory performance are still being tested.

**Chart renderer** is under **Settings → Mod settings → Startup**. **GUI sprites** is the default and keeps chart colours independent of night vision. **Camera (remove night vision tint)** uses neutral night vision throughout the game while keeping the scene brighter. **Camera (keep night vision tint)** preserves the equipment's original colours, which can also tint charts drawn by the camera. Restart Factorio to apply the change.

Created by **TTLouis** under the **MIT license**. [Source code](https://github.com/TTLouis/factorio-production-flow)
