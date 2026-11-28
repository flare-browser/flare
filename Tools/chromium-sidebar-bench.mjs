// Focused sidebar benchmark (more samples than chromium-perf.mjs): 10 tabs, two Spaces, 60 tab selects and 40 Space switches;
// latency (action + status report) and main-thread CPU per action.  FLARE_CHROMIUM_BUILD_DIR=... node Tools/chromium-sidebar-bench.mjs
import { spawn } from 'node:child_process'; import { once, EventEmitter } from 'node:events'; import http from 'node:http'
import fs from 'node:fs/promises'; import os from 'node:os'; import path from 'node:path'; import net from 'node:net'
const bin = path.join(process.env.FLARE_CHROMIUM_BUILD_DIR, 'Release/FlareChromium.app/Contents/MacOS/FlareChromium')
const delay = ms => new Promise(r => setTimeout(r, ms))
const server = http.createServer((q, s) => { s.setHeader('Content-Type', 'text/html'); const n = (q.url.match(/\d+/) || ['0'])[0]; s.end(`<!doctype html><title>Tab ${n}</title><body>${'<p>the quick brown fox</p>'.repeat(40)}`) })
await new Promise(r => server.listen(0, '127.0.0.1', r)); const origin = `http://127.0.0.1:${server.address().port}`
const root = await fs.mkdtemp(path.join(os.tmpdir(), 'flare-sp-'))
const r0 = net.createServer(); await new Promise(r => r0.listen(0, '127.0.0.1', r)); const port = r0.address().port; await new Promise(r => r0.close(r))
const child = spawn(bin, [`--flare-data-root=${root}/p`, `--flare-url=${origin}/0`, `--remote-debugging-port=${port}`, '--use-mock-keychain', '--no-first-run', '--flare-test-controls', '--flare-native-sidebar', '--flare-tabbed-views'], { stdio: ['pipe', 'pipe', 'ignore'] })
const ev = new EventEmitter(); let part = ''
child.stdout.on('data', c => { part += c; const l = part.split('\n'); part = l.pop(); for (const x of l) if (x.startsWith('FLARE_NATIVE ')) ev.emit('n', JSON.parse(x.slice(13))) })
const native = async c => { const p = once(ev, 'n', { signal: AbortSignal.timeout(30000) }); child.stdin.write(c + '\n'); return (await p)[0] }
const status = async () => { const r = await native('status'); return r.find(w => w.layoutWindow) ?? r[0] }
const settled = async c => { const t = performance.now(); await native(c); await native('status'); return performance.now() - t }
const cpu = async () => (await native('perf-counters')).mainThreadCpuMs
try {
  let info; for (let i = 0; i < 300 && !info; i++) { try { info = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json() } catch { await delay(50) } }
  const ws = new WebSocket(info.webSocketDebuggerUrl); await once(ws, 'open'); let n = 0
  const send = (m, p = {}) => new Promise(r => { const id = ++n; const h = ({ data }) => { const x = JSON.parse(data); if (x.id === id) { ws.removeEventListener('message', h); r(x.result) } }; ws.addEventListener('message', h); ws.send(JSON.stringify({ id, method: m, params: p })) })
  for (let i = 0; i < 100; i++) { try { if ((await status())?.ids?.length >= 1) break } catch {} await delay(100) }
  for (let k = 1; k <= 10; k++) { await send('Target.createTarget', { url: `${origin}/${k}` }); await delay(250) }
  await delay(1500)
  const home = (await status()).workspace
  await native('ui ' + JSON.stringify({ operation: 'createWorkspace', name: 'B' })); await delay(800)
  const second = (await status()).workspace
  for (let k = 11; k <= 16; k++) { await send('Target.createTarget', { url: `${origin}/${k}` }); await delay(250) }
  await delay(1500)
  await settled('ui ' + JSON.stringify({ operation: 'selectWorkspace', workspace: home })); await delay(500)
  const ids = (await status()).ids
  const sel = []; let c0 = await cpu()
  for (let k = 0; k < 60; k++) sel.push(await settled('ui ' + JSON.stringify({ operation: 'select', id: ids[(k * 7) % ids.length] })))
  const selCpu = (await cpu()) - c0
  const sp = []; c0 = await cpu()
  for (let k = 0; k < 40; k++) { sp.push(await settled('ui ' + JSON.stringify({ operation: 'selectWorkspace', workspace: k % 2 ? home : second }))); await delay(120) }
  const spCpu = (await cpu()) - c0
  const q = (a, f) => { const s = [...a].sort((x, y) => x - y); return Math.round(s[Math.min(s.length - 1, Math.floor(f * s.length))] * 10) / 10 }
  console.log(JSON.stringify({ selMedian: q(sel, .5), selP95: q(sel, .95), selCpuPer: Math.round(selCpu / 60 * 10) / 10, spMedian: q(sp, .5), spP95: q(sp, .95), spCpuPer: Math.round(spCpu / 40 * 10) / 10 }))
} finally { child.stdin.write('quit\n'); await delay(1500); child.kill('SIGKILL'); server.close(); await fs.rm(root, { recursive: true, force: true }) }
