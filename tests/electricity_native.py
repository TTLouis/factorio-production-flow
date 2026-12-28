"""Capture the electricity UI on an isolated Space Age map at 1920×1080."""
import argparse
from datetime import datetime
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

from cells_native import is_complete_png
from gui_interaction import PROFILE, ROOT, TESTS, digest


COMMON_SHOTS = ("balance", "ordinary-cell-flow", "ordinary-cell-editor")
POWER_SHOTS = ("ordinary-cell-power", "balance-electricity-network", "plant-editor",
               "generator-only-power", "generator-only-flow", "balance-electricity-starred-problems",
               "balance-electricity-history-1m")
MATRIX_SHOTS = ("balance-deficit", "balance-deficit-history", "power-deficit-overflow",
                "power-internal-grid", "flow-internal-grid", "balance-cell-machines-electricity",
                "balance-cell-entries-electricity", "balance-electricity-jump-flyout",
                "balance-electricity-history-jump-flyout")
HOOK = "  ForceScope.each(tick_team, e.tick)"


def tree_hashes(root):
    return {path.relative_to(root).as_posix(): digest(path)
            for path in sorted(root.rglob("*")) if path.is_file()}


def await_captures(game, log, screenshots):
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        output = log.read_text(encoding="utf-8", errors="replace")
        if game.poll() is not None or "Error while" in output or "Error ModManager" in output:
            raise RuntimeError(output[-6000:])
        if "ELECTRICITY NATIVE PASS" in output and all(is_complete_png(path) for path in screenshots):
            for line in output.splitlines():
                if "ELECTRICITY NATIVE" in line:
                    print(line, flush=True)
            return
        time.sleep(0.25)
    missing = [path.name for path in screenshots if not is_complete_png(path)]
    raise TimeoutError(f"See {log}. Incomplete screenshots: {missing}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path,
                        default=Path("D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe"))
    parser.add_argument("--source", type=Path, default=ROOT / "mod/production-flow")
    parser.add_argument("--baseline", action="store_true", help="Capture just the shared pre-change views")
    parser.add_argument("--locale", default="en", help="Factorio client locale (default: en)")
    parser.add_argument("--ui-scale", type=float, default=1.0, help="Manual UI scale (default: 1.0)")
    parser.add_argument("--scenario", choices=("default", "matrix"), default="default",
                        help="Add Balance deficit, map locator, and Cells Power overflow captures with matrix")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]+)*", args.locale):
        parser.error("--locale must be a Factorio locale code such as en, ru or zh-CN")
    if not math.isfinite(args.ui_scale) or args.ui_scale <= 0:
        parser.error("--ui-scale must be a positive, finite number")
    if args.baseline and args.scenario == "matrix":
        parser.error("--scenario matrix requires the electricity implementation")
    exe, source = args.exe.resolve(strict=True), args.source.resolve(strict=True)
    stage = TESTS / "out" / datetime.now().strftime("electricity-native-%Y%m%d-%H%M%S-%f")
    target = stage / "mods/production-flow"
    protected = [PROFILE / name for name in
                 ("config/config.ini", "mods/mod-list.json", "mods/mod-settings.dat", "player-data.json")]

    def hash_profile():
        return {str(path): digest(path) if path.is_file() else None for path in protected}

    before = hash_profile()
    source_before = tree_hashes(source)
    mode = "baseline" if args.baseline else "final"
    enabled = ("base", "elevated-rails", "quality", "recycler", "space-age", "production-flow")
    manifest = {
        "mode": mode, "source": str(source), "source_sha256": source_before,
        "fixture_sha256": {name: digest(TESTS / name) for name in ("electricity_native.py", "electricity_native.lua")},
        "profile_sha256": before, "enabled_mods": enabled,
        "language": args.locale, "resolution": [1920, 1080], "ui_scale": args.ui_scale,
        "scenario": args.scenario,
    }
    stage.mkdir(parents=True)
    print(stage, flush=True)
    names = COMMON_SHOTS if args.baseline else COMMON_SHOTS + POWER_SHOTS
    if args.scenario == "matrix":
        names += MATRIX_SHOTS
    screenshots = [stage / "script-output/electricity" / f"{name}.png" for name in names]
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    env = dict(os.environ, SteamAppId="427520", SteamGameId="427520")
    try:
        shutil.copytree(source, target)
        if tree_hashes(target) != source_before:
            raise RuntimeError("The isolated source copy differs from the original source")
        shutil.copyfile(TESTS / "electricity_native.lua", target / "scripts/electricity_native.lua")
        control = target / "control.lua"
        code = control.read_text(encoding="utf-8")
        if code.count(HOOK) != 1:
            raise RuntimeError(f"Expected a single tick hook in {control}")
        fixture = 'local ElectricityTest = require("scripts.electricity_native")\n'
        modules = "nil, nil"
        if not args.baseline:
            fixture += 'local ElectricityTestMetrics = require("scripts.electricity")\n'
            fixture += 'local ElectricityTestBalance = require("scripts.electricity_balance")\n'
            modules = "ElectricityTestMetrics, ElectricityTestBalance"
        options = f'{{locale = "{args.locale}", scale = {args.ui_scale}, scenario = "{args.scenario}"}}'
        call = f"\n  ElectricityTest.tick(UI, {modules}, {options})"
        control.write_text(fixture + code.replace(HOOK, HOOK + call), encoding="utf-8")
        (stage / "mods/mod-list.json").write_text(json.dumps({"mods": [
            {"name": name, "enabled": True} for name in enabled
        ]}), encoding="utf-8")
        (stage / "config.ini").write_text(
            f"[path]\nread-data={exe.parents[2].as_posix()}/data\nwrite-data={stage.as_posix()}\n"
            "[graphics]\nfull-screen=false\n[other]\nautosave-interval=0\n"
            f"[interface]\nui-scale-mode=manual-pixels\ncustom-ui-scale={args.ui_scale:g}\n"
            f"[general]\nlocale={args.locale}\n[sound]\nmaster-muted=true\nmaster-volume=0\n",
            encoding="utf-8")
        map_gen = stage / "map-gen.json"
        map_gen.write_text(json.dumps({"width": 64, "height": 64, "seed": 3, "peaceful_mode": True}),
                           encoding="utf-8")
        common = [str(exe), "--config", str(stage / "config.ini"), "--mod-directory", str(stage / "mods"),
                  "--disable-audio"]
        manifest["engine"] = subprocess.check_output(common + ["--version"], text=True,
                                                     startupinfo=startup, env=env)
        save = stage / "fixture.zip"
        with (stage / "create.log").open("w", encoding="utf-8") as stream:
            subprocess.run(common + ["--create", str(save), "--map-gen-settings", str(map_gen)],
                           stdout=stream, stderr=subprocess.STDOUT, env=env, startupinfo=startup,
                           check=True, timeout=120)
        manifest["fixture_save_sha256"] = digest(save)
        log = stage / "native.log"
        with log.open("w", encoding="utf-8") as stream:
            game = subprocess.Popen(common + ["--load-game", str(save), "--window-size", "1920x1080",
                                    "--disable-migration-window", "--force-graphics-preset", "low"],
                                    stdout=stream, stderr=subprocess.STDOUT, env=env, startupinfo=startup)
            try:
                await_captures(game, log, screenshots)
            finally:
                if game.poll() is None:
                    game.terminate()
                game.wait(timeout=30)
        manifest["passed"] = True
    finally:
        manifest["screenshots_sha256"] = {path.name: digest(path) for path in screenshots if is_complete_png(path)}
        manifest["source_unchanged"] = tree_hashes(source) == source_before
        manifest["profile_unchanged"] = hash_profile() == before
        (stage / "evidence.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        if not (manifest["source_unchanged"] and manifest["profile_unchanged"]):
            raise RuntimeError(f"The source or live profile changed. See {stage / 'evidence.json'}")


if __name__ == "__main__":
    main()
