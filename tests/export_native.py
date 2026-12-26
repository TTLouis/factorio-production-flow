"""Export real charts and tables from an isolated copy of a modded save.

Loads a private copy of --save with its --mods profile in a hidden client, opens
the Export flyout, runs every export and validates the written files. Use
--source-ref to capture the same windows from an earlier build. --multiplayer
runs a headless server and a client, and checks that only the client gets files.
"""
import argparse
import csv
import io
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import time
from zipfile import ZipFile

import modded_gui
from modded_gui import ROOT, TESTS, digest

LIBRARY = ROOT.parent / 'test-saves'
FACTORIO = Path('D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe')
CHART, GRAPH = ['chart:png', 'chart:sankeymatic'], ['graph:csv', 'graph:json']


def tables(source):
    return [f'{source}:csv', f'{source}:json']


CASES = {
    'sankey': dict(tab='sankey', exports=CHART + GRAPH),
    'lanes': dict(tab='sankey', layout='lanes', exports=['chart:png']),
    'focus': dict(tab='focus', exports=CHART + GRAPH),
    'balance': dict(tab='balance', exports=CHART + GRAPH + tables('balance')),
    'history': dict(tab='balance', mode='history', exports=tables('history')),
    'transfers': dict(tab='transfers', exports=tables('transfers')),
    'trains': dict(tab='cells', view='train_history', exports=tables('trains')),
    'cells': dict(tab='cells', exports=CHART + GRAPH),
    'cells_all': dict(tab='cells', exports=['chart:png']),
}
STYLES = ['compact', 'cards', 'tier_legend']
DONE = 'EXPORT NATIVE PASS'
WATERMARK_NOTE = 'Audit [item=iron-plate] [tag] "review"'


def lua(value):
    if isinstance(value, dict):
        return '{' + ','.join(f'[{json.dumps(k)}]={lua(v)}' for k, v in value.items()) + '}'
    if isinstance(value, (list, tuple)):
        return '{' + ','.join(map(lua, value)) + '}'
    return 'nil' if value is None else json.dumps(value)


def prepare(args):
    options = argparse.Namespace(save=args.save, mods=args.mods, exe=args.exe, scale=args.scale, language=args.language, width=args.width,
        height=args.height, warm_seconds=0, viewport=False, reuse_recorded_history=True, inspect=None, inspect_expanded=[])
    source = None
    if args.source_ref:
        source = TESTS / 'out' / f'export-source-{os.getpid()}'
        archive = subprocess.run(['git', 'archive', '--format=zip', args.source_ref, 'mod/production-flow'], cwd=ROOT, check=True,
            stdout=subprocess.PIPE).stdout
        with ZipFile(io.BytesIO(archive)) as z:
            z.extractall(source)
        modded_gui.ROOT = source
    try:
        stage, manifest = modded_gui.prepare(options)
    finally:
        modded_gui.ROOT = ROOT
        if source:
            shutil.rmtree(source)
    if source:
        manifest['protected_sha256'] = {p: h for p, h in manifest['protected_sha256'].items() if not Path(p).is_relative_to(source)}
    protected = manifest['protected_sha256']
    for name in ('mod-list.json', 'mod-settings.dat'):
        path = args.mods / name
        if path.is_file():
            protected[str(path)] = digest(path)
    for mod in manifest['selected_mods'].values():
        path = Path(mod['source'])
        if mod['sha256']:
            protected[str(path)] = mod['sha256']
        else:
            protected.update({str(p): digest(p) for p in path.rglob('*') if p.is_file()})
    config_path = stage / 'config.ini'
    config_path.write_text(config_path.read_text().replace('[interface]\n', '[interface]\nshow-tips-and-tricks-notifications=false\n'))
    target = stage / 'mods/production-flow'
    shutil.copyfile(TESTS / 'export_native.lua', target / 'scripts/modded_gui.lua')
    config = {'period': args.period, 'focus': args.focus, 'baseline': bool(args.source_ref),
              'width': args.width, 'height': args.height, 'styles': args.styles, 'flyouts_only': args.flyouts_only,
              'watermark_variants': args.watermark_variants, 'watermark_note': WATERMARK_NOTE,
              'cases': [dict(CASES[name], name=name) for name in args.cases]}
    (target / 'scripts/export_native_config.lua').write_text('return ' + lua(config) + '\n', encoding='utf-8')
    control = target / 'control.lua'
    code = control.read_text(encoding='utf-8')
    hook = 'UI.on_string_translated(e) end)'
    assert code.count(hook) == 1
    control.write_text(code.replace(hook, 'ModdedGui.translated(e); ' + hook), encoding='utf-8')
    manifest.update(source_ref=args.source_ref, cases=args.cases, multiplayer=args.multiplayer)
    manifest['test_sha256'].update({name: digest(TESTS / name) for name in ('export_native.py', 'export_native.lua')})
    (stage / 'manifest.json').write_text(json.dumps(manifest, indent=2))
    return stage, manifest


