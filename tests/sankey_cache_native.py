"""Native check of the Full Sankey tab and hidden-window cache.

Builds an engine-driven factory on a new map, then proves the cache across real
saves: each phase loads the previous phase's save in a fresh Factorio process,
including an upgrade and a downgrade of the mod. Uses isolated stages only.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import time
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / 'tests'
EXE = Path('D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe')
PROFILE = Path(os.environ['APPDATA']) / 'Factorio'
# The release immediately before Full Sankey caching. HEAD can already cache windows.
PRE_CACHE_RELEASE = 'v0.4.22'


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def replace(text, old, new):
    assert text.count(old) == 1, old
    return text.replace(old, new)


def install(stage, renderer, source_ref=None, version=None, **mode):
    """Stage the mod with this phase's hook. Only the staged copy is changed."""
    target = stage / 'mods/production-flow'
    if target.exists():
        shutil.rmtree(target)
    if source_ref:
        archive = stage / 'source.zip'
        with archive.open('wb') as stream:
            subprocess.run(['git', 'archive', '--format=zip', source_ref, 'mod/production-flow'], cwd=ROOT, stdout=stream, check=True)
        with ZipFile(archive) as z:
            z.extractall(stage / 'source')
        shutil.copytree(stage / 'source/mod/production-flow', target)
        shutil.rmtree(stage / 'source')
    else:
        shutil.copytree(ROOT / 'mod/production-flow', target, ignore=shutil.ignore_patterns('tools'))
    if version:
        info = json.loads((target / 'info.json').read_text())
        info['version'] = version
        (target / 'info.json').write_text(json.dumps(info))
    settings = target / 'settings.lua'
    text = settings.read_text(encoding='utf-8')
    text, count = re.subn(r'(name\s*=\s*"ssk-chart-renderer".*?default_value\s*=\s*")[^"]*(")', rf'\g<1>{renderer}\g<2>', text, flags=re.S)
    assert count == 1
    settings.write_text(text, encoding='utf-8')
    shutil.copyfile(TESTS / 'sankey_cache_native.lua', target / 'scripts/sankey_cache_native.lua')
    values = dict(mode, renderer=renderer, run=datetime.now().strftime('%H%M%S%f'))
    (target / 'scripts/sankey_cache_mode.lua').write_text('return {' + ', '.join(
        f'{k}={json.dumps(v)}' for k, v in values.items() if v is not None) + '}\n')
    control = target / 'control.lua'
    text = control.read_text(encoding='utf-8')
    text = replace(text, '  UI.step_chart_draws(e.tick)\n', '  UI.step_chart_draws(e.tick)\n  CacheNative.tick(UI)\n')
    text = replace(text, 'script.on_init(function() setup(true) end)', 'script.on_init(function() setup(true); CacheNative.init() end)')
    control.write_text('local CacheNative = require("scripts.sankey_cache_native")\n' + text, encoding='utf-8')


def launch(stage, arguments, log_path, marker, saves=(), timeout=240):
    command = [str(EXE), '--config', str(stage / 'config.ini'), '--mod-directory', str(stage / 'mods'), *map(str, arguments)]
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    started = time.time()
    with log_path.open('w') as stream:
        process = subprocess.Popen(command, stdout=stream, stderr=subprocess.STDOUT, startupinfo=startup,
                                   env=dict(os.environ, SteamAppId='427520', SteamGameId='427520'))
        try:
            while time.time() - started < timeout:
                text = log_path.read_text(encoding='utf-8', errors='replace')
                if re.search(r'Error while|Error ModManager|Error Util|Failed to load|cannot be loaded|corrupt', text):
                    raise RuntimeError(f'{log_path}\n{text[-2500:]}')
                if marker and marker in text and text.count('Saving finished') >= len(saves):
                    break
                if process.poll() is not None:
                    if marker or process.returncode:
                        raise RuntimeError(f'{log_path} exited\n{text[-5000:]}')
                    return text
                time.sleep(.2)
            else:
                raise TimeoutError(f'{log_path}\n{text[-3000:]}')
        finally:
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=30)
    for name in saves:
        with ZipFile(stage / f'saves/_autosave-{name}.zip') as archive:
            assert archive.testzip() is None, name
    return text


def prepare(root, name):
    stage = root / name
    (stage / 'mods').mkdir(parents=True)
    (stage / 'mods/mod-list.json').write_text(json.dumps({'mods': [{'name': n, 'enabled': n in ('base', 'production-flow')}
        for n in ('base', 'production-flow', 'space-age', 'elevated-rails', 'quality', 'recycler')]}))
    (stage / 'config.ini').write_text(
        f'[path]\nread-data={EXE.parents[2].as_posix()}/data\nwrite-data={stage.as_posix()}\n'
        '[graphics]\nfull-screen=false\n[other]\nautosave-interval=0\nhide-achievement-popups=true\n'
        '[interface]\nui-scale-mode=manual-pixels\ncustom-ui-scale=1\nshow-tips-and-tricks-notifications=false\n'
        '[general]\nlocale=en\n[sound]\nmaster-volume=0\nmaster-muted=true\n')
    (stage / 'map-gen.json').write_text(json.dumps({'width': 256, 'height': 256, 'seed': 3, 'peaceful_mode': True}))
    return stage


