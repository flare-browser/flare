#!/usr/bin/env bash
# Validate a source package against the public tree without installing or publishing it.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$#" -le 1 ] || { echo "usage: $0 [source-archive.tar.gz]" >&2; exit 2; }
bash -n Tools/*.sh
python3 - "${1:-}" <<'PY'
from pathlib import Path
import hashlib, plistlib, re, sys, tarfile
root = Path.cwd()
archives = list((root / 'build/releases').glob('Flare-*-source-*.tar.gz'))
archive = Path(sys.argv[1]) if sys.argv[1] else max(archives, key=lambda p: p.stat().st_mtime, default=None)
assert archive and archive.is_file(), 'Create a source package first with Tools/source-release.sh.'
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
assert digest == Path(str(archive) + '.sha256').read_text().split()[0], 'Source checksum mismatch.'
info = plistlib.loads((root / 'Resources/Info.plist').read_bytes())
prefix = 'Flare-' + info['CFBundleShortVersionString']
allowed = {'Sources','Tests','Tools','Resources','engine','shell','docs','.github','README.md','LICENSE','THIRD_PARTY_NOTICES.md','CONTRIBUTING.md','SECURITY.md','.gitignore','.gitattributes'}
files = set()
with tarfile.open(archive) as package:
    for member in package.getmembers():
        parts = Path(member.name).parts
        assert parts and parts[0] == prefix and '..' not in parts and not member.name.startswith('/'), 'Unsafe archive path.'
        assert member.isfile() or member.isdir(), 'Links and special files are not release inputs.'
        assert member.uid == 0 and member.gid == 0, 'Unexpected source ownership metadata.'
        if not member.isfile(): continue
        relative = Path(*parts[1:])
        assert relative.parts[:2] != ('docs', 'internal'), 'Private notes in source package: ' + str(relative)
        assert relative.parts[0] in allowed, 'Unexpected release input: ' + str(relative)
        assert relative.name not in {'.DS_Store'} and not relative.name.startswith('._'), 'Finder metadata in source package.'
        assert relative not in files, 'Duplicate source entry.'
        files.add(relative)
        assert package.extractfile(member).read() == (root / relative).read_bytes(), 'Source package is stale: ' + str(relative)
for required in ['LICENSE','THIRD_PARTY_NOTICES.md','README.md','Tools/test-core.sh','.github/workflows/verify.yml']:
    assert Path(required) in files, 'Missing public release input: ' + required
assert 'MIT License' in (root / 'LICENSE').read_text()
for document in [root / 'README.md', *(root / 'docs').glob('*.md')]:
    for target in re.findall(r'\]\(([^)]+)\)', document.read_text()):
        if '://' in target or target.startswith('#'): continue
        target = target.split('#')[0]
        assert (document.parent / target).exists(), f'Broken documentation link in {document.name}: {target}'
print(f'Source release verified: {len(files)} files; SHA-256 {digest}')
PY
