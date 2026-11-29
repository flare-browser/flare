"""The explicit engine patch order, shared by verification and build markers."""
import json
from pathlib import Path

def load_patch_series(root):
    directory = Path(root) / 'Chromium/cef-patches'
    data = json.loads((directory / 'series.json').read_text())
    if not isinstance(data, dict) or type(data.get('version')) is not int or data['version'] != 1:
        raise ValueError('Unsupported CEF patch series version')
    names = data.get('patches')
    if not isinstance(names, list) or not names:
        raise ValueError('CEF patch series must be a nonempty list')
    seen = set()
    result = []
    for name in names:
        if not isinstance(name, str) or Path(name).name != name or not name.endswith('.patch') or name in seen:
            raise ValueError('Invalid or repeated CEF patch filename')
        patch = directory / name
        if patch.is_symlink() or not patch.is_file():
            raise ValueError('CEF patch is missing or is a symlink: ' + name)
        seen.add(name)
        result.append(patch)
    return result


CFG = 'patch/patch.cfg'


def _registration(section):
    """The patch.cfg entries a Flare patch adds: its added lines, minus the `},` that only re-closes CEF's last entry."""
    added = [line[1:] for line in section.splitlines() if line.startswith('+') and not line.startswith('+++')]
    if added and added[0].strip() == '},':
        added = added[1:]
    return added


def apply_patch(cef, patch):
    """Applies one Flare patch to a CEF tree with `git apply`; returns (ok, error text).

    Flare's Chromium patches register themselves by appending to the end of CEF's patch/patch.cfg, and CEF appends its
    own entries there in most releases, so that one hunk stops matching while the rest of the patch is fine. When only
    that file fails, the rest is applied and Flare's entries are added before the list's closing bracket instead.
    """
    import re
    import subprocess
    run = lambda *args, stdin=None: subprocess.run(['git', '-C', str(cef), 'apply', '--whitespace=nowarn', *args],
                                                    input=stdin, capture_output=True)
    first = run(str(patch))
    if first.returncode == 0:
        return True, ''
    text = Path(patch).read_text()
    sections = re.split(r'(?m)^(?=diff --git )', text)
    cfg = [s for s in sections if s.startswith(f'diff --git a/{CFG} ')]
    rest = ''.join(s for s in sections if s not in cfg)
    if not cfg:
        return False, first.stderr.decode()
    if rest.strip() and run('--check', '-', stdin=rest.encode()).returncode != 0:
        return False, first.stderr.decode()
    path = Path(cef) / CFG
    body = path.read_text()
    end = body.rstrip().rfind(']')
    last = body.rfind('}', 0, end)
    if end < 0 or last < 0:
        return False, 'patch.cfg: cannot find the end of the patches list'
    entries = '\n'.join(line for s in cfg for line in _registration(s))
    head = body[:last + 1] + ('' if body[last + 1:end].strip().startswith(',') else ',')
    tail = body[last + 1:end].lstrip().removeprefix(',').lstrip()
    if rest.strip():
        applied = run('-', stdin=rest.encode())
        if applied.returncode != 0:
            return False, applied.stderr.decode()
    path.write_text(head + '\n' + entries.rstrip() + '\n' + tail + body[end:])
    return True, 'patch.cfg entries appended (CEF changed the end of the list)'
