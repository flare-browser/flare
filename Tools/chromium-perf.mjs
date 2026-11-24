// Performance under a realistic load for the Chromium preview. Launches the build the way Tools/chromium-smoke.mjs
// does (same flags, test pipe, loopback fixture server, temporary data root and mock Keychain), then measures: launch to first
// paint, the time to open 30 tabs from the fixture server, the latency of sidebar actions, and the memory of the whole process
// family after each step. Prints a table and writes build/chromium-perf.json. Every number is measured once, on this machine, in
// this run; none is a benchmark, an average over runs, or a claim about another machine or build.
//
//   FLARE_CHROMIUM_BUILD_DIR=$PWD/build/chromium-patched node Tools/chromium-perf.mjs [--no-tabbed-views] [--tabs=30] [--policy-idle-seconds=120]
import { spawn, spawnSync } from 'node:child_process';
import { EventEmitter, once } from 'node:events';
import fs from 'node:fs/promises';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const project = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const binary = path.join(process.env.FLARE_CHROMIUM_BUILD_DIR || path.join(project, 'build/chromium'), 'Release/FlareChromium.app/Contents/MacOS/FlareChromium');
await fs.access(binary);
const tabbed = !process.argv.includes('--no-tabbed-views');
const tabCount = Number((process.argv.find(a => a.startsWith('--tabs=')) ?? '--tabs=30').slice(7));
const policyArgument = process.argv.find(a => a.startsWith('--policy-idle-seconds='));
const policyIdleSeconds = policyArgument === undefined ? null : Number(policyArgument.slice('--policy-idle-seconds='.length));
if (!Number.isInteger(tabCount) || tabCount < 1 || (policyIdleSeconds !== null &&
    (!Number.isInteger(policyIdleSeconds) || policyIdleSeconds < 0 || policyIdleSeconds > 3600))) {
  throw new Error('Use a positive tab count and an idle wait of 0 through 3600 seconds.');
}
const root = await fs.mkdtemp(path.join(os.tmpdir(), 'flare-chromium-perf-'));
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
async function until(fn, label, timeout = 30000) {
  const end = Date.now() + timeout;
  let last;
  while (Date.now() < end) {
    try { const value = await fn(); if (value) return value; } catch (error) { last = error; }
    await delay(20);
  }
  throw new Error(`Timed out: ${label}${last ? ': ' + last.message : ''}`);
}

// The fixture server: a page per tab that tells the server when it has finished loading, so "open" ends at the page's load event.
const beacons = new Map();
const server = http.createServer((request, response) => {
  const done = request.url.match(/^\/done\/(\d+)$/);
  if (done) { beacons.set(Number(done[1]), performance.timeOrigin + performance.now()); response.statusCode = 204; response.end(); return; }
  const tab = request.url.match(/^\/tab\/(\d+)$/);
  response.setHeader('Content-Type', 'text/html');
  if (tab) {
    const body = Array.from({ length: 40 }, (_, i) => `<p>Tab ${tab[1]} paragraph ${i}: the quick brown fox jumps over the lazy dog.</p>`).join('');
    response.end(`<!doctype html><title>Tab ${tab[1]}</title><body>${body}<script>addEventListener('load',()=>fetch('/done/${tab[1]}',{keepalive:true}))</script>`);
    return;
  }
  response.end('<!doctype html><title>Flare perf</title><h1>Flare perf fixture</h1><p>Start page.</p>');
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const origin = `http://127.0.0.1:${server.address().port}`;

class CDP {
  constructor(socket) {
    this.socket = socket; this.next = 0; this.pending = new Map();
    socket.addEventListener('message', ({ data }) => {
      const response = JSON.parse(data);
      const request = this.pending.get(response.id);
      if (!request) return;
      this.pending.delete(response.id); clearTimeout(request.timer);
      response.error ? request.reject(new Error(JSON.stringify(response.error))) : request.resolve(response.result);
    });
  }
  send(method, params = {}, sessionId) {
    const id = ++this.next;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error(`Timeout: ${method}`)); }, 10000);
      this.pending.set(id, { resolve, reject, timer });
      this.socket.send(JSON.stringify({ id, method, params, sessionId }));
    });
  }
  async targets() { return (await this.send('Target.getTargets')).targetInfos; }
  async attach(id) { return (await this.send('Target.attachToTarget', { targetId: id, flatten: true })).sessionId; }
  async evaluate(sessionId, expression) {
    const result = await this.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description || result.exceptionDetails.text);
    return result.result.value;
  }
}

