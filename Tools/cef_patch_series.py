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