def phase(stage, renderer, name, save, saves=(), label=None, **mode):
    label = label or name
    install(stage, renderer, phase=name, label=label, **mode)
    text = launch(stage, ['--load-game', stage / save, '--window-size', '1920x1080', '--disable-audio',
        '--disable-migration-window', '--force-graphics-preset', 'low'], stage / f'{label}.log', f'CACHE NATIVE PASS {name}', saves)
    notes = re.findall(r'(CACHE (?:NATIVE|TIMING) .*)', text)
    print(f'PASS {stage.name} {label}', *notes, sep='\n  ', flush=True)
    return notes


def create(stage, renderer, **mode):
    install(stage, renderer, phase='first', **mode)
    launch(stage, ['--create', stage / 'fixture.zip', '--map-gen-settings', stage / 'map-gen.json'], stage / 'create.log', None)


def candidate(root, renderer, recipes):
    stage, notes = prepare(root, renderer), {}
    create(stage, renderer, recipes=recipes)
    notes['first'] = phase(stage, renderer, 'first', 'fixture.zip', ['cache-parked', 'cache-hidden'], recipes=recipes)
    hidden = 'saves/_autosave-cache-hidden.zip'
    notes['reload'] = phase(stage, renderer, 'reload', hidden, ['cache-disposing', 'cache-expired'])
    notes['disposing'] = phase(stage, renderer, 'disposing', 'saves/_autosave-cache-disposing.zip')
    notes['expired'] = phase(stage, renderer, 'expired', 'saves/_autosave-cache-expired.zip', ['cache-left'])
    notes['parked'] = phase(stage, renderer, 'parked', 'saves/_autosave-cache-parked.zip')
    notes['upgrade'] = phase(stage, renderer, 'upgrade', hidden, ['cache-upgrade'], label='upgrade', version='9.9.9')
    notes['downgrade'] = phase(stage, renderer, 'downgrade', hidden, ['cache-downgrade'],
        source_ref=PRE_CACHE_RELEASE, version='0.0.1')
    notes['upgrade-again'] = phase(stage, renderer, 'upgrade', 'saves/_autosave-cache-downgrade.zip', ['cache-upgrade-again'],
        label='upgrade-again', from_open=True)
    sizes = {p.name: p.stat().st_size for p in sorted((stage / 'saves').glob('*.zip'))}
    print(renderer, 'save sizes', sizes, flush=True)
    return {'notes': notes, 'save_bytes': sizes}


def released(root, recipes):
    """The same fixture on the unchanged release, for Before images and an old save with an open window."""
    stage = prepare(root, 'before')
    create(stage, 'gui', source_ref=PRE_CACHE_RELEASE, before=True, recipes=recipes)
    notes = {'first': phase(stage, 'gui', 'first', 'fixture.zip', ['cache-old-open'],
        source_ref=PRE_CACHE_RELEASE, before=True, recipes=recipes)}
    notes['upgrade'] = phase(stage, 'gui', 'upgrade', 'saves/_autosave-cache-old-open.zip', ['cache-upgrade-from-release'],
        label='upgrade-from-release', version='9.9.9', from_open=True)
    return {'notes': notes}


PERF_TICKS = 4500  # Past the 3600-tick lifetime and the 600-tick housekeeping stride.


def summary(rows, column):
    values = sorted(row[column] for row in rows)
    return {'mean': statistics.mean(values), 'p95': values[int((len(values) - 1) * .95)],
            'p99': values[int((len(values) - 1) * .99)], 'max': values[-1], 'samples': len(values)}


def benchmark(stage, renderer, variant, runs, attempt):
    label = f'perf-{variant}-{attempt}'
    install(stage, renderer, phase='perf', perf=variant)
    text = launch(stage, ['--benchmark', stage / 'saves/_autosave-cache-hidden.zip', '--benchmark-ticks', PERF_TICKS,
        '--benchmark-runs', runs, '--benchmark-verbose', 'wholeUpdate,scriptUpdate,luaGarbageIncremental'],
        stage / f'{label}.log', None, timeout=600)
    columns, rows, offsets = None, [], {}
    for line in text.splitlines():
        if line.startswith('tick,'):
            columns = line.strip().strip(',').split(',')
        elif columns and re.match(r'^t\d+,', line):
            values = line.strip().strip(',').split(',')
            rows.append(dict({name: float(value) / 1e6 for name, value in zip(columns[1:], values[1:])}, tick=int(values[0][1:])))
        for name, offset in re.findall(r'PERF (EXPIRED|CLEAN) offset=(\d+)', line):
            offsets.setdefault(name, int(offset))
    assert len(rows) == PERF_TICKS * runs, f'{label}: {len(rows)} rows'
    assert variant == 'destroyed' or 'CLEAN' in offsets, f'{label}: the hidden window never expired'
    return {'rows': rows, 'offsets': offsets, 'window': re.findall(r'PERF WINDOW (.*)', text)[0], 'log': str(stage / f'{label}.log')}


