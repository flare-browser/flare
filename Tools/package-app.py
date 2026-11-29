#!/usr/bin/env python3
"""Package an already-built Chromium preview for Finder, retaining its predecessor."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source', type=Path, required=True)
parser.add_argument('--destination', type=Path, default=Path('build/Flare.app'))
args = parser.parse_args()
source = args.source.resolve()
destination = args.destination.absolute()
if source == destination.resolve() or source in destination.resolve().parents or destination.resolve() in source.parents:
    parser.error('Source and destination must be separate app locations.')

def run(*command):
    subprocess.run(command, check=True)

def info(app):
    return plistlib.loads((app / 'Contents/Info.plist').read_bytes())

identity = 'local.flare.chromium-preview'
if info(source).get('CFBundleIdentifier') != identity:
    parser.error('Source is not the Flare preview.')
if destination.is_symlink() or (destination.exists() and info(destination).get('CFBundleIdentifier') != identity):
    parser.error('Destination is not an owned Flare preview.')
run('codesign', '--verify', '--deep', '--strict', str(source))

# Every binary must run on the oldest macOS the app promises, or the app crashes there instead of refusing to open.
def version_tuple(text):
    return tuple(int(part) for part in text.split('.'))
promised = info(source).get('LSMinimumSystemVersion', '')
if not promised:
    parser.error('Info.plist has no LSMinimumSystemVersion.')
too_new = []
for binary in (p for p in source.rglob('*') if p.is_file() and not p.is_symlink() and p.stat().st_mode & 0o111):
    build = subprocess.run(['vtool', '-show-build', str(binary)], capture_output=True, text=True).stdout
    minimums = [line.split()[1] for line in build.splitlines() if line.strip().startswith('minos')]
    too_new += [f'{binary.relative_to(source)} needs macOS {m}' for m in minimums if version_tuple(m) > version_tuple(promised)]
if too_new:
    parser.error(f'Binaries need a newer macOS than LSMinimumSystemVersion {promised}:\n  ' + '\n  '.join(too_new))
destination.parent.mkdir(parents=True, exist_ok=True)
staging = Path(tempfile.mkdtemp(prefix='flare-preview-package-', dir=destination.parent))
app = staging / destination.name
print('Staging:', staging, flush=True)
run('ditto', str(source), str(app))
values = info(app)
now = datetime.datetime.now(datetime.timezone.utc)
values['FlareUseDefaultProfile'] = True
values['CFBundleVersion'] = now.strftime('%Y%m%d%H%M%S')
(app / 'Contents/Info.plist').write_bytes(plistlib.dumps(values))

def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(2 * 1024 * 1024), b''):
            result.update(chunk)
    return result.hexdigest()

# Record the exact executable and engine before signing the outer bundle.
framework = app / 'Contents/Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework'
# Which source and engine this is, so a build in someone's hands can be traced back.
repository = Path(__file__).resolve().parent.parent
def git(*command):
    done = subprocess.run(['git', '-C', str(repository), *command], capture_output=True, text=True)
    return done.stdout.strip() if done.returncode == 0 else None
lock = repository / 'Chromium/cef.lock.json'
manifest = {'packagedAt': now.isoformat(), 'defaultProfile': 'FlareChromiumPreview',
            'version': values.get('CFBundleShortVersionString'), 'sourceCommit': git('rev-parse', 'HEAD'),
            'sourceModified': bool(git('status', '--porcelain', '--untracked-files=no')),
            'engine': json.loads(lock.read_text()).get('version') if lock.exists() else None,
            'preSigningExecutableSHA256': digest(app / 'Contents/MacOS' / values['CFBundleExecutable']),
            'engineSHA256': digest(framework)}
resources = app / 'Contents/Resources'
resources.mkdir(exist_ok=True)
(resources / 'FlarePreviewBuild.json').write_text(json.dumps(manifest, indent=2) + '\n')
run('codesign', '--force', '--sign', '-', '--requirements', '=designated => identifier "local.flare.chromium-preview"', str(app))
run('codesign', '--verify', '--deep', '--strict', str(app))
backup = destination.with_name(destination.stem + '.previous-' + now.strftime('%Y%m%d-%H%M%S-%f') + '.app')
if destination.exists():
    destination.rename(backup)
try:
    app.rename(destination)
except BaseException:
    if backup.exists() and not destination.exists():
        backup.rename(destination)
    raise
try:
    staging.rmdir()
except OSError as error:
    print('Staging cleanup remains:', staging, error)
print('Packaged:', destination)
if backup.exists():
    print('Previous app:', backup)
