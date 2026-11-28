#!/usr/bin/env bash
# Fetch only the reviewed engine artifact; do not install or upgrade toolchains.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname -m)" = arm64 ] || { echo 'The current CEF lock supports macOS arm64 only.' >&2; exit 2; }
python3 - <<'PY'
from pathlib import Path
import hashlib, json, os, subprocess, tarfile, tempfile
root = Path.cwd()
lock = json.loads((root / 'Chromium/cef.lock.json').read_text())
destination = root / 'build/dependencies'
destination.mkdir(parents=True, exist_ok=True)
archive = destination / lock['archive']
if not archive.exists():
    descriptor, partial = tempfile.mkstemp(prefix='.cef-download-', dir=destination)
    os.close(descriptor)
    try:
        subprocess.run(['curl','--fail','--location','--retry','2','--proto','=https',
                        '--tlsv1.2','--output',partial,lock['url']], check=True)
        os.replace(partial, archive)
    finally:
        Path(partial).unlink(missing_ok=True)
digest = hashlib.sha256()
with archive.open('rb') as stream:
    for chunk in iter(lambda:stream.read(1024*1024), b''): digest.update(chunk)
if archive.stat().st_size != lock['size'] or digest.hexdigest() != lock['sha256']:
    raise SystemExit('CEF archive does not match the lock. It was retained; no files were extracted.')
name = lock['archive'].removesuffix('.tar.bz2')
target = destination / name
if target.exists():
    raise SystemExit('CEF destination already exists. Reuse it with CEF_ROOT; extraction will not overwrite it: '+str(target))
# Verify paths and link targets before extracting the pinned upstream bundle.
with tarfile.open(archive, 'r:bz2') as package:
    for member in package.getmembers():
        parts = Path(member.name).parts
        if not parts or parts[0] != name or '..' in parts or Path(member.name).is_absolute():
            raise SystemExit('Unsafe archive member')
        if member.issym() or member.islnk():
            linked = (destination / member.name).parent / member.linkname if member.issym() else destination / member.linkname
            if not os.path.commonpath([target, linked.resolve()]) == str(target):
                raise SystemExit('Unsafe archive link')
        elif not (member.isfile() or member.isdir()):
            raise SystemExit('Unsupported archive member')
    package.extractall(destination)
print('Verified CEF_ROOT='+str(target))
PY
