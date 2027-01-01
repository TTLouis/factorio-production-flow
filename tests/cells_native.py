"""Exercise manual cell selection on a new, muted native map and capture the GUI."""
import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

from gui_interaction import PROFILE, ROOT, TESTS, digest
from localization_check import install_native_support


def is_complete_png(path):
    if not path.is_file() or path.stat().st_size < 12:
        return False
    with path.open("rb") as stream:
        stream.seek(-12, 2)
        return stream.read() == bytes.fromhex("0000000049454e44ae426082")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", default="D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe")
    parser.add_argument("--source", type=Path, default=ROOT / "mod/production-flow",
                        help="Path to the mod source to copy into the isolated stage")
    parser.add_argument("--space-age", action="store_true", help="Include a native Bioflux burner loop")
    parser.add_argument("--history-only", action="store_true", help="Check and capture the Cells History subtab")
    parser.add_argument("--expect-legacy-both-status", action="store_true",
                        help="Expect Low activity for an empty input buffer at a Both stop")
    languages = sorted(path.name for path in (ROOT / "mod/production-flow/locale").iterdir() if path.is_dir())
    parser.add_argument("--language", choices=languages, default="en", help="Client language for native rendering")
    args = parser.parse_args()
    exe = Path(args.exe).resolve()
    stage = TESTS / "out" / datetime.now().strftime("cells-native-%Y%m%d-%H%M%S-%f")
    target = stage / "mods/production-flow"
    shutil.copytree(args.source, target, ignore=shutil.ignore_patterns("tools"))
    print(stage, flush=True)
    protected = [PROFILE / name for name in
                 ("config/config.ini", "mods/mod-list.json", "mods/mod-settings.dat", "player-data.json")]
    before = {str(path): digest(path) for path in protected if path.is_file()}
    manifest = {
        "engine": subprocess.check_output([str(exe), "--version"], text=True),
        "language": args.language,
        "source_sha256": {path.relative_to(target).as_posix(): digest(path)
                          for path in target.rglob("*") if path.is_file()},
        "fixture_sha256": digest(TESTS / "cells_native.lua"),
        "profile_sha256": before,
    }
    install_native_support(target, args.language, mod=target)
    shutil.copyfile(TESTS / "cells_native.lua", target / "scripts/cells_native.lua")
    # Read the engine's data-stage shortcut prototype. The runtime shortcut
    # API only reports availability for shortcuts with the "lua" action.
    with (target / "data-final-fixes.lua").open("a", encoding="utf-8") as data:
        data.write("""
local selection = require("shared.cell_selection")
local shortcut = assert(data.raw.shortcut[selection.tool])
assert(shortcut.action == "spawn-item" and shortcut.item_to_spawn == selection.tool)
assert(not shortcut.technology_to_unlock)
local tip = assert(data.raw["tips-and-tricks-item"]["production-flow-create-cell"])
assert(tip.simulation and tip.category == "production-flow" and tip.starting_status == "unlocked" and data.raw["tips-and-tricks-item-category"][tip.category])
local loader = table.deepcopy(data.raw["loader-1x1"]["loader-1x1"])
loader.name, loader.container_distance = "ssk-train-test-loader", 0.75
data:extend {loader}
""")
    control = target / "control.lua"
    hook = "  ForceScope.each(tick_team, e.tick)"
    translation_hook = "Cells.on_string_translated(e); UI.on_string_translated(e) end)"
    text = control.read_text(encoding="utf-8")
    assert text.count(hook) == 1
    assert text.count(translation_hook) == 1
    history_only = "true" if args.history_only else "false"
    text = text.replace(hook, hook + f"\n  CellTest.tick(UI, {history_only})")
    text = text.replace(translation_hook, "CellTest.on_translated(e); " + translation_hook)
    control.write_text('local CellTest = require("scripts.cells_native")\n' + text, encoding="utf-8")
    enabled = {"base", "production-flow"}
    bundled = ("space-age", "elevated-rails", "quality", "recycler")
    if args.space_age:
        enabled.update(bundled)
    (stage / "mods/mod-list.json").write_text(json.dumps({"mods": [
        {"name": name, "enabled": name in enabled}
        for name in ("base", "production-flow", *bundled)]}))
    manifest["enabled_mods"] = sorted(enabled)
    (stage / "config.ini").write_text(
        f"[path]\nread-data={exe.parents[2].as_posix()}/data\nwrite-data={stage.as_posix()}\n"
        "[graphics]\nfull-screen=false\n[other]\nautosave-interval=0\n[interface]\nui-scale-mode=manual-pixels\ncustom-ui-scale=1\n"
        f"[general]\nlocale={args.language}\n"
        "[sound]\nmaster-muted=true\nmaster-volume=0\n")
    (stage / "map-gen.json").write_text(json.dumps({"width": 64, "height": 64, "seed": 3, "peaceful_mode": True}))
    common = [str(exe), "--config", str(stage / "config.ini"), "--mod-directory", str(stage / "mods"), "--disable-audio"]
    save = stage / "fixture.zip"
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    env = dict(os.environ, SteamAppId="427520", SteamGameId="427520")
    try:
        with (stage / "create.log").open("w") as stream:
            subprocess.run(common + ["--create", str(save), "--map-gen-settings", str(stage / "map-gen.json")],
                           stdout=stream, stderr=subprocess.STDOUT, env=env, startupinfo=startup,
                           check=True, timeout=120)
        log = stage / "native.log"
        with log.open("w") as stream:
            game = subprocess.Popen(common + ["--load-game", str(save), "--window-size", "1920x1080",
                                    "--disable-migration-window", "--force-graphics-preset", "low"],
                                    stdout=stream, stderr=subprocess.STDOUT, env=env, startupinfo=startup)
            try:
                deadline = time.monotonic() + 240
                names = [
                    "suggestions.png", "draft.png", "saved.png", "missing.png", "overview.png",
                    "inside.png", "inside-capacity.png", "flow-settings.png", "map.png", "help-cells.png", "delete.png",
                    "recipe-returns.png", "recipe-returns-markers.png",
                    "refinery-editor.png", "refinery-inside.png", "refinery-overview.png",
                    "capacity-ratio.png", "ratio-help.png", "ratio-refresh.png", "split-discard.png",
                    "budget-limited.png", "budget-bypassed.png", "team-a.png", "team-b.png", "spectator-a.png", "spectator-b.png", "native-spectator.png", "observer-help.png",
                    "split-layout.png", "split-subdivision.png", "split-saved.png",
                    "split-inside-whole.png", "split-inside-step.png", "split-inside-whole-again.png",
                    "split-chart-open.png", "split-trail-all.png",
                ]
                markers = ["PRODUCTION CELLS NATIVE PASS", "CELL REPLACEMENT PASS", "CELL MEASURED PASS", "CELL CLONE PASS"]
                markers.append("RECIPE RETURNS NATIVE PASS")
                markers.append("CELL REFINERY BANDS PASS")
                markers.append("CHART BUDGET NATIVE PASS")
                markers.append("CELL SPLIT NATIVE PASS")
                markers.append("CELL NESTED NAVIGATION NATIVE PASS")
                markers.append("CELL RATIO NATIVE PASS")
                markers.append("TEAM CELLS NATIVE PASS")
                markers.append("SPECTATOR FORCE PICKER PASS")
                markers.append("SPECTATOR HELP PASS")
                markers.append("LOCALIZATION NATIVE PASS")
                if args.space_age:
                    names.extend(("bioflux-fuel.png", "bioflux-fuel-markers.png", "bioflux-editor.png", "bioflux-inputs.png"))
                    markers.append("CELL BIOFLUX FUEL PASS")
                names.extend(("train-rate-inputs.png", "train-rate-outputs.png", "train-rate-overflow.png",
                              "station-buffer-selector.png", "station-bidirectional-switch.png",
                              "history-bidirectional-all.png", "history-bidirectional-filtered.png", "history-shared-berth.png",
                              "history-shared-tooltips.png", "history-unknown-tooltips.png", "history-shared-dwell.png"))
                names.extend(f"review-{view}.png" for view in
                             ("train_stops", "train_history", "train-tooltips", "cells_flow", "balance", "focus", "sankey"))
                names.extend(("review-balance-settings.png", "review-balance-cell-recorded-settings.png",
                              "review-balance-cell-recorded.png", "review-balance-cell-recorded-ports.png", "review-balance-capacity.png",
                              "review-balance-capacity-settings.png", "review-balance-ports.png",
                              "review-balance-ports-settings.png", "review-balance-ports-deficits.png",
                              "review-balance-buffer-status.png",
                              "review-balance-both-input-buffer.png",
                              "review-balance-capacity-history.png", "review-balance-narrow-capacity.png",
                              "review-balance-narrow-settings.png", "review-balance-measured-details.png",
                              "review-balance-history-usage.png", "review-balance-history-totals.png",
                              "review-balance-history-poly-usage.png", "review-balance-history-poly-totals.png"))
                markers.append("BALANCE CELLS CAPACITY NATIVE PASS")
                both_status = "starved" if args.expect_legacy_both_status else "limited"
                markers.append(f"BALANCE BOTH INPUT BUFFER NATIVE PASS status={both_status}")
                markers.append("BALANCE LINKED TANK NATIVE PASS")
                markers.append("BALANCE STORAGE TANK STOCK NATIVE PASS")
                if args.space_age:
                    names.append("review-transfers.png")
                    markers.append("STACKED TRANSFER NATIVE PASS")
                markers.extend(("CELLS SUBTAB FALLBACK NATIVE PASS", "TRAIN LOADER NATIVE PASS",
                                "STATION RATES NATIVE PASS", "TRAIN RATES NATIVE PASS",
                                "FLUID ARRIVAL UNLOAD DEPARTURE NATIVE PASS", "TRAIN DIRECTIONAL TARGET NATIVE PASS",
                                "TRAIN HISTORY SHARED HANDOFF NATIVE PASS"))
                if args.history_only:
                    names = ["overview.png", "inside.png", "cell-history.png", "cell-history-grid.png",
                             "cell-history-heat.png", "cell-history-linked.png", "cell-history-measured.png",
                             "balance-cell-history-measured.png", "balance-tank-history.png",
                             "balance-chest-history.png", "stock-history-help.png"]
                    markers = ["CELL MEASURED PASS", "CELL HISTORY NATIVE PASS", "CELL STOCK HISTORY NATIVE PASS",
                               "LOCALIZATION NATIVE PASS"]
                screenshots = [stage / "script-output/cells" / name for name in names]
                while time.monotonic() < deadline:
                    output = log.read_text(encoding="utf-8", errors="replace")
                    if all(marker in output for marker in markers) and all(is_complete_png(p) for p in screenshots):
                        assert f"messages and plural cases; language={args.language}" in output
                        manifest["screenshots_sha256"] = {path.name: digest(path) for path in screenshots}
                        for line in output.splitlines():
                            if any(marker in line for marker in markers) or "STACKED TRANSFER " in line:
                                print(line)
                        break
                    if game.poll() is not None or "Error while running" in output:
                        raise RuntimeError(output[-5000:])
                    time.sleep(0.25)
                else:
                    raise TimeoutError(f"See {log}")
            finally:
                if game.poll() is None:
                    game.terminate()
                game.wait(timeout=30)
    finally:
        manifest["profile_unchanged"] = all(Path(path).is_file() and digest(Path(path)) == h for path, h in before.items())
        (stage / "evidence.json").write_text(json.dumps(manifest, indent=2))
        assert manifest["profile_unchanged"]
    print("CELL HISTORY CAPTURES PASS" if args.history_only else "PRODUCTION CELLS NATIVE PASS")


if __name__ == "__main__":
    main()