def launch(stage, name, config, command):
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    log = stage / f'{name}.log'
    with log.open('w', encoding='utf-8') as stream:
        process = subprocess.Popen(command[:1] + ['--config', str(config), '--mod-directory', str(stage / 'mods')] + command[1:],
            stdout=stream, stderr=subprocess.STDOUT, startupinfo=startup, env=dict(os.environ, SteamAppId='427520', SteamGameId='427520'))
    return process, log


def run(stage, args):
    """Returns the folder that holds the exporting player's files."""
    client = ['--window-size', f'{args.width}x{args.height}', '--disable-audio', '--disable-migration-window', '--force-graphics-preset', 'low']
    processes, write_data = [], stage
    deadline = time.monotonic() + args.timeout

    def wait(log, marker):
        while time.monotonic() < deadline:
            text = log.read_text(encoding='utf-8', errors='replace')
            if marker in text:
                return
            for process, other in processes:
                text = other.read_text(encoding='utf-8', errors='replace')
                if process.poll() is not None or 'Error while running event' in text or 'Error ModManager' in text or 'desync' in text.lower():
                    raise RuntimeError(f'{other.name}: ' + text[-5000:])
            time.sleep(.5)
        raise TimeoutError(f'{marker} not seen in {log}: ' + log.read_text(encoding='utf-8', errors='replace')[-3000:])

    try:
        if args.multiplayer:
            settings = stage / 'server-settings.json'
            settings.write_text(json.dumps({'name': 'export test', 'description': '', 'visibility': {'public': False, 'lan': False},
                'require_user_verification': False, 'auto_pause': True, 'autosave_interval': 0, 'only_admins_can_pause_the_game': False}))
            write_data = stage / 'client'
            write_data.mkdir()
            config = write_data / 'config.ini'
            config.write_text((stage / 'config.ini').read_text().replace(f'write-data={stage.as_posix()}\n', f'write-data={write_data.as_posix()}\n'))
            processes.append(launch(stage, 'server', stage / 'config.ini', [str(args.exe), '--start-server', str(stage / 'input.zip'),
                '--server-settings', str(settings), '--port', str(args.port), '--bind', '127.0.0.1']))
            wait(processes[0][1], 'changing state from(CreatingGame) to(InGame)')
            processes.append(launch(stage, 'native', config, [str(args.exe), '--mp-connect', f'127.0.0.1:{args.port}'] + client))
        else:
            processes.append(launch(stage, 'native', stage / 'config.ini', [str(args.exe), '--load-game', str(stage / 'input.zip')] + client))
        wait(processes[-1][1], DONE)
        time.sleep(2)  # Screenshots are encoded in the background.
    finally:
        for process, _ in reversed(processes):
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=30)
    return write_data / 'script-output'


