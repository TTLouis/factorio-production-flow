# How Production Flow calculates rates

Balance totals and recipe links use different measurements.

## Production and consumption

On the selected surface, the sampler records changes in Factorio's production
statistic counters. Made and Used divide those changes by the recorded duration.
Net = Made - Used. Net percentage = Net / max(Made, Used) * 100.
A 5% tolerance is used when classifying roughly balanced rates.

The default window is 600 seconds. Completed one-second samples are used for
that window; longer periods use coarser history. During warm-up, the denominator
is the history actually recorded, not an assumed full ten minutes.

## Recipe links and productivity

Recipe links come from observed completed-craft counters on assembling machines,
furnaces and rocket silos. Intervals whose recipe changed are discarded.
Completed-craft counters include productivity bonus crafts. The sampler uses
changes in the crafting and productivity progress bars to separate regular crafts
from bonus crafts before combining results across machines. It adds the force's
recipe research bonus to the machine's effects before applying the recipe cap.
While the game reports a full productivity bar, the sampler allows for the small
amount of progress the bar can hide before a bonus craft is paid out. When the sampled
productivity changes or the progress bars cannot explain the counter delta, the
sampler estimates the split from that machine's current productivity. Saved history
from before this change still uses its recorded productivity estimate.

Regular crafts use ingredients and produce the full recipe yield. Bonus crafts
produce only the productivity-eligible yield. The links use expected yields for
probabilistic products, and their sampling windows can differ from the game's
measured item and fluid totals.

Single-output recipes are represented as material-to-material connections.
Multi-output recipes can remain separate recipe nodes. Returned catalysts are
netted out of drawn links. A Balance consumer label reports consumption of the
selected material, not its output production rate.

In Balance Flow, a shared recipe's ingredients are divided among its products
in proportion to their net output rates. For example, a recipe that uses 12 ore/s
and makes 3 plates/s and 1 slag/s assigns 9 ore/s to plates and 3 ore/s to slag.
The calculation uses the numerical output rates even when a recipe makes both
items and fluids. This is an allocation convention. It cannot tell which input
physically became each product.

## Resource patches

The rate card groups drills targeting the same resource when their mining areas
overlap or are within two tiles of one another. Remaining ore counts each
reachable tile once. Untapped extensions of the deposit are outside the estimate.
For infinite resources, the card reports average yield. If more than 2,000 drills
target one resource, the patch figures cover only the sampled drills.

The current estimate uses working drills, their effective speed, mining time,
yield and productivity. Depletion time uses the resource drain rate, so extra
products from productivity do not shorten it. Required mining fluid depends
on the number of mining cycles. A change in drill activity can make these
estimates differ from the measured average over the selected period.

## Utilisation and warnings

Current crafting capacity sums crafting_speed / recipe_time over tracked machines.
Utilisation compares estimated normal crafts/s with that capacity. Current
machines and settings are compared with historical activity; changes in modules,
recipes or machine count can produce estimates over 100%.

Rates within the 5% tolerance can receive utilisation warnings: below 85% is
considered waiting; at least 95% is considered busy. These are diagnostic hints,
not direct observations of missing inputs, power, transport or demand. Source/sink
cases have separate handling when machine or stock data is unavailable.

## Stock, trend and time to empty

Stock sums physical item counts in inventories belonging to the player force on
the selected surface. It includes ordinary, logistic and temporary containers,
cargo landing pads, platform hubs, and the cargo inventory of loaded rocket
silos. It also includes pods awaiting launch from a hub or landing pad and
Space Exploration cargo containers left by off-pad landings. Requester and
buffer chests count even without a logistic network. Each eligible inventory
is visited once per scan and all qualities are combined.
No network availability or robot reservations are added or subtracted.
Player/vehicle inventories, machine buffers, belts, ground items, linked/infinity
chests and fluid tanks are excluded. Selection and production statistics do not
depend on storage. Positive stock without recent activity appears as Stock only.

The registry is collected on setup/rescan and maintained by build/clone events.
At most 32 registry entries are visited per tick. After completing a scan, the sampler waits
the configured Chest stock scan interval before starting the next one: minimum
1 game minute, default 5 (3,600 / 18,000 ticks). This runtime-global setting
reschedules idle scans from the last completion when changed. An active scan
finishes normally, then uses the new interval. This cooldown prevents
back-to-back scans on very large maps. Only complete
scans are published; individual inventories are read at different ticks, so items
moving between chests can cause temporary sampling discrepancies. The last seven
completed scans provide the trend, about 30 minutes at the default interval or about 6 minutes at the minimum,
longer for large scans, independently of
the production window. Deleted chests are removed on visit. The baseline is reset
on upgrade so the expanded scope does not create a false trend.
Balance shows the age of the last complete stock sample separately from its
five-second production-rate refresh. A dash means no completed sample or unsupported stock (fluids); an absent item in
a completed surface sample has measured zero chest stock.

Time to empty divides stock by the drain rate. A negative recent stock trend is
preferred; otherwise a production deficit supplies the drain estimate. This
assumes the current drain continues. The UI prefixes estimated times with ≈.

## Balance History

History uses the same measured production counters for the selected material
and surface. It groups rates into time buckets at the resolution available for
the selected period. The usage bands estimate the selected material consumed
to make the three largest identifiable outputs over that period. Each recipe
contributes once. Ambiguous outputs, smaller consumers and consumption outside
tracked crafting go into Other uses. The bands add up to measured Used.

Solid stock bars show the counts from completed chest scans. Between adjacent
scans, estimated bars follow the accumulated Made minus Used rate on that
surface and include observed cargo transfers when the mod can establish that
Factorio's production counters exclude those transfers. The estimate distributes
the difference needed to reach the next measured count across the interval.
After the latest completed scan, the chart uses recorded net rates and eligible
transfers to estimate current stock until another scan completes. Estimates
require rate history for the interval. Green markers show confirmed imports for
the selected material independently of the stock estimate.

## Transfers

**Space Age.** Transfers totals confirmed cargo pod deliveries for the player's force by
origin, destination and item. Each arrival is recorded once and combines item
qualities. Loading a platform and unloading it later are separate deliveries.
The view counts items delivered to the destination surface, including overflow
spilled there by a successful delivery. A station delivery whose manifest could
have changed through spoilage is skipped. The ledger starts collecting when
tracking is installed and retains up to 1,000 game hours or 32,768 confirmed
arrivals, whichever limit it reaches first.

**Space Exploration.** Transfers tracks cargo rocket and delivery cannon
dispatches. The received manifest for a rocket comes from its post-loss cargo
when the landing is matched to a pad and a full unload can be verified. For
delivery cannons, tracking requires Space Exploration 0.7.64 and records a receipt
when a matched package lands in a delivery chest without spilling. Full-pad and
off-pad rocket landings, spilled packages and unmatched deliveries leave the
receipt unknown. Cargo recovered from an off-pad landing can still appear in a
later physical stock scan.

## Widths, names and grouping

Proportional ribbons use rate-based widths. Compressed ribbons use the square
root of the rate after visual fluid scaling. Minimum visible widths keep small
flows legible. Ribbons with different source materials have different units;
their widths are not a conserved mass balance.

Charts default to individual item/fluid names. A molten-copper material is named
Molten copper; copper-plate output is Copper plate. The single-output casting
recipe is represented by that material connection. The inspector's Making line
lists recorded producing recipes, ordered by estimated output contribution.
Optional grouping is
unfinished and can aggregate those materials under broad categories such as
Vulcanus; those are category names, not recipe names or production locations.
