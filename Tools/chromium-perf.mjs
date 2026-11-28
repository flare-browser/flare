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
  // A page whose title changes every 50 ms for 4 s (an unread counter or a ticking clock), then reports it is done.
  const churn = request.url.match(/^\/churn\/(\d+)$/);
  if (churn) {
    response.setHeader('Content-Type', 'text/html');
    response.end(`<!doctype html><title>Churn 0</title><body><p>Title churn</p><script>let n=0;const t=setInterval(()=>{document.title='Churn '+(++n);if(n>=80){clearInterval(t);fetch('/done/${churn[1]}',{keepalive:true})}},50)</script>`);
    return;
  }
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
  const pids = [];
  const walk = (pid, rss) => { processes++; kilobytes += rss; pids.push(pid); for (const [child, childRss] of children.get(pid) ?? []) walk(child, childRss); };
  const self = table.find(row => row[0] === rootPid);
  if (self) walk(self[0], self[2]);
  // Physical footprint (what Activity Monitor shows): counts IOSurfaces and compressed pages, and shared pages once.
  // footprint doesn't keep the order of its -p arguments: each process's block starts "Name [pid]: ...", so match by pid.
  const report = pids.length ? spawnSync('footprint', [...pids.flatMap(pid => ['-p', String(pid)]), '--format', 'bytes'], { encoding: 'utf8' }).stdout : '';
  const footprints = new Map();
  let current = null;
  for (const line of report.split('\n')) {
    const header = line.match(/^\S.*\[(\d+)\]: .*Footprint:/);
    if (header) current = +header[1];
    const value = line.match(/^\s*phys_footprint:\s+(\d+)/);
    if (value && current !== null && !footprints.has(current)) footprints.set(current, +value[1]);
  }
  const mb = bytes => Math.round(bytes / 2 ** 20);
  return { processes, megabytes: Math.round(kilobytes / 1024), footprintMB: mb([...footprints.values()].reduce((a, b) => a + b, 0)), browserFootprintMB: mb(footprints.get(rootPid) ?? 0) };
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
  '--flare-test-controls', `--flare-test-download-dir=${dataRoot}-downloads`, '--flare-native-sidebar', tabbed ? '--flare-tabbed-views' : '--flare-no-tabbed-views', ...(process.env.FLARE_PERF_EXTRA_ARGS ?? '').split(' ').filter(Boolean)],
  // FLARE_PERF_INJECT=<dylib>: loaded into the app (node drops DYLD_* from its own environment, so it is passed on here).
  { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, ...(process.env.FLARE_PERF_INJECT ? { DYLD_INSERT_LIBRARIES: process.env.FLARE_PERF_INJECT } : {}) } });
const exited = once(child, 'exit');
const reports = new EventEmitter();
let text = '';
let partial = '';
child.stdout.on('data', chunk => {
  text += chunk; partial += chunk;
  const lines = partial.split('\n'); partial = lines.pop();
  for (const line of lines) {
    if (line.startsWith('FLARE_NATIVE ')) reports.emit('native', JSON.parse(line.slice('FLARE_NATIVE '.length)));
    if (line.startsWith('FLARE_LAYOUT ')) reports.emit('layout', JSON.parse(line.slice('FLARE_LAYOUT '.length)));
  }
});
child.stderr.on('data', chunk => { text += chunk; });
const native = async command => {
  const before = performance.now();
  const pending = once(reports, 'native', { signal: AbortSignal.timeout(30000) });
  child.stdin.write(command + '\n');
  const [report] = await pending;
  return { report, ms: performance.now() - before };
};

