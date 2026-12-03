# Changes queued for the next release

Use this handoff to prepare the next version block in the [Factorio changelog](../mod/production-flow/changelog.txt). Add changes here as they land on `main`. Remove the entries carried into a version block when preparing that release.

## Features

- See the resource patches behind a mined material on its rate card. Each patch shows its drills, estimated rate, remaining ore and depletion time, or average yield for infinite resources. Patches that need a mining fluid show how much they use. Use the map button to view a patch remotely.
- Compare the current rate estimated from patches with the measured average.
- See measured mining as source bars in Full Sankey, Groups and Focus, coloured to match their ore. Hover for the rate, drills and required fluid.

## Gui

- Use the chart overview and details panels in Focus, as in Full Sankey. Hide or show them with one button in either chart.
- Charts meet the overview and details panels without a gap.
- Ores that mainly come from drills stay in the first column. Ores that need a mining fluid follow that fluid when it is shown.
- Recipes that recycle into a mined ore, such as dirty-water filtration, appear as return lines. Return lines go around labels where there is room.
- Space Exploration Transfers Flow opens on items. A saved choice is kept.