def check_png(path):
    from PIL import Image
    Image.MAX_IMAGE_PIXELS = None
    with Image.open(path) as image:
        image.load()
        rgb = image.convert('RGB')
    colors = rgb.resize((min(rgb.width, 1600), min(rgb.height, 1600))).getcolors(1 << 24)
    if len(colors) < 200:
        raise RuntimeError(f'Blank or nearly blank image: {path}')
    # An unclipped drawing leaves the background visible along every edge.
    edges = [rgb.crop(box).getcolors(1 << 24) for box in ((0, 0, rgb.width, 4), (0, rgb.height - 4, rgb.width, rgb.height),
        (0, 0, 4, rgb.height), (rgb.width - 4, 0, rgb.width, rgb.height))]
    if any(len(edge) != 1 for edge in edges):
        raise RuntimeError(f'The drawing touches the edge of {path}')
    return {'size': list(rgb.size), 'bytes': path.stat().st_size, 'colors': len(colors)}


def check_csv(path):
    data = path.read_bytes()
    if not data.startswith(b'\xef\xbb\xbf') or not data.endswith(b'\r\n'):
        raise RuntimeError(f'Unexpected encoding: {path}')
    rows = list(csv.reader(io.StringIO(data[3:].decode('utf-8'), newline=''), strict=True))
    header, records = rows[0], rows[1:]
    if not records or any(len(row) != len(header) for row in records):
        raise RuntimeError(f'Malformed table: {path}')
    translated = [(row[header.index('kind')], row[header.index('id')], row[header.index('name')]) for row in records] if 'kind' in header else []
    if any(translated) and all(name == f'{kind}/{key}' or name == key for kind, key, name in translated if name):
        raise RuntimeError(f'No translated names: {path}')
    measured = [c for c in ('rate', 'produced', 'count', 'sent', 'received') if c in header]
    if not any(row[header.index(c)] not in ('', '0') for c in measured for row in records):
        raise RuntimeError(f'No measured data: {path}')
    return {'rows': len(records), 'columns': header, 'bytes': len(data)}


COLOR = re.compile(r'#[0-9a-f]{6}')
GRAPH_META = {'view', 'subject', 'surface_id', 'surface_name', 'period_seconds', 'recorded_seconds', 'basis', 'tick'}
NODE = {'index', 'id', 'kind', 'name', 'color', 'column', 'rate', 'unit', 'produced', 'consumed', 'other_sources', 'other_uses', 'group_name'}
LINK = {'source', 'target', 'source_id', 'target_id', 'source_name', 'target_name', 'rate', 'unit', 'kind', 'recipes'}


def require_acyclic(edges, path):
    waiting, after = {}, {}
    for a, b in edges:
        waiting.setdefault(a, 0)
        waiting[b] = waiting.get(b, 0) + 1
        after.setdefault(a, []).append(b)
    ready = [n for n, count in waiting.items() if not count]
    for name in ready:
        for other in after.get(name, []):
            waiting[other] -= 1
            if not waiting[other]:
                ready.append(other)
    if len(ready) != len(waiting):
        raise RuntimeError(f'The flows form a loop: {path}')


