#!/usr/bin/env python3
"""Check whether Flare's engine patches still apply to a newer CEF, in minutes and without a Chromium checkout.

    Tools/engine-patch-check.py                    newest stable macOS arm64 CEF in the build index
    Tools/engine-patch-check.py 158.0.6+g23f1736+chromium-158.0.8127.89
    Tools/engine-patch-check.py --markdown         report for the engine-update issue

1. Fetches CEF at the target commit (shallow, about 30 MB) and applies Flare's series in order, as
   apply-cef-patches.py does.
2. Reads the patched `patch/patch.cfg`. For each Chromium file that a `flare_*` patch touches, downloads that one
   file from chromium.googlesource.com at the matching Chromium tag, then applies, in patch.cfg order, the hunks of
   every patch (CEF's own and Flare's) that touch those files, with CEF's flags (`git apply -p0 --ignore-whitespace`).

This finds patches that no longer apply as text. It does not compile anything: an API change (for example a
changed function signature) still shows up only in the source build. Exit status 1 when anything fails to apply.
"""
import ast
import base64
import json
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cef_patch_series import apply_patch, load_patch_series  # noqa: E402

INDEX = 'https://cef-builds.spotifycdn.com/index.json'
CEF_GIT = 'https://github.com/chromiumembedded/cef.git'
GITILES = 'https://chromium.googlesource.com/chromium/src/+/refs/tags/{tag}/{path}?format=TEXT'
VERSION = re.compile(r'\d+\.\d+\.\d+\+g([0-9a-f]{7,40})\+chromium-(\d+\.\d+\.(\d+)\.\d+)')
root = Path(__file__).resolve().parent.parent


def fetch(url, tries=6):
    """GET with backoff: chromium.googlesource.com answers bursts with 429."""
    req = urllib.request.Request(url, headers={'User-Agent': 'flare-engine-patch-check'})
    for attempt in range(tries):
        try:
            with urllib.request.urlopen(req, timeout=60) as res:
                return res.read()
        except urllib.error.HTTPError as err:
            if err.code not in (429, 500, 502, 503) or attempt == tries - 1:
                raise
            wait = err.headers.get('Retry-After')
            time.sleep(int(wait) if wait and wait.isdigit() else 2 ** attempt * 5)


def newest_stable():
    builds = [v for v in json.loads(fetch(INDEX))['macosarm64']['versions'] if v['channel'] == 'stable']
    key = lambda v: tuple(int(n) for n in v['chromium_version'].split('.'))
    return max(builds, key=key)['cef_version']


def git(cwd, *args, stdin=None, check=True):
    return subprocess.run(['git', '-C', str(cwd), *args], input=stdin, capture_output=True, check=check)


def file_sections(text):
    """Splits a patch into (path, section) per file. CEF's Chromium patches use `diff --git path path` without a/ b/."""
    parts = re.split(r'(?m)^(?=diff --git )', text)
    out = []
    for part in parts:
        m = re.match(r'diff --git (\S+) (\S+)', part)
        if m:
            out.append((m.group(2), part))
    return out


def patch_cfg(cef):
    tree = ast.parse((cef / 'patch/patch.cfg').read_text())
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(getattr(t, 'id', None) == 'patches' for t in node.targets):
            return ast.literal_eval(node.value)
    raise ValueError('patch.cfg has no `patches` list')


def joined(prefix, path):
    return f'{prefix.strip("/")}/{path}' if prefix else path


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    markdown = '--markdown' in sys.argv
    version = args[0] if args else newest_stable()
    m = VERSION.fullmatch(version)
    if not m:
        sys.exit(f'Not a CEF version: {version}')
    short, chromium, branch = m.groups()
    results = []  # (stage, name, ok, detail)

    with tempfile.TemporaryDirectory(prefix='flare-engine-patch-check-') as tmp:
        cef = Path(tmp) / 'cef'
        git(tmp, 'init', '-q', str(cef))
        git(cef, 'fetch', '-q', '--depth=200', CEF_GIT, f'refs/heads/{branch}')
        found = git(cef, 'rev-parse', '--verify', '-q', f'{short}^{{commit}}', check=False)
        if found.returncode:
            git(cef, 'fetch', '-q', '--deepen=3000', CEF_GIT, f'refs/heads/{branch}')
            found = git(cef, 'rev-parse', '--verify', f'{short}^{{commit}}')
        git(cef, 'checkout', '-q', found.stdout.decode().strip())

        # Stage 1: the Flare series against CEF itself.
        for patch in load_patch_series(root):
            ok, detail = apply_patch(cef, patch)
            results.append(('CEF', patch.name, ok, detail.strip()))
            if not ok:
                break  # Later patches build on earlier ones; their results would mislead.

        if all(ok for _, _, ok, _ in results):
            # Stage 2: the Chromium patches the series added, against the Chromium files they touch.
            entries = patch_cfg(cef)
            sections = {}
            for e in entries:
                p = cef / 'patch/patches' / f"{e['name']}.patch"
                if p.is_file():
                    sections[e['name']] = [(joined(e.get('path', ''), f), s)
                                           for f, s in file_sections(p.read_text(errors='replace'))]
            targets = {f for name, secs in sections.items() if name.startswith('flare_') for f, _ in secs}
            src = Path(tmp) / 'src'
            git(tmp, 'init', '-q', str(src))
            missing = set()
            for f in sorted(targets):
                time.sleep(1)  # Stay under gitiles' anonymous rate limit.
                try:
                    data = base64.b64decode(fetch(GITILES.format(tag=chromium, path=f)))
                except urllib.error.HTTPError as err:
                    if err.code != 404:
                        raise
                    missing.add(f)  # New in a patch, or moved upstream: the apply below says which.
                    continue
                (src / f).parent.mkdir(parents=True, exist_ok=True)
                (src / f).write_bytes(data)
            for e in entries:
                secs = [(f, s) for f, s in sections.get(e['name'], []) if f in targets]
                if not secs:
                    continue
                prefix = e.get('path', '').strip('/')
                body = ''.join(s for _, s in secs)
                r = git(src / prefix if prefix else src, 'apply', '-p0', '--ignore-whitespace', '-',
                        stdin=body.encode(), check=False)
                ok = r.returncode == 0
                # CEF's own patches only matter here as context for Flare's; report them only when they fail.
                if e['name'].startswith('flare_') or not ok:
                    results.append(('Chromium', e['name'], ok, r.stderr.decode().strip()))

    failed = [r for r in results if not r[2]]
    if markdown:
        print(f'### Patch check against CEF `{version}`\n')
        print('Applies Flare\'s patches as text only; compile errors still show up in the source build.\n')
        print('| Patch | Applies to | Result |\n|---|---|---|')
        for stage, name, ok, detail in results:
            first = detail.splitlines()[0].replace('|', '\\|') if detail else ''
            print(f"| `{name}` | {stage} | {'applies' if ok else 'fails: ' + first} |")
    else:
        for stage, name, ok, detail in results:
            print(f"{'ok  ' if ok else 'FAIL'} {stage:8} {name}" + (f"  ({detail})" if ok and detail else ''))
            if not ok and detail:
                print('\n'.join('       ' + line for line in detail.splitlines()[:6]))
        print(f"\nCEF {version}: {len(results) - len(failed)} applied, {len(failed)} failed")
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
