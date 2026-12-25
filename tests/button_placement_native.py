"""Native check of the per-player button placement setting (1920x1080, 100% scale).

Stages: the unchanged build (--source-ref) for comparison captures, the working
tree in every mode, a save from the unchanged build upgraded to the working tree,
and a private simulation with two players. Windows stay hidden. Shortcut presses
dispatch the registered handler; they are not engine mouse input.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
from zipfile import ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / 'tests'
MOD = ROOT / 'mod/production-flow'
PROFILE = Path(os.environ['APPDATA']) / 'Factorio'
COMPANION = 'ssk-placement-companion'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def copy_source(target, ref):
    if ref:
        data = subprocess.check_output(['git', 'archive', '--format=zip', ref, 'mod/production-flow'], cwd=ROOT)
        with ZipFile(io.BytesIO(data)) as archive:
            for name in archive.namelist():
                if not name.endswith('/') and not name.startswith('mod/production-flow/tools/'):
                    path = target / Path(name).relative_to('mod/production-flow')
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(archive.read(name))
    else:
        shutil.copytree(MOD, target, ignore=shutil.ignore_patterns('tools'))


def prepare(stage, exe, ref=None, simulation=False, instrument=True, language='en'):
    target = stage / 'mods/production-flow'
    if target.exists():
        shutil.rmtree(target)
    copy_source(target, ref)
    sources = {p.relative_to(target).as_posix(): digest(p) for p in sorted(target.rglob('*')) if p.is_file()}
    info = json.loads((target / 'info.json').read_text(encoding='utf-8'))
    package = stage / f"candidate-{'ref' if ref else 'worktree'}.zip"
    with ZipFile(package, 'w', ZIP_DEFLATED) as archive:
        for name in sources:
            archive.write(target / name, f"{info['name']}_{info['version']}/{name}")
    (stage / 'manifest.json').write_text(json.dumps({'source_ref': ref, 'candidate_sha256': digest(package),
        'engine': subprocess.check_output([str(exe), '--version'], text=True), 'source_sha256': sources}, indent=2))
    if instrument:
        shutil.copyfile(TESTS / 'button_placement_native.lua', target / 'scripts/button_placement_native.lua')
        (target / 'scripts/button_placement_mode.lua').write_text(f'return {{baseline={str(bool(ref)).lower()}}}\n')
        control = target / 'control.lua'
        source = 'local PlacementTest = require("scripts.button_placement_native")\n' + control.read_text(encoding='utf-8')
        if simulation:
            source += '\nPlacementTest.install_simulation()\n'
            with (target / 'data-final-fixes.lua').open('a', encoding='utf-8') as stream:
                stream.write('''
data.raw["utility-constants"].default.main_menu_simulations = { placement = { generate_map = true, checkboard = false,
  length = 36000, mods = {"production-flow"}, init = "",
  update = [[local ok, err = pcall(remote.call, "ssk-placement-simulation", "tick")
    if not ok then log("BUTTON PLACEMENT FAILURE " .. tostring(err)) end]] } }
''')
        else:
            needle = '  ForceScope.each(tick_team, e.tick)'
            assert source.count(needle) == 1
            source = source.replace(needle, needle + '\n  PlacementTest.tick()')
        control.write_text(source, encoding='utf-8')
    companion = stage / 'mods' / COMPANION
    companion.mkdir(exist_ok=True)
    (companion / 'info.json').write_text(json.dumps({'name': COMPANION, 'version': '0.0.1', 'title': 'Fixture',
        'author': 'test', 'factorio_version': info['factorio_version'], 'dependencies': ['base']}))
    (companion / 'control.lua').write_text(f'''local mod_gui = require("mod-gui")
remote.add_interface("{COMPANION}", {{ add = function(index)
  mod_gui.get_button_flow(game.get_player(index)).add {{ type = "sprite-button", name = "companion", sprite = "item/radar",
    style = mod_gui.button_style }}
end }})
''')
    enabled = ('base', 'production-flow', COMPANION)
    (stage / 'mods/mod-list.json').write_text(json.dumps({'mods': [{'name': n, 'enabled': n in enabled}
        for n in (*enabled, 'space-age', 'elevated-rails', 'quality', 'recycler')]}))
    (stage / 'config.ini').write_text(
        f'[path]\nread-data={exe.parents[2].as_posix()}/data\nwrite-data={stage.as_posix()}\n'
        '[graphics]\nfull-screen=false\n[other]\nautosave-interval=0\nhide-achievement-popups=true\n'
        '[interface]\nui-scale-mode=manual-pixels\ncustom-ui-scale=1\nshow-tips-and-tricks-notifications=false\n'
        f'[general]\nlocale={language}\n[sound]\nmaster-volume=0\nmaster-muted=true\n')
    (stage / 'map-gen.json').write_text(json.dumps({'width': 64, 'height': 64, 'seed': 3, 'peaceful_mode': True}))


def options(stage, exe):
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    return ([str(exe), '--config', str(stage / 'config.ini'), '--mod-directory', str(stage / 'mods')],
            {'stderr': subprocess.STDOUT, 'startupinfo': startup,
             'env': dict(os.environ, SteamAppId='427520', SteamGameId='427520')})


def create(stage, exe):
    command, kwargs = options(stage, exe)
    with (stage / 'create.log').open('w') as stream:
        subprocess.run(command + ['--create', str(stage / 'fixture.zip'), '--map-gen-settings',
            str(stage / 'map-gen.json')], stdout=stream, check=True, timeout=120, **kwargs)


def play(stage, exe, marker, load=True):
    command, kwargs = options(stage, exe)
    command += ['--load-game', str(stage / 'fixture.zip')] if load else []
    command += ['--window-size', '1920x1080', '--disable-audio', '--disable-migration-window',
                '--force-graphics-preset', 'low']
    log_path = stage / 'native.log'
    with log_path.open('w') as stream:
        process = subprocess.Popen(command, stdout=stream, **kwargs)
        try:
            deadline = time.monotonic() + 70
            while time.monotonic() < deadline:
                log = log_path.read_text(encoding='utf-8', errors='replace')
                if marker in log:
                    time.sleep(1.5)  # let the last screenshot reach the disk
                    return
                if process.poll() is not None or 'Error' in log or 'BUTTON PLACEMENT FAILURE' in log:
                    raise RuntimeError(f'{stage}\n' + log[-4000:])
                time.sleep(.2)
            raise TimeoutError(f'{marker} never appeared: {stage}')
        finally:
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=30)


def captures(stage):
    folder = stage / 'script-output/button-placement'
    results = json.loads((folder / 'results.json').read_text())
    images = {name: folder / f'{name}.png' for name in results['states']}
    for path in images.values():
        if not path.is_file() or path.stat().st_size < 10000:
            raise RuntimeError(f'Missing native screenshot {path}')
    results['screenshots_sha256'] = {path.name: digest(path) for path in images.values()}
    (stage / 'evidence.json').write_text(json.dumps(results, indent=2))
    return results


PASS = 'BUTTON PLACEMENT NATIVE PASS'


def before(stage, args):
    prepare(stage, args.exe, args.source_ref)
    create(stage, args.exe)
    play(stage, args.exe, PASS)
    captures(stage)


def after(stage, args):
    prepare(stage, args.exe, language=args.language)
    create(stage, args.exe)
    play(stage, args.exe, PASS)
    captures(stage)


def upgrade(stage, args):
    prepare(stage, args.exe, args.source_ref, instrument=False)
    create(stage, args.exe)
    prepare(stage, args.exe, language=args.language)
    play(stage, args.exe, PASS)
    captures(stage)


def players(stage, args):
    prepare(stage, args.exe, simulation=True)
    play(stage, args.exe, 'BUTTON PLACEMENT PLAYERS PASS', load=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--exe', type=Path, default=Path('D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe'))
    parser.add_argument('--source-ref', default='HEAD', help='Unchanged build for comparison and upgrade stages')
    parser.add_argument('--language', default='en')
    stages = {f.__name__: f for f in (before, after, upgrade, players)}
    parser.add_argument('--stages', nargs='+', choices=stages, default=list(stages))
    args = parser.parse_args()
    root = TESTS / 'out' / datetime.now().strftime('button-placement-%Y%m%d-%H%M%S-%f')
    protected = [p for p in (PROFILE / 'mods/mod-list.json', PROFILE / 'mods/mod-settings.dat',
        PROFILE / 'config/config.ini', PROFILE / 'player-data.json', *MOD.rglob('*')) if p.is_file()]
    hashes = {p: digest(p) for p in protected}

    def one(name):
        stage = root / name
        stage.mkdir(parents=True)
        stages[name](stage, args)
        return name

    failures = []
    with ThreadPoolExecutor(max_workers=2) as pool:  # isolated stages, no timing measurements
        for name, job in [(name, pool.submit(one, name)) for name in args.stages]:
            try:
                print(f'PASS {job.result()}: {root / name}', flush=True)
            except Exception as error:
                failures.append(name)
                print(f'FAIL {name}: {error}', flush=True)
    changed = [str(p) for p, value in hashes.items() if not p.is_file() or digest(p) != value]
    print(f'Profile and source unchanged: {not changed} {changed or ""}')
    if failures or changed:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