def check_json(path, variant=None):
    def no_constant(name):
        raise ValueError(f'{name} is not JSON')
    data = json.loads(path.read_bytes().decode('utf-8'), parse_constant=no_constant)
    meta = data['meta']
    expected = {} if variant == 'off' else {'generator': 'Production Flow', 'mod_author': 'TTLouis'}
    if variant == 'custom':
        expected['watermark'] = WATERMARK_NOTE
    if data['version'] != 1 or set(meta) != GRAPH_META | expected.keys() or any(meta[k] != v for k, v in expected.items()):
        raise RuntimeError(f"Unexpected header: {path}: {meta}")
    result = {'format': data['format'], 'bytes': path.stat().st_size}
    if data['format'] == 'production-flow-table':
        if not data['rows'] or any(set(row) != set(data['columns']) for row in data['rows']):
            raise RuntimeError(f'Rows do not match the columns: {path}')
        return dict(result, rows=len(data['rows']), columns=data['columns'])
    nodes, links = data['nodes'], data['links']
    if data['format'] != 'production-flow-graph' or not links or any(set(n) != NODE for n in nodes) or any(set(k) != LINK for k in links):
        raise RuntimeError(f'Unexpected graph fields: {path}')
    if [n['index'] for n in nodes] != list(range(len(nodes))) or not all(COLOR.fullmatch(n['color']) for n in nodes):
        raise RuntimeError(f'Bad node index or colour: {path}')
    for link in links:
        a, b = nodes[link['source']], nodes[link['target']]
        if (a['id'], a['name'], b['id'], b['name']) != (link['source_id'], link['source_name'], link['target_id'], link['target_name']):
            raise RuntimeError(f'A link points at the wrong node: {path}: {link}')
        if link['kind'] not in ('forward', 'return') or any(r.startswith('recipe/') for r in link['recipes']):
            raise RuntimeError(f'Bad link: {path}: {link}')
    require_acyclic([(k['source'], k['target']) for k in links if k['kind'] == 'forward'], path)
    return dict(result, nodes=len(nodes), links=len(links), returns=sum(k['kind'] == 'return' for k in links))


def check_sankeymatic(path, credit, template, variant=None):
    """Read the file with the line patterns of SankeyMATIC's own parser (constants.js, sankeymatic.js)."""
    comment = re.compile(r"^(?:'|//)")
    setting = re.compile(r'^((?:\w+\s*){1,2}) (#?[\w.-]+)$', re.A)
    node = re.compile(r'^:(.+) #([a-f0-9]{0,6})?(\.\d{1,4})?\s*(<<|>>)?\s*(<<|>>)?$', re.I)
    flow = re.compile(r'^(.+)\[([\d\s.+-]+|\*|\?|)\](.+)$')
    back = re.compile(r'^// [^:]+: (.+) \[([\d.]+)\] (.+)$')
    colors, flows, notes, returns = {}, [], [], []
    text = path.read_bytes().decode('utf-8')
    header = text.partition('\n\n')[0].splitlines()
    watermark = [line for line in header if 'Production Flow' in line and 'TTLouis' in line]
    expected = template.replace('__1__', credit).replace('__2__', WATERMARK_NOTE) if variant == 'custom' else credit
    if watermark != ([] if variant == 'off' else ['// ' + expected]):
        raise RuntimeError(f'Unexpected watermark: {path}: {watermark}')
    for line in filter(None, text.split('\n')):
        if comment.match(line):
            (returns if back.match(line) else notes).append(line)
        elif setting.match(line):
            if line not in ('flow inheritfrom target', 'flow inheritfrom source'):
                raise RuntimeError(f'Read as a setting: {path}: {line}')
        elif match := node.match(line):
            if match[1] in colors or not COLOR.fullmatch('#' + (match[2] or '')):
                raise RuntimeError(f'Repeated node or bad colour: {path}: {line}')
            colors[match[1]] = match[2]
        elif match := flow.match(line):
            target = re.sub(r'\s+#[0-9a-f]{6}$', '', match[3].strip())
            if float(match[2]) <= 0:
                raise RuntimeError(f'Empty flow: {path}: {line}')
            flows.append((match[1].strip(), target))
        else:
            raise RuntimeError(f'SankeyMATIC cannot read: {path}: {line}')
    used = {name for pair in flows for name in pair}
    if not flows or used != set(colors) or any(re.search(r'[\[\]:#]', name) for name in used) or len(notes) < 4:
        raise RuntimeError(f'Nodes and flows disagree: {path}: {used ^ set(colors)}')
    if not any(re.search(r'[^\x00-\x7f]| ', name) for name in used):
        raise RuntimeError(f'No translated names: {path}')
    require_acyclic(flows, path)
    return {'nodes': len(colors), 'links': len(flows), 'returns': len(returns), 'bytes': path.stat().st_size}


