"""Measure real Sankey node handlers and capture the BobAngel inspectors."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
import time
from types import SimpleNamespace
from zipfile import ZipFile

import modded_gui


def prepare(options, baseline):
    if not baseline:
        return modded_gui.prepare(options)
    with TemporaryDirectory(prefix='sankey-selection-source-', dir=modded_gui.TESTS / 'out') as temp:
        root = Path(temp)
        archive = root / 'source.zip'
        ref = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=modded_gui.ROOT, text=True).strip()
        with archive.open('wb') as stream:
            subprocess.run(['git', 'archive', '--format=zip', ref, 'mod/production-flow'],
                           cwd=modded_gui.ROOT, stdout=stream, check=True)
        with ZipFile(archive) as source:
            source.extractall(root)
        stage, manifest = modded_gui.prepare(options, root / 'mod/production-flow')
        manifest['source_ref'] = ref
        return stage, manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', action='store_true', help='Run the same cases against HEAD')
    parser.add_argument('--recorded', type=Path, help='Use an isolated BobAngel save with recorded Production Flow history')
    parser.add_argument('--profile-components', action='store_true')
    args = parser.parse_args()
    fixture = modded_gui.ROOT.parent / 'test-saves/bobangel/factorio-2.1/2.1a'
    exe = Path('D:/SteamLibrary/steamapps/common/Factorio/bin/x64/Factorio.exe')
    save = args.recorded or fixture / 'BobAngel.-.2.1a.zip'
    options = SimpleNamespace(exe=exe, mods=fixture / 'mods', save=save.resolve(),
                              width=1920, height=1080, scale=1, language='en', warm_seconds=60 if args.recorded else 600,
                              viewport=False, reuse_recorded_history=bool(args.recorded), inspect=[], inspect_expanded=[])
    stage, manifest = prepare(options, args.baseline)
    print(f'Native selection stage: {stage}', flush=True)
    hooks = stage / 'mods/production-flow/scripts'
    harness = hooks / 'modded_gui.lua'
    hook = modded_gui.TESTS / 'sankey_selection_native.lua'
    source = harness.read_text(encoding='utf-8')
    source = source.replace('  local case = cases[state.step]',
                            '  do return Selection.step(UI, player, state, open_case) end\n  local case = cases[state.step]')
    harness.write_text('local Selection = require("scripts.sankey_selection_native")\n' + source, encoding='utf-8')
    config_prefix = f'local BASELINE, COMPONENTS = {str(args.baseline).lower()}, {str(args.profile_components).lower()}\n'
    (hooks / hook.name).write_text(config_prefix + hook.read_text(encoding='utf-8'), encoding='utf-8')
    config = hooks / 'modded_gui_config.lua'
    config.write_text(config.read_text(encoding='utf-8').replace('persist_warmed=true', 'persist_warmed=false'),
                      encoding='utf-8')
    manifest['test_sha256'][hook.name] = modded_gui.digest(hook)
    manifest['baseline'] = args.baseline
    (stage / 'manifest.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
    command = [str(exe), '--config', str(stage / 'config.ini'), '--mod-directory', str(stage / 'mods'),
               '--load-game', str(stage / 'input.zip'), '--window-size', '1920x1080', '--disable-audio',
               '--disable-migration-window', '--force-graphics-preset', 'low']
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    log = stage / 'native.log'
    with log.open('w', encoding='utf-8') as stream:
        process = subprocess.Popen(command, stdout=stream, stderr=subprocess.STDOUT, startupinfo=startup,
                                   env=dict(os.environ, SteamAppId='427520', SteamGameId='427520'))
        try:
            deadline = time.monotonic() + 1200
            shots = stage / 'script-output/sankey-selection'
            while time.monotonic() < deadline:
                output = log.read_text(encoding='utf-8', errors='replace')
                if 'SANKEY SELECTION NATIVE PASS' in output and all(
                    (shots / f'{name}.png').is_file() and (shots / f'{name}.png').stat().st_size > 10000
                    for name in ('full-item', 'full-recipe', 'focus-recipe')
                ):
                    break
                if process.poll() is not None or 'Error while' in output or 'Error ModManager' in output:
                    raise RuntimeError(output[-8000:])
                time.sleep(0.5)
            else:
                raise TimeoutError(f'Sankey selection verification timed out in {stage}')
        finally:
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=30)
    protected = {p: h for p, h in manifest['protected_sha256'].items() if not Path(p).is_relative_to(modded_gui.ROOT)}
    protected[str(options.save)] = manifest['source_save_sha256']
    protected[str(stage / 'input.zip')] = manifest['input_sha256']
    assert all(modded_gui.digest(Path(p)) == h for p, h in protected.items())
    evidence = json.loads((shots / 'results.json').read_text(encoding='utf-8'))
    profiles = dict(re.findall(r'SANKEY SELECTION PROFILE ([\w-]+) Duration: ([\d.]+)ms', output))
    for case in evidence['cases']:
        case['handler_ms'] = float(profiles[case['name']])
        if not (args.baseline or args.profile_components) and case['name'].startswith('full-'):
            assert case['handler_ms'] < 5, f"Selection handler exceeded 5 ms: {case}"
    evidence['screenshot_sha256'] = {image.name: modded_gui.digest(image) for image in sorted(shots.glob('*.png'))}
    (stage / 'evidence.json').write_text(json.dumps(evidence, indent=2), encoding='utf-8')
    print(json.dumps(evidence, indent=2), flush=True)


if __name__ == '__main__':
    main()