// The process family: the app and every descendant, summed from the process table. Resident size in MB (ps reports KB).
function family(rootPid) {
  const table = spawnSync('ps', ['-axo', 'pid=,ppid=,rss='], { encoding: 'utf8' }).stdout.trim().split('\n').map(line => line.trim().split(/\s+/).map(Number));
  const children = new Map();
  for (const [pid, ppid, rss] of table) { if (!children.has(ppid)) children.set(ppid, []); children.get(ppid).push([pid, rss]); }
  let processes = 0, kilobytes = 0;
  const walk = (pid, rss) => { processes++; kilobytes += rss; for (const [child, childRss] of children.get(pid) ?? []) walk(child, childRss); };
  const self = table.find(row => row[0] === rootPid);
  if (self) walk(self[0], self[2]);
  return { processes, megabytes: Math.round(kilobytes / 1024) };
}
const stats = values => {
  const sorted = [...values].sort((a, b) => a - b);
  const at = fraction => sorted[Math.min(sorted.length - 1, Math.floor(fraction * sorted.length))];
  return { count: sorted.length, medianMs: round(at(0.5)), p95Ms: round(at(0.95)), maxMs: round(sorted.at(-1)), totalMs: round(values.reduce((a, b) => a + b, 0)) };
};
const round = value => Math.round(value * 10) / 10;

const dataRoot = path.join(root, 'profile');
const reserve = net.createServer();
await new Promise(resolve => reserve.listen(0, '127.0.0.1', resolve));
const port = reserve.address().port;
await new Promise(resolve => reserve.close(resolve));
const spawned = performance.timeOrigin + performance.now();
const child = spawn(binary, [`--flare-data-root=${dataRoot}`, `--flare-url=${origin}/`, `--remote-debugging-port=${port}`, '--use-mock-keychain', '--no-first-run',
  '--flare-test-controls', `--flare-test-download-dir=${dataRoot}-downloads`, '--flare-native-sidebar', tabbed ? '--flare-tabbed-views' : '--flare-no-tabbed-views'],
  { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env } });
const exited = once(child, 'exit');
const reports = new EventEmitter();
let text = '';
let partial = '';
child.stdout.on('data', chunk => {
  text += chunk; partial += chunk;
  const lines = partial.split('\n'); partial = lines.pop();
  for (const line of lines) if (line.startsWith('FLARE_NATIVE ')) reports.emit('native', JSON.parse(line.slice(11)));
});
child.stderr.on('data', chunk => { text += chunk; });
const native = async command => {
  const before = performance.now();
  const pending = once(reports, 'native', { signal: AbortSignal.timeout(30000) });
  child.stdin.write(command + '\n');
  const [report] = await pending;
  return { report, ms: performance.now() - before };
};