def compare_formats(exports):
    """The three text formats of one chart or table hold the same data.

    The factory keeps running between two exports, so rates and order may shift.
    """
    found = {(e['case'], e['id']): e for e in exports if not e.get('style') and not e.get('watermark_variant')}
    for (case, name), table in found.items():
        source, kind = name.split(':')
        other = found.get((case, source + ':json')) if kind == 'csv' else None
        if not other:
            continue
        with open(table['file'], encoding='utf-8-sig', newline='') as stream:
            rows = list(csv.DictReader(stream))
        data = json.loads(Path(other['file']).read_text(encoding='utf-8'))
        if source != 'graph':
            if len(rows) != len(data['rows']):
                raise RuntimeError(f'{case}: CSV and JSON tables differ')
            continue
        nodes, links = [r for r in rows if r['record'] == 'node'], [r for r in rows if r['record'] != 'node']
        if sorted((r['id'], r['name'].removeprefix("'")) for r in nodes) != sorted((n['id'], n['name']) for n in data['nodes']):
            raise RuntimeError(f'{case}: CSV and JSON nodes differ')
        if sorted((r['from_id'], r['to_id']) for r in links) != sorted((k['source_id'], k['target_id']) for k in data['links']):
            raise RuntimeError(f'{case}: CSV and JSON links differ')
        diagram = found[case, 'chart:sankeymatic']
        drawn = [sum(1 for k in data['links'] if k['kind'] == kind and (k['rate'] or 0) > 0) for kind in ('forward', 'return')]
        if drawn != [diagram['links'], diagram['returns']]:
            raise RuntimeError(f"{case}: SankeyMATIC has {diagram['links']}+{diagram['returns']} flows, JSON {drawn}")


