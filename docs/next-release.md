# Changes queued for the next release

Use this handoff to prepare the next version block in the [Factorio changelog](../mod/production-flow/changelog.txt). Add changes here as they land on `main`. Remove the entries carried into a version block when preparing that release.

## Sync `info.json` description with Mod Portal summary

`docs/mod-portal.md` and the live Mod Portal summary were updated after `0.4.23` to mention chart and data exports. Sync `mod/production-flow/info.json`'s `"description"` field with `docs/mod-portal.md` `## Short description` when bumping the next version.

## Preserve the Mod Portal Info edit for 0.4.20

The author already removed the separate Chinese, Russian, Ukrainian and Belarusian introductions from the Mod Portal Info page. Before the next publication, check that the [description used by the publisher](mod-portal.md) preserves this edit so the workflow does not restore those paragraphs. Keep the single language summary and all in-game translations. This page edit needs no changelog entry.