def performance(root, runs):
    """Hidden, destroyed and one-step variants of the same save. Runs alone, one engine at a time."""
    fixtures = {'gui': ('gui', {'recipes': 48}), 'camera': ('camera', {'recipes': 48}),
                'gui-oversized': ('gui', {'recipes': 400, 'bypass': True}), 'camera-oversized': ('camera', {'recipes': 400, 'bypass': True})}

    def fixture(name):
        renderer, mode = fixtures[name]
        stage = prepare(root, 'perf-' + name)
        create(stage, renderer, **mode)
        return stage, phase(stage, renderer, 'first', 'fixture.zip', ['cache-parked', 'cache-hidden'], **mode)
    with ThreadPoolExecutor(4) as pool:
        stages = dict(zip(fixtures, pool.map(fixture, fixtures)))
    report = {}
    for name, (stage, notes) in stages.items():
        renderer, samples = fixtures[name][0], {}
        # Alternate the order so a warming machine favours no variant.
        for attempt, order in enumerate((['hidden', 'destroyed', 'oneshot'], ['oneshot', 'destroyed', 'hidden'])):
            for variant in order:
                assert 'factorio.exe' not in subprocess.run(['tasklist'], capture_output=True, text=True).stdout.lower(), 'Another Factorio is running'
                samples.setdefault(variant, []).append(benchmark(stage, renderer, variant, runs, attempt))
        report[name] = {'fixture': notes, 'window': samples['hidden'][0]['window'], 'variants': {}}
        print(name, report[name]['window'])
        for variant, results in samples.items():
            rows, offsets = [row for r in results for row in r['rows']], results[0]['offsets']
            entry = {'offsets': offsets, 'logs': [r['log'] for r in results]}
            # Idle: after loading settles and before anything expires.
            windows = {'idle': (300, 2990)}
            if offsets: windows['cleanup'] = (offsets['EXPIRED'] - 2, offsets['CLEAN'] + 3)
            for period, (first, last) in windows.items():
                chosen = [row for row in rows if first <= row['tick'] <= last]
                entry[period] = {column: summary(chosen, column) for column in ('wholeUpdate', 'scriptUpdate')}
                for column, m in entry[period].items():
                    print(f"  {variant:9} {period:7} {column:12} mean {m['mean']:.4f}  p95 {m['p95']:.4f}  p99 {m['p99']:.4f}  max {m['max']:.4f} ms  n={m['samples']}")
            if offsets: print(f"  {variant:9} expired at {offsets['EXPIRED']}, clean at {offsets['CLEAN']}", flush=True)
            report[name]['variants'][variant] = entry
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--recipes', type=int, default=48)
    parser.add_argument('--only', nargs='+', choices=['gui', 'camera', 'before'], default=['gui', 'camera', 'before'])
    parser.add_argument('--perf', action='store_true', help='Measure update times instead; needs no other Factorio running')
    parser.add_argument('--runs', type=int, default=2)
    args = parser.parse_args()
    root = TESTS / 'out' / datetime.now().strftime('sankey-cache-%Y%m%d-%H%M%S')
    protected = [p for p in PROFILE.rglob('*') if p.is_file() and (p.parent.name in ('mods', 'config') or p.suffix == '.zip' and p.parent.name == 'saves')]
    protected += [p for p in (ROOT / 'mod/production-flow').rglob('*') if p.is_file()]
    before = {str(p): digest(p) for p in protected}
    print(f'Stage: {root}', flush=True)
    jobs = {'gui': lambda: candidate(root, 'gui', args.recipes), 'camera': lambda: candidate(root, 'camera', args.recipes),
            'before': lambda: released(root, args.recipes)}
    if args.perf:
        report = {'performance': performance(root, args.runs)}
    else:
        with ThreadPoolExecutor(3) as pool:
            futures = {name: pool.submit(jobs[name]) for name in args.only}
            report = {name: future.result() for name, future in futures.items()}
    changed = [p for p, value in before.items() if digest(Path(p)) != value]
    assert not changed, changed
    report['source_sha256'] = {p: h for p, h in before.items() if 'production-flow-sankey-cache' in p}
    report['screenshots_sha256'] = {str(p.relative_to(root)): digest(p) for p in root.rglob('*.png')}
    (root / 'evidence.json').write_text(json.dumps(report, indent=2))
    print(f'PASS sankey cache native; originals unchanged. Evidence: {root}', flush=True)


if __name__ == '__main__':
    main()