const steps = [];
const memory = (name) => steps.push({ step: name, ...family(child.pid) });
let cdp, result;
try {
  const info = await until(async () => {
    if (child.exitCode !== null) throw new Error(`Runtime exited: ${child.exitCode}`);
    return (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  }, 'debugger');
  const socket = new WebSocket(info.webSocketDebuggerUrl);
  await once(socket, 'open');
  cdp = new CDP(socket);
  const target = await until(async () => (await cdp.targets()).find(t => t.type === 'page' && t.url.startsWith(origin)), 'first page');
  const session = await cdp.attach(target.targetId);
  await until(() => cdp.evaluate(session, `document.readyState==='complete' && performance.getEntriesByName('first-paint').length>0`), 'first paint');
  // Launch to first paint: the page's own paint time on the wall clock, against the moment the process was started.
  const paintAt = await cdp.evaluate(session, `performance.timeOrigin + performance.getEntriesByName('first-paint')[0].startTime`);
  const contentfulAt = await cdp.evaluate(session, `performance.timeOrigin + (performance.getEntriesByName('first-contentful-paint')[0]?.startTime ?? NaN)`);
  const firstPaintMs = round(paintAt - spawned);
  await delay(1000);
  memory('after first paint (1 tab)');

  // Wait for the shell to register the page before driving it.
  const status = async () => { const { report } = await native('status'); return report.find(window => window.layoutWindow) ?? report[0]; };
  await until(async () => (await status())?.ids?.length === 1, 'shell registered');

  // 30 tabs: each is Flare's New Tab followed by the page bar navigating it, as a person does; the clock stops when the page's
  // load event reaches the fixture server.
  const opened = [];
  const openStart = performance.now();
  for (let n = 1; n <= tabCount; n++) {
    const before = (await status()).ids;
    const started = performance.timeOrigin + performance.now();
    await native('ui ' + JSON.stringify({ operation: 'new' }));
    await until(async () => { const r = await status(); return r.ids.length === before.length + 1 && !before.includes(r.selected); }, `tab ${n} created`);
    await native('ui ' + JSON.stringify({ operation: 'navigate', name: `${origin}/tab/${n}` }));
    await until(() => beacons.get(n), `tab ${n} loaded`);
    opened.push(beacons.get(n) - started);
  }
  const openTotalMs = round(performance.now() - openStart);
  await delay(1000);
  memory(`after ${tabCount} more tabs opened (${tabCount + 1} tabs)`);

  // Sidebar actions: each is a typed action through the shared dispatcher; the clock covers the action and the shell's report
  // that it ran (the harness's reply, so it includes writing that report).
  const ids = (await status()).ids;
  const selectTimes = [];
  for (let n = 0; n < 60; n++) {
    const id = ids[(n * 7) % ids.length];
    const { ms } = await native('ui ' + JSON.stringify({ operation: 'select', id }));
    selectTimes.push(ms);
  }
  const home = (await status()).workspace;
  await native('ui ' + JSON.stringify({ operation: 'createWorkspace', name: 'Perf' }));
  const second = await until(async () => { const r = await status(); return r.workspace !== home ? r.workspace : null; }, 'second Space');
  const spaceTimes = [];
  for (let n = 0; n < 10; n++) {
    const { ms } = await native('ui ' + JSON.stringify({ operation: 'selectWorkspace', workspace: n % 2 ? second : home }));
    spaceTimes.push(ms);
  }
  await delay(1000);
  memory('after sidebar actions (60 tab selections, 10 Space switches)');
  // Either exercise the normal policy after a real idle interval, or force all eligible idle tabs to unload.
  if (policyIdleSeconds !== null) await delay(policyIdleSeconds * 1000);
  const loadedBefore = (await status()).bindings;
  if (policyIdleSeconds !== null) memory(`after ${policyIdleSeconds} seconds idle (before sweep)`);
  const sweepMark = text.length;
  await native(`sweep-idle ${policyIdleSeconds === null ? 0 : -1} 0 ${loadedBefore.map(b => b.record).join(',')}`);
  const swept = await until(() => /idle sweep unloaded (\d+) archived (\d+)/.exec(text.slice(sweepMark)), 'idle sweep');
  await until(async () => (await status()).bindings.length === loadedBefore.length - Number(swept[1]), 'unloaded tabs closed');
  await delay(3000);
  const loadedAfter = (await status()).bindings.length;
  memory(`after an idle sweep unloaded ${swept[1]} tabs (${loadedAfter} still loaded)`);
  const finalStatus = await status();

  result = {
    note: 'Measured on this machine, one run. Not a benchmark: no warm-up, no repetition, no comparison with another build or browser.',
    measuredAt: new Date().toISOString(),
    machine: { model: os.cpus()[0]?.model, cores: os.cpus().length, memoryGB: Math.round(os.totalmem() / 2 ** 30), os: `${os.type()} ${os.release()}`, node: process.version },
    build: { binary, layout: tabbed ? 'Flare window (--flare-tabbed-views)' : 'Chrome window (--flare-no-tabbed-views)' },
    launchToFirstPaint: { ms: firstPaintMs, firstContentfulPaintMs: Number.isFinite(contentfulAt) ? round(contentfulAt - spawned) : null,
      definition: 'process start to the first page\'s first-paint entry (page time origin + paint time)' },
    openTabs: { tabs: tabCount, wallClockMs: openTotalMs, perTab: stats(opened),
      definition: 'per tab: New Tab action sent to the page\'s load event reaching the fixture server; tabs opened one after another' },
    sidebarActions: { selectTab: stats(selectTimes), switchSpace: stats(spaceTimes),
      definition: 'action sent over the test pipe to the shell\'s status report; includes the report\'s own cost' },
    unloading: { loadedBefore: loadedBefore.length, unloaded: Number(swept[1]), loadedAfter,
      definition: policyIdleSeconds === null ? 'one forced idle sweep with the idle time set to zero'
        : `one default-policy sweep after ${policyIdleSeconds} seconds idle` },
    memory: steps.map(step => ({ ...step, definition: 'resident size summed over the app and its descendants; shared pages can be counted in multiple processes' })),
    tabsAtEnd: finalStatus?.ids?.length,
  };
} finally {
  child.stdin.write('quit\n');
  const closed = await Promise.race([exited, delay(15000).then(() => null)]);
  if (!closed) { child.kill('SIGKILL'); await exited; }
  server.close();
  await fs.rm(root, { recursive: true, force: true });
}

const cell = (value, width) => String(value).padEnd(width);
console.log('\nChromium preview performance (measured on this machine, one run)\n');
console.log(cell('Measure', 46) + cell('Result', 40));
console.log('-'.repeat(86));
console.log(cell('Launch to first paint', 46) + `${result.launchToFirstPaint.ms} ms`);
console.log(cell(`Open ${tabCount} tabs, wall clock`, 46) + `${result.openTabs.wallClockMs} ms`);
console.log(cell('  per tab (median / p95 / max)', 46) + `${result.openTabs.perTab.medianMs} / ${result.openTabs.perTab.p95Ms} / ${result.openTabs.perTab.maxMs} ms`);
console.log(cell('Sidebar select tab (median / p95 / max)', 46) + `${result.sidebarActions.selectTab.medianMs} / ${result.sidebarActions.selectTab.p95Ms} / ${result.sidebarActions.selectTab.maxMs} ms (n=${result.sidebarActions.selectTab.count})`);
console.log(cell('Sidebar switch Space (median / p95 / max)', 46) + `${result.sidebarActions.switchSpace.medianMs} / ${result.sidebarActions.switchSpace.p95Ms} / ${result.sidebarActions.switchSpace.maxMs} ms (n=${result.sidebarActions.switchSpace.count})`);
for (const step of result.memory) console.log(cell(`Memory ${step.step}`, 46) + `${step.megabytes} MB in ${step.processes} processes`);
await fs.mkdir(path.join(project, 'build'), { recursive: true });
await fs.writeFile(path.join(project, 'build/chromium-perf.json'), JSON.stringify(result, null, 2) + '\n');
console.log('\nWrote build/chromium-perf.json');
