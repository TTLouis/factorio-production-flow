# Production Flow

## Short description

Find production shortages, inspect electric grids, and group machines into cells. Follow recipes in interactive Sankey charts, compare output with capacity, and track train cargo and shipments in Space Age and Space Exploration. Export charts as PNGs with Factorio-style recipe cards.

## Mod page description

**Where did all your green circuits go?** Select electronic circuits in **Balance** to see what makes them, which recipes use them, and how long your stock might last. Follow a branch into **Focus** to trace the ingredients behind each recipe.

Production Flow works with base Factorio, Space Age and Space Exploration. Space Age and Space Exploration each add their own **Transfers** views.

![Copper cable and stone tablets feed electronic circuits on Nauvis. The largest outgoing branch supplies advanced circuits.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/47-balance-circuits.png)

### Find a shortage

Sort by deficit or time to empty. **Made**, **Used** and **Net** show whether production keeps up with demand. A deficit matters more when the buffer is almost empty. Turn on **Details** for utilisation and stock trends, star frequently used materials, or set a watch for a low rate or dwindling supply.

Switch to **History** to see when demand changed. The charts share a timeline, so you can compare production, consumption and chest stock at the same moment. Green markers show confirmed imports in Space Age or Space Exploration. Choose a period from one minute to 1,000 hours.

![Electronic circuit use falls while production continues. The lower charts show the change in net rate and stock.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/50-balance-history.png)

### Follow the power

Select an **Electricity** row in Balance to see which generators supply that grid and which machines draw the most power. Open **Map locations** to jump to a landmark pole or a cluster of generators. You can inspect a space platform’s grid, too.

![Grid 22 supplies 1.77 GW. The chart connects steam turbines, solar panels and other generators to the equipment drawing power.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/48-grid-flow.png)

Check **History** to see if generation kept up through the night. Compare supply satisfaction with net power and stored energy to see whether the accumulators are charging or draining.

![One minute of generation, consumption, net power and accumulator charge on Grid 22.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/51-grid-history.png)

Select a power plant as an **Electricity production** cell. Its **Power** tab compares measured and rated generation, load, full-speed draw and energy reserves. A separate grid that starts the pumps appears as **Internal**, so you can inspect it without counting its generation toward the plant’s external output.

![A steam plant’s Power tab lists its connected grids beside a map of the equipment.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/54-power-internal-grid.png)

### Compare production lines

Open **Cells**, click **+** and drag over a production area. The editor suggests a name, icon, inputs and outputs. Add subdivisions with **+** on the saved cell’s Flow toolbar. Select **All** to see which parts of the factory supply each other.

![The factory overview connects production cells for materials including batteries and rocket control units.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/43-cells-all.png)

Choose **Measured** to see what the machines actually produced. A loop in an oil refinery is easier to follow when you can see which fluids return to the process and which leave the cell.

![Crude oil and water feed refining and cracking. The right edge shows the outputs that leave the cell.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/49-oil-processing.png)

Switch to **Capacity** to check the machine ratios at full speed. In this inserter cell, the ratio check shows that copper cable supply limits the machines using it to 22% of full speed.

![The inserter assembly cell shows its production chain and a copper cable shortage.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/55-capacity-ratio.png)

In **Balance**, choose **Cells as entries** to compare whole cells or **Cell machines only** to restrict the measurements to the equipment in a cell. Both include power and heat. Cell electricity history follows a connected grid. Per-cell material history covers crafting machines.

Use **Map** to locate the machines, stops and buffers in a cell, then jump to the area in remote view. For a guided example, open **Tips and tricks → Production Flow** in Factorio.

![The Iron Sheets subdivision is outlined among the rail blocks of a working factory.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/56-cells-map.png)

### Check train deliveries

Include train stops and their buffer chests or tanks when selecting a cell, or link them later in the editor. **Train stops** shows buffer stock, station limits and trains that are scheduled, approaching or stopped. Select a train to preview it or jump to it.

![The selected petroleum gas stop shows its loading buffer, scheduled trains and a preview of the stopped train.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/41-train-stops.png)

In **Train History**, compare the time between visits or switch to **Events** to compare deliveries side by side. Expand an automatic visit for the cargo exchanged by item quality and fluid. Hover a train rate to see how often trains would have to arrive to keep up.

![The visit log and train rates show the cargo exchanged and the service needed for a cell.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/57-train-rate-outputs.png)

### Trace a recipe to its machines

**Focus** follows a single item or fluid upstream and downstream. Click a recipe to see the formula, craft rate, ingredients, products and running machines. Use **Back**, **Forward** or **Last visits** to revisit a material.

![Follow electronic circuits from their ingredients to advanced circuits, inserters and other consumers.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/52-focus-circuits.png)

**Full Sankey** shows the wider recipe network on one surface. Click a material in the overview to jump to it. Selecting a bar pins its rate card and dims unrelated branches. Hover a ribbon for the rates behind that connection.

![Electronic circuits stay highlighted inside the factory network, with the overview and rate card on the right.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/53-full-sankey.png)

