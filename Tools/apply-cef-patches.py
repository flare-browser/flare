#!/usr/bin/env python3
"""Apply the complete Flare patch series to a clean locked CEF checkout, or verify it."""
import json
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path
from cef_patch_series import apply_patch, load_patch_series

root = Path(__file__).resolve().parent.parent
patches = load_patch_series(root)
if sys.argv[1:] == ['--list']:
    print('\n'.join(str(patch) for patch in patches))
    sys.exit(0)
cef = Path(sys.argv[1]).resolve()
lock = json.loads((root / 'Chromium/cef.lock.json').read_text())
match = re.fullmatch(r'\d+\.\d+\.\d+\+g([0-9a-f]{7,40})\+chromium-\d+\.\d+\.(\d+)\.\d+', lock['version'])
if not match:
    sys.exit('Invalid CEF lock version')
revision = match.group(1)
def git(*args, cwd=cef):
    return subprocess.check_output(['git', '-C', str(cwd), *args])
if not git('rev-parse', 'HEAD').decode().strip().startswith(revision):
    sys.exit('CEF checkout does not match the locked revision; no files changed')
if not patches:
    sys.exit('No patches found')
paths = set()
for patch in patches:
    paths.update(re.findall(r'^diff --git a/([^\n ]+) b/[^\n ]+$', patch.read_text(), re.M))
with tempfile.TemporaryDirectory(prefix='flare-cef-patch-check-') as tmp:
    expected = Path(tmp)
    archive = expected / 'source.tar'
    with archive.open('wb') as out:
        subprocess.run(['git', '-C', str(cef), 'archive', 'HEAD'], stdout=out, check=True)
    with tarfile.open(archive) as tar:
        tar.extractall(expected)
    archive.unlink()
    subprocess.run(['git', 'init', '-q', str(expected)], check=True)
    clean = {p: (expected / p).read_bytes() if (expected / p).is_file() else None for p in paths}
    for patch in patches:
        ok, error = apply_patch(expected, patch)
        if not ok:
            sys.exit(f'{patch.name} does not apply; no files changed:\n{error}')
    patched = {p: (expected / p).read_bytes() if (expected / p).is_file() else None for p in paths}
    actual = {p: (cef / p).read_bytes() if (cef / p).is_file() and not (cef / p).is_symlink() else None for p in paths}
    # Reject unrelated modifications too, so the resulting build identity is meaningful.
    status = git('status', '--porcelain=v1', '-z', '--untracked-files=all').split(b'\0')
    changed = {item[3:].decode() for item in status if item}
    unrelated = sorted(changed - paths)
    if unrelated:
        detail = ', '.join(unrelated[:8])
        if len(unrelated) > 8:
            detail += ' (and ' + str(len(unrelated) - 8) + ' more)'
        sys.exit('Unrelated checkout changes found; no files changed: ' + detail)
    if actual == patched:
        print('Patch series already applied and verified')
    elif actual == clean and not changed:
        for patch in patches:
            ok, error = apply_patch(cef, patch)
            if not ok:
                sys.exit(f'{patch.name} failed after the dry run succeeded:\n{error}')
            print('applied:', patch.name, f'({error})' if error else '')
    else:
        sys.exit('Checkout differs from both clean and fully patched states; no files changed')
