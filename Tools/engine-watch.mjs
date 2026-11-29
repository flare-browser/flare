#!/usr/bin/env node
// Says whether Flare's pinned Chromium is behind the newest stable macOS arm64 CEF build.
// Plain Node, no dependencies. With --issue it opens, updates or closes one `engine-update` GitHub issue through `gh`.
import {readFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const INDEX = 'https://cef-builds.spotifycdn.com/index.json';

// Compares "major.minor.build.patch" numerically. Returns -1, 0 or 1 (a older, equal, newer).
// Throws on anything that is not four dot-separated non-negative integers.
export function compareChromium(a, b) {
  const parse = v => {
    if (typeof v !== 'string' || !/^\d+(\.\d+){3}$/.test(v)) throw new Error(`Malformed Chromium version: ${v}`);
    return v.split('.').map(Number);
  };
  const [x, y] = [parse(a), parse(b)];
  for (let i = 0; i < 4; i++) if (x[i] !== y[i]) return x[i] < y[i] ? -1 : 1;
  return 0;
}

export function newestStable(index) {
  const builds = (index.macosarm64?.versions ?? []).filter(v => v.channel === 'stable');
  if (!builds.length) throw new Error('No stable macosarm64 build in the index');
  return builds.reduce((best, v) => compareChromium(v.chromium_version, best.chromium_version) > 0 ? v : best);
}

const gh = (...args) => execFileSync('gh', args, {encoding: 'utf8'});

// The output of `Tools/engine-patch-check.py --markdown`, when the workflow saved one (`--report FILE`).
function patchReport() {
  const i = process.argv.indexOf('--report');
  if (i < 0) return '';
  try { return '\n\n' + readFileSync(process.argv[i + 1], 'utf8').trim(); } catch { return ''; }
}

async function main() {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  const lock = JSON.parse(readFileSync(path.join(root, 'Chromium/cef.lock.json'), 'utf8'));
  const pinned = lock.version.match(/chromium-(\d+(?:\.\d+){3})$/)?.[1];
  const res = await fetch(INDEX);
  if (!res.ok) throw new Error(`${INDEX}: HTTP ${res.status}`);
  const latest = newestStable(await res.json());
  const cmp = compareChromium(pinned, latest.chromium_version);
  const behind = cmp < 0;
  const line = behind
    ? `Flare is behind: pinned Chromium ${pinned}, newest stable ${latest.chromium_version} (CEF ${latest.cef_version}).`
    : `Flare is current: pinned Chromium ${pinned}, newest stable ${latest.chromium_version}.`;
  console.log(line);
  if (!process.argv.includes('--issue')) return;

  try { gh('label', 'create', 'engine-update', '--color', 'B60205', '--description', 'A newer stable Chromium is available'); } catch {}
  const open = JSON.parse(gh('issue', 'list', '--label', 'engine-update', '--state', 'open', '--json', 'number'));
  if (behind) {
    const body = `${line}\n\n- Pinned CEF: \`${lock.version}\`\n- Available CEF: \`${latest.cef_version}\`\n\n` +
      'Stable Chromium releases carry security fixes. Rebuild the patched CEF as described in ' +
      '`Chromium/cef-patches/README.md`, then update `Chromium/cef.lock.json`. Back up your profile first with `Tools/backup-profile.sh`.' +
      patchReport();
    const title = `Engine update: Chromium ${latest.chromium_version}`;
    if (open.length) gh('issue', 'edit', String(open[0].number), '--title', title, '--body', body);
    else gh('issue', 'create', '--label', 'engine-update', '--title', title, '--body', body);
  } else {
    for (const {number} of open) gh('issue', 'close', String(number), '--comment', line);
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch(e => { console.error(e.message); process.exit(1); });
}