def validate(stage, output, args):
    from PIL import Image

    results = json.loads((output / 'export-native/results.json').read_text())
    kinds = ['window']
    if results.get('flyouts'):
        kinds.append('flyout')
        if args.flyouts_only and not args.source_ref and args.width < 1000:
            kinds.append('flyout-bottom')
    full = not args.source_ref and not args.flyouts_only
    if full:
        kinds.append('saved')
    expected = {f'{kind}-{case}.png' for case in args.cases for kind in kinds}
    if full and 'sankey' in args.cases:
        expected.add('copy-sankey.png')
        if results.get('copy_limit_bytes') != 200000 or not results.get('copies', {}).get('chart:sankeymatic'):
            raise RuntimeError('SankeyMATIC copy or the native text-box size check failed')
    if full and 'balance' in args.cases:
        if not {'graph:csv', 'graph:json'} <= results.get('copies', {}).keys():
            raise RuntimeError('Balance CSV or JSON copy failed')
    if args.watermark_variants:
        expected.update({'watermark-custom.png', 'watermark-off.png'})
    shots = {}
    for path in (output / 'export-native').glob('*.png'):
        with Image.open(path) as screenshot:
            if screenshot.size != (args.width, args.height):
                raise RuntimeError(f'Unexpected capture size: {path}: {screenshot.size}')
        shots[path.name] = digest(path)
    if set(shots) != expected:
        raise RuntimeError(f'Unexpected captures: {sorted(set(shots) ^ expected)}')
    files = {p.relative_to(output).as_posix(): p for p in (output / 'production-flow').glob('*')} if full else {}
    if results['scale'] != args.scale or results['locale'] != args.language or len(files) != len(results['exports']):
        raise RuntimeError(f"Locale {results['locale']}; scale {results['scale']}; {len(files)} files for {len(results['exports'])} exports")
    if full:
        catalog = ROOT / 'mod/production-flow/locale' / args.language / 'locale.cfg'
        watermark_locale = dict(re.findall(r'^export-watermark-(credit|note)=(.*)$', catalog.read_text(encoding='utf-8'), re.M))
        for export in results['exports']:
            path = files[export['path'].removeprefix('script-output/')]
            variant = export.get('watermark_variant')
            if path.suffix == '.png':
                checked = check_png(path)
            elif path.suffix == '.csv':
                checked = check_csv(path)
            elif path.suffix == '.json':
                checked = check_json(path, variant)
            else:
                checked = check_sankeymatic(path, watermark_locale['credit'], watermark_locale['note'], variant)
            export.update(file=str(path), sha256=digest(path), **checked)
        compare_formats(results['exports'])
    if args.multiplayer:
        if not results['multiplayer']:
            raise RuntimeError('The run was not multiplayer')
        leaked = [str(p) for p in (stage / 'script-output').rglob('*') if p.is_file()] if (stage / 'script-output').exists() else []
        if leaked:
            raise RuntimeError(f'The headless server wrote export files: {leaked}')
        results['server_files'] = leaked
    results['screenshots_sha256'] = shots
    (stage / 'evidence.json').write_text(json.dumps(results, indent=2))
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--save', type=Path, default=LIBRARY / 'bobangel/factorio-2.1/2.1a/BobAngel.-.2.1a.zip')
    parser.add_argument('--mods', type=Path, help='Pinned mod profile (default: mods beside the save)')
    parser.add_argument('--exe', type=Path, default=FACTORIO)
    parser.add_argument('--source-ref', help='Capture the windows and any Export flyouts of an immutable local Git ref')
    parser.add_argument('--cases', nargs='+', choices=CASES, default=['sankey', 'lanes', 'focus', 'balance', 'history'])
    parser.add_argument('--period', type=int, default=600)
    parser.add_argument('--focus', help='Material key for Focus and Balance (default: the busiest intermediate)')
    parser.add_argument('--scale', type=float, default=1)
    parser.add_argument('--language', default='en')
    parser.add_argument('--width', type=int, default=1920)
    parser.add_argument('--height', type=int, default=1080)
    parser.add_argument('--styles', nargs='*', choices=STYLES, default=STYLES, help='PNG styles to export for each chart')
    parser.add_argument('--flyouts-only', action='store_true', help='Capture the windows and flyouts without exporting')
    parser.add_argument('--watermark-variants', action='store_true', help='Also export Focus with a custom note and with the watermark off')
    parser.add_argument('--multiplayer', action='store_true', help='Use a headless server and one client')
    parser.add_argument('--port', type=int, default=34297)
    parser.add_argument('--timeout', type=int, default=600)
    args = parser.parse_args()
    if args.watermark_variants and ('focus' not in args.cases or args.source_ref or args.flyouts_only):
        parser.error('--watermark-variants requires a Focus export from the working tree')
    args.save = args.save.resolve()
    args.mods = (args.mods or args.save.parent / 'mods').resolve()
    started = time.monotonic()
    stage, manifest = prepare(args)
    print(f'Stage: {stage}', flush=True)
    try:
        results = validate(stage, run(stage, args), args)
    finally:
        changed = [p for p, h in manifest['protected_sha256'].items() if not Path(p).is_file() or digest(Path(p)) != h]
        (stage / 'protected-check.json').write_text(json.dumps({'unchanged': not changed, 'changed': changed}, indent=2))
        if changed:
            raise RuntimeError(f'Original save, profile or source changed: {changed}')
    for export in results['exports']:
        print({k: export[k] for k in ('case', 'id', 'style', 'path', 'ticks', 'peak', 'size', 'rows', 'nodes', 'links', 'returns', 'bytes') if k in export})
    print(f"PASS {len(results['exports'])} exports and {len(results['screenshots_sha256'])} captures in "
        f"{time.monotonic() - started:.0f} s; originals unchanged. {results['materials']} materials on {results['surface']}")


if __name__ == '__main__':
    main()
