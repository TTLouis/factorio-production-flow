# Changes queued for the next release

Use this handoff to prepare the next version block in the [Factorio changelog](../mod/production-flow/changelog.txt). Add changes here as they land on `main`. Remove the entries carried into a version block when preparing that release.

## Faster Sankey zoom, in-place window resize, and Ctrl + scroll zoom (next version bump candidate)

- Resizing the game window or changing UI scale now resizes the Production Flow window in place around the existing Sankey chart instead of rebuilding it (only refitting when **Fit** is pinned).
- Full Sankey keeps its zoom cache when switching tabs or briefly closing the window, so the first zoom after returning stays fast.
- Camera chart renderers (`camera` and `camera-original-tint`) now zoom smoothly via native camera zoom without redrawing polygons.
- The default GUI-sprites renderer rescales ribbon sprites in place, trims zoomed-out hover slices below 80%, and shows a pending cue (`110% …`) while finishing a zoom.
- Focus and Balance Flow zoom reuse the prepared graph instead of rebuilding it from sampler data.
- Hold `Ctrl` and scroll over the chart or its zoom controls to zoom in and out.

## Sync `info.json` description with Mod Portal summary

`docs/mod-portal.md` and the live Mod Portal summary were updated after `0.4.23` to mention chart and data exports. Sync `mod/production-flow/info.json`'s `"description"` field with `docs/mod-portal.md` `## Short description` when bumping the next version.

## Preserve the Mod Portal Info edit for 0.4.20

The author already removed the separate Chinese, Russian, Ukrainian and Belarusian introductions from the Mod Portal Info page. Before the next publication, check that the [description used by the publisher](mod-portal.md) preserves this edit so the workflow does not restore those paragraphs. Keep the single language summary and all in-game translations. This page edit needs no changelog entry.