Alt-click a material to open its history. Pin two cards to compare their rates while you explore the chart. Fold a card to its title bar when you need more room.

![Two pinned rate cards compare production and use on the same chart.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/58-rate-card-two-pins.png)

Open **Machine status** from Balance or Focus to check for blocked outputs, missing inputs or power problems. Click a machine or drill icon on a rate card to preview the equipment and jump to it in remote view.

![A machine preview opens over the chart while the selected material’s rates remain visible.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/59-rate-card-machine-preview.png)

For mined materials, **Resource patches** compares current drill capacity with measured production over the selected period. Use the map button beside a patch to visit it.

![The copper ore card lists individual mining patches with rates and map controls.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/60-mining-card-1-bottom.png)

### Follow platform cargo in Space Age

Choose a platform in **Transfers → Flow** to see where cargo was loaded, made aboard, unloaded or kept aboard. Star the platforms you check regularly.

![A platform loads at four planets, processes ore aboard and unloads at five destinations.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/32-transfers-export.png)

Switch to **History** to find gaps between deliveries. **Time** preserves the intervals. **Events** puts exchanges side by side. Expand a delivery to see the contents of the pod.

![Cargo exchanges appear above the delivery log, with one exchange expanded to show its contents.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/34-transfers-history.png)

### Track shipments in Space Exploration

Group cargo rocket and delivery cannon routes by **Transport** or **Items**. Click a ribbon to see the shipment history. Expand a shipment to inspect its contents, measured losses and available links to the sender or receiver.

![Incoming and outgoing routes connect Nauvis with other zones by rocket and delivery cannon.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/38-se-transfers-flow.png)

Open **Items** to compare shipments with local production, use and chest stock. Select a material to see how the supply changed over time.

![The selected material’s history appears beside quantities sent and received.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/39-se-transfers-items.png)

Received quantities are measured when a rocket lands on a pad with enough room or a delivery chest catches a cannon package. Receipts stay unknown for full-pad landings, off-pad landings and spilled packages. Delivery cannon tracking requires Space Exploration 0.7.64.

### Share a chart or export the data

Open **Export** beside **?** to see the formats available for the current view. For a PNG, choose **Compact** for the chart alone or **Tooltip cards** to include ingredients, craft times, products and running machines beside the recipes.

![A cellulose fiber export includes recipe details alongside the flow.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/45-export-tooltip-cards.png)

For a longer chain, **Chart + tier tooltips** places the cards below the matching columns. You can edit the filename, remember a save label and customize or hide the watermark.

![An eight-tier Focus chart keeps the recipe cards aligned beneath their tiers.](https://raw.githubusercontent.com/TTLouis/factorio-production-flow/main/docs/screenshots/46-export-tier-tooltips.png)

Save **PNG**, **SankeyMATIC** text, **CSV** or **JSON** in `script-output/production-flow/`, or copy text exports in-game. Balance CSV includes power rates in both cell modes. Standalone grid rows and their Flow and History views are available in-game only.

### Controls and chart settings

Under **Settings → Mod settings → Per player**, **Production Flow button** can keep the window button at the top left, move it to the shortcut bar, show both, or hide it (`/sankey` always works). Full Sankey also stays built across tab switches and short window closes so you can return without waiting for a redraw.

The chart overview shows the visible area as you pan and zoom. Scroll horizontally with Shift and the mouse wheel, wheel tilt, or Page Up and Page Down. For fewer elements to draw, turn off **Show Full Sankey overview bands** in map mod settings. The materials stay clickable and the viewport box stays visible. Use **Live Full Sankey overview box** in per-player mod settings to switch between the live box and native scrollbars.

Large **Cells Flow** and **Full Sankey** charts show up to 150 nodes and 300 links. Use **Refresh** to update an oversized chart. Enable **Bypass Sankey size limit** in the save’s map mod settings to draw the full chart on refresh.

The 24-color Sankey palette gives neighboring flows more contrast in dense charts. Hover a material bar to preview its rates. Enable **Detailed Full Sankey ribbons** in per-player mod settings to see recipe details when hovering over a ribbon. Thin return arrows show flows that loop back, such as recycling or circulating catalysts.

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

Available in English, Simplified Chinese (简体中文), Traditional Chinese (繁體中文), Russian (русский), Ukrainian (українська), and Belarusian (беларуская). All views, mod settings, help, tutorials, tooltips, and alerts follow your Factorio language setting.

**Feedback needed:** Try Production Flow in your factory and share what works, what is confusing, or what you would like improved. Feedback on Balance, chart readability, mod compatibility and performance is especially helpful. Leave a message in the [Mod Portal discussion](https://mods.factorio.com/mod/production-flow/discussion) or [GitHub Issues](https://github.com/TTLouis/factorio-production-flow/issues). For bugs, include your Factorio/mod versions, what you expected, what happened and a screenshot if possible.

Created by **TTLouis** under the **MIT license**. [Source code](https://github.com/TTLouis/factorio-production-flow)