const layoutCommand = async request => {
  const pending = once(reports, 'layout', { signal: AbortSignal.timeout(30000) });
  child.stdin.write('layout ' + JSON.stringify(request) + '\n');
  return (await pending)[0];
};
// An action timed until the shell has also finished the work it queued for later on the main thread: the following status
// report runs after any refresh the action scheduled.
const settled = async command => {
  const before = performance.now();
  await native(command);
  await native('status');
  return performance.now() - before;
};
const counters = async () => (await native('perf-counters')).report;
const workload = {};
const diff = (after, before) => Object.fromEntries(Object.keys(after).map(key => [key, round(after[key] - (before[key] ?? 0))]));
const measure = async (name, run) => {
  if (process.env.FLARE_PERF_VERBOSE) console.error(`phase ${name}`);
  const before = await counters();
  // FLARE_PERF_SAMPLE=<phase>:<file> records a 4-second /usr/bin/sample of the app during that phase (profiling only).
  // FLARE_PERF_SAMPLE_DIR=<dir> records every phase, each to <dir>/<phase>.txt, in one run.
  const [samplePhase, sampleFile] = (process.env.FLARE_PERF_SAMPLE ?? '').split(':');
  const sampleTo = process.env.FLARE_PERF_SAMPLE_DIR ? path.join(process.env.FLARE_PERF_SAMPLE_DIR, `${name}.txt`) : samplePhase === name ? sampleFile : null;
  const sampler = sampleTo ? spawn('/usr/bin/sample', [String(child.pid), '4', '-file', sampleTo], { stdio: 'ignore' }) : null;
  if (sampler) await delay(800);
  const started = performance.now();
  await run();
  if (sampler) await once(sampler, 'exit');
  const wallMs = round(performance.now() - started);
  workload[name] = { wallMs, ...diff(await counters(), before) };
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

  // 30 tabs, one after another; the clock stops when the page's
  // load event reaches the fixture server.
  const opened = [];
  const openStart = performance.now();
  const openBefore = await counters();
  const [openPhase, openFile] = (process.env.FLARE_PERF_SAMPLE ?? '').split(':');
  if (openPhase === 'openTabs' || process.env.FLARE_PERF_SAMPLE_DIR) spawn('/usr/bin/sample', [String(child.pid), '2', '-file', process.env.FLARE_PERF_SAMPLE_DIR ? path.join(process.env.FLARE_PERF_SAMPLE_DIR, 'openTabs.txt') : openFile], { stdio: 'ignore' });
  for (let n = 1; n <= tabCount; n++) {
    const started = performance.timeOrigin + performance.now();
    // New Tab opens the command bar and the test pipe has no "open in new tab"; a tab made over the debugger takes the
    // shell's path for any new page (a link opening in a new tab) and is adopted by the sidebar.
    await cdp.send('Target.createTarget', { url: `${origin}/tab/${n}` });
    await until(() => beacons.get(n), `tab ${n} loaded`);
    opened.push(beacons.get(n) - started);
  }
  await native('status');
  const openTotalMs = round(performance.now() - openStart);
  workload.openTabs = { wallMs: openTotalMs, ...diff(await counters(), openBefore) };
  await delay(1000);
  memory(`after ${tabCount} more tabs opened (${tabCount + 1} tabs)`);

  // Sidebar actions: each is a typed action through the shared dispatcher; the clock covers the action and the shell's report
  // that it ran (the harness's reply, so it includes writing that report).
  const ids = (await status()).ids;
  const selectTimes = [];
  await measure('selectTab', async () => {
    for (let n = 0; n < 60; n++) {
      const id = ids[(n * 7) % ids.length];
      selectTimes.push(await settled('ui ' + JSON.stringify({ operation: 'select', id })));
    }
  });
  const home = (await status()).workspace;
  await native('ui ' + JSON.stringify({ operation: 'createWorkspace', name: 'Perf' }));
  const second = await until(async () => { const r = await status(); return r.workspace !== home ? r.workspace : null; }, 'second Space');
  const spaceTimes = [];
  await measure('switchSpace', async () => {
    for (let n = 0; n < 10; n++) spaceTimes.push(await settled('ui ' + JSON.stringify({ operation: 'selectWorkspace', workspace: n % 2 ? second : home })));
  });
  await settled('ui ' + JSON.stringify({ operation: 'selectWorkspace', workspace: home }));
  // Sidebar hide/show: 10 toggles, each given time for its slide to finish.
  await measure('sidebarToggle', async () => {
    for (let n = 0; n < 10; n++) { await settled('toggle'); await delay(250); }
    await native('status');
  });
  // Title churn: the harness sets the tab's title 80 times, 25 ms apart (a background page's own timers are throttled).
  const churnTab = async (n, label) => {
    await cdp.send('Target.createTarget', { url: `${origin}/tab/${n}` });
    await until(() => beacons.get(n), `churn tab ${n} loaded`);
    const target = await until(async () => (await cdp.targets()).find(t => t.type === 'page' && t.url === `${origin}/tab/${n}`), 'churn target');
    const churnSession = await cdp.attach(target.targetId);
    await native('status');
    await measure(label, async () => {
      // Set without waiting for the page's answer, so a busy renderer does not stall the clock; the status report after waits.
      for (let tick = 1; tick <= 80; tick++) {
        cdp.send('Runtime.evaluate', { expression: `document.title = 'Unread (${tick})'` }, churnSession).catch(() => {});
        await delay(25);
      }
      await until(async () => (await cdp.evaluate(churnSession, 'document.title')) === 'Unread (80)', 'last churn title', 30000);
      await native('status');
    });
  };
  await churnTab(9001, 'titleChurn');

  // Command bar typing: each keystroke's query, one after another.
  const typed = 'quick brown fox paragraph';
  const typeTimes = [];
  // "=": each query reaches the open bar as a keystroke does (the first one opens it), instead of reopening the bar.
  const typeAll = async () => { for (let n = 1; n <= typed.length; n++) typeTimes.push(await settled('command-bar 0 =' + typed.slice(0, n))); };
  await measure('commandBarTyping', typeAll);
  workload.commandBarTyping.perKeystroke = stats(typeTimes.splice(0));

  // A long-used browser: 3,000 pages in the Archive (written through the layout, as closing Quick Windows does).
  const layoutWindow = (await status()).layoutWindow;
  const seedStart = performance.now();
  for (let n = 0; n < 3000; n++) {
    await layoutCommand({ operation: 'archiveQuickWindow', window: layoutWindow, url: `https://example${n % 97}.test/article/${n}?ref=perf`,
      title: `Archived article ${n} about topic ${n % 37}` });
  }
  const seedMs = round(performance.now() - seedStart);
  const archiveSelect = [];
  await measure('selectTabWithArchive', async () => {
    for (let n = 0; n < 30; n++) archiveSelect.push(await settled('ui ' + JSON.stringify({ operation: 'select', id: ids[(n * 5) % ids.length] })));
  });
  workload.selectTabWithArchive.perAction = stats(archiveSelect);
  workload.selectTabWithArchive.seededArchive = 3000; workload.selectTabWithArchive.seedMs = seedMs;
  await churnTab(9002, 'titleChurnWithArchive');
  await measure('commandBarTypingWithArchive', typeAll);
  workload.commandBarTypingWithArchive.perKeystroke = stats(typeTimes.splice(0));

  // A second window open: page events in one window must not redraw the other.
  try {
    // Tabs ▸ Open in New Window: a second normal window on this Space showing that page's address.
    const record = (await status()).bindings.at(-1).record;
    await native('ui ' + JSON.stringify({ operation: 'openInNewWindow', record }));
    await until(async () => (await native('status')).report.filter(w => w.layoutWindow).length >= 2, 'second window registered', 15000);
    await churnTab(9003, 'titleChurnTwoWindows');
  } catch (error) { workload.titleChurnTwoWindows = { skipped: error.message }; }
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
    sidebarActions: { selectTab: { ...stats(selectTimes), samples: selectTimes.map(round) }, switchSpace: { ...stats(spaceTimes), samples: spaceTimes.map(round) },
      definition: 'action sent over the test pipe to the shell\'s status report; includes the report\'s own cost' },
    unloading: { loadedBefore: loadedBefore.length, unloaded: Number(swept[1]), loadedAfter,
      definition: policyIdleSeconds === null ? 'one forced idle sweep with the idle time set to zero'
        : `one default-policy sweep after ${policyIdleSeconds} seconds idle` },
    memory: steps.map(step => ({ ...step, definition: 'megabytes: resident size summed over the app and its descendants (shared pages can be counted in multiple processes); footprintMB: physical footprint summed the same way; browserFootprintMB: the app process alone' })),
    tabsAtEnd: finalStatus?.ids?.length,
    workload,
  };
} finally {
  if (process.env.FLARE_PERF_LOG) await fs.writeFile(process.env.FLARE_PERF_LOG, text);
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
for (const step of result.memory) console.log(cell(`Memory ${step.step}`, 46) + `${step.megabytes} MB in ${step.processes} processes; footprint ${step.footprintMB} MB (browser ${step.browserFootprintMB} MB)`);
await fs.mkdir(path.join(project, 'build'), { recursive: true });
for (const [name, w] of Object.entries(result.workload)) {
  if (w.skipped) { console.log(cell(`Workload ${name}`, 46) + `skipped: ${w.skipped}`); continue; }
  console.log(cell(`Workload ${name}`, 46) + `${w.wallMs} ms wall, ${w.mainThreadCpuMs} ms main-thread CPU, ${w.layoutCount} layout calls (${w.layoutMs} ms), ${w.refreshCount} refreshes (${w.refreshMs} ms), ${w.sidebarUpdateCount} sidebar updates, ${w.scriptCount} scripts`);
}
const output = process.env.FLARE_PERF_OUTPUT || path.join(project, 'build/chromium-perf.json');
await fs.writeFile(output, JSON.stringify(result, null, 2) + '\n');
console.log(`\nWrote ${output}`);
