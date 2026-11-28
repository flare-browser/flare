#!/usr/bin/env bash
# Optional public compatibility fixtures. Never install into a browsing profile
# or copy third-party extension code into Flare's source/runtime distributions.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$#" -eq 0 ] || { echo 'usage: Tools/fetch-extension-fixtures.sh' >&2; exit 2; }
python3 - <<'PY'
from pathlib import Path
import hashlib, json, os, shutil, stat, subprocess, tempfile, zipfile
root = Path.cwd()
cache = root / 'build/dependencies/extensions'
cache.mkdir(parents=True, exist_ok=True)
for item in json.loads((root/'Chromium/extension-fixtures.lock.json').read_text())['extensions']:
    stem = item['id']+'-'+item['version']
    archive = cache/(stem+'.zip')
    if not archive.exists():
        descriptor, partial = tempfile.mkstemp(prefix='.download-',dir=cache)
        os.close(descriptor)
        try:
            subprocess.run(['curl','--fail','--location','--retry','2','--proto','=https',
                            '--tlsv1.2','--output',partial,item['url']],check=True)
            os.rename(partial,archive)
        finally:
            Path(partial).unlink(missing_ok=True)
    if archive.stat().st_size != item['size']:
        raise SystemExit('Fixture archive has the wrong size: '+stem)
    digest = hashlib.sha256()
    with archive.open('rb') as stream:
        for chunk in iter(lambda:stream.read(1024*1024), b''): digest.update(chunk)
    if digest.hexdigest() != item['sha256']:
        raise SystemExit('Fixture does not match its pinned upstream release: '+stem)
    target = cache/stem
    stage = Path(tempfile.mkdtemp(prefix='.extract-',dir=cache))
    try:
        with zipfile.ZipFile(archive) as package:
            entries = package.infolist()
            if sum(x.file_size for x in entries)>256*1024*1024 or len(entries)>20000:
                raise SystemExit('Fixture exceeds the extraction resource cap')
            seen = set()
            for entry in entries:
                path = Path(entry.filename)
                if not path.parts or path.is_absolute() or '..' in path.parts or '\\' in entry.filename:
                    raise SystemExit('Unsafe fixture path')
                if entry.filename in seen:
                    raise SystemExit('Duplicate fixture path')
                seen.add(entry.filename)
                mode = stat.S_IFMT(entry.external_attr>>16)
                if mode not in (0,stat.S_IFREG,stat.S_IFDIR):
                    raise SystemExit('Links and special files are not fixture inputs')
            package.extractall(stage)
        if not (stage/'manifest.json').is_file():
            raise SystemExit('Expected a root extension manifest')
        if target.exists():
            if target.is_symlink(): raise SystemExit('Fixture destination is a link')
            # Reuse only byte-identical source; never overwrite local edits.
            expected = {p.relative_to(stage):p for p in stage.rglob('*') if p.is_file()}
            actual = {p.relative_to(target):p for p in target.rglob('*') if p.is_file()}
            if set(expected)!=set(actual) or any(actual[k].is_symlink() or actual[k].read_bytes()!=p.read_bytes() for k,p in expected.items()):
                raise SystemExit('Existing fixture has local changes; it was not replaced: '+str(target))
        else:
            os.rename(stage,target)
        print('Verified external test fixture: '+str(target))
    finally:
        if stage.exists(): shutil.rmtree(stage)
PY
